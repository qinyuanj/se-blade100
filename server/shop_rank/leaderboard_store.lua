local KernelApi = require("common.kernel.api")
local Config = KernelApi.Config
local KillBoardSort = KernelApi.KillBoardSort
local ArchiveValues = KernelApi.ArchiveValues
local LeaderboardRows = KernelApi.LeaderboardRows
local Protocol = require("common.protocol.api").Protocol

local LeaderboardStore = {}
LeaderboardStore.__index = LeaderboardStore

local TIME_EPS = 1e-9
local abs = math.abs
local floor = math.floor
local tostring = tostring
local LEADER_MIN_KILLS = Config.LEADER_MIN_KILLS
local LEADERBOARD_TOP_LIMIT = Config.LEADERBOARD_TOP_LIMIT
local GLOBAL_ARCHIVE_FLUSH_DELAY_SECONDS = Config.GLOBAL_ARCHIVE_FLUSH_DELAY_SECONDS
local GLOBAL_ARCHIVE_FLUSH_MAX_WAIT_SECONDS = Config.GLOBAL_ARCHIVE_FLUSH_MAX_WAIT_SECONDS
local GLOBAL_ARCHIVE_FLUSH_MAX_PLAYERS_PER_FRAME = Config.GLOBAL_ARCHIVE_FLUSH_MAX_PLAYERS_PER_FRAME
local GLOBAL_ARCHIVE_FLUSH_MAX_RETRIES = Config.GLOBAL_ARCHIVE_FLUSH_MAX_RETRIES
local GLOBAL_ARCHIVE_LOAD_MAX_RETRIES = Config.GLOBAL_ARCHIVE_LOAD_MAX_RETRIES
local GLOBAL_ARCHIVE_FLUSH_BACKOFF_SECONDS = Config.GLOBAL_ARCHIVE_FLUSH_BACKOFF_SECONDS
local GLOBAL_LEADERBOARD_REFRESH_SECONDS = Config.GLOBAL_LEADERBOARD_REFRESH_SECONDS
local SPAWN_DEFAULT_Y = Config.SPAWN_DEFAULT_Y
local PLAYER_STATE_ALIVE = Config.PLAYER_STATE.ALIVE
local ARCHIVE_KINDS = { "kill", "respawn" }
local TELEMETRY_LOAD_EVENT = "Blade100_ArchiveLoad"
local TELEMETRY_SAVE_EVENT = "Blade100_ArchiveSave"
local TELEMETRY_EMBED_EVENT = "Blade100_EmbedRank"
local TELEMETRY_SAVE_INTERVAL_SECONDS = 30.0
local TELEMETRY_ERR_INTERVAL_SECONDS = 10.0
local TELEMETRY_EMBED_INTERVAL_SECONDS = 60.0

local function is_dummy(player)
  return player == nil or player.isDummy == true or Config.is_dummy_user_id(player.userId)
end

local function is_bot(player)
  return player ~= nil and (player.isBot == true or Config.is_bot_user_id(player.userId))
end

local function is_virtual(player)
  return is_dummy(player) or is_bot(player)
end

local function is_real_player(player)
  return player ~= nil and player.userId ~= nil and not is_virtual(player)
end

local function new_archive_item()
  return {
    configured = true,
    loaded = false,
    base = 0,
    delta = 0,
    dirty = false,
    loadFailures = 0,
    nextLoadAt = 0.0,
    writeFailures = 0,
    nextRetryAt = 0.0,
    inFlight = false,
    pendingSentValue = nil,
    pendingSentDelta = 0,
    pendingSentAt = 0.0,
    pendingSentEpoch = nil,
  }
end

local function reset_archive_item(item)
  item.configured = true
  item.loaded = false
  item.base = 0
  item.delta = 0
  item.dirty = false
  item.loadFailures = 0
  item.nextLoadAt = 0.0
  item.writeFailures = 0
  item.nextRetryAt = 0.0
  item.inFlight = false
  item.pendingSentValue = nil
  item.pendingSentDelta = 0
  item.pendingSentAt = 0.0
  item.pendingSentEpoch = nil
end

local function has_valid_session_token(player)
  if type(player) ~= "table" then
    return false
  end
  local token = player._hostSession
  if type(token) ~= "table" or token.active ~= true then
    return false
  end
  if token.userId == nil or tostring(token.userId) ~= tostring(player.userId) then
    return false
  end
  return true
end

local function is_valid_archive_session(player, state)
  if not has_valid_session_token(player) then
    return false
  end
  if state == nil then
    return true
  end
  if state.sessionActive == false then
    return false
  end
  if state.sessionToken == nil or state.sessionToken ~= player._hostSession then
    return false
  end
  if state.sessionUserId ~= nil and tostring(state.sessionUserId) ~= tostring(player.userId) then
    return false
  end
  return true
end

local function new_archive_state()
  return {
    kill = new_archive_item(),
    respawn = new_archive_item(),
    firstPendingAt = nil,
    lastScoredAt = 0.0,
    cancelEpoch = 0,
    sessionActive = false,
    sessionToken = nil,
    sessionUserId = nil,
    loadTelemetrySent = false,
    lastLoadErrTelemetryAt = -1e9,
    firstSaveLogged = false,
    lastSaveTelemetryAt = -1e9,
    lastSaveErrTelemetryAt = -1e9,
  }
end

local function reset_archive_state(player)
  local state = player.globalArchive
  if state == nil then
    state = new_archive_state()
    player.globalArchive = state
  else
    reset_archive_item(state.kill)
    reset_archive_item(state.respawn)
    state.firstPendingAt = nil
    state.lastScoredAt = 0.0
    state.cancelEpoch = (state.cancelEpoch or 0) + 1
    state.loadTelemetrySent = false
    state.lastLoadErrTelemetryAt = -1e9
    state.firstSaveLogged = false
    state.lastSaveTelemetryAt = -1e9
    state.lastSaveErrTelemetryAt = -1e9
  end
  state.sessionToken = player._hostSession
  state.sessionUserId = player.userId
  state.sessionActive = has_valid_session_token(player)
  return state
