local KernelApi = require("common.kernel.api")
local Config = KernelApi.Config
local SpatialTopology = KernelApi.SpatialTopology
local AiConfig = require("server.ai_bots.ai_config")
local CoreApi = require("server.core.api")
local StateMatrix = CoreApi.StateMatrix
local SpatialGrid = CoreApi.SpatialGrid
local ArenaBotBrain = require("server.ai_bots.arena_bot_brain")

local BotManager = {}
BotManager.__index = BotManager

local sqrt = math.sqrt
local floor = math.floor
local min = math.min
local max = math.max
local tostring = tostring
local TIME_EPS = 1e-9
local ALIVE_STATE = Config.PLAYER_STATE.ALIVE
local CLIMB_IDLE = AiConfig.CLIMB_PHASE.IDLE
local GAP_IDLE = AiConfig.GAP_PHASE.IDLE
local GAP_APPROACH = AiConfig.GAP_PHASE.APPROACH
local INTENT_FLEE = AiConfig.INTENT.FLEE
local GRID_SIZE = Config.GRID_SIZE
local MAX_GRID_IDX = GRID_SIZE - 1
local MAX_HEIGHT_DIFF = Config.MAX_HEIGHT_DIFF
local LOD1_STRIDE = AiConfig.LOD.LOD1_STRIDE
local LOD2_STRIDE = AiConfig.LOD.LOD2_STRIDE
local globalAiTickToken = 0

local function clamp_population(count)
  local n = floor(tonumber(count) or AiConfig.DEFAULT_TARGET_POPULATION)
  if n < 0 then
    return 0
  end
  if n > Config.AI_MAX_POPULATION then
    return Config.AI_MAX_POPULATION
  end
  return n
end

local function compute_lod_level(dist)
  if dist <= AiConfig.LOD.NEAR_DIST then
    return 0
  elseif dist <= AiConfig.LOD.MID_DIST then
    return 1
  end
  return 2
end

function BotManager.new(ports, rng, opts)
  assert(type(ports) == "table", "BotManager.new 需要注入 ports 窄端口表")
  assert(rng, "BotManager.new 需要注入确定性 rng")
  opts = opts or {}
  local self = setmetatable({}, BotManager)
  self.ports = ports
  self.rng = rng
  self.enabled = (opts.aiEnabled == true)
  self.targetPopulation = clamp_population(opts.targetPopulation or AiConfig.DEFAULT_TARGET_POPULATION)
  self.maxBots = opts.maxBots or AiConfig.MAX_BOTS
  self.bots = {}
  self.botList = {}
  self.botEntries = {}
  self.botSeq = 0
  self.usedNames = {}
  self.roundRobinCursor = 1
  self.excessSince = nil
  self.lastTickThinkCount = 0
  self._populationStepTicks = 0
  self._lodDirty = true
  local activeClimbersBySlot = {}
  local climbSlotCount = SpatialTopology.CLIMB_PORTAL_COUNT or 10
  for i = 1, climbSlotCount do
    activeClimbersBySlot[i] = 0
  end
  self._activeClimbersBySlot = activeClimbersBySlot
  self._climbSlotCount = climbSlotCount
  self._worldView = {
    playerGrid = nil,
    iceGrid = nil,
    worldDrops = nil,
    dropGrid = nil,
    leaderInfo = nil,
    activeClimbersBySlot = activeClimbersBySlot,
  }
  self._realPosX = {}
  self._realPosZ = {}
  return self
end

function BotManager:is_enabled()
  return self.enabled == true
end

function BotManager:set_enabled(enabled)
  local nextEnabled = (enabled == true)
  self.enabled = nextEnabled
  if not nextEnabled then
    self.excessSince = nil
    local moveFn = self.ports.move_player
    local climbFn = self.ports.set_climb_enabled
    for i = 1, #self.botList do
      local uid = self.botList[i]
      local entry = self.bots[uid]
      if entry then
        if entry.aiState then
          ArenaBotBrain.decide(nil, entry.aiState, nil, 0.0)
        end
        if entry.lastMoving then
          entry.lastMoving = false
          entry.lastDirX = 0.0
          entry.lastDirZ = 0.0
          if moveFn then
            moveFn(uid, 0.0, 0.0)
          end
        end
        entry.lastClimbEnabled = false
        if climbFn then
          climbFn(uid, false)
        end
      end
    end
  end
end

function BotManager:set_target_population(count)
  self.targetPopulation = clamp_population(count)
  return self.targetPopulation
