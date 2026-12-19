local Config = require("common.kernel.api").Config
local VisualAssets = require("client.ui_kit.api").VisualAssets
local CombatJuice2D = require("client.ui_kit.api").CombatJuice2D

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
local ANNOUNCER_DEDUP_AUDIO_ID = "official://audio/5793"
local ANNOUNCER_DEDUP_MIN_MULTI_KILL_COUNT = 5

local function get_announcer_cfg()
  return VisualAssets.ANNOUNCER or {}
end

local IMP_AMBIENT = IMPORTANCE.AMBIENT or 1
local IMP_NEARBY = IMPORTANCE.NEARBY or 2
local IMP_SELF = IMPORTANCE.SELF or 3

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
local TELEPORT_ITEM_ID = Config.HELD_ITEM.TELEPORT
local SNOWBALL_ITEM_ID = Config.HELD_ITEM.SNOWBALL
local FLASHBANG_ITEM_ID = Config.HELD_ITEM.FLASHBANG
local VICTIM_HIT_OFFSET = 0.45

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

function FxPlayer.new(worldFx)
  assert(
    type(worldFx) == "table" and type(worldFx.world) == "table" and type(worldFx.fx) == "table",
    "FxPlayer.new 需要注入包含 world 与 fx 的 WorldFx 端口"
  )
  local self = setmetatable({}, FxPlayer)
  self.worldFx = worldFx
  self._world = worldFx.world
  self._fx = worldFx.fx

  self.localEffectPool = {}
  self.localSoundPool = {}
  self.announcer = {
    state = "idle",
    token = 0,
    active = nil,
    pending = nil,
    releasing = {},
    gapUntil = 0.0,
    recentRedName = {},
    recentRedName5793 = {},
    recentMultiKill5793 = {},
  }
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

  return self
end

function FxPlayer:_get_local_id()
  local getUid = self._world.get_local_user_id
  if getUid then
    return getUid()
  end
  return nil
end

function FxPlayer:_get_now()
  local getTime = self._world.get_server_time
  if getTime then
    return getTime() or 0.0
  end
  return self.lastTraumaTime or self.clashFrameTime or 0.0
end

function FxPlayer:_is_self_event(ev)
  local localId = self:_get_local_id()
  if localId == nil or type(ev) ~= "table" then
    return false
  end
  return ev.attackerId == localId
    or ev.victimId == localId
    or ev.killerId == localId
    or ev.ownerId == localId
    or ev.casterId == localId
    or ev.targetId == localId
    or ev.userId == localId
    or ev.playerA == localId
    or ev.playerB == localId
end