end

local function refresh_legacy_dirty_fields(player)
  local state = player.globalArchive
  if state == nil then
    player.dirtyKillDelta = 0
    player.dirtyRespawnDelta = 0
    return
  end
  player.dirtyKillDelta = (state.kill.configured ~= false) and state.kill.delta or 0
  player.dirtyRespawnDelta = (state.respawn.configured ~= false) and state.respawn.delta or 0
end

local function has_dirty_archive(state)
  if state == nil then
    return false
  end
  for i = 1, #ARCHIVE_KINDS do
    local item = state[ARCHIVE_KINDS[i]]
    if item.configured ~= false and item.dirty then
      return true
    end
  end
  return false
end

local function refresh_pending_anchors(state)
  if not has_dirty_archive(state) then
    state.firstPendingAt = nil
    state.lastScoredAt = 0.0
  end
end

local function mark_item_dirty(item)
  if item.configured == false then
    return
  end
  if item.dirty then
    if not item.loaded then
      if item.loadFailures > GLOBAL_ARCHIVE_LOAD_MAX_RETRIES then
        item.loadFailures = 0
        item.nextLoadAt = 0.0
      end
    elseif item.writeFailures > GLOBAL_ARCHIVE_FLUSH_MAX_RETRIES then
      item.writeFailures = 0
      item.nextRetryAt = 0.0
    end
    return
  end
  item.dirty = true
  item.writeFailures = 0
  item.nextRetryAt = 0.0
end

local function mark_global_archive_dirty(player, kind, now)
  local state = player.globalArchive
  if state == nil then
    state = reset_archive_state(player)
  end
  local item = state[kind]
  if item == nil or item.configured == false then
    return
  end
  local tNow = now or 0.0
  if
    state.firstPendingAt == nil
    or (tNow - state.lastScoredAt) > GLOBAL_ARCHIVE_FLUSH_MAX_WAIT_SECONDS
  then
    state.firstPendingAt = tNow
  end
  state.lastScoredAt = tNow
  item.delta = item.delta + 1
  mark_item_dirty(item)
  refresh_legacy_dirty_fields(player)
end

local function item_result_ok(result, kind, saveOk)
  if type(result) == "table" and type(result[kind]) == "table" then
    return result[kind].ok == true
  end
  return saveOk == true
end

local function apply_save_success(item, sentValue, sentDelta)
  item.inFlight = false
  item.pendingSentValue = nil
  item.pendingSentDelta = 0
  item.pendingSentEpoch = nil
  item.base = sentValue
  item.delta = item.delta - sentDelta
  if item.delta < 0 then
    item.delta = 0
  end
  if item.delta == 0 then
    item.dirty = false
  end
  item.writeFailures = 0
  item.nextRetryAt = 0.0
end

local function apply_save_failure(item, now)
  item.inFlight = false
  item.pendingSentValue = nil
  item.pendingSentDelta = 0
  item.pendingSentEpoch = nil
  item.writeFailures = item.writeFailures + 1
  item.nextRetryAt = (now or 0.0) + GLOBAL_ARCHIVE_FLUSH_BACKOFF_SECONDS * item.writeFailures
end

local function item_retry_eligible(item, tNow)
  if not item.loaded then
    if item.loadFailures > GLOBAL_ARCHIVE_LOAD_MAX_RETRIES then
      return false
    end
    if tNow + TIME_EPS < item.nextLoadAt then
      return false
    end
    return true
  end
  if item.writeFailures > GLOBAL_ARCHIVE_FLUSH_MAX_RETRIES then
    return false
  end
  if tNow + TIME_EPS < item.nextRetryAt then
    return false
  end
  return true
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

local on_archive_save_complete

function LeaderboardStore.new(storage, clock, platform)
  local self = setmetatable({}, LeaderboardStore)
  self.storage = storage
  self.clock = clock
  self.platform = platform
  self.leaderUserId = nil
  self.seq = 0
  self.globalKillBoard = {}
  self.globalRespawnBoard = {}
  self.globalBoardsDirty = false
  self.globalRefreshSeq = 0
  self.globalRefreshDueAt = nil
  self.resolvedDisplayNames = {}
  self.failedDisplayNames = {}
  self.knownPlayerNames = {}
  self.pendingDisplayNames = {}
  self.displayNameRequestSeq = {}
  self.activeArchivePlayers = {}
  self.closed = false
  self.frameHadSettlement = false
  self._lastEmbedTelemetryAt = -1e9
  self._flushScratch = {}
  self._flushScratchCount = 0
  self._stepFlushResult = {
    flushed = 0,
    failed = 0,
    skipped = true,
  }
  self._onArchiveSaveComplete = function(player, killValue, respawnValue, saveOk, result)
    on_archive_save_complete(self, player, killValue, respawnValue, saveOk, result)
  end
  if clock ~= nil then
    local ok, value = pcall(function()
      return clock.now()
    end)
    if ok and type(value) == "number" and value == value and value > -math.huge and value < math.huge then
      self.globalRefreshDueAt = value + GLOBAL_LEADERBOARD_REFRESH_SECONDS
    end
  end
  self:refresh_global_boards(storage)
  return self
end

function LeaderboardStore:_now_safe(fallbackNow)
  if type(fallbackNow) == "number" and fallbackNow == fallbackNow and fallbackNow > -math.huge and fallbackNow < math.huge then
    return fallbackNow
  end
  if self.clock ~= nil then
    local ok, value = pcall(function()
      return self.clock.now()
    end)
    if ok and type(value) == "number" and value == value and value > -math.huge and value < math.huge then
      return value
    end
  end
  return 0.0
