local Config = require("common.kernel.api").Config
local Spoke = require("common.packages.spoke.api")
local ClientInit = require("client.app.api").Bootstrap
local SeWorldAdapter = require("client.world_fx.api").SeWorldAdapter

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

local function make_attr_char(name, initAttrs)
  local attrs = {}
  for k, v in pairs(initAttrs or {}) do
    attrs[k] = v
  end
  local attrSignals = {}
  local char = {
    Name = name or "Char",
    Parent = true,
    pos = { x = 0.0, y = 2.0, z = 0.0 },
    GetPosition = function(self) return self.pos end,
    GetAttribute = function(_, k) return attrs[k] end,
    SetAttribute = function(_, k, v)
      attrs[k] = v
      local sig = attrSignals[k]
      if sig then
        sig:Fire(v)
      end
    end,
    GetAttributeChangedSignal = function(_, k)
      local sig = attrSignals[k]
      if not sig then
        sig = make_countable_signal()
        attrSignals[k] = sig
      end
      return sig
    end,
    EnableFresnelEffect = function() end,
    _attrSignals = attrSignals,
    _totalAttrConnCount = function()
      local total = 0
      for _, sig in pairs(attrSignals) do
        total = total + sig:count()
      end
      return total
    end,
  }
  return char
end

local function default_char_attrs()
  return {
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
end

local function make_env(opts)
  opts = opts or {}
  local serverTime = opts.startTime or 100.0
  local stateSignal = make_countable_signal()
  local fxSignal = make_countable_signal()
  local frameSignal = make_countable_signal()
  local inputSignal = make_countable_signal()
  local playerRemovingSignal = make_countable_signal()
  local worldChildAdded = make_countable_signal()
  local worldChildRemoved = make_countable_signal()
  local dummyChildAdded = make_countable_signal()
  local dummyChildRemoved = make_countable_signal()
  local botChildAdded = make_countable_signal()
  local botChildRemoved = make_countable_signal()
  local created = {}
  local byName = {}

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
  local localChar = make_attr_char("Player_p1", default_char_attrs())
  local dummyUnit = make_attr_char("Dummy_1", default_char_attrs())
  dummyUnit:SetAttribute(Config.ATTRS.IS_DUMMY, true)
  dummyUnit:SetAttribute(Config.ATTRS.DUMMY_ID, Config.GM_DUMMY_PREFIX .. "1")
  local botUnit = make_attr_char("Bot_1", default_char_attrs())
  botUnit:SetAttribute(Config.ATTRS.IS_BOT, true)
  botUnit:SetAttribute(Config.ATTRS.UNIT_ID, Config.BOT_USER_PREFIX .. "1")

  local dummyContainer = {
    Name = Config.GM_DUMMY_CONTAINER_NAME,
    Parent = true,
    ChildAdded = dummyChildAdded,
    ChildRemoved = dummyChildRemoved,
    GetChildren = function() return { dummyUnit } end,
  }
  dummyUnit.Parent = dummyContainer
  local botContainer = {
    Name = Config.BOT_CONTAINER_NAME,
    Parent = true,
    ChildAdded = botChildAdded,
    ChildRemoved = botChildRemoved,
    GetChildren = function() return { botUnit } end,
  }
  botUnit.Parent = botContainer

  local localPlayer = {
    UserId = opts.localUserId or "p1",
    Character = localChar,
    PlayerGui = {
      ScreenGui = { ShowTips = function() end },
      EuiManager = {
        GetRootNode = function() return rootNode end,
        GetDeviceResolution = function() return { x = 1920, y = 1080 } end,
      },
    },
  }

  local services = {
    World = {
      ChildAdded = worldChildAdded,
      ChildRemoved = worldChildRemoved,
      GetServerTime = function() return serverTime end,
      FindFirstChild = function(_, name)
        if name == Config.GM_DUMMY_CONTAINER_NAME then return dummyContainer end
        if name == Config.BOT_CONTAINER_NAME then return botContainer end
        return nil
      end,
      GetChildren = function() return { dummyContainer, botContainer } end,
      CreateUnit = function(_, className, desc)
        if className == "RenderUnit" then
          return { ModelVisible = false, Scale = nil, PivotTo = function() end }
        end
        local n = make_node(className, desc and desc.Name or className, desc)
        if desc and desc.Parent and desc.Parent.children then
          desc.Parent.children[#desc.Parent.children + 1] = n
        end
        created[#created + 1] = n
        if n.Name then byName[n.Name] = n end
        return n
      end,
    },
    Players = {
      LocalPlayer = localPlayer,
      PlayerRemoving = playerRemovingSignal,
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
    rootNode = rootNode,
    localPlayer = localPlayer,
    localChar = localChar,
    dummyUnit = dummyUnit,
    botUnit = botUnit,
    stateSignal = stateSignal,
    fxSignal = fxSignal,
    frameSignal = frameSignal,
    inputSignal = inputSignal,
    playerRemovingSignal = playerRemovingSignal,
    worldChildAdded = worldChildAdded,
    worldChildRemoved = worldChildRemoved,
    dummyChildAdded = dummyChildAdded,
    dummyChildRemoved = dummyChildRemoved,
    botChildAdded = botChildAdded,
    botChildRemoved = botChildRemoved,
    byName = byName,
    created = created,
    set_time = function(t) serverTime = t end,
  }
end

describe("client init spoke lifecycle, batch, reentrancy & fault isolation", function()
  after_each(function()
    ClientInit.Destroy()
  end)

  it("15 轮反复 Init.start/Init.Destroy 后全部引擎连接、唯一属性监听与 SpokeTree 严格归零", function()
    local fx = make_env({ isStudio = true, startTime = 100.0 })
    local lastTrees = nil

    for round = 1, 15 do
      local renderer = ClientInit.start({ env = fx.env, isStudio = true })
      assert.are.equal("modular", renderer.uiMode)
      assert.is_nil(renderer._uiStates, "已拆除 never_equal Spoke UI State 胶水，不应再暴露 _uiStates")
      fx.set_time(100.0 + round * 0.1)
      fx.frameSignal:Fire()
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
      assert.is_true(fx.frameSignal:count() > 0)
      assert.are.equal(#SeWorldAdapter.ATTR_KEYS, fx.localChar._totalAttrConnCount(), "localChar 应仅有一份唯一真源属性监听")
      assert.is_true(fx.dummyUnit._totalAttrConnCount() > 0)
      assert.is_true(fx.botUnit._totalAttrConnCount() > 0)

      lastTrees = renderer._trees
      ClientInit.Destroy()
      ClientInit.Destroy()

      assert.are.equal(0, fx.frameSignal:count(), "round " .. round .. " FrameUpdate 未归零")
      assert.are.equal(0, fx.stateSignal:count(), "round " .. round .. " State 未归零")
      assert.are.equal(0, fx.fxSignal:count(), "round " .. round .. " Fx 未归零")
      assert.are.equal(0, fx.inputSignal:count(), "round " .. round .. " InputBegan 未归零")
      assert.are.equal(0, fx.playerRemovingSignal:count(), "round " .. round .. " PlayerRemoving 未归零")
      assert.are.equal(0, fx.worldChildAdded:count(), "round " .. round .. " World.ChildAdded 未归零")
      assert.are.equal(0, fx.worldChildRemoved:count(), "round " .. round .. " World.ChildRemoved 未归零")
      assert.are.equal(0, fx.dummyChildAdded:count(), "round " .. round .. " DummyContainer.ChildAdded 未归零")
      assert.are.equal(0, fx.dummyChildRemoved:count(), "round " .. round .. " DummyContainer.ChildRemoved 未归零")
      assert.are.equal(0, fx.botChildAdded:count(), "round " .. round .. " BotContainer.ChildAdded 未归零")
      assert.are.equal(0, fx.botChildRemoved:count(), "round " .. round .. " BotContainer.ChildRemoved 未归零")
      assert.are.equal(0, fx.localChar._totalAttrConnCount(), "round " .. round .. " localChar 属性监听未归零")
      assert.are.equal(0, fx.dummyUnit._totalAttrConnCount(), "round " .. round .. " dummyUnit 属性监听未归零")
      assert.are.equal(0, fx.botUnit._totalAttrConnCount(), "round " .. round .. " botUnit 属性监听未归零")
      assert.is_true(lastTrees.session.is_detached)
      assert.is_true(lastTrees.clientHost.is_detached)
    end
  end)

  it("同批次 spoke.batch 合并与同步可见性：多状态同包写入只触发 1 次面板刷新且返回即同步可见", function()
    local fx = make_env({ isStudio = true, startTime = 100.0 })
    local renderer = ClientInit.start({ env = fx.env, isStudio = true })

    local respawnCalls = 0
    local origRespawn = renderer.views.respawn.UpdateRespawn
    renderer.views.respawn.UpdateRespawn = function(selfView, rs, hs)
      respawnCalls = respawnCalls + 1
      return origRespawn(selfView, rs, hs)
    end

    local miniBoardCalls = 0
    local origMini = renderer.views.hud.UpdateMiniBoard
    renderer.views.hud.UpdateMiniBoard = function(selfView, leader, boards, uid)
      miniBoardCalls = miniBoardCalls + 1
      return origMini(selfView, leader, boards, uid)
    end

    fx.stateSignal:Fire({
      kind = "respawn_state",
      serverTime = 100.0,
      visible = true,
      state = Config.PLAYER_STATE.DEAD,
      respawnRemain = 8.0,
      respawnTotal = 8.0,
      displaySeconds = 8,
    })
    assert.is_true(fx.byName.mask_respawn.Visible, "事件返回即同步可见")
    assert.are.equal(1, respawnCalls)

    respawnCalls = 0
    fx.stateSignal:Fire({
      kind = "hud_stats",
      state = Config.PLAYER_STATE.ALIVE,
      bladeLevel = 6,
      bladeCount = 5,
      aliveBladeCount = 5,
      health = 150,
      maxHealth = 150,
      caps = {},
    })
    assert.are.equal(1, respawnCalls, "同包 hud_stats + respawn 隐藏应合并为 1 次 UpdateRespawn")
    assert.is_false(fx.byName.mask_respawn.Visible, "事件返回即同步隐藏复活面板")

    miniBoardCalls = 0
    local Protocol = require("common.protocol.api").Protocol
    fx.stateSignal:Fire(Protocol.build_room_leaderboards_payload({
      serverTime = 101.0,
      leaderUserId = "p2",
      leader = { userId = "p2", name = "Ace", kills = 9 },
      killBoard = { { userId = "p2", name = "Ace", kills = 9 } },
      respawnBoard = {},
    }))
    assert.are.equal(1, miniBoardCalls, "room_leaderboards 应经 batch 合并为 1 次 UpdateMiniBoard")
  end)

  it("回调重入安全：UpdateHud 内重入 Destroy 与 state 回调内重入 Init.start 均安全归零无崩溃", function()
    local fx = make_env({ isStudio = true, startTime = 100.0 })
    local renderer = ClientInit.start({ env = fx.env, isStudio = true })
    local trees1 = renderer._trees

    local origUpdateHud = renderer.views.hud.UpdateHud
    local destroyedOnce = false
    renderer.views.hud.UpdateHud = function(selfView, hs, mask, now)
      origUpdateHud(selfView, hs, mask, now)
      if not destroyedOnce then
        destroyedOnce = true
        ClientInit.Destroy()
      end
    end

    fx.stateSignal:Fire({
      kind = "hud_stats",
      state = Config.PLAYER_STATE.ALIVE,
      bladeLevel = 5,
      bladeCount = 4,
      aliveBladeCount = 4,
      health = 100,
      maxHealth = 100,
      caps = {},
    })

    assert.is_true(destroyedOnce)
    assert.is_nil(trees1.session.fault)
    assert.is_true(trees1.session.is_detached)
    assert.is_true(trees1.clientHost.is_detached)
    assert.are.equal(0, fx.frameSignal:count())
    assert.are.equal(0, fx.stateSignal:count())
    assert.are.equal(0, fx.localChar._totalAttrConnCount())

    local fx2 = make_env({ isStudio = true, startTime = 200.0 })
    local renderer2 = ClientInit.start({ env = fx.env, isStudio = true })
    local reloaded = nil
    local origMini = renderer2.views.hud.UpdateMiniBoard
    renderer2.views.hud.UpdateMiniBoard = function(selfView, leader, boards, uid)
      origMini(selfView, leader, boards, uid)
      if reloaded == nil then
        reloaded = ClientInit.start({ env = fx2.env, isStudio = true })
      end
    end

    fx.stateSignal:Fire({
      kind = "leader_state",
      leader = { userId = "p9", name = "ReloadTrigger", kills = 3 },
    })

    assert.is_not_nil(reloaded)
    assert.are.equal(0, fx.stateSignal:count(), "重入切会话后旧 env 信号连接应归零")
    assert.are.equal(0, fx.frameSignal:count())
    assert.are.equal(1, fx2.stateSignal:count(), "新 env 应保持活跃订阅")
    assert.are.equal(1, fx2.frameSignal:count())
  end)

  it("面板级异常隔离：RespawnView 抛错被捕获记录，Hud/Leaderboard/Gm/Session 照常运行", function()
    local fx = make_env({ isStudio = true, startTime = 100.0 })
    local loggedErrors = {}
    local silentLogger = {
      log = function() end,
      error = function(_, msg) loggedErrors[#loggedErrors + 1] = msg end,
    }
    local renderer = ClientInit.start({ env = fx.env, isStudio = true, logger = silentLogger })

    renderer.views.respawn.UpdateRespawn = function()
      error("simulated respawn panel failure")
    end

    local hudUpdates = 0
    local origHud = renderer.views.hud.UpdateHud
    renderer.views.hud.UpdateHud = function(selfView, hs, mask, now)
      hudUpdates = hudUpdates + 1
      return origHud(selfView, hs, mask, now)
    end

    local boardUpdates = 0
    local origBoard = renderer.views.leaderboard.UpdateLeaderboards
    renderer.views.leaderboard.UpdateLeaderboards = function(selfView, boards, uid)
      boardUpdates = boardUpdates + 1
      return origBoard(selfView, boards, uid)
    end

    local gmUpdates = 0
    local origGm = renderer.views.gm.UpdateState
    renderer.views.gm.UpdateState = function(selfView, hs)
      gmUpdates = gmUpdates + 1
      return origGm(selfView, hs)
    end

    fx.stateSignal:Fire({
      kind = "respawn_state",
      serverTime = 100.0,
      visible = true,
      state = Config.PLAYER_STATE.DEAD,
      respawnRemain = 6.0,
      respawnTotal = 6.0,
      displaySeconds = 6,
    })

    assert.is_true(#loggedErrors >= 1, "RespawnView 抛错应被捕获并上报 logger")
    assert.is_nil(renderer._trees.session.fault)
    assert.is_nil(renderer._trees.clientHost.fault)

    fx.stateSignal:Fire({
      kind = "hud_stats",
      state = Config.PLAYER_STATE.ALIVE,
      bladeLevel = 8,
      bladeCount = 6,
      aliveBladeCount = 6,
      health = 200,
      maxHealth = 200,
      caps = {},
    })
    local Protocol = require("common.protocol.api").Protocol
    fx.stateSignal:Fire(Protocol.build_room_leaderboards_payload({
      serverTime = 102.0,
      leaderUserId = "p1",
      leader = { userId = "p1", name = "Survivor", kills = 12 },
      killBoard = { { userId = "p1", name = "Survivor", kills = 12 } },
      respawnBoard = {},
    }))
    assert.are.equal(1, hudUpdates)
    assert.are.equal(1, gmUpdates)
    assert.are.equal(1, boardUpdates)
  end)

  it("本地角色替换自动 drop 旧属性监听且 60fps leaderArrow 保持直调不触发 HudCombatEffect", function()
    local fx = make_env({ isStudio = false, startTime = 100.0 })
    local renderer = ClientInit.start({ env = fx.env, isStudio = false })

    fx.set_time(100.0)
    fx.frameSignal:Fire()
    assert.is_true(fx.localChar._totalAttrConnCount() > 0)

    local charB = make_attr_char("Player_p1_respawn", default_char_attrs())
    fx.localPlayer.Character = charB
    fx.set_time(100.1)
    fx.frameSignal:Fire()
    assert.are.equal(0, fx.localChar._totalAttrConnCount(), "切换角色后旧角色属性监听须立即 drop 归零")
    assert.is_true(charB._totalAttrConnCount() > 0)

    fx.localPlayer.Character = nil
    fx.set_time(100.2)
    fx.frameSignal:Fire()
    assert.are.equal(0, charB._totalAttrConnCount())

    local hudCalls = 0
    local origHud = renderer.views.hud.UpdateHud
    renderer.views.hud.UpdateHud = function(selfView, hs, mask, now)
      hudCalls = hudCalls + 1
      return origHud(selfView, hs, mask, now)
    end
    local arrowCalls = 0
    local origArrow = renderer.views.hud.UpdateLeaderArrow
    renderer.views.hud.UpdateLeaderArrow = function(selfView, spec)
      arrowCalls = arrowCalls + 1
      return origArrow(selfView, spec)
    end

    fx.set_time(100.3)
    fx.frameSignal:Fire()
    assert.are.equal(1, arrowCalls)
    assert.are.equal(0, hudCalls)
  end)

  it("Destroy 后后续回调安全：UpdateHud 内重入 Destroy 后同链路后续视图与状态消息不再操作已销毁视图", function()
    local fx = make_env({ isStudio = true, startTime = 100.0 })
    local renderer = ClientInit.start({ env = fx.env, isStudio = true })

    local destroyed = false
    local gmRanAfterDestroy = false
    local miniRanAfterDestroy = false
    local origHud = renderer.views.hud.UpdateHud
    renderer.views.hud.UpdateHud = function(selfView, hs, mask, now)
      origHud(selfView, hs, mask, now)
      if not destroyed then
        destroyed = true
        ClientInit.Destroy()
      end
    end
    local origGm = renderer.views.gm.UpdateState
    renderer.views.gm.UpdateState = function(selfView, hs)
      if destroyed then
        gmRanAfterDestroy = true
      end
      return origGm(selfView, hs)
    end
    local origMini = renderer.views.hud.UpdateMiniBoard
    renderer.views.hud.UpdateMiniBoard = function(selfView, leader, boards, uid)
      if destroyed then
        miniRanAfterDestroy = true
      end
      return origMini(selfView, leader, boards, uid)
    end

    renderer.hud:on_state_message({
      kind = "hud_stats",
      state = Config.PLAYER_STATE.ALIVE,
      bladeLevel = 3,
      bladeCount = 4,
      aliveBladeCount = 4,
      health = 100,
      maxHealth = 100,
      caps = {},
    })
    renderer.hud:on_state_message({
      kind = "leader_state",
      leader = { userId = "p2", name = "King", kills = 7 },
    })

    assert.is_true(destroyed)
    assert.is_false(gmRanAfterDestroy, "Destroy 后同链路后续 GM 面板不得被调用")
    assert.is_false(miniRanAfterDestroy, "Destroy 后后续状态消息不得操作已销毁视图")
  end)

  it("RespawnPanelTree 精确透传 clear_respawn_state 的 nil，不会误回退旧 respawnState 并恢复战斗 HUD", function()
    local fx = make_env({ isStudio = false, startTime = 100.0 })
    local renderer = ClientInit.start({ env = fx.env, isStudio = false })

    local lastRs = "UNSET"
    local origRespawn = renderer.views.respawn.UpdateRespawn
    renderer.views.respawn.UpdateRespawn = function(selfView, rs, hs)
      lastRs = rs
      return origRespawn(selfView, rs, hs)
    end

    fx.stateSignal:Fire({
      kind = "respawn_state",
      serverTime = 100.0,
      visible = true,
      state = Config.PLAYER_STATE.DEAD,
      respawnRemain = 6.0,
      respawnTotal = 6.0,
      displaySeconds = 6,
    })
    assert.is_table(lastRs)
    assert.is_true(renderer.hud:is_combat_hud_suppressed())

    renderer.hud:clear_respawn_state()
    assert.is_nil(lastRs, "显式 clear_respawn_state 须透传 nil 而非旧缓存")
    assert.is_false(renderer.hud:is_combat_hud_suppressed())
  end)

  it("SeWorldAdapter 独立使用（默认直连真实 spoke）支持唯一本地属性监听与 destroy 完整归零", function()
    local fx = make_env({ isStudio = true, startTime = 100.0 })
    local adapter = SeWorldAdapter.new({ env = fx.env, isStudio = true })
    assert.are.equal(Spoke.SpokeTree, getmetatable(adapter._tree))
    assert.is_false(adapter._tree.is_detached)

    local attrs1 = adapter.world.get_local_char_attrs()
    assert.are.equal(15, attrs1[Config.ATTRS.MASK])
    assert.are.equal(#SeWorldAdapter.ATTR_KEYS, fx.localChar._totalAttrConnCount())

    local inputs = adapter.world.get_player_render_inputs(0.0, 0.0)
    assert.is_true(#inputs >= 1)
    assert.are.equal(#SeWorldAdapter.ATTR_KEYS, fx.localChar._totalAttrConnCount())

    fx.localChar:SetAttribute(Config.ATTRS.MASK, 7)
    assert.are.equal(7, adapter.world.get_local_char_attrs()[Config.ATTRS.MASK])

    adapter.destroy()
    assert.is_true(adapter._tree.is_detached)
    assert.are.equal(0, fx.localChar._totalAttrConnCount())
    assert.are.equal(0, fx.botUnit._totalAttrConnCount())
    assert.are.equal(0, fx.worldChildAdded:count())
    assert.are.equal(0, fx.playerRemovingSignal:count())
  end)

  it("SeWorldAdapter 对 World 下 LootDrop_* 本地贴地起伏+自转，ChildRemoved 后停止，视距外剔除", function()
    local VisualAssets = require("client.ui_kit.api").VisualAssets
    local fx = make_env({ isStudio = true, startTime = 100.0 })
    local adapter = SeWorldAdapter.new({ env = fx.env, isStudio = true })
    local pivots = {}
    local drop = {
      Name = "LootDrop_drop_7",
      Parent = true,
      Position = { x = 5.0, y = 0.0, z = 5.0 },
      PivotTo = function(_, cf) pivots[#pivots + 1] = cf end,
    }
    adapter.visuals.step_loot_drop_hover(0.0, 0.0, 0.0)
    fx.worldChildAdded:Fire(drop)

    local H = VisualAssets.LOOT_DROP_HOVER
    for i = 1, 20 do
      adapter.visuals.step_loot_drop_hover(i * 0.1, 0.0, 0.0)
    end
    assert.are.equal(20, #pivots)
    local minY, maxY = math.huge, -math.huge
    for _, cf in ipairs(pivots) do
      local pos = cf.pos or cf
      assert.are.equal(5.0, pos.x)
      assert.are.equal(5.0, pos.z)
      minY = math.min(minY, pos.y)
      maxY = math.max(maxY, pos.y)
    end
    assert.is_true(minY >= -1e-9, "起伏最低点不得穿地")
    assert.is_true(maxY <= H.BOB_AMPLITUDE + 1e-9)
    assert.is_true(maxY - minY > 0.05, "掉落应上下起伏")
    assert.are.equal(0.0, drop.Position.y, "不得回写服务端位置")

    adapter.visuals.step_loot_drop_hover(3.0, 9999.0, 9999.0)
    assert.are.equal(20, #pivots)

    drop.Parent = nil
    fx.worldChildRemoved:Fire(drop)
    adapter.visuals.step_loot_drop_hover(3.1, 0.0, 0.0)
    assert.are.equal(20, #pivots)

    adapter.destroy()
  end)

  it("掉落物姿态纠偏与枢轴归心：快速 12 分量矩阵路径与欧拉回退路径严格一致，且还原服务端首帧偏移不二次漂移", function()
    local Protocol = require("common.protocol.api").Protocol
    local VisualAssets = require("client.ui_kit.api").VisualAssets

    local function make_matrix_cframe_lib(exposeGetComponents)
      local mt = {}
      local function wrap(x, y, z, r00, r01, r02, r10, r11, r12, r20, r21, r22)
        local cf = {
          x = x, y = y, z = z,
          r00 = r00, r01 = r01, r02 = r02,
          r10 = r10, r11 = r11, r12 = r12,
          r20 = r20, r21 = r21, r22 = r22,
        }
        if exposeGetComponents then
          function cf:GetComponents()
            return self.x, self.y, self.z,
              self.r00, self.r01, self.r02,
              self.r10, self.r11, self.r12,
              self.r20, self.r21, self.r22
          end
        end
        return setmetatable(cf, mt)
      end
      mt.__mul = function(a, b)
        local tx = a.x + a.r00 * b.x + a.r01 * b.y + a.r02 * b.z
        local ty = a.y + a.r10 * b.x + a.r11 * b.y + a.r12 * b.z
        local tz = a.z + a.r20 * b.x + a.r21 * b.y + a.r22 * b.z
        local m00 = a.r00 * b.r00 + a.r01 * b.r10 + a.r02 * b.r20
        local m01 = a.r00 * b.r01 + a.r01 * b.r11 + a.r02 * b.r21
        local m02 = a.r00 * b.r02 + a.r01 * b.r12 + a.r02 * b.r22
        local m10 = a.r10 * b.r00 + a.r11 * b.r10 + a.r12 * b.r20
        local m11 = a.r10 * b.r01 + a.r11 * b.r11 + a.r12 * b.r21
        local m12 = a.r10 * b.r02 + a.r11 * b.r12 + a.r12 * b.r22
        local m20 = a.r20 * b.r00 + a.r21 * b.r10 + a.r22 * b.r20
        local m21 = a.r20 * b.r01 + a.r21 * b.r11 + a.r22 * b.r21
        local m22 = a.r20 * b.r02 + a.r21 * b.r12 + a.r22 * b.r22
        return wrap(tx, ty, tz, m00, m01, m02, m10, m11, m12, m20, m21, m22)
      end
      local lib = {}
      function lib.New(x, y, z, r00, r01, r02, r10, r11, r12, r20, r21, r22)
        if type(x) == "table" then
          return wrap(x.x, x.y, x.z, 1, 0, 0, 0, 1, 0, 0, 0, 1)
        end
        if r00 ~= nil then
          return wrap(x, y, z, r00, r01, r02, r10, r11, r12, r20, r21, r22)
        end
        return wrap(x, y, z, 1, 0, 0, 0, 1, 0, 0, 0, 1)
      end
      function lib.FromEulerAnglesXYZ(rx, ry, rz)
        local cx, sx = math.cos(rx), math.sin(rx)
        local cy, sy = math.cos(ry), math.sin(ry)
        local cz, sz = math.cos(rz), math.sin(rz)
        local mx = wrap(0, 0, 0, 1, 0, 0, 0, cx, -sx, 0, sx, cx)
        local my = wrap(0, 0, 0, cy, 0, sy, 0, 1, 0, -sy, 0, cy)
        local mz = wrap(0, 0, 0, cz, -sz, 0, sz, cz, 0, 0, 0, 1)
        return mx * my * mz
      end
      return lib
    end

    local mhSpec = Protocol.loot_drop_visual_spec("upgrade", "max_health")
    assert.is_not_nil(mhSpec.rotationOffset)
    assert.is_not_nil(mhSpec.pivotOffset)
    local cfLib = make_matrix_cframe_lib(true)
    local restCf = cfLib.FromEulerAnglesXYZ(mhSpec.rotationOffset.x, mhSpec.rotationOffset.y, mhSpec.rotationOffset.z)
    local _, _, _, a00, a01, a02, a10, a11, a12, a20, a21, a22 = restCf:GetComponents()
    local px, py, pz = mhSpec.pivotOffset.x, mhSpec.pivotOffset.y, mhSpec.pivotOffset.z
    for _, deg in ipairs({ 0, 45, 90, 180, 270, 315 }) do
      local rad = math.rad(deg)
      local tx, ty, tz, m00, m01, m02, m10, m11, m12, m20, m21, m22 = Protocol.compose_yaw_rest_components(
        10.0, 2.0, -5.0, rad, 1.0,
        a00, a01, a02, a10, a11, a12, a20, a21, a22,
        px, py, pz
      )
      local wx = tx + m00 * px + m01 * py + m02 * pz
      local wy = ty + m10 * px + m11 * py + m12 * pz
      local wz = tz + m20 * px + m21 * py + m22 * pz
      assert.is_true(math.abs(wx - 10.0) < 1e-6)
      assert.is_true(math.abs(wy - 2.0) < 1e-6)
      assert.is_true(math.abs(wz - (-5.0)) < 1e-6)
      local det = m00 * (m11 * m22 - m12 * m21)
        - m01 * (m10 * m22 - m12 * m20)
        + m02 * (m10 * m21 - m11 * m20)
      assert.is_true(math.abs(det - 1.0) < 1e-6)
    end

    local function run_adapter_path(exposeGetComponents)
      local fx = make_env({ isStudio = true, startTime = 100.0 })
      local lib = make_matrix_cframe_lib(exposeGetComponents)
      fx.env.CFrame = lib
      local adapter = SeWorldAdapter.new({ env = fx.env, isStudio = true })
      local initCf = lib.New(8.0, mhSpec.offsetY, -4.0)
        * lib.FromEulerAnglesXYZ(mhSpec.rotationOffset.x, mhSpec.rotationOffset.y, mhSpec.rotationOffset.z)
        * lib.New(-px, -py, -pz)
      local pivots = {}
      local drop = {
        Name = "LootDrop_mh_1",
        Parent = true,
        Position = { x = initCf.x, y = initCf.y, z = initCf.z },
        GetPivot = function() return initCf end,
        GetAttribute = function(_, k)
          if k == Config.ATTRS.DROP_REWARD_ID then
            return "max_health"
          end
          return nil
        end,
        PivotTo = function(_, cf) pivots[#pivots + 1] = cf end,
      }
      adapter.visuals.step_loot_drop_hover(0.0, 0.0, 0.0)
      fx.worldChildAdded:Fire(drop)
      for i = 0, 7 do
        adapter.visuals.step_loot_drop_hover(i * 0.5, 0.0, 0.0)
      end
      adapter.destroy()
      return pivots
    end

    local fastPivots = run_adapter_path(true)
    local fallbackPivots = run_adapter_path(false)
    assert.are.equal(8, #fastPivots)
    assert.are.equal(#fastPivots, #fallbackPivots)
    local phase = VisualAssets.loot_drop_hover_phase("mh_1")
    for i = 1, #fastPivots do
      local a, b = fastPivots[i], fallbackPivots[i]
      for _, field in ipairs({ "x", "y", "z", "r00", "r01", "r02", "r10", "r11", "r12", "r20", "r21", "r22" }) do
        assert.is_true(math.abs(a[field] - b[field]) < 1e-5, "fast vs fallback mismatch on " .. field)
      end
      local expectedY = VisualAssets.loot_drop_hover_pose(mhSpec.offsetY, (i - 1) * 0.5, phase)
      local wx = a.x + a.r00 * px + a.r01 * py + a.r02 * pz
      local wy = a.y + a.r10 * px + a.r11 * py + a.r12 * pz
      local wz = a.z + a.r20 * px + a.r21 * py + a.r22 * pz
      assert.is_true(math.abs(wx - 8.0) < 1e-5)
      assert.is_true(math.abs(wy - expectedY) < 1e-5)
      assert.is_true(math.abs(wz - (-4.0)) < 1e-5)
    end
  end)

  it("BotContainer 整体移除与重建（无逐子 ChildRemoved）时旧单位属性监听严格归零且新容器可正常接管", function()
    local fx = make_env({ isStudio = true, startTime = 100.0 })
    local renderer = ClientInit.start({ env = fx.env, isStudio = true })
    assert.are.equal("modular", renderer.uiMode)

    fx.frameSignal:Fire()
    assert.is_true(fx.botUnit._totalAttrConnCount() > 0)

    local oldContainer = fx.botUnit.Parent
    oldContainer.Parent = nil
    fx.worldChildRemoved:Fire(oldContainer)
    assert.are.equal(0, fx.botUnit._totalAttrConnCount(), "BotContainer 整体移除后其下 unit 监听须立即归零")
    assert.are.equal(0, fx.botChildAdded:count())
    assert.are.equal(0, fx.botChildRemoved:count())

    local botUnit2 = make_attr_char("Bot_2", default_char_attrs())
    botUnit2:SetAttribute(Config.ATTRS.IS_BOT, true)
    botUnit2:SetAttribute(Config.ATTRS.UNIT_ID, Config.BOT_USER_PREFIX .. "2")
    local newBotAdded = make_countable_signal()
    local newBotRemoved = make_countable_signal()
    local newContainer = {
      Name = Config.BOT_CONTAINER_NAME,
      Parent = true,
      ChildAdded = newBotAdded,
      ChildRemoved = newBotRemoved,
      GetChildren = function() return { botUnit2 } end,
    }
    botUnit2.Parent = newContainer
    fx.worldChildAdded:Fire(newContainer)
    fx.frameSignal:Fire()
    assert.is_true(botUnit2._totalAttrConnCount() > 0)
    assert.are.equal(1, newBotAdded:count())

    ClientInit.Destroy()
    assert.are.equal(0, botUnit2._totalAttrConnCount())
    assert.are.equal(0, newBotAdded:count())
    assert.are.equal(0, newBotRemoved:count())
  end)

  it("SeWorldAdapter 统一经 resolve_local_player 懒解析本地玩家（位置/画布/榜首参数一致且安全回退）", function()
    local fx = make_env({ isStudio = false, startTime = 100.0 })
    local currentLp = nil
    local rawPlayers = fx.env.game:GetService("Players")
    local proxiedPlayers = setmetatable({}, {
      __index = function(_, k)
        if k == "LocalPlayer" then
          return currentLp
        end
        return rawPlayers[k]
      end,
    })
    local origGetService = fx.env.game.GetService
    fx.env.game.GetService = function(selfGame, name)
      if name == "Players" then
        return proxiedPlayers
      end
      return origGetService(selfGame, name)
    end

    local adapter = SeWorldAdapter.new({ env = fx.env, isStudio = false })
    assert.is_nil(adapter.world.get_local_user_id())
    assert.is_nil(adapter.world.get_local_position())
    local vpNil = adapter.world.get_leader_view_params({ x = 10, y = 2, z = 20 })
    assert.is_nil(vpNil.localUserId)
    assert.are.equal(1920, vpNil.viewportWidth)
    assert.are.equal(1080, vpNil.viewportHeight)

    local lateChar = {
      GetPosition = function() return { x = 12, y = 1, z = -34 } end,
    }
    currentLp = setmetatable({}, {
      __index = function(_, k)
        if k == "UserId" then return "late_uid_42" end
        if k == "Character" then return lateChar end
        if k == "PlayerGui" then
          return {
            EuiManager = {
              GetDeviceResolution = function() return { x = 2280, y = 1080 } end,
            },
          }
        end
        return nil
      end,
    })

    local lx, ly, lz = adapter.world.get_local_position()
    assert.are.equal(12, lx)
    assert.are.equal(1, ly)
    assert.are.equal(-34, lz)

    local vpLate = adapter.world.get_leader_view_params({ x = 10, y = 2, z = 20 })
    assert.are.equal("late_uid_42", vpLate.localUserId)
    assert.are.equal(2280, vpLate.viewportWidth)
    assert.are.equal(1080, vpLate.viewportHeight)
    assert.are.equal("late_uid_42", adapter.world.get_local_user_id())

    adapter.destroy()
  end)
end)