function FxPlayer:classify_importance(ev, x, z)
  if self:_is_self_event(ev) then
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
    self:_step_announcer(t)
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
    elseif slot.targetUserId ~= nil and getPlayerPos ~= nil then
      local px, _, pz = getPlayerPos(slot.targetUserId)
      if px ~= nil and pz ~= nil then
        slot.hadTargetPosition = true
        if slot.targetUserId ~= localId and not self:_in_view(px, pz, lx, lz) then
          drop = true
        end
      elseif slot.hadTargetPosition then
        drop = true
      end
    end
    if drop then
      self:_drop_effect_slot(pool, i)
    else
      i = i + 1
    end
  end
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
  local i = 1
  while i <= #pool do
    local slot = pool[i]
    if slot ~= nil and slot.targetUserId == targetUserId and slot.assetId == effectId then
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
  local px = x ~= nil and x or 0.0
  local py = y ~= nil and y or SPAWN_DEFAULT_Y
  local pz = z ~= nil and z or 0.0
  local targetUserId = opts and opts.targetUserId or nil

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

  local fresh = playEffectFn(effectId, px, py, pz, opts)
  if fresh == nil then
    return nil
  end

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
    victim.hadTargetPosition = hadTargetPos
    return victim
  end
  local slot = {
    unit = fresh,
    assetId = effectId,
    expireAt = t + dur,
    importance = imp,
    seq = seq,
    targetUserId = targetUserId,
    hadTargetPosition = hadTargetPos,
  }
  pool[#pool + 1] = slot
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
    local unit = playSound3dFn(nil, audioId, px, py, pz, vol, speed)
    if unit == nil then
      return nil
    end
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

  local fresh = playSound3dFn(nil, audioId, px, py, pz, vol, speed)
  if fresh == nil then
    return nil
  end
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
  if self.localEffectFrameCount >= LOCAL_EFFECT_MAX_PER_FRAME then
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
  if fx.play_local_sound then
    local ok = fx.play_local_sound(audioId, volume, speed or 1.0)
    if ok ~= false then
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
  if fx.play_local_sound then
    return fx.play_local_sound(audioId, volume, speed or 1.0) ~= false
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

function FxPlayer:_handle_player_hit(ev, now)
  local cfg = FX_ASSETS.player_hit
  if not cfg then
    return
  end
  local localId = self:_get_local_id()

  if localId ~= nil and ev.attackerId == localId then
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

  if localId ~= nil and ev.victimId == localId then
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
  local localId = self:_get_local_id()

  if localId ~= nil and ev.attackerId == localId then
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
  local localId = self:_get_local_id()
  local isSelf = localId ~= nil
    and (ev.playerA == localId or ev.playerB == localId)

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

function FxPlayer:_handle_held_item_used(ev, now)
  local itemCfg = ev.itemId and FX_ASSETS.held_item_used and FX_ASSETS.held_item_used[ev.itemId]
  if not itemCfg then
    return
  end
  local localId = self:_get_local_id()
  local isSelf = (localId ~= nil and ev.casterId == localId)

  if ev.itemId == TELEPORT_ITEM_ID then
    local fx = ev.fromX ~= nil and ev.fromX or ev.x
    local fz = ev.fromZ ~= nil and ev.fromZ or ev.z
    local fy = ev.y or SPAWN_DEFAULT_Y
    local tx = ev.toX ~= nil and ev.toX or ev.x
    local tz = ev.toZ ~= nil and ev.toZ or ev.z
    local ty = ev.toY ~= nil and ev.toY or fy
    local arriveFollowOpts = (ev.casterId ~= nil and itemCfg.arriveFollow ~= nil)
      and { targetUserId = ev.casterId, follow = itemCfg.arriveFollow }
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
    and { targetUserId = ev.casterId, follow = itemCfg.follow }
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
  local isLocalTarget = (localId ~= nil and ev.targetId == localId)
  local isLocalCaster = (localId ~= nil and ev.casterId == localId)
  local followOpts = (ev.targetId ~= nil and itemCfg.follow ~= nil)
    and { targetUserId = ev.targetId, follow = itemCfg.follow }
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

function FxPlayer:_handle_standard_event(ev, cfg, effectId, fallbackUserId, fallbackY, traumaKey, now)
  if not cfg then
    return
  end
  if self:_is_self_event(ev) then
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
  local importance = self:classify_importance(ev, x, z)
  self:acquire_effect_slot(
    self.generalEffectPool, GENERAL_EFFECT_POOL_MAX,
    effectId, cfg.duration, now, importance, x, y, z
  )
  self:acquire_sound_slot(
    self.generalSoundPool, GENERAL_SOUND_POOL_MAX,
    cfg.audioId, cfg.duration, now, importance, x, y, z, cfg.volume, nil
  )
end

function FxPlayer:_multi_kill_tier(count)
  local tiers = MULTI_KILL and MULTI_KILL.TIERS or nil
  return tiers and tiers[min(4, max(1, count - 1))] or nil
end

function FxPlayer:_resolve_multi_kill_cues(count, volume)
  local tier = self:_multi_kill_tier(count)
  local audio = tier and tier.audio or nil
  local primaryAudioId = audio and audio.primaryAudioId or nil
  if not primaryAudioId or primaryAudioId == "" then
    return nil
  end
  local cues = { { audioId = primaryAudioId, volume = volume } }
  if audio.secondaryAudioId and audio.secondaryAudioId ~= "" then
    cues[#cues + 1] = { audioId = audio.secondaryAudioId, volume = volume }
  end
  return cues
end

local ANNOUNCER_PRIORITY_FALLBACK = {
  multi_kill = 50,
  red_name_enter = 100,
  red_name_shutdown = 110,
}

local ANNOUNCER_TTL_FALLBACK = {
  multi_kill = 1.5,
  red_name_enter = 2.5,
  red_name_shutdown = 3.0,
}

function FxPlayer:_announcer_priority(kind)
  local announcer = get_announcer_cfg()
  local priority = announcer.priority and announcer.priority[kind]
  if type(priority) == "number" then
    return priority
  end
  return ANNOUNCER_PRIORITY_FALLBACK[kind] or 0
end

function FxPlayer:_new_multi_kill_item(count, cfg, userId)
  return {
    kind = "multi_kill",
    scope = "local",
    priority = self:_announcer_priority("multi_kill"),
    multiKillCount = count,
    userId = userId,
    volume = cfg.volume,
    duration = cfg.duration or 1.0,
  }
end

function FxPlayer:_new_room_announcer_item(kind, ev)
  local cfg = FX_ASSETS[kind]
  if not cfg then
    return nil
  end
  return {
    kind = kind,
    scope = "room",
    priority = self:_announcer_priority(kind),
    userId = (kind == "red_name_enter" and type(ev) == "table") and ev.userId or nil,
    volume = cfg.volume,
    duration = cfg.duration or 1.0,
  }
end

function FxPlayer:_announcer_gap_sec()
  return get_announcer_cfg().gapSec or 0.10
end

function FxPlayer:_announcer_release_sec()
  return get_announcer_cfg().releaseSec or 0.06
end

function FxPlayer:_announcer_watchdog_pad_sec()
  return get_announcer_cfg().watchdogPadSec or 0.50
end

function FxPlayer:_announcer_dedup_window_sec()
  return get_announcer_cfg().dedupWindowSec or 1.5
end

function FxPlayer:_announcer_ttl_sec(kind)
  local announcer = get_announcer_cfg()
  local ttl = announcer.ttlSec and announcer.ttlSec[kind]
  if type(ttl) == "number" then
    return ttl
  end
  return ANNOUNCER_TTL_FALLBACK[kind] or 0.0
end

function FxPlayer:_resolve_announcer_cues(item)
  if item.kind == "multi_kill" then
    local cues = self:_resolve_multi_kill_cues(item.multiKillCount, item.volume)
    if cues == nil or not item.stripDedupAudio then
      return cues
    end
    local filtered = {}
    for i = 1, #cues do
      if cues[i].audioId ~= ANNOUNCER_DEDUP_AUDIO_ID then
        filtered[#filtered + 1] = cues[i]
      end
    end
    return filtered
  end
  local cfg = FX_ASSETS[item.kind]
  if not cfg or not cfg.audioId or cfg.audioId == "" then
    return nil
  end
  return { { audioId = cfg.audioId, volume = cfg.volume } }
end

function FxPlayer:_start_announcer_item(item, now)
  local cues = self:_resolve_announcer_cues(item)
  if cues == nil or #cues == 0 then
    return false
  end
  local ann = self.announcer
  ann.token = ann.token + 1
  local token = ann.token
  local includesDedupAudio = false
  for i = 1, #cues do
    if cues[i].audioId == ANNOUNCER_DEDUP_AUDIO_ID then
      includesDedupAudio = true
    end
  end
  local active = {
    token = token,
    kind = item.kind,
    scope = item.scope,
    priority = item.priority,
    userId = item.userId,
    multiKillCount = item.multiKillCount,
    includesDedupAudio = includesDedupAudio,
    units = {},
    remainingUnits = 0,
    startedAt = now,
    watchdogAt = now + (item.duration or 1.0) + self:_announcer_watchdog_pad_sec(),
  }
  ann.active = active
  ann.state = "playing"
  ann.gapUntil = 0.0
  if item.kind == "red_name_enter" and item.userId ~= nil then
    ann.recentRedName[item.userId] = now
    if includesDedupAudio then
      ann.recentRedName5793[item.userId] = now
    end
  elseif item.kind == "multi_kill"
    and item.userId ~= nil
    and (item.multiKillCount or 0) >= ANNOUNCER_DEDUP_MIN_MULTI_KILL_COUNT
    and includesDedupAudio
  then
    ann.recentMultiKill5793[item.userId] = now
  end
  local fx = self._fx
  local function on_unit_complete()
    self:_on_announcer_unit_complete(token)
  end
  for i = 1, #cues do
    local cue = cues[i]
    local unit = nil
    if fx.spawn_sound_2d then
      unit = fx.spawn_sound_2d(cue.audioId, cue.volume, 1.0, { onComplete = on_unit_complete })
    end
    if unit ~= nil then
      active.units[#active.units + 1] = { unit = unit, volume = cue.volume }
      active.remainingUnits = active.remainingUnits + 1
    elseif fx.play_local_sound then
      fx.play_local_sound(cue.audioId, cue.volume, 1.0)
    end
  end
  return true
end

function FxPlayer:_on_announcer_unit_complete(token)
  local ann = self.announcer
  local active = ann.active
  if active == nil or active.token ~= token then
    return
  end
  active.remainingUnits = active.remainingUnits - 1
  if active.remainingUnits <= 0 then
    self:_finish_announcer_active(self:_get_now(), false)
  end
end

function FxPlayer:_finish_announcer_active(now, forceStop)
  local ann = self.announcer
  local active = ann.active
  if active == nil then
    return
  end
  ann.active = nil
  local fx = self._fx
  local stopFn = fx.stop_sound
  local destroyFn = fx.destroy_unit
  for i = 1, #active.units do
    local unit = active.units[i].unit
    if forceStop and stopFn then
      stopFn(unit)
    end
    if destroyFn then
      destroyFn(unit)
    end
  end
  active.units = {}
  active.remainingUnits = 0
  ann.state = "gap"
  ann.gapUntil = now + self:_announcer_gap_sec()
end

function FxPlayer:_preempt_announcer_active(now)
  local ann = self.announcer
  local active = ann.active
  if active == nil then
    return
  end
  ann.active = nil
  ann.state = "idle"
  ann.gapUntil = 0.0
  local fx = self._fx
  local releaseSec = self:_announcer_release_sec()
  local canFade = releaseSec > 0 and type(fx.set_sound_volume) == "function" and #active.units > 0
  if canFade then
    local releasingUnits = {}
    for i = 1, #active.units do
      local entry = active.units[i]
      local volume = entry.volume or 100
      releasingUnits[#releasingUnits + 1] = {
        unit = entry.unit,
        fromVolume = volume,
        lastVolume = volume,
      }
    end
    ann.releasing[#ann.releasing + 1] = {
      units = releasingUnits,
      startedAt = now,
      releaseSec = releaseSec,
    }
  else
    local stopFn = fx.stop_sound
    local destroyFn = fx.destroy_unit
    for i = 1, #active.units do
      local unit = active.units[i].unit
      if stopFn then
        stopFn(unit)
      end
      if destroyFn then
        destroyFn(unit)
      end
    end
  end
  active.units = {}
  active.remainingUnits = 0
end

function FxPlayer:_update_announcer_releasing(now)
  local ann = self.announcer
  local releasing = ann.releasing
  if #releasing == 0 then
    return
  end
  local fx = self._fx
  local setVolume = fx.set_sound_volume
  local stopFn = fx.stop_sound
  local destroyFn = fx.destroy_unit
  local i = 1
  while i <= #releasing do
    local rel = releasing[i]
    local elapsed = now - rel.startedAt
    local progress = elapsed / rel.releaseSec
    if progress < 0.0 then
      progress = 0.0
    end
    local done = progress >= 1.0 - 1e-9 or type(setVolume) ~= "function"
    if not done then
      for j = 1, #rel.units do
        local entry = rel.units[j]
        local volume = entry.fromVolume * (1.0 - progress)
        if volume < 0.0 then
          volume = 0.0
        end
        if volume ~= entry.lastVolume then
          if setVolume(entry.unit, volume) == false then
            done = true
            break
          end
          entry.lastVolume = volume
        end
      end
    end
    if done then
      for j = 1, #rel.units do
        local entry = rel.units[j]
        if type(setVolume) == "function" and entry.lastVolume ~= 0 then
          setVolume(entry.unit, 0)
          entry.lastVolume = 0
        end
        if stopFn then
          stopFn(entry.unit)
        end
        if destroyFn then
          destroyFn(entry.unit)
        end
      end
      releasing[i] = releasing[#releasing]
      releasing[#releasing] = nil
    else
      i = i + 1
    end
  end
end

function FxPlayer:_prune_announcer_pending(now)
  local ann = self.announcer
  local pending = ann.pending
  if pending ~= nil and pending.expiresAt ~= nil and now ~= nil and now > pending.expiresAt then
    ann.pending = nil
    return true
  end
  return false
end

function FxPlayer:_cancel_local_announcer_pending()
  local ann = self.announcer
  local pending = ann.pending
  if pending ~= nil and pending.scope == "local" then
    ann.pending = nil
    return true
  end
  return false
end

function FxPlayer:_is_local_player_dead()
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

function FxPlayer:_cancel_local_announcer_pending_if_dead()
  local ann = self.announcer
  local pending = ann.pending
  if pending == nil or pending.scope ~= "local" then
    return false
  end
  if not self:_is_local_player_dead() then
    return false
  end
  ann.pending = nil
  return true
end

function FxPlayer:_merge_announcer_pending(item, now)
  self:_prune_announcer_pending(now)
  local ann = self.announcer
  local pending = ann.pending
  if pending == nil then
    ann.pending = item
    return true
  end
  if item.kind == "multi_kill" then
    if pending.kind == "multi_kill" then
      if item.multiKillCount > pending.multiKillCount then
        ann.pending = item
      end
      return true
    end
    return false
  end
  if item.kind == "red_name_enter" then
    if pending.kind == "red_name_shutdown" then
      return false
    end
    if pending.kind == "red_name_enter"
      and pending.userId ~= nil
      and pending.userId == item.userId
    then
      return false
    end
    ann.pending = item
    return true
  end
  if item.kind == "red_name_shutdown" then
    ann.pending = item
    return true
  end
  return false
end

function FxPlayer:_is_duplicate_red_name_enter(item, now)
  local userId = item.userId
  if userId == nil then
    return false
  end
  local ann = self.announcer
  local active = ann.active
  if active ~= nil and active.kind == "red_name_enter" and active.userId == userId then
    return true
  end
  local pending = ann.pending
  if pending ~= nil and pending.kind == "red_name_enter" and pending.userId == userId then
    return true
  end
  local lastAt = ann.recentRedName[userId]
  if lastAt ~= nil and now < lastAt + self:_announcer_dedup_window_sec() - 1e-9 then
    return true
  end
  return false
end

function FxPlayer:_item_contains_audio(item, audioId)
  if item.kind == "multi_kill" then
    if (item.multiKillCount or 0) < ANNOUNCER_DEDUP_MIN_MULTI_KILL_COUNT then
      return false
    end
    local cues = self:_resolve_announcer_cues(item)
    if cues == nil then
      return false
    end
    for i = 1, #cues do
      if cues[i].audioId == audioId then
        return true
      end
    end
    return false
  end
  if item.kind == "red_name_enter" then
    local cfg = FX_ASSETS.red_name_enter
    return cfg ~= nil and cfg.audioId == audioId
  end
  return false
end

function FxPlayer:_should_strip_multi_kill_5793(item, now)
  local localId = self:_get_local_id()
  if localId == nil or item.kind ~= "multi_kill" or item.userId ~= localId then
    return false
  end
  if (item.multiKillCount or 0) < ANNOUNCER_DEDUP_MIN_MULTI_KILL_COUNT then
    return false
  end
  if not self:_item_contains_audio(item, ANNOUNCER_DEDUP_AUDIO_ID) then
    return false
  end
  local ann = self.announcer
  local active = ann.active
  if active ~= nil
    and active.kind == "red_name_enter"
    and active.userId == localId
    and active.includesDedupAudio
  then
    return true
  end
  local pending = ann.pending
  if pending ~= nil
    and pending.kind == "red_name_enter"
    and pending.userId == localId
    and self:_item_contains_audio(pending, ANNOUNCER_DEDUP_AUDIO_ID)
  then
    return true
  end
  local lastAt = ann.recentRedName5793[localId]
  return lastAt ~= nil and now < lastAt + self:_announcer_dedup_window_sec() - 1e-9
end

function FxPlayer:_should_drop_red_name_enter_5793(item, now)
  local localId = self:_get_local_id()
  if localId == nil or item.kind ~= "red_name_enter" or item.userId ~= localId then
    return false
  end
  if not self:_item_contains_audio(item, ANNOUNCER_DEDUP_AUDIO_ID) then
    return false
  end
  local ann = self.announcer
  local active = ann.active
  if active ~= nil
    and active.kind == "multi_kill"
    and active.userId == localId
    and (active.multiKillCount or 0) >= ANNOUNCER_DEDUP_MIN_MULTI_KILL_COUNT
    and active.includesDedupAudio
  then
    return true
  end
  local pending = ann.pending
  if pending ~= nil
    and pending.kind == "multi_kill"
    and pending.userId == localId
    and self:_item_contains_audio(pending, ANNOUNCER_DEDUP_AUDIO_ID)
  then
    return true
  end
  local lastAt = ann.recentMultiKill5793[localId]
  return lastAt ~= nil and now < lastAt + self:_announcer_dedup_window_sec() - 1e-9
end

function FxPlayer:_enqueue_announcer(item, now)
  local ann = self.announcer
  item.expiresAt = now + self:_announcer_ttl_sec(item.kind)
  self:_prune_announcer_pending(now)
  if item.kind == "red_name_enter" and self:_is_duplicate_red_name_enter(item, now) then
    return false
  end
  if item.kind == "red_name_enter" and self:_should_drop_red_name_enter_5793(item, now) then
    return false
  end
  if item.kind == "multi_kill" and self:_should_strip_multi_kill_5793(item, now) then
    item.stripDedupAudio = true
  end
  if ann.state == "idle" then
    return self:_start_announcer_item(item, now)
  end
  if ann.state == "gap" and ann.active == nil then
    local pending = ann.pending
    if pending == nil then
      if item.scope == "room" then
        return self:_start_announcer_item(item, now)
      end
      ann.pending = item
      return true
    end
    if item.priority > pending.priority then
      ann.pending = nil
      return self:_start_announcer_item(item, now)
    end
    return self:_merge_announcer_pending(item, now)
  end
  local active = ann.active
  if active == nil then
    return self:_start_announcer_item(item, now)
  end
  if item.priority > active.priority then
    self:_preempt_announcer_active(now)
    local pending = ann.pending
    if pending ~= nil and pending.priority < item.priority then
      ann.pending = nil
    end
    return self:_start_announcer_item(item, now)
  end
  return self:_merge_announcer_pending(item, now)
end

function FxPlayer:_enqueue_multi_kill(count, cfg, now, userId)
  return self:_enqueue_announcer(self:_new_multi_kill_item(count, cfg, userId), now)
end

function FxPlayer:_step_announcer(now)
  self:_update_announcer_releasing(now)
  self:_prune_announcer_pending(now)
  self:_cancel_local_announcer_pending_if_dead()
  local ann = self.announcer
  local active = ann.active
  if active ~= nil and now + 1e-9 >= active.watchdogAt then
    self:_finish_announcer_active(now, true)
  end
  if ann.state == "gap" and now + 1e-9 >= ann.gapUntil then
    self:_prune_announcer_pending(now)
    local pending = ann.pending
    ann.pending = nil
    if pending ~= nil then
      if not self:_start_announcer_item(pending, now) then
        ann.state = "idle"
        ann.gapUntil = 0.0
      end
    else
      ann.state = "idle"
      ann.gapUntil = 0.0
    end
  end
end

function FxPlayer:_destroy_announcer()
  local ann = self.announcer
  ann.token = ann.token + 1
  local fx = self._fx
  local stopFn = fx.stop_sound
  local destroyFn = fx.destroy_unit
  local active = ann.active
  ann.active = nil
  if active ~= nil then
    for i = 1, #active.units do
      local unit = active.units[i].unit
      if stopFn then
        stopFn(unit)
      end
      if destroyFn then
        destroyFn(unit)
      end
    end
    active.units = {}
    active.remainingUnits = 0
  end
  for i = 1, #ann.releasing do
    local rel = ann.releasing[i]
    for j = 1, #rel.units do
      local unit = rel.units[j].unit
      if stopFn then
        stopFn(unit)
      end
      if destroyFn then
        destroyFn(unit)
      end
    end
  end
  ann.releasing = {}
  ann.pending = nil
  ann.state = "idle"
  ann.gapUntil = 0.0
  ann.recentRedName = {}
  ann.recentRedName5793 = {}
  ann.recentMultiKill5793 = {}
end

function FxPlayer:handle_event(ev)
  if type(ev) ~= "table" then
    return
  end
  local kind = ev.type
  if not kind then
    return
  end
  local now = self:_get_now()

  if kind == "player_hit" then
    self:_handle_player_hit(ev, now)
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
    local cfg = FX_ASSETS.player_kill
    local localId = self:_get_local_id()
    if cfg then
      local effectId = (ev.isMutualKill == true and cfg.mutualKillEffectId) or cfg.effectId
      if localId ~= nil and ev.killerId == localId then
        local x, y, z = self:_resolve_self_pos(ev, ev.victimId, SPAWN_DEFAULT_Y)
        if x ~= nil then
          self:_play_local_effect(effectId, x, y, z, cfg.duration, now)
        end
        local count = floor(tonumber(ev.multiKillCount) or 1)
        local playMultiKill = count >= 2 and not ev.suppressMultiKillPresentation and ev.isMutualKill ~= true
        if playMultiKill then
          self:_enqueue_multi_kill(count, cfg, now, localId)
        elseif ev.isMutualKill == true or not ev.suppressMultiKillPresentation then
          self:_play_local_or_2d_sound(cfg.audioId, x, y, z, cfg.duration, cfg.volume, nil, now)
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
        self:_handle_standard_event(ev, cfg, effectId, ev.victimId, SPAWN_DEFAULT_Y, "player_kill", now)
      end
    end
    if localId ~= nil and ev.victimId == localId then
      self:_cancel_local_announcer_pending()
    end
    return
  end

  if kind == "red_name_enter" or kind == "red_name_shutdown" then
    local item = self:_new_room_announcer_item(kind, ev)
    if item ~= nil then
      self:_enqueue_announcer(item, now)
    end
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
  self:_destroy_announcer()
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
end

return FxPlayer