end

function LeaderboardStore:_log_event(player, eventName, value, field1, field2, field3)
  local platform = self.platform
  if type(platform) ~= "table" then
    return false
  end
  local logFn = platform.log_custom_event
  if type(logFn) ~= "function" then
    return false
  end
  if not is_real_player(player) then
    return false
  end
  local customData = {
    CustomField01 = field1,
    CustomField02 = field2,
    CustomField03 = field3,
  }
  local ok, sent = pcall(logFn, player, eventName, value, customData)
  return ok and sent == true
end

function LeaderboardStore:_pick_telemetry_player()
  local bestUid = nil
  local bestPlayer = nil
  local hasScored = false
  for uid, player in pairs(self.activeArchivePlayers or {}) do
    if is_real_player(player) and is_valid_archive_session(player, player.globalArchive) then
      local state = player.globalArchive
      if state and state.kill and state.kill.loaded and (state.kill.base or 0) > 0 then
        hasScored = true
      end
      if bestUid == nil or uid < bestUid then
        bestUid = uid
        bestPlayer = player
      end
    end
  end
  return bestPlayer, hasScored
end

function LeaderboardStore:_report_embed_refresh(issue, killCount, respawnCount)
  local tag = issue
  if tag == nil then
    if killCount > 0 then
      return
    end
    local _, hasScored = self:_pick_telemetry_player()
    if not hasScored then
      return
    end
    tag = "empty_with_scored_player"
  end
  local tNow = self:_now_safe(nil)
  if tNow - (self._lastEmbedTelemetryAt or -1e9) < TELEMETRY_EMBED_INTERVAL_SECONDS then
    return
  end
  local telemetryPlayer = self:_pick_telemetry_player()
  if telemetryPlayer == nil then
    return
  end
  self._lastEmbedTelemetryAt = tNow
  self:_log_event(
    telemetryPlayer,
    TELEMETRY_EMBED_EVENT,
    #self.globalKillBoard,
    tag,
    string.format("k=%d|r=%d", killCount, respawnCount),
    "embed"
  )
end

local function format_archive_totals(state)
  local kTotal = (state.kill.base or 0) + (state.kill.delta or 0)
  local rTotal = (state.respawn.base or 0) + (state.respawn.delta or 0)
  return string.format("k=%d|r=%d", kTotal, rTotal), kTotal
end

function LeaderboardStore:_next_seq()
  self.seq = self.seq + 1
  return self.seq
end

local function end_archive_player_session(self, player)
  if player == nil then
    return
  end
  local state = player.globalArchive
  if state ~= nil then
    state.sessionActive = false
    state.cancelEpoch = (state.cancelEpoch or 0) + 1
  end
  if player.userId ~= nil and self.activeArchivePlayers ~= nil then
    local uid = tostring(player.userId)
    if self.activeArchivePlayers[uid] == player then
      self.activeArchivePlayers[uid] = nil
    end
  end
end

