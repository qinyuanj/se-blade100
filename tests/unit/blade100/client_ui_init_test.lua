local Config = require("common.blade100.config")
local Protocol = require("common.blade100.protocol")
local ClientInit = require("client.blade100.init")
local UiStyle = require("client.blade100.ui_style")

local function make_signal()
  local cbs = {}
  local nextId = 0
  return {
    Connect = function(_, fn)
      nextId = nextId + 1
      local id = nextId
      cbs[id] = fn
      return {
        Disconnect = function()
          cbs[id] = nil
        end,
      }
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

local function make_env_fixture(opts)
  opts = opts or {}
  local findCount = 0
  local created = {}
  local byName = {}
  local tips = {}
  local coreGuiCalls = {}
  local sentIntents = {}
  local purchasePanels = {}
  local serverTime = opts.startTime or 10.0

  local stateSignal = make_signal()
  local fxSignal = make_signal()
  local frameSignal = make_signal()
  local inputSignal = make_signal()

  local function make_node(className, name, props)
    local raw = {
      ClassName = className,
      Name = name or className,
      Visible = true,
      TouchEnabled = false,
      children = {},
      removed = false,
      playCount = 0,
      stopCount = 0,
      OnClicked = make_signal(),
      OnTouchBegan = make_signal(),
      OnTouchEnded = make_signal(),
    }
    for k, v in pairs(props or {}) do
      raw[k] = v
    end
    local node = {}
    function node:FindFirstChild(targetName, recursive)
      findCount = findCount + 1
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
    function node:AddChild(child)
      raw.children[#raw.children + 1] = child
      child.Parent = node
      return child
    end
    function node:RemoveFromParent()
      raw.removed = true
    end
    function node:PlayAnimation()
      raw.playCount = raw.playCount + 1
    end
    function node:StopAnimation()
      raw.stopCount = raw.stopCount + 1
    end
    return setmetatable(node, {
      __index = function(_, k) return raw[k] end,
      __newindex = function(_, k, v) raw[k] = v end,
    })
  end

  local rootNode = make_node("EUILayout", "Root", { Visible = true })

  local localAttrs = opts.localAttrs or {
    B_State = Config.PLAYER_STATE.ALIVE,
    B_AnchorTime = 0.0,
    B_AnchorTheta = 0.0,
    B_Omega = math.rad(90),
    B_Count = 5,
    B_Len = 4.0,
    B_Level = 4,
    B_Mask = 31,
    B_ShieldEnd = 0.0,
    B_StunEnd = 0.0,
    B_SlowEnd = 0.0,
    B_ReforgeEnd = 0.0,
    B_IsLeader = false,
  }
  local localChar = {
    pos = { x = 0.0, y = 2.0, z = 0.0 },
    attrs = localAttrs,
    GetPosition = function(self) return self.pos end,
    GetAttribute = function(self, k) return self.attrs[k] end,
    EnableFresnelEffect = function() end,
  }

  local localPlayer = {
    UserId = opts.localUserId or "p1",
    Character = localChar,
    PlayerGui = {
      ScreenGui = {
        ShowTips = function(_, msg, dur)
          tips[#tips + 1] = { msg = msg, dur = dur }
        end,
      },
      EuiManager = {
        GetRootNode = function() return rootNode end,
        GetDeviceResolution = function()
          return { x = opts.sw or 1920, y = opts.sh or 1080 }
        end,
      },
    },
  }

  local coreGuiEnum = {
    RollButton = 1,
    RushButton = 2,
    LiftButton = 3,
  }
  if opts.withBattleButton then
    coreGuiEnum.BattleButton = 4
  end

  local services = {
    World = {
      GetServerTime = function() return serverTime end,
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
      GetPlayerByUserId = function(_, uid)
        return uid == localPlayer.UserId and localPlayer or nil
      end,
    },
    CameraService = {
      ViewportSize = { x = opts.sw or 1920, y = opts.sh or 1080 },
      WorldToScreenPoint = function() return { x = 960, y = 540, z = 10 }, true end,
    },
    StarterGui = {
      SetCoreGuiEnabled = function(_, ct, enabled)
        coreGuiCalls[#coreGuiCalls + 1] = { ct = ct, enabled = enabled }
      end,
    },
    UserInputService = { InputBegan = inputSignal },
    RunService = { FrameUpdate = frameSignal },
    CommodityService = {
      ShowGoodsPurchasePanel = function(_, player, goodsId, showTime)
        purchasePanels[#purchasePanels + 1] = { userId = player.UserId, goodsId = goodsId, showTime = showTime }
      end,
    },
  }

  local env = {
    Enums = {
      CoreGuiType = coreGuiEnum,
      KeyCode = { E = "E" },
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
        if name == Config.EVENTS.STATE then
          return { OnClientEvent = stateSignal }
        elseif name == Config.EVENTS.FX then
          return { OnClientEvent = fxSignal }
        elseif name == Config.EVENTS.INTENT then
          return {
            FireServer = function(_, payload)
              sentIntents[#sentIntents + 1] = payload
            end,
          }
        end
        return { OnClientEvent = make_signal() }
      end,
    },
    game = {
      GetService = function(_, name) return services[name] end,
    },
  }

  return {
    env = env,
    rootNode = rootNode,
    make_node = make_node,
    localChar = localChar,
    localAttrs = localAttrs,
    stateSignal = stateSignal,
    fxSignal = fxSignal,
    frameSignal = frameSignal,
    inputSignal = inputSignal,
    created = created,
    byName = byName,
    tips = tips,
    coreGuiCalls = coreGuiCalls,
    sentIntents = sentIntents,
    purchasePanels = purchasePanels,
    set_time = function(t) serverTime = t end,
    get_find_count = function() return findCount end,
    reset_find_count = function() findCount = 0 end,
  }
end

local function attach_legacy_stub_tree(fx)
  local hudPanel = fx.rootNode:AddChild(fx.make_node("EUIImage", "Blade100_HudPanel"))
  local lvLabel = hudPanel:AddChild(fx.make_node("EUITextLabel", "LevelLabel"))
  local bladeLabel = hudPanel:AddChild(fx.make_node("EUITextLabel", "BladeCountLabel"))
  local hpLabel = hudPanel:AddChild(fx.make_node("EUITextLabel", "HealthLabel"))
  local killLabel = hudPanel:AddChild(fx.make_node("EUITextLabel", "KillCountLabel"))
  local heldLabel = hudPanel:AddChild(fx.make_node("EUITextLabel", "HeldItemLabel"))
  local useItemBtn = fx.rootNode:AddChild(fx.make_node("EUIButton", "Blade100_UseItemButton", { Disabled = true }))

  local respawnPanel = fx.rootNode:AddChild(fx.make_node("EUIImage", "Blade100_RespawnPanel", { Visible = false }))
  local cdLabel = respawnPanel:AddChild(fx.make_node("EUITextLabel", "CountdownLabel"))
  for _, entry in ipairs(Config.SHOP_CATALOG) do
    respawnPanel:AddChild(fx.make_node("EUIButton", "ShopItem_" .. tostring(entry.goodsId), { Disabled = false }))
  end
  respawnPanel:AddChild(fx.make_node("EUIButton", "CancelPaidRespawnButton"))

  local leaderArrow = fx.rootNode:AddChild(fx.make_node("EUIImage", "Blade100_LeaderArrow", { Visible = false }))
  local boardPanel = fx.rootNode:AddChild(fx.make_node("EUIImage", "Blade100_LeaderboardPanel"))
  local leaderNameLabel = boardPanel:AddChild(fx.make_node("EUITextLabel", "LeaderNameLabel"))

  return {
    hudPanel = hudPanel,
    lvLabel = lvLabel,
    bladeLabel = bladeLabel,
    hpLabel = hpLabel,
    killLabel = killLabel,
    heldLabel = heldLabel,
    useItemBtn = useItemBtn,
    respawnPanel = respawnPanel,
    cdLabel = cdLabel,
    leaderArrow = leaderArrow,
    leaderNameLabel = leaderNameLabel,
  }
end

describe("blade100 client init 双模式与集成契约", function()
  after_each(function()
    ClientInit.Destroy()
  end)

  it("兼容模式（注入 Blade100_HudPanel）：运行期零 FindFirstChild，连续两次 Init.start 独立绑定新 opts", function()
    local fx1 = make_env_fixture({ localUserId = "p1", startTime = 10.0 })
    local stub1 = attach_legacy_stub_tree(fx1)

    local handles1 = ClientInit.start({ env = fx1.env })
    assert.are.equal("legacy", handles1.uiMode)
    assert.is_true(fx1.get_find_count() > 0) -- 仅初始化时查找一次并缓存

    -- 运行期清零计数：重复刷新 HUD / 死亡倒计时 / 排行榜 / 12 帧 FrameUpdate，FindFirstChild 必须严格为 0
    fx1.reset_find_count()
    fx1.stateSignal:Fire({
      kind = "hud_stats",
      state = Config.PLAYER_STATE.ALIVE,
      bladeLevel = 3,
      bladeCount = 4,
      aliveBladeCount = 4,
      health = 100,
      maxHealth = 100,
      heldItem = "Snowball",
      canUseHeldItem = true,
    })
    assert.are.equal("Snowball", stub1.heldLabel.Text)

    fx1.stateSignal:Fire({
      kind = "respawn_state",
      serverTime = 10.0,
      visible = true,
      state = Config.PLAYER_STATE.DEAD,
      respawnRemain = 8.0,
      displaySeconds = 8,
    })
    for i = 1, 12 do
      fx1.set_time(10.0 + i * 0.05)
      fx1.frameSignal:Fire()
    end
    fx1.stateSignal:Fire({
      kind = "room_leaderboards",
      leader = { userId = "u1", name = "King" },
    })
    assert.are.equal(0, fx1.get_find_count(), "兼容模式运行期不得再调用 FindFirstChild")

    -- 不调用 Destroy()，连续第二次调用 Init.start 绑定全新的 fx2
    local fx2 = make_env_fixture({ localUserId = "p2", startTime = 20.0 })
    local stub2 = attach_legacy_stub_tree(fx2)
    local handles2 = ClientInit.start({ env = fx2.env })
    assert.are_not.equal(handles1, handles2)
    assert.are.equal(0, fx1.frameSignal.count(), "新 start 须清理旧会话 FrameUpdate 连接")
    assert.are.equal(0, fx1.stateSignal.count(), "新 start 须清理旧会话 State 连接")
    assert.are.equal(0, fx1.fxSignal.count(), "新 start 须清理旧会话 FX 连接")

    fx2.reset_find_count()
    fx2.stateSignal:Fire({
      kind = "hud_stats",
      state = Config.PLAYER_STATE.ALIVE,
      bladeLevel = 7,
      bladeCount = 6,
      aliveBladeCount = 5,
      health = 220,
      maxHealth = 250,
      heldItem = "Teleport",
      canUseHeldItem = true,
    })
    assert.are.equal("Teleport", stub2.heldLabel.Text)
    assert.are.equal("Lv.7", stub2.lvLabel.Text)
    assert.are.equal(0, fx2.get_find_count())
  end)

  it("新模块化运行时模式：Init.Init 幂等复用、Init.Destroy 清理节点与信号、严禁 EUILabel", function()
    local fx = make_env_fixture({ localUserId = "p1", startTime = 10.0 })

    local h1 = ClientInit.Init({ env = fx.env })
    assert.are.equal("modular", h1.uiMode)
    assert.is_not_nil(h1.views)
    assert.is_not_nil(fx.byName.panel_combatHud)
    assert.is_not_nil(fx.byName.mask_respawn)
    assert.is_not_nil(fx.byName.mask_leaderboards)
    assert.is_not_nil(fx.byName.img_leaderArrow)
    for _, n in ipairs(fx.created) do
      assert.are_not.equal("EUILabel", n.ClassName)
    end

    -- 同一 env/rootNode 再次调用 Init.Init 必须幂等复用同一实例，不重复建树/连接
    local nodeCountBefore = #fx.created
    local frameConnBefore = fx.frameSignal.count()
    local h2 = ClientInit.Init({ env = fx.env })
    assert.are.equal(h1, h2)
    assert.are.equal(nodeCountBefore, #fx.created)
    assert.are.equal(frameConnBefore, fx.frameSignal.count())

    -- Init.Destroy 清理全部节点与信号连接
    ClientInit.Destroy()
    assert.is_true(fx.byName.panel_combatHud.removed)
    assert.is_true(fx.byName.mask_respawn.removed)
    assert.is_true(fx.byName.mask_leaderboards.removed)
    assert.is_true(fx.byName.img_leaderArrow.removed)
    assert.are.equal(0, fx.frameSignal.count())
    assert.are.equal(0, fx.stateSignal.count())
    assert.are.equal(0, fx.fxSignal.count())
    assert.are.equal(0, fx.inputSignal.count())
  end)

  it("新模块化运行时模式：FrameUpdate 读取本地角色 B_Mask 与 B_*End 实时同步并驱动 0 刀重铸环", function()
    local fx = make_env_fixture({
      localUserId = "p1",
      startTime = 100.0,
      localAttrs = {
        B_State = Config.PLAYER_STATE.ALIVE,
        B_AnchorTime = 100.0,
        B_AnchorTheta = 0.0,
        B_Omega = math.rad(150),
        B_Count = 5,
        B_Len = 4.0,
        B_Level = 4,
        B_Mask = 21, -- 0b10101：槽位 1,3,5 存活，2,4 碎裂
        B_ShieldEnd = 104.5,
        B_StunEnd = 102.0,
        B_SlowEnd = 106.0,
        B_ReforgeEnd = 0.0,
        B_IsLeader = false,
      },
    })

    ClientInit.start({ env = fx.env })
    fx.reset_find_count()

    -- 下发一次初始 hud_stats（刻意给 0 残余，由 FrameUpdate 根据角色属性实时计算）
    fx.stateSignal:Fire({
      kind = "hud_stats",
      state = Config.PLAYER_STATE.ALIVE,
      bladeLevel = 4,
      bladeMaxDur = 27,
      bladeCount = 5,
      aliveBladeCount = 5,
      health = 115,
      maxHealth = 130,
      shieldRemain = 0.0,
      stunRemain = 0.0,
      slowRemain = 0.0,
      reforgeRemain = 0.0,
      heldItem = "Teleport",
      canUseHeldItem = true,
      caps = {},
    })

    fx.set_time(100.0)
    fx.frameSignal:Fire()

    -- B_Mask = 21（1,3,5 存活，2,4 碎裂）
    assert.is_near(1.0, fx.byName.img_bladeSlot_1.Opacity, 1e-6)
    assert.are.equal("✕", fx.byName.label_bladeSlot_2.Text)
    assert.is_near(1.0, fx.byName.img_bladeSlot_3.Opacity, 1e-6)
    assert.are.equal("✕", fx.byName.label_bladeSlot_4.Text)
    assert.is_near(1.0, fx.byName.img_bladeSlot_5.Opacity, 1e-6)

    -- 实时控制倒计时与眩晕禁用主动道具
    assert.is_true(fx.byName.panel_ctrlShield.Visible)
    assert.matches("4%.5s", fx.byName.panel_ctrlShield_label.Text)
    assert.is_true(fx.byName.panel_ctrlStun.Visible)
    assert.matches("2%.0s", fx.byName.panel_ctrlStun_label.Text)
    assert.is_true(fx.byName.panel_ctrlSlow.Visible)
    assert.matches("6%.0s", fx.byName.panel_ctrlSlow_label.Text)
    assert.is_true(fx.byName.btn_useHeldItem.Disabled)
    assert.is_true(fx.byName.badge_heldLock.Visible)

    -- 推进时间至 102.5：眩晕到期解除，道具恢复可用
    fx.set_time(102.5)
    fx.frameSignal:Fire()
    assert.is_false(fx.byName.panel_ctrlStun.Visible)
    assert.is_false(fx.byName.btn_useHeldItem.Disabled)
    assert.matches("2%.0s", fx.byName.panel_ctrlShield_label.Text)
    assert.matches("3%.5s", fx.byName.panel_ctrlSlow_label.Text)

    -- 模拟 0 刀保底重铸：B_Mask = 0, aliveBladeCount = 0, B_ReforgeEnd = 104.9 (剩余 2.4s)
    fx.localAttrs.B_Mask = 0
    fx.localAttrs.B_ReforgeEnd = 104.9
    fx.stateSignal:Fire({
      kind = "hud_stats",
      state = Config.PLAYER_STATE.ALIVE,
      bladeLevel = 4,
      bladeCount = 5,
      aliveBladeCount = 0,
      health = 115,
      maxHealth = 130,
      caps = {},
    })
    fx.frameSignal:Fire()

    assert.is_true(fx.byName.panel_reforge.Visible)
    assert.matches("2%.4s", fx.byName.label_reforge.Text)
    assert.is_near(80.0, fx.byName.ring_reforge.Percent, 0.5)
    assert.are.equal(0, fx.get_find_count(), "模块化模式运行期不得调用 FindFirstChild")
  end)

  it("新模块化运行时模式：CoreGui 安全守卫、on_fx_event 分层防刷屏路由与 open_platform_board 联动", function()
    -- 1) 无 BattleButton 枚举时：自定义 disableCoreGui 不传 BattleButton，默认 StarterGui 不报错
    local fxNoBattle = make_env_fixture({ localUserId = "p1", withBattleButton = false, startTime = 50.0 })
    local customDisabled = {}
    ClientInit.start({
      env = fxNoBattle.env,
      disableCoreGui = function(name)
        customDisabled[#customDisabled + 1] = name
      end,
    })
    assert.are.same({ "RollButton", "RushButton", "LiftButton" }, customDisabled)
    ClientInit.Destroy()

    -- 默认 StarterGui（仍无 BattleButton）下不报错，且仅禁用存在的 3 个枚举
    local handles = ClientInit.start({ env = fxNoBattle.env })
    assert.are.equal(3, #fxNoBattle.coreGuiCalls)

    -- 2) 有 BattleButton 枚举时一并禁用
    ClientInit.Destroy()
    local fxWithBattle = make_env_fixture({ localUserId = "p1", withBattleButton = true, startTime = 50.0 })
    local customWithBattle = {}
    ClientInit.start({
      env = fxWithBattle.env,
      disableCoreGui = function(name)
        customWithBattle[#customWithBattle + 1] = name
      end,
    })
    assert.are.same({ "RollButton", "RushButton", "LiftButton", "BattleButton" }, customWithBattle)
    ClientInit.Destroy()

    -- 3) on_fx_event 分层防刷屏路由：高优走播报条，低优走 0.8s 节流 ShowTips
    handles = ClientInit.start({ env = fxNoBattle.env })
    fxNoBattle.fxSignal:Fire({
      events = {
        { type = "player_kill", killerId = "p1", isDoubleKill = false },
      },
    })
    assert.is_true(fxNoBattle.byName.panel_fxBanner.Visible)
    assert.are.equal(0, #fxNoBattle.tips, "高优事件不应直通 ShowTips")

    -- 同时间连发两条低优 blade_break，ShowTips 仅触发 1 次（0.8s 节流）
    fxNoBattle.fxSignal:Fire({
      events = {
        { type = "blade_break", ownerId = "p1", remainingBlades = 4 },
        { type = "blade_break", ownerId = "p1", remainingBlades = 3 },
      },
    })
    assert.are.equal(1, #fxNoBattle.tips)
    assert.matches("剩余 4 把", fxNoBattle.tips[1].msg)

    fxNoBattle.set_time(51.0)
    fxNoBattle.fxSignal:Fire({
      events = {
        { type = "blade_break", ownerId = "p1", remainingBlades = 2 },
      },
    })
    assert.are.equal(2, #fxNoBattle.tips)

    -- 4) open_platform_board 联动开启排行榜对应 Tab
    handles.hud:open_leaderboard_tab("contribution")
    assert.is_true(handles.views.leaderboard:IsOpen())
    assert.is_true(fxNoBattle.byName.mask_leaderboards.Visible)
    assert.is_true(fxNoBattle.byName.panel_platformBoardHint.Visible)
    assert.is_true(fxNoBattle.byName.bar_tabAccent_contribution.Visible)
    assert.matches("贡献榜", fxNoBattle.tips[#fxNoBattle.tips].msg)

    handles.hud:open_leaderboard_tab("coin")
    assert.is_true(fxNoBattle.byName.bar_tabAccent_coin.Visible)
    assert.matches("投币榜", fxNoBattle.tips[#fxNoBattle.tips].msg)
  end)

  it("死亡商城点击购买优先拉起 ShowGoodsDetailPanel，缺失时回退正时长 ShowGoodsPurchasePanel", function()
    local fx = make_env_fixture({ localUserId = "p1", startTime = 60.0 })
    local detailPanels = {}
    local cs = fx.env.game:GetService("CommodityService")
    cs.ShowGoodsDetailPanel = function(_, player, goodsId)
      detailPanels[#detailPanels + 1] = { userId = player.UserId, goodsId = goodsId }
    end

    ClientInit.start({ env = fx.env })
    fx.stateSignal:Fire({
      kind = "respawn_state",
      visible = true,
      state = Config.PLAYER_STATE.DEAD,
      respawnRemain = 8.0,
      respawnTotal = 8.0,
      displaySeconds = 8,
      respawnCount = 0,
      permRespawnCharmCount = 0,
      permStats = { lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 },
      isPaused = false,
      pauseRemain = 0.0,
      canAutoRespawn = true,
    })

    local keepBtn = fx.byName["btn_shop_" .. Config.GOODS_ID.KEEP_RESPAWN]
    assert.is_not_nil(keepBtn)
    keepBtn.OnClicked:Fire()
    assert.are.equal(1, #detailPanels)
    assert.are.equal("p1", detailPanels[1].userId)
    assert.are.equal(Config.GOODS_ID.KEEP_RESPAWN, detailPanels[1].goodsId)
    assert.are.equal(0, #fx.purchasePanels)

    -- 仅提供 ShowGoodsPurchasePanel 时回退，且 showTime 为正值而非 0
    cs.ShowGoodsDetailPanel = nil
    keepBtn.OnClicked:Fire()
    assert.are.equal(1, #fx.purchasePanels)
    assert.are.equal(Config.GOODS_ID.KEEP_RESPAWN, fx.purchasePanels[1].goodsId)
    assert.is_true((fx.purchasePanels[1].showTime or 0) > 0)
  end)

  it("Combat Juice 端到端接线：FX 包同时驱动 FxPlayer、BladeRenderer 与 UiHudView，且冰块按 World 缓存缩放", function()
    local fx = make_env_fixture({ localUserId = "p1", startTime = 100.0 })
    local world = fx.env.game:GetService("World")
    local cameraService = fx.env.game:GetService("CameraService")

    local localSounds = {}
    local soundService = {
      PlayLocalSound = function(_, audioId, volume, speed)
        localSounds[#localSounds + 1] = { audioId = audioId, volume = volume, speed = speed }
      end,
    }
    local origGetService = fx.env.game.GetService
    fx.env.game.GetService = function(selfGame, name)
      if name == "SoundService" then
        return soundService
      end
      return origGetService(selfGame, name)
    end

    local shakeCalls = {}
    cameraService.ShakeCamera = function(_, player, shakeType, maxAmplitude, shakeTime, shakeCurve)
      shakeCalls[#shakeCalls + 1] = {
        userId = player and player.UserId or nil,
        shakeType = shakeType,
        maxAmplitude = maxAmplitude,
        shakeTime = shakeTime,
        shakeCurve = shakeCurve,
      }
    end

    local fresnelCalls = {}
    fx.localChar.EnableFresnelEffect = function(_, scale, rgb, intensity)
      fresnelCalls[#fresnelCalls + 1] = { scale = scale, rgb = rgb, intensity = intensity }
    end

    local worldChildAdded = make_signal()
    local worldChildRemoved = make_signal()
    local ice1 = { Name = "IceBlock_ice_1", Parent = world, Scale = { x = 1.2, y = 1.2, z = 1.2 } }
    local worldChildren = { ice1 }
    local worldIceByName = { IceBlock_ice_1 = ice1 }
    local iceFindCount = 0

    world.ChildAdded = worldChildAdded
    world.ChildRemoved = worldChildRemoved
    world.GetChildren = function()
      return worldChildren
    end
    world.FindFirstChild = function(_, targetName)
      if type(targetName) == "string" and string.match(targetName, "^IceBlock_") then
        iceFindCount = iceFindCount + 1
      end
      return worldIceByName[targetName]
    end

    local renderUnits = {}
    local effectUnits = {}
    local soundUnits = {}
    local origCreateUnit = world.CreateUnit
    world.CreateUnit = function(selfWorld, className, desc)
      if className == "RenderUnit" then
        local unit = {
          ModelVisible = false,
          Scale = nil,
          lastCf = nil,
          PivotTo = function(selfUnit, cf)
            selfUnit.lastCf = cf
          end,
        }
        renderUnits[#renderUnits + 1] = unit
        return unit
      elseif className == "EffectUnit" or className == "SoundUnit" then
        local unit = {
          ClassName = className,
          Parent = world,
          EffectId = desc and desc.EffectId or nil,
          SoundId = desc and desc.SoundId or nil,
          Position = desc and desc.Position or nil,
          Duration = desc and desc.Duration or nil,
          Visible = desc and desc.Visible or nil,
          Destroy = function(selfUnit)
            selfUnit.Parent = nil
          end,
          Restart = function() end,
          Play = function() end,
          Stop = function() end,
          SetPosition = function(selfUnit, pos)
            selfUnit.Position = pos
          end,
        }
        if className == "EffectUnit" then
          effectUnits[#effectUnits + 1] = unit
        else
          soundUnits[#soundUnits + 1] = unit
        end
        return unit
      end
      return origCreateUnit(selfWorld, className, desc)
    end

    ClientInit.start({ env = fx.env })
    fx.set_time(100.0)
    fx.frameSignal:Fire()
    fx.reset_find_count()

    assert.is_true(#renderUnits >= 5, "本地 5 把刀应创建对应 RenderUnit")
    local dirBefore = { x = renderUnits[1].lastCf.dir.x, z = renderUnits[1].lastCf.dir.z }
    local fresnelBeforeCount = #fresnelCalls
    assert.are.equal(0, iceFindCount, "World:GetChildren 预扫描已缓存 IceBlock，不得调用 FindFirstChild")

    -- 下发同一 FX 包：包含重击受击（dirX=-1 指向西侧）与本地敲冰
    fx.fxSignal:Fire({
      events = {
        {
          type = "player_hit",
          attackerId = "e1",
          victimId = "p1",
          damage = 30,
          maxHealth = 100,
          hitDirX = -1,
          hitDirZ = 0,
          x = 0,
          y = 2,
          z = 0,
        },
        {
          type = "ice_hit",
          iceId = "ice_1",
          iceKind = "normal",
          attackerId = "p1",
          damage = 12,
          x = 3,
          y = 2,
          z = 0,
        },
      },
    })

    -- 1) FxPlayer：立即播放本地音效（受击 2D + 敲冰 3D 本地池）并触发 Trauma 震屏（同时受击不触发 ShowTips）
    assert.is_true(#localSounds >= 1, "受击应触发 2D PlayLocalSound")
    assert.is_true(#soundUnits >= 1, "敲冰应触发本地 3D SoundUnit")
    assert.is_true(#effectUnits >= 2, "受击与敲冰均应生成特效")
    assert.is_true(#shakeCalls >= 1, "本地受击应触发 CameraService.ShakeCamera")
    assert.are.equal(0, #fx.tips, "player_hit / ice_hit 不应弹 ShowTips")

    -- 2) UiHudView：方向红晕 + FCT 池均已激活
    assert.is_true(fx.byName.img_hitVignetteRight.Visible)
    assert.is_true(fx.byName.img_hitVignetteRight.Opacity > fx.byName.img_hitVignetteLeft.Opacity + 0.1)
    local foundVictimFct = false
    local foundIceFct = false
    for i = 1, 10 do
      local fct = fx.byName["label_fct_" .. i]
      if fct.Visible and fct.Text == "-30" then
        foundVictimFct = true
      elseif fct.Visible and fct.Text == "-12" then
        foundIceFct = true
      end
    end
    assert.is_true(foundVictimFct, "受击应弹出 -30 FCT")
    assert.is_true(foundIceFct, "敲冰应弹出 -12 FCT")

    -- 3) Hitstop 冻结窗口（100.02 < 100.045）：White Flash 生效、刀阵相位冻结、冰块压扁、UI 零 FindFirstChild
    fx.set_time(100.02)
    fx.frameSignal:Fire()

    local hitFlashSpec = Protocol.fresnel_spec("hit_flash")
    local fc = hitFlashSpec.color
    local hitFlashRgb = math.floor(fc.r) * 65536 + math.floor(fc.g) * 256 + math.floor(fc.b)
    assert.is_true(#fresnelCalls > fresnelBeforeCount, "受击应在首帧触发 White Flash")
    assert.are.equal(hitFlashRgb, fresnelCalls[#fresnelCalls].rgb)
    assert.is_near(hitFlashSpec.intensity, fresnelCalls[#fresnelCalls].intensity, 1e-6)

    assert.is_near(dirBefore.x, renderUnits[1].lastCf.dir.x, 1e-6, "Hitstop 窗口内刀阵相位应保持冻结")
    assert.is_near(dirBefore.z, renderUnits[1].lastCf.dir.z, 1e-6)

    assert.is_true(ice1.Scale.y < 1.2 and ice1.Scale.x > 1.2, "ice_hit 压扁阶段应缩放 IceBlock Scale")
    assert.are.equal(0, iceFindCount, "已缓存 IceBlock 不应触发 World:FindFirstChild")

    -- 4) Hitstop 与 White Flash 到期后（100.12）：刀阵恢复旋转、白闪还原、冰块到达回弹过冲、红晕/FCT 步进
    local prevRightOp = fx.byName.img_hitVignetteRight.Opacity
    fx.set_time(100.12)
    fx.frameSignal:Fire()

    local noneSpec = Protocol.fresnel_spec("none")
    assert.is_near(noneSpec.intensity, fresnelCalls[#fresnelCalls].intensity, 1e-6, "White Flash 到期后应自动还原")
    local moved = math.abs(renderUnits[1].lastCf.dir.x - dirBefore.x) + math.abs(renderUnits[1].lastCf.dir.z - dirBefore.z)
    assert.is_true(moved > 0.05, "Hitstop 结束后刀阵应无缝恢复实时旋转")
    assert.is_true(ice1.Scale.y > 1.2 and ice1.Scale.x < 1.2, "ice_hit 到回弹阶段应产生拉伸过冲")
    assert.is_true(fx.byName.img_hitVignetteRight.Opacity < prevRightOp, "frameConn 须在同步后推进 UiHudView Step")

    -- 5) 冰块动画结束恢复原尺寸
    fx.set_time(100.20)
    fx.frameSignal:Fire()
    assert.is_near(1.2, ice1.Scale.x, 1e-6)
    assert.is_near(1.2, ice1.Scale.y, 1e-6)
    assert.is_near(1.2, ice1.Scale.z, 1e-6)

    -- 6) ChildAdded 新增 IceBlock 自动缓存，节点失效(Parent=nil)后懒查一次并重新缓存
    local ice2 = { Name = "IceBlock_ice_2", Parent = world, Scale = { x = 1.2, y = 1.2, z = 1.2 } }
    worldChildren[#worldChildren + 1] = ice2
    worldIceByName.IceBlock_ice_2 = ice2
    worldChildAdded:Fire(ice2)

    fx.set_time(101.00)
    fx.fxSignal:Fire({
      events = { { type = "ice_hit", iceId = "ice_2", iceKind = "normal", attackerId = "p1", damage = 10 } },
    })
    fx.set_time(101.03)
    fx.frameSignal:Fire()
    assert.is_true(ice2.Scale.y < 1.2)
    assert.are.equal(0, iceFindCount, "ChildAdded 监听的 IceBlock 不得调用 FindFirstChild")

    ice2.Parent = nil
    local ice2Replacement = { Name = "IceBlock_ice_2", Parent = world, Scale = { x = 1.2, y = 1.2, z = 1.2 } }
    worldIceByName.IceBlock_ice_2 = ice2Replacement
    fx.set_time(101.12)
    fx.frameSignal:Fire()
    assert.are.equal(1, iceFindCount, "缓存节点 Parent 失效后应懒查 World:FindFirstChild 一次")
    assert.is_true(ice2Replacement.Scale.y > 1.2, "懒查替换后的 IceBlock 应继续应用缩放")

    fx.set_time(101.20)
    fx.frameSignal:Fire()
    assert.are.equal(1, iceFindCount, "重新缓存后恢复缩放不得再次调用 FindFirstChild")
    assert.is_near(1.2, ice2Replacement.Scale.y, 1e-6)
    assert.are.equal(0, fx.get_find_count(), "模块化 UI 全程不得调用 FindFirstChild")

    ClientInit.Destroy()
    assert.are.equal(0, worldChildAdded.count())
    assert.are.equal(0, worldChildRemoved.count())
  end)
end)
