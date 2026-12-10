local Config = require("common.kernel.api").Config
local VisualAssets = require("client.ui_kit.api").VisualAssets
local CombatJuice2D = require("client.ui_kit.api").CombatJuice2D

local FxPlayer = {}
FxPlayer.__index = FxPlayer

local floor = math.floor
local sqrt = math.sqrt
local min = math.min
local max = math.max
local type = type
local tostring = tostring
local pcall = pcall
local getmetatable = getmetatable
local pairs = pairs

local LIMITS = VisualAssets.FX_LIMITS
local IMPORTANCE = VisualAssets.FX_IMPORTANCE
local JUICE = VisualAssets.COMBAT_JUICE
local FX_ASSETS = VisualAssets.FX_ASSETS
local MULTI_KILL = VisualAssets.MULTI_KILL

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

local HEAVY_HIT_DAMAGE_THRESHOLD = JUICE.HEAVY_HIT_DAMAGE_THRESHOLD or 25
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

local function raw_index(obj, key)
  return obj[key]
end

local function safe_get(obj, key)
  if obj == nil then
    return nil
  end
  if type(obj) == "table" and getmetatable(obj) == nil then
    return obj[key]
  end
  local ok, val = pcall(raw_index, obj, key)
  if ok then
    return val
  end
  return nil
end

local function get_service_safe(g, name)
  if not g or not g.GetService then
    return nil
  end
  local ok, svc = pcall(g.GetService, g, name)
  return ok and svc or nil
end

local function read_parent(unit)
  return unit.Parent
end

local function write_pos_prop(unit, pos)
  unit.Position = pos
end

local function write_effect_props(unit, duration)
  unit.Duration = duration
  unit.Visible = true
end

local function write_vol_prop(unit, volume)
  unit.Volume = volume
end

local function write_speed_prop(unit, speed)
  unit.Speed = speed
end

local function write_playback_speed_prop(unit, speed)
  unit.PlaybackSpeed = speed
end

local function resolve_enum_member(enumTable, requested, fallbackA, fallbackB)
  if not enumTable then
    return nil
  end
  if requested ~= nil then
    if type(requested) == "string" then
      local val = safe_get(enumTable, requested)
      if val ~= nil then
        return val
      end
    else
      return requested
    end
  end
  local a = fallbackA and safe_get(enumTable, fallbackA) or nil
  if a ~= nil then
    return a
  end
  local b = fallbackB and safe_get(enumTable, fallbackB) or nil
  if b ~= nil then
    return b
  end
  return nil
end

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

function FxPlayer.new(fxHost)
  assert(fxHost, "FxPlayer.new 需要注入 fxHost")
  local self = setmetatable({}, FxPlayer)
  self.host = fxHost

  self.localEffectPool = {}
  self.localSoundPool = {}
  self.multiKillSoundUnits = {}
  self.shutdownSoundUnits = {}
  self.pendingShutdownAudio = {}
  self.lastMultiKillAudioAt = nil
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