function LeaderboardStore:_try_load_archives(player, now, force, storage)
  local state = player.globalArchive
  if state == nil or not is_valid_archive_session(player, state) then
    return false
  end
  local tNow = now or 0.0
  local targetStorage = storage or self.storage
  local loadOk = false
  local result = nil
  local callErr = nil
  if targetStorage and type(targetStorage.load_player_archives) == "function" then
    local pcallOk, _, loadResult, errMsg = pcall(targetStorage.load_player_archives, player)
    if pcallOk and type(loadResult) == "table" then
      loadOk = true
      result = loadResult
      callErr = errMsg
    elseif not pcallOk then
      callErr = tostring(_)
    end
  end
  local loadedAny = false
  local healedAny = false
  local fallbackByName = false
  local unconfiguredAny = false
  local failedAny = false
  local hadPriorFailures = false
  local firstErrDetail = callErr
  for i = 1, #ARCHIVE_KINDS do
    local kind = ARCHIVE_KINDS[i]
    local item = state[kind]
    if item.configured ~= false then
      if (item.loadFailures or 0) > 0 then
        hadPriorFailures = true
      end
      local entry = loadOk and type(result) == "table" and result[kind] or nil
      if type(entry) == "table" then
        if entry.configured == false then
          unconfiguredAny = true
          item.configured = false
          item.loaded = false
          item.base = 0
          item.delta = 0
          item.dirty = false
          item.loadFailures = 0
          item.nextLoadAt = 0.0
          item.writeFailures = 0
          item.nextRetryAt = 0.0
          item.inFlight = false
          item.pendingSentValue = nil
          item.pendingSentDelta = 0
        elseif entry.ok == true and ArchiveValues.is_valid_count(entry.value) then
          if entry.fallback == "by_name" then
            fallbackByName = true
          end
          local loadedValue = entry.value
          local floorVal = 0
          if not player.permLoadFailed and type(player.archiveFloor) == "table" then
            local rawFloor = player.archiveFloor[kind]
            if ArchiveValues.is_valid_count(rawFloor) then
              floorVal = rawFloor
            end
          end
          if floorVal > loadedValue then
            item.configured = true
            item.loaded = true
            item.base = floorVal
            item.loadFailures = 0
            item.nextLoadAt = 0.0
            if state.firstPendingAt == nil then
              state.firstPendingAt = tNow
            end
            if state.lastScoredAt <= 0.0 then
              state.lastScoredAt = tNow
            end
            mark_item_dirty(item)
            healedAny = true
            loadedAny = true
          else
            item.configured = true
            item.loaded = true
            item.base = loadedValue
            item.loadFailures = 0
            item.nextLoadAt = 0.0
            if type(player.archiveFloor) == "table" and loadedValue > (player.archiveFloor[kind] or 0) then
              player.archiveFloor[kind] = loadedValue
            end
            if
              type(player._baselineArchiveFloor) == "table"
              and loadedValue > (player._baselineArchiveFloor[kind] or 0)
            then
              player._baselineArchiveFloor[kind] = loadedValue
            end
            loadedAny = true
          end
        else
          failedAny = true
          if firstErrDetail == nil and entry.error ~= nil then
            firstErrDetail = tostring(entry.error)
          end
          item.configured = true
          item.loaded = false
          local failures = item.loadFailures + 1
          item.loadFailures = failures
          if not force then
            item.nextLoadAt = tNow + GLOBAL_ARCHIVE_FLUSH_BACKOFF_SECONDS * failures
          end
        end
      else
        failedAny = true
        item.loaded = false
        local failures = item.loadFailures + 1
        item.loadFailures = failures
        if not force then
          item.nextLoadAt = tNow + GLOBAL_ARCHIVE_FLUSH_BACKOFF_SECONDS * failures
        end
      end
    end
  end
  refresh_pending_anchors(state)
  refresh_legacy_dirty_fields(player)
  local summary, killTotal = format_archive_totals(state)
  if healedAny then
    state.loadTelemetrySent = true
    self:_log_event(player, TELEMETRY_LOAD_EVENT, killTotal, "floor_heal", summary, fallbackByName and "by_name" or "ok")
  elseif fallbackByName then
    state.loadTelemetrySent = true
    self:_log_event(player, TELEMETRY_LOAD_EVENT, killTotal, "fallback_by_name", summary, "ok")
  elseif failedAny then
    if tNow - (state.lastLoadErrTelemetryAt or -1e9) >= TELEMETRY_SAVE_INTERVAL_SECONDS then
      state.lastLoadErrTelemetryAt = tNow
      self:_log_event(player, TELEMETRY_LOAD_EVENT, killTotal, "load_fail", summary, firstErrDetail or "load_failed")
    end
  elseif unconfiguredAny and not state.loadTelemetrySent then
    state.loadTelemetrySent = true
    self:_log_event(player, TELEMETRY_LOAD_EVENT, killTotal, "unconfigured", summary, "partial_or_none")
  elseif loadedAny and not state.loadTelemetrySent then
    if hadPriorFailures then
      state.loadTelemetrySent = true
      self:_log_event(player, TELEMETRY_LOAD_EVENT, killTotal, "retry_ok", summary, "ok")
    elseif ((state.kill.base or 0) + (state.respawn.base or 0)) > 0 then
      state.loadTelemetrySent = true
      self:_log_event(player, TELEMETRY_LOAD_EVENT, killTotal, "loaded_nonzero", summary, "ok")
    end
  end
  return loadedAny
end

function LeaderboardStore:on_player_join(player, now)
  local tNow = now or 0.0
  if player == nil then
    return
  end
  if player.userId ~= nil and not is_virtual(player) then
    local uidKey = tostring(player.userId)
    local previousActive = self.activeArchivePlayers[uidKey]
    if previousActive ~= nil and previousActive ~= player then
      local previousState = previousActive.globalArchive
      if previousState ~= nil then
        previousState.sessionActive = false
        previousState.cancelEpoch = (previousState.cancelEpoch or 0) + 1
      end
    end
    self.activeArchivePlayers[uidKey] = player
    local displayName = player.name
    local uidStr = tostring(player.userId)
    self.displayNameRequestSeq[uidStr] = (self.displayNameRequestSeq[uidStr] or 0) + 1
    self.pendingDisplayNames[uidStr] = nil
    if type(displayName) == "string" and displayName ~= "" and displayName ~= uidStr then
      self.knownPlayerNames[uidStr] = displayName
      self.resolvedDisplayNames[uidStr] = displayName
      self.failedDisplayNames[uidStr] = nil
      for _, board in ipairs({ self.globalKillBoard, self.globalRespawnBoard }) do
        for i = 1, #board do
          local entry = board[i]
          if tostring(entry.rank_key) == uidStr or tostring(entry.userId) == uidStr then
            if entry.name ~= displayName then
              entry.name = displayName
              self.globalBoardsDirty = true
            end
          end
        end
      end
    end
  end
  local seq = self:_next_seq()
  player.killAchievedAt = tNow
  player.killAchievedSeq = seq
  player.respawnAchievedAt = tNow
  player.respawnAchievedSeq = seq
  reset_archive_state(player)
  refresh_legacy_dirty_fields(player)
  player.isLeader = false
  if is_real_player(player) then
    self:_try_load_archives(player, tNow, false)
  end
end

function LeaderboardStore:on_kill(killer, victim, now)
  local tNow = now or 0.0
  if is_real_player(killer) or is_real_player(victim) then
    self.frameHadSettlement = true
  end
  local prevLeaderId = self.leaderUserId
  local wasLeaderKill = (victim ~= nil) and (prevLeaderId ~= nil) and (victim.userId == prevLeaderId)
  if killer then
    killer.killAchievedAt = tNow
    killer.killAchievedSeq = self:_next_seq()
    local validVictim = is_real_player(victim) or (is_bot(victim) and not is_dummy(victim))
    local allowGlobal = is_real_player(killer)
      and validVictim
      and killer ~= victim
      and tostring(killer.userId) ~= tostring(victim and victim.userId)
    if allowGlobal then
      mark_global_archive_dirty(killer, "kill", tNow)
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
  player.killCount = math.max(0, floor(killCount or 0))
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
  if not is_real_player(player) then
    return
  end
  self.frameHadSettlement = true
  mark_global_archive_dirty(player, "respawn", tNow)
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
  return minT + floor(r * span)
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

