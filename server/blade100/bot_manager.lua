-- 竞技场机器人（ArenaBot）服务端调度与人口水位管理器（R-060 ~ R-069）
local Config = require("common.blade100.config")
local AiConfig = require("server.blade100.domain.ai_config")
local StateMatrix = require("server.blade100.domain.state_matrix")
local ArenaBotBrain = require("server.blade100.domain.arena_bot_brain")

local BotManager = {}
BotManager.__index = BotManager

local sqrt = math.sqrt
local floor = math.floor
local min = math.min
local max = math.max
local tostring = tostring
local TIME_EPS = 1e-9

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

function BotManager.new(runtime, host, rng, opts)
  opts = opts or {}
  local self = setmetatable({}, BotManager)
  self.runtime = runtime
  self.host = host
  self.rng = rng
  self.enabled = (opts.aiEnabled == true)
  self.targetPopulation = clamp_population(opts.targetPopulation or AiConfig.DEFAULT_TARGET_POPULATION)
  self.maxBots = opts.maxBots or AiConfig.MAX_BOTS
  self.bots = {}
  self.botList = {}
  self.botSeq = 0
  self.usedNames = {}
  self.roundRobinCursor = 1
  self.excessSince = nil
  self.dummyBrains = {}
  self.lastTickThinkCount = 0
  self._worldView = {
    playerGrid = nil,
    iceGrid = nil,
    worldDrops = nil,
    dropGrid = nil,
    leaderInfo = nil,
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
    for i = 1, #self.botList do
      local uid = self.botList[i]
      local entry = self.bots[uid]
      if entry and entry.lastMoving then
        entry.lastMoving = false
        entry.lastDirX = 0.0
        entry.lastDirZ = 0.0
        if self.host.move_player then
          self.host.move_player(uid, 0.0, 0.0)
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

---生成一个竞技场机器人实体并挂载确定性 AI 决策状态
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

  local player = self.runtime:spawn_bot_entity(botUid, displayName, tierId, archetypeId, opts)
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
    lodLevel = 1,
    nearestRealDist = 9999.0,
    lastThinkTick = nil,
    lastDirX = 0.0,
    lastDirZ = 0.0,
    lastMoving = false,
    pendingRetire = false,
    liquidityMaxRespawns = liquidityMax,
  }
  self.bots[botUid] = entry
  self.botList[#self.botList + 1] = botUid
  return player, entry
end

---移除指定竞技场机器人并释放其昵称与实体
function BotManager:remove_bot(botUid, reason)
  local entry = botUid and self.bots[botUid]
  if not entry then
    return false
  end

  if self.host.move_player then
    self.host.move_player(botUid, 0.0, 0.0)
  end
  if entry.displayName then
    self.usedNames[entry.displayName] = nil
  end
  self.bots[botUid] = nil

  local list = self.botList
  for i = 1, #list do
    if list[i] == botUid then
      table.remove(list, i)
      if self.roundRobinCursor > #list then
        self.roundRobinCursor = 1
      elseif i < self.roundRobinCursor and self.roundRobinCursor > 1 then
        self.roundRobinCursor = self.roundRobinCursor - 1
      end
      break
    end
  end

  self.runtime:despawn_bot_entity(botUid, reason)
  return true
end

---清场移除全部竞技场机器人，返回移除数量
function BotManager:clear_all_bots()
  local removed = 0
  while #self.botList > 0 do
    local uid = self.botList[#self.botList]
    if self:remove_bot(uid, "clear") then
      removed = removed + 1
    else
      table.remove(self.botList)
    end
  end
  self.excessSince = nil
  self.roundRobinCursor = 1
  return removed
end

---在 GM 假人被移除时同步清理临时 AI 脑状态
function BotManager:on_dummy_removed(dummyUid)
  if dummyUid and self.dummyBrains[dummyUid] then
    self.dummyBrains[dummyUid] = nil
  end
end

---为指定或全部 GM 假人切换 AI 驱动脑（供 Studio 靶场单挑验证）
function BotManager:toggle_dummy_brain(dummyUid, enabled, tierId)
  local targets = {}
  if dummyUid and dummyUid ~= "" then
    local p = self.runtime.players[dummyUid]
    if p and p.isDummy then
      targets[1] = p
    end
  else
    local ids = {}
    for uid, p in pairs(self.runtime.players) do
      if p.isDummy then
        ids[#ids + 1] = uid
      end
    end
    if #ids > 1 then
      table.sort(ids)
    end
    for i = 1, #ids do
      targets[i] = self.runtime.players[ids[i]]
    end
  end

  if #targets == 0 then
    return { ok = false, reason = "no_dummy", toggled = 0 }
  end

  local resolvedMode = nil
  if enabled == true or enabled == "on" then
    resolvedMode = true
  elseif enabled == false or enabled == "off" then
    resolvedMode = false
  end

  local toggled = 0
  local lastState = false
  for i = 1, #targets do
    local dummy = targets[i]
    local uid = dummy.userId
    local wantEnable = resolvedMode
    if wantEnable == nil then
      wantEnable = (self.dummyBrains[uid] == nil)
    end
    if wantEnable then
      local tier = tierId or "standard"
      local archetype = AiConfig.pick_archetype(self.rng)
      self.dummyBrains[uid] = {
        userId = uid,
        tier = tier,
        archetype = archetype,
        aiState = ArenaBotBrain.create_state(uid, tier, archetype, self.rng),
        lodLevel = 0,
        lastThinkTick = nil,
        lastDirX = 0.0,
        lastDirZ = 0.0,
        lastMoving = false,
      }
      dummy.patrolEnabled = false
      lastState = true
    else
      if self.dummyBrains[uid] then
        self.dummyBrains[uid] = nil
      end
      if self.host.move_player then
        self.host.move_player(uid, 0.0, 0.0)
      end
      lastState = false
    end
    toggled = toggled + 1
  end

  return { ok = true, toggled = toggled, enabled = lastState }
end

---刷新所有 Bot 距最近存活真人的水平距离与 3 级 AOI LOD（无真人时按距中心判定 LOD，距离记为远距）
function BotManager:_refresh_lod(snapByUid)
  local realPosX = self._realPosX
  local realPosZ = self._realPosZ
  local realCount = 0
  local getPos = self.host.get_player_xyz or self.host.get_player_position

  for uid, player in pairs(self.runtime.players) do
    if (not player.isBot) and (not player.isDummy) and player.state == Config.PLAYER_STATE.ALIVE then
      local px, pz
      local snap = snapByUid and snapByUid[uid]
      if snap then
        px, pz = snap.x, snap.z
      else
        px, _, pz = getPos(uid)
      end
      if px ~= nil then
        realCount = realCount + 1
        realPosX[realCount] = px
        realPosZ[realCount] = pz
      end
    end
  end

  local list = self.botList
  local bots = self.bots
  for i = 1, #list do
    local uid = list[i]
    local entry = bots[uid]
    if entry then
      local bx, bz
      local snap = snapByUid and snapByUid[uid]
      if snap then
        bx, bz = snap.x, snap.z
      else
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

local function stop_entry_movement(host, uid, entry)
  if entry.lastMoving then
    entry.lastMoving = false
    entry.lastDirX = 0.0
    entry.lastDirZ = 0.0
    if host.move_player then
      host.move_player(uid, 0.0, 0.0)
    end
  end
end

---将单次 ArenaBotBrain.decide 决策下发至权威道具意图与节流后的移动/跳跃原语
function BotManager:_apply_decision(uid, player, botSnap, entry, decision, now, playerGrid)
  if not decision then
    return
  end

  if decision.castItem then
    local outcome = self.runtime:on_intent(uid, {
      kind = Config.INTENT_KIND.USE_HELD_ITEM,
      dir = { x = decision.castDirX, z = decision.castDirZ },
    })
    -- 瞬移成功后立即同步刷新本帧快照坐标与 playerGrid 桶归属，避免本帧战斗幻影命中
    if outcome and outcome.used and outcome.itemId == Config.HELD_ITEM.TELEPORT and outcome.toX ~= nil then
      botSnap.x = outcome.toX
      if outcome.toY ~= nil then
        botSnap.y = outcome.toY
      end
      botSnap.z = outcome.toZ
      if playerGrid and self.runtime.relocate_snap_in_grid then
        self.runtime:relocate_snap_in_grid(playerGrid, botSnap)
      end
    end
  end

  if decision.stop or not StateMatrix.can_move(player, now) then
    stop_entry_movement(self.host, uid, entry)
  else
    local mx = decision.moveX or 0.0
    local mz = decision.moveZ or 0.0
    local lenSq = mx * mx + mz * mz
    if lenSq <= 1e-8 then
      stop_entry_movement(self.host, uid, entry)
    else
      local invLen = 1.0 / sqrt(lenSq)
      mx = mx * invLen
      mz = mz * invLen
      local dot = mx * (entry.lastDirX or 0.0) + mz * (entry.lastDirZ or 0.0)
      if (not entry.lastMoving) or dot < AiConfig.MOVE_DIR_DOT_THRESHOLD then
        entry.lastMoving = true
        entry.lastDirX = mx
        entry.lastDirZ = mz
        if self.host.move_player then
          self.host.move_player(uid, mx, mz)
        end
      end
    end
  end

  if decision.wantJump and StateMatrix.can_jump(player, now) and self.host.jump_player then
    self.host.jump_player(uid)
  end
end

local function get_think_stride(tierId, lodLevel)
  if lodLevel == 0 then
    return AiConfig.get_tier(tierId).lod0Stride
  elseif lodLevel == 1 then
    return AiConfig.LOD.LOD1_STRIDE
  end
  return AiConfig.LOD.LOD2_STRIDE
end

---在 30Hz 主循环中执行分片 LOD 思考调度与控制下发（单帧严格 <= AiConfig.MAX_THINKS_PER_TICK，R-069）
function BotManager:step_tick(now, tickCount, snapshots, snapByUid, playerGrid, iceGrid, worldDrops, leaderInfo, dropGrid)
  self.lastTickThinkCount = 0
  local hasDummyBrains = next(self.dummyBrains) ~= nil
  local botCount = #self.botList
  if (not self.enabled or botCount == 0) and not hasDummyBrains then
    return 0
  end

  if self.enabled and botCount > 0 then
    if tickCount == 1 or (tickCount % AiConfig.LOD.REFRESH_TICKS) == 0 then
      self:_refresh_lod(snapByUid)
    end
  end

  local worldView = self._worldView
  worldView.playerGrid = playerGrid
  worldView.iceGrid = iceGrid
  worldView.worldDrops = worldDrops
  worldView.dropGrid = dropGrid
  worldView.leaderInfo = leaderInfo

  local maxThinks = AiConfig.MAX_THINKS_PER_TICK
  local thinksDone = 0

  -- 1. 确定性轮询分片步进在场 ArenaBot
  if self.enabled and botCount > 0 then
    local cursor = self.roundRobinCursor
    if cursor < 1 or cursor > botCount then
      cursor = 1
    end
    local scanned = 0
    while scanned < botCount and thinksDone < maxThinks do
      local uid = self.botList[cursor]
      local entry = self.bots[uid]
      local botSnap = snapByUid and snapByUid[uid]
      if entry and botSnap and botSnap.player and StateMatrix.is_alive(botSnap.player) then
        local player = botSnap.player
        if StateMatrix.is_stunned(player, now) then
          stop_entry_movement(self.host, uid, entry)
        else
          local stride = get_think_stride(entry.tier, entry.lodLevel)
          if entry.lastThinkTick == nil or (tickCount - entry.lastThinkTick) >= stride then
            entry.lastThinkTick = tickCount
            thinksDone = thinksDone + 1
            local decision = ArenaBotBrain.decide(botSnap, entry.aiState, worldView, now, entry.lodLevel, self.rng)
            self:_apply_decision(uid, player, botSnap, entry, decision, now, playerGrid)
          end
        end
      elseif entry then
        stop_entry_movement(self.host, uid, entry)
      end

      scanned = scanned + 1
      cursor = cursor + 1
      if cursor > botCount then
        cursor = 1
      end
    end
    self.roundRobinCursor = cursor
  end

  -- 2. 步进启用了 AI 脑的 GM 假人（纳入单帧思考配额）
  if hasDummyBrains and thinksDone < maxThinks then
    local dummyIds = {}
    for uid in pairs(self.dummyBrains) do
      dummyIds[#dummyIds + 1] = uid
    end
    if #dummyIds > 1 then
      table.sort(dummyIds)
    end
    for i = 1, #dummyIds do
      local uid = dummyIds[i]
      local entry = self.dummyBrains[uid]
      local player = self.runtime.players[uid]
      if not player or not player.isDummy then
        self.dummyBrains[uid] = nil
      elseif thinksDone < maxThinks then
        local botSnap = snapByUid and snapByUid[uid]
        if botSnap and StateMatrix.is_alive(player) then
          if StateMatrix.is_stunned(player, now) then
            stop_entry_movement(self.host, uid, entry)
          else
            local stride = get_think_stride(entry.tier, 0)
            if entry.lastThinkTick == nil or (tickCount - entry.lastThinkTick) >= stride then
              entry.lastThinkTick = tickCount
              thinksDone = thinksDone + 1
              local decision = ArenaBotBrain.decide(botSnap, entry.aiState, worldView, now, 0, self.rng)
              self:_apply_decision(uid, player, botSnap, entry, decision, now, playerGrid)
            end
          end
        else
          stop_entry_movement(self.host, uid, entry)
        end
      end
    end
  end

  self.lastTickThinkCount = thinksDone
  return thinksDone
end

local function compare_retire_candidate(a, b)
  if a.dist ~= b.dist then
    return a.dist > b.dist
  end
  return tostring(a.userId) < tostring(b.userId)
end

---每 2.0s 执行一次人口水位节流补位与 AOI 外优先优雅退场（R-062）
function BotManager:step_population(now)
  if not self.enabled then
    return
  end

  local R = self.runtime:get_real_player_count()
  local B = #self.botList
  local T = self.targetPopulation
  local hardCap = Config.AI_MAX_POPULATION
  local effectiveTarget = min(T, hardCap)

  -- 情况 A：人数不足，按单批上限 MAX_SPAWN_PER_STEP 节流补位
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

  -- 情况 B：人数超额，先退场已处于 Dead 状态的非榜首 Bot，再标记其余非榜首 Bot 死后退房；满宽限期后优先淘汰 AOI 外非榜首 Bot
  if (R + B) > effectiveTarget or (R + B) > hardCap then
    local excess = max(R + B - effectiveTarget, R + B - hardCap)
    if self.excessSince == nil then
      self.excessSince = now
    end

    local leaderUid = self.runtime.get_leader_user_id and self.runtime:get_leader_user_id() or nil

    -- 优先直接退场已处于 Dead 状态的非榜首 Bot（死亡态已隐藏，不造成视野内凭空消失）
    local deadToRemove = {}
    for i = 1, B do
      local uid = self.botList[i]
      local p = self.runtime.players[uid]
      if p and p.state == Config.PLAYER_STATE.DEAD and uid ~= leaderUid then
        deadToRemove[#deadToRemove + 1] = uid
        if #deadToRemove >= excess then
          break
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

      local removed = 0
      for i = 1, min(excess, #aoiOutCandidates) do
        if self:remove_bot(aoiOutCandidates[i].userId, "excess_retire") then
          removed = removed + 1
        end
      end

      -- 仅当超出 100 硬上限且 AOI 外无足够可移除 Bot 时，兜底按最远非榜首移除超出 100 的部分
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

---Bot 死亡倒计时结束前判定是否直接退房换人（R-062, R-065）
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

  local R = self.runtime:get_real_player_count()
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