function FxPlayer.create_se_host(env, clientHost)
  local e = env or {}
  local g = e.game
  local World = get_service_safe(g, "World")
  local Players = get_service_safe(g, "Players")
  local SoundService = get_service_safe(g, "SoundService")
  local CameraService = get_service_safe(g, "CameraService")
  local Vector3 = e.Vector3 or _G.Vector3
  local CFrame = e.CFrame or _G.CFrame
  local Enums = e.Enums or _G.Enums
  local fadeDist = VisualAssets.FX_LIMITS.VIEW_DISTANCE

  local cachedLocalPlayer = nil
  local userdataSpeedCache = { probed = false, prop = nil }
  local metatableSpeedCache = { probed = false, prop = nil }

  local function get_local_player()
    if cachedLocalPlayer ~= nil then
      return cachedLocalPlayer
    end
    if Players then
      local lp = safe_get(Players, "LocalPlayer")
      if lp ~= nil then
        cachedLocalPlayer = lp
        return lp
      end
    end
    return nil
  end

  local function apply_cached_speed(cache, unit, speed)
    if not cache.probed then
      cache.probed = true
      if pcall(write_speed_prop, unit, speed) then
        cache.prop = "Speed"
      elseif pcall(write_playback_speed_prop, unit, speed) then
        cache.prop = "PlaybackSpeed"
      else
        cache.prop = false
      end
      return
    end
    if cache.prop == "Speed" then
      pcall(write_speed_prop, unit, speed)
    elseif cache.prop == "PlaybackSpeed" then
      pcall(write_playback_speed_prop, unit, speed)
    end
  end

  local function apply_sound_speed(unit, speed)
    if not unit or type(speed) ~= "number" then
      return
    end
    if type(unit) == "table" then
      if getmetatable(unit) == nil then
        unit.Speed = speed
      else
        apply_cached_speed(metatableSpeedCache, unit, speed)
      end
      return
    end
    apply_cached_speed(userdataSpeedCache, unit, speed)
  end

  local host = {}

  function host.get_local_user_id()
    local lp = get_local_player()
    if lp ~= nil then
      local uid = safe_get(lp, "UserId")
      if uid ~= nil then
        return uid
      end
    end
    return clientHost and clientHost.localUserId or nil
  end
  host.localUserId = host.get_local_user_id()

  function host.get_time()
    if clientHost and clientHost.get_server_time then
      return clientHost.get_server_time()
    end
    if World and World.GetServerTime then
      return World:GetServerTime()
    end
    return 0.0
  end

  function host.get_local_position()
    if clientHost and clientHost.get_local_position then
      return clientHost.get_local_position()
    end
    return nil
  end

  function host.get_player_position(userId)
    if not userId or not Players or not Players.GetPlayerByUserId then
      return nil
    end
    local okP, player = pcall(Players.GetPlayerByUserId, Players, userId)
    local char = okP and player and player.Character or nil
    if not char or not char.GetPosition then
      return nil
    end
    local okPos, pos = pcall(char.GetPosition, char)
    if okPos and pos then
      return pos.x, pos.y, pos.z
    end
    return nil
  end

  function host.create_effect_unit(effectId, x, y, z, duration)
    if not World or not World.CreateUnit or not Vector3 then
      return nil
    end
    local ok, unit = pcall(World.CreateUnit, World, "EffectUnit", {
      EffectId = effectId,
      Position = Vector3.New(x, y, z),
      Duration = duration,
      ForceLoop = false,
      Visible = true,
      IsMute = true,
    })
    return ok and unit or nil
  end

  function host.replay_effect_unit(unit, x, y, z, duration)
    if not unit or not Vector3 then
      return
    end
    local pos = Vector3.New(x, y, z)
    if unit.PivotTo and CFrame and CFrame.New then
      pcall(unit.PivotTo, unit, CFrame.New(pos))
    else
      pcall(write_pos_prop, unit, pos)
    end
    pcall(write_effect_props, unit, duration)
    if unit.Restart then
      pcall(unit.Restart, unit)
    end
  end

  function host.create_sound_unit(audioId, x, y, z, volume, speed)
    if not World or not World.CreateUnit or not Vector3 then
      return nil
    end
    local ok, unit = pcall(World.CreateUnit, World, "SoundUnit", {
      SoundId = audioId,
      SoundType = "3D",
      Volume = volume,
      Looped = false,
      Duration = -1.0,
      FadeDistance = fadeDist,
      Playing = false,
    })
    if not ok or not unit then
      return nil
    end
    if unit.SetPosition then
      pcall(unit.SetPosition, unit, Vector3.New(x, y, z))
    end
    if type(speed) == "number" then
      apply_sound_speed(unit, speed)
    end
    if unit.Play then
      pcall(unit.Play, unit)
    end
    return unit
  end

  function host.replay_sound_unit(unit, x, y, z, volume, speed)
    if not unit or not Vector3 then
      return
    end
    if unit.Stop then
      pcall(unit.Stop, unit)
    end
    if unit.SetPosition then
      pcall(unit.SetPosition, unit, Vector3.New(x, y, z))
    end
    if unit.SetVolume then
      pcall(unit.SetVolume, unit, volume)
    else
      pcall(write_vol_prop, unit, volume)
    end
    if type(speed) == "number" then
      apply_sound_speed(unit, speed)
    end
    if unit.Play then
      pcall(unit.Play, unit)
    end
  end

  host.play_sound_unit = host.replay_sound_unit

  function host.create_local_sound_unit(audioId, volume, speed)
    if not World or not World.CreateUnit or not audioId or audioId == "" then
      return nil
    end
    local ok, unit = pcall(World.CreateUnit, World, "SoundUnit", {
      SoundId = audioId,
      SoundType = "2D",
      Volume = volume,
      Looped = false,
      Duration = -1.0,
      Playing = false,
    })
    if not ok or not unit then
      return nil
    end
    if type(speed) == "number" then
      apply_sound_speed(unit, speed)
    end
    if unit.Play then
      pcall(unit.Play, unit)
    end
    return unit
  end

  function host.stop_sound_unit(unit)
    if unit and unit.Stop then
      pcall(unit.Stop, unit)
    end
  end

  function host.play_local_sound(audioId, volume, speed)
    if not SoundService or not SoundService.PlayLocalSound or not audioId or audioId == "" then
      return false
    end
    local vol = volume ~= nil and volume or 100
    local spd = type(speed) == "number" and speed or 1.0
    if spd <= 0.0 then
      spd = 0.05
    elseif spd > 1.0 then
      spd = 1.0
    end
    local ok = pcall(SoundService.PlayLocalSound, SoundService, audioId, vol, spd)
    return ok == true
  end

  function host.shake_camera(shakeType, maxAmplitude, shakeTime, shakeCurve)
    if not CameraService or not CameraService.ShakeCamera then
      return false
    end
    local lp = get_local_player()
    if not lp then
      return false
    end
    local shakeEnumTbl = safe_get(Enums, "CameraShakeType")
    local curveEnumTbl = safe_get(Enums, "ShakeCurveType")
    local resolvedShakeType = resolve_enum_member(shakeEnumTbl, shakeType, "UP_AND_DOWN", "ROTATE")
    if resolvedShakeType == nil then
      resolvedShakeType = (type(shakeType) == "string" and shakeType) or "UP_AND_DOWN"
    end
    local resolvedCurve = resolve_enum_member(curveEnumTbl, shakeCurve, "NOISE", "SINE")
    if resolvedCurve == nil then
      resolvedCurve = (type(shakeCurve) == "string" and shakeCurve) or "NOISE"
    end
    local ok = pcall(
      CameraService.ShakeCamera,
      CameraService,
      lp,
      resolvedShakeType,
      maxAmplitude,
      shakeTime,
      resolvedCurve
    )
    return ok == true
  end

  function host.is_effect_unit_alive(unit)
    if not unit then
      return false
    end
    local ok, parent = pcall(read_parent, unit)
    return ok and parent ~= nil
  end

  function host.is_sound_unit_alive(unit)
    if not unit then
      return false
    end
    local ok, parent = pcall(read_parent, unit)
    return ok and parent ~= nil
  end

  function host.destroy_unit(unit)
    if unit and unit.Destroy then
      pcall(unit.Destroy, unit)
    end
  end

  return host
