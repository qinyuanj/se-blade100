local Config = require("common.kernel.api").Config
local PresentationRules = require("common.protocol.api").PresentationRules
local Protocol = require("common.protocol.api").Protocol
local VisualAssets = require("client.ui_kit.api").VisualAssets
local CombatJuice2D = require("client.ui_kit.api").CombatJuice2D
local EuiPrimitives = require("client.ui_kit.api").EuiPrimitives
local AnnouncerQueue = require("client.world_fx.announcer_queue")

local FxPlayer = {}
FxPlayer.__index = FxPlayer

local floor = math.floor
local min = math.min
local max = math.max
local type = type
local tostring = tostring
local pairs = pairs

local LIMITS = VisualAssets.FX_LIMITS
local IMPORTANCE = VisualAssets.FX_IMPORTANCE
local JUICE = VisualAssets.COMBAT_JUICE
local FX_ASSETS = VisualAssets.FX_ASSETS
local MULTI_KILL = VisualAssets.MULTI_KILL

local IMP_AMBIENT = IMPORTANCE.AMBIENT or 1
local IMP_NEARBY = IMPORTANCE.NEARBY or 2
local IMP_SELF = IMPORTANCE.SELF or 3
local FEEDBACK_SECONDARY = 1
local FEEDBACK_LOCAL = 2
local FEEDBACK_KILL = 3
local FEEDBACK_ANNOUNCER = 4

local function frame_limit(maximum, priority, isSound)
  if priority == FEEDBACK_ANNOUNCER then
    return maximum
  end
  local reserved = isSound and 2 or 0
  if priority < FEEDBACK_KILL then
    reserved = reserved + 1
  end
  if priority == FEEDBACK_SECONDARY then
    reserved = reserved + 2
  end
  return max(1, maximum - reserved)
end

local function allow_creation(self, countField, maximum, priority)
  return not self.frameBudgetActive or self[countField] < frame_limit(maximum, priority, countField == "frameSoundCreateCount")
end

local function budget_sound_port(self, fn, priority, localSound)
  if not fn then
    return nil
  end
  return function(...)
    if not allow_creation(self, "frameSoundCreateCount", Config.MAX_NEW_SOUNDS_PER_FRAME, priority) then
      if localSound then return false end
      return nil
    end
    local result = fn(...)
    if result ~= false and (localSound or result ~= nil) then
      self.frameSoundCreateCount = self.frameSoundCreateCount + 1
    end
    if localSound then
      return result ~= false
    end
    return result
  end
end

local VIEW_DIST_SQ = LIMITS.VIEW_DISTANCE * LIMITS.VIEW_DISTANCE
local NEARBY_DIST = LIMITS.NEARBY_THREAT_DISTANCE or 18.0
local NEARBY_DIST_SQ = NEARBY_DIST * NEARBY_DIST

local CLASH_EFFECT_COOLDOWN = LIMITS.CLASH_EFFECT_COOLDOWN
local CLASH_EFFECT_MAX_PER_FRAME = LIMITS.CLASH_EFFECT_MAX_PER_FRAME
local CLASH_EFFECT_POOL_MAX = LIMITS.CLASH_EFFECT_POOL_MAX
local CLASH_SOUND_MIN_INTERVAL = LIMITS.CLASH_SOUND_MIN_INTERVAL
local CLASH_SOUND_POOL_MAX = LIMITS.CLASH_SOUND_POOL_MAX
local GENERAL_EFFECT_POOL_MAX = LIMITS.GENERAL_EFFECT_POOL_MAX
local GENERAL_SOUND_POOL_MAX = LIMITS.GENERAL_SOUND_POOL_MAX

local LOCAL_EFFECT_POOL_MAX = LIMITS.LOCAL_EFFECT_POOL_MAX or 8
local LOCAL_SOUND_POOL_MAX = LIMITS.LOCAL_SOUND_POOL_MAX or 4
local LOCAL_EFFECT_MAX_PER_FRAME = LIMITS.LOCAL_EFFECT_MAX_PER_FRAME or 6
local PLAYER_HIT_EFFECT_COOLDOWN = LIMITS.PLAYER_HIT_EFFECT_COOLDOWN or 0.04
local ICE_HIT_EFFECT_COOLDOWN = LIMITS.ICE_HIT_EFFECT_COOLDOWN or 0.06
local ICE_HIT_SOUND_MIN_INTERVAL = LIMITS.ICE_HIT_SOUND_MIN_INTERVAL or 0.06
local AMBIENT_HIT_SOUND_MIN_INTERVAL = LIMITS.AMBIENT_HIT_SOUND_MIN_INTERVAL or 0.10

local HEAVY_HIT_DAMAGE_THRESHOLD = JUICE.HEAVY_HIT_DAMAGE_THRESHOLD or 60
local HEAVY_HIT_HP_RATIO = JUICE.HEAVY_HIT_HP_RATIO or 0.25
local TRAUMA_DECAY_PER_SEC = JUICE.TRAUMA_DECAY_PER_SEC or 1.6
local TRAUMA_MIN_SHAKE = JUICE.TRAUMA_MIN_SHAKE or 0.04
local TRAUMA_RETRIGGER_INTERVAL = JUICE.TRAUMA_RETRIGGER_INTERVAL or 0.06
local TRAUMA_MAX_AMPLITUDE = JUICE.TRAUMA_MAX_AMPLITUDE or 1.2
local TRAUMA_SHAKE_DURATION = JUICE.TRAUMA_SHAKE_DURATION or 0.14
local TRAUMA_GAIN = JUICE.TRAUMA_GAIN or {}

local SPAWN_DEFAULT_Y = Config.SPAWN_DEFAULT_Y
local ATTR_STATE = Config.ATTRS.STATE
local ATTR_LIFE_ID = Config.ATTRS.LIFE_ID
local STATE_ALIVE = Config.PLAYER_STATE.ALIVE
local STATE_DEAD = Config.PLAYER_STATE.DEAD
local STATE_RESPAWNING = Config.PLAYER_STATE.RESPAWNING
local TELEPORT_ITEM_ID = Config.HELD_ITEM.TELEPORT
local SNOWBALL_ITEM_ID = Config.HELD_ITEM.SNOWBALL
local FLASHBANG_ITEM_ID = Config.HELD_ITEM.FLASHBANG
local INVULNERABLE_SHIELD_ITEM_ID = Config.HELD_ITEM.INVULNERABLE_SHIELD
local VICTIM_HIT_OFFSET = 0.45
local is_followed_fx_purged = PresentationRules.is_followed_fx_purged
local is_followed_fx_suppressed = PresentationRules.is_followed_fx_suppressed
local resolve_followed_fx_tag = PresentationRules.resolve_followed_fx_tag
local cue_target = PresentationRules.cue_target
local cue_source = PresentationRules.cue_source
local ids_match = EuiPrimitives.ids_match

local new_event_gate = PresentationRules.new_event_gate
local function to_positive_life(v)
  if type(v) == "number" and v > 0 and v == v and v < math.huge then
    return v
  end
  return nil
end
local function to_authoritative_time(v)
  if type(v) == "number" and v >= 0 and v == v and v < math.huge then
    return v
  end
  return nil
end
local function new_local_life_state()
  return {
    lifeId = nil,
    epoch = 0,
    respawnServerTime = nil,
    awaitingLifeId = false,
    staleLifeCeiling = nil,
    staleDeadLifeId = nil,
    postRespawnDead = false,
    lastHudServerTime = nil,
  }
end
local DEAD_PURGE_FLAGS = { known = true, alive = false, dead = true }
local INVULNERABLE_PURGE_FLAGS = { known = true, alive = true, dead = false, invulnerable = true }
local EXPAND_END_PURGE_FLAGS = {
  known = true, alive = true, dead = false,
  speed_boost = true, blade_expand = false, blade_defense = true,
}
local DEFENSE_END_PURGE_FLAGS = {
  known = true, alive = true, dead = false,
  speed_boost = true, blade_expand = true, blade_defense = false,
}
local EXPAND_TRAIL_TAG = "blade_expand_trail"
local DEFENSE_CRYSTAL_TAG = "blade_defense_crystal"

local SHAKE_TYPE_BY_KIND = {
  player_kill = "ROTATE",
  blade_break = "ROTATE",
  player_hit_victim = "ROTATE",
  player_hit_attacker = "UP_AND_DOWN",
  ice_break = "UP_AND_DOWN",
  ice_hit = "UP_AND_DOWN",
  blade_clash = "UP_AND_DOWN",
}

local function map_shake_type(shakeKind)
  if shakeKind == nil then
    return "UP_AND_DOWN"
  end
  local mapped = SHAKE_TYPE_BY_KIND[shakeKind]
  if mapped ~= nil then
    return mapped
  end
  return shakeKind
end

local function make_pair_key(ev, x, z)
  local a = ev.playerA
  local b = ev.playerB
  if a ~= nil and b ~= nil then
    local ta, tb = type(a), type(b)
    if ta == tb and (ta == "string" or ta == "number") then
      if a <= b then
        return a .. "|" .. b
      end
      return b .. "|" .. a
    end
    local sa, sb = tostring(a), tostring(b)
    if sa <= sb then
      return sa .. "|" .. sb
    end
    return sb .. "|" .. sa
  end
  local gx = floor((x or 0.0) * 0.5)
  local gz = floor((z or 0.0) * 0.5)
  return "cell|" .. gx .. "," .. gz
end

function FxPlayer.new(worldFx, eventGate, readLocalUserId)
  assert(
    type(worldFx) == "table" and type(worldFx.world) == "table" and type(worldFx.fx) == "table",
    "FxPlayer.new 需要注入包含 world 与 fx 的 WorldFx 端口"
  )
  local self = setmetatable({}, FxPlayer)
  self.worldFx = worldFx
  self._world = worldFx.world
  self._fx = worldFx.fx
  self._readLocalUserId = readLocalUserId

  self.localEffectPool = {}
  self.localSoundPool = {}
  local announcerFx = setmetatable({}, { __index = self._fx })
  announcerFx.spawn_sound_2d = budget_sound_port(self, self._fx.spawn_sound_2d, FEEDBACK_ANNOUNCER)
  announcerFx.play_sound_3d = budget_sound_port(self, self._fx.play_sound_3d, FEEDBACK_ANNOUNCER)
  announcerFx.play_local_sound = budget_sound_port(self, self._fx.play_local_sound, FEEDBACK_ANNOUNCER, true)
  self._announcer = AnnouncerQueue.new(self._world, announcerFx, function()
    return self:_get_now()
  end, function()
    return self:_get_local_id()
  end)
  self.generalEffectPool = {}
  self.generalSoundPool = {}
  self.clashEffectPool = {}
  self.clashSoundPool = {}
  self._slotSeq = 0

  self.clashPairLastTime = {}
  self._clashPairCount = 0
  self._clashPairPruneAt = -1e9
  self.clashFrameTime = nil
  self.clashFrameCount = 0
  self.frameEffectCreateCount = 0
  self.frameSoundCreateCount = 0
  self.feedbackPriority = FEEDBACK_SECONDARY
  self.lastClashSoundTime = -1e9

  self.localFrameTime = nil
  self.localEffectFrameCount = 0
  self.lastLocalClashSoundTime = -1e9
  self.lastLocalAtkHitEffectAt = -1e9
  self.lastLocalVicHitEffectAt = -1e9
  self.lastAmbientHitEffectAt = -1e9
  self.lastAmbientHitSoundAt = -1e9
  self.lastLocalIceHitEffectAt = -1e9
  self.lastLocalIceHitSoundAt = -1e9
  self.lastAmbientIceHitEffectAt = -1e9
  self.lastAmbientIceHitSoundAt = -1e9

  self.variantCursors = {}

  self.trauma = 0.0
  self.lastTraumaTime = nil
  self.lastShakeTriggerAt = -1e9
  self.lastShakeKind = nil
  self._localLife = new_local_life_state()
  self._fxBatch = { scanFrom = 1, promotionActive = false }
  self._flagScratch = {}
  self._playOptsScratch = {}
  self._read_attrs = function(uid)
    return self:_get_player_attrs(uid)
  end
  self._ownsEventGate = (eventGate == nil)
  self._eventGate = eventGate or new_event_gate()

  return self
