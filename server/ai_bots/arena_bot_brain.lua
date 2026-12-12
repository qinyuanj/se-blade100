local KernelApi = require("common.kernel.api")
local Config = KernelApi.Config
local SpatialTopology = KernelApi.SpatialTopology
local StateMatrix = require("server.core.api").StateMatrix
local AiConfig = require("server.ai_bots.ai_config")
local AiPerception = require("server.ai_bots.ai_perception")
local AiIntentScorer = require("server.ai_bots.ai_intent_scorer")
local AiSteering = require("server.ai_bots.ai_steering")
local AiItemPolicy = require("server.ai_bots.ai_item_policy")

local ArenaBotBrain = {}

local INTENT = AiConfig.INTENT
local INTENT_ORDER = AiConfig.INTENT_ORDER
local CLIMB_PHASE = AiConfig.CLIMB_PHASE
local GAP_PHASE = AiConfig.GAP_PHASE
local LANE_BIASES = AiConfig.CLIMB_LANE_BIASES
local LANE_COUNT = #LANE_BIASES
local CLIMB_PORTAL_COUNT = SpatialTopology.CLIMB_PORTAL_COUNT or 10
local HELD_ITEM = Config.HELD_ITEM
local TIERS = AiConfig.TIERS
local ARCHETYPES = AiConfig.ARCHETYPES
local INTENT_ORDER_LEN = #INTENT_ORDER

local abs = math.abs
local sqrt = math.sqrt
local max = math.max
local min = math.min
local byte = string.byte
local tostring = tostring

local function clamp(v, lo, hi)
  if v < lo then
    return lo
  end
  if v > hi then
    return hi
  end
  return v
end

local function extract_uid_seq(botUid)
  local s = tostring(botUid or "")
  local n = #s
  local acc = 0
  local mul = 1
  local foundDigit = false
  for i = n, 1, -1 do
    local b = byte(s, i)
    if b >= 48 and b <= 57 then
      acc = acc + (b - 48) * mul
      mul = mul * 10
      foundDigit = true
    elseif foundDigit then
      break
    end
  end
  if foundDigit and acc > 0 then
    return acc
  end
  local h = 0
  for i = 1, n do
    h = (h * 131 + byte(s, i)) % 9973
  end
  return h + 1
end

local function compute_lane_bias(uidSeq, slotIndex)
  local idx = ((uidSeq + (slotIndex or 1) - 2) % LANE_COUNT) + 1
  return LANE_BIASES[idx] or 0.0
end

local function write_climb_move(out, dirX, dirZ, wantJump, climbEnabled, wantRoll)
  local lenSq = dirX * dirX + dirZ * dirZ
  if lenSq > 1e-8 then
    local inv = 1.0 / sqrt(lenSq)
    out.moveX = dirX * inv
    out.moveZ = dirZ * inv
    out.stop = false
  else
    out.moveX = 0.0
    out.moveZ = 0.0
    out.stop = true
  end
  out.wantJump = (wantJump == true)
  out.wantRoll = (wantRoll == true)
  out.climbEnabled = (climbEnabled == true)
  return out
end

function ArenaBotBrain.create_state(botUid, tierId, archetypeId, rng)
  local resolvedTier = tierId or (rng and AiConfig.pick_tier(rng) or "standard")
  local resolvedArch = archetypeId or (rng and AiConfig.pick_archetype(rng) or "farmer")
  local orbitSign = (rng and rng.nextInt(0, 1) == 0) and 1 or -1
  local biasSeed = rng and rng.nextInt(1, 2147483646) or 1
  local uidSeq = extract_uid_seq(botUid)

  local climbBlacklistUntil = {}
  for i = 1, CLIMB_PORTAL_COUNT do
    climbBlacklistUntil[i] = 0.0
  end

  return {
    botUid = botUid,
    uidSeq = uidSeq,
    tier = resolvedTier,
    archetype = resolvedArch,
    orbitSign = orbitSign,
    powerBiasSeed = biasSeed,
    currentIntent = INTENT.ROAM,
    intentStartTime = -999.0,
    lastThinkTime = -999.0,
    lastItemCastTime = -999.0,
    pendingIntent = nil,
    pendingSince = 0.0,
    roamX = 0.0,
    roamY = 0.0,
    roamZ = 0.0,
    roamExpireAt = 0.0,
    stuckCheckTime = 0.0,
    stuckCheckX = 0.0,
    stuckCheckZ = 0.0,
    stuckCount = 0,
    stuckEscapeUntil = 0.0,
    stuckDirX = 1.0,
    stuckDirZ = 0.0,
    -- 跨层导航路点覆盖与四拍攀爬预分配状态（零热路径表分配）
    navOverrideActive = false,
    navSuppressNoise = false,
    navTargetX = 0.0,
    navTargetZ = 0.0,
    committedRampPortal = nil,
    committedRampToPlat = nil,
    committedRampUntil = 0.0,
    dropWindowActive = false,
    dropTargetPortal = nil,
    dropWindowUntil = 0.0,
    gapWindowActive = false,
    gapPhase = GAP_PHASE.IDLE,
    gapPortal = nil,
    gapEnterTime = 0.0,
    _lastGapStepNow = -1.0,
    climbPhase = CLIMB_PHASE.IDLE,
    climbSlot = 0,
    climbPortal = nil,
    climbGateOpen = false,
    laneBias = 0.0,
    climbEngageStartTime = 0.0,
    climbSegEnterTime = 0.0,
    climbSegBaseY = 0.0,
    climbProgressCheckTime = 0.0,
    climbProgressRefY = 0.0,
    climbProgressRefDist = 0.0,
    climbSeg2Jumped = false,
    climbBackoffUntil = 0.0,
    climbBackoffDirX = 0.0,
    climbBackoffDirZ = 0.0,
    climbBlacklistUntil = climbBlacklistUntil,
    enemyPosCache = {},
    enemyPosCacheCount = 0,
    perceptionBuf = AiPerception.new_buffer(),
    scoresBuf = AiIntentScorer.new_scores_buffer(),
    steerBuf = AiSteering.new_buffer(),
    moveOut = AiSteering.new_move_out(),
    climbContOut = {
      moveX = 0.0,
      moveZ = 0.0,
      stop = false,
      wantJump = false,
      wantRoll = false,
      climbEnabled = false,
      castItem = false,
      castDirX = 0.0,
      castDirZ = 0.0,
    },
    decisionOut = {
      intent = INTENT.ROAM,
      moveX = 0.0,
      moveZ = 0.0,
      stop = false,
      wantJump = false,
      wantRoll = false,
      climbEnabled = false,
      castItem = false,
      castDirX = 0.0,
      castDirZ = 0.0,
    },
  }
end

local function abort_gap(aiState)
  if not aiState then
    return
  end
  aiState.gapPhase = GAP_PHASE.IDLE
  aiState.gapPortal = nil
  aiState.gapEnterTime = 0.0
  aiState.gapWindowActive = false
  aiState._lastGapStepNow = -1.0
  if aiState.decisionOut then
    aiState.decisionOut.wantRoll = false
  end
  if aiState.climbContOut then
    aiState.climbContOut.wantRoll = false
  end
end

local function is_gap_managed(aiState)
  return aiState ~= nil and (aiState.gapPhase or 0) ~= GAP_PHASE.IDLE
end