end

function FxPlayer:_get_local_id()
  local host = self.host
  if host.get_local_user_id then
    local id = host.get_local_user_id()
    if id ~= nil then
      return id
    end
  end
  return host.localUserId
end

function FxPlayer:_get_now()
  local getTime = self.host.get_time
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
  if px ~= nil and pz ~= nil and self.host.get_local_position then
    local lx, _, lz = self.host.get_local_position()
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
  local shakeFn = self.host.shake_camera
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
  local t = now ~= nil and now or (self.host.get_time and self.host.get_time() or nil)
  if t ~= nil then
    self:_step_shutdown_audio(t)
  end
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

function FxPlayer:get_trauma()
  return self.trauma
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
    local getLocalPos = self.host.get_local_position
    if not getLocalPos then
      return true
    end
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
  local host = self.host
  if (x == nil or z == nil) and fallbackUserId and host.get_player_position then
    local px, py, pz = host.get_player_position(fallbackUserId)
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
    elseif host.get_local_position then
      local _, ly = host.get_local_position()
      y = ly or SPAWN_DEFAULT_Y
    else
      y = SPAWN_DEFAULT_Y
    end
  end
  return x, y, z
end

function FxPlayer:_resolve_self_pos(ev, fallbackUserId, fallbackY)
  local x, y, z = self:_resolve_pos(ev, fallbackUserId, fallbackY)
  if x == nil and self.host.get_local_position then
    local lx, ly, lz = self.host.get_local_position()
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
  local getLocalPos = self.host.get_local_position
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

