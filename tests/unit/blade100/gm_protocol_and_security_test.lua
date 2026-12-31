local Config = require("common.kernel.api").Config
local FakeHost = require("tests.support.fake_host")
local Runtime = require("server.app.api").Runtime
local LeaderboardStore = require("server.shop_rank.api").LeaderboardStore
local Economy = require("server.shop_rank.api").Economy
local HostTestEnv = require("tests.support.host_test_env")
local ClientInit = require("client.app.api").Bootstrap

local make_signal = HostTestEnv.make_signal

local function make_mock_client_env(isStudioReturn)
  local created = {}
  local byName = {}
  local remoteCreated = {}
  local stateSignal = make_signal()
  local fxSignal = make_signal()
  local frameSignal = make_signal()
  local inputSignal = make_signal()
  local gmSent = {}

  local function make_node(className, name, props)
    local raw = {
      ClassName = className,
      Name = name or className,
      Visible = true,
      TouchEnabled = false,
      children = {},
      removed = false,
      OnClicked = make_signal(),
      OnTouchBegan = make_signal(),
      OnTouchEnded = make_signal(),
    }
    for k, v in pairs(props or {}) do
      raw[k] = v
    end
    local node = {}
    function node:FindFirstChild(targetName, recursive)
      for _, ch in ipairs(raw.children) do
        if ch.Name == targetName then
          return ch
        end
        if recursive then
          local found = ch:FindFirstChild(targetName, true)
          if found then
            return found
          end
        end
      end
      return nil
    end
    function node:RemoveFromParent()
      raw.removed = true
    end
    function node:PlayAnimation() end
    function node:StopAnimation() end
    return setmetatable(node, {
      __index = function(_, k) return raw[k] end,
      __newindex = function(_, k, v) raw[k] = v end,
    })
  end

  local rootNode = make_node("EUILayout", "Root", { Visible = true })
  local localChar = {
    pos = { x = 0, y = 2, z = 0 },
    attrs = {
      B_State = Config.PLAYER_STATE.ALIVE,
      B_AnchorTime = 0,
      B_AnchorTheta = 0,
      B_Omega = math.rad(90),
      B_Count = 3,
      B_Len = 3.0,
      B_Level = 1,
      B_Mask = 7,
      B_InvulnerableEnd = 0,
      B_StunEnd = 0,
      B_SlowEnd = 0,
      B_ReforgeEnd = 0,
      B_IsLeader = false,
    },
    GetPosition = function(self) return self.pos end,
    GetAttribute = function(self, k) return self.attrs[k] end,
    EnableFresnelEffect = function() end,
  }
  local localPlayer = {
    UserId = "p_client",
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
      GetServerTime = function() return 10.0 end,
      CreateUnit = function(_, className, desc)
        if className == "RenderUnit" then
          return { ModelVisible = false, Scale = nil, PivotTo = function() end }
        end
        local n = make_node(className, desc and desc.Name or className, desc)
        if desc and desc.Parent and desc.Parent.children then
          desc.Parent.children[#desc.Parent.children + 1] = n
        end
        created[#created + 1] = n
        if n.Name then
          byName[n.Name] = n
        end
        return n
      end,
    },
    Players = {
      LocalPlayer = localPlayer,
      GetPlayers = function() return { localPlayer } end,
      GetPlayerByUserId = function(_, uid) return uid == localPlayer.UserId and localPlayer or nil end,
    },
    CameraService = {
      ViewportSize = { x = 1920, y = 1080 },
      WorldToScreenPoint = function() return { x = 960, y = 540, z = 10 }, true end,
    },
    StarterGui = { SetCoreGuiEnabled = function() end },
    UserInputService = { InputBegan = inputSignal },
    RunService = {
      FrameUpdate = frameSignal,
      IsStudio = function() return isStudioReturn end,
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
    Vector4 = { New = function(t, b, l, r) return { x = t, y = b, z = l, w = r, top = t, bottom = b, left = l, right = r } end },
    Vector3 = { New = function(x, y, z) return { x = x, y = y, z = z } end },
    CFrame = {
      New = function(v) return { pos = v } end,
      LookAlong = function(pos, dir) return { pos = pos, dir = dir } end,
    },
    Color = { New = function(r, g, b, a) return { r = r, g = g, b = b, a = a } end },
    Color3 = { FromRGB = function(r, g, b) return { r = r, g = g, b = b } end },
    RemoteEvent = {
      New = function(name)
        remoteCreated[name] = (remoteCreated[name] or 0) + 1
        if name == Config.EVENTS.STATE then
          return { OnClientEvent = stateSignal }
        elseif name == Config.EVENTS.FX then
          return { OnClientEvent = fxSignal }
        elseif name == Config.EVENTS.GM then
          return {
            FireServer = function(_, payload)
              gmSent[#gmSent + 1] = payload
            end,
            OnClientEvent = make_signal(),
          }
        end
        return { FireServer = function() end, OnClientEvent = make_signal() }
      end,
    },
    game = { GetService = function(_, name) return services[name] end },
  }

  return {
    env = env,
    rootNode = rootNode,
    created = created,
    byName = byName,
    remoteCreated = remoteCreated,
    gmSent = gmSent,
  }
end

describe("blade100 GM 协议声明式白名单与零副作用校验", function()
  it("require common.protocol.api.GmProtocol 零引擎依赖且零全局副作用", function()
    package.loaded["common.protocol.api"] = nil
    package.loaded["common.protocol.gm_protocol"] = nil
    local beforeKeys = {}
    for k, _ in pairs(_G) do
      beforeKeys[k] = true
    end

    local GmProtocol = require("common.protocol.api").GmProtocol
    assert.is_table(GmProtocol)
    assert.is_table(GmProtocol.PANEL_ITEMS)
    assert.is_function(GmProtocol.validate_command)

    for k, _ in pairs(_G) do
      assert.is_true(beforeKeys[k] == true, "require gm_protocol 不得污染全局命名空间: " .. tostring(k))
    end
  end)

  it("PANEL_ITEMS 完整性、TAB_ORDER、MAX_TOTAL_STEPS 与 validate_command 白名单校验", function()
    local GmProtocol = require("common.protocol.api").GmProtocol

    assert.are.same({ "self", "items", "range" }, GmProtocol.TAB_ORDER)
    assert.are.same({ lv = 20, cnt = 20, spd = 20, len = 20, move = 20, hp = 20 }, GmProtocol.MAX_TOTAL_STEPS)

    local seenIds = {}
    local seenActions = {}
    local tabCounts = { self = 0, items = 0, range = 0 }

    for _, item in ipairs(GmProtocol.PANEL_ITEMS) do
      assert.is_string(item.id)
      assert.is_true(#item.id > 0)
      assert.is_nil(seenIds[item.id], "重复的 PANEL_ITEMS id: " .. tostring(item.id))
      seenIds[item.id] = true

      assert.is_not_nil(tabCounts[item.tab], "非法 tab: " .. tostring(item.tab))
      tabCounts[item.tab] = tabCounts[item.tab] + 1

      assert.is_string(item.label)
      assert.is_true(#item.label > 0)
      assert.is_string(item.tone)
      assert.is_string(item.action)
      seenActions[item.action] = true

      local cmd = { action = item.action }
      if type(item.args) == "table" then
        for k, v in pairs(item.args) do
          cmd[k] = v
        end
      end
      local ok, norm = GmProtocol.validate_command(cmd)
      assert.is_true(ok, "PANEL_ITEMS 条目必须通过 validate_command: " .. tostring(item.id) .. " -> " .. tostring(norm))
      assert.are.equal(item.action, norm.action)
    end

    assert.are.equal(13, tabCounts.self)
    assert.are.equal(7, tabCounts.items)
    assert.are.equal(7, tabCounts.range)

    assert.is_true(seenIds.clear_perm_save == true, "缺少清空永久存档按钮")
    assert.is_nil(seenIds.reset_perm_stats, "旧重置永久强化按钮应被清空永久存档替换")
    assert.is_nil(GmProtocol.ACTIONS.RESET_PERM_STATS)
    assert.are.equal("clear_perm_save", GmProtocol.ACTIONS.CLEAR_PERM_SAVE)
    assert.is_false(GmProtocol.validate_command({ action = "reset_perm_stats" }))

    for _, keptId in ipairs({
      "spawn_dummy_zero", "spawn_dummy_normal", "spawn_dummy_maxed",
      "clear_dummies", "dummy_patrol", "dummy_leader", "ai_clear_bots",
    }) do
      assert.is_true(seenIds[keptId] == true, "缺少保留的靶场按钮: " .. keptId)
    end

    local okReset, normReset = GmProtocol.validate_command({ action = "reset_sandbox" })
    assert.is_true(okReset)
    assert.are.equal("reset_sandbox", normReset.action)
    seenActions.reset_sandbox = true

    local expectedActions = {
      "upgrade_stat", "max_all_stats", "reset_stats",
      "clear_perm_save",
      "apply_shield", "break_all_blades", "kill_self", "add_kill",
      "give_held_item", "spawn_ice",
      "spawn_dummy", "dummy_action", "clear_dummies", "ai_clear_bots", "reset_sandbox",
    }
    for _, act in ipairs(expectedActions) do
      assert.is_true(seenActions[act] == true, "缺少预期动作: " .. act)
      assert.is_string(GmProtocol.ACTION_LABELS[act], "缺少动作回执标签: " .. act)
    end

    local ack = GmProtocol.build_ack(true, "ai_set_target", nil, { target = 60 })
    assert.is_true(ack.ok)
    assert.are.equal("ai_set_target", ack.action)
    assert.are.equal(60, ack.target)

    assert.are.equal("ai_set_target", GmProtocol.ACTIONS.AI_SET_TARGET)
    assert.are.equal("ai_clear_bots", GmProtocol.ACTIONS.AI_CLEAR_BOTS)
    assert.is_string(GmProtocol.ACTION_LABELS.ai_set_target)
    assert.is_string(GmProtocol.ACTION_LABELS.ai_clear_bots)

    local okAiTarget0, normAiTarget0 = GmProtocol.validate_command({ action = "ai_set_target", count = 0 })
    assert.is_true(okAiTarget0)
    assert.are.equal(0, normAiTarget0.count)
    local okAiTarget100, normAiTarget100 = GmProtocol.validate_command({ action = "ai_set_target", count = 100 })
    assert.is_true(okAiTarget100)
    assert.are.equal(100, normAiTarget100.count)

    local okAiClear, normAiClear = GmProtocol.validate_command({ action = "ai_clear_bots" })
    assert.is_true(okAiClear)
    assert.are.equal("ai_clear_bots", normAiClear.action)

    for _, badAi in ipairs({
      { action = "ai_set_target" },
      { action = "ai_set_target", count = -1 },
      { action = "ai_set_target", count = 101 },
      { action = "ai_set_target", count = 15.5 },
      { action = "ai_set_target", count = "30" },
      { action = "ai_clear_bots", count = 0 },
    }) do
      local ok, reason = GmProtocol.validate_command(badAi)
      assert.is_false(ok)
      assert.are.equal("invalid_arg", reason)
    end

    for _, badPayload in ipairs({ nil, 123, "max_all_stats", true, function() end }) do
      local ok, reason = GmProtocol.validate_command(badPayload)
      assert.is_false(ok)
      assert.are.equal("invalid_payload", reason)
    end

    for _, badCmd in ipairs({
      {},
      { action = "" },
      { action = 999 },
      { action = "set_health", value = 9999 },
      { action = "exec_lua", code = "return 1" },
    }) do
      local ok = GmProtocol.validate_command(badCmd)
      assert.is_false(ok)
    end

    local badEnumCases = {
      { action = "upgrade_stat" },
      { action = "upgrade_stat", stat = "atk" },
      { action = "upgrade_stat", stat = 1 },
      { action = "give_held_item" },
      { action = "give_held_item", itemId = "" },
      { action = "give_held_item", itemId = "Bomb" },
      { action = "give_held_item", itemId = 1 },
      { action = "spawn_ice" },
      { action = "spawn_ice", kind = "normal" },
      { action = "spawn_ice", kind = "epic" },
      { action = "spawn_dummy" },
      { action = "spawn_dummy", preset = "boss" },
      { action = "dummy_action" },
      { action = "dummy_action", op = "nuke" },
    }
    for _, badCmd in ipairs(badEnumCases) do
      local ok, reason = GmProtocol.validate_command(badCmd)
      assert.is_false(ok)
      assert.are.equal("invalid_arg", reason)
    end

    for _, keptOp in ipairs({ "toggle_patrol", "make_leader" }) do
      local ok, norm = GmProtocol.validate_command({ action = "dummy_action", op = keptOp })
      assert.is_true(ok)
      assert.are.equal("dummy_action", norm.action)
      assert.are.equal(keptOp, norm.op)
    end

    local tmpUd = assert(io.tmpfile())
    local okFn = GmProtocol.validate_command({ action = "max_all_stats", cb = function() end })
    local okNestedFn = GmProtocol.validate_command({ action = "upgrade_stat", stat = "lv", extra = { fn = function() end } })
    local okUd = GmProtocol.validate_command({ action = "max_all_stats", ud = tmpUd })
    tmpUd:close()
    assert.is_false(okFn)
    assert.is_false(okNestedFn)
    assert.is_false(okUd)

    local okExtraScalar, errExtraScalar = GmProtocol.validate_command({
      action = "max_all_stats",
      health = 99999,
      killCount = 500,
    })
    assert.is_false(okExtraScalar)
    assert.are.equal("invalid_arg", errExtraScalar)
  end)
end)

describe("blade100 GM 非 Studio 硬守卫（服务端 Runtime / Host / 客户端 UiGmPanel / ClientInit）", function()
  after_each(function()
    ClientInit.Destroy()
  end)

  it("Runtime:on_gm_command 在 isStudio=false 或 nil 时一律返回 not_studio 且零状态变更、零下发", function()
    local host = FakeHost.new({ start_time = 10.0, seed = 501 })
    local rt = Runtime.new(host.ports)
    rt:on_player_join("p1", "Alice")

    local uiCountBefore = #host:get_ui_messages()
    local fxCountBefore = #host:get_fx_batches()

    for _, studioFlag in ipairs({ false, nil }) do
      for _, cmd in ipairs({
        { action = "max_all_stats" },
        { action = "upgrade_stat", stat = "lv" },
        { action = "spawn_dummy", preset = "normal" },
        { action = "kill_self" },
        { action = "add_kill" },
      }) do
        local res = rt:on_gm_command("p1", cmd, studioFlag)
        assert.is_false(res.ok)
        assert.are.equal("not_studio", res.reason)
      end
    end

    local p1 = rt:get_player_snapshot("p1")
    assert.are.equal(Config.BASE_LEVEL, p1.stats.bladeLevel)
    assert.are.equal(0, p1.runStats.lv)
    assert.are.equal(Config.PLAYER_STATE.ALIVE, p1.state)
    assert.are.equal(0, p1.killCount)
    assert.are.equal(1, rt:get_room_snapshot().counts.players)
    assert.are.equal(uiCountBefore, #host:get_ui_messages())
    assert.are.equal(fxCountBefore, #host:get_fx_batches())

    local dummySenderRes = rt:on_gm_command("__gm_dummy_1", { action = "max_all_stats" }, true)
    assert.is_false(dummySenderRes.ok)
    assert.are.equal("invalid_sender", dummySenderRes.reason)

    local nilSenderRes = rt:on_gm_command(nil, { action = "max_all_stats" }, true)
    assert.is_false(nilSenderRes.ok)
    assert.are.equal("invalid_sender", nilSenderRes.reason)

    local missingRes = rt:on_gm_command("no_such_user", { action = "max_all_stats" }, true)
    assert.is_false(missingRes.ok)
    assert.are.equal("missing_player", missingRes.reason)
  end)

  it("Host 仅凭 RunService:IsStudio() 决定 Blade100_GM 绑定并在 send_ui/prompt_goods 跳过假人", function()
    local _, drvNonStudio = HostTestEnv.create({ isStudio = false })
    drvNonStudio.start_host()
    assert.is_nil(drvNonStudio.get_remote_event(Config.EVENTS.GM))

    local _, drvNoMethod = HostTestEnv.create({ isStudio = nil })
    drvNoMethod.start_host()
    assert.is_nil(drvNoMethod.get_remote_event(Config.EVENTS.GM))

    local envStudio, drvStudio = HostTestEnv.create({ isStudio = true })
    local started = drvStudio.start_host()
    drvStudio.add_player("u1", "Operator")

    local gmEv = drvStudio.get_remote_event(Config.EVENTS.GM)
    assert.is_not_nil(gmEv)

    local p1Obj = envStudio.game:GetService("Players"):GetPlayerByUserId("u1")
    gmEv.OnServerEvent:Fire(p1Obj, { action = "max_all_stats" })
    assert.are.equal(Config.MAX_LEVEL, started.runtime:get_player_snapshot("u1").stats.bladeLevel)

    local stateEv = drvStudio.get_remote_event(Config.EVENTS.STATE)
    local sawAck = false
    for _, msg in ipairs(stateEv.sentClient) do
      if msg.userId == "u1" and msg.args and msg.args.kind == "gm_ack" and msg.args.action == "max_all_stats" then
        sawAck = msg.args.ok == true
      end
    end
    assert.is_true(sawAck)

    local sentBefore = #stateEv.sentClient
    started.host.net.send_ui("__gm_dummy_1", { kind = "hud_stats" })
    started.host.platform.prompt_goods("__gm_dummy_1", Config.GOODS_ID.PERM_LV)
    assert.are.equal(sentBefore, #stateEv.sentClient)
    assert.are.equal(0, #drvStudio.get_prompt_calls())
  end)

  it("UiGmPanel 与 Bootstrap 的 isStudio 门控：默认仅凭 RunService:IsStudio() 决定 GM 面板创建", function()
    local UiGmPanel = require("client.devtools.gm.api").UiGmPanel
    local fxStudio = make_mock_client_env(true)

    for _, flag in ipairs({ false, nil }) do
      local panel = UiGmPanel.new()
      local ok = panel:Init({
        world = fxStudio.env.game:GetService("World"),
        rootNode = fxStudio.rootNode,
        euiManager = fxStudio.env.game:GetService("Players").LocalPlayer.PlayerGui.EuiManager,
        Vector2 = fxStudio.env.Vector2,
        Vector4 = fxStudio.env.Vector4,
        Color = fxStudio.env.Color,
        Enums = fxStudio.env.Enums,
        isStudio = flag,
      })
      assert.is_false(ok)
      assert.are.equal(0, #fxStudio.created)
    end

    local rNonStudio = ClientInit.Init({
      env = fxStudio.env,
      isStudio = false,
    })
    assert.is_not_nil(rNonStudio.views)
    assert.is_nil(rNonStudio.views.gm)
    assert.is_nil(fxStudio.byName.btn_gmToggle)
    assert.is_nil(fxStudio.byName.panel_gmDrawer)
    assert.is_nil(fxStudio.remoteCreated[Config.EVENTS.GM])
    ClientInit.Destroy()

    local rDefaultStudio = ClientInit.Init({
      env = fxStudio.env,
    })
    assert.is_not_nil(rDefaultStudio.views)
    assert.is_not_nil(rDefaultStudio.views.gm)
    assert.is_not_nil(fxStudio.byName.btn_gmToggle)
    assert.is_not_nil(fxStudio.remoteCreated[Config.EVENTS.GM])
    ClientInit.Destroy()

    local fxProd = make_mock_client_env(false)
    local rAutoProd = ClientInit.Init({ env = fxProd.env })
    assert.is_not_nil(rAutoProd.views)
    assert.is_nil(rAutoProd.views.gm)
    assert.is_nil(fxProd.byName.btn_gmToggle)
    assert.is_nil(fxProd.byName.panel_gmDrawer)
    assert.is_nil(fxProd.remoteCreated[Config.EVENTS.GM])
    ClientInit.Destroy()

    local rStudio = ClientInit.Init({
      env = fxStudio.env,
      isStudio = true,
    })
    assert.is_not_nil(rStudio.views.gm)
    local oldToggle = fxStudio.byName.btn_gmToggle
    assert.is_not_nil(oldToggle)

    local rSwitched = ClientInit.Init({
      env = fxStudio.env,
      isStudio = false,
    })
    assert.is_true(oldToggle.removed)
    assert.is_nil(rSwitched.views.gm)
  end)

  it("兼容 SE 自定义对象类型（type(player)=='Player' 与 type(conn)=='Connection'）", function()
    local UiGmPanel = require("client.devtools.gm.api").UiGmPanel
    local origType = _G.type

    local sePlayersTag = {}
    local seConnsTag = {}
    local clientConnsTag = {}
    local function make_se_signal(isClient)
      local cbs = {}
      local nextId = 0
      return {
        Connect = function(_, fn)
          nextId = nextId + 1
          local id = nextId
          cbs[id] = fn
          local conn = {
            disconnected = false,
            Disconnect = function(self)
              self.disconnected = true
              cbs[id] = nil
            end,
          }
          seConnsTag[conn] = true
          if isClient then
            clientConnsTag[conn] = true
          end
          return conn
        end,
        Fire = function(_, ...)
          for _, fn in pairs(cbs) do
            fn(...)
          end
        end,
        count = function()
          local n = 0
          for _ in pairs(cbs) do
            n = n + 1
          end
          return n
        end,
      }
    end

    local serverEnv, serverDrv = HostTestEnv.create({ isStudio = true })
    local srvPlayer = {
      UserId = "se_uid_1",
      Character = {
        pos = { x = 0, y = 2, z = 0 },
        yaw = 0,
        attrs = {},
        Visible = true,
        Controller = {
          ClimbEnabled = true,
          LiftedEnabled = true,
          MaxHealth = 0,
          Health = 0,
          WalkSpeed = 0,
          SetStateEnabled = function() end,
        },
        GetPosition = function(self) return self.pos end,
        GetYaw = function(self) return self.yaw end,
        SetPosition = function(self, v) self.pos = v end,
        SetAttribute = function(self, k, v) self.attrs[k] = v end,
        EnableFresnelEffect = function() end,
        Destroy = function() end,
      },
      CharacterAdded = make_se_signal(),
      LoseClient = make_se_signal(),
      GetName = function() return "SePlayer1" end,
    }
    sePlayersTag[srvPlayer] = true

    local playersSvc = serverEnv.game:GetService("Players")
    local origGetPlayers = playersSvc.GetPlayers
    local origGetByUid = playersSvc.GetPlayerByUserId
    playersSvc.GetPlayers = function()
      local list = origGetPlayers()
      list[#list + 1] = srvPlayer
      return list
    end
    playersSvc.GetPlayerByUserId = function(s, uid)
      if uid == "se_uid_1" then
        return srvPlayer
      end
      return origGetByUid(s, uid)
    end

    local cliFx = make_mock_client_env(true)
    local frameSig = make_se_signal(true)
    local inputSig = make_se_signal(true)
    cliFx.env.game:GetService("RunService").FrameUpdate = frameSig
    cliFx.env.game:GetService("UserInputService").InputBegan = inputSig
    local origWorldCreate = cliFx.env.game:GetService("World").CreateUnit
    cliFx.env.game:GetService("World").CreateUnit = function(w, cls, desc)
      local node = origWorldCreate(w, cls, desc)
      local nodeName = desc and desc.Name or ""
      local isGmNode = nodeName:match("^btn_gm") or nodeName:match("^panel_gm")
      if origType(node) == "table" and node.OnClicked and isGmNode then
        node.OnClicked = make_se_signal(true)
        node.OnTouchBegan = make_se_signal(true)
        node.OnTouchEnded = make_se_signal(true)
      end
      return node
    end

    _G.type = function(v)
      if sePlayersTag[v] then
        return "Player"
      end
      if seConnsTag[v] then
        return "Connection"
      end
      return origType(v)
    end

    local okTest, testErr = pcall(function()
      local started = serverDrv.start_host({ isStudio = true })
      assert.is_not_nil(started.runtime:get_player_snapshot("se_uid_1"))
      assert.are.equal(1, started.runtime:get_room_snapshot().counts.players)

      local gmEv = serverDrv.get_remote_event(Config.EVENTS.GM)
      assert.is_not_nil(gmEv)
      gmEv.OnServerEvent:Fire(srvPlayer, { action = "max_all_stats" })
      assert.are.equal(Config.MAX_LEVEL, started.runtime:get_player_snapshot("se_uid_1").stats.bladeLevel)

      local panel = UiGmPanel.new()
      assert.is_true(panel:Init({
        world = cliFx.env.game:GetService("World"),
        rootNode = cliFx.rootNode,
        euiManager = cliFx.env.game:GetService("Players").LocalPlayer.PlayerGui.EuiManager,
        Vector2 = cliFx.env.Vector2,
        Vector4 = cliFx.env.Vector4,
        Color = cliFx.env.Color,
        Enums = cliFx.env.Enums,
        isStudio = true,
      }))
      local toggleBtn = cliFx.byName.btn_gmToggle
      assert.is_true(toggleBtn.OnClicked.count() > 0)
      panel:Destroy()
      assert.are.equal(0, toggleBtn.OnClicked.count())

      local rCli = ClientInit.Init({ env = cliFx.env, isStudio = true })
      assert.is_not_nil(rCli.views.gm)
      assert.is_true(frameSig.count() > 0)
      ClientInit.Destroy()
      assert.are.equal(0, frameSig.count())
      assert.are.equal(0, inputSig.count())
      assert.is_not_nil(next(clientConnsTag))
      for conn, _ in pairs(clientConnsTag) do
        assert.is_true(conn.disconnected)
      end
    end)

    _G.type = origType
    assert.is_true(okTest, tostring(testErr))
  end)
end)

describe("blade100 GM 虚拟假人 UserId 隔离与商业化/排行榜保护", function()
  it("Config.is_dummy_user_id 精确识别 __gm_dummy_ 前缀并拒绝普通/空/非字符串值", function()
    assert.are.equal("Blade100_GM", Config.EVENTS.GM)
    assert.are.equal("__gm_dummy_", Config.GM_DUMMY_PREFIX)
    assert.is_true(Config.is_dummy_user_id("__gm_dummy_1"))
    assert.is_true(Config.is_dummy_user_id("__gm_dummy_abc"))

    for _, badUid in ipairs({ nil, 123, "", "u1", "x__gm_dummy_1", "__gm_dummy", {} }) do
      assert.is_false(Config.is_dummy_user_id(badUid))
    end
  end)

  it("LeaderboardStore 对假人及真杀假人零 dirtyKillDelta/dirtyRespawnDelta/全服自定义数据污染，且保留 R-029b 榜首悬赏", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 502 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("real_1", "Hero")
    assert.is_true(rt:on_gm_command("real_1", { action = "reset_stats" }, true).ok)
    assert.is_true(rt:on_gm_command("real_1", { action = "max_all_stats" }, true).ok)

    local store = LeaderboardStore.new(host.ports.storage, host.ports.clock)
    local dummyPlayer = { userId = "__gm_dummy_99", name = "Dummy99", isDummy = true, killCount = 5, respawnCount = 0 }
    local realPlayer = { userId = "r99", name = "Real99", killCount = 0, respawnCount = 0 }
    store:on_player_join(dummyPlayer, 1.0)
    store:on_player_join(realPlayer, 1.0)
    store:recompute_leader({ [dummyPlayer.userId] = dummyPlayer, [realPlayer.userId] = realPlayer })
    assert.are.equal("__gm_dummy_99", store:get_leader_user_id())

    local killDummyLeader = store:on_kill(realPlayer, dummyPlayer, 2.0)
    assert.is_true(killDummyLeader.wasLeaderKill)
    assert.are.equal(0, realPlayer.dirtyKillDelta)

    store:on_kill(dummyPlayer, realPlayer, 3.0)
    assert.are.equal(0, dummyPlayer.dirtyKillDelta)
    store:on_respawn(dummyPlayer, 4.0)
    assert.are.equal(0, dummyPlayer.dirtyRespawnDelta)
    assert.is_true(store:flush_player(dummyPlayer, "leave", 4.0, host.ports.storage).skipped)
    assert.are.equal(0, #host:get_archive_writes())

    assert.is_true(rt:on_gm_command("real_1", { action = "break_all_blades" }, true).ok)
    local hurtDummy = rt:on_gm_command("real_1", { action = "spawn_dummy", preset = "maxed" }, true)
    assert.is_true(hurtDummy.ok)
    host:set_player_position("real_1", 0.0, 2.0, 30.0)
    host:set_player_position(hurtDummy.dummyId, 2.0, 2.0, 30.0)
    for _ = 1, 30 do
      host:tick_frames(rt, 1, 1 / 30)
      local s = rt:get_player_snapshot("real_1")
      if s.health < s.maxHealth then
        break
      end
    end
    assert.is_true(rt:get_player_snapshot("real_1").health < rt:get_player_snapshot("real_1").maxHealth)
    assert.is_true(rt:on_gm_command("real_1", { action = "clear_dummies" }, true).ok)
    host:tick_frames(rt, 95, 1 / 30)
    assert.is_true(rt:get_player_snapshot("real_1").aliveBladeCount >= 1)
    assert.is_true(rt:get_player_snapshot("real_1").health < rt:get_player_snapshot("real_1").maxHealth)

    local spawnRes = rt:on_gm_command("real_1", { action = "spawn_dummy", preset = "zero_blade" }, true)
    assert.is_true(spawnRes.ok)
    local makeLeaderRes = rt:on_gm_command("real_1", { action = "dummy_action", op = "make_leader" }, true)
    assert.is_true(makeLeaderRes.ok)

    local dummyUid = spawnRes.dummyId
    assert.is_not_nil(dummyUid)
    assert.are.equal(dummyUid, rt:get_room_snapshot().leaderUserId)

    host:set_player_position("real_1", 0.0, 2.0, 30.0)
    host:set_player_position(dummyUid, 2.0, 2.0, 30.0)
    for _ = 1, 150 do
      host:tick_frames(rt, 1, 1 / 30)
      if rt:get_player_snapshot(dummyUid) == nil then
        break
      end
    end

    assert.is_nil(rt:get_player_snapshot(dummyUid))
    local pRealSnap = rt:get_player_snapshot("real_1")
    assert.are.equal(1, pRealSnap.killCount)
    assert.are.equal("real_1", rt:get_room_snapshot().leaderUserId)
    assert.are.equal(pRealSnap.stats.maxHealth, pRealSnap.health)
    assert.are.equal(0, pRealSnap.dirtyKillDelta)

    local sawBountyFx = false
    for _, batch in ipairs(host:get_fx_batches()) do
      for _, ev in ipairs(batch) do
        if ev.type == "leader_bounty" and ev.killerId == "real_1" and ev.victimId == dummyUid then
          sawBountyFx = true
        end
      end
    end
    assert.is_true(sawBountyFx)

    rt:on_close()
    assert.are.equal(0, #host:get_archive_writes())
  end)

  it("Economy 彻底禁止假人购买、支付暂停与永久资产持久化读写", function()
    local host = FakeHost.new({
      start_time = 0.0,
      seed = 503,
      perm_storage = {
        real_1 = {
          version = 1,
          permStats = {},
          tutorial = {
            status = "skipped",
            step = "move",
            protectionRemain = 0.0,
            rewardClaimed = false,
          },
        },
      },
    })
    local rt = Runtime.new(host.ports)
    rt:on_player_join("real_1", "Hero")
    local spawnRes = rt:on_gm_command("real_1", { action = "spawn_dummy", preset = "normal" }, true)
    assert.is_true(spawnRes.ok)
    local dummyUid = spawnRes.dummyId
    local dummyPlayer = rt:get_player_snapshot(dummyUid)
    assert.is_not_nil(dummyPlayer)

    local eco = Economy.new()
    eco:mark_dirty(dummyPlayer)
    assert.is_false(dummyPlayer.permDirty == true)
    assert.is_nil(eco.pendingDirty[dummyUid])

    local flushOk, flushCount = eco:flush_player(dummyPlayer, host.ports.storage)
    assert.is_true(flushOk)
    assert.are.equal(0, flushCount)

    local buyRes = rt:on_purchase_completed(dummyUid, Config.GOODS_ID.PERM_LV, 1, "tx_dummy_1")
    assert.is_false(buyRes.ok)
    assert.are.equal("dummy_forbidden", buyRes.reason)

    local pauseRes = eco:pause_respawn_timer(dummyPlayer, host.ports.clock.now(), { goodsId = Config.GOODS_ID.KEEP_RESPAWN })
    assert.is_false(pauseRes.ok)
    assert.are.equal("dummy_forbidden", pauseRes.reason)

    local cancelRes = eco:cancel_respawn_pause(dummyPlayer, host.ports.clock.now())
    assert.is_false(cancelRes.ok)
    assert.are.equal("dummy_forbidden", cancelRes.reason)

    local intentPause = rt:on_intent(dummyUid, { kind = Config.INTENT_KIND.PAUSE_RESPAWN_TIMER })
    assert.is_false(intentPause.ok)
    assert.are.equal("dummy_forbidden", intentPause.reason)

    rt:on_close()
    assert.are.equal(0, #host:get_perm_save_calls())
    assert.are.equal(0, #host:get_prompt_goods_calls())
  end)
end)
