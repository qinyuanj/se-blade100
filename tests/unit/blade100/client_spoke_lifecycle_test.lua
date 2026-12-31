local Config = require("common.kernel.api").Config
local ClientInit = require("client.app.api").Bootstrap
local WorldAdapter = require("client.world_fx.api").WorldAdapter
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

local function collect_spoke_nodes(root)
  local nodes = {}
  local seen = {}
  local function visit(node)
    if type(node) ~= "table" or seen[node] then
      return
    end
    seen[node] = true
    nodes[#nodes + 1] = node
    if type(node._attachments) == "table" then
      for i = 1, #node._attachments do
        local record = node._attachments[i]
        if record and record.kind == "call" and record.value ~= nil then
          visit(record.value)
        end
      end
    end
    if type(node._child_slots) == "table" then
      for i = 1, #node._child_slots do
        local slot = node._child_slots[i]
        if slot and slot.epoch ~= nil then
          visit(slot.epoch)
        end
      end
    end
  end
  visit(root)
  return nodes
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

  it("15 轮反复 Init.start/Init.Destroy 后全部引擎连接与唯一属性监听严格归零", function()
    local fx = make_env({ isStudio = true, startTime = 100.0 })

    for round = 1, 15 do
      local renderer = ClientInit.start({ env = fx.env, isStudio = true })
      assert.is_not_nil(renderer.views)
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
      assert.are.equal(#WorldAdapter.ATTR_KEYS, fx.localChar._totalAttrConnCount(), "localChar 应仅有一份唯一真源属性监听")
      assert.is_true(fx.dummyUnit._totalAttrConnCount() > 0)
      assert.is_true(fx.botUnit._totalAttrConnCount() > 0)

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
    assert.are.equal(0, fx.frameSignal:count())
    assert.are.equal(0, fx.stateSignal:count())
    assert.are.equal(0, fx.fxSignal:count())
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
    assert.are.equal(0, boardUpdates, "排行榜关闭态广播不得后台刷新完整榜单")

    renderer.views.leaderboard:Open("kill")
    assert.are.equal(1, boardUpdates, "打开排行榜后仍应正常同步榜单")
  end)

  it("本地 Character 替换自动 drop 旧属性监听且 60fps leaderArrow 保持直调不触发 HudCombatEffect", function()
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

  it("阵亡复活后收到 ALIVE hud_stats 同步隐藏复活面板并恢复战斗 HUD", function()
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
    assert.is_true(lastRs.visible)
    assert.is_true(renderer.hud.signals.combatHudSuppressed:now())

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
    assert.is_table(lastRs)
    assert.is_false(lastRs.visible)
    assert.is_false(renderer.hud.signals.combatHudSuppressed:now())
  end)

  it("WorldAdapter 独立使用（默认直连真实 spoke）支持唯一本地属性监听与 destroy 完整归零", function()
    local fx = make_env({ isStudio = true, startTime = 100.0 })
    local adapter = WorldAdapter.new({ env = fx.env, isStudio = true })

    local attrs1 = adapter.world.get_local_char_attrs()
    assert.are.equal(15, attrs1[Config.ATTRS.MASK])
    assert.are.equal(#WorldAdapter.ATTR_KEYS, fx.localChar._totalAttrConnCount())

    local inputs = adapter.world.get_player_render_inputs(0.0, 0.0)
    assert.is_true(#inputs >= 1)
    assert.are.equal(#WorldAdapter.ATTR_KEYS, fx.localChar._totalAttrConnCount())

    fx.localChar:SetAttribute(Config.ATTRS.MASK, 7)
    assert.are.equal(7, adapter.world.get_local_char_attrs()[Config.ATTRS.MASK])

    adapter.destroy()
    assert.are.equal(0, fx.localChar._totalAttrConnCount())
    assert.are.equal(0, fx.botUnit._totalAttrConnCount())
    assert.are.equal(0, fx.worldChildAdded:count())
    assert.are.equal(0, fx.playerRemovingSignal:count())
  end)

  it("WorldAdapter 对 World 下 LootDrop_* 本地贴地起伏+自转，ChildRemoved 后停止，视距外剔除", function()
    local VisualAssets = require("client.ui_kit.api").VisualAssets
    local fx = make_env({ isStudio = true, startTime = 100.0 })
    local adapter = WorldAdapter.new({ env = fx.env, isStudio = true })
    local pivots = {}
    local nameChanged, visibleChanged = make_countable_signal(), make_countable_signal()
    local drop = {
      Name = "LootDrop_drop_7",
      Parent = true,
      Position = { x = 5.0, y = 0.0, z = 5.0 },
      GetPropertyChangedSignal = function(_, key)
        return key == "Name" and nameChanged or visibleChanged
      end,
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

    drop.ModelVisible = false
    visibleChanged:Fire()
    adapter.visuals.step_loot_drop_hover(3.05, 0.0, 0.0)
    assert.are.equal(20, #pivots)
    drop.Name = "LootDrop_drop_8"
    drop.Position = { x = 12.0, y = 2.0, z = 14.0 }
    drop.ModelVisible = true
    nameChanged:Fire()
    visibleChanged:Fire()
    adapter.visuals.step_loot_drop_hover(3.06, 0.0, 0.0)
    assert.are.equal(21, #pivots)
    assert.are.equal(12.0, pivots[21].pos.x)
    assert.are.equal(14.0, pivots[21].pos.z)
    assert.are.equal(1, nameChanged:count())
    assert.are.equal(1, visibleChanged:count())

    drop.Parent = nil
    fx.worldChildRemoved:Fire(drop)
    adapter.visuals.step_loot_drop_hover(3.1, 0.0, 0.0)
    assert.are.equal(21, #pivots)
    assert.are.equal(0, nameChanged:count())
    assert.are.equal(0, visibleChanged:count())

    adapter.destroy()
  end)

  it("BotContainer 整体移除与重建（无逐子 ChildRemoved）时旧单位属性监听严格归零且新容器可正常接管", function()
    local fx = make_env({ isStudio = true, startTime = 100.0 })
    local renderer = ClientInit.start({ env = fx.env, isStudio = true })
    assert.is_not_nil(renderer.views)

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

  it("WorldAdapter 统一经 resolve_local_player 懒解析本地玩家（位置/画布/榜首参数一致且安全回退）", function()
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

    local adapter = WorldAdapter.new({ env = fx.env, isStudio = false })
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

  it("客户端世界宿主静态作用域：挂载 200 个动态节点后容器与动态节点零空 Tick", function()
    local fx = make_env({ isStudio = true, startTime = 100.0 })
    local capturedTree = nil
    local injected = setmetatable({
      SpokeTree = {
        spawn = function(name, root, services)
          local tree = spoke.SpokeTree.spawn_manual(name, root, services)
          capturedTree = tree
          return tree
        end,
      },
    }, { __index = spoke })
    local botContainer = fx.botUnit.Parent
    local children = { fx.botUnit }
    for i = 2, 200 do
      local unit = make_attr_char("Bot_" .. i, default_char_attrs())
      unit:SetAttribute(Config.ATTRS.IS_BOT, true)
      unit:SetAttribute(Config.ATTRS.UNIT_ID, Config.BOT_USER_PREFIX .. i)
      unit.Parent = botContainer
      children[#children + 1] = unit
    end
    botContainer.GetChildren = function() return children end

    local adapter = WorldAdapter.new({ env = fx.env, isStudio = true, spoke = injected })
    assert.is_not_nil(capturedTree)
    local inputs = adapter.world.get_player_render_inputs(0.0, 0.0)
    assert.is_true(#inputs >= 201)
    assert.is_true(fx.botUnit._totalAttrConnCount() > 0, "动态节点须真实完成挂载而非空跑")
    local drained = 0
    while capturedTree:has_pending() do
      capturedTree:tick()
      drained = drained + 1
    end
    assert.are.equal(0, drained, "200 个动态节点挂载后容器与动态节点均不得产生任何空 Tick，实际待执行 Tick: " .. tostring(drained))
    assert.is_false(capturedTree:has_pending())
    adapter.destroy()
  end)

  it("客户端世界宿主 StaticScope 初始化后释放闭包引用并校验初始化块类型", function()
    local fx = make_env({ isStudio = true, startTime = 100.0 })
    local capturedTree = nil
    local capturedDef = nil
    local injected = setmetatable({
      Epoch = {
        extend = function(name, def)
          capturedDef = def
          return spoke.Epoch.extend(name, def)
        end,
      },
      SpokeTree = {
        spawn = function(name, root, services)
          local tree = spoke.SpokeTree.spawn_manual(name, root, services)
          capturedTree = tree
          return tree
        end,
      },
    }, { __index = spoke })

    local adapter = WorldAdapter.new({ env = fx.env, isStudio = true, spoke = injected })
    assert.is_not_nil(capturedTree)
    assert.is_table(capturedDef)
    assert.is_false(capturedDef.auto_arm_tick_after_init)
    local okBad, errBad = pcall(capturedDef.constructor, {}, "not_a_function")
    assert.is_false(okBad, "StaticScope 须拒绝非函数初始化块")
    assert.is_not_nil(tostring(errBad):find("StaticScope.new expects a block function", 1, true))

    local inputs = adapter.world.get_player_render_inputs(0.0, 0.0)
    assert.is_true(#inputs >= 3, "动态节点须真实挂载")
    local nodes = collect_spoke_nodes(capturedTree.main)
    local dynamicScopeCount = 0
    for _, node in ipairs(nodes) do
      if type(node.name) == "string" and (node.name:find("UnitAttrs:", 1, true) == 1 or node.name:find("BotContainerWatcher", 1, true) == 1) then
        dynamicScopeCount = dynamicScopeCount + 1
      end
      assert.is_nil(node._init_fn, "静态作用域初始化后须释放初始化闭包引用: " .. tostring(node.name))
    end
    assert.is_true(dynamicScopeCount >= 2, "应已创建宿主挂载与动态节点静态作用域，实际: " .. tostring(dynamicScopeCount))
    adapter.destroy()
  end)

  it("客户端世界宿主信号字段读取与 Connect 异常均被 pcall 防护", function()
    local fx = make_env({ isStudio = true, startTime = 100.0 })
    local function make_throwing_signal()
      return setmetatable({}, {
        __index = function(_, key)
          if key == "Connect" then
            error("simulated Connect field read failure")
          end
          return nil
        end,
      })
    end
    local world = fx.env.game:GetService("World")
    local players = fx.env.game:GetService("Players")
    world.ChildAdded = make_throwing_signal()
    fx.botUnit.Parent.ChildAdded = make_throwing_signal()
    players.PlayerRemoving = make_throwing_signal()
    fx.localChar.GetAttributeChangedSignal = function()
      return make_throwing_signal()
    end

    local adapter = WorldAdapter.new({ env = fx.env, isStudio = true })
    local ok, err = pcall(function()
      local inputs = adapter.world.get_player_render_inputs(0.0, 0.0)
      assert.is_true(#inputs >= 1)
    end)
    adapter.destroy()
    assert.is_true(ok, "信号字段读取/Connect 抛错不得逃逸静态 Init: " .. tostring(err))
  end)

  it("spoke.batch 内首次触达 AI 蛋仔与假人时身份监听同步就绪不被误杀", function()
    local fx = make_env({ isStudio = true, startTime = 100.0 })
    local adapter = WorldAdapter.new({ env = fx.env, isStudio = true })
    local newBotId = Config.BOT_USER_PREFIX .. "batch_renamed"
    local newDummyId = Config.GM_DUMMY_PREFIX .. "batch_renamed"
    spoke.batch(function()
      local inputs = adapter.world.get_player_render_inputs(0.0, 0.0)
      assert.is_true(#inputs >= 3)
      fx.botUnit:SetAttribute(Config.ATTRS.UNIT_ID, newBotId)
      fx.dummyUnit:SetAttribute(Config.ATTRS.DUMMY_ID, newDummyId)
      local nextInputs = adapter.world.get_player_render_inputs(0.0, 0.0)
      local seen = {}
      for i = 1, #nextInputs do
        seen[nextInputs[i].userId] = true
      end
      assert.is_true(seen[newBotId] == true, "batch 内首次触达 AI 蛋仔后身份监听须同步就绪")
      assert.is_true(seen[newDummyId] == true, "batch 内首次触达假人后身份监听须同步就绪")
    end)
    adapter.destroy()
  end)

  it("缺信号属性回退轮询不因 batch 内首次触达的假阳性判定而冻结", function()
    local fx = make_env({ isStudio = true, startTime = 100.0 })
    local attrs = default_char_attrs()
    attrs[Config.ATTRS.IS_BOT] = true
    attrs[Config.ATTRS.UNIT_ID] = Config.BOT_USER_PREFIX .. "fallback"
    local fallback = make_attr_char("Bot_Fallback", attrs)
    local origGetSignal = fallback.GetAttributeChangedSignal
    fallback.GetAttributeChangedSignal = function(selfChar, key)
      if key == Config.ATTRS.MASK then
        return nil
      end
      return origGetSignal(selfChar, key)
    end
    local botContainer = fx.botUnit.Parent
    botContainer.GetChildren = function() return { fx.botUnit, fallback } end

    local adapter = WorldAdapter.new({ env = fx.env, isStudio = true })
    spoke.batch(function()
      local first = adapter.world.get_player_render_inputs(0.0, 0.0)
      local seenFirst = false
      for i = 1, #first do
        if first[i].userId == attrs[Config.ATTRS.UNIT_ID] then
          seenFirst = true
        end
      end
      assert.is_true(seenFirst)
      fallback:SetAttribute(Config.ATTRS.MASK, 7)
      local second = adapter.world.get_player_render_inputs(0.0, 0.0)
      local seenSecond = nil
      for i = 1, #second do
        if second[i].userId == attrs[Config.ATTRS.UNIT_ID] then
          seenSecond = second[i]
        end
      end
      assert.is_not_nil(seenSecond)
      assert.are.equal(7, seenSecond.attrs[Config.ATTRS.MASK], "缺信号属性须回退逐帧读取而非被假阳性冻结")
    end)
    assert.are.equal(0, fallback._attrSignals[Config.ATTRS.ANCHOR_TIME]:count(), "回退轮询单位不应残留逐键属性连接")
    adapter.destroy()
  end)

  it("spoke.batch 内新建世界宿主同步挂载玩家退场监听并在同批退场时清理属性连接", function()
    local fx = make_env({ isStudio = true, startTime = 100.0 })
    local adapter
    spoke.batch(function()
      adapter = WorldAdapter.new({ env = fx.env, isStudio = true })
      adapter.world.get_local_char_attrs()
      assert.is_true(fx.localChar._totalAttrConnCount() > 0, "初始化帧内本地角色属性监听须同步就绪")
      fx.playerRemovingSignal:Fire(fx.localPlayer)
      assert.are.equal(0, fx.localChar._totalAttrConnCount(), "同批退场须同步释放属性监听")
    end)
    assert.are.equal(0, fx.localChar._totalAttrConnCount())
    adapter.destroy()
  end)

  it("冷启动静态作用域：零 LambdaEpoch、会话根按 HudStore→UiPanels→SessionConns 装配且无空 Tick", function()
    local fx = make_env({ isStudio = true, startTime = 100.0 })
    local lambdaCalls = {}
    local dockNames = {}
    local capturedSessionTree = nil
    local origLambdaNew = spoke.LambdaEpoch.new
    local origDockNew = spoke.Dock.new
    local origSpawn = spoke.SpokeTree.spawn
    local origSpawnManual = spoke.SpokeTree.spawn_manual

    spoke.LambdaEpoch.new = function(...)
      local name = type(select(1, ...)) == "string" and select(1, ...) or "<unnamed>"
      lambdaCalls[#lambdaCalls + 1] = name
      return origLambdaNew(...)
    end
    spoke.Dock.new = function(...)
      local name = type(select(1, ...)) == "string" and select(1, ...) or "<unnamed>"
      dockNames[#dockNames + 1] = name
      return origDockNew(...)
    end
    spoke.SpokeTree.spawn = function(first, second, third)
      local name, root, services
      if type(first) == "string" then
        name, root, services = first, second, third
      else
        name, root, services = "SpokeTree", first, second
      end
      local tree = origSpawnManual(name, root, services)
      if name == "ClientSessionTree" then
        capturedSessionTree = tree
      end
      return tree
    end

    local ok, err = pcall(function()
      ClientInit.start({ env = fx.env, isStudio = true })
    end)

    spoke.LambdaEpoch.new = origLambdaNew
    spoke.Dock.new = origDockNew
    spoke.SpokeTree.spawn = origSpawn

    assert.is_true(ok, tostring(err))
    assert.are.same({}, lambdaCalls, "冷启动静态挂载不得创建依赖空 Tick 的 LambdaEpoch")
    assert.are.equal("HudStore", dockNames[1], "会话根须先装配 HudStore")
    assert.are.equal("UiPanels", dockNames[2], "会话根须再装配 UiPanels")
    assert.are.equal("SessionConns", dockNames[3], "会话根须最后装配 SessionConns")
    assert.is_not_nil(capturedSessionTree)
    local drained = 0
    while capturedSessionTree:has_pending() do
      capturedSessionTree:tick()
      drained = drained + 1
      assert.is_true(drained <= 10, "冷启动后仅保留 Effect/Memo 的首次求值 Tick，实际: " .. tostring(drained))
    end
    assert.is_false(capturedSessionTree:has_pending())
  end)

  it("视图初始化中途抛错时按严格逆序回滚全部界面节点且不残留连接", function()
    local fx = make_env({ isStudio = true, startTime = 100.0 })
    local HudApi = require("client.hud.api")
    local MenuApi = require("client.menus.api")
    local GmApi = require("client.devtools.gm.api")
    local classes = {
      { name = "hud", cls = HudApi.UiHudView },
      { name = "respawn", cls = MenuApi.UiRespawnShopView },
      { name = "leaderboard", cls = MenuApi.UiLeaderboardView },
      { name = "gm", cls = GmApi.UiGmPanel },
    }
    local destroyOrder = {}
    local originals = {}
    local initDepth = 0
    for _, item in ipairs(classes) do
      originals[item.name] = { Init = item.cls.Init, Destroy = item.cls.Destroy }
      item.cls.Init = function(selfView, ctx)
        initDepth = initDepth + 1
        local okInit, errInit = pcall(originals[item.name].Init, selfView, ctx)
        initDepth = initDepth - 1
        if not okInit then
          error(errInit, 0)
        end
      end
      item.cls.Destroy = function(selfView)
        if initDepth == 0 then
          destroyOrder[#destroyOrder + 1] = item.name
        end
        return originals[item.name].Destroy(selfView)
      end
    end
    local origLeaderInit = originals.leaderboard.Init
    classes[3].cls.Init = function(selfView, ctx)
      initDepth = initDepth + 1
      local okInit, errInit = pcall(origLeaderInit, selfView, ctx)
      initDepth = initDepth - 1
      if not okInit then
        error(errInit, 0)
      end
      error("simulated leaderboard init failure")
    end

    local ok, err = pcall(function()
      ClientInit.start({ env = fx.env, isStudio = true })
    end)

    for _, item in ipairs(classes) do
      item.cls.Init = originals[item.name].Init
      item.cls.Destroy = originals[item.name].Destroy
    end

    assert.is_false(ok, "视图初始化抛错须向上传播")
    assert.is_not_nil(tostring(err):find("simulated leaderboard init failure", 1, true))
    assert.are.same({ "leaderboard", "respawn", "hud" }, destroyOrder, "已初始化视图须按严格逆序回滚销毁")
    assert.is_true(#fx.created > 0)
    for i, node in ipairs(fx.created) do
      assert.is_true(node.removed == true, "回滚后不得残留界面节点 #" .. i .. " " .. tostring(node.Name))
    end
    assert.are.equal(0, fx.stateSignal:count())
    assert.are.equal(0, fx.fxSignal:count())
    assert.are.equal(0, fx.frameSignal:count())
    assert.are.equal(0, fx.inputSignal:count())
    assert.are.equal(0, fx.playerRemovingSignal:count())
    assert.are.equal(0, fx.worldChildAdded:count())
    assert.are.equal(0, fx.worldChildRemoved:count())
    assert.are.equal(0, fx.localChar._totalAttrConnCount())

    local renderer = ClientInit.start({ env = fx.env, isStudio = true })
    assert.is_not_nil(renderer.views)
  end)

  it("视图节点创建中途抛错时回滚已创建的部分节点与连接", function()
    local fx = make_env({ isStudio = true, startTime = 100.0 })
    local world = fx.env.game:GetService("World")
    local origCreateUnit = world.CreateUnit
    world.CreateUnit = function(selfWorld, className, desc)
      if desc and desc.Name == "img_hpBg" then
        error("simulated node create failure")
      end
      return origCreateUnit(selfWorld, className, desc)
    end

    local ok, err = pcall(function()
      ClientInit.start({ env = fx.env, isStudio = true })
    end)

    world.CreateUnit = origCreateUnit

    assert.is_false(ok)
    assert.is_not_nil(tostring(err):find("simulated node create failure", 1, true))
    assert.is_true(#fx.created > 0)
    for i, node in ipairs(fx.created) do
      assert.is_true(node.removed == true, "半初始化节点不得残留 #" .. i .. " " .. tostring(node.Name))
    end
    assert.are.equal(0, fx.stateSignal:count())
    assert.are.equal(0, fx.fxSignal:count())
    assert.are.equal(0, fx.frameSignal:count())
    assert.are.equal(0, fx.inputSignal:count())
    assert.are.equal(0, fx.localChar._totalAttrConnCount())
  end)

  it("连接绑定中途抛错时按逆序回滚全部视图与事件连接且零残留", function()
    local fx = make_env({ isStudio = true, startTime = 100.0 })
    local HudApi = require("client.hud.api")
    local MenuApi = require("client.menus.api")
    local GmApi = require("client.devtools.gm.api")
    local classes = {
      { name = "hud", cls = HudApi.UiHudView },
      { name = "respawn", cls = MenuApi.UiRespawnShopView },
      { name = "leaderboard", cls = MenuApi.UiLeaderboardView },
      { name = "gm", cls = GmApi.UiGmPanel },
    }
    local destroyOrder = {}
    local originals = {}
    local initDepth = 0
    for _, item in ipairs(classes) do
      originals[item.name] = { Init = item.cls.Init, Destroy = item.cls.Destroy }
      item.cls.Init = function(selfView, ctx)
        initDepth = initDepth + 1
        local okInit, errInit = pcall(originals[item.name].Init, selfView, ctx)
        initDepth = initDepth - 1
        if not okInit then
          error(errInit, 0)
        end
      end
      item.cls.Destroy = function(selfView)
        if initDepth == 0 then
          destroyOrder[#destroyOrder + 1] = item.name
        end
        return originals[item.name].Destroy(selfView)
      end
    end

    local ok, err = pcall(function()
      ClientInit.start({
        env = fx.env,
        isStudio = true,
        bindFrameUpdate = function()
          error("simulated frame bind failure")
        end,
      })
    end)

    for _, item in ipairs(classes) do
      item.cls.Init = originals[item.name].Init
      item.cls.Destroy = originals[item.name].Destroy
    end

    assert.is_false(ok)
    assert.is_not_nil(tostring(err):find("simulated frame bind failure", 1, true))
    assert.are.same({ "gm", "leaderboard", "respawn", "hud" }, destroyOrder)
    for i, node in ipairs(fx.created) do
      assert.is_true(node.removed == true, "回滚后不得残留界面节点 #" .. i .. " " .. tostring(node.Name))
    end
    assert.are.equal(0, fx.stateSignal:count())
    assert.are.equal(0, fx.fxSignal:count())
    assert.are.equal(0, fx.frameSignal:count())
    assert.are.equal(0, fx.inputSignal:count())
    assert.are.equal(0, fx.playerRemovingSignal:count())
    assert.are.equal(0, fx.worldChildAdded:count())
    assert.are.equal(0, fx.worldChildRemoved:count())
    assert.are.equal(0, fx.localChar._totalAttrConnCount())
  end)

  it("销毁清理期间重入 Destroy 严格幂等且不二次析构", function()
    local fx = make_env({ isStudio = true, startTime = 100.0 })
    local renderer = ClientInit.start({ env = fx.env, isStudio = true })
    local destroyCounts = {}
    local reentered = false
    for name, view in pairs(renderer.views) do
      local origDestroy = view.Destroy
      view.Destroy = function(selfView)
        destroyCounts[name] = (destroyCounts[name] or 0) + 1
        origDestroy(selfView)
        if name == "respawn" and not reentered then
          reentered = true
          ClientInit.Destroy()
          ClientInit.Destroy()
        end
      end
    end

    ClientInit.Destroy()
    ClientInit.Destroy()

    assert.is_true(reentered)
    assert.are.equal(1, destroyCounts.hud or 0)
    assert.are.equal(1, destroyCounts.respawn or 0)
    assert.are.equal(1, destroyCounts.leaderboard or 0)
    assert.are.equal(1, destroyCounts.gm or 0)
    assert.are.equal(0, fx.frameSignal:count())
    assert.are.equal(0, fx.stateSignal:count())
    assert.are.equal(0, fx.fxSignal:count())
    assert.are.equal(0, fx.inputSignal:count())
    assert.are.equal(0, fx.localChar._totalAttrConnCount())
  end)
end)