---强制中止攀爬执行态与退开态，立即复位门控期望（用于眩晕、阵亡、退场或濒死反向逃生）。
local function abort_climb(aiState)
  if not aiState then
    return
  end
  abort_gap(aiState)
  aiState.climbPhase = CLIMB_PHASE.IDLE
  aiState.climbSlot = 0
  aiState.climbPortal = nil
  aiState.climbGateOpen = false
  aiState.climbEngageStartTime = 0.0
  aiState.climbSeg2Jumped = false
  aiState.climbBackoffUntil = 0.0
  aiState._lastClimbStepNow = -1.0
  aiState.navOverrideActive = false
  aiState.navSuppressNoise = false
  aiState.committedRampPortal = nil
  aiState.committedRampToPlat = nil
  aiState.committedRampUntil = 0.0
  aiState.dropWindowActive = false
  aiState.dropTargetPortal = nil
  aiState.dropWindowUntil = 0.0
  if aiState.decisionOut then
    aiState.decisionOut.climbEnabled = false
  end
  if aiState.climbContOut then
    aiState.climbContOut.climbEnabled = false
  end
end

local function is_climb_managed(aiState, now)
  if not aiState then
    return false
  end
  return (aiState.climbPhase or 0) ~= CLIMB_PHASE.IDLE
    or (aiState.climbBackoffUntil or 0.0) > (now or 0.0)
end

local function trigger_climb_meltdown(aiState, portal, now)
  local slot = aiState.climbSlot or 0
  if slot >= 1 and slot <= CLIMB_PORTAL_COUNT then
    aiState.climbBlacklistUntil[slot] = now + AiConfig.CLIMB_BLACKLIST_SEC
  end
  local nx = portal and portal.normalX or 0.0
  local nz = portal and portal.normalZ or 1.0
  aiState.climbBackoffDirX = -nx
  aiState.climbBackoffDirZ = -nz
  aiState.climbBackoffUntil = now + AiConfig.CLIMB_BACKOFF_SEC
  aiState.climbPhase = CLIMB_PHASE.IDLE
  aiState.climbSlot = 0
  aiState.climbPortal = nil
  aiState.climbGateOpen = false
  aiState.climbEngageStartTime = 0.0
  aiState.climbSeg2Jumped = false
end

local function compute_wall_dir(portal, widthIsX, targetLateral, lateral, latGain, maxLat)
  local latAdjust = clamp((targetLateral - lateral) * latGain, -maxLat, maxLat)
  if widthIsX then
    return latAdjust, portal.normalZ
  end
  return portal.normalX, latAdjust
end