function FxPlayer:acquire_effect_slot(pool, maxCap, effectId, duration, now, importance, x, y, z)
  local host = self.host
  local createFn = host.create_effect_unit
  if not pool or not effectId or effectId == "" or not createFn then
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

  local target, mode = select_pool_slot(pool, cap, effectId, t, imp, host.is_effect_unit_alive)
  if mode == "reject" then
    return nil
  end

  if mode == "new" then
    local unit = createFn(effectId, px, py, pz, dur)
    if unit == nil then
      return nil
    end
    local seq = self._slotSeq + 1
    self._slotSeq = seq
    local slot = {
      unit = unit,
      assetId = effectId,
      expireAt = t + dur,
      importance = imp,
      seq = seq,
    }
    pool[#pool + 1] = slot
    return slot
  end

  if mode == "reuse" and target.assetId == effectId then
    local replayFn = host.replay_effect_unit
    if replayFn then
      replayFn(target.unit, px, py, pz, dur)
    end
    local seq = self._slotSeq + 1
    self._slotSeq = seq
    target.expireAt = t + dur
    target.importance = imp
    target.seq = seq
    return target
  end

  local fresh = createFn(effectId, px, py, pz, dur)
  if fresh == nil then
    return nil
  end
  if mode == "reuse" and target.unit ~= nil and host.destroy_unit then
    host.destroy_unit(target.unit)
  end
  local seq = self._slotSeq + 1
  self._slotSeq = seq
  target.unit = fresh
  target.assetId = effectId
  target.expireAt = t + dur
  target.importance = imp
  target.seq = seq
  return target
end

function FxPlayer:acquire_sound_slot(pool, maxCap, audioId, duration, now, importance, x, y, z, volume, speed)
  local host = self.host
  local createFn = host.create_sound_unit
  if not pool or not audioId or audioId == "" or not createFn then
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

  local target, mode = select_pool_slot(pool, cap, audioId, t, imp, host.is_sound_unit_alive)
  if mode == "reject" then
    return nil
  end

  if mode == "new" then
    local unit = createFn(audioId, px, py, pz, vol, speed)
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
    local replayFn = host.replay_sound_unit or host.play_sound_unit
    if replayFn then
      replayFn(target.unit, px, py, pz, vol, effectiveSpeed)
    end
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

  local fresh = createFn(audioId, px, py, pz, vol, speed)
  if fresh == nil then
    return nil
  end
  if mode == "reuse" and target.unit ~= nil and host.destroy_unit then
    host.destroy_unit(target.unit)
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

function FxPlayer:_play_local_effect(effectId, x, y, z, duration, now)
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
    x, y, z
  )
  if slot ~= nil then
    self.localEffectFrameCount = self.localEffectFrameCount + 1
    return true
  end
  return false
end

