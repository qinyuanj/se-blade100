-- SeWorldAdapter 的 fx 端口私有实现：负责 3D/2D 音效、特效播放、镜头震动与单位存活性管理

local VisualAssets = require("client.ui_kit.api").VisualAssets
local Common = require("client.world_fx.se_adapter_common")

local read_parent = Common.read_parent
local write_pos_prop = Common.write_pos_prop
local write_effect_props = Common.write_effect_props
local write_vol_prop = Common.write_vol_prop
local write_speed_prop = Common.write_speed_prop
local write_playback_speed_prop = Common.write_playback_speed_prop
local safe_get = Common.safe_get
local resolve_enum_member = Common.resolve_enum_member

local SeFxPort = {}

function SeFxPort.create(ctx)
  local World = ctx.World
  local SoundService = ctx.SoundService
  local CameraService = ctx.CameraService
  local enumsLib = ctx.enumsLib
  local vec3New = ctx.vec3New
  local cframeNew = ctx.cframeNew
  local resolve_local_player = ctx.resolve_local_player
  local fxFadeDist = VisualAssets.FX_LIMITS.VIEW_DISTANCE

  local userdataSpeedCache = { probed = false, prop = nil }
  local metatableSpeedCache = { probed = false, prop = nil }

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

  local fx = {}

  function fx.play_effect(unit, effectId, x, y, z, duration)
    if ctx.hostDisposed or not vec3New then
      return nil
    end
    if unit ~= nil then
      local pos = vec3New(x, y, z)
      if unit.PivotTo and cframeNew then
        pcall(unit.PivotTo, unit, cframeNew(pos))
      else
        pcall(write_pos_prop, unit, pos)
      end
      pcall(write_effect_props, unit, duration)
      if unit.Restart then
        pcall(unit.Restart, unit)
      end
      return unit
    end
    if not World or not World.CreateUnit then
      return nil
    end
    local ok, created = pcall(World.CreateUnit, World, "EffectUnit", {
      EffectId = effectId,
      Position = vec3New(x, y, z),
      Duration = duration,
      ForceLoop = false,
      Visible = true,
      IsMute = true,
    })
    return ok and created or nil
  end

  function fx.play_sound_3d(unit, audioId, x, y, z, volume, speed)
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
    if created.SetPosition then
      pcall(created.SetPosition, created, vec3New(x, y, z))
    end
    if type(speed) == "number" then
      apply_sound_speed(created, speed)
    end
    if created.Play then
      pcall(created.Play, created)
    end
    return created
  end

  function fx.spawn_sound_2d(audioId, volume, speed)
    if ctx.hostDisposed or not World or not World.CreateUnit or not audioId or audioId == "" then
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

  function fx.stop_sound(unit)
    if unit and unit.Stop then
      pcall(unit.Stop, unit)
    end
  end

  function fx.play_local_sound(audioId, volume, speed)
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

  function fx.is_unit_alive(unit)
    if not unit then
      return false
    end
    local ok, parent = pcall(read_parent, unit)
    return ok and parent ~= nil
  end

  function fx.destroy_unit(unit)
    if unit and unit.Destroy then
      pcall(unit.Destroy, unit)
    end
  end

  local function reset()
    userdataSpeedCache = { probed = false, prop = nil }
    metatableSpeedCache = { probed = false, prop = nil }
  end

  return fx, {
    reset = reset,
  }
end

return SeFxPort
