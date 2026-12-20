local Config = require("common.kernel.api").Config
local VisualAssets = require("client.ui_kit.api").VisualAssets

local AnnouncerQueue = {}
AnnouncerQueue.__index = AnnouncerQueue

local min = math.min
local max = math.max
local type = type

local FX_ASSETS = VisualAssets.FX_ASSETS
local MULTI_KILL = VisualAssets.MULTI_KILL
local DEDUP_AUDIO_ID = VisualAssets.ANNOUNCER.dedupAudioId
local DEDUP_MIN_MULTI_KILL_COUNT = VisualAssets.ANNOUNCER.dedupMinMultiKillCount
local ANNOUNCER_AUDIO_DURATION = VisualAssets.ANNOUNCER_AUDIO_DURATION or {}

local function to_authoritative_time(v)
  if type(v) == "number" and v >= 0 and v == v and v < math.huge then
    return v
  end
  return nil
end

local function get_announcer_cfg()
  return VisualAssets.ANNOUNCER
end

local function get_priority(kind)
  local prioTbl = get_announcer_cfg().priority
  local val = prioTbl and prioTbl[kind] or nil
  if type(val) == "number" then
    return val
  end
  return 0
end

local function get_ttl_sec(kind)
  local ttlTbl = get_announcer_cfg().ttlSec
  local val = ttlTbl and ttlTbl[kind] or nil
  if type(val) == "number" then
    return val
  end
  return 0.0
end

local function is_higher_priority(scopeA, prioA, scopeB, prioB)
  if scopeA ~= scopeB then
    return scopeA == "room"
  end
  return prioA > prioB
end

local function is_at_least_priority(scopeA, prioA, scopeB, prioB)
  if scopeA ~= scopeB then
    return scopeA == "room"
  end
  return prioA >= prioB
end

local function get_red_enter_audio_id()
  local cfg = FX_ASSETS.red_name_enter
  return cfg ~= nil and cfg.audioId or nil
end

-- 播报音频的真实时长（秒）：未知音频返回 0，由调用方回落到配置时长。
local function measure_audio_duration(audioId)
  if audioId == nil then
    return 0.0
  end
  local value = ANNOUNCER_AUDIO_DURATION[audioId]
  if type(value) == "number" and value > 0 then
    return value
  end
  return 0.0
end

local function is_red_enter_dedup_audio()
  local enterAudioId = get_red_enter_audio_id()
  return DEDUP_AUDIO_ID ~= nil and DEDUP_AUDIO_ID ~= "" and enterAudioId == DEDUP_AUDIO_ID
end

local function are_dedup_events_correlated(multiKillBecameRedName, multiKillStreak, redEnterStreak)
  if multiKillBecameRedName == false then
    return false
  end
  if multiKillStreak ~= nil and redEnterStreak ~= nil and multiKillStreak ~= redEnterStreak then
    return false
  end
  return true
end

local function resolve_multi_kill_audio(count, stripSecondary5793)
  local tiers = MULTI_KILL and MULTI_KILL.TIERS or nil
  local tier = tiers and tiers[min(4, max(1, count - 1))] or nil
  local audio = tier and tier.audio or nil
  local primary = audio and audio.primaryAudioId or nil
  if not primary or primary == "" then
    return nil, nil, false
  end
  local secondary = audio.secondaryAudioId
  if not secondary or secondary == "" then
    return primary, nil, false
  end
  if stripSecondary5793 and DEDUP_AUDIO_ID ~= nil and DEDUP_AUDIO_ID ~= "" and secondary == DEDUP_AUDIO_ID then
    return primary, nil, true
  end
  return primary, secondary, false
end

local function resolve_item_audio(kind, multiKillCount, itemVolume, stripSecondary5793)
  if kind == "multi_kill" then
    local a1, a2, stripped = resolve_multi_kill_audio(multiKillCount, stripSecondary5793)
    return a1, a2, itemVolume, stripped
  end
  local cfg = FX_ASSETS[kind]
  if not cfg or not cfg.audioId or cfg.audioId == "" then
    return nil, nil, nil, false
  end
  return cfg.audioId, nil, cfg.volume, false
end

local function multi_kill_contains_dedup_audio(count, stripSecondary5793)
  if (count or 0) < DEDUP_MIN_MULTI_KILL_COUNT then
    return false
  end
  local a1, a2 = resolve_multi_kill_audio(count, stripSecondary5793)
  return a1 == DEDUP_AUDIO_ID or a2 == DEDUP_AUDIO_ID
end

local function dispose_sound_unit(fx, unit, forceStop)
  if unit == nil then
    return
  end
  if forceStop and fx.stop_sound then
    fx.stop_sound(unit)
  end
  if fx.destroy_unit then
    fx.destroy_unit(unit)
  end
end

local function dispose_unit_entries(fx, entries, count, forceStop)
  for i = 1, count do
    local entry = entries[i]
    local unit = entry.unit
    entry.unit = nil
    dispose_sound_unit(fx, unit, forceStop)
  end
end

local function register_active_unit(active, unit, volume)
  local idx = active.unitCount + 1
  active.unitCount = idx
  local entry = active.units[idx]
  if entry == nil then
    entry = { unit = nil, volume = 0 }
    active.units[idx] = entry
  end
  entry.unit = unit
  entry.volume = volume
  active.remainingUnits = active.remainingUnits + 1
end

local function reset_active_counters(active)
  active.unitCount = 0
  active.remainingUnits = 0
  active.syncCompleted = 0
  active.spawning = false
  active.hasFallback = false
end

local function clear_alt_red_enter(slot)
  slot.hasAltRedEnter = false
  slot.altPriority = 0
  slot.altUserId = nil
  slot.altVolume = nil
  slot.altDuration = 1.0
  slot.altExpiresAt = 0.0
  slot.altKillStreak = nil
  slot.altLifeEpoch = 0
end