end

function FxPlayer:_get_local_id()
  local readLocalUserId = self._readLocalUserId
  local userId = readLocalUserId and readLocalUserId()
  if userId ~= nil then
    return userId
  end
  local getUid = self._world.get_local_user_id
  if getUid then
    return getUid()
  end
  return nil
end

function FxPlayer:_get_player_attrs(userId)
  if userId == nil then
    return nil
  end
  local world = self._world
  local getPlayerAttrs = world.get_player_attrs
  if getPlayerAttrs then
    local attrs = getPlayerAttrs(userId)
    if attrs ~= nil then
      return attrs
    end
  end
  local localId = self:_get_local_id()
  if localId ~= nil and ids_match(userId, localId) and world.get_local_char_attrs then
    local localAttrs = world.get_local_char_attrs()
    if type(localAttrs) == "table" and next(localAttrs) ~= nil then
      return localAttrs
    end
  end
  return nil
end

local function match_batch_local_promotion(cand, localId, enterStreak)
  if type(cand) ~= "table" then
    return "skip"
  end
  local ctype = cand.type
  if (ctype == "player_respawn" and ids_match(cand.userId, localId))
    or (ctype == "red_name_enter" and ids_match(cand.userId, localId))
    or (ctype == "player_kill" and ids_match(cand.victimId, localId))
  then
    return "stop"
  end
  if ctype == "player_kill"
    and ids_match(cand.killerId, localId)
    and cand.becameRedName == true
    and cand.isMutualKill ~= true
  then
    local candStreak = type(cand.killStreak) == "number" and cand.killStreak or nil
    if enterStreak == nil or candStreak == enterStreak then
      return "match", to_positive_life(cand.killerLifeId), to_authoritative_time(cand.serverTime)
    end
  end
  return "skip"
end

function FxPlayer:_find_batch_local_promotion(ev, localId)
  local batch = self._fxBatch
  local events = batch.events
  if events == nil or localId == nil or not ids_match(ev.userId, localId) then
    return nil, nil
  end
  local startIdx = nil
  local count = #events
  for i = batch.scanFrom, count do
    if events[i] == ev then
      startIdx = i
      batch.scanFrom = i + 1
      break
    end
  end
  if startIdx == nil then
    return nil, nil
  end
  local enterStreak = type(ev.killStreak) == "number" and ev.killStreak or nil
  for j = startIdx + 1, count do
    local status, lifeId, serverTime = match_batch_local_promotion(events[j], localId, enterStreak)
    if status == "stop" then
      break
    elseif status == "match" then
      return lifeId, serverTime
    end
  end
  for j = startIdx - 1, 1, -1 do
    local status, lifeId, serverTime = match_batch_local_promotion(events[j], localId, enterStreak)
    if status == "stop" then
      break
    elseif status == "match" then
      return lifeId, serverTime
    end
  end
  return nil, nil
end

function FxPlayer:_is_stale_local_life(lifeId)
  if lifeId == nil then
    return false
  end
  local state = self._localLife
  local observed = state.lifeId
  if observed ~= nil then
    if state.awaitingLifeId then
      return lifeId <= observed
    end
    return lifeId < observed
  end
  return state.staleLifeCeiling ~= nil and lifeId <= state.staleLifeCeiling
end

function FxPlayer:_is_stale_local_dead_life(lifeId)
  local state = self._localLife
  return lifeId ~= nil
    and ((state.lifeId ~= nil and lifeId < state.lifeId)
      or (state.staleDeadLifeId ~= nil and lifeId <= state.staleDeadLifeId))
end

function FxPlayer:_is_stale_local_evidence(lifeId, serverTime)
  if lifeId ~= nil then
    if self:_is_stale_local_life(lifeId) then
      return true
    end
    -- 已有权威生命基线时，以编号单调性为权威，不再被旧时刻反向否决。
    if self._localLife.lifeId ~= nil then
      return false
    end
  end
  local t = to_authoritative_time(serverTime)
  -- 无编号或尚无生命基线时仅信正的服务端时刻，不从本地接收时刻推断。
  if t == nil or t <= 0 then
    return false
  end
  local respawnServerTime = self._localLife.respawnServerTime
  return respawnServerTime ~= nil and t < respawnServerTime
end

function FxPlayer:_note_stale_local_life(lifeId)
  if lifeId == nil or self._localLife.lifeId ~= nil then
    return
  end
  local state = self._localLife
  if state.staleLifeCeiling == nil or lifeId > state.staleLifeCeiling then
    state.staleLifeCeiling = lifeId
  end
  if not state.postRespawnDead
    and (state.staleDeadLifeId == nil or lifeId > state.staleDeadLifeId)
  then
    state.staleDeadLifeId = lifeId
  end
end

function FxPlayer:_record_local_hud_sample(serverTime)
  local t = to_authoritative_time(serverTime)
  if t == nil or t <= 0 then
    return
  end
  local state = self._localLife
  if state.lastHudServerTime == nil or t > state.lastHudServerTime then
    state.lastHudServerTime = t
  end
end

function FxPlayer:_is_stale_local_hud_sample(serverTime, allowEqual)
  local t = to_authoritative_time(serverTime)
  if t == nil or t <= 0 then
    return false
  end
  local last = self._localLife.lastHudServerTime
  if last == nil then
    return false
  end
  if allowEqual then
    return t < last
  end
  return t <= last
end

function FxPlayer:_sync_local_life(lifeId, now, syncMode, respawnServerTime)
  local state = self._localLife
  local isNumberedRespawn = (syncMode == "respawn_numbered")
  local isUnnumberedRespawn = (syncMode == "respawn_without_life_id")
  local respawnTime = (isNumberedRespawn or isUnnumberedRespawn) and to_authoritative_time(respawnServerTime) or nil
  if respawnTime ~= nil
    and respawnTime > 0
    and not (isNumberedRespawn and self:_is_stale_local_life(lifeId))
    and (state.respawnServerTime == nil or respawnTime > state.respawnServerTime)
  then
    state.respawnServerTime = respawnTime
  end
  if lifeId ~= nil then
    local previousLifeId = state.lifeId
    local floorLife = previousLifeId
    if state.staleLifeCeiling ~= nil and (floorLife == nil or state.staleLifeCeiling > floorLife) then
      floorLife = state.staleLifeCeiling
    end
    if floorLife ~= nil and lifeId <= floorLife then
      if not isUnnumberedRespawn then
        return false
      end
      state.awaitingLifeId = true
      state.postRespawnDead = false
      state.staleDeadLifeId = floorLife
    else
      state.lifeId = lifeId
      state.staleLifeCeiling = nil
      if isUnnumberedRespawn then
        state.awaitingLifeId = (previousLifeId == nil)
        state.postRespawnDead = false
        state.staleDeadLifeId = state.awaitingLifeId and state.lifeId or nil
      else
        local awaiting = state.awaitingLifeId
        state.awaitingLifeId = false
        state.postRespawnDead = false
        state.staleDeadLifeId = nil
        -- 首次获知生命编号或无编号复活后首次观测新编号不重复重置，带编号复活除外。
        if not isNumberedRespawn and (previousLifeId == nil or awaiting) then
          return false
        end
      end
    end
  elseif isUnnumberedRespawn then
    state.awaitingLifeId = true
    state.postRespawnDead = false
    local floorLife = state.lifeId
    if state.staleLifeCeiling ~= nil and (floorLife == nil or state.staleLifeCeiling > floorLife) then
      floorLife = state.staleLifeCeiling
    end
    state.staleDeadLifeId = floorLife
  else
    return false
  end
  state.epoch = state.epoch + 1
  self._announcer:advance_local_life(now, state.epoch)
  return true
end

function FxPlayer:_sync_local_life_state(now, syncMode, batchEvent, respawnServerTime)
  local state = self._localLife
  local uid = self:_get_local_id()
  local readAttrs = self._world.get_local_char_attrs
  local attrs = readAttrs and readAttrs() or self:_get_player_attrs(uid)
  local flags = self._eventGate.resolve_state_flags(uid, attrs, now, self._flagScratch)
  local gateLife = self._eventGate.get_life(uid)
  local lifeId = gateLife
  local staleLocalOrigin = false
  if syncMode == nil and batchEvent ~= nil then
    local knownLife = (gateLife ~= nil and not self:_is_stale_local_life(gateLife)) and gateLife or nil
    local obsLife = state.lifeId
    if obsLife ~= nil and (knownLife == nil or obsLife > knownLife) then
      knownLife = obsLife
    end
    if knownLife ~= nil or state.respawnServerTime ~= nil or state.staleLifeCeiling ~= nil then
      local promoLife, promoServerTime = self:_find_batch_local_promotion(batchEvent, uid)
      if promoLife ~= nil then
        if knownLife ~= nil then
          if promoLife > knownLife then
            lifeId = promoLife
          elseif promoLife < knownLife or self:_is_stale_local_life(promoLife) then
            staleLocalOrigin = true
          end
        elseif self:_is_stale_local_evidence(promoLife, promoServerTime) then
          staleLocalOrigin = true
          self:_note_stale_local_life(promoLife)
        end
      elseif promoServerTime ~= nil and self:_is_stale_local_evidence(nil, promoServerTime) then
        staleLocalOrigin = true
      end
    end
  end
  if self:_sync_local_life(lifeId, now, syncMode, respawnServerTime) then
    local batch = self._fxBatch
    batch.promotionActive = false
    batch.promotionStreak = nil
  end
  local localDead = flags.dead
  local localDeadLifeId = flags.lifeId
  if localDead then
    if flags.hudDeadSampledAt ~= nil
      and (self:_is_stale_local_evidence(localDeadLifeId, flags.hudDeadSampledAt)
        or (localDeadLifeId == nil and self:_is_stale_local_hud_sample(flags.hudDeadSampledAt, true)))
    then
      localDead = false
    elseif self:_is_stale_local_dead_life(localDeadLifeId)
      and type(attrs) == "table" and attrs[ATTR_STATE] == STATE_DEAD
    then
      localDeadLifeId = to_positive_life(attrs[ATTR_LIFE_ID])
    end
  end
  return localDead, localDeadLifeId, staleLocalOrigin
end

function FxPlayer:_has_authoritative_raw_non_dead(attrs)
  if type(attrs) ~= "table" then
    return false
  end
  local rawState = attrs[ATTR_STATE]
  if rawState ~= STATE_ALIVE and rawState ~= STATE_RESPAWNING then
    return false
  end
  local attrLife = to_positive_life(attrs[ATTR_LIFE_ID])
  return attrLife == nil or not self:_is_stale_local_life(attrLife)
end