---不占 16/tick 思考配额的每帧轻量攀爬四拍续推与熔断退开步进（零表分配，LOD2 在途个体亦靠此平滑收口）。
local function step_climb_continuation(botSnap, aiState, now)
  if not botSnap or not aiState then
    return nil
  end
  local tNow = now or 0.0
  aiState._lastClimbStepNow = tNow
  local bot = botSnap.player
  local out = aiState.climbContOut
  out.castItem = false
  out.castDirX = 0.0
  out.castDirZ = 0.0

  if not bot or not StateMatrix.is_alive(bot) or StateMatrix.is_stunned(bot, tNow) then
    abort_climb(aiState)
    return write_climb_move(out, 0.0, 0.0, false, false)
  end

  if (aiState.climbBackoffUntil or 0.0) > tNow then
    aiState.climbGateOpen = false
    return write_climb_move(out, aiState.climbBackoffDirX or 0.0, aiState.climbBackoffDirZ or -1.0, false, false)
  end

  local phase = aiState.climbPhase or CLIMB_PHASE.IDLE
  local portal = aiState.climbPortal
  if phase == CLIMB_PHASE.IDLE or not portal then
    abort_climb(aiState)
    return nil
  end

  local sx, sy, sz = botSnap.x, botSnap.y or 0.0, botSnap.z
  local rBody = botSnap.bodyRadius or (bot.stats and bot.stats.bodyRadius) or Config.BODY_RADIUS
  local appX, appZ, topX, topZ = SpatialTopology.compute_climb_waypoints(portal, aiState.laneBias, rBody)

  local widthIsX = (portal.widthAxis == "x")
  local inward = widthIsX and portal.normalZ or portal.normalX
  local along = widthIsX and sz or sx
  local lateral = widthIsX and sx or sz
  local targetLateral = widthIsX and appX or appZ
  local distToOuter = (portal.outerCoord - along) * inward
  local depthOnStep = -distToOuter
  local inwardPastWall2 = (along - portal.wall2Coord) * inward

  if ((distToOuter >= -0.20 and distToOuter <= 2.5 and abs(lateral - targetLateral) <= 3.5) or aiState.climbGateOpen)
    and (aiState.climbEngageStartTime or 0.0) <= 0.0
  then
    aiState.climbEngageStartTime = tNow
  end

  -- 单次攀爬总耗时 4.2s 超时熔断
  if (aiState.climbEngageStartTime or 0.0) > 0.0
    and (tNow - aiState.climbEngageStartTime) > AiConfig.CLIMB_TOTAL_TIMEOUT_SEC
  then
    if phase == CLIMB_PHASE.TOP_OUT and sy >= (portal.topY - 0.05) and inwardPastWall2 >= 0.10 then
      abort_climb(aiState)
      return write_climb_move(out, topX - sx, topZ - sz, false, false)
    end
    trigger_climb_meltdown(aiState, portal, tNow)
    return write_climb_move(out, aiState.climbBackoffDirX, aiState.climbBackoffDirZ, false, false)
  end

  -- 第 1 拍：Approach（远端门控关闭分道接近，<= 1.4m 且对准内法线时开启门控触壁）
  if phase == CLIMB_PHASE.APPROACH then
    if sy >= (portal.baseY + AiConfig.CLIMB_SEG1_DONE_GAIN) and distToOuter <= 0.85 then
      phase = CLIMB_PHASE.CLIMB_SEG2
      aiState.climbPhase = phase
      aiState.climbGateOpen = true
      aiState.climbSegEnterTime = tNow
      aiState.climbSegBaseY = sy
      aiState.climbProgressCheckTime = tNow
      aiState.climbProgressRefY = sy
      aiState.climbSeg2Jumped = false
    else
      local inUsable = (lateral >= portal.usableMinLateral + 0.25) and (lateral <= portal.usableMaxLateral - 0.25)
      local laneAligned = (abs(lateral - targetLateral) <= 1.85) or (distToOuter <= 0.45)
      local nearWall = (distToOuter <= AiConfig.CLIMB_GATE_OPEN_DIST) and (distToOuter >= -0.06)

      if nearWall and inUsable and laneAligned then
        if not aiState.climbGateOpen then
          aiState.climbGateOpen = true
          if (aiState.climbEngageStartTime or 0.0) <= 0.0 then
            aiState.climbEngageStartTime = tNow
          end
          aiState.climbSegEnterTime = tNow
          aiState.climbSegBaseY = sy
          aiState.climbProgressCheckTime = tNow
          aiState.climbProgressRefY = sy
        end

        if sy >= (portal.baseY + 0.12) then
          phase = CLIMB_PHASE.CLIMB_SEG1
          aiState.climbPhase = phase
          aiState.climbSegEnterTime = tNow
          aiState.climbSegBaseY = portal.baseY
          aiState.climbProgressCheckTime = tNow
          aiState.climbProgressRefY = sy
        else
          if (tNow - (aiState.climbSegEnterTime or tNow)) > AiConfig.CLIMB_SEG_TIMEOUT_SEC
            and (sy - (aiState.climbSegBaseY or sy)) < AiConfig.CLIMB_SEG_MIN_RISE
          then
            trigger_climb_meltdown(aiState, portal, tNow)
            return write_climb_move(out, aiState.climbBackoffDirX, aiState.climbBackoffDirZ, false, false)
          end
          local dx, dz = compute_wall_dir(portal, widthIsX, targetLateral, lateral, 0.85, 0.42)
          return write_climb_move(out, dx, dz, false, true)
        end
      else
        aiState.climbGateOpen = false
        local goalAppX, goalAppZ = appX, appZ
        if distToOuter < 0.20 then
          local flankPad = rBody + 0.55
          local flankLat = nil
          if lateral < portal.minLateral then
            flankLat = portal.minLateral - flankPad
          elseif lateral > portal.maxLateral then
            flankLat = portal.maxLateral + flankPad
          end
          if flankLat ~= nil then
            if widthIsX then
              goalAppX = flankLat
            else
              goalAppZ = flankLat
            end
          end
        end
        local adx = appX - sx
        local adz = appZ - sz
        local curDist = sqrt(adx * adx + adz * adz)
        if (tNow - (aiState.climbProgressCheckTime or tNow)) > AiConfig.CLIMB_SEG_TIMEOUT_SEC then
          local refDist = aiState.climbProgressRefDist or curDist
          if (refDist - curDist) < AiConfig.CLIMB_APPROACH_MIN_ADVANCE then
            trigger_climb_meltdown(aiState, portal, tNow)
            return write_climb_move(out, aiState.climbBackoffDirX, aiState.climbBackoffDirZ, false, false)
          end
          aiState.climbProgressCheckTime = tNow
          aiState.climbProgressRefDist = curDist
        end
        return write_climb_move(out, goalAppX - sx, goalAppZ - sz, false, false)
      end
    end
  end

  -- 第 2 拍：ClimbSeg1（一段贴壁抬升 +1.8m，升过 +1.65m 转入二段踏台跨越）
  if phase == CLIMB_PHASE.CLIMB_SEG1 then
    if distToOuter > (AiConfig.CLIMB_GATE_OPEN_DIST + 0.55) then
      aiState.climbPhase = CLIMB_PHASE.APPROACH
      aiState.climbGateOpen = false
      return write_climb_move(out, appX - sx, appZ - sz, false, false)
    end
    aiState.climbGateOpen = true
    if sy >= (portal.baseY + AiConfig.CLIMB_SEG1_DONE_GAIN) and distToOuter <= 0.85 then
      phase = CLIMB_PHASE.CLIMB_SEG2
      aiState.climbPhase = phase
      aiState.climbSegEnterTime = tNow
      aiState.climbSegBaseY = sy
      aiState.climbProgressCheckTime = tNow
      aiState.climbProgressRefY = sy
      aiState.climbSeg2Jumped = false
    else
      if (tNow - (aiState.climbSegEnterTime or tNow)) > AiConfig.CLIMB_SEG_TIMEOUT_SEC
        and (sy - (aiState.climbSegBaseY or sy)) < AiConfig.CLIMB_SEG_MIN_RISE
      then
        trigger_climb_meltdown(aiState, portal, tNow)
        return write_climb_move(out, aiState.climbBackoffDirX, aiState.climbBackoffDirZ, false, false)
      end
      if (tNow - (aiState.climbProgressCheckTime or tNow)) > AiConfig.CLIMB_SEG_TIMEOUT_SEC then
        if (sy - (aiState.climbProgressRefY or sy)) < AiConfig.CLIMB_SEG_MIN_RISE then
          trigger_climb_meltdown(aiState, portal, tNow)
          return write_climb_move(out, aiState.climbBackoffDirX, aiState.climbBackoffDirZ, false, false)
        end
        aiState.climbProgressCheckTime = tNow
        aiState.climbProgressRefY = sy
      end
      local dx, dz = compute_wall_dir(portal, widthIsX, targetLateral, lateral, 0.35, 0.25)
      return write_climb_move(out, dx, dz, false, true)
    end
  end

  -- 第 3 拍：ClimbSeg2（跨越 3.0m 踏台，近二段上壁未自动挂壁时触发一次补跳，差顶台 <= 0.25m 进入 TopOut）
  if phase == CLIMB_PHASE.CLIMB_SEG2 then
    if sy < (portal.baseY + 0.45) or distToOuter > 1.25 then
      aiState.climbPhase = CLIMB_PHASE.APPROACH
      aiState.climbGateOpen = (distToOuter <= AiConfig.CLIMB_GATE_OPEN_DIST) and (distToOuter >= -0.06)
      aiState.climbSegEnterTime = tNow
      aiState.climbSegBaseY = sy
      local dx, dz = compute_wall_dir(portal, widthIsX, targetLateral, lateral, 0.65, 0.35)
      return write_climb_move(out, dx, dz, false, aiState.climbGateOpen)
    end

    if (portal.topY - sy) <= AiConfig.CLIMB_TOP_OUT_REMAIN then
      phase = CLIMB_PHASE.TOP_OUT
      aiState.climbPhase = phase
      aiState.climbSegEnterTime = tNow
      aiState.climbSegBaseY = sy
    else
      aiState.climbGateOpen = true
      local wantJump = false
      if (not aiState.climbSeg2Jumped)
        and depthOnStep >= AiConfig.CLIMB_SEG2_JUMP_DEPTH
        and sy <= (portal.stepY + 0.15)
      then
        wantJump = true
        aiState.climbSeg2Jumped = true
      end

      local effectiveGain = (inwardPastWall2 >= -0.15) and (sy - (aiState.climbSegBaseY or sy)) or 0.0
      if (tNow - (aiState.climbSegEnterTime or tNow)) > AiConfig.CLIMB_SEG_TIMEOUT_SEC
        and effectiveGain < AiConfig.CLIMB_SEG_MIN_RISE
      then
        trigger_climb_meltdown(aiState, portal, tNow)
        return write_climb_move(out, aiState.climbBackoffDirX, aiState.climbBackoffDirZ, false, false)
      end

      local dx, dz = compute_wall_dir(portal, widthIsX, targetLateral, lateral, 0.50, 0.35)
      return write_climb_move(out, dx, dz, wantJump, true)
    end
  end

  -- 第 4 拍：TopOut（越过顶台边缘稳定入台后立即将门控切回 false，并继续向台内推进 >= 1.15m 后回 Idle）
  if phase == CLIMB_PHASE.TOP_OUT then
    local overLip = (sy >= (portal.topY - 0.05)) and (inwardPastWall2 >= 0.05)
    if overLip then
      aiState.climbGateOpen = false
      if inwardPastWall2 >= AiConfig.CLIMB_TOP_OUT_INWARD_MIN
        and SpatialTopology.is_point_supported(sx, portal.topY, sz, 0.45)
      then
        aiState.climbPhase = CLIMB_PHASE.IDLE
        aiState.climbSlot = 0
        aiState.climbPortal = nil
        aiState.climbEngageStartTime = 0.0
        aiState.climbSeg2Jumped = false
      end
      return write_climb_move(out, topX - sx, topZ - sz, false, false)
    end

    if sy < (portal.topY - 0.60) then
      aiState.climbPhase = CLIMB_PHASE.CLIMB_SEG2
      aiState.climbGateOpen = true
      aiState.climbSegEnterTime = tNow
      aiState.climbSegBaseY = sy
      local dx, dz = compute_wall_dir(portal, widthIsX, targetLateral, lateral, 0.50, 0.35)
      return write_climb_move(out, dx, dz, false, true)
    end

    if (tNow - (aiState.climbSegEnterTime or tNow)) > AiConfig.CLIMB_SEG_TIMEOUT_SEC then
      trigger_climb_meltdown(aiState, portal, tNow)
      return write_climb_move(out, aiState.climbBackoffDirX, aiState.climbBackoffDirZ, false, false)
    end

    aiState.climbGateOpen = true
    local dx, dz = compute_wall_dir(portal, widthIsX, targetLateral, lateral, 0.40, 0.30)
    return write_climb_move(out, dx, dz, false, true)
  end

  abort_climb(aiState)
  return nil
end