function AnnouncerQueue.new(world, fx, getNowFn)
  local self = setmetatable({}, AnnouncerQueue)
  self._world = world
  self._fx = fx
  self._getNowFn = getNowFn
  self.state = "idle"
  self.token = 0
  self.active = nil
  self.pending = nil
  self.releasing = {}
  self.gapUntil = 0.0
  self.observedLifeId = nil
  self.awaitingPostRespawnLifeId = false
  self.localLifeEpoch = 0
  self.staleDeadLifeId = nil
  self.staleLifeCeiling = nil
  self.postRespawnDead = false
  self.lastRespawnServerTime = nil
  self.lastLocalHudServerTime = nil
  self.localRedEnterEpoch = 0
  self.localRedEnterConsumed = true
  self.localRedEnterCompletedAt = nil
  self.localRedEnterKillStreak = nil
  self.localMultiKill5793CompletedAt = nil
  self.localMultiKill5793KillStreak = nil
  self.localMultiKill5793BecameRedName = nil
  -- 播报完成承诺：记录最近一次起播的播报项结局（completed=自然播完，truncated=被掐断），
  -- 供上层判定"最后一条是否完整播完"。
  self.lastCue = nil
  self._activeSlot = {
    token = 0,
    kind = nil,
    scope = nil,
    priority = 0,
    userId = nil,
    lifeEpoch = 0,
    multiKillCount = nil,
    killStreak = nil,
    becameRedName = nil,
    playedDedupAudio = false,
    strippedDedupAudio = false,
    strippedRedEnterKillStreak = nil,
    units = { { unit = nil, volume = 0 }, { unit = nil, volume = 0 } },
    unitCount = 0,
    remainingUnits = 0,
    syncCompleted = 0,
    spawning = false,
    startedAt = 0.0,
    naturalEndAt = 0.0,
    hasFallback = false,
    watchdogAt = 0.0,
  }
  self._pendingSlot = {
    kind = nil,
    scope = nil,
    priority = 0,
    multiKillCount = nil,
    killStreak = nil,
    becameRedName = nil,
    userId = nil,
    lifeEpoch = 0,
    volume = nil,
    duration = 1.0,
    expiresAt = 0.0,
    pairedRedEnterEpoch = nil,
    pairedRedEnterKillStreak = nil,
    hasAltRedEnter = false,
    altPriority = 0,
    altUserId = nil,
    altVolume = nil,
    altDuration = 1.0,
    altExpiresAt = 0.0,
    altKillStreak = nil,
    altLifeEpoch = 0,
  }
  self._releasingPool = {}
  self._spawnOpts = { onComplete = nil, onCompleteArg = nil }
  self._onCueComplete = function(token)
    self:_on_unit_complete(token)
  end
  return self
end

function AnnouncerQueue:_get_local_id()
  local getUid = self._world.get_local_user_id
  if getUid then
    return getUid()
  end
  return nil
end

function AnnouncerQueue:_is_within_dedup_window(completedAt, now)
  if completedAt == nil or now == nil then
    return false
  end
  return now < completedAt + get_announcer_cfg().dedupWindowSec - 1e-9
end

function AnnouncerQueue:is_stale_local_life(lifeId)
  if lifeId == nil then
    return false
  end
  local observed = self.observedLifeId
  if observed ~= nil then
    if self.awaitingPostRespawnLifeId then
      return lifeId <= observed
    end
    return lifeId < observed
  end
  return self.staleLifeCeiling ~= nil and lifeId <= self.staleLifeCeiling
end

function AnnouncerQueue:is_stale_local_dead_life(lifeId)
  return lifeId ~= nil
    and ((self.observedLifeId ~= nil and lifeId < self.observedLifeId)
      or (self.staleDeadLifeId ~= nil and lifeId <= self.staleDeadLifeId))
end

function AnnouncerQueue:is_stale_local_evidence(lifeId, serverTime)
  if lifeId ~= nil then
    if self:is_stale_local_life(lifeId) then
      return true
    end
    -- 已有权威生命基线时，以编号单调性为权威，不再被旧时刻反向否决。
    if self.observedLifeId ~= nil then
      return false
    end
  end
  local t = to_authoritative_time(serverTime)
  -- 无编号或尚无生命基线时仅信正的服务端时刻，不从本地接收时刻推断。
  if t == nil or t <= 0 then
    return false
  end
  return self.lastRespawnServerTime ~= nil and t < self.lastRespawnServerTime
end

function AnnouncerQueue:note_stale_local_life(lifeId)
  if lifeId == nil or self.observedLifeId ~= nil then
    return
  end
  if self.staleLifeCeiling == nil or lifeId > self.staleLifeCeiling then
    self.staleLifeCeiling = lifeId
  end
  if not self.postRespawnDead
    and (self.staleDeadLifeId == nil or lifeId > self.staleDeadLifeId)
  then
    self.staleDeadLifeId = lifeId
  end
end

function AnnouncerQueue:record_local_hud_sample(serverTime)
  local t = to_authoritative_time(serverTime)
  if t == nil or t <= 0 then
    return
  end
  if self.lastLocalHudServerTime == nil or t > self.lastLocalHudServerTime then
    self.lastLocalHudServerTime = t
  end
end

function AnnouncerQueue:is_stale_local_hud_sample(serverTime, allowEqual)
  local t = to_authoritative_time(serverTime)
  if t == nil or t <= 0 then
    return false
  end
  local last = self.lastLocalHudServerTime
  if last == nil then
    return false
  end
  if allowEqual then
    return t < last
  end
  return t <= last
end