function FxPlayer:_play_2d_with_fallback(audioId, x, y, z, duration, volume, speed, now)
  local host = self.host
  if host.play_local_sound then
    local ok = host.play_local_sound(audioId, volume, speed or 1.0)
    if ok ~= false then
      return true
    end
  end
  local sx, sy, sz = x, y, z
  if sx == nil or sz == nil then
    if host.get_local_position then
      local lx, ly, lz = host.get_local_position()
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
  local host = self.host
  if x ~= nil and z ~= nil and host.create_sound_unit then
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
  if host.play_local_sound then
    return host.play_local_sound(audioId, volume, speed or 1.0) ~= false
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

    if isSelf then
      local hasDepart = fx ~= nil and fz ~= nil
      local hasArrive = tx ~= nil and tz ~= nil
      if hasDepart then
        self:_play_local_effect(itemCfg.departEffectId, fx, fy, fz, itemCfg.duration, now)
      end
      if hasArrive then
        self:_play_local_effect(itemCfg.arriveEffectId, tx, ty, tz, itemCfg.duration, now)
        self:_play_local_or_2d_sound(itemCfg.audioId, tx, ty, tz, itemCfg.duration, itemCfg.volume, nil, now)
      elseif hasDepart then
        self:_play_local_or_2d_sound(itemCfg.audioId, fx, fy, fz, itemCfg.duration, itemCfg.volume, nil, now)
      else
        self:_play_local_or_2d_sound(itemCfg.audioId, nil, nil, nil, itemCfg.duration, itemCfg.volume, nil, now)
      end
      return
    end

    local lx, lz = nil, nil
    if self.host.get_local_position then
      lx, _, lz = self.host.get_local_position()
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
        itemCfg.arriveEffectId, itemCfg.duration, now, impA, tx, ty, tz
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

  if isSelf then
    local x, y, z = self:_resolve_self_pos(ev, ev.casterId, nil)
    if x ~= nil then
      self:_play_local_effect(itemCfg.effectId, x, y, z, itemCfg.duration, now)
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
    itemCfg.effectId, itemCfg.duration, now, importance, x, y, z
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

  if isLocalTarget then
    local x, y, z = self:_resolve_self_pos(ev, ev.targetId, SPAWN_DEFAULT_Y)
    if x ~= nil then
      self:_play_local_effect(itemCfg.effectId, x, y, z, itemCfg.duration, now)
    end
    self:_play_local_or_2d_sound(itemCfg.audioId, x, y, z, itemCfg.duration, itemCfg.volume, nil, now)
    return
  end

  if isLocalCaster then
    local x, y, z = self:_resolve_pos(ev, ev.targetId, SPAWN_DEFAULT_Y)
    if x ~= nil then
      self:_play_local_effect(itemCfg.effectId, x, y, z, itemCfg.duration, now)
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
    itemCfg.effectId, itemCfg.duration, now, importance, x, y, z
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

function FxPlayer:_stop_multi_kill_audio()
  local units = self.multiKillSoundUnits
  local stopFn = self.host.stop_sound_unit
  local destroyFn = self.host.destroy_unit
  for i = 1, #units do
    local unit = units[i]
    if stopFn then
      stopFn(unit)
    end
    if destroyFn then
      destroyFn(unit)
    end
  end
  self.multiKillSoundUnits = {}
end

