local Config = require("common.kernel.api").Config
local Protocol = require("common.protocol.api").Protocol
local ClientInit = require("client.app.api").Bootstrap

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
    B_InvulnerableEnd = 0.0,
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

describe("blade100 client init 模块化运行时与集成契约", function()
  after_each(function()
    ClientInit.Destroy()
  end)

  it("连续两次 Init.start 独立绑定新 opts，旧会话信号严格归零且运行期零 FindFirstChild", function()
    local fx1 = make_env_fixture({ localUserId = "p1", startTime = 10.0 })

    local handles1 = ClientInit.start({ env = fx1.env })
    assert.is_not_nil(handles1.views)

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
      caps = {},
    })
    assert.matches("冰雪球", fx1.byName.label_heldItem.Text)

    fx1.stateSignal:Fire({
      kind = "respawn_state",
      serverTime = 10.0,
      visible = true,
      state = Config.PLAYER_STATE.DEAD,
      respawnRemain = 8.0,
      respawnTotal = 8.0,
      displaySeconds = 8,
    })
    assert.is_true(fx1.byName.mask_respawn.Visible)
    for i = 1, 12 do
      fx1.set_time(10.0 + i * 0.05)
      fx1.frameSignal:Fire()
    end
    fx1.stateSignal:Fire(Protocol.build_room_leaderboards_payload({
      leader = { userId = "u1", name = "King", kills = 5 },
      killBoard = { { rank = 1, userId = "u1", name = "King", score = 5 } },
    }))
    assert.are.equal(0, fx1.get_find_count(), "模块化运行时不得调用 FindFirstChild")

    local fx2 = make_env_fixture({ localUserId = "p2", startTime = 20.0 })
    local handles2 = ClientInit.start({ env = fx2.env })
    assert.are_not.equal(handles1, handles2)
    assert.is_not_nil(handles2.views)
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
      caps = {},
    })
    assert.matches("传送符", fx2.byName.label_heldItem.Text)
    assert.matches("Lv%.7", fx2.byName.label_topSummary.Text)
    assert.are.equal(0, fx2.get_find_count())
  end)

  it("新模块化运行时模式：Init.Init 幂等复用、Init.Destroy 清理节点与信号、严禁 EUILabel", function()
    local fx = make_env_fixture({ localUserId = "p1", startTime = 10.0 })

    local h1 = ClientInit.Init({ env = fx.env })
    assert.is_not_nil(h1.views)
    assert.is_not_nil(fx.byName.panel_combatHud)
    assert.is_not_nil(fx.byName.mask_respawn)
    assert.is_not_nil(fx.byName.mask_leaderboards)
    assert.is_not_nil(fx.byName.img_leaderArrow)
    for _, n in ipairs(fx.created) do
      assert.are_not.equal("EUILabel", n.ClassName)
    end

    local nodeCountBefore = #fx.created
    local frameConnBefore = fx.frameSignal.count()
    local h2 = ClientInit.Init({ env = fx.env })
    assert.are.equal(h1, h2)
    assert.are.equal(nodeCountBefore, #fx.created)
    assert.are.equal(frameConnBefore, fx.frameSignal.count())

    ClientInit.Destroy()
    assert.is_true(fx.byName.panel_combatHud.removed)
    assert.is_true(fx.byName.mask_respawn.removed)
    assert.is_true(fx.byName.mask_leaderboards.removed)
    assert.is_true(fx.byName.img_leaderArrow.removed)
    assert.is_true(fx.byName.panel_whiteTip.removed)
    assert.are.equal(0, fx.frameSignal.count())
    assert.are.equal(0, fx.stateSignal.count())
    assert.are.equal(0, fx.fxSignal.count())
    assert.are.equal(0, fx.inputSignal.count())
  end)

  it("新模块化运行时模式：FrameUpdate 读取本地 Character B_Mask 与 B_*End 实时同步并驱动全碎重铸环", function()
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
        B_Mask = 21,
        B_InvulnerableEnd = 104.5,
        B_StunEnd = 102.0,
        B_SlowEnd = 106.0,
        B_ReforgeEnd = 0.0,
        B_IsLeader = false,
      },
    })

    ClientInit.start({ env = fx.env })
    fx.reset_find_count()

    fx.stateSignal:Fire({
      kind = "hud_stats",
      state = Config.PLAYER_STATE.ALIVE,
      bladeLevel = 4,
      bladeMaxDur = 27,
      bladeCount = 5,
      aliveBladeCount = 5,
      health = 115,
      maxHealth = 130,
      invulnerableRemain = 0.0,
      stunRemain = 0.0,
      slowRemain = 0.0,
      reforgeRemain = 0.0,
      heldItem = "Teleport",
      canUseHeldItem = true,
      caps = {},
    })

    fx.set_time(100.0)
    fx.frameSignal:Fire()

    assert.is_near(1.0, fx.byName.img_bladeSlot_1.Opacity, 1e-6)
    assert.is_false(fx.byName.img_bladeSlotFill_2.Visible)
    assert.is_true(fx.byName.img_bladeSlot_2.Opacity < 0.8)
    assert.is_near(1.0, fx.byName.img_bladeSlot_3.Opacity, 1e-6)
    assert.is_false(fx.byName.img_bladeSlotFill_4.Visible)
    assert.is_true(fx.byName.img_bladeSlot_4.Opacity < 0.8)
    assert.is_near(1.0, fx.byName.img_bladeSlot_5.Opacity, 1e-6)

    assert.is_true(fx.byName.panel_ctrlShield.Visible)
    assert.matches("4%.5s", fx.byName.panel_ctrlShield_label.Text)
    assert.is_false(fx.byName.panel_ctrlStun.Visible)
    assert.is_false(fx.byName.panel_ctrlSlow.Visible)
    assert.is_true(fx.byName.btn_useHeldItem.Disabled)
    assert.is_true(fx.byName.badge_heldLock.Visible)

    fx.set_time(102.5)
    fx.frameSignal:Fire()
    assert.is_false(fx.byName.panel_ctrlStun.Visible)
    assert.is_false(fx.byName.btn_useHeldItem.Disabled)
    assert.matches("2%.0s", fx.byName.panel_ctrlShield_label.Text)
    assert.is_false(fx.byName.panel_ctrlSlow.Visible)



    fx.localAttrs.B_Mask = 0
    fx.localAttrs.B_ReforgeEnd = 104.1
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
    assert.matches("1%.6s", fx.byName.label_reforge.Text)
    assert.is_near(80.0, fx.byName.ring_reforge.Percent, 0.5)

    fx.localAttrs.B_InvulnerableEnd = 0.0
    fx.localAttrs.B_ProtectedEnd = 107.5
    fx.localAttrs.B_SlowEnd = 0.0
    fx.set_time(103.0)
    fx.frameSignal:Fire()
    assert.is_true(fx.byName.panel_ctrlProtected.Visible)
    assert.are.equal("保护 4.5s", fx.byName.panel_ctrlProtected_label.Text)
    assert.is_false(fx.byName.panel_ctrlShield.Visible)
    assert.is_false(fx.byName.bar_shieldOverlay.Visible)

    fx.set_time(105.0)
    fx.frameSignal:Fire()
    assert.are.equal("保护 2.5s", fx.byName.panel_ctrlProtected_label.Text)

    fx.localAttrs.B_InvulnerableEnd = 115.0
    fx.localAttrs.B_ProtectedEnd = 0.0
    fx.frameSignal:Fire()
    assert.is_false(fx.byName.panel_ctrlProtected.Visible)
    assert.is_true(fx.byName.panel_ctrlShield.Visible)
    assert.are.equal("无敌 10.0s", fx.byName.panel_ctrlShield_label.Text)
    assert.is_true(fx.byName.bar_shieldOverlay.Visible)

    assert.are.equal(0, fx.get_find_count(), "模块化模式运行期不得调用 FindFirstChild")
  end)

  it("新模块化运行时模式：CoreGui 安全守卫、on_fx 分层防刷屏路由与排行榜两榜入口", function()
    local fxNoBattle = make_env_fixture({ localUserId = "p1", withBattleButton = false, startTime = 50.0 })
    local customDisabled = {}
    ClientInit.start({
      env = fxNoBattle.env,
      disableCoreGui = function(name)
        customDisabled[#customDisabled + 1] = name
      end,
    })
    assert.are.same({ "LiftButton" }, customDisabled)
    ClientInit.Destroy()

    ClientInit.start({ env = fxNoBattle.env })
    assert.are.equal(1, #fxNoBattle.coreGuiCalls)

    ClientInit.Destroy()
    local fxWithBattle = make_env_fixture({ localUserId = "p1", withBattleButton = true, startTime = 50.0 })
    local customWithBattle = {}
    ClientInit.start({
      env = fxWithBattle.env,
      disableCoreGui = function(name)
        customWithBattle[#customWithBattle + 1] = name
      end,
    })
    assert.are.same({ "LiftButton", "BattleButton" }, customWithBattle)
    ClientInit.Destroy()

    local handles = ClientInit.start({ env = fxNoBattle.env })
    fxNoBattle.fxSignal:Fire({
      events = {
        { type = "red_name_enter", userId = "p1", nickname = "Hero" },
      },
    })
    assert.is_true(fxNoBattle.byName.panel_fxBanner.Visible)
    assert.is_true(fxNoBattle.byName.badge_fxBannerTag.Visible)
    assert.are.equal(0, #fxNoBattle.tips, "高优事件不应直通 ShowTips")

    fxNoBattle.fxSignal:Fire({
      events = {
        { type = "blade_break", ownerId = "p1", remainingBlades = 4 },
        { type = "blade_break", ownerId = "p1", remainingBlades = 3 },
      },
    })
    assert.are.equal(0, #fxNoBattle.tips, "HUD 白字提示激活时不得双层触发原生 ScreenGui:ShowTips")
    assert.is_true(fxNoBattle.byName.panel_whiteTip.Visible)
    assert.matches("剩余 4 把", fxNoBattle.byName.label_whiteTip.Text)
    assert.is_true(fxNoBattle.byName.label_whiteTip.FontSize >= 30)

    fxNoBattle.set_time(51.0)
    fxNoBattle.fxSignal:Fire({
      events = {
        { type = "blade_break", ownerId = "p1", remainingBlades = 2 },
      },
    })
    assert.matches("剩余 2 把", fxNoBattle.byName.label_whiteTip.Text)

    fxNoBattle.set_time(54.1)
    fxNoBattle.frameSignal:Fire()
    assert.is_true(fxNoBattle.byName.panel_whiteTip.Visible, "白字提示停留时间须超过 3 秒")
    fxNoBattle.set_time(54.25)
    fxNoBattle.frameSignal:Fire()
    assert.is_false(fxNoBattle.byName.panel_whiteTip.Visible, "白字提示到期后自动隐藏")

    assert.is_nil(handles.hud.open_platform_board)
    assert.is_nil(fxNoBattle.byName.btn_tab_contribution)
    assert.is_nil(fxNoBattle.byName.btn_tab_coin)
    assert.is_nil(fxNoBattle.byName.panel_platformBoardHint)
    assert.are.equal("榜单 ▶", fxNoBattle.byName.label_miniOpenHint.Text)

    ClientInit.Destroy()
    local hookedTips = {}
    local fxHook = make_env_fixture({ localUserId = "p1", withBattleButton = false, startTime = 70.0 })
    ClientInit.start({
      env = fxHook.env,
      showTips = function(msg, dur)
        hookedTips[#hookedTips + 1] = { msg = msg, dur = dur }
      end,
    })
    fxHook.fxSignal:Fire({
      events = {
        { type = "blade_break", ownerId = "p1", remainingBlades = 3 },
      },
    })
    assert.are.equal(0, #fxHook.tips, "注入 opts.showTips 时不调用原生 ScreenGui:ShowTips")
    assert.are.equal(1, #hookedTips)
    assert.matches("剩余 3 把", hookedTips[1].msg)
    assert.is_true(hookedTips[1].dur > 3.0)
    assert.is_true(fxHook.byName.panel_whiteTip.Visible)
  end)

  it("Shutdown banner uses exact room-wide wording and outranks routine combat and pickup feedback", function()
    local fx = make_env_fixture({ localUserId = "p1", startTime = 55.0 })
    ClientInit.start({ env = fx.env })

    fx.fxSignal:Fire({
      events = {
        {
          type = "red_name_shutdown",
          killerId = "hunter",
          victimId = "red",
          killerName = "Hunter",
          victimName = "Red Nick",
          endedRedNameStreak = 8,
        },
      },
    })
    assert.is_true(fx.byName.panel_fxBanner.Visible)
    assert.is_true(fx.byName.badge_fxBannerTag.Visible)
    assert.are.equal("Hunter终结了红名玩家：Red Nick，特此嘉奖", fx.byName.label_fxBanner.Text)
    assert.are.equal("终结", fx.byName.label_fxBannerTag.Text)
    assert.are.equal(0, #fx.tips, "Shutdown 不应重复直通 ShowTips")

    fx.fxSignal:Fire({
      events = {
        { type = "player_hit", attackerId = "p1", victimId = "other", damage = 10 },
        { type = "loot_drop_pickup", userId = "p1", rewardKind = "upgrade", rewardId = "blade_level", dropType = 1 },
        { type = "player_kill", killerId = "p1", victimId = "other", multiKillCount = 2 },
      },
    })
    assert.are.equal("Hunter终结了红名玩家：Red Nick，特此嘉奖", fx.byName.label_fxBanner.Text)
  end)

  it("复活界面商城点击购买优先拉起 ShowGoodsDetailPanel，缺失时回退正时长 ShowGoodsPurchasePanel", function()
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

    cs.ShowGoodsDetailPanel = nil
    fx.frameSignal:Fire()
    fx.set_time(61.0)
    fx.frameSignal:Fire()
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

    assert.is_true(#localSounds >= 1, "受击应触发 2D PlayLocalSound")
    assert.is_true(#soundUnits >= 1, "敲冰应触发本地 3D SoundUnit")
    assert.is_true(#effectUnits >= 2, "受击与敲冰均应生成特效")
    assert.is_true(#shakeCalls >= 1, "本地受击应触发 CameraService.ShakeCamera")
    assert.are.equal(0, #fx.tips, "player_hit / ice_hit 不应弹 ShowTips")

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

    local prevRightOp = fx.byName.img_hitVignetteRight.Opacity
    fx.set_time(100.12)
    fx.frameSignal:Fire()

    local noneSpec = Protocol.fresnel_spec("none")
    assert.is_near(noneSpec.intensity, fresnelCalls[#fresnelCalls].intensity, 1e-6, "White Flash 到期后应自动还原")
    local moved = math.abs(renderUnits[1].lastCf.dir.x - dirBefore.x) + math.abs(renderUnits[1].lastCf.dir.z - dirBefore.z)
    assert.is_true(moved > 0.05, "Hitstop 结束后刀阵应无缝恢复实时旋转")
    assert.is_true(ice1.Scale.y > 1.2 and ice1.Scale.x < 1.2, "ice_hit 到回弹阶段应产生拉伸过冲")
    assert.is_true(fx.byName.img_hitVignetteRight.Opacity < prevRightOp, "frameConn 须在同步后推进 UiHudView Step")

    fx.set_time(100.20)
    fx.frameSignal:Fire()
    assert.is_near(1.2, ice1.Scale.x, 1e-6)
    assert.is_near(1.2, ice1.Scale.y, 1e-6)
    assert.is_near(1.2, ice1.Scale.z, 1e-6)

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

  local function override_game_services(fx, overrides)
    local origGetService = fx.env.game.GetService
    fx.env.game.GetService = function(selfGame, name)
      local replacement = overrides[name]
      if replacement ~= nil then
        if replacement == false then
          return nil
        end
        if type(replacement) == "function" then
          return replacement()
        end
        return replacement
      end
      return origGetService(selfGame, name)
    end
  end

  local function make_cloud_music_recorder()
    local calls = { play = {}, resume = {} }
    local service = {
      PlayMusic = function(_, musicId, seekTime, volumeScale)
        calls.play[#calls.play + 1] = { musicId = musicId, seekTime = seekTime, volumeScale = volumeScale }
      end,
      ResumeMapMusic = function()
        calls.resume[#calls.resume + 1] = true
      end,
    }
    return service, calls
  end

  local function with_cloud_music_config(overrides, run)
    local cfg = Config.CLOUD_MUSIC
    assert.is_table(cfg)
    local saved = {}
    for k, v in pairs(overrides) do
      saved[k] = cfg[k]
      cfg[k] = v
    end
    local ok, err = xpcall(run, debug.traceback)
    ClientInit.Destroy()
    for k, v in pairs(saved) do
      cfg[k] = v
    end
    if not ok then
      error(err, 0)
    end
  end

  local function make_surface_probes(fx)
    local probes = { sounds = {}, detailPanels = {} }
    local soundService = {
      PlayLocalSound = function(_, audioId, volume, speed)
        probes.sounds[#probes.sounds + 1] = { audioId = audioId, volume = volume, speed = speed }
      end,
    }
    override_game_services(fx, { SoundService = soundService })
    local cs = fx.env.game:GetService("CommodityService")
    cs.ShowGoodsDetailPanel = function(_, player, goodsId)
      probes.detailPanels[#probes.detailPanels + 1] = { userId = player.UserId, goodsId = goodsId }
    end
    return probes
  end

  local function exercise_hud_shop_and_combat(fx, probes)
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
    assert.is_true(fx.byName.mask_respawn.Visible)

    local detailBefore = #probes.detailPanels
    local keepBtn = fx.byName["btn_shop_" .. Config.GOODS_ID.KEEP_RESPAWN]
    assert.is_not_nil(keepBtn)
    keepBtn.OnClicked:Fire()
    assert.are.equal(detailBefore + 1, #probes.detailPanels)

    local soundBefore = #probes.sounds
    fx.fxSignal:Fire({
      events = {
        { type = "player_hit", attackerId = "p1", victimId = "other", damage = 10 },
        { type = "player_kill", killerId = "p1", victimId = "other", multiKillCount = 2 },
      },
    })
    assert.is_true(#probes.sounds > soundBefore, "战斗音效路径应正常播放")

    fx.fxSignal:Fire({
      events = {
        {
          type = "red_name_shutdown",
          killerId = "hunter",
          victimId = "red",
          killerName = "Hunter",
          victimName = "Red Nick",
          endedRedNameStreak = 8,
        },
      },
    })
    assert.are.equal("Hunter终结了红名玩家：Red Nick，特此嘉奖", fx.byName.label_fxBanner.Text)
  end

  it("背景音乐：进房起播《刀剑如梦》5:54 版本且幂等 Init 不重复起播", function()
    local fx = make_env_fixture({ localUserId = "p1", startTime = 100.0 })
    local service, calls = make_cloud_music_recorder()
    override_game_services(fx, { CloudMusicService = service })

    assert.is_table(Config.CLOUD_MUSIC)
    assert.is_true(Config.CLOUD_MUSIC.ENABLED)
    assert.is_false(Config.CLOUD_MUSIC.ENABLE_CLIENT_LOOP)
    assert.are.equal("399341199", Config.CLOUD_MUSIC.MUSIC_ID)
    assert.are.equal(0, Config.CLOUD_MUSIC.SEEK_SECONDS)
    assert.are.equal(354.5, Config.CLOUD_MUSIC.DURATION_SECONDS)

    local h1 = ClientInit.start({ env = fx.env })
    assert.is_not_nil(h1.views)
    assert.are.equal(1, #calls.play)
    assert.are.equal("399341199", calls.play[1].musicId)
    assert.are.equal(0, calls.play[1].seekTime)
    assert.are.equal(0.35, calls.play[1].volumeScale)
    assert.are.equal(0, #calls.resume)

    local h2 = ClientInit.Init({ env = fx.env })
    local h3 = ClientInit.Init({ env = fx.env })
    assert.are.equal(h1, h2)
    assert.are.equal(h2, h3)
    assert.are.equal(1, #calls.play)
    assert.are.equal(0, #calls.resume)
  end)

  it("背景音乐：仅在客户端续播启用时按房间权威时间从 0 秒续播，Destroy 恢复地图音乐并停止续播", function()
    local trackDurationSec = 354.5
    with_cloud_music_config({ ENABLE_CLIENT_LOOP = true, SEEK_SECONDS = 0 }, function()
      local fx = make_env_fixture({ localUserId = "p1", startTime = 100.0 })
      local service, calls = make_cloud_music_recorder()
      override_game_services(fx, { CloudMusicService = service })

      ClientInit.start({ env = fx.env })
      assert.are.equal(1, #calls.play)

      fx.set_time(100.0 + trackDurationSec - 1.0)
      fx.frameSignal:Fire(0.033)
      assert.are.equal(1, #calls.play, "未到曲目时长不得续播")

      fx.set_time(100.0 + trackDurationSec + 0.5)
      fx.frameSignal:Fire(0.033)
      assert.are.equal(2, #calls.play, "超过曲目时长应续播一次")
      assert.are.equal("399341199", calls.play[2].musicId)
      assert.are.equal(0, calls.play[2].seekTime)
      assert.are.equal(0.35, calls.play[2].volumeScale)

      fx.frameSignal:Fire(0.033)
      assert.are.equal(2, #calls.play, "同一时间戳重复帧不得重复续播")

      ClientInit.Destroy()
      assert.are.equal(1, #calls.resume)
      fx.set_time(1000.0)
      fx.frameSignal:Fire(0.033)
      assert.are.equal(2, #calls.play)
      assert.are.equal(1, #calls.resume)
      ClientInit.Destroy()
      assert.are.equal(1, #calls.resume, "重复 Destroy 不得重复恢复地图音乐")
    end)

    local defaultLoopFx = make_env_fixture({ localUserId = "p1", startTime = 200.0 })
    local defaultService, defaultCalls = make_cloud_music_recorder()
    override_game_services(defaultLoopFx, { CloudMusicService = defaultService })
    ClientInit.start({ env = defaultLoopFx.env })
    defaultLoopFx.set_time(200.0 + trackDurationSec + 5.0)
    defaultLoopFx.frameSignal:Fire(0.033)
    assert.are.equal(1, #defaultCalls.play, "默认原生自动循环时客户端不得二次打断")
    ClientInit.Destroy()

    with_cloud_music_config({ ENABLE_CLIENT_LOOP = true }, function()
      local clockReady = false
      local clockNow = 0.0
      local fx = make_env_fixture({ localUserId = "p1" })
      local worldSvc = fx.env.game:GetService("World")
      worldSvc.GetServerTime = function()
        if clockReady then
          return clockNow
        end
        return nil
      end
      local service, calls = make_cloud_music_recorder()
      override_game_services(fx, { CloudMusicService = service })

      ClientInit.start({ env = fx.env })
      assert.are.equal(1, #calls.play)
      fx.frameSignal:Fire(0.033)
      assert.are.equal(1, #calls.play, "时钟未就绪时不触发续播")

      clockReady = true
      clockNow = 500.0
      fx.frameSignal:Fire(0.033)
      clockNow = 500.0 + trackDurationSec - 1.0
      fx.frameSignal:Fire(0.033)
      assert.are.equal(1, #calls.play, "时钟恢复后应重新锚定完整曲目时长")

      clockNow = 500.0 + trackDurationSec + 1.0
      fx.frameSignal:Fire(0.033)
      assert.are.equal(2, #calls.play, "时钟恢复并超过曲目时长后应正常续播")
    end)
  end)

  it("背景音乐：阵亡、复活等待、商城购买与复活及战斗播报全程不触发重播或恢复地图音乐", function()
    local fx = make_env_fixture({ localUserId = "p1", startTime = 50.0 })
    local service, calls = make_cloud_music_recorder()
    override_game_services(fx, { CloudMusicService = service })
    local probes = make_surface_probes(fx)

    ClientInit.start({ env = fx.env })
    assert.are.equal(1, #calls.play)

    exercise_hud_shop_and_combat(fx, probes)

    fx.set_time(58.0)
    fx.localAttrs.B_State = Config.PLAYER_STATE.ALIVE
    fx.stateSignal:Fire({
      kind = "respawn_state",
      visible = false,
      state = Config.PLAYER_STATE.ALIVE,
      respawnRemain = 0.0,
      respawnTotal = 8.0,
      displaySeconds = 0,
    })
    fx.frameSignal:Fire(0.033)
    assert.is_false(fx.byName.mask_respawn.Visible)

    assert.are.equal(1, #calls.play)
    assert.are.equal(0, #calls.resume)
  end)

  it("背景音乐：服务缺失、方法缺失与配置关闭或空 ID 时安全降级且界面战斗正常", function()
    local variants = {
      { name = "nil-service", overrides = { CloudMusicService = false } },
      { name = "play-method-missing", overrides = { CloudMusicService = { ResumeMapMusic = function() end } } },
    }
    for _, variant in ipairs(variants) do
      local fx = make_env_fixture({ localUserId = "p1", startTime = 10.0 })
      local probes = make_surface_probes(fx)
      override_game_services(fx, variant.overrides)
      local ok, renderer = pcall(ClientInit.start, { env = fx.env })
      assert.is_true(ok, variant.name .. " 不得阻断挂载")
      assert.is_not_nil(renderer.views)

      exercise_hud_shop_and_combat(fx, probes)
      fx.set_time(1000.0)
      fx.frameSignal:Fire(0.033)
      assert.is_true(pcall(ClientInit.Destroy), variant.name .. " 下销毁仍安全")
    end

    for _, override in ipairs({
      { ENABLED = false },
      { MUSIC_ID = "" },
    }) do
      with_cloud_music_config(override, function()
        local fx = make_env_fixture({ localUserId = "p1", startTime = 10.0 })
        local service, calls = make_cloud_music_recorder()
        local probes = make_surface_probes(fx)
        override_game_services(fx, { CloudMusicService = service })
        local h = ClientInit.start({ env = fx.env })
        assert.is_not_nil(h.views)
        exercise_hud_shop_and_combat(fx, probes)
        fx.set_time(1000.0)
        fx.frameSignal:Fire(0.033)
        assert.are.equal(0, #calls.play)
        assert.is_not_nil(h.views)
      end)
    end
  end)

  it("背景音乐：服务查询与 PlayMusic/续播/ResumeMapMusic 抛错时不中断挂载且不重试", function()
    local trackDurationSec = 354.5
    local queryFailFx = make_env_fixture({ localUserId = "p1", startTime = 10.0 })
    local queryProbes = make_surface_probes(queryFailFx)
    override_game_services(queryFailFx, {
      CloudMusicService = function()
        error("CloudMusicService lookup denied")
      end,
    })
    assert.is_true(pcall(ClientInit.start, { env = queryFailFx.env }))
    exercise_hud_shop_and_combat(queryFailFx, queryProbes)
    queryFailFx.set_time(1000.0)
    queryFailFx.frameSignal:Fire(0.033)
    assert.is_true(pcall(ClientInit.Destroy))

    with_cloud_music_config({ ENABLE_CLIENT_LOOP = true }, function()
      local fx = make_env_fixture({ localUserId = "p1", startTime = 10.0 })
      local probes = make_surface_probes(fx)
      local failAttempts = 0
      local failingService = {
        PlayMusic = function()
          failAttempts = failAttempts + 1
          error("cloud music permission denied")
        end,
        ResumeMapMusic = function() end,
      }
      override_game_services(fx, { CloudMusicService = failingService })
      local ok, h = pcall(ClientInit.start, { env = fx.env })
      assert.is_true(ok)
      assert.is_not_nil(h.views)
      exercise_hud_shop_and_combat(fx, probes)
      assert.are.equal(1, failAttempts)
      fx.set_time(1000.0)
      for _ = 1, 10 do
        fx.frameSignal:Fire(0.033)
      end
      assert.are.equal(1, failAttempts, "起播失败后不得逐帧或按时长反复重试")
      assert.is_true(pcall(ClientInit.Destroy))
    end)

    with_cloud_music_config({ ENABLE_CLIENT_LOOP = true }, function()
      local fx = make_env_fixture({ localUserId = "p1", startTime = 10.0 })
      local probes = make_surface_probes(fx)
      local playAttempts = 0
      local resumeAttempts = 0
      local flakyService = {
        PlayMusic = function()
          playAttempts = playAttempts + 1
          if playAttempts > 1 then
            error("loop playback rejected")
          end
        end,
        ResumeMapMusic = function()
          resumeAttempts = resumeAttempts + 1
          error("resume map music failed")
        end,
      }
      override_game_services(fx, { CloudMusicService = flakyService })
      assert.is_true(pcall(ClientInit.start, { env = fx.env }))
      exercise_hud_shop_and_combat(fx, probes)
      assert.are.equal(1, playAttempts)

      fx.set_time(10.0 + trackDurationSec + 1.5)
      for _ = 1, 10 do
        fx.frameSignal:Fire(0.033)
      end
      assert.are.equal(2, playAttempts, "续播失败后同样不得逐帧重试")
      assert.is_true(pcall(ClientInit.Destroy))
      assert.are.equal(1, resumeAttempts)
      assert.is_true(pcall(ClientInit.Destroy))
    end)
  end)
end)
