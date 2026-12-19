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
    assert.are.equal("全服历史排行", fx.byName.label_scopeHint.Text)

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
    local VisualAssets = require("client.ui_kit.api").VisualAssets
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
    assert.are.equal(VisualAssets.FX_ASSETS.red_name_enter.audioId, soundUnit.SoundId)
    assert.are.equal("2D", soundUnit.SoundType)
    assert.are.equal(VisualAssets.FX_ASSETS.red_name_enter.volume, soundUnit.Volume)
    assert.are.equal(1, soundUnit.plays)
    assert.are.equal(1, soundUnit.Ended:count())
    assert.are.equal(1, soundUnit.Stopped:count())
    assert.are_not.equal(VisualAssets.FX_ASSETS.player_kill.audioId, soundUnit.SoundId)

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

  it("1..4 杀展示白字深描边居中标、升红名切换红字大号更高标、击杀提示居中且红名时额外抬高不重合，阵亡即清零", function()
    local VisualAssets = require("client.ui_kit.api").VisualAssets
    local fx = make_env({ isStudio = false, startTime = 100.0, localUserId = "p1" })
    fx.set_attr(Config.ATTRS.DISPLAY_NAME, "Alice")
    fx.set_attr(Config.ATTRS.KILL_STREAK, 1)
    fx.set_attr(Config.ATTRS.IS_RED_NAME, false)
    ClientInit.start({ env = fx.env, isStudio = false })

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

    assert.is_true(normalBadgeNode.node.destroyed, "普通连杀标升级为红名标时应重建更高节点并销毁旧节点")
    assert.is_true(normalCalloutNode.node.destroyed, "普通击杀提示在角色升红名时应重建更高节点并销毁旧节点")
    assert.are.equal(4, #fx.sceneNodes)

    local redBadgeNode = fx.sceneNodes[3]
    local redBadgeLabel = redBadgeNode.node.children[1]
    local redCalloutNode = fx.sceneNodes[4]
    local redCalloutLabel = redCalloutNode.node.children[1]

    assert.are.equal("Alice [5]", redBadgeLabel.Text)
    assert.is_true(redBadgeLabel.TextColor.r > redBadgeLabel.TextColor.g)
    assert.are.equal(VisualAssets.RED_NAME_BADGE.fontSize, redBadgeLabel.FontSize)
    assert.is_true(redBadgeLabel.FontSize > normalBadgeLabel.FontSize)
    assert.is_near(VisualAssets.RED_NAME_BADGE.offsetY, redBadgeNode.offset.y, 1e-6)

    assert.are.equal("五杀！", redCalloutLabel.Text)
    assert.is_near(
      VisualAssets.KILL_CALLOUT.redNameOffsetY,
      redCalloutNode.offset.y,
      1e-6
    )
    assert.is_true(redCalloutNode.offset.y > redBadgeNode.offset.y)
    assert.is_true(redCalloutNode.offset.y - redBadgeNode.offset.y >= 0.5)

    fx.set_attr(Config.ATTRS.STATE, Config.PLAYER_STATE.DEAD)
    fx.set_attr(Config.ATTRS.KILL_STREAK, 0)
    fx.set_attr(Config.ATTRS.IS_RED_NAME, false)
    fx.frameSignal:Fire()
    assert.is_true(redBadgeNode.node.removed)
    assert.is_true(redBadgeNode.node.destroyed)
    assert.is_false(redBadgeNode.node.Visible)
    assert.is_true(redCalloutNode.node.removed)
    assert.is_true(redCalloutNode.node.destroyed)
    assert.is_false(redCalloutNode.node.Visible)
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

  it("RespawnHudMemo 截断阵亡等待期无关 hud_stats 重绘并精准响应商城消费字段", function()
    local fx = make_env({ isStudio = true, startTime = 100.0 })
    local renderer = ClientInit.start({ env = fx.env, isStudio = true })

    local calls = {}
    local origRespawn = renderer.views.respawn.UpdateRespawn
    renderer.views.respawn.UpdateRespawn = function(selfView, rs, hs)
      calls[#calls + 1] = { rs = rs, hs = hs }
      return origRespawn(selfView, rs, hs)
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
    fx.set_time(100.2)
    fx.frameSignal:Fire()
    assert.are.equal(1, #calls)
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
    local origUpdate = renderer.views.respawn.UpdateRespawn
    renderer.views.respawn.UpdateRespawn = function(selfView, rs, hs)
      respawnUpdateCalls = respawnUpdateCalls + 1
      return origUpdate(selfView, rs, hs)
    end

    devW, devH = 2402, 1080
    fx.set_time(100.2)
    fx.frameSignal:Fire()

    assert.are.equal(1, respawnLayoutCalls, "同帧尺寸变化只触发一次重排")
    assert.is_near(9.8, remainSeenDuringLayout, 1e-6, "帧步进须在布局 Effect flush 前完成于同一批次")
    assert.are.equal(1, respawnUpdateCalls)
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
end)
