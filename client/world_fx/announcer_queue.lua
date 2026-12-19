local Config = require("common.kernel.api").Config
local VisualAssets = require("client.ui_kit.api").VisualAssets

local AnnouncerQueue = {}
AnnouncerQueue.__index = AnnouncerQueue

local min = math.min
local max = math.max
local type = type

local FX_ASSETS = VisualAssets.FX_ASSETS
local MULTI_KILL = VisualAssets.MULTI_KILL

local function get_announcer_cfg()
  return VisualAssets.ANNOUNCER
end

local function get_dedup_audio_id()
  return get_announcer_cfg().dedupAudioId
end

local function get_dedup_min_multi_kill_count()
  return get_announcer_cfg().dedupMinMultiKillCount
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
  local dedupAudioId = get_dedup_audio_id()
  if stripSecondary5793 and dedupAudioId ~= nil and dedupAudioId ~= "" and secondary == dedupAudioId then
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
  if (count or 0) < get_dedup_min_multi_kill_count() then
    return false
  end
  local a1, a2 = resolve_multi_kill_audio(count, stripSecondary5793)
  return a1 == get_dedup_audio_id() or a2 == get_dedup_audio_id()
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

local function reset_active_counters(active)
  active.unitCount = 0
  active.remainingUnits = 0
  active.syncCompleted = 0
  active.spawning = false
  active.hasFallback = false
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
  self.localRedEnterEpoch = 0
  self.localRedEnterConsumed = true
  self.localRedEnterCompletedAt = nil
  self.localRedEnterAudioId = nil
  self.localRedEnterKillStreak = nil
  self.localMultiKill5793CompletedAt = nil
  self.localMultiKill5793AudioId = nil
  self.localMultiKill5793KillStreak = nil
  self.localMultiKill5793BecameRedName = nil
  self._activeSlot = {
    token = 0,
    kind = nil,
    scope = nil,
    priority = 0,
    userId = nil,
    multiKillCount = nil,
    killStreak = nil,
    becameRedName = nil,
    playedDedupAudioId = nil,
    strippedDedupAudioId = nil,
    strippedRedEnterKillStreak = nil,
    units = { { unit = nil, volume = 0 }, { unit = nil, volume = 0 } },
    unitCount = 0,
    remainingUnits = 0,
    syncCompleted = 0,
    spawning = false,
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
    volume = nil,
    duration = 1.0,
    expiresAt = 0.0,
    pairedRedEnterEpoch = nil,
    pairedRedEnterAudioId = nil,
    pairedRedEnterKillStreak = nil,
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

function AnnouncerQueue:_current_unconsumed_local_red_enter_epoch(localId, now, becameRedName, killStreak)
  if localId == nil or self.localRedEnterConsumed then
    return nil
  end
  local dedupAudioId = get_dedup_audio_id()
  if dedupAudioId == nil or dedupAudioId == "" or self.localRedEnterAudioId ~= dedupAudioId then
    return nil
  end
  if not are_dedup_events_correlated(becameRedName, killStreak, self.localRedEnterKillStreak) then
    return nil
  end
  local active = self.active
  if active ~= nil
    and active.kind == "red_name_enter"
    and active.userId == localId
    and active.playedDedupAudioId == dedupAudioId
  then
    return self.localRedEnterEpoch
  end
  if self:_is_within_dedup_window(self.localRedEnterCompletedAt, now) then
    return self.localRedEnterEpoch
  end
  return nil
end

function AnnouncerQueue:_record_active_completed(active, now)
  if active == nil or active.playedDedupAudioId == nil then
    return
  end
  local localId = self:_get_local_id()
  if localId == nil or active.userId ~= localId then
    return
  end
  if active.kind == "red_name_enter" then
    self.localRedEnterCompletedAt = now
    self.localRedEnterAudioId = active.playedDedupAudioId
    self.localRedEnterKillStreak = active.killStreak
  elseif active.kind == "multi_kill"
    and (active.multiKillCount or 0) >= get_dedup_min_multi_kill_count()
    and active.becameRedName ~= false
  then
    self.localMultiKill5793CompletedAt = now
    self.localMultiKill5793AudioId = active.playedDedupAudioId
    self.localMultiKill5793KillStreak = active.killStreak
    self.localMultiKill5793BecameRedName = active.becameRedName
  end
end

function AnnouncerQueue:_is_duplicate_red_name_enter(userId)
  if userId == nil then
    return false
  end
  local active = self.active
  if active ~= nil and active.kind == "red_name_enter" and active.userId == userId then
    return true
  end
  local pending = self.pending
  if pending ~= nil and pending.kind == "red_name_enter" and pending.userId == userId then
    return true
  end
  return false
end

function AnnouncerQueue:_should_drop_red_name_enter_5793(userId, enterKillStreak, now)
  local localId = self:_get_local_id()
  if localId == nil or userId ~= localId then
    return false
  end
  local dedupAudioId = get_dedup_audio_id()
  local enterAudioId = get_red_enter_audio_id()
  if dedupAudioId == nil or dedupAudioId == "" or enterAudioId ~= dedupAudioId then
    return false
  end
  local minCount = get_dedup_min_multi_kill_count()
  local active = self.active
  if active ~= nil
    and active.kind == "multi_kill"
    and active.userId == localId
    and (active.multiKillCount or 0) >= minCount
  then
    if active.playedDedupAudioId == enterAudioId
      and are_dedup_events_correlated(active.becameRedName, active.killStreak, enterKillStreak)
    then
      return true
    end
    local strippedStreak = active.strippedRedEnterKillStreak ~= nil
      and active.strippedRedEnterKillStreak or active.killStreak
    if active.strippedDedupAudioId == enterAudioId
      and are_dedup_events_correlated(nil, strippedStreak, enterKillStreak)
    then
      return true
    end
  end
  local pending = self.pending
  if pending ~= nil
    and pending.kind == "multi_kill"
    and pending.userId == localId
    and (pending.multiKillCount or 0) >= minCount
  then
    local willStrip = pending.pairedRedEnterEpoch ~= nil
      and pending.pairedRedEnterEpoch == self.localRedEnterEpoch
      and not self.localRedEnterConsumed
      and self.localRedEnterAudioId == enterAudioId
      and pending.pairedRedEnterAudioId == enterAudioId
    local pairedStreak = pending.pairedRedEnterKillStreak ~= nil
      and pending.pairedRedEnterKillStreak or pending.killStreak
    if willStrip
      and are_dedup_events_correlated(nil, pairedStreak, enterKillStreak)
      and multi_kill_contains_dedup_audio(pending.multiKillCount, false)
    then
      return true
    end
    if are_dedup_events_correlated(pending.becameRedName, pending.killStreak, enterKillStreak)
      and multi_kill_contains_dedup_audio(pending.multiKillCount, willStrip)
    then
      return true
    end
  end
  return self.localMultiKill5793AudioId == enterAudioId
    and self:_is_within_dedup_window(self.localMultiKill5793CompletedAt, now)
    and are_dedup_events_correlated(
      self.localMultiKill5793BecameRedName,
      self.localMultiKill5793KillStreak,
      enterKillStreak
    )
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
    return true
  elseif fx.play_local_sound then
    if fx.play_local_sound(audioId, volume, 1.0) ~= false then
      active.hasFallback = true
      return true
    end
  end
  return false
end

function AnnouncerQueue:_start_item(
  kind, scope, priority, multiKillCount, userId, itemVolume, duration,
  killStreak, becameRedName, pairedRedEnterEpoch, pairedRedEnterAudioId, pairedRedEnterKillStreak, now
)
  local localId = self:_get_local_id()
  local dedupAudioId = get_dedup_audio_id()
  local shouldStripSecondary5793 = false
  local strippedRedEnterKillStreak = nil
  if kind == "multi_kill"
    and localId ~= nil
    and userId == localId
    and (multiKillCount or 0) >= get_dedup_min_multi_kill_count()
    and dedupAudioId ~= nil
    and dedupAudioId ~= ""
  then
    if pairedRedEnterEpoch ~= nil
      and pairedRedEnterEpoch == self.localRedEnterEpoch
      and not self.localRedEnterConsumed
      and self.localRedEnterAudioId == dedupAudioId
      and pairedRedEnterAudioId == dedupAudioId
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
    return false
  end
  self.token = self.token + 1
  local token = self.token
  local active = self._activeSlot
  active.token = token
  active.kind = kind
  active.scope = scope
  active.priority = priority
  active.userId = userId
  active.multiKillCount = multiKillCount
  active.killStreak = killStreak
  active.becameRedName = becameRedName
  active.playedDedupAudioId = nil
  active.strippedDedupAudioId = nil
  active.strippedRedEnterKillStreak = nil
  active.unitCount = 0
  active.remainingUnits = 0
  active.syncCompleted = 0
  active.spawning = true
  active.hasFallback = false
  active.watchdogAt = now + (duration or 1.0) + get_announcer_cfg().watchdogPadSec
  self.active = active
  self.state = "playing"
  self.gapUntil = 0.0

  local started1 = self:_spawn_cue(active, audio1, volume, token)
  local started2 = self:_spawn_cue(active, audio2, volume, token)
  if self.active ~= active or active.token ~= token then
    return true
  end
  active.spawning = false
  if active.unitCount == 0 and not active.hasFallback then
    self.active = nil
    self.state = "idle"
    return false
  end
  if dedupAudioId ~= nil and dedupAudioId ~= "" then
    if (started1 and audio1 == dedupAudioId) or (started2 and audio2 == dedupAudioId) then
      active.playedDedupAudioId = dedupAudioId
    end
  end
  if strippedSecondary5793 and dedupAudioId ~= nil and dedupAudioId ~= "" then
    active.strippedDedupAudioId = dedupAudioId
    active.strippedRedEnterKillStreak = strippedRedEnterKillStreak
    self.localRedEnterConsumed = true
  end
  if kind == "red_name_enter" and localId ~= nil and userId == localId and active.playedDedupAudioId ~= nil then
    self.localRedEnterEpoch = self.localRedEnterEpoch + 1
    self.localRedEnterConsumed = false
    self.localRedEnterCompletedAt = nil
    self.localRedEnterAudioId = active.playedDedupAudioId
    self.localRedEnterKillStreak = killStreak
  end
  if active.syncCompleted > 0 then
    active.remainingUnits = max(0, active.remainingUnits - active.syncCompleted)
    active.syncCompleted = 0
  end
  if active.remainingUnits <= 0 and not active.hasFallback then
    self:_finish_active(now, false)
  end
  return true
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
  self:_record_active_completed(active, now)
  self.active = nil
  dispose_unit_entries(self._fx, active.units, active.unitCount, forceStop)
  reset_active_counters(active)
  self.state = "gap"
  self.gapUntil = now + get_announcer_cfg().gapSec
end

function AnnouncerQueue:_acquire_releasing(now, releaseSec)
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
    }
  end
  rel.unitCount = 0
  rel.startedAt = now
  rel.releaseSec = releaseSec
  return rel
