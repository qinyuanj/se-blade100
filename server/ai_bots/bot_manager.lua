local KernelApi = require("common.kernel.api")
local Config = KernelApi.Config
local KillBoardSort = KernelApi.KillBoardSort
local SpatialTopology = KernelApi.SpatialTopology
local AiConfig = require("server.ai_bots.ai_config")
local CoreApi = require("server.core.api")
local StateMatrix = CoreApi.StateMatrix
local SpatialGrid = CoreApi.SpatialGrid
local ArenaBotBrain = require("server.ai_bots.arena_bot_brain")
local AiSkillPolicy = require("server.ai_bots.ai_skill_policy")

local BotManager = {}
BotManager.__index = BotManager

local sqrt = math.sqrt
local floor = math.floor
local min = math.min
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
  self.skillsEnabled = opts.aiSkillsEnabled ~= false
  self.targetPopulation = clamp_population(opts.targetPopulation or AiConfig.DEFAULT_TARGET_POPULATION)
  self.maxBots = opts.maxBots or AiConfig.MAX_BOTS
  self.bots = {}
  self.botList = {}
  self.botEntries = {}
  self.botSeq = 0
  self.usedNames = {}
  self.roundRobinCursor = 1
  self.excessStallSince = nil
  self.excessBaseline = nil
  self._hardCapDeferred = false
  self._deadScratch = {}
  self._deadScratchN = 0
  self._aliveScratch = {}
  self._aliveScratchN = 0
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
    self:_reset_excess_state()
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
  self:notify_population_changed()
  return self.targetPopulation
end

