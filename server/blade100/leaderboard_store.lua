-- 榜首裁决、悬赏触发与房间/全服排行榜存储管理（R-029b, R-054）
local Config = require("common.blade100.config")

local LeaderboardStore = {}
LeaderboardStore.__index = LeaderboardStore

local TIME_EPS = 1e-9

local function is_dummy(player)
  return player == nil or player.isDummy == true or Config.is_dummy_user_id(player.userId)
end

local function is_better_rank_entry(a, b)
  if a.score ~= b.score then
    return a.score > b.score
  end
  if math.abs(a.achievedAt - b.achievedAt) > TIME_EPS then
    return a.achievedAt < b.achievedAt
  end
  if a.achievedSeq ~= b.achievedSeq then
    return a.achievedSeq < b.achievedSeq
  end
  return tostring(a.userId) < tostring(b.userId)
end

function LeaderboardStore.new(host)
  local self = setmetatable({}, LeaderboardStore)
  self.host = host
  self.leaderUserId = nil
  self.seq = 0
  self.globalKillBoard = {}
  self.globalRespawnBoard = {}
  self.pendingQueue = {}
  self.backoffUntil = 0.0
  self.flushTicks = 0
  self:refresh_global_boards(host)
  return self
end

function LeaderboardStore:_next_seq()
  self.seq = self.seq + 1
  return self.seq
end

---玩家入房时初始化排行榜达成时间与脏增量字段
function LeaderboardStore:on_player_join(player, now)
  local tNow = now or 0.0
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

---记录击杀事件（只累增脏标记，绝不直写数据库）并判定是否击杀当前榜首；假人击杀与被杀绝不累增全服脏增量
function LeaderboardStore:on_kill(killer, victim, now)
  local tNow = now or 0.0
  local prevLeaderId = self.leaderUserId
  local wasLeaderKill = (victim ~= nil) and (prevLeaderId ~= nil) and (victim.userId == prevLeaderId)
  if killer then
    killer.killAchievedAt = tNow
    killer.killAchievedSeq = self:_next_seq()
    if (not is_dummy(killer)) and (not is_dummy(victim)) then
      killer.totalKillCount = (killer.totalKillCount or 0) + 1
      killer.dirtyKillDelta = (killer.dirtyKillDelta or 0) + 1
    end
  end
  return {
    wasLeaderKill = wasLeaderKill,
    previousLeaderId = prevLeaderId,
  }
end

---记录复活事件（更新会话成就时间与全服历史累计脏增量，不破坏 R-050 单次会话 respawnCount；跳过假人）
function LeaderboardStore:on_respawn(player, now)
  if is_dummy(player) then
    return
  end
  local tNow = now or 0.0
  player.totalRespawnCount = (player.totalRespawnCount or 0) + 1
  player.dirtyRespawnDelta = (player.dirtyRespawnDelta or 0) + 1
  player.respawnAchievedAt = tNow
  player.respawnAchievedSeq = self:_next_seq()
end

---重算房间榜首（人屠榜第 1 名且击杀数 >= 1，同分按先达成时间升序）并同步所有玩家 isLeader 标记
function LeaderboardStore:recompute_leader(players)
  local bestPlayer = nil
  local bestCandidate = nil

  for _, player in pairs(players) do
    local kills = player.killCount or 0
    if kills >= Config.LEADER_MIN_KILLS then
      local cand = {
        userId = player.userId,
        score = kills,
        achievedAt = player.killAchievedAt or 0.0,
        achievedSeq = player.killAchievedSeq or 0,
      }
      if not bestCandidate or is_better_rank_entry(cand, bestCandidate) then
        bestCandidate = cand
        bestPlayer = player
      end
    end
  end

  local prevLeaderId = self.leaderUserId
  local newLeaderId = bestPlayer and bestPlayer.userId or nil
  self.leaderUserId = newLeaderId

  for _, player in pairs(players) do
    player.isLeader = (newLeaderId ~= nil) and (player.userId == newLeaderId)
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

---从升级道具 1~6 中随机抽取 1 项作为击杀榜首悬赏奖励（R-029b）
function LeaderboardStore:roll_bounty_upgrade(randFn)
  local minT = Config.LEADER_BOUNTY_UPGRADE_MIN
  local maxT = Config.LEADER_BOUNTY_UPGRADE_MAX
  local span = maxT - minT + 1
  local fn = randFn or (self.host and self.host.rand)
  local r = math.max(0.0, math.min(1.0 - 1e-12, fn()))
  return minT + math.floor(r * span)
end