function FxPlayer:ingest_hud_state(payload, now, hudAccepted)
  if type(payload) ~= "table" then
    return
  end
  local state = self._localLife
  local sampledAt = to_authoritative_time(payload.serverTime)
  local hudLifeId = to_positive_life(payload.lifeId)
  local accepted = (hudAccepted ~= false)
  if hudLifeId ~= nil then
    if accepted then
      if sampledAt ~= nil and sampledAt > 0 then
        self:_record_local_hud_sample(sampledAt)
      end
      if self:_is_stale_local_evidence(hudLifeId, sampledAt) then
        self:_note_stale_local_life(hudLifeId)
      end
    end
    return
  end

  if sampledAt == nil or sampledAt <= 0 then
    return
  end
  if self:_is_stale_local_evidence(nil, sampledAt) then
    return
  end
  if self:_is_stale_local_hud_sample(sampledAt, accepted) then
    return
  end

  if accepted then
    self:_record_local_hud_sample(sampledAt)
  end

  local localId = self:_get_local_id()
  if localId == nil then
    return
  end
  local gateLife = self._eventGate.get_life(localId)
  local readAttrs = self._world.get_local_char_attrs
  local attrs = readAttrs and readAttrs() or self:_get_player_attrs(localId)
  local attrLife = type(attrs) == "table" and to_positive_life(attrs[ATTR_LIFE_ID]) or nil
  -- 已接受的无编号 HUD DEAD 在当前无门控/原始生命且原始状态非 ALIVE/RESPAWNING 时即构成权威投影，须在证据边界立即结算，避免帧前旧事件清掉 HUD 缓存。
  if accepted and payload.state == STATE_DEAD and gateLife == nil and attrLife == nil
    and not self:_has_authoritative_raw_non_dead(attrs)
  then
    self:_on_local_death(now or self:_get_now(), nil, sampledAt)
    return
  end

  if state.lifeId ~= nil or state.respawnServerTime == nil then
    return
  end
  if gateLife == nil or not self:_is_stale_local_life(gateLife) then
    return
  end
  if not accepted then
    self:_record_local_hud_sample(sampledAt)
  end
  if payload.state == STATE_DEAD and not self:_has_authoritative_raw_non_dead(attrs) then
    self:_on_local_death(now or self:_get_now(), nil, sampledAt)
  end
end

function FxPlayer:_observe_local_event_staleness(ev)
  if type(ev) ~= "table" then
    return
  end
  local localId = self:_get_local_id()
  if localId == nil then
    return
  end
  local serverTime = to_authoritative_time(ev.serverTime)
  if ids_match(cue_target(ev), localId) then
    local targetLifeId = to_positive_life(ev.lifeId)
    if targetLifeId ~= nil and self:_is_stale_local_evidence(targetLifeId, serverTime) then
      self:_note_stale_local_life(targetLifeId)
    end
  end
  local srcId, rawSrcLife = cue_source(ev)
  if ids_match(srcId, localId) then
    local srcLifeId = to_positive_life(rawSrcLife)
    if srcLifeId ~= nil and self:_is_stale_local_evidence(srcLifeId, serverTime) then
      self:_note_stale_local_life(srcLifeId)
    end
  end
end

function FxPlayer:_on_local_death(now, lifeId, serverTime)
  if self:_is_stale_local_evidence(lifeId, serverTime) then
    if lifeId ~= nil then
      self:_note_stale_local_life(lifeId)
    end
    return false
  end
  if lifeId ~= nil then
    self:_sync_local_life(lifeId, now, nil)
  end
  local state = self._localLife
  state.postRespawnDead = true
  state.staleDeadLifeId = nil
  return self._announcer:cancel_local_pending(now)
end

function FxPlayer:_purge_followed_fx_in_pool(pool, targetUserId, triggerFlags)
  if not pool or #pool == 0 then
    return
  end
  local i = 1
  while i <= #pool do
    local slot = pool[i]
    if slot ~= nil and ids_match(slot.targetUserId, targetUserId) and is_followed_fx_purged(slot.fxTag, triggerFlags) then
      self:_drop_effect_slot(pool, i)
    else
      i = i + 1
    end
  end
end

function FxPlayer:_purge_followed_fx_for_trigger(targetUserId, triggerFlags)
  if targetUserId == nil then
    return
  end
  self:_purge_followed_fx_in_pool(self.localEffectPool, targetUserId, triggerFlags)
  self:_purge_followed_fx_in_pool(self.generalEffectPool, targetUserId, triggerFlags)
end

function FxPlayer:_set_effect_slot_suppressed(slot, suppressed)
  local want = suppressed == true
  if slot == nil or (slot.suppressed == true) == want then
    return
  end
  local setVisible = self._fx.set_effect_visible
  if setVisible and setVisible(slot.unit, not want) then
    slot.suppressed = want or nil
  end
end

function FxPlayer:_get_now()
  local getTime = self._world.get_server_time
  if getTime then
    return getTime() or 0.0
  end
  return self.lastTraumaTime or self.clashFrameTime or 0.0
end

function FxPlayer:_is_self_event(ev, sourceSuppressed)
  local localId = self:_get_local_id()
  if localId == nil or type(ev) ~= "table" then
    return false
  end
  return (not sourceSuppressed and ids_match(ev.attackerId, localId))
    or ids_match(ev.victimId, localId)
    or (not sourceSuppressed and ids_match(ev.killerId, localId))
    or ids_match(ev.ownerId, localId)
    or ids_match(ev.casterId, localId)
    or ids_match(ev.targetId, localId)
    or ids_match(ev.userId, localId)
    or ids_match(ev.playerA, localId)
    or ids_match(ev.playerB, localId)
end

function FxPlayer:classify_importance(ev, x, z, sourceSuppressed)
  if self:_is_self_event(ev, sourceSuppressed) then
    return IMP_SELF
  end
  local px = x ~= nil and x or (type(ev) == "table" and ev.x or nil)
  local pz = z ~= nil and z or (type(ev) == "table" and ev.z or nil)
  if px ~= nil and pz ~= nil and self._world.get_local_position then
    local lx, _, lz = self._world.get_local_position()
    if lx ~= nil and lz ~= nil then
      local dx = px - lx
      local dz = pz - lz
      if (dx * dx + dz * dz) <= NEARBY_DIST_SQ then
        return IMP_NEARBY
      end
    end
  end
  return IMP_AMBIENT
end

function FxPlayer:next_audio_variant(channelKey, defaultAudioId, variants, pitchSteps)
  local cursors = self.variantCursors
  local key = channelKey or "default"
  local cursor = (cursors[key] or 0) + 1
  cursors[key] = cursor

  local audioId = defaultAudioId
  local n = variants and #variants or 0
  if n == 1 then
    audioId = variants[1]
  elseif n >= 2 then
    audioId = variants[((cursor - 1) % n) + 1]
  end

  local speed = nil
  local m = pitchSteps and #pitchSteps or 0
  if m == 1 then
    speed = pitchSteps[1]
  elseif m == 2 then
    speed = pitchSteps[((cursor - 1) % 2) + 1]
  elseif m >= 3 then
    local rawIdx
    if n >= 2 then
      local strideOffset = floor((cursor - 1) / n)
      rawIdx = ((cursor - 1) + strideOffset) % m + 1
    else
      local step = (m % 2 ~= 0) and 2 or 1
      rawIdx = ((cursor - 1) * step) % m + 1
    end
    speed = pitchSteps[rawIdx]
  end

  if type(speed) == "number" then
    if speed <= 0.0 then
      speed = 0.05
    elseif speed > 1.0 then
      speed = 1.0
    end
  end

  return audioId, speed
end

function FxPlayer:_trigger_camera_shake(now, shakeKind)
  local shake = self.trauma * self.trauma
  if shake < TRAUMA_MIN_SHAKE then
    return false
  end
  if (now - self.lastShakeTriggerAt) < TRAUMA_RETRIGGER_INTERVAL then
    return false
  end
  self.lastShakeTriggerAt = now
  local shakeFn = self._fx.shake_camera
  if shakeFn then
    local resolvedType = map_shake_type(shakeKind or self.lastShakeKind)
    local amplitude = TRAUMA_MAX_AMPLITUDE * shake
    shakeFn(resolvedType, amplitude, TRAUMA_SHAKE_DURATION, "NOISE")
  end
  return true
end

function FxPlayer:add_trauma(amount, shakeKind, now)
  if type(amount) ~= "number" or amount <= 0.0 then
    return self.trauma
  end
  local t = now ~= nil and now or self:_get_now()
  local prevTrauma = self.trauma
  self.trauma = min(1.0, max(0.0, prevTrauma + amount))
  if shakeKind ~= nil then
    self.lastShakeKind = shakeKind
  end
  if prevTrauma <= 0.0 or self.lastTraumaTime == nil then
    self.lastTraumaTime = t
  end
  self:_trigger_camera_shake(t, shakeKind)
  return self.trauma
end

function FxPlayer:step(now, dt)
  local getTime = self._world.get_server_time
  local t = now ~= nil and now or (getTime and getTime() or nil)
  if t ~= nil then
    local localDead, localDeadLifeId = self:_sync_local_life_state(t)
    if localDead and not self:_is_stale_local_dead_life(localDeadLifeId) then
      self._announcer:cancel_local_pending(t)
    end
    self._announcer:step(t)
  end
  self:_sweep_all_effect_pools(t)
  if dt == nil then
    if t ~= nil and self.lastTraumaTime ~= nil then
      dt = t - self.lastTraumaTime
    else
      dt = 0.0
    end
  end
  if dt < 0.0 then
    dt = 0.0
  end
  if t ~= nil then
    self.lastTraumaTime = t
  end

  if self.trauma > 0.0 then
    if dt > 0.0 then
      self.trauma = max(0.0, self.trauma - TRAUMA_DECAY_PER_SEC * dt)
    end
    if t ~= nil and self.trauma > 0.0 then
      self:_trigger_camera_shake(t, self.lastShakeKind)
    end
  end
end

function FxPlayer:begin_frame(now)
  self.clashFrameTime = now
  self.clashFrameCount = 0
  self.localFrameTime = now
  self.localEffectFrameCount = 0
  self.frameEffectCreateCount = 0
  self.frameSoundCreateCount = 0
  self.frameBudgetActive = true
  self:step(now)
end

function FxPlayer:_in_view(x, z, lx, lz)
  if x == nil or z == nil then
    return false
  end
  if lx == nil or lz == nil then
    local getLocalPos = self._world.get_local_position
    if not getLocalPos then
      return true
    end
    local _
    lx, _, lz = getLocalPos()
    if lx == nil or lz == nil then
      return true
    end
  end
  local dx = x - lx
  local dz = z - lz
  return dx * dx + dz * dz <= VIEW_DIST_SQ
end

function FxPlayer:_resolve_pos(ev, fallbackUserId, fallbackY)
  local x = ev.x
  local y = ev.y
  local z = ev.z
  local world = self._world
  if (x == nil or y == nil or z == nil) and fallbackUserId and world.get_player_position then
    local px, py, pz = world.get_player_position(fallbackUserId)
    x = x ~= nil and x or px
    y = y ~= nil and y or py
    z = z ~= nil and z or pz
  end
  if x == nil or z == nil then
    return nil, nil, nil
  end
  if y == nil then
    if fallbackY ~= nil then
      y = fallbackY
    elseif world.get_local_position then
      local _, ly = world.get_local_position()
      y = ly or SPAWN_DEFAULT_Y
    else
      y = SPAWN_DEFAULT_Y
    end
  end
  return x, y, z