end

function BotManager:get_target_population()
  return self.targetPopulation
end

function BotManager:get_bot_count()
  return #self.botList
end

function BotManager:get_bots()
  return self.bots
end

function BotManager:spawn_bot(opts)
  opts = opts or {}
  if #self.botList >= self.maxBots then
    return nil, "max_bots_reached"
  end

  self.botSeq = self.botSeq + 1
  local seq = self.botSeq
  local botUid = Config.BOT_USER_PREFIX .. tostring(seq)
  local tierId = opts.tier or AiConfig.pick_tier(self.rng)
  local archetypeId = opts.archetype or AiConfig.pick_archetype(self.rng)
  local displayName = opts.displayName or AiConfig.pick_display_name(self.rng, self.usedNames, seq)

  local spawnFn = self.ports.spawn_bot_entity
  local player = spawnFn and spawnFn(botUid, displayName, tierId, archetypeId, opts) or nil
  if not player then
    return nil, "spawn_failed"
  end

  self.usedNames[displayName] = true
  local aiState = ArenaBotBrain.create_state(botUid, tierId, archetypeId, self.rng)
  local liquidityMax = self.rng.nextInt(AiConfig.LIQUIDITY_RESPAWN_MIN, AiConfig.LIQUIDITY_RESPAWN_MAX)
  local entry = {
    userId = botUid,
    displayName = displayName,
    tier = tierId,
    archetype = archetypeId,
    aiState = aiState,
    lod0Stride = AiConfig.get_tier(tierId).lod0Stride,
    lodLevel = 1,
    nearestRealDist = 9999.0,
    lastThinkTick = nil,
    lastDirX = 0.0,
    lastDirZ = 0.0,
    lastMoving = false,
    lastClimbEnabled = false,
    climbMoveRefreshCount = 0,
    contActiveTick = -1,
    pendingRetire = false,
    liquidityMaxRespawns = liquidityMax,
  }
  self.bots[botUid] = entry
  local nextIdx = #self.botList + 1
  self.botList[nextIdx] = botUid
  self.botEntries[nextIdx] = entry
  self._lodDirty = true
  return player, entry
end

function BotManager:remove_bot(botUid, reason)
  local entry = botUid and self.bots[botUid]
  if not entry then
    return false
  end

  if entry.aiState then
    ArenaBotBrain.decide(nil, entry.aiState, nil, 0.0)
  end
  if self.ports.move_player then
    self.ports.move_player(botUid, 0.0, 0.0)
  end
  entry.lastClimbEnabled = false
  if self.ports.set_climb_enabled then
    self.ports.set_climb_enabled(botUid, false)
  end
  if entry.displayName then
    self.usedNames[entry.displayName] = nil
  end
  self.bots[botUid] = nil

  local list = self.botList
  local entries = self.botEntries
  for i = 1, #list do
    if list[i] == botUid then
      table.remove(list, i)
      table.remove(entries, i)
      if self.roundRobinCursor > #list then
        self.roundRobinCursor = 1
      elseif i < self.roundRobinCursor and self.roundRobinCursor > 1 then
        self.roundRobinCursor = self.roundRobinCursor - 1
      end
      break
    end
  end

  if self.ports.despawn_bot_entity then
    self.ports.despawn_bot_entity(botUid, reason)
  end
  return true
end

