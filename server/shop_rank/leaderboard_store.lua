local Config = require("common.kernel.api").Config
local KillBoardSort = require("common.kernel.api").KillBoardSort
local Protocol = require("common.protocol.api").Protocol

local LeaderboardStore = {}
LeaderboardStore.__index = LeaderboardStore

local TIME_EPS = 1e-9
local abs = math.abs
local tostring = tostring
local LEADER_MIN_KILLS = Config.LEADER_MIN_KILLS
local LEADERBOARD_TOP_LIMIT = Config.LEADERBOARD_TOP_LIMIT
local BOARD_FLUSH_TICKS = Config.BOARD_FLUSH_TICKS
local SPAWN_DEFAULT_Y = Config.SPAWN_DEFAULT_Y
local PLAYER_STATE_ALIVE = Config.PLAYER_STATE.ALIVE

local function is_dummy(player)
  return player == nil or player.isDummy == true or Config.is_dummy_user_id(player.userId)
end

local function is_bot(player)
  return player ~= nil and (player.isBot == true or Config.is_bot_user_id(player.userId))
end

local function is_virtual(player)
  return is_dummy(player) or is_bot(player)
end

local function is_better_kill_player(a, b)
  return KillBoardSort.is_better_kill_entry(a, b)
end

local function is_better_respawn_player(a, b)
  local sa = a.respawnCount or 0
  local sb = b.respawnCount or 0
  if sa ~= sb then
    return sa > sb
  end
  local ata = a.respawnAchievedAt or 0.0
  local atb = b.respawnAchievedAt or 0.0
  if abs(ata - atb) > TIME_EPS then
    return ata < atb
  end
  local sqa = a.respawnAchievedSeq or 0
  local sqb = b.respawnAchievedSeq or 0
  if sqa ~= sqb then
    return sqa < sqb
  end
  return tostring(a.userId) < tostring(b.userId)
end

function LeaderboardStore.new(storage, clock)
  local self = setmetatable({}, LeaderboardStore)
  self.storage = storage
  self.clock = clock
  self.leaderUserId = nil
  self.seq = 0
  self.globalKillBoard = {}
  self.globalRespawnBoard = {}
  self.globalBoardsDirty = false
  self.globalRefreshSeq = 0
  self.globalRefreshTicks = 0
  self.resolvedDisplayNames = {}
  self.knownPlayerNames = {}
  self.closed = false
  self.pendingQueue = {}
  self.backoffUntil = 0.0
  self.flushTicks = 0
  self:refresh_global_boards(storage)
  return self
end

function LeaderboardStore:_next_seq()
  self.seq = self.seq + 1
  return self.seq
end

function LeaderboardStore:on_player_join(player, now)
  local tNow = now or 0.0
  if player and player.userId ~= nil and not is_virtual(player) then
    local displayName = player.name
    if type(displayName) == "string" and displayName ~= "" and displayName ~= tostring(player.userId) then
      self.knownPlayerNames[tostring(player.userId)] = displayName
    end
  end
  local seq = self:_next_seq()
  player.killAchievedAt = tNow
  player.killAchievedSeq = seq
  player.respawnAchievedAt = tNow
  player.respawnAchievedSeq = seq
  player.dirtyKillDelta = 0
  player.dirtyRespawnDelta = 0
  player.totalKillCount = player.totalKillCount or 0
  player.totalRespawnCount = player.totalRespawnCount or 0
  player.isLeader = false
end

function LeaderboardStore:on_kill(killer, victim, now)
  local tNow = now or 0.0
  local prevLeaderId = self.leaderUserId
  local wasLeaderKill = (victim ~= nil) and (prevLeaderId ~= nil) and (victim.userId == prevLeaderId)
  if killer then
    killer.killAchievedAt = tNow
    killer.killAchievedSeq = self:_next_seq()
    local allowGlobal = (not is_virtual(killer)) and (not is_dummy(victim))
    if allowGlobal and is_bot(victim) and Config.BOT_KILLS_COUNT_GLOBAL ~= true then
      allowGlobal = false
    end
    if allowGlobal then
      killer.totalKillCount = (killer.totalKillCount or 0) + 1
      killer.dirtyKillDelta = (killer.dirtyKillDelta or 0) + 1
    end
  end
  return {
    wasLeaderKill = wasLeaderKill,
    previousLeaderId = prevLeaderId,
  }