---不占 16/tick 思考配额的每帧轻量跨断隙对准与跳滚飞跃续推（零表分配，含 LOD2 在途个体平滑着陆收口）。
local function step_gap_continuation(botSnap, aiState, now)
  if not botSnap or not aiState then
    return nil
  end
  local tNow = now or 0.0
  aiState._lastGapStepNow = tNow
  local bot = botSnap.player
  local out = aiState.climbContOut
  out.castItem = false
  out.castDirX = 0.0
  out.castDirZ = 0.0

  if not bot or not StateMatrix.is_alive(bot) or StateMatrix.is_stunned(bot, tNow) then
    abort_gap(aiState)
    return write_climb_move(out, 0.0, 0.0, false, false, false)
  end

  local phase = aiState.gapPhase or GAP_PHASE.IDLE
  local portal = aiState.gapPortal
  if phase == GAP_PHASE.IDLE or not portal then
    abort_gap(aiState)
    return nil
  end

  local sx, sy, sz = botSnap.x, botSnap.y or 0.0, botSnap.z
  local distToEdge, latOffset, pastTarget, halfUsable =
    SpatialTopology.evaluate_gap_portal_progress(portal, sx, sy, sz)
  local usableCenter = (portal.usableMinLateral + portal.usableMaxLateral) * 0.5
  local latTol = max(0.30, min(1.45, halfUsable))

  if portal.gapKind == "gap_narrow" then
    if phase == GAP_PHASE.APPROACH then
      if sy < (portal.y - 0.55) or (tNow - (aiState.gapEnterTime or tNow)) > 4.2 then
        abort_gap(aiState)
        return nil
      end
      if abs(latOffset) > latTol then
        aiState.gapWindowActive = false
        local safeInward = 1.15
        local goalX, goalZ
        if portal.widthAxis == "x" then
          goalX = usableCenter
          goalZ = portal.edgeCoord - portal.normalZ * safeInward
        else
          goalX = portal.edgeCoord - portal.normalX * safeInward
          goalZ = usableCenter
        end
        return write_climb_move(out, goalX - sx, goalZ - sz, false, false, false)
      end

      aiState.gapWindowActive = (distToEdge <= 2.2)
      local dirX, dirZ
      if portal.widthAxis == "x" then
        dirX = clamp(-latOffset * 0.45, -0.25, 0.25)
        dirZ = portal.normalZ
      else
        dirX = portal.normalX
        dirZ = clamp(-latOffset * 0.45, -0.25, 0.25)
      end

      if distToEdge <= SpatialTopology.NARROW_GAP_TAKEOFF_MAX_DIST
        and distToEdge >= -0.05
        and sy >= (portal.y - 0.15)
      then
        aiState.gapPhase = GAP_PHASE.LEAPING
        aiState.gapEnterTime = tNow
        return write_climb_move(out, dirX, dirZ, true, false, true)
      end
      return write_climb_move(out, dirX, dirZ, false, false, false)
    elseif phase == GAP_PHASE.LEAPING then
      aiState.gapWindowActive = true
      if pastTarget >= 0.90
        and sy >= (portal.y - 0.10)
        and SpatialTopology.is_point_supported(sx, portal.y, sz, 0.40)
      then
        abort_gap(aiState)
        return write_climb_move(out, portal.landingX - sx, portal.landingZ - sz, false, false, false)
      end
      if sy < (portal.y - 1.25) or (tNow - (aiState.gapEnterTime or tNow)) > AiConfig.NARROW_GAP_TIMEOUT_SEC then
        abort_gap(aiState)
        return nil
      end
      return write_climb_move(out, portal.landingX - sx, portal.landingZ - sz, false, false, false)
    end
  elseif portal.gapKind == "gap_wide" then
    -- 先检查是否已通过传送符成功跃达对岸台面
    if pastTarget >= 0.35
      and sy >= (portal.y - 0.15)
      and SpatialTopology.is_point_supported(sx, portal.y, sz, 0.35)
    then
      abort_gap(aiState)
      return write_climb_move(out, portal.landingX - sx, portal.landingZ - sz, false, false, false)
    end
    -- 若抵达对岸前失去传送符（被消耗或失效）、高度异常或超时，立即安全中止并向台内撤退一步防惯性坠崖
    if bot.heldItem ~= HELD_ITEM.TELEPORT
      or sy < (portal.y - 0.55)
      or (tNow - (aiState.gapEnterTime or tNow)) > AiConfig.WIDE_GAP_TIMEOUT_SEC
    then
      abort_gap(aiState)
      return write_climb_move(out, -portal.normalX, -portal.normalZ, false, false, false)
    end
    if abs(latOffset) > latTol then
      aiState.gapWindowActive = false
      local safeInward = 1.05
      local goalX, goalZ
      if portal.widthAxis == "x" then
        goalX = usableCenter
        goalZ = portal.edgeCoord - portal.normalZ * safeInward
      else
        goalX = portal.edgeCoord - portal.normalX * safeInward
        goalZ = usableCenter
      end
      return write_climb_move(out, goalX - sx, goalZ - sz, false, false, false)
    end

    aiState.gapWindowActive = (distToEdge <= 2.2)
    -- 锚定黄金起跳窗口 [0.4m, 1.5m] 中心带 (0.65m ~ 0.95m)，等待紧邻思考帧触发定向 10.0m 传送符，绝不越过台缘
    local forwardSign = (distToEdge < 0.65) and -1.0 or 1.0
    local dirX, dirZ
    if portal.widthAxis == "x" then
      dirX = clamp(-latOffset * 0.45, -0.25, 0.25)
      dirZ = portal.normalZ * forwardSign
    else
      dirX = portal.normalX * forwardSign
      dirZ = clamp(-latOffset * 0.45, -0.25, 0.25)
    end
    return write_climb_move(out, dirX, dirZ, false, false, false)
  end

  abort_gap(aiState)
  return nil
end