local function compare_player_uid(a, b)
  return tostring(a.userId) < tostring(b.userId)
end

local function is_eligible_for_auto_flush(player, now, blocked)
  local state = player.globalArchive
  if not has_dirty_archive(state) or not is_valid_archive_session(player, state) then
    return false
  end
  local tNow = now or 0.0
  if state.firstPendingAt ~= nil then
    local maxWait = tNow + TIME_EPS >= state.firstPendingAt + GLOBAL_ARCHIVE_FLUSH_MAX_WAIT_SECONDS
    if not maxWait and tNow + TIME_EPS < state.lastScoredAt + GLOBAL_ARCHIVE_FLUSH_DELAY_SECONDS then
      return false
    end
  end
  if blocked then
    return false
  end
  local anyInFlight = false
  local anyReady = false
  for i = 1, #ARCHIVE_KINDS do
    local item = state[ARCHIVE_KINDS[i]]
    if item.configured ~= false then
      if item.inFlight then
        anyInFlight = true
      elseif item.dirty and item_retry_eligible(item, tNow) then
        anyReady = true
      end
    end
  end
  return anyReady and not anyInFlight
end

function LeaderboardStore:_flush_one_player(player, now, force, storage)
  if not is_real_player(player) then
    return "skipped"
  end
  local state = player.globalArchive
  if state == nil or not has_dirty_archive(state) then
    return "skipped"
  end
  if not is_valid_archive_session(player, state) then
    return "skipped"
  end
  state.cancelEpoch = (state.cancelEpoch or 0) + 1
  local tNow = now or 0.0
  local needLoad = false
  for i = 1, #ARCHIVE_KINDS do
    local item = state[ARCHIVE_KINDS[i]]
    if item.configured ~= false and item.dirty and not item.loaded then
      needLoad = true
      break
    end
  end
  if needLoad then
    self:_try_load_archives(player, tNow, force, storage)
  end
  if not has_dirty_archive(state) then
    return "skipped"
  end
  local anyDirtyReady = false
  for i = 1, #ARCHIVE_KINDS do
    local item = state[ARCHIVE_KINDS[i]]
    if item.configured ~= false and item.dirty and item.loaded then
      anyDirtyReady = true
      break
    end
  end
  if not anyDirtyReady then
    return "failed"
  end
  local targetStorage = storage or self.storage
  local values = {}
  local sent = {}
  local anySend = false
  for i = 1, #ARCHIVE_KINDS do
    local kind = ARCHIVE_KINDS[i]
    local item = state[kind]
    if item.configured ~= false and item.loaded then
      local absValue = item.base + item.delta
      if ArchiveValues.is_valid_count(absValue) then
        values[kind] = absValue
        sent[kind] = { value = absValue, delta = item.delta, wasDirty = item.dirty == true }
        item.inFlight = false
        item.pendingSentValue = nil
        item.pendingSentDelta = 0
        item.pendingSentEpoch = nil
        anySend = true
      end
    end
  end
  if not anySend then
    return "failed"
  end
  local pcallOk, saveOk, saveResult, saveErr = false, false, nil, nil
  if targetStorage and type(targetStorage.save_player_archives) == "function" then
    pcallOk, saveOk, saveResult, saveErr = pcall(targetStorage.save_player_archives, player, values)
    if not pcallOk then
      saveErr = tostring(saveOk)
    end
  end
  local anyFlushed = false
  local anyFailed = false
  local anyByName = false
  for i = 1, #ARCHIVE_KINDS do
    local kind = ARCHIVE_KINDS[i]
    local item = state[kind]
    local sentInfo = sent[kind]
    if sentInfo ~= nil then
      local itemOk = pcallOk and item_result_ok(saveResult, kind, saveOk == true)
      if itemOk then
        if type(saveResult) == "table" and type(saveResult[kind]) == "table" and saveResult[kind].fallback == "by_name" then
          anyByName = true
        end
        apply_save_success(item, sentInfo.value, sentInfo.delta)
        if sentInfo.wasDirty or sentInfo.delta > 0 then
          anyFlushed = true
        end
      else
        apply_save_failure(item, tNow)
        if sentInfo.wasDirty or sentInfo.delta > 0 then
          anyFailed = true
        end
      end
    end
  end
  refresh_pending_anchors(state)
  refresh_legacy_dirty_fields(player)
  local summary, killTotal = format_archive_totals(state)
  if anyFailed then
    state.lastSaveErrTelemetryAt = tNow
    self:_log_event(player, TELEMETRY_SAVE_EVENT, killTotal, "save_fail", summary, saveErr or "sync_save_failed")
    return "failed"
  end
  if anyFlushed then
    state.firstSaveLogged = true
    state.lastSaveTelemetryAt = tNow
    self:_log_event(
      player,
      TELEMETRY_SAVE_EVENT,
      killTotal,
      anyByName and "sync_by_name" or "sync_ok",
      summary,
      "ok"
    )
    return "flushed"
  end
  return "skipped"
end

function LeaderboardStore:_collect_candidate_players(players, now, force)
  local scratch = self._flushScratch
  local prevCount = self._flushScratchCount or 0
  local count = 0
  if type(players) == "table" then
    for _, player in pairs(players) do
      if is_real_player(player) and has_dirty_archive(player.globalArchive) then
        if force or is_eligible_for_auto_flush(player, now, false) then
          count = count + 1
          scratch[count] = player
        end
      end
    end
  end
  for i = count + 1, prevCount do
    scratch[i] = nil
  end
  self._flushScratchCount = count
  if count > 1 then
    table.sort(scratch, compare_player_uid)
  end
  return scratch, count
end