end

function FxPlayer:_resolve_self_pos(ev, fallbackUserId, fallbackY)
  local x, y, z = self:_resolve_pos(ev, fallbackUserId, fallbackY)
  if x == nil and self._world.get_local_position then
    local lx, ly, lz = self._world.get_local_position()
    if lx ~= nil and lz ~= nil then
      x = lx
      y = ev.y ~= nil and ev.y or (fallbackY ~= nil and fallbackY or (ly or SPAWN_DEFAULT_Y))
      z = lz
    end
  end
  return x, y, z
end

function FxPlayer:_resolve_pos_in_view(ev, fallbackUserId, fallbackY)
  local x, y, z = self:_resolve_pos(ev, fallbackUserId, fallbackY)
  if x == nil then
    return nil, nil, nil
  end
  local getLocalPos = self._world.get_local_position
  if getLocalPos then
    local lx, _, lz = getLocalPos()
    if lx ~= nil and lz ~= nil then
      local dx = x - lx
      local dz = z - lz
      if dx * dx + dz * dz > VIEW_DIST_SQ then
        return nil, nil, nil
      end
    end
  end
  return x, y, z
end

local function select_pool_slot(pool, maxCap, assetId, now, imp, isAliveFn)
  local count = #pool
  local deadMatch = nil
  local deadAny = nil
  local expSame = nil
  local expAny = nil
  local stealSlot = nil
  local isFull = count >= maxCap

  for i = 1, count do
    local slot = pool[i]
    if isAliveFn and not isAliveFn(slot.unit) then
      if slot.assetId == assetId and deadMatch == nil then
        deadMatch = slot
      elseif deadAny == nil then
        deadAny = slot
      end
    elseif isFull then
      if slot.expireAt <= now then
        if slot.assetId == assetId then
          if expSame == nil or slot.seq < expSame.seq then
            expSame = slot
          end
        else
          if expAny == nil
            or slot.importance < expAny.importance
            or (slot.importance == expAny.importance and slot.seq < expAny.seq)
          then
            expAny = slot
          end
        end
      elseif slot.importance <= imp then
        if stealSlot == nil
          or slot.importance < stealSlot.importance
          or (slot.importance == stealSlot.importance and slot.seq < stealSlot.seq)
        then
          stealSlot = slot
        end
      end
    end
  end

  local dead = deadMatch or deadAny
  if dead ~= nil then
    return dead, "dead"
  end
  if not isFull then
    return nil, "new"
  end
  local victim = expSame or expAny or stealSlot
  if victim ~= nil then
    return victim, "reuse"
  end
  return nil, "reject"
end

function FxPlayer:_drop_effect_slot(pool, idx)
  local slot = pool[idx]
  local last = #pool
  pool[idx] = pool[last]
  pool[last] = nil
  local fx = self._fx
  if slot ~= nil and slot.unit ~= nil and fx.destroy_unit then
    fx.destroy_unit(slot.unit)
  end
end

function FxPlayer:_sweep_effect_pool(pool, now, localId, lx, lz)
  if not pool or #pool == 0 then
    return
  end
  local fx = self._fx
  local world = self._world
  local aliveFn = fx.is_unit_alive
  local getPlayerPos = world.get_player_position
  local i = 1
  while i <= #pool do
    local slot = pool[i]
    local drop = false
    if slot == nil or slot.unit == nil then
      drop = true
    elseif now ~= nil and slot.expireAt <= now then
      drop = true
    elseif aliveFn and not aliveFn(slot.unit) then
      drop = true
    elseif slot.targetUserId ~= nil then
      local targetAttrs = self:_get_player_attrs(slot.targetUserId)
      local flags = self._eventGate.resolve_state_flags(slot.targetUserId, targetAttrs, now, self._flagScratch)
      if flags.known then
        if is_followed_fx_purged(slot.fxTag, flags) then
          drop = true
        else
          self:_set_effect_slot_suppressed(slot, is_followed_fx_suppressed(slot.fxTag, flags))
        end
      end
      if not drop and getPlayerPos ~= nil then
        local px, _, pz = getPlayerPos(slot.targetUserId)
        if px ~= nil and pz ~= nil then
          slot.hadTargetPosition = true
          if not ids_match(slot.targetUserId, localId) and not self:_in_view(px, pz, lx, lz) then
            drop = true
          end
        elseif slot.hadTargetPosition then
          drop = true
        end
      end
    end
    if drop then
      self:_drop_effect_slot(pool, i)
    else
      i = i + 1
    end
  end
end

function FxPlayer:sweep_active_effects(now)
  local getTime = self._world.get_server_time
  local t = now ~= nil and now or (getTime and getTime() or nil)
  self:_sweep_all_effect_pools(t)
end

function FxPlayer:_sweep_all_effect_pools(now)
  if #self.localEffectPool == 0 and #self.generalEffectPool == 0 and #self.clashEffectPool == 0 then
    return
  end
  local localId = self:_get_local_id()
  local lx, _, lz = nil, nil, nil
  local getLocalPos = self._world.get_local_position
  if getLocalPos then
    lx, _, lz = getLocalPos()
  end
  self:_sweep_effect_pool(self.localEffectPool, now, localId, lx, lz)
  self:_sweep_effect_pool(self.generalEffectPool, now, localId, lx, lz)
  self:_sweep_effect_pool(self.clashEffectPool, now, localId, lx, lz)
end

function FxPlayer:_drop_followed_duplicate(pool, targetUserId, effectId)
  if not pool then
    return
  end
  if targetUserId == nil then
    return
  end
  local i = 1
  while i <= #pool do
    local slot = pool[i]
    if slot ~= nil and ids_match(slot.targetUserId, targetUserId) and slot.assetId == effectId then
      self:_drop_effect_slot(pool, i)
    else
      i = i + 1
    end
  end
end