end

function LeaderboardStore:set_sandbox_kills(player, killCount, now)
  if not player then
    return
  end
  player.killCount = math.max(0, math.floor(killCount or 0))
  player.killAchievedAt = now or 0.0
  player.killAchievedSeq = self:_next_seq()
end

function LeaderboardStore:on_respawn(player, now)
  if is_dummy(player) then
    return
  end
  local tNow = now or 0.0
  player.respawnAchievedAt = tNow
  player.respawnAchievedSeq = self:_next_seq()
  if is_bot(player) then
    return
  end
  player.totalRespawnCount = (player.totalRespawnCount or 0) + 1
  player.dirtyRespawnDelta = (player.dirtyRespawnDelta or 0) + 1
end

function LeaderboardStore:recompute_leader(players)
  local bestPlayer = nil
  local bestScore = LEADER_MIN_KILLS - 1
  local bestAt = 0.0
  local bestSeq = 0
  local bestUidStr = nil

  for _, player in pairs(players) do
    player.isLeader = false
    local kills = player.killCount or 0
    if kills >= LEADER_MIN_KILLS then
      local better = false
      if bestPlayer == nil then
        better = true
      elseif kills ~= bestScore then
        better = kills > bestScore
      else
        local at = player.killAchievedAt or 0.0
        if abs(at - bestAt) > TIME_EPS then
          better = at < bestAt
        else
          local seq = player.killAchievedSeq or 0
          if seq ~= bestSeq then
            better = seq < bestSeq
          else
            if bestUidStr == nil then
              bestUidStr = tostring(bestPlayer.userId)
            end
            local uidStr = tostring(player.userId)
            if uidStr < bestUidStr then
              better = true
              bestUidStr = uidStr
            end
          end
        end
      end
      if better then
        bestPlayer = player
        bestScore = kills
        bestAt = player.killAchievedAt or 0.0
        bestSeq = player.killAchievedSeq or 0
        bestUidStr = nil
      end
    end
  end

  local prevLeaderId = self.leaderUserId
  local newLeaderId = bestPlayer and bestPlayer.userId or nil
  self.leaderUserId = newLeaderId

  if bestPlayer ~= nil then
    bestPlayer.isLeader = true
  end

  return {
    changed = prevLeaderId ~= newLeaderId,
    prevLeaderId = prevLeaderId,
    newLeaderId = newLeaderId,
    leaderPlayer = bestPlayer,
  }
end

function LeaderboardStore:get_leader_user_id()
  return self.leaderUserId
end

function LeaderboardStore:roll_bounty_upgrade(randFn)
  local minT = Config.LEADER_BOUNTY_UPGRADE_MIN
  local maxT = Config.LEADER_BOUNTY_UPGRADE_MAX
  local span = maxT - minT + 1
  local fn = randFn or (self.clock and self.clock.rand)
  local r = math.max(0.0, math.min(1.0 - 1e-12, fn()))
  return minT + math.floor(r * span)
end

function LeaderboardStore:get_room_board(players, boardKind, limit)
  local isRespawn = boardKind == "respawn"
  local maxK = limit or LEADERBOARD_TOP_LIMIT
  if maxK <= 0 then
    return {}
  end

  local cmp = isRespawn and is_better_respawn_player or is_better_kill_player
  local rankedPlayers = {}
  local topCount = 0

  if maxK <= 32 then
    local worstPlayer = nil
    local worstScore = -1
    for _, player in pairs(players) do
      local score = isRespawn and (player.respawnCount or 0) or (player.killCount or 0)
      if topCount < maxK or score > worstScore or (score == worstScore and cmp(player, worstPlayer)) then
        local pos = topCount
        if pos < maxK then
          topCount = pos + 1
          pos = topCount
        end
        while pos > 1 and cmp(player, rankedPlayers[pos - 1]) do
          rankedPlayers[pos] = rankedPlayers[pos - 1]
          pos = pos - 1
        end
        rankedPlayers[pos] = player
        worstPlayer = rankedPlayers[topCount]
        worstScore = isRespawn and (worstPlayer.respawnCount or 0) or (worstPlayer.killCount or 0)
      end
    end
  else
    for _, player in pairs(players) do
      topCount = topCount + 1
      rankedPlayers[topCount] = player
    end
    if topCount > 1 then
      table.sort(rankedPlayers, cmp)
    end
    if topCount > maxK then
      topCount = maxK
    end
  end

  local out = {}
  for i = 1, topCount do
    local p = rankedPlayers[i]
    out[i] = {
      rank = i,
      userId = p.userId,
      name = p.name or tostring(p.userId),
      score = isRespawn and (p.respawnCount or 0) or (p.killCount or 0),
      achievedAt = isRespawn and (p.respawnAchievedAt or 0.0) or (p.killAchievedAt or 0.0),
      isLeader = p.isLeader == true,
    }
  end
  return out