function LeaderboardStore:_flush_archive_candidates(players, now, force, storage)
  local list, count = self:_collect_candidate_players(players, now, force)
  if count == 0 then
    return nil
  end
  local limit = count
  if not force and limit > GLOBAL_ARCHIVE_FLUSH_MAX_PLAYERS_PER_FRAME then
    limit = GLOBAL_ARCHIVE_FLUSH_MAX_PLAYERS_PER_FRAME
  end
  local flushed = 0
  local failed = 0
  for i = 1, limit do
    local status = self:_flush_one_player(list[i], now, force, storage)
    if status == "flushed" then
      flushed = flushed + 1
    elseif status == "failed" then
      failed = failed + 1
    end
  end
  for i = 1, count do
    list[i] = nil
  end
  self._flushScratchCount = 0
  return {
    flushed = flushed,
    failed = failed,
    skipped = (flushed + failed) == 0,
  }
end

function LeaderboardStore:flush_player(player, reason, now, storage)
  local targetStorage = storage or self.storage
  if not is_real_player(player) then
    return { flushed = 0, failed = 0, skipped = true }
  end
  if not has_dirty_archive(player.globalArchive) then
    if reason == "leave" then
      end_archive_player_session(self, player)
    end
    return { flushed = 0, failed = 0, skipped = true }
  end
  local force = reason == "leave" or reason == "close"
  local status = self:_flush_one_player(player, now, force, targetStorage)
  if reason == "leave" then
    end_archive_player_session(self, player)
  end
  return {
    flushed = (status == "flushed") and 1 or 0,
    failed = (status == "failed") and 1 or 0,
    skipped = status == "skipped",
  }
end

function LeaderboardStore:flush_dirty_batch(players, reason, now, force, storage)
  local targetStorage = storage or self.storage
  local forceFlush = force == true or reason == "close" or reason == "leave"
  local result = self:_flush_archive_candidates(players, now, forceFlush, targetStorage)
  return result or { flushed = 0, failed = 0, skipped = true }
end

local function collect_candidate_players_async(self, players, now, blocked)
  local scratch = self._flushScratch
  local prevCount = self._flushScratchCount or 0
  local count = 0
  if type(players) == "table" then
    for _, player in pairs(players) do
      if is_real_player(player) and is_eligible_for_auto_flush(player, now, blocked) then
        count = count + 1
        scratch[count] = player
      end
    end
  end
  for i = count + 1, prevCount do
    scratch[i] = nil
  end
  self._flushScratchCount = count
  if count > 1 then
    table.sort(scratch, compare_player_uid)
  end
  return scratch, count
end

function LeaderboardStore:_try_schedule_async_flush(player, now, storage)
  local state = player.globalArchive
  if
    state == nil
    or not has_dirty_archive(state)
    or not is_valid_archive_session(player, state)
  then
    return "skipped"
  end
  local tNow = now or 0.0
  local needLoad = false
  for i = 1, #ARCHIVE_KINDS do
    local item = state[ARCHIVE_KINDS[i]]
    if item.configured ~= false and item.dirty and not item.loaded then
      needLoad = true
      break
    end
  end
  if needLoad then
    self:_try_load_archives(player, tNow, false, storage)
  end
  if not has_dirty_archive(state) then
    return "skipped"
  end
  local anyDirtyReady = false
  for i = 1, #ARCHIVE_KINDS do
    local item = state[ARCHIVE_KINDS[i]]
    if item.configured ~= false and item.dirty and item.loaded then
      anyDirtyReady = true
      break
    end
  end
  if not anyDirtyReady then
    return "failed"
  end
  local targetStorage = storage or self.storage
  local asyncFn = targetStorage and targetStorage.save_player_archives_async or nil
  if type(asyncFn) ~= "function" then
    for i = 1, #ARCHIVE_KINDS do
      local item = state[ARCHIVE_KINDS[i]]
      if item.configured ~= false and item.dirty and item.loaded then
        apply_save_failure(item, tNow)
      end
    end
    return "failed"
  end
  local killItem = state.kill
  local respawnItem = state.respawn
  local killValue = nil
  local respawnValue = nil
  local killDelta = 0
  local respawnDelta = 0
  if killItem.configured ~= false and killItem.loaded then
    local value = killItem.base + killItem.delta
    if ArchiveValues.is_valid_count(value) then
      killValue = value
      killDelta = killItem.delta
    end
  end
  if respawnItem.configured ~= false and respawnItem.loaded then
    local value = respawnItem.base + respawnItem.delta
    if ArchiveValues.is_valid_count(value) then
      respawnValue = value
      respawnDelta = respawnItem.delta
    end
  end
  if killValue == nil and respawnValue == nil then
    return "failed"
  end
  if killValue ~= nil then
    killItem.inFlight = true
    killItem.pendingSentValue = killValue
    killItem.pendingSentDelta = killDelta
    killItem.pendingSentAt = tNow
    killItem.pendingSentEpoch = state.cancelEpoch
  end
  if respawnValue ~= nil then
    respawnItem.inFlight = true
    respawnItem.pendingSentValue = respawnValue
    respawnItem.pendingSentDelta = respawnDelta
    respawnItem.pendingSentAt = tNow
    respawnItem.pendingSentEpoch = state.cancelEpoch
  end
  local pcallOk, scheduled = pcall(
    asyncFn,
    player,
    killValue,
    respawnValue,
    self._onArchiveSaveComplete
  )
  if not pcallOk or scheduled ~= true then
    if killValue ~= nil then
      apply_save_failure(killItem, tNow)
    end
    if respawnValue ~= nil then
      apply_save_failure(respawnItem, tNow)
    end
    if tNow - (state.lastSaveErrTelemetryAt or -1e9) >= TELEMETRY_ERR_INTERVAL_SECONDS then
      state.lastSaveErrTelemetryAt = tNow
      local summary, killTotal = format_archive_totals(state)
      self:_log_event(
        player,
        TELEMETRY_SAVE_EVENT,
        killTotal,
        "schedule_fail",
        summary,
        not pcallOk and tostring(scheduled) or "async_not_scheduled"
      )
    end
    return "failed"
  end
  return "scheduled"
