local Config = require("common.blade100.config")
local Protocol = require("common.blade100.protocol")
local BladeRenderer = require("client.blade100.blade_renderer")
local HudController = require("client.blade100.hud_controller")
local ClientInit = require("client.blade100.init")

local function make_fake_client_host(opts)
  opts = opts or {}
  local now = opts.start_time or 0.0
  local localPos = opts.local_pos or { x = 0.0, y = 2.0, z = 0.0 }
  local snapshots = opts.snapshots or {}
  local iceInputs = opts.ice_inputs or {}

  local nextBladeId = 0
  local nextIceId = 0
  local createdBlades = {}
  local createdIces = {}

  local host = {}
  function host.get_server_time() return now end
  function host.get_local_position() return localPos.x, localPos.y, localPos.z end
  function host.get_player_render_inputs() return snapshots end
  function host.get_ice_render_inputs() return iceInputs end

  function host.create_blade_unit()
    nextBladeId = nextBladeId + 1
    local u = { id = nextBladeId, visible = false, lastSpec = nil }
    createdBlades[#createdBlades + 1] = u
    return u
  end

  function host.update_blade_unit(unit, spec)
    unit.visible = true
    unit.lastSpec = spec
  end

  function host.hide_blade_unit(unit)
    unit.visible = false
  end

  function host.create_ice_unit()
    nextIceId = nextIceId + 1
    local u = { id = nextIceId, visible = false, lastSpec = nil }
    createdIces[#createdIces + 1] = u
    return u
  end

  function host.update_ice_unit(unit, spec)
    unit.visible = true
    unit.lastSpec = spec
  end

  function host.hide_ice_unit(unit)
    unit.visible = false
  end

  function host:set_snapshots(s) snapshots = s end
  function host:set_ice_inputs(i) iceInputs = i end
  function host:get_created_blades() return createdBlades end
  function host:get_created_ices() return createdIces end
  return host
end

describe("blade100 client visual tiers & HUD controller", function()
  it("按刀等级渲染不同外观分级（tier、颜色与刀身宽度缩放）", function()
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
          B_ShieldEnd = 0.0,
          B_IsLeader = false,
        },
      }
    end

    local cHost = make_fake_client_host({ snapshots = { snap_with_level(1) } })
    local renderer = BladeRenderer.new(cHost)

    renderer:on_frame()
    local u = cHost:get_created_blades()[1]
    assert.are.equal(1, u.lastSpec.tier)
    local tier1Color = u.lastSpec.color

    cHost:set_snapshots({ snap_with_level(4) })
    renderer:on_frame()
    assert.are.equal(2, u.lastSpec.tier)
    assert.are_not.same(tier1Color, u.lastSpec.color)

    cHost:set_snapshots({ snap_with_level(6) })
    renderer:on_frame()
    assert.are.equal(3, u.lastSpec.tier)

    cHost:set_snapshots({ snap_with_level(10) })
    renderer:on_frame()
    assert.are.equal(4, u.lastSpec.tier)
    assert.is_true(u.lastSpec.thicknessScale > 1.0)
    assert.is_true(u.lastSpec.glowIntensity > 0)
  end)

  it("按普通/稀有冰封分层池化渲染外观差异（金紫发光与尺度）", function()
    local cHost = make_fake_client_host({
      ice_inputs = {
        { id = "ice_1", kind = "normal", x = 10.0, y = 2.0, z = 0.0, hp = 30, maxHp = 30 },
        { id = "ice_2", kind = "rare", x = 15.0, y = 2.0, z = 0.0, hp = 80, maxHp = 80 },
        { id = "ice_far", kind = "rare", x = 120.0, y = 2.0, z = 0.0, hp = 80, maxHp = 80 },
      },
    })
    local renderer = BladeRenderer.new(cHost)

    renderer:on_frame()
    local ices = cHost:get_created_ices()
    assert.are.equal(2, #ices) -- ice_far 超出 60m 不创建

    local byId = {}
    for _, u in ipairs(ices) do
      byId[u.lastSpec.id] = u.lastSpec
    end
    assert.is_false(byId.ice_1.glow)
    assert.is_true(byId.ice_2.glow)
    assert.is_true(byId.ice_2.glowIntensity > 0)
    assert.is_true(byId.ice_2.scale > byId.ice_1.scale)
    assert.are_not.same(byId.ice_1.color, byId.ice_2.color)

    -- 移除 ice_1 后隐藏回收，再次出现复用池化单位
    cHost:set_ice_inputs({
      { id = "ice_2", kind = "rare", x = 15.0, y = 2.0, z = 0.0, hp = 40, maxHp = 80 },
    })
    renderer:on_frame()
    local visibleCnt = 0
    for _, u in ipairs(ices) do
      if u.visible then visibleCnt = visibleCnt + 1 end
    end
    assert.are.equal(1, visibleCnt)
  end)

  it("HudController 响应服务器属性同步更新战斗 HUD 并展示破冰/溢出/持有道具飘字", function()
    local hudUpdates = {}
    local tips = {}
    local hud = HudController.new({
      localUserId = "p1",
      update_hud = function(state) hudUpdates[#hudUpdates + 1] = state end,
      show_tips = function(msg, dur) tips[#tips + 1] = { msg = msg, dur = dur } end,
    })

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
      shieldRemain = 5.0,
      heldItem = "Teleport",
      caps = { bladeLevel = false },
    })
    assert.are.equal(1, #hudUpdates)
    assert.are.equal(3, hud:get_hud_state().bladeLevel)
    assert.are.equal(20, hud:get_hud_state().bladeMaxDur)
    assert.are.equal("Teleport", hud:get_hud_state().heldItem)

    hud:on_fx_message({
      events = {
        { type = "ice_break", killerId = "other", dropKind = "upgrade", dropId = "blade_level", overflow = false },
        { type = "ice_break", killerId = "p1", dropKind = "upgrade", dropId = "blade_level", overflow = true, healAmount = 26 },
        { type = "ice_break", killerId = "p1", dropKind = "held", dropId = "Snowball" },
        { type = "ice_break", killerId = "p1", dropId = "drop_12", dropKind = "upgrade", rewardKind = "upgrade", rewardId = "blade_level", dropType = 1 },
        { type = "ice_break", killerId = "p1", dropId = "drop_13", dropKind = "held", rewardKind = "held", rewardId = "Potion" },
        { type = "loot_drop_pickup", userId = "p1", dropId = "drop_12", rewardKind = "upgrade", rewardId = "blade_count", dropType = 2 },
        { type = "loot_drop_pickup", userId = "p1", dropId = "drop_13", rewardKind = "held", rewardId = "Flashbang", replacedHeldItem = "Snowball" },
      },
    })
    assert.are.equal(6, #tips)
    assert.matches("溢出", tips[1].msg)
    assert.matches("冰雪球", tips[2].msg)
    assert.are.equal("破冰掉落：刀攻耐久+10", tips[3].msg)
    assert.is_nil(tips[3].msg:find("drop_", 1, true))
    assert.are.equal("破冰掉落：恢复药", tips[4].msg)
    assert.is_nil(tips[4].msg:find("drop_", 1, true))
    assert.are.equal("拾取强化：刀子数量+1", tips[5].msg)
    assert.are.equal("拾取道具：震撼弹（替换冰雪球）", tips[6].msg)
  end)

  it("ClientInit.start 绑定 RemoteEvent 状态/FX 通道并驱动 HUD 与渲染", function()
    local cHost = make_fake_client_host()
    local stateCb, fxCb
    local hudUpdates = {}

    local handles = ClientInit.start({
      clientHost = cHost,
      uiHost = {
        localUserId = "p1",
        update_hud = function(s) hudUpdates[#hudUpdates + 1] = s end,
        show_tips = function() end,
      },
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
    assert.are.equal(1, #hudUpdates)
    assert.are.equal(5, handles.hud:get_hud_state().bladeLevel)
  end)

  it("SE EUI 接线：使用 EUIButton.Disabled 置灰、动态视口更新榜首箭 Position/Opacity/Rotation/Visible、更新 HUD 并绑定商城与移动端道具按钮", function()
    local function make_signal()
      local cbs = {}
      return {
        Connect = function(_, fn) cbs[#cbs + 1] = fn end,
        Fire = function(_, ...)
          for _, fn in ipairs(cbs) do fn(...) end
        end,
      }
    end

    local function make_strict_eui_node(name, allowedFields)
      local data = { Name = name, children = {}, Visible = false }
      for k, v in pairs(allowedFields or {}) do
        data[k] = v
      end
      local node = {}
      function node:FindFirstChild(targetName, recursive)
        for _, ch in ipairs(data.children) do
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
        data.children[#data.children + 1] = child
        return child
      end
      return setmetatable(node, {
        __index = function(_, key)
          return data[key]
        end,
        __newindex = function(_, key, val)
          if allowedFields and allowedFields[key] == nil then
            error("forbidden EUI property write on " .. tostring(name) .. ": " .. tostring(key))
          end
          data[key] = val
        end,
      })
    end

    local EUI_NODE_FIELDS = { Visible = true, Position = true, Opacity = true, Rotation = true }
    local EUI_LABEL_FIELDS = { Visible = true, Text = true }
    local EUI_BTN_FIELDS = { Visible = true, Disabled = true, ButtonText = true }

    local rootNode = make_strict_eui_node("Root", EUI_NODE_FIELDS)
    local hudPanel = rootNode:AddChild(make_strict_eui_node("Blade100_HudPanel", EUI_NODE_FIELDS))
    local lvLabel = hudPanel:AddChild(make_strict_eui_node("LevelLabel", EUI_LABEL_FIELDS))
    local bladeCntLabel = hudPanel:AddChild(make_strict_eui_node("BladeCountLabel", EUI_LABEL_FIELDS))
    local hpLabel = hudPanel:AddChild(make_strict_eui_node("HealthLabel", EUI_LABEL_FIELDS))
    local killLabel = hudPanel:AddChild(make_strict_eui_node("KillCountLabel", EUI_LABEL_FIELDS))
    local heldLabel = hudPanel:AddChild(make_strict_eui_node("HeldItemLabel", EUI_LABEL_FIELDS))
    local useItemBtn = hudPanel:AddChild(make_strict_eui_node("Blade100_UseItemButton", {
      Visible = true,
      Disabled = true,
      ButtonText = "",
      OnClicked = make_signal(),
    }))

    local respawnPanel = rootNode:AddChild(make_strict_eui_node("Blade100_RespawnPanel", EUI_NODE_FIELDS))
    local cdLabel = respawnPanel:AddChild(make_strict_eui_node("CountdownLabel", EUI_LABEL_FIELDS))
    local shopButtons = {}
    for _, entry in ipairs(Config.SHOP_CATALOG) do
      local btn = make_strict_eui_node("ShopItem_" .. tostring(entry.goodsId), {
        Visible = true,
        Disabled = false,
        ButtonText = entry.label,
        OnClicked = make_signal(),
      })
      respawnPanel:AddChild(btn)
      shopButtons[entry.goodsId] = btn
    end

    local leaderArrow = rootNode:AddChild(make_strict_eui_node("Blade100_LeaderArrow", {
      Visible = false,
      Position = false,
      Opacity = 0,
      Rotation = 0,
    }))
    local boardPanel = rootNode:AddChild(make_strict_eui_node("Blade100_LeaderboardPanel", EUI_NODE_FIELDS))
    local leaderNameLabel = boardPanel:AddChild(make_strict_eui_node("LeaderNameLabel", EUI_LABEL_FIELDS))

    local tips = {}
    local sentIntents = {}
    local purchasePanels = {}
    local stateSignal = make_signal()
    local fxSignal = make_signal()
    local frameSignal = make_signal()
    local serverTime = 10.0

    local leaderSnapshot = {
      userId = "leader_1",
      x = 120.0,
      y = 2.0,
      z = 0.0,
      attrs = {
        B_State = Config.PLAYER_STATE.ALIVE,
        B_AnchorTime = 0.0,
        B_AnchorTheta = 0.0,
        B_Omega = math.rad(90),
        B_Count = 3,
        B_Len = 3.0,
        B_Level = 1,
        B_Mask = 7,
        B_ShieldEnd = 0.0,
        B_IsLeader = true,
      },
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
        B_ShieldEnd = 0.0,
        B_IsLeader = false,
      },
      GetPosition = function(self) return self.pos end,
      GetAttribute = function(self, k) return self.attrs[k] end,
      EnableFresnelEffect = function() end,
    }
    local leaderChar = {
      pos = { x = 120.0, y = 2.0, z = 0.0 },
      attrs = leaderSnapshot.attrs,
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
        CreateUnit = function() return { ModelVisible = false, Scale = nil, PivotTo = function() end } end,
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
      },
      Vector2 = { New = function(x, y) return { x = x, y = y } end },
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

    ClientInit.start({ env = env })

    -- 1) HUD 状态更新 + 移动端主动道具按钮点击绑定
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
    })
    assert.matches("4", lvLabel.Text)
    assert.matches("4/5", bladeCntLabel.Text)
    assert.matches("115/130", hpLabel.Text)
    assert.matches("3", killLabel.Text)
    assert.matches("Snowball", heldLabel.Text)
    assert.is_false(useItemBtn.Disabled)

    useItemBtn.OnClicked:Fire(localPlayer)
    assert.are.equal(1, #sentIntents)
    assert.are.equal(Config.INTENT_KIND.USE_HELD_ITEM, sentIntents[1].kind)

    -- 眩晕后移动端按钮置灰且点击被拦截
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
    })
    assert.is_true(useItemBtn.Disabled)
    useItemBtn.OnClicked:Fire(localPlayer)
    assert.are.equal(1, #sentIntents)

    -- 2) 死亡复活商城：使用 EUIButton.Disabled 置灰，不写 Enabled / SetEnabled；并绑定按钮点击事件
    stateSignal:Fire({
      kind = "respawn_state",
      serverTime = 10.0,
      visible = true,
      state = Config.PLAYER_STATE.DEAD,
      respawnRemain = 8.0,
      displaySeconds = 8,
      permStats = { lv = 2, cnt = 1, spd = 0, len = 0, move = 0, hp = 0 },
      permRespawnCharmCount = 12,
    })
    assert.is_true(respawnPanel.Visible)
    assert.matches("8", cdLabel.Text)
    assert.is_true(shopButtons[Config.GOODS_ID.PERM_LV].Disabled)
    assert.is_true(shopButtons[Config.GOODS_ID.RESPAWN_CHARM].Disabled)
    assert.is_false(shopButtons[Config.GOODS_ID.PERM_CNT].Disabled)
    assert.is_false(shopButtons[Config.GOODS_ID.KEEP_RESPAWN].Disabled)

    -- 点击已满档按钮被拦截，点击未满档按钮拉起商品面板，点击保级复活发 PauseRespawnTimer + 拉起商品
    shopButtons[Config.GOODS_ID.PERM_LV].OnClicked:Fire(localPlayer)
    assert.are.equal(0, #purchasePanels)

    shopButtons[Config.GOODS_ID.PERM_CNT].OnClicked:Fire(localPlayer)
    assert.are.equal(1, #purchasePanels)
    assert.are.equal(Config.GOODS_ID.PERM_CNT, purchasePanels[1].goodsId)

    shopButtons[Config.GOODS_ID.KEEP_RESPAWN].OnClicked:Fire(localPlayer)
    assert.are.equal(2, #sentIntents)
    assert.are.equal(Config.INTENT_KIND.PAUSE_RESPAWN_TIMER, sentIntents[2].kind)
    assert.are.equal(Config.GOODS_ID.KEEP_RESPAWN, sentIntents[2].goodsId)
    assert.are.equal(2, #purchasePanels)
    assert.are.equal(Config.GOODS_ID.KEEP_RESPAWN, purchasePanels[2].goodsId)

    -- 3) 动态 1920x1080 视口更新榜首指示箭 Position / Opacity / Rotation / Visible；视口不可用时 pcall 兜底 1280x720
    frameSignal:Fire()
    assert.is_true(leaderArrow.Visible)
    assert.is_near(1.0, leaderArrow.Opacity, 1e-6)
    assert.is_table(leaderArrow.Position)
    assert.is_true(leaderArrow.Position.x > 1280) -- 使用 1920x1080 真实宽度而非死写 1280

    -- 视口抛错时安全 pcall 兜底 1280x720 不崩溃
    viewportMode = "error"
    frameSignal:Fire()
    assert.is_true(leaderArrow.Visible)
    assert.is_true(leaderArrow.Position.x <= 1280)

    -- 距离 < 25m 时隐藏且 Opacity = 0
    leaderChar.pos = { x = 10.0, y = 2.0, z = 0.0 }
    frameSignal:Fire()
    assert.is_false(leaderArrow.Visible)
    assert.is_near(0.0, leaderArrow.Opacity, 1e-6)

    -- 排行榜面板更新
    stateSignal:Fire({
      kind = "room_leaderboards",
      leader = { userId = "leader_1", name = "KingEggy" },
    })
    assert.are.equal("KingEggy", leaderNameLabel.Text)
  end)

  it("localUserId==nil 或 PushFxEvent(ev, nil, t) 收到敌方 control_applied(slow) 绝不误弹减速提示，且按 affected 区分命中人数", function()
    local UiHudView = require("client.blade100.ui_hud_view")

    -- 1) HudController：localUserId 为 nil 时，敌方 control_applied(slow) 不得放行弹出提示
    local nilTips = {}
    local hudNil = HudController.new({
      localUserId = nil,
      show_tips = function(msg, dur) nilTips[#nilTips + 1] = { msg = msg, dur = dur } end,
    })
    hudNil:on_fx_message({
      events = {
        { type = "control_applied", controlKind = "slow", casterId = "p1", targetId = "enemy_1", duration = 10.0 },
        { type = "held_item_used", casterId = "p1", itemId = "Snowball", affected = { "enemy_1" } },
      },
    })
    assert.are.equal(0, #nilTips)

    -- 2) HudController：兼容 number/string ID，且 held_item_used 按 affected 区分命中 0 人 / N 人
    local casterTips = {}
    local hudCaster = HudController.new({
      localUserId = 1001,
      show_tips = function(msg, dur) casterTips[#casterTips + 1] = { msg = msg, dur = dur } end,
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

    -- 3) UiHudView：构造最小 mock world，测试 PushFxEvent(ev, nil, t) 在有无 _localUserId 两种场景下均不误弹敌方减速提示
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

    -- 3a) 未设置 localUserId 时，PushFxEvent(ev, nil, t) 严格屏蔽敌方 control_applied(slow)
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

    -- 3b) 已设置 localUserId="caster" 时，PushFxEvent(ev, nil, t) 使用回退后的 effLocalId：
    --     敌方 control_applied(slow) 不误弹；自身 held_item_used(Snowball, affected={}) 提示无有效目标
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

    -- 3c) 自己被敌方减速时（targetId == "caster"）正常弹出减速提示
    viewCaster:PushFxEvent({
      type = "control_applied",
      controlKind = "slow",
      casterId = "enemy_1",
      targetId = "caster",
      duration = 10.0,
    }, nil, 12.0)
    assert.are.equal(2, #tipsCaster)
    assert.matches("受到冰雪球减速", tipsCaster[2].msg)
    viewCaster:Destroy()
  end)
end)
