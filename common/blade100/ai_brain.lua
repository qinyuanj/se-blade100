-- 竞技场机器人（ArenaBot）思考主入口：迟滞状态机（Hysteresis）与四大主动持有道具决策（零引擎依赖）
local Config = require("common.blade100.config")
local AiConfig = require("common.blade100.ai_config")
local StateMatrix = require("common.blade100.state_matrix")
local AiPerception = require("common.blade100.ai_perception")
local AiEvaluator = require("common.blade100.ai_evaluator")
local AiSteering = require("common.blade100.ai_steering")

local AiBrain = {}

local INTENT = AiConfig.INTENT
local INTENT_ORDER = AiConfig.INTENT_ORDER
local HELD_ITEM = Config.HELD_ITEM
local sqrt = math.sqrt
local abs = math.abs
local max = math.max

local function normalize_xz(x, z)
  local lenSq = x * x + z * z
  if lenSq <= 1e-8 then
    return 0.0, 0.0, false
  end
  local inv = 1.0 / sqrt(lenSq)
  return x * inv, z * inv, true
end

-- 为传送符选取不撞出竞技场安全边界的归一化方向（R-038, R-067）
local function resolve_safe_teleport_dir(sx, sz, rawDx, rawDz)
  local dx, dz, ok = normalize_xz(rawDx, rawDz)
  if not ok then
    dx, dz, ok = normalize_xz(-sx, -sz)
    if not ok then
      return 1.0, 0.0
    end
  end

  local dist = Config.TELEPORT_DISTANCE
  local limit = Config.SAFE_HALF_EXTENT
  local tx = sx + dx * dist
  local tz = sz + dz * dist

  if abs(tx) > limit or abs(tz) > limit then
    -- 若原方向会冲出安全区，将越界分量向内折返并混合指向中心的安全矢量
    if tx > limit and dx > 0.0 then
      dx = -abs(dx)
    elseif tx < -limit and dx < 0.0 then
      dx = abs(dx)
    end
    if tz > limit and dz > 0.0 then
      dz = -abs(dz)
    elseif tz < -limit and dz < 0.0 then
      dz = abs(dz)
    end
    local cx, cz, cok = normalize_xz(-sx, -sz)
    if cok then
      dx = dx * 0.65 + cx * 0.35
      dz = dz * 0.65 + cz * 0.35
    end
    local nx, nz, nok = normalize_xz(dx, dz)
    if nok then
      return nx, nz
    end
    return cok and cx or 1.0, cok and cz or 0.0
  end

  return dx, dz
end

---创建 Bot 全预分配可复用 AI 状态表（零热路径表分配）
function AiBrain.create_state(botUid, tierId, archetypeId, rng)
  local resolvedTier = tierId or (rng and AiConfig.pick_tier(rng) or "standard")
  local resolvedArch = archetypeId or (rng and AiConfig.pick_archetype(rng) or "farmer")
  local orbitSign = (rng and rng.nextInt(0, 1) == 0) and 1 or -1
  local biasSeed = rng and rng.nextInt(1, 2147483646) or 1

  return {
    botUid = botUid,
    tier = resolvedTier,
    archetype = resolvedArch,
    orbitSign = orbitSign,
    powerBiasSeed = biasSeed,
    currentIntent = INTENT.ROAM,
    intentStartTime = 0.0,
    lastThinkTime = -999.0,
    lastItemCastTime = -999.0,
    pendingIntent = nil,
    pendingSince = 0.0,
    roamX = 0.0,
    roamZ = 0.0,
    roamExpireAt = 0.0,
    stuckCheckTime = 0.0,
    stuckCheckX = 0.0,
    stuckCheckZ = 0.0,
    stuckCount = 0,
    stuckEscapeUntil = 0.0,
    stuckDirX = 1.0,
    stuckDirZ = 0.0,
    enemyPosCache = {},
    enemyPosCacheCount = 0,
    perceptionBuf = AiPerception.new_buffer(),
    scoresBuf = {
      [INTENT.FLEE] = 0.0,
      [INTENT.LOOT_ORB] = 0.0,
      [INTENT.FARM_ICE] = 0.0,
      [INTENT.ENGAGE] = 0.0,
      [INTENT.HUNT_LEADER] = 0.0,
      [INTENT.ROAM] = 0.25,
    },
    steerBuf = AiSteering.new_buffer(),
    moveOut = {
      moveX = 0.0,
      moveZ = 0.0,
      stop = false,
      wantJump = false,
    },
    decisionOut = {
      intent = INTENT.ROAM,
      moveX = 0.0,
      moveZ = 0.0,
      stop = false,
      wantJump = false,
      castItem = false,
      castDirX = 0.0,
      castDirZ = 0.0,
    },
  }