function BotManager:notify_population_changed()
  local getCount = self.ports.get_real_player_count
  local R = (getCount and getCount()) or 0
  local effectiveTarget = min(self.targetPopulation, Config.AI_MAX_POPULATION)
  if (R + #self.botList) <= effectiveTarget then
    self:_reset_excess_state()
  end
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
  aiState.skillsEnabled = self.skillsEnabled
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
  local isDeadFn = self.ports.is_player_dead
  local isDead = isDeadFn and isDeadFn(botUid) == true
  if self.ports.move_player and not isDead then
    self.ports.move_player(botUid, 0.0, 0.0)
  end
  entry.lastMoving = false
  entry.lastDirX = 0.0
  entry.lastDirZ = 0.0
  entry.climbMoveRefreshCount = 0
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
  self:_reset_excess_state()
  self.roundRobinCursor = 1
  return removed
end

function BotManager:_reset_excess_state()
  self.excessStallSince = nil
  self.excessBaseline = nil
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
      local bx, _, bz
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
      local rowBase = gx * GRID_SIZE + 1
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

function BotManager:step_tick(now, tickCount, _snapshots, snapByUid, playerGrid, iceGrid, worldDrops, leaderInfo, dropGrid)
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

  ---@type fun(uid: string, skillId: string): any
  local castBladeSkill = ports.cast_blade_skill
  for i = 1, botCount do
    local entry = botEntries[i]
    local aiState = entry.aiState
    if aiState.pendingSkillId then
      local botSnap = snapByUid and snapByUid[entry.userId] or nil
      local player = botSnap and botSnap.player or nil
      local skillId = AiSkillPolicy.step_pending(botSnap, player, snapByUid, now, aiState)
      if skillId and castBladeSkill then
        castBladeSkill(entry.userId, skillId)
      end
    end
  end

  return thinksDone
end

local function compare_dead_fifo(a, b)
  if a.deathOrder ~= b.deathOrder then
    return a.deathOrder < b.deathOrder
  end
  return tostring(a.userId) < tostring(b.userId)
end

local function trim_scratch(arr, usedN, prevN)
  for i = usedN + 1, prevN do
    arr[i] = nil
  end
end

function BotManager:_collect_dead_candidates(now)
  local out = self._deadScratch
  local isDeadFn = self.ports.is_player_dead
  local n = 0
  local skippedSameTick = 0
  if not isDeadFn then
    trim_scratch(out, 0, self._deadScratchN)
    self._deadScratchN = 0
    return out, 0
  end
  local getDeathOrderFn = self.ports.get_death_order
  local getDeathTimeFn = self.ports.get_death_time
  local botList = self.botList
  for i = 1, #botList do
    local uid = botList[i]
    if isDeadFn(uid) then
      local deathTime = (getDeathTimeFn and getDeathTimeFn(uid)) or nil
      if deathTime == nil or (now - deathTime) > TIME_EPS then
        n = n + 1
        local rec = out[n]
        if rec == nil then
          rec = {}
          out[n] = rec
        end
        rec.userId = uid
        rec.deathOrder = (getDeathOrderFn and getDeathOrderFn(uid)) or 0
      else
        skippedSameTick = skippedSameTick + 1
      end
    end
  end
  trim_scratch(out, n, self._deadScratchN)
  self._deadScratchN = n
  if n > 1 then
    table.sort(out, compare_dead_fifo)
  end
  return out, skippedSameTick
end

function BotManager:_collect_alive_hard_candidates()
  local out = self._aliveScratch
  local isDeadFn = self.ports.is_player_dead
  local getMetaFn = self.ports.get_kill_board_meta
  local botList = self.botList
  local n = 0
  for i = 1, #botList do
    local uid = botList[i]
    if not (isDeadFn and isDeadFn(uid)) then
      local killCount, killAchievedAt, killAchievedSeq
      if getMetaFn then
        killCount, killAchievedAt, killAchievedSeq = getMetaFn(uid)
      end
      n = n + 1
      local rec = out[n]
      if rec == nil then
        rec = {}
        out[n] = rec
      end
      rec.userId = uid
      rec.killCount = killCount or 0
      rec.killAchievedAt = killAchievedAt or 0.0
      rec.killAchievedSeq = killAchievedSeq or 0
    end
  end
  trim_scratch(out, n, self._aliveScratchN)
  self._aliveScratchN = n
  if n > 1 then
    table.sort(out, KillBoardSort.is_better_kill_entry)
  end
  return out
end

function BotManager:_select_top_kill_alive_bot()
  local isDeadFn = self.ports.is_player_dead
  local getMetaFn = self.ports.get_kill_board_meta
  local botList = self.botList
  local bestUid = nil
  local bestCount, bestAt, bestSeq = 0, 0.0, 0
  for i = 1, #botList do
    local uid = botList[i]
    if not (isDeadFn and isDeadFn(uid)) then
      local killCount, killAchievedAt, killAchievedSeq = 0, 0.0, 0
      if getMetaFn then
        killCount, killAchievedAt, killAchievedSeq = getMetaFn(uid)
        killCount = killCount or 0
        killAchievedAt = killAchievedAt or 0.0
        killAchievedSeq = killAchievedSeq or 0
      end
      if bestUid == nil or KillBoardSort.is_better_kill(
        killCount, killAchievedAt, killAchievedSeq, uid,
        bestCount, bestAt, bestSeq, bestUid
      ) then
        bestUid = uid
        bestCount, bestAt, bestSeq = killCount, killAchievedAt, killAchievedSeq
      end
    end
  end
  return bestUid
end

function BotManager:_enforce_hard_cap(now)
  local hardCap = Config.AI_MAX_POPULATION
  local getCount = self.ports.get_real_player_count
  local R = (getCount and getCount()) or 0
  if (R + #self.botList) <= hardCap then
    self._hardCapDeferred = false
    self:notify_population_changed()
    return
  end

  local deadHard, skippedDead = self:_collect_dead_candidates(now)
  local hardOver = R + #self.botList - hardCap
  for i = 1, min(hardOver, #deadHard) do
    self:remove_bot(deadHard[i].userId, "hard_cap_retire")
  end

  R = (getCount and getCount()) or R
  hardOver = R + #self.botList - hardCap
  if hardOver > 0 and skippedDead > 0 then
    self._hardCapDeferred = true
    return
  end
  if hardOver > 0 then
    local aliveHard = self:_collect_alive_hard_candidates()
    for i = 1, min(hardOver, #aliveHard) do
      self:remove_bot(aliveHard[i].userId, "hard_cap_retire")
    end
    R = (getCount and getCount()) or R
  end
  self._hardCapDeferred = (R + #self.botList) > hardCap
  if not self._hardCapDeferred then
    self:notify_population_changed()
  end
end

function BotManager:tick_population(now)
  self._populationStepTicks = self._populationStepTicks + 1
  if self._populationStepTicks >= AiConfig.POPULATION_STEP_TICKS then
    self._populationStepTicks = 0
    return self:step_population(now)
  end
  if self._hardCapDeferred then
    self:_enforce_hard_cap(now)
  end
  return nil
end

function BotManager:step_population(now)
  if not self.enabled then
    self:_reset_excess_state()
    return
  end

  local R = self.ports.get_real_player_count and self.ports.get_real_player_count() or 0
  local B = #self.botList
  local effectiveTarget = min(self.targetPopulation, Config.AI_MAX_POPULATION)

  if (R + B) < effectiveTarget and B < self.maxBots then
    self:_reset_excess_state()
    local deficit = min(effectiveTarget - R - B, self.maxBots - B, AiConfig.MAX_SPAWN_PER_STEP)
    for _ = 1, deficit do
      self:spawn_bot()
    end
    return
  end

  if (R + B) > Config.AI_MAX_POPULATION then
    self:_enforce_hard_cap(now)
    if self._hardCapDeferred then
      return
    end
    R = self.ports.get_real_player_count and self.ports.get_real_player_count() or R
    B = #self.botList
  end

  if (R + B) > effectiveTarget then
    local excess = R + B - effectiveTarget
    local deadCandidates = self:_collect_dead_candidates(now)
    local deadRemoveCount = min(excess, AiConfig.MAX_DEAD_RETIRE_PER_STEP, #deadCandidates)
    for i = 1, deadRemoveCount do
      self:remove_bot(deadCandidates[i].userId, "excess_dead_retire")
    end

    B = #self.botList
    excess = R + B - effectiveTarget
    if excess <= 0 then
      self:_reset_excess_state()
      return
    end
    if self.excessBaseline == nil or self.excessStallSince == nil or excess < self.excessBaseline then
      self.excessBaseline = excess
      self.excessStallSince = now
    end

    local graceElapsed = self.excessStallSince ~= nil
      and (now - self.excessStallSince) + TIME_EPS >= AiConfig.EXCESS_GRACE_SECONDS
    if self.excessBaseline ~= nil and excess >= self.excessBaseline and graceElapsed then
      local topUid = self:_select_top_kill_alive_bot()
      if topUid ~= nil then
        self:remove_bot(topUid, "excess_kill_board_retire")
      end
      R = self.ports.get_real_player_count and self.ports.get_real_player_count() or R
      excess = R + #self.botList - effectiveTarget
      if excess <= 0 then
        self:_reset_excess_state()
      else
        self.excessBaseline = excess
      end
    end
    return
  end

  self:_reset_excess_state()
end

function BotManager:should_retire_on_respawn(player, _now)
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
  local effectiveTarget = min(self.targetPopulation, Config.AI_MAX_POPULATION)
  if (R + B) > effectiveTarget then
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
