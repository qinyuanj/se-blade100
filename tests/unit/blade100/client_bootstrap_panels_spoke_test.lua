-- ClientBootstrap 模块化 UI 面板 Spoke 生命周期、低频跨面板状态合并与 LIFO 卸载专项测试
local Config = require("common.kernel.api").Config
local Protocol = require("common.protocol.api").Protocol
local ClientInit = require("client.app.api").Bootstrap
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

  local function make_node(className, name, props)
    local raw = {
      ClassName = className,
      Name = name or className,
      Visible = true,
      TouchEnabled = false,
      children = {},
      removed = false,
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
    B_ShieldEnd = 0.0,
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
    GetAttributeChangedSignal = function() return make_countable_signal() end,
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
      GetPlayers = function() return { localPlayer } end,
      GetPlayerByUserId = function(_, uid)
        return uid == localPlayer.UserId and localPlayer or nil
      end,
    },
    CameraService = {
      ViewportSize = { x = 1920, y = 1080 },
      WorldToScreenPoint = function() return { x = 960, y = 540, z = 10 }, true end,
    },
    StarterGui = { SetCoreGuiEnabled = function() end },
    UserInputService = { InputBegan = inputSignal },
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
    set_time = function(t) serverTime = t end,
  }
end

describe("client bootstrap modular panels spoke coordination & lifecycle", function()
  after_each(function()
    ClientInit.Destroy()
  end)

  it("spoke.batch 合并 update_hud + update_respawn_ui 无冗余 RespawnView:UpdateRespawn 重绘，且死亡/存活切换动态增删依赖", function()
    local fx = make_env({ isStudio = true, startTime = 100.0 })
    local renderer = ClientInit.start({ env = fx.env, isStudio = true })

    local calls = {}
    local origRespawn = renderer.views.respawn.UpdateRespawn
    renderer.views.respawn.UpdateRespawn = function(selfView, rs, hs)
      calls[#calls + 1] = { rs = rs, hs = hs }
      return origRespawn(selfView, rs, hs)
    end

    -- 1. 初始尚未进入复活态时，hud_stats 不应触发 RespawnView:UpdateRespawn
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

    -- 2. 进入死亡态显示复活面板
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

    -- 3. 复活面板可见期间下发死亡态 hud_stats，经 spoke.Effect 自动同步刷新 RespawnView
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

    -- 4. 显式 spoke.batch 同时写入 update_hud + update_respawn_ui，合并为 1 次 UpdateRespawn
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
      renderer.hud.host.update_hud(aliveHud)
      renderer.hud.host.update_respawn_ui(hiddenRs)
    end)
    assert.are.equal(1, #calls, "同批次 update_hud + update_respawn_ui 须合并为 1 次 UpdateRespawn")
    assert.are.equal(hiddenRs, calls[1].rs)
    assert.are.equal(aliveHud, calls[1].hs)
    assert.is_false(fx.byName.mask_respawn.Visible)

    -- 5. 经 stateSignal 下发存活态 hud_stats（HudController 同包同时调用 update_hud + update_respawn_ui），经 spoke.batch 合并为 1 次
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

    -- 6. 复活面板隐藏后，后续存活态 hud_stats 不再订阅 hudState，0 次冗余重绘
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

  it("on_open_leaderboards 复用响应式同步的最新榜单状态，无冗余 pull-then-update，且延迟解析 localUserId 自动重同步", function()
    local resolvedUid = nil
    local fx = make_env({ isStudio = false, startTime = 100.0, allowNilLocalUserId = true })
    local customClientHost = {
      get_local_user_id = function() return resolvedUid end,
      get_local_char_attrs = function() return { B_Mask = 15 } end,
      get_local_position = function() return 0.0, 2.0, 0.0 end,
      get_server_time = function() return 100.0 end,
      get_player_render_inputs = function() return {} end,
      get_camera_state = function() return nil end,
    }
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

    local openCalls = 0
    local origOpen = renderer.views.leaderboard.Open
    renderer.views.leaderboard.Open = function(selfView, tabKey)
      openCalls = openCalls + 1
      return origOpen(selfView, tabKey)
    end

    -- 1. 下发 room_leaderboards，经 LeaderboardPanelSync 立即同步到 LeaderboardView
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
    assert.are.equal(1, updateBoardCalls)
    assert.is_table(lastBoardsArg)
    assert.is_nil(lastUidArg)

    -- 2. 延迟解析 localUserId 后，下一帧触发 localUserIdState 更新并自动重同步 LeaderboardView
    resolvedUid = "p1"
    fx.frameSignal:Fire()
    assert.are.equal(2, updateBoardCalls)
    assert.are.equal("p1", lastUidArg)

    -- 3. 触发 on_open_leaderboards：直接打开弹窗并渲染最新榜单，不再重复调用 UpdateLeaderboards
    local beforeOpenUpdates = updateBoardCalls
    renderer.views.hud.ctx.onOpenLeaderboards()
    assert.are.equal(1, openCalls)
    assert.are.equal(beforeOpenUpdates, updateBoardCalls, "on_open_leaderboards 不应重复手动拉取并调用 UpdateLeaderboards")
    assert.is_true(renderer.views.leaderboard:IsOpen())
    assert.is_true(fx.byName.mask_leaderboards.Visible)
    assert.are.equal(lastBoardsArg, renderer.views.leaderboard._lastBoardState)
    assert.are.equal("p1", renderer.views.leaderboard._lastLocalUserId)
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
    local uiHost = renderer.hud.host

    ClientInit.Destroy()
    -- 重复 Destroy 幂等，不二次销毁视图
    ClientInit.Destroy()

    assert.are.same({ "gm", "leaderboard", "respawn", "hud" }, destroyOrder, "4 个视图须按严格 LIFO 顺序销毁")

    -- 销毁后挂载探针，确认所有后续回调与状态写入均不触碰已销毁视图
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

    uiHost.update_hud({ kind = "hud_stats", state = Config.PLAYER_STATE.ALIVE, health = 100, maxHealth = 100 })
    uiHost.update_hud_timers({ kind = "hud_stats", state = Config.PLAYER_STATE.ALIVE, shieldRemain = 1.0 })
    uiHost.update_respawn_ui({ visible = true, state = Config.PLAYER_STATE.DEAD })
    uiHost.update_leader_state({ userId = "p2", name = "Ace", kills = 5 })
    uiHost.update_leaderboards({ leader = { userId = "p2", name = "Ace", kills = 5 }, boards = {} })
    uiHost.update_leader_arrow({ visible = true, screenAngleDeg = 0, normX = 0.5, normY = 0.5, alpha = 1.0 })
    uiHost.on_fx_event({ type = "kill" })
    uiHost.open_platform_board("coin", { label = "投币榜" })
    onOpenBoards()

    assert.are.same({}, postDestroyHits, "Destroy 后所有 UI 回调与状态更新不得操作已销毁视图")
  end)

  it("RespawnPanelSync 回调内重入 Destroy 时安全卸载全部视图且不产生 Spoke fault", function()
    local fx = make_env({ isStudio = true, startTime = 100.0 })
    local renderer = ClientInit.start({ env = fx.env, isStudio = true })
    local sessionTree = renderer._trees.session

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
    assert.is_nil(sessionTree.fault)
    assert.is_true(sessionTree.is_detached)
    assert.are.equal(4, destroyCount)
  end)
end)
