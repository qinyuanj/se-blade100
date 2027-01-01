local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
local Protocol = require("common.protocol.api").Protocol
local ClientInit = require("client.app.api").Bootstrap
local FakeHost = require("tests.support.fake_host")
local CombatTestHelpers = require("tests.support.combat_test_helpers")
local Runtime = require("server.app.api").Runtime
local spoke = require("common.packages.spoke.api")

local function make_countable_signal()
  local listeners = {}
  local sig = {}
  function sig:Connect(fn)
    local entry = { fn = fn, active = true }
    listeners[#listeners + 1] = entry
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

local function make_env(opts)
  opts = opts or {}
  local serverTime = opts.startTime or 100.0
  local stateSignal = make_countable_signal()
  local fxSignal = make_countable_signal()
  local frameSignal = make_countable_signal()
  local inputSignal = make_countable_signal()
  local byName = {}
  local tips = {}
  local sounds = {}
  local soundUnits = {}
  local sceneNodes = {}
  local attrSignals = {}
  local playerList = {}

  local function make_node(className, name, props)
    local raw = {
      ClassName = className,
      Name = name or className,
      Visible = true,
      TouchEnabled = false,
      children = {},
      removed = false,
      released = false,
      destroyed = false,
      OnClicked = make_countable_signal(),
      OnTouchBegan = make_countable_signal(),
      OnTouchEnded = make_countable_signal(),
    }
    for k, v in pairs(props or {}) do
      raw[k] = v
    end
    local node = {}
    function node:FindFirstChild(targetName, recursive)
      for _, ch in ipairs(raw.children) do
        if ch.Name == targetName then return ch end
        if recursive then
          local found = ch:FindFirstChild(targetName, true)
          if found then return found end
        end
      end
      return nil
    end
    function node:AddChild(child)
      raw.children[#raw.children + 1] = child
      child.Parent = node
      return child
    end
    function node:RemoveFromParent() raw.removed = true end
    function node:Release() raw.released = true end
    function node:Destroy() raw.destroyed = true end
    function node:PlayAnimation() end
    function node:StopAnimation() end
    return setmetatable(node, {
      __index = function(_, k) return raw[k] end,
      __newindex = function(_, k, v) raw[k] = v end,
    })
  end

  local rootNode = make_node("EUILayout", "Root", { Visible = true })

  local attrs = {
    B_State = Config.PLAYER_STATE.ALIVE,
    B_AnchorTime = 100.0,
    B_AnchorTheta = 0.0,
    B_Omega = math.rad(120),
    B_Count = 4,
    B_Len = 4.0,
    B_Level = 3,
    B_Mask = 15,
    B_InvulnerableEnd = 0.0,
    B_StunEnd = 0.0,
    B_SlowEnd = 0.0,
    B_ReforgeEnd = 0.0,
    B_IsLeader = false,
  }
  local localChar = {
    Name = "Player_p1",
    Parent = true,
    pos = { x = 0.0, y = 2.0, z = 0.0 },
    Controller = {
      DisplayDistanceType = 1,
      HPBarShowMode = 2,
    },
    GetPosition = function(self) return self.pos end,
    GetAttribute = function(_, k) return attrs[k] end,
    GetAttributeChangedSignal = function(_, key)
      local signal = make_countable_signal()
      attrSignals[key] = signal
      return signal
    end,
    EnableFresnelEffect = function() end,
  }

  local localPlayer = {
    UserId = opts.localUserId,
    Character = localChar,
    PlayerGui = {
      ScreenGui = {
        ShowTips = function(_, msg, dur)
          tips[#tips + 1] = { msg = msg, dur = dur }
        end,
      },
      EuiManager = {
        GetRootNode = function() return rootNode end,
        GetDeviceResolution = function() return { x = 1920, y = 1080 } end,
      },
    },
  }
  if opts.localUserId == nil and not opts.allowNilLocalUserId then
    localPlayer.UserId = "p1"
  end
  playerList[1] = localPlayer

  local services = {
    World = {
      ChildAdded = make_countable_signal(),
      ChildRemoved = make_countable_signal(),
      GetServerTime = function() return serverTime end,
      FindFirstChild = function() return nil end,
      GetChildren = function() return {} end,
      CreateUnit = function(_, className, desc)
        if className == "RenderUnit" then
          return { ModelVisible = false, Scale = nil, PivotTo = function() end }
        end
        local n = make_node(className, desc and desc.Name or className, desc)
        if className == "SoundUnit" then
          n.Ended = make_countable_signal()
          n.Stopped = make_countable_signal()
          n.plays = 0
          n.stops = 0
          n.volumeHistory = { desc and desc.Volume or nil }
          n.Play = function() n.plays = n.plays + 1 end
          n.Stop = function()
            n.stops = n.stops + 1
            n.Stopped:Fire()
          end
          n.SetVolume = function(_, volume)
            n.Volume = volume
            n.volumeHistory[#n.volumeHistory + 1] = volume
          end
          soundUnits[#soundUnits + 1] = n
        end
        if desc and desc.Parent and desc.Parent.children then
          desc.Parent.children[#desc.Parent.children + 1] = n
        end
        if n.Name then byName[n.Name] = n end
        return n
      end,
    },
    Players = {
      LocalPlayer = localPlayer,
      PlayerRemoving = make_countable_signal(),
      GetPlayers = function() return playerList end,
      GetPlayerByUserId = function(_, uid)
        return uid == localPlayer.UserId and localPlayer or nil
      end,
    },
    SceneGui = {
      CreateSceneNodeAttachUnit = function(_, unit, socket, offset, inheritVisible, nodeInfo)
        local node = make_node("EUISceneNode", "RedNameBadge", nodeInfo)
        node.Position = offset
        sceneNodes[#sceneNodes + 1] = {
          node = node,
          unit = unit,
          socket = socket,
          offset = offset,
          inheritVisible = inheritVisible,
          nodeInfo = nodeInfo,
        }
        return node
      end,
    },
    CameraService = {
      ViewportSize = { x = 1920, y = 1080 },
      WorldToScreenPoint = function() return { x = 960, y = 540, z = 10 }, true end,
    },
    StarterGui = { SetCoreGuiEnabled = function() end },
    UserInputService = { InputBegan = inputSignal },
    SoundService = {
      PlayLocalSound = function(_, audioId, volume, speed)
        sounds[#sounds + 1] = { audioId = audioId, volume = volume, speed = speed }
      end,
    },
    RunService = {
      FrameUpdate = frameSignal,
      IsStudio = function() return opts.isStudio == true end,
    },
  }

  local env = {
    Enums = {
      CoreGuiType = { RollButton = 1, RushButton = 2, LiftButton = 3, BattleButton = 4 },
      KeyCode = { E = "E", G = "G" },
      TextFontType = { YUANTI_BOLD = "YUANTI_BOLD", HKXZYT_W9_GB = "HKXZYT_W9_GB" },
      EUITextHorizontalAlignment = { Left = "Left", Center = "Center", Right = "Right" },
      EUITextVerticalAlignment = { Top = "Top", Center = "Center", Bottom = "Bottom" },
      EUIProgressDirection = { Normal = "Normal", Reverse = "Reverse" },
      EUIScrollDirection = { Vertical = "Vertical" },
      EUIListviewGravity = { Left = "Left" },
      DisplayDistanceType = { None = 0, Viewer = 1, Subject = 2 },
      HpBarShowMode = { None = 0, Persistent = 1, NotFull = 2 },
    },
    Vector2 = { New = function(x, y) return { x = x, y = y } end },
    Vector4 = { New = function(t, b, l, r) return { x = t, y = b, z = l, w = r } end },
    Vector3 = { New = function(x, y, z) return { x = x, y = y, z = z } end },
    CFrame = {
      New = function(v) return { pos = v } end,
      LookAlong = function(pos, dir) return { pos = pos, dir = dir } end,
    },
    Color = { New = function(r, g, b, a) return { r = r, g = g, b = b, a = a } end },
    Color3 = { FromRGB = function(r, g, b) return { r = r, g = g, b = b } end },
    RemoteEvent = {
      New = function(name)
        if name == Config.EVENTS.STATE then return { OnClientEvent = stateSignal } end
        if name == Config.EVENTS.FX then return { OnClientEvent = fxSignal } end
        return { FireServer = function() end, OnClientEvent = make_countable_signal() }
      end,
    },
    game = { GetService = function(_, name) return services[name] end },
  }

  return {
    env = env,
    localPlayer = localPlayer,
    localChar = localChar,
    stateSignal = stateSignal,
    fxSignal = fxSignal,
    frameSignal = frameSignal,
    inputSignal = inputSignal,
    byName = byName,
    tips = tips,
    sounds = sounds,
    soundUnits = soundUnits,
    sceneNodes = sceneNodes,
    players = playerList,
    set_attr = function(key, value)
      attrs[key] = value
      if attrSignals[key] then
        attrSignals[key]:Fire(value)
      end
    end,
    set_time = function(t) serverTime = t end,
  }
end

local function kill_with_stationary_blade(host, runtime, killerId, victimIds)
  local killerSnap = runtime:get_player_snapshot(killerId)
  if killerSnap.isProtected then
    CombatTestHelpers.gm_reset_stats(runtime, killerId)
  end

  for _, victimId in ipairs(victimIds) do
    CombatTestHelpers.gm_reset_stats(runtime, victimId)
    CombatTestHelpers.damage_player_to(host, runtime, victimId, 10, { allowClash = true })
  end
  for _, victimId in ipairs(victimIds) do
    CombatTestHelpers.gm_break_all_blades(runtime, victimId)
  end

  local exclude = { [killerId] = true }
  for _, victimId in ipairs(victimIds) do
    exclude[victimId] = true
  end
  CombatTestHelpers.park_other_players(host, runtime, exclude)

  killerSnap = runtime:get_player_snapshot(killerId)
  local aliveSlot = CombatTestHelpers.find_alive_blade_slot(killerSnap)
  assert(aliveSlot ~= nil, "expected killer to have at least one alive blade")
  local anchor = CombatTestHelpers.get_anchor(host, killerId)
  local ang = Geometry.slot_angle(
    Geometry.base_angle(anchor, host.ports.clock.now() + Config.FIXED_DT * 0.5),
    aliveSlot,
    killerSnap.bladeCount
  )
  host:set_player_position(killerId, 0.0, 2.0, 30.0)
  for _, victimId in ipairs(victimIds) do
    host:set_player_position(victimId, 2.0 * math.cos(ang), 2.0, 30.0 + 2.0 * math.sin(ang))
  end

  host:tick_frames(runtime, 1, Config.FIXED_DT)
  return host:get_fx_batches()[#host:get_fx_batches()]
end

describe("client bootstrap modular panels spoke coordination & lifecycle", function()
  after_each(function()
    ClientInit.Destroy()
  end)

  it("传送符落地与续盾早于属性同步时，重击在所有通道统一阻断，到期后恢复", function()
    local fx = make_env({ startTime = 100.0 })
    local renderer = ClientInit.start({ env = fx.env, isStudio = false })
    fx.set_attr(Config.ATTRS.STATE, Config.PLAYER_STATE.ALIVE)
    fx.stateSignal:Fire({ kind = "hud_stats", state = Config.PLAYER_STATE.DEAD, health = 0, maxHealth = 100 })
    local function emit(event)
      fx.fxSignal:Fire({ events = { event } })
    end
    local hit = { type = "player_hit", victimId = "p1", attackerId = "p2", damage = 80, maxHealth = 100, x = 0, y = 2, z = 0 }
    local protectEnd = 100.0 + Config.TELEPORT_PROTECTED_DURATION
    emit({ type = "held_item_used", casterId = "p1", itemId = Config.HELD_ITEM.TELEPORT, serverTime = 100.0, protectedEnd = protectEnd })
    fx.set_time(100.1)
    local beforeHitSounds = #fx.sounds
    emit(hit)
    assert.are.equal(beforeHitSounds, #fx.sounds)
    assert.are.equal(0.0, renderer.hitstopEnd)
    assert.is_false(fx.byName.img_hitVignetteRight.Visible)

    fx.set_time(101.0)
    fx.set_attr(Config.ATTRS.INVULNERABLE_END, 101.04)
    emit({ type = "held_item_used", casterId = "p1", itemId = Config.HELD_ITEM.INVULNERABLE_SHIELD, serverTime = 101.0, invulnerableEnd = 102.0 })
    fx.set_time(101.02)
    emit(hit)
    fx.set_time(101.05)
    beforeHitSounds = #fx.sounds
    emit(hit)
    assert.are.equal(beforeHitSounds, #fx.sounds)
    assert.are.equal(0.0, renderer.hitstopEnd)
    assert.is_false(fx.byName.img_hitVignetteRight.Visible)

    fx.set_time(102.01)
    emit(hit)
    assert.is_true(#fx.sounds > beforeHitSounds)
    assert.is_true(renderer.hitstopEnd > 102.01)
    assert.is_true(fx.byName.img_hitVignetteRight.Visible)

    -- 已有 slow 且 B_ProtectedEnd 未复制时：传送符事件先到，帧内保护胶囊/场景生效且已有 slow 胶囊与跟随粒子均被压制而不改写真实计时，到期回到原本 slow，阵亡仍优先
    ClientInit.Destroy()
    local MemoryWorldFxAdapter = require("tests.support.memory_world_fx_adapter")
    local fx2 = make_env({ startTime = 200.0 })
    local slowAttrs = {
      B_State = Config.PLAYER_STATE.ALIVE,
      B_LifeId = 2,
      B_AnchorTime = 200.0,
      B_AnchorTheta = 0.0,
      B_Omega = 2.0,
      B_Count = 4,
      B_Len = 4.0,
      B_Level = 3,
      B_Mask = 15,
      B_ProtectedEnd = 0.0,
      B_SlowEnd = 205.0,
    }
    local adapter = MemoryWorldFxAdapter.new({
      start_time = 200.0,
      local_user_id = "p1",
      local_pos = { x = 0.0, y = 2.0, z = 0.0 },
      local_char_attrs = slowAttrs,
      snapshots = { { userId = "p1", x = 0.0, y = 2.0, z = 0.0, attrs = slowAttrs } },
    })
    local r2 = ClientInit.start({ env = fx2.env, isStudio = false, clientHost = adapter, fxHost = adapter })
    fx2.stateSignal:Fire({
      kind = "hud_stats",
      state = Config.PLAYER_STATE.ALIVE,
      lifeId = 2,
      serverTime = 200.0,
      health = 100,
      maxHealth = 100,
      slowRemain = 5.0,
      protectedRemain = 0.0,
    })
    fx2.fxSignal:Fire({ events = {
      { type = "control_applied", targetId = "p1", casterId = "p2", controlKind = "slow", lifeId = 2, serverTime = 200.0, x = 0, y = 2, z = 0 },
    } })
    local effects = adapter:get_created_effects()
    assert.are.equal(1, #effects)
    assert.is_true(effects[1].visible)
    assert.is_true(fx2.byName.panel_ctrlSlow.Visible)
    assert.is_false(fx2.byName.panel_ctrlProtected.Visible)

    -- 传送符保护到达（权威结束 200.2），B_ProtectedEnd 保持 0 未复制
    local tpEnd = 200.0 + Config.TELEPORT_PROTECTED_DURATION
    fx2.fxSignal:Fire({ events = {
      { type = "held_item_used", casterId = "p1", itemId = Config.HELD_ITEM.TELEPORT, lifeId = 2, serverTime = 200.0, protectedEnd = tpEnd },
    } })
    adapter:set_time(200.05)
    fx2.set_time(200.05)
    fx2.frameSignal:Fire()
    assert.are.equal("protected", r2.fresnelModes.p1)
    assert.is_true(fx2.byName.panel_ctrlProtected.Visible)
    assert.is_false(fx2.byName.panel_ctrlSlow.Visible)
    assert.is_false(effects[1].destroyed)
    assert.is_false(effects[1].visible)
    assert.are.equal(205.0, slowAttrs.B_SlowEnd)
    assert.is_true((r2.hud.signals.hudStats:now().slowRemain or 0) > 4.5)

    -- 到权威保护结束时间后回到原本 slow 胶囊、粒子可见与场景表现
    local afterTp = tpEnd + 0.05
    adapter:set_time(afterTp)
    fx2.set_time(afterTp)
    fx2.frameSignal:Fire()
    assert.are.equal("slow", r2.fresnelModes.p1)
    assert.is_false(fx2.byName.panel_ctrlProtected.Visible)
    assert.is_true(fx2.byName.panel_ctrlSlow.Visible)
    assert.is_true(effects[1].visible)

    -- 阵亡优先：同生命权威阵亡立即隐藏保护/减速胶囊并净化粒子
    fx2.fxSignal:Fire({ events = {
      { type = "held_item_used", casterId = "p1", itemId = Config.HELD_ITEM.TELEPORT, lifeId = 2, serverTime = afterTp, protectedEnd = afterTp + 0.5 },
      { type = "player_kill", victimId = "p1", killerId = "p2", lifeId = 2, serverTime = afterTp + 0.01, x = 0, y = 2, z = 0 },
    } })
    adapter:set_time(afterTp + 0.02)
    fx2.set_time(afterTp + 0.02)
    fx2.frameSignal:Fire()
    assert.is_true(effects[1].destroyed)
    assert.are.equal("none", r2.fresnelModes.p1)
    assert.is_false(fx2.byName.panel_ctrlProtected.Visible)
    assert.is_false(fx2.byName.panel_ctrlSlow.Visible)
    adapter.destroy()
  end)

  it("复活事件释放上次击杀门控，迟到的旧击杀不再阻断施法", function()
    local fx = make_env({ startTime = 100.0 })
    local castSounds = 0
    ClientInit.start({
      env = fx.env, isStudio = false,
      fxHost = {
        world = { get_local_user_id = function() return "p1" end },
        fx = { play_local_sound = function() castSounds = castSounds + 1 end },
      },
    })
    fx.set_attr(Config.ATTRS.STATE, Config.PLAYER_STATE.ALIVE)
    local kill = { type = "player_kill", victimId = "p1", killerId = "p2", lifeId = 1, serverTime = 100.0, x = 0, y = 2, z = 0 }
    fx.fxSignal:Fire({ events = { kill } })
    fx.set_attr(Config.ATTRS.STATE, Config.PLAYER_STATE.DEAD)
    fx.set_attr(Config.ATTRS.STATE, Config.PLAYER_STATE.ALIVE)
    fx.set_time(100.4)
    fx.fxSignal:Fire({ events = { { type = "player_respawn", userId = "p1", lifeId = 2, respawnCount = 1, serverTime = 100.4 }, kill } })
    local count = castSounds
    fx.fxSignal:Fire({ events = { { type = "held_item_used", casterId = "p1", itemId = Config.HELD_ITEM.FLASHBANG, lifeId = 2, serverTime = 100.4, x = 0, y = 2, z = 0 } } })
    assert.are.equal(count + 1, castSounds)
  end)

  it("房间单调 lifeId 跨入局/复活/重入与假人/Bot 生效：重入归零 respawnCount 不拒新事件，旧受击/受控/击杀被统一拒绝且不以标识覆盖 DEAD", function()
    local host = FakeHost.new({ start_time = 100.0, seed = 7701 })
    local runtime = Runtime.new(host.ports, { aiEnabled = true, targetPopulation = 3, maxBots = 1 })
    runtime:on_player_join("p1", "P1")
    runtime:on_player_join("p2", "P2")
    local life1 = runtime:get_player_snapshot("p1").lifeId
    local life2 = runtime:get_player_snapshot("p2").lifeId
    assert.is_true(life1 >= 1 and life2 > life1)

    local botUid = CombatTestHelpers.spawn_ai_bot(host, runtime)
    local botLife = runtime:get_player_snapshot(botUid).lifeId
    assert.is_true(botLife > life2)

    local dummyRes = runtime:on_gm_command("p1", { action = "spawn_dummy", preset = "normal" }, true)
    assert.is_true(dummyRes and dummyRes.ok)
    local dummyLife = nil
    for uid, _ in pairs(runtime.players) do
      if Config.is_dummy_user_id(uid) then
        dummyLife = runtime:get_player_snapshot(uid).lifeId
      end
    end
    assert.is_true(dummyLife ~= nil and dummyLife > botLife)

    local killBatch = kill_with_stationary_blade(host, runtime, "p2", { "p1" })
    local life1Hit, life1Kill = nil, nil
    for _, ev in ipairs(killBatch) do
      if ev.type == "player_hit" and ev.victimId == "p1" then
        life1Hit = ev
      elseif ev.type == "player_kill" and ev.victimId == "p1" then
        life1Kill = ev
      end
    end
    assert.is_not_nil(life1Hit)
    assert.is_not_nil(life1Kill)
    assert.are.equal(life1, life1Hit.lifeId)
    assert.are.equal(life1, life1Kill.lifeId)

    local batchBeforeRespawn = #host:get_fx_batches()
    host:tick_frames(runtime, math.ceil(Config.RESPAWN_BASE_SECONDS / Config.FIXED_DT) + 5, Config.FIXED_DT)
    local snapRespawn = runtime:get_player_snapshot("p1")
    assert.are.equal(1, snapRespawn.respawnCount)
    assert.is_true(snapRespawn.lifeId > dummyLife)
    local respawnEv = nil
    local batches = host:get_fx_batches()
    for i = batchBeforeRespawn + 1, #batches do
      for _, ev in ipairs(batches[i]) do
        if ev.type == "player_respawn" and ev.userId == "p1" then
          respawnEv = ev
        end
      end
    end
    assert.is_not_nil(respawnEv)
    assert.are.equal(snapRespawn.lifeId, respawnEv.lifeId)
    assert.are.equal(1, respawnEv.respawnCount)

    CombatTestHelpers.wait_immunity_end(host, runtime, { "p1", "p2" })
    host:set_player_position("p1", 0.0, 2.0, 0.0)
    host:set_player_position("p2", 4.0, 2.0, 0.0)
    CombatTestHelpers.gm_give_item(runtime, "p2", Config.HELD_ITEM.SNOWBALL)
    local batchBeforeCtrl = #host:get_fx_batches()
    runtime:on_intent("p2", { kind = Config.INTENT_KIND.USE_HELD_ITEM })
    local lifeRespawnCtrl = nil
    for i = batchBeforeCtrl + 1, #batches do
      for _, ev in ipairs(batches[i]) do
        if ev.type == "control_applied" and ev.targetId == "p1" then
          lifeRespawnCtrl = ev
        end
      end
    end
    assert.is_not_nil(lifeRespawnCtrl)
    assert.are.equal(snapRespawn.lifeId, lifeRespawnCtrl.lifeId)

    CombatTestHelpers.gm_give_item(runtime, "p1", Config.HELD_ITEM.INVULNERABLE_SHIELD)
    local batchBeforeCast = #host:get_fx_batches()
    runtime:on_intent("p1", { kind = Config.INTENT_KIND.USE_HELD_ITEM })
    local lifeRespawnCast = nil
    for i = batchBeforeCast + 1, #batches do
      for _, ev in ipairs(batches[i]) do
        if ev.type == "held_item_used" and ev.casterId == "p1" then
          lifeRespawnCast = ev
        end
      end
    end
    assert.is_not_nil(lifeRespawnCast)
    assert.are.equal(snapRespawn.lifeId, lifeRespawnCast.lifeId)

    runtime:on_player_leave("p1")
    runtime:on_player_join("p1", "P1")
    local rejoinSnap = runtime:get_player_snapshot("p1")
    assert.are.equal(0, rejoinSnap.respawnCount)
    assert.is_true(rejoinSnap.lifeId > snapRespawn.lifeId)
    assert.are.equal(rejoinSnap.lifeId, host:get_character("p1").attrs[Config.ATTRS.LIFE_ID])
    local latestHud = nil
    for _, msg in ipairs(host:get_ui_messages()) do
      if msg.target == "p1" and type(msg.payload) == "table" and msg.payload.kind == "hud_stats" then
        latestHud = msg.payload
      end
    end
    assert.is_not_nil(latestHud)
    assert.are.equal(rejoinSnap.lifeId, latestHud.lifeId)

    local tRejoin = host.ports.clock.now()
    local fx = make_env({ startTime = tRejoin })
    local renderer = ClientInit.start({ env = fx.env, isStudio = false })
    fx.fxSignal:Fire({ events = { respawnEv } })
    fx.set_attr(Config.ATTRS.STATE, Config.PLAYER_STATE.ALIVE)
    fx.set_attr(Config.ATTRS.LIFE_ID, rejoinSnap.lifeId)

    local soundsBefore = #fx.sounds
    fx.fxSignal:Fire({ events = {
      { type = "player_hit", victimId = "p1", attackerId = "p2", lifeId = life1, serverTime = tRejoin, damage = 80, maxHealth = 100, x = 0, y = 2, z = 0 },
      { type = "control_applied", targetId = "p1", casterId = "p2", controlKind = "slow", lifeId = snapRespawn.lifeId, serverTime = tRejoin, x = 0, y = 2, z = 0 },
      { type = "player_kill", victimId = "p1", killerId = "p2", lifeId = life1, serverTime = tRejoin, x = 0, y = 2, z = 0 },
    } })
    assert.are.equal(soundsBefore, #fx.sounds)
    assert.are.equal(0.0, renderer.hitstopEnd)
    assert.is_false(fx.byName.img_hitVignetteRight.Visible)

    fx.fxSignal:Fire({ events = {
      { type = "player_hit", victimId = "p1", attackerId = "p2", lifeId = rejoinSnap.lifeId, serverTime = tRejoin, damage = 80, maxHealth = 100, x = 0, y = 2, z = 0 },
    } })
    assert.is_true(#fx.sounds > soundsBefore)
    assert.is_true(renderer.hitstopEnd > tRejoin)
    assert.is_true(fx.byName.img_hitVignetteRight.Visible)

    fx.set_attr(Config.ATTRS.STATE, Config.PLAYER_STATE.DEAD)
    fx.set_attr(Config.ATTRS.LIFE_ID, rejoinSnap.lifeId + 1)
    fx.set_time(tRejoin + 1.0)
    local soundsDead = #fx.sounds
    local prevHitstop = renderer.hitstopEnd
    fx.fxSignal:Fire({ events = {
      { type = "player_hit", victimId = "p1", attackerId = "p2", lifeId = rejoinSnap.lifeId + 1, serverTime = tRejoin + 1.0, damage = 80, maxHealth = 100, x = 0, y = 2, z = 0 },
    } })
    assert.are.equal(soundsDead, #fx.sounds)
    assert.are.equal(prevHitstop, renderer.hitstopEnd)
  end)

  it("同世代后到 player_respawn 不清除当前有效的无敌盾门控", function()
    local fx = make_env({ startTime = 100.0 })
    local renderer = ClientInit.start({ env = fx.env, isStudio = false })
    fx.set_attr(Config.ATTRS.STATE, Config.PLAYER_STATE.ALIVE)
    fx.set_attr(Config.ATTRS.LIFE_ID, 5)
    fx.fxSignal:Fire({ events = {
      { type = "held_item_used", casterId = "p1", itemId = Config.HELD_ITEM.INVULNERABLE_SHIELD, lifeId = 5, serverTime = 100.0, invulnerableEnd = 105.0 },
      { type = "player_respawn", userId = "p1", lifeId = 5, respawnCount = 1, serverTime = 100.0 },
    } })
    fx.set_time(100.2)
    local soundsBefore = #fx.sounds
    fx.fxSignal:Fire({ events = {
      { type = "player_hit", victimId = "p1", attackerId = "p2", lifeId = 5, serverTime = 100.2, damage = 80, maxHealth = 100, x = 0, y = 2, z = 0 },
    } })
    assert.are.equal(soundsBefore, #fx.sounds)
    assert.are.equal(0.0, renderer.hitstopEnd)
    assert.is_false(fx.byName.img_hitVignetteRight.Visible)
  end)

  it("分离世界与特效宿主时，HUD 本地玩家的无敌盾过滤迟到受击飘字", function()
    local fx = make_env({ startTime = 100.0, localUserId = "p1" })
    local now = 100.0
    local attrs = {
      [Config.ATTRS.STATE] = Config.PLAYER_STATE.ALIVE,
      [Config.ATTRS.LIFE_ID] = 5,
      [Config.ATTRS.INVULNERABLE_END] = 105.0,
    }
    ClientInit.start({
      env = fx.env, isStudio = false,
      clientHost = {
        world = {
          get_local_char_attrs = function() return attrs end,
          get_server_time = function() return now end,
        },
        visuals = {},
      },
      fxHost = { world = {}, fx = {} },
    })
    local hit = {
      type = "player_hit", victimId = "p1", attackerId = "p2", lifeId = 5,
      serverTime = 100.0, damage = 80, maxHealth = 100,
    }
    local label = fx.byName.label_fct_1
    fx.fxSignal:Fire({ events = { hit } })
    assert.is_false(label.Visible)

    now = 106.0
    hit.serverTime = now
    fx.fxSignal:Fire({ events = { hit } })
    assert.is_true(label.Visible)
  end)

  it("分离宿主且 HUD 与 FX 本地 ID 类型不同时，本地红名与五杀仍按同一身份去重并播放", function()
    local MemoryWorldFxAdapter = require("tests.support.memory_world_fx_adapter")
    local fx = make_env({ startTime = 100.0, localUserId = 42 })
    local now = 100.0
    local attrs = {
      [Config.ATTRS.STATE] = Config.PLAYER_STATE.ALIVE,
      [Config.ATTRS.LIFE_ID] = 10,
    }
    local fxHost = MemoryWorldFxAdapter.new({
      start_time = 100.0,
      local_user_id = "42",
      local_pos = { x = 0.0, y = 2.0, z = 0.0 },
      local_char_attrs = attrs,
    })
    ClientInit.start({
      env = fx.env, isStudio = false,
      clientHost = {
        world = {
          get_local_char_attrs = function() return attrs end,
          get_server_time = function() return now end,
        },
        visuals = {},
      },
      fxHost = fxHost,
    })
    fx.fxSignal:Fire({
      events = {
        { type = "red_name_enter", userId = "42", nickname = "Local", killStreak = 5 },
        {
          type = "player_kill", killerId = "42", killerLifeId = 10, victimId = "v1",
          multiKillCount = 5, killStreak = 5, becameRedName = true,
          serverTime = 100.0, x = 3.0, y = 2.0, z = 0.0,
        },
      },
    })
    local sounds = fxHost:get_created_sounds_2d()
    assert.are.equal(1, #sounds)
    assert.are.equal("official://audio/5793", sounds[1].audioId)
    sounds[1].Ended:Fire()
    now = 100.20
    fxHost:set_time(now)
    fx.frameSignal:Fire()

    local all = fxHost:get_created_sounds_2d()
    local count7533, count5793 = 0, 0
    for i = 1, #all do
      local audioId = all[i].audioId
      if audioId == "official://audio/7533" then
        count7533 = count7533 + 1
      elseif audioId == "official://audio/5793" then
        count5793 = count5793 + 1
      end
    end
    assert.are.equal(1, count7533, "本地五杀主音效 7533 必须播放")
    assert.are.equal(1, count5793, "本地红名与五杀混合类型 ID 下 5793 只播放一次")
    ClientInit.Destroy()
  end)

  it("世界属性未知时由 Bootstrap 统一裁决各通道：陈旧 HUD 不得单独否决，同生命权威 HUD 三通道同步阻断", function()
    local fx = make_env({ startTime = 100.0 })
    local renderer = ClientInit.start({ env = fx.env, isStudio = false })
    fx.set_attr(Config.ATTRS.STATE, nil)

    fx.stateSignal:Fire({ kind = "hud_stats", state = Config.PLAYER_STATE.DEAD, lifeId = 1, serverTime = 99.0, health = 0, maxHealth = 100 })
    local beforeSounds = #fx.sounds
    fx.fxSignal:Fire({ events = {
      { type = "player_hit", victimId = "p1", attackerId = "p2", lifeId = 2, serverTime = 100.0, damage = 80, maxHealth = 100, x = 0, y = 2, z = 0 },
    } })
    assert.is_true(#fx.sounds > beforeSounds)
    assert.is_true(renderer.hitstopEnd > 100.0)
    assert.is_true(fx.byName.img_hitVignetteRight.Visible)

    ClientInit.Destroy()
    local fx2 = make_env({ startTime = 100.0 })
    local renderer2 = ClientInit.start({ env = fx2.env, isStudio = false })
    fx2.set_attr(Config.ATTRS.STATE, nil)
    fx2.stateSignal:Fire({ kind = "hud_stats", state = Config.PLAYER_STATE.DEAD, lifeId = 3, serverTime = 100.0, health = 0, maxHealth = 100 })
    -- 倒序更旧同生命 ALIVE HUD 不得覆盖权威 DEAD，且同生命 pending 无敌盾不得越过权威 DEAD
    fx2.stateSignal:Fire({ kind = "hud_stats", state = Config.PLAYER_STATE.ALIVE, lifeId = 3, serverTime = 99.0, health = 100, maxHealth = 100 })
    fx2.fxSignal:Fire({ events = {
      { type = "held_item_used", casterId = "p1", itemId = Config.HELD_ITEM.INVULNERABLE_SHIELD, lifeId = 3, serverTime = 100.05, invulnerableEnd = 105.0 },
    } })
    local beforeSounds2 = #fx2.sounds
    fx2.fxSignal:Fire({ events = {
      { type = "player_hit", victimId = "p1", attackerId = "p2", lifeId = 3, serverTime = 100.1, damage = 80, maxHealth = 100, x = 0, y = 2, z = 0 },
    } })
    assert.are.equal(beforeSounds2, #fx2.sounds)
    assert.are.equal(0.0, renderer2.hitstopEnd)
    assert.is_false(fx2.byName.img_hitVignetteRight.Visible)

    -- lifeId=3 已明确 DEAD 后首次迟到同代 player_respawn 不得弹复活白字，也不得清掉同生命阵亡
    fx2.fxSignal:Fire({ events = {
      { type = "player_respawn", userId = "p1", lifeId = 3, respawnCount = 1, serverTime = 98.0 },
    } })
    assert.is_false(fx2.byName.panel_whiteTip.Visible)
    fx2.fxSignal:Fire({ events = {
      { type = "player_hit", victimId = "p1", attackerId = "p2", lifeId = 3, serverTime = 100.2, damage = 80, maxHealth = 100, x = 0, y = 2, z = 0 },
    } })
    assert.are.equal(beforeSounds2, #fx2.sounds)
    assert.are.equal(0.0, renderer2.hitstopEnd)

    -- 新生命 lifeId=4 复活可正常提示，且同生命内倒序旧 HUD 不得回滚有效护盾
    fx2.set_time(101.0)
    fx2.fxSignal:Fire({ events = {
      { type = "player_respawn", userId = "p1", lifeId = 4, respawnCount = 2, serverTime = 101.0 },
    } })
    assert.is_true(fx2.byName.panel_whiteTip.Visible)
    fx2.stateSignal:Fire({ kind = "hud_stats", state = Config.PLAYER_STATE.ALIVE, lifeId = 4, serverTime = 101.5, health = 100, maxHealth = 100, invulnerableRemain = 5.0 })
    fx2.stateSignal:Fire({ kind = "hud_stats", state = Config.PLAYER_STATE.ALIVE, lifeId = 4, serverTime = 101.0, health = 100, maxHealth = 100, invulnerableRemain = 0.0 })
    fx2.set_time(101.6)
    local beforeShieldHit = #fx2.sounds
    fx2.fxSignal:Fire({ events = {
      { type = "player_hit", victimId = "p1", attackerId = "p2", lifeId = 4, serverTime = 101.6, damage = 80, maxHealth = 100, x = 0, y = 2, z = 0 },
    } })
    assert.are.equal(beforeShieldHit, #fx2.sounds)
    assert.is_true(fx2.byName.panel_ctrlShield.Visible)
  end)

  it("Bootstrap 跨生命可信来源裁决：旧 DEAD 不拦新生命施法，旧盾不拦新生命受击，旧 ALIVE 不覆盖新 HUD DEAD 且无标识不猜活", function()
    -- 复现 A：B_LifeId=1/DEAD 滞留，player_respawn(lifeId=2) 后同代 Flashbang 与 Shield 均不被旧 DEAD 拦截
    local fxA = make_env({ startTime = 100.0 })
    local castSounds = 0
    ClientInit.start({
      env = fxA.env, isStudio = false,
      fxHost = {
        world = { get_local_user_id = function() return "p1" end },
        fx = { play_local_sound = function() castSounds = castSounds + 1 end },
      },
    })
    fxA.set_attr(Config.ATTRS.LIFE_ID, 1)
    fxA.set_attr(Config.ATTRS.STATE, Config.PLAYER_STATE.DEAD)
    fxA.fxSignal:Fire({ events = {
      { type = "player_respawn", userId = "p1", lifeId = 2, respawnCount = 1, serverTime = 100.0 },
    } })
    local beforeCast = castSounds
    fxA.fxSignal:Fire({ events = {
      { type = "held_item_used", casterId = "p1", itemId = Config.HELD_ITEM.FLASHBANG, lifeId = 2, serverTime = 100.1, x = 0, y = 2, z = 0 },
      { type = "held_item_used", casterId = "p1", itemId = Config.HELD_ITEM.INVULNERABLE_SHIELD, lifeId = 2, serverTime = 100.2, invulnerableEnd = 105.2, x = 0, y = 2, z = 0 },
    } })
    assert.are.equal(beforeCast + 2, castSounds)

    -- 复现 B：旧世代 B_LifeId=1/ALIVE+盾 滞留，同代 2 权威 ALIVE HUD 到达后正常 player_hit 不被旧盾拦截
    ClientInit.Destroy()
    local fxB = make_env({ startTime = 100.0 })
    local rendererB = ClientInit.start({ env = fxB.env, isStudio = false })
    fxB.set_attr(Config.ATTRS.LIFE_ID, 1)
    fxB.set_attr(Config.ATTRS.STATE, Config.PLAYER_STATE.ALIVE)
    fxB.set_attr(Config.ATTRS.INVULNERABLE_END, 200.0)
    fxB.stateSignal:Fire({ kind = "hud_stats", state = Config.PLAYER_STATE.ALIVE, lifeId = 2, serverTime = 100.0, health = 100, maxHealth = 100, invulnerableRemain = 0.0 })
    local beforeHitB = #fxB.sounds
    fxB.fxSignal:Fire({ events = {
      { type = "player_hit", victimId = "p1", attackerId = "p2", lifeId = 2, serverTime = 100.1, damage = 80, maxHealth = 100, x = 0, y = 2, z = 0 },
    } })
    assert.is_true(#fxB.sounds > beforeHitB)
    assert.is_true(rendererB.hitstopEnd > 100.0)
    assert.is_true(fxB.byName.img_hitVignetteRight.Visible)

    -- 世界仍滞留 ALIVE/lifeId=2，权威 HUD 为 DEAD/lifeId=3：同生命重击应被阻断
    fxB.set_attr(Config.ATTRS.LIFE_ID, 2)
    fxB.set_attr(Config.ATTRS.STATE, Config.PLAYER_STATE.ALIVE)
    fxB.set_attr(Config.ATTRS.INVULNERABLE_END, 0.0)
    fxB.stateSignal:Fire({ kind = "hud_stats", state = Config.PLAYER_STATE.DEAD, lifeId = 3, serverTime = 101.0, health = 0, maxHealth = 100 })
    fxB.set_time(101.1)
    local beforeDead3 = #fxB.sounds
    local prevHitstopB = rendererB.hitstopEnd
    fxB.fxSignal:Fire({ events = {
      { type = "player_hit", victimId = "p1", attackerId = "p2", lifeId = 3, serverTime = 101.1, damage = 80, maxHealth = 100, x = 0, y = 2, z = 0 },
    } })
    assert.are.equal(beforeDead3, #fxB.sounds)
    assert.are.equal(prevHitstopB, rendererB.hitstopEnd)

    -- 无生命标识时：世界 DEAD 不得被 HUD ALIVE 猜成 ALIVE
    ClientInit.Destroy()
    local fxC = make_env({ startTime = 100.0 })
    local rendererC = ClientInit.start({ env = fxC.env, isStudio = false })
    fxC.set_attr(Config.ATTRS.LIFE_ID, nil)
    fxC.set_attr(Config.ATTRS.STATE, Config.PLAYER_STATE.DEAD)
    fxC.stateSignal:Fire({ kind = "hud_stats", state = Config.PLAYER_STATE.ALIVE, serverTime = 100.0, health = 100, maxHealth = 100 })
    local beforeHitC = #fxC.sounds
    fxC.fxSignal:Fire({ events = {
      { type = "player_hit", victimId = "p1", attackerId = "p2", serverTime = 100.1, damage = 80, maxHealth = 100, x = 0, y = 2, z = 0 },
    } })
    assert.are.equal(beforeHitC, #fxC.sounds)
    assert.are.equal(0.0, rendererC.hitstopEnd)
    assert.is_false(fxC.byName.img_hitVignetteRight.Visible)
  end)

  it("逐帧渲染在 B_State 暂缺且同生命权威 ALIVE HUD 时仍产出下一帧白闪，真实 DEAD 与旧生命模型不误画", function()
    local fx = make_env({ startTime = 100.0 })
    local renderer = ClientInit.start({ env = fx.env, isStudio = false })
    fx.set_attr(Config.ATTRS.LIFE_ID, 2)
    fx.set_attr(Config.ATTRS.STATE, nil)
    fx.stateSignal:Fire({ kind = "hud_stats", state = Config.PLAYER_STATE.ALIVE, lifeId = 2, serverTime = 100.0, health = 100, maxHealth = 100 })

    local beforeSounds = #fx.sounds
    fx.fxSignal:Fire({ events = {
      { type = "player_hit", victimId = "p1", attackerId = "p2", lifeId = 2, serverTime = 100.0, damage = 80, maxHealth = 100, x = 0, y = 2, z = 0 },
    } })
    assert.is_true(#fx.sounds > beforeSounds)
    assert.is_true(renderer.hitstopEnd > 100.0)
    assert.is_true(fx.byName.img_hitVignetteRight.Visible)

    fx.set_time(100.02)
    fx.frameSignal:Fire()
    assert.are.equal("hit_flash", renderer.fresnelModes.p1)

    -- 对照 1：同生命权威 DEAD HUD 到达后下一帧立即清除白闪
    fx.stateSignal:Fire({ kind = "hud_stats", state = Config.PLAYER_STATE.DEAD, lifeId = 2, serverTime = 100.04, health = 0, maxHealth = 100 })
    fx.set_time(100.05)
    fx.frameSignal:Fire()
    assert.are.equal("none", renderer.fresnelModes.p1)
    assert.is_nil(renderer.hitFlashes.p1)

    -- 对照 2：旧生命模型 B_LifeId=1/ALIVE 面对新生命 lifeId=3 权威 ALIVE HUD 不得误画旧生命模型
    fx.set_attr(Config.ATTRS.LIFE_ID, 1)
    fx.set_attr(Config.ATTRS.STATE, Config.PLAYER_STATE.ALIVE)
    fx.stateSignal:Fire({ kind = "hud_stats", state = Config.PLAYER_STATE.ALIVE, lifeId = 3, serverTime = 101.0, health = 100, maxHealth = 100 })
    fx.set_time(101.0)
    fx.fxSignal:Fire({ events = {
      { type = "player_hit", victimId = "p1", attackerId = "p2", lifeId = 3, serverTime = 101.0, damage = 30, maxHealth = 100, x = 0, y = 2, z = 0 },
    } })
    fx.set_time(101.02)
    fx.frameSignal:Fire()
    assert.are.equal("none", renderer.fresnelModes.p1)
  end)

  it("旧生命击杀者/攻击者的迟到事件定向抑制来源侧反馈，同时保留当前生命受害者的当帧清理与阵亡状态", function()
    local MemoryWorldFxAdapter = require("tests.support.memory_world_fx_adapter")
    local fx = make_env({ startTime = 100.0 })
    local killerAttrs = { B_State = Config.PLAYER_STATE.ALIVE, B_LifeId = 2, B_Count = 4, B_Mask = 15 }
    local victimAttrs = { B_State = Config.PLAYER_STATE.ALIVE, B_LifeId = 1, B_Count = 4, B_Mask = 15, B_SlowEnd = 108.0 }
    local adapter = MemoryWorldFxAdapter.new({
      start_time = 100.0,
      local_user_id = "p1",
      local_pos = { x = 0.0, y = 2.0, z = 0.0 },
      local_char_attrs = killerAttrs,
      snapshots = {
        { userId = "p1", x = 0.0, y = 2.0, z = 0.0, attrs = killerAttrs },
        { userId = "p2", x = 4.0, y = 2.0, z = 0.0, attrs = victimAttrs },
      },
    })
    local renderer = ClientInit.start({ env = fx.env, isStudio = false, clientHost = adapter, fxHost = adapter })

    -- 给当前生命受害者 p2 挂载跟人减速粒子、白闪与头顶播报
    fx.fxSignal:Fire({ events = {
      { type = "control_applied", targetId = "p2", casterId = "p1", controlKind = "slow", lifeId = 1, serverTime = 100.0, x = 4, y = 2, z = 0 },
      { type = "player_hit", victimId = "p2", attackerId = "p1", attackerLifeId = 1, lifeId = 1, serverTime = 100.0, damage = 80, maxHealth = 100, x = 4, y = 2, z = 0 },
    } })
    -- 攻击者 p1 处于 lifeId=2 而事件为旧 attackerLifeId=1：抑制 p1 攻击侧 hitstop/音效，同时保留受害者 p2 的受击白闪
    assert.are.equal(0.0, renderer.hitstopEnd)
    assert.is_not_nil(renderer.hitFlashes.p2)
    local effects = adapter:get_created_effects()
    assert.is_false(effects[1].destroyed)
    renderer.killCallouts.p2 = { text = "双杀", fontSize = 24, startTime = 100.0, expireAt = 103.0 }

    -- 迟到旧击杀者事件：p1(killerLifeId=1) 已在 lifeId=2，受害者 p2 仍在 lifeId=1
    local localSoundsBefore = #adapter:get_local_sounds()
    local sounds2dBefore = #adapter:get_created_sounds_2d()
    fx.fxSignal:Fire({ events = {
      {
        type = "player_kill",
        killerId = "p1",
        killerLifeId = 1,
        victimId = "p2",
        lifeId = 1,
        multiKillCount = 3,
        serverTime = 100.05,
        x = 4, y = 2, z = 0,
      },
    } })
    -- 来源侧（新生命 p1）不挂旧三杀徽章、不触发击杀顿帧、不播多杀本地音频
    assert.is_nil(renderer.killCallouts.p1)
    assert.are.equal(0.0, renderer.hitstopEnd)
    assert.are.equal(sounds2dBefore, #adapter:get_created_sounds_2d(), "来源侧旧生命多杀不得触发播报 2D 声道")
    assert.are.equal(0.0, renderer.fxPlayer.trauma)
    -- 受害者侧（当前生命 p2）当帧清理仍执行，且后续同代受击被阵亡门控拦截
    assert.is_nil(renderer.hitFlashes.p2)
    assert.is_nil(renderer.killCallouts.p2)
    assert.is_true(effects[1].destroyed)

    fx.set_time(100.1)
    adapter:set_time(100.1)
    fx.fxSignal:Fire({ events = {
      { type = "player_hit", victimId = "p2", attackerId = "p1", attackerLifeId = 2, lifeId = 1, serverTime = 100.1, damage = 30, maxHealth = 100, x = 4, y = 2, z = 0 },
    } })
    assert.is_nil(renderer.hitFlashes.p2)
    assert.are.equal(localSoundsBefore, #adapter:get_local_sounds())
    adapter.destroy()
  end)

  it("Runtime 真实生成的 slow+传送符 HUD-first 先到且传送符 FX 与 B_ProtectedEnd 全程缺席时，完整 0.2s 窗口内场景/受击/粒子/HUD 均以保护优先，到期回到 slow 且真实阵亡优先", function()
    local host = FakeHost.new({ start_time = 200.0, seed = 8801 })
    local runtime = Runtime.new(host.ports)
    runtime:on_player_join("p1", "P1")
    runtime:on_player_join("p2", "P2")
    CombatTestHelpers.skip_tutorial(runtime, "p1")
    CombatTestHelpers.skip_tutorial(runtime, "p2")
    CombatTestHelpers.wait_immunity_end(host, runtime, { "p1", "p2" })
    host:set_player_position("p1", 0.0, 2.0, 0.0)
    host:set_player_position("p2", 3.0, 2.0, 0.0)

    -- p2 用冻冻球给 p1 施加真实 slow
    CombatTestHelpers.gm_give_item(runtime, "p2", Config.HELD_ITEM.SNOWBALL)
    local batchBeforeSlow = #host:get_fx_batches()
    runtime:on_intent("p2", { kind = Config.INTENT_KIND.USE_HELD_ITEM })
    local slowEv = nil
    local batches = host:get_fx_batches()
    for i = batchBeforeSlow + 1, #batches do
      for _, ev in ipairs(batches[i]) do
        if ev.type == "control_applied" and ev.targetId == "p1" and ev.controlKind == "slow" then
          slowEv = ev
        end
      end
    end
    assert.is_not_nil(slowEv)
    local p1SnapBeforeTp = runtime:get_player_snapshot("p1")
    local lifeId = p1SnapBeforeTp.lifeId
    local slowEnd = host:get_character("p1").attrs[Config.ATTRS.SLOW_END]
    assert.is_true(type(slowEnd) == "number" and slowEnd > host.ports.clock.now())

    -- p1 使用真实传送符，截取服务端发出的权威 HUD（带 protectedRemain=0.2 与 slowRemain>0），故意不投递传送符 FX 与 B_ProtectedEnd
    CombatTestHelpers.gm_give_item(runtime, "p1", Config.HELD_ITEM.TELEPORT)
    local uiBeforeTp = #host:get_ui_messages()
    runtime:on_intent("p1", { kind = Config.INTENT_KIND.USE_HELD_ITEM, dir = { x = 1, z = 0 } })
    local tpHud = nil
    local uiMsgs = host:get_ui_messages()
    for i = uiBeforeTp + 1, #uiMsgs do
      local m = uiMsgs[i]
      if m.target == "p1" and type(m.payload) == "table" and m.payload.kind == "hud_stats" and (m.payload.protectedRemain or 0) > 0 then
        tpHud = m.payload
      end
    end
    assert.is_not_nil(tpHud)
    assert.are.equal(lifeId, tpHud.lifeId)
    assert.is_true((tpHud.protectedRemain or 0) > 0.15 and (tpHud.slowRemain or 0) > 0)
    local tTp = tpHud.serverTime

    -- Bootstrap 侧：属性仍滞留 B_ProtectedEnd=0 与有效 B_SlowEnd
    local MemoryWorldFxAdapter = require("tests.support.memory_world_fx_adapter")
    local fx = make_env({ startTime = tTp })
    local lagAttrs = {
      B_State = Config.PLAYER_STATE.ALIVE,
      B_LifeId = lifeId,
      B_AnchorTime = tTp,
      B_AnchorTheta = 0.0,
      B_Omega = 2.0,
      B_Count = 4,
      B_Len = 4.0,
      B_Level = 3,
      B_Mask = 15,
      B_ProtectedEnd = 0.0,
      B_InvulnerableEnd = 0.0,
      B_SlowEnd = slowEnd,
    }
    local adapter = MemoryWorldFxAdapter.new({
      start_time = tTp,
      local_user_id = "p1",
      local_pos = { x = 0.0, y = 2.0, z = 0.0 },
      local_char_attrs = lagAttrs,
      snapshots = { { userId = "p1", x = 0.0, y = 2.0, z = 0.0, attrs = lagAttrs } },
    })
    local renderer = ClientInit.start({ env = fx.env, isStudio = false, clientHost = adapter, fxHost = adapter })
    -- 先挂上 slow 跟随粒子，确认保护前粒子可见
    fx.fxSignal:Fire({ events = { slowEv } })
    local effects = adapter:get_created_effects()
    assert.are.equal(1, #effects)
    assert.is_true(effects[1].visible)

    -- 仅投递 HUD-first（不投递传送符 FX、不更新 B_ProtectedEnd）
    fx.stateSignal:Fire(tpHud)
    assert.is_true(fx.byName.panel_ctrlProtected.Visible)
    assert.is_false(fx.byName.panel_ctrlSlow.Visible)
    assert.is_false(effects[1].visible)
    assert.is_false(effects[1].destroyed)

    -- tTp + 0.02：迟到重击必须被保护阻断，帧更新不得把 HUD 保护回写清零
    local tMid1 = tTp + 0.02
    fx.set_time(tMid1)
    adapter:set_time(tMid1)
    local soundsBeforeHit = #adapter:get_local_sounds() + #adapter:get_created_sounds_3d()
    fx.fxSignal:Fire({ events = {
      { type = "player_hit", victimId = "p1", attackerId = "p2", lifeId = lifeId, serverTime = tMid1, damage = 80, maxHealth = 100, x = 0, y = 2, z = 0 },
    } })
    assert.are.equal(soundsBeforeHit, #adapter:get_local_sounds() + #adapter:get_created_sounds_3d())
    assert.are.equal(0.0, renderer.hitstopEnd)
    assert.is_nil(renderer.hitFlashes.p1)
    assert.is_false(fx.byName.img_hitVignetteRight.Visible)

    fx.frameSignal:Fire()
    assert.are.equal("protected", renderer.fresnelModes.p1)
    assert.is_true(fx.byName.panel_ctrlProtected.Visible)
    assert.is_false(fx.byName.panel_ctrlSlow.Visible)
    assert.is_false(effects[1].visible)
    assert.is_false(effects[1].destroyed)
    assert.are.equal(slowEnd, lagAttrs.B_SlowEnd)
    assert.is_true((renderer.hud.signals.hudStats:now().slowRemain or 0) > 0)

    -- tTp + 0.15：仍在 0.2s 窗口内且传送符 FX 全程未到，保持保护一致
    local tMid2 = tTp + 0.15
    fx.set_time(tMid2)
    adapter:set_time(tMid2)
    fx.frameSignal:Fire()
    assert.are.equal("protected", renderer.fresnelModes.p1)
    assert.is_true(fx.byName.panel_ctrlProtected.Visible)
    assert.is_false(fx.byName.panel_ctrlSlow.Visible)
    assert.is_false(effects[1].visible)

    -- tTp + 0.25：权威保护到期后回到 slow 表现、slow 粒子重现、重击放行
    local tAfter = tTp + Config.TELEPORT_PROTECTED_DURATION + 0.05
    fx.set_time(tAfter)
    adapter:set_time(tAfter)
    fx.frameSignal:Fire()
    assert.are.equal("slow", renderer.fresnelModes.p1)
    assert.is_false(fx.byName.panel_ctrlProtected.Visible)
    assert.is_true(fx.byName.panel_ctrlSlow.Visible)
    assert.is_true(effects[1].visible)

    fx.fxSignal:Fire({ events = {
      { type = "player_hit", victimId = "p1", attackerId = "p2", lifeId = lifeId, serverTime = tAfter + 0.01, damage = 80, maxHealth = 100, x = 0, y = 2, z = 0 },
    } })
    assert.is_true(renderer.hitstopEnd > tAfter)
    assert.is_true(fx.byName.img_hitVignetteRight.Visible)

    -- 真实阵亡优先：再次进入 HUD-first 短保护后收到权威同代 player_kill，立即清零胶囊与粒子
    local tDeadBase = tAfter + 0.1
    fx.set_time(tDeadBase)
    adapter:set_time(tDeadBase)
    fx.stateSignal:Fire({
      kind = "hud_stats",
      state = Config.PLAYER_STATE.ALIVE,
      lifeId = lifeId,
      serverTime = tDeadBase,
      health = 100,
      maxHealth = 100,
      protectedRemain = 0.2,
      slowRemain = slowEnd - tDeadBase,
    })
    assert.is_true(fx.byName.panel_ctrlProtected.Visible)
    fx.fxSignal:Fire({ events = {
      { type = "player_kill", victimId = "p1", killerId = "p2", lifeId = lifeId, serverTime = tDeadBase + 0.01, x = 0, y = 2, z = 0 },
    } })
    fx.set_time(tDeadBase + 0.02)
    adapter:set_time(tDeadBase + 0.02)
    fx.frameSignal:Fire()
    assert.are.equal("none", renderer.fresnelModes.p1)
    assert.is_true(effects[1].destroyed)
    assert.is_false(fx.byName.panel_ctrlProtected.Visible)
    assert.is_false(fx.byName.panel_ctrlSlow.Visible)
    adapter.destroy()
  end)

  it("迟到已过期盾 HUD（serverTime=100/remain=2 在 t=105 到达且属性暂缺）收件当帧与逐帧均不显盾，有效短盾正常显示到期消失", function()
    local fx = make_env({ startTime = 105.0 })
    local renderer = ClientInit.start({ env = fx.env, isStudio = false })
    fx.set_attr(Config.ATTRS.LIFE_ID, 4)
    fx.set_attr(Config.ATTRS.STATE, nil)
    fx.set_attr(Config.ATTRS.INVULNERABLE_END, nil)
    fx.set_attr(Config.ATTRS.PROTECTED_END, nil)
    fx.set_attr(Config.ATTRS.STUN_END, nil)
    fx.set_attr(Config.ATTRS.SLOW_END, nil)
    fx.set_attr(Config.ATTRS.SPEED_BOOST_END, nil)
    fx.set_attr(Config.ATTRS.REFORGE_END, nil)

    -- serverTime=100, invulnerableRemain=2 绝对到期为 102，在 t=105 才到达：收件当帧与下一帧均无盾
    fx.stateSignal:Fire({
      kind = "hud_stats",
      state = Config.PLAYER_STATE.ALIVE,
      lifeId = 4,
      serverTime = 100.0,
      health = 100,
      maxHealth = 100,
      invulnerableRemain = 2.0,
      protectedRemain = 0.0,
      slowRemain = 3.0,
    })
    assert.is_false(fx.byName.panel_ctrlShield.Visible)
    assert.is_false(fx.byName.bar_shieldOverlay.Visible)
    assert.are.equal(0.0, renderer.hud.signals.hudStats:now().invulnerableRemain)
    assert.is_true(fx.byName.panel_ctrlSlow.Visible)

    fx.set_time(105.1)
    fx.frameSignal:Fire()
    assert.is_false(fx.byName.panel_ctrlShield.Visible)
    assert.is_false(fx.byName.bar_shieldOverlay.Visible)
    assert.is_true(fx.byName.panel_ctrlSlow.Visible)
    assert.are.equal("none", renderer.fresnelModes.p1)
    local beforeSounds = #fx.sounds
    fx.fxSignal:Fire({ events = {
      { type = "player_hit", victimId = "p1", attackerId = "p2", lifeId = 4, serverTime = 105.1, damage = 80, maxHealth = 100, x = 0, y = 2, z = 0 },
    } })
    assert.is_true(#fx.sounds > beforeSounds)
    assert.is_true(renderer.hitstopEnd > 105.1)

    -- 对照：有效短保护（serverTime=105.2, protectedRemain=0.2）在 t=105.22 生效、t=105.45 到期消失
    fx.set_time(105.22)
    fx.stateSignal:Fire({
      kind = "hud_stats",
      state = Config.PLAYER_STATE.ALIVE,
      lifeId = 4,
      serverTime = 105.2,
      health = 100,
      maxHealth = 100,
      invulnerableRemain = 0.0,
      protectedRemain = 0.2,
    })
    assert.is_true(fx.byName.panel_ctrlProtected.Visible)
    fx.frameSignal:Fire()
    assert.is_true(fx.byName.panel_ctrlProtected.Visible)
    assert.are.equal("protected", renderer.fresnelModes.p1)

    fx.set_time(105.45)
    fx.frameSignal:Fire()
    assert.is_false(fx.byName.panel_ctrlProtected.Visible)
    assert.are.equal("none", renderer.fresnelModes.p1)
  end)

  it("非原子属性同步下新 B_LifeId 先于 B_State 到达不永久锁死新生命，真实同生命 player_kill 仍不可被滞后 ALIVE 擦除", function()
    local fx = make_env({ startTime = 100.0 })
    local renderer = ClientInit.start({ env = fx.env, isStudio = false })
    fx.set_attr(Config.ATTRS.LIFE_ID, 1)
    fx.set_attr(Config.ATTRS.STATE, Config.PLAYER_STATE.DEAD)
    fx.frameSignal:Fire()

    -- 独立键更新：先同步新 B_LifeId=2，旧 B_State=DEAD 停留一帧 -> 当帧保守阻断但不得把 lifeId=2 写死为 deadLife
    fx.set_attr(Config.ATTRS.LIFE_ID, 2)
    fx.set_time(100.05)
    fx.frameSignal:Fire()
    assert.are.equal("none", renderer.fresnelModes.p1)
    local soundsWhileSplit = #fx.sounds
    fx.fxSignal:Fire({ events = {
      { type = "player_hit", victimId = "p1", attackerId = "p2", lifeId = 2, serverTime = 100.05, damage = 80, maxHealth = 100, x = 0, y = 2, z = 0 },
    } })
    assert.are.equal(soundsWhileSplit, #fx.sounds)
    assert.are.equal(0.0, renderer.hitstopEnd)

    -- 随后正常同步 B_State=ALIVE 与同代 HUD/复活事件 -> 新生命必须完整回到正常受击与白闪
    fx.set_attr(Config.ATTRS.STATE, Config.PLAYER_STATE.ALIVE)
    fx.set_time(100.1)
    fx.stateSignal:Fire({ kind = "hud_stats", state = Config.PLAYER_STATE.ALIVE, lifeId = 2, serverTime = 100.1, health = 100, maxHealth = 100 })
    fx.fxSignal:Fire({ events = {
      { type = "player_respawn", userId = "p1", lifeId = 2, respawnCount = 1, serverTime = 100.0 },
      { type = "player_hit", victimId = "p1", attackerId = "p2", lifeId = 2, serverTime = 100.1, damage = 80, maxHealth = 100, x = 0, y = 2, z = 0 },
    } })
    assert.is_true(#fx.sounds > soundsWhileSplit)
    assert.is_true(renderer.hitstopEnd > 100.1)
    assert.is_true(fx.byName.img_hitVignetteRight.Visible)
    fx.set_time(100.12)
    fx.frameSignal:Fire()
    assert.are.equal("hit_flash", renderer.fresnelModes.p1)

    -- 对照：同生命 lifeId=2 收到真实权威 player_kill 后，滞留的 B_State=ALIVE 不得擦除阵亡
    fx.set_time(100.2)
    fx.fxSignal:Fire({ events = {
      { type = "player_kill", victimId = "p1", killerId = "p2", lifeId = 2, serverTime = 100.2, x = 0, y = 2, z = 0 },
    } })
    fx.set_time(100.25)
    fx.frameSignal:Fire()
    assert.are.equal("none", renderer.fresnelModes.p1)
    local soundsAfterKill = #fx.sounds
    local hitstopAfterKill = renderer.hitstopEnd
    fx.fxSignal:Fire({ events = {
      { type = "player_hit", victimId = "p1", attackerId = "p2", lifeId = 2, serverTime = 100.25, damage = 80, maxHealth = 100, x = 0, y = 2, z = 0 },
    } })
    assert.are.equal(soundsAfterKill, #fx.sounds)
    assert.are.equal(hitstopAfterKill, renderer.hitstopEnd)
  end)

  it("旧生命 HUD 样本在当前生命阵亡或切入新生命时不再残留旧盾与控制胶囊，且不猜测改写生命值", function()
    local fx = make_env({ startTime = 100.0 })
    local renderer = ClientInit.start({ env = fx.env, isStudio = false })
    fx.set_attr(Config.ATTRS.LIFE_ID, 1)
    fx.set_attr(Config.ATTRS.STATE, Config.PLAYER_STATE.ALIVE)
    fx.stateSignal:Fire({
      kind = "hud_stats",
      state = Config.PLAYER_STATE.ALIVE,
      lifeId = 1,
      serverTime = 100.0,
      health = 85,
      maxHealth = 100,
      invulnerableRemain = 5.0,
      slowRemain = 4.0,
    })
    assert.is_true(fx.byName.panel_ctrlShield.Visible)
    assert.is_true(fx.byName.bar_shieldOverlay.Visible)
    assert.are.equal("HP 85/100", fx.byName.label_hp.Text)

    -- 场景与事件已切到 lifeId=2 且收到当前 lifeId=2 权威 player_kill，HUD 仍停留在旧 lifeId=1
    fx.set_time(101.0)
    fx.fxSignal:Fire({ events = {
      { type = "player_kill", victimId = "p1", killerId = "p2", lifeId = 2, serverTime = 101.0, x = 0, y = 2, z = 0 },
    } })
    fx.set_time(101.02)
    fx.frameSignal:Fire()
    assert.is_false(fx.byName.panel_ctrlShield.Visible)
    assert.is_false(fx.byName.bar_shieldOverlay.Visible)
    assert.is_false(fx.byName.panel_ctrlSlow.Visible)
    assert.are.equal("none", renderer.fresnelModes.p1)
    assert.are.equal("HP 85/100", fx.byName.label_hp.Text)

    -- 对照：旧 lifeId=1 HUD 遇新生命 lifeId=3 复活（尚未收到 lifeId=3 HUD），同样隐藏旧盾与旧减速胶囊且不猜测生命值
    fx.set_time(102.0)
    fx.fxSignal:Fire({ events = {
      { type = "player_respawn", userId = "p1", lifeId = 3, respawnCount = 1, serverTime = 102.0 },
    } })
    fx.set_time(102.02)
    fx.frameSignal:Fire()
    assert.is_false(fx.byName.panel_ctrlShield.Visible)
    assert.is_false(fx.byName.bar_shieldOverlay.Visible)
    assert.is_false(fx.byName.panel_ctrlSlow.Visible)
    assert.are.equal("HP 85/100", fx.byName.label_hp.Text)
  end)

  it("Bootstrap 中迟到且已过期权威 invulnerableEnd 的无敌盾不净化当前闪白与控制，有效无敌盾才净化", function()
    local fx = make_env({ startTime = 105.0 })
    local MemoryWorldFxAdapter = require("tests.support.memory_world_fx_adapter")
    local snap = {
      userId = "p1",
      x = 0.0, y = 2.0, z = 0.0,
      attrs = { B_State = Config.PLAYER_STATE.ALIVE, B_LifeId = 2, B_AnchorTime = 105.0, B_AnchorTheta = 0.0, B_Omega = 2.0, B_Count = 4, B_Len = 4.0, B_Level = 3, B_Mask = 15, B_StunEnd = 108.0 },
    }
    local adapter = MemoryWorldFxAdapter.new({
      start_time = 105.0,
      local_user_id = "p1",
      local_position = { x = 0.0, y = 2.0, z = 0.0 },
      snapshots = { snap },
    })
    local renderer = ClientInit.start({ env = fx.env, isStudio = false, clientHost = adapter, fxHost = adapter })
    fx.fxSignal:Fire({ events = {
      { type = "control_applied", targetId = "p1", casterId = "p2", controlKind = "stun", lifeId = 2, serverTime = 105.0, x = 0, y = 2, z = 0 },
      { type = "player_hit", victimId = "p1", attackerId = "p2", lifeId = 2, serverTime = 105.0, damage = 30, maxHealth = 100, x = 0, y = 2, z = 0 },
    } })
    local effects = adapter:get_created_effects()
    assert.are.equal(2, #effects)
    assert.is_false(effects[1].destroyed)
    assert.is_not_nil(renderer.hitFlashes.p1)

    adapter:set_time(105.1)
    fx.set_time(105.1)
    fx.fxSignal:Fire({ events = {
      { type = "held_item_used", casterId = "p1", itemId = Config.HELD_ITEM.INVULNERABLE_SHIELD, lifeId = 2, serverTime = 100.0, invulnerableEnd = 103.0 },
    } })
    assert.is_false(effects[1].destroyed)
    assert.is_not_nil(renderer.hitFlashes.p1)
    assert.are.equal(2, #effects)

    adapter:set_time(105.2)
    fx.set_time(105.2)
    fx.fxSignal:Fire({ events = {
      { type = "held_item_used", casterId = "p1", itemId = Config.HELD_ITEM.INVULNERABLE_SHIELD, lifeId = 2, serverTime = 105.2, invulnerableEnd = 108.2 },
    } })
    assert.is_true(effects[1].destroyed)
    assert.is_nil(renderer.hitFlashes.p1)
    adapter.destroy()
  end)

  it("spoke.batch 合并 hud_stats + respawn_state 无冗余 RespawnView:UpdateRespawn 重绘，且 Dead/Alive 状态切换动态增删依赖", function()
    local fx = make_env({ isStudio = true, startTime = 100.0 })
    local renderer = ClientInit.start({ env = fx.env, isStudio = true })

    local calls = {}
    local origRespawn = renderer.views.respawn.UpdateRespawn
    renderer.views.respawn.UpdateRespawn = function(selfView, rs, hs)
      calls[#calls + 1] = { rs = rs, hs = hs }
      return origRespawn(selfView, rs, hs)
    end

    fx.stateSignal:Fire({
      kind = "hud_stats",
      state = Config.PLAYER_STATE.ALIVE,
      bladeLevel = 3,
      bladeCount = 4,
      aliveBladeCount = 4,
      health = 100,
      maxHealth = 100,
      caps = {},
    })
    assert.are.equal(0, #calls)

    fx.stateSignal:Fire({
      kind = "respawn_state",
      serverTime = 100.0,
      visible = true,
      state = Config.PLAYER_STATE.DEAD,
      respawnRemain = 8.0,
      respawnTotal = 8.0,
      displaySeconds = 8,
    })
    assert.are.equal(1, #calls)
    assert.is_true(fx.byName.mask_respawn.Visible)

    calls = {}
    local deadHud = {
      kind = "hud_stats",
      state = Config.PLAYER_STATE.DEAD,
      bladeLevel = 3,
      bladeCount = 0,
      aliveBladeCount = 0,
      health = 0,
      maxHealth = 100,
      caps = {},
    }
    fx.stateSignal:Fire(deadHud)
    assert.are.equal(1, #calls)
    assert.are.equal(deadHud, calls[1].hs)

    calls = {}
    local aliveHud = {
      kind = "hud_stats",
      state = Config.PLAYER_STATE.ALIVE,
      bladeLevel = 5,
      bladeCount = 5,
      aliveBladeCount = 5,
      health = 150,
      maxHealth = 150,
      caps = {},
    }
    local hiddenRs = {
      kind = "respawn_state",
      serverTime = 101.0,
      visible = false,
      state = Config.PLAYER_STATE.ALIVE,
      respawnRemain = 0.0,
      respawnTotal = 8.0,
      displaySeconds = 0,
    }
    spoke.batch(function()
      renderer.hud:on_state_message(aliveHud)
      renderer.hud:on_state_message(hiddenRs)
    end)
    assert.are.equal(1, #calls, "同批次 hud_stats + respawn_state 须合并为 1 次 UpdateRespawn")
    assert.is_false(calls[1].rs.visible)
    assert.are.equal(Config.PLAYER_STATE.ALIVE, calls[1].rs.state)
    assert.are.equal(aliveHud, calls[1].hs)
    assert.is_false(fx.byName.mask_respawn.Visible)

    fx.stateSignal:Fire({
      kind = "respawn_state",
      serverTime = 102.0,
      visible = true,
      state = Config.PLAYER_STATE.DEAD,
      respawnRemain = 5.0,
      respawnTotal = 8.0,
      displaySeconds = 5,
    })
    assert.is_true(fx.byName.mask_respawn.Visible)

    calls = {}
    fx.stateSignal:Fire({
      kind = "hud_stats",
      state = Config.PLAYER_STATE.ALIVE,
      bladeLevel = 6,
      bladeCount = 6,
      aliveBladeCount = 6,
      health = 180,
      maxHealth = 180,
      caps = {},
    })
    assert.are.equal(1, #calls, "stateSignal 存活态 hud_stats 同包隐藏复活面板应合并为 1 次 UpdateRespawn")
    assert.is_false(fx.byName.mask_respawn.Visible)

    calls = {}
    fx.stateSignal:Fire({
      kind = "hud_stats",
      state = Config.PLAYER_STATE.ALIVE,
      bladeLevel = 7,
      bladeCount = 7,
      aliveBladeCount = 7,
      health = 200,
      maxHealth = 200,
      caps = {},
    })
    assert.are.equal(0, #calls, "复活面板隐藏后不应因 hud_stats 触发冗余 UpdateRespawn")
  end)

  it("排行榜关闭态零后台刷新，打开瞬间同帧同步最新榜单且无额外空渲染，关闭后再次归零", function()
    local MemoryWorldFxAdapter = require("tests.support.memory_world_fx_adapter")
    local resolvedUid = nil
    local fx = make_env({ isStudio = false, startTime = 100.0, allowNilLocalUserId = true })
    local customClientHost = MemoryWorldFxAdapter.new({
      start_time = 100.0,
      get_local_user_id = function() return resolvedUid end,
      local_char_attrs = { B_Mask = 15 },
      snapshots = {},
    })
    local renderer = ClientInit.start({
      env = fx.env,
      isStudio = false,
      clientHost = customClientHost,
    })

    local updateBoardCalls = 0
    local lastBoardsArg = nil
    local lastUidArg = nil
    local origUpdateBoards = renderer.views.leaderboard.UpdateLeaderboards
    renderer.views.leaderboard.UpdateLeaderboards = function(selfView, boards, uid)
      updateBoardCalls = updateBoardCalls + 1
      lastBoardsArg = boards
      lastUidArg = uid
      return origUpdateBoards(selfView, boards, uid)
    end

    local miniBoardCalls = 0
    local origMini = renderer.views.hud.UpdateMiniBoard
    renderer.views.hud.UpdateMiniBoard = function(selfView, leader, boards, uid)
      miniBoardCalls = miniBoardCalls + 1
      return origMini(selfView, leader, boards, uid)
    end

    local openCalls = 0
    local origOpen = renderer.views.leaderboard.Open
    renderer.views.leaderboard.Open = function(selfView, tabKey)
      openCalls = openCalls + 1
      return origOpen(selfView, tabKey)
    end

    local payload = Protocol.build_room_leaderboards_payload({
      serverTime = 101.0,
      leaderUserId = "p2",
      leader = { userId = "p2", name = "Ace", kills = 9 },
      killBoard = {
        { userId = "p2", name = "Ace", kills = 9 },
        { userId = "p1", name = "Hero", kills = 4 },
      },
      respawnBoard = {},
    })
    fx.stateSignal:Fire(payload)
    assert.are.equal(0, updateBoardCalls, "排行榜关闭期广播不得刷新完整榜单弹窗")
    assert.are.equal(1, miniBoardCalls, "排行榜关闭期右上迷你榜须正常更新")

    resolvedUid = "p1"
    fx.frameSignal:Fire()
    assert.are.equal(0, updateBoardCalls, "关闭期 localUserId 变化也不得解冻完整榜单刷新")

    renderer.views.hud.ctx.onOpenLeaderboards()
    assert.are.equal(1, openCalls)
    assert.are.equal(1, updateBoardCalls, "打开瞬间须同步最新榜单一次")
    assert.are.equal(lastBoardsArg, renderer.hud.signals.leaderboards:now())
    assert.are.equal("p1", lastUidArg)
    assert.is_true(renderer.views.leaderboard:IsOpen())
    assert.is_true(fx.byName.mask_leaderboards.Visible)
    assert.are.equal("Ace", fx.byName.label_rowName_1.Text)
    assert.are.equal("Hero (你)", fx.byName.label_rowName_2.Text)
    assert.are.equal("我", fx.byName.label_rowTag_2.Text)

    local openPayload = Protocol.build_room_leaderboards_payload({
      serverTime = 102.0,
      leaderUserId = "p3",
      leader = { userId = "p3", name = "Blade", kills = 12 },
      killBoard = {
        { userId = "p3", name = "Blade", kills = 12 },
        { userId = "p1", name = "Hero", kills = 5 },
      },
      respawnBoard = {},
    })
    fx.stateSignal:Fire(openPayload)
    assert.are.equal(2, updateBoardCalls)
    assert.are.equal("Blade", fx.byName.label_rowName_1.Text)
    assert.are.equal("Hero (你)", fx.byName.label_rowName_2.Text)

    renderer.views.leaderboard:Close()
    assert.is_false(fx.byName.mask_leaderboards.Visible)
    local beforeClosedMini = miniBoardCalls
    fx.stateSignal:Fire(payload)
    assert.are.equal(2, updateBoardCalls, "关闭后榜单广播不得再刷新完整榜单")
    assert.is_true(miniBoardCalls > beforeClosedMini, "关闭弹窗后迷你榜须继续更新")

    renderer.views.hud.ctx.onOpenLeaderboards()
    assert.are.equal(3, updateBoardCalls)
    assert.are.equal("Hero (你)", fx.byName.label_rowName_2.Text)
    assert.is_true(fx.byName.mask_leaderboards.Visible)
  end)

  it("Destroy 按严格 LIFO 顺序卸载全部 4 个视图，幂等且销毁后所有面板回调均安全无副作用", function()
    local fx = make_env({ isStudio = true, startTime = 100.0 })
    local renderer = ClientInit.start({ env = fx.env, isStudio = true })

    local destroyOrder = {}
    local postDestroyHits = {}

    local function spy_destroy(name, view)
      local orig = view.Destroy
      view.Destroy = function(selfView)
        destroyOrder[#destroyOrder + 1] = name
        return orig(selfView)
      end
    end

    spy_destroy("hud", renderer.views.hud)
    spy_destroy("respawn", renderer.views.respawn)
    spy_destroy("leaderboard", renderer.views.leaderboard)
    spy_destroy("gm", renderer.views.gm)

    local onOpenBoards = renderer.views.hud.ctx.onOpenLeaderboards
    local hud = renderer.hud

    ClientInit.Destroy()
    ClientInit.Destroy()

    assert.are.same({ "gm", "leaderboard", "respawn", "hud" }, destroyOrder, "4 个视图须按严格 LIFO 顺序销毁")

    renderer.views.hud.UpdateHud = function() postDestroyHits[#postDestroyHits + 1] = "hud.UpdateHud" end
    renderer.views.hud.UpdateMiniBoard = function() postDestroyHits[#postDestroyHits + 1] = "hud.UpdateMiniBoard" end
    renderer.views.hud.UpdateLeaderArrow = function() postDestroyHits[#postDestroyHits + 1] = "hud.UpdateLeaderArrow" end
    renderer.views.hud.PushFxEvent = function() postDestroyHits[#postDestroyHits + 1] = "hud.PushFxEvent" end
    renderer.views.hud.Step = function() postDestroyHits[#postDestroyHits + 1] = "hud.Step" end
    renderer.views.respawn.UpdateRespawn = function() postDestroyHits[#postDestroyHits + 1] = "respawn.UpdateRespawn" end
    renderer.views.leaderboard.UpdateLeaderboards = function() postDestroyHits[#postDestroyHits + 1] = "leaderboard.UpdateLeaderboards" end
    renderer.views.leaderboard.Open = function() postDestroyHits[#postDestroyHits + 1] = "leaderboard.Open" end
    renderer.views.leaderboard.OpenTab = function() postDestroyHits[#postDestroyHits + 1] = "leaderboard.OpenTab" end
    renderer.views.gm.UpdateState = function() postDestroyHits[#postDestroyHits + 1] = "gm.UpdateState" end

    hud:on_state_message({ kind = "hud_stats", state = Config.PLAYER_STATE.ALIVE, health = 100, maxHealth = 100, invulnerableRemain = 1.0 })
    hud:step_frame(101.0, 0.2, { [Config.ATTRS.MASK] = 7 }, "p1")
    hud:on_state_message({ kind = "respawn_state", serverTime = 101.0, visible = true, state = Config.PLAYER_STATE.DEAD, respawnRemain = 5.0, respawnTotal = 5.0, displaySeconds = 5 })
    hud:on_state_message({ kind = "leader_state", leader = { userId = "p2", name = "Ace", kills = 5 } })
    hud:on_state_message(Protocol.build_room_leaderboards_payload({
      serverTime = 101.0,
      leader = { userId = "p2", name = "Ace", kills = 5 },
      killBoard = {},
      respawnBoard = {},
    }))
    hud:set_leaderboard_open(true)
    hud:on_fx_message({ events = { { type = "player_kill", killerId = "p1", victimId = "p2" } } }, 101.0)
    onOpenBoards()

    assert.are.same({}, postDestroyHits, "Destroy 后所有 UI 回调与状态更新不得操作已销毁视图")
  end)

  it("RespawnPanelSync 回调内重入 Destroy 时安全卸载全部视图且连接归零", function()
    local fx = make_env({ isStudio = true, startTime = 100.0 })
    local renderer = ClientInit.start({ env = fx.env, isStudio = true })

    local destroyCount = 0
    for _, v in pairs(renderer.views) do
      local orig = v.Destroy
      v.Destroy = function(selfView)
        destroyCount = destroyCount + 1
        return orig(selfView)
      end
    end

    local origRespawn = renderer.views.respawn.UpdateRespawn
    local reentered = false
    renderer.views.respawn.UpdateRespawn = function(selfView, rs, hs)
      origRespawn(selfView, rs, hs)
      if not reentered then
        reentered = true
        ClientInit.Destroy()
      end
    end

    fx.stateSignal:Fire({
      kind = "respawn_state",
      serverTime = 100.0,
      visible = true,
      state = Config.PLAYER_STATE.DEAD,
      respawnRemain = 5.0,
      respawnTotal = 5.0,
      displaySeconds = 5,
    })

    assert.is_true(reentered)
    assert.are.equal(0, fx.frameSignal:count())
    assert.are.equal(0, fx.stateSignal:count())
    assert.are.equal(0, fx.fxSignal:count())
    assert.are.equal(4, destroyCount)
  end)

  it("排行榜文案去除工程术语与主键泄漏、扁平化普通行边框且仅保留人屠榜与复活榜", function()
    local fx = make_env({ isStudio = false, startTime = 100.0, localUserId = "p2" })
    local renderer = ClientInit.start({ env = fx.env, isStudio = false })

    local payload = Protocol.build_room_leaderboards_payload({
      serverTime = 101.0,
      leaderUserId = "p1",
      leader = { userId = "p1", name = "King", kills = 10 },
      killBoard = {
        { userId = "p1", name = "King", kills = 10 },
        { userId = "p2", name = "Hero", kills = 6 },
        { userId = "p3", name = "Normal", kills = 2 },
      },
      respawnBoard = {},
    })
    fx.stateSignal:Fire(payload)
    renderer.views.leaderboard:Open("kill")

    assert.are.equal("本局战绩排行", fx.byName.label_scopeHint.Text)
    assert.are.equal("榜首", fx.byName.label_rowTag_1.Text)
    assert.are.equal("我", fx.byName.label_rowTag_2.Text)
    assert.are.equal("", fx.byName.label_rowTag_3.Text)
    assert.are.equal(fx.byName.row_boardBg_3.Color.r, fx.byName.row_board_3.Color.r)
    assert.are.equal(fx.byName.row_boardBg_3.Color.g, fx.byName.row_board_3.Color.g)
    assert.are.equal(fx.byName.row_boardBg_3.Color.b, fx.byName.row_board_3.Color.b)

    fx.byName.btn_scope_global.OnClicked:Fire("p2")
    assert.are.equal("全服历史排行 · 约 10 分钟同步", fx.byName.label_scopeHint.Text)

    assert.is_nil(fx.byName.btn_tab_contribution)
    assert.is_nil(fx.byName.btn_tab_coin)
    assert.is_nil(fx.byName.panel_platformBoardHint)
    assert.is_nil(renderer.hud.open_platform_board)
  end)

  it("PLAYER_KILL 真实事件在击杀者头顶冒大红字感叹号停留 3 秒，且不占用顶部全服广播横幅", function()
    local fx = make_env({ isStudio = false, startTime = 100.0, localUserId = "p1" })
    ClientInit.start({ env = fx.env, isStudio = false })
    local expected = {
      [1] = "击杀！",
      [2] = "双杀！",
      [3] = "三杀！",
      [4] = "四杀！",
      [5] = "五杀！",
      [6] = "6连杀！",
    }

    for count = 1, 6 do
      local t0 = 100.0 + count
      fx.set_time(t0)
      fx.fxSignal:Fire({ events = {
        { type = "player_kill", killerId = "p1", victimId = "victim" .. count, multiKillCount = count },
      } })
      fx.frameSignal:Fire()
      assert.is_false(fx.byName.panel_fxBanner.Visible)
      assert.is_true(fx.byName.label_multiKill == nil or fx.byName.label_multiKill.Visible == false)
      local calloutLabel = fx.byName.KillCalloutText
      assert.is_not_nil(calloutLabel)
      assert.are.equal(expected[count], calloutLabel.Text)
      local startFs = calloutLabel.FontSize

      fx.set_time(t0 + 0.08)
      fx.frameSignal:Fire()
      local peakFs = calloutLabel.FontSize
      assert.is_true(peakFs > startFs)

      fx.set_time(t0 + 0.20)
      fx.frameSignal:Fire()
      assert.is_true(calloutLabel.FontSize >= 56)
      assert.is_true(peakFs > calloutLabel.FontSize)
      assert.is_true(calloutLabel.TextColor.r > calloutLabel.TextColor.g)
    end

    fx.set_time(108.9)
    fx.frameSignal:Fire()
    assert.is_false(fx.sceneNodes[1].node.destroyed)

    fx.set_time(109.1)
    fx.frameSignal:Fire()
    assert.is_true(fx.sceneNodes[1].node.removed)
    assert.is_true(fx.sceneNodes[1].node.destroyed)
    assert.is_false(fx.sceneNodes[1].node.Visible)

    fx.fxSignal:Fire({ events = {
      {
        type = "player_kill",
        killerId = "p1",
        victimId = "mutual",
        multiKillCount = 7,
        suppressMultiKillPresentation = true,
        isMutualKill = true,
      },
    } })
    assert.are.equal("同归于尽！击杀对手", fx.byName.label_fxBanner.Text)
    assert.is_true(fx.byName.label_multiKill == nil or fx.byName.label_multiKill.Visible == false)
  end)

  it("真实第五杀红名全服广播停留 3.5 秒且字号放大，同时头顶独立展示五杀与后续 N 连杀", function()
    local host = FakeHost.new({ start_time = 100.0, seed = 4401 })
    local runtime = Runtime.new(host.ports)
    local victimIds = { "victim1", "victim2", "victim3", "victim4", "victim5" }
    runtime:on_player_join("attacker", "attacker")
    for _, victimId in ipairs(victimIds) do
      runtime:on_player_join(victimId, victimId)
    end

    local fifthBatch = kill_with_stationary_blade(host, runtime, "attacker", victimIds)
    local redNameEnterIndex = nil
    local fifthKillIndex = nil
    for index, event in ipairs(fifthBatch) do
      if event.type == "red_name_enter" and event.userId == "attacker" then
        redNameEnterIndex = index
      elseif event.type == "player_kill" and event.killerId == "attacker"
        and event.multiKillCount == 5 and not event.suppressMultiKillPresentation then
        fifthKillIndex = index
      end
    end
    assert.is_not_nil(redNameEnterIndex)
    assert.is_not_nil(fifthKillIndex)
    assert.is_true(redNameEnterIndex < fifthKillIndex)

    local fx = make_env({ isStudio = false, startTime = host.ports.clock.now(), localUserId = "attacker" })
    ClientInit.start({ env = fx.env, isStudio = false })
    fx.fxSignal:Fire({ events = fifthBatch })
    fx.frameSignal:Fire()
    assert.is_true(fx.byName.panel_fxBanner.Visible)
    assert.are.equal("红名降临：attacker 达成5连杀！", fx.byName.label_fxBanner.Text)
    assert.is_true(fx.byName.label_fxBanner.FontSize >= 30)
    assert.are.equal("五杀！", fx.byName.KillCalloutText.Text)

    fx.set_time(host.ports.clock.now() + 3.1)
    fx.frameSignal:Fire()
    assert.is_true(fx.byName.panel_fxBanner.Visible)
    assert.are.equal("红名降临：attacker 达成5连杀！", fx.byName.label_fxBanner.Text)

    fx.set_time(host.ports.clock.now() + 3.6)
    fx.frameSignal:Fire()
    assert.is_false(fx.byName.panel_fxBanner.Visible)

    runtime:on_player_join("victim6", "victim6")
    local sixthBatch = kill_with_stationary_blade(host, runtime, "attacker", { "victim6" })
    fx.set_time(host.ports.clock.now())
    fx.fxSignal:Fire({ events = sixthBatch })
    fx.frameSignal:Fire()
    assert.is_false(fx.byName.panel_fxBanner.Visible)
    assert.are.equal("6连杀！", fx.byName.KillCalloutText.Text)

    runtime:on_player_join("victim7", "victim7")
    local seventhBatch = kill_with_stationary_blade(host, runtime, "attacker", { "victim7" })
    fx.set_time(host.ports.clock.now())
    fx.fxSignal:Fire({ events = seventhBatch })
    fx.frameSignal:Fire()
    assert.are.equal("7连杀！", fx.byName.KillCalloutText.Text)
  end)

  it("红名公告期间的后续多杀仅刷新头顶大红字，不打断顶部全服红名广播", function()
    local fx = make_env({ isStudio = false, startTime = 100.0, localUserId = "attacker" })
    ClientInit.start({ env = fx.env, isStudio = false })
    fx.fxSignal:Fire({ events = {
      {
        type = "red_name_enter",
        userId = "attacker",
        nickname = "attacker",
        killStreak = 5,
        msg = "红名降临：attacker 达成5连杀！",
      },
    } })

    for count = 6, 7 do
      fx.fxSignal:Fire({ events = {
        { type = "player_kill", killerId = "attacker", victimId = "victim" .. count, multiKillCount = count },
      } })
      fx.frameSignal:Fire()
      assert.are.equal("红名降临：attacker 达成5连杀！", fx.byName.label_fxBanner.Text)
      assert.are.equal(count .. "连杀！", fx.byName.KillCalloutText.Text)
    end

    fx.set_time(103.2)
    fx.frameSignal:Fire()
    assert.is_true(fx.byName.panel_fxBanner.Visible)
    fx.set_time(103.6)
    fx.frameSignal:Fire()
    assert.is_false(fx.byName.panel_fxBanner.Visible)
  end)

  it("RED_NAME_ENTER broadcasts exact high-priority wording and its distinct cue without routine tip replacement", function()
    local fx = make_env({ isStudio = false, startTime = 100.0, localUserId = "observer" })
    ClientInit.start({ env = fx.env, isStudio = false })

    fx.fxSignal:Fire({ events = {
      {
        type = "red_name_enter",
        userId = "p1",
        nickname = "Alice",
        killStreak = 5,
        msg = "红名降临：Alice 达成5连杀！",
      },
    } })

    assert.is_true(fx.byName.panel_fxBanner.Visible)
    assert.are.equal("红名", fx.byName.label_fxBannerTag.Text)
    assert.are.equal("红名降临：Alice 达成5连杀！", fx.byName.label_fxBanner.Text)
    assert.are.equal(0, #fx.sounds, "红名降临不再走无句柄 PlayLocalSound")
    assert.are.equal(1, #fx.soundUnits)
    local soundUnit = fx.soundUnits[1]
    assert.are.equal("official://audio/5793", soundUnit.SoundId)
    assert.are.equal("2D", soundUnit.SoundType)
    assert.are.equal(100, soundUnit.Volume)
    assert.are.equal(1, soundUnit.plays)
    assert.are.equal(1, soundUnit.Ended:count())
    assert.are.equal(1, soundUnit.Stopped:count())
    assert.are_not.equal("official://audio/5331", soundUnit.SoundId)

    fx.fxSignal:Fire({ events = {
      { type = "player_kill", killerId = "observer", victimId = "routine", multiKillCount = 1 },
    } })
    assert.are.equal("红名降临：Alice 达成5连杀！", fx.byName.label_fxBanner.Text)

    fx.fxSignal:Fire({ events = {
      {
        type = "loot_drop_pickup",
        userId = "observer",
        rewardKind = "upgrade",
        rewardId = "blade_level",
        dropType = Config.UPGRADE_TYPE.BLADE_LEVEL,
      },
    } })
    assert.are.equal("红名降临：Alice 达成5连杀！", fx.byName.label_fxBanner.Text)
  end)

  it("反序五杀→红名降临时丢弃重复音频但 HUD 顶部红名横幅照常显示", function()
    local fx = make_env({ isStudio = false, startTime = 100.0, localUserId = "p1" })
    ClientInit.start({ env = fx.env, isStudio = false })

    fx.set_time(100.0)
    fx.fxSignal:Fire({ events = {
      { type = "player_kill", killerId = "p1", victimId = "red", multiKillCount = 5 },
    } })
    fx.frameSignal:Fire()
    assert.are.equal(2, #fx.soundUnits, "五杀复合 cue 起播")
    assert.are.equal("official://audio/7533", fx.soundUnits[1].SoundId)
    assert.are.equal("official://audio/5793", fx.soundUnits[2].SoundId)

    local beforeEnter = #fx.soundUnits
    fx.set_time(100.1)
    fx.fxSignal:Fire({ events = {
      {
        type = "red_name_enter",
        userId = "p1",
        nickname = "Alice",
        killStreak = 5,
        msg = "红名降临：Alice 达成5连杀！",
      },
    } })
    fx.frameSignal:Fire()
    assert.are.equal(beforeEnter, #fx.soundUnits, "反序重复红名降临音频须被去重")
    assert.is_true(fx.byName.panel_fxBanner.Visible, "HUD 顶部红名横幅照常显示")
    assert.are.equal("红名", fx.byName.label_fxBannerTag.Text)
    assert.are.equal("红名降临：Alice 达成5连杀！", fx.byName.label_fxBanner.Text)
    assert.are.equal(0, fx.soundUnits[1].stops)
    assert.are.equal(0, fx.soundUnits[2].stops)
    assert.is_false(fx.soundUnits[1].destroyed)
    assert.is_false(fx.soundUnits[2].destroyed)
  end)

  it("synchronized Red Name attributes attach update and clean up 3D badges for self and nearby players", function()
    local fx = make_env({ isStudio = false, startTime = 100.0, localUserId = "p1" })
    local remoteAttrs = {
      [Config.ATTRS.STATE] = Config.PLAYER_STATE.ALIVE,
      [Config.ATTRS.IS_RED_NAME] = true,
      [Config.ATTRS.KILL_STREAK] = 7,
      [Config.ATTRS.DISPLAY_NAME] = "Bob",
    }
    local remoteChar = {
      Name = "Player_remote",
      Parent = true,
      GetPosition = function() return { x = 5.0, y = 2.0, z = 0.0 } end,
      GetAttribute = function(_, key) return remoteAttrs[key] end,
      GetAttributeChangedSignal = function() return make_countable_signal() end,
    }
    fx.players[#fx.players + 1] = { UserId = "remote", Character = remoteChar }
    fx.set_attr(Config.ATTRS.IS_RED_NAME, true)
    fx.set_attr(Config.ATTRS.KILL_STREAK, 5)
    fx.set_attr(Config.ATTRS.DISPLAY_NAME, "Alice")
    ClientInit.start({ env = fx.env, isStudio = false })

    fx.frameSignal:Fire()
    assert.are.equal(2, #fx.sceneNodes)
    local texts = {}
    for _, badge in ipairs(fx.sceneNodes) do
      assert.is_true(badge.inheritVisible)
      local label = badge.node.children[1]
      assert.is_not_nil(label)
      texts[label.Text] = true
      assert.is_true(label.TextColor.r > label.TextColor.g)
    end
    assert.is_true(texts["Alice [5]"])
    assert.is_true(texts["Bob [7]"])

    fx.set_attr(Config.ATTRS.KILL_STREAK, 6)
    fx.frameSignal:Fire()
    assert.are.equal(2, #fx.sceneNodes)
    assert.is_true(texts["Alice [5]"])
    assert.are.equal("Alice [6]", fx.sceneNodes[1].node.children[1].Text)

    fx.players[2] = nil
    fx.frameSignal:Fire()
    assert.is_true(fx.sceneNodes[2].node.removed)
    assert.is_true(fx.sceneNodes[2].node.destroyed)
    assert.is_false(fx.sceneNodes[2].node.Visible)
    fx.set_attr(Config.ATTRS.STATE, Config.PLAYER_STATE.DEAD)
    fx.set_attr(Config.ATTRS.IS_RED_NAME, false)
    fx.set_attr(Config.ATTRS.KILL_STREAK, 0)
    fx.frameSignal:Fire()
    assert.is_true(fx.sceneNodes[1].node.removed)
    assert.is_true(fx.sceneNodes[1].node.destroyed)
    assert.is_false(fx.sceneNodes[1].node.Visible)
  end)

  it("头顶击杀/多杀提示不受伤害飘字挤占，升级逐级放大并在 3.0 秒后自动销毁", function()
    local fx = make_env({ isStudio = false, startTime = 100.0, localUserId = "p1" })
    ClientInit.start({ env = fx.env, isStudio = false })

    fx.fxSignal:Fire({ events = {
      { type = "player_kill", killerId = "p1", victimId = "v2", multiKillCount = 2 },
    } })
    fx.frameSignal:Fire()
    local doubleFontSize = fx.byName.KillCalloutText.FontSize

    for i = 1, 14 do
      fx.fxSignal:Fire({ events = {
        { type = "player_hit", attackerId = "p1", victimId = "target", damage = i, maxHealth = 100 },
      } })
    end
    fx.frameSignal:Fire()
    assert.are.equal("双杀！", fx.byName.KillCalloutText.Text)

    fx.set_time(100.20)
    fx.fxSignal:Fire({ events = {
      { type = "player_kill", killerId = "p1", victimId = "v3", multiKillCount = 3 },
    } })
    fx.frameSignal:Fire()
    assert.are.equal("三杀！", fx.byName.KillCalloutText.Text)
    assert.is_true(fx.byName.KillCalloutText.FontSize > doubleFontSize, "档位字体须逐级放大")

    fx.fxSignal:Fire({ events = {
      {
        type = "player_kill",
        killerId = "p1",
        victimId = "coalesced",
        multiKillCount = 4,
        suppressMultiKillPresentation = true,
      },
    } })
    fx.frameSignal:Fire()
    assert.are.equal("三杀！", fx.byName.KillCalloutText.Text)

    fx.set_time(103.10)
    fx.frameSignal:Fire()
    assert.is_false(fx.sceneNodes[1].node.destroyed)
    fx.set_time(103.25)
    fx.frameSignal:Fire()
    assert.is_true(fx.sceneNodes[1].node.removed)
    assert.is_true(fx.sceneNodes[1].node.destroyed)
    assert.is_false(fx.sceneNodes[1].node.Visible)
  end)

  it("首帧前初始 localUserId 为空时，状态与特效消息分发前即时回填 localUserId", function()
    local fx1 = make_env({ isStudio = false, startTime = 100.0, allowNilLocalUserId = true })
    local r1 = ClientInit.start({ env = fx1.env, isStudio = false })
    assert.is_nil(r1.hud.signals.localUserId:now())

    fx1.players[1].UserId = "p_late_state"
    fx1.stateSignal:Fire(Protocol.build_room_leaderboards_payload({
      serverTime = 100.1,
      leaderUserId = "p_other",
      leader = { userId = "p_other", name = "King", kills = 8 },
      killBoard = {
        { userId = "p_other", name = "King", kills = 8 },
        { userId = "p_late_state", name = "LateSelf", kills = 3 },
      },
      respawnBoard = {},
    }))
    assert.are.equal("p_late_state", r1.hud.signals.localUserId:now())
    r1.views.leaderboard:Open("kill")
    assert.are.equal("我", fx1.byName.label_rowTag_2.Text)
    ClientInit.Destroy()

    local fx2 = make_env({ isStudio = false, startTime = 100.0, allowNilLocalUserId = true })
    local r2 = ClientInit.start({ env = fx2.env, isStudio = false })
    assert.is_nil(r2.hud.signals.localUserId:now())

    fx2.players[1].UserId = "p_late_fx"
    fx2.fxSignal:Fire({
      events = {
        { type = "player_kill", killerId = "p_late_fx", victimId = "v2", multiKillCount = 2 },
      },
    })
    fx2.frameSignal:Fire()
    assert.are.equal("p_late_fx", r2.hud.signals.localUserId:now())
    assert.are.equal("双杀！", fx2.byName.KillCalloutText.Text)
  end)

  it("1..4 杀原地复用白字深描边居中标、升红名原地切换红字大号更高标、击杀提示同样原地抬高不重合，阵亡即清零", function()
    local VisualAssets = require("client.ui_kit.api").VisualAssets
    local fx = make_env({ isStudio = false, startTime = 100.0, localUserId = "p1" })
    fx.set_attr(Config.ATTRS.DISPLAY_NAME, "Alice")
    fx.set_attr(Config.ATTRS.KILL_STREAK, 1)
    fx.set_attr(Config.ATTRS.IS_RED_NAME, false)
    ClientInit.start({ env = fx.env, isStudio = false })

    assert.is_true(VisualAssets.HELD_ITEM_OFFSET_Y < VisualAssets.KILL_STREAK_BADGE.offsetY)
    assert.is_true(VisualAssets.HELD_ITEM_OFFSET_Y < VisualAssets.RED_NAME_BADGE.offsetY)
    for itemId, itemVis in pairs(VisualAssets.HELD_ITEM_VISUALS) do
      assert.is_true(itemVis.offsetY < VisualAssets.KILL_STREAK_BADGE.offsetY, itemId .. " 道具与普通名牌纵向错开")
      assert.is_true(itemVis.offsetY < VisualAssets.RED_NAME_BADGE.offsetY, itemId .. " 道具与红名名牌纵向错开")
    end

    fx.frameSignal:Fire()
    assert.are.equal(1, #fx.sceneNodes)
    local normalBadgeNode = fx.sceneNodes[1]
    local normalBadgeLabel = normalBadgeNode.node.children[1]
    assert.is_not_nil(normalBadgeLabel)
    assert.are.equal("Alice [1]", normalBadgeLabel.Text)
    assert.are.equal(255, normalBadgeLabel.TextColor.r)
    assert.are.equal(255, normalBadgeLabel.TextColor.g)
    assert.are.equal(255, normalBadgeLabel.TextColor.b)
    assert.is_true(normalBadgeLabel.OutlineEnabled)
    assert.is_not_nil(normalBadgeLabel.OutlineColor)
    assert.is_true(normalBadgeLabel.OutlineColor.r <= 40 and normalBadgeLabel.OutlineColor.g <= 40 and normalBadgeLabel.OutlineColor.b <= 40)
    assert.is_near(0.5, normalBadgeLabel.Anchor.x, 1e-6)
    assert.is_near(0.5, normalBadgeLabel.Anchor.y, 1e-6)
    assert.are.equal("Center", normalBadgeLabel.TextHorizontalAlignment)
    assert.are.equal("Center", normalBadgeLabel.TextVerticalAlignment)
    assert.are.equal(VisualAssets.KILL_STREAK_BADGE.fontSize, normalBadgeLabel.FontSize)
    assert.is_near(VisualAssets.KILL_STREAK_BADGE.offsetY, normalBadgeNode.offset.y, 1e-6)

    fx.fxSignal:Fire({ events = {
      { type = "player_kill", killerId = "p1", victimId = "v1", multiKillCount = 1 },
    } })
    fx.frameSignal:Fire()
    assert.are.equal(2, #fx.sceneNodes)
    local normalCalloutNode = fx.sceneNodes[2]
    local normalCalloutLabel = normalCalloutNode.node.children[1]
    assert.is_not_nil(normalCalloutLabel)
    assert.are.equal("击杀！", normalCalloutLabel.Text)
    assert.is_near(0.5, normalCalloutLabel.Anchor.x, 1e-6)
    assert.is_near(0.5, normalCalloutLabel.Anchor.y, 1e-6)
    assert.are.equal("Center", normalCalloutLabel.TextHorizontalAlignment)
    assert.are.equal("Center", normalCalloutLabel.TextVerticalAlignment)
    assert.is_not_nil(normalCalloutLabel.OutlineColor)
    assert.is_true(normalCalloutLabel.OutlineColor.r <= 40 and normalCalloutLabel.OutlineColor.g <= 40 and normalCalloutLabel.OutlineColor.b <= 40)
    assert.is_near(VisualAssets.KILL_CALLOUT.offsetY, normalCalloutNode.offset.y, 1e-6)
    assert.is_true(normalCalloutNode.offset.y > normalBadgeNode.offset.y)

    fx.set_attr(Config.ATTRS.KILL_STREAK, 5)
    fx.set_attr(Config.ATTRS.IS_RED_NAME, true)
    fx.set_time(101.0)
    fx.fxSignal:Fire({ events = {
      { type = "player_kill", killerId = "p1", victimId = "v5", multiKillCount = 5 },
    } })
    fx.frameSignal:Fire()

    assert.are.equal(2, #fx.sceneNodes, "升红名原地复用名牌与击杀提示节点，不得重建")
    assert.is_false(normalBadgeNode.node.destroyed)
    assert.is_false(normalCalloutNode.node.destroyed)
    assert.are.equal(normalBadgeNode, fx.sceneNodes[1])
    assert.are.equal(normalCalloutNode, fx.sceneNodes[2])

    assert.are.equal("Alice [5]", normalBadgeLabel.Text)
    assert.is_true(normalBadgeLabel.TextColor.r > normalBadgeLabel.TextColor.g)
    assert.are.equal(VisualAssets.RED_NAME_BADGE.fontSize, normalBadgeLabel.FontSize)
    assert.is_true(VisualAssets.RED_NAME_BADGE.fontSize > VisualAssets.KILL_STREAK_BADGE.fontSize)
    assert.is_near(VisualAssets.RED_NAME_BADGE.offsetY, normalBadgeNode.node.Position.y, 1e-6)

    assert.are.equal("五杀！", normalCalloutLabel.Text)
    assert.is_near(
      VisualAssets.KILL_CALLOUT.redNameOffsetY,
      normalCalloutNode.node.Position.y,
      1e-6
    )
    assert.is_true(normalCalloutNode.node.Position.y > normalBadgeNode.node.Position.y)
    assert.is_true(normalCalloutNode.node.Position.y - normalBadgeNode.node.Position.y >= 0.5)

    fx.set_attr(Config.ATTRS.STATE, Config.PLAYER_STATE.DEAD)
    fx.set_attr(Config.ATTRS.KILL_STREAK, 0)
    fx.set_attr(Config.ATTRS.IS_RED_NAME, false)
    fx.frameSignal:Fire()
    assert.is_true(normalBadgeNode.node.removed)
    assert.is_true(normalBadgeNode.node.destroyed)
    assert.is_false(normalBadgeNode.node.Visible)
    assert.is_true(normalCalloutNode.node.removed)
    assert.is_true(normalCalloutNode.node.destroyed)
    assert.is_false(normalCalloutNode.node.Visible)
  end)

  it("他人 0 连杀显示纯显示名、本地玩家 0 连杀隐藏，连杀与红名跃迁原地复用节点并按标量脏检更新，视距外与阵亡销毁回收", function()
    local VisualAssets = require("client.ui_kit.api").VisualAssets
    local fx = make_env({ isStudio = false, startTime = 100.0, localUserId = "p1" })
    fx.set_attr(Config.ATTRS.DISPLAY_NAME, "Alice")
    fx.set_attr(Config.ATTRS.KILL_STREAK, 0)
    fx.set_attr(Config.ATTRS.IS_RED_NAME, false)

    local remoteAttrs = {
      [Config.ATTRS.STATE] = Config.PLAYER_STATE.ALIVE,
      [Config.ATTRS.IS_RED_NAME] = false,
      [Config.ATTRS.KILL_STREAK] = 0,
      [Config.ATTRS.DISPLAY_NAME] = "小蛋",
    }
    local remotePos = { x = 6.0, y = 2.0, z = 0.0 }
    local remoteSignals = {}
    local function set_remote_attr(key, value)
      remoteAttrs[key] = value
      if remoteSignals[key] then
        remoteSignals[key]:Fire(value)
      end
    end
    local remoteChar = {
      Name = "Bot_remote",
      Parent = true,
      Controller = {
        DisplayDistanceType = 1,
        HPBarShowMode = 2,
      },
      GetPosition = function() return remotePos end,
      GetAttribute = function(_, key) return remoteAttrs[key] end,
      GetAttributeChangedSignal = function(_, key)
        local sig = remoteSignals[key]
        if not sig then
          sig = make_countable_signal()
          remoteSignals[key] = sig
        end
        return sig
      end,
    }
    fx.players[#fx.players + 1] = { UserId = "remote", Character = remoteChar }

    ClientInit.start({ env = fx.env, isStudio = false })
    fx.frameSignal:Fire()

    assert.are.equal(0, fx.localChar.Controller.DisplayDistanceType, "本地玩家发现时兜底关闭原生头顶名称")
    assert.are.equal(0, fx.localChar.Controller.HPBarShowMode, "本地玩家发现时兜底关闭原生血条")
    assert.are.equal(0, remoteChar.Controller.DisplayDistanceType, "远端玩家发现时兜底关闭原生头顶名称")
    assert.are.equal(0, remoteChar.Controller.HPBarShowMode, "远端玩家发现时兜底关闭原生血条")

    assert.are.equal(1, #fx.sceneNodes, "本地玩家 0 连杀隐藏，仅他人显示名牌")
    local remoteBadge = fx.sceneNodes[1]
    local remoteLabel = remoteBadge.node.children[1]
    assert.are.equal(remoteChar, remoteBadge.unit)
    assert.is_true(remoteBadge.inheritVisible)
    assert.is_near(VisualAssets.CLIENT_VIEW_DISTANCE, remoteBadge.nodeInfo.MaxVisibleDistance, 1e-6)
    assert.are.equal("小蛋", remoteLabel.Text)
    assert.are.equal(255, remoteLabel.TextColor.r)
    assert.are.equal(255, remoteLabel.TextColor.g)
    assert.are.equal(255, remoteLabel.TextColor.b)
    assert.are.equal(VisualAssets.KILL_STREAK_BADGE.fontSize, remoteLabel.FontSize)
    assert.is_near(VisualAssets.KILL_STREAK_BADGE.offsetY, remoteBadge.node.Position.y, 1e-6)

    set_remote_attr(Config.ATTRS.KILL_STREAK, 2)
    fx.frameSignal:Fire()
    assert.are.equal(1, #fx.sceneNodes, "连杀变化原地复用名牌不得重建")
    assert.are.equal(remoteBadge, fx.sceneNodes[1])
    assert.are.equal(remoteLabel, remoteBadge.node.children[1])
    assert.are.equal("小蛋 [2]", remoteLabel.Text)
    assert.is_false(remoteBadge.node.destroyed)

    set_remote_attr(Config.ATTRS.KILL_STREAK, 5)
    set_remote_attr(Config.ATTRS.IS_RED_NAME, true)
    fx.frameSignal:Fire()
    assert.are.equal(1, #fx.sceneNodes, "升红名原地复用同一节点不得销毁重建")
    assert.are.equal(remoteBadge, fx.sceneNodes[1])
    assert.are.equal(remoteLabel, remoteBadge.node.children[1])
    assert.are.equal("小蛋 [5]", remoteLabel.Text)
    assert.is_true(remoteLabel.TextColor.r > remoteLabel.TextColor.g)
    assert.are.equal(VisualAssets.RED_NAME_BADGE.fontSize, remoteLabel.FontSize)
    assert.is_near(VisualAssets.RED_NAME_BADGE.offsetY, remoteBadge.node.Position.y, 1e-6)
    assert.is_false(remoteBadge.node.destroyed)

    fx.set_attr(Config.ATTRS.KILL_STREAK, 1)
    fx.frameSignal:Fire()
    assert.are.equal(2, #fx.sceneNodes)
    local localBadge = fx.sceneNodes[2]
    local localLabel = localBadge.node.children[1]
    assert.are.equal(fx.localChar, localBadge.unit)
    assert.are.equal("Alice [1]", localLabel.Text)
    assert.is_near(VisualAssets.KILL_STREAK_BADGE.offsetY, localBadge.node.Position.y, 1e-6)

    fx.set_attr(Config.ATTRS.KILL_STREAK, 5)
    fx.set_attr(Config.ATTRS.IS_RED_NAME, true)
    fx.frameSignal:Fire()
    assert.are.equal(2, #fx.sceneNodes, "本地玩家升红名原地复用")
    assert.are.equal(localBadge, fx.sceneNodes[2])
    assert.are.equal(localLabel, localBadge.node.children[1])
    assert.are.equal("Alice [5]", localLabel.Text)
    assert.is_true(localLabel.TextColor.r > localLabel.TextColor.g)
    assert.are.equal(VisualAssets.RED_NAME_BADGE.fontSize, localLabel.FontSize)
    assert.is_near(VisualAssets.RED_NAME_BADGE.offsetY, localBadge.node.Position.y, 1e-6)

    remotePos.x = 80.0
    fx.frameSignal:Fire()
    assert.are.equal(2, #fx.sceneNodes, "超 60m 视距外销毁名牌")
    assert.is_false(remoteBadge.node.Visible)
    assert.is_true(remoteBadge.node.removed)
    assert.is_true(remoteBadge.node.destroyed)

    remotePos.x = 12.0
    fx.frameSignal:Fire()
    assert.are.equal(3, #fx.sceneNodes)
    local reenteredBadge = fx.sceneNodes[3]
    local reenteredLabel = reenteredBadge.node.children[1]
    assert.are.equal("小蛋 [5]", reenteredLabel.Text)
    assert.is_true(reenteredLabel.TextColor.r > reenteredLabel.TextColor.g)

    set_remote_attr(Config.ATTRS.STATE, Config.PLAYER_STATE.DEAD)
    fx.set_attr(Config.ATTRS.STATE, Config.PLAYER_STATE.DEAD)
    fx.set_attr(Config.ATTRS.KILL_STREAK, 0)
    fx.set_attr(Config.ATTRS.IS_RED_NAME, false)
    fx.frameSignal:Fire()
    assert.is_false(localBadge.node.Visible)
    assert.is_true(localBadge.node.removed)
    assert.is_true(localBadge.node.destroyed)
    assert.is_false(reenteredBadge.node.Visible)
    assert.is_true(reenteredBadge.node.removed)
    assert.is_true(reenteredBadge.node.destroyed)

    set_remote_attr(Config.ATTRS.STATE, Config.PLAYER_STATE.ALIVE)
    set_remote_attr(Config.ATTRS.KILL_STREAK, 0)
    set_remote_attr(Config.ATTRS.IS_RED_NAME, false)
    fx.set_attr(Config.ATTRS.STATE, Config.PLAYER_STATE.ALIVE)
    fx.frameSignal:Fire()
    assert.are.equal(4, #fx.sceneNodes, "阵亡销毁后重入视野按当前 0 连杀新建纯显示名")
    local respawnedBadge = fx.sceneNodes[4]
    local respawnedLabel = respawnedBadge.node.children[1]
    assert.are.equal("小蛋", respawnedLabel.Text)
    assert.are.equal(255, respawnedLabel.TextColor.r)
    assert.are.equal(255, respawnedLabel.TextColor.g)
    assert.are.equal(255, respawnedLabel.TextColor.b)
    assert.are.equal(VisualAssets.KILL_STREAK_BADGE.fontSize, respawnedLabel.FontSize)
    assert.is_near(VisualAssets.KILL_STREAK_BADGE.offsetY, respawnedBadge.node.Position.y, 1e-6)
  end)

  it("EUITextLabel 创建失败时 sync_red_name_badge 与 sync_kill_callout 均完整销毁孤儿 SceneNode", function()
    local WorldAdapter = require("client.world_fx.api").WorldAdapter
    local fx = make_env({ isStudio = false, startTime = 100.0, localUserId = "p1" })
    local worldSvc = fx.env.game:GetService("World")
    local origCreateUnit = worldSvc.CreateUnit
    worldSvc.CreateUnit = function(selfSvc, className, desc)
      if className == "EUITextLabel" then
        error("mock label create failure")
      end
      return origCreateUnit(selfSvc, className, desc)
    end

    local adapter = WorldAdapter.new({ env = fx.env, isStudio = false })
    adapter.visuals.begin_frame()
    assert.is_false(adapter.visuals.sync_red_name_badge("p1", "Alice", 2, false))
    assert.is_false(adapter.visuals.sync_kill_callout("p1", "击杀！", 56, false))
    adapter.visuals.end_frame()

    assert.are.equal(2, #fx.sceneNodes)
    for i = 1, 2 do
      assert.is_false(fx.sceneNodes[i].node.Visible)
      assert.is_true(fx.sceneNodes[i].node.removed)
      assert.is_true(fx.sceneNodes[i].node.destroyed)
    end
    adapter.destroy()
  end)

  it("bootstrap 跟踪世界创建双招按钮时 TouchEnabled 只由统一入口写回一次", function()
    local fx = make_env({ isStudio = true, startTime = 100.0 })
    local worldSvc = fx.env.game:GetService("World")
    local origCreateUnit = worldSvc.CreateUnit
    local touchWrites = {}
    worldSvc.CreateUnit = function(selfSvc, className, desc)
      local unit = origCreateUnit(selfSvc, className, desc)
      if className == "EUIButton" and type(desc) == "table"
        and (desc.Name == "btn_skillExpand" or desc.Name == "btn_skillDefense")
      then
        touchWrites[desc.Name] = 0
        local name = desc.Name
        local proxy
        proxy = setmetatable({}, {
          __index = function(_, k)
            local v = unit[k]
            if type(v) == "function" then
              return function(selfArg, ...)
                if selfArg == proxy then
                  return v(unit, ...)
                end
                return v(selfArg, ...)
              end
            end
            return v
          end,
          __newindex = function(_, k, v)
            if k == "TouchEnabled" then
              touchWrites[name] = touchWrites[name] + 1
            end
            unit[k] = v
          end,
        })
        return proxy
      end
      return unit
    end

    ClientInit.start({ env = fx.env, isStudio = true })
    assert.is_not_nil(touchWrites.btn_skillExpand)
    assert.is_not_nil(touchWrites.btn_skillDefense)
    assert.are.equal(1, touchWrites.btn_skillExpand, "btn_skillExpand 初始化 TouchEnabled 写入次数")
    assert.are.equal(1, touchWrites.btn_skillDefense, "btn_skillDefense 初始化 TouchEnabled 写入次数")
    ClientInit.Destroy()
  end)

  it("RespawnHudMemo 截断阵亡等待期无关 hud_stats 重绘并精准响应商城消费字段", function()
    local fx = make_env({ isStudio = true, startTime = 100.0 })
    local renderer = ClientInit.start({ env = fx.env, isStudio = true })

    local calls = {}
    local origRespawn = renderer.views.respawn.UpdateRespawn
    local origRespawnTick = renderer.views.respawn.UpdateRespawnTick
    local fullCalls = 0
    renderer.views.respawn.UpdateRespawn = function(selfView, rs, hs)
      fullCalls = fullCalls + 1
      calls[#calls + 1] = { rs = rs, hs = hs }
      return origRespawn(selfView, rs, hs)
    end
    renderer.views.respawn.UpdateRespawnTick = function(selfView, rs, hs)
      calls[#calls + 1] = { rs = rs, hs = hs }
      return origRespawnTick(selfView, rs, hs)
    end

    local NIL = {}
    local perm = { lv = 1, cnt = 1, spd = 0, len = 0, move = 0, hp = 0 }
    local run = { lv = 2, cnt = 1, spd = 0, len = 0, move = 0, hp = 0 }
    local function dead_hud(overrides)
      local p = {
        kind = "hud_stats",
        state = Config.PLAYER_STATE.DEAD,
        bladeLevel = 4,
        bladeMaxDur = 30,
        bladeCount = 6,
        aliveBladeCount = 0,
        bladeSpeedDeg = 120,
        bladeLength = 4.0,
        walkSpeed = 6.0,
        moveSteps = 2,
        hpSteps = 1,
        deathId = "p1#1",
        health = 0,
        maxHealth = 200,
        invulnerableRemain = 0.0,
        protectedRemain = 0.0,
        stunRemain = 0.0,
        slowRemain = 0.0,
        speedBoostRemain = 0.0,
        reforgeRemain = 0.0,
        isInvulnerable = false,
        isProtected = false,
        isStunned = false,
        isSlowed = false,
        isSpeedBoosted = false,
        heldItem = "Snowball",
        canUseHeldItem = false,
        killCount = 3,
        isLeader = false,
        respawnCount = 1,
        respawnRemain = 10.0,
        permRespawnCharmCount = 1,
        permStats = perm,
        runStats = run,
        caps = {},
      }
      for k, v in pairs(overrides or {}) do
        if v == NIL then
          p[k] = nil
        else
          p[k] = v
        end
      end
      return p
    end

    fx.stateSignal:Fire(dead_hud())
    fx.stateSignal:Fire({
      kind = "respawn_state",
      serverTime = 100.0,
      visible = true,
      state = Config.PLAYER_STATE.DEAD,
      respawnRemain = 10.0,
      respawnTotal = 12.0,
      displaySeconds = 10,
      respawnCount = 1,
      permRespawnCharmCount = 1,
      permStats = perm,
      preDeathStats = Protocol.normalize_pre_death_stats({
        bladeLevel = 4, bladeCount = 6, maxHealth = 200, heldItem = "Snowball",
      }, perm, run),
      isPaused = false,
      pauseRemain = 0.0,
    })
    assert.are.equal(1, #calls)
    local initialSnap = calls[1].rs

    calls = {}
    local unrelatedHudEvents = 0
    renderer.hud.signals.hudStats:subscribe(function()
      unrelatedHudEvents = unrelatedHudEvents + 1
    end)
    fx.stateSignal:Fire(dead_hud({ isLeader = true, health = 10, aliveBladeCount = 2 }))
    fx.stateSignal:Fire(dead_hud({ isLeader = false, reforgeRemain = 2.5, invulnerableRemain = 1.0, isInvulnerable = true }))
    fx.stateSignal:Fire(dead_hud({ protectedRemain = 3.0, isProtected = true, stunRemain = 0.5, isStunned = true }))
    fx.stateSignal:Fire(dead_hud({ respawnRemain = 7.2, canUseHeldItem = true, caps = { bladeLevel = true } }))
    assert.is_true(unrelatedHudEvents >= 4 and unrelatedHudEvents <= 4, "无关状态包须真实送达状态仓，实际: " .. tostring(unrelatedHudEvents))
    assert.are.equal(0, #calls, "阵亡等待期无关 hud_stats 变化须被 RespawnHudMemo 严格截断")

    local killHud = dead_hud({ killCount = 4 })
    fx.stateSignal:Fire(killHud)
    assert.are.equal(1, #calls)
    assert.are.equal(killHud, calls[1].hs)
    assert.is_not_nil(fx.byName.label_respawnSummary.Text:find("4 击杀", 1, true))

    calls = {}
    fx.stateSignal:Fire(dead_hud({ killCount = 4, heldItem = "" }))
    assert.are.equal(1, #calls)
    fx.stateSignal:Fire(dead_hud({ killCount = 4, heldItem = NIL }))
    assert.are.equal(2, #calls, "heldItem 空串与 nil 切换须触发刷新")

    calls = {}
    fx.stateSignal:Fire(dead_hud({ killCount = 4, runStats = { lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 } }))
    assert.are.equal(1, #calls)
    fx.stateSignal:Fire(dead_hud({ killCount = 4, runStats = NIL }))
    assert.are.equal(2, #calls, "runStats 全零表与缺省切换须触发刷新")

    calls = {}
    fx.stateSignal:Fire(dead_hud({ killCount = 4, permStats = { lv = 2, cnt = 1, spd = 0, len = 0, move = 0, hp = 0 } }))
    assert.are.equal(1, #calls)
    fx.stateSignal:Fire(dead_hud({ killCount = 4, permRespawnCharmCount = 2 }))
    assert.are.equal(2, #calls, "减时卡数量变化须触发刷新")

    calls = {}
    fullCalls = 0
    fx.set_time(100.2)
    fx.frameSignal:Fire()
    assert.are.equal(1, #calls)
    assert.are.equal(0, fullCalls, "纯倒计时步进走轻量刷新不触发全量商城重绘")
    assert.are.equal(initialSnap, calls[1].rs)
    assert.is_near(9.8, initialSnap.respawnRemain, 1e-6)
    assert.is_near(9.8, calls[1].rs.respawnRemain, 1e-6)
  end)

  it("RespawnHudMemo 响应复活可见期 step_frame 原地临时移速到期，并保持无关实时计时零商城重绘", function()
    local fx = make_env({ isStudio = true, startTime = 100.0 })
    local renderer = ClientInit.start({ env = fx.env, isStudio = true })

    local calls = {}
    local origRespawn = renderer.views.respawn.UpdateRespawn
    renderer.views.respawn.UpdateRespawn = function(selfView, rs, hs)
      calls[#calls + 1] = { rs = rs, hs = hs }
      return origRespawn(selfView, rs, hs)
    end

    local perm = { lv = 1, cnt = 1, spd = 0, len = 0, move = 0, hp = 0 }
    local run = { lv = 2, cnt = 1, spd = 0, len = 0, move = 0, hp = 0 }
    fx.stateSignal:Fire({
      kind = "respawn_state",
      serverTime = 100.0,
      visible = true,
      state = Config.PLAYER_STATE.DEAD,
      respawnRemain = 0.0,
      respawnTotal = 12.0,
      displaySeconds = 0,
      respawnCount = 1,
      permRespawnCharmCount = 1,
      permStats = perm,
      preDeathStats = Protocol.normalize_pre_death_stats({
        bladeLevel = 4, bladeCount = 6, maxHealth = 200, heldItem = "Snowball",
      }, perm, run),
      isPaused = false,
      pauseRemain = 0.0,
    })
    fx.stateSignal:Fire({
      kind = "hud_stats",
      state = Config.PLAYER_STATE.DEAD,
      bladeLevel = 4,
      bladeMaxDur = 30,
      bladeCount = 6,
      aliveBladeCount = 0,
      bladeSpeedDeg = 120,
      bladeLength = 4.0,
      walkSpeed = 6.0,
      moveSteps = 2,
      hpSteps = 1,
      deathId = "p1#1",
      health = 0,
      maxHealth = 200,
      slowRemain = 2.0,
      speedBoostRemain = 0.0,
      isSlowed = true,
      isSpeedBoosted = false,
      heldItem = "Snowball",
      killCount = 3,
      respawnCount = 1,
      respawnRemain = 0.0,
      permRespawnCharmCount = 1,
      permStats = perm,
      runStats = run,
      caps = {},
    })
    assert.is_true(#calls >= 1)
    local baseMemo = renderer.hud.signals.respawnHudMemo:now()

    calls = {}
    fx.set_attr(Config.ATTRS.SLOW_END, 102.0)
    fx.set_time(102.5)
    fx.frameSignal:Fire()
    assert.is_false(renderer.hud.signals.hudStats:now().isSlowed)
    assert.is_near(0.0, renderer.hud.signals.hudStats:now().slowRemain, 1e-9)
    assert.are_not.equal(baseMemo, renderer.hud.signals.respawnHudMemo:now(), "原地清除临时移速后商城指纹须更新")
    assert.are.equal(1, #calls, "原地临时移速到期须立即触发商城面板刷新")

    calls = {}
    local timerEvents = 0
    renderer.hud.signals.hudTimersTick:subscribe(function()
      timerEvents = timerEvents + 1
    end)
    fx.set_attr(Config.ATTRS.INVULNERABLE_END, 110.0)
    fx.set_time(102.6)
    fx.frameSignal:Fire()
    assert.is_true(timerEvents >= 1 and timerEvents <= 2, "无关实时计时变化须真实产生有限次 hudTimersTick，实际: " .. tostring(timerEvents))
    assert.are.equal(0, #calls, "与商城无关的实时计时变化不得触发商城重绘")
  end)

  it("单一视口布局驱动 4 视图重排，战斗 HUD 重排抛错不污染榜首箭头布局", function()
    local devW, devH = 1920, 1080
    local logged = {}
    local fx = make_env({ isStudio = true, startTime = 100.0 })
    fx.localPlayer.PlayerGui.EuiManager.GetDeviceResolution = function()
      return { x = devW, y = devH }
    end
    local camSvc = fx.env.game:GetService("CameraService")
    camSvc.ViewportSize = nil
    camSvc.WorldToScreenPoint = function(_, wp)
      if wp and wp.x > 10 then
        return { x = 3000, y = 540, z = 10 }, true
      end
      return { x = devW * 0.5, y = devH * 0.5, z = 10 }, true
    end

    local renderer = ClientInit.start({
      env = fx.env,
      isStudio = true,
      logger = { error = function(_, msg) logged[#logged + 1] = msg end },
    })

    renderer.views.hud.ApplyLayout = function()
      error("simulated hud layout error")
    end

    local received = {}
    local origRespawnApply = renderer.views.respawn.ApplyLayout
    renderer.views.respawn.ApplyLayout = function(selfView, layout)
      received.respawn = layout
      return origRespawnApply(selfView, layout)
    end
    local origLeaderboardApply = renderer.views.leaderboard.ApplyLayout
    renderer.views.leaderboard.ApplyLayout = function(selfView, layout)
      received.leaderboard = layout
      return origLeaderboardApply(selfView, layout)
    end
    local origGmApply = renderer.views.gm.ApplyLayout
    renderer.views.gm.ApplyLayout = function(selfView, layout)
      received.gm = layout
      return origGmApply(selfView, layout)
    end

    local capturedArrowSpec = nil
    local origArrow = renderer.views.hud.UpdateLeaderArrow
    renderer.views.hud.UpdateLeaderArrow = function(selfView, spec)
      capturedArrowSpec = spec
      return origArrow(selfView, spec)
    end

    fx.stateSignal:Fire({
      kind = "leader_state",
      leader = { userId = "p2", name = "King", killCount = 10, state = Config.PLAYER_STATE.ALIVE, x = 80.0, y = 2.0, z = 0.0 },
    })

    devW, devH = 2402, 1080
    fx.set_time(100.1)
    fx.frameSignal:Fire()

    assert.is_true(#logged >= 1, "HudView 重排异常须被记录")
    assert.are.equal(1920, renderer.views.hud.layout.sw, "HudView 重排抛错后仍停留在旧布局")
    assert.is_table(received.respawn)
    assert.are.equal(2402, received.respawn.sw)
    assert.are.equal(received.respawn, received.leaderboard)
    assert.are.equal(received.respawn, received.gm)
    assert.is_table(capturedArrowSpec)
    assert.is_true(capturedArrowSpec.visible)
    assert.is_true(capturedArrowSpec.clampedX > 1920, "榜首追踪须消费单一视口布局而非 HudView 内部布局")
  end)

  it("同帧视口尺寸变化与帧步进合并在同一 spoke.batch 内单次刷新", function()
    local fx = make_env({ isStudio = false, startTime = 100.0 })
    local devW, devH = 1920, 1080
    fx.localPlayer.PlayerGui.EuiManager.GetDeviceResolution = function()
      return { x = devW, y = devH }
    end
    local renderer = ClientInit.start({ env = fx.env, isStudio = false })
    renderer.hud:on_state_message({
      kind = "respawn_state",
      serverTime = 100.0,
      visible = true,
      state = Config.PLAYER_STATE.DEAD,
      respawnRemain = 10.0,
      respawnTotal = 12.0,
      displaySeconds = 10,
    })

    local respawnLayoutCalls = 0
    local remainSeenDuringLayout = nil
    local origApply = renderer.views.respawn.ApplyLayout
    renderer.views.respawn.ApplyLayout = function(selfView, layout)
      respawnLayoutCalls = respawnLayoutCalls + 1
      remainSeenDuringLayout = renderer.hud.signals.respawnState:now().respawnRemain
      return origApply(selfView, layout)
    end
    local respawnUpdateCalls = 0
    local respawnTickCalls = 0
    local origUpdate = renderer.views.respawn.UpdateRespawn
    local origUpdateTick = renderer.views.respawn.UpdateRespawnTick
    renderer.views.respawn.UpdateRespawn = function(selfView, rs, hs)
      respawnUpdateCalls = respawnUpdateCalls + 1
      return origUpdate(selfView, rs, hs)
    end
    renderer.views.respawn.UpdateRespawnTick = function(selfView, rs, hs)
      respawnTickCalls = respawnTickCalls + 1
      return origUpdateTick(selfView, rs, hs)
    end

    devW, devH = 2402, 1080
    fx.set_time(100.2)
    fx.frameSignal:Fire()

    assert.are.equal(1, respawnLayoutCalls, "同帧尺寸变化只触发一次重排")
    assert.is_near(9.8, remainSeenDuringLayout, 1e-6, "帧步进须在布局 Effect flush 前完成于同一批次")
    assert.are.equal(1, respawnUpdateCalls + respawnTickCalls, "同帧视口变化与帧步进合并后仅刷新一次")
    assert.are.equal(1, respawnTickCalls, "纯帧步进使用轻量倒计时刷新")
    assert.is_near(9.8, renderer.hud.signals.respawnState:now().respawnRemain, 1e-6)
  end)

  it("30Hz 帧循环直接读取 hud.signals.leaderState 驱动榜首箭头，无宽快照协议", function()
    local fx = make_env({ isStudio = false, startTime = 100.0, localUserId = "p1" })
    local r = ClientInit.start({ env = fx.env, isStudio = false })
    assert.is_nil(r.hud.get_snapshot)
    assert.is_nil(r.hud.on_state_change)

    local leaderNowCalls = 0
    local origLeaderNow = r.hud.signals.leaderState.now
    r.hud.signals.leaderState.now = function(...)
      leaderNowCalls = leaderNowCalls + 1
      return origLeaderNow(...)
    end

    local arrowCalls = 0
    local origUpdateArrow = r.views.hud.UpdateLeaderArrow
    r.views.hud.UpdateLeaderArrow = function(selfView, spec)
      arrowCalls = arrowCalls + 1
      return origUpdateArrow(selfView, spec)
    end

    fx.stateSignal:Fire({
      kind = "leader_state",
      leaderUserId = "p2",
      leader = {
        userId = "p2",
        name = "King",
        killCount = 5,
        x = 40,
        y = 2,
        z = 0,
      },
    })
    assert.are.equal("p2", r.hud.signals.leaderState:now().userId)

    for i = 1, 10 do
      fx.set_time(100.0 + i * (1 / 30))
      fx.frameSignal:Fire()
    end

    assert.are.equal(10, arrowCalls)
    assert.is_true(leaderNowCalls >= 10, "帧循环须直接消费只读榜首信号")
  end)

  it("远离视距且从未观察 lifeId 的玩家离场后，迟到旧 hit/kill 不得凭正数 lifeId 重建，正常重入仍受理", function()
    local fx = make_env({ isStudio = false, startTime = 100.0, localUserId = "p1" })
    local remoteAttrs = { [Config.ATTRS.STATE] = Config.PLAYER_STATE.ALIVE }
    local remoteChar = {
      Name = "Player_far",
      Parent = true,
      GetPosition = function() return { x = 999.0, y = 2.0, z = 999.0 } end,
      GetAttribute = function(_, key) return remoteAttrs[key] end,
      GetAttributeChangedSignal = function() return make_countable_signal() end,
    }
    local remotePlayer = { UserId = "far", Character = remoteChar }
    fx.players[#fx.players + 1] = remotePlayer
    local renderer = ClientInit.start({ env = fx.env, isStudio = false })
    local playersService = fx.env.game:GetService("Players")

    -- 不调用帧渲染（远离视距，快照不会观察该 UID），门控无此 UID 的 life 记录；玩家离场只留下 departedAt 墓碑
    fx.set_time(100.0)
    playersService.PlayerRemoving:Fire(remotePlayer)
    fx.players[#fx.players] = nil

    fx.set_time(101.0)
    local soundsBefore = #fx.sounds
    fx.fxSignal:Fire({ events = {
      { type = "player_hit", victimId = "far", attackerId = "p1", lifeId = 7, serverTime = 99.9, damage = 80, maxHealth = 100, x = 999, y = 2, z = 999 },
      { type = "player_kill", victimId = "far", killerId = "p1", lifeId = 7, serverTime = 100.0, multiKillCount = 2, x = 999, y = 2, z = 999 },
    } })
    assert.are.equal(soundsBefore, #fx.sounds)
    assert.are.equal(0.0, renderer.hitstopEnd)
    assert.is_nil(renderer.hitFlashes.far)
    assert.is_nil(renderer.killCallouts.p1)

    -- 旧 Character 的离场属性缓存不得再作为当前实体属性重新观察（即使还挂在旧 Player.Character）
    assert.is_nil(renderer._world.get_player_attrs("far"))

    -- 正常重入：同 UID 以新的当前 Character 重新加入且当前属性带更高 lifeId，后续同代 hit 恢复受理
    remoteAttrs[Config.ATTRS.LIFE_ID] = 8
    local remoteChar2 = {
      Name = "Player_far_2",
      Parent = true,
      GetPosition = function() return { x = 999.0, y = 2.0, z = 999.0 } end,
      GetAttribute = function(_, key) return remoteAttrs[key] end,
      GetAttributeChangedSignal = function() return make_countable_signal() end,
    }
    fx.players[#fx.players + 1] = { UserId = "far", Character = remoteChar2 }
    assert.are.equal(8, renderer._world.get_player_attrs("far")[Config.ATTRS.LIFE_ID])
    fx.set_time(105.0)
    fx.fxSignal:Fire({ events = {
      { type = "player_respawn", userId = "far", lifeId = 8, respawnCount = 1, serverTime = 105.0 },
    } })
    assert.is_nil(renderer.hitFlashes.far)
    fx.set_time(105.1)
    fx.fxSignal:Fire({ events = {
      { type = "player_hit", victimId = "far", attackerId = "p1", lifeId = 8, serverTime = 105.1, damage = 80, maxHealth = 100, x = 999, y = 2, z = 999 },
    } })
    assert.is_true(renderer.hitstopEnd > 105.1)
  end)

  it("相邻阻断：最后观察 life10 的远端在视距外真实 life11 复活后离场 t100，t99.5 的 life11 respawn/kill/hit/source 与 HUD 均不得复建，晚于离场才可重入", function()
    local fx = make_env({ isStudio = false, startTime = 100.0, localUserId = "p1" })
    local px = 5.0
    local remoteAttrs = {
      [Config.ATTRS.STATE] = Config.PLAYER_STATE.ALIVE,
      [Config.ATTRS.LIFE_ID] = 10,
      [Config.ATTRS.COUNT] = 4,
      [Config.ATTRS.MASK] = 15,
    }
    local remoteChar = {
      Name = "Player_near",
      Parent = true,
      GetPosition = function() return { x = px, y = 2.0, z = 0.0 } end,
      GetAttribute = function(_, key) return remoteAttrs[key] end,
      GetAttributeChangedSignal = function() return make_countable_signal() end,
    }
    local remotePlayer = { UserId = "near", Character = remoteChar }
    fx.players[#fx.players + 1] = remotePlayer
    local renderer = ClientInit.start({ env = fx.env, isStudio = false })
    local playersService = fx.env.game:GetService("Players")

    -- 近距帧先真实观察 life10
    fx.set_time(100.0)
    fx.frameSignal:Fire()
    assert.are.equal(10, renderer._eventGate.get_life("near"))

    -- 视距外真实 life11 复活：后续帧不再纳入快照观察，门控仍停在 life10
    px = 999.0
    remoteAttrs[Config.ATTRS.LIFE_ID] = 11
    fx.frameSignal:Fire()
    assert.are.equal(10, renderer._eventGate.get_life("near"))

    -- t100 真实离场；Player.Character 仍旧对象但离场属性缓存不得被当当前实体重新观察
    fx.set_time(100.0)
    playersService.PlayerRemoving:Fire(remotePlayer)
    assert.is_nil(renderer._eventGate.get_life("near"))
    assert.is_nil(renderer._world.get_player_attrs("near"))
    -- 旧对象故意继续留在 Players 列表且拉回视距：弱键离场标记仍阻断旧属性/旧快照，不因列表仍在而误读
    px = 5.0
    local inputs = renderer._world.get_player_render_inputs(0.0, 0.0)
    local nearInInputs = false
    for i = 1, #inputs do
      if inputs[i].userId == "near" then nearInInputs = true end
    end
    assert.is_false(nearInInputs)

    -- 迟到包 t99.5（life11>10）全部拒绝，不重建活跃条目也不出任何反馈
    local soundsBefore = #fx.sounds
    fx.set_time(100.05)
    fx.fxSignal:Fire({ events = {
      { type = "player_respawn", userId = "near", lifeId = 11, respawnCount = 1, serverTime = 99.5 },
      { type = "player_kill", victimId = "near", killerId = "p1", lifeId = 11, multiKillCount = 2, serverTime = 99.5, x = 999, y = 2, z = 999 },
      { type = "player_hit", victimId = "near", attackerId = "p1", lifeId = 11, serverTime = 99.5, damage = 80, maxHealth = 100, x = 999, y = 2, z = 999 },
    } })
    assert.are.equal(soundsBefore, #fx.sounds)
    assert.are.equal(0.0, renderer.hitstopEnd)
    assert.is_nil(renderer.hitFlashes.near)
    assert.is_nil(renderer.killCallouts.p1)
    assert.is_nil(renderer._eventGate.get_life("near"))
    -- 来源侧 life11 也同样被拒且不得清墓碑：同一共享门控的来源判定为 stale
    assert.is_true(renderer._eventGate.is_source_stale({
      type = "player_hit", victimId = "p1", attackerId = "near", attackerLifeId = 11, lifeId = 1, serverTime = 99.5,
    }, nil))
    assert.is_true(renderer._eventGate.is_source_stale({
      type = "player_kill", killerId = "near", killerLifeId = 11, victimId = "p1", lifeId = 1, serverTime = 99.5,
    }, nil))
    assert.is_nil(renderer._eventGate.get_life("near"))
    -- HUD 迟到样本 t99.5 也拒绝
    assert.is_false(renderer._eventGate.observe_hud("near", { state = Config.PLAYER_STATE.ALIVE, lifeId = 11, serverTime = 99.5, health = 100, maxHealth = 100 }))
    assert.is_nil(renderer._eventGate.get_life("near"))

    -- 严格晚于离场的新代事件才正常重入
    fx.set_time(100.1)
    fx.fxSignal:Fire({ events = {
      { type = "player_respawn", userId = "near", lifeId = 11, respawnCount = 1, serverTime = 100.1 },
    } })
    assert.are.equal(11, renderer._eventGate.get_life("near"))
    -- 同一旧对象仅凭可信新代事件/活跃条目也不能恢复读取陈旧属性；新实际对象才可恢复（见上一回归）
    assert.is_nil(renderer._world.get_player_attrs("near"))
    local inputsAfter = renderer._world.get_player_render_inputs(0.0, 0.0)
    local nearInInputsAfter = false
    for i = 1, #inputsAfter do
      if inputsAfter[i].userId == "near" then nearInInputsAfter = true end
    end
    assert.is_false(nearInInputsAfter)
  end)

  it("引擎帧步长超过 33ms 的掉帧帧内跳过人为打击顿帧，正常帧仍保留顿帧", function()
    local MemoryWorldFxAdapter = require("tests.support.memory_world_fx_adapter")
    local fx = make_env({ startTime = 100.0 })
    local attrs = {
      B_State = Config.PLAYER_STATE.ALIVE,
      B_Count = 4,
      B_Len = 4.0,
      B_Level = 3,
      B_Mask = 15,
    }
    local adapter = MemoryWorldFxAdapter.new({
      start_time = 100.0,
      local_user_id = "p1",
      local_pos = { x = 0.0, y = 2.0, z = 0.0 },
      local_char_attrs = attrs,
      snapshots = { { userId = "p1", x = 0.0, y = 2.0, z = 0.0, attrs = attrs } },
    })
    local renderer = ClientInit.start({ env = fx.env, isStudio = false, clientHost = adapter, fxHost = adapter })

    fx.frameSignal:Fire(0.016)
    fx.fxSignal:Fire({ events = {
      { type = "player_hit", victimId = "p1", attackerId = "p2", lifeId = 1, serverTime = 100.0, damage = 80, maxHealth = 100, x = 0, y = 2, z = 0 },
    } })
    assert.is_true(renderer.hitstopEnd > 100.0, "正常帧仍应保留人为打击顿帧")

    fx.set_time(100.1)
    adapter:set_time(100.1)
    fx.frameSignal:Fire(0.05)
    fx.fxSignal:Fire({ events = {
      { type = "player_hit", victimId = "p1", attackerId = "p2", lifeId = 1, serverTime = 100.1, damage = 80, maxHealth = 100, x = 0, y = 2, z = 0 },
    } })
    assert.are.equal(0.0, renderer.hitstopEnd, "掉帧帧内不应再叠加人为打击顿帧")
    adapter.destroy()
  end)

  it("Runtime 与 FakeHost 驱动首次移动、保护倒计时、跳过与重学经 Protocol 到 Bootstrap", function()
    local host = FakeHost.new({ start_time = 100.0, seed = 24001 })
    local runtime = Runtime.new(host.ports)
    local fx = make_env({ startTime = 100.0, localUserId = "p1" })
    local processedUi = 0

    local function pump_tutorial_messages()
      local messages = host:get_ui_messages()
      for i = processedUi + 1, #messages do
        local msg = messages[i]
        if type(msg.payload) == "table"
          and msg.payload.kind == "tutorial_progress"
          and (msg.target == "p1" or msg.userId == "p1")
        then
          fx.set_time(host.ports.clock.now())
          fx.stateSignal:Fire(msg.payload)
        end
      end
      processedUi = #messages
    end

    local sentIntents = {}
    ClientInit.start({
      env = fx.env,
      isStudio = false,
      sendIntent = function(payload)
        sentIntents[#sentIntents + 1] = payload
        return runtime:on_intent("p1", payload)
      end,
    })
    assert.is_true(fx.byName.panel_miniBoard.Visible)
    assert.is_true(fx.byName.btn_statsToggle.Visible)

    assert.is_true(runtime:on_player_join("p1", "Newbie"))
    pump_tutorial_messages()
    assert.is_true(fx.byName.panel_tutorialBanner.Visible)
    assert.are.equal("拖动摇杆，靠近冰块", fx.byName.label_tutorialHint.Text)
    assert.is_true(fx.byName.label_tutorialProtection.Text:find("20", 1, true) ~= nil)
    assert.is_true(fx.byName.btn_skipTutorial.Visible)
    assert.is_false(fx.byName.panel_miniBoard.Visible)
    assert.is_false(fx.byName.btn_statsToggle.Visible)
    assert.is_false(fx.byName.panel_statsGrid.Visible)

    host.ports.world.move_player("p1", 1.0, 0.0)
    host:tick_frames(runtime, 1, Config.FIXED_DT)
    host:step_physics(Config.FIXED_DT, runtime)
    host:tick_frames(runtime, 1, Config.FIXED_DT)
    pump_tutorial_messages()
    assert.are.equal("break_ice", runtime:get_player_snapshot("p1").tutorial.step)
    assert.are.equal("让旋转的刀碰到冰块！", fx.byName.label_tutorialHint.Text)
    assert.is_true(fx.byName.label_tutorialFeedback.Visible)
    assert.are.equal("移动完成！", fx.byName.label_tutorialFeedback.Text)

    fx.set_time(host.ports.clock.now() + 1.0)
    fx.frameSignal:Fire()
    assert.is_true(fx.byName.label_tutorialProtection.Text:find("19", 1, true) ~= nil)

    fx.byName.btn_skipTutorial.OnClicked:Fire("p1")
    pump_tutorial_messages()
    assert.are.equal(Config.INTENT_KIND.SKIP_TUTORIAL, sentIntents[#sentIntents].kind)
    assert.are.equal("skipped", runtime:get_player_snapshot("p1").tutorial.status)
    assert.is_false(fx.byName.panel_tutorialBanner.Visible)
    assert.is_true(fx.byName.panel_miniBoard.Visible)
    assert.is_true(fx.byName.btn_statsToggle.Visible)
    assert.is_false(fx.byName.btn_skipTutorial.Visible)
    assert.is_true(fx.byName.btn_relearnTutorial.Visible)

    fx.byName.btn_relearnTutorial.OnClicked:Fire("p1")
    pump_tutorial_messages()
    assert.are.equal(Config.INTENT_KIND.RELEARN_TUTORIAL, sentIntents[#sentIntents].kind)
    assert.are.equal("skipped", runtime:get_player_snapshot("p1").tutorial.status)
    assert.is_true(fx.byName.label_tutorialFeedback.Visible)
    assert.is_true(fx.byName.label_tutorialFeedback.Text:find("重学", 1, true) ~= nil)
  end)
end)