function AnnouncerQueue:sync_local_life(lifeId, now, syncMode, respawnServerTime)
  local isNumberedRespawn = (syncMode == "respawn_numbered")
  local isLifelessRespawn = (syncMode == "respawn_lifeless")
  local respawnTime = (isNumberedRespawn or isLifelessRespawn) and to_authoritative_time(respawnServerTime) or nil
  if respawnTime ~= nil
    and respawnTime > 0
    and not (isNumberedRespawn and self:is_stale_local_life(lifeId))
    and (self.lastRespawnServerTime == nil or respawnTime > self.lastRespawnServerTime)
  then
    self.lastRespawnServerTime = respawnTime
  end
  if lifeId ~= nil then
    local previousLifeId = self.observedLifeId
    local floorLife = previousLifeId
    if self.staleLifeCeiling ~= nil and (floorLife == nil or self.staleLifeCeiling > floorLife) then
      floorLife = self.staleLifeCeiling
    end
    if floorLife ~= nil and lifeId <= floorLife then
      if not isLifelessRespawn then
        return false
      end
      self.awaitingPostRespawnLifeId = true
      self.postRespawnDead = false
      self.staleDeadLifeId = floorLife
    else
      self.observedLifeId = lifeId
      self.staleLifeCeiling = nil
      if isLifelessRespawn then
        self.awaitingPostRespawnLifeId = (previousLifeId == nil)
        self.postRespawnDead = false
        self.staleDeadLifeId = self.awaitingPostRespawnLifeId and self.observedLifeId or nil
      else
        local awaiting = self.awaitingPostRespawnLifeId
        self.awaitingPostRespawnLifeId = false
        self.postRespawnDead = false
        self.staleDeadLifeId = nil
        -- 首次获知生命编号或无编号复活后首次观测新编号不重复重置，带编号复活除外。
        if not isNumberedRespawn and (previousLifeId == nil or awaiting) then
          return false
        end
      end
    end
  elseif isLifelessRespawn then
    self.awaitingPostRespawnLifeId = true
    self.postRespawnDead = false
    local floorLife = self.observedLifeId
    if self.staleLifeCeiling ~= nil and (floorLife == nil or self.staleLifeCeiling > floorLife) then
      floorLife = self.staleLifeCeiling
    end
    self.staleDeadLifeId = floorLife
  else
    return false
  end
  self:cancel_local_pending(now)
  self.localLifeEpoch = self.localLifeEpoch + 1
  self.localRedEnterEpoch = self.localRedEnterEpoch + 1
  self.localRedEnterConsumed = true
  self.localRedEnterCompletedAt = nil
  self.localRedEnterKillStreak = nil
  self.localMultiKill5793CompletedAt = nil
  self.localMultiKill5793KillStreak = nil
  self.localMultiKill5793BecameRedName = nil
  return true
end

function AnnouncerQueue:_current_unconsumed_local_red_enter_epoch(localId, now, becameRedName, killStreak)
  if localId == nil or self.localRedEnterConsumed then
    return nil
  end
  if DEDUP_AUDIO_ID == nil or DEDUP_AUDIO_ID == "" then
    return nil
  end
  if not are_dedup_events_correlated(becameRedName, killStreak, self.localRedEnterKillStreak) then
    return nil
  end
  local active = self.active
  if active ~= nil
    and active.kind == "red_name_enter"
    and active.userId == localId
    and active.lifeEpoch == self.localLifeEpoch
    and active.playedDedupAudio
  then
    return self.localRedEnterEpoch
  end
  if self:_is_within_dedup_window(self.localRedEnterCompletedAt, now) then
    return self.localRedEnterEpoch
  end
  return nil
end

function AnnouncerQueue:_record_active_completed(active, now)
  if active == nil or not active.playedDedupAudio then
    return
  end
  local localId = self:_get_local_id()
  if localId == nil or active.userId ~= localId then
    return
  end
  if active.lifeEpoch ~= self.localLifeEpoch then
    return
  end
  if active.kind == "red_name_enter" then
    self.localRedEnterCompletedAt = now
    self.localRedEnterKillStreak = active.killStreak
  elseif active.kind == "multi_kill"
    and (active.multiKillCount or 0) >= DEDUP_MIN_MULTI_KILL_COUNT
    and active.becameRedName ~= false
  then
    self.localMultiKill5793CompletedAt = now
    self.localMultiKill5793KillStreak = active.killStreak
    self.localMultiKill5793BecameRedName = active.becameRedName
  end
end

function AnnouncerQueue:_is_duplicate_red_name_enter(userId, now, lifeEpoch)
  if userId == nil then
    return false
  end
  local localId = self:_get_local_id()
  local isLocalUser = localId ~= nil and userId == localId
  local targetEpoch = lifeEpoch ~= nil and lifeEpoch or self.localLifeEpoch
  local active = self.active
  if active ~= nil and active.kind == "red_name_enter" and active.userId == userId
    and (not isLocalUser or active.lifeEpoch == targetEpoch) then
    return true
  end
  local pending = self.pending
  if pending ~= nil then
    if pending.kind == "red_name_enter" and pending.userId == userId
      and (not isLocalUser or pending.lifeEpoch == targetEpoch) then
      return true
    end
    if pending.hasAltRedEnter and pending.altUserId == userId
      and (not isLocalUser or pending.altLifeEpoch == targetEpoch) then
      return true
    end
  end
  local releasing = self.releasing
  for i = 1, #releasing do
    local rel = releasing[i]
    if rel.unitCount > 0
      and rel.kind == "red_name_enter"
      and rel.userId == userId
      and (not isLocalUser or rel.lifeEpoch == targetEpoch)
      and now ~= nil
      and now - rel.startedAt < rel.releaseSec - 1e-9
    then
      return true
    end
  end
  return false
end

function AnnouncerQueue:_is_superseded_by_pending_current_local_red_enter(scope, priority, userId, lifeEpoch, now)
  local localId = self:_get_local_id()
  if localId == nil or userId ~= localId or lifeEpoch >= self.localLifeEpoch then
    return false
  end
  local pending = self.pending
  if pending == nil then
    return false
  end
  if pending.kind == "red_name_enter"
    and pending.userId == localId
    and pending.lifeEpoch == self.localLifeEpoch
    and not is_higher_priority(scope, priority, pending.scope, pending.priority)
  then
    return true
  end
  if pending.hasAltRedEnter
    and pending.altUserId == localId
    and pending.altLifeEpoch == self.localLifeEpoch
    and (now == nil or now <= pending.altExpiresAt)
    and not is_higher_priority(scope, priority, "room", pending.altPriority)
  then
    return true
  end
  return false
end

