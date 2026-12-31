local Config = require("common.kernel.api").Config
local Protocol = require("common.protocol.api").Protocol
local BladeRenderer = require("client.world_fx.api").BladeRenderer
local HudController = require("client.hud.api").HudController
local SessionUiTips = require("client.hud.api").SessionUiTips
local ClientInit = require("client.app.api").Bootstrap
local MemoryWorldFxAdapter = require("tests.support.memory_world_fx_adapter")

describe("blade100 client visual tiers & HUD controller", function()
  it("按刀具等级渲染不同外观分级（tier、颜色与刀身宽度缩放）", function()
    local function snap_with_level(lv)
      return {
        userId = "p1",
        x = 0.0,
        y = 2.0,
        z = 0.0,
        attrs = {
          B_State = Config.PLAYER_STATE.ALIVE,
          B_AnchorTime = 0.0,
          B_AnchorTheta = 0.0,
          B_Omega = math.rad(90),
          B_Count = 1,
          B_Len = 3.0,
          B_Level = lv,
          B_Mask = 1,
          B_InvulnerableEnd = 0.0,
          B_IsLeader = false,
        },
      }
    end

    local cHost = MemoryWorldFxAdapter.new({ snapshots = { snap_with_level(1) } })
    local renderer = BladeRenderer.new(cHost)

    renderer:on_frame()
    local u = cHost:get_blade_units()[1]
    local tier1Spec = Protocol.blade_visual_readonly(1)
    assert.are.equal(1, tier1Spec.tier)
    assert.are.same(tier1Spec.color, u.color)
    local tier1Color = { r = u.color.r, g = u.color.g, b = u.color.b }

    cHost:set_snapshots({ snap_with_level(6) })
    renderer:on_frame()
    local tier2Spec = Protocol.blade_visual_readonly(6)
    assert.are.equal(2, tier2Spec.tier)
    assert.are.same(tier2Spec.color, u.color)
    assert.are_not.same(tier1Color, u.color)

    cHost:set_snapshots({ snap_with_level(11) })
    renderer:on_frame()
    local tier3Spec = Protocol.blade_visual_readonly(11)
    assert.are.equal(3, tier3Spec.tier)
    assert.are.same(tier3Spec.color, u.color)

    cHost:set_snapshots({ snap_with_level(16) })
    renderer:on_frame()
    local tier4Spec = Protocol.blade_visual_readonly(16)
    assert.are.equal(4, tier4Spec.tier)
    assert.are.same(tier4Spec.color, u.color)
    assert.is_true(u.thicknessScale > 1.0)
    assert.are.equal(tier4Spec.thicknessScale, u.thicknessScale)
    assert.is_true(tier4Spec.glowIntensity > 0)
  end)

  it("blade_visual_readonly 返回预缓存的只读表并拒绝写入", function()
    local specA = Protocol.blade_visual_readonly(1)
    local specB = Protocol.blade_visual_readonly(1)
    assert.are.equal(specA, specB)
    assert.has_error(function()
      specA.tier = 99
    end)
    assert.has_error(function()
      specA.extra = true
    end)
    assert.has_error(function()
      specA.color.r = 0
    end)
    assert.has_error(function()
      Protocol.BLADE_VISUAL_BY_LEVEL[1] = {}
    end)
  end)

  it("按普通/稀有冰块区分外观规格差异（金紫发光与尺度）", function()
    local normalSpec = Protocol.ice_visual_spec("normal", 30, 30)
    local rareSpec = Protocol.ice_visual_spec("rare", 80, 80)

    assert.is_false(normalSpec.glow)
    assert.is_true(rareSpec.glow)
    assert.is_true(rareSpec.glowIntensity > 0)
    assert.is_true(rareSpec.scale > normalSpec.scale)
    assert.are_not.same(normalSpec.color, rareSpec.color)
  end)

  it("HudController 响应服务端属性同步更新战斗 HUD 并展示破冰/溢出/道具飘字", function()
    local HudTestHelpers = require("tests.support.hud_test_helpers")
    local hudUpdates = {}
    local tips = {}
    local hud = HudController.new({
      localUserId = "p1",
      on_fx_batch = HudTestHelpers.make_fx_tip_batch(tips),
    })
    hud.signals.hudStats:subscribe(function(stats)
      hudUpdates[#hudUpdates + 1] = stats
    end)

    hud:on_state_message({
      kind = "hud_stats",
      bladeLevel = 3,
      bladeMaxDur = 20,
      bladeCount = 4,
      aliveBladeCount = 4,
      bladeSpeedDeg = 150,
      bladeLength = 4.0,
      walkSpeed = 6.9,
      health = 130,
      maxHealth = 130,
      invulnerableRemain = 5.0,
      heldItem = "Teleport",
      caps = { bladeLevel = false },
    })
    assert.are.equal(1, #hudUpdates)
    local stats = hud.signals.hudStats:now()
    assert.are.equal(3, stats.bladeLevel)
    assert.are.equal(20, stats.bladeMaxDur)
    assert.are.equal("Teleport", stats.heldItem)

    hud:on_fx_message({
      events = {
        { type = "ice_break", killerId = "other", rewardKind = "upgrade", rewardId = "blade_level", overflow = false },
        { type = "ice_break", killerId = "p1", rewardKind = "upgrade", rewardId = "blade_level", overflow = true, healAmount = 26 },
        { type = "ice_break", killerId = "p1", rewardKind = "held", rewardId = "Snowball" },
        { type = "ice_break", killerId = "p1", dropId = "drop_12", rewardKind = "upgrade", rewardId = "blade_level", dropType = 1 },
        { type = "ice_break", killerId = "p1", dropId = "drop_13", rewardKind = "held", rewardId = "Potion" },
        { type = "loot_drop_pickup", userId = "p1", dropId = "drop_12", rewardKind = "upgrade", rewardId = "blade_count", dropType = 2 },
        { type = "loot_drop_pickup", userId = "p1", dropId = "drop_13", rewardKind = "held", rewardId = "Flashbang", replacedHeldItem = "Snowball" },
      },
    })
    assert.are.equal(2, #tips)
    for i = 1, #tips do
      assert.is_nil(tips[i].msg:find("破冰", 1, true))
    end
    assert.are.equal("拾取强化：刀数+1", tips[1].msg)
    assert.are.equal("拾取道具：震撼弹（替换冰雪球）", tips[2].msg)
  end)

  it("ClientInit.start 绑定 RemoteEvent 状态/FX 通道并驱动 HUD 与渲染", function()
    local cHost = MemoryWorldFxAdapter.new()
    local stateCb, fxCb

    local handles = ClientInit.start({
      clientHost = cHost,
      disableCoreGui = function() end,
      bindFrameUpdate = function() end,
      bindRemoteEvents = function(onState, onFx)
        stateCb = onState
        fxCb = onFx
      end,
    })

    assert.is_not_nil(handles.hud)
    assert.is_not_nil(stateCb)
    assert.is_not_nil(fxCb)
    stateCb({ kind = "hud_stats", bladeLevel = 5, bladeMaxDur = 38 })
    local stats = handles.hud.signals.hudStats:now()
    assert.are.equal(5, stats.bladeLevel)
    assert.are.equal(38, stats.bladeMaxDur)
  end)

  it("SE EUI 接线：使用 EUIButton.Disabled 置灰、动态视口更新榜首箭 Position/Opacity/Rotation/Visible、更新 HUD 并绑定商城与移动端道具按钮", function()
    local function make_signal()
      local cbs = {}
      return {
        Connect = function(_, fn)
          cbs[#cbs + 1] = fn
          local idx = #cbs
          return { Disconnect = function() cbs[idx] = nil end }
        end,
        Fire = function(_, ...)
          for _, fn in pairs(cbs) do fn(...) end
        end,
      }
    end

    local byName = {}
    local function make_eui_node(className, props)
      local data = {
        ClassName = className,
        Name = (props and props.Name) or className,
        Visible = true,
        Disabled = false,
        Opacity = 1.0,
        Rotation = 0.0,
        Position = nil,
        Text = "",
        ButtonText = "",
        children = {},
        OnClicked = make_signal(),
        OnTouchBegan = make_signal(),
        OnTouchEnded = make_signal(),
      }
      for k, v in pairs(props or {}) do
        data[k] = v
      end
      local node = {}
      function node:RemoveFromParent() data.removed = true end
      function node:PlayAnimation() end
      function node:StopAnimation() end
      return setmetatable(node, {
        __index = function(_, key)
          return data[key]
        end,
        __newindex = function(_, key, val)
          if className == "EUIButton" and (key == "Enabled" or key == "SetEnabled") then
            error("forbidden EUIButton property write: " .. tostring(key))
          end
          data[key] = val
        end,
      })
    end

    local rootNode = make_eui_node("EUILayout", { Name = "Root" })
    local tips = {}
    local sentIntents = {}
    local purchasePanels = {}
    local stateSignal = make_signal()
    local fxSignal = make_signal()
    local frameSignal = make_signal()
    local serverTime = 10.0

    local leaderAttrs = {
      B_State = Config.PLAYER_STATE.ALIVE,
      B_AnchorTime = 0.0,
      B_AnchorTheta = 0.0,
      B_Omega = math.rad(90),
      B_Count = 3,
      B_Len = 3.0,
      B_Level = 1,
      B_Mask = 7,
      B_InvulnerableEnd = 0.0,
      B_IsLeader = true,
    }
    local localChar = {
      pos = { x = 0.0, y = 2.0, z = 0.0 },
      attrs = {
        B_State = Config.PLAYER_STATE.ALIVE,
        B_AnchorTime = 0.0,
        B_AnchorTheta = 0.0,
        B_Omega = math.rad(90),
        B_Count = 3,
        B_Len = 3.0,
        B_Level = 1,
        B_Mask = 7,
        B_InvulnerableEnd = 0.0,
        B_IsLeader = false,
      },
      GetPosition = function(self) return self.pos end,
      GetAttribute = function(self, k) return self.attrs[k] end,
      EnableFresnelEffect = function() end,
    }
    local leaderChar = {
      pos = { x = 120.0, y = 2.0, z = 0.0 },
      attrs = leaderAttrs,
      GetPosition = function(self) return self.pos end,
      GetAttribute = function(self, k) return self.attrs[k] end,
      EnableFresnelEffect = function() end,
    }
    local localPlayer = {
      UserId = "p1",
      Character = localChar,
      PlayerGui = {
        ScreenGui = { ShowTips = function(_, msg, dur) tips[#tips + 1] = { msg = msg, dur = dur } end },
        EuiManager = { GetRootNode = function() return rootNode end },
      },
    }
    local leaderPlayer = {
      UserId = "leader_1",
      Character = leaderChar,
    }

    local viewportMode = "hd1080"
    local cameraService = setmetatable({
      WorldToScreenPoint = function(_, wp)
        if wp.x > 50 then
          return { x = 1800, y = 540, z = 10 }, true
        end
        return { x = 960, y = 540, z = 10 }, true
      end,
    }, {
      __index = function(_, key)
        if key == "ViewportSize" then
          if viewportMode == "hd1080" then
            return { x = 1920, y = 1080 }
          elseif viewportMode == "error" then
            error("viewport unavailable")
          end
          return nil
        end
        return nil
      end,
    })

    local services = {
      World = {
        GetServerTime = function() return serverTime end,
        CreateUnit = function(_, className, desc)
          if className == "RenderUnit" then
            return { ModelVisible = false, Scale = nil, PivotTo = function() end }
          end
          local node = make_eui_node(className, desc)
          if node.Name then
            byName[node.Name] = node
          end
          return node
        end,
      },
      Players = {
        LocalPlayer = localPlayer,
        GetPlayers = function() return { localPlayer, leaderPlayer } end,
        GetPlayerByUserId = function(_, uid)
          return uid == "p1" and localPlayer or (uid == "leader_1" and leaderPlayer or nil)
        end,
      },
      CameraService = cameraService,
      StarterGui = { SetCoreGuiEnabled = function() end },
      UserInputService = { InputBegan = make_signal() },
      RunService = { FrameUpdate = frameSignal },
      CommodityService = {
        ShowGoodsPurchasePanel = function(_, player, goodsId, showTime)
          purchasePanels[#purchasePanels + 1] = { userId = player.UserId, goodsId = goodsId, showTime = showTime }
        end,
      },
    }
    local env = {
      Enums = {
        CoreGuiType = { RollButton = 1, RushButton = 2, LiftButton = 3 },
        KeyCode = { E = "E" },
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

    local renderer = ClientInit.start({ env = env })
    assert.is_not_nil(byName.btn_useHeldItem)

    local useItemBtn = byName.btn_useHeldItem
    local leaderArrow = byName.img_leaderArrow

    stateSignal:Fire({
      kind = "hud_stats",
      state = Config.PLAYER_STATE.ALIVE,
      bladeLevel = 4,
      bladeCount = 5,
      aliveBladeCount = 4,
      bladeSpeedDeg = 150,
      bladeLength = 4.0,
      walkSpeed = 7.8,
      health = 115,
      maxHealth = 130,
      killCount = 3,
      heldItem = Config.HELD_ITEM.SNOWBALL,
      canUseHeldItem = true,
      caps = {},
    })
    assert.matches("Lv%.4", byName.label_topSummary.Text)
    assert.matches("击杀 3", byName.label_hudMeta.Text)
    assert.matches("115/130", byName.label_hp.Text)
    assert.matches("冰雪球", byName.label_heldItem.Text)
    assert.is_false(useItemBtn.Disabled)

    useItemBtn.OnClicked:Fire(localPlayer)
    assert.are.equal(1, #sentIntents)
    assert.are.equal(Config.INTENT_KIND.USE_HELD_ITEM, sentIntents[1].kind)

    stateSignal:Fire({
      kind = "hud_stats",
      state = Config.PLAYER_STATE.ALIVE,
      bladeLevel = 4,
      bladeCount = 5,
      aliveBladeCount = 4,
      health = 115,
      maxHealth = 130,
      heldItem = Config.HELD_ITEM.SNOWBALL,
      isStunned = true,
      stunRemain = 2.5,
      canUseHeldItem = false,
      caps = {},
    })
    assert.is_true(useItemBtn.Disabled)
    useItemBtn.OnClicked:Fire(localPlayer)
    assert.are.equal(1, #sentIntents)
    assert.are.equal(0, #tips, "HUD 大白字提示启用时不得重复调用原生 ScreenGui:ShowTips")
    assert.is_true(byName.panel_whiteTip.Visible)
    assert.are.equal("眩晕中无法释放道具", byName.label_whiteTip.Text)
    assert.is_true(byName.label_whiteTip.FontSize >= 30)
    assert.is_true(byName.label_whiteTip.OutlineEnabled)
    assert.are.equal(255, byName.label_whiteTip.TextColor.r)
    assert.are.equal(255, byName.label_whiteTip.TextColor.g)
    assert.are.equal(255, byName.label_whiteTip.TextColor.b)

    stateSignal:Fire({
      kind = "hud_stats",
      state = Config.PLAYER_STATE.DEAD,
      bladeLevel = 4,
      bladeCount = 5,
      aliveBladeCount = 0,
      health = 0,
      maxHealth = 130,
      heldItem = Config.HELD_ITEM.SNOWBALL,
      canUseHeldItem = false,
      caps = {},
    })
    services.UserInputService.InputBegan:Fire({ KeyCode = env.Enums.KeyCode.E }, false)
    assert.are.equal(1, #sentIntents)
    assert.are.equal(0, #tips)
    assert.is_true(byName.panel_whiteTip.Visible)
    assert.are.equal("阵亡状态无法使用道具", byName.label_whiteTip.Text)

    stateSignal:Fire({
      kind = "respawn_state",
      serverTime = 10.0,
      visible = true,
      state = Config.PLAYER_STATE.DEAD,
      respawnRemain = 8.0,
      respawnTotal = 8.0,
      displaySeconds = 8,
      permStats = { lv = Config.MAX_PERM_STEPS, cnt = Config.MAX_PERM_STEPS - 1, spd = 0, len = 0, move = 0, hp = 0 },
      permRespawnCharmCount = 12,
    })
    assert.is_true(byName.mask_respawn.Visible)
    assert.is_false(byName.panel_combatHud.Visible)
    assert.matches("8s", byName.label_respawnCountdown.Text)
    local btnPermLv = byName["btn_shop_" .. Config.GOODS_ID.PERM_LV]
    local btnCharm = byName["btn_shop_" .. Config.GOODS_ID.RESPAWN_CHARM]
    local btnPermCnt = byName["btn_shop_" .. Config.GOODS_ID.PERM_CNT]
    local btnKeep = byName["btn_shop_" .. Config.GOODS_ID.KEEP_RESPAWN]
    assert.are.equal("MAX", byName["label_shopBtn_" .. Config.GOODS_ID.PERM_LV].Text)
    assert.are.equal("MAX", byName["label_shopBtn_" .. Config.GOODS_ID.RESPAWN_CHARM].Text)
    assert.are.equal("购买", byName["label_shopBtn_" .. Config.GOODS_ID.PERM_CNT].Text)
    assert.are.equal("EUIImage", btnKeep.ClassName)

    btnPermLv.OnClicked:Fire(localPlayer)
    btnCharm.OnClicked:Fire(localPlayer)
    assert.are.equal(0, #purchasePanels)

    renderer.views.respawn.ctx.onBuyShopItem(Config.GOODS_ID.PERM_LV)
    assert.are.equal(0, #purchasePanels)
    assert.are.equal(0, #tips)
    assert.is_true(byName.panel_whiteTip.Visible)
    assert.are.equal("已达购买上限，无法重复购买", byName.label_whiteTip.Text)

    btnPermCnt.OnClicked:Fire(localPlayer)
    byName.btn_shopDetailConfirm.OnClicked:Fire(localPlayer)
    assert.are.equal(1, #purchasePanels)
    assert.are.equal(Config.GOODS_ID.PERM_CNT, purchasePanels[1].goodsId)

    btnKeep.OnClicked:Fire(localPlayer)
    local pauseIntents = {}
    for _, intent in ipairs(sentIntents) do
      if intent.kind == Config.INTENT_KIND.PAUSE_RESPAWN_TIMER then
        pauseIntents[#pauseIntents + 1] = intent
      end
    end
    assert.are.equal(1, #pauseIntents, "详情确认与追加购买不重复发起 PAUSE")
    assert.are.equal(Config.GOODS_ID.PERM_CNT, pauseIntents[1].goodsId, "打开详情即发起一次暂停")
    assert.are.equal(2, #purchasePanels)
    assert.are.equal(Config.GOODS_ID.KEEP_RESPAWN, purchasePanels[2].goodsId)

    frameSignal:Fire()
    assert.is_false(leaderArrow.Visible)

    stateSignal:Fire({
      kind = "respawn_state",
      serverTime = 11.0,
      visible = false,
      state = Config.PLAYER_STATE.ALIVE,
      respawnRemain = 0.0,
      respawnTotal = 0.0,
      displaySeconds = 0,
    })
    assert.is_false(byName.mask_respawn.Visible)
    assert.is_true(byName.panel_combatHud.Visible)

    serverTime = 11.0
    renderer.views.respawn.ctx.onBuyShopItem(Config.GOODS_ID.COIN_RESPAWN)
    assert.are.equal(0, #tips)
    assert.is_true(byName.panel_whiteTip.Visible)
    assert.are.equal("当前状态不可购买", byName.label_whiteTip.Text)

    stateSignal:Fire({
      kind = "hud_stats",
      serverTime = 11.1,
      state = Config.PLAYER_STATE.ALIVE,
      bladeLevel = Config.BASE_LEVEL,
      bladeCount = Config.BASE_BLADE_COUNT,
      health = Config.BASE_MAX_HEALTH,
      maxHealth = Config.BASE_MAX_HEALTH,
      permStats = { lv = Config.MAX_PERM_STEPS, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 },
      permRespawnCharmCount = 0,
      caps = {},
    })
    byName.btn_statsToggle.OnClicked:Fire(localPlayer)
    assert.is_true(byName.panel_statsGrid.Visible)
    local panelStatHpInner = byName.panel_stat_hp_inner
    local rowStatHp = byName.btn_statRow_hp
    local plusStatHp = byName.btn_statPlus_hp
    local UiStyle = require("client.ui_kit.api").UiStyle
    assert.is_true(rowStatHp.TouchEnabled)
    assert.is_true(plusStatHp.TouchEnabled)
    rowStatHp.OnTouchBegan:Fire(localPlayer)
    assert.are.equal(UiStyle.STYLE.ICE_CARD_PRESS_COLOR.r, panelStatHpInner.Color.r)
    rowStatHp.OnTouchEnded:Fire(localPlayer)
    assert.are.equal(UiStyle.STYLE.ICE_CARD_BG_COLOR.r, panelStatHpInner.Color.r)
    rowStatHp.OnClicked:Fire(localPlayer)
    assert.are.equal(2, #purchasePanels)
    assert.is_false(byName.panel_statDetail.Visible)
    plusStatHp.OnClicked:Fire(localPlayer)
    assert.is_true(byName.panel_statDetail.Visible)
    assert.are.equal(2, #purchasePanels)
    byName.btn_statDetailConfirm.OnClicked:Fire(localPlayer)
    assert.are.equal(3, #purchasePanels)
    assert.are.equal(Config.GOODS_ID.PERM_HP, purchasePanels[3].goodsId)
    byName.btn_statDetailCancel.OnClicked:Fire(localPlayer)

    assert.are.equal("MAX", byName.label_statPlus_lv.Text)
    byName.btn_statPlus_lv.OnClicked:Fire(localPlayer)
    assert.are.equal(3, #purchasePanels)
    assert.is_false(byName.panel_statDetail.Visible)
    byName.btn_statsToggle.OnClicked:Fire(localPlayer)
    assert.is_false(byName.panel_statsGrid.Visible)

    serverTime = 14.1
    frameSignal:Fire()
    assert.is_true(byName.panel_whiteTip.Visible, "白字提示须停留超过 3 秒")
    serverTime = 14.25
    frameSignal:Fire()
    assert.is_false(byName.panel_whiteTip.Visible, "白字提示超过 3.2 秒后自动隐藏")

    frameSignal:Fire()
    assert.is_true(leaderArrow.Visible)
    assert.is_near(1.0, leaderArrow.Opacity, 1e-6)
    assert.is_table(leaderArrow.Position)
    assert.is_true(leaderArrow.Position.x > 1280)

    viewportMode = "error"
    frameSignal:Fire()
    assert.is_true(leaderArrow.Visible)
    assert.is_true(leaderArrow.Position.x <= 1280)

    leaderChar.pos = { x = 10.0, y = 2.0, z = 0.0 }
    frameSignal:Fire()
    assert.is_false(leaderArrow.Visible)
    assert.is_near(0.0, leaderArrow.Opacity, 1e-6)

    stateSignal:Fire(Protocol.build_room_leaderboards_payload({
      leader = { userId = "leader_1", name = "KingEggy", kills = 7 },
      killBoard = { { rank = 1, userId = "leader_1", name = "KingEggy", score = 7 } },
    }))
    assert.matches("KingEggy", byName.label_miniRow_1.Text)
    assert.is_nil(byName.label_miniRow_1.Text:find("👑", 1, true))
    assert.is_false(byName.panel_statsGrid.Visible)
    assert.are.equal("属性面板 ▼", byName.btn_statsToggle_label.Text)
    assert.is_false(byName.badge_fxBannerTag.Visible)
    assert.are.equal("E", byName.label_heldKey.Text)
    ClientInit.Destroy()
  end)

  it("localUserId==nil 或 PushFxEvent(ev, nil, t) 收到敌方 control_applied(slow) 绝不误弹减速提示，且按 affected 区分命中人数", function()
    local UiHudView = require("client.hud.api").UiHudView

    local HudTestHelpers = require("tests.support.hud_test_helpers")
    local nilTips = {}
    local hudNil = HudController.new({
      localUserId = nil,
      on_fx_batch = HudTestHelpers.make_fx_tip_batch(nilTips),
    })
    hudNil:on_fx_message({
      events = {
        { type = "control_applied", controlKind = "slow", casterId = "p1", targetId = "enemy_1", duration = 10.0 },
        { type = "held_item_used", casterId = "p1", itemId = "Snowball", affected = { "enemy_1" } },
      },
    })
    assert.are.equal(0, #nilTips)

    local casterTips = {}
    local hudCaster = HudController.new({
      localUserId = 1001,
      on_fx_batch = HudTestHelpers.make_fx_tip_batch(casterTips),
    })
    hudCaster:on_fx_message({
      events = {
        { type = "held_item_used", casterId = "1001", itemId = "Snowball", affected = {} },
        { type = "held_item_used", casterId = "1001", itemId = "Snowball", affected = { "e1", "e2" } },
        { type = "control_applied", controlKind = "slow", casterId = "1001", targetId = "e1", duration = 10.0 },
      },
    })
    assert.are.equal(2, #casterTips)
    assert.matches("无有效目标", casterTips[1].msg)
    assert.matches("命中 2 名敌人", casterTips[2].msg)

    local function make_ui_view(initLocalId)
      local viewTips = {}
      local world = {
        CreateUnit = function(_, unitType, props)
          local u = { unitType = unitType, Visible = true }
          for k, v in pairs(props or {}) do u[k] = v end
          return u
        end,
      }
      local view = UiHudView.new()
      view:Init({
        world = world,
        rootNode = { Name = "Root" },
        sw = 1280,
        sh = 720,
        localUserId = initLocalId,
        showTipsFn = function(msg, dur) viewTips[#viewTips + 1] = { msg = msg, dur = dur } end,
      })
      return view, viewTips
    end

    local viewNil, tipsNil = make_ui_view(nil)
    viewNil:PushFxEvent({
      type = "control_applied",
      controlKind = "slow",
      casterId = "caster",
      targetId = "enemy_1",
      duration = 10.0,
    }, nil, 10.0)
    assert.are.equal(0, #tipsNil)
    viewNil:Destroy()

    local viewCaster, tipsCaster = make_ui_view("caster")
    viewCaster:PushFxEvent({
      type = "held_item_used",
      casterId = "caster",
      itemId = "Snowball",
      affected = {},
    }, nil, 10.0)
    viewCaster:PushFxEvent({
      type = "control_applied",
      controlKind = "slow",
      casterId = "caster",
      targetId = "enemy_1",
      duration = 10.0,
    }, nil, 10.1)
    assert.are.equal(1, #tipsCaster)
    assert.matches("无有效目标", tipsCaster[1].msg)

    viewCaster:PushFxEvent({
      type = "control_applied",
      controlKind = "slow",
      casterId = "enemy_1",
      targetId = "caster",
      duration = 10.0,
    }, nil, 12.0)
    assert.are.equal(2, #tipsCaster)
    assert.matches("被冰雪球减速", tipsCaster[2].msg)
    viewCaster:Destroy()
  end)

  it("SessionUiTips 单一提示真源统一承接战斗特效、掉落物拾取、破冰与四条禁用拦截文案", function()
    local msg, dur, high, tag, prio = SessionUiTips.format_fx_tip({ type = "blade_reforge", userId = "p1" }, "p1")
    assert.are.equal("重铸完成：获得 1 把满耐久刀", msg)
    assert.are.equal(SessionUiTips.DURATION_BANNER, dur)
    assert.is_true(dur > 3.0)
    assert.is_true(high)
    assert.are.equal("重铸", tag)
    assert.are.equal(10, prio)

    msg, dur, high, tag, prio = SessionUiTips.format_fx_tip({ type = "leader_bounty", killerId = "p1", rewardId = "blade_speed" }, "p1")
    assert.are.equal("击杀榜首悬赏！满血满刀 + 转速+15°/s", msg)
    assert.are.equal(SessionUiTips.DURATION_BANNER, dur)
    assert.is_true(dur > 3.0)
    assert.is_true(high)
    assert.are.equal("悬赏", tag)
    assert.are.equal(10, prio)

    msg = SessionUiTips.format_fx_tip({ type = "leader_bounty", killerId = "p1", overflow = true }, "p1")
    assert.are.equal("击杀榜首悬赏！已满血满刀（属性已满回复）", msg)

    msg = SessionUiTips.format_fx_tip({ type = "player_kill", killerId = "p1", victimId = "e1" }, "p1")
    assert.is_nil(msg)

    msg, dur, high, tag = SessionUiTips.format_fx_tip({ type = "player_kill", killerId = "p1", victimId = "e1", isMutualKill = true }, "p1")
    assert.are.equal("同归于尽！击杀对手", msg)
    assert.are.equal(SessionUiTips.DURATION_BANNER, dur)
    assert.is_true(high)
    assert.are.equal("击杀", tag)

    msg = SessionUiTips.format_fx_tip({ type = "player_kill", killerId = "p1", victimId = "e1", multiKillCount = 3 }, "p1")
    assert.is_nil(msg)

    msg = SessionUiTips.format_fx_tip({ type = "player_kill", killerId = "p1", victimId = "e1", suppressMultiKillPresentation = true }, "p1")
    assert.is_nil(msg)

    msg, dur, high, tag = SessionUiTips.format_fx_tip({ type = "player_kill", killerId = "e1", victimId = "p1" }, "p1")
    assert.are.equal("已阵亡！", msg)
    assert.are.equal(SessionUiTips.DURATION_BANNER, dur)
    assert.is_true(high)
    assert.are.equal("阵亡", tag)

    msg = SessionUiTips.format_fx_tip({ type = "player_kill", killerId = "e1", victimId = "p1", isMutualKill = true }, "p1")
    assert.are.equal("同归于尽！已阵亡", msg)

    msg, dur, high, tag, prio = SessionUiTips.format_fx_tip({ type = "red_name_enter", nickname = "Ace" }, "p1")
    assert.are.equal("红名降临：Ace 达成5连杀！", msg)
    assert.are.equal(SessionUiTips.DURATION_BANNER, dur)
    assert.is_true(dur > 3.0)
    assert.is_true(high)
    assert.are.equal("红名", tag)
    assert.are.equal(100, prio)

    msg, dur, high, tag, prio = SessionUiTips.format_fx_tip({
      type = "red_name_shutdown",
      killerName = "Hunter",
      victimName = "Ace",
    }, "p1")
    assert.are.equal("Hunter终结了红名玩家：Ace，特此嘉奖", msg)
    assert.are.equal(SessionUiTips.DURATION_BANNER, dur)
    assert.is_true(dur > 3.0)
    assert.is_true(high)
    assert.are.equal("终结", tag)
    assert.are.equal(110, prio)

    msg, dur, high, tag = SessionUiTips.format_fx_tip({ type = "keep_respawn_restored", userId = "p1" }, "p1")
    assert.are.equal("保级复活成功：已恢复局内成长与满血满刀", msg)
    assert.are.equal(SessionUiTips.DURATION_BANNER, dur)
    assert.is_true(dur > 3.0)
    assert.is_true(high)
    assert.are.equal("保级", tag)

    msg, dur, high, tag = SessionUiTips.format_fx_tip({ type = "control_applied", targetId = "p1", controlKind = "stun" }, "p1")
    assert.are.equal("被震撼弹眩晕", msg)
    assert.are.equal(SessionUiTips.DURATION_BANNER, dur)
    assert.is_true(dur > 3.0)
    assert.is_true(high)
    assert.are.equal("眩晕", tag)

    msg, dur, high, tag = SessionUiTips.format_fx_tip({ type = "control_applied", targetId = "p1", controlKind = "slow" }, "p1")
    assert.are.equal("被冰雪球减速", msg)
    assert.are.equal(SessionUiTips.DURATION_NORMAL, dur)
    assert.is_true(dur > 3.0)
    assert.is_false(high)
    assert.is_nil(tag)

    msg, dur, high = SessionUiTips.format_fx_tip({ type = "blade_break", ownerId = "p1", remainingBlades = 0 }, "p1")
    assert.are.equal("刀阵全部碎裂，2秒后自动恢复1把刀（拾取强化/道具立即补1把）", msg)
    assert.are.equal(SessionUiTips.DURATION_NORMAL, dur)
    assert.is_true(dur > 3.0)
    assert.is_false(high)

    msg, dur = SessionUiTips.format_fx_tip({ type = "blade_break", ownerId = "p1", remainingBlades = 3 }, "p1")
    assert.are.equal("碎刀，剩余 3 把", msg)
    assert.are.equal(SessionUiTips.DURATION_NORMAL, dur)
    assert.is_true(dur > 3.0)

    msg, dur = SessionUiTips.format_fx_tip({ type = "player_respawn", userId = "p1", mode = Config.RESPAWN_MODE.KEEP }, "p1")
    assert.are.equal("保级复活：已保留局内成长并恢复满血满刀！", msg)
    assert.are.equal(SessionUiTips.DURATION_NORMAL, dur)
    assert.is_true(dur > 3.0)

    msg = SessionUiTips.format_fx_tip({ type = "player_respawn", userId = "p1", mode = Config.RESPAWN_MODE.COIN }, "p1")
    assert.are.equal("立即复活：已重返战场（5秒保护）！", msg)

    msg = SessionUiTips.format_fx_tip({ type = "player_respawn", userId = "p1", mode = Config.RESPAWN_MODE.FREE }, "p1")
    assert.are.equal("免费复活：已重返战场（5秒保护）！", msg)

    msg, dur = SessionUiTips.format_fx_tip({
      type = "perm_item_purchased",
      userId = "p1",
      category = "respawn_charm",
      newValue = 3,
    }, "p1")
    assert.are.equal("购买减时卡成功（3/12），倒计时缩短 5s", msg)
    assert.are.equal(SessionUiTips.DURATION_NORMAL, dur)
    assert.is_true(dur > 3.0)

    msg, dur = SessionUiTips.format_fx_tip({
      type = "perm_item_purchased",
      userId = "p1",
      label = "永久刀攻",
      newValue = 2,
    }, "p1")
    assert.are.equal("购买成功：永久刀攻（2/20）", msg)
    assert.are.equal(SessionUiTips.DURATION_NORMAL, dur)
    assert.is_true(dur > 3.0)

    msg, dur = SessionUiTips.format_fx_tip({ type = "held_item_used", casterId = "p1", itemId = Config.HELD_ITEM.FLASHBANG, affected = { "e1" } }, "p1")
    assert.are.equal("释放震撼弹：命中 1 名敌人（眩晕 3s）", msg)
    assert.is_true(dur > 3.0)

    msg, dur = SessionUiTips.format_fx_tip({ type = "held_item_used", casterId = "p1", itemId = Config.HELD_ITEM.TELEPORT }, "p1")
    assert.are.equal("使用传送符：向前方瞬移", msg)
    assert.is_true(dur > 3.0)

    msg, dur = SessionUiTips.format_fx_tip({ type = "held_item_used", casterId = "p1", itemId = Config.HELD_ITEM.SPEED_BOOST }, "p1")
    assert.are.equal("使用加速符：移速 ×2 持续 10s", msg)
    assert.is_true(dur > 3.0)

    msg, dur = SessionUiTips.format_fx_tip({ type = "held_item_used", casterId = "p1", itemId = Config.HELD_ITEM.INVULNERABLE_SHIELD }, "p1")
    assert.are.equal("使用无敌盾：自身无敌 10s", msg)
    assert.is_true(dur > 3.0)

    msg = SessionUiTips.format_fx_tip({
      type = "loot_drop_pickup",
      userId = "p1",
      rewardKind = "held",
      rewardId = Config.HELD_ITEM.SPEED_BOOST,
      replacedHeldItem = Config.HELD_ITEM.INVULNERABLE_SHIELD,
    }, "p1")
    assert.are.equal("拾取道具：加速符（替换无敌盾）", msg)

    local fallbackMsg, fallbackDur = SessionUiTips.format_fx_tip(nil, "p1")
    assert.is_nil(fallbackMsg)
    assert.is_true(fallbackDur > 3.0)

    msg = SessionUiTips.format_fx_tip({ type = "player_hit", victimId = "p1", damage = 14 }, "p1")
    assert.is_nil(msg)

    assert.are.equal("拾取强化：刀数+1", SessionUiTips.format_loot_pickup_tip({ rewardKind = "upgrade", rewardId = "blade_count" }))
    assert.are.equal("拾取道具：冰雪球", SessionUiTips.format_loot_pickup_tip({ rewardKind = "held", rewardId = "Snowball" }))
    assert.are.equal("拾取道具：震撼弹（替换冰雪球）", SessionUiTips.format_loot_pickup_tip({ rewardKind = "held", rewardId = "Flashbang", replacedHeldItem = "Snowball" }))
    assert.are.equal("属性已满：修复 1 把刀 + 回复 30 生命", SessionUiTips.format_loot_pickup_tip({ overflow = true, healAmount = 30 }))

    local deadMsg, deadDur = SessionUiTips.format_disabled_action_tip("dead")
    assert.are.equal("阵亡状态无法使用道具", deadMsg)
    assert.are.equal(SessionUiTips.DURATION_NORMAL, deadDur)
    assert.is_true(deadDur > 3.0)

    local stunMsg, stunDur = SessionUiTips.format_disabled_action_tip("stunned")
    assert.are.equal("眩晕中无法释放道具", stunMsg)
    assert.are.equal(SessionUiTips.DURATION_NORMAL, stunDur)
    assert.is_true(stunDur > 3.0)

    local capMsg, capDur = SessionUiTips.format_disabled_action_tip("capped")
    assert.are.equal("已达购买上限，无法重复购买", capMsg)
    assert.are.equal(SessionUiTips.DURATION_NORMAL, capDur)
    assert.is_true(capDur > 3.0)

    local disMsg, disDur = SessionUiTips.format_disabled_action_tip("disabled")
    assert.are.equal("当前状态不可购买", disMsg)
    assert.are.equal(SessionUiTips.DURATION_NORMAL, disDur)
    assert.is_true(disDur > 3.0)

    assert.is_nil(SessionUiTips.format_disabled_action_tip("unknown_reason"))
  end)

  it("深 Session UI 响应式 Store：唯一持有本局状态/实时倒计时/0.1s 节流/刀数掩码/互斥抑制只读 Signals 与命令分发", function()
    local hudStatsEvents = {}
    local maskEvents = {}
    local timerEvents = {}
    local uidEvents = {}
    local respawnEvents = {}
    local suppressedEvents = {}
    local fxEvents = {}
    local commands = {}

    local hud = HudController.new({
      localUserId = nil,
      on_fx_batch = function(events, localId, now)
        for i = 1, #events do
          fxEvents[#fxEvents + 1] = { ev = events[i], localId = localId, now = now }
        end
      end,
      on_command = function(cmd)
        commands[#commands + 1] = cmd
      end,
    })
    local sig = hud.signals
    assert.is_nil(sig.hudStats.set, "只读 Signal 不得暴露 set 写接口")
    sig.hudStats:subscribe(function(v) hudStatsEvents[#hudStatsEvents + 1] = v end)
    sig.bladeMask:subscribe(function(v) maskEvents[#maskEvents + 1] = v end)
    sig.hudTimersTick:subscribe(function(v) timerEvents[#timerEvents + 1] = v end)
    sig.localUserId:subscribe(function(v) uidEvents[#uidEvents + 1] = v end)
    sig.respawnState:subscribe(function(v) respawnEvents[#respawnEvents + 1] = v end)
    sig.combatHudSuppressed:subscribe(function(v) suppressedEvents[#suppressedEvents + 1] = v end)

    hud:on_state_message({
      kind = "hud_stats",
      state = Config.PLAYER_STATE.ALIVE,
      bladeLevel = 4,
      bladeCount = 5,
      aliveBladeCount = 5,
      health = 100,
      maxHealth = 120,
      invulnerableRemain = 0.0,
      stunRemain = 0.0,
      slowRemain = 0.0,
      reforgeRemain = 0.0,
      heldItem = Config.HELD_ITEM.SNOWBALL,
      canUseHeldItem = true,
      caps = {},
    }, { [Config.ATTRS.MASK] = 31 }, 100.0)

    assert.are.equal(1, #hudStatsEvents)
    assert.are.equal(1, #maskEvents)
    assert.are.equal(0, #timerEvents)
    assert.are.equal(31, sig.bladeMask:now())
    assert.is_false(sig.combatHudSuppressed:now())

    local liveAttrs = {
      [Config.ATTRS.MASK] = 31,
      [Config.ATTRS.INVULNERABLE_END] = 104.5,
      [Config.ATTRS.STUN_END] = 102.0,
      [Config.ATTRS.SLOW_END] = 106.0,
      [Config.ATTRS.REFORGE_END] = 0.0,
    }
    hud:step_frame(100.0, nil, liveAttrs, "p1")
    assert.are.equal(1, #uidEvents)
    assert.are.equal("p1", sig.localUserId:now())
    assert.are.equal(1, #timerEvents)
    assert.are.equal(1, #hudStatsEvents)
    assert.is_near(4.5, sig.hudStats:now().invulnerableRemain, 1e-6)
    assert.is_near(2.0, sig.hudStats:now().stunRemain, 1e-6)
    assert.is_true(sig.hudStats:now().isStunned)
    assert.is_false(sig.hudStats:now().canUseHeldItem)

    hud:step_frame(100.02, 0.02, liveAttrs, "p1")
    assert.are.equal(1, #timerEvents)
    assert.is_near(4.48, sig.hudStats:now().invulnerableRemain, 1e-6)
    assert.is_near(1.98, sig.hudStats:now().stunRemain, 1e-6)

    hud:step_frame(100.12, 0.10, liveAttrs, "p1")
    assert.are.equal(2, #timerEvents)
    assert.are.equal(1, #hudStatsEvents)

    liveAttrs[Config.ATTRS.MASK] = 21
    hud:step_frame(100.13, 0.01, liveAttrs, "p1")
    assert.are.equal(2, #maskEvents)
    assert.are.equal(21, sig.bladeMask:now())
    assert.are.equal(2, #timerEvents)

    local okStun, reasonStun = hud:request_use_held_item()
    assert.is_false(okStun)
    assert.are.equal("stunned", reasonStun)
    assert.are.equal(1, #commands)
    assert.are.equal("show_action_tip", commands[1].kind)
    assert.are.equal("眩晕中无法释放道具", commands[1].msg)

    hud:step_frame(102.5, 2.37, liveAttrs, "p1")
    assert.is_false(sig.hudStats:now().isStunned)
    local okCast = hud:request_use_held_item({ x = 1, z = 0 })
    assert.is_true(okCast)
    assert.are.equal(2, #commands)
    assert.are.equal("send_intent", commands[2].kind)
    assert.are.equal(Config.INTENT_KIND.USE_HELD_ITEM, commands[2].payload.kind)

    assert.is_false(hud:is_combat_hud_suppressed())
    assert.is_false(sig.combatHudSuppressed:now())
    hud:set_leaderboard_open(true)
    assert.is_true(hud:is_combat_hud_suppressed())
    assert.is_true(sig.combatHudSuppressed:now())
    assert.are.equal(1, #suppressedEvents)
    assert.is_true(suppressedEvents[1])

    hud:set_leaderboard_open(false)
    assert.is_false(hud:is_combat_hud_suppressed())
    assert.is_false(sig.combatHudSuppressed:now())
    assert.are.equal(2, #suppressedEvents)
    assert.is_false(suppressedEvents[2])

    hud:on_state_message({
      kind = "respawn_state",
      serverTime = 103.0,
      visible = true,
      state = Config.PLAYER_STATE.DEAD,
      respawnRemain = 8.0,
      respawnTotal = 8.0,
      displaySeconds = 8,
    })
    assert.is_true(hud:is_combat_hud_suppressed())
    assert.is_true(sig.combatHudSuppressed:now())
    assert.are.equal(1, #respawnEvents)
    assert.are.equal(3, #suppressedEvents)
    assert.is_true(suppressedEvents[3])

    local suppressedCountBeforeBoard = #suppressedEvents
    hud:set_leaderboard_open(true)
    hud:set_leaderboard_open(false)
    assert.are.equal(suppressedCountBeforeBoard, #suppressedEvents)
    assert.is_true(hud:is_combat_hud_suppressed())

    local okBuy = hud:request_paid_respawn(Config.RESPAWN_MODE.COIN)
    assert.is_true(okBuy)
    assert.are.equal("send_intent", commands[3].kind)
    assert.are.equal(Config.INTENT_KIND.PAUSE_RESPAWN_TIMER, commands[3].payload.kind)
    assert.are.equal("prompt_goods", commands[4].kind)
    assert.are.equal(Config.GOODS_ID.COIN_RESPAWN, commands[4].goodsId)

    hud:cancel_paid_respawn()
    assert.are.equal("send_intent", commands[5].kind)
    assert.are.equal(Config.INTENT_KIND.CANCEL_RESPAWN_PAUSE, commands[5].payload.kind)

    hud:on_fx_message({
      events = { { type = "blade_break", ownerId = "p1", remainingBlades = 2 } },
    }, 105.0)
    assert.are.equal(1, #fxEvents)
    assert.are.equal("p1", fxEvents[1].localId)
    assert.are.equal(105.0, fxEvents[1].now)
    hud:destroy()
  end)

  it("支付暂停期间购买非复活商城商品不得提前取消暂停，再拉起立即复活也不重复叠加暂停", function()
    local commands = {}
    local hud = HudController.new({
      localUserId = "p1",
      on_command = function(cmd)
        commands[#commands + 1] = cmd
      end,
    })

    hud:on_state_message({
      kind = "respawn_state",
      serverTime = 100.0,
      visible = true,
      state = Config.PLAYER_STATE.DEAD,
      respawnRemain = 10.0,
      respawnTotal = 16.0,
      displaySeconds = 10,
      isPaused = true,
      pauseRemain = 12.0,
      permStats = { lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 },
      permRespawnCharmCount = 0,
    })

    assert.is_true(hud:request_buy_shop_item(Config.GOODS_ID.KEEP_RESPAWN))
    assert.are.equal(2, #commands)
    assert.are.equal("send_intent", commands[1].kind)
    assert.is_true(commands[1].payload.kind == Config.INTENT_KIND.PAUSE_RESPAWN_TIMER
      or commands[1].payload.kind == Config.INTENT_KIND.SYNC_SHOP_HOLDS)
    assert.are.equal(Config.GOODS_ID.KEEP_RESPAWN, commands[1].payload.goodsId or commands[1].payload.paymentGoodsId)
    assert.are.equal("prompt_goods", commands[2].kind)
    assert.are.equal(Config.GOODS_ID.KEEP_RESPAWN, commands[2].goodsId)

    assert.is_true(hud:request_buy_shop_item(Config.GOODS_ID.PERM_LV))
    local pauseCount, cancelCount = 0, 0
    for _, cmd in ipairs(commands) do
      if cmd.kind == "send_intent" and cmd.payload.kind == Config.INTENT_KIND.PAUSE_RESPAWN_TIMER then
        pauseCount = pauseCount + 1
      elseif cmd.kind == "send_intent" and cmd.payload.kind == Config.INTENT_KIND.CANCEL_RESPAWN_PAUSE then
        cancelCount = cancelCount + 1
      end
    end
    assert.are.equal(0, pauseCount, "已处于服务端支付暂停时不叠加 PAUSE")
    assert.are.equal(0, cancelCount, "支付暂停期间买非复活商品不提前取消暂停")
    assert.are.equal("prompt_goods", commands[#commands].kind)
    assert.are.equal(Config.GOODS_ID.PERM_LV, commands[#commands].goodsId)

    hud:destroy()
  end)

  it("step_frame 实时倒计时跨 0.1s 刻度时递增 hudTimersTick 信号，刀数掩码变化仅通知 bladeMask 信号", function()
    local timerCalls = {}
    local hudCalls = {}
    local maskCalls = {}

    local hud = HudController.new({ localUserId = "p1" })
    hud.signals.hudStats:subscribe(function(stats)
      hudCalls[#hudCalls + 1] = stats
    end)
    hud.signals.hudTimersTick:subscribe(function()
      local stats = hud.signals.hudStats:now()
      timerCalls[#timerCalls + 1] = {
        invulnerableRemain = stats.invulnerableRemain,
        stunRemain = stats.stunRemain,
        reforgeRemain = stats.reforgeRemain,
      }
    end)
    hud.signals.bladeMask:subscribe(function(mask)
      maskCalls[#maskCalls + 1] = mask
    end)

    hud:on_state_message({
      kind = "hud_stats",
      state = Config.PLAYER_STATE.ALIVE,
      bladeLevel = 2,
      bladeCount = 4,
      aliveBladeCount = 4,
      health = 100,
      maxHealth = 100,
      invulnerableRemain = 3.0,
      stunRemain = 0.0,
      slowRemain = 0.0,
      reforgeRemain = 0.0,
      heldItem = "",
      canUseHeldItem = false,
      caps = {},
    }, { [Config.ATTRS.MASK] = 15 }, 100.0)

    assert.are.equal(1, #hudCalls)
    assert.are.equal(0, #timerCalls)
    assert.are.equal(1, #maskCalls)

    local liveAttrs = {
      [Config.ATTRS.MASK] = 15,
      [Config.ATTRS.INVULNERABLE_END] = 103.0,
      [Config.ATTRS.STUN_END] = 0.0,
      [Config.ATTRS.SLOW_END] = 0.0,
      [Config.ATTRS.REFORGE_END] = 0.0,
    }

    hud:step_frame(100.02, 0.02, liveAttrs, "p1")
    assert.are.equal(0, #timerCalls)

    hud:step_frame(100.12, 0.10, liveAttrs, "p1")
    assert.are.equal(1, #timerCalls)
    assert.is_near(2.88, timerCalls[1].invulnerableRemain, 1e-6)
    assert.are.equal(1, #hudCalls)

    liveAttrs[Config.ATTRS.MASK] = 7
    hud:step_frame(100.13, 0.01, liveAttrs, "p1")
    assert.are.equal(1, #timerCalls)
    assert.are.equal(2, #maskCalls)
    assert.are.equal(7, maskCalls[#maskCalls])
    assert.are.equal(1, #hudCalls)
    hud:destroy()
  end)

  it("HudController 独立同步与平滑推进保护倒计时（实时 B_ProtectedEnd 与离线 step），不与无敌混淆", function()
    local timerCalls = {}
    local hud = HudController.new({ localUserId = "p1" })
    hud.signals.hudTimersTick:subscribe(function()
      local stats = hud.signals.hudStats:now()
      timerCalls[#timerCalls + 1] = {
        invulnerableRemain = stats.invulnerableRemain,
        protectedRemain = stats.protectedRemain,
        isInvulnerable = stats.isInvulnerable,
        isProtected = stats.isProtected,
      }
    end)

    hud:on_state_message({
      kind = "hud_stats",
      state = Config.PLAYER_STATE.ALIVE,
      bladeLevel = 1,
      bladeCount = 2,
      aliveBladeCount = 2,
      health = 100,
      maxHealth = 100,
      invulnerableRemain = 0.0,
      protectedRemain = 5.0,
      isInvulnerable = false,
      isProtected = true,
      stunRemain = 0.0,
      slowRemain = 0.0,
      reforgeRemain = 0.0,
      heldItem = "",
      canUseHeldItem = false,
      caps = {},
    }, { [Config.ATTRS.MASK] = 3 }, 100.0)

    local status = hud.signals.hudStats:now()
    assert.is_false(status.isInvulnerable)
    assert.is_true(status.isProtected)

    local liveAttrs = {
      [Config.ATTRS.MASK] = 3,
      [Config.ATTRS.INVULNERABLE_END] = 0.0,
      [Config.ATTRS.PROTECTED_END] = 105.0,
      [Config.ATTRS.STUN_END] = 0.0,
      [Config.ATTRS.SLOW_END] = 0.0,
      [Config.ATTRS.REFORGE_END] = 0.0,
    }

    hud:step_frame(100.02, 0.02, liveAttrs, "p1")
    assert.are.equal(0, #timerCalls)

    hud:step_frame(100.12, 0.10, liveAttrs, "p1")
    assert.are.equal(1, #timerCalls)
    assert.is_near(4.88, timerCalls[1].protectedRemain, 1e-6)
    assert.is_true(timerCalls[1].isProtected)
    assert.is_near(0.0, timerCalls[1].invulnerableRemain, 1e-6)
    assert.is_false(timerCalls[1].isInvulnerable)

    hud:step_frame(105.0, 4.88, liveAttrs, "p1")
    local endStats = hud.signals.hudStats:now()
    assert.is_near(0.0, endStats.protectedRemain, 1e-6)
    assert.is_false(endStats.isProtected)
    assert.is_false(endStats.isInvulnerable)

    local offlineTimers = 0
    local offlineHud = HudController.new({ localUserId = "p2" })
    offlineHud.signals.hudTimersTick:subscribe(function()
      offlineTimers = offlineTimers + 1
    end)
    offlineHud:on_state_message({
      kind = "hud_stats",
      state = Config.PLAYER_STATE.ALIVE,
      invulnerableRemain = 0.0,
      protectedRemain = 0.5,
      isInvulnerable = false,
      isProtected = true,
      stunRemain = 0.0,
      slowRemain = 0.0,
      reforgeRemain = 0.0,
    })
    offlineHud:step(0.15)
    assert.are.equal(1, offlineTimers)
    local offlineStats1 = offlineHud.signals.hudStats:now()
    assert.is_near(0.35, offlineStats1.protectedRemain, 1e-6)
    assert.is_true(offlineStats1.isProtected)
    assert.is_false(offlineStats1.isInvulnerable)

    offlineHud:step(0.40)
    assert.are.equal(2, offlineTimers)
    local offlineStats2 = offlineHud.signals.hudStats:now()
    assert.is_near(0.0, offlineStats2.protectedRemain, 1e-6)
    assert.is_false(offlineStats2.isProtected)
    hud:destroy()
    offlineHud:destroy()
  end)

  it("HudController 转发 respawn_state 中的 preDeathStats 不可变阵亡前快照", function()
    local hud = HudController.new({ localUserId = "p1" })
    local preDeath = {
      deathId = "p1#3",
      bladeCount = 7,
      bladeLevel = 5,
    }
    hud:on_state_message({
      kind = "respawn_state",
      visible = true,
      state = Config.PLAYER_STATE.DEAD,
      respawnRemain = 12.0,
      respawnTotal = 20.0,
      permStats = { lv = 2, cnt = 2, spd = 2, len = 1, move = 0, hp = 0 },
      preDeathStats = preDeath,
    })
    local rs = hud.signals.respawnState:now()
    assert.is_table(rs.preDeathStats)
    assert.are.equal("p1#3", rs.preDeathStats.deathId)
    assert.are.equal(7, rs.preDeathStats.bladeCount)
    assert.are.equal(5, rs.preDeathStats.bladeLevel)
  end)

  it("HudController 实时同步 SPEED_BOOST_END 并维护 speedBoostRemain 与 isSpeedBoosted", function()
    local hud = HudController.new({ localUserId = "p1" })
    hud:on_state_message({
      kind = "hud_stats",
      state = Config.PLAYER_STATE.ALIVE,
      speedBoostRemain = 0.0,
      isSpeedBoosted = false,
    })

    hud:step_frame(10.0, 0.05, {
      [Config.ATTRS.SPEED_BOOST_END] = 14.5,
    })
    local boostStats1 = hud.signals.hudStats:now()
    assert.is_near(4.5, boostStats1.speedBoostRemain, 1e-6)
    assert.is_true(boostStats1.isSpeedBoosted)

    hud:step_frame(15.0, 0.05, {
      [Config.ATTRS.SPEED_BOOST_END] = 14.5,
    })
    local boostStats2 = hud.signals.hudStats:now()
    assert.is_near(0.0, boostStats2.speedBoostRemain, 1e-6)
    assert.is_false(boostStats2.isSpeedBoosted)
  end)

  it("HudController 只读信号覆盖 ADR-0002 五类状态与复活态商城数据，命令消费同一份真源", function()
    local prompted = {}
    local hud = HudController.new({
      localUserId = "p1",
      on_command = function(cmd)
        if cmd.kind == "prompt_goods" then
          prompted[#prompted + 1] = cmd.goodsId
        end
      end,
    })
    local sig = hud.signals
    assert.are.equal("p1", sig.localUserId:now())
    assert.is_false(sig.leaderboardOpen:now())
    assert.is_false(sig.combatHudSuppressed:now())
    assert.is_nil(sig.hudStats:now())
    assert.is_nil(sig.respawnState:now())

    local function find_item(items, goodsId)
      for _, item in ipairs(items) do
        if item.goodsId == goodsId then
          return item
        end
      end
      return nil
    end

    hud:on_state_message({
      kind = "hud_stats",
      state = Config.PLAYER_STATE.ALIVE,
      bladeLevel = 2,
      bladeCount = 3,
      aliveBladeCount = 3,
      health = 100,
      maxHealth = 100,
      invulnerableRemain = 4.0,
      protectedRemain = 0.0,
      isInvulnerable = true,
      isProtected = false,
      isStunned = false,
      stunRemain = 0.0,
      slowRemain = 2.0,
      isSlowed = true,
      speedBoostRemain = 3.0,
      isSpeedBoosted = true,
      heldItem = Config.HELD_ITEM.TELEPORT,
      canUseHeldItem = true,
      permStats = { lv = Config.MAX_PERM_STEPS, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 },
      permRespawnCharmCount = 0,
      caps = {},
    }, { [Config.ATTRS.MASK] = 7 }, 50.0)

    local live = sig.hudStats:now()
    assert.are.equal(Config.PLAYER_STATE.ALIVE, live.state)
    assert.are.equal(7, sig.bladeMask:now())

    assert.is_true(live.isInvulnerable)
    assert.is_false(live.isProtected)
    assert.is_false(live.isStunned)
    assert.is_true(live.isSlowed)
    assert.is_true(live.isSpeedBoosted)
    assert.are.equal(Config.HELD_ITEM.TELEPORT, live.heldItem)
    assert.is_true(live.canUseHeldItem)

    local okLv, reasonLv = hud:request_buy_shop_item(Config.GOODS_ID.PERM_LV)
    assert.is_false(okLv)
    assert.are.equal("capped", reasonLv)
    assert.is_true(hud:request_buy_shop_item(Config.GOODS_ID.PERM_CNT))
    assert.are.equal(Config.GOODS_ID.PERM_CNT, prompted[1])
    local okCoin, reasonCoin = hud:request_buy_shop_item(Config.GOODS_ID.COIN_RESPAWN)
    assert.is_false(okCoin)
    assert.are.equal("disabled", reasonCoin)
    assert.are.equal(1, #prompted)

    hud:on_state_message({
      kind = "respawn_state",
      serverTime = 60.0,
      visible = true,
      state = Config.PLAYER_STATE.DEAD,
      respawnRemain = 8.0,
      respawnTotal = 8.0,
      displaySeconds = 8,
      permStats = { lv = Config.MAX_PERM_STEPS, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 },
      permRespawnCharmCount = Config.MAX_RESPAWN_CHARMS,
    })

    local deadRs = sig.respawnState:now()
    assert.is_true(deadRs.visible)
    assert.is_true(sig.combatHudSuppressed:now())
    assert.is_true(find_item(deadRs.shopItems, Config.GOODS_ID.RESPAWN_CHARM).disabled)
    assert.is_false(find_item(deadRs.shopItems, Config.GOODS_ID.COIN_RESPAWN).disabled)
    assert.is_false(find_item(deadRs.shopItems, Config.GOODS_ID.KEEP_RESPAWN).disabled)
    hud:destroy()
  end)
end)