---构建房间实时人屠榜或复活榜排序快照（降序 + 先达成时间升序，截断 TopN）
function LeaderboardStore:get_room_board(players, boardKind, limit)
  local isRespawn = boardKind == "respawn"
  local rows = {}
  for _, player in pairs(players) do
    rows[#rows + 1] = {
      userId = player.userId,
      name = player.name or tostring(player.userId),
      score = isRespawn and (player.respawnCount or 0) or (player.killCount or 0),
      achievedAt = isRespawn and (player.respawnAchievedAt or 0.0) or (player.killAchievedAt or 0.0),
      achievedSeq = isRespawn and (player.respawnAchievedSeq or 0) or (player.killAchievedSeq or 0),
      isLeader = player.isLeader == true,
    }
  end
  if #rows > 1 then
    table.sort(rows, is_better_rank_entry)
  end

  local maxRows = math.min(#rows, limit or Config.LEADERBOARD_TOP_LIMIT)
  local out = {}
  for i = 1, maxRows do
    local r = rows[i]
    out[i] = {
      rank = i,
      userId = r.userId,
      name = r.name,
      score = r.score,
      achievedAt = r.achievedAt,
      isLeader = r.isLeader,
    }
  end
  return out
end

---构造每 3.0s 广播给客户端的四大排行榜与榜首实时状态载荷（R-029b, R-054）
function LeaderboardStore:build_broadcast_payload(players, now, getPosFn)
  local leaderId = self.leaderUserId
  local leaderPlayer = leaderId and players[leaderId] or nil
  local leaderSnapshot = nil
  if leaderPlayer then
    local lx, ly, lz = nil, Config.SPAWN_DEFAULT_Y, nil
    if getPosFn then
      lx, ly, lz = getPosFn(leaderId)
    end
    leaderSnapshot = {
      userId = leaderPlayer.userId,
      name = leaderPlayer.name or tostring(leaderPlayer.userId),
      killCount = leaderPlayer.killCount or 0,
      state = leaderPlayer.state or Config.PLAYER_STATE.ALIVE,
      x = lx or 0.0,
      y = ly or Config.SPAWN_DEFAULT_Y,
      z = lz or 0.0,
    }
  end

  return {
    kind = "room_leaderboards",
    serverTime = now or 0.0,
    leaderUserId = leaderId,
    leader = leaderSnapshot,
    killBoard = self:get_room_board(players, "kill", Config.LEADERBOARD_TOP_LIMIT),
    respawnBoard = self:get_room_board(players, "respawn", Config.LEADERBOARD_TOP_LIMIT),
    globalKillBoard = self.globalKillBoard,
    globalRespawnBoard = self.globalRespawnBoard,
    platformBoards = Config.PLATFORM_BOARDS,
  }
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

function LeaderboardStore:_harvest_player(player)
  if is_dummy(player) then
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

function LeaderboardStore:_dispatch_batch(batch, tNow, force, host)
  local targetHost = host or self.host
  local pcallOk, saveOk, secondRes = pcall(targetHost.save_board_scores, batch)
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

function LeaderboardStore:_flush_queue(reason, now, force, host)
  local targetHost = host or self.host
  if not targetHost or not targetHost.save_board_scores then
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
      local okCount, failCount = self:_dispatch_batch(batch, tNow, force, targetHost)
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

---在玩家死亡结算或离房时刷出其脏数据（无脏数据且无待重试积压时不发起空写）
function LeaderboardStore:flush_player(player, reason, now, host)
  local hasPlayerDirty = self:_harvest_player(player)
  if (not hasPlayerDirty) and (reason ~= "leave" or next(self.pendingQueue) == nil) then
    return { flushed = 0, failed = 0, skipped = true }
  end
  return self:_flush_queue(reason, now, false, host)
end

---60s 周期批量刷盘或 BindToClose 关服全量兜底刷盘（R-054）
function LeaderboardStore:flush_dirty_batch(players, reason, now, force, host)
  if players then
    for _, player in pairs(players) do
      self:_harvest_player(player)
    end
  end
  local targetHost = host or self.host
  local result = self:_flush_queue(reason, now, force == true, targetHost)
  if reason == "periodic" then
    self:refresh_global_boards(targetHost)
  end
  return result
end

---推进 60s 周期刷盘计数：到点无论是否有待刷脏增量均刷新全服 Top10（R-054）
function LeaderboardStore:step_flush(players, now, host)
  self.flushTicks = (self.flushTicks or 0) + 1
  if self.flushTicks < Config.BOARD_FLUSH_TICKS then
    return false, nil
  end
  self.flushTicks = 0
  return true, self:flush_dirty_batch(players, "periodic", now, false, host)
end

---节流刷新全服 OrderedDataStore Top10 缓存
function LeaderboardStore:refresh_global_boards(host)
  local targetHost = host or self.host
  if not targetHost or not targetHost.load_board_top then
    return
  end
  local okKill, killTop = pcall(targetHost.load_board_top, "kill", Config.LEADERBOARD_TOP_LIMIT)
  if okKill and type(killTop) == "table" then
    self.globalKillBoard = killTop
  end
  local okResp, respTop = pcall(targetHost.load_board_top, "respawn", Config.LEADERBOARD_TOP_LIMIT)
  if okResp and type(respTop) == "table" then
    self.globalRespawnBoard = respTop
  end
end

return LeaderboardStore