function BotManager:clear_all_bots()
  local removed = 0
  while #self.botList > 0 do
    local uid = self.botList[#self.botList]
    if self:remove_bot(uid, "clear") then
      removed = removed + 1
    else
      table.remove(self.botList)
      table.remove(self.botEntries)
    end
  end
  self.excessSince = nil
  self.roundRobinCursor = 1
  return removed
end

function BotManager:_refresh_lod(snapByUid)
  local realPosX = self._realPosX
  local realPosZ = self._realPosZ
  local realCount = 0
  if self.ports.collect_alive_real_positions then
    realCount = self.ports.collect_alive_real_positions(snapByUid, realPosX, realPosZ) or 0
  end

  local getPos = self.ports.get_player_position
  local entries = self.botEntries
  for i = 1, #entries do
    local entry = entries[i]
    if entry then
      local uid = entry.userId
      local bx, bz
      local snap = snapByUid and snapByUid[uid]
      if snap then
        bx, bz = snap.x, snap.z
      elseif getPos then
        bx, _, bz = getPos(uid)
      end
      if bx == nil then
        entry.nearestRealDist = 9999.0
        entry.lodLevel = 2
      elseif realCount > 0 then
        local bestDistSq = math.huge
        for r = 1, realCount do
          local dx = bx - realPosX[r]
          local dz = bz - realPosZ[r]
          local d2 = dx * dx + dz * dz
          if d2 < bestDistSq then
            bestDistSq = d2
          end
        end
        local dist = sqrt(bestDistSq)
        entry.nearestRealDist = dist
        entry.lodLevel = compute_lod_level(dist)
      else
        local centerDist = sqrt(bx * bx + bz * bz)
        entry.nearestRealDist = 9999.0
        entry.lodLevel = compute_lod_level(centerDist)
      end
    end
  end
end

local function is_continuation_managed(aiState, now)
  return (aiState.climbPhase or 0) ~= CLIMB_IDLE
    or (aiState.climbBackoffUntil or 0.0) > now
    or (aiState.gapPhase or 0) ~= GAP_IDLE
end

local function should_emergency_abort_continuation(uid, player, botSnap, aiState, playerGrid, nowEps)
  local cPhase = aiState.climbPhase or CLIMB_IDLE
  local gPhase = aiState.gapPhase or GAP_IDLE
  if cPhase == CLIMB_IDLE and gPhase ~= GAP_APPROACH then
    return false
  end
  if (player.invulnerableEnd or 0.0) > nowEps or (player.protectedEnd or 0.0) > nowEps then
    return false
  end
  local stats = player.stats
  local maxHp = (stats and stats.maxHealth) or Config.BASE_MAX_HEALTH
  local hpRatio = (maxHp > 0.0) and ((player.health or 0.0) / maxHp) or 1.0
  local bCount = (stats and stats.bladeCount) or Config.BASE_BLADE_COUNT
  local blades = player.blades
  local hasBlade = false
  if blades then
    for k = 1, bCount do
      if (blades[k] or 0.0) > 0.0 then
        hasBlade = true
        break
      end
    end
  end
  if hpRatio > 0.38 and hasBlade then
    return false
  end
  if not playerGrid or not playerGrid.cells or not playerGrid.lens then
    return false
  end

  local sx, sy, sz = botSnap.x, botSnap.y or 0.0, botSnap.z
  local cx, cz = SpatialGrid.cell_coords(sx, sz)
  local pCells, pLens = playerGrid.cells, playerGrid.lens
  local bestD2 = 324.0
  local tx, tz = nil, nil
  for dxCell = -1, 1 do
    local gx = cx + dxCell
    if gx >= 0 and gx <= MAX_GRID_IDX then
      local rowBase = gx * GRID_SIZE
      for dzCell = -1, 1 do
        local gz = cz + dzCell
        if gz >= 0 and gz <= MAX_GRID_IDX then
          local key = rowBase + gz
          local bLen = pLens[key] or 0
          if bLen > 0 then
            local bucket = pCells[key]
            for j = 1, bLen do
              local es = bucket[j]
              if es and es.userId ~= uid then
                local ep = es.player
                if ep and ep.state == ALIVE_STATE and (ep.protectedEnd or 0.0) <= nowEps then
                  local dy = (es.y or 0.0) - sy
                  if dy <= MAX_HEIGHT_DIFF and dy >= -MAX_HEIGHT_DIFF then
                    local edx = es.x - sx
                    local edz = es.z - sz
                    local d2 = edx * edx + edz * edz
                    if d2 < bestD2 then
                      bestD2 = d2
                      tx, tz = es.x, es.z
                    end
                  end
                end
              end
            end
          end
        end
      end
    end
  end
  if tx == nil then
    return false
  end
  if gPhase == GAP_APPROACH then
    return true
  end
  local p = aiState.climbPortal
  if not p then
    return false
  end
  local threatInClimbDir = (tx - sx) * p.normalX + (tz - sz) * p.normalZ
  if aiState.currentIntent == INTENT_FLEE then
    return threatInClimbDir > 0.35
  end
  return (threatInClimbDir > -1.0) or (hpRatio <= 0.30) or (not hasBlade)
end

local function stop_entry_movement(ports, uid, entry)
  local st = entry.aiState
  if st and (is_continuation_managed(st, 0.0) or st.committedRampPortal ~= nil) then
    ArenaBotBrain.decide(nil, st, nil, 0.0)
  end
  if entry.lastMoving then
    entry.lastMoving = false
    entry.lastDirX = 0.0
    entry.lastDirZ = 0.0
    if ports.move_player then
      ports.move_player(uid, 0.0, 0.0)
    end
  end
  entry.lastClimbEnabled = false
  entry.climbMoveRefreshCount = 0
  if ports.set_climb_enabled then
    ports.set_climb_enabled(uid, false)
  end
end

local function sync_entry_climb_gate(ports, uid, entry, wantClimb)
  local nextClimb = (wantClimb == true)
  if entry.lastClimbEnabled ~= nextClimb then
    entry.lastClimbEnabled = nextClimb
    if ports.set_climb_enabled then
      ports.set_climb_enabled(uid, nextClimb)
    end
    return true
  end
  return false
end

function BotManager:_apply_decision(uid, player, botSnap, entry, decision, now, playerGrid)
  if not decision then
    return
  end

  local ports = self.ports
  if decision.castItem and ports.cast_held_item then
    ports.cast_held_item(uid, decision.castDirX, decision.castDirZ, botSnap, playerGrid)
  end

  local canMoveNow = (not decision.stop) and StateMatrix.can_move(player, now)
  if not canMoveNow then
    stop_entry_movement(ports, uid, entry)
  else
    local gateChanged = sync_entry_climb_gate(ports, uid, entry, decision.climbEnabled == true)
    local mx = decision.moveX or 0.0
    local mz = decision.moveZ or 0.0
    local lenSq = mx * mx + mz * mz
    if lenSq <= 1e-8 then
      stop_entry_movement(ports, uid, entry)
    else
      local invLen = 1.0 / sqrt(lenSq)
      mx = mx * invLen
      mz = mz * invLen
      local dot = mx * (entry.lastDirX or 0.0) + mz * (entry.lastDirZ or 0.0)
      -- 真实 SE 引擎中控制器退出 Climbing 退回 Idle 后同向移动会被点积节流吞掉，
      -- 门控切换、触发起跳及攀爬续推期按固定周期绕过 MOVE_DIR_DOT_THRESHOLD 刷新 move_player。
      local forceMoveRefresh = gateChanged or (decision.wantJump == true)
      if not forceMoveRefresh and is_continuation_managed(entry.aiState, now) then
        local ticksSince = (entry.climbMoveRefreshCount or 0) + 1
        if ticksSince >= AiConfig.CLIMB_MOVE_REFRESH_TICKS then
          entry.climbMoveRefreshCount = 0
          forceMoveRefresh = true
        else
          entry.climbMoveRefreshCount = ticksSince
        end
      else
        entry.climbMoveRefreshCount = 0
      end
      if (not entry.lastMoving) or forceMoveRefresh or dot < AiConfig.MOVE_DIR_DOT_THRESHOLD then
        entry.lastMoving = true
        entry.lastDirX = mx
        entry.lastDirZ = mz
        if ports.move_player then
          ports.move_player(uid, mx, mz)
        end
      end
    end
  end

  if decision.wantJump and StateMatrix.can_jump(player, now) and ports.jump_player then
    ports.jump_player(uid)
  end
  if decision.wantRoll and ports.roll_player then
    ports.roll_player(uid)
  end
end

function BotManager:step_tick(now, tickCount, snapshots, snapByUid, playerGrid, iceGrid, worldDrops, leaderInfo, dropGrid)
  self.lastTickThinkCount = 0
  local botCount = #self.botList
  if not self.enabled or botCount == 0 then
    return 0
  end

  if self._lodDirty or tickCount == 1 or (tickCount % AiConfig.LOD.REFRESH_TICKS) == 0 then
    self:_refresh_lod(snapByUid)
    self._lodDirty = false
  end

  local activeClimbers = self._activeClimbersBySlot
  local slotCount = self._climbSlotCount
  for i = 1, slotCount do
    activeClimbers[i] = 0
  end

  local botEntries = self.botEntries
  local ports = self.ports
  local nowEps = now + TIME_EPS
  for i = 1, botCount do
    local entry = botEntries[i]
    local aiState = entry.aiState
    if (aiState.climbPhase or 0) ~= CLIMB_IDLE
      or (aiState.gapPhase or 0) ~= GAP_IDLE
      or (aiState.climbBackoffUntil or 0.0) > now
    then
      local uid = entry.userId
      local botSnap = snapByUid and snapByUid[uid]
      local player = botSnap and botSnap.player
      if player and player.state == ALIVE_STATE then
        if (player.stunEnd or 0.0) > nowEps then
          stop_entry_movement(ports, uid, entry)
        elseif should_emergency_abort_continuation(uid, player, botSnap, aiState, playerGrid, nowEps) then
          ArenaBotBrain.decide(nil, aiState, nil, now)
          sync_entry_climb_gate(ports, uid, entry, false)
        else
          local cont = ArenaBotBrain.decide(botSnap, aiState, nil, now)
          if cont then
            self:_apply_decision(uid, player, botSnap, entry, cont, now, playerGrid)
          end
          local cPhase = aiState.climbPhase or 0
          local slot = aiState.climbSlot or 0
          if cPhase ~= CLIMB_IDLE and slot >= 1 and slot <= slotCount then
            activeClimbers[slot] = activeClimbers[slot] + 1
          end
          if cPhase ~= CLIMB_IDLE
            or (aiState.gapPhase or 0) ~= GAP_IDLE
            or (aiState.climbBackoffUntil or 0.0) > now
          then
            entry.contActiveTick = tickCount
          end
        end
      else
        stop_entry_movement(ports, uid, entry)
      end
    end
  end

  local worldView = self._worldView
  globalAiTickToken = globalAiTickToken + 1
  worldView.tickToken = globalAiTickToken
  worldView.playerGrid = playerGrid
  worldView.iceGrid = iceGrid
  worldView.worldDrops = worldDrops
  worldView.dropGrid = dropGrid
  worldView.leaderInfo = leaderInfo
  worldView.activeClimbersBySlot = activeClimbers

  local maxThinks = AiConfig.MAX_THINKS_PER_TICK
  local thinksDone = 0

  local cursor = self.roundRobinCursor
  if cursor < 1 or cursor > botCount then
    cursor = 1
  end
  local scanned = 0
  local rng = self.rng
  while scanned < botCount and thinksDone < maxThinks do
    local entry = botEntries[cursor]
    local uid = entry.userId
    local botSnap = snapByUid and snapByUid[uid]
    local player = botSnap and botSnap.player
    if player and player.state == ALIVE_STATE then
      if (player.stunEnd or 0.0) > nowEps then
        stop_entry_movement(ports, uid, entry)
      elseif entry.contActiveTick ~= tickCount then
        local lod = entry.lodLevel
        local stride = (lod == 0 and entry.lod0Stride) or (lod == 1 and LOD1_STRIDE or LOD2_STRIDE)
        local lastTick = entry.lastThinkTick
        if lastTick == nil or (tickCount - lastTick) >= stride then
          entry.lastThinkTick = tickCount
          thinksDone = thinksDone + 1
          local decision = ArenaBotBrain.decide(botSnap, entry.aiState, worldView, now, lod, rng)
          self:_apply_decision(uid, player, botSnap, entry, decision, now, playerGrid)
        end
      end
    else
      stop_entry_movement(ports, uid, entry)
    end

    scanned = scanned + 1
    cursor = cursor + 1
    if cursor > botCount then
      cursor = 1
    end
  end
  self.roundRobinCursor = cursor

  self.lastTickThinkCount = thinksDone
  return thinksDone
end

local function compare_retire_candidate(a, b)
  if a.dist ~= b.dist then
    return a.dist > b.dist
  end
  return tostring(a.userId) < tostring(b.userId)
end

function BotManager:tick_population(now)
  self._populationStepTicks = self._populationStepTicks + 1
  if self._populationStepTicks >= AiConfig.POPULATION_STEP_TICKS then
    self._populationStepTicks = 0
    return self:step_population(now)
  end
  return nil
end

function BotManager:step_population(now)
  if not self.enabled then
    return
  end

  local R = self.ports.get_real_player_count and self.ports.get_real_player_count() or 0
  local B = #self.botList
  local T = self.targetPopulation
  local hardCap = Config.AI_MAX_POPULATION
  local effectiveTarget = min(T, hardCap)

  if (R + B) < effectiveTarget and B < self.maxBots then
    self.excessSince = nil
    for i = 1, B do
      local e = self.bots[self.botList[i]]
      if e then
        e.pendingRetire = false
      end
    end
    local deficit = min(effectiveTarget - R - B, self.maxBots - B, AiConfig.MAX_SPAWN_PER_STEP)
    for _ = 1, deficit do
      self:spawn_bot()
    end
    return
  end

  if (R + B) > effectiveTarget or (R + B) > hardCap then
    local excess = max(R + B - effectiveTarget, R + B - hardCap)
    if self.excessSince == nil then
      self.excessSince = now
    end

    local leaderUid = self.ports.get_leader_user_id and self.ports.get_leader_user_id() or nil
    local isDeadFn = self.ports.is_player_dead

    local deadToRemove = {}
    if isDeadFn then
      for i = 1, B do
        local uid = self.botList[i]
        if uid ~= leaderUid and isDeadFn(uid) then
          deadToRemove[#deadToRemove + 1] = uid
          if #deadToRemove >= excess then
            break
          end
        end
      end
    end
    for i = 1, #deadToRemove do
      self:remove_bot(deadToRemove[i], "excess_dead_retire")
    end

    B = #self.botList
    if (R + B) <= effectiveTarget and (R + B) <= hardCap then
      self.excessSince = nil
      return
    end
    excess = max(R + B - effectiveTarget, R + B - hardCap)

    self:_refresh_lod(nil)

    local nonLeaderList = {}
    local alreadyPending = 0
    for i = 1, B do
      local uid = self.botList[i]
      local entry = self.bots[uid]
      if entry then
        if entry.pendingRetire then
          alreadyPending = alreadyPending + 1
        elseif uid ~= leaderUid then
          nonLeaderList[#nonLeaderList + 1] = {
            userId = uid,
            entry = entry,
            dist = entry.nearestRealDist or 9999.0,
          }
        end
      end
    end
    if #nonLeaderList > 1 then
      table.sort(nonLeaderList, compare_retire_candidate)
    end
    local needMark = excess - alreadyPending
    for i = 1, min(needMark, #nonLeaderList) do
      nonLeaderList[i].entry.pendingRetire = true
    end

    local graceElapsed = (now - self.excessSince) + TIME_EPS >= AiConfig.EXCESS_GRACE_SECONDS
    local overHardCap = (R + B) > hardCap
    if graceElapsed or overHardCap then
      local aoiOutCandidates = {}
      local fallbackCandidates = {}
      for i = 1, B do
        local uid = self.botList[i]
        local entry = self.bots[uid]
        if entry then
          local dist = entry.nearestRealDist or 9999.0
          local isLeader = (uid == leaderUid)
          if (not isLeader) and dist > AiConfig.RETIRE_MIN_AOI_DIST then
            aoiOutCandidates[#aoiOutCandidates + 1] = { userId = uid, dist = dist }
          elseif overHardCap then
            fallbackCandidates[#fallbackCandidates + 1] = {
              userId = uid,
              dist = dist,
              isLeader = isLeader,
            }
          end
        end
      end

      if #aoiOutCandidates > 1 then
        table.sort(aoiOutCandidates, compare_retire_candidate)
      end

      for i = 1, min(excess, #aoiOutCandidates) do
        self:remove_bot(aoiOutCandidates[i].userId, "excess_retire")
      end

      local curTotal = R + #self.botList
      if curTotal > hardCap and #fallbackCandidates > 0 then
        table.sort(fallbackCandidates, function(a, b)
          if a.isLeader ~= b.isLeader then
            return not a.isLeader
          end
          return compare_retire_candidate(a, b)
        end)
        local hardExcess = curTotal - hardCap
        for i = 1, min(hardExcess, #fallbackCandidates) do
          self:remove_bot(fallbackCandidates[i].userId, "hard_cap_retire")
        end
      end

      if (R + #self.botList) <= effectiveTarget and (R + #self.botList) <= hardCap then
        self.excessSince = nil
      end
    end
    return
  end

  self.excessSince = nil
end

function BotManager:should_retire_on_respawn(player, now)
  if not player then
    return false
  end
  local entry = self.bots[player.userId]
  if not entry then
    return false
  end
  if not self.enabled then
    return true
  end

  local R = self.ports.get_real_player_count and self.ports.get_real_player_count() or 0
  local B = #self.botList
  if entry.pendingRetire or (R + B) > self.targetPopulation or (R + B) > Config.AI_MAX_POPULATION then
    return true
  end

  if AiConfig.LIQUIDITY_ENABLED then
    local respawns = player.respawnCount or 0
    local threshold = entry.liquidityMaxRespawns or AiConfig.LIQUIDITY_RESPAWN_MAX
    if respawns >= threshold then
      if self.rng.nextFloat() < AiConfig.LIQUIDITY_LEAVE_PROB then
        return true
      end
    end
  end

  return false
end

return BotManager