function AnnouncerQueue:_classify_red_name_enter_5793_dedup(userId, enterKillStreak, now, lifeEpoch)
  local localId = self:_get_local_id()
  if localId == nil or userId ~= localId then
    return nil
  end
  if lifeEpoch ~= nil and lifeEpoch ~= self.localLifeEpoch then
    return nil
  end
  local enterAudioId = get_red_enter_audio_id()
  if DEDUP_AUDIO_ID == nil or DEDUP_AUDIO_ID == "" or enterAudioId ~= DEDUP_AUDIO_ID then
    return nil
  end
  local active = self.active
  if active ~= nil
    and active.kind == "multi_kill"
    and active.userId == localId
    and active.lifeEpoch == self.localLifeEpoch
    and (active.multiKillCount or 0) >= DEDUP_MIN_MULTI_KILL_COUNT
  then
    if active.playedDedupAudio
      and are_dedup_events_correlated(active.becameRedName, active.killStreak, enterKillStreak)
    then
      return "drop"
    end
    local strippedStreak = active.strippedRedEnterKillStreak ~= nil
      and active.strippedRedEnterKillStreak or active.killStreak
    if active.strippedDedupAudio
      and are_dedup_events_correlated(nil, strippedStreak, enterKillStreak)
    then
      return "drop"
    end
  end
  if self:_is_within_dedup_window(self.localMultiKill5793CompletedAt, now)
    and are_dedup_events_correlated(
      self.localMultiKill5793BecameRedName,
      self.localMultiKill5793KillStreak,
      enterKillStreak
    )
  then
    return "drop"
  end
  local pending = self.pending
  if pending ~= nil
    and pending.kind == "multi_kill"
    and pending.userId == localId
    and pending.lifeEpoch == self.localLifeEpoch
    and (pending.multiKillCount or 0) >= DEDUP_MIN_MULTI_KILL_COUNT
  then
    local willStrip = pending.pairedRedEnterEpoch ~= nil
      and pending.pairedRedEnterEpoch == self.localRedEnterEpoch
      and not self.localRedEnterConsumed
    local pairedStreak = pending.pairedRedEnterKillStreak ~= nil
      and pending.pairedRedEnterKillStreak or pending.killStreak
    if willStrip
      and are_dedup_events_correlated(nil, pairedStreak, enterKillStreak)
      and multi_kill_contains_dedup_audio(pending.multiKillCount, false)
    then
      return "drop"
    end
    if are_dedup_events_correlated(pending.becameRedName, pending.killStreak, enterKillStreak)
      and multi_kill_contains_dedup_audio(pending.multiKillCount, willStrip)
    then
      return "attach_pending"
    end
  end
  return nil
end

function AnnouncerQueue:_spawn_cue_3d(active, audioId, volume, token)
  local fx = self._fx
  local play3d = fx.play_sound_3d
  if type(play3d) ~= "function" then
    return false
  end
  local x, y, z = nil, nil, nil
  local getLocalPosition = self._world.get_local_position
  if type(getLocalPosition) == "function" then
    local okPos, lx, ly, lz = pcall(getLocalPosition)
    if okPos then
      x, y, z = lx, ly, lz
    end
  end
  if x == nil or z == nil then
    if active.scope ~= "room" then
      return false
    end
    x = x or 0.0
    y = y or Config.SPAWN_DEFAULT_Y
    z = z or 0.0
  else
    y = y or Config.SPAWN_DEFAULT_Y
  end
  local opts = self._spawnOpts
  opts.onComplete = self._onCueComplete
  opts.onCompleteArg = token
  local okPlay, unit = pcall(play3d, nil, audioId, x, y, z, volume, 1.0, opts)
  opts.onComplete = nil
  opts.onCompleteArg = nil
  if not okPlay or not unit then
    return false
  end
  register_active_unit(active, unit, volume)
  return true
end

function AnnouncerQueue:_spawn_cue(active, audioId, volume, token)
  if audioId == nil or audioId == "" then
    return false
  end
  local fx = self._fx
  local unit = nil
  if fx.spawn_sound_2d then
    local opts = self._spawnOpts
    opts.onComplete = self._onCueComplete
    opts.onCompleteArg = token
    unit = fx.spawn_sound_2d(audioId, volume, 1.0, opts)
    opts.onComplete = nil
    opts.onCompleteArg = nil
  end
  if unit ~= nil then
    register_active_unit(active, unit, volume)
    return true
  end
  if self:_spawn_cue_3d(active, audioId, volume, token) then
    return true
  end
  if fx.play_local_sound and fx.play_local_sound(audioId, volume, 1.0) ~= false then
    active.hasFallback = true
    return true
  end
  return false
end

function AnnouncerQueue:_retain_gap_after_start_failure(now, gapUntil)
  if self.pending == nil and (gapUntil == nil or gapUntil <= now) then
    return false
  end
  self.state = "gap"
  self.gapUntil = gapUntil
  if self.gapUntil < now then
    self.gapUntil = now
  end
  return true
end