end

local function complete_archive_item(state, kind, sentValue, saveOk, result)
  if sentValue == nil then
    return
  end
  local item = state[kind]
  if not item.inFlight or item.pendingSentValue ~= sentValue then
    return
  end
  if
    state.sessionActive == false
    or state.sessionToken == nil
    or state.sessionToken.active ~= true
    or item.pendingSentEpoch ~= state.cancelEpoch
  then
    item.inFlight = false
    item.pendingSentValue = nil
    item.pendingSentDelta = 0
    item.pendingSentAt = 0.0
    item.pendingSentEpoch = nil
    return
  end
  local sentDelta = item.pendingSentDelta or 0
  local sentAt = item.pendingSentAt or 0.0
  local itemOk = item_result_ok(result, kind, saveOk == true)
  if itemOk then
    apply_save_success(item, sentValue, sentDelta)
  else
    item.inFlight = false
    item.pendingSentValue = nil
    item.pendingSentDelta = 0
    item.pendingSentAt = 0.0
    item.pendingSentEpoch = nil
    item.writeFailures = item.writeFailures + 1
    item.nextRetryAt = sentAt + GLOBAL_ARCHIVE_FLUSH_BACKOFF_SECONDS * item.writeFailures
  end
end

on_archive_save_complete = function(self, player, killValue, respawnValue, saveOk, result)
  local state = player and player.globalArchive or nil
  if state == nil then
    return
  end
  if not is_valid_archive_session(player, state) then
    for i = 1, #ARCHIVE_KINDS do
      local item = state[ARCHIVE_KINDS[i]]
      item.inFlight = false
      item.pendingSentValue = nil
      item.pendingSentDelta = 0
      item.pendingSentAt = 0.0
      item.pendingSentEpoch = nil
    end
    return
  end
  local sentAt = (state.kill.inFlight and state.kill.pendingSentAt)
    or (state.respawn.inFlight and state.respawn.pendingSentAt)
    or self:_now_safe(nil)
  complete_archive_item(state, "kill", killValue, saveOk, result)
  complete_archive_item(state, "respawn", respawnValue, saveOk, result)
  refresh_pending_anchors(state)
  refresh_legacy_dirty_fields(player)
  local killOk = (killValue == nil) or item_result_ok(result, "kill", saveOk == true)
  local respawnOk = (respawnValue == nil) or item_result_ok(result, "respawn", saveOk == true)
  local summary, killTotal = format_archive_totals(state)
  if not (killOk and respawnOk) then
    if sentAt - (state.lastSaveErrTelemetryAt or -1e9) >= TELEMETRY_ERR_INTERVAL_SECONDS then
      state.lastSaveErrTelemetryAt = sentAt
      local errMsg = (type(result) == "table" and ((result.kill and result.kill.error) or (result.respawn and result.respawn.error)))
        or "async_save_failed"
      self:_log_event(player, TELEMETRY_SAVE_EVENT, killTotal, "save_fail", summary, tostring(errMsg))
    end
  else
    local byName = type(result) == "table"
      and (
        (type(result.kill) == "table" and result.kill.fallback == "by_name")
        or (type(result.respawn) == "table" and result.respawn.fallback == "by_name")
      )
    if byName then
      state.firstSaveLogged = true
      state.lastSaveTelemetryAt = sentAt
      self:_log_event(player, TELEMETRY_SAVE_EVENT, killTotal, "async_by_name", summary, "ok")
    elseif not state.firstSaveLogged then
      state.firstSaveLogged = true
      state.lastSaveTelemetryAt = sentAt
      self:_log_event(player, TELEMETRY_SAVE_EVENT, killTotal, "async_first_ok", summary, "ok")
    elseif sentAt - (state.lastSaveTelemetryAt or -1e9) >= TELEMETRY_SAVE_INTERVAL_SECONDS then
      state.lastSaveTelemetryAt = sentAt
      self:_log_event(player, TELEMETRY_SAVE_EVENT, killTotal, "async_ok", summary, "ok")
    end
  end
end

function LeaderboardStore:step_flush(players, now, storage)
  if self.closed then
    return false, nil
  end
  local targetStorage = storage or self.storage
  local blocked = self.frameHadSettlement == true
  self.frameHadSettlement = false
  local list, count = collect_candidate_players_async(self, players, now, blocked)
  if count == 0 then
    return false, nil
  end
  local limit = count
  if limit > GLOBAL_ARCHIVE_FLUSH_MAX_PLAYERS_PER_FRAME then
    limit = GLOBAL_ARCHIVE_FLUSH_MAX_PLAYERS_PER_FRAME
  end
  local scheduled = 0
  local failed = 0
  for i = 1, limit do
    local status = self:_try_schedule_async_flush(list[i], now, targetStorage)
    if status == "scheduled" then
      scheduled = scheduled + 1
    elseif status == "failed" then
      failed = failed + 1
    end
  end
  local result = self._stepFlushResult
  result.flushed = scheduled
  result.failed = failed
  result.skipped = (scheduled + failed) == 0
  return result ~= nil, result
end

function LeaderboardStore:_cached_display_name(rankKey)
  local known = self.knownPlayerNames[rankKey]
  if known ~= nil and known ~= rankKey then
    self.resolvedDisplayNames[rankKey] = known
    self.failedDisplayNames[rankKey] = nil
    return known
  end
  local cached = self.resolvedDisplayNames[rankKey]
  if cached ~= nil and cached ~= rankKey then
    return cached
  end
  return nil