function FxPlayer:_play_multi_kill_audio(count, cfg, now)
  self:_stop_multi_kill_audio()
  local tiers = MULTI_KILL and MULTI_KILL.TIERS or nil
  local tier = tiers and tiers[min(4, max(1, count - 1))] or nil
  local audio = tier and tier.audio or nil
  local primaryAudioId = audio and audio.primaryAudioId or nil
  if not primaryAudioId or primaryAudioId == "" then
    return false
  end

  local function create_unit(audioId)
    if self.host.create_local_sound_unit then
      return self.host.create_local_sound_unit(audioId, cfg.volume, 1.0)
    end
    if self.host.create_sound_unit and self.host.get_local_position then
      local x, y, z = self.host.get_local_position()
      if x ~= nil and z ~= nil then
        return self.host.create_sound_unit(audioId, x, y or SPAWN_DEFAULT_Y, z, cfg.volume, 1.0)
      end
    end
    return nil
  end

  local primaryUnit = create_unit(primaryAudioId)
  if primaryUnit == nil then
    return false
  end
  self.multiKillSoundUnits[#self.multiKillSoundUnits + 1] = primaryUnit
  self.lastMultiKillAudioAt = now
  if audio.secondaryAudioId and audio.secondaryAudioId ~= "" then
    local secondaryUnit = create_unit(audio.secondaryAudioId)
    if secondaryUnit ~= nil then
      self.multiKillSoundUnits[#self.multiKillSoundUnits + 1] = secondaryUnit
    end
  end
  return true
end

function FxPlayer:_play_shutdown_audio(cfg)
  local unit = nil
  if self.host.create_local_sound_unit then
    unit = self.host.create_local_sound_unit(cfg.audioId, cfg.volume, 1.0)
  end
  if unit == nil and self.host.create_sound_unit and self.host.get_local_position then
    local x, y, z = self.host.get_local_position()
    if x ~= nil and z ~= nil then
      unit = self.host.create_sound_unit(cfg.audioId, x, y or SPAWN_DEFAULT_Y, z, cfg.volume, 1.0)
    end
  end
  if unit ~= nil then
    self.shutdownSoundUnits[#self.shutdownSoundUnits + 1] = unit
    return true
  end
  return self:_play_2d_with_fallback(cfg.audioId, nil, nil, nil, cfg.duration, cfg.volume, nil, self:_get_now())
end

function FxPlayer:_step_shutdown_audio(now)
  local pending = self.pendingShutdownAudio
  if #pending == 0 then
    return
  end
  local remaining = nil
  for index = 1, #pending do
    local request = pending[index]
    if now + 1e-9 >= request.playAt then
      self:_play_shutdown_audio(request.cfg)
    else
      remaining = remaining or {}
      remaining[#remaining + 1] = request
    end
  end
  self.pendingShutdownAudio = remaining or {}
end

function FxPlayer:_handle_shutdown_audio(now)
  local cfg = FX_ASSETS.red_name_shutdown
  if not cfg then
    return
  end
  local delay = cfg.collisionDelaySec or 0.2
  local multiKillAt = self.lastMultiKillAudioAt
  if multiKillAt ~= nil and now < multiKillAt + delay - 1e-9 then
    local pending = self.pendingShutdownAudio
    pending[#pending + 1] = { playAt = multiKillAt + delay, cfg = cfg }
    return
  end
  self:_play_shutdown_audio(cfg)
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
    if cfg then
      local effectId = (ev.isMutualKill == true and cfg.mutualKillEffectId) or cfg.effectId
      local localId = self:_get_local_id()
      if localId ~= nil and ev.killerId == localId then
        local x, y, z = self:_resolve_self_pos(ev, ev.victimId, SPAWN_DEFAULT_Y)
        if x ~= nil then
          self:_play_local_effect(effectId, x, y, z, cfg.duration, now)
        end
        local count = floor(tonumber(ev.multiKillCount) or 1)
        local playMultiKill = count >= 2 and not ev.suppressMultiKillPresentation and ev.isMutualKill ~= true
        if playMultiKill then
          self:_play_multi_kill_audio(count, cfg, now)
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
    return
  end

  if kind == "red_name_enter" then
    local cfg = FX_ASSETS.red_name_enter
    if cfg then
      self:_play_2d_with_fallback(cfg.audioId, nil, nil, nil, cfg.duration, cfg.volume, nil, now)
    end
    return
  end

  if kind == "red_name_shutdown" then
    self:_handle_shutdown_audio(now)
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
  self:_stop_multi_kill_audio()
  local destroyFn = self.host.destroy_unit
  local stopFn = self.host.stop_sound_unit
  for index = 1, #self.shutdownSoundUnits do
    local unit = self.shutdownSoundUnits[index]
    if stopFn then
      stopFn(unit)
    end
    if destroyFn then
      destroyFn(unit)
    end
  end
  self.shutdownSoundUnits = {}
  self.pendingShutdownAudio = {}
  self.lastMultiKillAudioAt = nil
  local effAliveFn = self.host.is_effect_unit_alive
  local sfxAliveFn = self.host.is_sound_unit_alive
  destroy_pool(self.localEffectPool, destroyFn, effAliveFn)
  destroy_pool(self.generalEffectPool, destroyFn, effAliveFn)
  destroy_pool(self.clashEffectPool, destroyFn, effAliveFn)
  destroy_pool(self.localSoundPool, destroyFn, sfxAliveFn)
  destroy_pool(self.generalSoundPool, destroyFn, sfxAliveFn)
  destroy_pool(self.clashSoundPool, destroyFn, sfxAliveFn)

  self.localEffectPool = {}
  self.localSoundPool = {}
  self.shutdownSoundUnits = {}
  self.pendingShutdownAudio = {}
  self.lastMultiKillAudioAt = nil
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