end

local function find_nearest_non_shielded_dist(perception)
  local threats = perception.threats
  local count = perception.threatCount or 0
  local bestDist = 1e9
  for i = 1, count do
    local t = threats[i]
    if t and not t.shielded and (t.dist or 1e9) < bestDist then
      bestDist = t.dist
    end
  end
  return bestDist
end

---判定本思考周期是否释放主动持有道具及释放方向（R-067）
---@return boolean castItem
---@return number dirX
---@return number dirZ
function AiBrain.decide_held_item(bot, perception, aiState, tier, lodLevel, now, rng)
  if not StateMatrix.can_use_held_item(bot, now) then
    return false, 0.0, 0.0
  end

  local lod = lodLevel or 0
  if lod >= 2 then
    return false, 0.0, 0.0
  end

  local itemId = bot.heldItem
  -- LOD 1 仅允许使用恢复药，节省远景控场开销
  if lod == 1 and itemId ~= HELD_ITEM.POTION then
    return false, 0.0, 0.0
  end

  local cfgTier = tier or AiConfig.get_tier(aiState and aiState.tier)
  local cooldown = max(AiConfig.ITEM_GLOBAL_COOLDOWN, cfgTier.reactionDelay or 0.0)
  if aiState and ((now or 0.0) - (aiState.lastItemCastTime or -999.0)) < cooldown then
    return false, 0.0, 0.0
  end

  local tierId = cfgTier.id or "standard"
  local sx = perception.selfX or 0.0
  local sz = perception.selfZ or 0.0
  local selfROut = perception.selfROut or (Config.BODY_RADIUS + Config.BASE_BLADE_LENGTH)
  local threats = perception.threats
  local tCount = perception.threatCount or 0

  -- 1. 恢复药（Potion）
  if itemId == HELD_ITEM.POTION then
    local hpRatio = perception.selfHpRatio or 1.0
    local aliveBlades = perception.selfAliveBlades or 0
    local nearestEnemy = find_nearest_non_shielded_dist(perception)

    if tierId == "novice" then
      if hpRatio <= (cfgTier.potionHpRatio or 0.25) then
        return true, 0.0, 0.0
      end
      return false, 0.0, 0.0
    end

    if tierId == "standard" then
      if (hpRatio <= (cfgTier.potionHpRatio or 0.38) and nearestEnemy <= 20.0)
        or (aliveBlades == 0 and nearestEnemy <= 15.0)
      then
        return true, 0.0, 0.0
      end
      return false, 0.0, 0.0
    end

    -- elite：常规条件 + 拼刀中存活刀比例 <= 35% 秒喝反打
    local bladeCount = (bot.stats and bot.stats.bladeCount) or Config.BASE_BLADE_COUNT
    local bladeRatio = bladeCount > 0 and (aliveBlades / bladeCount) or 0.0
    if (hpRatio <= (cfgTier.potionHpRatio or 0.42) and nearestEnemy <= 22.0)
      or (aliveBlades == 0 and nearestEnemy <= 18.0)
      or (bladeRatio <= (cfgTier.potionBladeRatio or 0.35) and nearestEnemy <= 14.0)
    then
      return true, 0.0, 0.0
    end
    return false, 0.0, 0.0
  end

  -- 2. 震撼弹（Flashbang, 30m 眩晕）：严禁对无敌敌空放
  if itemId == HELD_ITEM.FLASHBANG then
    if (perception.enemiesInFlashRange or 0) <= 0 then
      return false, 0.0, 0.0
    end
    local maxRange = cfgTier.useFlashbangRange or 25.0
    local validCount = 0
    local hasCloseThreat = false
    local hasEliteSnapThreat = false
    local hasNoviceTarget = false

    for i = 1, tCount do
      local t = threats[i]
      if t and not t.shielded and not t.stunned and (t.dist or 1e9) <= maxRange then
        validCount = validCount + 1
        if t.dist <= 10.0 then
          hasNoviceTarget = true
        end
        if t.dist <= 14.0 and (t.advRatio or 1.0) < 1.05 then
          hasCloseThreat = true
        end
        local snapDist = max(selfROut, t.rOut or selfROut) + 4.0
        if t.dist <= snapDist and (t.advRatio or 1.0) < 1.10 then
          hasEliteSnapThreat = true
        end
      end
    end

    if validCount == 0 then
      return false, 0.0, 0.0
    end

    if tierId == "novice" then
      if hasNoviceTarget and (not rng or rng.nextFloat() < 0.45) then
        return true, 0.0, 0.0
      end
      return false, 0.0, 0.0
    end

    if tierId == "standard" then
      local target = perception.bestTarget
      local canStunTarget = target ~= nil
        and not target.shielded
        and not target.stunned
        and (target.dist or 1e9) <= maxRange
      if canStunTarget or hasCloseThreat then
        return true, 0.0, 0.0
      end
      return false, 0.0, 0.0
    end

    -- elite：命中 >= 2 名非无敌敌或强敌贴近 rOut + 4m 瞬间释放
    if validCount >= 2 or hasEliteSnapThreat then
      return true, 0.0, 0.0
    end
    return false, 0.0, 0.0
  end

  -- 3. 冰雪球（Snowball, 30m 减速）：严禁对无敌敌空放
  if itemId == HELD_ITEM.SNOWBALL then
    if (perception.enemiesInSnowRange or 0) <= 0 then
      return false, 0.0, 0.0
    end
    local maxRange = cfgTier.useSnowballRange or 26.0
    local selfSpeed = (bot.stats and bot.stats.walkSpeed) or Config.BASE_WALK_SPEED

    if tierId == "novice" then
      for i = 1, tCount do
        local t = threats[i]
        if t and not t.shielded and not t.slowed and (t.dist or 1e9) <= maxRange then
          if not rng or rng.nextFloat() < 0.45 then
            return true, 0.0, 0.0
          end
          return false, 0.0, 0.0
        end
      end
      return false, 0.0, 0.0
    end

    if tierId == "standard" then
      local target = perception.bestTarget
      if target and not target.shielded and not target.slowed
        and (target.dist or 0.0) >= 10.0 and (target.dist or 1e9) <= maxRange
      then
        return true, 0.0, 0.0
      end
      for i = 1, tCount do
        local t = threats[i]
        if t and not t.shielded and not t.slowed and (t.dist or 1e9) <= 18.0 and (t.advRatio or 1.0) < 1.0 then
          return true, 0.0, 0.0
        end
      end
      return false, 0.0, 0.0
    end

    -- elite：精准计算移速差，对方移速 >= 自身 90% 且未减速时优先挂减速留人/风筝
    for i = 1, tCount do
      local t = threats[i]
      if t and not t.shielded and not t.slowed and (t.dist or 1e9) <= maxRange then
        local eSpeed = t.walkSpeed or Config.BASE_WALK_SPEED
        if eSpeed >= selfSpeed * 0.90 then
          return true, 0.0, 0.0
        end
      end
    end
    return false, 0.0, 0.0
  end

  -- 4. 传送符（Teleport, 10m 带安全方向）
  if itemId == HELD_ITEM.TELEPORT then
    local hpRatio = perception.selfHpRatio or 1.0
    local curIntent = (aiState and aiState.currentIntent) or INTENT.ROAM

    -- 逃生瞬移判定
    if cfgTier.canEscapeTeleport then
      local dangerThreat = nil
      for i = 1, tCount do
        local t = threats[i]
        if t and not t.shielded and (t.advRatio or 1.0) < 1.0 then
          dangerThreat = t
          break
        end
      end
      if dangerThreat then
        local triggerDist
        local hpGate = cfgTier.escapeTeleportHpRatio or 0.65
        if tierId == "novice" then
          triggerDist = 12.0
          if hpRatio <= hpGate and (dangerThreat.dist or 1e9) <= triggerDist then
            local dirX, dirZ = resolve_safe_teleport_dir(sx, sz, sx - dangerThreat.x, sz - dangerThreat.z)
            return true, dirX, dirZ
          end
        else
          triggerDist = max(selfROut, dangerThreat.rOut or selfROut) + (tierId == "elite" and 3.5 or 3.0)
          if (curIntent == INTENT.FLEE or hpRatio <= hpGate) and (dangerThreat.dist or 1e9) <= triggerDist then
            local dirX, dirZ = resolve_safe_teleport_dir(sx, sz, sx - dangerThreat.x, sz - dangerThreat.z)
            return true, dirX, dirZ
          end
        end
      end
    end

    -- 精英进攻闪现：敌方 0 刀或残血且距离 8~13m 突脸收割（严禁无敌期间或对无敌敌闪现）
    local shieldLocked = perception.selfShielded
      and ((perception.selfShieldRemain or 0.0) > AiConfig.SHIELD_PRE_ENGAGE_SEC)
    if cfgTier.canOffensiveTeleport and not shieldLocked and (perception.selfAliveBlades or 0) > 0 then
      local target = perception.bestTarget
      if target and not target.shielded then
        local d = target.dist or 0.0
        local targetMaxHp = target.maxHp or Config.BASE_MAX_HEALTH
        local vulnerable = (target.aliveBlades == 0) or ((target.hp or 0.0) <= targetMaxHp * 0.35)
        if vulnerable and d >= 8.0 and d <= 13.0 then
          local dirX, dirZ = resolve_safe_teleport_dir(sx, sz, target.x - sx, target.z - sz)
          return true, dirX, dirZ
        end
      end
    end
  end

  return false, 0.0, 0.0
