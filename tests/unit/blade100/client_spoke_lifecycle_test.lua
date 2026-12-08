-- ClientInit Spoke 生命周期、batch 合并、回调重入、面板级故障隔离与归零专项测试
local Config = require("common.blade100.config")
local ClientInit = require("client.blade100.init")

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

local function count_state_subs(state)
  local trig = state and state._trigger
  local subs = trig and trig._subs
  if type(subs) ~= "table" then
    return 0
  end
  local c = 0
  for i = 1, #subs do
    if subs[i] and subs[i].fn ~= nil then
      c = c + 1
    end
  end
  return c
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
    B_ShieldEnd = 0.0,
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

  it("15 轮反复 Init.start/Init.Destroy 后全部引擎连接、属性监听、SpokeTree 与 State 订阅严格归零", function()
    local fx = make_env({ isStudio = true, startTime = 100.0 })
    local lastTrees = nil
    local lastStates = nil

    for round = 1, 15 do
      local renderer = ClientInit.start({ env = fx.env, isStudio = true })
      assert.are.equal("modular", renderer.uiMode)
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
      assert.is_true(fx.localChar._totalAttrConnCount() > 0)
      assert.is_true(fx.dummyUnit._totalAttrConnCount() > 0)
      assert.is_true(fx.botUnit._totalAttrConnCount() > 0)

      lastTrees = renderer._trees
      lastStates = renderer._uiStates
      ClientInit.Destroy()
      -- 重复 Destroy 幂等安全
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
      assert.is_true(lastTrees.ui.localChar.is_detached)
      assert.is_true(lastTrees.ui.hud.is_detached)
      assert.is_true(lastTrees.ui.respawn.is_detached)
      assert.is_true(lastTrees.ui.leaderboard.is_detached)
      assert.is_true(lastTrees.ui.gm.is_detached)
      for name, st in pairs(lastStates) do
        assert.are.equal(0, count_state_subs(st), "State " .. name .. " 订阅未归零")
      end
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

    -- 1. 先进入死亡状态显示复活面板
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

    -- 2. 下发存活态 hud_stats：同包同时触发 update_hud 与 update_respawn_ui，经 spoke.batch 合并后 Respawn 仅刷新 1 次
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

    -- 3. room_leaderboards 同包同时写 leaderState 与 leaderboards：MiniBoard 合并仅刷新 1 次且同步可见
    miniBoardCalls = 0
    local Protocol = require("common.blade100.protocol")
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
    assert.is_nil(trees1.ui.hud.fault)
    assert.is_true(trees1.session.is_detached)
    assert.is_true(trees1.ui.hud.is_detached)
    assert.are.equal(0, fx.frameSignal:count())
    assert.are.equal(0, fx.stateSignal:count())
    assert.are.equal(0, fx.localChar._totalAttrConnCount())

    -- 再次启动并在回调内重入热切换 Init.start 到全新环境 fx2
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

  it("面板级 tree.fault 故障隔离：RespawnPanelTree 抛错仅令自身 fault，Hud/Leaderboard/Gm/Session 树照常运行", function()
    local fx = make_env({ isStudio = true, startTime = 100.0 })
    local loggedErrors = {}
    local silentLogger = {
      log = function() end,
      error = function(_, msg) loggedErrors[#loggedErrors + 1] = msg end,
    }
    local renderer = ClientInit.start({ env = fx.env, isStudio = true, logger = silentLogger })

    -- 令 RespawnPanelTree 首次收到 respawn_state 时抛出异常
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

    assert.is_not_nil(renderer._trees.ui.respawn.fault, "RespawnPanelTree 应进入 fault 状态")
    assert.is_true(#loggedErrors >= 1)
    assert.is_nil(renderer._trees.ui.hud.fault, "HudPanelTree 不得受 RespawnPanelTree 故障连坐")
    assert.is_nil(renderer._trees.ui.leaderboard.fault)
    assert.is_nil(renderer._trees.ui.gm.fault)
    assert.is_nil(renderer._trees.session.fault)
    assert.is_nil(renderer._trees.clientHost.fault)

    -- 故障之后下发 hud_stats 与 room_leaderboards，其余面板仍照常响应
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
    local Protocol = require("common.blade100.protocol")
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

    -- 切换本地角色到 charB，旧 charA 连接必须立刻归零
    local charB = make_attr_char("Player_p1_respawn", default_char_attrs())
    fx.localPlayer.Character = charB
    fx.set_time(100.1)
    fx.frameSignal:Fire()
    assert.are.equal(0, fx.localChar._totalAttrConnCount(), "切换角色后旧角色属性监听须立即 drop 归零")
    assert.is_true(charB._totalAttrConnCount() > 0)

    -- 角色清空为 nil，charB 连接归零
    fx.localPlayer.Character = nil
    fx.set_time(100.2)
    fx.frameSignal:Fire()
    assert.are.equal(0, charB._totalAttrConnCount())

    -- 验证 update_leader_arrow 直调路径不触发 HudView:UpdateHud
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

    renderer.hud:set_leader_arrow({ visible = true, screenAngleDeg = 45, normX = 0.7, normY = 0.7, alpha = 1.0 })
    assert.are.equal(1, arrowCalls)
    assert.are.equal(0, hudCalls)
  end)

  it("同批次兄弟 Effect 重入安全：HudCombatEffect 内 Destroy 后兄弟 HudMiniBoardEffect 不得操作已销毁视图", function()
    local spoke = require("common.packages.spoke.api")
    local fx = make_env({ isStudio = true, startTime = 100.0 })
    local renderer = ClientInit.start({ env = fx.env, isStudio = true })

    local destroyed = false
    local miniRanAfterDestroy = false
    local origHud = renderer.views.hud.UpdateHud
    renderer.views.hud.UpdateHud = function(selfView, hs, mask, now)
      origHud(selfView, hs, mask, now)
      if not destroyed then
        destroyed = true
        ClientInit.Destroy()
      end
    end
    local origMini = renderer.views.hud.UpdateMiniBoard
    renderer.views.hud.UpdateMiniBoard = function(selfView, leader, boards, uid)
      if destroyed then
        miniRanAfterDestroy = true
      end
      return origMini(selfView, leader, boards, uid)
    end

    spoke.batch(function()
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
    end)

    assert.is_true(destroyed)
    assert.is_false(miniRanAfterDestroy, "Destroy 后同树兄弟 Effect 不得继续调用已销毁视图")
  end)

  it("RespawnPanelTree 精确透传 update_respawn_ui(nil)，不会误回退旧 respawnState", function()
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

    renderer.hud.host.update_respawn_ui(nil)
    assert.is_nil(lastRs, "显式 update_respawn_ui(nil) 须透传 nil 而非旧缓存")
  end)

  it("Legacy UI 适配器切 root 自动清理旧按钮连接，且 Destroy 后切换 root 不抛 Cannot Call while detaching", function()
    local btn1 = { Name = "Blade100_UseItemButton", OnClicked = make_countable_signal() }
    local btn2 = { Name = "Blade100_UseItemButton", OnClicked = make_countable_signal() }
    local hudPanel = { Name = "Blade100_HudPanel", FindFirstChild = function() return nil end }
    local root1 = {
      Name = "Root1",
      FindFirstChild = function(_, n)
        if n == "Blade100_HudPanel" then return hudPanel end
        if n == "Blade100_UseItemButton" then return btn1 end
        return nil
      end,
    }
    local root2 = {
      Name = "Root2",
      FindFirstChild = function(_, n)
        if n == "Blade100_HudPanel" then return hudPanel end
        if n == "Blade100_UseItemButton" then return btn2 end
        return nil
      end,
    }
    local root3 = {
      Name = "Root3",
      FindFirstChild = function(_, n)
        if n == "Blade100_HudPanel" then return hudPanel end
        if n == "Blade100_UseItemButton" then return { Name = "Blade100_UseItemButton", OnClicked = make_countable_signal() } end
        return nil
      end,
    }

    local curRoot = root1
    local lp = { UserId = "p1", PlayerGui = { EuiManager = { GetRootNode = function() return curRoot end } } }
    local services = {
      Players = { LocalPlayer = lp, GetPlayers = function() return { lp } end },
      RunService = { FrameUpdate = make_countable_signal() },
      World = { GetServerTime = function() return 100.0 end },
      StarterGui = { SetCoreGuiEnabled = function() end },
    }
    local env = {
      game = { GetService = function(_, n) return services[n] end },
      Vector2 = { New = function(x, y) return { x = x, y = y } end },
      Vector3 = { New = function(x, y, z) return { x = x, y = y, z = z } end },
      Enums = { CoreGuiType = {} },
      RemoteEvent = { New = function() return { OnClientEvent = make_countable_signal(), FireServer = function() end } end },
    }

    local renderer = ClientInit.start({ env = env })
    assert.are.equal("legacy", renderer.uiMode)
    assert.are.equal(1, btn1.OnClicked:count())

    -- 运行期切换 rootNode，旧 root1 按钮连接自动归零，新 root2 按钮接管
    curRoot = root2
    renderer.hud.host.update_hud({ bladeLevel = 2 })
    assert.are.equal(0, btn1.OnClicked:count(), "切 root 后旧按钮监听应自动断开")
    assert.are.equal(1, btn2.OnClicked:count())

    -- Destroy 后连接归零，且继续调用 update_hud 切 root3 不得崩溃
    local uiHost = renderer.hud.host
    ClientInit.Destroy()
    assert.are.equal(0, btn2.OnClicked:count())
    curRoot = root3
    local ok, err = pcall(function()
      uiHost.update_hud({ bladeLevel = 3 })
    end)
    assert.is_true(ok, "Destroy 后 legacy adapter 不得抛错: " .. tostring(err))
  end)

  it("BotContainer 整体移除与重建（无逐子 ChildRemoved）时旧单位属性监听严格归零且新容器可正常接管", function()
    local fx = make_env({ isStudio = true, startTime = 100.0 })
    local renderer = ClientInit.start({ env = fx.env, isStudio = true })
    assert.are.equal("modular", renderer.uiMode)

    fx.frameSignal:Fire()
    assert.is_true(fx.botUnit._totalAttrConnCount() > 0)

    -- 模拟引擎直接从 World 移除整个 BotContainer 而不逐子触发 ChildRemoved
    local oldContainer = fx.botUnit.Parent
    oldContainer.Parent = nil
    fx.worldChildRemoved:Fire(oldContainer)
    assert.are.equal(0, fx.botUnit._totalAttrConnCount(), "BotContainer 整体移除后其下 unit 监听须立即归零")
    assert.are.equal(0, fx.botChildAdded:count())
    assert.are.equal(0, fx.botChildRemoved:count())

    -- 模拟重建全新 BotContainer 并装入新 botUnit2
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
end)
