local PresentationRules = require("common.protocol.api").PresentationRules
local VisualAssets = require("client.ui_kit.api").VisualAssets
local Common = require("client.world_fx.adapter_common")

local read_parent = Common.read_parent
local write_vol_prop = Common.write_vol_prop
local write_speed_prop = Common.write_speed_prop
local write_playback_speed_prop = Common.write_playback_speed_prop
local safe_get = Common.safe_get
local safe_set = Common.safe_set
local resolve_enum_member = Common.resolve_enum_member
local is_effect_unit_alive = Common.is_effect_unit_alive
local is_target_unit_alive = Common.is_target_unit_alive
local dispose_effect_unit = Common.dispose_effect_unit
local apply_effect_scale = Common.apply_effect_scale
local bind_effect_to_target = Common.bind_effect_to_target
local disconnect_handle = Common.disconnect_handle

local FxPort = {}

function FxPort.create(ctx, worldBridge)
  local World = ctx.World
  local SoundService = ctx.SoundService
  local CameraService = ctx.CameraService
  local enumsLib = ctx.enumsLib
  local vec3New = ctx.vec3New
  local resolve_local_player = ctx.resolve_local_player
  local fxFadeDist = VisualAssets.FX_LIMITS.VIEW_DISTANCE

  local userdataSpeedCache = { probed = false, prop = nil }
  local metatableSpeedCache = { probed = false, prop = nil }
  local managedEffects = {}
  local followedByKey = {}
  local nextWorldFxSeq = 0
  local invalidateScratch = {}
  local managedSounds = {}

  local function disconnect_sound_connections(rec)
    local conns = rec.conns
    if conns == nil then
      return
    end
    rec.conns = nil
    for i = 1, #conns do
      disconnect_handle(conns[i])
    end
  end

  local function settle_sound(rec)
    if rec.settled then
      return
    end
    if rec.inPlay then
      rec.pendingSettle = true
      disconnect_sound_connections(rec)
      return
    end
    if not rec.playAttempted then
      return
    end
    rec.settled = true
    rec.pendingSettle = false
    disconnect_sound_connections(rec)
    local onComplete = rec.onComplete
    local hasArg = rec.hasOnCompleteArg
    local arg = rec.onCompleteArg
    rec.onComplete = nil
    rec.hasOnCompleteArg = false
    rec.onCompleteArg = nil
    if onComplete ~= nil then
      if hasArg then
        onComplete(arg)
      else
        onComplete()
      end
    end
  end

  local function detach_sound(rec)
    rec.pendingSettle = false
    if rec.settled then
      rec.hasOnCompleteArg = false
      rec.onCompleteArg = nil
      disconnect_sound_connections(rec)
      return
    end
    rec.settled = true
    rec.onComplete = nil
    rec.hasOnCompleteArg = false
    rec.onCompleteArg = nil
    disconnect_sound_connections(rec)
  end

  local function connect_sound_signal(rec, sig)
    if sig == nil then
      return
    end
    local okField, connectFn = pcall(function()
      return sig.Connect
    end)
    if not okField or type(connectFn) ~= "function" then
      return
    end
    local okConn, conn = pcall(connectFn, sig, function()
      settle_sound(rec)
    end)
    if okConn and conn ~= nil then
      if rec.conns ~= nil then
        rec.conns[#rec.conns + 1] = conn
      else
        disconnect_handle(conn)
      end
    end
  end

  local fxFlagScratch = {}

  local function release_managed_effect(rec)
    if rec.disposed then
      return
    end
    rec.disposed = true
    if rec.dock == "followed_fx" and followedByKey[rec.key] == rec then
      followedByKey[rec.key] = nil
    end
    dispose_effect_unit(rec.unit)
  end

  local function drop_managed_effect(rec)
    if rec == nil or rec.disposed then
      return
    end
    if ctx.is_dock_alive(rec.dock) then
      ctx.drop_dock(rec.dock, rec.key)
    else
      release_managed_effect(rec)
    end
  end

  if ctx.on_target_invalidated then
    ctx.on_target_invalidated(function(userId, oldUnit)
      local n = 0
      for _, rec in pairs(followedByKey) do
        local matchUser = (userId ~= nil and rec.targetUserId == userId and (oldUnit == nil or rec.targetUnit == oldUnit))
        local matchUnit = (oldUnit ~= nil and rec.targetUnit == oldUnit)
        if matchUser or matchUnit then
          n = n + 1
          invalidateScratch[n] = rec
        end
      end
      for i = 1, n do
        local rec = invalidateScratch[i]
        invalidateScratch[i] = nil
        drop_managed_effect(rec)
      end
    end)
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

  local function clamp_service_speed(speed)
    local spd = type(speed) == "number" and speed or 1.0
    if spd <= 0.0 then
      return 0.05
    end
    if spd > 1.0 then
      return 1.0
    end
    return spd
  end

  local function register_managed_sound(unit, opts)
    local onComplete = type(opts) == "table" and opts.onComplete or nil
    local onCompleteFn = (type(onComplete) == "function") and onComplete or nil
    local hasOnCompleteArg = (onCompleteFn ~= nil and type(opts) == "table" and opts.onCompleteArg ~= nil)
    local onCompleteArg = nil
    if hasOnCompleteArg then
      onCompleteArg = opts.onCompleteArg
    end
    local rec = {
      conns = {},
      settled = false,
      inPlay = false,
      playAttempted = false,
      pendingSettle = false,
      stopped = false,
      onComplete = onCompleteFn,
      hasOnCompleteArg = hasOnCompleteArg,
      onCompleteArg = onCompleteArg,
    }
    managedSounds[unit] = rec
    if rec.onComplete ~= nil then
      connect_sound_signal(rec, safe_get(unit, "Ended"))
      connect_sound_signal(rec, safe_get(unit, "Stopped"))
    end
    return rec
  end

  local function start_fresh_sound(unit, speed, opts, trackManaged)
    local rec = trackManaged and register_managed_sound(unit, opts) or nil
    if type(speed) == "number" then
      apply_sound_speed(unit, speed)
    end
    local playFn = safe_get(unit, "Play")
    local okPlay, resPlay = false, nil
    if type(playFn) == "function" then
      if rec ~= nil then
        rec.inPlay = true
        rec.playAttempted = true
      end
      okPlay, resPlay = pcall(playFn, unit)
      if rec ~= nil then
        rec.inPlay = false
      end
    end
    if not okPlay or resPlay == false then
      if rec ~= nil then
        managedSounds[unit] = nil
        detach_sound(rec)
      end
      local destroyFn = safe_get(unit, "Destroy")
      if type(destroyFn) == "function" then
        pcall(destroyFn, unit)
      end
      return nil
    end
    if rec ~= nil and rec.pendingSettle then
      settle_sound(rec)
    end
    return unit
  end

  local fx = {}

  function fx.play_effect(effectId, x, y, z, opts)
    if ctx.hostDisposed or not vec3New then
      return nil
    end
    if not World or not World.CreateUnit then
      return nil
    end
    local targetUserId = opts and opts.targetUserId or nil
    local followSpec = opts and opts.follow or nil
    local fxTag = opts and opts.fxTag or nil
    local isFollowed = (targetUserId ~= nil)
    local dockName = isFollowed and "followed_fx" or "world_fx"
    if not ctx.is_dock_alive(dockName) then
      return nil
    end
    local targetUnit = nil
    if isFollowed and worldBridge and worldBridge.get_target_unit then
      targetUnit = worldBridge.get_target_unit(targetUserId)
    end
    if isFollowed and worldBridge and worldBridge.get_target_attrs then
      local attrs = worldBridge.get_target_attrs(targetUserId, targetUnit)
      local gate = (opts and opts.eventGate) or ctx.eventGate
      local tNow = worldBridge.get_server_time and worldBridge.get_server_time() or 0.0
      local flags = nil
      if gate ~= nil and gate.resolve_state_flags then
        flags = gate.resolve_state_flags(targetUserId, attrs, tNow, fxFlagScratch)
      elseif attrs ~= nil then
        flags = PresentationRules.extract_state_flags(attrs, tNow, fxFlagScratch)
      end
      if flags ~= nil then
        if PresentationRules.is_followed_fx_purged(fxTag, flags) then
          return nil
        end
      end
    end
    local props = {
      EffectId = effectId,
      Position = vec3New(x, y, z),
      Duration = -1.0,
      ForceLoop = false,
      Visible = true,
      IsMute = true,
    }
    if targetUnit ~= nil then
      props.Parent = targetUnit
    end
    local ok, created = pcall(World.CreateUnit, World, "EffectUnit", props)
    if not ok or not created then
      return nil
    end
    local scaleVal = (followSpec and followSpec.scale) or (opts and opts.scale) or nil
    if scaleVal ~= nil then
      apply_effect_scale(created, scaleVal, vec3New)
    end
    if targetUnit ~= nil then
      bind_effect_to_target(created, targetUnit, followSpec, vec3New, enumsLib)
    end

    local dockKey
    local epochLabel
    if isFollowed then
      dockKey = "follow:" .. tostring(targetUserId) .. ":" .. tostring(effectId)
      epochLabel = "FollowFx:" .. tostring(targetUserId)
    else
      nextWorldFxSeq = nextWorldFxSeq + 1
      dockKey = "wfx:" .. tostring(nextWorldFxSeq)
      epochLabel = "WorldFx:" .. tostring(nextWorldFxSeq)
    end
    local rec = {
      dock = dockName,
      key = dockKey,
      unit = created,
      targetUserId = targetUserId,
      targetUnit = targetUnit,
      targetHadParent = (targetUnit ~= nil and safe_get(targetUnit, "Parent") ~= nil),
      follow = followSpec,
      fxTag = fxTag,
      eventGate = opts and opts.eventGate or nil,
      disposed = false,
    }
    local mounted = ctx.mount_dock(dockName, dockKey, epochLabel, function(epoch)
      epoch.on_cleanup(function()
        release_managed_effect(rec)
      end)
    end)
    if not mounted then
      dispose_effect_unit(created)
      return nil
    end
    managedEffects[created] = rec
    if isFollowed then
      followedByKey[dockKey] = rec
    end
    return created
  end

  function fx.play_sound_3d(unit, audioId, x, y, z, volume, speed, opts)
    if ctx.hostDisposed or not vec3New then
      return nil
    end
    if unit ~= nil then
      if unit.Stop then
        pcall(unit.Stop, unit)
      end
      if unit.SetPosition then
        pcall(unit.SetPosition, unit, vec3New(x, y, z))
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
      return unit
    end
    if not audioId or audioId == "" then
      return nil
    end
    local trackManaged = type(opts) == "table"
    local play3dFn = trackManaged and SoundService and safe_get(SoundService, "Play3D") or nil
    if type(play3dFn) == "function" then
      local okPos, pos = pcall(vec3New, x, y, z)
      if not okPos or pos == nil then
        return nil
      end
      local vol = volume ~= nil and volume or 100
      local spd = clamp_service_speed(speed)
      local okPlay, created = pcall(play3dFn, SoundService, audioId, pos, -1.0, vol, spd, false)
      if not okPlay or not created then
        return nil
      end
      local setFadeFn = safe_get(created, "SetFadeDistance")
      if type(setFadeFn) == "function" then
        pcall(setFadeFn, created, fxFadeDist)
      end
      local rec = register_managed_sound(created, opts)
      rec.playAttempted = true
      return created
    end
    if not World or not World.CreateUnit then
      return nil
    end
    local ok, created = pcall(World.CreateUnit, World, "SoundUnit", {
      SoundId = audioId,
      SoundType = "3D",
      Volume = volume,
      Looped = false,
      Duration = -1.0,
      FadeDistance = fxFadeDist,
      Playing = false,
    })
    if not ok or not created then
      return nil
    end
    local setPosFn = safe_get(created, "SetPosition")
    if type(setPosFn) == "function" then
      local okPos, pos = pcall(vec3New, x, y, z)
      if okPos and pos ~= nil then
        pcall(setPosFn, created, pos)
      end
    end
    return start_fresh_sound(created, speed, opts, trackManaged)
  end

  function fx.spawn_sound_2d(audioId, volume, speed, opts)
    if ctx.hostDisposed or not audioId or audioId == "" then
      return nil
    end
    local play2dFn = SoundService and safe_get(SoundService, "Play2D") or nil
    if type(play2dFn) == "function" then
      local vol = volume ~= nil and volume or 100
      local spd = clamp_service_speed(speed)
      local ok, unit = pcall(play2dFn, SoundService, audioId, vol, spd, false, false, -1.0)
      if not ok or not unit then
        return nil
      end
      local rec = register_managed_sound(unit, opts)
      rec.playAttempted = true
      return unit
    end
    if not World or not World.CreateUnit then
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
    return start_fresh_sound(unit, speed, opts, true)
  end

  function fx.stop_sound(unit)
    if unit == nil then
      return
    end
    local rec = managedSounds[unit]
    if rec ~= nil then
      detach_sound(rec)
      rec.stopped = true
    end
    local stopFn = safe_get(unit, "Stop")
    if type(stopFn) == "function" then
      pcall(stopFn, unit)
    end
  end

  function fx.set_sound_volume(unit, volume)
    if unit == nil then
      return false
    end
    local setVolumeFn = safe_get(unit, "SetVolume")
    if type(setVolumeFn) == "function" then
      local ok, res = pcall(setVolumeFn, unit, volume)
      if ok and res ~= false then
        return true
      end
    end
    return pcall(write_vol_prop, unit, volume) == true
  end

  function fx.play_local_sound(audioId, volume, speed)
    if not SoundService or not audioId or audioId == "" then
      return false
    end
    local playFn = safe_get(SoundService, "PlayLocalSound")
    if type(playFn) ~= "function" then
      return false
    end
    local vol = volume ~= nil and volume or 100
    local spd = clamp_service_speed(speed)
    local ok, res = pcall(playFn, SoundService, audioId, vol, spd)
    return ok == true and res ~= false
  end

  function fx.shake_camera(shakeType, maxAmplitude, shakeTime, shakeCurve)
    if not CameraService or not CameraService.ShakeCamera then
      return false
    end
    local lp = resolve_local_player()
    if not lp then
      return false
    end
    local shakeEnumTbl = safe_get(enumsLib, "CameraShakeType")
    local curveEnumTbl = safe_get(enumsLib, "ShakeCurveType")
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

  function fx.set_effect_visible(unit, visible)
    if unit == nil then
      return false
    end
    return safe_set(unit, "Visible", visible == true)
  end

  function fx.is_unit_alive(unit)
    if not unit then
      return false
    end
    local rec = managedEffects[unit]
    if rec ~= nil then
      if rec.disposed then
        return false
      end
      if not is_effect_unit_alive(unit) then
        drop_managed_effect(rec)
        return false
      end
      if rec.dock == "followed_fx" and rec.targetUserId ~= nil then
        local curTarget = worldBridge and worldBridge.get_target_unit and worldBridge.get_target_unit(rec.targetUserId) or nil
        if rec.targetUnit == nil and curTarget ~= nil
          and bind_effect_to_target(unit, curTarget, rec.follow, vec3New, enumsLib)
        then
          rec.targetUnit = curTarget
          rec.targetHadParent = safe_get(curTarget, "Parent") ~= nil
        end
        if rec.targetUnit ~= nil and curTarget ~= rec.targetUnit then
          drop_managed_effect(rec)
          return false
        end
        if rec.targetUnit ~= nil and not is_target_unit_alive(rec.targetUnit, rec.targetHadParent) then
          drop_managed_effect(rec)
          return false
        end
        local gate = rec.eventGate or ctx.eventGate
        if gate ~= nil and gate.resolve_state_flags then
          local attrs = worldBridge and worldBridge.get_target_attrs and worldBridge.get_target_attrs(rec.targetUserId, rec.targetUnit) or nil
          local tNow = worldBridge and worldBridge.get_server_time and worldBridge.get_server_time() or 0.0
          local flags = gate.resolve_state_flags(rec.targetUserId, attrs, tNow, fxFlagScratch)
          if flags.dead or PresentationRules.is_followed_fx_purged(rec.fxTag, flags) then
            drop_managed_effect(rec)
            return false
          end
        else
          if worldBridge and worldBridge.is_target_dead and worldBridge.is_target_dead(rec.targetUserId, rec.targetUnit) then
            drop_managed_effect(rec)
            return false
          end
          if worldBridge and worldBridge.get_target_attrs then
            local attrs = worldBridge.get_target_attrs(rec.targetUserId, rec.targetUnit)
            if attrs ~= nil then
              local tNow = worldBridge.get_server_time and worldBridge.get_server_time() or 0.0
              local flags = PresentationRules.extract_state_flags(attrs, tNow, fxFlagScratch)
              if PresentationRules.is_followed_fx_purged(rec.fxTag, flags) then
                drop_managed_effect(rec)
                return false
              end
            end
          end
        end
      end
      return true
    end
    local ok, parent = pcall(read_parent, unit)
    return ok and parent ~= nil
  end

  function fx.destroy_unit(unit)
    if unit == nil then
      return
    end
    local soundRec = managedSounds[unit]
    if soundRec ~= nil then
      managedSounds[unit] = nil
      detach_sound(soundRec)
    end
    local rec = managedEffects[unit]
    if rec ~= nil then
      managedEffects[unit] = nil
      drop_managed_effect(rec)
      return
    end
    local destroyFn = safe_get(unit, "Destroy")
    if type(destroyFn) == "function" then
      pcall(destroyFn, unit)
    end
  end

  local function reset()
    local sounds = managedSounds
    managedSounds = {}
    for unit, rec in pairs(sounds) do
      detach_sound(rec)
      if not rec.stopped then
        rec.stopped = true
        local stopFn = safe_get(unit, "Stop")
        if type(stopFn) == "function" then
          pcall(stopFn, unit)
        end
      end
      local destroyFn = safe_get(unit, "Destroy")
      if type(destroyFn) == "function" then
        pcall(destroyFn, unit)
      end
    end
    userdataSpeedCache = { probed = false, prop = nil }
    metatableSpeedCache = { probed = false, prop = nil }
    managedEffects = {}
    followedByKey = {}
    invalidateScratch = {}
  end

  return fx, {
    reset = reset,
  }
end

return FxPort
