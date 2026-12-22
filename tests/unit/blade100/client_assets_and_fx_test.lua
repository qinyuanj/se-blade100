local Config = require("common.kernel.api").Config
local Protocol = require("common.protocol.api").Protocol
local VisualAssets = require("client.ui_kit.api").VisualAssets
local ClientInit = require("client.app.api").Bootstrap
local FxPlayer = require("client.world_fx.api").FxPlayer
local WorldAdapter = require("client.world_fx.api").WorldAdapter
local MemoryWorldFxAdapter = require("tests.support.memory_world_fx_adapter")

local function make_countable_signal(log, label, reentrantConnect)
  local listeners = {}
  local sig = {}
  function sig:Connect(fn)
    local entry = { fn = fn, active = true }
    listeners[#listeners + 1] = entry
    if log ~= nil then
      log[#log + 1] = "connect:" .. tostring(label)
    end
    if reentrantConnect then
      fn()
    end
    return {
      Disconnect = function()
        entry.active = false
      end,
    }
  end
  function sig:Fire(...)
    local snap = {}
    for i = 1, #listeners do
      snap[i] = listeners[i]
    end
    for i = 1, #snap do
      if snap[i].active then
        snap[i].fn(...)
      end
    end
  end
  function sig:count()
    local c = 0
    for i = 1, #listeners do
      if listeners[i].active then
        c = c + 1
      end
    end
    return c
  end
  return sig
end

local function make_vec3(x, y, z)
  return { x = x, y = y, z = z }
end

local function make_cframe(pos, dir, rot)
  local cf = { pos = pos, dir = dir, rot = rot }
  return setmetatable(cf, {
    __mul = function(a, b)
      return make_cframe(a.pos, a.dir, b.rot or a.rot)
    end,
  })
end

local function make_mock_client_env(envOpts)
  envOpts = envOpts or {}
  local now = 0.0
  local createdUnits = {}
  local soundEventLog = {}
  local playerList = {}

  local Vector3 = {
    New = function(x, y, z)
      if envOpts.onVec3New ~= nil then
        envOpts.onVec3New(x, y, z)
      end
      return make_vec3(x, y, z)
    end,
  }
  local CFrame = {
    New = function(v)
      return make_cframe(v, nil, nil)
    end,
    LookAlong = function(pos, dir, _up)
      return make_cframe(pos, dir, nil)
    end,
    FromEulerAnglesXYZ = function(rx, ry, rz)
      return make_cframe(nil, nil, { x = rx, y = ry, z = rz })
    end,
  }
  local Color3 = {
    FromRGB = function(r, g, b)
      return { r = r, g = g, b = b }
    end,
  }
  local Color = {
    New = function(r, g, b, a)
      return { r = r, g = g, b = b, a = a }
    end,
  }

  local World
  World = {
    GetServerTime = function()
      return now
    end,
    CreateUnit = function(_, unitType, props)
      local soundHook = nil
      if unitType == "SoundUnit" and props and props.SoundType == "2D" then
        if envOpts.failSound2d == true then
          return nil
        end
        if envOpts.onCreateSound2d ~= nil then
          soundHook = envOpts.onCreateSound2d(props, createdUnits)
          if soundHook == false then
            return nil
          end
        end
      elseif unitType == "SoundUnit" and props and props.SoundType == "3D" then
        if envOpts.failSound3d == true then
          return nil
        end
        if envOpts.onCreateSound3d ~= nil then
          soundHook = envOpts.onCreateSound3d(props, createdUnits)
          if soundHook == false then
            return nil
          end
        end
      end
      local raw = {
        unitType = unitType,
        props = props,
        Parent = World,
        writes = { Scale = 0, ModelColor1 = 0, ModelVisible = 0 },
        pivots = {},
        restarts = 0,
        plays = 0,
        stops = 0,
        positions = {},
        bindCalls = {},
        destroys = 0,
        destroyed = false,
        events = {},
        volumeHistory = {},
      }
      for k, v in pairs(props or {}) do
        raw[k] = v
      end
      if not (type(soundHook) == "table" and soundHook.noSignals) then
        local reentrantConnect = type(soundHook) == "table" and soundHook.reentrantConnect == true
        raw.Ended = make_countable_signal(raw.events, "Ended", reentrantConnect)
        raw.Stopped = make_countable_signal(raw.events, "Stopped", reentrantConnect)
      end
      local soundId = props and props.SoundId or nil
      if unitType == "SoundUnit" then
        soundEventLog[#soundEventLog + 1] = "create:" .. tostring(soundId)
      end
      local methods = {
        PivotTo = function(_, cf)
          raw.pivots[#raw.pivots + 1] = cf
        end,
        Restart = function()
          raw.restarts = raw.restarts + 1
        end,
        Play = function()
          raw.plays = raw.plays + 1
          raw.events[#raw.events + 1] = "play"
          if unitType == "SoundUnit" then
            soundEventLog[#soundEventLog + 1] = "play:" .. tostring(soundId)
          end
          if type(soundHook) == "table" then
            if soundHook.syncEnd then
              raw.Ended:Fire()
            elseif soundHook.syncStop then
              raw.Stopped:Fire()
            end
            if soundHook.playThrows then
              error(soundHook.playThrows == true and "simulated Play failure" or tostring(soundHook.playThrows))
            end
            if soundHook.playReturnsFalse then
              return false
            end
          end
        end,
        Stop = function()
          raw.stops = raw.stops + 1
          raw.events[#raw.events + 1] = "stop"
          if unitType == "SoundUnit" then
            soundEventLog[#soundEventLog + 1] = "stop:" .. tostring(soundId)
          end
        end,
        SetPosition = function(_, pos)
          raw.positions[#raw.positions + 1] = pos
        end,
        SetBindData = function(_, target, socket, offset, bindType)
          local bd = { target = target, socket = socket, offset = offset, bindType = bindType }
          raw.bindCalls[#raw.bindCalls + 1] = bd
          raw.EffectBindData = bd
        end,
        SetVolume = function(_, vol)
          raw.Volume = vol
          raw.volumeHistory[#raw.volumeHistory + 1] = vol
        end,
        Destroy = function()
          raw.destroys = raw.destroys + 1
          raw.destroyed = true
          raw.Parent = nil
          raw.events[#raw.events + 1] = "destroy"
          if unitType == "SoundUnit" then
            soundEventLog[#soundEventLog + 1] = "destroy:" .. tostring(soundId)
          end
        end,
        _raw = raw,
      }
      local denyVolumeProp = false
      if type(soundHook) == "table" and soundHook.noVolume then
        if soundHook.setVolumeThrows then
          methods.SetVolume = function()
            error("SetVolume unsupported")
          end
        else
          methods.SetVolume = nil
        end
        denyVolumeProp = true
      end
      if type(soundHook) == "table" and soundHook.noPlay then
        methods.Play = nil
      end
      local denySetPositionLookup = (type(soundHook) == "table" and soundHook.setPositionLookupThrows == true)
      if denySetPositionLookup then
        methods.SetPosition = nil
      end
      local unit = setmetatable(methods, {
        __index = function(_, k)
          if denySetPositionLookup and k == "SetPosition" then
            error("SetPosition lookup unsupported")
          end
          return raw[k]
        end,
        __newindex = function(_, k, v)
          if denyVolumeProp and k == "Volume" then
            error("Volume property unsupported")
          end
          if raw.writes[k] ~= nil then
            raw.writes[k] = raw.writes[k] + 1
          end
          raw[k] = v
        end,
      })
      createdUnits[#createdUnits + 1] = unit
      return unit
    end,
  }

  local Players = {
    LocalPlayer = nil,
    GetPlayers = function()
      return playerList
    end,
    GetPlayerByUserId = function(_, uid)
      for _, p in ipairs(playerList) do
        if p.UserId == uid then
          return p
        end
      end
      return nil
    end,
  }

  local gameObj = {
    GetService = function(_, name)
      if name == "World" then return World end
      if name == "Players" then return Players end
      return nil
    end,
  }

  local env = {
    game = gameObj,
    Vector3 = Vector3,
    CFrame = CFrame,
    Color3 = Color3,
    Color = Color,
  }

  return env, {
    set_time = function(t) now = t end,
    set_players = function(list)
      playerList = list
      Players.LocalPlayer = list[1]
    end,
    get_units = function() return createdUnits end,
    get_sound_event_log = function() return soundEventLog end,
  }
end

local function start_multi_kill_client(clientOpts)
  local env, driver = make_mock_client_env(clientOpts)
  local localSounds = {}
  local shakes = {}
  local soundService = clientOpts and clientOpts.soundService or {
    PlayLocalSound = function(_, audioId, volume, speed)
      if clientOpts and clientOpts.onPlayLocalSound ~= nil then
        local hookRes = clientOpts.onPlayLocalSound(audioId, volume, speed)
        if hookRes == false then
          return false
        end
      end
      localSounds[#localSounds + 1] = { audioId = audioId, volume = volume, speed = speed }
    end,
  }
  local cameraService = {
    ShakeCamera = function(_, player, shakeType, amplitude, duration, curve)
      shakes[#shakes + 1] = {
        userId = player and player.UserId or nil,
        shakeType = shakeType,
        amplitude = amplitude,
        duration = duration,
        curve = curve,
      }
    end,
  }
  local getService = env.game.GetService
  env.game.GetService = function(self, name)
    if name == "SoundService" then return soundService end
    if name == "CameraService" then return cameraService end
    return getService(self, name)
  end
  local localAttrs = {}
  local getLocalPos = (clientOpts and clientOpts.getLocalPosition)
    or function() return make_vec3(0, 2, 0) end
  driver.set_players({
    {
      UserId = "local",
      Character = {
        GetPosition = getLocalPos,
        GetAttribute = function(_, key) return localAttrs[key] end,
      },
    },
  })

  local onStateCb, onFxCb
  local frameCb = nil
  ClientInit.start({
    env = env,
    disableCoreGui = function() end,
    bindRemoteEvents = function(onState, onFx) onStateCb, onFxCb = onState, onFx end,
    bindFrameUpdate = function(fn) frameCb = fn end,
  })

  return {
    emit_state = function(payload) onStateCb(payload) end,
    localSounds = localSounds,
    shakes = shakes,
    units = driver.get_units(),
    soundEventLog = driver.get_sound_event_log(),
    at = function(now)
      driver.set_time(now)
      frameCb()
    end,
    emit_events = function(events)
      onFxCb({ events = events })
    end,
    emit_kill = function(count, opts)
      local event = {
        type = "player_kill",
        killerId = "local",
        victimId = "victim" .. tostring(count),
        isMutualKill = false,
        multiKillCount = count,
        suppressMultiKillPresentation = false,
        x = 3.0,
        y = 2.0,
        z = 0.0,
      }
      for key, value in pairs(opts or {}) do
        event[key] = value
      end
      onFxCb({ events = { event } })
    end,
    set_local_state = function(state)
      localAttrs[Config.ATTRS.STATE] = state
    end,
    set_local_life = function(lifeId)
      localAttrs[Config.ATTRS.LIFE_ID] = lifeId
    end,
    set_local_attr = function(key, value)
      localAttrs[key] = value
    end,
  }
end

local function new_sound_units(units, firstIndex)
  local result = {}
  for i = firstIndex, #units do
    local unit = units[i]
    if unit._raw.unitType == "SoundUnit" then
      result[#result + 1] = unit
    end
  end
  return result
end

local function new_2d_sound_units(units, firstIndex)
  local result = {}
  for i = firstIndex, #units do
    local unit = units[i]
    if unit._raw.unitType == "SoundUnit" and unit._raw.props.SoundType == "2D" then
      result[#result + 1] = unit
    end
  end
  return result
end

local function count_2d_sound_id(units, audioId)
  local count = 0
  for i = 1, #units do
    local raw = units[i]._raw
    if raw.unitType == "SoundUnit" and raw.props.SoundType == "2D" and raw.props.SoundId == audioId then
      count = count + 1
    end
  end
  return count
end

describe("blade100 dynamic assets & P0 FxPlayer", function()
  after_each(function()
    ClientInit.Destroy()
  end)

  it("客户端刀阵使用根部锚点与欧拉偏置且稳态帧零重复写入 Scale/ModelColor1", function()
    local env, driver = make_mock_client_env()
    local attrs = {
      B_State = Config.PLAYER_STATE.ALIVE,
      B_AnchorTime = 0.0,
      B_AnchorTheta = 0.0,
      B_Omega = math.rad(90),
      B_Count = 1,
      B_Len = 3.5,
      B_Level = 1,
      B_Mask = 1,
      B_HeldItem = "Snowball",
    }
    local char = {
      GetPosition = function() return make_vec3(0, 2, 0) end,
      GetAttribute = function(_, k) return attrs[k] end,
      EnableFresnelEffect = function() end,
    }
    driver.set_players({ { UserId = "p1", Character = char } })

    local frameCb = nil
    ClientInit.start({
      env = env,
      disableCoreGui = function() end,
      bindRemoteEvents = function() end,
      bindFrameUpdate = function(fn) frameCb = fn end,
    })

    driver.set_time(0.0)
    frameCb()
    local units = driver.get_units()
    assert.are.equal(2, #units)
    local blade = units[1]
    local held = units[2]

    assert.are.equal("official://mesh/57363", blade._raw.props.RenderMeshId)
    assert.are.equal("official://skin/57363_0", blade._raw.props.SkinId)
    assert.are.equal(1, blade._raw.writes.Scale)
    assert.are.equal(1, blade._raw.writes.ModelColor1)
    assert.is_near(0.35, blade._raw.Scale.x, 1e-6)
    assert.is_near(3.5 / 7.0, blade._raw.Scale.y, 1e-6)
    assert.is_near(0.25, blade._raw.Scale.z, 1e-6)
    local p1 = blade._raw.pivots[1]
    assert.is_near(Config.BODY_RADIUS, p1.pos.x, 1e-6)
    assert.is_near(3.0, p1.pos.y, 1e-6)
    assert.is_near(math.pi / 2, p1.rot.x, 1e-6)
    assert.is_near(math.pi / 2, p1.rot.z, 1e-6)

    assert.are.equal("official://mesh/40246", held._raw.props.RenderMeshId)
    assert.are.equal("official://skin/40246_0", held._raw.props.SkinId)
    assert.are.equal(0, held._raw.writes.Scale)

    for i = 1, 5 do
      driver.set_time(i * 0.05)
      frameCb()
    end
    assert.are.equal(1, blade._raw.writes.Scale)
    assert.are.equal(1, blade._raw.writes.ModelColor1)
    assert.are.equal(6, #blade._raw.pivots)

    attrs.B_Level = 16
    attrs.B_Len = 7.0
    driver.set_time(0.5)
    frameCb()
    assert.are.equal(2, blade._raw.writes.Scale)
    assert.are.equal(2, blade._raw.writes.ModelColor1)
    assert.is_near(1.0, blade._raw.Scale.y, 1e-6)
    assert.is_near(0.25 * 1.50, blade._raw.Scale.z, 1e-6)
  end)

  it("FxPlayer 完成 P0 全部 5A 资产路由、60m 视距剔除、碰刀限流与对象池上限", function()
    local worldFx = MemoryWorldFxAdapter.new({
      start_time = 1.0,
      local_pos = { x = 0.0, y = 2.0, z = 0.0 },
    })
    local createdFx = worldFx:get_created_effects()
    local createdSfx = worldFx:get_created_sounds_3d()
    local replayedSfx = worldFx:get_replayed_sounds_3d()
    local destroyedUnits = worldFx:get_destroyed_units()

    local fxPlayer = FxPlayer.new(worldFx)

    fxPlayer:handle_event({ type = "ice_break", x = 80.0, y = 2.0, z = 0.0 })
    assert.are.equal(0, #createdFx)
    assert.are.equal(0, #createdSfx)

    fxPlayer:handle_event({ type = "ice_break", x = 10.0, y = 2.0, z = 0.0 })
    fxPlayer:handle_event({ type = "blade_break", x = 12.0, z = 0.0 })
    fxPlayer:handle_event({ type = "player_kill", x = 5.0, y = 2.0, z = 5.0, isMutualKill = false })
    fxPlayer:handle_event({ type = "player_kill", x = 6.0, y = 2.0, z = 5.0, isMutualKill = true })
    fxPlayer:handle_event({ type = "held_item_used", itemId = "Snowball", x = 4.0, z = 0.0 })
    fxPlayer:handle_event({ type = "control_applied", controlKind = "slow", targetId = "enemy_1", x = 14.0, y = 2.0, z = 0.0 })
    fxPlayer:handle_event({ type = "held_item_used", itemId = "Flashbang", x = 4.0, z = 0.0 })
    fxPlayer:handle_event({
      type = "held_item_used", itemId = "Teleport",
      fromX = 1.0, fromZ = 1.0, toX = 11.0, toY = 2.0, toZ = 1.0,
    })
    fxPlayer:handle_event({ type = "held_item_used", itemId = "Potion", x = 2.0, z = 2.0 })

    local fxIds = {}
    for _, u in ipairs(createdFx) do fxIds[u.effectId] = true end
    local sfxIds = {}
    for _, u in ipairs(createdSfx) do sfxIds[u.audioId] = true end

    assert.is_true(fxIds["official://effect/320"])
    assert.is_true(fxIds["official://effect/3000"])
    assert.is_true(fxIds["official://effect/2032"])
    assert.is_true(fxIds["official://effect/2073"])
    assert.is_true(fxIds["official://effect/1228"])
    assert.is_true(fxIds["official://effect/2264"])
    assert.is_true(fxIds["official://effect/2421"])
    assert.is_true(fxIds["official://effect/4191"])
    assert.is_true(fxIds["official://effect/3292"])

    assert.is_true(sfxIds["official://audio/4876"])
    assert.is_true(sfxIds["official://audio/14850"])
    assert.is_true(sfxIds["official://audio/5331"])
    assert.is_true(sfxIds["official://audio/10744"])
    assert.is_true(sfxIds["official://audio/10774"])
    assert.is_true(sfxIds["official://audio/14828"])
    assert.is_true(sfxIds["official://audio/14855"])

    local fxBefore = #createdFx
    local sfxBefore = #createdSfx
    worldFx:set_time(2.0)
    fxPlayer:begin_frame(2.0)
    for i = 1, 5 do
      fxPlayer:handle_event({ type = "blade_clash", playerA = "p" .. i, playerB = "q" .. i, x = i, z = 0 })
    end
    assert.are.equal(fxBefore + 2, #createdFx)
    assert.are.equal(sfxBefore + 1, #createdSfx)

    worldFx:set_time(2.05)
    fxPlayer:begin_frame(2.05)
    fxPlayer:handle_event({ type = "blade_clash", playerA = "p1", playerB = "q1", x = 1, z = 0 })
    assert.are.equal(fxBefore + 2, #createdFx)
    assert.are.equal(sfxBefore + 1, #createdSfx)

    for step = 1, 12 do
      local t = 3.0 + step * 0.04
      worldFx:set_time(t)
      fxPlayer:begin_frame(t)
      fxPlayer:handle_event({ type = "blade_clash", playerA = "a" .. step, playerB = "b" .. step, x = 2, z = 0 })
      fxPlayer:handle_event({ type = "blade_clash", playerA = "c" .. step, playerB = "d" .. step, x = 3, z = 0 })
    end
    local clashSfxCreated = 0
    for _, u in ipairs(createdSfx) do
      if u.audioId == "official://audio/4880" then clashSfxCreated = clashSfxCreated + 1 end
    end
    assert.are.equal(16, #fxPlayer.clashEffectPool)
    assert.are.equal(4, clashSfxCreated)
    assert.is_true(#replayedSfx > 0)

    worldFx:set_time(5.0)
    fxPlayer:begin_frame(5.0)
    assert.are.equal(0, #fxPlayer.clashEffectPool)
    for _, u in ipairs(createdFx) do
      assert.is_true(u.destroyed, "所有已到期 EffectUnit 须在 step 确定性销毁")
    end

    local totalUnits = #createdFx + #createdSfx
    fxPlayer:destroy()
    assert.are.equal(totalUnits, #destroyedUnits)
  end)

  it("WorldAdapter 统一承载 SE 引擎 EffectUnit/SoundUnit/震屏宿主契约并挂载到 ClientInit", function()
    local env, driver = make_mock_client_env()
    local localSounds = {}
    local shakes = {}
    local soundService = {
      PlayLocalSound = function(_, audioId, volume, speed)
        localSounds[#localSounds + 1] = { audioId = audioId, volume = volume, speed = speed }
      end,
    }
    local cameraService = {
      ShakeCamera = function(_, lp, shakeType, amplitude, duration, curve)
        shakes[#shakes + 1] = {
          player = lp,
          shakeType = shakeType,
          amplitude = amplitude,
          duration = duration,
          curve = curve,
        }
      end,
    }
    local origGetService = env.game.GetService
    env.game.GetService = function(g, name)
      if name == "SoundService" then return soundService end
      if name == "CameraService" then return cameraService end
      return origGetService(g, name)
    end
    env.Enums = {
      CameraShakeType = { UP_AND_DOWN = "ENUM_UP_DOWN", ROTATE = "ENUM_ROTATE" },
      ShakeCurveType = { NOISE = "ENUM_NOISE", SINE = "ENUM_SINE" },
    }

    local char = {
      GetPosition = function() return make_vec3(0, 2, 0) end,
      GetAttribute = function() return nil end,
    }
    local otherChar = {
      GetPosition = function() return make_vec3(9, 2, -4) end,
      GetAttribute = function() return nil end,
    }
    driver.set_players({
      { UserId = "p1", Character = char },
      { UserId = "p2", Character = otherChar },
    })
    driver.set_time(12.5)

    local adapter = WorldAdapter.new({ env = env, isStudio = false })
    assert.are.equal("p1", adapter.world.get_local_user_id())
    assert.are.equal(12.5, adapter.world.get_server_time())
    local ox, oy, oz = adapter.world.get_player_position("p2")
    assert.are.equal(9, ox)
    assert.are.equal(2, oy)
    assert.are.equal(-4, oz)

    local effUnit = adapter.fx.play_effect("official://effect/320", 1, 2, 3)
    assert.is_not_nil(effUnit)
    assert.is_true(adapter.fx.is_unit_alive(effUnit))
    assert.are.equal(-1.0, effUnit._raw.props.Duration)

    local sfx3d = adapter.fx.play_sound_3d(nil, "official://audio/4876", 1, 2, 3, 85, 0.9)
    assert.is_not_nil(sfx3d)
    assert.is_true(adapter.fx.is_unit_alive(sfx3d))
    assert.are.equal(1, sfx3d._raw.plays)
    assert.is_near(0.9, sfx3d._raw.Speed, 1e-6)
    adapter.fx.play_sound_3d(sfx3d, "official://audio/4876", 2, 3, 4, 70, 0.8)
    assert.are.equal(1, sfx3d._raw.stops)
    assert.are.equal(2, sfx3d._raw.plays)
    assert.are.equal(70, sfx3d._raw.Volume)
    assert.is_near(0.8, sfx3d._raw.Speed, 1e-6)

    local playbackOnlyRaw = { Parent = env.game:GetService("World"), plays = 0, stops = 0, positions = {} }
    local playbackOnlyUnit = setmetatable({
      Play = function() playbackOnlyRaw.plays = playbackOnlyRaw.plays + 1 end,
      Stop = function() playbackOnlyRaw.stops = playbackOnlyRaw.stops + 1 end,
      SetPosition = function(_, p) playbackOnlyRaw.positions[#playbackOnlyRaw.positions + 1] = p end,
      SetVolume = function(_, v) playbackOnlyRaw.Volume = v end,
    }, {
      __index = playbackOnlyRaw,
      __newindex = function(_, k, v)
        if k == "Speed" then
          error("unsupported Speed property")
        end
        playbackOnlyRaw[k] = v
      end,
    })
    local freshAdapter = WorldAdapter.new({ env = env, isStudio = false })
    freshAdapter.fx.play_sound_3d(playbackOnlyUnit, "official://audio/4876", 1, 2, 3, 60, 0.75)
    assert.is_near(0.75, playbackOnlyRaw.PlaybackSpeed, 1e-6)
    freshAdapter.destroy()

    local sfx2d = adapter.fx.spawn_sound_2d("official://audio/7531", 100, 1.0)
    assert.is_not_nil(sfx2d)
    assert.are.equal("2D", sfx2d._raw.props.SoundType)
    assert.are.equal(1, sfx2d._raw.plays)
    assert.is_true(adapter.fx.set_sound_volume(sfx2d, 37))
    assert.are.equal(37, sfx2d._raw.Volume)
    local volumeOnlyUnit = { Volume = 80 }
    assert.is_true(adapter.fx.set_sound_volume(volumeOnlyUnit, 20))
    assert.are.equal(20, volumeOnlyUnit.Volume)
    local falseSetVolumeUnit = { Volume = 0, SetVolume = function() return false end }
    assert.is_true(adapter.fx.set_sound_volume(falseSetVolumeUnit, 30), "SetVolume 返回 false 须回退属性写入")
    assert.are.equal(30, falseSetVolumeUnit.Volume)
    local throwSetVolumeUnit = { Volume = 0, SetVolume = function() error("SetVolume unsupported") end }
    assert.is_true(adapter.fx.set_sound_volume(throwSetVolumeUnit, 25), "SetVolume 抛错须回退属性写入")
    assert.are.equal(25, throwSetVolumeUnit.Volume)
    adapter.fx.stop_sound(sfx2d)
    assert.are.equal(1, sfx2d._raw.stops)

    assert.is_true(adapter.fx.play_local_sound("official://audio/5331", 80, 1.5))
    assert.are.equal(1, #localSounds)
    assert.are.equal("official://audio/5331", localSounds[1].audioId)
    assert.are.equal(80, localSounds[1].volume)
    assert.are.equal(1.0, localSounds[1].speed)

    assert.is_true(adapter.fx.shake_camera("ROTATE", 0.5, 0.14, "NOISE"))
    assert.are.equal(1, #shakes)
    assert.are.equal("p1", shakes[1].player.UserId)
    assert.are.equal("ENUM_ROTATE", shakes[1].shakeType)
    assert.are.equal("ENUM_NOISE", shakes[1].curve)

    adapter.fx.destroy_unit(effUnit)
    adapter.fx.destroy_unit(sfx3d)
    adapter.fx.destroy_unit(sfx2d)
    assert.is_true(effUnit._raw.destroyed)
    assert.is_true(sfx3d._raw.destroyed)
    assert.is_true(sfx2d._raw.destroyed)
    adapter.destroy()

    local env2, driver2 = make_mock_client_env()
    driver2.set_players({ { UserId = "p1", Character = char } })
    local onFxCb = nil
    ClientInit.start({
      env = env2,
      disableCoreGui = function() end,
      bindFrameUpdate = function() end,
      bindRemoteEvents = function(_, onFx) onFxCb = onFx end,
    })

    onFxCb({ events = { { type = "ice_break", x = 3.0, y = 2.0, z = 4.0 } } })
    local units = driver2.get_units()
    assert.are.equal(2, #units)
    local eff, sfx = units[1], units[2]
    assert.are.equal("EffectUnit", eff._raw.unitType)
    assert.are.equal("official://effect/320", eff._raw.props.EffectId)
    assert.is_false(eff._raw.props.ForceLoop)
    assert.is_true(eff._raw.props.IsMute)
    assert.are.equal(-1.0, eff._raw.props.Duration)

    assert.are.equal("SoundUnit", sfx._raw.unitType)
    assert.are.equal("official://audio/4876", sfx._raw.props.SoundId)
    assert.are.equal("3D", sfx._raw.props.SoundType)
    assert.is_false(sfx._raw.props.Looped)
    assert.are.equal(-1.0, sfx._raw.props.Duration)
    assert.are.equal(90, sfx._raw.props.Volume)
    assert.are.equal(1, sfx._raw.plays)

    eff._raw.Parent = nil
    onFxCb({ events = { { type = "ice_break", x = 5.0, y = 2.0, z = 6.0 } } })
    assert.are.equal(4, #units)
    assert.are.equal("EffectUnit", units[3]._raw.unitType)
    assert.are.equal("SoundUnit", units[4]._raw.unitType)

    ClientInit.Destroy()
    assert.is_true(units[3]._raw.destroyed)
    assert.is_true(sfx._raw.destroyed)
    assert.is_true(units[4]._raw.destroyed)

    local memAdapter = MemoryWorldFxAdapter.new({
      start_time = 20.0,
      local_user_id = "p1",
      local_pos = { x = 0.0, y = 2.0, z = 0.0 },
      snapshots = {},
    })
    local customOnFx = nil
    ClientInit.start({
      clientHost = memAdapter,
      disableCoreGui = function() end,
      bindFrameUpdate = function() end,
      bindRemoteEvents = function(_, onFx) customOnFx = onFx end,
      bindUseItem = function() end,
    })
    customOnFx({ events = { { type = "ice_break", x = 2.0, y = 2.0, z = 3.0 } } })
    assert.are.equal(1, #memAdapter:get_created_effects())
    assert.are.equal("official://effect/320", memAdapter:get_created_effects()[1].effectId)
    assert.are.equal(1, #memAdapter:get_created_sounds_3d())
    ClientInit.Destroy()
    assert.are.equal(2, #memAdapter:get_destroyed_units())
  end)

  it("2D SoundUnit 完成回调在 Play 前绑定 Ended/Stopped，单次触发且停止销毁与端口 reset 全部断连", function()
    local env = make_mock_client_env()
    local adapter = WorldAdapter.new({ env = env, isStudio = false })
    local completed = 0
    local completedArg = nil
    local first = adapter.fx.spawn_sound_2d("official://audio/7531", 100, 1.0, {
      onComplete = function(arg)
        completed = completed + 1
        completedArg = arg
      end,
      onCompleteArg = "token-1",
    })
    assert.is_not_nil(first)
    assert.are.equal(1, first._raw.Ended:count())
    assert.are.equal(1, first._raw.Stopped:count())
    local playIndex, endedIndex, stoppedIndex
    for i = 1, #first._raw.events do
      local ev = first._raw.events[i]
      if ev == "play" then playIndex = i
      elseif ev == "connect:Ended" then endedIndex = i
      elseif ev == "connect:Stopped" then stoppedIndex = i end
    end
    assert.is_true(endedIndex < playIndex, "Ended 须在 Play 前绑定")
    assert.is_true(stoppedIndex < playIndex, "Stopped 须在 Play 前绑定")
    first._raw.Ended:Fire()
    assert.are.equal(1, completed)
    assert.are.equal("token-1", completedArg, "onComplete 须收到端口透传的完成参数")
    assert.are.equal(0, first._raw.Ended:count())
    assert.are.equal(0, first._raw.Stopped:count())
    first._raw.Stopped:Fire()
    assert.are.equal(1, completed, "Ended 后 Stopped 不得重复回调")

    local stopped = adapter.fx.spawn_sound_2d("official://audio/7531", 100, 1.0, {
      onComplete = function() completed = completed + 1 end,
    })
    adapter.fx.stop_sound(stopped)
    assert.are.equal(0, stopped._raw.Ended:count())
    assert.are.equal(0, stopped._raw.Stopped:count())
    stopped._raw.Stopped:Fire()
    assert.are.equal(1, completed, "stop_sound 断连后不得回调")

    local destroyed = adapter.fx.spawn_sound_2d("official://audio/7532", 100, 1.0, {
      onComplete = function() completed = completed + 1 end,
    })
    adapter.fx.destroy_unit(destroyed)
    assert.are.equal(0, destroyed._raw.Ended:count())
    assert.are.equal(0, destroyed._raw.Stopped:count())
    destroyed._raw.Ended:Fire()
    assert.are.equal(1, completed, "destroy_unit 断连后不得回调")

    local resetUnit = adapter.fx.spawn_sound_2d("official://audio/7533", 100, 1.0, {
      onComplete = function() completed = completed + 1 end,
    })
    local endedThenReset = adapter.fx.spawn_sound_2d("official://audio/7531", 100, 1.0, {
      onComplete = function() completed = completed + 1 end,
    })
    endedThenReset._raw.Ended:Fire()
    assert.are.equal(2, completed)
    assert.are.equal(0, endedThenReset._raw.Ended:count())
    assert.is_false(endedThenReset._raw.destroyed)
    assert.are.equal(1, resetUnit._raw.Ended:count())
    adapter.destroy()
    assert.are.equal(1, resetUnit._raw.stops, "端口 reset 须停止残留 2D 声道")
    assert.is_true(resetUnit._raw.destroyed, "端口 reset 须销毁残留 2D 声道")
    assert.are.equal(1, resetUnit._raw.destroys)
    assert.are.equal(1, endedThenReset._raw.stops, "已完成断连但未销毁的 2D 声道在 reset 时也须停止")
    assert.is_true(endedThenReset._raw.destroyed, "已完成断连但未销毁的 2D 声道在 reset 时须销毁")
    assert.are.equal(1, endedThenReset._raw.destroys)
    assert.are.equal(1, destroyed._raw.destroys, "已通过 destroy_unit 释放的声道在 reset 时不得二次销毁")
    assert.are.equal(0, resetUnit._raw.Ended:count())
    assert.are.equal(0, resetUnit._raw.Stopped:count())
    resetUnit._raw.Ended:Fire()
    assert.are.equal(2, completed, "端口 reset 断连后不得回调")

    -- onCompleteArg 精确契约：false 保留、省略时零实参、settle/detach 释放引用
    local envArg, driverArg = make_mock_client_env({
      onCreateSound2d = function(props)
        if props.SoundId == "official://audio/play-throws" then
          return { playThrows = true }
        elseif props.SoundId == "official://audio/play-false" then
          return { playReturnsFalse = true }
        elseif props.SoundId == "official://audio/play-missing" then
          return { noPlay = true }
        elseif props.SoundId == "official://audio/play-sync-stop-false" then
          return { syncStop = true, playReturnsFalse = true }
        elseif props.SoundId == "official://audio/play-sync-stop-throws" then
          return { syncStop = true, playThrows = true }
        elseif props.SoundId == "official://audio/play-sync-end-ok" then
          return { syncEnd = true }
        end
        return nil
      end,
    })
    local localSoundCalls = 0
    local origGetServiceArg = envArg.game.GetService
    envArg.game.GetService = function(g, name)
      if name == "SoundService" then
        return {
          PlayLocalSound = function(_, audioId)
            localSoundCalls = localSoundCalls + 1
            if audioId == "official://audio/local-throws" then
              error("simulated PlayLocalSound failure")
            elseif audioId == "official://audio/local-false" then
              return false
            end
          end,
        }
      end
      return origGetServiceArg(g, name)
    end
    local adapterArg = WorldAdapter.new({ env = envArg, isStudio = false })
    local falseArgCount, falseArgVal = -1, "unset"
    local falseUnit = adapterArg.fx.spawn_sound_2d("official://audio/7531", 100, 1.0, {
      onComplete = function(...)
        falseArgCount = select("#", ...)
        falseArgVal = select(1, ...)
      end,
      onCompleteArg = false,
    })
    assert.is_not_nil(falseUnit)
    falseUnit._raw.Ended:Fire()
    assert.are.equal(1, falseArgCount, "onCompleteArg = false 须传 1 个实参")
    assert.are.equal(false, falseArgVal, "onCompleteArg = false 不得坍缩为 nil")

    local noArgCount = -1
    local noArgUnit = adapterArg.fx.spawn_sound_2d("official://audio/7532", 100, 1.0, {
      onComplete = function(...)
        noArgCount = select("#", ...)
      end,
    })
    assert.is_not_nil(noArgUnit)
    noArgUnit._raw.Ended:Fire()
    assert.are.equal(0, noArgCount, "未传 onCompleteArg 时须零实参调用 onComplete")

    local weakSettle = setmetatable({}, { __mode = "v" })
    local settledUnit
    do
      local argRef = { tag = "settle" }
      weakSettle.ref = argRef
      settledUnit = adapterArg.fx.spawn_sound_2d("official://audio/7533", 100, 1.0, {
        onComplete = function() end,
        onCompleteArg = argRef,
      })
    end
    settledUnit._raw.Ended:Fire()
    collectgarbage("collect")
    collectgarbage("collect")
    assert.is_nil(weakSettle.ref, "settle 后须释放存储的 onCompleteArg 引用")

    local weakDetach = setmetatable({}, { __mode = "v" })
    local detachedUnit
    do
      local argRef = { tag = "detach" }
      weakDetach.ref = argRef
      detachedUnit = adapterArg.fx.spawn_sound_2d("official://audio/7533", 100, 1.0, {
        onComplete = function() end,
        onCompleteArg = argRef,
      })
    end
    adapterArg.fx.stop_sound(detachedUnit)
    collectgarbage("collect")
    collectgarbage("collect")
    assert.is_nil(weakDetach.ref, "detach 后须释放存储的 onCompleteArg 引用")

    -- Play 失败语义：void 返回 nil 视为成功；pcall 抛错/返回 false/缺失 Play 均清理销毁并返回 nil
    local unitsBeforeFail = #driverArg.get_units()
    assert.is_nil(adapterArg.fx.spawn_sound_2d("official://audio/play-throws", 100, 1.0, { onComplete = function() end }))
    local threwUnit = driverArg.get_units()[unitsBeforeFail + 1]
    assert.is_true(threwUnit._raw.destroyed, "Play 抛错时须销毁新建 SoundUnit")
    assert.are.equal(0, threwUnit._raw.Ended:count(), "Play 抛错时须断连 Ended")
    assert.are.equal(0, threwUnit._raw.Stopped:count(), "Play 抛错时须断连 Stopped")

    assert.is_nil(adapterArg.fx.spawn_sound_2d("official://audio/play-false", 100, 1.0, { onComplete = function() end }))
    local falsePlayUnit = driverArg.get_units()[unitsBeforeFail + 2]
    assert.is_true(falsePlayUnit._raw.destroyed, "Play 返回 false 时须销毁新建 SoundUnit")
    assert.are.equal(0, falsePlayUnit._raw.Ended:count())

    assert.is_nil(adapterArg.fx.spawn_sound_2d("official://audio/play-missing", 100, 1.0, { onComplete = function() end }))
    local missingPlayUnit = driverArg.get_units()[unitsBeforeFail + 3]
    assert.is_true(missingPlayUnit._raw.destroyed, "缺少 Play 方法时须销毁新建 SoundUnit")
    assert.are.equal(0, missingPlayUnit._raw.Ended:count())

    -- Play 内同步触发 Stopped 后返回 false 或抛错时，不得透传 onComplete，且须断连并销毁
    local syncFailCalls = 0
    assert.is_nil(adapterArg.fx.spawn_sound_2d("official://audio/play-sync-stop-false", 100, 1.0, {
      onComplete = function() syncFailCalls = syncFailCalls + 1 end,
      onCompleteArg = "never",
    }))
    local syncFalseUnit = driverArg.get_units()[unitsBeforeFail + 4]
    assert.are.equal(0, syncFailCalls, "Play 同步触发 Stopped 后返回 false 不得调用 onComplete")
    assert.is_true(syncFalseUnit._raw.destroyed)
    assert.are.equal(0, syncFalseUnit._raw.Ended:count())
    assert.are.equal(0, syncFalseUnit._raw.Stopped:count())

    assert.is_nil(adapterArg.fx.spawn_sound_2d("official://audio/play-sync-stop-throws", 100, 1.0, {
      onComplete = function() syncFailCalls = syncFailCalls + 1 end,
      onCompleteArg = "never",
    }))
    local syncThrowsUnit = driverArg.get_units()[unitsBeforeFail + 5]
    assert.are.equal(0, syncFailCalls, "Play 同步触发 Stopped 后抛错不得调用 onComplete")
    assert.is_true(syncThrowsUnit._raw.destroyed)
    assert.are.equal(0, syncThrowsUnit._raw.Ended:count())
    assert.are.equal(0, syncThrowsUnit._raw.Stopped:count())

    local syncOkCount, syncOkArgCount, syncOkArg = 0, -1, "unset"
    local syncOkUnit = adapterArg.fx.spawn_sound_2d("official://audio/play-sync-end-ok", 100, 1.0, {
      onComplete = function(...)
        syncOkCount = syncOkCount + 1
        syncOkArgCount = select("#", ...)
        syncOkArg = select(1, ...)
      end,
      onCompleteArg = false,
    })
    assert.is_not_nil(syncOkUnit)
    assert.are.equal(1, syncOkCount, "Play 同步触发 Ended 且成功时须在返回前完成一次回调")
    assert.are.equal(1, syncOkArgCount)
    assert.are.equal(false, syncOkArg)
    syncOkUnit._raw.Stopped:Fire()
    assert.are.equal(1, syncOkCount, "同步成功后再次触发 Stopped 不得重复回调")

    -- play_local_sound 区分 void 成功（返回 nil）与 pcall 失败/显式 false
    assert.is_true(adapterArg.fx.play_local_sound("official://audio/5793", 100, 1.0), "void PlayLocalSound 成功须返回 true")
    assert.is_false(adapterArg.fx.play_local_sound("official://audio/local-throws", 100, 1.0), "PlayLocalSound 抛错须返回 false")
    assert.is_false(adapterArg.fx.play_local_sound("official://audio/local-false", 100, 1.0), "PlayLocalSound 返回 false 须返回 false")
    assert.are.equal(3, localSoundCalls)
    adapterArg.destroy()
  end)

  it("fresh 2D/受管 3D 在 Connect 同步重入回调时不得提前完成，Play 失败不透传且真实 Ended 仍完成一次", function()
    local env, driver = make_mock_client_env({
      onCreateSound2d = function(props)
        if props.SoundId == "official://audio/2d-reentrant-ok" then
          return { reentrantConnect = true }
        elseif props.SoundId == "official://audio/2d-reentrant-fail" then
          return { reentrantConnect = true, playReturnsFalse = true }
        end
        return nil
      end,
      onCreateSound3d = function(props)
        if props.SoundId == "official://audio/3d-reentrant-ok" then
          return { reentrantConnect = true }
        elseif props.SoundId == "official://audio/3d-reentrant-fail" then
          return { reentrantConnect = true, playReturnsFalse = true }
        end
        return nil
      end,
    })
    local adapter = WorldAdapter.new({ env = env, isStudio = false })

    local done2d, arg2d = 0, nil
    local ok2d = adapter.fx.spawn_sound_2d("official://audio/2d-reentrant-ok", 100, 1.0, {
      onComplete = function(arg)
        done2d = done2d + 1
        arg2d = arg
      end,
      onCompleteArg = "2d-token",
    })
    assert.is_not_nil(ok2d)
    assert.are.equal(1, ok2d._raw.plays)
    assert.are.equal(0, done2d, "Ended:Connect 同步重入不得在 Play 前完成新起播")
    assert.are.equal(1, ok2d._raw.Ended:count(), "Connect 重入不得消耗 Ended 订阅")
    assert.are.equal(1, ok2d._raw.Stopped:count())
    ok2d._raw.Ended:Fire()
    assert.are.equal(1, done2d, "真实 Ended 仍须完成一次")
    assert.are.equal("2d-token", arg2d)
    assert.are.equal(0, ok2d._raw.Ended:count())
    assert.are.equal(0, ok2d._raw.Stopped:count())

    local failDone2d = 0
    assert.is_nil(adapter.fx.spawn_sound_2d("official://audio/2d-reentrant-fail", 100, 1.0, {
      onComplete = function() failDone2d = failDone2d + 1 end,
      onCompleteArg = "never",
    }))
    local fail2d = driver.get_units()[#driver.get_units()]
    assert.are.equal(0, failDone2d, "Connect 重入回调不得在 Play 失败时透传完成")
    assert.is_true(fail2d._raw.destroyed)
    assert.are.equal(0, fail2d._raw.Ended:count())
    assert.are.equal(0, fail2d._raw.Stopped:count())
    fail2d._raw.Ended:Fire()
    assert.are.equal(0, failDone2d, "Play 失败后的迟到 Ended 不得回调")

    local done3d, arg3d = 0, nil
    local ok3d = adapter.fx.play_sound_3d(nil, "official://audio/3d-reentrant-ok", 1, 2, 3, 80, 1.0, {
      onComplete = function(arg)
        done3d = done3d + 1
        arg3d = arg
      end,
      onCompleteArg = "3d-token",
    })
    assert.is_not_nil(ok3d)
    assert.are.equal(1, ok3d._raw.plays)
    assert.are.equal(0, done3d, "受管 3D Connect 重入不得在 Play 前完成新起播")
    assert.are.equal(1, ok3d._raw.Ended:count(), "受管 3D Connect 重入不得消耗 Ended 订阅")
    assert.are.equal(1, ok3d._raw.Stopped:count())
    ok3d._raw.Ended:Fire()
    assert.are.equal(1, done3d, "受管 3D 真实 Ended 仍须完成一次")
    assert.are.equal("3d-token", arg3d)
    assert.are.equal(0, ok3d._raw.Ended:count())
    assert.are.equal(0, ok3d._raw.Stopped:count())

    local failDone3d = 0
    assert.is_nil(adapter.fx.play_sound_3d(nil, "official://audio/3d-reentrant-fail", 1, 2, 3, 80, 1.0, {
      onComplete = function() failDone3d = failDone3d + 1 end,
      onCompleteArg = "never",
    }))
    local fail3d = driver.get_units()[#driver.get_units()]
    assert.are.equal(0, failDone3d, "受管 3D Connect 重入回调不得在 Play 失败时透传完成")
    assert.is_true(fail3d._raw.destroyed)
    assert.are.equal(0, fail3d._raw.Ended:count())
    assert.are.equal(0, fail3d._raw.Stopped:count())
    fail3d._raw.Ended:Fire()
    assert.are.equal(0, failDone3d, "受管 3D Play 失败后的迟到 Ended 不得回调")
    adapter.destroy()
  end)

  it("事件分级与预算隔离：路人碰刀占满上限不挤占本地打击，NEARBY 满池拒绝 AMBIENT 抢占", function()
    local worldFx = MemoryWorldFxAdapter.new({
      start_time = 1.0,
      local_user_id = "local",
      local_pos = { x = 0.0, y = 2.0, z = 0.0 },
    })
    local createdFx = worldFx:get_created_effects()
    local localSounds = worldFx:get_local_sounds()

    local fxPlayer = FxPlayer.new(worldFx)

    for step = 1, 10 do
      local t = 1.0 + step * 0.04
      worldFx:set_time(t)
      fxPlayer:begin_frame(t)
      fxPlayer:handle_event({ type = "blade_clash", playerA = "b" .. step, playerB = "c" .. step, x = 4.0, z = 0.0 })
      fxPlayer:handle_event({ type = "blade_clash", playerA = "d" .. step, playerB = "e" .. step, x = 5.0, z = 0.0 })
      fxPlayer:handle_event({ type = "blade_clash", playerA = "f" .. step, playerB = "g" .. step, x = 6.0, z = 0.0 })
    end
    assert.are.equal(VisualAssets.FX_LIMITS.CLASH_EFFECT_POOL_MAX, #fxPlayer.clashEffectPool)

    local fxBeforeLocal = #createdFx
    local sfxBeforeLocal = #localSounds
    fxPlayer:handle_event({ type = "player_hit", attackerId = "local", victimId = "e1", damage = 15, maxHealth = 100, x = 3.0, z = 0.0 })
    fxPlayer:handle_event({ type = "player_hit", attackerId = "e2", victimId = "local", damage = 15, maxHealth = 100, x = 0.0, z = 0.0 })
    fxPlayer:handle_event({ type = "ice_hit", iceId = "ice1", attackerId = "local", x = 4.0, z = 0.0 })

    assert.are.equal(fxBeforeLocal + 3, #createdFx)
    assert.are.equal(3, #fxPlayer.localEffectPool)
    assert.are.equal(sfxBeforeLocal + 2, #localSounds)

    local vAdapter = MemoryWorldFxAdapter.new({
      start_time = 10.0,
      local_user_id = "local",
      local_pos = { x = 0.0, y = 2.0, z = 0.0 },
    })
    local vPlayer = FxPlayer.new(vAdapter)

    local function count_destroyed_effects(adapter)
      local n = 0
      for _, u in ipairs(adapter:get_destroyed_units()) do
        if u.kind == "effect" then
          n = n + 1
        end
      end
      return n
    end

    for i = 1, VisualAssets.FX_LIMITS.GENERAL_EFFECT_POOL_MAX do
      vAdapter:set_time(10.0 + i * 0.01)
      vPlayer:handle_event({ type = "ice_break", iceId = "ib" .. i, killerId = "other" .. i, x = 10.0, z = 0.0 })
    end
    assert.are.equal(VisualAssets.FX_LIMITS.GENERAL_EFFECT_POOL_MAX, #vPlayer.generalEffectPool)
    local fxAfterFill = #vAdapter:get_created_effects()
    local destroyedEffectsAfterFill = count_destroyed_effects(vAdapter)

    vAdapter:set_time(10.30)
    vPlayer:handle_event({ type = "player_hit", attackerId = "r1", victimId = "r2", x = 30.0, z = 0.0 })
    assert.are.equal(fxAfterFill, #vAdapter:get_created_effects())
    assert.are.equal(destroyedEffectsAfterFill, count_destroyed_effects(vAdapter))

    vAdapter:set_time(10.40)
    vPlayer:handle_event({ type = "player_hit", attackerId = "r3", victimId = "r4", x = 8.0, z = 0.0 })
    assert.are.equal(fxAfterFill + 1, #vAdapter:get_created_effects())
    assert.are.equal(destroyedEffectsAfterFill + 1, count_destroyed_effects(vAdapter))
  end)

  it("攻守分离、来向偏移、ice_hit 接通与确定性防机关枪轮换", function()
    local worldFx = MemoryWorldFxAdapter.new({
      start_time = 1.0,
      local_user_id = "local",
      local_pos = { x = 10.0, y = 2.0, z = 10.0 },
    })
    local createdFx = worldFx:get_created_effects()
    local createdSfx = worldFx:get_created_sounds_3d()
    local localSounds = worldFx:get_local_sounds()

    local fxPlayer = FxPlayer.new(worldFx)

    for i = 1, 8 do
      local t = 1.0 + i * 0.05
      worldFx:set_time(t)
      fxPlayer:begin_frame(t)
      fxPlayer:handle_event({
        type = "player_hit",
        attackerId = "local",
        victimId = "enemy",
        damage = 14,
        maxHealth = 100,
        x = 14.0, y = 2.0, z = 10.0,
      })
    end
    assert.are.equal(8, #localSounds)
    assert.are.equal(0, #createdSfx)
    assert.are.equal(VisualAssets.FX_ASSETS.player_hit.effectId, createdFx[1].effectId)
    assert.is_near(14.0, createdFx[1].x, 1e-6)

    local seenSignatures = {}
    for i = 1, #localSounds do
      assert.are.equal(VisualAssets.FX_ASSETS.player_hit.volume, localSounds[i].volume)
      local sig = tostring(localSounds[i].audioId) .. "@" .. tostring(localSounds[i].speed)
      seenSignatures[sig] = true
      if i > 1 then
        local prevSig = tostring(localSounds[i - 1].audioId) .. "@" .. tostring(localSounds[i - 1].speed)
        assert.are_not.equal(prevSig, sig, "相邻命中确认音色或倍速不得完全重复")
      end
    end
    local uniqueSigCount = 0
    for _ in pairs(seenSignatures) do uniqueSigCount = uniqueSigCount + 1 end
    assert.is_true(uniqueSigCount >= 4)

    worldFx:set_time(3.0)
    fxPlayer:begin_frame(3.0)
    local fxBeforeVic = #createdFx
    fxPlayer:handle_event({
      type = "player_hit",
      attackerId = "enemy",
      victimId = "local",
      damage = 18,
      maxHealth = 100,
      x = 10.0, y = 2.0, z = 10.0,
      hitDirX = 0.6, hitDirZ = 0.8,
    })
    local vicSfx = localSounds[#localSounds]
    local isVictimVariant = false
    for _, id in ipairs(VisualAssets.FX_ASSETS.player_hit.victimAudioVariants) do
      if id == vicSfx.audioId then isVictimVariant = true end
    end
    assert.is_true(isVictimVariant)
    assert.are.equal(VisualAssets.FX_ASSETS.player_hit.victimVolume, vicSfx.volume)
    local vicFx = createdFx[fxBeforeVic + 1]
    assert.are.equal(VisualAssets.FX_ASSETS.player_hit.victimEffectId, vicFx.effectId)
    assert.is_near(10.0 - 0.6 * 0.45, vicFx.x, 1e-6)
    assert.is_near(10.0 - 0.8 * 0.45, vicFx.z, 1e-6)

    worldFx:set_time(4.0)
    fxPlayer:begin_frame(4.0)
    fxPlayer:handle_event({ type = "ice_hit", iceId = "ice1", attackerId = "local", x = 12.0, y = 2.0, z = 10.0 })
    assert.is_true(#createdSfx >= 1)
    assert.are.equal(VisualAssets.FX_ASSETS.ice_hit.volume, createdSfx[#createdSfx].volume)
    assert.are.equal(VisualAssets.FX_ASSETS.ice_hit.effectId, createdFx[#createdFx].effectId)

    worldFx:set_time(4.2)
    fxPlayer:begin_frame(4.2)
    fxPlayer:handle_event({ type = "ice_hit", iceId = "ice2", attackerId = "bystander", x = 16.0, y = 2.0, z = 10.0 })
    assert.are.equal(VisualAssets.FX_ASSETS.ice_hit.ambientVolume, createdSfx[#createdSfx].volume)
    assert.are.equal(1, #fxPlayer.generalEffectPool)
    assert.are.equal(VisualAssets.FX_IMPORTANCE.NEARBY, fxPlayer.generalEffectPool[1].importance)
  end)

  it("Announcer 默认参数集中在 VisualAssets.ANNOUNCER", function()
    local announcer = VisualAssets.ANNOUNCER
    assert.are.equal(0.10, announcer.gapSec)
    assert.are.equal(0.06, announcer.releaseSec)
    assert.are.equal(0.50, announcer.watchdogPadSec)
    assert.are.equal(1.5, announcer.dedupWindowSec)
    assert.are.equal("official://audio/5793", announcer.dedupAudioId)
    assert.are.equal(5, announcer.dedupMinMultiKillCount)
    assert.are.equal(3.2, announcer.ttlSec.multi_kill)
    assert.are.equal(2.5, announcer.ttlSec.red_name_enter)
    assert.are.equal(3.0, announcer.ttlSec.red_name_shutdown)
    assert.are.equal(110, announcer.priority.red_name_shutdown)
    assert.are.equal(100, announcer.priority.red_name_enter)
    assert.are.equal(50, announcer.priority.multi_kill)
    assert.is_nil(VisualAssets.FX_ASSETS.red_name_shutdown.collisionDelaySec)
  end)

  it("播报时长元数据覆盖队列内实际最长的音频", function()
    assert.is_near(2.92, VisualAssets.ANNOUNCER_AUDIO_DURATION["official://audio/7531"], 1e-9)
    assert.is_near(3.04, VisualAssets.ANNOUNCER_AUDIO_DURATION["official://audio/7532"], 1e-9)
    assert.is_near(3.07, VisualAssets.ANNOUNCER_AUDIO_DURATION["official://audio/7533"], 1e-9)
    assert.is_near(1.53, VisualAssets.FX_ASSETS.red_name_enter.duration, 1e-9)
    assert.is_near(3.56, VisualAssets.FX_ASSETS.red_name_shutdown.duration, 1e-9)
    assert.are.equal(3.0, VisualAssets.KILL_CALLOUT.duration, "击杀文案时长与播报音频时长互不耦合")
  end)

  it("单条五杀复合项（7533+5793）须播到自然完成，不得被旧 watchdog 截止时刻强制停止", function()
    local fx = start_multi_kill_client()
    fx.at(1.00)
    fx.emit_kill(5)
    local units = new_2d_sound_units(fx.units, 1)
    assert.are.equal(2, #units)
    local voiceUnit = units[1]
    local sfxUnit = units[2]
    assert.are.equal("official://audio/7533", voiceUnit._raw.props.SoundId)
    assert.are.equal("official://audio/5793", sfxUnit._raw.props.SoundId)
    fx.at(2.53)
    sfxUnit._raw.Ended:Fire()
    assert.is_false(voiceUnit._raw.destroyed, "仅副音效 5793 结束时不得提前销毁主语音 7533")
    fx.at(4.06)
    assert.are.equal(0, voiceUnit._raw.stops, "自然完成前不得强制停止")
    assert.is_false(voiceUnit._raw.destroyed)
    fx.at(4.07)
    voiceUnit._raw.Ended:Fire()
    assert.is_true(voiceUnit._raw.destroyed, "双声道自然结束后须正常收尾")
    assert.are.equal(0, voiceUnit._raw.stops, "完整播完的主语音不得带强制停止")
  end)

  it("单条全房终结播报（5150）须播到自然完成，不得被旧 watchdog 截止时刻强制停止", function()
    local fx = start_multi_kill_client()
    fx.at(1.00)
    fx.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "other" } })
    local unit = new_2d_sound_units(fx.units, 1)[1]
    assert.are.equal("official://audio/5150", unit._raw.props.SoundId)
    -- 旧实现按 red_name_shutdown.duration=1.8 + 0.5 在 3.30 强停；5150 实测 3.56s，自然完成于 4.56
    fx.at(3.30)
    assert.are.equal(0, unit._raw.stops, "自然完成前不得强制停止")
    fx.at(4.56)
    assert.are.equal(0, unit._raw.stops, "watchdog 不得早于自然完成介入")
    unit._raw.Ended:Fire()
    assert.is_true(unit._raw.destroyed)
    assert.are.equal(0, unit._raw.stops)
  end)

  it("连续多条全房终结播报连发：至少有一条完整播完，不得全被 watchdog 截断", function()
    local fx = start_multi_kill_client()
    fx.at(1.00)
    fx.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "A" } })
    fx.at(1.10)
    fx.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "B" } })
    fx.at(1.20)
    fx.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "C" } })
    fx.at(1.30)
    local started = new_2d_sound_units(fx.units, 1)
    assert.are.equal(1, #started, "在播期间连发的终结播报须入待播，不得并发起播")
    local first = started[1]
    assert.are.equal("official://audio/5150", first._raw.props.SoundId)
    fx.at(3.30)
    assert.are.equal(0, first._raw.stops, "旧 watchdog(2.30) 已过仍不得掐断 3.56s 的在播终结播报")
    fx.at(4.56)
    assert.are.equal(0, first._raw.stops)
    first._raw.Ended:Fire()
    assert.is_true(first._raw.destroyed)
    assert.are.equal(0, first._raw.stops, "连发下至少首条终结播报须完整播完")
  end)

  it("连续多杀 2→3→4→5 连发：末档五杀 5793 完整播完，不被旧 1.5s watchdog 掐断", function()
    local fx = start_multi_kill_client()
    fx.at(1.00)
    fx.emit_kill(2)
    local m2 = new_2d_sound_units(fx.units, 1)[1]
    assert.are.equal("official://audio/7531", m2._raw.props.SoundId)
    fx.at(1.04)
    m2._raw.Ended:Fire()
    local beforeM3 = #fx.units + 1
    fx.at(1.10)
    fx.emit_kill(3)
    fx.at(1.14)
    local m3 = new_2d_sound_units(fx.units, beforeM3)
    assert.are.equal(1, #m3)
    assert.are.equal("official://audio/7532", m3[1]._raw.props.SoundId)
    fx.at(1.15)
    fx.emit_kill(4)
    fx.at(1.17)
    m3[1]._raw.Ended:Fire()
    local beforeM4 = #fx.units + 1
    fx.at(1.27)
    local m4 = new_2d_sound_units(fx.units, beforeM4)
    assert.are.equal(1, #m4)
    assert.are.equal("official://audio/7533", m4[1]._raw.props.SoundId)
    fx.at(1.28)
    fx.emit_kill(5)
    fx.at(1.30)
    m4[1]._raw.Ended:Fire()
    local beforeM5 = #fx.units + 1
    fx.at(1.40)
    local m5 = new_2d_sound_units(fx.units, beforeM5)
    assert.are.equal(2, #m5, "连发合并后末档五杀须为 7533+5793 复合 cue")
    assert.are.equal("official://audio/7533", m5[1]._raw.props.SoundId)
    assert.are.equal("official://audio/5793", m5[2]._raw.props.SoundId)
    fx.at(2.93)
    m5[2]._raw.Ended:Fire()
    fx.at(4.46)
    assert.are.equal(0, m5[1]._raw.stops, "末档五杀主语音自然完成前不得被旧 watchdog 掐断")
    fx.at(4.47)
    m5[1]._raw.Ended:Fire()
    assert.is_true(m5[1]._raw.destroyed)
    assert.are.equal(0, m5[1]._raw.stops, "连发收尾的末档五杀须完整播完")
  end)

  it("全房终结抢占本地五杀：被抢占项按截断记账且不写入 5793 去重窗口，抢占者完整播完", function()
    local AnnouncerQueue = require("client.world_fx.announcer_queue")
    local now = 0.0
    local units = {}
    local fx = {}
    function fx.spawn_sound_2d(audioId, _volume, _speed, opts)
      local unit = {
        audioId = audioId,
        stops = 0,
        destroyed = false,
        onComplete = type(opts) == "table" and opts.onComplete or nil,
        onCompleteArg = type(opts) == "table" and opts.onCompleteArg or nil,
      }
      units[#units + 1] = unit
      return unit
    end
    fx.play_sound_3d = function() return nil end
    fx.play_local_sound = function() return false end
    fx.stop_sound = function(unit) unit.stops = unit.stops + 1 end
    fx.destroy_unit = function(unit) unit.destroyed = true end
    fx.set_sound_volume = function() return true end
    local world = {
      get_local_user_id = function() return "local" end,
      get_local_position = function() return 0, 2, 0 end,
    }
    local queue = AnnouncerQueue.new(world, fx, function() return now end)

    now = 1.0
    queue:enqueue_multi_kill(5, VisualAssets.FX_ASSETS.player_kill, now, "local", 5, true)
    assert.are.equal(2, #units)
    assert.are.equal("official://audio/5793", units[2].audioId)
    now = 1.2
    queue:step(now, false, nil)
    assert.is_nil(queue.lastCue, "在播期间尚无结局")
    queue:enqueue_room("red_name_shutdown", { killerId = "hunter", victimId = "other" }, now)
    assert.are.equal("truncated", queue.lastCue.outcome, "被抢占的五杀不得记为已完成")
    assert.are.equal("multi_kill", queue.lastCue.kind)
    assert.is_nil(queue.localMultiKill5793CompletedAt, "被抢占不得写入 5793 播后去重窗口")
    assert.are.equal(3, #units)
    assert.are.equal("official://audio/5150", units[3].audioId)
    now = 4.76
    queue:step(now, false, nil)
    assert.are.equal(0, units[3].stops, "抢占者到自然完成前不得被强制停止")
    units[3].onComplete(units[3].onCompleteArg)
    assert.are.equal("completed", queue.lastCue.outcome, "抢占者须成为完成承诺的承担者")
    assert.are.equal("red_name_shutdown", queue.lastCue.kind)
    assert.are.equal(0, units[3].stops)
  end)

  it("完成回调丢失后须先区分自然完成已过与仍在播放，再决定 watchdog 是否止损", function()
    local fx = start_multi_kill_client()
    fx.at(0.00)
    fx.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "other" } })
    local unit = new_2d_sound_units(fx.units, 1)[1]
    fx.at(4.05)
    assert.are.equal(0, unit._raw.stops, "未到自然完成时刻不得按完成恢复")
    fx.at(4.06)
    assert.are.equal(1, unit._raw.stops, "自然完成已过且回调丢失须由 watchdog 恢复队列")
    assert.is_true(unit._raw.destroyed)
    local beforeNext = #fx.units + 1
    fx.at(4.17)
    fx.emit_kill(2)
    local nextUnits = new_2d_sound_units(fx.units, beforeNext)
    assert.are.equal(1, #nextUnits, "恢复后待播 cue 须继续出队")
    assert.are.equal("official://audio/7531", nextUnits[1]._raw.props.SoundId)
  end)

  it("本地阵亡只取消待播，不得截断在播的全房终结播报", function()
    local fx = start_multi_kill_client()
    fx.at(1.00)
    fx.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "other" } })
    local shutdown = new_2d_sound_units(fx.units, 1)[1]
    assert.are.equal("official://audio/5150", shutdown._raw.props.SoundId)
    fx.at(1.20)
    fx.emit_events({
      { type = "player_kill", killerId = "enemy", victimId = "local", x = 0.0, y = 2.0, z = 0.0 },
    })
    fx.at(1.30)
    assert.is_false(shutdown._raw.destroyed, "阵亡只取消本地待播，不得销毁在播全房播报")
    fx.at(4.56)
    assert.are.equal(0, shutdown._raw.stops, "阵亡中断下在播全房播报仍须播到自然完成")
    shutdown._raw.Ended:Fire()
    assert.is_true(shutdown._raw.destroyed)
    assert.are.equal(0, shutdown._raw.stops)
  end)

  it("Announcer GapTime 可由 VisualAssets.ANNOUNCER.gapSec 调整", function()
    local fx = start_multi_kill_client()
    local announcer = VisualAssets.ANNOUNCER
    local oldGap = announcer.gapSec
    local ok, err = pcall(function()
      announcer.gapSec = 0.2
      fx.at(1.0)
      fx.emit_kill(2)
      local doubleUnit = new_sound_units(fx.units, 1)[1]
      fx.at(1.1)
      fx.emit_kill(3)
      fx.at(1.2)
      doubleUnit._raw.Ended:Fire()
      local afterDouble = #fx.units + 1
      fx.at(1.39)
      assert.are.equal(0, #new_sound_units(fx.units, afterDouble))
      fx.at(1.4)
      local nextSounds = new_sound_units(fx.units, afterDouble)
      assert.are.equal(1, #nextSounds)
      assert.are.equal("official://audio/7532", nextSounds[1]._raw.props.SoundId)
    end)
    announcer.gapSec = oldGap
    assert.is_true(ok, err)
  end)

  it("Multi-Kill 通过 Client Bootstrap 以档位音效替代单杀音效并保留受抑制事件的世界特效", function()
    local fx = start_multi_kill_client()

    fx.at(1.0)
    fx.emit_kill(1)
    local singleSounds = new_sound_units(fx.units, 1)
    assert.are.equal(1, #singleSounds)
    assert.are.equal("official://audio/5331", singleSounds[1]._raw.props.SoundId)
    assert.are.equal("3D", singleSounds[1]._raw.props.SoundType)
    assert.are.equal(0, #fx.localSounds)

    local expectedByCount = {
      [2] = "official://audio/7531",
      [3] = "official://audio/7532",
      [4] = "official://audio/7533",
    }
    for count = 2, 4 do
      local firstNewUnit = #fx.units + 1
      fx.at(count)
      fx.emit_kill(count)
      local sounds = new_sound_units(fx.units, firstNewUnit)
      assert.are.equal(1, #sounds)
      assert.are.equal(expectedByCount[count], sounds[1]._raw.props.SoundId)
      assert.are.equal("2D", sounds[1]._raw.props.SoundType)
      assert.are.equal(0, #fx.localSounds, "多杀不得叠加 5331")
      assert.are.equal(1, sounds[1]._raw.plays)
      sounds[1]._raw.Ended:Fire()
    end

    local firstSuppressedUnit = #fx.units + 1
    fx.at(5.0)
    fx.emit_kill(3, { suppressMultiKillPresentation = true })
    assert.are.equal(0, #new_sound_units(fx.units, firstSuppressedUnit))
    assert.are.equal(0, #fx.localSounds)
    local suppressedEffect = fx.units[firstSuppressedUnit]
    assert.are.equal("EffectUnit", suppressedEffect._raw.unitType)
    assert.are.equal("official://effect/2032", suppressedEffect._raw.props.EffectId)

    local firstMutualUnit = #fx.units + 1
    fx.at(6.0)
    fx.emit_kill(4, { isMutualKill = true, suppressMultiKillPresentation = true })
    local mutualSounds = new_sound_units(fx.units, firstMutualUnit)
    assert.are.equal(1, #mutualSounds)
    assert.are.equal("official://audio/5331", mutualSounds[1]._raw.props.SoundId)
    assert.are.equal("3D", mutualSounds[1]._raw.props.SoundType)
    assert.are.equal(0, #fx.localSounds)
    local mutualEffect = fx.units[firstMutualUnit]
    assert.are.equal("EffectUnit", mutualEffect._raw.unitType)
    assert.are.equal("official://effect/2073", mutualEffect._raw.props.EffectId)
  end)

  it("本地多杀升档不硬切：在播保留至完成，待播槽折叠最高档位并经 GapTime 出队", function()
    local fx = start_multi_kill_client()
    fx.at(1.0)
    fx.emit_kill(2)
    local firstSounds = new_sound_units(fx.units, 1)
    assert.are.equal(1, #firstSounds)
    local doubleUnit = firstSounds[1]
    assert.are.equal("official://audio/7531", doubleUnit._raw.props.SoundId)
    assert.are.equal("2D", doubleUnit._raw.props.SoundType)
    assert.are.equal(1, doubleUnit._raw.plays)
    assert.are.equal(1, doubleUnit._raw.Ended:count())
    assert.are.equal(1, doubleUnit._raw.Stopped:count())

    fx.at(1.1)
    fx.emit_kill(3)
    fx.at(1.2)
    fx.emit_kill(4)
    fx.at(1.3)
    fx.emit_kill(5)
    fx.at(1.4)
    fx.emit_kill(6)
    fx.at(1.45)
    fx.emit_kill(2)
    assert.are.equal(1, #new_sound_units(fx.units, 1), "升档期间不得新建或硬切在播声道")
    assert.are.equal(0, doubleUnit._raw.stops)
    assert.is_false(doubleUnit._raw.destroyed)
    assert.are.equal(1, doubleUnit._raw.Ended:count())

    fx.at(1.5)
    doubleUnit._raw.Ended:Fire()
    assert.is_true(doubleUnit._raw.destroyed)
    assert.are.equal(0, doubleUnit._raw.stops, "自然完成仅释放不调用 Stop")
    assert.are.equal(0, doubleUnit._raw.Ended:count())
    assert.are.equal(0, doubleUnit._raw.Stopped:count())

    local afterDouble = #fx.units + 1
    fx.at(1.59)
    assert.are.equal(0, #new_sound_units(fx.units, afterDouble), "GapTime 未到不得出队")
    fx.at(1.6)
    local folded = new_sound_units(fx.units, afterDouble)
    assert.are.equal(2, #folded, "待播槽须折叠到最高 multiKillCount 并播放复合 cue")
    assert.are.equal("official://audio/7533", folded[1]._raw.props.SoundId)
    assert.are.equal("official://audio/5793", folded[2]._raw.props.SoundId)
    assert.are.equal("2D", folded[1]._raw.props.SoundType)
    assert.are.equal("2D", folded[2]._raw.props.SoundType)
    assert.are.equal(1, folded[1]._raw.plays)
    assert.are.equal(1, folded[2]._raw.plays)
    assert.are.equal(1, folded[1]._raw.Ended:count())
    assert.are.equal(1, folded[2]._raw.Ended:count())

    local afterPenta = #fx.units + 1
    folded[1]._raw.Ended:Fire()
    assert.is_false(folded[1]._raw.destroyed)
    assert.is_false(folded[2]._raw.destroyed)
    assert.are.equal(0, folded[1]._raw.Ended:count())
    assert.are.equal(1, folded[2]._raw.Ended:count())
    fx.at(1.75)
    assert.are.equal(0, #new_sound_units(fx.units, afterPenta), "复合 cue 未全部完成不得进入 gap 出队")

    folded[2]._raw.Ended:Fire()
    assert.is_true(folded[1]._raw.destroyed)
    assert.is_true(folded[2]._raw.destroyed)

    fx.at(1.86)
    fx.emit_kill(2)
    local nextSounds = new_sound_units(fx.units, afterPenta)
    assert.are.equal(1, #nextSounds)
    assert.are.equal("official://audio/7531", nextSounds[1]._raw.props.SoundId)
    assert.are.equal(0, folded[1]._raw.Ended:count())
    assert.are.equal(0, folded[2]._raw.Stopped:count())
  end)

  it("五杀及以上多杀在出队时动态解析可配置 cue", function()
    local fx = start_multi_kill_client()
    fx.at(1.0)
    fx.emit_kill(2)
    local doubleUnit = new_sound_units(fx.units, 1)[1]
    fx.at(1.1)
    fx.emit_kill(7)
    local audio = VisualAssets.MULTI_KILL.TIERS[4].audio
    local oldPrimary, oldSecondary = audio.primaryAudioId, audio.secondaryAudioId
    audio.primaryAudioId = "custom://voice/five-kill"
    audio.secondaryAudioId = nil
    local firstNew = #fx.units + 1
    local ok, err = pcall(function()
      doubleUnit._raw.Ended:Fire()
      fx.at(1.2)
      local customSounds = new_sound_units(fx.units, firstNew)
      assert.are.equal(1, #customSounds)
      assert.are.equal("custom://voice/five-kill", customSounds[1]._raw.props.SoundId)
      assert.are.equal(1, customSounds[1]._raw.Ended:count())
      assert.are.equal(1, customSounds[1]._raw.Stopped:count())
      customSounds[1]._raw.Ended:Fire()
      assert.is_true(customSounds[1]._raw.destroyed)
    end)
    audio.primaryAudioId, audio.secondaryAudioId = oldPrimary, oldSecondary
    assert.is_true(ok, err)
  end)

  it("Announcer Watchdog 在完成信号缺失时按 duration + 0.50s 推进队列并清理残留声道", function()
    local fx = start_multi_kill_client()
    fx.at(1.0)
    fx.emit_kill(2)
    local doubleUnit = new_sound_units(fx.units, 1)[1]
    fx.at(1.5)
    fx.emit_kill(3)
    assert.are.equal(1, #new_sound_units(fx.units, 1))
    fx.at(4.41)
    assert.is_false(doubleUnit._raw.destroyed)
    assert.are.equal(0, doubleUnit._raw.stops)
    fx.at(4.42)
    assert.are.equal(1, doubleUnit._raw.stops)
    assert.is_true(doubleUnit._raw.destroyed)
    assert.are.equal(0, doubleUnit._raw.Ended:count())
    assert.are.equal(0, doubleUnit._raw.Stopped:count())
    local afterWatchdog = #fx.units + 1
    fx.at(4.51)
    assert.are.equal(0, #new_sound_units(fx.units, afterWatchdog), "Watchdog 结束后须先经过 GapTime")
    fx.at(4.52)
    local nextSounds = new_sound_units(fx.units, afterWatchdog)
    assert.are.equal(1, #nextSounds)
    assert.are.equal("official://audio/7532", nextSounds[1]._raw.props.SoundId)
  end)

  it("无 SoundUnit 时本地多杀降级为无句柄本地播放并由 Watchdog 推进队列", function()
    local fx = start_multi_kill_client({ failSound2d = true, failSound3d = true })
    fx.at(1.0)
    fx.emit_kill(2)
    assert.are.equal(0, #new_2d_sound_units(fx.units, 1))
    assert.are.equal(0, #new_sound_units(fx.units, 1))
    assert.are.equal(1, #fx.localSounds)
    assert.are.equal("official://audio/7531", fx.localSounds[1].audioId)
    fx.at(1.5)
    fx.emit_kill(3)
    assert.are.equal(1, #fx.localSounds, "降级在播期间待播不立即播放")
    fx.at(4.41)
    assert.are.equal(1, #fx.localSounds)
    fx.at(4.42)
    assert.are.equal(1, #fx.localSounds, "Watchdog 结束进入 GapTime")
    fx.at(4.52)
    assert.are.equal(2, #fx.localSounds)
    assert.are.equal("official://audio/7532", fx.localSounds[2].audioId)
  end)

  it("FxPlayer destroy 立即停止销毁在播声道、清空待播槽且旧回调不再生效", function()
    local adapter = MemoryWorldFxAdapter.new({
      start_time = 1.0,
      local_user_id = "local",
      local_pos = { x = 0.0, y = 2.0, z = 0.0 },
    })
    local fxPlayer = FxPlayer.new(adapter)
    fxPlayer:begin_frame(1.0)
    fxPlayer:handle_event({
      type = "player_kill", killerId = "local", victimId = "red",
      multiKillCount = 5, x = 3.0, y = 2.0, z = 0.0,
    })
    local units = adapter:get_created_sounds_2d()
    assert.are.equal(2, #units)
    assert.are.equal(1, units[1].Ended:count())
    assert.are.equal(1, units[2].Stopped:count())
    adapter:set_time(1.1)
    fxPlayer:begin_frame(1.1)
    fxPlayer:handle_event({
      type = "player_kill", killerId = "local", victimId = "red2",
      multiKillCount = 6, x = 3.0, y = 2.0, z = 0.0,
    })
    fxPlayer:destroy()
    for i = 1, 2 do
      assert.is_true(units[i].destroyed)
      assert.is_true(units[i].stopped)
      assert.are.equal(0, units[i].Ended:count())
      assert.are.equal(0, units[i].Stopped:count())
    end
    adapter:set_time(5.0)
    fxPlayer:begin_frame(5.0)
    assert.are.equal(2, #adapter:get_created_sounds_2d(), "destroy 后不得再出队待播多杀")
    units[1].Ended:Fire()
    units[2].Stopped:Fire()
    assert.are.equal(2, #adapter:get_created_sounds_2d())
  end)

  it("播报在播期间单杀与普通战斗音效不进入队列且零延迟", function()
    local fx = start_multi_kill_client()
    fx.at(1.0)
    fx.emit_kill(2)
    local first = new_sound_units(fx.units, 1)
    assert.are.equal(1, #first)
    assert.are.equal("2D", first[1]._raw.props.SoundType)

    local beforeSingle = #fx.units + 1
    fx.at(1.1)
    fx.emit_kill(1)
    local single = new_sound_units(fx.units, beforeSingle)
    assert.are.equal(1, #single)
    assert.are.equal("official://audio/5331", single[1]._raw.props.SoundId)
    assert.are.equal("3D", single[1]._raw.props.SoundType)

    local beforeClash = #fx.units + 1
    fx.at(1.2)
    fx.emit_events({ { type = "blade_clash", playerA = "local", playerB = "enemy", x = 2.0, z = 0.0 } })
    local clash = new_sound_units(fx.units, beforeClash)
    assert.are.equal(1, #clash)
    assert.are.equal("official://audio/4880", clash[1]._raw.props.SoundId)
    assert.are.equal("3D", clash[1]._raw.props.SoundType)

    assert.are.equal(0, first[1]._raw.stops)
    assert.is_false(first[1]._raw.destroyed)
  end)
  it("ClientInit.Destroy 立即停止销毁在播声道并断开全部 2D 音效信号连接", function()
    local fx = start_multi_kill_client()
    fx.at(1.0)
    fx.emit_kill(5)
    local units = new_sound_units(fx.units, 1)
    assert.are.equal(2, #units)
    assert.are.equal(1, units[1]._raw.Ended:count())
    assert.are.equal(1, units[1]._raw.Stopped:count())
    assert.are.equal(1, units[2]._raw.Ended:count())
    assert.are.equal(1, units[2]._raw.Stopped:count())
    ClientInit.Destroy()
    for i = 1, 2 do
      assert.is_true(units[i]._raw.destroyed)
      assert.are.equal(1, units[i]._raw.destroys, "正常销毁流程每声道仅销毁一次")
      assert.are.equal(1, units[i]._raw.stops)
      assert.are.equal(0, units[i]._raw.Ended:count())
      assert.are.equal(0, units[i]._raw.Stopped:count())
    end
  end)

  it("终结红名立即抢占本地多杀并经 60ms 线性淡出释放，独立终结与同归于尽加终结均保留", function()
    local fx = start_multi_kill_client()
    fx.at(3.0)
    fx.emit_events({
      {
        type = "player_kill",
        killerId = "local",
        victimId = "red",
        multiKillCount = 5,
        suppressMultiKillPresentation = false,
        x = 3.0,
        y = 2.0,
        z = 0.0,
      },
      {
        type = "red_name_shutdown",
        killerId = "local",
        victimId = "red",
        killerName = "Local",
        victimName = "Red",
        endedRedNameStreak = 5,
      },
    })
    local immediate = new_sound_units(fx.units, 1)
    assert.are.equal(3, #immediate)
    assert.are.equal("official://audio/7533", immediate[1]._raw.props.SoundId)
    assert.are.equal("official://audio/5793", immediate[2]._raw.props.SoundId)
    assert.are.equal("official://audio/5150", immediate[3]._raw.props.SoundId)
    assert.are.equal("2D", immediate[3]._raw.props.SoundType)
    assert.are.equal(1, immediate[3]._raw.plays)
    assert.are.equal(0, immediate[3]._raw.stops)
    assert.are.equal(0, immediate[1]._raw.stops, "抢占后旧声道须先淡出，不得立即 Stop")
    assert.are.equal(0, immediate[2]._raw.stops)
    assert.is_false(immediate[1]._raw.destroyed)
    assert.is_false(immediate[2]._raw.destroyed)

    local unitCountAfterImmediate = #fx.units
    fx.at(3.03)
    assert.are.equal(unitCountAfterImmediate, #fx.units)
    assert.is_near(50, immediate[1]._raw.Volume, 1e-6)
    assert.is_near(50, immediate[2]._raw.Volume, 1e-6)
    fx.at(3.06)
    assert.is_near(0, immediate[1]._raw.Volume, 1e-6)
    assert.is_near(0, immediate[2]._raw.Volume, 1e-6)
    assert.are.equal(1, immediate[1]._raw.stops)
    assert.are.equal(1, immediate[2]._raw.stops)
    assert.is_true(immediate[1]._raw.destroyed)
    assert.is_true(immediate[2]._raw.destroyed)
    assert.are.equal(0, immediate[1]._raw.Ended:count())
    assert.are.equal(0, immediate[1]._raw.Stopped:count())
    assert.are.equal(0, immediate[2]._raw.Ended:count())
    assert.are.equal(0, immediate[2]._raw.Stopped:count())
    assert.is_false(immediate[3]._raw.destroyed)

    local beforeKill = #fx.units + 1
    fx.at(3.07)
    fx.emit_kill(6)
    assert.are.equal(0, #new_sound_units(fx.units, beforeKill), "全房终结在播期间本地多杀只进入待播槽")
    assert.are.equal(0, immediate[3]._raw.stops)
    assert.is_false(immediate[3]._raw.destroyed)

    local solo = start_multi_kill_client()
    solo.at(8.0)
    solo.emit_events({
      { type = "red_name_shutdown", killerId = "other", victimId = "red" },
    })
    local soloSounds = new_sound_units(solo.units, 1)
    assert.are.equal(1, #soloSounds)
    assert.are.equal("official://audio/5150", soloSounds[1]._raw.props.SoundId)
    assert.are.equal("2D", soloSounds[1]._raw.props.SoundType)
    assert.are.equal(0, #solo.localSounds)

    local mutual = start_multi_kill_client()
    mutual.at(10.0)
    mutual.emit_events({
      {
        type = "player_kill",
        killerId = "local",
        victimId = "red",
        multiKillCount = 5,
        suppressMultiKillPresentation = true,
        isMutualKill = true,
        x = 3.0,
        y = 2.0,
        z = 0.0,
      },
      { type = "red_name_shutdown", killerId = "local", victimId = "red" },
    })
    local mutualSounds = new_sound_units(mutual.units, 1)
    assert.are.equal(2, #mutualSounds)
    assert.are.equal("official://audio/5331", mutualSounds[1]._raw.props.SoundId)
    assert.are.equal("3D", mutualSounds[1]._raw.props.SoundType)
    assert.are.equal("official://audio/5150", mutualSounds[2]._raw.props.SoundId)
    assert.are.equal("2D", mutualSounds[2]._raw.props.SoundType)
    assert.are.equal(0, mutualSounds[1]._raw.stops)
    assert.are.equal(0, mutualSounds[2]._raw.stops)
    assert.is_false(mutualSounds[1]._raw.destroyed)
    assert.is_false(mutualSounds[2]._raw.destroyed)
  end)

  it("红名降临经受管 2D 声道播放，严格高优抢占本地多杀并以 60ms 线性淡出且旧回调不误推进", function()
    local fx = start_multi_kill_client()
    fx.at(1.0)
    fx.emit_kill(2)
    local multiUnit = new_2d_sound_units(fx.units, 1)[1]
    assert.are.equal("official://audio/7531", multiUnit._raw.props.SoundId)

    local beforeEnter = #fx.units + 1
    fx.at(1.1)
    fx.emit_events({ { type = "red_name_enter", userId = "other", nickname = "Other", killStreak = 5 } })
    local enterUnits = new_2d_sound_units(fx.units, beforeEnter)
    assert.are.equal(1, #enterUnits)
    assert.are.equal("official://audio/5793", enterUnits[1]._raw.props.SoundId)
    assert.are.equal("2D", enterUnits[1]._raw.props.SoundType)
    assert.are.equal(1, enterUnits[1]._raw.plays)
    assert.are.equal(0, #fx.localSounds, "红名降临不得回退无句柄本地播放")
    assert.are.equal(0, multiUnit._raw.stops, "抢占瞬间旧声道先进入淡出")
    assert.is_false(multiUnit._raw.destroyed)

    fx.at(1.13)
    assert.is_near(50, multiUnit._raw.Volume, 1e-6)
    assert.are.equal(0, multiUnit._raw.stops)
    assert.is_false(multiUnit._raw.destroyed)
    assert.are.equal(1, multiUnit._raw.Ended:count(), "淡出期间旧信号仍连接，确保真实触发旧 playToken 回调")
    multiUnit._raw.Ended:Fire()
    multiUnit._raw.Stopped:Fire()
    assert.is_false(enterUnits[1]._raw.destroyed, "淡出旧声道的过期回调不得误推进当前队列")
    assert.are.equal(0, enterUnits[1]._raw.stops)

    fx.at(1.145)
    assert.is_near(25, multiUnit._raw.Volume, 1e-6)
    fx.at(1.16)
    assert.is_near(0, multiUnit._raw.Volume, 1e-6)
    assert.are.equal(1, multiUnit._raw.stops)
    assert.is_true(multiUnit._raw.destroyed)
    assert.are.equal(0, multiUnit._raw.Ended:count())
    assert.are.equal(0, multiUnit._raw.Stopped:count())
    assert.is_false(enterUnits[1]._raw.destroyed)

    -- 红名被终结抢占后 20ms 淡出中，同玩家重复红名须按 live release 记录去重；
    -- 释放结束后无冷却，同玩家可再播；淡出中的不同玩家不受同玩家去重影响
    local beforeFadeShutdown = #fx.units + 1
    fx.at(1.20)
    fx.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "other" } })
    local fadeShutdown = new_2d_sound_units(fx.units, beforeFadeShutdown)[1]
    assert.are.equal("official://audio/5150", fadeShutdown._raw.props.SoundId)
    assert.is_false(enterUnits[1]._raw.destroyed, "红名被终结抢占后须仍在 60ms 淡出中")
    fx.at(1.22)
    assert.is_false(enterUnits[1]._raw.destroyed, "20ms 时旧红名仍须在 60ms 淡出中")
    local beforeDupDuringRelease = #fx.units + 1
    fx.emit_events({ { type = "red_name_enter", userId = "other", nickname = "Other", killStreak = 5 } })
    assert.are.equal(0, #new_2d_sound_units(fx.units, beforeDupDuringRelease), "淡出中的同玩家重复红名不得立即起播")
    fx.at(1.26)
    assert.is_true(enterUnits[1]._raw.destroyed, "60ms 淡出到期须销毁旧红名")
    fx.at(1.30)
    fadeShutdown._raw.Ended:Fire()
    fx.at(1.40)
    assert.are.equal(0, #new_2d_sound_units(fx.units, beforeDupDuringRelease), "终结结束+gap 后不得重放淡出期间已去重的同玩家红名")
    local beforeAfterRelease = #fx.units + 1
    fx.at(1.50)
    fx.emit_events({ { type = "red_name_enter", userId = "other", nickname = "Other", killStreak = 5 } })
    local afterRelease = new_2d_sound_units(fx.units, beforeAfterRelease)
    assert.are.equal(1, #afterRelease, "释放结束且无冷却后同玩家红名再次到达须正常播放")
    assert.are.equal("official://audio/5793", afterRelease[1]._raw.props.SoundId)

    local fxOtherPlayer = start_multi_kill_client()
    fxOtherPlayer.at(2.0)
    fxOtherPlayer.emit_events({ { type = "red_name_enter", userId = "A", nickname = "A", killStreak = 5 } })
    local otherA = new_2d_sound_units(fxOtherPlayer.units, 1)[1]
    assert.are.equal("official://audio/5793", otherA._raw.props.SoundId)
    local beforeOtherShutdown = #fxOtherPlayer.units + 1
    fxOtherPlayer.at(2.1)
    fxOtherPlayer.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "A" } })
    local otherShutdown = new_2d_sound_units(fxOtherPlayer.units, beforeOtherShutdown)[1]
    assert.are.equal("official://audio/5150", otherShutdown._raw.props.SoundId)
    fxOtherPlayer.at(2.12)
    assert.is_false(otherA._raw.destroyed, "不同玩家负对照须在 20ms 淡出窗口中")
    local beforeOtherPlayerEnter = #fxOtherPlayer.units + 1
    fxOtherPlayer.emit_events({ { type = "red_name_enter", userId = "B", nickname = "B", killStreak = 5 } })
    assert.are.equal(0, #new_2d_sound_units(fxOtherPlayer.units, beforeOtherPlayerEnter), "淡出中的不同玩家红名不得立即起播，应入待播")
    fxOtherPlayer.at(2.2)
    otherShutdown._raw.Ended:Fire()
    fxOtherPlayer.at(2.3)
    local otherEnter = new_2d_sound_units(fxOtherPlayer.units, beforeOtherPlayerEnter)
    assert.are.equal(1, #otherEnter, "淡出期间不同玩家红名须照常入待播并在 gap 后出队")
    assert.are.equal("official://audio/5793", otherEnter[1]._raw.props.SoundId)
  end)

  it("终结红名抢占在播红名并清除低优待播多杀，连续终结顺延且最新终结覆盖旧待播", function()
    local fx = start_multi_kill_client()
    fx.at(2.0)
    fx.emit_events({ { type = "red_name_enter", userId = "A", killStreak = 5 } })
    local firstEnter = new_2d_sound_units(fx.units, 1)[1]
    assert.are.equal("official://audio/5793", firstEnter._raw.props.SoundId)

    fx.at(2.1)
    fx.emit_kill(2)
    assert.are.equal(1, #new_2d_sound_units(fx.units, 1), "高优全房在播时多杀只进待播槽")

    local beforeShutdown = #fx.units + 1
    fx.at(2.2)
    fx.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "A" } })
    local shutdown1 = new_2d_sound_units(fx.units, beforeShutdown)
    assert.are.equal(1, #shutdown1)
    assert.are.equal("official://audio/5150", shutdown1[1]._raw.props.SoundId)
    assert.are.equal("2D", shutdown1[1]._raw.props.SoundType)
    assert.are.equal(0, firstEnter._raw.stops)
    fx.at(2.23)
    assert.is_near(50, firstEnter._raw.Volume, 1e-6)
    fx.at(2.26)
    assert.is_true(firstEnter._raw.destroyed)
    assert.are.equal(1, firstEnter._raw.stops)

    local beforeSecondShutdown = #fx.units + 1
    fx.at(2.3)
    fx.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "B" } })
    assert.are.equal(0, #new_2d_sound_units(fx.units, beforeSecondShutdown), "连续终结不得硬切在播终结")
    assert.are.equal(0, shutdown1[1]._raw.stops)
    shutdown1[1]._raw.Ended:Fire()
    local afterFirstGap = #fx.units + 1
    fx.at(2.39)
    assert.are.equal(0, #new_2d_sound_units(fx.units, afterFirstGap))
    fx.at(2.4)
    local shutdown2 = new_2d_sound_units(fx.units, afterFirstGap)
    assert.are.equal(1, #shutdown2)
    assert.are.equal("official://audio/5150", shutdown2[1]._raw.props.SoundId)
    assert.are.equal(3, #new_2d_sound_units(fx.units, 1), "被清理的低优待播多杀不得随后播放")

    local beforeThirdShutdown = #fx.units + 1
    fx.at(2.45)
    fx.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "C" } })
    fx.at(3.2)
    fx.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "D" } })
    assert.are.equal(0, #new_2d_sound_units(fx.units, beforeThirdShutdown))
    fx.at(5.5)
    -- 若仍保留 2.45 入队的 C（expiresAt=5.45），此处已过期丢弃；仅被 3.2 的 D（expiresAt=6.2）替换刷新才能出队
    shutdown2[1]._raw.Ended:Fire()
    fx.at(5.59)
    assert.are.equal(0, #new_2d_sound_units(fx.units, beforeThirdShutdown), "GapTime 未到不得出队最新终结")
    fx.at(5.6)
    local shutdown4 = new_2d_sound_units(fx.units, beforeThirdShutdown)
    assert.are.equal(1, #shutdown4, "待播槽仅保留最新终结")
    assert.are.equal("official://audio/5150", shutdown4[1]._raw.props.SoundId)
    assert.are.equal(4, #new_2d_sound_units(fx.units, 1))
  end)

  it("不同玩家红名降临顺延播放，同一玩家重复触发去重", function()
    local fx = start_multi_kill_client()
    fx.at(3.0)
    fx.emit_events({ { type = "red_name_enter", userId = "A", killStreak = 5 } })
    local first = new_2d_sound_units(fx.units, 1)
    assert.are.equal(1, #first)
    local beforeDuplicate = #fx.units + 1
    fx.at(3.05)
    fx.emit_events({ { type = "red_name_enter", userId = "A", killStreak = 5 } })
    assert.are.equal(0, #new_2d_sound_units(fx.units, beforeDuplicate), "在播同一玩家红名重复触发须去重")
    fx.at(3.1)
    fx.emit_events({ { type = "red_name_enter", userId = "B", killStreak = 5 } })
    assert.are.equal(0, #new_2d_sound_units(fx.units, beforeDuplicate), "不同玩家红名须顺延进入待播槽")
    fx.at(3.15)
    fx.emit_events({ { type = "red_name_enter", userId = "B", killStreak = 5 } })
    assert.are.equal(0, #new_2d_sound_units(fx.units, beforeDuplicate), "待播同一玩家重复红名须去重")
    fx.at(3.2)
    fx.emit_events({ { type = "red_name_enter", userId = "C", killStreak = 5 } })
    assert.are.equal(0, #new_2d_sound_units(fx.units, beforeDuplicate), "新的不同玩家红名替换同级待播项")
    first[1]._raw.Ended:Fire()
    local afterGap = #fx.units + 1
    fx.at(3.29)
    assert.are.equal(0, #new_2d_sound_units(fx.units, afterGap))
    fx.at(3.3)
    local second = new_2d_sound_units(fx.units, afterGap)
    assert.are.equal(1, #second, "待播槽仅保留最新不同玩家红名")
    assert.are.equal("official://audio/5793", second[1]._raw.props.SoundId)
    fx.at(3.35)
    fx.emit_events({ { type = "red_name_enter", userId = "C", killStreak = 5 } })
    assert.are.equal(0, #new_2d_sound_units(fx.units, afterGap + 1), "在播同一玩家重复红名须去重")
    second[1]._raw.Ended:Fire()
    fx.at(3.45)
    local beforeIdleA = #fx.units + 1
    fx.emit_events({ { type = "red_name_enter", userId = "A", killStreak = 5 } })
    local idleA = new_2d_sound_units(fx.units, beforeIdleA)
    assert.are.equal(1, #idleA, "队列回到 idle 后不再保留全房播后同玩家冷却，应立即播放")
    assert.are.equal("official://audio/5793", idleA[1]._raw.props.SoundId)
    assert.are.equal(3, #new_2d_sound_units(fx.units, 1))
  end)

  it("全房终结在播时本地多杀仅入待播槽折叠最高档并经 GapTime 播放", function()
    local fx = start_multi_kill_client()
    fx.at(4.0)
    fx.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "A" } })
    local shutdown = new_2d_sound_units(fx.units, 1)
    assert.are.equal(1, #shutdown)
    local beforeKills = #fx.units + 1
    fx.at(4.05)
    fx.emit_kill(2)
    fx.at(4.1)
    fx.emit_kill(3)
    fx.at(4.15)
    fx.emit_kill(5)
    assert.are.equal(0, #new_2d_sound_units(fx.units, beforeKills))
    assert.are.equal(0, shutdown[1]._raw.stops)
    assert.is_false(shutdown[1]._raw.destroyed)
    fx.at(4.2)
    shutdown[1]._raw.Ended:Fire()
    fx.at(4.29)
    assert.are.equal(0, #new_2d_sound_units(fx.units, beforeKills))
    fx.at(4.3)
    local folded = new_2d_sound_units(fx.units, beforeKills)
    assert.are.equal(2, #folded)
    assert.are.equal("official://audio/7533", folded[1]._raw.props.SoundId)
    assert.are.equal("official://audio/5793", folded[2]._raw.props.SoundId)
    assert.are.equal("2D", folded[1]._raw.props.SoundType)
    assert.are.equal("2D", folded[2]._raw.props.SoundType)
  end)

  it("gap 态严格高优全房事件跳过剩余 GapTime 立即起播，并清理低优待播多杀", function()
    local fx = start_multi_kill_client()
    fx.at(5.0)
    fx.emit_kill(2)
    local multi = new_2d_sound_units(fx.units, 1)[1]
    fx.at(5.1)
    multi._raw.Ended:Fire()
    local beforeEnter = #fx.units + 1
    fx.at(5.15)
    fx.emit_events({ { type = "red_name_enter", userId = "other", killStreak = 5 } })
    local enter = new_2d_sound_units(fx.units, beforeEnter)
    assert.are.equal(1, #enter, "gap 态无待播时全房红名须跳过剩余 GapTime 立即起播")
    assert.are.equal("official://audio/5793", enter[1]._raw.props.SoundId)

    fx.at(5.16)
    fx.emit_kill(2)
    fx.at(5.2)
    enter[1]._raw.Ended:Fire()
    local beforeShutdown = #fx.units + 1
    fx.at(5.25)
    fx.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "other" } })
    local shutdown = new_2d_sound_units(fx.units, beforeShutdown)
    assert.are.equal(1, #shutdown, "gap 态严格高于待播项的全房终结须立即起播")
    assert.are.equal("official://audio/5150", shutdown[1]._raw.props.SoundId)
    fx.at(5.3)
    shutdown[1]._raw.Ended:Fire()
    local afterShutdown = #fx.units + 1
    fx.at(5.4)
    assert.are.equal(0, #new_2d_sound_units(fx.units, afterShutdown), "被高优抢占清理的待播多杀不得再播")
    assert.are.equal(3, #new_2d_sound_units(fx.units, 1))
  end)

  it("gap 态同级红名不跳过剩余间隔，仅替换待播项并在 GapTime 到期后播放", function()
    local fx = start_multi_kill_client()
    fx.at(6.0)
    fx.emit_events({ { type = "red_name_enter", userId = "A", killStreak = 5 } })
    local first = new_2d_sound_units(fx.units, 1)[1]
    fx.at(6.05)
    fx.emit_events({ { type = "red_name_enter", userId = "B", killStreak = 5 } })
    fx.at(6.1)
    first._raw.Ended:Fire()
    local beforeThird = #fx.units + 1
    fx.at(6.15)
    fx.emit_events({ { type = "red_name_enter", userId = "C", killStreak = 5 } })
    assert.are.equal(0, #new_2d_sound_units(fx.units, beforeThird), "gap 态同级红名仅替换待播项，不得跳过剩余间隔")
    fx.at(6.2)
    local second = new_2d_sound_units(fx.units, beforeThird)
    assert.are.equal(1, #second)
    assert.are.equal(2, #new_2d_sound_units(fx.units, 1))
    -- 证明出队的是 C 而非 B：重复 C 被在播去重，而 B 仍可入队并在 C 结束后播放
    local afterSecond = #fx.units + 1
    fx.at(6.22)
    fx.emit_events({ { type = "red_name_enter", userId = "C", killStreak = 5 } })
    fx.emit_events({ { type = "red_name_enter", userId = "B", killStreak = 5 } })
    second[1]._raw.Ended:Fire()
    fx.at(6.32)
    local playedB = new_2d_sound_units(fx.units, afterSecond)
    assert.are.equal(1, #playedB, "若 C 未替换 B，则 B 会被在播去重而无法出队")
    assert.are.equal("official://audio/5793", playedB[1]._raw.props.SoundId)
  end)

  it("releaseSec <= 0 或端口无音量控制能力时抢占立即停止销毁旧声道", function()
    local announcer = VisualAssets.ANNOUNCER
    local oldRelease = announcer.releaseSec
    local ok, err = pcall(function()
      announcer.releaseSec = 0
      local fx = start_multi_kill_client()
      fx.at(7.0)
      fx.emit_kill(2)
      local multi = new_2d_sound_units(fx.units, 1)[1]
      local beforeEnter = #fx.units + 1
      fx.at(7.1)
      fx.emit_events({ { type = "red_name_enter", userId = "other", killStreak = 5 } })
      local enter = new_2d_sound_units(fx.units, beforeEnter)
      assert.are.equal(1, #enter)
      assert.are.equal(1, multi._raw.stops)
      assert.is_true(multi._raw.destroyed)
      assert.are.equal(0, #multi._raw.volumeHistory)
      assert.are.equal(0, enter[1]._raw.stops)
      assert.is_false(enter[1]._raw.destroyed)
      ClientInit.Destroy()
    end)
    announcer.releaseSec = oldRelease
    assert.is_true(ok, err)

    for _, setVolumeThrows in ipairs({ false, true }) do
      local fx = start_multi_kill_client({
        onCreateSound2d = function()
          return { noVolume = true, setVolumeThrows = setVolumeThrows }
        end,
      })
      fx.at(1.0)
      fx.emit_kill(2)
      local multi = new_2d_sound_units(fx.units, 1)[1]
      local beforeEnter = #fx.units + 1
      fx.at(1.1)
      fx.emit_events({ { type = "red_name_enter", userId = "other", killStreak = 5 } })
      local enter = new_2d_sound_units(fx.units, beforeEnter)
      assert.are.equal(1, #enter)
      assert.are.equal(1, multi._raw.stops, "音量控制失败时须在替代播报起播前立即停止旧声道")
      assert.is_true(multi._raw.destroyed, "音量控制失败时须在替代播报起播前立即销毁旧声道")
      assert.are.equal(1, multi._raw.destroys)
      assert.are.equal("official://audio/5793", enter[1]._raw.props.SoundId)
      assert.is_false(enter[1]._raw.destroyed)
      assert.are.equal(0, enter[1]._raw.stops)
      local stopOldIdx, destroyOldIdx, createNewIdx
      for i = 1, #fx.soundEventLog do
        local ev = fx.soundEventLog[i]
        if ev == "stop:official://audio/7531" then stopOldIdx = i
        elseif ev == "destroy:official://audio/7531" then destroyOldIdx = i
        elseif ev == "create:official://audio/5793" then createNewIdx = i end
      end
      assert.is_not_nil(stopOldIdx)
      assert.is_not_nil(destroyOldIdx)
      assert.is_not_nil(createNewIdx)
      assert.is_true(stopOldIdx < createNewIdx, "旧声道 Stop 须早于新声道创建")
      assert.is_true(destroyOldIdx < createNewIdx, "旧声道 Destroy 须早于新声道创建")
      ClientInit.Destroy()
    end
  end)

  it("ClientInit.Destroy 同时停止销毁在播与淡出声道并清空待播与信号连接", function()
    local fx = start_multi_kill_client()
    fx.at(8.0)
    fx.emit_kill(2)
    local multi = new_2d_sound_units(fx.units, 1)[1]
    local beforeEnter = #fx.units + 1
    fx.at(8.1)
    fx.emit_events({ { type = "red_name_enter", userId = "other", killStreak = 5 } })
    local enter = new_2d_sound_units(fx.units, beforeEnter)[1]
    assert.are.equal("official://audio/5793", enter._raw.props.SoundId)
    fx.at(8.12)
    fx.emit_kill(3)
    assert.are.equal(0, multi._raw.stops)
    assert.is_false(multi._raw.destroyed)
    assert.are.equal(1, multi._raw.Ended:count())
    assert.are.equal(1, enter._raw.Ended:count())
    ClientInit.Destroy()
    assert.are.equal(1, multi._raw.stops)
    assert.is_true(multi._raw.destroyed)
    assert.are.equal(1, enter._raw.stops)
    assert.is_true(enter._raw.destroyed)
    assert.are.equal(0, multi._raw.Ended:count())
    assert.are.equal(0, multi._raw.Stopped:count())
    assert.are.equal(0, enter._raw.Ended:count())
    assert.are.equal(0, enter._raw.Stopped:count())
    assert.are.equal(2, #new_2d_sound_units(fx.units, 1))
    multi._raw.Ended:Fire()
    enter._raw.Ended:Fire()
    assert.are.equal(2, #new_2d_sound_units(fx.units, 1))
  end)

  it("2D 与 3D SoundUnit 均不可用时红名降临降级为无句柄本地播放并由 Watchdog 推进待播多杀", function()
    local fx = start_multi_kill_client({ failSound2d = true, failSound3d = true })
    fx.at(1.0)
    fx.emit_events({ { type = "red_name_enter", userId = "other", killStreak = 5 } })
    assert.are.equal(0, #new_2d_sound_units(fx.units, 1))
    assert.are.equal(1, #fx.localSounds)
    assert.are.equal("official://audio/5793", fx.localSounds[1].audioId)
    fx.at(2.0)
    fx.emit_kill(2)
    assert.are.equal(1, #fx.localSounds, "降级在播期间待播多杀不得立即播放")
    fx.at(3.29)
    assert.are.equal(1, #fx.localSounds)
    fx.at(3.3)
    assert.are.equal(1, #fx.localSounds, "Watchdog 结束进入 GapTime")
    fx.at(3.4)
    assert.are.equal(2, #fx.localSounds)
    assert.are.equal("official://audio/7531", fx.localSounds[2].audioId)
  end)

  it("同 tick 红名降临→五杀→终结 只创建一次 5793 且终结立即抢占", function()
    local fx = start_multi_kill_client()
    fx.at(9.0)
    fx.emit_events({
      { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 },
      {
        type = "player_kill",
        killerId = "local",
        victimId = "red",
        multiKillCount = 5,
        suppressMultiKillPresentation = false,
        x = 3.0,
        y = 2.0,
        z = 0.0,
      },
      { type = "red_name_shutdown", killerId = "local", victimId = "red" },
    })
    local units = new_2d_sound_units(fx.units, 1)
    assert.are.equal(2, #units)
    assert.are.equal("official://audio/5793", units[1]._raw.props.SoundId)
    assert.are.equal("official://audio/5150", units[2]._raw.props.SoundId)
    assert.are.equal(0, #fx.localSounds)
    fx.at(9.03)
    assert.is_near(50, units[1]._raw.Volume, 1e-6)
    fx.at(9.06)
    assert.is_true(units[1]._raw.destroyed)
    assert.is_false(units[2]._raw.destroyed)
    assert.are.equal(1, units[1]._raw.stops)
  end)

  it("Announcer 待播多杀超过分类 TTL 3.2s 在帧步进时丢弃", function()
    local fx = start_multi_kill_client()
    fx.at(1.0)
    fx.emit_kill(2)
    local active = new_2d_sound_units(fx.units, 1)
    assert.are.equal(1, #active)
    assert.are.equal("official://audio/7531", active[1]._raw.props.SoundId)
    fx.at(1.1)
    fx.emit_kill(3)
    assert.are.equal(1, #new_2d_sound_units(fx.units, 1))
    fx.at(4.31)
    active[1]._raw.Ended:Fire()
    fx.at(4.42)
    assert.are.equal(1, #new_2d_sound_units(fx.units, 1), "超过 3.2s TTL 的待播多杀不得在 GapTime 后出队")
  end)

  it("Announcer 连杀待播项须覆盖前一条五杀实测时长与间隔，不得在自然完成与间隔结束前过期", function()
    local fx = start_multi_kill_client()
    fx.at(1.0)
    fx.emit_kill(5)
    local active = new_2d_sound_units(fx.units, 1)
    assert.are.equal(2, #active)

    local beforePending = #fx.units + 1
    fx.at(1.1)
    fx.emit_kill(6)
    assert.are.equal(0, #new_2d_sound_units(fx.units, beforePending))

    fx.at(2.53)
    active[2]._raw.Ended:Fire()
    fx.at(4.07)
    active[1]._raw.Ended:Fire()
    assert.are.equal(0, active[1]._raw.stops, "前一条五杀主语音须自然播完，不得被强制停止")
    fx.at(4.16)
    assert.are.equal(0, #new_2d_sound_units(fx.units, beforePending))
    fx.at(4.17)
    local pending = new_2d_sound_units(fx.units, beforePending)
    assert.are.equal(2, #pending, "后一条连杀不得在前一条五杀自然完成与间隔期间过期")
    assert.are.equal("official://audio/7533", pending[1]._raw.props.SoundId)
    assert.are.equal("official://audio/5793", pending[2]._raw.props.SoundId)
  end)

  it("Announcer 待播红名降临超过分类 TTL 2.5s 在帧步进时丢弃", function()
    local fx = start_multi_kill_client()
    fx.at(1.0)
    fx.emit_events({ { type = "red_name_enter", userId = "A", killStreak = 5 } })
    fx.at(1.1)
    fx.emit_events({ { type = "red_name_enter", userId = "B", killStreak = 5 } })
    assert.are.equal(1, #new_2d_sound_units(fx.units, 1))
    fx.at(4.0)
    fx.at(4.1)
    assert.are.equal(1, #new_2d_sound_units(fx.units, 1), "超过 2.5s TTL 的待播红名降临不得出队")
  end)

  it("Announcer 待播终结红名超过分类 TTL 3.0s 在帧步进时丢弃", function()
    local fx = start_multi_kill_client()
    fx.at(1.0)
    fx.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "A" } })
    fx.at(1.1)
    fx.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "B" } })
    assert.are.equal(1, #new_2d_sound_units(fx.units, 1))
    fx.at(4.2)
    fx.at(4.3)
    assert.are.equal(1, #new_2d_sound_units(fx.units, 1), "超过 3.0s TTL 的待播终结不得出队")
  end)

  it("Announcer 待播项在 expiresAt 当刻仍可出队，严格大于才过期", function()
    local fx = start_multi_kill_client()
    fx.at(1.0)
    fx.emit_kill(2)
    fx.at(1.1)
    fx.emit_kill(3)
    fx.at(4.2)
    new_2d_sound_units(fx.units, 1)[1]._raw.Ended:Fire()
    assert.are.equal(1, #new_2d_sound_units(fx.units, 1))
    fx.at(4.3)
    local after = new_2d_sound_units(fx.units, 1)
    assert.are.equal(2, #after)
    assert.are.equal("official://audio/7532", after[2]._raw.props.SoundId)
  end)

  it("Announcer 多杀待播折叠（升档、同档与降档）均保留最高档位并刷新 TTL", function()
    local fxUp = start_multi_kill_client()
    fxUp.at(1.0)
    fxUp.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "A" } })
    local activeUp = new_2d_sound_units(fxUp.units, 1)[1]
    fxUp.at(1.05)
    fxUp.emit_kill(6)
    fxUp.at(1.30)
    fxUp.emit_kill(7)
    assert.are.equal(1, #new_2d_sound_units(fxUp.units, 1), "折叠升档不得新建在播声道")
    fxUp.at(4.30)
    activeUp._raw.Ended:Fire()
    fxUp.at(4.39)
    assert.are.equal(1, #new_2d_sound_units(fxUp.units, 1), "GapTime 未到不得出队")
    fxUp.at(4.40)
    local upUnits = new_2d_sound_units(fxUp.units, 1)
    assert.are.equal(3, #upUnits, "7 杀折叠刷新 TTL 后须在 6 杀旧截止时间 4.25 之后仍能出队")
    assert.are.equal("official://audio/7533", upUnits[2]._raw.props.SoundId)
    assert.are.equal("official://audio/5793", upUnits[3]._raw.props.SoundId)

    local fxDown = start_multi_kill_client()
    fxDown.at(1.0)
    fxDown.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "A" } })
    local activeDown = new_2d_sound_units(fxDown.units, 1)[1]
    fxDown.at(1.05)
    fxDown.emit_kill(5)
    fxDown.at(1.30)
    fxDown.emit_kill(2)
    fxDown.at(4.30)
    activeDown._raw.Ended:Fire()
    fxDown.at(4.40)
    local downUnits = new_2d_sound_units(fxDown.units, 1)
    assert.are.equal(3, #downUnits, "低档多杀到达也须刷新待播 TTL 且保留最高 5 杀复合 cue")
    assert.are.equal("official://audio/7533", downUnits[2]._raw.props.SoundId)
    assert.are.equal("official://audio/5793", downUnits[3]._raw.props.SoundId)

    local fxEq = start_multi_kill_client()
    fxEq.at(1.0)
    fxEq.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "A" } })
    local activeEq = new_2d_sound_units(fxEq.units, 1)[1]
    fxEq.at(1.05)
    fxEq.emit_kill(5)
    fxEq.at(1.30)
    fxEq.emit_kill(5)
    fxEq.at(4.30)
    activeEq._raw.Ended:Fire()
    fxEq.at(4.40)
    local eqUnits = new_2d_sound_units(fxEq.units, 1)
    assert.are.equal(3, #eqUnits, "同档多杀到达也须刷新待播 TTL")
    assert.are.equal("official://audio/7533", eqUnits[2]._raw.props.SoundId)
    assert.are.equal("official://audio/5793", eqUnits[3]._raw.props.SoundId)
  end)

  it("Announcer 同级红名降临待播替换刷新 TTL", function()
    local fx = start_multi_kill_client()
    fx.at(1.0)
    fx.emit_events({ { type = "red_name_enter", userId = "A", killStreak = 5 } })
    fx.at(1.05)
    fx.emit_events({ { type = "red_name_enter", userId = "B", killStreak = 5 } })
    fx.at(1.2)
    fx.emit_events({ { type = "red_name_enter", userId = "C", killStreak = 5 } })
    assert.are.equal(1, #new_2d_sound_units(fx.units, 1))
    fx.at(3.5)
    assert.are.equal(1, #new_2d_sound_units(fx.units, 1))
    fx.at(3.6)
    local after = new_2d_sound_units(fx.units, 1)
    assert.are.equal(2, #after, "同级替换后的待播项须按替换时刻刷新 TTL")
    assert.are.equal("official://audio/5793", after[2]._raw.props.SoundId)
  end)

  it("Announcer 同级终结待播替换刷新 TTL", function()
    local fx = start_multi_kill_client()
    fx.at(1.0)
    fx.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "A" } })
    fx.at(1.05)
    fx.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "B" } })
    fx.at(1.2)
    fx.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "C" } })
    assert.are.equal(1, #new_2d_sound_units(fx.units, 1))
    local firstShutdown = new_2d_sound_units(fx.units, 1)[1]
    fx.at(4.03)
    firstShutdown._raw.Ended:Fire()
    assert.are.equal(1, #new_2d_sound_units(fx.units, 1))
    fx.at(4.14)
    local after = new_2d_sound_units(fx.units, 1)
    assert.are.equal(2, #after, "同级替换后的待播终结须按替换时刻刷新 TTL")
    assert.are.equal("official://audio/5150", after[2]._raw.props.SoundId)
  end)

  it("Announcer 本地阵亡事件（victimId == localId）立即取消待播本地多杀", function()
    local fx = start_multi_kill_client()
    fx.at(1.0)
    fx.emit_kill(2)
    assert.are.equal(1, #new_2d_sound_units(fx.units, 1))
    fx.at(1.1)
    fx.emit_kill(3)
    fx.at(1.2)
    fx.emit_events({
      { type = "player_kill", killerId = "enemy", victimId = "local", multiKillCount = 1, x = 0.0, y = 2.0, z = 0.0 },
    })
    fx.at(1.3)
    local active = new_2d_sound_units(fx.units, 1)[1]
    active._raw.Ended:Fire()
    fx.at(1.4)
    fx.at(2.0)
    assert.are.equal(1, #new_2d_sound_units(fx.units, 1), "本地阵亡后待播多杀不得再出队")
  end)

  it("Announcer 帧步进观测到本地 B_State=DEAD 时取消待播本地多杀", function()
    local fx = start_multi_kill_client()
    fx.at(1.0)
    fx.emit_kill(2)
    assert.are.equal(1, #new_2d_sound_units(fx.units, 1))
    fx.at(1.1)
    fx.emit_kill(3)
    fx.set_local_state(Config.PLAYER_STATE.DEAD)
    fx.at(1.15)
    fx.at(1.2)
    local active = new_2d_sound_units(fx.units, 1)[1]
    active._raw.Ended:Fire()
    fx.at(1.3)
    fx.at(2.0)
    assert.are.equal(1, #new_2d_sound_units(fx.units, 1), "B_State=DEAD 帧观测后待播多杀不得出队")
  end)

  it("Announcer 首次从击杀获知生命时保留同批红名 5793 去重", function()
    local fx = start_multi_kill_client()
    fx.at(1.0)
    fx.emit_events({
      { type = "red_name_enter", userId = "local", killStreak = 5 },
      {
        type = "player_kill", killerId = "local", killerLifeId = 10, victimId = "v5",
        multiKillCount = 5, killStreak = 5, becameRedName = true,
      },
    })
    local active = new_2d_sound_units(fx.units, 1)[1]
    assert.are.equal("official://audio/5793", active._raw.props.SoundId)
    active._raw.Ended:Fire()
    fx.at(1.2)
    assert.are.equal(1, count_2d_sound_id(fx.units, "official://audio/7533"))
    assert.are.equal(1, count_2d_sound_id(fx.units, "official://audio/5793"))
  end)

  it("Announcer 首次同步本地生命属性不取消当前待播", function()
    local fx = start_multi_kill_client()
    fx.at(1.0)
    fx.emit_kill(2)
    local active = new_2d_sound_units(fx.units, 1)[1]
    fx.emit_kill(3)
    fx.set_local_life(10)
    fx.set_local_state(Config.PLAYER_STATE.ALIVE)
    fx.at(1.1)
    active._raw.Ended:Fire()
    fx.at(1.3)
    assert.are.equal(1, count_2d_sound_id(fx.units, "official://audio/7532"))
  end)

  it("Announcer 无生命编号的复活仍取消上一命待播", function()
    local fx = start_multi_kill_client()
    fx.at(1.0)
    fx.emit_kill(2)
    local active = new_2d_sound_units(fx.units, 1)[1]
    fx.emit_kill(3)
    fx.emit_events({ { type = "player_respawn", userId = "local" } })
    assert.is_false(active._raw.destroyed)
    active._raw.Ended:Fire()
    fx.at(1.2)
    assert.are.equal(0, count_2d_sound_id(fx.units, "official://audio/7532"))
  end)

  it("Announcer 本地生命属性先到时取消旧待播，迟到阵亡仍无表现", function()
    local fx = start_multi_kill_client()
    fx.set_local_life(10)
    fx.set_local_state(Config.PLAYER_STATE.ALIVE)
    fx.at(1.0)
    fx.emit_kill(2, { killerLifeId = 10 })
    fx.at(1.1)
    fx.emit_kill(3, { killerLifeId = 10 })
    local active = new_2d_sound_units(fx.units, 1)[1]
    assert.are.equal("official://audio/7531", active._raw.props.SoundId)

    fx.set_local_life(11)
    local unitsBeforeDeath = #fx.units
    fx.emit_events({
      { type = "player_kill", killerId = "enemy", victimId = "local", lifeId = 10, serverTime = 1.1, x = 0, y = 2, z = 0 },
    })
    assert.are.equal(unitsBeforeDeath, #fx.units, "旧生命阵亡不得产生特效或音效")
    fx.at(1.2)
    assert.is_false(active._raw.destroyed, "生命切换不得取消已起播多杀")
    active._raw.Ended:Fire()
    fx.at(1.4)
    assert.are.equal(0, count_2d_sound_id(fx.units, "official://audio/7532"), "新生命已观测，旧待播不得出队")
  end)

  it("Announcer 复活先到时旧 DEAD、重复复活与旧阵亡不清新待播", function()
    local fx = start_multi_kill_client()
    fx.set_local_life(10)
    fx.set_local_state(Config.PLAYER_STATE.DEAD)
    fx.at(1.0)
    fx.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "other" } })
    local active = new_2d_sound_units(fx.units, 1)[1]
    assert.are.equal("official://audio/5150", active._raw.props.SoundId)
    local respawn = { type = "player_respawn", userId = "local", lifeId = 11, serverTime = 1.0 }
    fx.emit_events({ respawn })
    fx.emit_kill(2, { killerLifeId = 11 })
    fx.at(1.1)
    fx.set_local_life(11)
    fx.set_local_state(Config.PLAYER_STATE.ALIVE)
    fx.emit_events({ respawn, { type = "player_kill", killerId = "enemy", victimId = "local", lifeId = 10 } })
    assert.are.equal(1, #new_2d_sound_units(fx.units, 1), "全房终结在播期间新多杀应等待")
    active._raw.Ended:Fire()
    fx.at(1.3)
    assert.are.equal(1, count_2d_sound_id(fx.units, "official://audio/7531"), "旧 DEAD 样本不得取消新生命多杀")
  end)

  it("Announcer 属性先确认新生命时，首次同生命复活不清新待播", function()
    local fx = start_multi_kill_client()
    fx.set_local_life(10)
    fx.set_local_state(Config.PLAYER_STATE.ALIVE)
    fx.at(1.0)
    fx.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "other" } })
    local active = new_2d_sound_units(fx.units, 1)[1]
    fx.set_local_life(11)
    fx.at(1.1)
    fx.emit_kill(2, { killerLifeId = 11 })
    fx.emit_events({ { type = "player_respawn", userId = "local", lifeId = 11 } })
    active._raw.Ended:Fire()
    fx.at(1.3)
    assert.are.equal(1, count_2d_sound_id(fx.units, "official://audio/7531"))
  end)

  it("Announcer 已缓存权威生命时，无编号复活取消旧待播且新编号观测不二次重置", function()
    -- 已知生命 10：无 lifeId 复活被门控接受且缓存仍停在 10，须取消旧 M3 且不中断在播 M2
    local fx = start_multi_kill_client()
    fx.set_local_life(10)
    fx.set_local_state(Config.PLAYER_STATE.ALIVE)
    fx.at(1.00)
    fx.emit_kill(2, { killerLifeId = 10 })
    local active = new_2d_sound_units(fx.units, 1)[1]
    assert.are.equal("official://audio/7531", active._raw.props.SoundId)
    fx.emit_kill(3, { killerLifeId = 10 })
    fx.at(1.01)
    fx.emit_events({ { type = "player_respawn", userId = "local", serverTime = 1.01 } })
    assert.is_false(active._raw.destroyed, "无编号复活不得中断已在播的 M2")
    active._raw.Ended:Fire()
    fx.at(1.20)
    assert.are.equal(0, count_2d_sound_id(fx.units, "official://audio/7532"), "已缓存 life=10 时无编号复活须取消旧 M3")
    ClientInit.Destroy()

    -- 续态：无编号复活后入队新待播，重复/旧时刻复活被拒绝、随后观测到新编号 11 不二次重置，再切 12 正常重置
    local fx2 = start_multi_kill_client()
    fx2.set_local_life(10)
    fx2.set_local_state(Config.PLAYER_STATE.ALIVE)
    fx2.at(1.00)
    fx2.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "other" } })
    local roomS = new_2d_sound_units(fx2.units, 1)[1]
    fx2.emit_kill(3, { killerLifeId = 10 })
    fx2.at(1.01)
    fx2.emit_events({ { type = "player_respawn", userId = "local", serverTime = 1.01 } })
    fx2.at(1.05)
    fx2.emit_kill(2)
    fx2.emit_events({
      { type = "player_respawn", userId = "local", serverTime = 1.01 },
      { type = "player_respawn", userId = "local", serverTime = 0.99 },
      { type = "player_respawn", userId = "local", lifeId = 10, serverTime = 1.06 },
    })
    fx2.set_local_life(11)
    fx2.at(1.10)
    roomS._raw.Ended:Fire()
    fx2.at(1.25)
    assert.are.equal(1, count_2d_sound_id(fx2.units, "official://audio/7531"), "新编号 11 首次观测不得二次重置并取消新待播 M2")
    assert.are.equal(0, count_2d_sound_id(fx2.units, "official://audio/7532"), "旧生命 M3 不得播放")

    local activeNewM2 = new_2d_sound_units(fx2.units, 1)[2]
    fx2.emit_kill(3, { killerLifeId = 11 })
    fx2.set_local_life(12)
    fx2.at(1.30)
    activeNewM2._raw.Ended:Fire()
    fx2.at(1.45)
    assert.are.equal(0, count_2d_sound_id(fx2.units, "official://audio/7532"), "绑定 11 后切到 12 须正常取消旧待播 M3")
    ClientInit.Destroy()
  end)

  it("Announcer 无编号复活后旧生命阵亡证据不清新生命待播，后续真实阵亡仍取消", function()
    local function setup_post_lifeless_respawn()
      local fx = start_multi_kill_client()
      fx.set_local_life(10)
      fx.set_local_state(Config.PLAYER_STATE.ALIVE)
      fx.at(1.00)
      fx.emit_events({
        { type = "player_kill", killerId = "enemy", victimId = "local", lifeId = 10, serverTime = 1.00, x = 0, y = 2, z = 0 },
      })
      fx.emit_events({ { type = "player_respawn", userId = "local", serverTime = 1.01 } })
      fx.at(1.02)
      local beforeRoomS = #fx.units + 1
      fx.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "other" } })
      local roomS = new_2d_sound_units(fx.units, beforeRoomS)
      assert.are.equal(1, #roomS)
      assert.are.equal("official://audio/5150", roomS[1]._raw.props.SoundId)
      return fx, roomS[1]
    end

    -- 正例：已知生命 10 带编号阵亡后收到无编号复活（属性仍停 10），旧命 DEAD 证据不得清掉新待播 M2；共享门控仍拦旧命受击
    local fx, roomS = setup_post_lifeless_respawn()
    local unitsBeforeStaleHit = #fx.units
    fx.emit_events({
      { type = "player_hit", attackerId = "enemy", victimId = "local", lifeId = 10, damage = 20, x = 0, y = 2, z = 0 },
    })
    assert.are.equal(unitsBeforeStaleHit, #fx.units, "共享 EventGate 仍须按旧命 deadLife=10 过滤旧目标受击表现")
    fx.at(1.05)
    fx.emit_kill(2)
    assert.are.equal(1, #new_2d_sound_units(fx.units, 1), "全房终结在播时新生命多杀仅入待播")
    fx.at(1.10)
    local beforeM2 = #fx.units + 1
    roomS._raw.Ended:Fire()
    fx.at(1.20)
    local played = new_2d_sound_units(fx.units, beforeM2)
    assert.are.equal(1, #played, "无编号复活后旧生命 DEAD 证据不得取消新待播 M2")
    assert.are.equal("official://audio/7531", played[1]._raw.props.SoundId)
    ClientInit.Destroy()

    -- 负对照 A：复活后再次被接受的本地无编号阵亡立即取消新待播，并恢复帧步进阵亡取消且保留条件红名原 TTL
    local fxPostDeath, roomSDeath = setup_post_lifeless_respawn()
    fxPostDeath.at(1.05)
    fxPostDeath.emit_kill(5, { killStreak = 5, becameRedName = true })
    fxPostDeath.at(1.06)
    fxPostDeath.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    fxPostDeath.at(1.08)
    fxPostDeath.emit_events({
      { type = "player_kill", killerId = "enemy", victimId = "local", serverTime = 1.08, x = 0, y = 2, z = 0 },
    })
    assert.is_false(roomSDeath._raw.destroyed, "本地阵亡不得中断全房终结在播")
    fxPostDeath.at(1.12)
    local beforeAlt = #fxPostDeath.units + 1
    roomSDeath._raw.Ended:Fire()
    fxPostDeath.at(1.25)
    local altPlayed = new_2d_sound_units(fxPostDeath.units, beforeAlt)
    assert.are.equal(1, #altPlayed, "复活后再次阵亡须取消本地待播 M5 并按原 TTL 保留条件全房红名")
    assert.are.equal("official://audio/5793", altPlayed[1]._raw.props.SoundId)
    -- 已解除旧命忽略窗口后，同帧残留阵亡态下再次入队的本地待播也须在帧步进被取消
    fxPostDeath.emit_kill(2)
    fxPostDeath.at(1.26)
    local beforeBlockedM2 = #fxPostDeath.units + 1
    altPlayed[1]._raw.Ended:Fire()
    fxPostDeath.at(1.40)
    assert.are.equal(0, #new_2d_sound_units(fxPostDeath.units, beforeBlockedM2), "复活后真实阵亡须解除旧命忽略，帧步进继续取消本地待播")
    ClientInit.Destroy()

    -- 负对照 B：等待新编号期间收到权威新生命 hud_stats DEAD(lifeId=11)，帧步进必须取消新待播
    local fxHudDead, roomSHud = setup_post_lifeless_respawn()
    fxHudDead.at(1.05)
    fxHudDead.emit_kill(2)
    fxHudDead.emit_state({
      kind = "hud_stats",
      state = Config.PLAYER_STATE.DEAD,
      lifeId = 11,
      serverTime = 1.06,
      health = 0,
      maxHealth = 100,
    })
    fxHudDead.at(1.08)
    local beforeHudDead = #fxHudDead.units + 1
    roomSHud._raw.Ended:Fire()
    fxHudDead.at(1.20)
    assert.are.equal(0, #new_2d_sound_units(fxHudDead.units, beforeHudDead), "新生命权威 hud_stats DEAD(11) 必须取消待播 M2")
    ClientInit.Destroy()

    -- 负对照 C：常规观测新编号 11(ALIVE) 保留新待播 M2，随后新生命 11 切 DEAD 取消后续待播 M3
    local fxReconcile, roomSRec = setup_post_lifeless_respawn()
    fxReconcile.at(1.05)
    fxReconcile.emit_kill(2)
    fxReconcile.set_local_life(11)
    fxReconcile.set_local_state(Config.PLAYER_STATE.ALIVE)
    fxReconcile.at(1.08)
    local beforeRecM2 = #fxReconcile.units + 1
    roomSRec._raw.Ended:Fire()
    fxReconcile.at(1.20)
    local recM2 = new_2d_sound_units(fxReconcile.units, beforeRecM2)
    assert.are.equal(1, #recM2, "首次观测新编号 11(ALIVE) 不得取消新待播 M2")
    assert.are.equal("official://audio/7531", recM2[1]._raw.props.SoundId)
    fxReconcile.emit_kill(3, { killerLifeId = 11 })
    fxReconcile.set_local_state(Config.PLAYER_STATE.DEAD)
    fxReconcile.at(1.25)
    local beforeRecM3 = #fxReconcile.units + 1
    recM2[1]._raw.Ended:Fire()
    fxReconcile.at(1.40)
    assert.are.equal(0, #new_2d_sound_units(fxReconcile.units, beforeRecM3), "观测 11 后真实阵亡必须取消待播 M3")
    ClientInit.Destroy()
  end)

  it("Announcer 无编号复活等待新编号期间，旧命带编号阵亡重放或迟到首达不得清旧命标记、批晋升归属或新待播", function()
    local function run_case(opts)
      local fx = start_multi_kill_client()
      fx.set_local_life(10)
      fx.set_local_state(Config.PLAYER_STATE.ALIVE)
      fx.at(1.00)
      if opts.initialHudDead then
        fx.emit_state({
          kind = "hud_stats",
          state = Config.PLAYER_STATE.DEAD,
          lifeId = 10,
          serverTime = 1.00,
          health = 0,
          maxHealth = 100,
        })
      else
        fx.emit_events({
          { type = "player_kill", killerId = "enemy", victimId = "local", lifeId = 10, serverTime = 1.00, x = 0, y = 2, z = 0 },
        })
      end
      fx.emit_events({ { type = "player_respawn", userId = "local", serverTime = 1.01 } })
      fx.at(1.02)
      local beforeRoomS = #fx.units + 1
      fx.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "other" } })
      local roomS = new_2d_sound_units(fx.units, beforeRoomS)[1]
      assert.are.equal("official://audio/5150", roomS._raw.props.SoundId)
      fx.at(1.05)
      fx.emit_kill(2)
      if opts.injectDeath ~= nil then
        fx.at(1.07)
        fx.emit_events({ opts.injectDeath })
      end
      -- 补走一帧验证旧命阵亡抑制标记未被误清
      fx.at(1.09)
      local beforeM2 = #fx.units + 1
      roomS._raw.Ended:Fire()
      fx.at(1.20)
      local played = new_2d_sound_units(fx.units, beforeM2)
      local m2Count = 0
      for _, unit in ipairs(played) do
        if unit._raw.props.SoundId == "official://audio/7531" then
          m2Count = m2Count + 1
        end
      end
      ClientInit.Destroy()
      return m2Count
    end

    -- 基线对照：无重放 -> 1 x 7531
    assert.are.equal(1, run_case({}), "无重放基线须正常出队新待播 M2")
    -- 复现 1：已观测 life10 阵亡事件并无编号复活后，重放旧命带编号阵亡(lifeId=10, serverTime=1.00)不得清旧命标记或取消 M2
    assert.are.equal(1, run_case({
      injectDeath = { type = "player_kill", killerId = "enemy", victimId = "local", lifeId = 10, serverTime = 1.00, x = 0, y = 2, z = 0 },
    }), "重放旧命带编号阵亡不得取消新待播 M2 或清旧命抑制标记")
    -- 复现 2：HUD DEAD(life10@1.00) 后无编号复活，迟到首达的旧命带编号阵亡(lifeId=10, serverTime=1.00)同样不得取消 M2
    assert.are.equal(1, run_case({
      initialHudDead = true,
      injectDeath = { type = "player_kill", killerId = "enemy", victimId = "local", lifeId = 10, serverTime = 1.00, x = 0, y = 2, z = 0 },
    }), "HUD DEAD 后迟到首达的旧命阵亡不得取消新待播 M2")
    -- 负对照 A：复活后新接受的无编号阵亡(serverTime=1.08)仍立即取消 M2
    assert.are.equal(0, run_case({
      injectDeath = { type = "player_kill", killerId = "enemy", victimId = "local", serverTime = 1.08, x = 0, y = 2, z = 0 },
    }), "复活后真实无编号阵亡须取消新待播 M2")
    -- 负对照 B：复活后新接受的带新编号阵亡(lifeId=11, serverTime=1.08)仍立即取消 M2
    assert.are.equal(0, run_case({
      injectDeath = { type = "player_kill", killerId = "enemy", victimId = "local", lifeId = 11, serverTime = 1.08, x = 0, y = 2, z = 0 },
    }), "复活后新生命带编号阵亡(life11)须取消新待播 M2")

    -- 批晋升归属保护：无编号复活后同批夹带旧命阵亡(life10@1.00)，不得清空同批受抑制五杀晋升归属
    local fxBatch = start_multi_kill_client()
    fxBatch.set_local_life(10)
    fxBatch.set_local_state(Config.PLAYER_STATE.ALIVE)
    fxBatch.at(1.00)
    fxBatch.emit_events({
      { type = "player_kill", killerId = "enemy", victimId = "local", lifeId = 10, serverTime = 1.00, x = 0, y = 2, z = 0 },
    })
    fxBatch.emit_events({ { type = "player_respawn", userId = "local", serverTime = 1.01 } })
    fxBatch.at(1.05)
    local beforeBatch = #fxBatch.units + 1
    fxBatch.emit_events({
      { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 },
      {
        type = "player_kill", killerId = "local", victimId = "v5",
        isMutualKill = false, multiKillCount = 5, suppressMultiKillPresentation = true,
        killStreak = 5, becameRedName = true, serverTime = 1.05, x = 3, y = 2, z = 0,
      },
      { type = "player_kill", killerId = "enemy", victimId = "local", lifeId = 10, serverTime = 1.00, x = 0, y = 2, z = 0 },
      {
        type = "player_kill", killerId = "local", victimId = "v6",
        isMutualKill = false, multiKillCount = 6, suppressMultiKillPresentation = false,
        killStreak = 6, becameRedName = false, serverTime = 1.05, x = 4, y = 2, z = 0,
      },
    })
    local batchE = new_2d_sound_units(fxBatch.units, beforeBatch)
    assert.are.equal(1, #batchE)
    assert.are.equal("official://audio/5793", batchE[1]._raw.props.SoundId)
    local beforeM6 = #fxBatch.units + 1
    fxBatch.at(1.10)
    batchE[1]._raw.Ended:Fire()
    fxBatch.at(1.25)
    local m6Units = new_2d_sound_units(fxBatch.units, beforeM6)
    assert.are.equal(1, #m6Units, "旧命阵亡重放不得清空同批受抑制五杀晋升归属或取消待播 M6")
    assert.are.equal("official://audio/7533", m6Units[1]._raw.props.SoundId)
    ClientInit.Destroy()
  end)

  it("Announcer 仅以晚于无编号复活的权威 HUD DEAD 采样取消新待播 M2，原始无时刻阵亡不得被当作旧样本", function()
    local function run_case(opts)
      local fx = start_multi_kill_client()
      fx.at(1.00)
      if opts.initialHudDead then
        fx.emit_state({
          kind = "hud_stats",
          state = Config.PLAYER_STATE.DEAD,
          lifeId = opts.hudLifeId,
          serverTime = 1.00,
          health = 0,
          maxHealth = 100,
        })
      end
      fx.emit_events({ { type = "player_respawn", userId = "local", serverTime = 1.01 } })
      fx.at(1.02)
      local beforeRoomS = #fx.units + 1
      fx.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "other" } })
      local roomS = new_2d_sound_units(fx.units, beforeRoomS)[1]
      assert.are.equal("official://audio/5150", roomS._raw.props.SoundId)
      fx.at(1.05)
      fx.emit_kill(2)
      if opts.lateHudDead then
        fx.at(1.08)
        fx.emit_state({
          kind = "hud_stats",
          state = Config.PLAYER_STATE.DEAD,
          lifeId = opts.hudLifeId,
          serverTime = 1.08,
          health = 0,
          maxHealth = 100,
        })
      end
      if opts.rawLocalDead then
        fx.at(1.07)
        if opts.rawLocalLife ~= nil then
          fx.set_local_life(opts.rawLocalLife)
        end
        fx.set_local_state(Config.PLAYER_STATE.DEAD)
      end
      if opts.newLifeUnnumberedKill then
        fx.at(1.06)
        fx.emit_events({
          { type = "player_kill", killerId = "enemy", victimId = "local", serverTime = 1.06, x = 0, y = 2, z = 0 },
        })
        -- 新生命阵亡后同窗内若再有本地 M2 入队，帧步进不得因旧 HUD DEAD(1.00) 掩盖当前 pending 阵亡
        fx.at(1.07)
        fx.emit_kill(2)
      end
      fx.at(1.09)
      local beforeM2 = #fx.units + 1
      roomS._raw.Ended:Fire()
      fx.at(1.20)
      local played = new_2d_sound_units(fx.units, beforeM2)
      local m2Count = 0
      for _, unit in ipairs(played) do
        if unit._raw.props.SoundId == "official://audio/7531" then
          m2Count = m2Count + 1
        end
      end
      ClientInit.Destroy()
      return m2Count
    end

    assert.are.equal(1, run_case({}), "无 HUD DEAD 样本时新待播 M2 须正常出队")
    assert.are.equal(1, run_case({ initialHudDead = true, hudLifeId = 0 }),
      "复活前无编号 HUD DEAD(lifeId=0@1.00) 不得持续取消复活后新待播 M2")
    assert.are.equal(1, run_case({ initialHudDead = true }),
      "缺省 lifeId 的旧 HUD DEAD 同样不得持续取消复活后新待播 M2")
    assert.are.equal(0, run_case({ initialHudDead = true, hudLifeId = 0, lateHudDead = true }),
      "复活后真实无编号 HUD DEAD(lifeId=0@1.08) 须取消新待播 M2")
    assert.are.equal(0, run_case({ lateHudDead = true }),
      "无旧样本时真实无编号 HUD DEAD(1.08) 仍须取消新待播 M2")
    assert.are.equal(0, run_case({ initialHudDead = true, hudLifeId = 0, rawLocalDead = true }),
      "旧 HUD DEAD 之后的原始无时刻本地 DEAD 不得被误判为旧样本")
    assert.are.equal(0, run_case({ initialHudDead = true, hudLifeId = 0, rawLocalDead = true, rawLocalLife = 11 }),
      "旧 HUD DEAD 之后的新编号当前本地阵亡不得被旧样本时刻掩盖")
    assert.are.equal(0, run_case({ initialHudDead = true, hudLifeId = 0, newLifeUnnumberedKill = true }),
      "旧 HUD DEAD 后发生新生命无编号击杀，帧步进不得将当前 pending 阵亡误当旧 HUD 样本")
  end)

  it("Announcer 无编号复活且尚无生命基线时，仅以可信正时刻忽略迟到编号阵亡且不让 EventGate.deadLife 污染后续帧", function()
    local function run_case(opts)
      local fx = start_multi_kill_client()
      if opts.cachedLife ~= nil then
        fx.set_local_life(opts.cachedLife)
        fx.set_local_state(Config.PLAYER_STATE.ALIVE)
      end
      fx.at(1.00)
      fx.emit_events({ { type = "player_respawn", userId = "local", serverTime = 1.01 } })
      fx.at(1.02)
      local beforeRoomS = #fx.units + 1
      fx.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "other" } })
      local roomS = new_2d_sound_units(fx.units, beforeRoomS)[1]
      assert.are.equal("official://audio/5150", roomS._raw.props.SoundId)
      fx.at(1.05)
      fx.emit_kill(2)
      local victimEffects = 0
      if opts.death ~= nil then
        fx.at(1.07)
        local beforeDeath = #fx.units + 1
        fx.emit_events({ opts.death })
        for i = beforeDeath, #fx.units do
          if fx.units[i]._raw.unitType == "EffectUnit" then
            victimEffects = victimEffects + 1
          end
        end
      end
      if opts.followUpDeath ~= nil then
        fx.at(1.08)
        fx.emit_events({ opts.followUpDeath })
      end
      fx.at(1.09)
      local beforeM2 = #fx.units + 1
      roomS._raw.Ended:Fire()
      fx.at(1.20)
      local played = new_2d_sound_units(fx.units, beforeM2)
      local m2Count = 0
      for _, unit in ipairs(played) do
        if unit._raw.props.SoundId == "official://audio/7531" then
          m2Count = m2Count + 1
        end
      end
      ClientInit.Destroy()
      return m2Count, victimEffects
    end

    assert.are.equal(1, run_case({}), "无编号复活后无迟到阵亡时新待播 M2 须正常出队")
    local staleM2, staleEffects = run_case({
      death = { type = "player_kill", killerId = "enemy", victimId = "local", lifeId = 10, serverTime = 0.99, x = 0, y = 2, z = 0 },
    })
    assert.are.equal(1, staleM2, "无生命基线时迟到编号阵亡(life10@0.99) 不得取消 M2 或在后续帧被 EventGate.deadLife 污染")
    assert.are.equal(1, staleEffects, "仅调整 Announcer 判旧，不得改变共享 EventGate 接收与既有视觉表现决策")
    assert.are.equal(0, run_case({
      death = { type = "player_kill", killerId = "enemy", victimId = "local", lifeId = 10, serverTime = 1.08, x = 0, y = 2, z = 0 },
    }), "无生命基线时复活后的首个当前编号阵亡(life10@1.08) 仍须取消 M2")
    assert.are.equal(0, run_case({
      death = { type = "player_kill", killerId = "enemy", victimId = "local", lifeId = 10, serverTime = 1.01, x = 0, y = 2, z = 0 },
    }), "无生命基线时与复活同刻的编号阵亡(life10@1.01) 仍视作当前阵亡并取消 M2")
    assert.are.equal(0, run_case({
      death = { type = "player_kill", killerId = "enemy", victimId = "local", lifeId = 10, x = 0, y = 2, z = 0 },
    }), "无时刻的编号阵亡保持正常编号权威，不得被接收时刻误判为旧")
    assert.are.equal(0, run_case({
      death = { type = "player_kill", killerId = "enemy", victimId = "local", lifeId = 10, serverTime = 0.99, x = 0, y = 2, z = 0 },
      followUpDeath = { type = "player_kill", killerId = "enemy", victimId = "local", lifeId = 11, serverTime = 1.08, x = 0, y = 2, z = 0 },
    }), "忽略旧编号阵亡(life10@0.99) 后，新生命真实编号阵亡(life11@1.08) 仍须取消 M2")
    assert.are.equal(0, run_case({
      cachedLife = 10,
      death = { type = "player_kill", killerId = "enemy", victimId = "local", lifeId = 11, serverTime = 0.99, x = 0, y = 2, z = 0 },
    }), "已有生命基线时更高编号(life11)按编号权威胜出，旧时刻不得否决新代")
  end)

  it("Announcer 无编号复活且尚无生命基线时，旧批 [E,M5(life10@0.99)] 归属旧命不剥离新命 5793 且不建当前生命", function()
    local function run_promo_case(opts)
      local fx = start_multi_kill_client()
      if opts.cachedLife ~= nil then
        fx.set_local_life(opts.cachedLife)
        fx.set_local_state(Config.PLAYER_STATE.ALIVE)
      end
      fx.at(1.00)
      fx.emit_events({ { type = "player_respawn", userId = "local", serverTime = 1.01 } })
      if opts.victimGateLife ~= nil then
        fx.emit_events({ { type = "player_respawn", userId = "v5", lifeId = opts.victimGateLife, serverTime = 1.01 } })
      end
      fx.at(1.02)
      local beforeBatch = #fx.units + 1
      fx.emit_events({
        { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 },
        {
          type = "player_kill", killerId = "local", killerLifeId = opts.promoLifeId, victimId = "v5", lifeId = 20,
          multiKillCount = 5, suppressMultiKillPresentation = false, killStreak = 5, becameRedName = true,
          serverTime = opts.promoServerTime, x = 3, y = 2, z = 0,
        },
      })
      local batchEffects = 0
      for i = beforeBatch, #fx.units do
        if fx.units[i]._raw.unitType == "EffectUnit" then
          batchEffects = batchEffects + 1
        end
      end
      local firstE = new_2d_sound_units(fx.units, beforeBatch)
      assert.are.equal(1, #firstE)
      assert.are.equal("official://audio/5793", firstE[1]._raw.props.SoundId)
      fx.at(1.10)
      firstE[1]._raw.Ended:Fire()
      fx.at(1.25)
      fx.emit_kill(5, {
        victimId = "v6",
        lifeId = 30,
        killerLifeId = opts.nextKillLifeId or 11,
        killStreak = 5,
        becameRedName = true,
        serverTime = 1.25,
      })
      local ids = {}
      for _, unit in ipairs(new_2d_sound_units(fx.units, 1)) do
        ids[#ids + 1] = unit._raw.props.SoundId
      end
      ClientInit.Destroy()
      return ids, batchEffects
    end

    -- 核心复现：无生命基线 + 受害者 v5 已在 life21 拒绝 life20；旧批 [E,M5(10@0.99)] 归属旧命，后续 life11 M5 完整播 7533+5793
    local staleIds, staleVictimFx = run_promo_case({
      victimGateLife = 21,
      promoLifeId = 10,
      promoServerTime = 0.99,
      nextKillLifeId = 11,
    })
    assert.are.equal(0, staleVictimFx, "已拒绝的旧受害者 life20 必须保持拒绝")
    assert.are.same({ "official://audio/5793", "official://audio/7533", "official://audio/5793" }, staleIds,
      "无生命基线时旧批 [E,M5(10@0.99)] 须识别为旧命来源，不得剥离后续 life11 M5 的 5793")

    -- 对照 A：同刻(1.01)与复活后真实当前晋升(1.05) 归属当前生命，正常剥离同命 M5 的 5793
    local exactIds, exactVictimFx = run_promo_case({
      victimGateLife = 21,
      promoLifeId = 10,
      promoServerTime = 1.01,
      nextKillLifeId = 10,
    })
    assert.are.equal(0, exactVictimFx)
    assert.are.same({ "official://audio/5793", "official://audio/7533" }, exactIds,
      "与复活同刻(1.01)的晋升属于当前生命，须正常去重同命 M5 的 5793")

    local currentIds = run_promo_case({
      victimGateLife = 21,
      promoLifeId = 10,
      promoServerTime = 1.05,
      nextKillLifeId = 10,
    })
    assert.are.same({ "official://audio/5793", "official://audio/7533" }, currentIds,
      "复活后真实当前晋升(1.05) 须正常去重同命 M5 的 5793")

    -- 对照 B：旧批受害者未被拒时，旧批 M5(10@0.99) 同样不得入队、不得建立当前生命或剥离新命 5793
    local acceptedVictimIds = run_promo_case({
      promoLifeId = 10,
      promoServerTime = 0.99,
      nextKillLifeId = 11,
    })
    assert.are.same({ "official://audio/5793", "official://audio/7533", "official://audio/5793" }, acceptedVictimIds,
      "旧批受害者被共享门控接收时，旧命 M5(10@0.99) 仍不得入队、建立当前生命或剥离后续 life11 的 5793")

    -- 对照 C：已有基线 life10 时更高编号 life11 即使携带旧时刻 0.99 也按编号权威归属当前生命
    local numberedWinsIds = run_promo_case({
      cachedLife = 10,
      victimGateLife = 21,
      promoLifeId = 11,
      promoServerTime = 0.99,
      nextKillLifeId = 11,
    })
    assert.are.same({ "official://audio/5793", "official://audio/7533" }, numberedWinsIds,
      "已有生命基线时更高编号(life11)按编号权威胜出，旧时刻不得误判为旧命")
  end)

  it("Announcer 无生命基线时迟到编号本地目标 HUD 或事件不得误锁 observedLifeId 取消新待播 M2", function()
    local function run_case(opts)
      local fx = start_multi_kill_client()
      fx.at(1.00)
      fx.emit_events({ { type = "player_respawn", userId = "local", serverTime = 1.01 } })
      fx.at(1.02)
      local beforeRoomS = #fx.units + 1
      fx.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "other" } })
      local roomS = new_2d_sound_units(fx.units, beforeRoomS)[1]
      assert.are.equal("official://audio/5150", roomS._raw.props.SoundId)
      fx.at(1.05)
      fx.emit_kill(2)
      if opts.hudDead then
        fx.at(1.07)
        fx.emit_state({
          kind = "hud_stats",
          state = Config.PLAYER_STATE.DEAD,
          lifeId = opts.hudLifeId,
          serverTime = opts.hudServerTime,
          health = 0,
          maxHealth = 100,
        })
      end
      if opts.targetHit then
        fx.at(1.07)
        fx.emit_events({
          { type = "player_hit", attackerId = "enemy", victimId = "local", lifeId = opts.targetHit.lifeId, serverTime = opts.targetHit.serverTime, damage = 20, x = 0, y = 2, z = 0 },
        })
        if opts.targetKill then
          fx.at(1.08)
          fx.emit_events({
            { type = "player_kill", killerId = "enemy", victimId = "local", lifeId = opts.targetKill.lifeId, serverTime = opts.targetKill.serverTime, x = 0, y = 2, z = 0 },
          })
        end
      end
      fx.at(1.09)
      local beforeM2 = #fx.units + 1
      roomS._raw.Ended:Fire()
      fx.at(1.20)
      local played = new_2d_sound_units(fx.units, beforeM2)
      local m2Count = 0
      for _, unit in ipairs(played) do
        if unit._raw.props.SoundId == "official://audio/7531" then
          m2Count = m2Count + 1
        end
      end
      ClientInit.Destroy()
      return m2Count
    end

    assert.are.equal(1, run_case({ hudDead = true, hudLifeId = 10, hudServerTime = 1.00 }),
      "复活前迟到编号 hud_stats DEAD(life10@1.00) 不得在帧步进误锁 observedLifeId 并取消新待播 M2")
    assert.are.equal(0, run_case({ hudDead = true, hudLifeId = 10, hudServerTime = 1.08 }),
      "复活后真实编号 hud_stats DEAD(life10@1.08) 须取消新待播 M2")
    assert.are.equal(0, run_case({ hudDead = true, hudLifeId = 11, hudServerTime = 1.08 }),
      "复活后真实新编号 hud_stats DEAD(life11@1.08) 须取消新待播 M2")
    assert.are.equal(1, run_case({
      targetHit = { lifeId = 10, serverTime = 0.99 },
      targetKill = { lifeId = 10, serverTime = 0.99 },
    }), "迟到编号本地 player_hit(life10@0.99)+player_kill(life10@0.99) 不得误锁 observedLifeId 或取消新待播 M2")
    assert.are.equal(0, run_case({
      targetHit = { lifeId = 10, serverTime = 0.99 },
      targetKill = { lifeId = 11, serverTime = 1.08 },
    }), "旧编号本地受击(life10@0.99) 后真实新编号阵亡(life11@1.08) 仍须取消新待播 M2")
  end)

  it("Announcer 无生命基线时，受保护受击/本地来源/旧编号复活/过期护盾入口不得误锁生命基线", function()
    local function run_ingress_case(opts)
      local fx = start_multi_kill_client()
      if opts.cachedLife ~= nil then
        fx.set_local_life(opts.cachedLife)
        fx.set_local_state(Config.PLAYER_STATE.ALIVE)
      elseif opts.localAlive then
        fx.set_local_state(Config.PLAYER_STATE.ALIVE)
      end
      if opts.protectedEnd ~= nil then
        fx.set_local_attr(Config.ATTRS.PROTECTED_END, opts.protectedEnd)
      end
      fx.at(1.00)
      fx.emit_events({ { type = "player_respawn", userId = "local", serverTime = 1.01 } })
      fx.at(1.02)
      local beforeRoomS = #fx.units + 1
      fx.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "other" } })
      local roomS = new_2d_sound_units(fx.units, beforeRoomS)[1]
      assert.are.equal("official://audio/5150", roomS._raw.props.SoundId)
      fx.at(1.05)
      if opts.skipCurrentM2 ~= true then
        fx.emit_kill(2)
      end
      local probeUnits = 0
      if opts.probeEvent ~= nil then
        local beforeProbe = #fx.units
        fx.emit_events({ opts.probeEvent })
        probeUnits = #fx.units - beforeProbe
      end
      -- 中间帧步进：若共享门控推进到旧生命 10 而 Announcer 未记旧，此处会误锁 observedLifeId=10
      fx.at(1.06)
      if opts.followUpEvent ~= nil then
        fx.at(1.07)
        fx.emit_events({ opts.followUpEvent })
      end
      if opts.secondFollowUp ~= nil then
        fx.at(1.08)
        fx.emit_events({ opts.secondFollowUp })
      end
      fx.at(1.09)
      local beforeM2 = #fx.units + 1
      roomS._raw.Ended:Fire()
      fx.at(1.20)
      local played = new_2d_sound_units(fx.units, beforeM2)
      local m2Count = 0
      for _, unit in ipairs(played) do
        if unit._raw.props.SoundId == "official://audio/7531" then
          m2Count = m2Count + 1
        end
      end
      ClientInit.Destroy()
      return m2Count, probeUnits
    end

    local oldKill = { type = "player_kill", killerId = "enemy", victimId = "local", lifeId = 10, serverTime = 0.99, x = 0, y = 2, z = 0 }
    local newKill = { type = "player_kill", killerId = "enemy", victimId = "local", lifeId = 11, serverTime = 1.08, x = 0, y = 2, z = 0 }

    -- 1. 受保护期被视觉拦截的旧编号本地受击(life10@0.99) 保持被拦且不误锁基线
    local protM2, protUnits = run_ingress_case({
      localAlive = true,
      protectedEnd = 1.06,
      probeEvent = { type = "player_hit", attackerId = "enemy", victimId = "local", lifeId = 10, serverTime = 0.99, damage = 20, x = 0, y = 2, z = 0 },
      followUpEvent = oldKill,
    })
    assert.are.equal(0, protUnits, "受保护期旧编号本地受击必须继续被视觉/音频拦截")
    assert.are.equal(1, protM2, "受保护被拦旧编号受击后跨帧再收旧阵亡不得误锁基线或取消 M2")
    assert.are.equal(1, (run_ingress_case({
      localAlive = true,
      probeEvent = { type = "player_hit", attackerId = "enemy", victimId = "local", lifeId = 10, serverTime = 0.99, damage = 20, x = 0, y = 2, z = 0 },
      followUpEvent = oldKill,
    })), "无保护对照同样须保留 M2")
    assert.are.equal(0, (run_ingress_case({
      localAlive = true,
      protectedEnd = 1.06,
      probeEvent = { type = "player_hit", attackerId = "enemy", victimId = "local", lifeId = 10, serverTime = 0.99, damage = 20, x = 0, y = 2, z = 0 },
      followUpEvent = newKill,
    })), "受保护被拦旧受击后真实新编号阵亡(life11@1.08) 仍须取消 M2")

    -- 2. 本地来源旧编号出击(attackerLifeId=10@0.98) 经 is_source_stale 推进门控后不得误锁基线或放行旧多杀
    local srcHit = { type = "player_hit", attackerId = "local", attackerLifeId = 10, victimId = "enemy", serverTime = 0.98, damage = 20, x = 3, y = 2, z = 0 }
    assert.are.equal(1, (run_ingress_case({
      probeEvent = srcHit,
      followUpEvent = oldKill,
    })), "本地来源旧出击(attackerLifeId=10@0.98) 跨帧后旧阵亡不得取消 M2")
    assert.are.equal(0, (run_ingress_case({
      skipCurrentM2 = true,
      probeEvent = srcHit,
      followUpEvent = { type = "player_kill", killerId = "local", killerLifeId = 10, victimId = "enemy2", multiKillCount = 2, serverTime = 0.99, x = 3, y = 2, z = 0 },
    })), "本地来源旧出击跨帧后迟到旧编号多杀(killerLifeId=10@0.99) 不得误播")
    assert.are.equal(0, (run_ingress_case({
      probeEvent = srcHit,
      followUpEvent = newKill,
    })), "本地来源旧出击后真实新编号阵亡(life11@1.08) 仍须取消 M2")

    -- 3. 门控接受的迟到旧编号本地复活(life10@0.98) 不得重置 Announcer 或丢弃 M2；真实/同刻/高编号复活仍重置
    assert.are.equal(1, (run_ingress_case({
      probeEvent = { type = "player_respawn", userId = "local", lifeId = 10, serverTime = 0.98 },
      followUpEvent = oldKill,
    })), "迟到旧编号本地复活(life10@0.98) 不得重置 Announcer、误锁基线或取消 M2")
    assert.are.equal(0, (run_ingress_case({
      probeEvent = { type = "player_respawn", userId = "local", lifeId = 10, serverTime = 0.98 },
      followUpEvent = { type = "player_respawn", userId = "local", lifeId = 11, serverTime = 1.08 },
    })), "忽略旧编号复活后，真实新编号复活(life11@1.08) 仍须重置并取消 M2")
    assert.are.equal(0, (run_ingress_case({
      probeEvent = { type = "player_respawn", userId = "local", lifeId = 10, serverTime = 1.01 },
    })), "与无编号复活同刻的编号复活(life10@1.01) 保持同刻当前语义并重置 M2")
    assert.are.equal(0, (run_ingress_case({
      cachedLife = 10,
      probeEvent = { type = "player_respawn", userId = "local", lifeId = 11, serverTime = 0.98 },
    })), "已有编号基线 life10 时更高编号复活(life11@0.98) 按编号权威胜出并取消 M2")

    -- 4. EventGate.record 推进生命后再拒的过期本地无敌盾(life10@0.99) 保持被拒且不误锁基线
    local expShield = {
      type = "held_item_used", casterId = "local", itemId = Config.HELD_ITEM.INVULNERABLE_SHIELD,
      lifeId = 10, serverTime = 0.99, invulnerableEnd = 0.50, x = 0, y = 2, z = 0,
    }
    local shieldM2, shieldUnits = run_ingress_case({
      probeEvent = expShield,
      followUpEvent = oldKill,
    })
    assert.are.equal(0, shieldUnits, "过期本地无敌盾必须保持被 EventGate 拒绝且无表现")
    assert.are.equal(1, shieldM2, "过期本地无敌盾(life10@0.99) 推进门控后再拒不得误锁基线或取消 M2")
    assert.are.equal(0, (run_ingress_case({
      probeEvent = expShield,
      followUpEvent = newKill,
    })), "过期本地无敌盾后真实新编号阵亡(life11@1.08) 仍须取消 M2")

    -- 5. 独立自持 EventGate 的 FxPlayer:handle_event(allowed=nil) 同样在受保护被拦旧受击后不误锁基线
    local directAttrs = { B_State = Config.PLAYER_STATE.ALIVE, B_ProtectedEnd = 1.06 }
    local directAdapter = MemoryWorldFxAdapter.new({
      start_time = 1.00,
      local_user_id = "local",
      local_pos = { x = 0.0, y = 2.0, z = 0.0 },
      get_local_char_attrs = function() return directAttrs end,
    })
    local directPlayer = FxPlayer.new(directAdapter)
    directPlayer:begin_frame(1.00)
    directPlayer:handle_event({ type = "player_respawn", userId = "local", serverTime = 1.01 }, 1.01)
    directAdapter:set_time(1.02)
    directPlayer:begin_frame(1.02)
    directPlayer:handle_event({ type = "red_name_shutdown", killerId = "hunter", victimId = "other" }, 1.02)
    local directRoomS = directAdapter:get_created_sounds_2d()[1]
    directAdapter:set_time(1.05)
    directPlayer:begin_frame(1.05)
    directPlayer:handle_event({ type = "player_kill", killerId = "local", victimId = "v2", multiKillCount = 2, x = 3, y = 2, z = 0 }, 1.05)
    local fxBeforeDirectHit = #directAdapter:get_created_effects()
    directPlayer:handle_event({ type = "player_hit", attackerId = "enemy", victimId = "local", lifeId = 10, serverTime = 0.99, damage = 20, x = 0, y = 2, z = 0 }, 1.05)
    assert.are.equal(fxBeforeDirectHit, #directAdapter:get_created_effects(), "独立 FxPlayer 受保护旧受击须保持被拦")
    directAdapter:set_time(1.06)
    directPlayer:begin_frame(1.06)
    directAdapter:set_time(1.07)
    directPlayer:begin_frame(1.07)
    directPlayer:handle_event(oldKill, 1.07)
    directAdapter:set_time(1.09)
    directPlayer:begin_frame(1.09)
    directRoomS.Ended:Fire()
    directAdapter:set_time(1.20)
    directPlayer:begin_frame(1.20)
    local direct2d = directAdapter:get_created_sounds_2d()
    assert.are.equal(2, #direct2d, "独立 FxPlayer 路径同样不得因受保护被拦旧受击误锁基线并取消 M2")
    assert.are.equal("official://audio/7531", direct2d[2].audioId)
    directPlayer:destroy()
  end)

  it("Announcer 忽略共享门控旧 deadLife 时，仍保留独立出现的无编号原始 B_State=DEAD 并过滤旧编号原始 DEAD", function()
    local function run_raw_dead_case(opts)
      local fx = start_multi_kill_client()
      fx.at(1.00)
      fx.emit_events({ { type = "player_respawn", userId = "local", serverTime = 1.01 } })
      fx.at(1.02)
      local beforeRoomS = #fx.units + 1
      fx.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "other" } })
      local roomS = new_2d_sound_units(fx.units, beforeRoomS)[1]
      assert.are.equal("official://audio/5150", roomS._raw.props.SoundId)
      fx.at(1.05)
      fx.emit_kill(2)
      if opts.oldKill then
        fx.at(1.06)
        fx.emit_events({
          { type = "player_kill", killerId = "enemy", victimId = "local", lifeId = 10, serverTime = 0.99, x = 0, y = 2, z = 0 },
        })
      end
      if opts.rawDead then
        if opts.rawLifeId ~= nil then
          fx.set_local_life(opts.rawLifeId)
        end
        fx.set_local_state(Config.PLAYER_STATE.DEAD)
      end
      fx.at(1.09)
      local beforeM2 = #fx.units + 1
      roomS._raw.Ended:Fire()
      fx.at(1.20)
      local played = new_2d_sound_units(fx.units, beforeM2)
      local m2Count = 0
      for _, unit in ipairs(played) do
        if unit._raw.props.SoundId == "official://audio/7531" then
          m2Count = m2Count + 1
        end
      end
      ClientInit.Destroy()
      return m2Count
    end

    assert.are.equal(1, run_raw_dead_case({ oldKill = true }), "仅旧编号阵亡(life10@0.99) 须保留 M2")
    assert.are.equal(0, run_raw_dead_case({ rawDead = true }), "仅无编号原始 B_State=DEAD 须取消 M2")
    assert.are.equal(0, run_raw_dead_case({ oldKill = true, rawDead = true }),
      "旧编号阵亡(life10@0.99) 写入门控 deadLife=10 后，无编号原始 B_State=DEAD 仍须取消 M2")
    assert.are.equal(1, run_raw_dead_case({ oldKill = true, rawDead = true, rawLifeId = 10 }),
      "带旧编号 B_LifeId=10 的原始 B_State=DEAD 仍须被判定为旧命并保留 M2")
    assert.are.equal(0, run_raw_dead_case({ oldKill = true, rawDead = true, rawLifeId = 11 }),
      "带新编号 B_LifeId=11 的原始 B_State=DEAD 须取消 M2")
  end)

  it("Announcer 无生命基线时，旧编号阵亡或旧编号 HUD 后到达的真实无编号 HUD DEAD 仍须取消 M2 且守住门控与排序边界", function()
    local function run_hud_dead_case(opts)
      local fx = start_multi_kill_client()
      if opts.cachedLife ~= nil then
        fx.set_local_life(opts.cachedLife)
        fx.set_local_state(Config.PLAYER_STATE.ALIVE)
      end
      fx.at(1.00)
      if opts.preRespawnHud ~= nil then
        fx.emit_state(opts.preRespawnHud)
      end
      fx.emit_events({ { type = "player_respawn", userId = "local", serverTime = 1.01 } })
      fx.at(1.02)
      local beforeRoomS = #fx.units + 1
      fx.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "other" } })
      local roomS = new_2d_sound_units(fx.units, beforeRoomS)[1]
      assert.are.equal("official://audio/5150", roomS._raw.props.SoundId)
      fx.at(1.05)
      fx.emit_kill(2)
      if opts.priorEvents ~= nil then
        fx.at(1.06)
        fx.emit_events(opts.priorEvents)
      end
      if opts.priorStates ~= nil then
        fx.at(1.06)
        for _, st in ipairs(opts.priorStates) do
          fx.emit_state(st)
        end
      end
      fx.at(1.07)
      if opts.followStates ~= nil then
        for _, st in ipairs(opts.followStates) do
          fx.emit_state(st)
        end
      end
      if opts.followEvents ~= nil then
        fx.emit_events(opts.followEvents)
      end
      local postStaleHitUnits = 0
      if opts.probeStaleGateHit then
        local beforeHit = #fx.units
        fx.emit_events({
          { type = "player_hit", attackerId = "enemy", victimId = "local", lifeId = 10, serverTime = 0.99, damage = 20, x = 0, y = 2, z = 0 },
        })
        postStaleHitUnits = #fx.units - beforeHit
      end
      fx.at(1.09)
      local beforeM2 = #fx.units + 1
      roomS._raw.Ended:Fire()
      fx.at(1.20)
      local played = new_2d_sound_units(fx.units, beforeM2)
      local m2Count = 0
      for _, unit in ipairs(played) do
        if unit._raw.props.SoundId == "official://audio/7531" then
          m2Count = m2Count + 1
        end
      end
      ClientInit.Destroy()
      return m2Count, postStaleHitUnits
    end

    local oldKill = { type = "player_kill", killerId = "enemy", victimId = "local", lifeId = 10, serverTime = 0.99, x = 0, y = 2, z = 0 }
    local oldHudDead = { kind = "hud_stats", state = Config.PLAYER_STATE.DEAD, lifeId = 10, serverTime = 0.99, health = 0, maxHealth = 100 }
    local laterUnnumberedHudDead = { kind = "hud_stats", state = Config.PLAYER_STATE.DEAD, serverTime = 1.07, health = 0, maxHealth = 100 }
    local laterZeroLifeHudDead = { kind = "hud_stats", state = Config.PLAYER_STATE.DEAD, lifeId = 0, serverTime = 1.07, health = 0, maxHealth = 100 }

    -- 基线对照：无旧编号证据时，后续无编号 HUD DEAD@1.07 正常取消 M2
    assert.are.equal(0, (run_hud_dead_case({ followStates = { laterUnnumberedHudDead } })),
      "无旧证据对照：无编号 HUD DEAD@1.07 须取消 M2")

    -- 路径 A：先收旧编号 player_kill(life10@0.99)，再收真实无编号 HUD DEAD@1.07（缺省与 lifeId=0）
    assert.are.equal(0, (run_hud_dead_case({
      priorEvents = { oldKill },
      followStates = { laterUnnumberedHudDead },
    })), "旧编号击杀(life10@0.99) 后真实无编号 HUD DEAD@1.07 须取消 M2")
    assert.are.equal(0, (run_hud_dead_case({
      priorEvents = { oldKill },
      followStates = { laterZeroLifeHudDead },
    })), "旧编号击杀(life10@0.99) 后 lifeId=0 HUD DEAD@1.07 须取消 M2")

    -- 路径 B：先收旧编号 HUD DEAD(life10@0.99)，再收真实无编号 HUD DEAD@1.07（共享门控仍拒绝且保留旧 deadLife 拦截）
    local routeBM2, routeBStaleHit = run_hud_dead_case({
      priorStates = { oldHudDead },
      followStates = { laterUnnumberedHudDead },
      probeStaleGateHit = true,
    })
    assert.are.equal(0, routeBM2, "旧编号 HUD DEAD(life10@0.99) 后真实无编号 HUD DEAD@1.07 须取消 M2")
    assert.are.equal(0, routeBStaleHit, "被共享门控拒绝的无编号 HUD 不得破坏共享门控既有 deadLife=10 视觉过滤")
    assert.are.equal(0, (run_hud_dead_case({
      priorStates = { oldHudDead },
      followStates = { laterZeroLifeHudDead },
    })), "旧编号 HUD DEAD(life10@0.99) 后 lifeId=0 HUD DEAD@1.07 须取消 M2")

    -- 正对照：旧编号证据后新编号 HUD DEAD(life11@1.07) 或有效无编号击杀(@1.07) 照常取消 M2
    assert.are.equal(0, (run_hud_dead_case({
      priorStates = { oldHudDead },
      followStates = { { kind = "hud_stats", state = Config.PLAYER_STATE.DEAD, lifeId = 11, serverTime = 1.07, health = 0, maxHealth = 100 } },
    })), "旧编号 HUD 后新编号 HUD DEAD(life11@1.07) 须取消 M2")
    assert.are.equal(0, (run_hud_dead_case({
      priorStates = { oldHudDead },
      followEvents = { { type = "player_kill", killerId = "enemy", victimId = "local", serverTime = 1.07, x = 0, y = 2, z = 0 } },
    })), "旧编号 HUD 后有效无编号本地阵亡(@1.07) 须取消 M2")

    -- 负对照：逆序/同刻 HUD、复活前 HUD、缺 serverTime HUD 与已有编号基线均不得误提权取消 M2
    assert.are.equal(1, (run_hud_dead_case({
      priorEvents = { oldKill },
      followStates = {
        { kind = "hud_stats", state = Config.PLAYER_STATE.ALIVE, serverTime = 1.08, health = 100, maxHealth = 100 },
        { kind = "hud_stats", state = Config.PLAYER_STATE.DEAD, serverTime = 1.06, health = 0, maxHealth = 100 },
      },
    })), "路径 A 较新 ALIVE@1.08 后逆序旧 DEAD@1.06 不得误取消 M2")
    assert.are.equal(1, (run_hud_dead_case({
      priorStates = { oldHudDead },
      followStates = {
        { kind = "hud_stats", state = Config.PLAYER_STATE.ALIVE, serverTime = 1.08, health = 100, maxHealth = 100 },
        { kind = "hud_stats", state = Config.PLAYER_STATE.DEAD, serverTime = 1.06, health = 0, maxHealth = 100 },
      },
    })), "路径 B 较新 ALIVE@1.08 后逆序旧 DEAD@1.06 不得误取消 M2")
    assert.are.equal(1, (run_hud_dead_case({
      priorStates = {
        oldHudDead,
        { kind = "hud_stats", state = Config.PLAYER_STATE.DEAD, lifeId = 10, serverTime = 1.07, health = 0, maxHealth = 100 },
      },
      followStates = { laterUnnumberedHudDead },
    })), "路径 B 非严格晚于已接受 HUD 采样时刻(1.07==1.07) 的被拒无编号 HUD 不得误取消 M2")
    assert.are.equal(1, (run_hud_dead_case({
      priorStates = { oldHudDead },
      followStates = { { kind = "hud_stats", state = Config.PLAYER_STATE.DEAD, serverTime = 1.00, health = 0, maxHealth = 100 } },
    })), "复活前无编号 HUD DEAD@1.00 不得取消 M2")
    assert.are.equal(1, (run_hud_dead_case({
      priorStates = { oldHudDead },
      followStates = { { kind = "hud_stats", state = Config.PLAYER_STATE.DEAD, health = 0, maxHealth = 100 } },
    })), "缺少 serverTime 的无编号 HUD DEAD 不得以接收时刻 1.07 冒充采样时刻")
    assert.are.equal(1, (run_hud_dead_case({
      cachedLife = 10,
      preRespawnHud = { kind = "hud_stats", state = Config.PLAYER_STATE.DEAD, lifeId = 10, serverTime = 1.00, health = 0, maxHealth = 100 },
      followStates = { laterUnnumberedHudDead },
    })), "已有编号基线(observedLifeId=10) 时不得由被门控拒绝的无编号 HUD 覆盖编号基线")
  end)

  it("Announcer 统一排序接受与拒绝的无编号 HUD 样本并拦截后续帧投影绕过", function()
    local function run_hud_order_case(opts)
      local fx = start_multi_kill_client()
      fx.at(1.00)
      fx.emit_events({ { type = "player_respawn", userId = "local", serverTime = 1.01 } })
      fx.at(1.02)
      local beforeRoomS = #fx.units + 1
      fx.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "other" } })
      local roomS = new_2d_sound_units(fx.units, beforeRoomS)[1]
      assert.are.equal("official://audio/5150", roomS._raw.props.SoundId)
      fx.at(1.05)
      fx.emit_kill(2)
      fx.at(1.06)
      for _, st in ipairs(opts.initialStates or {}) do
        fx.emit_state(st)
      end
      fx.at(1.07)
      if opts.midEvents ~= nil then
        fx.emit_events(opts.midEvents)
      end
      for _, st in ipairs(opts.midStates or {}) do
        fx.emit_state(st)
      end
      if opts.lateState ~= nil then
        fx.emit_state(opts.lateState)
      end
      -- 显式步进一帧（晚于迟到 HUD 且早于房间播报结束），校验帧投影同样不能绕过水位
      fx.at(1.085)
      if opts.afterFrameStates ~= nil then
        for _, st in ipairs(opts.afterFrameStates) do
          fx.emit_state(st)
        end
      end
      if opts.rawDead then
        fx.set_local_state(Config.PLAYER_STATE.DEAD)
      end
      fx.at(1.09)
      local beforeM2 = #fx.units + 1
      roomS._raw.Ended:Fire()
      fx.at(1.20)
      local played = new_2d_sound_units(fx.units, beforeM2)
      local m2Count = 0
      for _, unit in ipairs(played) do
        if unit._raw.props.SoundId == "official://audio/7531" then
          m2Count = m2Count + 1
        end
      end
      ClientInit.Destroy()
      return m2Count
    end

    local oldHudDead10 = { kind = "hud_stats", state = Config.PLAYER_STATE.DEAD, lifeId = 10, serverTime = 0.98, health = 0, maxHealth = 100 }
    local alive108 = { kind = "hud_stats", state = Config.PLAYER_STATE.ALIVE, serverTime = 1.08, health = 100, maxHealth = 100 }
    local staleDead106 = { kind = "hud_stats", state = Config.PLAYER_STATE.DEAD, serverTime = 1.06, health = 0, maxHealth = 100 }
    local equalDead108 = { kind = "hud_stats", state = Config.PLAYER_STATE.DEAD, serverTime = 1.08, health = 0, maxHealth = 100 }
    local freshDead110 = { kind = "hud_stats", state = Config.PLAYER_STATE.DEAD, serverTime = 1.10, health = 0, maxHealth = 100 }
    local untimedAlive = { kind = "hud_stats", state = Config.PLAYER_STATE.ALIVE, health = 100, maxHealth = 100 }
    local oldHit10 = { type = "player_hit", attackerId = "enemy", victimId = "local", lifeId = 10, serverTime = 0.99, damage = 20, x = 0, y = 2, z = 0 }
    local oldHit11 = { type = "player_hit", attackerId = "enemy", victimId = "local", lifeId = 11, serverTime = 0.99, damage = 20, x = 0, y = 2, z = 0 }
    local newerNumberedDead11 = { kind = "hud_stats", state = Config.PLAYER_STATE.DEAD, lifeId = 11, serverTime = 1.05, health = 0, maxHealth = 100 }

    -- 1. 门控切换（初始被拒 ALIVE@1.08 -> 旧 hit(life11@0.99) 清缓存 -> 被接受的迟到 DEAD@1.06）
    assert.are.equal(1, run_hud_order_case({
      initialStates = { oldHudDead10, alive108 },
      midEvents = { oldHit11 },
      lateState = staleDead106,
    }), "旧编号 HUD + 被拒 ALIVE@1.08 后，旧 hit(11@0.99) 清缓存再被门控接受的迟到 DEAD@1.06 不得取消 M2")
    assert.are.equal(1, run_hud_order_case({
      initialStates = { oldHudDead10, alive108 },
      lateState = staleDead106,
    }), "无插入旧 hit 对照：被拒 ALIVE@1.08 后迟到 DEAD@1.06 同样保留 M2")
    assert.are.equal(0, run_hud_order_case({
      initialStates = { oldHudDead10, alive108 },
      midEvents = { oldHit11 },
      lateState = staleDead106,
      afterFrameStates = { freshDead110 },
    }), "门控切换忽略迟到 DEAD@1.06 后，后续真实无编号 DEAD@1.10 仍须取消 M2")

    -- 2. 门控切换短对照（初始被接受 ALIVE@1.08 -> 旧 hit(life10@0.99) 清缓存 -> 被接受的迟到 DEAD@1.06）
    assert.are.equal(1, run_hud_order_case({
      initialStates = { alive108 },
      midEvents = { oldHit10 },
      lateState = staleDead106,
    }), "被接受 ALIVE@1.08 后，旧 hit(10@0.99) 清缓存再被门控接受的迟到 DEAD@1.06 不得取消 M2")
    assert.are.equal(1, run_hud_order_case({
      initialStates = { alive108 },
      lateState = staleDead106,
    }), "无插入旧 hit 对照：被接受 ALIVE@1.08 后迟到 DEAD@1.06 同样保留 M2")
    assert.are.equal(0, run_hud_order_case({
      initialStates = { alive108 },
      midEvents = { oldHit10 },
      lateState = staleDead106,
      afterFrameStates = { freshDead110 },
    }), "短对照忽略迟到 DEAD@1.06 后，后续真实无编号 DEAD@1.10 仍须取消 M2")

    -- 3. 后续帧投影守卫（无编号缓存被无时刻 HUD 清空后，被门控接受的迟到 DEAD@1.06 不得在下一帧投影绕过水位）
    assert.are.equal(1, run_hud_order_case({
      initialStates = { alive108 },
      midStates = { untimedAlive },
      lateState = staleDead106,
    }), "无时刻 HUD 清空共享缓存后，被门控接受的迟到 DEAD@1.06 在后续帧投影中亦不得取消 M2")
    assert.are.equal(0, run_hud_order_case({
      initialStates = { alive108 },
      midStates = { untimedAlive },
      lateState = staleDead106,
      afterFrameStates = { freshDead110 },
    }), "帧投影守卫忽略迟到 DEAD@1.06 后，后续真实无编号 DEAD@1.10 仍须取消 M2")

    -- 4. 既定同刻策略、新编号阵亡与原始 B_State=DEAD 保持兼容
    assert.are.equal(0, run_hud_order_case({
      initialStates = { alive108 },
      lateState = equalDead108,
    }), "共享门控接受的同刻 DEAD@1.08 须继续胜出并取消 M2")
    assert.are.equal(0, run_hud_order_case({
      initialStates = { alive108 },
      midEvents = { oldHit10 },
      lateState = equalDead108,
    }), "旧 hit 清缓存后被共享门控接受的同刻 DEAD@1.08 同样须胜出并取消 M2")
    assert.are.equal(1, run_hud_order_case({
      initialStates = { oldHudDead10, alive108 },
      lateState = equalDead108,
    }), "被共享门控拒绝的同刻无编号 DEAD@1.08 回放不得提权取消 M2")
    assert.are.equal(0, run_hud_order_case({
      initialStates = { alive108 },
      lateState = newerNumberedDead11,
    }), "存在旧版时间戳水位(1.08) 时，较新编号 HUD DEAD(life11@1.05) 仍须取消 M2")
    assert.are.equal(0, run_hud_order_case({
      initialStates = { oldHudDead10, alive108 },
      lateState = newerNumberedDead11,
    }), "旧编号 + 被拒 ALIVE@1.08 水位下，较新编号 HUD DEAD(life11@1.05) 仍须取消 M2")
    assert.are.equal(0, run_hud_order_case({
      initialStates = { alive108 },
      midStates = { untimedAlive },
      lateState = staleDead106,
      rawDead = true,
    }), "迟到无编号 HUD DEAD@1.06 被水位忽略后，原始无时刻 B_State=DEAD 仍须取消 M2")
  end)

  it("Announcer 已接受的当前无编号 HUD DEAD 须在证据边界立即按权威阵亡取消 M2，迟到旧 hit 不得抹除", function()
    local function run_case(opts)
      local fx = start_multi_kill_client()
      if opts.rawState ~= nil then
        fx.set_local_state(opts.rawState)
      end
      fx.at(1.00)
      fx.emit_events({ { type = "player_respawn", userId = "local", serverTime = 1.01 } })
      fx.at(1.02)
      local beforeRoomS = #fx.units + 1
      fx.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "other" } })
      local roomS = new_2d_sound_units(fx.units, beforeRoomS)[1]
      assert.are.equal("official://audio/5150", roomS._raw.props.SoundId)
      fx.at(1.05)
      fx.emit_kill(2)
      fx.at(1.07)
      local hudDead = { kind = "hud_stats", state = Config.PLAYER_STATE.DEAD, health = 0, maxHealth = 100 }
      if not opts.untimedHud then
        hudDead.serverTime = opts.hudTime or 1.08
      end
      local oldHit = { type = "player_hit", attackerId = "enemy", victimId = "local", lifeId = 10, serverTime = 0.99, damage = 20, x = 0, y = 2, z = 0 }
      if opts.priorState ~= nil then
        fx.emit_state(opts.priorState)
      end
      if opts.hitBeforeHud then
        fx.emit_events({ oldHit })
      end
      if opts.hud ~= false then
        fx.emit_state(hudDead)
      end
      if opts.frameAfterHud then
        fx.at(1.085)
      end
      if opts.hitAfterHud then
        fx.emit_events({ oldHit })
      end
      if opts.deathEvent then
        fx.emit_events({ { type = "player_kill", killerId = "enemy", victimId = "local", serverTime = 1.08, x = 0, y = 2, z = 0 } })
      end
      fx.at(1.09)
      assert.is_false(roomS._raw.destroyed, "本地 HUD 阵亡边界处理不得中断在播全房播报")
      local beforeM2 = #fx.units + 1
      roomS._raw.Ended:Fire()
      fx.at(1.20)
      local played = new_2d_sound_units(fx.units, beforeM2)
      local m2Count = 0
      for _, unit in ipairs(played) do
        if unit._raw.props.SoundId == "official://audio/7531" then
          m2Count = m2Count + 1
        end
      end
      ClientInit.Destroy()
      return m2Count
    end

    -- 核心复现：已接受的无编号 HUD DEAD 已在当前证据上按权威阵亡生效，下一帧前迟到旧编号 hit 不得把它抹掉
    assert.are.equal(0, run_case({ hitAfterHud = true }),
      "已接受的无编号 HUD DEAD@1.08 后下一帧前收到迟到旧 hit(life10@0.99) 不得恢复待播 M2")
    -- 无 hit / 先 hit / 先帧对照均须取消 M2
    assert.are.equal(0, run_case({}), "无 hit 对照：已接受的无编号 HUD DEAD@1.08 须取消 M2")
    assert.are.equal(0, run_case({ hitBeforeHud = true }), "hit 先于 HUD 到达时仍须取消 M2")
    assert.are.equal(0, run_case({ frameAfterHud = true, hitAfterHud = true }), "HUD 后先步进一帧再收 hit 仍须取消 M2")
    -- 原始 ALIVE 权威优先（无论无 hit、后 hit 或先 hit，均不得由无编号 HUD DEAD 取消 M2）
    assert.are.equal(1, run_case({ rawState = Config.PLAYER_STATE.ALIVE }), "原始 B_State=ALIVE 时不得由无编号 HUD DEAD 取消 M2")
    assert.are.equal(1, run_case({ rawState = Config.PLAYER_STATE.ALIVE, hitAfterHud = true }), "原始 B_State=ALIVE 且后收旧 hit 时仍不得由无编号 HUD DEAD 取消 M2")
    assert.are.equal(1, run_case({ rawState = Config.PLAYER_STATE.ALIVE, hitBeforeHud = true }), "原始 B_State=ALIVE 且先收旧 hit 时仍不得由无编号 HUD DEAD 取消 M2")
    -- 旧档位 / 复活前 / 无时刻 HUD 负对照
    assert.are.equal(1, run_case({ priorState = { kind = "hud_stats", state = Config.PLAYER_STATE.ALIVE, serverTime = 1.09, health = 100, maxHealth = 100 }, hitAfterHud = true }), "较早的无编号 DEAD@1.08 被 ALIVE@1.09 水位淘汰后不得取消 M2")
    assert.are.equal(1, run_case({ hudTime = 1.00, hitAfterHud = true }), "早于复活时刻的无编号 DEAD@1.00 不得取消 M2")
    assert.are.equal(1, run_case({ untimedHud = true, hitAfterHud = true }), "缺 serverTime 的无编号 DEAD 不得按接收时刻取消 M2")
    -- 真实阵亡对照：无 HUD 时本地真阵亡事件照常取消 M2
    assert.are.equal(0, run_case({ hud = false, deathEvent = true }), "真实本地阵亡事件须照常取消 M2")
  end)

  it("Announcer 已缓存权威生命时，无编号复活重置 5793 去重并保留条件红名原 TTL 与淡出", function()
    -- 条件红名原 TTL 保留且归旧生命；新生命红名后首次观测 11 不冲掉新生命 5793 去重
    local fx = start_multi_kill_client()
    fx.set_local_life(10)
    fx.set_local_state(Config.PLAYER_STATE.ALIVE)
    fx.at(0.00)
    fx.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "other" } })
    local roomS = new_2d_sound_units(fx.units, 1)[1]
    fx.at(0.10)
    fx.emit_kill(5, { killerLifeId = 10, killStreak = 5, becameRedName = true })
    fx.at(0.11)
    fx.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    fx.at(0.50)
    fx.emit_events({ { type = "player_respawn", userId = "local", serverTime = 0.50 } })
    fx.at(0.80)
    local beforeAlt = #fx.units + 1
    roomS._raw.Ended:Fire()
    fx.at(0.90)
    local altPlayed = new_2d_sound_units(fx.units, beforeAlt)
    assert.are.equal(1, #altPlayed, "无编号复活取消旧 M5 时须保留条件红名待播")
    assert.are.equal("official://audio/5793", altPlayed[1]._raw.props.SoundId)
    fx.at(1.00)
    altPlayed[1]._raw.Ended:Fire()
    fx.at(1.15)
    local beforeNewE = #fx.units + 1
    fx.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    local newE = new_2d_sound_units(fx.units, beforeNewE)
    assert.are.equal(1, #newE, "旧生命条件红名不得阻止新生命红名降临")
    fx.set_local_life(11)
    fx.at(1.20)
    fx.emit_kill(5, { killerLifeId = 11, killStreak = 5, becameRedName = true })
    local beforeNewM5 = #fx.units + 1
    newE[1]._raw.Ended:Fire()
    fx.at(1.35)
    local newM5 = new_2d_sound_units(fx.units, beforeNewM5)
    assert.are.equal(1, #newM5, "新编号 11 观测不得清空新生命红名 5793 去重")
    assert.are.equal("official://audio/7533", newM5[1]._raw.props.SoundId)
    ClientInit.Destroy()

    -- 条件红名原 TTL 到期后不得续命
    local fxTtl = start_multi_kill_client()
    fxTtl.set_local_life(10)
    fxTtl.set_local_state(Config.PLAYER_STATE.ALIVE)
    fxTtl.at(0.00)
    fxTtl.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "other" } })
    local roomSTtl = new_2d_sound_units(fxTtl.units, 1)[1]
    fxTtl.at(0.10)
    fxTtl.emit_kill(5, { killerLifeId = 10, killStreak = 5, becameRedName = true })
    fxTtl.at(0.11)
    fxTtl.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    fxTtl.at(0.50)
    fxTtl.emit_events({ { type = "player_respawn", userId = "local", serverTime = 0.50 } })
    fxTtl.at(2.65)
    local beforeExp = #fxTtl.units + 1
    roomSTtl._raw.Ended:Fire()
    fxTtl.at(2.80)
    assert.are.equal(0, #new_2d_sound_units(fxTtl.units, beforeExp), "条件红名须保持 0.11+2.5 原 TTL 到期")
    ClientInit.Destroy()

    -- 已知生命 10 完成 M5 并在淡出释放期间收到无编号复活：清 5793 历史且保淡出
    local fxHist = start_multi_kill_client()
    fxHist.set_local_life(10)
    fxHist.set_local_state(Config.PLAYER_STATE.ALIVE)
    fxHist.at(1.00)
    fxHist.emit_kill(5, { killerLifeId = 10, killStreak = 5, becameRedName = true })
    local oldM5 = new_2d_sound_units(fxHist.units, 1)
    assert.are.equal(2, #oldM5)
    fxHist.at(1.05)
    fxHist.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "other" } })
    fxHist.at(1.07)
    fxHist.emit_events({ { type = "player_respawn", userId = "local", serverTime = 1.07 } })
    assert.is_false(oldM5[1]._raw.destroyed, "无编号复活不得中断正在淡出的旧声道")
    fxHist.at(1.12)
    assert.is_true(oldM5[1]._raw.destroyed, "旧声道须按原 releaseSec 淡出完成")
    local roomFade = new_2d_sound_units(fxHist.units, 1)[3]
    local beforeAfterHist = #fxHist.units + 1
    fxHist.at(1.15)
    fxHist.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    roomFade._raw.Ended:Fire()
    fxHist.at(1.30)
    local afterHist = new_2d_sound_units(fxHist.units, beforeAfterHist)
    assert.are.equal(1, #afterHist, "已知生命无编号复活须清空旧生命 5793 完成历史")
    assert.are.equal("official://audio/5793", afterHist[1]._raw.props.SoundId)
    ClientInit.Destroy()
  end)

  it("Announcer 本地阵亡事件不取消待播全房红名降临", function()
    local fx = start_multi_kill_client()
    fx.at(1.0)
    fx.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "A" } })
    local active = new_2d_sound_units(fx.units, 1)[1]
    assert.are.equal("official://audio/5150", active._raw.props.SoundId)
    fx.at(1.1)
    fx.emit_events({ { type = "red_name_enter", userId = "B", killStreak = 5 } })
    fx.at(1.2)
    fx.emit_events({
      { type = "player_kill", killerId = "enemy", victimId = "local", multiKillCount = 1, x = 0.0, y = 2.0, z = 0.0 },
    })
    fx.at(1.3)
    active._raw.Ended:Fire()
    fx.at(1.4)
    local after = new_2d_sound_units(fx.units, 1)
    assert.are.equal(2, #after, "本地阵亡事件不得取消待播全房红名降临")
    assert.are.equal("official://audio/5793", after[2]._raw.props.SoundId)
  end)

  it("Announcer 帧步进观测到本地 B_State=DEAD 时不取消待播全房终结", function()
    local fx = start_multi_kill_client()
    fx.at(1.0)
    fx.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "A" } })
    local active = new_2d_sound_units(fx.units, 1)[1]
    fx.at(1.1)
    fx.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "B" } })
    fx.set_local_state(Config.PLAYER_STATE.DEAD)
    fx.at(1.2)
    assert.are.equal(1, #new_2d_sound_units(fx.units, 1), "全房终结在播期间本地阵亡不得清除待播项")
    active._raw.Ended:Fire()
    fx.at(1.3)
    local after = new_2d_sound_units(fx.units, 1)
    assert.are.equal(2, #after, "B_State=DEAD 不得取消待播全房终结")
    assert.are.equal("official://audio/5150", after[2]._raw.props.SoundId)
  end)

  it("Announcer gap 态等待出队的全房红名降临不受本地阵亡事件取消", function()
    local fx = start_multi_kill_client()
    fx.at(1.0)
    fx.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "A" } })
    local active = new_2d_sound_units(fx.units, 1)[1]
    fx.at(1.1)
    fx.emit_events({ { type = "red_name_enter", userId = "B", killStreak = 5 } })
    fx.at(1.2)
    active._raw.Ended:Fire()
    fx.at(1.25)
    fx.emit_events({
      { type = "player_kill", killerId = "enemy", victimId = "local", multiKillCount = 1, x = 0.0, y = 2.0, z = 0.0 },
    })
    assert.are.equal(1, #new_2d_sound_units(fx.units, 1), "GapTime 未到不得提前出队")
    fx.at(1.3)
    local after = new_2d_sound_units(fx.units, 1)
    assert.are.equal(2, #after, "gap 态待播全房红名降临不得被本地阵亡取消")
    assert.are.equal("official://audio/5793", after[2]._raw.props.SoundId)
  end)

  it("Announcer 同归于尽时本地阵亡取消本地待播多杀且 5331 与 5150 共存", function()
    local fx = start_multi_kill_client()
    fx.at(9.0)
    fx.emit_kill(2)
    assert.are.equal(1, #new_2d_sound_units(fx.units, 1))
    fx.at(9.1)
    fx.emit_kill(3)
    local beforeMutual = #fx.units + 1
    fx.at(9.2)
    fx.emit_events({
      {
        type = "player_kill",
        killerId = "red",
        victimId = "local",
        isMutualKill = true,
        multiKillCount = 1,
        x = 0.0,
        y = 2.0,
        z = 0.0,
      },
      {
        type = "player_kill",
        killerId = "local",
        victimId = "red",
        isMutualKill = true,
        multiKillCount = 5,
        suppressMultiKillPresentation = true,
        x = 3.0,
        y = 2.0,
        z = 0.0,
      },
      { type = "red_name_shutdown", killerId = "local", victimId = "red" },
    })
    local shutdownUnits = new_2d_sound_units(fx.units, beforeMutual)
    assert.are.equal(1, #shutdownUnits)
    assert.are.equal("official://audio/5150", shutdownUnits[1]._raw.props.SoundId)
    assert.are.equal(1, shutdownUnits[1]._raw.plays)
    assert.are.equal(0, shutdownUnits[1]._raw.stops)
    assert.is_false(shutdownUnits[1]._raw.destroyed)
    local baseKill = nil
    for _, unit in ipairs(new_sound_units(fx.units, beforeMutual)) do
      if unit._raw.props.SoundId == "official://audio/5331" then
        baseKill = unit
      end
    end
    assert.is_not_nil(baseKill, "同归于尽时基础击杀音效 5331 必须发声")
    assert.are.equal("3D", baseKill._raw.props.SoundType)
    assert.are.equal(0, baseKill._raw.stops)
    assert.is_false(baseKill._raw.destroyed)
    fx.at(9.4)
    shutdownUnits[1]._raw.Ended:Fire()
    fx.at(9.5)
    assert.are.equal(1, #new_2d_sound_units(fx.units, beforeMutual), "同归于尽后不得播放已取消的待播多杀")
  end)

  it("Multi-Kill 镜头冲击逐档轻微增强且有界，单杀与受抑制击杀保持原基线", function()
    local amplitudes = {}
    for count = 1, 5 do
      local fx = start_multi_kill_client()
      fx.at(10.0)
      fx.emit_kill(count)
      assert.are.equal(1, #fx.shakes)
      amplitudes[count] = fx.shakes[1].amplitude
    end

    local baseline = VisualAssets.COMBAT_JUICE.TRAUMA_MAX_AMPLITUDE
      * VisualAssets.COMBAT_JUICE.TRAUMA_GAIN.player_kill
      * VisualAssets.COMBAT_JUICE.TRAUMA_GAIN.player_kill
    assert.is_near(baseline, amplitudes[1], 1e-6)
    assert.is_true(amplitudes[2] > amplitudes[1])
    assert.is_true(amplitudes[3] > amplitudes[2])
    assert.is_true(amplitudes[4] > amplitudes[3])
    assert.is_near(amplitudes[4], amplitudes[5], 1e-6)
    assert.is_true(amplitudes[5] <= VisualAssets.COMBAT_JUICE.TRAUMA_MAX_AMPLITUDE)

    local suppressed = start_multi_kill_client()
    suppressed.at(10.0)
    suppressed.emit_kill(5, { suppressMultiKillPresentation = true })
    assert.is_near(baseline, suppressed.shakes[1].amplitude, 1e-6)

    local mutual = start_multi_kill_client()
    mutual.at(10.0)
    mutual.emit_kill(5, { isMutualKill = true, suppressMultiKillPresentation = true })
    assert.is_near(baseline, mutual.shakes[1].amplitude, 1e-6)
  end)

  it("Trauma 相机震屏：仅本地增伤触发震屏，多杀累加受上限钳制且随时间衰减归零", function()
    local worldFx = MemoryWorldFxAdapter.new({
      start_time = 1.0,
      local_user_id = "local",
      local_pos = { x = 0.0, y = 2.0, z = 0.0 },
    })
    local shakes = worldFx:get_camera_shakes()
    local fxPlayer = FxPlayer.new(worldFx)

    fxPlayer:handle_event({ type = "player_hit", attackerId = "a", victimId = "b", damage = 50, maxHealth = 100, x = 4.0, z = 0.0 })
    fxPlayer:handle_event({ type = "player_kill", killerId = "a", victimId = "b", x = 4.0, z = 0.0 })
    assert.are.equal(0, #shakes)

    fxPlayer:handle_event({ type = "player_hit", attackerId = "local", victimId = "e1", damage = 10, maxHealth = 100, x = 3.0, z = 0.0 })
    assert.are.equal(0, #shakes)

    worldFx:set_time(1.08)
    fxPlayer:begin_frame(1.08)
    fxPlayer:handle_event({ type = "player_hit", attackerId = "e1", victimId = "local", damage = 30, maxHealth = 100, x = 0.0, z = 0.0 })
    assert.are.equal(1, #shakes)
    assert.are.equal("ROTATE", shakes[1].shakeType)
    local hitAmp = shakes[1].amplitude
    assert.is_true(hitAmp > 0 and hitAmp < VisualAssets.COMBAT_JUICE.TRAUMA_MAX_AMPLITUDE)

    worldFx:set_time(1.20)
    fxPlayer:begin_frame(1.20)
    fxPlayer:handle_event({ type = "player_kill", killerId = "local", victimId = "e1", x = 3.0, z = 0.0 })
    fxPlayer:handle_event({ type = "player_kill", killerId = "local", victimId = "e2", x = 4.0, z = 0.0 })
    worldFx:set_time(1.35)
    fxPlayer:begin_frame(1.35)
    local peakAmp = shakes[#shakes].amplitude
    assert.is_true(peakAmp > hitAmp)
    assert.is_true(peakAmp <= VisualAssets.COMBAT_JUICE.TRAUMA_MAX_AMPLITUDE + 1e-6)

    worldFx:set_time(1.55)
    fxPlayer:begin_frame(1.55)
    local decayedAmp = shakes[#shakes].amplitude
    assert.is_true(decayedAmp > 0 and decayedAmp < peakAmp)

    worldFx:set_time(2.20)
    fxPlayer:begin_frame(2.20)
    local shakesAtZero = #shakes
    worldFx:set_time(2.30)
    fxPlayer:begin_frame(2.30)
    assert.are.equal(shakesAtZero, #shakes)
  end)

  it("冰雪球特效归属：施法者脚下不播受击冰块爆裂，control_applied(slow/stun) 在目标坐标播特效（支持 Bot/Dummy）", function()
    local worldFx = MemoryWorldFxAdapter.new({
      start_time = 5.0,
      local_user_id = "caster",
      local_pos = { x = 0.0, y = 2.0, z = 0.0 },
      player_positions = {
        caster = { x = 0.0, y = 2.0, z = 0.0 },
      },
    })
    local createdFx = worldFx:get_created_effects()
    local createdSfx = worldFx:get_created_sounds_3d()

    local fxPlayer = FxPlayer.new(worldFx)

    fxPlayer:handle_event({
      type = "held_item_used",
      casterId = "caster",
      itemId = "Snowball",
      x = 0.0,
      y = 2.0,
      z = 0.0,
      affected = { "__bot_3" },
    })
    assert.are.equal(0, #createdFx)
    assert.are.equal(1, #createdSfx)
    assert.are.equal("official://audio/10744", createdSfx[1].audioId)

    fxPlayer:handle_event({
      type = "control_applied",
      controlKind = "slow",
      casterId = "caster",
      targetId = "__bot_3",
      x = 18.0,
      y = 2.5,
      z = -6.0,
      duration = 10.0,
    })
    assert.are.equal(1, #createdFx)
    assert.are.equal("official://effect/1228", createdFx[1].effectId)
    assert.is_near(18.0, createdFx[1].x, 1e-6)
    assert.is_near(2.5, createdFx[1].y, 1e-6)
    assert.is_near(-6.0, createdFx[1].z, 1e-6)

    fxPlayer:handle_event({
      type = "control_applied",
      controlKind = "stun",
      casterId = "caster",
      targetId = "__gm_dummy_1",
      x = -12.0,
      y = 2.0,
      z = 8.0,
      duration = 3.0,
    })
    assert.are.equal(2, #createdFx)
    assert.are.equal("official://effect/2264", createdFx[2].effectId)
    assert.is_near(-12.0, createdFx[2].x, 1e-6)
    assert.is_near(2.0, createdFx[2].y, 1e-6)
    assert.is_near(8.0, createdFx[2].z, 1e-6)
  end)

  it("事件缺省 y 时优先按目标实体高度解析，避免高台本地玩家高度污染地面碎刀与受击特效", function()
    local worldFx = MemoryWorldFxAdapter.new({
      start_time = 2.0,
      local_user_id = "local",
      local_pos = { x = 0.0, y = 7.2, z = 0.0 },
      player_positions = {
        ["local"] = { x = 0.0, y = 7.2, z = 0.0 },
        ["__bot_1"] = { x = 10.0, y = 0.5, z = 2.0 },
      },
    })
    local createdFx = worldFx:get_created_effects()
    local fxPlayer = FxPlayer.new(worldFx)

    fxPlayer:handle_event({
      type = "blade_break",
      ownerId = "__bot_1",
      attackerId = "__bot_2",
      x = 10.0,
      z = 2.0,
    })
    fxPlayer:handle_event({
      type = "player_hit",
      attackerId = "__bot_2",
      victimId = "__bot_1",
      damage = 10,
      maxHealth = 100,
      x = 10.0,
      z = 2.0,
    })

    assert.are.equal(2, #createdFx)
    assert.are.equal("official://effect/3000", createdFx[1].effectId)
    assert.is_near(0.5, createdFx[1].y, 1e-6)
    assert.are.equal("official://effect/3966", createdFx[2].effectId)
    assert.is_near(0.5, createdFx[2].y, 1e-6)
  end)

  it("1.2 SpeedBoost 与 InvulnerableShield 视觉资产、头顶旋转挂载、Fresnel 模式、持续拖尾与释放 FX/SFX", function()
    local sbVis = VisualAssets.HELD_ITEM_VISUALS.SpeedBoost
    local shVis = VisualAssets.HELD_ITEM_VISUALS.InvulnerableShield
    assert.are.equal("official://mesh/59482", sbVis.meshId)
    assert.are.equal("official://skin/59482_0", sbVis.skinId)
    assert.is_near(0.12, sbVis.scale, 1e-6)
    assert.is_near(2.85, sbVis.offsetY, 1e-6)
    assert.is_near(-math.pi / 2, sbVis.rotationOffset.x, 1e-6)
    assert.are.equal("official://mesh/57362", shVis.meshId)
    assert.are.equal("official://skin/57362_0", shVis.skinId)
    assert.is_near(0.38, shVis.scale, 1e-6)
    assert.is_near(2.35, shVis.offsetY, 1e-6)

    local env, driver = make_mock_client_env()
    local fresnelHistory = {}
    local attrs = {
      B_State = Config.PLAYER_STATE.ALIVE,
      B_AnchorTime = 0.0,
      B_AnchorTheta = 0.0,
      B_Omega = math.rad(75),
      B_Count = 1,
      B_Len = 2.5,
      B_Level = 1,
      B_Mask = 1,
      B_HeldItem = Config.HELD_ITEM.SPEED_BOOST,
      B_SpeedBoostEnd = 15.0,
    }
    local char = {
      GetPosition = function() return make_vec3(2, 2, 3) end,
      GetAttribute = function(_, k) return attrs[k] end,
      EnableFresnelEffect = function(_, scale, rgb, intensity)
        fresnelHistory[#fresnelHistory + 1] = { scale = scale, rgb = rgb, intensity = intensity }
      end,
    }
    driver.set_players({ { UserId = "p1", Character = char } })

    local frameCb = nil
    ClientInit.start({
      env = env,
      disableCoreGui = function() end,
      bindRemoteEvents = function() end,
      bindFrameUpdate = function(fn) frameCb = fn end,
    })

    driver.set_time(5.0)
    frameCb()

    local units = driver.get_units()
    local heldUnit, trailUnit
    for _, u in ipairs(units) do
      if u._raw.props.RenderMeshId == "official://mesh/59482" then
        heldUnit = u
      elseif u._raw.props.EffectId == "official://effect/1986" then
        trailUnit = u
      end
    end
    assert.is_not_nil(heldUnit)
    assert.is_not_nil(trailUnit)
    assert.is_true(trailUnit._raw.Visible)
    local heldPivot = heldUnit._raw.pivots[#heldUnit._raw.pivots]
    assert.is_near(-math.pi / 2, heldPivot.rot.x, 1e-6)
    assert.is_near(4.85, heldPivot.pos.y, 1e-6)

    local sbSpec = Protocol.fresnel_spec("speed_boost")
    local expectedSbRgb = math.floor(sbSpec.color.r) * 65536 + math.floor(sbSpec.color.g) * 256 + math.floor(sbSpec.color.b)
    assert.are.equal(expectedSbRgb, fresnelHistory[#fresnelHistory].rgb)

    attrs.B_HeldItem = Config.HELD_ITEM.INVULNERABLE_SHIELD
    attrs.B_SpeedBoostEnd = 0.0
    attrs.B_InvulnerableEnd = 20.0
    driver.set_time(6.0)
    frameCb()

    assert.is_false(trailUnit._raw.Visible)
    assert.is_true(trailUnit._raw.destroyed)
    assert.is_nil(trailUnit._raw.EffectBindData)
    local shieldHeld = nil
    for _, u in ipairs(driver.get_units()) do
      if u._raw.props.RenderMeshId == "official://mesh/57362" then
        shieldHeld = u
      end
    end
    assert.is_not_nil(shieldHeld)
    local shSpec = Protocol.fresnel_spec("shield")
    local expectedShRgb = math.floor(shSpec.color.r) * 65536 + math.floor(shSpec.color.g) * 256 + math.floor(shSpec.color.b)
    assert.are.equal(expectedShRgb, fresnelHistory[#fresnelHistory].rgb)

    local worldFx = MemoryWorldFxAdapter.new({
      start_time = 10.0,
      local_user_id = "p1",
      local_pos = { x = 0.0, y = 2.0, z = 0.0 },
    })
    local fxPlayer = FxPlayer.new(worldFx)
    fxPlayer:handle_event({ type = "held_item_used", casterId = "p1", itemId = Config.HELD_ITEM.SPEED_BOOST, x = 1, y = 2, z = 3 })
    fxPlayer:handle_event({ type = "held_item_used", casterId = "p1", itemId = Config.HELD_ITEM.INVULNERABLE_SHIELD, x = 1, y = 2, z = 3 })

    local createdFx = worldFx:get_created_effects()
    local createdSfx = worldFx:get_created_sounds_3d()
    assert.are.equal(2, #createdFx)
    assert.are.equal("official://effect/2423", createdFx[1].effectId)
    assert.are.equal("official://effect/3290", createdFx[2].effectId)
    assert.are.equal(2, #createdSfx)
    assert.are.equal("official://audio/10757", createdSfx[1].audioId)
    assert.are.equal("official://audio/14847", createdSfx[2].audioId)
  end)

  it("WorldAdapter 帧末销毁未续约残影，销毁宿主时释放仍活跃的循环特效单位", function()
    local env, driver = make_mock_client_env()
    local adapter = WorldAdapter.new({ env = env, isStudio = false })
    adapter.visuals.begin_frame()
    adapter.visuals.sync_speed_boost_trail("u1", 1, 2, 3)
    adapter.visuals.sync_speed_boost_trail("u2", 4, 5, 6)
    adapter.visuals.end_frame()
    adapter.visuals.begin_frame()
    adapter.visuals.sync_speed_boost_trail("u1", 7, 8, 9)
    adapter.visuals.end_frame()

    local trailUnits = {}
    for _, unit in ipairs(driver.get_units()) do
      if unit._raw.unitType == "EffectUnit" and unit._raw.props and unit._raw.props.ForceLoop == true then
        trailUnits[#trailUnits + 1] = unit
      end
    end
    assert.are.equal(2, #trailUnits, "应同时覆盖 1 个续约残影与 1 个未续约残影")
    assert.is_false(trailUnits[1]._raw.destroyed, "仍在加速中的 u1 残影应保持活跃")
    assert.is_true(trailUnits[2]._raw.destroyed, "未续约的 u2 残影须在帧末立即销毁而非回池隐藏")
    adapter.destroy()
    for _, unit in ipairs(trailUnits) do
      assert.is_true(unit._raw.destroyed, "销毁宿主后残影循环特效单位须真实 Destroy")
    end
  end)

  it("WorldAdapter 销毁后 3D 特效、3D 音效与 2D 音效端口均返回空值且不新建引擎单位", function()
    local env, driver = make_mock_client_env()
    local adapter = WorldAdapter.new({ env = env, isStudio = false })
    local eff = adapter.fx.play_effect("official://effect/320", 1, 2, 3)
    local sfx3d = adapter.fx.play_sound_3d(nil, "official://audio/4876", 1, 2, 3, 80, 1.0)
    local sfx2d = adapter.fx.spawn_sound_2d("official://audio/7531", 100, 1.0)
    assert.is_not_nil(eff)
    assert.is_not_nil(sfx3d)
    assert.is_not_nil(sfx2d)
    assert.are.equal(0, sfx3d._raw.Ended:count(), "普通非受管 3D 声道不得绑定完成信号")
    assert.are.equal(0, sfx3d._raw.Stopped:count())
    local countBefore = #driver.get_units()
    adapter.destroy()
    assert.is_false(sfx3d._raw.destroyed, "普通非受管 3D 声道不受 FxPort 受管音效表销毁")
    assert.is_nil(adapter.fx.play_effect("official://effect/320", 1, 2, 3))
    assert.is_nil(adapter.fx.play_sound_3d(nil, "official://audio/4876", 1, 2, 3, 80, 1.0))
    assert.is_nil(adapter.fx.play_sound_3d(sfx3d, "official://audio/4876", 1, 2, 3, 80, 1.0))
    assert.is_nil(adapter.fx.spawn_sound_2d("official://audio/7531", 100, 1.0))
    assert.are.equal(countBefore, #driver.get_units(), "销毁后特效与音效端口不得新建任何引擎单位")
  end)

  it("MemoryWorldFxAdapter 2D 音效端口同构支持完成回调、单次守卫、断连与音量轨迹", function()
    local adapter = MemoryWorldFxAdapter.new({ start_time = 3.0 })
    local completed = 0
    local completedArg = nil
    local unit = adapter.fx.spawn_sound_2d("official://audio/7531", 100, 1.0, {
      onComplete = function(arg)
        completed = completed + 1
        completedArg = arg
      end,
      onCompleteArg = "memory-token-1",
    })
    assert.is_not_nil(unit)
    assert.are.equal(1, unit.Ended:count())
    assert.are.equal(1, unit.Stopped:count())
    unit.Ended:Fire()
    assert.are.equal(1, completed)
    assert.are.equal("memory-token-1", completedArg, "内存适配器须同构透传 onCompleteArg")
    assert.are.equal(0, unit.Ended:count())
    assert.are.equal(0, unit.Stopped:count())
    unit.Stopped:Fire()
    assert.are.equal(1, completed)
    assert.is_true(adapter.fx.set_sound_volume(unit, 42))
    assert.are.equal(42, unit.volume)
    assert.are.equal(42, unit.volumeHistory[#unit.volumeHistory])
    local falseSetVolumeUnit = { volume = 1, volumeHistory = {}, SetVolume = function() return false end }
    assert.is_true(adapter.fx.set_sound_volume(falseSetVolumeUnit, 43), "内存适配器 SetVolume 返回 false 须同构回退属性写入")
    assert.are.equal(43, falseSetVolumeUnit.volume)
    assert.are.equal(43, falseSetVolumeUnit.volumeHistory[#falseSetVolumeUnit.volumeHistory])
    local throwSetVolumeUnit = { volume = 1, SetVolume = function() error("SetVolume unsupported") end }
    assert.is_true(adapter.fx.set_sound_volume(throwSetVolumeUnit, 44), "内存适配器 SetVolume 抛错须同构回退属性写入")
    assert.are.equal(44, throwSetVolumeUnit.volume)
    local propOnlyVolumeUnit = { volume = 5 }
    assert.is_true(adapter.fx.set_sound_volume(propOnlyVolumeUnit, 7))
    assert.are.equal(7, propOnlyVolumeUnit.volume)
    assert.is_false(adapter.fx.set_sound_volume(nil, 7))

    local stopped = adapter.fx.spawn_sound_2d("official://audio/7532", 100, 1.0, {
      onComplete = function() completed = completed + 1 end,
    })
    adapter.fx.stop_sound(stopped)
    assert.are.equal(0, stopped.Ended:count())
    assert.are.equal(0, stopped.Stopped:count())
    stopped.Stopped:Fire()
    assert.are.equal(1, completed, "stop_sound 断连后不得回调")

    local destroyed = adapter.fx.spawn_sound_2d("official://audio/7533", 100, 1.0, {
      onComplete = function() completed = completed + 1 end,
    })
    adapter.fx.destroy_unit(destroyed)
    assert.are.equal(0, destroyed.Ended:count())
    destroyed.Ended:Fire()
    assert.are.equal(1, completed, "destroy_unit 断连后不得回调")

    local unmanaged3d = adapter.fx.play_sound_3d(nil, "official://audio/4876", 1, 2, 3, 80, 1.0)
    assert.is_not_nil(unmanaged3d)
    assert.is_nil(unmanaged3d.Ended, "普通非受管 3D 声道不挂完成信号")
    local managed3dCompleted = 0
    local managed3dArg = nil
    local managed3d = adapter.fx.play_sound_3d(nil, "official://audio/5793", 1, 2, 3, 90, 1.0, {
      onComplete = function(arg)
        managed3dCompleted = managed3dCompleted + 1
        managed3dArg = arg
      end,
      onCompleteArg = "memory-3d-token",
    })
    assert.is_not_nil(managed3d)
    assert.are.equal(1, managed3d.Ended:count())
    assert.are.equal(1, managed3d.Stopped:count())
    managed3d.Ended:Fire()
    assert.are.equal(1, managed3dCompleted)
    assert.are.equal("memory-3d-token", managed3dArg)
    assert.are.equal(0, managed3d.Ended:count())
    managed3d.Stopped:Fire()
    assert.are.equal(1, managed3dCompleted)

    local resetUnit = adapter.fx.spawn_sound_2d("official://audio/7533", 100, 1.0, {
      onComplete = function() completed = completed + 1 end,
    })
    local endedThenReset = adapter.fx.spawn_sound_2d("official://audio/7531", 100, 1.0, {
      onComplete = function() completed = completed + 1 end,
    })
    endedThenReset.Ended:Fire()
    assert.are.equal(2, completed)
    assert.is_false(endedThenReset.destroyed)
    local created2dBeforeDestroy = #adapter:get_created_sounds_2d()
    local createdFxBeforeDestroy = #adapter:get_created_effects()
    adapter.destroy()
    assert.is_true(managed3d.destroyed, "受管 3D 声道须在 destroy 时统一清理")
    assert.is_nil(unmanaged3d.destroyed, "普通非受管 3D 声道不受受管表清理")
    assert.is_nil(adapter.fx.spawn_sound_2d("official://audio/7531", 100, 1.0), "Memory adapter destroy 后 2D 端口须与 FxPort 同构返回 nil")
    assert.are.equal(created2dBeforeDestroy, #adapter:get_created_sounds_2d(), "destroy 后不得新建 2D 音效记录")
    assert.is_nil(adapter.fx.play_effect("official://effect/320", 1, 2, 3), "Memory adapter destroy 后特效端口须与 FxPort 同构返回 nil")
    assert.is_nil(adapter.fx.play_sound_3d(nil, "official://audio/4876", 1, 2, 3, 80, 1.0), "Memory adapter destroy 后 3D 音效端口须与 FxPort 同构返回 nil")
    assert.are.equal(createdFxBeforeDestroy, #adapter:get_created_effects(), "destroy 后不得新建特效记录")
    assert.is_true(resetUnit.stopped, "Memory adapter destroy 须停止残留 2D 声道")
    assert.is_true(resetUnit.destroyed, "Memory adapter destroy 须销毁残留 2D 声道")
    assert.is_true(endedThenReset.stopped, "已完成断连但未销毁的 2D 声道在 destroy 时也须停止")
    assert.is_true(endedThenReset.destroyed, "已完成断连但未销毁的 2D 声道在 destroy 时也须销毁")
    assert.are.equal(0, resetUnit.Ended:count())
    resetUnit.Ended:Fire()
    assert.are.equal(2, completed, "reset 断连后不得回调")

    local argAdapter = MemoryWorldFxAdapter.new({ start_time = 4.0 })
    local falseArgCount, falseArgVal = -1, "unset"
    local falseUnit = argAdapter.fx.spawn_sound_2d("official://audio/7531", 100, 1.0, {
      onComplete = function(...)
        falseArgCount = select("#", ...)
        falseArgVal = select(1, ...)
      end,
      onCompleteArg = false,
    })
    falseUnit.Ended:Fire()
    assert.are.equal(1, falseArgCount, "内存适配器 onCompleteArg = false 须传 1 个实参")
    assert.are.equal(false, falseArgVal, "内存适配器 onCompleteArg = false 不得坍缩为 nil")

    local noArgCount = -1
    local noArgUnit = argAdapter.fx.spawn_sound_2d("official://audio/7532", 100, 1.0, {
      onComplete = function(...)
        noArgCount = select("#", ...)
      end,
    })
    noArgUnit.Ended:Fire()
    assert.are.equal(0, noArgCount, "内存适配器未传 onCompleteArg 时须零实参调用")

    local weakSettle = setmetatable({}, { __mode = "v" })
    local settledUnit
    do
      local argRef = { tag = "mem-settle" }
      weakSettle.ref = argRef
      settledUnit = argAdapter.fx.spawn_sound_2d("official://audio/7533", 100, 1.0, {
        onComplete = function() end,
        onCompleteArg = argRef,
      })
    end
    settledUnit.Ended:Fire()
    collectgarbage("collect")
    collectgarbage("collect")
    assert.is_nil(weakSettle.ref, "内存适配器 settle 后须释放 onCompleteArg 引用")

    local weakDetach = setmetatable({}, { __mode = "v" })
    local detachedUnit
    do
      local argRef = { tag = "mem-detach" }
      weakDetach.ref = argRef
      detachedUnit = argAdapter.fx.spawn_sound_2d("official://audio/7533", 100, 1.0, {
        onComplete = function() end,
        onCompleteArg = argRef,
      })
    end
    argAdapter.fx.stop_sound(detachedUnit)
    collectgarbage("collect")
    collectgarbage("collect")
    assert.is_nil(weakDetach.ref, "内存适配器 detach 后须释放 onCompleteArg 引用")
    argAdapter.destroy()
  end)

  it("MemoryWorldFxAdapter set_sound_volume 与 FxPort 同构：SetVolume 查询抛错仍回退属性写入", function()
    local env = make_mock_client_env()
    local worldAdapter = WorldAdapter.new({ env = env, isStudio = false })
    local memAdapter = MemoryWorldFxAdapter.new()
    local function makeThrowingLookupUnit()
      return setmetatable({ volume = 1, Volume = 1 }, {
        __index = function(_, key)
          if key == "SetVolume" then
            error("SetVolume lookup unsupported")
          end
        end,
      })
    end
    local worldUnit = makeThrowingLookupUnit()
    assert.is_true(worldAdapter.fx.set_sound_volume(worldUnit, 45), "FxPort 对 SetVolume 查询抛错须回退属性写入")
    assert.are.equal(45, worldUnit.Volume)
    local memUnit = makeThrowingLookupUnit()
    assert.is_true(memAdapter.fx.set_sound_volume(memUnit, 45), "MemoryWorldFxAdapter 对 SetVolume 查询抛错须同构回退属性写入")
    assert.are.equal(45, memUnit.volume)
    worldAdapter.destroy()
    memAdapter.destroy()
  end)

  it("MemoryWorldFxAdapter set_sound_volume 与 FxPort 同构：可选 volumeHistory 失败不影响成功写入", function()
    local env = make_mock_client_env()
    local worldAdapter = WorldAdapter.new({ env = env, isStudio = false })
    local memAdapter = MemoryWorldFxAdapter.new()
    local function makeRejectHistoryUnit()
      return setmetatable({}, {
        __newindex = function(t, key, value)
          if key == "volumeHistory" then
            error("volume history unavailable")
          end
          rawset(t, key, value)
        end,
      })
    end
    local worldUnit = makeRejectHistoryUnit()
    assert.is_true(worldAdapter.fx.set_sound_volume(worldUnit, 46), "FxPort 不依赖 volumeHistory 轨迹")
    assert.are.equal(46, worldUnit.Volume)
    local memUnit = makeRejectHistoryUnit()
    assert.is_true(memAdapter.fx.set_sound_volume(memUnit, 46), "MemoryWorldFxAdapter 可选 volumeHistory 失败不得使成功写入失败")
    assert.are.equal(46, memUnit.volume)
    assert.is_nil(memUnit.volumeHistory)
    worldAdapter.destroy()
    memAdapter.destroy()
  end)

  it("本地红名降临在播时五杀剥离重复 5793 并保留主音效顺延播放", function()
    local fx = start_multi_kill_client()
    fx.at(1.0)
    fx.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    local enter = new_2d_sound_units(fx.units, 1)
    assert.are.equal(1, #enter)
    assert.are.equal("official://audio/5793", enter[1]._raw.props.SoundId)

    local beforeKill = #fx.units + 1
    fx.at(1.05)
    fx.emit_kill(5)
    assert.are.equal(0, #new_2d_sound_units(fx.units, beforeKill), "红名在播期间五杀只进入待播槽")
    assert.are.equal(0, enter[1]._raw.stops)

    fx.at(1.1)
    enter[1]._raw.Ended:Fire()
    local afterGap = #fx.units + 1
    fx.at(1.19)
    assert.are.equal(0, #new_2d_sound_units(fx.units, afterGap), "GapTime 未到不得出队五杀")
    fx.at(1.2)
    local penta = new_2d_sound_units(fx.units, afterGap)
    assert.are.equal(1, #penta, "五杀须剥离重复的副音效 5793")
    assert.are.equal("official://audio/7533", penta[1]._raw.props.SoundId)
    assert.are.equal("2D", penta[1]._raw.props.SoundType)
    assert.are.equal(1, penta[1]._raw.plays)
    assert.are.equal(1, count_2d_sound_id(fx.units, "official://audio/5793"))
  end)

  it("红名降临结束进入 gap 后，待播配对五杀不被同一玩家重复红名顶掉且 7533 仍出队", function()
    local fx = start_multi_kill_client()
    fx.at(1.0)
    fx.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    local enter = new_2d_sound_units(fx.units, 1)
    assert.are.equal(1, #enter)
    assert.are.equal("official://audio/5793", enter[1]._raw.props.SoundId)

    fx.at(1.10)
    enter[1]._raw.Ended:Fire()

    local beforeKill = #fx.units + 1
    fx.at(1.15)
    fx.emit_kill(5)
    assert.are.equal(0, #new_2d_sound_units(fx.units, beforeKill), "gap 内五杀仅进入待播槽")

    local beforeDuplicate = #fx.units + 1
    fx.at(1.16)
    fx.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    assert.are.equal(0, #new_2d_sound_units(fx.units, beforeDuplicate), "重复本地红名不得重播 5793 也不得顶掉待播配对五杀")

    local beforeDrain = #fx.units + 1
    fx.at(1.19)
    assert.are.equal(0, #new_2d_sound_units(fx.units, beforeDrain), "GapTime 未到不得出队")
    fx.at(1.20)
    local penta = new_2d_sound_units(fx.units, beforeDrain)
    assert.are.equal(1, #penta, "待播五杀须仍按配对剥离 5793 并播放 7533")
    assert.are.equal("official://audio/7533", penta[1]._raw.props.SoundId)
    assert.are.equal(1, count_2d_sound_id(fx.units, "official://audio/5793"))

    -- 已剥离 5793 的配对五杀在播期间，重复本地红名降临仍须丢弃且不得抢占 7533
    local beforeActiveDuplicate = #fx.units + 1
    fx.at(1.21)
    fx.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    assert.are.equal(0, #new_2d_sound_units(fx.units, beforeActiveDuplicate), "剥离 5793 后的配对五杀在播期间不得被重复本地红名抢占")
    assert.are.equal(0, penta[1]._raw.stops)
    assert.is_false(penta[1]._raw.destroyed)
    assert.are.equal(1, count_2d_sound_id(fx.units, "official://audio/5793"))

    -- 负向对照：队列回到 idle 后同一玩家再次红名降临仍应立即播放（不存在通用播后窗口）
    fx.at(1.30)
    penta[1]._raw.Ended:Fire()
    fx.at(1.40)
    local beforeIdle = #fx.units + 1
    fx.at(1.50)
    fx.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    local again = new_2d_sound_units(fx.units, beforeIdle)
    assert.are.equal(1, #again, "idle 后同一玩家红名降临须照常播放")
    assert.are.equal("official://audio/5793", again[1]._raw.props.SoundId)
    ClientInit.Destroy()

    -- 邻接路径：从 idle 窗口内直接起播剥离 5793 的五杀同样在播期拒绝本地重复红名，但保留其他玩家红名与终结抢占
    local direct = start_multi_kill_client()
    direct.at(1.0)
    direct.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    local dEnter = new_2d_sound_units(direct.units, 1)[1]
    direct.at(1.10)
    dEnter._raw.Ended:Fire()
    direct.at(1.20)
    local beforeDirectPenta = #direct.units + 1
    direct.at(1.25)
    direct.emit_kill(5)
    local directPenta = new_2d_sound_units(direct.units, beforeDirectPenta)
    assert.are.equal(1, #directPenta)
    assert.are.equal("official://audio/7533", directPenta[1]._raw.props.SoundId)
    local beforeDirectDup = #direct.units + 1
    direct.at(1.26)
    direct.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    assert.are.equal(0, #new_2d_sound_units(direct.units, beforeDirectDup), "从 idle 直接起播的剥离五杀在播期须拒绝重复本地红名")
    assert.are.equal(0, directPenta[1]._raw.stops)
    local beforeOther = #direct.units + 1
    direct.at(1.27)
    direct.emit_events({ { type = "red_name_enter", userId = "other", nickname = "Other", killStreak = 5 } })
    local otherEnter = new_2d_sound_units(direct.units, beforeOther)
    assert.are.equal(1, #otherEnter, "其他玩家红名降临须照常抢占剥离后的本地五杀")
    assert.are.equal("official://audio/5793", otherEnter[1]._raw.props.SoundId)
    local beforeShutdown = #direct.units + 1
    direct.at(1.28)
    direct.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "other" } })
    local shutdown = new_2d_sound_units(direct.units, beforeShutdown)
    assert.are.equal(1, #shutdown, "终结播报须照常抢占")
    assert.are.equal("official://audio/5150", shutdown[1]._raw.props.SoundId)
  end)

  it("反序到达：本地五杀在播时红名降临重复音频被丢弃且不打断五杀，窗口外恢复", function()
    local fx = start_multi_kill_client()
    fx.at(1.0)
    fx.emit_kill(5)
    local penta = new_2d_sound_units(fx.units, 1)
    assert.are.equal(2, #penta)
    assert.are.equal("official://audio/7533", penta[1]._raw.props.SoundId)
    assert.are.equal("official://audio/5793", penta[2]._raw.props.SoundId)

    local beforeEnter = #fx.units + 1
    fx.at(1.1)
    fx.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    assert.are.equal(0, #new_2d_sound_units(fx.units, beforeEnter), "反序重复红名音频请求必须丢弃")
    assert.are.equal(0, penta[1]._raw.stops)
    assert.are.equal(0, penta[2]._raw.stops)
    assert.is_false(penta[1]._raw.destroyed)
    assert.is_false(penta[2]._raw.destroyed)

    fx.at(1.2)
    penta[1]._raw.Ended:Fire()
    penta[2]._raw.Ended:Fire()
    fx.at(1.3)
    local beforeRecent = #fx.units + 1
    fx.at(1.4)
    fx.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    assert.are.equal(0, #new_2d_sound_units(fx.units, beforeRecent), "窗口内刚播放过的五杀仍须丢弃重复红名音频")
    fx.at(2.69)
    fx.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    assert.are.equal(0, #new_2d_sound_units(fx.units, beforeRecent), "实际完成时刻 2.53 起算 1.5s 窗口内仍须去重")
    local beforeLate = #fx.units + 1
    fx.at(4.04)
    fx.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    local late = new_2d_sound_units(fx.units, beforeLate)
    assert.are.equal(1, #late, "去重窗口外再次红名降临须恢复播放")
    assert.are.equal("official://audio/5793", late[1]._raw.props.SoundId)
  end)

  it("本地红名降临去重窗口内五杀仍剥离 5793，窗口外恢复完整复合 cue", function()
    local fx = start_multi_kill_client()
    fx.at(1.0)
    fx.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    local enter = new_2d_sound_units(fx.units, 1)[1]
    assert.are.equal("official://audio/5793", enter._raw.props.SoundId)
    fx.at(1.1)
    enter._raw.Ended:Fire()
    fx.at(1.2)

    local beforeRecent = #fx.units + 1
    fx.at(2.49)
    fx.emit_kill(5)
    local stripped = new_2d_sound_units(fx.units, beforeRecent)
    assert.are.equal(1, #stripped, "窗口内刚播放过的本地红名仍须剥离五杀副音效")
    assert.are.equal("official://audio/7533", stripped[1]._raw.props.SoundId)

    fx.at(2.5)
    stripped[1]._raw.Ended:Fire()
    fx.at(2.6)
    local beforeExpired = #fx.units + 1
    fx.emit_kill(5)
    local full = new_2d_sound_units(fx.units, beforeExpired)
    assert.are.equal(2, #full, "去重窗口外再次五杀须恢复完整复合 cue")
    assert.are.equal("official://audio/7533", full[1]._raw.props.SoundId)
    assert.are.equal("official://audio/5793", full[2]._raw.props.SoundId)
  end)

  it("反序到达：待播五杀包含 5793 时本地红名降临被丢弃且五杀继续顺延完整播放", function()
    local fx = start_multi_kill_client()
    fx.at(1.0)
    fx.emit_kill(2)
    local double = new_2d_sound_units(fx.units, 1)[1]
    assert.are.equal("official://audio/7531", double._raw.props.SoundId)

    fx.at(1.05)
    fx.emit_kill(5)
    assert.are.equal(1, #new_2d_sound_units(fx.units, 1), "五杀进入待播槽")

    local beforeEnter = #fx.units + 1
    fx.at(1.1)
    fx.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    assert.are.equal(0, #new_2d_sound_units(fx.units, beforeEnter), "待播五杀已含 5793 时本地红名音频须被丢弃")
    assert.are.equal(0, double._raw.stops)
    assert.is_false(double._raw.destroyed)

    fx.at(1.2)
    double._raw.Ended:Fire()
    local afterGap = #fx.units + 1
    fx.at(1.29)
    assert.are.equal(0, #new_2d_sound_units(fx.units, afterGap))
    fx.at(1.3)
    local penta = new_2d_sound_units(fx.units, afterGap)
    assert.are.equal(2, #penta, "被丢弃的红名音频不得影响待播五杀完整复合 cue")
    assert.are.equal("official://audio/7533", penta[1]._raw.props.SoundId)
    assert.are.equal("official://audio/5793", penta[2]._raw.props.SoundId)
  end)

  it("已处于红名状态后再次五杀不误触发去重，完整播放 7533 与 5793", function()
    local fx = start_multi_kill_client()
    fx.at(1.0)
    fx.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    local enter = new_2d_sound_units(fx.units, 1)[1]
    fx.at(1.1)
    enter._raw.Ended:Fire()
    fx.at(1.2)
    local beforeKill = #fx.units + 1
    fx.at(4.7)
    fx.emit_kill(5)
    local penta = new_2d_sound_units(fx.units, beforeKill)
    assert.are.equal(2, #penta)
    assert.are.equal("official://audio/7533", penta[1]._raw.props.SoundId)
    assert.are.equal("official://audio/5793", penta[2]._raw.props.SoundId)
  end)

  it("单杀累加到 5 连杀时 5331 与红名降临 5793 均照常播放", function()
    local fx = start_multi_kill_client()
    fx.at(1.0)
    fx.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    local beforeSingle = #fx.units + 1
    fx.emit_kill(1)
    local single = new_sound_units(fx.units, beforeSingle)
    assert.are.equal(1, #single)
    assert.are.equal("official://audio/5331", single[1]._raw.props.SoundId)
    assert.are.equal("3D", single[1]._raw.props.SoundType)
    local enter = new_2d_sound_units(fx.units, 1)
    assert.are.equal(1, #enter)
    assert.are.equal("official://audio/5793", enter[1]._raw.props.SoundId)
  end)

  it("其他玩家红名降临不被本地五杀去重，仍抢占本地多杀并播放 5793", function()
    local fx = start_multi_kill_client()
    fx.at(1.0)
    fx.emit_kill(5)
    local localPenta = new_2d_sound_units(fx.units, 1)
    assert.are.equal(2, #localPenta)
    local beforeEnter = #fx.units + 1
    fx.at(1.1)
    fx.emit_events({ { type = "red_name_enter", userId = "other", nickname = "Other", killStreak = 5 } })
    local enter = new_2d_sound_units(fx.units, beforeEnter)
    assert.are.equal(1, #enter)
    assert.are.equal("official://audio/5793", enter[1]._raw.props.SoundId)
    assert.are.equal(2, count_2d_sound_id(fx.units, "official://audio/5793"))
    assert.are.equal(0, localPenta[1]._raw.stops)
    assert.is_false(localPenta[1]._raw.destroyed)
    fx.at(1.16)
    assert.are.equal(1, localPenta[1]._raw.stops)
    assert.is_true(localPenta[1]._raw.destroyed)
    assert.is_false(enter[1]._raw.destroyed)
  end)

  it("其他玩家红名降临在播时本地五杀仍完整保留 7533 与 5793", function()
    local fx = start_multi_kill_client()
    fx.at(1.0)
    fx.emit_events({ { type = "red_name_enter", userId = "other", nickname = "Other", killStreak = 5 } })
    local enter = new_2d_sound_units(fx.units, 1)[1]
    assert.are.equal("official://audio/5793", enter._raw.props.SoundId)
    local beforeKill = #fx.units + 1
    fx.at(1.05)
    fx.emit_kill(5)
    assert.are.equal(0, #new_2d_sound_units(fx.units, beforeKill))
    fx.at(1.1)
    enter._raw.Ended:Fire()
    fx.at(1.2)
    local penta = new_2d_sound_units(fx.units, beforeKill)
    assert.are.equal(2, #penta, "其他玩家红名不得触发本地五杀去重")
    assert.are.equal("official://audio/7533", penta[1]._raw.props.SoundId)
    assert.are.equal("official://audio/5793", penta[2]._raw.props.SoundId)
  end)

  it("五杀档位改为不含 5793 的自定义音效时，去重不误触发", function()
    local audio = VisualAssets.MULTI_KILL.TIERS[4].audio
    local oldPrimary, oldSecondary = audio.primaryAudioId, audio.secondaryAudioId
    local ok, err = pcall(function()
      audio.primaryAudioId = "custom://voice/five-kill"
      audio.secondaryAudioId = nil

      local reverse = start_multi_kill_client()
      reverse.at(1.0)
      reverse.emit_kill(5)
      local custom = new_2d_sound_units(reverse.units, 1)
      assert.are.equal(1, #custom)
      assert.are.equal("custom://voice/five-kill", custom[1]._raw.props.SoundId)
      local beforeEnter = #reverse.units + 1
      reverse.at(1.1)
      reverse.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
      local enter = new_2d_sound_units(reverse.units, beforeEnter)
      assert.are.equal(1, #enter, "五杀不含 5793 时不得丢弃本地红名降临音频")
      assert.are.equal("official://audio/5793", enter[1]._raw.props.SoundId)

      local forward = start_multi_kill_client()
      forward.at(1.0)
      forward.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
      local redEnter = new_2d_sound_units(forward.units, 1)[1]
      assert.are.equal("official://audio/5793", redEnter._raw.props.SoundId)
      local beforeKill = #forward.units + 1
      forward.at(1.05)
      forward.emit_kill(5)
      forward.at(1.1)
      redEnter._raw.Ended:Fire()
      forward.at(1.2)
      local penta = new_2d_sound_units(forward.units, beforeKill)
      assert.are.equal(1, #penta)
      assert.are.equal("custom://voice/five-kill", penta[1]._raw.props.SoundId)
      assert.are.equal(1, count_2d_sound_id(forward.units, "official://audio/5793"))
    end)
    audio.primaryAudioId, audio.secondaryAudioId = oldPrimary, oldSecondary
    assert.is_true(ok, err)
  end)

  it("去重窗口长度读取 VisualAssets.ANNOUNCER.dedupWindowSec", function()
    local announcer = VisualAssets.ANNOUNCER
    local oldWindow = announcer.dedupWindowSec
    local ok, err = pcall(function()
      announcer.dedupWindowSec = 0.2
      local fx = start_multi_kill_client()
      fx.at(1.0)
      fx.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
      local enter = new_2d_sound_units(fx.units, 1)[1]
      fx.at(1.1)
      enter._raw.Ended:Fire()
      fx.at(1.2)
      local beforeKill = #fx.units + 1
      fx.at(2.7)
      fx.emit_kill(5)
      local penta = new_2d_sound_units(fx.units, beforeKill)
      assert.are.equal(2, #penta, "缩短后的去重窗口外应恢复完整复合 cue")
    end)
    announcer.dedupWindowSec = oldWindow
    assert.is_true(ok, err)
  end)

  it("FxPlayer destroy 清空 5793 去重历史，后续播报恢复完整复合 cue", function()
    local adapter = MemoryWorldFxAdapter.new({
      start_time = 1.0,
      local_user_id = "local",
      local_pos = { x = 0.0, y = 2.0, z = 0.0 },
    })
    local fxPlayer = FxPlayer.new(adapter)
    fxPlayer:begin_frame(1.0)
    fxPlayer:handle_event({ type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 })
    local created = adapter:get_created_sounds_2d()
    assert.are.equal(1, #created)
    assert.are.equal("official://audio/5793", created[1].audioId)
    fxPlayer:destroy()
    assert.is_true(created[1].destroyed)

    adapter:set_time(1.05)
    fxPlayer:begin_frame(1.05)
    fxPlayer:handle_event({
      type = "player_kill", killerId = "local", victimId = "v5", multiKillCount = 5,
      x = 3.0, y = 2.0, z = 0.0,
    })
    created = adapter:get_created_sounds_2d()
    assert.are.equal(3, #created, "destroy 后须清空红名降临去重历史")
    assert.are.equal("official://audio/7533", created[2].audioId)
    assert.are.equal("official://audio/5793", created[3].audioId)

    fxPlayer:destroy()
    adapter:set_time(1.06)
    fxPlayer:begin_frame(1.06)
    fxPlayer:handle_event({ type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 })
    created = adapter:get_created_sounds_2d()
    assert.are.equal(4, #created, "destroy 后须清空五杀 5793 去重历史")
    assert.are.equal("official://audio/5793", created[4].audioId)

    local fx = start_multi_kill_client()
    fx.at(1.0)
    fx.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    ClientInit.Destroy()
    local fresh = start_multi_kill_client()
    fresh.at(1.05)
    fresh.emit_kill(5)
    local penta = new_2d_sound_units(fresh.units, 1)
    assert.are.equal(2, #penta, "新会话不受上一会话去重历史影响")
    assert.are.equal("official://audio/7533", penta[1]._raw.props.SoundId)
    assert.are.equal("official://audio/5793", penta[2]._raw.props.SoundId)
  end)

  it("Play 同步触发 Ended/Stopped 时复合 cue 不提前进入 gap 且不遗留孤儿声道", function()
    -- 场景 A：首声道在 Play 内同步 Ended，次声道继续播放
    local syncFirst = start_multi_kill_client({
      onCreateSound2d = function(props)
        if props.SoundId == "official://audio/7533" then
          return { syncEnd = true }
        end
        return nil
      end,
    })
    syncFirst.at(1.0)
    syncFirst.emit_kill(5)
    local penta = new_2d_sound_units(syncFirst.units, 1)
    assert.are.equal(2, #penta, "双声道均应创建且不被首声道同步完成阻断")
    assert.is_false(penta[1]._raw.destroyed, "次声道仍在播时首声道不得提前销毁")
    assert.is_false(penta[2]._raw.destroyed)
    local beforePending = #syncFirst.units + 1
    syncFirst.at(1.05)
    syncFirst.emit_kill(3)
    syncFirst.at(1.25)
    assert.are.equal(0, #new_2d_sound_units(syncFirst.units, beforePending), "次声道未完成前不得提前进入 gap 出队")
    penta[2]._raw.Ended:Fire()
    assert.is_true(penta[1]._raw.destroyed, "次声道完成后首声道须一并销毁无孤儿")
    assert.is_true(penta[2]._raw.destroyed)
    assert.are.equal(1, penta[1]._raw.destroys)
    assert.are.equal(1, penta[2]._raw.destroys)
    syncFirst.at(1.34)
    assert.are.equal(0, #new_2d_sound_units(syncFirst.units, beforePending))
    syncFirst.at(1.35)
    local nextUnits = new_2d_sound_units(syncFirst.units, beforePending)
    assert.are.equal(1, #nextUnits)
    assert.are.equal("official://audio/7532", nextUnits[1]._raw.props.SoundId)
    ClientInit.Destroy()

    -- 场景 B：双声道均在 Play 内同步触发 Stopped/Ended，完成后直接清理并进入 gap
    local syncBoth = start_multi_kill_client({
      onCreateSound2d = function(props)
        if props.SoundId == "official://audio/7533" then
          return { syncStop = true }
        elseif props.SoundId == "official://audio/5793" then
          return { syncEnd = true }
        end
        return nil
      end,
    })
    syncBoth.at(2.0)
    syncBoth.emit_kill(5)
    local bothUnits = new_2d_sound_units(syncBoth.units, 1)
    assert.are.equal(2, #bothUnits)
    assert.is_true(bothUnits[1]._raw.destroyed, "双声道均同步完成后首声道须立即销毁")
    assert.is_true(bothUnits[2]._raw.destroyed, "双声道均同步完成后次声道须立即销毁")
    assert.are.equal(1, bothUnits[1]._raw.destroys)
    assert.are.equal(1, bothUnits[2]._raw.destroys)
    local beforeNext = #syncBoth.units + 1
    syncBoth.at(2.05)
    syncBoth.emit_kill(2)
    assert.are.equal(0, #new_2d_sound_units(syncBoth.units, beforeNext), "同步完成后须遵守 GapTime")
    syncBoth.at(2.1)
    local afterGap = new_2d_sound_units(syncBoth.units, beforeNext)
    assert.are.equal(1, #afterGap)
    assert.are.equal("official://audio/7531", afterGap[1]._raw.props.SoundId)
    ClientInit.Destroy()

    -- 场景 C：五杀主声道成功、副声道在 Play 内同步触发 Stopped 后返回 false（或抛错）且无降级时，不得误扣减主声道计数并提前销毁主声道
    for _, failSpec in ipairs({
      { syncStop = true, playReturnsFalse = true },
      { syncStop = true, playThrows = true },
    }) do
      local syncFailSec = start_multi_kill_client({
        onCreateSound2d = function(props)
          if props.SoundId == "official://audio/5793" then
            return failSpec
          end
          return nil
        end,
        onPlayLocalSound = function(audioId)
          if audioId == "official://audio/5793" then
            return false
          end
        end,
        onCreateSound3d = function(props)
          if props.SoundId == "official://audio/5793" then
            return false
          end
          return nil
        end,
      })
      syncFailSec.at(3.0)
      syncFailSec.emit_kill(5)
      local secFailUnits = new_2d_sound_units(syncFailSec.units, 1)
      assert.are.equal(2, #secFailUnits)
      assert.are.equal("official://audio/7533", secFailUnits[1]._raw.props.SoundId)
      assert.is_false(secFailUnits[1]._raw.destroyed, "副声道 Play 失败前的同步 Stopped 不得误销毁主声道")
      assert.are.equal("official://audio/5793", secFailUnits[2]._raw.props.SoundId)
      assert.is_true(secFailUnits[2]._raw.destroyed, "失败的副声道须由端口清理销毁")
      local beforePendingSec = #syncFailSec.units + 1
      syncFailSec.at(3.05)
      syncFailSec.emit_kill(3)
      syncFailSec.at(3.20)
      assert.are.equal(0, #new_2d_sound_units(syncFailSec.units, beforePendingSec), "主声道未完成前不得提前进入 gap 出队")
      assert.is_false(secFailUnits[1]._raw.destroyed)
      secFailUnits[1]._raw.Ended:Fire()
      assert.is_true(secFailUnits[1]._raw.destroyed, "主声道真正完成后须销毁")
      syncFailSec.at(3.29)
      assert.are.equal(0, #new_2d_sound_units(syncFailSec.units, beforePendingSec))
      syncFailSec.at(3.30)
      local queuedM3 = new_2d_sound_units(syncFailSec.units, beforePendingSec)
      assert.are.equal(1, #queuedM3)
      assert.are.equal("official://audio/7532", queuedM3[1]._raw.props.SoundId)
      ClientInit.Destroy()
    end
  end)

  it("混合受管 2D 与无句柄本地降级时，受管声道结束后仍须等待 Watchdog 推进待播项", function()
    local fx = start_multi_kill_client({
      onCreateSound2d = function(props)
        if props.SoundId == "official://audio/5793" then
          return false
        end
        return nil
      end,
      onCreateSound3d = function(props)
        if props.SoundId == "official://audio/5793" then
          return false
        end
        return nil
      end,
    })
    fx.at(1.0)
    fx.emit_kill(5)
    local managed = new_2d_sound_units(fx.units, 1)
    assert.are.equal(1, #managed)
    assert.are.equal("official://audio/7533", managed[1]._raw.props.SoundId)
    assert.are.equal(1, #fx.localSounds)
    assert.are.equal("official://audio/5793", fx.localSounds[1].audioId)
    local beforePending = #fx.units + 1
    fx.at(1.2)
    managed[1]._raw.Ended:Fire()
    fx.at(1.4)
    assert.are.equal(0, #new_2d_sound_units(fx.units, beforePending), "存在无句柄降级声道时不得在受管声道结束后提前出队")
    fx.at(1.70)
    fx.emit_kill(3)
    fx.at(4.56)
    assert.are.equal(0, #new_2d_sound_units(fx.units, beforePending))
    fx.at(4.57)
    assert.is_true(managed[1]._raw.destroyed, "Watchdog 到期须销毁受管声道")
    assert.are.equal(0, #new_2d_sound_units(fx.units, beforePending), "Watchdog 后须经过 GapTime")
    fx.at(4.67)
    local nextUnits = new_2d_sound_units(fx.units, beforePending)
    assert.are.equal(1, #nextUnits)
    assert.are.equal("official://audio/7532", nextUnits[1]._raw.props.SoundId)
  end)

  it("在播声道首次触发 Stopped 时正常推进队列并断连销毁", function()
    local fx = start_multi_kill_client()
    fx.at(1.0)
    fx.emit_kill(2)
    local first = new_2d_sound_units(fx.units, 1)[1]
    fx.at(1.1)
    fx.emit_kill(3)
    fx.at(1.2)
    first._raw.Stopped:Fire()
    assert.is_true(first._raw.destroyed)
    assert.are.equal(0, first._raw.Ended:count())
    assert.are.equal(0, first._raw.Stopped:count())
    local afterFirst = #fx.units + 1
    fx.at(1.29)
    assert.are.equal(0, #new_2d_sound_units(fx.units, afterFirst))
    fx.at(1.3)
    local nextUnits = new_2d_sound_units(fx.units, afterFirst)
    assert.are.equal(1, #nextUnits)
    assert.are.equal("official://audio/7532", nextUnits[1]._raw.props.SoundId)
  end)

  it("同 tick 红名降临→五杀（无终结）仅播放一次 5793 且五杀保留主音效 7533", function()
    local fx = start_multi_kill_client()
    fx.at(1.0)
    fx.emit_events({
      { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 },
      {
        type = "player_kill", killerId = "local", victimId = "v5",
        multiKillCount = 5, suppressMultiKillPresentation = false, x = 3.0, y = 2.0, z = 0.0,
      },
    })
    local enter = new_2d_sound_units(fx.units, 1)
    assert.are.equal(1, #enter)
    assert.are.equal("official://audio/5793", enter[1]._raw.props.SoundId)
    local afterEnter = #fx.units + 1
    fx.at(1.2)
    enter[1]._raw.Ended:Fire()
    fx.at(1.3)
    local penta = new_2d_sound_units(fx.units, afterEnter)
    assert.are.equal(1, #penta, "同 tick 红名降临后五杀须仅保留 7533")
    assert.are.equal("official://audio/7533", penta[1]._raw.props.SoundId)
    assert.are.equal(1, count_2d_sound_id(fx.units, "official://audio/5793"))
  end)

  it("五杀 5793 配对仅消费一次：同窗口内第二次无关五杀恢复完整复合 cue，长播放红名在播期与播后窗口内不提前过期", function()
    -- 场景 A：红名降临后连续两次本地五杀，第一次消费配对（含折叠升档），第二次恢复 7533+5793
    local fx = start_multi_kill_client()
    fx.at(1.0)
    fx.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    local enter = new_2d_sound_units(fx.units, 1)[1]
    fx.at(1.05)
    fx.emit_kill(5)
    fx.at(1.08)
    fx.emit_kill(6)
    fx.at(1.1)
    enter._raw.Ended:Fire()
    local beforeFirstPenta = #fx.units + 1
    fx.at(1.2)
    local firstPenta = new_2d_sound_units(fx.units, beforeFirstPenta)
    assert.are.equal(1, #firstPenta, "折叠后的首个配对五杀须剥离 5793")
    assert.are.equal("official://audio/7533", firstPenta[1]._raw.props.SoundId)
    fx.at(1.3)
    firstPenta[1]._raw.Ended:Fire()
    fx.at(1.4)
    local beforeSecondPenta = #fx.units + 1
    fx.at(1.5)
    fx.emit_kill(5)
    local secondPenta = new_2d_sound_units(fx.units, beforeSecondPenta)
    assert.are.equal(2, #secondPenta, "配对已被消费后，同窗口内后续无关五杀须完整播放 7533 与 5793")
    assert.are.equal("official://audio/7533", secondPenta[1]._raw.props.SoundId)
    assert.are.equal("official://audio/5793", secondPenta[2]._raw.props.SoundId)
    ClientInit.Destroy()

    -- 场景 B：本地红名降临持续播放超过 dedupWindowSec（1.8s > 1.5s）后结束，在播期与播后窗口内均有效
    local longEnter = start_multi_kill_client()
    longEnter.at(1.0)
    longEnter.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    local enterUnit = new_2d_sound_units(longEnter.units, 1)[1]
    longEnter.at(2.8)
    enterUnit._raw.Ended:Fire()
    longEnter.at(2.9)
    local beforeAfterLong = #longEnter.units + 1
    longEnter.at(3.5)
    longEnter.emit_kill(5)
    local stripped = new_2d_sound_units(longEnter.units, beforeAfterLong)
    assert.are.equal(1, #stripped, "以结束时刻 2.8 起算 1.5s 窗口内（3.5）仍须剥离 5793")
    assert.are.equal("official://audio/7533", stripped[1]._raw.props.SoundId)
  end)

  it("动态配置 5793 契约：入队后开启副音效 5793 仍剥离、主音效为 5793 绝不剥离、非共享 5793 不反序误去重", function()
    local audio = VisualAssets.MULTI_KILL.TIERS[4].audio
    local enterCfg = VisualAssets.FX_ASSETS.red_name_enter
    local oldPrimary, oldSecondary = audio.primaryAudioId, audio.secondaryAudioId
    local oldEnterAudio = enterCfg.audioId
    local ok, err = pcall(function()
      -- 1) 入队时 secondaryAudioId 为 nil，出队前动态启用 5793 时仍须剥离
      audio.primaryAudioId = "official://audio/7533"
      audio.secondaryAudioId = nil
      local dyn = start_multi_kill_client()
      dyn.at(1.0)
      dyn.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
      local enterUnit = new_2d_sound_units(dyn.units, 1)[1]
      dyn.at(1.05)
      dyn.emit_kill(5)
      audio.secondaryAudioId = "official://audio/5793"
      dyn.at(1.1)
      enterUnit._raw.Ended:Fire()
      local beforePenta = #dyn.units + 1
      dyn.at(1.2)
      local dynPenta = new_2d_sound_units(dyn.units, beforePenta)
      assert.are.equal(1, #dynPenta, "入队后动态开启副音效 5793 在出队时仍须剥离")
      assert.are.equal("official://audio/7533", dynPenta[1]._raw.props.SoundId)
      ClientInit.Destroy()

      -- 2) 若主音效本身配置为 5793，绝不剥离主音效
      audio.primaryAudioId = "official://audio/5793"
      audio.secondaryAudioId = nil
      local prim = start_multi_kill_client()
      prim.at(1.0)
      prim.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
      local primEnter = new_2d_sound_units(prim.units, 1)[1]
      prim.at(1.05)
      prim.emit_kill(5)
      prim.at(1.1)
      primEnter._raw.Ended:Fire()
      local beforePrim = #prim.units + 1
      prim.at(1.2)
      local primPenta = new_2d_sound_units(prim.units, beforePrim)
      assert.are.equal(1, #primPenta, "配置为主音效的 5793 绝不得被剥离")
      assert.are.equal("official://audio/5793", primPenta[1]._raw.props.SoundId)
      ClientInit.Destroy()

      -- 3) 红名降临改为非 5793 自定义音频时，本地五杀不得反序误去重红名降临
      audio.primaryAudioId = oldPrimary
      audio.secondaryAudioId = oldSecondary
      enterCfg.audioId = "custom://voice/red-name-enter"
      local rev = start_multi_kill_client()
      rev.at(1.0)
      rev.emit_kill(5)
      local beforeCustomEnter = #rev.units + 1
      rev.at(1.1)
      rev.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
      local customEnter = new_2d_sound_units(rev.units, beforeCustomEnter)
      assert.are.equal(1, #customEnter, "红名降临不含共享 5793 时不得被本地五杀反序丢弃")
      assert.are.equal("custom://voice/red-name-enter", customEnter[1]._raw.props.SoundId)
    end)
    audio.primaryAudioId, audio.secondaryAudioId = oldPrimary, oldSecondary
    enterCfg.audioId = oldEnterAudio
    assert.is_true(ok, err)
  end)

  it("优先级仲裁一致性：仅全房事件可抢占或跳过 gap，且高优待播不被低优覆盖", function()
    -- 1) 即使调高 multi_kill 数值优先级，本地多杀仍不得抢占全房播报或跳过 gap
    local prio = VisualAssets.ANNOUNCER.priority
    local oldMultiPrio = prio.multi_kill
    local ok, err = pcall(function()
      prio.multi_kill = 200
      local fx = start_multi_kill_client()
      fx.at(1.0)
      fx.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "A" } })
      local shutdown = new_2d_sound_units(fx.units, 1)[1]
      local beforeKill = #fx.units + 1
      fx.at(1.1)
      fx.emit_kill(5)
      assert.are.equal(0, #new_2d_sound_units(fx.units, beforeKill), "本地多杀绝不得抢占全房终结")
      assert.are.equal(0, shutdown._raw.stops)
      fx.at(1.15)
      fx.emit_events({ { type = "red_name_enter", userId = "other", killStreak = 5 } })
      fx.at(1.2)
      shutdown._raw.Ended:Fire()
      local afterShutdown = #fx.units + 1
      fx.at(1.25)
      fx.emit_kill(4)
      assert.are.equal(0, #new_2d_sound_units(fx.units, afterShutdown), "本地多杀不得跳过 gap 或覆盖待播全房红名")
      fx.at(1.3)
      local nextUnits = new_2d_sound_units(fx.units, afterShutdown)
      assert.are.equal(1, #nextUnits)
      assert.are.equal("official://audio/5793", nextUnits[1]._raw.props.SoundId)
      ClientInit.Destroy()
    end)
    prio.multi_kill = oldMultiPrio
    assert.is_true(ok, err)

    -- 2) 反例：S 在播 + S 待播时，后续 M 与 E 均不得替换待播 S
    local keepS = start_multi_kill_client()
    keepS.at(1.0)
    keepS.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "A" } })
    local s1 = new_2d_sound_units(keepS.units, 1)[1]
    keepS.at(1.05)
    keepS.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "B" } })
    keepS.at(1.1)
    keepS.emit_kill(5)
    keepS.at(1.12)
    keepS.emit_events({ { type = "red_name_enter", userId = "other", killStreak = 5 } })
    keepS.at(1.2)
    s1._raw.Ended:Fire()
    local afterS1 = #keepS.units + 1
    keepS.at(1.3)
    local s2 = new_2d_sound_units(keepS.units, afterS1)
    assert.are.equal(1, #s2, "待播终结不得被后续多杀或红名降临覆盖")
    assert.are.equal("official://audio/5150", s2[1]._raw.props.SoundId)
    ClientInit.Destroy()

    -- 3) 反例：S 在播 + 本地红名待播时，到达的本地五杀被高优待播丢弃且不提前消费红名 5793 配对
    local pendingE = start_multi_kill_client()
    pendingE.at(1.0)
    pendingE.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "A" } })
    local sUnit = new_2d_sound_units(pendingE.units, 1)[1]
    pendingE.at(1.05)
    pendingE.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    pendingE.at(1.08)
    pendingE.emit_kill(5)
    pendingE.at(1.1)
    sUnit._raw.Ended:Fire()
    local afterS = #pendingE.units + 1
    pendingE.at(1.2)
    local localEnter = new_2d_sound_units(pendingE.units, afterS)
    assert.are.equal(1, #localEnter)
    assert.are.equal("official://audio/5793", localEnter[1]._raw.props.SoundId)
    pendingE.at(1.3)
    localEnter[1]._raw.Ended:Fire()
    pendingE.at(1.4)
    local beforeRealPenta = #pendingE.units + 1
    pendingE.at(1.5)
    pendingE.emit_kill(5)
    local realPenta = new_2d_sound_units(pendingE.units, beforeRealPenta)
    assert.are.equal(1, #realPenta, "被丢弃的五杀不得提前消费待播红名的 5793 配对")
    assert.are.equal("official://audio/7533", realPenta[1]._raw.props.SoundId)
  end)

  it("五杀副音效 5793 起播与降级均失败时不误记去重，恢复后本地红名正常播放；降级或同步完成则照常记账", function()
    -- 场景 A：5793 的 2D 创建返回 nil 且 PlayLocalSound 抛错，恢复后在播期间到达的本地红名不被误丢弃
    local fail5793 = true
    local fxA = start_multi_kill_client({
      onCreateSound2d = function(props)
        if fail5793 and props.SoundId == "official://audio/5793" then
          return false
        end
        return nil
      end,
      onPlayLocalSound = function(audioId)
        if fail5793 and audioId == "official://audio/5793" then
          error("simulated local sound failure")
        end
      end,
      onCreateSound3d = function(props)
        if fail5793 and props.SoundId == "official://audio/5793" then
          return false
        end
        return nil
      end,
    })
    fxA.at(1.0)
    fxA.emit_kill(5)
    local m5A = new_2d_sound_units(fxA.units, 1)
    assert.are.equal(1, #m5A)
    assert.are.equal("official://audio/7533", m5A[1]._raw.props.SoundId)
    assert.are.equal(0, #fxA.localSounds)
    fail5793 = false
    local beforeEnterA = #fxA.units + 1
    fxA.at(1.05)
    fxA.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    local enterA = new_2d_sound_units(fxA.units, beforeEnterA)
    assert.are.equal(1, #enterA, "5793 实际未起播时不得误丢弃恢复后的本地红名降临")
    assert.are.equal("official://audio/5793", enterA[1]._raw.props.SoundId)
    ClientInit.Destroy()

    -- 场景 B：5793 的 SoundUnit:Play() 抛错且 PlayLocalSound 返回 false，7533 完成后窗口内恢复的本地红名不被误丢弃
    local failPlay = true
    local fxB = start_multi_kill_client({
      onCreateSound2d = function(props)
        if failPlay and props.SoundId == "official://audio/5793" then
          return { playThrows = true }
        end
        return nil
      end,
      onPlayLocalSound = function(audioId)
        if failPlay and audioId == "official://audio/5793" then
          return false
        end
      end,
      onCreateSound3d = function(props)
        if failPlay and props.SoundId == "official://audio/5793" then
          return false
        end
        return nil
      end,
    })
    fxB.at(1.0)
    fxB.emit_kill(5)
    local unitsB = new_2d_sound_units(fxB.units, 1)
    assert.are.equal(2, #unitsB)
    assert.are.equal("official://audio/7533", unitsB[1]._raw.props.SoundId)
    assert.is_false(unitsB[1]._raw.destroyed)
    assert.are.equal("official://audio/5793", unitsB[2]._raw.props.SoundId)
    assert.is_true(unitsB[2]._raw.destroyed, "Play 失败的 5793 单位须已被端口销毁清理")
    fxB.at(1.20)
    unitsB[1]._raw.Ended:Fire()
    fxB.at(1.30)
    failPlay = false
    local beforeEnterB = #fxB.units + 1
    fxB.at(1.40)
    fxB.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    local enterB = new_2d_sound_units(fxB.units, beforeEnterB)
    assert.are.equal(1, #enterB, "5793 Play 与降级均失败后，7533 结束不得记录 5793 播后去重窗口")
    assert.are.equal("official://audio/5793", enterB[1]._raw.props.SoundId)
    ClientInit.Destroy()

    -- 场景 C（正向对照）：5793 在 2D/3D 均不可用时通过无句柄 PlayLocalSound 降级成功，在播与 Watchdog 完成窗口内均正常去重
    local fallback5793 = true
    local fxC = start_multi_kill_client({
      onCreateSound2d = function(props)
        if fallback5793 and props.SoundId == "official://audio/5793" then
          return false
        end
        return nil
      end,
      onCreateSound3d = function(props)
        if fallback5793 and props.SoundId == "official://audio/5793" then
          return false
        end
        return nil
      end,
    })
    fxC.at(1.0)
    fxC.emit_kill(5)
    local m5C = new_2d_sound_units(fxC.units, 1)
    assert.are.equal(1, #m5C)
    assert.are.equal(1, #fxC.localSounds)
    assert.are.equal("official://audio/5793", fxC.localSounds[1].audioId)
    fallback5793 = false
    local beforeActiveC = #fxC.units + 1
    fxC.at(1.10)
    fxC.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    assert.are.equal(0, #new_2d_sound_units(fxC.units, beforeActiveC), "5793 降级成功时在播期须正常去重")
    fxC.at(1.20)
    m5C[1]._raw.Ended:Fire()
    assert.is_false(m5C[1]._raw.destroyed, "存在降级声道时受管声道结束后须由 Watchdog 统一收尾")
    fxC.at(4.57)
    assert.is_true(m5C[1]._raw.destroyed, "Watchdog 到期须清理受管声道")
    fxC.at(4.67)
    local beforeRecentC = #fxC.units + 1
    fxC.at(4.70)
    fxC.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    assert.are.equal(0, #new_2d_sound_units(fxC.units, beforeRecentC), "降级完成窗口内须正常去重")
    local beforeLateC = #fxC.units + 1
    fxC.at(5.60)
    fxC.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    local lateC = new_2d_sound_units(fxC.units, beforeLateC)
    assert.are.equal(1, #lateC, "Watchdog 完成 1.5s 窗口外恢复播放")
    ClientInit.Destroy()

    -- 场景 D（正向对照）：5793 在 Play 内同步触发 Ended 时，去重记账仍正常生效
    local fxD = start_multi_kill_client({
      onCreateSound2d = function(props)
        if props.SoundId == "official://audio/5793" then
          return { syncEnd = true }
        end
        return nil
      end,
    })
    fxD.at(1.0)
    fxD.emit_kill(5)
    local m5D = new_2d_sound_units(fxD.units, 1)
    assert.are.equal(2, #m5D)
    fxD.at(1.20)
    m5D[1]._raw.Ended:Fire()
    fxD.at(1.30)
    local beforeRecentD = #fxD.units + 1
    fxD.at(1.40)
    fxD.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    assert.are.equal(0, #new_2d_sound_units(fxD.units, beforeRecentD), "5793 同步完成时播后去重窗口须照常生效")
    local beforeLateD = #fxD.units + 1
    fxD.at(4.70)
    fxD.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    local lateD = new_2d_sound_units(fxD.units, beforeLateD)
    assert.are.equal(1, #lateD)
  end)

  it("5793 去重尊重服务端权威 killStreak 与 becameRedName 字段（正向、反序与待播折叠）", function()
    -- 场景 A：红名降临(killStreak=5) + 单杀(5, becameRedName=true) 后，在播期内连续 M2..M5(streak=6..9, becameRedName=false)，五杀须完整播放 7533+5793
    local fxA = start_multi_kill_client()
    fxA.at(1.0)
    fxA.emit_events({
      { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 },
      {
        type = "player_kill", killerId = "local", victimId = "v1",
        multiKillCount = 1, suppressMultiKillPresentation = false,
        killStreak = 5, becameRedName = true, x = 3.0, y = 2.0, z = 0.0,
      },
    })
    local enterA = new_2d_sound_units(fxA.units, 1)
    assert.are.equal(1, #enterA)
    assert.are.equal("official://audio/5793", enterA[1]._raw.props.SoundId)
    fxA.at(1.10)
    fxA.emit_kill(2, { victimId = "v2", killStreak = 6, becameRedName = false })
    fxA.at(1.20)
    fxA.emit_kill(3, { victimId = "v3", killStreak = 7, becameRedName = false })
    fxA.at(1.30)
    fxA.emit_kill(4, { victimId = "v4", killStreak = 8, becameRedName = false })
    fxA.at(1.40)
    fxA.emit_kill(5, { victimId = "v5", killStreak = 9, becameRedName = false })
    fxA.at(1.50)
    enterA[1]._raw.Ended:Fire()
    local beforePentaA = #fxA.units + 1
    fxA.at(1.60)
    local pentaA = new_2d_sound_units(fxA.units, beforePentaA)
    assert.are.equal(2, #pentaA, "独立五杀(streak=9, becameRedName=false)须完整播放 7533 与 5793")
    assert.are.equal("official://audio/7533", pentaA[1]._raw.props.SoundId)
    assert.are.equal("official://audio/5793", pentaA[2]._raw.props.SoundId)
    -- 窗口内从 idle 直接到达且仅 killStreak 不同（becameRedName 省略）同样不得误剥离
    fxA.at(1.70)
    pentaA[1]._raw.Ended:Fire()
    pentaA[2]._raw.Ended:Fire()
    fxA.at(1.80)
    local beforeMismatch = #fxA.units + 1
    fxA.at(1.85)
    fxA.emit_kill(5, { victimId = "v6", killStreak = 10 })
    local mismatchPenta = new_2d_sound_units(fxA.units, beforeMismatch)
    assert.are.equal(2, #mismatchPenta, "killStreak 不同时不得误剥离 5793")
    fxA.at(1.95)
    mismatchPenta[1]._raw.Ended:Fire()
    mismatchPenta[2]._raw.Ended:Fire()
    fxA.at(2.05)
    local beforeFalseOnly = #fxA.units + 1
    fxA.at(2.10)
    fxA.emit_kill(5, { victimId = "v7", becameRedName = false })
    local falseOnlyPenta = new_2d_sound_units(fxA.units, beforeFalseOnly)
    assert.are.equal(2, #falseOnlyPenta, "仅 becameRedName=false（无 streak 差异）时同样不得误剥离 5793")
    ClientInit.Destroy()

    -- 场景 B：真实配对（killStreak=5, becameRedName=true）正向正常剥离 5793
    local fxB = start_multi_kill_client()
    fxB.at(1.0)
    fxB.emit_events({
      { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 },
      {
        type = "player_kill", killerId = "local", victimId = "v5",
        multiKillCount = 5, suppressMultiKillPresentation = false,
        killStreak = 5, becameRedName = true, x = 3.0, y = 2.0, z = 0.0,
      },
    })
    local enterB = new_2d_sound_units(fxB.units, 1)[1]
    fxB.at(1.10)
    enterB._raw.Ended:Fire()
    local beforePentaB = #fxB.units + 1
    fxB.at(1.20)
    local pentaB = new_2d_sound_units(fxB.units, beforePentaB)
    assert.are.equal(1, #pentaB, "匹配 killStreak=5 且 becameRedName=true 的五杀须剥离 5793")
    assert.are.equal("official://audio/7533", pentaB[1]._raw.props.SoundId)
    ClientInit.Destroy()

    -- 场景 C：反序到达时尊重 becameRedName=false 与不同 killStreak，仅对真实关联项去重
    local fxC = start_multi_kill_client()
    fxC.at(1.0)
    fxC.emit_kill(5, { killStreak = 9, becameRedName = false })
    local m5C = new_2d_sound_units(fxC.units, 1)
    assert.are.equal(2, #m5C)
    local beforeEnterC = #fxC.units + 1
    fxC.at(1.05)
    fxC.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    local enterC = new_2d_sound_units(fxC.units, beforeEnterC)
    assert.are.equal(1, #enterC, "becameRedName=false 且 streak 不同的五杀不得反序丢弃红名降临")
    assert.are.equal("official://audio/5793", enterC[1]._raw.props.SoundId)
    ClientInit.Destroy()

    local fxC2 = start_multi_kill_client()
    fxC2.at(1.0)
    fxC2.emit_kill(5, { killStreak = 5, becameRedName = true })
    local m5C2 = new_2d_sound_units(fxC2.units, 1)
    assert.are.equal(2, #m5C2)
    local beforeDropC2 = #fxC2.units + 1
    fxC2.at(1.05)
    fxC2.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    assert.are.equal(0, #new_2d_sound_units(fxC2.units, beforeDropC2), "匹配的 becameRedName=true 五杀反序须丢弃重复红名")
    fxC2.at(1.20)
    m5C2[1]._raw.Ended:Fire()
    m5C2[2]._raw.Ended:Fire()
    fxC2.at(1.30)
    -- 后续无关五杀(becameRedName=false)不得覆盖刚完成的有效五杀去重记录，也不得误伤 streak=9 的红名
    fxC2.emit_kill(5, { victimId = "v9", killStreak = 9, becameRedName = false })
    local m5Unrel = new_2d_sound_units(fxC2.units, beforeDropC2)
    assert.are.equal(2, #m5Unrel)
    fxC2.at(1.40)
    m5Unrel[1]._raw.Ended:Fire()
    m5Unrel[2]._raw.Ended:Fire()
    fxC2.at(1.50)
    local beforeEnterMatch = #fxC2.units + 1
    fxC2.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    assert.are.equal(0, #new_2d_sound_units(fxC2.units, beforeEnterMatch), "无关五杀不得抹除窗口内 streak=5 的有效去重记录")
    local beforeEnterDiff = #fxC2.units + 1
    fxC2.at(1.55)
    fxC2.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 9 } })
    local enterDiff = new_2d_sound_units(fxC2.units, beforeEnterDiff)
    assert.are.equal(1, #enterDiff, "不同 killStreak=9 的红名降临不得被 streak=5 记录丢弃")
    ClientInit.Destroy()

    -- 场景 D：待播折叠关联一致性
    -- D1: 2 档多杀触发红名(M2, streak=5, becameRedName=true) 折叠升档为 M5(streak=8, becameRedName=false)，M5 不继承低档多杀标记，完整播 7533+5793
    local fxD1 = start_multi_kill_client()
    fxD1.at(1.0)
    fxD1.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    local enterD1 = new_2d_sound_units(fxD1.units, 1)[1]
    fxD1.at(1.05)
    fxD1.emit_kill(2, { killStreak = 5, becameRedName = true })
    fxD1.at(1.08)
    fxD1.emit_kill(5, { killStreak = 8, becameRedName = false })
    fxD1.at(1.10)
    enterD1._raw.Ended:Fire()
    local beforeD1 = #fxD1.units + 1
    fxD1.at(1.20)
    local pentaD1 = new_2d_sound_units(fxD1.units, beforeD1)
    assert.are.equal(2, #pentaD1, "低档多杀的 becameRedName=true 不得污染升档后的独立五杀")
    ClientInit.Destroy()

    -- D2: 未关联低档 M2(streak=2, false) 被关联高档 M5(streak=5, true) 升档覆盖后正常剥离 5793
    local fxD2 = start_multi_kill_client()
    fxD2.at(1.0)
    fxD2.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    local enterD2 = new_2d_sound_units(fxD2.units, 1)[1]
    fxD2.at(1.05)
    fxD2.emit_kill(2, { killStreak = 2, becameRedName = false })
    fxD2.at(1.08)
    fxD2.emit_kill(5, { killStreak = 5, becameRedName = true })
    fxD2.at(1.10)
    enterD2._raw.Ended:Fire()
    local beforeD2 = #fxD2.units + 1
    fxD2.at(1.20)
    local pentaD2 = new_2d_sound_units(fxD2.units, beforeD2)
    assert.are.equal(1, #pentaD2, "升档后的关联五杀须正常剥离 5793")
    assert.are.equal("official://audio/7533", pentaD2[1]._raw.props.SoundId)
    ClientInit.Destroy()

    -- D3: 高档无关 M6(streak=9, false) 拒绝低档关联 M5(streak=5, true) 时，不得把被拒绝项的配对挂到 M6 上
    local fxD3 = start_multi_kill_client()
    fxD3.at(1.0)
    fxD3.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    local enterD3 = new_2d_sound_units(fxD3.units, 1)[1]
    fxD3.at(1.05)
    fxD3.emit_kill(6, { killStreak = 9, becameRedName = false })
    fxD3.at(1.08)
    fxD3.emit_kill(5, { killStreak = 5, becameRedName = true })
    fxD3.at(1.10)
    enterD3._raw.Ended:Fire()
    local beforeD3 = #fxD3.units + 1
    fxD3.at(1.20)
    local pentaD3 = new_2d_sound_units(fxD3.units, beforeD3)
    assert.are.equal(2, #pentaD3, "被拒绝的低档五杀不得把红名配对污染到保留的高档六杀")
    ClientInit.Destroy()

    -- D4: 关联五杀 M5(streak=5, true) 在同波次折叠升档为 M6(streak=6, false) 后仍保持配对并剥离 5793
    local fxD4 = start_multi_kill_client()
    fxD4.at(1.0)
    fxD4.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    local enterD4 = new_2d_sound_units(fxD4.units, 1)[1]
    fxD4.at(1.05)
    fxD4.emit_kill(5, { killStreak = 5, becameRedName = true })
    fxD4.at(1.08)
    fxD4.emit_kill(6, { killStreak = 6, becameRedName = false })
    fxD4.at(1.10)
    enterD4._raw.Ended:Fire()
    local beforeD4 = #fxD4.units + 1
    fxD4.at(1.20)
    local pentaD4 = new_2d_sound_units(fxD4.units, beforeD4)
    assert.are.equal(1, #pentaD4, "同波次折叠升档后的六杀须延续配对五杀剥离 5793")
    assert.are.equal("official://audio/7533", pentaD4[1]._raw.props.SoundId)
    local beforeDupD4 = #fxD4.units + 1
    fxD4.at(1.21)
    fxD4.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    assert.are.equal(0, #new_2d_sound_units(fxD4.units, beforeDupD4), "折叠剥离后的六杀在播期间仍须拒绝同一 streak=5 的重复红名")
  end)

  it("无句柄降级在播期间高优全房播报转入待播并在 Watchdog+GapTime 后出队，受管 2D 仍保持即时抢占", function()
    local fxA = start_multi_kill_client({ failSound2d = true, failSound3d = true })
    fxA.at(1.00)
    fxA.emit_kill(5)
    assert.are.equal(0, #new_2d_sound_units(fxA.units, 1))
    assert.are.equal(2, #fxA.localSounds)
    assert.are.equal("official://audio/7533", fxA.localSounds[1].audioId)
    assert.are.equal("official://audio/5793", fxA.localSounds[2].audioId)
    fxA.at(2.00)
    fxA.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "other" } })
    assert.are.equal(2, #fxA.localSounds, "无句柄降级在播期间终结播报须转入待播而非立即并发播放 5150")
    fxA.at(2.05)
    fxA.emit_events({ { type = "red_name_enter", userId = "other", nickname = "Other", killStreak = 5 } })
    assert.are.equal(2, #fxA.localSounds, "低优全房红名不得覆盖已入待播槽的终结播报")
    fxA.at(4.56)
    assert.are.equal(2, #fxA.localSounds, "Watchdog 未到前不得提前出队")
    fxA.at(4.58)
    assert.are.equal(2, #fxA.localSounds, "Watchdog 到期须先进入 GapTime")
    fxA.at(4.66)
    assert.are.equal(2, #fxA.localSounds, "GapTime 未到不得出队")
    fxA.at(4.68)
    assert.are.equal(3, #fxA.localSounds, "Watchdog+GapTime 后终结播报须正常出队")
    assert.are.equal("official://audio/5150", fxA.localSounds[3].audioId)
    ClientInit.Destroy()

    local fxB = start_multi_kill_client({
      onCreateSound2d = function(props)
        if props.SoundId == "official://audio/5793" then
          return false
        end
        return nil
      end,
      onCreateSound3d = function(props)
        if props.SoundId == "official://audio/5793" then
          return false
        end
        return nil
      end,
    })
    fxB.at(1.00)
    fxB.emit_kill(5)
    local m5B = new_2d_sound_units(fxB.units, 1)
    assert.are.equal(1, #m5B)
    assert.are.equal("official://audio/7533", m5B[1]._raw.props.SoundId)
    assert.are.equal(1, #fxB.localSounds)
    local beforeShutdownB = #fxB.units + 1
    fxB.at(2.00)
    fxB.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "other" } })
    assert.are.equal(0, #new_2d_sound_units(fxB.units, beforeShutdownB), "混合降级在播时终结播报不得并发起播")
    assert.is_false(m5B[1]._raw.destroyed)
    fxB.at(4.56)
    assert.is_false(m5B[1]._raw.destroyed, "五杀复合项最长语音 3.07s，watchdog 未到前不得提前销毁")
    fxB.at(4.57)
    assert.is_true(m5B[1]._raw.destroyed, "Watchdog 到期须停止销毁受管声道")
    assert.are.equal(0, #new_2d_sound_units(fxB.units, beforeShutdownB), "Watchdog 到期后须经过 GapTime")
    fxB.at(4.67)
    local shutdownB = new_2d_sound_units(fxB.units, beforeShutdownB)
    assert.are.equal(1, #shutdownB)
    assert.are.equal("official://audio/5150", shutdownB[1]._raw.props.SoundId)
    ClientInit.Destroy()

    -- 场景 C（正向对照）：完全受管 2D 声道在播时，S@1.01 仍立即抢占并按 0.06s 淡出销毁旧声道
    local fxC = start_multi_kill_client()
    fxC.at(1.00)
    fxC.emit_kill(5)
    local m5C = new_2d_sound_units(fxC.units, 1)
    assert.are.equal(2, #m5C)
    local beforeShutdownC = #fxC.units + 1
    fxC.at(1.01)
    fxC.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "other" } })
    local shutdownC = new_2d_sound_units(fxC.units, beforeShutdownC)
    assert.are.equal(1, #shutdownC, "受管 2D 播报须保持高优全房即时抢占")
    assert.are.equal("official://audio/5150", shutdownC[1]._raw.props.SoundId)
    fxC.at(1.07)
    assert.is_true(m5C[1]._raw.destroyed)
    assert.is_true(m5C[2]._raw.destroyed)
    assert.is_false(shutdownC[1]._raw.destroyed)
  end)

  it("反序待播五杀附着条件性红名降临：阵亡、TTL 过期或未起播 5793 时按原 TTL 保留全房红名，正常起播则单次消费", function()
    -- 场景 A：S 在播 -> 待播 M5(streak=5,true) -> 反序本地 E(streak=5) -> 本地阵亡取消 M5 -> S 结束+gap 后全房 E 仍播 5793
    local fxDeath = start_multi_kill_client()
    fxDeath.at(1.00)
    fxDeath.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "redA" } })
    local sDeath = new_2d_sound_units(fxDeath.units, 1)[1]
    fxDeath.at(1.10)
    fxDeath.emit_kill(5, { killStreak = 5, becameRedName = true })
    fxDeath.at(1.11)
    fxDeath.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    fxDeath.at(1.20)
    fxDeath.emit_events({
      { type = "player_kill", killerId = "enemy", victimId = "local", x = 0.0, y = 2.0, z = 0.0 },
    })
    local afterSDeath = #fxDeath.units + 1
    fxDeath.at(1.30)
    sDeath._raw.Ended:Fire()
    fxDeath.at(1.39)
    assert.are.equal(0, #new_2d_sound_units(fxDeath.units, afterSDeath))
    fxDeath.at(1.40)
    local survivedDeath = new_2d_sound_units(fxDeath.units, afterSDeath)
    assert.are.equal(1, #survivedDeath, "待播五杀被阵亡取消后，反序全房红名降临须按原 TTL 存活并播放 5793")
    assert.are.equal("official://audio/5793", survivedDeath[1]._raw.props.SoundId)
    assert.are.equal(0, count_2d_sound_id(fxDeath.units, "official://audio/7533"))
    ClientInit.Destroy()

    -- 场景 B（无阵亡对照）：相同序列不阵亡时，待播 M5 出队完整播放 7533+5793 并消费条件红名，全程仅一次 5793
    local fxControl = start_multi_kill_client()
    fxControl.at(1.00)
    fxControl.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "redA" } })
    local sCtrl = new_2d_sound_units(fxControl.units, 1)[1]
    fxControl.at(1.10)
    fxControl.emit_kill(5, { killStreak = 5, becameRedName = true })
    fxControl.at(1.11)
    fxControl.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    local afterSCtrl = #fxControl.units + 1
    fxControl.at(1.30)
    sCtrl._raw.Ended:Fire()
    fxControl.at(1.40)
    local ctrlPenta = new_2d_sound_units(fxControl.units, afterSCtrl)
    assert.are.equal(2, #ctrlPenta, "无阵亡对照下待播五杀须正常播放 7533 与 5793")
    assert.are.equal("official://audio/7533", ctrlPenta[1]._raw.props.SoundId)
    assert.are.equal("official://audio/5793", ctrlPenta[2]._raw.props.SoundId)
    local afterCtrlPenta = #fxControl.units + 1
    fxControl.at(1.50)
    ctrlPenta[1]._raw.Ended:Fire()
    ctrlPenta[2]._raw.Ended:Fire()
    fxControl.at(1.65)
    assert.are.equal(0, #new_2d_sound_units(fxControl.units, afterCtrlPenta), "已由五杀播放 5793 后不得再额外出队红名")
    assert.are.equal(1, count_2d_sound_id(fxControl.units, "official://audio/5793"))
    ClientInit.Destroy()

    local fxTtl = start_multi_kill_client()
    fxTtl.at(0.00)
    fxTtl.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "redA" } })
    local sTtl = new_2d_sound_units(fxTtl.units, 1)[1]
    fxTtl.at(0.10)
    fxTtl.emit_kill(5, { killStreak = 5, becameRedName = true })
    fxTtl.at(1.00)
    fxTtl.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    fxTtl.at(3.31)
    local afterSTtl = #fxTtl.units + 1
    fxTtl.at(3.35)
    sTtl._raw.Ended:Fire()
    fxTtl.at(3.45)
    local survivedTtl = new_2d_sound_units(fxTtl.units, afterSTtl)
    assert.are.equal(1, #survivedTtl, "待播五杀 TTL 过期后，仍在原 TTL 内的反序全房红名须正常出队")
    assert.are.equal("official://audio/5793", survivedTtl[1]._raw.props.SoundId)
    ClientInit.Destroy()

    local fxTtlExp = start_multi_kill_client()
    fxTtlExp.at(0.00)
    fxTtlExp.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "redA" } })
    assert.are.equal(1, #new_2d_sound_units(fxTtlExp.units, 1))
    fxTtlExp.at(0.10)
    fxTtlExp.emit_kill(5, { killStreak = 5, becameRedName = true })
    fxTtlExp.at(1.00)
    fxTtlExp.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    fxTtlExp.at(3.31)
    local afterSTtlExp = #fxTtlExp.units + 1
    fxTtlExp.at(3.52)
    fxTtlExp.at(3.62)
    assert.are.equal(0, #new_2d_sound_units(fxTtlExp.units, afterSTtlExp), "晋升后的全房红名不得刷新原 TTL 3.50")
    ClientInit.Destroy()

    -- 场景 E：待播 M5 出队时未能起播 5793（5793 端口与降级均失败，仅起播 7533），恢复后 E 须按原 TTL 顺延播放
    local block5793 = true
    local fxFailCue = start_multi_kill_client({
      onCreateSound2d = function(props)
        if block5793 and props.SoundId == "official://audio/5793" then
          return false
        end
        return nil
      end,
      onPlayLocalSound = function(audioId)
        if block5793 and audioId == "official://audio/5793" then
          return false
        end
      end,
      onCreateSound3d = function(props)
        if block5793 and props.SoundId == "official://audio/5793" then
          return false
        end
        return nil
      end,
    })
    fxFailCue.at(1.00)
    fxFailCue.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "redA" } })
    local sFail = new_2d_sound_units(fxFailCue.units, 1)[1]
    fxFailCue.at(1.10)
    fxFailCue.emit_kill(5, { killStreak = 5, becameRedName = true })
    fxFailCue.at(1.11)
    fxFailCue.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    local afterSFail = #fxFailCue.units + 1
    fxFailCue.at(1.20)
    sFail._raw.Ended:Fire()
    fxFailCue.at(1.30)
    local m5OnlyPrimary = new_2d_sound_units(fxFailCue.units, afterSFail)
    assert.are.equal(1, #m5OnlyPrimary)
    assert.are.equal("official://audio/7533", m5OnlyPrimary[1]._raw.props.SoundId)
    block5793 = false
    local afterM5Fail = #fxFailCue.units + 1
    fxFailCue.at(1.40)
    m5OnlyPrimary[1]._raw.Ended:Fire()
    fxFailCue.at(1.50)
    local rescuedEnter = new_2d_sound_units(fxFailCue.units, afterM5Fail)
    assert.are.equal(1, #rescuedEnter, "待播五杀未能实际起播 5793 时须保留全房红名在结束后出队")
    assert.are.equal("official://audio/5793", rescuedEnter[1]._raw.props.SoundId)
    ClientInit.Destroy()

    -- 场景 F：更高优竞争全房终结到达时按正常单槽规则替换待播 M5 及其条件红名，不构成双槽队列
    local fxCompete = start_multi_kill_client()
    fxCompete.at(1.00)
    fxCompete.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "redA" } })
    local sComp = new_2d_sound_units(fxCompete.units, 1)[1]
    fxCompete.at(1.10)
    fxCompete.emit_kill(5, { killStreak = 5, becameRedName = true })
    fxCompete.at(1.11)
    fxCompete.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    fxCompete.at(1.15)
    fxCompete.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "redB" } })
    local afterSComp = #fxCompete.units + 1
    fxCompete.at(1.20)
    sComp._raw.Ended:Fire()
    fxCompete.at(1.30)
    local nextShutdown = new_2d_sound_units(fxCompete.units, afterSComp)
    assert.are.equal(1, #nextShutdown)
    assert.are.equal("official://audio/5150", nextShutdown[1]._raw.props.SoundId)
    local afterNextShutdown = #fxCompete.units + 1
    fxCompete.at(1.40)
    nextShutdown[1]._raw.Ended:Fire()
    fxCompete.at(1.55)
    assert.are.equal(0, #new_2d_sound_units(fxCompete.units, afterNextShutdown), "竞争全房事件覆盖后不得残留第二条独立红名队列项")

    -- 场景 G：在播抢占时其他玩家 E 的 2D 与降级均暂时失败，已晋升的本地 E 须在音频恢复后的下一帧自动出队
    local blockPreemptEnter = false
    local fxPreemptFail = start_multi_kill_client({
      onCreateSound2d = function(props)
        if blockPreemptEnter and props.SoundId == "official://audio/5793" then
          return false
        end
        return nil
      end,
      onPlayLocalSound = function(audioId)
        if blockPreemptEnter and audioId == "official://audio/5793" then
          return false
        end
      end,
      onCreateSound3d = function(props)
        if blockPreemptEnter and props.SoundId == "official://audio/5793" then
          return false
        end
        return nil
      end,
    })
    fxPreemptFail.at(1.00)
    fxPreemptFail.emit_kill(2)
    local m2Preempt = new_2d_sound_units(fxPreemptFail.units, 1)[1]
    assert.are.equal("official://audio/7531", m2Preempt._raw.props.SoundId)
    fxPreemptFail.at(1.05)
    fxPreemptFail.emit_kill(5, { killStreak = 5, becameRedName = true })
    fxPreemptFail.at(1.06)
    fxPreemptFail.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    assert.are.equal(1, #new_2d_sound_units(fxPreemptFail.units, 1), "匹配本地 E 附着待播 M5 时不得额外起播")
    blockPreemptEnter = true
    local beforePreemptFail = #fxPreemptFail.units + 1
    local localSoundsBeforePreemptFail = #fxPreemptFail.localSounds
    fxPreemptFail.at(1.07)
    fxPreemptFail.emit_events({ { type = "red_name_enter", userId = "other", nickname = "Other", killStreak = 5 } })
    assert.are.equal(0, #new_2d_sound_units(fxPreemptFail.units, beforePreemptFail), "其他玩家 E 双通道暂时失败不得留下在播槽")
    assert.are.equal(localSoundsBeforePreemptFail, #fxPreemptFail.localSounds, "降级失败不得留下本地无句柄播放")
    blockPreemptEnter = false
    fxPreemptFail.at(1.08)
    local recoveredPreempt = new_2d_sound_units(fxPreemptFail.units, beforePreemptFail)
    assert.are.equal(1, #recoveredPreempt, "抢占失败后保留的本地 E 须在音频恢复后的下一帧自动出队")
    assert.are.equal("official://audio/5793", recoveredPreempt[1]._raw.props.SoundId)
    assert.are.equal(1, count_2d_sound_id(fxPreemptFail.units, "official://audio/5793"), "失败的竞争 E 不得被重放")
    ClientInit.Destroy()

    -- 场景 G2：抢占失败后保留的本地 E 仍受原 alt 截止时间约束（1.06+2.5=3.56），超时恢复不得再播
    local blockExpireEnter = false
    local fxPreemptExpired = start_multi_kill_client({
      onCreateSound2d = function(props)
        if blockExpireEnter and props.SoundId == "official://audio/5793" then
          return false
        end
        return nil
      end,
      onPlayLocalSound = function(audioId)
        if blockExpireEnter and audioId == "official://audio/5793" then
          return false
        end
      end,
      onCreateSound3d = function(props)
        if blockExpireEnter and props.SoundId == "official://audio/5793" then
          return false
        end
        return nil
      end,
    })
    fxPreemptExpired.at(1.00)
    fxPreemptExpired.emit_kill(2)
    fxPreemptExpired.at(1.05)
    fxPreemptExpired.emit_kill(5, { killStreak = 5, becameRedName = true })
    fxPreemptExpired.at(1.06)
    fxPreemptExpired.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    blockExpireEnter = true
    fxPreemptExpired.at(1.07)
    fxPreemptExpired.emit_events({ { type = "red_name_enter", userId = "other", nickname = "Other", killStreak = 5 } })
    blockExpireEnter = false
    local beforePreemptExpired = #fxPreemptExpired.units + 1
    fxPreemptExpired.at(3.62)
    assert.are.equal(0, #new_2d_sound_units(fxPreemptExpired.units, beforePreemptExpired), "保留的本地 E 不得突破原 TTL")
    ClientInit.Destroy()

    -- 场景 H：gap 态高优竞争全房 E 双通道暂时失败后，保留的本地 E 须在原 GapTime 到期时自动出队且不得提前
    local blockGapEnter = false
    local fxGapFail = start_multi_kill_client({
      onCreateSound2d = function(props)
        if blockGapEnter and props.SoundId == "official://audio/5793" then
          return false
        end
        return nil
      end,
      onPlayLocalSound = function(audioId)
        if blockGapEnter and audioId == "official://audio/5793" then
          return false
        end
      end,
      onCreateSound3d = function(props)
        if blockGapEnter and props.SoundId == "official://audio/5793" then
          return false
        end
        return nil
      end,
    })
    fxGapFail.at(1.00)
    fxGapFail.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "redA" } })
    local sGapFail = new_2d_sound_units(fxGapFail.units, 1)[1]
    fxGapFail.at(1.10)
    fxGapFail.emit_kill(5, { killStreak = 5, becameRedName = true })
    fxGapFail.at(1.11)
    fxGapFail.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    fxGapFail.at(1.20)
    sGapFail._raw.Ended:Fire()
    blockGapEnter = true
    fxGapFail.at(1.21)
    fxGapFail.emit_events({ { type = "red_name_enter", userId = "other", nickname = "Other", killStreak = 5 } })
    assert.are.equal(1, #new_2d_sound_units(fxGapFail.units, 1), "gap 态竞争 E 失败不得留下在播声道")
    blockGapEnter = false
    local beforeGapFail = #fxGapFail.units + 1
    fxGapFail.at(1.29)
    assert.are.equal(0, #new_2d_sound_units(fxGapFail.units, beforeGapFail), "竞争失败不得提前突破原 GapTime 1.30")
    fxGapFail.at(1.30)
    local gapRecovered = new_2d_sound_units(fxGapFail.units, beforeGapFail)
    assert.are.equal(1, #gapRecovered, "原 GapTime 到期须自动出队保留的本地 E")
    assert.are.equal("official://audio/5793", gapRecovered[1]._raw.props.SoundId)
    assert.are.equal(1, count_2d_sound_id(fxGapFail.units, "official://audio/5793"), "失败的竞争 E 不得被重放")
    ClientInit.Destroy()

    -- 场景 I：出队前红名降临改为非 5793 自定义音频时，M5 成功起播的 5793 不得消费条件待播 E
    local enterCfg = VisualAssets.FX_ASSETS.red_name_enter
    local oldEnterAudio = enterCfg.audioId
    local ok, err = pcall(function()
      local fxCustom = start_multi_kill_client()
      fxCustom.at(1.00)
      fxCustom.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "redA" } })
      local sCustom = new_2d_sound_units(fxCustom.units, 1)[1]
      fxCustom.at(1.10)
      fxCustom.emit_kill(5, { killStreak = 5, becameRedName = true })
      fxCustom.at(1.11)
      fxCustom.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
      enterCfg.audioId = "custom://voice/red-name-enter-r3"
      fxCustom.at(1.20)
      sCustom._raw.Ended:Fire()
      local beforeCustomM5 = #fxCustom.units + 1
      fxCustom.at(1.30)
      local customM5 = new_2d_sound_units(fxCustom.units, beforeCustomM5)
      assert.are.equal(2, #customM5, "自定义红名降临不再共享 5793 时 M5 须完整播放 7533+5793")
      assert.are.equal("official://audio/7533", customM5[1]._raw.props.SoundId)
      assert.are.equal("official://audio/5793", customM5[2]._raw.props.SoundId)
      local beforeCustomEnter = #fxCustom.units + 1
      fxCustom.at(1.40)
      customM5[1]._raw.Ended:Fire()
      customM5[2]._raw.Ended:Fire()
      fxCustom.at(1.49)
      assert.are.equal(0, #new_2d_sound_units(fxCustom.units, beforeCustomEnter), "M5 未结束前不得提前播放保留的自定义红名降临")
      fxCustom.at(1.50)
      local customEnter = new_2d_sound_units(fxCustom.units, beforeCustomEnter)
      assert.are.equal(1, #customEnter, "M5 结束并经过 GapTime 后须播放改为自定义音频的本地 E")
      assert.are.equal("custom://voice/red-name-enter-r3", customEnter[1]._raw.props.SoundId)
      assert.are.equal(1, count_2d_sound_id(fxCustom.units, "official://audio/5793"), "M5 的 5793 仅播一次")
      ClientInit.Destroy()

      -- 自定义资产下保留的本地 E 仍沿用原 alt TTL（1.11+2.5=3.61），不得在 M5 起播时刷新
      enterCfg.audioId = oldEnterAudio
      local fxCustomExpired = start_multi_kill_client()
      fxCustomExpired.at(1.00)
      fxCustomExpired.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "redA" } })
      local sCustomExpired = new_2d_sound_units(fxCustomExpired.units, 1)[1]
      fxCustomExpired.at(1.10)
      fxCustomExpired.emit_kill(5, { killStreak = 5, becameRedName = true })
      fxCustomExpired.at(1.11)
      fxCustomExpired.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
      enterCfg.audioId = "custom://voice/red-name-enter-r3"
      fxCustomExpired.at(1.20)
      sCustomExpired._raw.Ended:Fire()
      local beforeCustomExpired = #fxCustomExpired.units + 1
      fxCustomExpired.at(1.30)
      local expiredM5 = new_2d_sound_units(fxCustomExpired.units, beforeCustomExpired)
      assert.are.equal(2, #expiredM5)
      local beforeCustomExpiredCue = #fxCustomExpired.units + 1
      fxCustomExpired.at(3.62)
      fxCustomExpired.at(3.80)
      assert.are.equal(0, #new_2d_sound_units(fxCustomExpired.units, beforeCustomExpiredCue), "保留的自定义红名不得刷新原 TTL")
      ClientInit.Destroy()
    end)
    enterCfg.audioId = oldEnterAudio
    assert.is_true(ok, err)

    -- 场景 J：gap 中空待播时高优全房事件尝试起播失败，不得丢掉未到期的既有 GapTime；
    -- 多杀 2 于 1.20 结束得到 gapUntil=1.30 -> 1.21 高优 S 双通道失败 -> 1.22 普通 M3 须待 1.30 才出队
    local blockGapBypass = true
    local fxGapBypass = start_multi_kill_client({
      onCreateSound2d = function(props)
        if blockGapBypass and props.SoundId == "official://audio/5150" then
          return false
        end
        return nil
      end,
      onPlayLocalSound = function(audioId)
        if blockGapBypass and audioId == "official://audio/5150" then
          return false
        end
        return nil
      end,
      onCreateSound3d = function(props)
        if blockGapBypass and props.SoundId == "official://audio/5150" then
          return false
        end
        return nil
      end,
    })
    fxGapBypass.at(1.00)
    fxGapBypass.emit_kill(2)
    local m2GapBypass = new_2d_sound_units(fxGapBypass.units, 1)[1]
    assert.are.equal("official://audio/7531", m2GapBypass._raw.props.SoundId)
    fxGapBypass.at(1.20)
    m2GapBypass._raw.Ended:Fire()
    local beforeGapBypass = #fxGapBypass.units + 1
    local localSoundsBeforeGapBypass = #fxGapBypass.localSounds
    fxGapBypass.at(1.21)
    fxGapBypass.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "other" } })
    assert.are.equal(0, #new_2d_sound_units(fxGapBypass.units, beforeGapBypass), "高优 S 双通道失败不得留下在播声道")
    assert.are.equal(localSoundsBeforeGapBypass, #fxGapBypass.localSounds, "高优 S 降级失败不得留下无句柄本地播放")
    blockGapBypass = false
    fxGapBypass.at(1.22)
    fxGapBypass.emit_kill(3)
    assert.are.equal(0, #new_2d_sound_units(fxGapBypass.units, beforeGapBypass), "既有 GapTime 未到期不得提前起播普通 M3")
    fxGapBypass.at(1.29)
    assert.are.equal(0, #new_2d_sound_units(fxGapBypass.units, beforeGapBypass), "1.30 前 M3 须保持静默")
    fxGapBypass.at(1.30)
    local gapBypassM3 = new_2d_sound_units(fxGapBypass.units, beforeGapBypass)
    assert.are.equal(1, #gapBypassM3, "原 GapTime 1.30 到期须正常起播待播 M3")
    assert.are.equal("official://audio/7532", gapBypassM3[1]._raw.props.SoundId)
    assert.are.equal(0, count_2d_sound_id(fxGapBypass.units, "official://audio/5150"), "失败的 S 不得被重试")
    ClientInit.Destroy()
  end)

  it("同批结算受抑制五杀晋升红名后，末条呈现六杀继承配对去重且不跨批泄漏、不改写事件表", function()
    -- 场景 A：同一 FX 批次 E(streak=5) -> M5(5,true,suppress=true) -> M6(6,false,suppress=false) 仅播一次 5793
    local fxSame = start_multi_kill_client()
    fxSame.at(1.00)
    local m5Ev = {
      type = "player_kill", killerId = "local", victimId = "v5",
      isMutualKill = false, multiKillCount = 5, suppressMultiKillPresentation = true,
      killStreak = 5, becameRedName = true, x = 3.0, y = 2.0, z = 0.0,
    }
    local m6Ev = {
      type = "player_kill", killerId = "local", victimId = "v6",
      isMutualKill = false, multiKillCount = 6, suppressMultiKillPresentation = false,
      killStreak = 6, becameRedName = false, x = 4.0, y = 2.0, z = 0.0,
    }
    fxSame.emit_events({
      { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 },
      m5Ev,
      m6Ev,
    })
    assert.are.equal(6, m6Ev.killStreak, "不得改写共享事件表的 killStreak")
    assert.are.equal(false, m6Ev.becameRedName, "不得改写共享事件表的 becameRedName")
    assert.are.equal(true, m5Ev.suppressMultiKillPresentation, "不得改写受抑制事件表")
    local allBatchSounds = new_sound_units(fxSame.units, 1)
    assert.are.equal(1, #allBatchSounds, "受抑制五杀不得额外播放单杀 5331 或提前播报")
    local enterSame = new_2d_sound_units(fxSame.units, 1)
    assert.are.equal(1, #enterSame)
    assert.are.equal("official://audio/5793", enterSame[1]._raw.props.SoundId)
    local afterEnterSame = #fxSame.units + 1
    fxSame.at(1.10)
    enterSame[1]._raw.Ended:Fire()
    fxSame.at(1.20)
    local presentedM6 = new_2d_sound_units(fxSame.units, afterEnterSame)
    assert.are.equal(1, #presentedM6, "同批受抑制五杀晋升后，末条呈现六杀须剥离 5793 仅保留 7533")
    assert.are.equal("official://audio/7533", presentedM6[1]._raw.props.SoundId)
    assert.are.equal(1, count_2d_sound_id(fxSame.units, "official://audio/5793"))
    ClientInit.Destroy()

    -- 场景 B（跨批负向对照）：前一批受抑制五杀的晋升标记不得泄漏到下一批独立多杀
    local fxCross = start_multi_kill_client()
    fxCross.at(1.00)
    fxCross.emit_events({
      { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 },
      {
        type = "player_kill", killerId = "local", victimId = "v5",
        isMutualKill = false, multiKillCount = 5, suppressMultiKillPresentation = true,
        killStreak = 5, becameRedName = true, x = 3.0, y = 2.0, z = 0.0,
      },
    })
    local enterCross = new_2d_sound_units(fxCross.units, 1)[1]
    fxCross.at(1.05)
    fxCross.emit_kill(6, { victimId = "v6", killStreak = 6, becameRedName = false })
    local afterEnterCross = #fxCross.units + 1
    fxCross.at(1.10)
    enterCross._raw.Ended:Fire()
    fxCross.at(1.20)
    local crossM6 = new_2d_sound_units(fxCross.units, afterEnterCross)
    assert.are.equal(2, #crossM6, "跨批独立六杀(streak=6, becameRedName=false)不得继承前一批受抑制晋升标记")
    assert.are.equal("official://audio/7533", crossM6[1]._raw.props.SoundId)
    assert.are.equal("official://audio/5793", crossM6[2]._raw.props.SoundId)
  end)

  it("同批晋升目标生命过期时只保留有效本地来源的 5793 配对", function()
    local function play_batch(victimLife, killerLife)
      local fx = start_multi_kill_client()
      fx.set_local_life(11)
      fx.set_local_state(Config.PLAYER_STATE.ALIVE)
      fx.at(1.0)
      fx.emit_events({ { type = "player_respawn", userId = "v5", lifeId = victimLife } })
      fx.emit_events({
        { type = "red_name_enter", userId = "local", killStreak = 5 },
        {
          type = "player_kill", killerId = "local", killerLifeId = killerLife, victimId = "v5", lifeId = 12,
          multiKillCount = 5, suppressMultiKillPresentation = true, killStreak = 5, becameRedName = true,
          x = 3, y = 2, z = 0,
        },
        {
          type = "player_kill", killerId = "local", killerLifeId = 11, victimId = "v6", lifeId = 14,
          multiKillCount = 6, suppressMultiKillPresentation = false, killStreak = 6, becameRedName = false,
          x = 4, y = 2, z = 0,
        },
      })
      local entered = new_2d_sound_units(fx.units, 1)
      assert.are.equal(1, #entered, "受抑制的晋升事件不单独起播")
      local killEffects = 0
      for _, unit in ipairs(fx.units) do
        if unit._raw.unitType == "EffectUnit" then
          killEffects = killEffects + 1
        end
      end
      fx.at(1.1)
      entered[1]._raw.Ended:Fire()
      fx.at(1.2)
      local played = {}
      for _, unit in ipairs(new_2d_sound_units(fx.units, 1)) do
        played[#played + 1] = unit._raw.props.SoundId
      end
      return played, killEffects
    end

    local control, controlEffects = play_batch(12, 11)
    assert.same({ "official://audio/5793", "official://audio/7533" }, control)
    assert.are.equal(2, controlEffects)
    local obsoleteTarget, effects = play_batch(13, 11)
    assert.are.equal(1, effects, "不得恢复过期目标击杀特效")
    assert.same(control, obsoleteTarget, "过期目标不应使同一生命的晋升失去 5793 配对")
    local obsoleteSource = play_batch(13, 10)
    assert.same({ "official://audio/5793", "official://audio/7533", "official://audio/5793" }, obsoleteSource)
  end)

  it("本地生命属性滞后时，同批无编号红名降临与新生命晋升保持 5793 去重且不提前推进门控", function()
    local function run_delayed_batch(opts)
      local fx = start_multi_kill_client()
      fx.set_local_life(opts.localAttrLife or 10)
      fx.set_local_state(Config.PLAYER_STATE.ALIVE)
      fx.at(1.0)
      if opts.victimLife ~= nil then
        fx.emit_events({ { type = "player_respawn", userId = "v5", lifeId = opts.victimLife } })
      end
      local batch = opts.events
      if batch == nil then
        batch = {
          { type = "red_name_enter", userId = "local", killStreak = 5 },
          {
            type = "player_kill", killerId = "local", killerLifeId = opts.m5KillerLife or 11, victimId = "v5", lifeId = 12,
            multiKillCount = 5, suppressMultiKillPresentation = true, killStreak = 5, becameRedName = true,
            x = 3, y = 2, z = 0,
          },
          {
            type = "player_kill", killerId = "local", killerLifeId = opts.m6KillerLife or 11, victimId = "v6", lifeId = 14,
            multiKillCount = 6, suppressMultiKillPresentation = false, killStreak = 6, becameRedName = false,
            x = 4, y = 2, z = 0,
          },
        }
      end
      fx.emit_events(batch)
      local entered = new_2d_sound_units(fx.units, 1)
      assert.are.equal(1, #entered, "首帧仅红名降临起播")
      local effects = 0
      for _, unit in ipairs(fx.units) do
        if unit._raw.unitType == "EffectUnit" then
          effects = effects + 1
        end
      end
      fx.at(1.1)
      entered[1]._raw.Ended:Fire()
      fx.at(1.2)
      local played = {}
      for _, unit in ipairs(new_2d_sound_units(fx.units, 1)) do
        played[#played + 1] = unit._raw.props.SoundId
      end
      ClientInit.Destroy()
      return played, effects
    end

    -- 对照（属性已到 11）与滞后属性（仍停在 10，首个目标有效 / 过期）均须输出 {5793, 7533}
    local ctrl, ctrlEffects = run_delayed_batch({ localAttrLife = 11, victimLife = 12 })
    assert.same({ "official://audio/5793", "official://audio/7533" }, ctrl)
    assert.are.equal(2, ctrlEffects)

    local delayedValid, validEffects = run_delayed_batch({ localAttrLife = 10, victimLife = 12 })
    assert.same(ctrl, delayedValid, "本地生命属性仍为 10 时，同批 E->受抑制 M5(11)->M6(11) 须去重 5793")
    assert.are.equal(2, validEffects)

    local delayedStaleVictim, staleVictimEffects = run_delayed_batch({ localAttrLife = 10, victimLife = 13 })
    assert.same(ctrl, delayedStaleVictim, "首个目标过期时，同批 E->受抑制 M5(11)->M6(11) 仍须去重 5793")
    assert.are.equal(1, staleVictimEffects, "过期目标击杀特效不得恢复")

    -- 单杀晋升同批（无 M6）同样生效
    local singlePromo, singleEffects = run_delayed_batch({
      localAttrLife = 10,
      victimLife = 12,
      events = {
        { type = "red_name_enter", userId = "local", killStreak = 5 },
        {
          type = "player_kill", killerId = "local", killerLifeId = 11, victimId = "v5", lifeId = 12,
          multiKillCount = 5, suppressMultiKillPresentation = false, killStreak = 5, becameRedName = true,
          x = 3, y = 2, z = 0,
        },
      },
    })
    assert.same(ctrl, singlePromo, "同批 E->非抑制 M5(11) 在滞后属性 10 下也须去重 5793")
    assert.are.equal(1, singleEffects)

    -- 门控顺序守卫：E 与 M5 之间夹带 lifeId=10 的本地受击仍按原顺序放行，证明未提前推进 EventGate
    local orderedPlayed, orderedEffects = run_delayed_batch({
      localAttrLife = 10,
      victimLife = 12,
      events = {
        { type = "red_name_enter", userId = "local", killStreak = 5 },
        { type = "player_hit", attackerId = "enemy", victimId = "local", lifeId = 10, damage = 20, x = 0, y = 2, z = 0 },
        {
          type = "player_kill", killerId = "local", killerLifeId = 11, victimId = "v5", lifeId = 12,
          multiKillCount = 5, suppressMultiKillPresentation = true, killStreak = 5, becameRedName = true,
          x = 3, y = 2, z = 0,
        },
        {
          type = "player_kill", killerId = "local", killerLifeId = 11, victimId = "v6", lifeId = 14,
          multiKillCount = 6, suppressMultiKillPresentation = false, killStreak = 6, becameRedName = false,
          x = 4, y = 2, z = 0,
        },
      },
    })
    assert.same(ctrl, orderedPlayed)
    assert.are.equal(3, orderedEffects, "不得提前推进 EventGate 导致中间 lifeId=10 受击被拒")

    -- 负对照：过期来源(9)、不匹配连杀(7)、非晋升击杀(becameRedName=false) 与跨批均不得推断关联
    local staleSrc, staleSrcEffects = run_delayed_batch({ localAttrLife = 10, victimLife = 13, m5KillerLife = 9, m6KillerLife = 11 })
    assert.same({ "official://audio/5793", "official://audio/7533", "official://audio/5793" }, staleSrc)
    assert.are.equal(1, staleSrcEffects)

    local mismatchedStreak = run_delayed_batch({
      localAttrLife = 10,
      victimLife = 12,
      events = {
        { type = "red_name_enter", userId = "local", killStreak = 5 },
        {
          type = "player_kill", killerId = "local", killerLifeId = 11, victimId = "v5", lifeId = 12,
          multiKillCount = 5, suppressMultiKillPresentation = false, killStreak = 7, becameRedName = true,
          x = 3, y = 2, z = 0,
        },
      },
    })
    assert.same({ "official://audio/5793", "official://audio/7533", "official://audio/5793" }, mismatchedStreak)

    local nonPromo = run_delayed_batch({
      localAttrLife = 10,
      events = {
        { type = "red_name_enter", userId = "local", killStreak = 5 },
        {
          type = "player_kill", killerId = "local", killerLifeId = 11, victimId = "v6", lifeId = 14,
          multiKillCount = 6, suppressMultiKillPresentation = false, killStreak = 6, becameRedName = false,
          x = 4, y = 2, z = 0,
        },
      },
    })
    assert.same({ "official://audio/5793", "official://audio/7533", "official://audio/5793" }, nonPromo)

    -- 跨批对照：独立批次的 E 与下一批 M5(11) 不得跨批推断
    local fxCross = start_multi_kill_client()
    fxCross.set_local_life(10)
    fxCross.set_local_state(Config.PLAYER_STATE.ALIVE)
    fxCross.at(1.0)
    fxCross.emit_events({ { type = "red_name_enter", userId = "local", killStreak = 5 } })
    local crossE = new_2d_sound_units(fxCross.units, 1)[1]
    fxCross.emit_events({
      {
        type = "player_kill", killerId = "local", killerLifeId = 11, victimId = "v5", lifeId = 12,
        multiKillCount = 5, suppressMultiKillPresentation = false, killStreak = 5, becameRedName = true,
        x = 3, y = 2, z = 0,
      },
    })
    fxCross.at(1.1)
    crossE._raw.Ended:Fire()
    fxCross.at(1.2)
    local crossPlayed = {}
    for _, unit in ipairs(new_2d_sound_units(fxCross.units, 1)) do
      crossPlayed[#crossPlayed + 1] = unit._raw.props.SoundId
    end
    assert.same({ "official://audio/5793", "official://audio/7533", "official://audio/5793" }, crossPlayed, "不得跨批将前一批 E 归入新生命 11")
    ClientInit.Destroy()

    -- 无关全房红名对照：他人 E(other) 与过期目标的本地 M5(11) 同批，不得提前推进本地生命并抹掉旧生命 5793 历史
    local fxOtherE = start_multi_kill_client()
    fxOtherE.set_local_life(10)
    fxOtherE.set_local_state(Config.PLAYER_STATE.ALIVE)
    fxOtherE.at(1.00)
    fxOtherE.emit_events({ { type = "player_respawn", userId = "v5", lifeId = 13 } })
    fxOtherE.emit_kill(5, { killerLifeId = 10, killStreak = 5, becameRedName = true })
    local oldM5 = new_2d_sound_units(fxOtherE.units, 1)
    fxOtherE.at(1.05)
    oldM5[1]._raw.Ended:Fire()
    oldM5[2]._raw.Ended:Fire()
    fxOtherE.at(1.20)
    local beforeOtherBatch = #fxOtherE.units + 1
    fxOtherE.emit_events({
      { type = "red_name_enter", userId = "other", killStreak = 5 },
      {
        type = "player_kill", killerId = "local", killerLifeId = 11, victimId = "v5", lifeId = 12,
        multiKillCount = 5, suppressMultiKillPresentation = false, killStreak = 5, becameRedName = true,
        x = 3, y = 2, z = 0,
      },
    })
    local otherPlayed = new_2d_sound_units(fxOtherE.units, beforeOtherBatch)
    assert.are.equal(1, #otherPlayed)
    local beforeLateLocalE = #fxOtherE.units + 1
    fxOtherE.emit_events({ { type = "red_name_enter", userId = "local", killStreak = 5 } })
    otherPlayed[1]._raw.Ended:Fire()
    fxOtherE.at(1.35)
    assert.are.equal(0, #new_2d_sound_units(fxOtherE.units, beforeLateLocalE), "他人红名降临不得提前切换本地生命并清空旧生命 5793 窗口")
    ClientInit.Destroy()
  end)

  it("目标被拒的受抑制晋升只读校验本地来源，不提前推进共享门控且保留同批 5793 配对", function()
    local function count_effects(units, fromIdx)
      local n = 0
      for i = fromIdx, #units do
        if units[i]._raw.unitType == "EffectUnit" then
          n = n + 1
        end
      end
      return n
    end

    local function run_rejected_promo_hit(opts)
      local fx = start_multi_kill_client()
      fx.at(1.00)
      fx.emit_state({
        kind = "hud_stats", state = Config.PLAYER_STATE.ALIVE,
        lifeId = 10, serverTime = 1.00, health = 100, maxHealth = 100,
      })
      fx.emit_events({ { type = "player_respawn", userId = "v5", lifeId = 21, serverTime = 1.00 } })
      if opts.v6RespawnLife ~= nil then
        fx.emit_events({ { type = "player_respawn", userId = "v6", lifeId = opts.v6RespawnLife, serverTime = 1.00 } })
      end
      local beforeBatch = #fx.units + 1
      local batch = {
        { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 },
        {
          type = "player_kill", killerId = "local", killerLifeId = 11, victimId = "v5", lifeId = 20,
          multiKillCount = 5, suppressMultiKillPresentation = true, killStreak = 5,
          becameRedName = (opts.becameRedName ~= false), serverTime = 1.02, x = 3, y = 2, z = 0,
        },
      }
      if opts.includeRejectedM6 then
        batch[#batch + 1] = {
          type = "player_kill", killerId = "local", killerLifeId = 11, victimId = "v6", lifeId = 30,
          multiKillCount = 6, suppressMultiKillPresentation = false, killStreak = 6,
          becameRedName = false, serverTime = 1.02, x = 4, y = 2, z = 0,
        }
      end
      fx.emit_events(batch)
      local batchEffects = count_effects(fx.units, beforeBatch)
      local unitsBeforeHit = #fx.units + 1
      local soundsBeforeHit = #fx.localSounds
      -- 紧接下一包（无中间帧）：本地受击 lifeId=10 仍须按门控生命 10 放行并输出受击特效与音效
      fx.emit_events({
        { type = "player_hit", attackerId = "enemy", victimId = "local", lifeId = 10, serverTime = 1.03, damage = 20, x = 0, y = 2, z = 0 },
      })
      local hitEffects = count_effects(fx.units, unitsBeforeHit)
      local hitSounds = #fx.localSounds - soundsBeforeHit
      ClientInit.Destroy()
      return batchEffects, hitEffects, hitSounds
    end

    -- 核心复现 1：[E, 被拒受抑制晋升 M5(source11/target20)] 后紧接本地受击 life10 保持 1/1 特效与音效
    local bFx1, hFx1, hSfx1 = run_rejected_promo_hit({})
    assert.are.equal(0, bFx1, "被拒旧目标 v5(20<21) 不得播放击杀特效")
    assert.are.equal(1, hFx1, "仅开启 becameRedName=true 不得通过只读晋升观测推进门控并吞掉本地受击特效")
    assert.are.equal(1, hSfx1, "仅开启 becameRedName=true 不得通过只读晋升观测推进门控并吞掉本地受击音效")

    -- 核心复现 2：[E, 被拒 M5(11/20), 被拒 M6(11/30)] 双目标均被拒后，下包本地受击 life10 仍保持 1/1
    local bFx2, hFx2, hSfx2 = run_rejected_promo_hit({ v6RespawnLife = 31, includeRejectedM6 = true })
    assert.are.equal(0, bFx2, "双被拒旧目标 v5(20<21)/v6(30<31) 不得播放击杀特效")
    assert.are.equal(1, hFx2, "双目标均被拒后下包本地受击 life10 须保留受击特效")
    assert.are.equal(1, hSfx2, "双目标均被拒后下包本地受击 life10 须保留受击音效")

    -- 对照：becameRedName=false 的被拒击杀同样保持 0 击杀特效与 1/1 受击表现
    local bFxCtrl, hFxCtrl, hSfxCtrl = run_rejected_promo_hit({ becameRedName = false })
    assert.are.equal(0, bFxCtrl)
    assert.are.equal(1, hFxCtrl)
    assert.are.equal(1, hSfxCtrl)

    -- 保留对照：属性滞后(HUD=10) 时 E -> 被拒 M5(11/20) -> 有效 M6(11/30) 仍保留 5793 配对，且旧来源不配对
    local function run_pairing_case(opts)
      local fx = start_multi_kill_client()
      fx.at(1.00)
      fx.emit_state({
        kind = "hud_stats", state = Config.PLAYER_STATE.ALIVE,
        lifeId = 10, serverTime = 1.00, health = 100, maxHealth = 100,
      })
      fx.emit_events({ { type = "player_respawn", userId = "v5", lifeId = 21, serverTime = 1.00 } })
      if opts.sourceAttrLife ~= nil then
        fx.set_local_life(opts.sourceAttrLife)
      end
      local beforeBatch = #fx.units + 1
      fx.emit_events({
        { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 },
        {
          type = "player_kill", killerId = "local", killerLifeId = opts.m5SourceLife, victimId = "v5", lifeId = 20,
          multiKillCount = 5, suppressMultiKillPresentation = true, killStreak = 5,
          becameRedName = true, serverTime = 1.02, x = 3, y = 2, z = 0,
        },
        {
          type = "player_kill", killerId = "local", killerLifeId = opts.m6SourceLife, victimId = "v6", lifeId = 30,
          multiKillCount = 6, suppressMultiKillPresentation = false, killStreak = 6,
          becameRedName = false, serverTime = 1.02, x = 4, y = 2, z = 0,
        },
      })
      local batchEffects = count_effects(fx.units, beforeBatch)
      local entered = new_2d_sound_units(fx.units, beforeBatch)
      assert.are.equal(1, #entered)
      fx.at(1.10)
      entered[1]._raw.Ended:Fire()
      fx.at(1.20)
      local played = {}
      for _, unit in ipairs(new_2d_sound_units(fx.units, beforeBatch)) do
        played[#played + 1] = unit._raw.props.SoundId
      end
      ClientInit.Destroy()
      return played, batchEffects
    end

    local pairedIds, pairedFx = run_pairing_case({ m5SourceLife = 11, m6SourceLife = 11 })
    assert.same({ "official://audio/5793", "official://audio/7533" }, pairedIds,
      "门控仍为 10 时同批 E -> 被拒 M5(11/20) -> 有效 M6(11/30) 仍须保留 5793 配对")
    assert.are.equal(1, pairedFx, "被拒旧目标 v5 不得恢复特效，仅有效 v6 播放 1 次击杀特效")

    local staleGateIds, staleGateFx = run_pairing_case({ m5SourceLife = 9, m6SourceLife = 11 })
    assert.same({ "official://audio/5793", "official://audio/7533", "official://audio/5793" }, staleGateIds,
      "被拒 M5 来源 9 低于门控生命 10 时不得配对剥离 5793")
    assert.are.equal(1, staleGateFx)

    local staleAttrIds, staleAttrFx = run_pairing_case({ sourceAttrLife = 12, m5SourceLife = 11, m6SourceLife = 12 })
    assert.same({ "official://audio/5793", "official://audio/7533", "official://audio/5793" }, staleAttrIds,
      "被拒 M5 来源 11 低于实时来源属性 12 时只读校验仍须判旧且不得配对")
    assert.are.equal(1, staleAttrFx)
  end)

  it("迟到旧生命同批红名降临归属旧命，不压制当前生命新红名并保留房间播报与门控", function()
    local function count_effects(units, fromIdx)
      local n = 0
      for i = fromIdx, #units do
        if units[i]._raw.unitType == "EffectUnit" then
          n = n + 1
        end
      end
      return n
    end

    -- 场景 1（旧 E 在播）：已观测本地生命 11，迟到旧批 E(local,5)+M5(killerLifeId=10) 仅播房间 E 且不恢复旧击杀特效；
    -- 旧 E 在播期间收到生命 11 新批 E+M5，不得按当前生命重复压制新 E，两段 5793 均播报，且门控不被回退到 10。
    local fx = start_multi_kill_client()
    fx.set_local_life(11)
    fx.set_local_state(Config.PLAYER_STATE.ALIVE)
    fx.at(1.00)
    local beforeOldBatch = #fx.units + 1
    fx.emit_events({
      { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 },
      {
        type = "player_kill", killerId = "local", killerLifeId = 10, victimId = "v5", lifeId = 20,
        multiKillCount = 5, suppressMultiKillPresentation = false, killStreak = 5, becameRedName = true,
        x = 3, y = 2, z = 0,
      },
    })
    local oldE = new_2d_sound_units(fx.units, beforeOldBatch)
    assert.are.equal(1, #oldE, "迟到旧批红名降临仍作为全房播报起播")
    assert.are.equal("official://audio/5793", oldE[1]._raw.props.SoundId)
    assert.are.equal(0, count_2d_sound_id(fx.units, "official://audio/7533"), "旧来源 M5(10) 不得触发本地多杀播报")
    assert.are.equal(0, #fx.shakes, "旧来源 M5(10) 不得触发本地击杀震屏")

    -- 门控不回退：lifeId=10 的本地受击仍被 EventGate 拒绝
    local unitsBeforeStaleHit = #fx.units
    fx.emit_events({
      { type = "player_hit", attackerId = "enemy", victimId = "local", lifeId = 10, damage = 20, x = 0, y = 2, z = 0 },
    })
    assert.are.equal(unitsBeforeStaleHit, #fx.units, "旧批晋升不得回退 EventGate 生命 11")

    -- 旧 E 仍在播时，当前生命 11 真实新批到达
    fx.at(1.05)
    local beforeNewBatch = #fx.units + 1
    fx.emit_events({
      { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 },
      {
        type = "player_kill", killerId = "local", killerLifeId = 11, victimId = "v6", lifeId = 21,
        multiKillCount = 5, suppressMultiKillPresentation = false, killStreak = 5, becameRedName = true,
        x = 4, y = 2, z = 0,
      },
    })
    assert.are.equal(1, count_effects(fx.units, beforeNewBatch), "当前生命 11 的 M5 击杀特效照常播放")
    assert.are.equal(0, #new_2d_sound_units(fx.units, beforeNewBatch), "旧 E 在播期间新 E 仅入待播")
    fx.at(1.10)
    oldE[1]._raw.Ended:Fire()
    fx.at(1.25)
    local newE = new_2d_sound_units(fx.units, beforeNewBatch)
    assert.are.equal(1, #newE, "旧生命在播 E 不得压制当前生命 11 新红名降临")
    assert.are.equal("official://audio/5793", newE[1]._raw.props.SoundId)
    assert.are.equal(2, count_2d_sound_id(fx.units, "official://audio/5793"))
    ClientInit.Destroy()

    -- 场景 1b：旧目标也已过期(v5 life=21)的迟到旧批不恢复旧击杀特效，且旧 E 播完后不污染生命 11 的 5793 窗口
    local fxDone = start_multi_kill_client()
    fxDone.set_local_life(11)
    fxDone.set_local_state(Config.PLAYER_STATE.ALIVE)
    fxDone.at(1.00)
    fxDone.emit_events({ { type = "player_respawn", userId = "v5", lifeId = 21 } })
    local beforeOldDone = #fxDone.units + 1
    fxDone.emit_events({
      { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 },
      {
        type = "player_kill", killerId = "local", killerLifeId = 10, victimId = "v5", lifeId = 20,
        multiKillCount = 5, suppressMultiKillPresentation = false, killStreak = 5, becameRedName = true,
        x = 3, y = 2, z = 0,
      },
    })
    local oldEDone = new_2d_sound_units(fxDone.units, beforeOldDone)
    assert.are.equal(1, #oldEDone)
    assert.are.equal(0, count_effects(fxDone.units, beforeOldDone), "过期目标与旧来源不得恢复击杀特效")
    fxDone.at(1.05)
    oldEDone[1]._raw.Ended:Fire()
    fxDone.at(1.20)
    local beforeFreshM5 = #fxDone.units + 1
    fxDone.emit_kill(5, { killerLifeId = 11, killStreak = 5, becameRedName = true })
    local freshM5 = new_2d_sound_units(fxDone.units, beforeFreshM5)
    assert.are.equal(2, #freshM5, "旧生命 E 完成后不得剥离当前生命 11 的 M5 副音效 5793")
    assert.are.equal("official://audio/7533", freshM5[1]._raw.props.SoundId)
    assert.are.equal("official://audio/5793", freshM5[2]._raw.props.SoundId)
    ClientInit.Destroy()

    -- 场景 2a（旧 E 待播，未触发单槽替换时保留两段晋升）：S 在播 -> 旧批入待播 -> S 结束旧 E 起播 -> 新批到达顺延再播
    local fxQueued = start_multi_kill_client()
    fxQueued.set_local_life(11)
    fxQueued.set_local_state(Config.PLAYER_STATE.ALIVE)
    fxQueued.at(1.00)
    fxQueued.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "other" } })
    local roomSQ = new_2d_sound_units(fxQueued.units, 1)[1]
    fxQueued.at(1.05)
    fxQueued.emit_events({
      { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 },
      {
        type = "player_kill", killerId = "local", killerLifeId = 10, victimId = "v5", lifeId = 20,
        multiKillCount = 5, suppressMultiKillPresentation = false, killStreak = 5, becameRedName = true,
        x = 3, y = 2, z = 0,
      },
    })
    assert.are.equal(1, #new_2d_sound_units(fxQueued.units, 1), "S 在播时旧 E 仅入待播")
    fxQueued.at(1.20)
    local beforeOldQ = #fxQueued.units + 1
    roomSQ._raw.Ended:Fire()
    fxQueued.at(1.30)
    local playedOldQ = new_2d_sound_units(fxQueued.units, beforeOldQ)
    assert.are.equal(1, #playedOldQ, "S 结束后待播旧 E 正常出队")
    assert.are.equal("official://audio/5793", playedOldQ[1]._raw.props.SoundId)
    fxQueued.at(1.35)
    local beforeNewQ = #fxQueued.units + 1
    fxQueued.emit_events({
      { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 },
      {
        type = "player_kill", killerId = "local", killerLifeId = 11, victimId = "v6", lifeId = 21,
        multiKillCount = 5, suppressMultiKillPresentation = false, killStreak = 5, becameRedName = true,
        x = 4, y = 2, z = 0,
      },
    })
    fxQueued.at(1.40)
    playedOldQ[1]._raw.Ended:Fire()
    fxQueued.at(1.55)
    local playedNewQ = new_2d_sound_units(fxQueued.units, beforeNewQ)
    assert.are.equal(1, #playedNewQ, "待播旧 E 出队后仍不得压制新生命 E，两段晋升均播报")
    assert.are.equal("official://audio/5793", playedNewQ[1]._raw.props.SoundId)
    assert.are.equal(2, count_2d_sound_id(fxQueued.units, "official://audio/5793"))
    ClientInit.Destroy()

    -- 场景 2b（旧 E 待播遵循原 TTL；新 E 在 S 仍播期间到达按正常单槽同级替换刷新 TTL）
    local fxTtl = start_multi_kill_client()
    fxTtl.set_local_life(11)
    fxTtl.set_local_state(Config.PLAYER_STATE.ALIVE)
    fxTtl.at(1.00)
    fxTtl.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "other" } })
    local roomSTtl = new_2d_sound_units(fxTtl.units, 1)[1]
    fxTtl.at(1.05)
    fxTtl.emit_events({
      { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 },
      {
        type = "player_kill", killerId = "local", killerLifeId = 10, victimId = "v5", lifeId = 20,
        multiKillCount = 5, suppressMultiKillPresentation = false, killStreak = 5, becameRedName = true,
        x = 3, y = 2, z = 0,
      },
    })
    fxTtl.at(3.60)
    local beforeExpTtl = #fxTtl.units + 1
    roomSTtl._raw.Ended:Fire()
    fxTtl.at(3.75)
    assert.are.equal(0, #new_2d_sound_units(fxTtl.units, beforeExpTtl), "旧 E 待播须按原 1.05+2.5 TTL 过期")
    ClientInit.Destroy()

    local fxReplace = start_multi_kill_client()
    fxReplace.set_local_life(11)
    fxReplace.set_local_state(Config.PLAYER_STATE.ALIVE)
    fxReplace.at(1.00)
    fxReplace.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "other" } })
    local roomSRep = new_2d_sound_units(fxReplace.units, 1)[1]
    fxReplace.at(1.05)
    fxReplace.emit_events({
      { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 },
      {
        type = "player_kill", killerId = "local", killerLifeId = 10, victimId = "v5", lifeId = 20,
        multiKillCount = 5, suppressMultiKillPresentation = false, killStreak = 5, becameRedName = true,
        x = 3, y = 2, z = 0,
      },
    })
    fxReplace.at(1.50)
    fxReplace.emit_events({
      { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 },
      {
        type = "player_kill", killerId = "local", killerLifeId = 11, victimId = "v6", lifeId = 21,
        multiKillCount = 5, suppressMultiKillPresentation = false, killStreak = 5, becameRedName = true,
        x = 4, y = 2, z = 0,
      },
    })
    fxReplace.at(3.70)
    local beforeRep = #fxReplace.units + 1
    roomSRep._raw.Ended:Fire()
    fxReplace.at(3.85)
    local playedRep = new_2d_sound_units(fxReplace.units, beforeRep)
    assert.are.equal(1, #playedRep, "旧 E 待播不得按重复拦截新 E，单槽替换后新 E 按 1.50+2.5 TTL 出队")
    assert.are.equal("official://audio/5793", playedRep[1]._raw.props.SoundId)
    ClientInit.Destroy()

    -- 负对照：同生命重复、连杀不匹配未知来源与跨批均保持原去重（不做跨批推断）
    local function check_same_or_unknown_dedup(batch1, extraBatch)
      local f = start_multi_kill_client()
      f.set_local_life(11)
      f.set_local_state(Config.PLAYER_STATE.ALIVE)
      f.at(1.00)
      f.emit_events(batch1)
      local firstE = new_2d_sound_units(f.units, 1)
      assert.are.equal(1, #firstE)
      if extraBatch ~= nil then
        f.emit_events(extraBatch)
      end
      local beforeDup = #f.units + 1
      f.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
      f.at(1.05)
      firstE[1]._raw.Ended:Fire()
      f.at(1.20)
      local dup5793 = 0
      for _, unit in ipairs(new_2d_sound_units(f.units, beforeDup)) do
        if unit._raw.props.SoundId == "official://audio/5793" then
          dup5793 = dup5793 + 1
        end
      end
      ClientInit.Destroy()
      return dup5793
    end

    assert.are.equal(0, check_same_or_unknown_dedup({
      { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 },
      {
        type = "player_kill", killerId = "local", killerLifeId = 11, victimId = "v5", lifeId = 20,
        multiKillCount = 5, suppressMultiKillPresentation = false, killStreak = 5, becameRedName = true,
        x = 3, y = 2, z = 0,
      },
    }), "同生命 11 重复红名降临仍须去重")
    assert.are.equal(0, check_same_or_unknown_dedup({
      { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 },
      {
        type = "player_kill", killerId = "local", killerLifeId = 10, victimId = "v5", lifeId = 20,
        multiKillCount = 5, suppressMultiKillPresentation = false, killStreak = 7, becameRedName = true,
        x = 3, y = 2, z = 0,
      },
    }), "连杀数不匹配的旧击杀不得把 E 判为旧生命")
    assert.are.equal(0, check_same_or_unknown_dedup(
      { { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } },
      {
        {
          type = "player_kill", killerId = "local", killerLifeId = 10, victimId = "v5", lifeId = 20,
          multiKillCount = 5, suppressMultiKillPresentation = false, killStreak = 5, becameRedName = true,
          x = 3, y = 2, z = 0,
        },
      }
    ), "不得跨批用后续旧击杀反推前批无来源 E 为旧生命")
  end)

  it("无编号复活等待新编号期间迟到旧批 E+M5(10) 仍归属旧命，不压制新命 E 且独立于旧阵亡抑制锁", function()
    local function run_reconcile_case(opts)
      local fx = start_multi_kill_client()
      fx.set_local_life(10)
      fx.set_local_state(Config.PLAYER_STATE.ALIVE)
      fx.at(1.00)
      fx.emit_events({
        { type = "player_kill", killerId = "enemy", victimId = "local", lifeId = 10, serverTime = 1.00, x = 0, y = 2, z = 0 },
      })
      fx.emit_events({ { type = "player_respawn", userId = "local", serverTime = 1.01 } })
      if opts.earlyAttrs11 then
        fx.set_local_life(11)
        fx.set_local_state(Config.PLAYER_STATE.ALIVE)
        fx.at(1.02)
      elseif opts.genuineDeathBeforeOldBatch then
        -- 复活后先收到真实无编号阵亡清空旧阵亡抑制锁，但等待新编号的旧命边界仍须保留用于来源判定
        fx.at(1.02)
        fx.emit_events({
          { type = "player_kill", killerId = "enemy", victimId = "local", serverTime = 1.02, x = 0, y = 2, z = 0 },
        })
      else
        fx.at(1.02)
      end
      local beforeOld = #fx.units + 1
      fx.emit_events({
        { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 },
        {
          type = "player_kill", killerId = "local", killerLifeId = 10, victimId = "v5", lifeId = 20,
          multiKillCount = 5, suppressMultiKillPresentation = false, killStreak = 5, becameRedName = true,
          serverTime = 0.90, x = 3, y = 2, z = 0,
        },
      })
      local oldE = new_2d_sound_units(fx.units, beforeOld)
      assert.are.equal(1, #oldE, "迟到旧批红名降临仍作为房间播报起播")
      assert.are.equal("official://audio/5793", oldE[1]._raw.props.SoundId)
      if not opts.earlyAttrs11 then
        fx.set_local_life(11)
        fx.set_local_state(Config.PLAYER_STATE.ALIVE)
        fx.at(1.04)
      end
      fx.at(1.05)
      fx.emit_events({
        { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 },
        {
          type = "player_kill", killerId = "local", killerLifeId = 11, victimId = "v6", lifeId = 21,
          multiKillCount = 5, suppressMultiKillPresentation = false, killStreak = 5, becameRedName = true,
          serverTime = 1.05, x = 4, y = 2, z = 0,
        },
      })
      fx.at(1.10)
      oldE[1]._raw.Ended:Fire()
      fx.at(1.25)
      local count5793 = count_2d_sound_id(fx.units, "official://audio/5793")
      local count7533 = count_2d_sound_id(fx.units, "official://audio/7533")
      ClientInit.Destroy()
      return count5793, count7533
    end

    local early5793, early7533 = run_reconcile_case({ earlyAttrs11 = true })
    assert.are.equal(2, early5793, "早到 attrs11 对照须输出 2 x 5793")
    assert.are.equal(0, early7533, "早到 attrs11 对照须输出 0 x 7533")

    local late5793, late7533 = run_reconcile_case({ earlyAttrs11 = false })
    assert.are.equal(2, late5793, "晚到 attrs11 路径旧 E 须归属旧命，不得压制当前生命新 E")
    assert.are.equal(0, late7533, "晚到 attrs11 路径旧 M5(10) 不得入新命播报队列")

    local afterDeath5793, afterDeath7533 = run_reconcile_case({ genuineDeathBeforeOldBatch = true })
    assert.are.equal(2, afterDeath5793, "真实无编号阵亡清空旧阵亡抑制锁后，来源判定仍须保持旧命边界")
    assert.are.equal(0, afterDeath7533)

    -- 旧 E 播完后新批尚未到达时，同批旧 M5(10) 也不得残留出队，随后新生命 M5(11) 完整播放 7533+5793
    local fxDrain = start_multi_kill_client()
    fxDrain.set_local_life(10)
    fxDrain.set_local_state(Config.PLAYER_STATE.ALIVE)
    fxDrain.at(1.00)
    fxDrain.emit_events({
      { type = "player_kill", killerId = "enemy", victimId = "local", lifeId = 10, serverTime = 1.00, x = 0, y = 2, z = 0 },
    })
    fxDrain.emit_events({ { type = "player_respawn", userId = "local", serverTime = 1.01 } })
    fxDrain.at(1.02)
    local beforeDrainOld = #fxDrain.units + 1
    fxDrain.emit_events({
      { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 },
      {
        type = "player_kill", killerId = "local", killerLifeId = 10, victimId = "v5", lifeId = 20,
        multiKillCount = 5, suppressMultiKillPresentation = false, killStreak = 5, becameRedName = true,
        serverTime = 0.90, x = 3, y = 2, z = 0,
      },
    })
    local drainOldE = new_2d_sound_units(fxDrain.units, beforeDrainOld)
    assert.are.equal(1, #drainOldE)
    local afterDrainOld = #fxDrain.units + 1
    fxDrain.at(1.10)
    drainOldE[1]._raw.Ended:Fire()
    fxDrain.at(1.25)
    assert.are.equal(0, #new_2d_sound_units(fxDrain.units, afterDrainOld), "旧命 M5(10) 在等待新编号期间不得入队并在旧 E 结束后播放")
    fxDrain.set_local_life(11)
    fxDrain.set_local_state(Config.PLAYER_STATE.ALIVE)
    fxDrain.at(1.30)
    local beforeFresh = #fxDrain.units + 1
    fxDrain.emit_kill(5, { killerLifeId = 11, killStreak = 5, becameRedName = true })
    local fresh = new_2d_sound_units(fxDrain.units, beforeFresh)
    assert.are.equal(2, #fresh, "旧 E 结束后新生命 M5(11) 须完整播放 7533+5793")
    assert.are.equal("official://audio/7533", fresh[1]._raw.props.SoundId)
    assert.are.equal("official://audio/5793", fresh[2]._raw.props.SoundId)
    ClientInit.Destroy()
  end)

  it("反序同批 [M5(10), E] 仍归属旧命（含拒绝目标表现），不跨边界/连杀/批次且保留正常反序去重", function()
    local function run_reverse_old_batch(opts)
      local fx = start_multi_kill_client()
      fx.set_local_life(11)
      fx.set_local_state(Config.PLAYER_STATE.ALIVE)
      fx.at(1.00)
      if opts.victimRespawnLife ~= nil then
        fx.emit_events({ { type = "player_respawn", userId = "v5", lifeId = opts.victimRespawnLife } })
      end
      local beforeBatch = #fx.units + 1
      fx.emit_events(opts.batch)
      if opts.extraBatch ~= nil then
        fx.emit_events(opts.extraBatch)
      end
      local roomUnits = new_2d_sound_units(fx.units, beforeBatch)
      assert.are.equal(1, #roomUnits)
      assert.are.equal("official://audio/5793", roomUnits[1]._raw.props.SoundId)
      local effects = 0
      for i = beforeBatch, #fx.units do
        if fx.units[i]._raw.unitType == "EffectUnit" then
          effects = effects + 1
        end
      end
      fx.at(1.05)
      roomUnits[1]._raw.Ended:Fire()
      fx.at(1.20)
      local beforeFresh = #fx.units + 1
      fx.emit_kill(5, { killerLifeId = 11, killStreak = 5, becameRedName = true })
      local fresh = new_2d_sound_units(fx.units, beforeFresh)
      local ids = {}
      for i = 1, #fresh do
        ids[i] = fresh[i]._raw.props.SoundId
      end
      ClientInit.Destroy()
      return ids, effects
    end

    local oldM5 = {
      type = "player_kill", killerId = "local", killerLifeId = 10, victimId = "v5", lifeId = 20,
      multiKillCount = 5, suppressMultiKillPresentation = false, killStreak = 5, becameRedName = true,
      x = 3, y = 2, z = 0,
    }
    local localE = { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 }

    -- 正序对照 [E, M5(10)] -> 7533+5793
    local fwdIds = run_reverse_old_batch({ batch = { localE, oldM5 }, victimRespawnLife = 21 })
    assert.same({ "official://audio/7533", "official://audio/5793" }, fwdIds)

    -- 反序复现 [M5(10), E]（有效目标与过期目标被门控拒表现两种场景均须判旧命且不恢复特效）
    local revIds = run_reverse_old_batch({ batch = { oldM5, localE } })
    assert.same({ "official://audio/7533", "official://audio/5793" }, revIds, "反序同批 [M5(10), E] 须将 E 归属旧命，不得剥离生命 11 的 M5 副音效")

    local revRejectedIds, revRejectedFx = run_reverse_old_batch({ batch = { oldM5, localE }, victimRespawnLife = 21 })
    assert.same({ "official://audio/7533", "official://audio/5793" }, revRejectedIds, "目标被 EventGate 拒绝时反序同批 [M5(10), E] 仍须识别旧命来源")
    assert.are.equal(0, revRejectedFx, "不得恢复过期目标击杀特效")

    -- 负对照 1：中间隔着本地生命边界(player_respawn)不得跨边界将前一条 M5(10) 归到后一条 E
    local boundaryIds = run_reverse_old_batch({
      batch = {
        oldM5,
        { type = "player_respawn", userId = "local", lifeId = 11, serverTime = 1.00 },
        localE,
      },
      victimRespawnLife = 21,
    })
    assert.same({ "official://audio/7533" }, boundaryIds, "跨本地 player_respawn 边界不得用旧 M5(10) 反推新命 E")

    -- 负对照 2：连杀数不匹配(streak=7 vs 5)不得将 E 判为旧命
    local mismatchIds = run_reverse_old_batch({
      batch = {
        {
          type = "player_kill", killerId = "local", killerLifeId = 10, victimId = "v5", lifeId = 20,
          multiKillCount = 5, suppressMultiKillPresentation = false, killStreak = 7, becameRedName = true,
          x = 3, y = 2, z = 0,
        },
        localE,
      },
      victimRespawnLife = 21,
    })
    assert.same({ "official://audio/7533" }, mismatchIds, "连杀数不匹配的旧 M5 不得把反序 E 判为旧命")

    -- 负对照 3：跨批 [M5(10)] 后下一批 [E] 不得跨批反推旧命
    local crossIds = run_reverse_old_batch({
      batch = { oldM5 },
      extraBatch = { localE },
      victimRespawnLife = 21,
    })
    assert.same({ "official://audio/7533" }, crossIds, "不得跨批用前批旧 M5(10) 反推下批 E 为旧命")

    -- 负对照 4：当前生命正常反序 [M5(11), E] 保持先播 M5(7533+5793) 并丢弃重复 E
    local fxNorm = start_multi_kill_client()
    fxNorm.set_local_life(11)
    fxNorm.set_local_state(Config.PLAYER_STATE.ALIVE)
    fxNorm.at(1.00)
    fxNorm.emit_events({
      {
        type = "player_kill", killerId = "local", killerLifeId = 11, victimId = "v6", lifeId = 21,
        multiKillCount = 5, suppressMultiKillPresentation = false, killStreak = 5, becameRedName = true,
        x = 4, y = 2, z = 0,
      },
      localE,
    })
    local normUnits = new_2d_sound_units(fxNorm.units, 1)
    assert.are.equal(2, #normUnits, "当前生命正常反序 [M5(11), E] 须维持先播 M5 并丢弃重复 E")
    assert.are.equal("official://audio/7533", normUnits[1]._raw.props.SoundId)
    assert.are.equal("official://audio/5793", normUnits[2]._raw.props.SoundId)
    ClientInit.Destroy()
  end)

  it("全房播报在播或间隔期间，旧生命本地 E 不得顶掉同玩家当前待播 E 或带当前附着 E 的待播 M5 且保留原 TTL", function()
    local function make_old_batch()
      return {
        { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 },
        {
          type = "player_kill", killerId = "local", killerLifeId = 10, victimId = "v5", lifeId = 20,
          multiKillCount = 5, suppressMultiKillPresentation = false, killStreak = 5, becameRedName = true,
          x = 3, y = 2, z = 0,
        },
      }
    end

    -- 场景 1A（主待播 E：新->旧不覆盖且保 5793 去重）：对照(无旧批) 与处理(迟到旧批) 均在当前 E 结束后令匹配 M5 仅播 7533
    local function run_primary_e_dedup(withOldBatch)
      local fx = start_multi_kill_client()
      fx.set_local_life(11)
      fx.set_local_state(Config.PLAYER_STATE.ALIVE)
      fx.at(1.00)
      fx.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "other" } })
      local roomS = new_2d_sound_units(fx.units, 1)[1]
      fx.at(1.05)
      fx.emit_events({
        { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 },
        {
          type = "player_kill", killerId = "local", killerLifeId = 11, victimId = "v6", lifeId = 21,
          multiKillCount = 5, suppressMultiKillPresentation = false, killStreak = 5, becameRedName = true,
          x = 4, y = 2, z = 0,
        },
      })
      if withOldBatch then
        fx.at(1.50)
        fx.emit_events(make_old_batch())
      end
      local beforePendingE = #fx.units + 1
      fx.at(1.60)
      roomS._raw.Ended:Fire()
      fx.at(1.75)
      local playedE = new_2d_sound_units(fx.units, beforePendingE)
      assert.are.equal(1, #playedE)
      assert.are.equal("official://audio/5793", playedE[1]._raw.props.SoundId)
      local beforeM5 = #fx.units + 1
      fx.at(1.80)
      playedE[1]._raw.Ended:Fire()
      fx.at(1.95)
      fx.emit_kill(5, { killerLifeId = 11, killStreak = 5, becameRedName = true })
      local playedM5 = new_2d_sound_units(fx.units, beforeM5)
      local ids = {}
      for i = 1, #playedM5 do
        ids[i] = playedM5[i]._raw.props.SoundId
      end
      ClientInit.Destroy()
      return ids
    end

    assert.same({ "official://audio/7533" }, run_primary_e_dedup(false), "无旧批对照：当前待播 E 播完后匹配 M5 仅播 7533")
    assert.same({ "official://audio/7533" }, run_primary_e_dedup(true), "迟到旧批 E(10) 不得顶掉同玩家当前待播 E(11) 并破坏 5793 去重")

    -- 场景 1B（主待播 E 原 TTL 守卫 vs 他人同级替换对照）：1.05 入队原 TTL=3.55，1.50 旧本地 E 不续命，1.50 他人 E 正常替换至 4.00
    local function run_primary_e_ttl(incomingBatch)
      local fx = start_multi_kill_client()
      fx.set_local_life(11)
      fx.set_local_state(Config.PLAYER_STATE.ALIVE)
      fx.at(1.00)
      fx.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "other" } })
      local roomS = new_2d_sound_units(fx.units, 1)[1]
      fx.at(1.05)
      fx.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
      fx.at(1.50)
      fx.emit_events(incomingBatch)
      local beforeOut = #fx.units + 1
      fx.at(3.60)
      roomS._raw.Ended:Fire()
      fx.at(3.75)
      local outCount = #new_2d_sound_units(fx.units, beforeOut)
      ClientInit.Destroy()
      return outCount
    end

    assert.are.equal(0, run_primary_e_ttl(make_old_batch()), "旧生命本地 E 不得刷新同玩家当前待播 E 的原 1.05+2.5 TTL")
    assert.are.equal(1, run_primary_e_ttl({ { type = "red_name_enter", userId = "other", nickname = "Other", killStreak = 5 } }), "他人红名降临须按原规则同级替换并刷新 TTL")

    -- 场景 2A（待播 M5 + 附着当前有效 E）：S 在播期间旧本地 E(10) 不得驱逐两者，S 结束后首条音频仍为 7533(+5793)
    local fxAtt = start_multi_kill_client()
    fxAtt.set_local_life(11)
    fxAtt.set_local_state(Config.PLAYER_STATE.ALIVE)
    fxAtt.at(1.00)
    fxAtt.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "other" } })
    local roomSAtt = new_2d_sound_units(fxAtt.units, 1)[1]
    fxAtt.at(1.05)
    fxAtt.emit_kill(5, { killerLifeId = 11, killStreak = 5, becameRedName = true })
    fxAtt.at(1.06)
    fxAtt.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    fxAtt.at(1.10)
    fxAtt.emit_events(make_old_batch())
    local beforeAttOut = #fxAtt.units + 1
    fxAtt.at(1.20)
    roomSAtt._raw.Ended:Fire()
    -- 间隔期内再次到达旧本地 E(10) 也不得跳过 gap 或驱逐待播 M5+附着 E
    fxAtt.at(1.25)
    fxAtt.emit_events(make_old_batch())
    assert.are.equal(0, #new_2d_sound_units(fxAtt.units, beforeAttOut), "gap 期内旧本地 E 不得跳过间隔抢播")
    fxAtt.at(1.30)
    local attOut = new_2d_sound_units(fxAtt.units, beforeAttOut)
    assert.are.equal(2, #attOut, "待播 M5 附着当前有效 E 时不得被旧本地 E 驱逐")
    assert.are.equal("official://audio/7533", attOut[1]._raw.props.SoundId, "S 结束后首条音频须为 7533 而非旧 E 的 5793")
    assert.are.equal("official://audio/5793", attOut[2]._raw.props.SoundId)
    ClientInit.Destroy()

    local fxAttTtl = start_multi_kill_client()
    fxAttTtl.set_local_life(11)
    fxAttTtl.set_local_state(Config.PLAYER_STATE.ALIVE)
    fxAttTtl.at(1.00)
    fxAttTtl.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "other" } })
    local roomSAttTtl = new_2d_sound_units(fxAttTtl.units, 1)[1]
    fxAttTtl.at(1.05)
    fxAttTtl.emit_kill(5, { killerLifeId = 11, killStreak = 5, becameRedName = true })
    fxAttTtl.at(1.06)
    fxAttTtl.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    fxAttTtl.at(2.00)
    fxAttTtl.emit_events(make_old_batch())
    local beforeAttTtl = #fxAttTtl.units + 1
    fxAttTtl.at(4.30)
    roomSAttTtl._raw.Ended:Fire()
    fxAttTtl.at(4.40)
    assert.are.equal(0, #new_2d_sound_units(fxAttTtl.units, beforeAttTtl), "旧本地 E 不得延长附着当前 E 的原 1.06+2.5 TTL")
    ClientInit.Destroy()

    -- 场景 2C（正常单槽优先级对照）：无附着 E 的纯待播 M5 仍被旧房间 E(100>50) 替换；带附着 E 时他人 E 与高优 S 仍按原矩阵替换
    local fxNoAlt = start_multi_kill_client()
    fxNoAlt.set_local_life(11)
    fxNoAlt.set_local_state(Config.PLAYER_STATE.ALIVE)
    fxNoAlt.at(1.00)
    fxNoAlt.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "other" } })
    local roomSNoAlt = new_2d_sound_units(fxNoAlt.units, 1)[1]
    fxNoAlt.at(1.05)
    fxNoAlt.emit_kill(5, { killerLifeId = 11, killStreak = 5, becameRedName = true })
    fxNoAlt.at(1.10)
    fxNoAlt.emit_events(make_old_batch())
    local beforeNoAlt = #fxNoAlt.units + 1
    fxNoAlt.at(1.20)
    roomSNoAlt._raw.Ended:Fire()
    fxNoAlt.at(1.30)
    local noAltOut = new_2d_sound_units(fxNoAlt.units, beforeNoAlt)
    assert.are.equal(1, #noAltOut, "无附着当前 E 时，房间级旧 E 仍按全房优先级(100>50)顶替本地待播 M5")
    assert.are.equal("official://audio/5793", noAltOut[1]._raw.props.SoundId)
    ClientInit.Destroy()

    local fxOtherOverAtt = start_multi_kill_client()
    fxOtherOverAtt.set_local_life(11)
    fxOtherOverAtt.set_local_state(Config.PLAYER_STATE.ALIVE)
    fxOtherOverAtt.at(1.00)
    fxOtherOverAtt.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "other" } })
    local roomSOtherAtt = new_2d_sound_units(fxOtherOverAtt.units, 1)[1]
    fxOtherOverAtt.at(1.05)
    fxOtherOverAtt.emit_kill(5, { killerLifeId = 11, killStreak = 5, becameRedName = true })
    fxOtherOverAtt.at(1.06)
    fxOtherOverAtt.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    fxOtherOverAtt.at(1.10)
    fxOtherOverAtt.emit_events({ { type = "red_name_enter", userId = "other", nickname = "Other", killStreak = 5 } })
    local beforeOtherAtt = #fxOtherOverAtt.units + 1
    fxOtherOverAtt.at(1.20)
    roomSOtherAtt._raw.Ended:Fire()
    fxOtherOverAtt.at(1.30)
    local otherAttOut = new_2d_sound_units(fxOtherOverAtt.units, beforeOtherAtt)
    assert.are.equal(1, #otherAttOut, "他人全房 E 仍按正常单槽矩阵顶替带附着 E 的本地待播 M5")
    assert.are.equal("official://audio/5793", otherAttOut[1]._raw.props.SoundId)
    ClientInit.Destroy()

    local fxShutdownOverAtt = start_multi_kill_client()
    fxShutdownOverAtt.set_local_life(11)
    fxShutdownOverAtt.set_local_state(Config.PLAYER_STATE.ALIVE)
    fxShutdownOverAtt.at(1.00)
    fxShutdownOverAtt.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "other" } })
    local roomSShutAtt = new_2d_sound_units(fxShutdownOverAtt.units, 1)[1]
    fxShutdownOverAtt.at(1.05)
    fxShutdownOverAtt.emit_kill(5, { killerLifeId = 11, killStreak = 5, becameRedName = true })
    fxShutdownOverAtt.at(1.06)
    fxShutdownOverAtt.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    fxShutdownOverAtt.at(1.10)
    fxShutdownOverAtt.emit_events({ { type = "red_name_shutdown", killerId = "hunter2", victimId = "other2" } })
    local beforeShutAtt = #fxShutdownOverAtt.units + 1
    fxShutdownOverAtt.at(1.20)
    roomSShutAtt._raw.Ended:Fire()
    fxShutdownOverAtt.at(1.30)
    local shutAttOut = new_2d_sound_units(fxShutdownOverAtt.units, beforeShutAtt)
    assert.are.equal(1, #shutAttOut, "高优全房终结仍按正常优先级(110>100)顶替带附着 E 的待播 M5")
    assert.are.equal("official://audio/5150", shutAttOut[1]._raw.props.SoundId)
    ClientInit.Destroy()
  end)
  it("玩家快速重生后跨生命 5793 去重失效且 player_respawn 不清在播/淡出/全房待播", function()
    -- 旧生命 M5 于 1.00 完成并记录 5793 播后窗口；1.01 阵亡、2.02 快速重生、2.10 全房 S、2.11 新生命同批 E+M5
    local fx = start_multi_kill_client()
    fx.at(0.90)
    fx.emit_kill(5, { killStreak = 5, becameRedName = true })
    local oldM5 = new_2d_sound_units(fx.units, 1)
    assert.are.equal(2, #oldM5)
    assert.are.equal("official://audio/7533", oldM5[1]._raw.props.SoundId)
    assert.are.equal("official://audio/5793", oldM5[2]._raw.props.SoundId)
    fx.at(1.00)
    oldM5[1]._raw.Ended:Fire()
    oldM5[2]._raw.Ended:Fire()
    fx.at(1.01)
    fx.emit_events({ { type = "player_kill", killerId = "enemy", victimId = "local", x = 0.0, y = 2.0, z = 0.0 } })
    fx.at(2.02)
    fx.emit_events({ { type = "player_respawn", userId = "local", mode = "free", x = 0.0, y = 2.0, z = 0.0, respawnCount = 1 } })
    fx.at(2.10)
    local beforeRoomS = #fx.units + 1
    fx.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "other" } })
    local roomS = new_2d_sound_units(fx.units, beforeRoomS)
    assert.are.equal(1, #roomS)
    assert.are.equal("official://audio/5150", roomS[1]._raw.props.SoundId)
    local beforeNewLife = #fx.units + 1
    fx.at(2.11)
    fx.emit_events({
      { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 },
      {
        type = "player_kill", killerId = "local", victimId = "v5",
        isMutualKill = false, multiKillCount = 5, suppressMultiKillPresentation = false,
        killStreak = 5, becameRedName = true, x = 3.0, y = 2.0, z = 0.0,
      },
    })
    assert.are.equal(0, #new_2d_sound_units(fx.units, beforeNewLife), "全房终结在播时新生命红名先入待播")
    fx.at(3.70)
    roomS[1]._raw.Ended:Fire()
    fx.at(3.80)
    local newLifeEnter = new_2d_sound_units(fx.units, beforeNewLife)
    assert.are.equal(1, #newLifeEnter, "player_respawn 后新生命的红名降临不得被旧生命 5793 完成记录误丢")
    assert.are.equal("official://audio/5793", newLifeEnter[1]._raw.props.SoundId)
    ClientInit.Destroy()

    -- 旧生命仍在播的本地 M5（active）也不得在重生后误丢新生命红名，并保持旧在播不被取消
    local fxActive = start_multi_kill_client()
    fxActive.at(1.00)
    fxActive.emit_kill(5, { killStreak = 5, becameRedName = true })
    local oldActive = new_2d_sound_units(fxActive.units, 1)
    assert.are.equal(2, #oldActive)
    fxActive.at(1.01)
    fxActive.emit_events({ { type = "player_kill", killerId = "enemy", victimId = "local", x = 0.0, y = 2.0, z = 0.0 } })
    fxActive.at(2.02)
    fxActive.emit_events({ { type = "player_respawn", userId = "local", mode = "free" } })
    assert.is_false(oldActive[1]._raw.destroyed, "player_respawn 不得取消旧生命仍在播的本地 M5")
    local beforeActiveNewE = #fxActive.units + 1
    fxActive.at(2.11)
    fxActive.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    local activeNewE = new_2d_sound_units(fxActive.units, beforeActiveNewE)
    assert.are.equal(1, #activeNewE, "旧生命 active 本地 M5 的 5793 历史不得误丢新生命红名")
    assert.are.equal("official://audio/5793", activeNewE[1]._raw.props.SoundId)
    ClientInit.Destroy()

    -- player_respawn 不得清空全房待播，也不得取消在播音频
    local fxPending = start_multi_kill_client()
    fxPending.at(1.00)
    fxPending.emit_events({ { type = "red_name_enter", userId = "A", nickname = "A", killStreak = 5 } })
    local pendingActive = new_2d_sound_units(fxPending.units, 1)[1]
    fxPending.at(1.05)
    fxPending.emit_events({ { type = "red_name_enter", userId = "B", nickname = "B", killStreak = 5 } })
    fxPending.at(1.10)
    fxPending.emit_events({ { type = "player_respawn", userId = "local", mode = "free" } })
    assert.is_false(pendingActive._raw.destroyed, "player_respawn 不得取消在播音频")
    local beforePendingPlay = #fxPending.units + 1
    fxPending.at(1.20)
    pendingActive._raw.Ended:Fire()
    fxPending.at(1.30)
    local pendingPlay = new_2d_sound_units(fxPending.units, beforePendingPlay)
    assert.are.equal(1, #pendingPlay, "player_respawn 不得清空全房待播")
    assert.are.equal("official://audio/5793", pendingPlay[1]._raw.props.SoundId)
    ClientInit.Destroy()

    -- player_respawn 不得取消正在淡出的旧声道
    local fxFade = start_multi_kill_client()
    fxFade.at(1.00)
    fxFade.emit_events({ { type = "red_name_enter", userId = "A", nickname = "A", killStreak = 5 } })
    local fadeA = new_2d_sound_units(fxFade.units, 1)[1]
    local beforeFadeShutdown = #fxFade.units + 1
    fxFade.at(1.10)
    fxFade.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "A" } })
    assert.are.equal(1, #new_2d_sound_units(fxFade.units, beforeFadeShutdown))
    fxFade.at(1.12)
    fxFade.emit_events({ { type = "player_respawn", userId = "local", mode = "free" } })
    assert.is_false(fadeA._raw.destroyed, "player_respawn 不得取消淡出释放")
    fxFade.at(1.16)
    assert.is_true(fadeA._raw.destroyed, "淡出释放须按原 releaseSec 到期销毁")
  end)

  it("跨生命生命周期归属：旧全房红名照常可播但不写入新生命 5793 去重，新生命同类事件不被旧项压制", function()
    -- 场景 A（评审复现）：S@0 -> 旧生命待播本地 E@0.01 -> 阵亡@0.02 -> 重生@1.03 -> S 结束@1.80 -> 旧 E@1.90 照常播 -> 2.01 结束 -> 新生命 M5@2.12 不得被剥离 5793
    local fx = start_multi_kill_client()
    fx.at(0.00)
    fx.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "other" } })
    local sOld = new_2d_sound_units(fx.units, 1)[1]
    assert.are.equal("official://audio/5150", sOld._raw.props.SoundId)
    fx.at(0.01)
    fx.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    assert.are.equal(1, #new_2d_sound_units(fx.units, 1), "S 在播时旧生命本地 E 只入待播")
    fx.at(0.02)
    fx.emit_events({ { type = "player_kill", killerId = "enemy", victimId = "local", x = 0.0, y = 2.0, z = 0.0 } })
    fx.at(1.03)
    fx.emit_events({ { type = "player_respawn", userId = "local", mode = "free" } })
    fx.at(1.80)
    local beforeOldE = #fx.units + 1
    sOld._raw.Ended:Fire()
    fx.at(1.90)
    local oldE = new_2d_sound_units(fx.units, beforeOldE)
    assert.are.equal(1, #oldE, "旧生命本地 E 待播在重生后仍须按原规则出队")
    assert.are.equal("official://audio/5793", oldE[1]._raw.props.SoundId)
    fx.at(2.01)
    oldE[1]._raw.Ended:Fire()
    local beforeNewM5 = #fx.units + 1
    fx.at(2.12)
    fx.emit_kill(5, { killStreak = 5, becameRedName = true })
    local newM5 = new_2d_sound_units(fx.units, beforeNewM5)
    assert.are.equal(2, #newM5, "旧生命 E 的完成不得开启新生命 5793 去重，新生命 M5 须完整 7533+5793")
    assert.are.equal("official://audio/7533", newM5[1]._raw.props.SoundId)
    assert.are.equal("official://audio/5793", newM5[2]._raw.props.SoundId)
    ClientInit.Destroy()

    -- 场景 B：旧 E 在播时新生命 E 须获准入待播（不得按在播同玩家去重被丢），gap 后正常播放
    local fxNewE = start_multi_kill_client()
    fxNewE.at(0.00)
    fxNewE.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "other" } })
    local sNewE = new_2d_sound_units(fxNewE.units, 1)[1]
    fxNewE.at(0.01)
    fxNewE.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    fxNewE.at(0.02)
    fxNewE.emit_events({ { type = "player_kill", killerId = "enemy", victimId = "local", x = 0.0, y = 2.0, z = 0.0 } })
    fxNewE.at(1.03)
    fxNewE.emit_events({ { type = "player_respawn", userId = "local", mode = "free" } })
    fxNewE.at(1.80)
    local beforeOldENewE = #fxNewE.units + 1
    sNewE._raw.Ended:Fire()
    fxNewE.at(1.90)
    local oldENewE = new_2d_sound_units(fxNewE.units, beforeOldENewE)
    assert.are.equal(1, #oldENewE)
    local beforeNewEAdmit = #fxNewE.units + 1
    fxNewE.at(1.95)
    fxNewE.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    assert.are.equal(0, #new_2d_sound_units(fxNewE.units, beforeNewEAdmit), "旧 E 在播时新生命 E 只入待播")
    fxNewE.at(2.01)
    oldENewE[1]._raw.Ended:Fire()
    fxNewE.at(2.11)
    local admittedNewE = new_2d_sound_units(fxNewE.units, beforeNewEAdmit)
    assert.are.equal(1, #admittedNewE, "旧生命 E 在播不得按同玩家重复去重丢弃新生命 E")
    assert.are.equal("official://audio/5793", admittedNewE[1]._raw.props.SoundId)
    ClientInit.Destroy()

    -- 场景 C：旧生命在播本地 M5 的迟到完成回调不得写入新生命 5793 去重历史
    local fxLate = start_multi_kill_client()
    fxLate.at(1.00)
    fxLate.emit_kill(5, { killStreak = 5, becameRedName = true })
    local lateOldM5 = new_2d_sound_units(fxLate.units, 1)
    assert.are.equal(2, #lateOldM5)
    assert.are.equal("official://audio/7533", lateOldM5[1]._raw.props.SoundId)
    assert.are.equal("official://audio/5793", lateOldM5[2]._raw.props.SoundId)
    fxLate.at(1.01)
    fxLate.emit_events({ { type = "player_respawn", userId = "local", mode = "free" } })
    fxLate.at(1.20)
    lateOldM5[1]._raw.Ended:Fire()
    lateOldM5[2]._raw.Ended:Fire()
    fxLate.at(1.30)
    local beforeLateE = #fxLate.units + 1
    fxLate.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    local lateE = new_2d_sound_units(fxLate.units, beforeLateE)
    assert.are.equal(1, #lateE, "旧生命本地 M5 的迟到完成不得写入新生命 5793 去重历史")
    assert.are.equal("official://audio/5793", lateE[1]._raw.props.SoundId)
    ClientInit.Destroy()

    -- 场景 D：新 lifeId 使旧生命待播 M5 附着的条件红名独立出队，仍属旧生命
    local fxAltExpire = start_multi_kill_client()
    fxAltExpire.set_local_life(10)
    fxAltExpire.set_local_state(Config.PLAYER_STATE.ALIVE)
    fxAltExpire.at(0.00)
    fxAltExpire.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "other" } })
    local sAltExpire = new_2d_sound_units(fxAltExpire.units, 1)[1]
    fxAltExpire.at(0.10)
    fxAltExpire.emit_kill(5, { killerLifeId = 10, killStreak = 5, becameRedName = true })
    fxAltExpire.at(0.11)
    fxAltExpire.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    assert.are.equal(1, #new_2d_sound_units(fxAltExpire.units, 1), "条件红名附着待播 M5 时不得额外起播")
    fxAltExpire.at(0.50)
    fxAltExpire.emit_events({ { type = "player_respawn", userId = "local", lifeId = 11, mode = "free" } })
    fxAltExpire.at(0.80)
    local beforeAltE = #fxAltExpire.units + 1
    sAltExpire._raw.Ended:Fire()
    fxAltExpire.at(0.90)
    local altE = new_2d_sound_units(fxAltExpire.units, beforeAltE)
    assert.are.equal(1, #altE, "待播 M5 因跨生命被取消时，仅条件红名按原规则出队")
    assert.are.equal("official://audio/5793", altE[1]._raw.props.SoundId)
    fxAltExpire.at(2.01)
    altE[1]._raw.Ended:Fire()
    local beforeAltM5 = #fxAltExpire.units + 1
    fxAltExpire.at(2.12)
    fxAltExpire.emit_kill(5, { killStreak = 5, becameRedName = true })
    local altM5 = new_2d_sound_units(fxAltExpire.units, beforeAltM5)
    assert.are.equal(2, #altM5, "过期晋升的旧生命条件红名不得写入新生命 5793 去重历史")
    assert.are.equal("official://audio/7533", altM5[1]._raw.props.SoundId)
    assert.are.equal("official://audio/5793", altM5[2]._raw.props.SoundId)
    ClientInit.Destroy()

    -- 场景 E：旧生命待播 M5 附着的条件红名经阵亡取消晋升后跨重生，出队仍归旧生命
    local fxAltDeath = start_multi_kill_client()
    fxAltDeath.at(0.00)
    fxAltDeath.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "other" } })
    local sAltDeath = new_2d_sound_units(fxAltDeath.units, 1)[1]
    fxAltDeath.at(0.10)
    fxAltDeath.emit_kill(5, { killStreak = 5, becameRedName = true })
    fxAltDeath.at(0.11)
    fxAltDeath.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
    fxAltDeath.at(0.20)
    fxAltDeath.emit_events({ { type = "player_kill", killerId = "enemy", victimId = "local", x = 0.0, y = 2.0, z = 0.0 } })
    fxAltDeath.at(0.30)
    fxAltDeath.emit_events({ { type = "player_respawn", userId = "local", mode = "free" } })
    fxAltDeath.at(1.80)
    local beforeAltDeathE = #fxAltDeath.units + 1
    sAltDeath._raw.Ended:Fire()
    fxAltDeath.at(1.90)
    local altDeathE = new_2d_sound_units(fxAltDeath.units, beforeAltDeathE)
    assert.are.equal(1, #altDeathE)
    assert.are.equal("official://audio/5793", altDeathE[1]._raw.props.SoundId)
    fxAltDeath.at(2.01)
    altDeathE[1]._raw.Ended:Fire()
    local beforeAltDeathM5 = #fxAltDeath.units + 1
    fxAltDeath.at(2.12)
    fxAltDeath.emit_kill(5, { killStreak = 5, becameRedName = true })
    local altDeathM5 = new_2d_sound_units(fxAltDeath.units, beforeAltDeathM5)
    assert.are.equal(2, #altDeathM5, "阵亡取消晋升的旧生命条件红名不得写入新生命 5793 去重历史")
    assert.are.equal("official://audio/7533", altDeathM5[1]._raw.props.SoundId)
    assert.are.equal("official://audio/5793", altDeathM5[2]._raw.props.SoundId)
    ClientInit.Destroy()

    -- 场景 F（其他玩家对照）：非本地玩家红名降临不受本地重生生命周期影响，在播同玩家去重照旧
    local fxOther = start_multi_kill_client()
    fxOther.at(1.00)
    fxOther.emit_events({ { type = "red_name_enter", userId = "other", nickname = "Other", killStreak = 5 } })
    local otherE = new_2d_sound_units(fxOther.units, 1)[1]
    assert.are.equal("official://audio/5793", otherE._raw.props.SoundId)
    fxOther.at(1.01)
    fxOther.emit_events({ { type = "player_respawn", userId = "local", mode = "free" } })
    fxOther.at(1.05)
    local beforeOtherDup = #fxOther.units + 1
    fxOther.emit_events({ { type = "red_name_enter", userId = "other", nickname = "Other", killStreak = 5 } })
    assert.are.equal(0, #new_2d_sound_units(fxOther.units, beforeOtherDup), "其他玩家在播红名同玩家去重不因本地重生改变")
    fxOther.at(1.20)
    otherE._raw.Ended:Fire()
    fxOther.at(1.30)
    assert.are.equal(0, #new_2d_sound_units(fxOther.units, beforeOtherDup), "其他玩家在播红名同玩家去重不得在 gap 后补播重复项")
    ClientInit.Destroy()

    -- 场景 G：重生后待播多杀不得跨生命折叠：旧生命待播 M5 不得吞掉新生命 M4
    local fxCoalesce = start_multi_kill_client()
    fxCoalesce.at(0.00)
    fxCoalesce.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "other" } })
    local sCoalesce = new_2d_sound_units(fxCoalesce.units, 1)[1]
    fxCoalesce.at(0.10)
    fxCoalesce.emit_kill(5, { killStreak = 5, becameRedName = true })
    fxCoalesce.at(0.50)
    fxCoalesce.emit_events({ { type = "player_respawn", userId = "local", mode = "free" } })
    fxCoalesce.at(0.60)
    fxCoalesce.emit_kill(4, { killStreak = 4, becameRedName = true })
    fxCoalesce.at(1.80)
    local beforeCoalesce = #fxCoalesce.units + 1
    sCoalesce._raw.Ended:Fire()
    fxCoalesce.at(1.90)
    local coalesceOut = new_2d_sound_units(fxCoalesce.units, beforeCoalesce)
    assert.are.equal(1, #coalesceOut, "新生命多杀不得与旧生命待播多杀跨生命折叠")
    assert.are.equal("official://audio/7533", coalesceOut[1]._raw.props.SoundId)
    ClientInit.Destroy()
  end)

  it("特效批入口只分发协议允许的事件", function()
    local fx = FxPlayer.new(MemoryWorldFxAdapter.new())
    local accepted = {}
    fx:ingest_fx_batch({
      { type = "unknown_event" },
      { type = "loot_drop_spawn" },
    }, 1.0, function(ev)
      accepted[#accepted + 1] = ev.type
    end)
    assert.are.same({ "loot_drop_spawn" }, accepted)
    fx:destroy()
  end)

  it("FxPlayer 直接入口 ingest_fx_batch/ingest_hud_state 与 bootstrap 编排等价", function()
    local function sound_ids_2d(adapter)
      local ids = {}
      for _, unit in ipairs(adapter:get_created_sounds_2d()) do
        ids[#ids + 1] = unit.audioId
      end
      return ids
    end

    local function finish_batch_sounds(adapter, fxPlayer, enterUnit, enterTime, endTime)
      adapter:set_time(enterTime)
      fxPlayer:begin_frame(enterTime)
      enterUnit.Ended:Fire()
      adapter:set_time(endTime)
      fxPlayer:begin_frame(endTime)
      return sound_ids_2d(adapter)
    end

    -- 1. 已接受目标批次 [E, 受抑制 M5, M6] 直接入口同样输出 {5793, 7533}
    local adapter1 = MemoryWorldFxAdapter.new({
      start_time = 1.0,
      local_user_id = "local",
      local_pos = { x = 0.0, y = 2.0, z = 0.0 },
      local_char_attrs = {
        [Config.ATTRS.STATE] = Config.PLAYER_STATE.ALIVE,
        [Config.ATTRS.LIFE_ID] = 11,
      },
    })
    local fx1 = FxPlayer.new(adapter1)
    fx1:begin_frame(1.0)
    fx1:ingest_fx_batch({
      { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 },
      {
        type = "player_kill", killerId = "local", killerLifeId = 11, victimId = "v5", lifeId = 12,
        multiKillCount = 5, suppressMultiKillPresentation = true, killStreak = 5, becameRedName = true,
        x = 3, y = 2, z = 0,
      },
      {
        type = "player_kill", killerId = "local", killerLifeId = 11, victimId = "v6", lifeId = 14,
        multiKillCount = 6, suppressMultiKillPresentation = false, killStreak = 6, becameRedName = false,
        x = 4, y = 2, z = 0,
      },
    }, 1.0)
    local enter1 = adapter1:get_created_sounds_2d()[1]
    assert.is_not_nil(enter1)
    assert.are.equal("official://audio/5793", enter1.audioId)
    local ids1 = finish_batch_sounds(adapter1, fx1, enter1, 1.10, 1.20)
    assert.are.same({ "official://audio/5793", "official://audio/7533" }, ids1,
      "直接 ingest_fx_batch 对已接受目标批次须与 bootstrap 一样剥离同批晋升 M6 的 5793")
    fx1:destroy()

    -- 2. 目标被拒的旧目标批次仍保留有效本地来源的 5793 配对
    local adapter2 = MemoryWorldFxAdapter.new({
      start_time = 1.0,
      local_user_id = "local",
      local_pos = { x = 0.0, y = 2.0, z = 0.0 },
      local_char_attrs = {
        [Config.ATTRS.STATE] = Config.PLAYER_STATE.ALIVE,
        [Config.ATTRS.LIFE_ID] = 11,
      },
    })
    local fx2 = FxPlayer.new(adapter2)
    fx2:begin_frame(1.0)
    fx2:ingest_fx_batch({
      { type = "player_respawn", userId = "v5", lifeId = 21, serverTime = 1.0 },
    }, 1.0)
    local acceptedVictims = {}
    fx2:ingest_fx_batch({
      { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 },
      {
        type = "player_kill", killerId = "local", killerLifeId = 11, victimId = "v5", lifeId = 20,
        multiKillCount = 5, suppressMultiKillPresentation = true, killStreak = 5, becameRedName = true,
        serverTime = 1.02, x = 3, y = 2, z = 0,
      },
      {
        type = "player_kill", killerId = "local", killerLifeId = 11, victimId = "v6", lifeId = 30,
        multiKillCount = 6, suppressMultiKillPresentation = false, killStreak = 6, becameRedName = false,
        serverTime = 1.02, x = 4, y = 2, z = 0,
      },
    }, 1.02, function(ev)
      if ev.type == "player_kill" then
        acceptedVictims[#acceptedVictims + 1] = ev.victimId
      end
    end)
    assert.are.same({ "v6" }, acceptedVictims)
    local enter2 = adapter2:get_created_sounds_2d()[1]
    assert.is_not_nil(enter2)
    assert.are.equal("official://audio/5793", enter2.audioId)
    local ids2 = finish_batch_sounds(adapter2, fx2, enter2, 1.10, 1.20)
    assert.are.same({ "official://audio/5793", "official://audio/7533" }, ids2,
      "直接入口对被拒旧目标须只读保留有效本地来源的 5793 配对")
    fx2:destroy()

    -- 3. 无编号复活后迟到旧命受击/阵亡不得取消新待播 M2
    local adapter3 = MemoryWorldFxAdapter.new({
      start_time = 1.0,
      local_user_id = "local",
      local_pos = { x = 0.0, y = 2.0, z = 0.0 },
      local_char_attrs = {
        [Config.ATTRS.STATE] = Config.PLAYER_STATE.ALIVE,
        [Config.ATTRS.LIFE_ID] = 10,
      },
    })
    local fx3 = FxPlayer.new(adapter3)
    fx3:begin_frame(1.0)
    fx3:ingest_fx_batch({
      { type = "player_kill", killerId = "enemy", victimId = "local", lifeId = 10, serverTime = 1.00, x = 0, y = 2, z = 0 },
    }, 1.00)
    fx3:ingest_fx_batch({
      { type = "player_respawn", userId = "local", serverTime = 1.01 },
    }, 1.01)
    fx3:begin_frame(1.02)
    fx3:ingest_fx_batch({
      { type = "red_name_shutdown", killerId = "hunter", victimId = "other" },
    }, 1.02)
    fx3:begin_frame(1.05)
    fx3:ingest_fx_batch({
      { type = "player_kill", killerId = "local", victimId = "v2", multiKillCount = 2, x = 3, y = 2, z = 0 },
    }, 1.05)
    fx3:begin_frame(1.07)
    fx3:ingest_fx_batch({
      { type = "player_hit", attackerId = "enemy", victimId = "local", lifeId = 10, serverTime = 0.99, damage = 20, x = 0, y = 2, z = 0 },
      { type = "player_kill", killerId = "enemy", victimId = "local", lifeId = 10, serverTime = 0.99, x = 0, y = 2, z = 0 },
    }, 1.07)
    fx3:begin_frame(1.09)
    local room3 = adapter3:get_created_sounds_2d()[1]
    assert.are.equal("official://audio/5150", room3.audioId)
    local beforeM2 = #adapter3:get_created_sounds_2d() + 1
    room3.Ended:Fire()
    adapter3:set_time(1.20)
    fx3:begin_frame(1.20)
    local m2Played = false
    for i = beforeM2, #adapter3:get_created_sounds_2d() do
      if adapter3:get_created_sounds_2d()[i].audioId == "official://audio/7531" then
        m2Played = true
      end
    end
    assert.is_true(m2Played, "无编号复活后迟到旧命受击/阵亡不得取消新待播 M2")
    fx3:destroy()

    -- 4. 已接受的无编号 HUD 阵亡后，下一帧前迟到旧受击不得恢复待播 M2
    local adapter4 = MemoryWorldFxAdapter.new({
      start_time = 1.0,
      local_user_id = "local",
      local_pos = { x = 0.0, y = 2.0, z = 0.0 },
    })
    local fx4 = FxPlayer.new(adapter4)
    fx4:begin_frame(1.0)
    fx4:ingest_fx_batch({
      { type = "red_name_shutdown", killerId = "hunter", victimId = "other" },
    }, 1.0)
    fx4:begin_frame(1.05)
    fx4:ingest_fx_batch({
      { type = "player_kill", killerId = "local", victimId = "v2", multiKillCount = 2, x = 3, y = 2, z = 0 },
    }, 1.05)
    fx4:ingest_hud_state({
      kind = "hud_stats",
      state = Config.PLAYER_STATE.DEAD,
      serverTime = 1.08,
      health = 0,
      maxHealth = 100,
    }, 1.07, true)
    fx4:ingest_fx_batch({
      { type = "player_hit", attackerId = "enemy", victimId = "local", lifeId = 10, serverTime = 0.99, damage = 20, x = 0, y = 2, z = 0 },
    }, 1.07)
    fx4:begin_frame(1.09)
    local room4 = adapter4:get_created_sounds_2d()[1]
    assert.are.equal("official://audio/5150", room4.audioId)
    local beforeM2Four = #adapter4:get_created_sounds_2d() + 1
    room4.Ended:Fire()
    adapter4:set_time(1.20)
    fx4:begin_frame(1.20)
    local m2CountFour = 0
    for i = beforeM2Four, #adapter4:get_created_sounds_2d() do
      if adapter4:get_created_sounds_2d()[i].audioId == "official://audio/7531" then
        m2CountFour = m2CountFour + 1
      end
    end
    assert.are.equal(0, m2CountFour,
      "已接受无编号 HUD 阵亡后，下一帧前迟到旧受击不得恢复待播 M2")
    fx4:destroy()
  end)

  it("2D 不可用而受管 3D 与无句柄本地播放均可用时优先受管 3D 并保留高优即时抢占与淡出", function()
    -- 正例：failSound2d=true，3D 与 PlayLocalSound 均可用 -> 优先受管 3D，不选无句柄，且高优终结立即抢占并 60ms 淡出
    local fx = start_multi_kill_client({ failSound2d = true })
    fx.at(1.00)
    fx.emit_kill(5)
    local m5Units = new_sound_units(fx.units, 1)
    assert.are.equal(2, #m5Units, "2D 失败且 3D 可用时须优先走受管 3D 声道")
    assert.are.equal("3D", m5Units[1]._raw.props.SoundType)
    assert.are.equal("3D", m5Units[2]._raw.props.SoundType)
    assert.are.equal(0, #fx.localSounds, "受管 3D 成功时不得退选无句柄 PlayLocalSound")

    local beforeShutdown = #fx.units + 1
    fx.at(1.01)
    fx.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "other" } })
    local shutdownUnits = new_sound_units(fx.units, beforeShutdown)
    assert.are.equal(1, #shutdownUnits, "受管 3D 在播时高优全房终结须立即抢占")
    assert.are.equal("official://audio/5150", shutdownUnits[1]._raw.props.SoundId)
    assert.are.equal("3D", shutdownUnits[1]._raw.props.SoundType)
    assert.are.equal(0, #fx.localSounds, "高优终结在受管 3D 可用时同样不走无句柄")
    assert.are.equal(0, m5Units[1]._raw.stops, "抢占后旧受管 3D 声道须先进入淡出而非立即硬停")
    fx.at(1.04)
    assert.is_false(m5Units[1]._raw.destroyed)
    assert.is_true(m5Units[1]._raw.Volume < m5Units[1]._raw.props.Volume)
    fx.at(1.07)
    assert.is_true(m5Units[1]._raw.destroyed, "旧受管 3D 声道须在 60ms 淡出后停止销毁")
    assert.is_true(m5Units[2]._raw.destroyed)
    assert.are.equal(1, m5Units[1]._raw.stops)
    assert.is_false(shutdownUnits[1]._raw.destroyed)
    ClientInit.Destroy()

    -- 边界对照：本地位置缺失 + 2D 不可用 + 3D 与 PlayLocalSound 均可用时：
    -- 本地多杀不回退默认 3D 位置，退选无句柄本地播放且保持严禁并发与 Watchdog；全房终结待出队时走默认位置受管 3D
    local fxNoPos = start_multi_kill_client({
      failSound2d = true,
      getLocalPosition = function()
        return nil
      end,
    })
    fxNoPos.at(1.00)
    fxNoPos.emit_kill(2)
    assert.are.equal(0, #new_sound_units(fxNoPos.units, 1), "无本地位置时本地多杀不得回退默认 3D 位置")
    assert.are.equal(1, #fxNoPos.localSounds, "本地 3D 不可用时退选无句柄 PlayLocalSound")
    assert.are.equal("official://audio/7531", fxNoPos.localSounds[1].audioId)
    fxNoPos.at(2.00)
    fxNoPos.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "other" } })
    assert.are.equal(0, #new_sound_units(fxNoPos.units, 1), "无句柄降级在播期高优全房终结须等待 Watchdog 不得并发")
    assert.are.equal(1, #fxNoPos.localSounds)
    fxNoPos.at(4.42)
    assert.are.equal(0, #new_sound_units(fxNoPos.units, 1), "Watchdog 到期须先进入 GapTime")
    fxNoPos.at(4.52)
    local room3d = new_sound_units(fxNoPos.units, 1)
    assert.are.equal(1, #room3d, "GapTime 后全房终结优先走默认位置受管 3D")
    assert.are.equal("official://audio/5150", room3d[1]._raw.props.SoundId)
    assert.are.equal("3D", room3d[1]._raw.props.SoundType)
    assert.are.equal(1, #fxNoPos.localSounds)
    ClientInit.Destroy()
  end)
  it("2D 不可用时播报按本地位置走受管 3D 声道并保留同归于尽 5331+5150", function()
    local fx = start_multi_kill_client({ failSound2d = true })
    fx.at(1.0)
    fx.emit_kill(2)
    local fallback = new_sound_units(fx.units, 1)
    assert.are.equal(1, #fallback)
    assert.are.equal("official://audio/7531", fallback[1]._raw.props.SoundId)
    assert.are.equal("3D", fallback[1]._raw.props.SoundType)
    assert.are.equal(1, fallback[1]._raw.plays)
    assert.are.equal(0, #fx.localSounds)
    local pos = fallback[1]._raw.positions[1]
    assert.is_not_nil(pos)
    assert.is_near(0.0, pos.x, 1e-6)
    assert.is_near(2.0, pos.y, 1e-6)
    assert.is_near(0.0, pos.z, 1e-6)
    ClientInit.Destroy()

    local mutual = start_multi_kill_client({ failSound2d = true })
    mutual.at(2.0)
    mutual.emit_events({
      {
        type = "player_kill", killerId = "local", victimId = "red",
        isMutualKill = true, multiKillCount = 5, suppressMultiKillPresentation = true,
        x = 3.0, y = 2.0, z = 0.0,
      },
      { type = "red_name_shutdown", killerId = "local", victimId = "red" },
    })
    local sounds = new_sound_units(mutual.units, 1)
    assert.are.equal(2, #sounds)
    assert.are.equal("official://audio/5331", sounds[1]._raw.props.SoundId)
    assert.are.equal("3D", sounds[1]._raw.props.SoundType)
    assert.are.equal("official://audio/5150", sounds[2]._raw.props.SoundId)
    assert.are.equal("3D", sounds[2]._raw.props.SoundType)
    assert.are.equal(0, #mutual.localSounds)
    ClientInit.Destroy()

    -- 无句柄降级真实失败覆盖：2D 与 3D 均不可用且 PlayLocalSound 抛错时不虚构在播项，恢复后立即正常起播
    local failLocal = true
    local localSoundCalls = 0
    local fxHandlelessFail = start_multi_kill_client({
      failSound2d = true,
      failSound3d = true,
      onPlayLocalSound = function()
        localSoundCalls = localSoundCalls + 1
        if failLocal then
          error("simulated local sound failure")
        end
      end,
    })
    fxHandlelessFail.at(1.0)
    fxHandlelessFail.emit_kill(2)
    assert.are.equal(1, localSoundCalls, "2D/3D 均不可用时须实际调用无句柄 PlayLocalSound")
    assert.are.equal(0, #fxHandlelessFail.localSounds, "PlayLocalSound 抛错后不得记为无句柄降级成功")
    failLocal = false
    fxHandlelessFail.at(1.02)
    fxHandlelessFail.emit_kill(3)
    assert.are.equal(1, #fxHandlelessFail.localSounds, "无句柄降级失败不得虚构在播项，恢复后须立即可播")
    assert.are.equal("official://audio/7532", fxHandlelessFail.localSounds[1].audioId)
    ClientInit.Destroy()
  end)

  it("3D 回退声道与受管 2D 共享完成追踪：双声道正常结束经 GapTime 出队，无信号/未触发由 Watchdog 兜底", function()
    -- 场景 A：混合 M5 (2D 7533 + 3D 5793) @1.00，M6 待播 @1.05，双声道 @1.20 结束 -> GapTime @1.30 出队 M6（不拖到 Watchdog 过期）
    local fxSignal = start_multi_kill_client({
      onCreateSound2d = function(props)
        if props.SoundId == "official://audio/5793" then
          return false
        end
        return nil
      end,
      onPlayLocalSound = function(audioId)
        if audioId == "official://audio/5793" then
          error("simulated local sound failure")
        end
      end,
    })
    fxSignal.at(1.00)
    fxSignal.emit_kill(5)
    local mixed = new_sound_units(fxSignal.units, 1)
    assert.are.equal(2, #mixed)
    assert.are.equal("official://audio/7533", mixed[1]._raw.props.SoundId)
    assert.are.equal("2D", mixed[1]._raw.props.SoundType)
    assert.are.equal("official://audio/5793", mixed[2]._raw.props.SoundId)
    assert.are.equal("3D", mixed[2]._raw.props.SoundType)
    assert.are.equal(1, mixed[2]._raw.plays, "无返回值的 3D Play 仍视为起播成功")
    assert.are.equal(1, mixed[2]._raw.Ended:count(), "队列自建 3D 回退声道须在 Play 前绑定 Ended")
    assert.are.equal(1, mixed[2]._raw.Stopped:count(), "队列自建 3D 回退声道须在 Play 前绑定 Stopped")
    fxSignal.at(1.05)
    fxSignal.emit_kill(6)
    local beforeM6 = #fxSignal.units + 1
    fxSignal.at(1.20)
    mixed[1]._raw.Ended:Fire()
    mixed[1]._raw.Stopped:Fire()
    assert.is_false(mixed[1]._raw.destroyed, "仅 2D 结束且重复 Stopped 时不得提前销毁复合项")
    assert.is_false(mixed[2]._raw.destroyed)
    mixed[2]._raw.Stopped:Fire()
    assert.is_true(mixed[1]._raw.destroyed, "双声道均结束（3D 经 Stopped）后须立即结束在播项")
    assert.is_true(mixed[2]._raw.destroyed, "3D 回退声道 Stopped 后须一并销毁")
    assert.are.equal(0, mixed[2]._raw.stops, "正常 Stopped 结束不得强制 Stop")
    assert.are.equal(0, mixed[2]._raw.Ended:count())
    assert.are.equal(0, mixed[2]._raw.Stopped:count())
    fxSignal.at(1.29)
    assert.are.equal(0, #new_sound_units(fxSignal.units, beforeM6), "双声道结束后须遵守 GapTime")
    fxSignal.at(1.30)
    local m6Units = new_sound_units(fxSignal.units, beforeM6)
    assert.are.equal(2, #m6Units, "待播 M6 须在正常 GapTime(1.30) 出队而非因 Watchdog 过期")
    assert.are.equal("official://audio/7533", m6Units[1]._raw.props.SoundId)
    assert.are.equal("official://audio/5793", m6Units[2]._raw.props.SoundId)
    mixed[2]._raw.Ended:Fire()
    assert.is_false(m6Units[1]._raw.destroyed, "旧 3D 声道迟到 Ended 不得误结束当前 M6")
    assert.is_false(m6Units[2]._raw.destroyed)
    mixed[2]._raw.Stopped:Fire()
    assert.is_false(m6Units[1]._raw.destroyed, "旧 3D 声道重复/迟到 Stopped 不得误结束当前 M6")
    assert.is_false(m6Units[2]._raw.destroyed)
    ClientInit.Destroy()

    -- 场景 B：3D 信号存在但始终未触发 -> Watchdog @2.50 清理并断连，经 GapTime 出队待播项
    local fxSilent = start_multi_kill_client({
      onCreateSound2d = function(props)
        if props.SoundId == "official://audio/5793" then
          return false
        end
        return nil
      end,
      onPlayLocalSound = function(audioId)
        if audioId == "official://audio/5793" then
          error("simulated local sound failure")
        end
      end,
    })
    fxSilent.at(1.0)
    fxSilent.emit_kill(5)
    local all = new_sound_units(fxSilent.units, 1)
    assert.are.equal(2, #all)
    assert.are.equal(1, all[2]._raw.Ended:count())
    assert.are.equal(1, #new_2d_sound_units(fxSilent.units, 1))
    local beforePending = #fxSilent.units + 1
    fxSilent.at(1.20)
    all[1]._raw.Ended:Fire()
    assert.is_false(all[1]._raw.destroyed, "3D 回退声道未结束前不得提前销毁在播复合项")
    assert.is_false(all[2]._raw.destroyed)
    fxSilent.at(1.70)
    fxSilent.emit_kill(3)
    fxSilent.at(4.56)
    assert.is_false(all[2]._raw.destroyed)
    fxSilent.at(4.57)
    assert.is_true(all[1]._raw.destroyed)
    assert.is_true(all[2]._raw.destroyed)
    assert.are.equal(1, all[2]._raw.stops)
    assert.are.equal(0, all[2]._raw.Ended:count(), "Watchdog 清理后须断连 3D Ended")
    assert.are.equal(0, all[2]._raw.Stopped:count(), "Watchdog 清理后须断连 3D Stopped")
    assert.are.equal(0, #new_2d_sound_units(fxSilent.units, beforePending), "Watchdog 结束须经 GapTime")
    fxSilent.at(4.67)
    local nextUnits = new_2d_sound_units(fxSilent.units, beforePending)
    assert.are.equal(1, #nextUnits)
    assert.are.equal("official://audio/7532", nextUnits[1]._raw.props.SoundId)
    all[2]._raw.Ended:Fire()
    assert.is_false(nextUnits[1]._raw.destroyed, "Watchdog 清理后迟到 3D Ended 不得误结束新在播项")
    ClientInit.Destroy()

    -- 场景 C：3D 句柄无可用 Ended/Stopped 信号 -> 仍走 Watchdog 兜底并在 GapTime 后出队
    local fxNoSig = start_multi_kill_client({
      onCreateSound2d = function(props)
        if props.SoundId == "official://audio/5793" then
          return false
        end
        return nil
      end,
      onPlayLocalSound = function(audioId)
        if audioId == "official://audio/5793" then
          error("simulated local sound failure")
        end
      end,
      onCreateSound3d = function(props)
        if props.SoundId == "official://audio/5793" then
          return { noSignals = true }
        end
      end,
    })
    fxNoSig.at(1.0)
    fxNoSig.emit_kill(5)
    local noSigAll = new_sound_units(fxNoSig.units, 1)
    assert.are.equal(2, #noSigAll)
    assert.is_nil(noSigAll[2]._raw.Ended)
    local beforeNoSigPending = #fxNoSig.units + 1
    fxNoSig.at(1.20)
    noSigAll[1]._raw.Ended:Fire()
    assert.is_false(noSigAll[1]._raw.destroyed, "无信号 3D 句柄存在时不得在 2D Ended 后提前释放")
    assert.is_false(noSigAll[2]._raw.destroyed)
    fxNoSig.at(1.70)
    fxNoSig.emit_kill(3)
    fxNoSig.at(4.56)
    assert.is_false(noSigAll[2]._raw.destroyed)
    fxNoSig.at(4.57)
    assert.is_true(noSigAll[1]._raw.destroyed)
    assert.is_true(noSigAll[2]._raw.destroyed)
    assert.are.equal(1, noSigAll[2]._raw.stops)
    fxNoSig.at(4.67)
    local noSigNext = new_2d_sound_units(fxNoSig.units, beforeNoSigPending)
    assert.are.equal(1, #noSigNext)
    assert.are.equal("official://audio/7532", noSigNext[1]._raw.props.SoundId)
    ClientInit.Destroy()

    -- 场景 D：3D Play 同步触发 Ended 且起播成功 -> syncCompleted 正确抵消，2D 结束后立即可释放
    local fxSyncOk = start_multi_kill_client({
      onCreateSound2d = function(props)
        if props.SoundId == "official://audio/5793" then
          return false
        end
        return nil
      end,
      onPlayLocalSound = function(audioId)
        if audioId == "official://audio/5793" then
          return false
        end
      end,
      onCreateSound3d = function(props)
        if props.SoundId == "official://audio/5793" then
          return { syncEnd = true }
        end
      end,
    })
    fxSyncOk.at(1.00)
    fxSyncOk.emit_kill(5)
    local syncUnits = new_sound_units(fxSyncOk.units, 1)
    assert.are.equal(2, #syncUnits)
    assert.is_false(syncUnits[1]._raw.destroyed, "仅 3D 同步结束时 2D 主声道仍须保持在播")
    assert.are.equal(0, syncUnits[2]._raw.Ended:count(), "同步结束后 3D 信号须已断连")
    assert.are.equal(0, syncUnits[2]._raw.Stopped:count())
    fxSyncOk.at(1.05)
    fxSyncOk.emit_kill(3)
    local beforeSyncNext = #fxSyncOk.units + 1
    fxSyncOk.at(1.20)
    syncUnits[1]._raw.Ended:Fire()
    assert.is_true(syncUnits[1]._raw.destroyed, "3D 已同步结束，2D 结束须立即完成复合项")
    assert.is_true(syncUnits[2]._raw.destroyed)
    fxSyncOk.at(1.30)
    local syncNext = new_2d_sound_units(fxSyncOk.units, beforeSyncNext)
    assert.are.equal(1, #syncNext)
    assert.are.equal("official://audio/7532", syncNext[1]._raw.props.SoundId)
    ClientInit.Destroy()
  end)

  for _, failure in ipairs({
    { name = "返回 false", hook = { playReturnsFalse = true }, plays = 1 },
    { name = "抛错", hook = { playThrows = true }, plays = 1 },
    { name = "缺失", hook = { noPlay = true }, plays = 0 },
    { name = "同步触发 Stopped 后返回 false", hook = { syncStop = true, playReturnsFalse = true }, plays = 1 },
    { name = "同步触发 Stopped 后抛错", hook = { syncStop = true, playThrows = true }, plays = 1 },
  }) do
    it("3D Play " .. failure.name .. " 时立即清理失败的 5793，且不抑制后续匹配红名", function()
      local fail5793 = true
      local fx = start_multi_kill_client({
        onCreateSound2d = function(props)
          if fail5793 and props.SoundId == "official://audio/5793" then
            return false
          end
        end,
        onPlayLocalSound = function(audioId)
          if fail5793 and audioId == "official://audio/5793" then
            return false
          end
        end,
        onCreateSound3d = function(props)
          if fail5793 and props.SoundId == "official://audio/5793" then
            return failure.hook
          end
        end,
      })
      fx.at(1.00)
      fx.emit_kill(5, { killStreak = 5, becameRedName = true })
      local sounds = new_sound_units(fx.units, 1)
      assert.are.equal(2, #sounds)
      local primary, failed = sounds[1]._raw, sounds[2]._raw
      assert.are.equal("official://audio/7533", primary.props.SoundId)
      assert.are.equal("2D", primary.props.SoundType)
      assert.are.equal("official://audio/5793", failed.props.SoundId)
      assert.are.equal("3D", failed.props.SoundType)
      assert.are.equal(failure.plays, failed.plays)
      local immediateDestroys = failed.destroys
      assert.are.equal(0, failed.Ended:count(), "失败 3D 声道须立即断连 Ended")
      assert.are.equal(0, failed.Stopped:count(), "失败 3D 声道须立即断连 Stopped")
      assert.is_false(primary.destroyed, "3D 同步失败回调不得误抵消主 2D 声道计数")

      fx.at(1.20)
      primary.Ended:Fire()
      local completedOnEnded = primary.destroyed
      fail5793 = false
      local beforeEnter = #fx.units + 1
      fx.at(1.30)
      fx.emit_events({ { type = "red_name_enter", userId = "local", nickname = "Local", killStreak = 5 } })
      local recovery = new_2d_sound_units(fx.units, beforeEnter)
      assert.are.equal(1, #recovery, "未起播的 5793 不得抑制后续匹配红名")
      assert.are.equal("official://audio/5793", recovery[1]._raw.props.SoundId)
      assert.are.equal(1, recovery[1]._raw.plays)
      assert.is_true(completedOnEnded, "主声道 Ended 后不应等待失败声道的 Watchdog")
      assert.are.equal(1, immediateDestroys, "起播失败必须立即销毁新建的 3D SoundUnit")
      ClientInit.Destroy()
      assert.are.equal(1, failed.destroys, "失败声道不得再次被队列清理")
    end)
  end

  it("3D 回退声道可被高优抢占线性淡出，过期回调不误推进且 Destroy 清理无信号泄漏", function()
    local fx = start_multi_kill_client({
      failSound2d = true,
    })
    fx.at(1.0)
    fx.emit_kill(2)
    local first = new_sound_units(fx.units, 1)[1]
    assert.are.equal("3D", first._raw.props.SoundType)
    assert.are.equal(1, first._raw.Ended:count())
    assert.are.equal(1, first._raw.Stopped:count())
    local beforeEnter = #fx.units + 1
    fx.at(1.1)
    fx.emit_events({ { type = "red_name_enter", userId = "other", nickname = "Other", killStreak = 5 } })
    local enter = new_sound_units(fx.units, beforeEnter)
    assert.are.equal(1, #enter)
    assert.are.equal("official://audio/5793", enter[1]._raw.props.SoundId)
    assert.are.equal("3D", enter[1]._raw.props.SoundType)
    assert.are.equal(1, enter[1]._raw.Ended:count())
    assert.are.equal(1, enter[1]._raw.Stopped:count())
    assert.are.equal(0, first._raw.stops, "抢占后 3D 回退声道须先淡出，不得立即 Stop")
    assert.are.equal(1, first._raw.Ended:count(), "淡出期间旧 3D 信号仍连接，以验证旧 token 被忽略")
    first._raw.Ended:Fire()
    assert.is_false(enter[1]._raw.destroyed, "淡出旧 3D 声道的过期回调不得误结束当前红名")
    assert.are.equal(0, first._raw.Ended:count())
    assert.are.equal(0, first._raw.Stopped:count())
    fx.at(1.13)
    assert.is_near(50, first._raw.Volume, 1e-6)
    fx.at(1.16)
    assert.is_near(0, first._raw.Volume, 1e-6)
    assert.are.equal(1, first._raw.stops)
    assert.is_true(first._raw.destroyed)
    assert.is_false(enter[1]._raw.destroyed)
    ClientInit.Destroy()
    assert.is_true(enter[1]._raw.destroyed)
    assert.are.equal(1, enter[1]._raw.stops)
    assert.are.equal(0, enter[1]._raw.Ended:count())
    assert.are.equal(0, enter[1]._raw.Stopped:count())
  end)

  it("3D 回退为 nil 或抛错时按既有失败语义不虚构在播项，恢复后正常起播", function()
    local block3d = true
    local fx = start_multi_kill_client({
      failSound2d = true,
      onPlayLocalSound = function()
        error("simulated local sound failure")
      end,
      onCreateSound3d = function()
        if block3d then
          error("simulated 3d create failure")
        end
        return nil
      end,
    })
    fx.at(1.0)
    fx.emit_kill(2)
    assert.are.equal(0, #new_sound_units(fx.units, 1))
    block3d = false
    fx.at(1.1)
    fx.emit_kill(2)
    local recovered = new_sound_units(fx.units, 1)
    assert.are.equal(1, #recovered)
    assert.are.equal("official://audio/7531", recovered[1]._raw.props.SoundId)
    assert.are.equal("3D", recovered[1]._raw.props.SoundType)
    ClientInit.Destroy()

    local opts = {
      failSound2d = true,
      failSound3d = true,
      onPlayLocalSound = function()
        error("simulated local sound failure")
      end,
    }
    local nil3d = start_multi_kill_client(opts)
    nil3d.at(1.0)
    nil3d.emit_kill(2)
    assert.are.equal(0, #new_sound_units(nil3d.units, 1))
    opts.failSound3d = false
    nil3d.at(1.1)
    nil3d.emit_kill(2)
    local nilRecovered = new_sound_units(nil3d.units, 1)
    assert.are.equal(1, #nilRecovered)
    assert.are.equal("official://audio/7531", nilRecovered[1]._raw.props.SoundId)
    assert.are.equal("3D", nilRecovered[1]._raw.props.SoundType)
    ClientInit.Destroy()
  end)

  it("新建 3D 定位设置遇 SetPosition 查询抛错或 Vector3 构造抛错时保持托管归属且不泄漏句柄", function()
    -- 场景 A：SetPosition 代理查询抛错但 Play 正常 -> 保留可选定位语义，完成起播并由队列/Destroy 正常回收
    local fxLookupOk = start_multi_kill_client({
      failSound2d = true,
      onCreateSound3d = function()
        return { setPositionLookupThrows = true }
      end,
    })
    fxLookupOk.at(1.0)
    fxLookupOk.emit_kill(2)
    local unitsA = new_sound_units(fxLookupOk.units, 1)
    assert.are.equal(1, #unitsA)
    assert.are.equal(1, unitsA[1]._raw.plays, "SetPosition 查询抛错后须继续完成受管 3D 起播")
    assert.are.equal(1, unitsA[1]._raw.Ended:count())
    assert.are.equal(1, unitsA[1]._raw.Stopped:count())
    unitsA[1]._raw.Ended:Fire()
    assert.is_true(unitsA[1]._raw.destroyed)
    assert.are.equal(1, unitsA[1]._raw.destroys)
    ClientInit.Destroy()
    assert.are.equal(1, unitsA[1]._raw.destroys)

    -- 场景 B：SetPosition 查询抛错且 Play 失败 -> 立即单次销毁，不得泄漏到 reset 之后
    local fxLookupFail = start_multi_kill_client({
      failSound2d = true,
      onPlayLocalSound = function()
        return false
      end,
      onCreateSound3d = function()
        return { setPositionLookupThrows = true, playReturnsFalse = true }
      end,
    })
    fxLookupFail.at(1.0)
    fxLookupFail.emit_kill(2)
    local unitsB = new_sound_units(fxLookupFail.units, 1)
    assert.are.equal(1, #unitsB)
    assert.is_true(unitsB[1]._raw.destroyed, "SetPosition 查询抛错且 Play 失败时须立即销毁新建 3D 句柄")
    assert.are.equal(1, unitsB[1]._raw.destroys)
    assert.are.equal(0, unitsB[1]._raw.Ended:count())
    ClientInit.Destroy()
    assert.are.equal(1, unitsB[1]._raw.destroys)

    -- 场景 C：新建 3D 定位阶段 Vector3.New 抛错 -> 不得提前抛出导致未归属句柄泄漏，Destroy 完整清理
    local failNextVec3 = false
    local fxVecThrow = start_multi_kill_client({
      failSound2d = true,
      onCreateSound3d = function()
        failNextVec3 = true
        return nil
      end,
      onVec3New = function()
        if failNextVec3 then
          failNextVec3 = false
          error("simulated Vector3.New failure")
        end
      end,
    })
    fxVecThrow.at(1.0)
    fxVecThrow.emit_kill(2)
    local unitsC = new_sound_units(fxVecThrow.units, 1)
    assert.are.equal(1, #unitsC)
    assert.are.equal(1, unitsC[1]._raw.plays, "Vector3.New 抛错后须保留可选定位语义并完成受管 3D 起播")
    assert.are.equal(1, unitsC[1]._raw.Ended:count())
    ClientInit.Destroy()
    assert.is_true(unitsC[1]._raw.destroyed, "ClientInit.Destroy 须清理受管 3D 句柄且无泄漏")
    assert.are.equal(1, unitsC[1]._raw.destroys)
    assert.are.equal(0, unitsC[1]._raw.Ended:count())
  end)

  it("本地位置不可用时仅全房红名/终结回退默认 3D 位置并托管完成，有位置时使用实际位置且不扩展到本地多杀", function()
    -- 场景 A：GetPosition 返回 nil + 2D 不可用 + PlayLocalSound 抛错（对齐 83fa144 基线）
    -- red_name_enter 与 red_name_shutdown 回退默认位置 (0, SPAWN_DEFAULT_Y, 0)，本地多杀不回退
    local fxMissing = start_multi_kill_client({
      failSound2d = true,
      getLocalPosition = function()
        return nil
      end,
      onPlayLocalSound = function()
        error("simulated local sound failure")
      end,
    })
    fxMissing.at(1.00)
    fxMissing.emit_kill(2)
    assert.are.equal(0, #new_sound_units(fxMissing.units, 1), "本地位置不可用时本地多杀不得回退默认 3D 位置")

    fxMissing.at(1.10)
    fxMissing.emit_events({ { type = "red_name_enter", userId = "other", nickname = "Other", killStreak = 5 } })
    local enterUnits = new_sound_units(fxMissing.units, 1)
    assert.are.equal(1, #enterUnits, "本地位置不可用时全房红名须回退默认 3D 位置播放")
    assert.are.equal("official://audio/5793", enterUnits[1]._raw.props.SoundId)
    assert.are.equal("3D", enterUnits[1]._raw.props.SoundType)
    assert.are.equal(1, enterUnits[1]._raw.plays)
    assert.are.equal(1, enterUnits[1]._raw.Ended:count())
    local enterPos = enterUnits[1]._raw.positions[1]
    assert.is_not_nil(enterPos)
    assert.is_near(0.0, enterPos.x, 1e-6)
    assert.is_near(Config.SPAWN_DEFAULT_Y, enterPos.y, 1e-6)
    assert.is_near(0.0, enterPos.z, 1e-6)
    fxMissing.at(1.20)
    enterUnits[1]._raw.Ended:Fire()
    assert.is_true(enterUnits[1]._raw.destroyed, "默认位置 3D 全房红名须由受管 Ended 信号正常收尾")

    local beforeShutdown = #fxMissing.units + 1
    fxMissing.at(1.30)
    fxMissing.emit_events({ { type = "red_name_shutdown", killerId = "hunter", victimId = "other" } })
    local shutdownUnits = new_sound_units(fxMissing.units, beforeShutdown)
    assert.are.equal(1, #shutdownUnits, "本地位置不可用时全房终结须回退默认 3D 位置播放")
    assert.are.equal("official://audio/5150", shutdownUnits[1]._raw.props.SoundId)
    assert.are.equal("3D", shutdownUnits[1]._raw.props.SoundType)
    assert.are.equal(1, shutdownUnits[1]._raw.plays)
    assert.are.equal(1, shutdownUnits[1]._raw.Ended:count())
    local shutdownPos = shutdownUnits[1]._raw.positions[1]
    assert.is_not_nil(shutdownPos)
    assert.is_near(0.0, shutdownPos.x, 1e-6)
    assert.is_near(Config.SPAWN_DEFAULT_Y, shutdownPos.y, 1e-6)
    assert.is_near(0.0, shutdownPos.z, 1e-6)
    fxMissing.at(1.40)
    shutdownUnits[1]._raw.Ended:Fire()
    assert.is_true(shutdownUnits[1]._raw.destroyed)
    ClientInit.Destroy()

    -- 场景 B：2D 不可用且实际本地位置可用时，全房红名优先走受管 3D 并使用实际本地位置而非默认位置
    local fxActualPos = start_multi_kill_client({
      failSound2d = true,
      getLocalPosition = function()
        return make_vec3(7.0, 3.5, -5.0)
      end,
    })
    fxActualPos.at(1.00)
    fxActualPos.emit_events({ { type = "red_name_enter", userId = "other", nickname = "Other", killStreak = 5 } })
    local actualUnits = new_sound_units(fxActualPos.units, 1)
    assert.are.equal(1, #actualUnits)
    assert.are.equal("official://audio/5793", actualUnits[1]._raw.props.SoundId)
    assert.are.equal("3D", actualUnits[1]._raw.props.SoundType)
    local actualPos = actualUnits[1]._raw.positions[1]
    assert.is_not_nil(actualPos)
    assert.is_near(7.0, actualPos.x, 1e-6)
    assert.is_near(3.5, actualPos.y, 1e-6)
    assert.is_near(-5.0, actualPos.z, 1e-6)
    ClientInit.Destroy()

    -- 场景 C（模拟代理，非引擎确认）：PlayLocalSound 方法查询本身抛错 + 2D 不可用 + 本地位置缺失，
    -- 同批全房 E→S 仍须各自回退默认位置 3D 声道，且整批 FX 不得中止。
    local proxyLookups = 0
    local throwingSoundService = setmetatable({}, {
      __index = function(_, key)
        if key == "PlayLocalSound" then
          proxyLookups = proxyLookups + 1
          error("simulated unavailable PlayLocalSound lookup")
        end
        return nil
      end,
    })
    local fxProxy = start_multi_kill_client({
      failSound2d = true,
      getLocalPosition = function()
        return nil
      end,
      soundService = throwingSoundService,
    })
    fxProxy.at(1.00)
    local beforeProxy = #fxProxy.units + 1
    fxProxy.emit_events({
      {
        type = "player_kill", killerId = "local", victimId = "v2",
        isMutualKill = false, multiKillCount = 2, suppressMultiKillPresentation = false,
        x = 3.0, y = 2.0, z = 0.0,
      },
      { type = "red_name_enter", userId = "other", nickname = "Other", killStreak = 5 },
      { type = "red_name_shutdown", killerId = "hunter", victimId = "other" },
    })
    assert.is_true(proxyLookups >= 1, "本地多杀在无本地位置回退无句柄时须真实触发 PlayLocalSound 查询保护")
    local proxyUnits = new_sound_units(fxProxy.units, beforeProxy)
    assert.are.equal(2, #proxyUnits, "PlayLocalSound 查询抛错不得中止同批全房 E→S，两条均须回退 3D")
    assert.are.equal("official://audio/5793", proxyUnits[1]._raw.props.SoundId)
    assert.are.equal("3D", proxyUnits[1]._raw.props.SoundType)
    assert.are.equal(1, proxyUnits[1]._raw.plays)
    assert.are.equal("official://audio/5150", proxyUnits[2]._raw.props.SoundId)
    assert.are.equal("3D", proxyUnits[2]._raw.props.SoundType)
    assert.are.equal(1, proxyUnits[2]._raw.plays)
    local proxyPos = proxyUnits[1]._raw.positions[1]
    assert.is_not_nil(proxyPos)
    assert.is_near(0.0, proxyPos.x, 1e-6)
    assert.is_near(Config.SPAWN_DEFAULT_Y, proxyPos.y, 1e-6)
    assert.is_near(0.0, proxyPos.z, 1e-6)
    ClientInit.Destroy()
  end)

  it("SE SoundService Play2D/Play3D 驱动连杀语音完整播完，避免 CreateUnit+Play 早退截断、旧 watchdog 强停与短 TTL 丢杀", function()
    local realDurations = {
      ["official://audio/7531"] = 2.88,
      ["official://audio/7532"] = 2.98,
      ["official://audio/7533"] = 2.98,
      ["official://audio/5793"] = 1.50,
      ["official://audio/5150"] = 3.50,
    }
    local isVoiceSlot = {
      ["official://audio/7531"] = true,
      ["official://audio/7532"] = true,
      ["official://audio/7533"] = true,
    }

    local function start_se_sound_client(hostOpts)
      local scheduledEnds = {}
      local currentNow = 0.0
      local play2dCalls = {}
      local play3dCalls = {}
      local spawnedUnits = {}

      local function build_se_sound_unit(soundId, soundType, volume, speed, duration, viaService)
        local raw = {
          unitType = "SoundUnit",
          props = {
            SoundId = soundId,
            SoundType = soundType,
            Volume = volume,
            Speed = speed,
            Duration = duration,
          },
          SoundId = soundId,
          Volume = volume,
          Speed = speed,
          Playing = viaService == true,
          viaService = viaService == true,
          plays = 0,
          stops = 0,
          destroys = 0,
          destroyed = false,
          fadeDistances = {},
          positions = {},
          events = {},
        }
        raw.Ended = make_countable_signal(raw.events, "Ended", false)
        raw.Stopped = make_countable_signal(raw.events, "Stopped", false)
        local unit = {
          Play = function()
            raw.plays = raw.plays + 1
            raw.Playing = true
            local endDelay = isVoiceSlot[soundId] and 0.019 or (realDurations[soundId] or 1.0)
            scheduledEnds[#scheduledEnds + 1] = { raw = raw, at = currentNow + endDelay }
          end,
          Stop = function()
            raw.stops = raw.stops + 1
            raw.Playing = false
          end,
          SetVolume = function(_, vol)
            raw.Volume = vol
          end,
          SetFadeDistance = function(_, dist)
            raw.fadeDistances[#raw.fadeDistances + 1] = dist
          end,
          SetPosition = function(_, pos)
            raw.positions[#raw.positions + 1] = pos
          end,
          Destroy = function()
            raw.destroys = raw.destroys + 1
            raw.destroyed = true
            raw.Playing = false
          end,
          _raw = raw,
        }
        setmetatable(unit, { __index = raw })
        if viaService then
          scheduledEnds[#scheduledEnds + 1] = {
            raw = raw,
            at = currentNow + (realDurations[soundId] or 1.0),
          }
        end
        spawnedUnits[#spawnedUnits + 1] = unit
        return unit
      end

      local soundService = {
        Play2D = function(_, soundId, volume, speed, forPlayer, forCamp, duration)
          play2dCalls[#play2dCalls + 1] = {
            soundId = soundId,
            volume = volume,
            speed = speed,
            forPlayer = forPlayer,
            forCamp = forCamp,
            duration = duration,
          }
          if hostOpts and hostOpts.failPlay2D then
            return nil
          end
          return build_se_sound_unit(soundId, "2D", volume, speed, duration, true)
        end,
        Play3D = function(_, soundId, pos, duration, volume, speed, forPlayer)
          play3dCalls[#play3dCalls + 1] = {
            soundId = soundId,
            pos = pos,
            duration = duration,
            volume = volume,
            speed = speed,
            forPlayer = forPlayer,
          }
          if hostOpts and hostOpts.failPlay3D then
            return nil
          end
          local unit = build_se_sound_unit(soundId, "3D", volume, speed, duration, true)
          unit._raw.positions[#unit._raw.positions + 1] = pos
          return unit
        end,
        PlayLocalSound = function()
          return false
        end,
      }

      local fx = start_multi_kill_client({
        soundService = soundService,
      })

      local baseAt = fx.at
      local function step_to(t)
        currentNow = t
        baseAt(t)
        local firedAny = false
        for i = 1, #scheduledEnds do
          local item = scheduledEnds[i]
          if not item.fired and t + 1e-9 >= item.at then
            item.fired = true
            if not item.raw.destroyed and item.raw.stops == 0 then
              firedAny = true
              item.raw.Ended:Fire()
            end
          end
        end
        if firedAny then
          baseAt(t)
        end
      end

      return {
        fx = fx,
        step_to = step_to,
        play2dCalls = play2dCalls,
        play3dCalls = play3dCalls,
        spawnedUnits = spawnedUnits,
      }
    end

    local host = start_se_sound_client()
    host.step_to(1.00)
    host.fx.emit_kill(2)
    assert.are.equal(1, #host.play2dCalls, "SE 宿主存在 SoundService:Play2D 时 2D 播报须走 Play2D 而非 CreateUnit+Play")
    assert.are.equal("official://audio/7531", host.play2dCalls[1].soundId)
    assert.are.equal(false, host.play2dCalls[1].forPlayer)
    assert.are.equal(false, host.play2dCalls[1].forCamp)
    assert.are.equal(-1.0, host.play2dCalls[1].duration)
    local u2 = host.spawnedUnits[1]
    assert.are.equal(0, u2._raw.plays, "Play2D 返回的已起播句柄不得再次调用 Play()")

    host.step_to(1.02)
    assert.is_false(u2._raw.destroyed, "双杀语音不得在 19ms 提前完结销毁")
    assert.are.equal(0, u2._raw.stops)

    host.step_to(1.10)
    host.fx.emit_kill(3)
    assert.are.equal(1, #host.play2dCalls, "双杀在播期间三杀须进入待播而非并发叠播")

    host.step_to(2.55)
    assert.is_false(u2._raw.destroyed, "双杀语音自然播完前不得被旧 1.50s watchdog 强停")
    assert.are.equal(0, u2._raw.stops)

    host.step_to(3.88)
    assert.is_true(u2._raw.destroyed, "双杀语音在 2.88s 自然 Ended 后须正常回收")
    assert.are.equal(0, u2._raw.stops)

    host.step_to(3.98)
    assert.are.equal(2, #host.play2dCalls, "待播三杀不得在双杀完整播完+gap 前因旧 1.7s TTL 过期丢失")
    assert.are.equal("official://audio/7532", host.play2dCalls[2].soundId)
    local u3 = host.spawnedUnits[2]
    host.step_to(6.95)
    assert.is_false(u3._raw.destroyed)
    assert.are.equal(0, u3._raw.stops)
    host.step_to(6.96)
    assert.is_true(u3._raw.destroyed)
    assert.are.equal(0, u3._raw.stops)

    host.step_to(8.00)
    host.fx.emit_kill(5)
    assert.are.equal(4, #host.play2dCalls)
    local u5Voice = host.spawnedUnits[3]
    local u5Sfx = host.spawnedUnits[4]
    assert.are.equal("official://audio/7533", u5Voice._raw.SoundId)
    assert.are.equal("official://audio/5793", u5Sfx._raw.SoundId)
    host.step_to(9.50)
    assert.is_false(u5Voice._raw.destroyed, "副音效 5793 先结束时主语音 7533 仍须继续播放")
    host.step_to(10.10)
    assert.is_false(u5Voice._raw.destroyed, "五杀主语音 7533 不得被旧 2.03s watchdog 强停")
    assert.are.equal(0, u5Voice._raw.stops)
    host.step_to(10.98)
    assert.is_true(u5Voice._raw.destroyed)
    assert.are.equal(0, u5Voice._raw.stops)
    ClientInit.Destroy()

    local host3d = start_se_sound_client({ failPlay2D = true })
    host3d.step_to(1.00)
    host3d.fx.emit_kill(2)
    assert.are.equal(1, #host3d.play2dCalls)
    assert.are.equal(1, #host3d.play3dCalls, "Play2D 失败回退受管 3D 时须走 SoundService:Play3D 而非 CreateUnit+Play")
    assert.are.equal("official://audio/7531", host3d.play3dCalls[1].soundId)
    assert.are.equal(-1.0, host3d.play3dCalls[1].duration)
    assert.are.equal(false, host3d.play3dCalls[1].forPlayer)
    local u3d = host3d.spawnedUnits[1]
    assert.are.equal(0, u3d._raw.plays)
    assert.are.equal(VisualAssets.FX_LIMITS.VIEW_DISTANCE, u3d._raw.fadeDistances[1])
    host3d.step_to(2.55)
    assert.is_false(u3d._raw.destroyed)
    assert.are.equal(0, u3d._raw.stops)
    host3d.step_to(3.88)
    assert.is_true(u3d._raw.destroyed)
    assert.are.equal(0, u3d._raw.stops)
    ClientInit.Destroy()
  end)

end)