function FxPlayer:acquire_effect_slot(pool, maxCap, effectId, duration, now, importance, x, y, z, opts)
  local fx = self._fx
  local playEffectFn = fx.play_effect
  if not pool or not effectId or effectId == "" or not playEffectFn then
    return nil
  end
  local cap = maxCap or GENERAL_EFFECT_POOL_MAX
  if cap <= 0 then
    return nil
  end
  local t = now ~= nil and now or 0.0
  local dur = duration or 1.0
  local imp = importance or IMP_AMBIENT
  if not allow_creation(self, "frameEffectCreateCount", Config.MAX_NEW_EFFECTS_PER_FRAME, self.feedbackPriority) then
    return nil
  end
  local px = x ~= nil and x or 0.0
  local py = y ~= nil and y or SPAWN_DEFAULT_Y
  local pz = z ~= nil and z or 0.0
  local targetUserId = opts and opts.targetUserId or nil
  local fxTag = opts and opts.fxTag or nil
  local targetSuppressed = false
  if targetUserId ~= nil then
    local targetAttrs = self:_get_player_attrs(targetUserId)
    local targetFlags = self._eventGate.resolve_state_flags(targetUserId, targetAttrs, t, self._flagScratch)
    if targetFlags.known then
      if is_followed_fx_purged(fxTag, targetFlags) then
        return nil
      end
      targetSuppressed = is_followed_fx_suppressed(fxTag, targetFlags) == true
    end
  end

  local localId = self:_get_local_id()
  local lx, _, lz = nil, nil, nil
  local getLocalPos = self._world.get_local_position
  if getLocalPos then
    lx, _, lz = getLocalPos()
  end
  self:_sweep_effect_pool(pool, t, localId, lx, lz)

  if targetUserId ~= nil then
    self:_drop_followed_duplicate(self.localEffectPool, targetUserId, effectId)
    self:_drop_followed_duplicate(self.generalEffectPool, targetUserId, effectId)
  end

  local victimIdx = nil
  if #pool >= cap then
    local victim = nil
    for i = 1, #pool do
      local slot = pool[i]
      if slot.importance <= imp then
        if victim == nil
          or slot.importance < victim.importance
          or (slot.importance == victim.importance and slot.seq < victim.seq)
        then
          victim = slot
          victimIdx = i
        end
      end
    end
    if victimIdx == nil then
      return nil
    end
  end

  local playOpts = opts
  if targetUserId ~= nil and opts ~= nil and opts.eventGate == nil then
    local scratch = self._playOptsScratch
    scratch.targetUserId = opts.targetUserId
    scratch.follow = opts.follow
    scratch.fxTag = opts.fxTag
    scratch.scale = opts.scale
    scratch.eventGate = self._eventGate
    playOpts = scratch
  end
  local fresh = playEffectFn(effectId, px, py, pz, playOpts)
  if fresh == nil then
    return nil
  end
  self.frameEffectCreateCount = self.frameEffectCreateCount + 1

  local hadTargetPos = false
  if targetUserId ~= nil and self._world.get_player_position then
    local tx, _, tz = self._world.get_player_position(targetUserId)
    hadTargetPos = (tx ~= nil and tz ~= nil)
  end
  local seq = self._slotSeq + 1
  self._slotSeq = seq
  if victimIdx ~= nil then
    local victim = pool[victimIdx]
    if victim ~= nil and victim.unit ~= nil and fx.destroy_unit then
      fx.destroy_unit(victim.unit)
    end
    victim.unit = fresh
    victim.assetId = effectId
    victim.expireAt = t + dur
    victim.importance = imp
    victim.seq = seq
    victim.targetUserId = targetUserId
    victim.fxTag = fxTag
    victim.hadTargetPosition = hadTargetPos
    victim.suppressed = nil
    self:_set_effect_slot_suppressed(victim, targetSuppressed)
    return victim
  end
  local slot = {
    unit = fresh,
    assetId = effectId,
    expireAt = t + dur,
    importance = imp,
    seq = seq,
    targetUserId = targetUserId,
    fxTag = fxTag,
    hadTargetPosition = hadTargetPos,
  }
  pool[#pool + 1] = slot
  self:_set_effect_slot_suppressed(slot, targetSuppressed)
  return slot
end

function FxPlayer:acquire_sound_slot(pool, maxCap, audioId, duration, now, importance, x, y, z, volume, speed)
  local fx = self._fx
  local playSound3dFn = fx.play_sound_3d
  if not pool or not audioId or audioId == "" or not playSound3dFn then
    return nil
  end
  local cap = maxCap or GENERAL_SOUND_POOL_MAX
  if cap <= 0 then
    return nil
  end
  local t = now ~= nil and now or 0.0
  local dur = duration or 1.0
  local imp = importance or IMP_AMBIENT
  local px = x ~= nil and x or 0.0
  local py = y ~= nil and y or SPAWN_DEFAULT_Y
  local pz = z ~= nil and z or 0.0
  local vol = volume ~= nil and volume or 100

  local target, mode = select_pool_slot(pool, cap, audioId, t, imp, fx.is_unit_alive)
  if mode == "reject" then
    return nil
  end

  if mode == "new" then
    if not allow_creation(self, "frameSoundCreateCount", Config.MAX_NEW_SOUNDS_PER_FRAME, self.feedbackPriority) then
      return nil
    end
    local unit = playSound3dFn(nil, audioId, px, py, pz, vol, speed)
    if unit == nil then
      return nil
    end
    self.frameSoundCreateCount = self.frameSoundCreateCount + 1
    local seq = self._slotSeq + 1
    self._slotSeq = seq
    local slot = {
      unit = unit,
      assetId = audioId,
      expireAt = t + dur,
      importance = imp,
      seq = seq,
      lastSpeed = speed,
    }
    pool[#pool + 1] = slot
    return slot
  end

  if mode == "reuse" and target.assetId == audioId then
    local effectiveSpeed = speed
    if effectiveSpeed == nil and target.lastSpeed ~= nil and target.lastSpeed ~= 1.0 then
      effectiveSpeed = 1.0
    end
    playSound3dFn(target.unit, audioId, px, py, pz, vol, effectiveSpeed)
    local seq = self._slotSeq + 1
    self._slotSeq = seq
    target.expireAt = t + dur
    target.importance = imp
    target.seq = seq
    if effectiveSpeed ~= nil then
      target.lastSpeed = effectiveSpeed
    end
    return target
  end

  if not allow_creation(self, "frameSoundCreateCount", Config.MAX_NEW_SOUNDS_PER_FRAME, self.feedbackPriority) then
    return nil
  end
  local fresh = playSound3dFn(nil, audioId, px, py, pz, vol, speed)
  if fresh == nil then
    return nil
  end
  self.frameSoundCreateCount = self.frameSoundCreateCount + 1
  if mode == "reuse" and target.unit ~= nil and fx.destroy_unit then
    fx.destroy_unit(target.unit)
  end
  local seq = self._slotSeq + 1
  self._slotSeq = seq
  target.unit = fresh
  target.assetId = audioId
  target.expireAt = t + dur
  target.importance = imp
  target.seq = seq
  target.lastSpeed = speed
  return target
end

function FxPlayer:_play_local_effect(effectId, x, y, z, duration, now, opts)
  if x == nil or z == nil then
    return false
  end
  if self.localFrameTime ~= now then
    self.localFrameTime = now
    self.localEffectFrameCount = 0
  end
  if self.localEffectFrameCount >= LOCAL_EFFECT_MAX_PER_FRAME and self.feedbackPriority < FEEDBACK_KILL then
    return false
  end
  local slot = self:acquire_effect_slot(
    self.localEffectPool,
    LOCAL_EFFECT_POOL_MAX,
    effectId,
    duration,
    now,
    IMP_SELF,
    x, y, z,
    opts
  )
  if slot ~= nil then
    self.localEffectFrameCount = self.localEffectFrameCount + 1
    return true
  end
  return false
end

function FxPlayer:_play_2d_with_fallback(audioId, x, y, z, duration, volume, speed, now)
  local fx = self._fx
  if fx.play_local_sound and allow_creation(self, "frameSoundCreateCount", Config.MAX_NEW_SOUNDS_PER_FRAME, self.feedbackPriority) then
    local ok = fx.play_local_sound(audioId, volume, speed or 1.0)
    if ok ~= false then
      self.frameSoundCreateCount = self.frameSoundCreateCount + 1
      return true
    end
  end
  local sx, sy, sz = x, y, z
  if sx == nil or sz == nil then
    if self._world.get_local_position then
      local lx, ly, lz = self._world.get_local_position()
      sx = lx or 0.0
      sy = ly or SPAWN_DEFAULT_Y
      sz = lz or 0.0
    else
      sx, sy, sz = 0.0, SPAWN_DEFAULT_Y, 0.0
    end
  end
  return self:acquire_sound_slot(
    self.localSoundPool,
    LOCAL_SOUND_POOL_MAX,
    audioId,
    duration,
    now,
    IMP_SELF,
    sx, sy, sz,
    volume,
    speed
  ) ~= nil
end

function FxPlayer:_play_local_or_2d_sound(audioId, x, y, z, duration, volume, speed, now)
  local fx = self._fx
  if x ~= nil and z ~= nil and fx.play_sound_3d then
    return self:acquire_sound_slot(
      self.localSoundPool,
      LOCAL_SOUND_POOL_MAX,
      audioId,
      duration,
      now,
      IMP_SELF,
      x, y, z,
      volume,
      speed
    ) ~= nil
  end
  if fx.play_local_sound and allow_creation(self, "frameSoundCreateCount", Config.MAX_NEW_SOUNDS_PER_FRAME, self.feedbackPriority) then
    if fx.play_local_sound(audioId, volume, speed or 1.0) ~= false then
      self.frameSoundCreateCount = self.frameSoundCreateCount + 1
      return true
    end
  end
  return false
end

function FxPlayer:_play_ambient_hit(cfg, fxCooldown, fxTimeField, sfxTimeField, channelKey, variants, pitchSteps, x, y, z, importance, now)
  if (now - self[fxTimeField]) >= fxCooldown then
    if self:acquire_effect_slot(
      self.generalEffectPool,
      GENERAL_EFFECT_POOL_MAX,
      cfg.effectId,
      cfg.duration,
      now,
      importance,
      x, y, z
    ) then
      self[fxTimeField] = now
    end
  end
  if (now - self[sfxTimeField]) >= AMBIENT_HIT_SOUND_MIN_INTERVAL then
    local audioId, speed = self:next_audio_variant(channelKey, cfg.audioId, variants, pitchSteps)
    local vol = cfg.ambientVolume or cfg.volume
    if self:acquire_sound_slot(
      self.generalSoundPool,
      GENERAL_SOUND_POOL_MAX,
      audioId,
      cfg.duration,
      now,
      importance,
      x, y, z,
      vol,
      speed
    ) then
      self[sfxTimeField] = now
    end
  end
end

function FxPlayer:_handle_player_hit(ev, now, sourceSuppressed)
  local cfg = FX_ASSETS.player_hit
  if not cfg then
    return
  end
  self:_play_expand_hit_spark(ev.attackerId, ev, ev.victimId, now)
  local localId = self:_get_local_id()

  if localId ~= nil and ids_match(ev.attackerId, localId) and not sourceSuppressed then
    local audioId, speed = self:next_audio_variant(
      "player_hit_atk",
      cfg.audioId,
      cfg.attackAudioVariants,
      cfg.attackPitchSteps
    )
    local x, y, z = self:_resolve_pos(ev, ev.victimId, SPAWN_DEFAULT_Y)
    self:_play_2d_with_fallback(audioId, x, y, z, cfg.duration, cfg.volume, speed, now)

    if x ~= nil and (now - self.lastLocalAtkHitEffectAt) >= PLAYER_HIT_EFFECT_COOLDOWN then
      if self:_play_local_effect(cfg.effectId, x, y, z, cfg.duration, now) then
        self.lastLocalAtkHitEffectAt = now
      end
    end

    local isHeavy = CombatJuice2D.is_heavy_hit(ev)
    local gain = isHeavy
      and (TRAUMA_GAIN.player_hit_attacker_heavy or 0.24)
      or (TRAUMA_GAIN.player_hit_attacker or 0.14)
    self:add_trauma(gain, "player_hit_attacker", now)
    return
  end

  if localId ~= nil and ids_match(ev.victimId, localId) then
    local audioId, speed = self:next_audio_variant(
      "player_hit_vic",
      cfg.audioId,
      cfg.victimAudioVariants,
      cfg.victimPitchSteps
    )
    local vol = cfg.victimVolume or cfg.volume
    local x, y, z = self:_resolve_self_pos(ev, ev.victimId, SPAWN_DEFAULT_Y)
    self:_play_2d_with_fallback(audioId, x, y, z, cfg.duration, vol, speed, now)

    if x ~= nil and (now - self.lastLocalVicHitEffectAt) >= PLAYER_HIT_EFFECT_COOLDOWN then
      local fxX, fxZ = x, z
      local dirX, dirZ = ev.hitDirX, ev.hitDirZ
      if type(dirX) == "number" and type(dirZ) == "number" and (dirX * dirX + dirZ * dirZ) > 1e-8 then
        fxX = x - dirX * VICTIM_HIT_OFFSET
        fxZ = z - dirZ * VICTIM_HIT_OFFSET
      end
      if self:_play_local_effect(cfg.victimEffectId or cfg.effectId, fxX, y, fxZ, cfg.duration, now) then
        self.lastLocalVicHitEffectAt = now
      end
    end

    local dmg = ev.damage or 0
    local maxHp = ev.maxHealth or 0
    local baseGain = TRAUMA_GAIN.player_hit_victim_base or 0.30
    local heavyGain = TRAUMA_GAIN.player_hit_victim_heavy or 0.48
    local isHeavy = CombatJuice2D.is_heavy_hit(ev)
    local gain
    if isHeavy then
      gain = heavyGain
    elseif dmg <= 0 then
      gain = baseGain
    else
      local rDmg = dmg / HEAVY_HIT_DAMAGE_THRESHOLD
      local rHp = (maxHp > 0) and ((dmg / maxHp) / HEAVY_HIT_HP_RATIO) or 0.0
      local ratio = min(1.0, max(0.0, max(rDmg, rHp)))
      gain = baseGain + (heavyGain - baseGain) * ratio
    end
    self:add_trauma(gain, "player_hit_victim", now)
    return
  end

  local x, y, z = self:_resolve_pos_in_view(ev, ev.victimId, SPAWN_DEFAULT_Y)
  if x == nil then
    return
  end
  local importance = self:classify_importance(ev, x, z)
  self:_play_ambient_hit(
    cfg,
    PLAYER_HIT_EFFECT_COOLDOWN,
    "lastAmbientHitEffectAt",
    "lastAmbientHitSoundAt",
    "player_hit_amb",
    cfg.attackAudioVariants,
    cfg.attackPitchSteps,
    x, y, z,
    importance,
    now
  )
end

function FxPlayer:_handle_ice_hit(ev, now)
  local cfg = FX_ASSETS.ice_hit
  if not cfg then
    return
  end
  self:_play_expand_hit_spark(ev.attackerId, ev, nil, now)
  local localId = self:_get_local_id()

  if localId ~= nil and ids_match(ev.attackerId, localId) then
    local x, y, z = self:_resolve_self_pos(ev, ev.attackerId, SPAWN_DEFAULT_Y)
    if x ~= nil and (now - self.lastLocalIceHitEffectAt) >= ICE_HIT_EFFECT_COOLDOWN then
      if self:_play_local_effect(cfg.effectId, x, y, z, cfg.duration, now) then
        self.lastLocalIceHitEffectAt = now
      end
    end
    if (now - self.lastLocalIceHitSoundAt) >= ICE_HIT_SOUND_MIN_INTERVAL then
      local audioId, speed = self:next_audio_variant(
        "ice_hit_self",
        cfg.audioId,
        cfg.audioVariants,
        cfg.pitchSteps
      )
      if self:_play_local_or_2d_sound(audioId, x, y, z, cfg.duration, cfg.volume, speed, now) then
        self.lastLocalIceHitSoundAt = now
      end
    end
    self:add_trauma(TRAUMA_GAIN.ice_hit or 0.08, "ice_hit", now)
    return
  end

  local x, y, z = self:_resolve_pos_in_view(ev, nil, SPAWN_DEFAULT_Y)
  if x == nil then
    return
  end
  local importance = self:classify_importance(ev, x, z)
  self:_play_ambient_hit(
    cfg,
    ICE_HIT_EFFECT_COOLDOWN,
    "lastAmbientIceHitEffectAt",
    "lastAmbientIceHitSoundAt",
    "ice_hit_amb",
    cfg.audioVariants,
    cfg.pitchSteps,
    x, y, z,
    importance,
    now
  )
end

function FxPlayer:_handle_blade_clash(ev, now)
  local cfg = FX_ASSETS.blade_clash
  if not cfg then
    return
  end
  self:_play_expand_hit_spark(ev.playerA, ev, ev.playerA, now)
  self:_play_expand_hit_spark(ev.playerB, ev, ev.playerB, now)
  self:_play_defense_clash_feedback(ev, now)
  local localId = self:_get_local_id()
  local isSelf = localId ~= nil
    and (ids_match(ev.playerA, localId) or ids_match(ev.playerB, localId))

  if isSelf then
    local x, y, z = self:_resolve_self_pos(ev, ev.playerA or ev.playerB, nil)
    if x ~= nil then
      self:_play_local_effect(cfg.effectId, x, y, z, cfg.duration, now)
    end
    if (now - self.lastLocalClashSoundTime) >= CLASH_SOUND_MIN_INTERVAL then
      local audioId, speed = self:next_audio_variant("blade_clash_self", cfg.audioId, nil, cfg.pitchSteps)
      if self:_play_local_or_2d_sound(audioId, x, y, z, cfg.duration, cfg.volume, speed, now) then
        self.lastLocalClashSoundTime = now
      end
    end
    self:add_trauma(TRAUMA_GAIN.blade_clash or 0.10, "blade_clash", now)
    return
  end

  if self.clashFrameTime ~= now then
    self.clashFrameTime = now
    self.clashFrameCount = 0
  end
  local canEffect = self.clashFrameCount < CLASH_EFFECT_MAX_PER_FRAME
  local canSound = (now - self.lastClashSoundTime) >= CLASH_SOUND_MIN_INTERVAL
  if not canEffect and not canSound then
    return
  end
  local x, y, z = self:_resolve_pos_in_view(ev, ev.playerA or ev.playerB, nil)
  if x == nil then
    return
  end
  local importance = self:classify_importance(ev, x, z)
  if canEffect then
    local pairMap = self.clashPairLastTime
    if self._clashPairCount > 256 and (now - self._clashPairPruneAt) >= 2.0 then
      self._clashPairPruneAt = now
      local kept = 0
      for k, t in pairs(pairMap) do
        if (now - t) >= CLASH_EFFECT_COOLDOWN then
          pairMap[k] = nil
        else
          kept = kept + 1
        end
      end
      self._clashPairCount = kept
    end
    local pairKey = make_pair_key(ev, x, z)
    local lastPair = pairMap[pairKey]
    if not lastPair or (now - lastPair) >= CLASH_EFFECT_COOLDOWN then
      if self:acquire_effect_slot(
        self.clashEffectPool,
        CLASH_EFFECT_POOL_MAX,
        cfg.effectId,
        cfg.duration,
        now,
        importance,
        x, y, z
      ) then
        if lastPair == nil then
          self._clashPairCount = self._clashPairCount + 1
        end
        pairMap[pairKey] = now
        self.clashFrameCount = self.clashFrameCount + 1
      end
    end
  end
  if canSound then
    local audioId, speed = self:next_audio_variant("blade_clash_amb", cfg.audioId, nil, cfg.pitchSteps)
    if self:acquire_sound_slot(
      self.clashSoundPool,
      CLASH_SOUND_POOL_MAX,
      audioId,
      cfg.duration,
      now,
      importance,
      x, y, z,
      cfg.volume,
      speed
    ) then
      self.lastClashSoundTime = now
    end
  end
end

function FxPlayer:_play_expand_hit_spark(attackerId, ev, fallbackUserId, now)
  if attackerId == nil then
    return
  end
  local cfg = FX_ASSETS.blade_expand
  if not cfg or not cfg.sparkEffectId then
    return
  end
  local attrs = self:_get_player_attrs(attackerId)
  local expandEnd = attrs and attrs[Config.ATTRS.SKILL_EXPAND_END]
  if type(expandEnd) ~= "number" or expandEnd <= now then
    return
  end
  if attrs[ATTR_STATE] == STATE_DEAD then
    return
  end
  local x, y, z = self:_resolve_pos(ev, fallbackUserId, SPAWN_DEFAULT_Y)
  if x == nil then
    return
  end

  local localId = self:_get_local_id()
  local isSelf = localId ~= nil and ids_match(attackerId, localId)
  if not isSelf then
    local lx, _, lz = nil, nil, nil
    if self._world.get_local_position then
      lx, _, lz = self._world.get_local_position()
    end
    if lx == nil or lz == nil then
      return
    end
    local nearDist = cfg.nearDistance or 22.0
    local dx, dz = x - lx, z - lz
    if (dx * dx + dz * dz) > nearDist * nearDist then
      return
    end
  end

  local lastMap = self._expandSparkAt
  if not lastMap then
    lastMap = {}
    self._expandSparkAt = lastMap
  end
  local key = tostring(attackerId)
  if (now - (lastMap[key] or -1e9)) < (cfg.sparkCooldown or 0.06) then
    return
  end
  lastMap[key] = now
  self:acquire_effect_slot(
    self.generalEffectPool, GENERAL_EFFECT_POOL_MAX,
    cfg.sparkEffectId, cfg.sparkDuration or 0.5, now,
    isSelf and IMP_SELF or IMP_NEARBY,
    x, y, z,
    { scale = cfg.sparkScale or 1.1 }
  )
end

function FxPlayer:_handle_blade_skill_started(ev, now, sourceSuppressed)
  if ev.skillId == Config.BLADE_SKILL.DEFENSE then
    self:_handle_blade_defense_started(ev, now, sourceSuppressed)
    return
  end
  if ev.skillId ~= nil and ev.skillId ~= Config.BLADE_SKILL.EXPAND then
    return
  end
  local cfg = FX_ASSETS.blade_expand
  if not cfg then
    return
  end
  local userId = ev.userId
  local localId = self:_get_local_id()
  local isSelf = (not sourceSuppressed) and localId ~= nil and ids_match(userId, localId)
  local x, y, z
  if isSelf then
    x, y, z = self:_resolve_self_pos(ev, userId, SPAWN_DEFAULT_Y)
  else
    x, y, z = self:_resolve_pos_in_view(ev, userId, SPAWN_DEFAULT_Y)
  end
  if x == nil then
    return
  end

  local trailDur = cfg.trailDuration or 2.0
  if type(ev.activeEnd) == "number" and ev.activeEnd > now then
    trailDur = ev.activeEnd - now
  elseif type(ev.duration) == "number" and ev.duration > 0.0 then
    trailDur = ev.duration
  end

  local trailOpts = {
    targetUserId = userId,
    follow = cfg.trailFollow,
    fxTag = EXPAND_TRAIL_TAG,
  }
  if isSelf then
    self:_play_local_effect(cfg.waveEffectId, x, y, z, cfg.duration, now, { scale = cfg.waveScale })
    self:_play_local_effect(cfg.trailEffectId, x, y, z, trailDur, now, trailOpts)
    self:_play_local_or_2d_sound(cfg.audioId, x, y, z, cfg.duration, cfg.volume, 1.0, now)
    return
  end

  local lx, _, lz = nil, nil, nil
  if self._world.get_local_position then
    lx, _, lz = self._world.get_local_position()
  end
  local nearOk = true
  if lx ~= nil and lz ~= nil then
    local nearDist = cfg.nearDistance or 22.0
    local dx, dz = x - lx, z - lz
    nearOk = (dx * dx + dz * dz) <= nearDist * nearDist
  end
  if nearOk then
    self:acquire_effect_slot(
      self.generalEffectPool, GENERAL_EFFECT_POOL_MAX,
      cfg.waveEffectId, cfg.duration, now, IMP_NEARBY, x, y, z, { scale = cfg.waveScale }
    )
    self:acquire_effect_slot(
      self.generalEffectPool, GENERAL_EFFECT_POOL_MAX,
      cfg.trailEffectId, trailDur, now, IMP_NEARBY, x, y, z, trailOpts
    )
  end
end

function FxPlayer:_handle_blade_skill_ended(ev)
  if ev.skillId == Config.BLADE_SKILL.DEFENSE then
    self:_purge_followed_fx_for_trigger(ev.userId, DEFENSE_END_PURGE_FLAGS)
    return
  end
  self:_purge_followed_fx_for_trigger(ev.userId, EXPAND_END_PURGE_FLAGS)
end

-- 防御发动：本人完整青蓝内收环、跟随晶簇、晶屑与音效；近处对手只放核心跟随与环，远处不发声光
function FxPlayer:_handle_blade_defense_started(ev, now, sourceSuppressed)
  local cfg = FX_ASSETS.blade_defense
  if not cfg then
    return
  end
  local userId = ev.userId
  local localId = self:_get_local_id()
  local isSelf = (not sourceSuppressed) and localId ~= nil and ids_match(userId, localId)
  local x, y, z
  if isSelf then
    x, y, z = self:_resolve_self_pos(ev, userId, SPAWN_DEFAULT_Y)
  else
    x, y, z = self:_resolve_pos_in_view(ev, userId, SPAWN_DEFAULT_Y)
  end
  if x == nil then
    return
  end

  local crystalDur = cfg.crystalDuration or 2.0
  if type(ev.activeEnd) == "number" and ev.activeEnd > now then
    crystalDur = ev.activeEnd - now
  elseif type(ev.duration) == "number" and ev.duration > 0.0 then
    crystalDur = ev.duration
  end

  local crystalOpts = {
    targetUserId = userId,
    follow = cfg.crystalFollow,
    fxTag = DEFENSE_CRYSTAL_TAG,
  }
  if isSelf then
    self:_play_local_effect(cfg.ringEffectId, x, y, z, cfg.duration, now, { scale = cfg.ringScale })
    self:_play_local_effect(cfg.crystalEffectId, x, y, z, crystalDur, now, crystalOpts)
    self:_play_local_effect(cfg.shardEffectId, x, y, z, cfg.shardDuration or 0.8, now, { scale = cfg.shardScale })
    self:_play_local_or_2d_sound(cfg.audioId, x, y, z, cfg.duration, cfg.volume, 1.0, now)
    return
  end

  local lx, _, lz = nil, nil, nil
  if self._world.get_local_position then
    lx, _, lz = self._world.get_local_position()
  end
  local nearOk = true
  if lx ~= nil and lz ~= nil then
    local nearDist = cfg.nearDistance or 22.0
    local dx, dz = x - lx, z - lz
    nearOk = (dx * dx + dz * dz) <= nearDist * nearDist
  end
  if nearOk then
    self:acquire_effect_slot(
      self.generalEffectPool, GENERAL_EFFECT_POOL_MAX,
      cfg.ringEffectId, cfg.duration, now, IMP_NEARBY, x, y, z, { scale = cfg.ringScale }
    )
    self:acquire_effect_slot(
      self.generalEffectPool, GENERAL_EFFECT_POOL_MAX,
      cfg.crystalEffectId, crystalDur, now, IMP_NEARBY, x, y, z, crystalOpts
    )
  end
end

-- 防御拼刀：参与方处于收刀防御时追加晶屑特效与金属碰撞声（本人/近处触发，带限流）
local function is_defending_at(world, uid, now)
  if uid == nil or not world.get_player_attrs then
    return false
  end
  local attrs = world.get_player_attrs(uid)
  local endAt = attrs and attrs[Config.ATTRS.SKILL_DEFENSE_END]
  return type(endAt) == "number" and endAt > now
end

function FxPlayer:_play_defense_clash_feedback(ev, now)
  local cfg = FX_ASSETS.blade_defense
  if not cfg then
    return
  end
  local localId = self:_get_local_id()
  local world = self._world
  local defendA = ev.defendA == true or is_defending_at(world, ev.playerA, now)
  local defendB = ev.defendB == true or is_defending_at(world, ev.playerB, now)
  if not defendA and not defendB then
    return
  end
  local isSelf = localId ~= nil
    and (ids_match(ev.playerA, localId) or ids_match(ev.playerB, localId))
  local x, y, z = self:_resolve_pos_in_view(ev, ev.playerA or ev.playerB, nil)
  if x == nil then
    return
  end
  local nearOk = isSelf
  if not nearOk and self._world.get_local_position then
    local lx, _, lz = self._world.get_local_position()
    if lx ~= nil and lz ~= nil then
      local nearDist = cfg.nearDistance or 22.0
      local dx, dz = x - lx, z - lz
      nearOk = (dx * dx + dz * dz) <= nearDist * nearDist
    end
  end
  if not nearOk then
    return
  end
  if isSelf then
    self:_play_local_effect(cfg.shardEffectId, x, y, z, cfg.shardDuration or 0.8, now, { scale = cfg.shardScale })
    if (now - (self.lastDefenseClashSoundTime or -100.0)) >= (cfg.clashCooldown or 0.08) then
      if self:_play_local_or_2d_sound(cfg.clashAudioId, x, y, z, cfg.duration, cfg.volume, 1.0, now) then
        self.lastDefenseClashSoundTime = now
      end
    end
  else
    self:acquire_effect_slot(
      self.generalEffectPool, GENERAL_EFFECT_POOL_MAX,
      cfg.shardEffectId, cfg.shardDuration or 0.8, now, IMP_NEARBY, x, y, z, { scale = cfg.shardScale }
    )
    self:acquire_sound_slot(
      self.generalSoundPool, GENERAL_SOUND_POOL_MAX,
      cfg.clashAudioId, cfg.duration or 1.0, now, IMP_NEARBY, x, y, z, cfg.volume, 1.0
    )
  end
end

function FxPlayer:_handle_held_item_used(ev, now)
  local itemCfg = ev.itemId and FX_ASSETS.held_item_used and FX_ASSETS.held_item_used[ev.itemId]
  if not itemCfg then
    return
  end
  if ev.casterId ~= nil then
    if ev.itemId == INVULNERABLE_SHIELD_ITEM_ID then
      self:_purge_followed_fx_for_trigger(ev.casterId, INVULNERABLE_PURGE_FLAGS)
    elseif ev.itemId == TELEPORT_ITEM_ID then
      self:_sweep_all_effect_pools(now)
    end
  end
  local localId = self:_get_local_id()
  local isSelf = (localId ~= nil and ids_match(ev.casterId, localId))
  local fxTag = resolve_followed_fx_tag("held_item_used", ev.itemId)

  if ev.itemId == TELEPORT_ITEM_ID then
    local fx = ev.fromX ~= nil and ev.fromX or ev.x
    local fz = ev.fromZ ~= nil and ev.fromZ or ev.z
    local fy = ev.y or SPAWN_DEFAULT_Y
    local tx = ev.toX ~= nil and ev.toX or ev.x
    local tz = ev.toZ ~= nil and ev.toZ or ev.z
    local ty = ev.toY ~= nil and ev.toY or fy
    local arriveFollowOpts = (ev.casterId ~= nil and itemCfg.arriveFollow ~= nil)
      and { targetUserId = ev.casterId, follow = itemCfg.arriveFollow, fxTag = fxTag }
      or nil

    if isSelf then
      local hasDepart = fx ~= nil and fz ~= nil
      local hasArrive = tx ~= nil and tz ~= nil
      if hasDepart then
        self:_play_local_effect(itemCfg.departEffectId, fx, fy, fz, itemCfg.duration, now)
      end
      if hasArrive then
        self:_play_local_effect(itemCfg.arriveEffectId, tx, ty, tz, itemCfg.duration, now, arriveFollowOpts)
        self:_play_local_or_2d_sound(itemCfg.audioId, tx, ty, tz, itemCfg.duration, itemCfg.volume, nil, now)
      elseif hasDepart then
        self:_play_local_or_2d_sound(itemCfg.audioId, fx, fy, fz, itemCfg.duration, itemCfg.volume, nil, now)
      else
        self:_play_local_or_2d_sound(itemCfg.audioId, nil, nil, nil, itemCfg.duration, itemCfg.volume, nil, now)
      end
      return
    end

    local lx, _, lz = nil, nil, nil
    if self._world.get_local_position then
      lx, _, lz = self._world.get_local_position()
    end
    local departInView = fx ~= nil and fz ~= nil and self:_in_view(fx, fz, lx, lz)
    local arriveInView = tx ~= nil and tz ~= nil and self:_in_view(tx, tz, lx, lz)
    if departInView then
      local impD = self:classify_importance(ev, fx, fz)
      self:acquire_effect_slot(
        self.generalEffectPool, GENERAL_EFFECT_POOL_MAX,
        itemCfg.departEffectId, itemCfg.duration, now, impD, fx, fy, fz
      )
    end
    if arriveInView then
      local impA = self:classify_importance(ev, tx, tz)
      self:acquire_effect_slot(
        self.generalEffectPool, GENERAL_EFFECT_POOL_MAX,
        itemCfg.arriveEffectId, itemCfg.duration, now, impA, tx, ty, tz, arriveFollowOpts
      )
      self:acquire_sound_slot(
        self.generalSoundPool, GENERAL_SOUND_POOL_MAX,
        itemCfg.audioId, itemCfg.duration, now, impA, tx, ty, tz, itemCfg.volume, nil
      )
    elseif departInView then
      local impD = self:classify_importance(ev, fx, fz)
      self:acquire_sound_slot(
        self.generalSoundPool, GENERAL_SOUND_POOL_MAX,
        itemCfg.audioId, itemCfg.duration, now, impD, fx, fy, fz, itemCfg.volume, nil
      )
    end
    return
  end

  if ev.itemId == SNOWBALL_ITEM_ID then
    if isSelf then
      local x, y, z = self:_resolve_self_pos(ev, ev.casterId, nil)
      self:_play_local_or_2d_sound(itemCfg.audioId, x, y, z, itemCfg.duration, itemCfg.volume, nil, now)
      return
    end
    local x, y, z = self:_resolve_pos_in_view(ev, ev.casterId, nil)
    if x == nil then
      return
    end
    local importance = self:classify_importance(ev, x, z)
    self:acquire_sound_slot(
      self.generalSoundPool, GENERAL_SOUND_POOL_MAX,
      itemCfg.audioId, itemCfg.duration, now, importance, x, y, z, itemCfg.volume, nil
    )
    return
  end

  local followOpts = (ev.casterId ~= nil and itemCfg.follow ~= nil)
    and { targetUserId = ev.casterId, follow = itemCfg.follow, fxTag = fxTag }
    or nil

  if isSelf then
    local x, y, z = self:_resolve_self_pos(ev, ev.casterId, nil)
    if x ~= nil then
      self:_play_local_effect(itemCfg.effectId, x, y, z, itemCfg.duration, now, followOpts)
    end
    self:_play_local_or_2d_sound(itemCfg.audioId, x, y, z, itemCfg.duration, itemCfg.volume, nil, now)
    return
  end

  local x, y, z = self:_resolve_pos_in_view(ev, ev.casterId, nil)
  if x == nil then
    return
  end
  local importance = self:classify_importance(ev, x, z)
  self:acquire_effect_slot(
    self.generalEffectPool, GENERAL_EFFECT_POOL_MAX,
    itemCfg.effectId, itemCfg.duration, now, importance, x, y, z, followOpts
  )
  self:acquire_sound_slot(
    self.generalSoundPool, GENERAL_SOUND_POOL_MAX,
    itemCfg.audioId, itemCfg.duration, now, importance, x, y, z, itemCfg.volume, nil
  )
end

function FxPlayer:_handle_control_applied(ev, now)
  local itemId = (ev.controlKind == "slow" and SNOWBALL_ITEM_ID)
    or (ev.controlKind == "stun" and FLASHBANG_ITEM_ID)
    or nil
  local itemCfg = itemId and FX_ASSETS.held_item_used and FX_ASSETS.held_item_used[itemId]
  if not itemCfg or not itemCfg.effectId then
    return
  end

  local localId = self:_get_local_id()
  local isLocalTarget = (localId ~= nil and ids_match(ev.targetId, localId))
  local isLocalCaster = (localId ~= nil and ids_match(ev.casterId, localId))
  local fxTag = resolve_followed_fx_tag("control_applied", ev.controlKind)
  local followOpts = (ev.targetId ~= nil and itemCfg.follow ~= nil)
    and { targetUserId = ev.targetId, follow = itemCfg.follow, fxTag = fxTag }
    or nil

  if isLocalTarget then
    local x, y, z = self:_resolve_self_pos(ev, ev.targetId, SPAWN_DEFAULT_Y)
    if x ~= nil then
      self:_play_local_effect(itemCfg.effectId, x, y, z, itemCfg.duration, now, followOpts)
    end
    self:_play_local_or_2d_sound(itemCfg.audioId, x, y, z, itemCfg.duration, itemCfg.volume, nil, now)
    return
  end

  if isLocalCaster then
    local x, y, z = self:_resolve_pos(ev, ev.targetId, SPAWN_DEFAULT_Y)
    if x ~= nil then
      self:_play_local_effect(itemCfg.effectId, x, y, z, itemCfg.duration, now, followOpts)
    end
    return
  end

  local x, y, z = self:_resolve_pos_in_view(ev, ev.targetId, SPAWN_DEFAULT_Y)
  if x == nil then
    return
  end
  local importance = self:classify_importance(ev, x, z)
  self:acquire_effect_slot(
    self.generalEffectPool, GENERAL_EFFECT_POOL_MAX,
    itemCfg.effectId, itemCfg.duration, now, importance, x, y, z, followOpts
  )
end

function FxPlayer:_handle_standard_event(ev, cfg, effectId, fallbackUserId, fallbackY, traumaKey, now, sourceSuppressed)
  if not cfg then
    return
  end
  if self:_is_self_event(ev, sourceSuppressed) then
    local x, y, z = self:_resolve_self_pos(ev, fallbackUserId, fallbackY)
    if x ~= nil then
      self:_play_local_effect(effectId, x, y, z, cfg.duration, now)
    end
    self:_play_local_or_2d_sound(cfg.audioId, x, y, z, cfg.duration, cfg.volume, nil, now)
    if traumaKey and TRAUMA_GAIN[traumaKey] then
      self:add_trauma(TRAUMA_GAIN[traumaKey], traumaKey, now)
    end
    return
  end

  local x, y, z = self:_resolve_pos_in_view(ev, fallbackUserId, fallbackY)
  if x == nil then
    return
  end
  local importance = self:classify_importance(ev, x, z, sourceSuppressed)
  self:acquire_effect_slot(
    self.generalEffectPool, GENERAL_EFFECT_POOL_MAX,
    effectId, cfg.duration, now, importance, x, y, z
  )
  self:acquire_sound_slot(
    self.generalSoundPool, GENERAL_SOUND_POOL_MAX,
    cfg.audioId, cfg.duration, now, importance, x, y, z, cfg.volume, nil
  )
end



function FxPlayer:_end_fx_batch()
  local batch = self._fxBatch
  batch.events = nil
  batch.scanFrom = 1
  batch.promotionActive = false
  batch.promotionStreak = nil
end

function FxPlayer:_observe_batch_red_promotion(ev, sourceAttrs, sourceSuppressed)
  local batch = self._fxBatch
  if batch.events == nil or ev.suppressMultiKillPresentation ~= true
    or ev.isMutualKill == true or ev.becameRedName ~= true then
    return
  end
  local killerLifeId = to_positive_life(ev.killerLifeId)
  local killServerTime = to_authoritative_time(ev.serverTime)
  if self:_is_stale_local_evidence(killerLifeId, killServerTime) then
    if killerLifeId ~= nil then
      self:_note_stale_local_life(killerLifeId)
    end
    return
  end
  if sourceSuppressed == nil then
    if ev.killerId == nil or killerLifeId == nil
      or self._eventGate.is_source_stale_readonly(ev, sourceAttrs)
    then
      return
    end
  elseif sourceSuppressed then
    return
  end
  batch.promotionActive = true
  batch.promotionStreak = (type(ev.killStreak) == "number") and ev.killStreak or nil
end

function FxPlayer:_ingest_fx_event(ev, localId, now, on_accepted, read_player_attrs)
  if not Protocol.validate_fx_event(ev) then
    return
  end
  self:_observe_local_event_staleness(ev)
  local read_attrs = read_player_attrs or self._read_attrs
  local decision, sourceSuppressed = self._eventGate.adjudicate_event(
    ev, localId, now, self._flagScratch, read_attrs
  )
  if decision ~= "accepted" then
    if decision == "rejected" and localId ~= nil and ev.type == "player_kill"
      and ids_match(ev.killerId, localId) and ev.becameRedName == true then
      -- 仍拒绝旧目标表现，仅保留同批有效来源的晋升配对信息。
      self:_observe_batch_red_promotion(ev, read_attrs(ev.killerId, localId))
    end
    return
  end
  self.feedbackPriority = FEEDBACK_SECONDARY
  if self:_is_self_event(ev, sourceSuppressed) then
    if ev.type == "player_kill" then
      self.feedbackPriority = FEEDBACK_KILL
    elseif ev.type ~= "blade_clash" and ev.type ~= "blade_break" then
      self.feedbackPriority = FEEDBACK_LOCAL
    end
  end
  self:_play_accepted_event(ev, now, sourceSuppressed)
  self.feedbackPriority = FEEDBACK_SECONDARY
  if on_accepted ~= nil then
    on_accepted(ev, localId, now, sourceSuppressed)
  end
end

function FxPlayer:_drain_fx_batch(events, now, on_accepted, read_player_attrs)
  local localId = self:_get_local_id()
  local t = now or self:_get_now() or 0.0
  for i = 1, #events do
    self:_ingest_fx_event(events[i], localId, t, on_accepted, read_player_attrs)
  end
end

function FxPlayer:ingest_fx_batch(events, now, on_accepted, read_player_attrs)
  if type(events) ~= "table" then
    return
  end
  self._fxBatch.events = events
  local ok, err = pcall(self._drain_fx_batch, self, events, now, on_accepted, read_player_attrs)
  self:_end_fx_batch()
  if not ok then
    error(err, 0)
  end
end

function FxPlayer:handle_event(ev, now)
  self:_ingest_fx_event(ev, self:_get_local_id(), now or self:_get_now() or 0.0)
end

function FxPlayer:_play_accepted_event(ev, now, sourceSuppressed)
  local kind = ev.type

  if kind == "player_respawn" then
    local localId = self:_get_local_id()
    if localId ~= nil and ids_match(ev.userId, localId) then
      local respawnLifeId = to_positive_life(ev.lifeId)
      local respawnServerTime = to_authoritative_time(ev.serverTime)
      if respawnLifeId ~= nil and self:_is_stale_local_evidence(respawnLifeId, respawnServerTime) then
        self:_note_stale_local_life(respawnLifeId)
        return
      end
      local syncMode = respawnLifeId ~= nil and "respawn_numbered" or "respawn_without_life_id"
      self:_sync_local_life_state(now, syncMode, nil, respawnServerTime)
    end
    return
  end

  if kind == "player_hit" then
    self:_handle_player_hit(ev, now, sourceSuppressed)
    return
  end

  if kind == "ice_hit" then
    self:_handle_ice_hit(ev, now)
    return
  end

  if kind == "blade_clash" then
    self:_handle_blade_clash(ev, now)
    return
  end

  if kind == "held_item_used" then
    self:_handle_held_item_used(ev, now)
    return
  end

  if kind == "control_applied" then
    self:_handle_control_applied(ev, now)
    return
  end

  if kind == "blade_skill_started" then
    self:_handle_blade_skill_started(ev, now, sourceSuppressed)
    return
  end

  if kind == "blade_skill_ended" then
    self:_handle_blade_skill_ended(ev)
    return
  end

  if kind == "ice_break" then
    local cfg = FX_ASSETS.ice_break
    if cfg then
      self:_handle_standard_event(ev, cfg, cfg.effectId, nil, SPAWN_DEFAULT_Y, "ice_break", now)
    end
    return
  end

  if kind == "blade_break" then
    local cfg = FX_ASSETS.blade_break
    if cfg then
      self:_handle_standard_event(ev, cfg, cfg.effectId, ev.ownerId, nil, "blade_break", now)
    end
    return
  end

  if kind == "player_kill" then
    if ev.victimId ~= nil then
      self:_purge_followed_fx_for_trigger(ev.victimId, DEAD_PURGE_FLAGS)
    end
    local cfg = FX_ASSETS.player_kill
    local localId = self:_get_local_id()
    if cfg then
      local effectId = (ev.isMutualKill == true and cfg.mutualKillEffectId) or cfg.effectId
      if localId ~= nil and ids_match(ev.killerId, localId) and not sourceSuppressed then
        local killerLifeId = to_positive_life(ev.killerLifeId)
        local killServerTime = to_authoritative_time(ev.serverTime)
        local staleKillerEvidence = self:_is_stale_local_evidence(killerLifeId, killServerTime)
        if staleKillerEvidence and killerLifeId ~= nil then
          self:_note_stale_local_life(killerLifeId)
        end
        self:_sync_local_life_state(now)
        local x, y, z = self:_resolve_self_pos(ev, ev.victimId, SPAWN_DEFAULT_Y)
        if x ~= nil then
          self:_play_local_effect(effectId, x, y, z, cfg.duration, now)
        end
        local count = floor(tonumber(ev.multiKillCount) or 1)
        local playMultiKill = count >= 2 and not ev.suppressMultiKillPresentation and ev.isMutualKill ~= true
        if playMultiKill then
          if not staleKillerEvidence and not self:_is_stale_local_evidence(killerLifeId, killServerTime) then
            local killStreak = ev.killStreak
            local becameRedName = ev.becameRedName
            local batch = self._fxBatch
            if batch.promotionActive and becameRedName ~= true then
              killStreak = batch.promotionStreak
              becameRedName = true
              batch.promotionActive = false
              batch.promotionStreak = nil
            end
            self._announcer:enqueue_multi_kill(
              count, cfg, now, localId, killStreak, becameRedName, self._localLife.epoch
            )
          end
        else
          if not staleKillerEvidence then
            self:_observe_batch_red_promotion(ev, nil, sourceSuppressed)
          end
          if ev.isMutualKill == true or not ev.suppressMultiKillPresentation then
            self:_play_local_or_2d_sound(cfg.audioId, x, y, z, cfg.duration, cfg.volume, nil, now)
          end
        end
        if TRAUMA_GAIN.player_kill then
          local traumaGain = TRAUMA_GAIN.player_kill
          if playMultiKill then
            local tier = MULTI_KILL.TIERS[min(4, max(1, count - 1))]
            traumaGain = traumaGain * (tier.cameraShakeMultiplier or 1.0)
          end
          self:add_trauma(traumaGain, "player_kill", now)
        end
      else
        self:_handle_standard_event(ev, cfg, effectId, ev.victimId, SPAWN_DEFAULT_Y, "player_kill", now, sourceSuppressed)
      end
    end
    if localId ~= nil and ids_match(ev.victimId, localId) then
      local deathLifeId = to_positive_life(ev.lifeId)
      local deathServerTime = to_authoritative_time(ev.serverTime)
      if self:_is_stale_local_evidence(deathLifeId, deathServerTime) then
        if deathLifeId ~= nil then
          self:_note_stale_local_life(deathLifeId)
        end
      else
        local batch = self._fxBatch
        batch.promotionActive = false
        batch.promotionStreak = nil
        self:_on_local_death(now, deathLifeId, deathServerTime)
      end
    end
    return
  end

  if kind == "red_name_enter" or kind == "red_name_shutdown" then
    local _, _, staleLocalOrigin = self:_sync_local_life_state(now, nil, kind == "red_name_enter" and ev or nil)
    local state = self._localLife
    local lifeEpoch = staleLocalOrigin and (state.epoch - 1) or state.epoch
    self._announcer:enqueue_room(kind, ev, now, lifeEpoch)
  end
end

local function destroy_pool(pool, destroyFn, isAliveFn)
  if not pool or not destroyFn then
    return
  end
  for i = 1, #pool do
    local slot = pool[i]
    local unit = slot and slot.unit or nil
    if unit ~= nil and (not isAliveFn or isAliveFn(unit)) then
      destroyFn(unit)
    end
  end
end

function FxPlayer:destroy()
  self._announcer:destroy()
  local fx = self._fx
  local destroyFn = fx.destroy_unit
  local aliveFn = fx.is_unit_alive
  destroy_pool(self.localEffectPool, destroyFn, aliveFn)
  destroy_pool(self.generalEffectPool, destroyFn, aliveFn)
  destroy_pool(self.clashEffectPool, destroyFn, aliveFn)
  destroy_pool(self.localSoundPool, destroyFn, aliveFn)
  destroy_pool(self.generalSoundPool, destroyFn, aliveFn)
  destroy_pool(self.clashSoundPool, destroyFn, aliveFn)

  self.localEffectPool = {}
  self.localSoundPool = {}
  self.generalEffectPool = {}
  self.generalSoundPool = {}
  self.clashEffectPool = {}
  self.clashSoundPool = {}
  self._slotSeq = 0

  self.clashPairLastTime = {}
  self._clashPairCount = 0
  self._clashPairPruneAt = -1e9
  self.clashFrameTime = nil
  self.clashFrameCount = 0
  self.lastClashSoundTime = -1e9

  self.localFrameTime = nil
  self.localEffectFrameCount = 0
  self.lastLocalClashSoundTime = -1e9
  self.lastLocalAtkHitEffectAt = -1e9
  self.lastLocalVicHitEffectAt = -1e9
  self.lastAmbientHitEffectAt = -1e9
  self.lastAmbientHitSoundAt = -1e9
  self.lastLocalIceHitEffectAt = -1e9
  self.lastLocalIceHitSoundAt = -1e9
  self.lastAmbientIceHitEffectAt = -1e9
  self.lastAmbientIceHitSoundAt = -1e9

  self.variantCursors = {}
  self.trauma = 0.0
  self.lastTraumaTime = nil
  self.lastShakeTriggerAt = -1e9
  self.lastShakeKind = nil
  self._localLife = new_local_life_state()
  self:_end_fx_batch()
  if self._ownsEventGate then
    self._eventGate = new_event_gate()
  end
end

return FxPlayer