end

function AnnouncerQueue:_recycle_releasing(rel)
  rel.unitCount = 0
  local pool = self._releasingPool
  pool[#pool + 1] = rel
end

function AnnouncerQueue:_preempt_active(now)
  local active = self.active
  if active == nil then
    return
  end
  self.token = self.token + 1
  self:_record_active_completed(active, now)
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
          rel = self:_acquire_releasing(now, releaseSec)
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

function AnnouncerQueue:_prune_pending(now)
  local pending = self.pending
  if pending ~= nil and now ~= nil and now > pending.expiresAt then
    self.pending = nil
    return true
  end
  return false
end

function AnnouncerQueue:cancel_local_pending()
  local pending = self.pending
  if pending ~= nil and pending.scope == "local" then
    self.pending = nil
    return true
  end
  return false
end

function AnnouncerQueue:_is_local_player_dead()
  local getLocalAttrs = self._world.get_local_char_attrs
  if type(getLocalAttrs) ~= "function" then
    return false
  end
  local attrs = getLocalAttrs()
  if type(attrs) ~= "table" then
    return false
  end
  return attrs[Config.ATTRS.STATE] == Config.PLAYER_STATE.DEAD
end

function AnnouncerQueue:_set_pending(
  kind, scope, priority, multiKillCount, userId, volume, duration, expiresAt,
  killStreak, becameRedName, pairedRedEnterEpoch, pairedRedEnterAudioId, pairedRedEnterKillStreak
)
  local slot = self._pendingSlot
  slot.kind = kind
  slot.scope = scope
  slot.priority = priority
  slot.multiKillCount = multiKillCount
  slot.killStreak = killStreak
  slot.becameRedName = becameRedName
  slot.userId = userId
  slot.volume = volume
  slot.duration = duration
  slot.expiresAt = expiresAt
  slot.pairedRedEnterEpoch = pairedRedEnterEpoch
  slot.pairedRedEnterAudioId = pairedRedEnterAudioId
  slot.pairedRedEnterKillStreak = pairedRedEnterKillStreak
  self.pending = slot
end

function AnnouncerQueue:_merge_pending(
  kind, scope, priority, multiKillCount, userId, volume, duration, expiresAt,
  killStreak, becameRedName, pairedRedEnterEpoch, pairedRedEnterAudioId, pairedRedEnterKillStreak, now
)
  self:_prune_pending(now)
  local pending = self.pending
  if pending == nil then
    self:_set_pending(
      kind, scope, priority, multiKillCount, userId, volume, duration, expiresAt,
      killStreak, becameRedName, pairedRedEnterEpoch, pairedRedEnterAudioId, pairedRedEnterKillStreak
    )
    return true
  end
  if kind == "multi_kill" and pending.kind == "multi_kill" then
    if multiKillCount > pending.multiKillCount then
      local minCount = get_dedup_min_multi_kill_count()
      local prevDedupEligible = (pending.multiKillCount or 0) >= minCount
      local keepPrevPair = prevDedupEligible and pending.pairedRedEnterEpoch ~= nil
      local keepPrevReverseRed = prevDedupEligible and pending.becameRedName == true
      pending.multiKillCount = multiKillCount
      pending.volume = volume
      pending.duration = duration
      if pairedRedEnterEpoch ~= nil then
        pending.pairedRedEnterEpoch = pairedRedEnterEpoch
        pending.pairedRedEnterAudioId = pairedRedEnterAudioId
        pending.pairedRedEnterKillStreak = pairedRedEnterKillStreak
      elseif not keepPrevPair then
        pending.pairedRedEnterEpoch = nil
        pending.pairedRedEnterAudioId = nil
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
    killStreak, becameRedName, pairedRedEnterEpoch, pairedRedEnterAudioId, pairedRedEnterKillStreak
  )
  return true