function AnnouncerQueue:_start_item(
  kind, scope, priority, multiKillCount, userId, itemVolume, duration,
  killStreak, becameRedName, pairedRedEnterEpoch, pairedRedEnterKillStreak, lifeEpoch, now
)
  local localId = self:_get_local_id()
  local previousGapUntil = self.gapUntil
  local shouldStripSecondary5793 = false
  local strippedRedEnterKillStreak = nil
  if kind == "multi_kill"
    and localId ~= nil
    and userId == localId
    and lifeEpoch == self.localLifeEpoch
    and (multiKillCount or 0) >= DEDUP_MIN_MULTI_KILL_COUNT
    and DEDUP_AUDIO_ID ~= nil
    and DEDUP_AUDIO_ID ~= ""
  then
    if pairedRedEnterEpoch ~= nil
      and pairedRedEnterEpoch == self.localRedEnterEpoch
      and not self.localRedEnterConsumed
    then
      shouldStripSecondary5793 = true
      strippedRedEnterKillStreak = pairedRedEnterKillStreak
    elseif self:_current_unconsumed_local_red_enter_epoch(localId, now, becameRedName, killStreak) ~= nil then
      shouldStripSecondary5793 = true
      strippedRedEnterKillStreak = self.localRedEnterKillStreak
    end
  end
  local audio1, audio2, volume, strippedSecondary5793 = resolve_item_audio(
    kind, multiKillCount, itemVolume, shouldStripSecondary5793
  )
  if audio1 == nil then
    self:_retain_gap_after_start_failure(now, previousGapUntil)
    return false, false
  end
  self.token = self.token + 1
  local token = self.token
  local active = self._activeSlot
  active.token = token
  active.kind = kind
  active.scope = scope
  active.priority = priority
  active.userId = userId
  active.lifeEpoch = lifeEpoch
  active.multiKillCount = multiKillCount
  active.killStreak = killStreak
  active.becameRedName = becameRedName
  active.playedDedupAudio = false
  active.strippedDedupAudio = false
  active.strippedRedEnterKillStreak = nil
  active.unitCount = 0
  active.remainingUnits = 0
  active.syncCompleted = 0
  active.spawning = true
  active.hasFallback = false
  self.active = active
  self.state = "playing"
  self.gapUntil = 0.0

  local started1 = self:_spawn_cue(active, audio1, volume, token)
  local started2 = self:_spawn_cue(active, audio2, volume, token)
  local playedDedupAudio = DEDUP_AUDIO_ID ~= nil and DEDUP_AUDIO_ID ~= ""
    and ((started1 and audio1 == DEDUP_AUDIO_ID) or (started2 and audio2 == DEDUP_AUDIO_ID))
  if self.active ~= active or active.token ~= token then
    return true, playedDedupAudio
  end
  active.spawning = false
  if active.unitCount == 0 and not active.hasFallback then
    self.active = nil
    if not self:_retain_gap_after_start_failure(now, previousGapUntil) then
      self.state = "idle"
      self.gapUntil = 0.0
    end
    return false, false
  end
  -- 自然完成时刻由真正起播的音频实测长度决定；watchdog 只在该时刻之后介入，
  -- 因此只会命中"完成回调丢失"而不会截断仍在播放的播报。
  local naturalDuration = 0.0
  if started1 then
    naturalDuration = max(naturalDuration, measure_audio_duration(audio1))
  end
  if started2 then
    naturalDuration = max(naturalDuration, measure_audio_duration(audio2))
  end
  if naturalDuration <= 0.0 then
    naturalDuration = duration or 1.0
  end
  active.startedAt = now
  active.naturalEndAt = now + naturalDuration
  active.watchdogAt = now + max(duration or 1.0, naturalDuration) + get_announcer_cfg().watchdogPadSec
  active.playedDedupAudio = playedDedupAudio
  if strippedSecondary5793 and DEDUP_AUDIO_ID ~= nil and DEDUP_AUDIO_ID ~= "" then
    active.strippedDedupAudio = true
    active.strippedRedEnterKillStreak = strippedRedEnterKillStreak
    self.localRedEnterConsumed = true
  end
  if kind == "red_name_enter"
    and localId ~= nil
    and userId == localId
    and lifeEpoch == self.localLifeEpoch
    and active.playedDedupAudio
  then
    self.localRedEnterEpoch = self.localRedEnterEpoch + 1
    self.localRedEnterConsumed = false
    self.localRedEnterCompletedAt = nil
    self.localRedEnterKillStreak = killStreak
  end
  if active.syncCompleted > 0 then
    active.remainingUnits = max(0, active.remainingUnits - active.syncCompleted)
    active.syncCompleted = 0
  end
  if active.remainingUnits <= 0 and not active.hasFallback then
    self:_finish_active(now, false)
  end
  return true, playedDedupAudio
end

function AnnouncerQueue:_on_unit_complete(token)
  local active = self.active
  if active == nil or active.token ~= token then
    return
  end
  if active.spawning then
    active.syncCompleted = active.syncCompleted + 1
    return
  end
  active.remainingUnits = active.remainingUnits - 1
  if active.remainingUnits <= 0 and not active.hasFallback then
    self:_finish_active(self._getNowFn(), false)
  end
end

function AnnouncerQueue:_finish_active(now, forceStop)
  local active = self.active
  if active == nil then
    return
  end
  local completedAt = nil
  if not forceStop then
    completedAt = now
  elseif active.naturalEndAt ~= nil and now + 1e-9 >= active.naturalEndAt then
    completedAt = active.naturalEndAt
  end
  if completedAt ~= nil then
    self:_record_active_completed(active, completedAt)
  end
  self.lastCue = {
    kind = active.kind,
    scope = active.scope,
    outcome = completedAt ~= nil and "completed" or "truncated",
    at = completedAt or now,
  }
  self.active = nil
  dispose_unit_entries(self._fx, active.units, active.unitCount, forceStop)
  reset_active_counters(active)
  self.state = "gap"
  self.gapUntil = now + get_announcer_cfg().gapSec
end

function AnnouncerQueue:_acquire_releasing(now, releaseSec, kind, userId, lifeEpoch)
  local pool = self._releasingPool
  local n = #pool
  local rel
  if n > 0 then
    rel = pool[n]
    pool[n] = nil
  else
    rel = {
      units = { { unit = nil, fromVolume = 0, lastVolume = 0 }, { unit = nil, fromVolume = 0, lastVolume = 0 } },
      unitCount = 0,
      startedAt = 0.0,
      releaseSec = 0.0,
      kind = nil,
      userId = nil,
      lifeEpoch = 0,
    }
  end
  rel.unitCount = 0
  rel.startedAt = now
  rel.releaseSec = releaseSec
  rel.kind = kind
  rel.userId = userId
  rel.lifeEpoch = lifeEpoch
  return rel
end