end

---执行一次完整的 Bot 思考周期（感知 -> 效用打分 -> 迟滞切换 -> Steering -> 道具决策）
function AiBrain.think(botSnap, aiState, worldView, now, lodLevel, rng)
  local tNow = now or 0.0
  local lod = lodLevel or 0
  local bot = botSnap.player
  local tier = AiConfig.get_tier(aiState.tier)
  local arch = AiConfig.get_archetype(aiState.archetype)
  local out = aiState.decisionOut

  -- 1. 零分配局部环境感知
  local perception = AiPerception.perceive(botSnap, aiState, worldView, tNow, lod, aiState.perceptionBuf)

  -- 眩晕期间严格禁止移动、跳跃与释放道具（R-061）
  if perception.selfStunned then
    out.intent = aiState.currentIntent
    out.moveX = 0.0
    out.moveZ = 0.0
    out.stop = true
    out.wantJump = false
    out.castItem = false
    out.castDirX = 0.0
    out.castDirZ = 0.0
    aiState.lastThinkTime = tNow
    return out
  end

  -- 2. 6 意图 Utility 效用打分
  local scores = AiEvaluator.score_intents(bot, perception, arch, tier, tNow, aiState.scoresBuf)

  -- 3. Utility + Hysteresis 防抖状态机选择意图
  local curIntent = aiState.currentIntent or INTENT.ROAM
  local fleeScore = scores[INTENT.FLEE] or 0.0
  local emergencyFlee = (fleeScore >= 0.75)
    or ((perception.selfAliveBlades or 0) == 0 and fleeScore > 0.0)
  local shieldLocked = perception.selfShielded
    and ((perception.selfShieldRemain or 0.0) > AiConfig.SHIELD_PRE_ENGAGE_SEC)
  local shieldForceBreak = shieldLocked
    and (curIntent == INTENT.ENGAGE or curIntent == INTENT.HUNT_LEADER)
  local holdExpired = (tNow - (aiState.intentStartTime or 0.0)) >= AiConfig.INTENT_MIN_HOLD_SEC

  local bestIntent = INTENT.ROAM
  local bestScore = -1.0
  for i = 1, #INTENT_ORDER do
    local intent = INTENT_ORDER[i]
    local s = scores[intent] or 0.0
    if intent == curIntent and s > 0.0 and not emergencyFlee and not shieldForceBreak then
      s = s + AiConfig.HYSTERESIS_BONUS
    end
    if s > bestScore then
      bestScore = s
      bestIntent = intent
    end
  end

  local curRawScore = scores[curIntent] or 0.0
  if bestIntent ~= curIntent then
    if emergencyFlee or shieldForceBreak or curRawScore <= 0.0 or holdExpired then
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
  else
    aiState.pendingIntent = nil
    aiState.pendingSince = 0.0
  end

  local activeIntent = aiState.currentIntent

  -- 4. 12 方向 Context Steering 运动合成
  local move = AiSteering.compute_move_vector(
    bot, activeIntent, perception, aiState, tier, lod, rng, tNow, aiState.steerBuf, aiState.moveOut
  )

  -- 5. 四大主动持有道具触发决策（R-067）
  local castItem, castDirX, castDirZ = AiBrain.decide_held_item(
    bot, perception, aiState, tier, lod, tNow, rng
  )
  if castItem then
    aiState.lastItemCastTime = tNow
  end

  out.intent = activeIntent
  out.moveX = move.moveX
  out.moveZ = move.moveZ
  out.stop = move.stop
  out.wantJump = move.wantJump
  out.castItem = castItem
  out.castDirX = castDirX
  out.castDirZ = castDirZ
  aiState.lastThinkTime = tNow
  return out
end

return AiBrain