end

function LeaderboardStore:build_broadcast_payload(players, now, getPosFn)
  local leaderId = self.leaderUserId
  local leaderPlayer = leaderId and players[leaderId] or nil
  local leaderSnapshot = nil
  if leaderPlayer then
    local lx, ly, lz = nil, SPAWN_DEFAULT_Y, nil
    if getPosFn then
      lx, ly, lz = getPosFn(leaderId)
    end
    leaderSnapshot = {
      userId = leaderPlayer.userId,
      name = leaderPlayer.name or tostring(leaderPlayer.userId),
      killCount = leaderPlayer.killCount or 0,
      state = leaderPlayer.state or PLAYER_STATE_ALIVE,
      x = lx or 0.0,
      y = ly or SPAWN_DEFAULT_Y,
      z = lz or 0.0,
    }
  end

  return Protocol.build_room_leaderboards_payload({
    serverTime = now or 0.0,
    leaderUserId = leaderId,
    leader = leaderSnapshot,
    killBoard = self:get_room_board(players, "kill", LEADERBOARD_TOP_LIMIT),
    respawnBoard = self:get_room_board(players, "respawn", LEADERBOARD_TOP_LIMIT),
    globalKillBoard = self.globalKillBoard,
    globalRespawnBoard = self.globalRespawnBoard,
  })
end

local function enqueue_dirty_entry(queue, userId, board, delta, total, name)
  if not delta or delta <= 0 then
    return false
  end
  local key = tostring(userId) .. "#" .. board
  local existing = queue[key]
  if existing then
    existing.delta = existing.delta + delta
    existing.total = math.max(existing.total or 0, total or 0)
    if name then
      existing.name = name
    end
  else
    queue[key] = {
      key = key,
      userId = userId,
      board = board,
      delta = delta,
      total = total or delta,
      name = name or tostring(userId),
    }
  end
  return true
end

function LeaderboardStore:harvest_player(player)
  if is_virtual(player) then
    return false
  end
  local harvested = false
  local killDelta = player.dirtyKillDelta or 0
  if killDelta > 0 then
    player.dirtyKillDelta = 0
    if enqueue_dirty_entry(self.pendingQueue, player.userId, "kill", killDelta, player.totalKillCount, player.name) then
      harvested = true
    end
  end
  local respawnDelta = player.dirtyRespawnDelta or 0
  if respawnDelta > 0 then
    player.dirtyRespawnDelta = 0
    if enqueue_dirty_entry(self.pendingQueue, player.userId, "respawn", respawnDelta, player.totalRespawnCount, player.name) then
      harvested = true
    end
  end
  return harvested
end

local function collect_sorted_pending(queue)
  local list = {}
  for _, item in pairs(queue) do
    if item.delta and item.delta > 0 then
      list[#list + 1] = {
        key = item.key,
        userId = item.userId,
        board = item.board,
        delta = item.delta,
        total = item.total,
        name = item.name,
      }
    end
  end
  table.sort(list, function(a, b)
    if a.board ~= b.board then
      return a.board < b.board
    end
    return tostring(a.userId) < tostring(b.userId)
  end)
  return list
end

local function deduct_committed(queue, batch, failedList)
  local failedMap = {}
  if type(failedList) == "table" then
    for _, f in ipairs(failedList) do
      local fKey = f.key or (tostring(f.userId) .. "#" .. tostring(f.board))
      failedMap[fKey] = true
    end
  end
  local succeededCount = 0
  local failedCount = 0
  for _, item in ipairs(batch) do
    if failedMap[item.key] then
      failedCount = failedCount + 1
    else
      succeededCount = succeededCount + 1
      local qItem = queue[item.key]
      if qItem then
        qItem.delta = qItem.delta - item.delta
        if qItem.delta <= 0 then
          queue[item.key] = nil
        end
      end
    end
  end
  return succeededCount, failedCount