function AnnouncerQueue:_recycle_releasing(rel)
  rel.unitCount = 0
  rel.kind = nil
  rel.userId = nil
  rel.lifeEpoch = nil
  local pool = self._releasingPool
  pool[#pool + 1] = rel
end

function AnnouncerQueue:_preempt_active(now)
  local active = self.active
  if active == nil then
    return
  end
  self.token = self.token + 1
  -- 被抢占的播报没有播完，不得按"已完成"记账；结局记为 truncated。
  self.lastCue = {
    kind = active.kind,
    scope = active.scope,
    outcome = "truncated",
    at = now,
  }
  self.active = nil
  self.state = "idle"
  self.gapUntil = 0.0
  local fx = self._fx
  local releaseSec = get_announcer_cfg().releaseSec
  local setVolume = fx.set_sound_volume
  local allowFade = releaseSec > 0 and type(setVolume) == "function"
  local rel = nil
  local relCount = 0
  for i = 1, active.unitCount do
    local entry = active.units[i]
    local unit = entry.unit
    local volume = entry.volume or 100
    entry.unit = nil
    if unit ~= nil then
      if allowFade and setVolume(unit, volume) ~= false then
        if rel == nil then
          rel = self:_acquire_releasing(now, releaseSec, active.kind, active.userId, active.lifeEpoch)
        end
        relCount = relCount + 1
        local rEntry = rel.units[relCount]
        if rEntry == nil then
          rEntry = { unit = nil, fromVolume = 0, lastVolume = 0 }
          rel.units[relCount] = rEntry
        end
        rEntry.unit = unit
        rEntry.fromVolume = volume
        rEntry.lastVolume = volume
      else
        dispose_sound_unit(fx, unit, true)
      end
    end
  end
  reset_active_counters(active)
  if rel ~= nil then
    rel.unitCount = relCount
    self.releasing[#self.releasing + 1] = rel
  end
end

function AnnouncerQueue:_update_releasing(now)
  local releasing = self.releasing
  if #releasing == 0 then
    return
  end
  local fx = self._fx
  local setVolume = fx.set_sound_volume
  local i = 1
  while i <= #releasing do
    local rel = releasing[i]
    local elapsed = now - rel.startedAt
    local progress = elapsed / rel.releaseSec
    if progress < 0.0 then
      progress = 0.0
    end
    local volumeFailed = type(setVolume) ~= "function"
    local done = progress >= 1.0 - 1e-9 or volumeFailed
    if not done then
      for j = 1, rel.unitCount do
        local entry = rel.units[j]
        local volume = entry.fromVolume * (1.0 - progress)
        if volume < 0.0 then
          volume = 0.0
        end
        if volume ~= entry.lastVolume then
          if setVolume(entry.unit, volume) == false then
            volumeFailed = true
            done = true
            break
          end
          entry.lastVolume = volume
        end
      end
    end
    if done then
      for j = 1, rel.unitCount do
        local entry = rel.units[j]
        local unit = entry.unit
        entry.unit = nil
        if not volumeFailed and entry.lastVolume ~= 0 then
          setVolume(unit, 0)
          entry.lastVolume = 0
        end
        dispose_sound_unit(fx, unit, true)
      end
      releasing[i] = releasing[#releasing]
      releasing[#releasing] = nil
      self:_recycle_releasing(rel)
    else
      i = i + 1
    end
  end
end

function AnnouncerQueue:_promote_alt_red_enter(now)
  local pending = self.pending
  if pending == nil then
    return false
  end
  if pending.hasAltRedEnter and (now == nil or now <= pending.altExpiresAt) then
    local priority = pending.altPriority
    local userId = pending.altUserId
    local volume = pending.altVolume
    local duration = pending.altDuration
    local expiresAt = pending.altExpiresAt
    local killStreak = pending.altKillStreak
    local altLifeEpoch = pending.altLifeEpoch
    self:_set_pending(
      "red_name_enter", "room", priority, nil, userId, volume, duration, expiresAt,
      killStreak, nil, nil, nil, altLifeEpoch
    )
    return true
  end
  clear_alt_red_enter(pending)
  self.pending = nil
  return false
end

function AnnouncerQueue:_evict_pending_for_room_start(scope, priority, userId, now, lifeEpoch)
  local pending = self.pending
  if pending == nil then
    return
  end
  if pending.hasAltRedEnter
    and (now == nil or now <= pending.altExpiresAt)
    and not is_higher_priority(scope, priority, "room", pending.altPriority)
    and (userId == nil or userId ~= pending.altUserId
      or (lifeEpoch ~= nil and pending.altLifeEpoch ~= lifeEpoch))
  then
    self:_promote_alt_red_enter(now)
    return
  end
  clear_alt_red_enter(pending)
  self.pending = nil
end

function AnnouncerQueue:_prune_pending(now)
  local pending = self.pending
  if pending == nil or now == nil then
    return false
  end
  if pending.hasAltRedEnter and now > pending.altExpiresAt then
    clear_alt_red_enter(pending)
  end
  if now > pending.expiresAt then
    self:_promote_alt_red_enter(now)
    return true
  end
  return false
end

function AnnouncerQueue:cancel_local_pending(now)
  local t = now ~= nil and now or self._getNowFn()
  self:_prune_pending(t)
  local pending = self.pending
  if pending ~= nil and pending.scope == "local" then
    self:_promote_alt_red_enter(t)
    return true
  end
  return false
end

function AnnouncerQueue:on_local_death(now, lifeId, serverTime)
  if self:is_stale_local_evidence(lifeId, serverTime) then
    if lifeId ~= nil then
      self:note_stale_local_life(lifeId)
    end
    return false
  end
  if lifeId ~= nil then
    self:sync_local_life(lifeId, now, nil)
  end
  -- 新接受的本地阵亡（含无编号）解除旧命阵亡忽略窗口并立即取消本地待播。
  self.postRespawnDead = true
  self.staleDeadLifeId = nil
  return self:cancel_local_pending(now)
end

function AnnouncerQueue:_set_pending(
  kind, scope, priority, multiKillCount, userId, volume, duration, expiresAt,
  killStreak, becameRedName, pairedRedEnterEpoch, pairedRedEnterKillStreak, lifeEpoch
)
  local slot = self._pendingSlot
  slot.kind = kind
  slot.scope = scope
  slot.priority = priority
  slot.multiKillCount = multiKillCount
  slot.killStreak = killStreak
  slot.becameRedName = becameRedName
  slot.userId = userId
  slot.lifeEpoch = lifeEpoch
  slot.volume = volume
  slot.duration = duration
  slot.expiresAt = expiresAt
  slot.pairedRedEnterEpoch = pairedRedEnterEpoch
  slot.pairedRedEnterKillStreak = pairedRedEnterKillStreak
  clear_alt_red_enter(slot)
  self.pending = slot
end

function AnnouncerQueue:_merge_pending(
  kind, scope, priority, multiKillCount, userId, volume, duration, expiresAt,
  killStreak, becameRedName, pairedRedEnterEpoch, pairedRedEnterKillStreak, lifeEpoch, now
)
  self:_prune_pending(now)
  local pending = self.pending
  if pending == nil then
    self:_set_pending(
      kind, scope, priority, multiKillCount, userId, volume, duration, expiresAt,
      killStreak, becameRedName, pairedRedEnterEpoch, pairedRedEnterKillStreak, lifeEpoch
    )
    return true
  end
  if kind == "multi_kill" and pending.kind == "multi_kill" then
    if pending.lifeEpoch ~= lifeEpoch then
      self:_set_pending(
        kind, scope, priority, multiKillCount, userId, volume, duration, expiresAt,
        killStreak, becameRedName, pairedRedEnterEpoch, pairedRedEnterKillStreak, lifeEpoch
      )
      return true
    end
    if multiKillCount > pending.multiKillCount then
      local prevDedupEligible = (pending.multiKillCount or 0) >= DEDUP_MIN_MULTI_KILL_COUNT
      local keepPrevPair = prevDedupEligible and pending.pairedRedEnterEpoch ~= nil
      local keepPrevReverseRed = prevDedupEligible and pending.becameRedName == true
      pending.multiKillCount = multiKillCount
      pending.volume = volume
      pending.duration = duration
      if pairedRedEnterEpoch ~= nil then
        pending.pairedRedEnterEpoch = pairedRedEnterEpoch
        pending.pairedRedEnterKillStreak = pairedRedEnterKillStreak
      elseif not keepPrevPair then
        pending.pairedRedEnterEpoch = nil
        pending.pairedRedEnterKillStreak = nil
      end
      if not (keepPrevReverseRed and becameRedName == false) then
        pending.killStreak = killStreak
        pending.becameRedName = becameRedName
      end
    end
    pending.expiresAt = expiresAt
    return true
  end
  if not is_at_least_priority(scope, priority, pending.scope, pending.priority) then
    return false
  end
  self:_set_pending(
    kind, scope, priority, multiKillCount, userId, volume, duration, expiresAt,
    killStreak, becameRedName, pairedRedEnterEpoch, pairedRedEnterKillStreak, lifeEpoch
  )
  return true
end

function AnnouncerQueue:_enqueue(kind, scope, multiKillCount, userId, volume, duration, killStreak, becameRedName, now, staleLocalOrigin)
  -- 生命周期归属在入口快照：在途记录只携带入队时的 lifeEpoch，不随当前生命重写
  local lifeEpoch = staleLocalOrigin and (self.localLifeEpoch - 1) or self.localLifeEpoch
  local priority = get_priority(kind)
  local expiresAt = now + get_ttl_sec(kind)
  self:_prune_pending(now)
  if kind == "red_name_enter" then
    if self:_is_duplicate_red_name_enter(userId, now, lifeEpoch) then
      return false
    end
    if self:_is_superseded_by_pending_current_local_red_enter(scope, priority, userId, lifeEpoch, now) then
      return false
    end
    local dedupAction = self:_classify_red_name_enter_5793_dedup(userId, killStreak, now, lifeEpoch)
    if dedupAction == "drop" then
      return false
    end
    if dedupAction == "attach_pending" then
      local pending = self.pending
      if pending ~= nil and not pending.hasAltRedEnter then
        pending.hasAltRedEnter = true
        pending.altPriority = priority
        pending.altUserId = userId
        pending.altVolume = volume
        pending.altDuration = duration
        pending.altExpiresAt = expiresAt
        pending.altKillStreak = killStreak
        pending.altLifeEpoch = lifeEpoch
      end
      return false
    end
  end
  local pairedRedEnterEpoch = nil
  local pairedRedEnterKillStreak = nil
  if kind == "multi_kill"
    and userId ~= nil
    and userId == self:_get_local_id()
    and (multiKillCount or 0) >= DEDUP_MIN_MULTI_KILL_COUNT
  then
    pairedRedEnterEpoch = self:_current_unconsumed_local_red_enter_epoch(userId, now, becameRedName, killStreak)
    if pairedRedEnterEpoch ~= nil then
      pairedRedEnterKillStreak = self.localRedEnterKillStreak
    end
  end
  if self.state == "idle" then
    return self:_start_item(
      kind, scope, priority, multiKillCount, userId, volume, duration,
      killStreak, becameRedName, pairedRedEnterEpoch, pairedRedEnterKillStreak, lifeEpoch, now
    )
  end
  if self.state == "gap" and self.active == nil then
    local pending = self.pending
    if pending == nil then
      if scope == "room" then
        return self:_start_item(
          kind, scope, priority, multiKillCount, userId, volume, duration,
          killStreak, becameRedName, pairedRedEnterEpoch, pairedRedEnterKillStreak, lifeEpoch, now
        )
      end
      self:_set_pending(
        kind, scope, priority, multiKillCount, userId, volume, duration, expiresAt,
        killStreak, becameRedName, pairedRedEnterEpoch, pairedRedEnterKillStreak, lifeEpoch
      )
      return true
    end
    if scope == "room" and is_higher_priority(scope, priority, pending.scope, pending.priority) then
      self:_evict_pending_for_room_start(scope, priority, userId, now, lifeEpoch)
      return self:_start_item(
        kind, scope, priority, multiKillCount, userId, volume, duration,
        killStreak, becameRedName, pairedRedEnterEpoch, pairedRedEnterKillStreak, lifeEpoch, now
      )
    end
    return self:_merge_pending(
      kind, scope, priority, multiKillCount, userId, volume, duration, expiresAt,
      killStreak, becameRedName, pairedRedEnterEpoch, pairedRedEnterKillStreak, lifeEpoch, now
    )
  end
  local active = self.active
  if active == nil then
    return self:_start_item(
      kind, scope, priority, multiKillCount, userId, volume, duration,
      killStreak, becameRedName, pairedRedEnterEpoch, pairedRedEnterKillStreak, lifeEpoch, now
    )
  end
  if scope == "room"
    and not active.hasFallback
    and is_higher_priority(scope, priority, active.scope, active.priority)
  then
    self:_preempt_active(now)
    local pending = self.pending
    if pending ~= nil and is_higher_priority(scope, priority, pending.scope, pending.priority) then
      self:_evict_pending_for_room_start(scope, priority, userId, now, lifeEpoch)
    end
    return self:_start_item(
      kind, scope, priority, multiKillCount, userId, volume, duration,
      killStreak, becameRedName, pairedRedEnterEpoch, pairedRedEnterKillStreak, lifeEpoch, now
    )
  end
  return self:_merge_pending(
    kind, scope, priority, multiKillCount, userId, volume, duration, expiresAt,
    killStreak, becameRedName, pairedRedEnterEpoch, pairedRedEnterKillStreak, lifeEpoch, now
  )
end

function AnnouncerQueue:enqueue_multi_kill(count, cfg, now, userId, killStreak, becameRedName)
  local streak = type(killStreak) == "number" and killStreak or nil
  local became = nil
  if type(becameRedName) == "boolean" then
    became = becameRedName
  end
  return self:_enqueue("multi_kill", "local", count, userId, cfg.volume, cfg.duration or 1.0, streak, became, now)
end

function AnnouncerQueue:enqueue_room(kind, ev, now, staleLocalOrigin)
  local cfg = FX_ASSETS[kind]
  if not cfg then
    return false
  end
  local isEnter = (kind == "red_name_enter" and type(ev) == "table")
  local userId = isEnter and ev.userId or nil
  local streak = (isEnter and type(ev.killStreak) == "number") and ev.killStreak or nil
  return self:_enqueue(
    kind, "room", nil, userId, cfg.volume, cfg.duration or 1.0, streak, nil, now,
    isEnter and staleLocalOrigin == true
  )
end

function AnnouncerQueue:step(now, localDead, localDeadLifeId)
  self:_update_releasing(now)
  local staleDead = self:is_stale_local_dead_life(localDeadLifeId)
  if localDead and not staleDead then
    self:cancel_local_pending(now)
  else
    self:_prune_pending(now)
  end
  local active = self.active
  if active ~= nil and now + 1e-9 >= active.watchdogAt then
    self:_finish_active(now, true)
  end
  if self.state == "gap" and now + 1e-9 >= self.gapUntil then
    self:_prune_pending(now)
    local pending = self.pending
    self.pending = nil
    if pending ~= nil then
      local pKind = pending.kind
      local pScope = pending.scope
      local pPriority = pending.priority
      local pMultiKillCount = pending.multiKillCount
      local pUserId = pending.userId
      local pVolume = pending.volume
      local pDuration = pending.duration
      local pKillStreak = pending.killStreak
      local pBecameRedName = pending.becameRedName
      local pPairedEpoch = pending.pairedRedEnterEpoch
      local pPairedStreak = pending.pairedRedEnterKillStreak
      local pLifeEpoch = pending.lifeEpoch
      local hasAlt = pending.hasAltRedEnter
      local altPriority = pending.altPriority
      local altUserId = pending.altUserId
      local altVolume = pending.altVolume
      local altDuration = pending.altDuration
      local altExpiresAt = pending.altExpiresAt
      local altKillStreak = pending.altKillStreak
      local altLifeEpoch = pending.altLifeEpoch
      clear_alt_red_enter(pending)

      local started, playedDedupAudio = self:_start_item(
        pKind, pScope, pPriority, pMultiKillCount, pUserId, pVolume, pDuration,
        pKillStreak, pBecameRedName, pPairedEpoch, pPairedStreak, pLifeEpoch, now
      )
      local altConsumedByDedup = playedDedupAudio and is_red_enter_dedup_audio()
      if hasAlt and not altConsumedByDedup and now <= altExpiresAt then
        if not started then
          started = self:_start_item(
            "red_name_enter", "room", altPriority, nil, altUserId, altVolume, altDuration,
            altKillStreak, nil, nil, nil, altLifeEpoch, now
          )
        elseif self.pending == nil then
          self:_set_pending(
            "red_name_enter", "room", altPriority, nil, altUserId, altVolume, altDuration, altExpiresAt,
            altKillStreak, nil, nil, nil, altLifeEpoch
          )
        end
      end
      if not started then
        self.state = "idle"
        self.gapUntil = 0.0
      end
    else
      self.state = "idle"
      self.gapUntil = 0.0
    end
  end
end

function AnnouncerQueue:destroy()
  self.token = self.token + 1
  local active = self.active
  self.active = nil
  if active ~= nil then
    dispose_unit_entries(self._fx, active.units, active.unitCount, true)
    reset_active_counters(active)
  end
  local releasing = self.releasing
  for i = 1, #releasing do
    local rel = releasing[i]
    dispose_unit_entries(self._fx, rel.units, rel.unitCount, true)
    self:_recycle_releasing(rel)
    releasing[i] = nil
  end
  clear_alt_red_enter(self._pendingSlot)
  self.pending = nil
  self.state = "idle"
  self.gapUntil = 0.0
  self.observedLifeId = nil
  self.awaitingPostRespawnLifeId = false
  self.localLifeEpoch = 0
  self.staleDeadLifeId = nil
  self.staleLifeCeiling = nil
  self.postRespawnDead = false
  self.lastRespawnServerTime = nil
  self.lastLocalHudServerTime = nil
  self.localRedEnterEpoch = 0
  self.localRedEnterConsumed = true
  self.localRedEnterCompletedAt = nil
  self.localRedEnterKillStreak = nil
  self.localMultiKill5793CompletedAt = nil
  self.localMultiKill5793KillStreak = nil
  self.localMultiKill5793BecameRedName = nil
end

return AnnouncerQueue