end

function LeaderboardStore:_update_board_entry_names(rankKey, displayName)
  local uid = tostring(rankKey)
  local changed = false
  for _, board in ipairs({ self.globalKillBoard, self.globalRespawnBoard }) do
    for i = 1, #board do
      local entry = board[i]
      if
        entry ~= nil
        and (tostring(entry.rank_key) == uid or (entry.userId ~= nil and tostring(entry.userId) == uid))
      then
        if entry.name ~= displayName then
          entry.name = displayName
          changed = true
        end
      end
    end
  end
  if changed then
    self.globalBoardsDirty = true
  end
  return changed
end

function LeaderboardStore:_request_display_name_async(rankKey, storage)
  if self.closed or rankKey == nil then
    return
  end
  local key = tostring(rankKey)
  if key == "" or self.pendingDisplayNames[key] or self.failedDisplayNames[key] then
    return
  end
  if
    (self.knownPlayerNames[key] ~= nil and self.knownPlayerNames[key] ~= key)
    or (self.resolvedDisplayNames[key] ~= nil and self.resolvedDisplayNames[key] ~= key)
  then
    return
  end
  local targetStorage = storage or self.storage
  local asyncFn = targetStorage and targetStorage.resolve_display_name_async or nil
  if type(asyncFn) ~= "function" then
    self.failedDisplayNames[key] = true
    return
  end
  self.pendingDisplayNames[key] = true
  local requestSeq = (self.displayNameRequestSeq[key] or 0) + 1
  self.displayNameRequestSeq[key] = requestSeq
  local function onResolved(value)
    if self.pendingDisplayNames[key] ~= true then
      return
    end
    if self.displayNameRequestSeq[key] ~= requestSeq then
      return
    end
    self.pendingDisplayNames[key] = nil
    if self.closed then
      return
    end
    local known = self.knownPlayerNames[key]
    if known ~= nil and known ~= key then
      return
    end
    local resolved = nil
    if type(value) == "string" and value ~= "" and value ~= key then
      resolved = value
    end
    if resolved ~= nil then
      self.resolvedDisplayNames[key] = resolved
      self.failedDisplayNames[key] = nil
      self:_update_board_entry_names(key, resolved)
    else
      self.failedDisplayNames[key] = true
    end
  end
  local pcallOk, scheduled = pcall(asyncFn, key, onResolved)
  if (not pcallOk or scheduled ~= true) and self.pendingDisplayNames[key] == true then
    if self.displayNameRequestSeq[key] == requestSeq then
      self.pendingDisplayNames[key] = nil
      self.failedDisplayNames[key] = true
    end
  end
end

function LeaderboardStore:_normalize_global_rows(rows, limit, storage)
  return LeaderboardRows.normalize(rows, limit or LEADERBOARD_TOP_LIMIT, function(rankKey)
    local key = tostring(rankKey)
    local cached = self:_cached_display_name(key)
    if cached ~= nil then
      return cached
    end
    if self.failedDisplayNames[key] then
      return nil
    end
    self:_request_display_name_async(key, storage)
    return self:_cached_display_name(key)
  end)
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
    issue = nil,
  }
  local limit = LEADERBOARD_TOP_LIMIT
  local function note_embed_issue(tag)
    if pending.issue == nil then
      pending.issue = tag
    end
  end

  local function finish(kind, rows)
    if not self:_is_global_refresh_current(seq) then
      return
    end
    local list = type(rows) == "table" and rows or {}
    if kind == "kill" then
      if pending.killDone then
        return
      end
      pending.killDone = true
      pending.killRows = list
    else
      if pending.respawnDone then
        return
      end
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
    self:_report_embed_refresh(pending.issue, #killEntries, #respawnEntries)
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
      note_embed_issue("resolve_id_fail_" .. kind)
      finish(kind, {})
      return
    end
    local asyncFn = targetStorage.fetch_embed_rank_async
    if type(asyncFn) ~= "function" then
      note_embed_issue("async_missing_" .. kind)
      finish(kind, {})
      return
    end
    local callback = function(rows)
      finish(kind, rows)
    end
    local pcallOk, scheduled = pcall(asyncFn, archiveId, limit, callback)
    if not pcallOk or scheduled ~= true then
      note_embed_issue("schedule_fail_" .. kind)
      finish(kind, {})
    end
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

function LeaderboardStore:step_global_refresh(now, storage)
  if self.closed then
    return false
  end
  local tNow = now
  if tNow == nil and self.clock and type(self.clock.now) == "function" then
    local ok, value = pcall(self.clock.now, self.clock)
    if ok then
      tNow = value
    end
  end
  if type(tNow) ~= "number" or tNow ~= tNow or tNow == math.huge or tNow == -math.huge then
    return false
  end
  if self.globalRefreshDueAt == nil then
    self.globalRefreshDueAt = tNow + GLOBAL_LEADERBOARD_REFRESH_SECONDS
    return false
  end
  if tNow + TIME_EPS < self.globalRefreshDueAt then
    return false
  end
  self.globalRefreshDueAt = tNow + GLOBAL_LEADERBOARD_REFRESH_SECONDS
  self:refresh_global_boards(storage)
  return true
end

function LeaderboardStore:close()
  for _, player in pairs(self.activeArchivePlayers or {}) do
    local state = player.globalArchive
    if state ~= nil then
      state.sessionActive = false
      state.cancelEpoch = (state.cancelEpoch or 0) + 1
    end
  end
  self.activeArchivePlayers = {}
  self.closed = true
  self.globalRefreshSeq = (self.globalRefreshSeq or 0) + 1
  self.globalBoardsDirty = false
  self.globalRefreshDueAt = nil
end

return LeaderboardStore