end

local function build_batch_entries(currentEntries, startIdx, endIdx, reason)
  local batch = {}
  for i = startIdx, endIdx do
    local src = currentEntries[i]
    batch[#batch + 1] = {
      key = src.key,
      userId = src.userId,
      board = src.board,
      delta = src.delta,
      total = src.total,
      name = src.name,
      reason = reason,
    }
  end
  return batch
end

function LeaderboardStore:_dispatch_batch(batch, tNow, force, storage)
  local targetStorage = storage or self.storage
  local pcallOk, saveOk, secondRes = pcall(targetStorage.save_board_scores, batch)
  if pcallOk and saveOk ~= false then
    return deduct_committed(self.pendingQueue, batch, nil), 0
  end
  if not force then
    self.backoffUntil = tNow + Config.BOARD_FLUSH_BACKOFF_SECONDS
  end
  if pcallOk and saveOk == false and type(secondRes) == "table" then
    return deduct_committed(self.pendingQueue, batch, secondRes)
  end
  return 0, #batch
end

function LeaderboardStore:_flush_queue(reason, now, force, storage)
  local targetStorage = storage or self.storage
  if not targetStorage or not targetStorage.save_board_scores then
    return { flushed = 0, failed = 0, skipped = true }
  end
  local tNow = now or 0.0
  if (not force) and tNow + TIME_EPS < self.backoffUntil then
    return { flushed = 0, failed = 0, deferred = true }
  end

  local entries = collect_sorted_pending(self.pendingQueue)
  if #entries == 0 then
    return { flushed = 0, failed = 0, skipped = true }
  end

  local batchSize = Config.BOARD_FLUSH_BATCH_SIZE
  local maxAttempts = force and 4 or 1
  local totalFlushed = 0
  local lastFailed = 0

  for attempt = 1, maxAttempts do
    local currentEntries = (attempt == 1) and entries or collect_sorted_pending(self.pendingQueue)
    if #currentEntries == 0 then
      lastFailed = 0
      break
    end
    lastFailed = 0
    for startIdx = 1, #currentEntries, batchSize do
      local endIdx = math.min(#currentEntries, startIdx + batchSize - 1)
      local batch = build_batch_entries(currentEntries, startIdx, endIdx, reason)
      local okCount, failCount = self:_dispatch_batch(batch, tNow, force, targetStorage)
      totalFlushed = totalFlushed + okCount
      lastFailed = lastFailed + failCount
    end
    if lastFailed == 0 then
      break
    end
  end

  return {
    flushed = totalFlushed,
    failed = lastFailed,
    skipped = false,
  }
end

function LeaderboardStore:flush_player(player, reason, now, storage)
  local hasPlayerDirty = self:harvest_player(player)
  if (not hasPlayerDirty) and (reason ~= "leave" or next(self.pendingQueue) == nil) then
    return { flushed = 0, failed = 0, skipped = true }
  end
  return self:_flush_queue(reason, now, false, storage)
end

function LeaderboardStore:flush_dirty_batch(players, reason, now, force, storage)
  if players then
    for _, player in pairs(players) do
      self:harvest_player(player)
    end
  end
  local targetStorage = storage or self.storage
  return self:_flush_queue(reason, now, force == true, targetStorage)
end

function LeaderboardStore:step_flush(players, now, storage)
  local ticks = (self.flushTicks or 0) + 1
  if ticks < BOARD_FLUSH_TICKS then
    self.flushTicks = ticks
    return false, nil
  end
  self.flushTicks = 0
  return true, self:flush_dirty_batch(players, "periodic", now, false, storage)
end

function LeaderboardStore:_resolve_entry_name(rankKey, storage)
  local known = self.knownPlayerNames[rankKey]
  if known ~= nil then
    self.resolvedDisplayNames[rankKey] = known
    return known
  end
  local cached = self.resolvedDisplayNames[rankKey]
  if cached ~= nil then
    return cached
  end
  local targetStorage = storage or self.storage
  local resolved = nil
  if targetStorage and type(targetStorage.resolve_display_name) == "function" then
    local ok, value = pcall(targetStorage.resolve_display_name, rankKey, nil)
    if ok and type(value) == "string" and value ~= "" then
      resolved = value
    end
  end
  if resolved == nil or resolved == "" then
    resolved = rankKey
  end
  self.resolvedDisplayNames[rankKey] = resolved
  return resolved
end

function LeaderboardStore:_normalize_global_rows(rows, limit, storage)
  local out = {}
  if type(rows) ~= "table" then
    return out
  end
  local maxRows = limit or LEADERBOARD_TOP_LIMIT
  for i = 1, #rows do
    if #out >= maxRows then
      break
    end
    local item = rows[i]
    if type(item) == "table" and item.rank_key ~= nil then
      local rankKey = tostring(item.rank_key)
      if rankKey ~= "" then
        local nextRank = #out + 1
        local ranking = tonumber(item.ranking)
        local score = tonumber(item.score)
        local name = self:_resolve_entry_name(rankKey, storage)
        out[nextRank] = {
          rank = ranking or nextRank,
          rank_key = rankKey,
          userId = rankKey,
          score = score or 0,
          name = name,
        }
      end
    end
  end
  return out
end

function LeaderboardStore:refresh_global_boards(storage)
  if self.closed then
    return false
  end
  local targetStorage = storage or self.storage
  if not targetStorage then
    return false
  end
  self.globalRefreshSeq = (self.globalRefreshSeq or 0) + 1
  local seq = self.globalRefreshSeq
  local pending = {
    killDone = false,
    respawnDone = false,
    killRows = {},
    respawnRows = {},
  }
  local limit = LEADERBOARD_TOP_LIMIT

  local function finish(kind, rows)
    if not self:_is_global_refresh_current(seq) then
      return
    end
    local list = type(rows) == "table" and rows or {}
    if kind == "kill" then
      pending.killDone = true
      pending.killRows = list
    else
      pending.respawnDone = true
      pending.respawnRows = list
    end
    if not (pending.killDone and pending.respawnDone) then
      return
    end
    local killEntries = self:_normalize_global_rows(pending.killRows, limit, targetStorage)
    if not self:_is_global_refresh_current(seq) then
      return
    end
    local respawnEntries = self:_normalize_global_rows(pending.respawnRows, limit, targetStorage)
    if not self:_is_global_refresh_current(seq) then
      return
    end
    self.globalKillBoard = killEntries
    self.globalRespawnBoard = respawnEntries
    self.globalBoardsDirty = true
  end

  local function fetch(kind, archiveName)
    local archiveId = nil
    if type(targetStorage.resolve_archive_id) == "function" then
      local ok, id = pcall(targetStorage.resolve_archive_id, archiveName)
      if ok then
        archiveId = id
      end
    end
    if archiveId == nil then
      finish(kind, {})
      return
    end
    if type(targetStorage.fetch_embed_rank_async) == "function" then
      local ok = pcall(targetStorage.fetch_embed_rank_async, archiveId, limit, function(rows)
        finish(kind, rows)
      end)
      if ok then
        return
      end
      finish(kind, {})
      return
    end
    if type(targetStorage.fetch_embed_rank) == "function" then
      local ok, rows = pcall(targetStorage.fetch_embed_rank, archiveId, limit)
      finish(kind, ok and rows or {})
      return
    end
    finish(kind, {})
  end

  fetch("kill", Config.GLOBAL_ARCHIVE_NAMES.KILL)
  fetch("respawn", Config.GLOBAL_ARCHIVE_NAMES.RESPAWN)
  return true
end

function LeaderboardStore:_is_global_refresh_current(seq)
  return (not self.closed) and seq == self.globalRefreshSeq
end

function LeaderboardStore:consume_global_boards_dirty()
  if self.globalBoardsDirty ~= true then
    return false
  end
  self.globalBoardsDirty = false
  return true
end

function LeaderboardStore:step_global_refresh(_now, storage)
  if self.closed then
    return false
  end
  local ticks = (self.globalRefreshTicks or 0) + 1
  if ticks < Config.GLOBAL_LEADERBOARD_REFRESH_TICKS then
    self.globalRefreshTicks = ticks
    return false
  end
  self.globalRefreshTicks = 0
  self:refresh_global_boards(storage)
  return true
end

function LeaderboardStore:close()
  self.closed = true
  self.globalRefreshSeq = (self.globalRefreshSeq or 0) + 1
  self.globalBoardsDirty = false
end

return LeaderboardStore