local function sample_roam_goal_3d(rng, tier)
  local safe = SpatialTopology.SAFE_HALF_EXTENT
  local l2Prob = (tier and tier.roamL2Prob) or 0.0
  local l1Prob = (tier and tier.roamL1Prob) or 0.0
  local layerRoll = rng.nextFloat()
  if l2Prob > 0.0 and layerRoll < l2Prob then
    local pool = AiConfig.ROAM_HIGH_ANCHORS.L2
    local a = pool[rng.nextInt(1, #pool)]
    local jit = a.jitter or 1.5
    local rx = a.x + (rng.nextFloat() * 2.0 - 1.0) * jit
    local rz = a.z + (rng.nextFloat() * 2.0 - 1.0) * jit
    local cx, cz = SpatialTopology.clamp_to_floor_support(rx, SpatialTopology.L2_Y, rz, 1.4)
    return cx, SpatialTopology.L2_Y, cz
  elseif (l2Prob + l1Prob) > 0.0 and layerRoll < (l2Prob + l1Prob) then
    local pool = AiConfig.ROAM_HIGH_ANCHORS.L1
    local a = pool[rng.nextInt(1, #pool)]
    local jit = a.jitter or 2.0
    local rx = a.x + (rng.nextFloat() * 2.0 - 1.0) * jit
    local rz = a.z + (rng.nextFloat() * 2.0 - 1.0) * jit
    local cx, cz = SpatialTopology.clamp_to_floor_support(rx, SpatialTopology.L1_Y, rz, 1.6)
    return cx, SpatialTopology.L1_Y, cz
  end

  local roll = rng.nextFloat()
  if roll < 0.52 then
    local rx, rz = SpatialTopology.sample_outer_ring_xz(rng.nextFloat(), rng.nextFloat())
    return clamp(rx, -safe, safe), SpatialTopology.L0_Y, clamp(rz, -safe, safe)
  elseif roll < 0.90 then
    local cx, cz = SpatialTopology.sample_cross_corridor_xz(
      rng.nextFloat(),
      rng.nextFloat(),
      rng.nextFloat(),
      rng.nextFloat()
    )
    return clamp(cx, -safe, safe), SpatialTopology.L0_Y, clamp(cz, -safe, safe)
  else
    local entries = AiConfig.RAMP_ENTRIES
    local idx = rng.nextInt(1, #entries)
    local anchor = entries[idx]
    local jx = (rng.nextFloat() * 2.0 - 1.0) * 4.0
    local jz = (rng.nextFloat() * 2.0 - 1.0) * 4.0
    return clamp(anchor.x + jx, -safe, safe), SpatialTopology.L0_Y, clamp(anchor.z + jz, -safe, safe)
  end
end

local function ensure_roam_goal_3d(aiState, sx, sy, sz, tier, tNow, rng)
  local dx = (aiState.roamX or 0.0) - sx
  local dz = (aiState.roamZ or 0.0) - sz
  local dy = abs((aiState.roamY or 0.0) - (sy or 0.0))
  local reachSq = AiConfig.ROAM_REACH_DIST * AiConfig.ROAM_REACH_DIST
  local expired = (aiState.roamExpireAt or 0.0) <= tNow
  local reached = (dy <= Config.MAX_HEIGHT_DIFF) and ((dx * dx + dz * dz) <= reachSq)
  if expired or reached then
    if rng then
      local pickedX, pickedY, pickedZ = 0.0, 0.0, -35.0
      for _ = 1, 6 do
        local cx, cy, cz = sample_roam_goal_3d(rng, tier)
        if not SpatialTopology.is_point_blocked(cx, cy, cz, 1.5) then
          pickedX, pickedY, pickedZ = cx, cy, cz
          break
        end
      end
      aiState.roamX = pickedX
      aiState.roamY = pickedY
      aiState.roamZ = pickedZ
    else
      aiState.roamX = 0.0
      aiState.roamY = 0.0
      aiState.roamZ = -35.0
    end
    aiState.roamExpireAt = tNow + AiConfig.ROAM_TIMEOUT_SEC
  end
  return aiState.roamX, aiState.roamY or 0.0, aiState.roamZ
end

local function extract_intent_goal_3d(activeIntent, perception, aiState, tier, tNow, rng)
  if activeIntent == INTENT.FARM_ICE and perception.bestIce ~= nil then
    return perception.bestIceX, perception.bestIceY or 0.0, perception.bestIceZ, true
  elseif activeIntent == INTENT.LOOT_DROP and perception.bestDrop ~= nil then
    return perception.bestDropX, perception.bestDropY or 0.0, perception.bestDropZ, true
  elseif activeIntent == INTENT.ENGAGE and perception.bestTarget ~= nil then
    local t = perception.bestTarget
    return t.x, t.y or 0.0, t.z, true
  elseif activeIntent == INTENT.HUNT_LEADER and perception.leaderValid == true then
    return perception.leaderX, perception.leaderY or 0.0, perception.leaderZ, true
  elseif activeIntent == INTENT.ROAM and aiState ~= nil then
    local rx, ry, rz = ensure_roam_goal_3d(
      aiState, perception.selfX or 0.0, perception.selfY or 0.0, perception.selfZ or 0.0, tier, tNow, rng
    )
    return rx, ry, rz, true
  end
  return 0.0, 0.0, 0.0, false
end

local function apply_drop_portal_routing(aiState, fromPlat, sx, sy, sz, portal, tNow)
  local wx, wz, isDetour = SpatialTopology.resolve_same_platform_waypoint(fromPlat, sx, sz, portal.entryX, portal.entryZ)
  if isDetour then
    aiState.navOverrideActive = true
    aiState.navSuppressNoise = true
    aiState.navTargetX = wx
    aiState.navTargetZ = wz
    return
  end

  local edx = portal.entryX - sx
  local edz = portal.entryZ - sz
  local distToEntry = sqrt(edx * edx + edz * edz)
  local lat = (portal.widthAxis == "x") and sx or sz
  local inGapCorridor = (lat >= (portal.minLateral + 0.80)) and (lat <= (portal.maxLateral - 0.80))

  if inGapCorridor and distToEntry <= AiConfig.DROP_ENTRY_COMMIT_DIST then
    aiState.dropWindowActive = true
    aiState.dropTargetPortal = portal
    aiState.dropWindowUntil = tNow + AiConfig.DROP_WINDOW_HOLD_SEC
    aiState.navOverrideActive = true
    aiState.navSuppressNoise = true
    aiState.navTargetX = portal.landingX
    aiState.navTargetZ = portal.landingZ
    return
  end

  aiState.navOverrideActive = true
  aiState.navSuppressNoise = true
  aiState.navTargetX = portal.entryX
  aiState.navTargetZ = portal.entryZ
end

local function update_cross_layer_routing(bot, botSnap, aiState, perception, activeIntent, tier, worldView, lod, tNow, rng)
  aiState.navOverrideActive = false
  aiState.navSuppressNoise = false
  aiState.dropWindowActive = false

  local sx, sy, sz = perception.selfX, perception.selfY or 0.0, perception.selfZ

  -- 若正处于已冲出跳落口切入走廊的下落过渡窗口，持续锚定台下安全落点直至着陆
  local activeDrop = aiState.dropTargetPortal
  if activeDrop ~= nil then
    local landY = activeDrop.landingY or 0.0
    if tNow < (aiState.dropWindowUntil or 0.0) and sy > (landY + 0.18) then
      aiState.dropWindowActive = true
      aiState.navOverrideActive = true
      aiState.navSuppressNoise = true
      aiState.navTargetX = activeDrop.landingX
      aiState.navTargetZ = activeDrop.landingZ
      return
    else
      aiState.dropTargetPortal = nil
      aiState.dropWindowUntil = 0.0
    end
  end

  local walkSpeed = perception.selfWalkSpeed or StateMatrix.effective_walk_speed(bot, tNow)
  local activeCounts = worldView and worldView.activeClimbersBySlot or nil
  local kind, portal, enX, enZ, exX, exZ
  local gx, gy, gz, hasGoal = 0.0, 0.0, 0.0, false

  if activeIntent == INTENT.FLEE and perception.escapeHopKind ~= nil and perception.escapePortal ~= nil then
    kind = perception.escapeHopKind
    portal = perception.escapePortal
    enX, enZ = perception.escapeEntryX, perception.escapeEntryZ
    exX, exZ = perception.escapeExitX, perception.escapeExitZ
    gx, gz = exX, exZ
    gy = (kind == "climb") and (portal.topY or SpatialTopology.L1_Y) or (portal.landingY or portal.lowY or 0.0)
    hasGoal = true
  else
    gx, gy, gz, hasGoal = extract_intent_goal_3d(activeIntent, perception, aiState, tier, tNow, rng)
  end
  if not hasGoal then
    return
  end

  -- 平地 L0 -> L0 同层移动 O(1) 快路径短路，免除平台矩形与门户遍历开销
  if kind == nil and sy < 0.10 and gy < 0.10 and aiState.committedRampPortal == nil then
    return
  end

  local fromPlat = perception.selfPlatformId or SpatialTopology.resolve_platform_id(sx, sy, sz)

  -- 若当前正踩在任意宽坡斜面上（尚未踏上坡顶或坡脚实心台面），必须先沿宽坡中轴走完斜坡，严禁半坡拐弯坠落
  if sy > 0.08 then
    local curRampY, curRamp = SpatialTopology.sample_ramp_y(sx, sy, sz, 0.42)
    if curRamp ~= nil and curRampY ~= nil and sy > (curRamp.lowY + 0.08) and sy < (curRamp.highY - 0.08) then
      local ascend = (gy >= (curRamp.lowY + curRamp.highY) * 0.5)
      if aiState.committedRampPortal == curRamp and aiState.committedRampToPlat ~= nil then
        ascend = (aiState.committedRampToPlat == curRamp.highPlatformId)
      end
      aiState.navOverrideActive = true
      aiState.navSuppressNoise = true
      aiState.navTargetX = ascend and curRamp.highAnchorX or curRamp.lowAnchorX
      aiState.navTargetZ = ascend and curRamp.highAnchorZ or curRamp.lowAnchorZ
      return
    end
  end

  if aiState.committedRampToPlat ~= nil and fromPlat == aiState.committedRampToPlat then
    aiState.committedRampPortal = nil
    aiState.committedRampToPlat = nil
    aiState.committedRampUntil = 0.0
  end

  -- 已因拥堵分流或拉黑选定宽坡路线时，在承诺窗口内保持沿该宽坡推进，避免半途折返横跳
  local committedRamp = aiState.committedRampPortal
  if kind == nil and committedRamp ~= nil and (aiState.committedRampUntil or 0.0) > tNow then
    local goalPlat = (gy < 3.0) and "plat_l0" or SpatialTopology.resolve_platform_id(gx, gy, gz)
    if fromPlat ~= goalPlat then
      if committedRamp.lowPlatformId == fromPlat and committedRamp.highPlatformId == aiState.committedRampToPlat then
        kind = "ramp"
        portal = committedRamp
        enX, enZ = committedRamp.lowAnchorX, committedRamp.lowAnchorZ
        exX, exZ = committedRamp.highAnchorX, committedRamp.highAnchorZ
      elseif committedRamp.highPlatformId == fromPlat and committedRamp.lowPlatformId == aiState.committedRampToPlat then
        kind = "ramp"
        portal = committedRamp
        enX, enZ = committedRamp.highAnchorX, committedRamp.highAnchorZ
        exX, exZ = committedRamp.lowAnchorX, committedRamp.lowAnchorZ
      else
        aiState.committedRampPortal = nil
        aiState.committedRampToPlat = nil
        aiState.committedRampUntil = 0.0
      end
    end
  end

  -- 优先直接复用感知阶段已求出的最优首跳门户，免去二次跨层拓扑查询
  if kind == nil then
    local preKind, prePortal
    if activeIntent == INTENT.FARM_ICE then
      preKind, prePortal = perception.bestIceHopKind, perception.bestIceHopPortal
    elseif activeIntent == INTENT.LOOT_DROP then
      preKind, prePortal = perception.bestDropHopKind, perception.bestDropHopPortal
    elseif activeIntent == INTENT.ENGAGE and perception.bestTarget ~= nil then
      preKind, prePortal = perception.bestTarget.hopKind, perception.bestTarget.hopPortal
    elseif activeIntent == INTENT.HUNT_LEADER and perception.leaderValid == true then
      preKind, prePortal = perception.leaderHopKind, perception.leaderHopPortal
    end
    if preKind == "same" then
      kind = "same"
      enX, enZ, exX, exZ = gx, gz, gx, gz
    elseif preKind ~= nil and prePortal ~= nil then
      kind = preKind
      portal = prePortal
      if preKind == "ramp" then
        if prePortal.lowPlatformId == fromPlat then
          enX, enZ = prePortal.lowAnchorX, prePortal.lowAnchorZ
          exX, exZ = prePortal.highAnchorX, prePortal.highAnchorZ
        else
          enX, enZ = prePortal.highAnchorX, prePortal.highAnchorZ
          exX, exZ = prePortal.lowAnchorX, prePortal.lowAnchorZ
        end
      elseif preKind == "climb" then
        enX, enZ = prePortal.entryX, prePortal.entryZ
        exX, exZ = prePortal.topAnchorX, prePortal.topAnchorZ
      else
        enX, enZ = prePortal.entryX, prePortal.entryZ
        exX, exZ = prePortal.landingX, prePortal.landingZ
      end
    end
  end

  if kind == nil then
    kind, portal, enX, enZ, exX, exZ = SpatialTopology.query_cross_layer_next_hop(
      sx, sy, sz,
      gx, gy, gz,
      activeCounts,
      aiState.climbBlacklistUntil,
      tNow,
      walkSpeed,
      AiConfig.CLIMB_CONGESTION_THRESHOLD,
      AiConfig.CLIMB_CONGESTION_PENALTY_SEC,
      tier and tier.climbExtraCostSec or 0.0,
      perception.allowNarrowGap,
      perception.allowWideGap
    )
  end
  if kind == nil then
    return
  end

  if kind == "same" then
    local wx, wz, isDetour = SpatialTopology.resolve_same_platform_waypoint(fromPlat, sx, sz, gx, gz)
    if isDetour then
      aiState.navOverrideActive = true
      aiState.navSuppressNoise = (fromPlat ~= "plat_l0")
      aiState.navTargetX = wx
      aiState.navTargetZ = wz
    elseif fromPlat == "plat_main_l1" and abs(sx) <= 3.2 and abs(sz) < 18.2 then
      -- 位于 L1 二层南北窄连廊内时抑制随机偏航噪声，防止蹭落天井
      aiState.navSuppressNoise = true
    end
    return
  end

  if kind == "drop" and portal ~= nil then
    apply_drop_portal_routing(aiState, fromPlat, sx, sy, sz, portal, tNow)
    return
  end

  if kind == "ramp" and portal ~= nil then
    local goingUp = (portal.lowPlatformId == fromPlat)
    local nextPlat = goingUp and portal.highPlatformId or portal.lowPlatformId
    aiState.committedRampPortal = portal
    aiState.committedRampToPlat = nextPlat
    aiState.committedRampUntil = tNow + 14.0
    local ry = SpatialTopology.sample_ramp_y(sx, sy, sz, 0.42)
    local dEnSq = (enX - sx) * (enX - sx) + (enZ - sz) * (enZ - sz)
    local trulyOnRamp = false
    if ry ~= nil then
      if goingUp then
        trulyOnRamp = (sy >= portal.lowY + 0.12) or (dEnSq <= 3.24)
      else
        trulyOnRamp = (sy <= portal.highY - 0.12) or (dEnSq <= 3.24)
      end
    end
    if trulyOnRamp or dEnSq <= 2.25 then
      aiState.navOverrideActive = true
      aiState.navSuppressNoise = true
      aiState.navTargetX = exX
      aiState.navTargetZ = exZ
      return
    end
    local wx, wz, isDetour = SpatialTopology.resolve_same_platform_waypoint(fromPlat, sx, sz, enX, enZ)
    aiState.navOverrideActive = true
    aiState.navSuppressNoise = isDetour or (fromPlat ~= "plat_l0")
    aiState.navTargetX = wx
    aiState.navTargetZ = wz
    return
  end

  if kind == "climb" and portal ~= nil then
    -- LOD2 (> 130m) 远距个体禁止发起新的跨层攀爬承诺
    if lod >= 2 then
      return
    end
    -- 同层近身交战圈（<= 8.0m）内存在非保护对手贴身纠缠时，非逃生意图不背身发起新的攀爬墙承诺
    local pThreat = perception.primaryThreat
    if activeIntent ~= INTENT.FLEE
      and pThreat ~= nil
      and (not pThreat.protected)
      and ((pThreat.horizDist or pThreat.dist or 99.0) <= 8.0)
    then
      return
    end

    local rBody = botSnap.bodyRadius or (bot.stats and bot.stats.bodyRadius) or Config.BODY_RADIUS
    local laneBias = compute_lane_bias(aiState.uidSeq or 1, portal.slotIndex)
    local appX, appZ = SpatialTopology.compute_climb_waypoints(portal, laneBias, rBody)

    local wx, wz, isDetour = SpatialTopology.resolve_same_platform_waypoint(fromPlat, sx, sz, appX, appZ)
    if isDetour then
      aiState.navOverrideActive = true
      aiState.navSuppressNoise = (fromPlat ~= "plat_l0")
      aiState.navTargetX = wx
      aiState.navTargetZ = wz
      return
    end

    local adx = appX - sx
    local adz = appZ - sz
    local distToApp = sqrt(adx * adx + adz * adz)
    local hitStatic = SpatialTopology.raycast_obstacles_2d(sx, sz, appX, appZ, sy, rBody + 0.25, false)

    if (not hitStatic) and distToApp <= AiConfig.CLIMB_COMMIT_DIST then
      local slot = portal.slotIndex or 0
      aiState.climbPhase = CLIMB_PHASE.APPROACH
      aiState.climbSlot = slot
      aiState.climbPortal = portal
      aiState.climbGateOpen = false
      aiState.laneBias = laneBias
      aiState.climbEngageStartTime = 0.0
      aiState.climbSegEnterTime = tNow
      aiState.climbSegBaseY = sy
      aiState.climbProgressCheckTime = tNow
      aiState.climbProgressRefY = sy
      aiState.climbProgressRefDist = distToApp
      aiState.climbSeg2Jumped = false
      -- 当场登记本帧活跃在爬人数，使同帧后续决策的第 3 只个体即时感知 >= 2 人拥堵并改道
      if activeCounts and slot >= 1 and slot <= CLIMB_PORTAL_COUNT then
        activeCounts[slot] = (activeCounts[slot] or 0) + 1
      end
    else
      aiState.navOverrideActive = true
      aiState.navSuppressNoise = (fromPlat ~= "plat_l0")
      aiState.navTargetX = appX
      aiState.navTargetZ = appZ
    end
    return
  end

  if kind == "gap_narrow" and portal ~= nil then
    -- LOD2 (> 130m) 远距个体或不支持窄断隙跳滚的难度禁止发起新跨隙承诺
    if lod >= 2 or not (tier and tier.canNarrowGap) then
      return
    end
    local wx, wz, isDetour = SpatialTopology.resolve_same_platform_waypoint(fromPlat, sx, sz, enX, enZ)
    if isDetour then
      aiState.navOverrideActive = true
      aiState.navSuppressNoise = true
      aiState.navTargetX = wx
      aiState.navTargetZ = wz
      return
    end
    local edx = enX - sx
    local edz = enZ - sz
    local distToEntry = sqrt(edx * edx + edz * edz)
    if distToEntry <= AiConfig.GAP_COMMIT_DIST then
      aiState.gapPhase = GAP_PHASE.APPROACH
      aiState.gapPortal = portal
      aiState.gapEnterTime = tNow
      aiState.gapWindowActive = false
    else
      aiState.navOverrideActive = true
      aiState.navSuppressNoise = true
      aiState.navTargetX = enX
      aiState.navTargetZ = enZ
    end
    return
  end

  if kind == "gap_wide" and portal ~= nil then
    if lod >= 2 or not (tier and tier.canWideGapTeleport) or bot.heldItem ~= HELD_ITEM.TELEPORT then
      return
    end
    local wx, wz, isDetour = SpatialTopology.resolve_same_platform_waypoint(fromPlat, sx, sz, enX, enZ)
    if isDetour then
      aiState.navOverrideActive = true
      aiState.navSuppressNoise = true
      aiState.navTargetX = wx
      aiState.navTargetZ = wz
      return
    end
    local edx = enX - sx
    local edz = enZ - sz
    local distToEntry = sqrt(edx * edx + edz * edz)
    if distToEntry <= AiConfig.GAP_COMMIT_DIST then
      aiState.gapPhase = GAP_PHASE.APPROACH
      aiState.gapPortal = portal
      aiState.gapEnterTime = tNow
      aiState.gapWindowActive = false
    else
      aiState.navOverrideActive = true
      aiState.navSuppressNoise = true
      aiState.navTargetX = enX
      aiState.navTargetZ = enZ
    end
  end
end

function ArenaBotBrain.decide(botSnap, aiState, worldView, now, lodLevel, rng)
  local tNow = now or 0.0
  if not botSnap then
    abort_climb(aiState)
    return nil
  end
  if worldView == nil then
    if is_climb_managed(aiState, tNow) then
      return step_climb_continuation(botSnap, aiState, tNow)
    end
    if is_gap_managed(aiState) then
      return step_gap_continuation(botSnap, aiState, tNow)
    end
    return nil
  end
  local lod = lodLevel or 0
  local bot = botSnap.player
  local tier = TIERS[aiState.tier] or TIERS.standard
  local arch = ARCHETYPES[aiState.archetype] or ARCHETYPES.farmer
  local out = aiState.decisionOut

  -- 阶段 1：感知，向预分配缓冲写入只读感知快照（含 isWallClimbing 标记）
  local perception = AiPerception.perceive(botSnap, aiState, worldView, tNow, lod, aiState.perceptionBuf)

  if perception.selfStunned then
    abort_climb(aiState)
    out.intent = aiState.currentIntent
    out.moveX = 0.0
    out.moveZ = 0.0
    out.stop = true
    out.wantJump = false
    out.wantRoll = false
    out.climbEnabled = false
    out.castItem = false
    out.castDirX = 0.0
    out.castDirZ = 0.0
    aiState.lastThinkTime = tNow
    return out
  end

  -- 阶段 2：意图打分（纯函数）与协调入口滞回状态机
  local scores = AiIntentScorer.score(bot, perception, arch, aiState.scoresBuf)

  local curIntent = aiState.currentIntent or INTENT.ROAM
  local fleeScore = scores[INTENT.FLEE] or 0.0
  local emergencyFlee = (fleeScore >= 0.75)
    or ((perception.selfAliveBlades or 0) == 0 and fleeScore > 0.0)
  local protectedLocked = perception.protectedLocked == true
  local protectedForceBreak = protectedLocked
    and (curIntent == INTENT.ENGAGE or curIntent == INTENT.HUNT_LEADER)
  local holdExpired = (tNow - (aiState.intentStartTime or 0.0)) >= AiConfig.INTENT_MIN_HOLD_SEC

  -- 濒死反向逃生可强制中止迎向威胁的攀爬承诺；但若个体正朝背离威胁的攀爬墙上台逃生则予以保护
  if emergencyFlee and (aiState.climbPhase or 0) ~= CLIMB_PHASE.IDLE and aiState.climbPortal ~= nil then
    local threat = perception.primaryThreat
    if threat ~= nil then
      local p = aiState.climbPortal
      local threatInClimbDir = (threat.x - perception.selfX) * p.normalX + (threat.z - perception.selfZ) * p.normalZ
      local isClimbingToFlee = (curIntent == INTENT.FLEE)
      if isClimbingToFlee then
        if threatInClimbDir > 0.35 then
          abort_climb(aiState)
        end
      elseif threatInClimbDir > -1.0 or (perception.selfHpRatio or 1.0) <= 0.30 then
        abort_climb(aiState)
      end
    end
  end

  local bestIntent = INTENT.ROAM
  local bestScore = -1.0
  for i = 1, INTENT_ORDER_LEN do
    local intent = INTENT_ORDER[i]
    local s = scores[intent] or 0.0
    if intent == curIntent and s > 0.0 and not emergencyFlee and not protectedForceBreak then
      s = s + AiConfig.HYSTERESIS_BONUS
    end
    if s > bestScore then
      bestScore = s
      bestIntent = intent
    end
  end

  local curRawScore = scores[curIntent] or 0.0
  -- 若角色尚未真正贴壁上墙（处于远端 APPROACH 未开门控，或已被击退/复位至外墙门控范围之外），
  -- 当原意图已失效（如无敌威胁解除或目标消失）或同层近身对手贴脸纠缠（非逃生意图）时，立即中止攀爬承诺
  if (aiState.climbPhase or 0) ~= CLIMB_PHASE.IDLE and aiState.climbPortal ~= nil then
    local cp = aiState.climbPortal
    local widthIsX = (cp.widthAxis == "x")
    local inward = widthIsX and cp.normalZ or cp.normalX
    local along = widthIsX and (perception.selfZ or 0.0) or (perception.selfX or 0.0)
    local distToOuter = (cp.outerCoord - along) * inward
    local detachedFromWall = ((aiState.climbPhase == CLIMB_PHASE.APPROACH) and (not aiState.climbGateOpen))
      or (distToOuter > (AiConfig.CLIMB_GATE_OPEN_DIST + 0.35))
    if detachedFromWall then
      local pThreat = perception.primaryThreat
      local meleeEntangled = (curIntent ~= INTENT.FLEE)
        and (pThreat ~= nil)
        and (not pThreat.protected)
        and ((pThreat.horizDist or pThreat.dist or 99.0) <= 6.5)
      if curRawScore <= 0.0 or meleeEntangled then
        abort_climb(aiState)
      end
    end
  end
  -- 尚未跃出悬崖的跨隙 APPROACH 阶段，若原意图已失效、触发紧急逃生，或宽断隙途中失去传送符，立即释放跨隙承诺并当帧重选路
  if (aiState.gapPhase or 0) == GAP_PHASE.APPROACH then
    local gp = aiState.gapPortal
    local lostWideTeleport = (gp ~= nil and gp.gapKind == "gap_wide" and bot.heldItem ~= HELD_ITEM.TELEPORT)
    if emergencyFlee or curRawScore <= 0.0 or lostWideTeleport then
      abort_gap(aiState)
    end
  end
  -- 攀爬执行态或跨隙飞跃态期间锁定跨层意图承诺，避免半壁/半空被普通意图切换打断
  local climbLocked = (aiState.climbPhase or 0) ~= CLIMB_PHASE.IDLE
    or (aiState.gapPhase or 0) ~= GAP_PHASE.IDLE
  if (not climbLocked) and bestIntent ~= curIntent then
    if emergencyFlee or protectedForceBreak or curRawScore <= 0.0 or holdExpired then
      aiState.currentIntent = bestIntent
      aiState.intentStartTime = tNow
      aiState.pendingIntent = nil
      aiState.pendingSince = 0.0
    else
      if aiState.pendingIntent ~= bestIntent then
        aiState.pendingIntent = bestIntent
        aiState.pendingSince = tNow
      end
    end
  elseif not climbLocked then
    aiState.pendingIntent = nil
    aiState.pendingSince = 0.0
  end

  local activeIntent = aiState.currentIntent

  -- 阶段 2.5：若尚未处于攀爬/跨隙锁定态，解析跨层下一跳（攀爬墙/宽坡/跳落口/窄宽断隙/同台绕天井）
  if not is_climb_managed(aiState, tNow) and not is_gap_managed(aiState) then
    update_cross_layer_routing(bot, botSnap, aiState, perception, activeIntent, tier, worldView, lod, tNow, rng)
  end

  -- 刷新 isWallClimbing 只读标记（防止本帧刚进入攀爬段或切换段）
  local curPhase = aiState.climbPhase or CLIMB_PHASE.IDLE
  perception.isWallClimbing = (curPhase == CLIMB_PHASE.CLIMB_SEG1 or curPhase == CLIMB_PHASE.CLIMB_SEG2)

  -- 阶段 3：四拍攀爬 / 跨断隙微操执行态接管或常规 12 槽转向
  local moveX, moveZ, stopMove, wantJump, wantRoll, climbEnabled
  if is_climb_managed(aiState, tNow) then
    local cont = (aiState._lastClimbStepNow == tNow)
      and aiState.climbContOut
      or step_climb_continuation(botSnap, aiState, tNow)
    if cont then
      moveX = cont.moveX
      moveZ = cont.moveZ
      stopMove = cont.stop
      wantJump = cont.wantJump
      wantRoll = cont.wantRoll == true
      climbEnabled = cont.climbEnabled
      curPhase = aiState.climbPhase or CLIMB_PHASE.IDLE
      perception.isWallClimbing = (curPhase == CLIMB_PHASE.CLIMB_SEG1 or curPhase == CLIMB_PHASE.CLIMB_SEG2)
    end
  elseif is_gap_managed(aiState) then
    local cont = (aiState._lastGapStepNow == tNow)
      and aiState.climbContOut
      or step_gap_continuation(botSnap, aiState, tNow)
    if cont then
      moveX = cont.moveX
      moveZ = cont.moveZ
      stopMove = cont.stop
      wantJump = cont.wantJump
      wantRoll = cont.wantRoll == true
      climbEnabled = false
    end
  end

  if moveX == nil then
    local move = AiSteering.compute(
      bot, activeIntent, perception, aiState, tier, lod, rng, tNow, aiState.steerBuf, aiState.moveOut
    )
    moveX = move.moveX
    moveZ = move.moveZ
    stopMove = move.stop
    wantJump = move.wantJump
    wantRoll = move.wantRoll == true
    climbEnabled = false
  end

  -- 阶段 4：道具施法策略（挂墙期间禁放 Teleport；8.0m 宽断隙起跳窗口优先定向施放 Teleport）
  perception.wideGapTeleportReady = false
  perception.wideGapDirX = 0.0
  perception.wideGapDirZ = 0.0
  perception.suppressNonGapTeleport = false
  if is_gap_managed(aiState) and aiState.gapPortal ~= nil and aiState.gapPortal.gapKind == "gap_wide" then
    local gp = aiState.gapPortal
    perception.suppressNonGapTeleport = true
    local distToEdge, latOffset, _, halfUsable =
      SpatialTopology.evaluate_gap_portal_progress(gp, botSnap.x, botSnap.y or 0.0, botSnap.z)
    local latTol = max(0.30, min(1.45, halfUsable))
    if bot.heldItem == HELD_ITEM.TELEPORT
      and distToEdge >= SpatialTopology.WIDE_GAP_TAKEOFF_MIN_DIST
      and distToEdge <= SpatialTopology.WIDE_GAP_TAKEOFF_MAX_DIST
      and abs(latOffset) <= latTol
      and (botSnap.y or 0.0) >= (gp.y - 0.15)
    then
      perception.wideGapTeleportReady = true
      perception.wideGapDirX = gp.normalX
      perception.wideGapDirZ = gp.normalZ
    end
  end

  local castItem, castDirX, castDirZ = AiItemPolicy.decide(
    bot, perception, activeIntent, aiState.lastItemCastTime, tier, lod, tNow, rng
  )
  if castItem then
    aiState.lastItemCastTime = tNow
    if perception.wideGapTeleportReady then
      moveX = castDirX
      moveZ = castDirZ
      stopMove = false
    end
  end

  out.intent = activeIntent
  out.moveX = moveX
  out.moveZ = moveZ
  out.stop = stopMove
  out.wantJump = wantJump
  out.wantRoll = (wantRoll == true)
  out.climbEnabled = (climbEnabled == true)
  out.castItem = castItem
  out.castDirX = castDirX
  out.castDirZ = castDirZ
  aiState.lastThinkTime = tNow
  return out
end

return ArenaBotBrain