end

function AnnouncerQueue:_enqueue(kind, scope, multiKillCount, userId, volume, duration, killStreak, becameRedName, now)
  local priority = get_priority(kind)
  local expiresAt = now + get_ttl_sec(kind)
  self:_prune_pending(now)
  if kind == "red_name_enter" then
    if self:_is_duplicate_red_name_enter(userId) then
      return false
    end
    if self:_should_drop_red_name_enter_5793(userId, killStreak, now) then
      return false
    end
  end
  local pairedRedEnterEpoch = nil
  local pairedRedEnterAudioId = nil
  local pairedRedEnterKillStreak = nil
  if kind == "multi_kill"
    and userId ~= nil
    and userId == self:_get_local_id()
    and (multiKillCount or 0) >= get_dedup_min_multi_kill_count()
  then
    pairedRedEnterEpoch = self:_current_unconsumed_local_red_enter_epoch(userId, now, becameRedName, killStreak)
    if pairedRedEnterEpoch ~= nil then
      pairedRedEnterAudioId = self.localRedEnterAudioId
      pairedRedEnterKillStreak = self.localRedEnterKillStreak
    end
  end
  if self.state == "idle" then
    return self:_start_item(
      kind, scope, priority, multiKillCount, userId, volume, duration,
      killStreak, becameRedName, pairedRedEnterEpoch, pairedRedEnterAudioId, pairedRedEnterKillStreak, now
    )
  end
  if self.state == "gap" and self.active == nil then
    local pending = self.pending
    if pending == nil then
      if scope == "room" then
        return self:_start_item(
          kind, scope, priority, multiKillCount, userId, volume, duration,
          killStreak, becameRedName, pairedRedEnterEpoch, pairedRedEnterAudioId, pairedRedEnterKillStreak, now
        )
      end
      self:_set_pending(
        kind, scope, priority, multiKillCount, userId, volume, duration, expiresAt,
        killStreak, becameRedName, pairedRedEnterEpoch, pairedRedEnterAudioId, pairedRedEnterKillStreak
      )
      return true
    end
    if scope == "room" and is_higher_priority(scope, priority, pending.scope, pending.priority) then
      self.pending = nil
      return self:_start_item(
        kind, scope, priority, multiKillCount, userId, volume, duration,
        killStreak, becameRedName, pairedRedEnterEpoch, pairedRedEnterAudioId, pairedRedEnterKillStreak, now
      )
    end
    return self:_merge_pending(
      kind, scope, priority, multiKillCount, userId, volume, duration, expiresAt,
      killStreak, becameRedName, pairedRedEnterEpoch, pairedRedEnterAudioId, pairedRedEnterKillStreak, now
    )
  end
  local active = self.active
  if active == nil then
    return self:_start_item(
      kind, scope, priority, multiKillCount, userId, volume, duration,
      killStreak, becameRedName, pairedRedEnterEpoch, pairedRedEnterAudioId, pairedRedEnterKillStreak, now
    )
  end
  if scope == "room"
    and not active.hasFallback
    and is_higher_priority(scope, priority, active.scope, active.priority)
  then
    self:_preempt_active(now)
    local pending = self.pending
    if pending ~= nil and is_higher_priority(scope, priority, pending.scope, pending.priority) then
      self.pending = nil
    end
    return self:_start_item(
      kind, scope, priority, multiKillCount, userId, volume, duration,
      killStreak, becameRedName, pairedRedEnterEpoch, pairedRedEnterAudioId, pairedRedEnterKillStreak, now
    )
  end
  return self:_merge_pending(
    kind, scope, priority, multiKillCount, userId, volume, duration, expiresAt,
    killStreak, becameRedName, pairedRedEnterEpoch, pairedRedEnterAudioId, pairedRedEnterKillStreak, now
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

function AnnouncerQueue:enqueue_room(kind, ev, now)
  local cfg = FX_ASSETS[kind]
  if not cfg then
    return false
  end
  local isEnter = (kind == "red_name_enter" and type(ev) == "table")
  local userId = isEnter and ev.userId or nil
  local streak = (isEnter and type(ev.killStreak) == "number") and ev.killStreak or nil
  return self:_enqueue(kind, "room", nil, userId, cfg.volume, cfg.duration or 1.0, streak, nil, now)
end

function AnnouncerQueue:step(now)
  self:_update_releasing(now)
  self:_prune_pending(now)
  if self.pending ~= nil and self.pending.scope == "local" and self:_is_local_player_dead() then
    self.pending = nil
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
      local started = self:_start_item(
        pending.kind,
        pending.scope,
        pending.priority,
        pending.multiKillCount,
        pending.userId,
        pending.volume,
        pending.duration,
        pending.killStreak,
        pending.becameRedName,
        pending.pairedRedEnterEpoch,
        pending.pairedRedEnterAudioId,
        pending.pairedRedEnterKillStreak,
        now
      )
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
  self.pending = nil
  self.state = "idle"
  self.gapUntil = 0.0
  self.localRedEnterEpoch = 0
  self.localRedEnterConsumed = true
  self.localRedEnterCompletedAt = nil
  self.localRedEnterAudioId = nil
  self.localRedEnterKillStreak = nil
  self.localMultiKill5793CompletedAt = nil
  self.localMultiKill5793AudioId = nil
  self.localMultiKill5793KillStreak = nil
  self.localMultiKill5793BecameRedName = nil
end

return AnnouncerQueue
