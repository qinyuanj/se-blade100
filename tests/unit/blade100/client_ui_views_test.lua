local Kernel = require("common.kernel.api")
local Config = Kernel.Config
local Stats = Kernel.Stats
local UiStyle = require("client.ui_kit.api").UiStyle
local UiLayout = require("client.ui_kit.api").UiLayout
local UiHudView = require("client.hud.api").UiHudView
local UiRespawnShopView = require("client.menus.api").UiRespawnShopView
local UiLeaderboardView = require("client.menus.api").UiLeaderboardView
local HudController = require("client.hud.api").HudController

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

local function make_mock_api()
  return {
    Vector2 = {
      New = function(x, y)
        return { x = x, y = y, _kind = "Vector2" }
      end,
    },
    Vector4 = {
      New = function(t, b, l, r)
        return { x = t, y = b, z = l, w = r, top = t, bottom = b, left = l, right = r, _kind = "Vector4" }
      end,
    },
    Color = {
      New = function(r, g, b, a)
        return { r = r, g = g, b = b, a = a, _kind = "Color" }
      end,
    },
    Enums = {
      TextFontType = {
        YUANTI_BOLD = "YUANTI_BOLD",
        HKXZYT_W9_GB = "HKXZYT_W9_GB",
      },
      EUITextHorizontalAlignment = {
        Left = "Left",
        Center = "Center",
        Right = "Right",
      },
      EUITextVerticalAlignment = {
        Top = "Top",
        Center = "Center",
        Bottom = "Bottom",
      },
      EUIProgressDirection = {
        Normal = "Normal",
        Reverse = "Reverse",
      },
      EUIScrollDirection = {
        Vertical = "Vertical",
      },
      EUIListviewGravity = {
        Left = "Left",
      },
      CurrencyType = {
        GALLERY = 0,
        GOLD = 1,
      },
    },
  }
end

local function make_mock_eui_env(sw, sh)
  local api = make_mock_api()
  local created = {}
  local byName = {}
  local writeCounts = {}
  local findCount = 0

  local function make_node(className, name, initProps)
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
    for k, v in pairs(initProps or {}) do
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

    function node:RemoveFromParent()
      raw.removed = true
      if raw.Parent and raw.Parent.children then
        local list = raw.Parent.children
        for i = #list, 1, -1 do
          if list[i] == node then
            table.remove(list, i)
          end
        end
      end
    end

    function node:PlayAnimation()
      raw.playCount = raw.playCount + 1
    end

    function node:StopAnimation()
      raw.stopCount = raw.stopCount + 1
    end

    return setmetatable(node, {
      __index = function(_, key)
        return raw[key]
      end,
      __newindex = function(_, key, val)
        raw[key] = val
        local nKey = tostring(raw.Name)
        writeCounts[nKey] = writeCounts[nKey] or {}
        writeCounts[nKey][key] = (writeCounts[nKey][key] or 0) + 1
      end,
    })
  end

  local rootNode = make_node("EUILayout", "Root", { Visible = true })
  local world = {}
  function world:CreateUnit(className, desc)
    local node = make_node(className, desc and desc.Name or className, desc)
    if desc and desc.Parent and desc.Parent.children then
      desc.Parent.children[#desc.Parent.children + 1] = node
    end
    created[#created + 1] = node
    if node.Name then
      byName[node.Name] = node
    end
    return node
  end

  local euiManager = {
    GetDeviceResolution = function()
      return { x = sw or 1920, y = sh or 1080 }
    end,
    GetRootNode = function()
      return rootNode
    end,
  }

  return {
    api = api,
    world = world,
    rootNode = rootNode,
    euiManager = euiManager,
    created = created,
    byName = byName,
    get_find_count = function()
      return findCount
    end,
    reset_writes = function()
      writeCounts = {}
    end,
    get_write_count = function(nodeName, prop)
      local rec = writeCounts[nodeName]
      return rec and (rec[prop] or 0) or 0
    end,
    assert_no_euilabel = function()
      for _, n in ipairs(created) do
        assert.are_not.equal("EUILabel", n.ClassName, "禁止使用幻觉类名 EUILabel: " .. tostring(n.Name))
      end
    end,
  }
end

describe("blade100 client UiHudView", function()
  it("支持 Init/Destroy 生命周期、0 次 FindFirstChild、初始状态与严格脏检查", function()
    local env = make_mock_eui_env(1920, 1080)
    local tips = {}
    local useCount = 0
    local boardOpenCount = 0

    local view = UiHudView.new()
    local ok = view:Init({
      world = env.world,
      rootNode = env.rootNode,
      euiManager = env.euiManager,
      Vector2 = env.api.Vector2,
      Vector4 = env.api.Vector4,
      Color = env.api.Color,
      Enums = env.api.Enums,
      onUseHeldItem = function() useCount = useCount + 1 end,
      onOpenLeaderboards = function() boardOpenCount = boardOpenCount + 1 end,
      showTipsFn = function(msg, dur) tips[#tips + 1] = { msg = msg, dur = dur } end,
    })

    assert.is_true(ok)
    assert.are.equal(0, env.get_find_count())
    env.assert_no_euilabel()

    assert.is_true(env.byName.panel_combatHud.Visible)
    assert.is_false(env.byName.panel_reforge.Visible)
    assert.is_false(env.byName.img_leaderArrow.Visible)
    assert.is_false(env.byName.panel_fxBanner.Visible)

    local stats = {
      state = Config.PLAYER_STATE.ALIVE,
      bladeLevel = 4,
      bladeMaxDur = 27,
      bladeCount = 5,
      aliveBladeCount = 4,
      bladeSpeedDeg = 150,
      bladeLength = 4.0,
      walkSpeed = 7.8,
      health = 115,
      maxHealth = 130,
      invulnerableRemain = 3.2,
      stunRemain = 0,
      slowRemain = 0,
      reforgeRemain = 0,
      heldItem = "Teleport",
      canUseHeldItem = true,
      killCount = 4,
      isLeader = true,
      caps = { bladeLevel = false, bladeCount = false, bladeSpeed = false, bladeLength = false, walkSpeed = false, maxHealth = false },
    }
    view:UpdateHud(stats, 23, 10.0)
    assert.are.equal(0, env.get_find_count())

    env.reset_writes()
    for _ = 1, 5 do
      view:UpdateHud(stats, 23, 10.0)
    end
    assert.are.equal(0, env.get_write_count("bar_hp", "Percent"))
    assert.are.equal(0, env.get_write_count("label_hp", "Text"))
    assert.are.equal(0, env.get_write_count("btn_useHeldItem", "Disabled"))
    assert.are.equal(0, env.get_write_count("label_heldItem", "Text"))
    assert.are.equal(0, env.get_write_count("label_stat_lv", "Text"))
    assert.are.equal(0, env.get_write_count("panel_reforge", "Visible"))

    local useBtn = env.byName.btn_useHeldItem
    local openBtn = env.byName.btn_openBoards
    useBtn.OnClicked:Fire("p1")
    openBtn.OnClicked:Fire("p1")
    assert.are.equal(1, useCount)
    assert.are.equal(1, boardOpenCount)

    view:Destroy()
    assert.is_true(env.byName.panel_combatHud.removed)
    assert.is_true(env.byName.img_leaderArrow.removed)
    assert.is_true(env.byName.bg_leaderArrowDist.removed)
    assert.are.equal(0, useBtn.OnClicked.count())
    assert.are.equal(0, openBtn.OnClicked.count())
    useBtn.OnClicked:Fire("p1")
    openBtn.OnClicked:Fire("p1")
    assert.are.equal(1, useCount)
    assert.are.equal(1, boardOpenCount)
  end)

  it("逐位渲染 B_Mask 刀位缺口、全碎 3s 重铸环、控制独立倒计时、6 项 MAX 印记与道具禁用", function()
    local env = make_mock_eui_env(2340, 1080)
    local view = UiHudView.new()
    view:Init({
      world = env.world,
      rootNode = env.rootNode,
      euiManager = env.euiManager,
      Vector2 = env.api.Vector2,
      Vector4 = env.api.Vector4,
      Color = env.api.Color,
      Enums = env.api.Enums,
    })

    view:UpdateHud({
      state = Config.PLAYER_STATE.ALIVE,
      bladeLevel = 6,
      bladeMaxDur = 54,
      bladeCount = 5,
      aliveBladeCount = 3,
      bladeSpeedDeg = 180,
      bladeLength = 5.0,
      walkSpeed = 6.6,
      health = 140,
      maxHealth = 200,
      invulnerableRemain = 0.0,
      stunRemain = 2.1,
      slowRemain = 7.5,
      reforgeRemain = 0,
      heldItem = "Flashbang",
      isStunned = true,
      canUseHeldItem = false,
      killCount = 7,
      isLeader = true,
      caps = {
        bladeLevel = true,
        bladeCount = false,
        bladeSpeed = true,
        bladeLength = false,
        walkSpeed = true,
        maxHealth = false,
      },
    }, 21, 5.0)

    assert.is_true(env.byName.img_bladeSlot_1.Visible)
    assert.is_true(env.byName.img_bladeSlot_2.Visible)
    assert.is_true(env.byName.img_bladeSlot_5.Visible)
    assert.is_false(env.byName.img_bladeSlot_6.Visible)
    assert.is_false(env.byName.img_bladeSlot_8.Visible)

    assert.is_near(1.0, env.byName.img_bladeSlot_1.Opacity, 1e-6)
    assert.is_true(env.byName.img_bladeSlotFill_1.Visible)
    assert.is_true(env.byName.img_bladeSlot_2.Opacity < 0.8)
    assert.is_false(env.byName.img_bladeSlotFill_2.Visible)
    assert.is_near(1.0, env.byName.img_bladeSlot_3.Opacity, 1e-6)
    assert.is_true(env.byName.img_bladeSlotFill_3.Visible)
    assert.is_true(env.byName.img_bladeSlot_4.Opacity < 0.8)
    assert.is_false(env.byName.img_bladeSlotFill_4.Visible)
    assert.is_near(1.0, env.byName.img_bladeSlot_5.Opacity, 1e-6)
    assert.is_true(env.byName.img_bladeSlotFill_5.Visible)

    assert.is_false(env.byName.panel_reforge.Visible)
    assert.is_true(env.byName.label_bladeAlive.Visible)
    assert.are.equal("刀数 3/5", env.byName.label_bladeAlive.Text)

    assert.is_false(env.byName.panel_ctrlShield.Visible)
    assert.is_true(env.byName.panel_ctrlStun.Visible)
    assert.matches("2%.1s", env.byName.panel_ctrlStun_label.Text)
    assert.is_true(env.byName.panel_ctrlSlow.Visible)
    assert.matches("7%.5s", env.byName.panel_ctrlSlow_label.Text)
    assert.is_true(env.byName.panel_ctrlStun.Position.x < env.byName.panel_ctrlSlow.Position.x)

    assert.is_true(env.byName.badge_statCap_lv.Visible)
    assert.is_false(env.byName.badge_statCap_cnt.Visible)
    assert.is_true(env.byName.badge_statCap_spd.Visible)
    assert.is_false(env.byName.badge_statCap_len.Visible)
    assert.is_true(env.byName.badge_statCap_move.Visible)
    assert.is_false(env.byName.badge_statCap_hp.Visible)

    assert.are.equal("震撼弹", env.byName.label_heldItem.Text)
    assert.are.equal(UiStyle.HELD_ITEM_META.Flashbang.icon, env.byName.img_heldItemIcon.Image)
    assert.is_true(env.byName.btn_useHeldItem.Disabled)
    assert.is_true(env.byName.badge_heldLock.Visible)

    view:UpdateHud({
      state = Config.PLAYER_STATE.ALIVE,
      bladeLevel = 6,
      bladeMaxDur = 54,
      bladeCount = 5,
      aliveBladeCount = 0,
      reforgeRemain = 1.5,
      health = 140,
      maxHealth = 200,
      heldItem = "Teleport",
      canUseHeldItem = true,
      caps = {},
    }, 0, 6.0)

    assert.is_true(env.byName.panel_reforge.Visible)
    assert.is_true(env.byName.fx_reforgeWarn.Visible)
    assert.is_true(env.byName.fx_reforgeWarn.playCount >= 1)
    assert.is_near(75.0, env.byName.ring_reforge.Percent, 1e-6)
    assert.are.equal("1.5s", env.byName.label_reforge.Text)
    assert.is_false(env.byName.label_bladeAlive.Visible)
    assert.are.equal("传送符", env.byName.label_heldItem.Text)
    assert.is_false(env.byName.btn_useHeldItem.Disabled)
    assert.is_false(env.byName.badge_heldLock.Visible)

    view:UpdateHud({
      state = Config.PLAYER_STATE.ALIVE,
      bladeLevel = 6,
      bladeMaxDur = 54,
      bladeCount = 5,
      aliveBladeCount = 1,
      reforgeRemain = 0,
      health = 140,
      maxHealth = 200,
    }, 1, 7.5)
    assert.is_false(env.byName.panel_reforge.Visible)
    assert.is_false(env.byName.fx_reforgeWarn.Visible)
    assert.is_true(env.byName.fx_reforgeWarn.stopCount >= 1)
    assert.is_true(env.byName.label_bladeAlive.Visible)
    assert.are.equal("刀数 1/5", env.byName.label_bladeAlive.Text)

    view:UpdateHud({
      state = Config.PLAYER_STATE.ALIVE,
      bladeLevel = 6,
      bladeMaxDur = 54,
      bladeCount = 5,
      aliveBladeCount = 5,
      reforgeRemain = 2.4,
      health = 140,
      maxHealth = 200,
    }, 0, 8.0)
    assert.is_true(env.byName.panel_reforge.Visible)
    assert.are.equal("2.4s", env.byName.label_reforge.Text)

    view:UpdateHud({
      state = Config.PLAYER_STATE.ALIVE,
      bladeLevel = 6,
      bladeMaxDur = 54,
      bladeCount = 5,
      aliveBladeCount = 5,
      reforgeRemain = 0,
      health = 140,
      maxHealth = 200,
    }, 0, 8.5)
    assert.is_false(env.byName.panel_reforge.Visible)
    assert.is_true(env.byName.label_bladeAlive.Visible)
    assert.are.equal("刀数 0/5", env.byName.label_bladeAlive.Text)

    view:Destroy()
  end)

  it("榜首箭经 ClampLeaderArrow 避让热区、刷新右上迷你榜并执行分层 FX 防刷屏", function()
    local env = make_mock_eui_env(1920, 1080)
    local tips = {}
    local view = UiHudView.new()
    view:Init({
      world = env.world,
      rootNode = env.rootNode,
      euiManager = env.euiManager,
      Vector2 = env.api.Vector2,
      Vector4 = env.api.Vector4,
      Color = env.api.Color,
      Enums = env.api.Enums,
      showTipsFn = function(msg, dur) tips[#tips + 1] = { msg = msg, dur = dur } end,
    })

    local layout = UiLayout.Compute(1920, 1080)
    local joy = layout.zones.joystick

    view:UpdateLeaderArrow({
      visible = true,
      edgeX = 10,
      edgeY = 10,
      alpha = 1.0,
      distance = 88.4,
      screenAngleDeg = 140,
    })
    assert.is_true(env.byName.img_leaderArrow.Visible)
    assert.is_near(1.0, env.byName.img_leaderArrow.Opacity, 1e-6)
    assert.are.equal("88m", env.byName.label_leaderArrowDist.Text)
    local ax = env.byName.img_leaderArrow.Position.x
    local ay = env.byName.img_leaderArrow.Position.y
    assert.is_false(ax < joy.x2 + 36 - 1e-4 and ay < joy.y2 + 36 - 1e-4)
    assert.is_true(ay <= layout.topSafeY - 36 + 1e-5)

    view:UpdateLeaderArrow({ visible = false })
    assert.is_false(env.byName.img_leaderArrow.Visible)
    assert.is_near(0.0, env.byName.img_leaderArrow.Opacity, 1e-6)

    local Protocol = require("common.protocol.api").Protocol
    view:UpdateMiniBoard({ userId = "u1", name = "King", killCount = 12 }, Protocol.build_room_leaderboards_payload({
      killBoard = {
        { rank = 1, userId = "u1", name = "King", score = 12, isLeader = true },
        { rank = 2, userId = "u2", name = "Alice", score = 7 },
        { rank = 3, userId = "p1", name = "Me", score = 4 },
      },
    }), "p1")
    assert.matches("King", env.byName.label_miniRow_1.Text)
    assert.matches("Alice", env.byName.label_miniRow_2.Text)
    assert.matches("#3", env.byName.label_miniSelf.Text)

    view:PushFxEvent({ type = "player_kill", killerId = "p1", isMutualKill = true }, "p1", 10.0)
    assert.is_true(env.byName.panel_fxBanner.Visible)
    assert.matches("同归于尽", env.byName.label_fxBanner.Text)
    assert.are.equal(0, #tips)

    view:Step(13.1)
    assert.is_true(env.byName.panel_fxBanner.Visible)
    view:Step(13.55)
    assert.is_false(env.byName.panel_fxBanner.Visible)

    view:PushFxEvent({ type = "control_applied", targetId = "p1", controlKind = "stun" }, "p1", 14.0)
    assert.is_true(env.byName.panel_fxBanner.Visible)
    assert.is_true(env.byName.badge_fxBannerTag.Visible)
    assert.are.equal("眩晕", env.byName.label_fxBannerTag.Text)
    view:Step(17.6)
    assert.is_false(env.byName.panel_fxBanner.Visible)
    assert.is_false(env.byName.badge_fxBannerTag.Visible)

    view:PushFxEvent({ type = "control_applied", targetId = "p1", controlKind = "slow" }, "p1", 18.0)
    assert.are.equal(1, #tips)
    assert.matches("减速", tips[1].msg)
    assert.is_true(tips[1].dur > 3.0)
    assert.is_true(env.byName.panel_whiteTip.Visible)
    assert.are.equal("被冰雪球减速", env.byName.label_whiteTip.Text)
    assert.is_true(env.byName.label_whiteTip.FontSize >= 30)

    view:PushFxEvent({ type = "blade_break", ownerId = "p1", remainingBlades = 4 }, "p1", 20.0)
    view:PushFxEvent({ type = "blade_break", ownerId = "p1", remainingBlades = 3 }, "p1", 20.4)
    view:PushFxEvent({ type = "blade_break", ownerId = "p1", remainingBlades = 2 }, "p1", 20.85)
    assert.are.equal(3, #tips)
    assert.is_true(tips[2].dur > 3.0)
    assert.is_true(tips[3].dur > 3.0)

    view:PushFxEvent({ type = "ice_break", killerId = "p1", dropId = "drop_18", dropKind = "upgrade", rewardKind = "upgrade", rewardId = "blade_level", dropType = 1 }, "p1", 30.0)
    view:PushFxEvent({ type = "ice_break", killerId = "p1", dropId = "drop_19", dropKind = "held", rewardKind = "held", rewardId = "Snowball" }, "p1", 30.0)
    view:PushFxEvent({ type = "ice_break", killerId = "p1", dropId = "drop_20", dropKind = "upgrade", rewardKind = "upgrade", rewardId = "blade_count", dropType = 2 }, "p1", 30.2)
    assert.are.equal(3, #tips)

    view:PushFxEvent({ type = "loot_drop_pickup", userId = "p1", dropId = "drop_18", rewardKind = "upgrade", rewardId = "blade_level", dropType = 1 }, "p1", 30.1)
    view:PushFxEvent({ type = "loot_drop_pickup", userId = "p1", dropId = "drop_19", rewardKind = "held", rewardId = "Teleport" }, "p1", 30.1)
    assert.are.equal(5, #tips)
    assert.are.equal("拾取强化：刀攻耐久+10", tips[4].msg)
    assert.are.equal("拾取道具：传送符", tips[5].msg)
    assert.is_true(env.byName.panel_whiteTip.Visible)
    assert.are.equal("拾取道具：传送符", env.byName.label_whiteTip.Text)
    view:Step(33.2)
    assert.is_true(env.byName.panel_whiteTip.Visible, "白字提示在 3.1s 时仍保持显示")
    view:Step(33.35)
    assert.is_false(env.byName.panel_whiteTip.Visible, "白字提示在 3.25s 后自动隐藏")

    assert.are.equal(0, env.get_find_count())
    view:Destroy()
  end)

  it("血条 Ghost Bar 延迟停留、平滑追赶、回血同步与静态零冗余写入", function()
    local env = make_mock_eui_env(1920, 1080)
    local view = UiHudView.new()
    view:Init({
      world = env.world,
      rootNode = env.rootNode,
      euiManager = env.euiManager,
      Vector2 = env.api.Vector2,
      Vector4 = env.api.Vector4,
      Color = env.api.Color,
      Enums = env.api.Enums,
    })

    local function make_stats(hp, maxHp)
      return {
        state = Config.PLAYER_STATE.ALIVE,
        bladeLevel = 3,
        bladeMaxDur = 27,
        bladeCount = 4,
        aliveBladeCount = 4,
        health = hp,
        maxHealth = maxHp,
      }
    end

    view:UpdateHud(make_stats(200, 200), 15, 1.0)
    assert.is_near(100.0, env.byName.bar_hp.Percent, 1e-6)
    assert.is_near(100.0, env.byName.bar_hpGhost.Percent, 1e-6)

    view:UpdateHud(make_stats(80, 200), 15, 1.0)
    assert.is_near(40.0, env.byName.bar_hp.Percent, 1e-6)
    assert.is_near(100.0, env.byName.bar_hpGhost.Percent, 1e-6)

    view:Step(1.20, 0.20)
    assert.is_near(100.0, env.byName.bar_hpGhost.Percent, 1e-6, "滞留期内 Ghost Bar 应维持原高位")

    view:Step(1.48, 0.28)
    assert.is_true(env.byName.bar_hpGhost.Percent > 40.0 and env.byName.bar_hpGhost.Percent < 100.0,
      "超过滞留期后 Ghost Bar 应开始平滑追赶")

    view:Step(2.00, 0.52)
    view:Step(2.60, 0.60)
    assert.is_near(40.0, env.byName.bar_hpGhost.Percent, 1e-6)

    env.reset_writes()
    view:Step(2.70, 0.10)
    view:Step(2.85, 0.15)
    view:Step(3.00, 0.15)
    assert.are.equal(0, env.get_write_count("bar_hpGhost", "Percent"), "Ghost Bar 静态后须零冗余写入")

    view:UpdateHud(make_stats(40, 200), 15, 3.0)
    assert.is_near(20.0, env.byName.bar_hp.Percent, 1e-6)
    assert.is_near(40.0, env.byName.bar_hpGhost.Percent, 1e-6)

    view:Step(3.40, 0.40)
    view:UpdateHud(make_stats(180, 200), 15, 3.5)
    assert.is_near(90.0, env.byName.bar_hp.Percent, 1e-6)
    assert.is_near(90.0, env.byName.bar_hpGhost.Percent, 1e-6, "回血或复活时 Ghost Bar 须立即同步")

    assert.are.equal(0, env.get_find_count())
    view:Destroy()
  end)

  it("受击方向红晕（0 纯文本提示）、全事件 FCT 分级与 10 槽定长对象池零分配复用", function()
    local env = make_mock_eui_env(1920, 1080)
    local tips = {}
    local view = UiHudView.new()
    view:Init({
      world = env.world,
      rootNode = env.rootNode,
      euiManager = env.euiManager,
      Vector2 = env.api.Vector2,
      Vector4 = env.api.Vector4,
      Color = env.api.Color,
      Enums = env.api.Enums,
      showTipsFn = function(msg, dur) tips[#tips + 1] = { msg = msg, dur = dur } end,
    })

    view:SetLocalUserId("p1")
    local prebuiltNodeCount = #env.created
    local vignetteNames = {
      "img_hitVignetteTop",
      "img_hitVignetteBottom",
      "img_hitVignetteLeft",
      "img_hitVignetteRight",
    }
    for _, name in ipairs(vignetteNames) do
      assert.is_not_nil(env.byName[name], "缺少预建受击红晕节点: " .. name)
      assert.is_false(env.byName[name].Visible)
    end
    for i = 1, 10 do
      local fct = env.byName["label_fct_" .. i]
      assert.is_not_nil(fct, "缺少预建 FCT 池节点 #" .. i)
      assert.is_false(fct.Visible)
    end

    local function find_visible_fct_by_text(text)
      for i = 1, 10 do
        local node = env.byName["label_fct_" .. i]
        if node.Visible and node.Text == text then
          return node
        end
      end
      return nil
    end

    view:PushFxEvent({
      type = "player_hit",
      attackerId = "e1",
      victimId = "p1",
      damage = 32,
      maxHealth = 100,
      hitDirX = -1,
      hitDirZ = 0,
    }, nil, 10.0)
    assert.are.equal(0, #tips, "受击后不得调用 showTipsFn 弹纯文本提示")
    assert.is_false(env.byName.panel_fxBanner.Visible)
    for _, name in ipairs(vignetteNames) do
      assert.is_true(env.byName[name].Visible)
    end
    local initRightOp = env.byName.img_hitVignetteRight.Opacity
    local initLeftOp = env.byName.img_hitVignetteLeft.Opacity
    assert.is_true(initRightOp > initLeftOp + 0.1, "hitDirX=-1 时屏幕右侧红晕权重应显著高于左侧")

    local vicFct = find_visible_fct_by_text("-32")
    assert.is_not_nil(vicFct)
    assert.are.equal(UiStyle.COLOR.FCT_VICTIM[1], vicFct.TextColor.r)
    assert.are.equal(UiStyle.COLOR.FCT_VICTIM[2], vicFct.TextColor.g)
    assert.are.equal(UiStyle.COLOR.FCT_VICTIM[3], vicFct.TextColor.b)
    local spawnY = vicFct.Position.y

    view:Step(10.2, 0.2)
    assert.is_true(env.byName.img_hitVignetteRight.Opacity < initRightOp)
    assert.is_true(vicFct.Position.y > spawnY, "EggyUI +Y 向上漂浮")

    view:Step(10.8, 0.6)
    for _, name in ipairs(vignetteNames) do
      assert.is_false(env.byName[name].Visible)
      assert.is_near(0.0, env.byName[name].Opacity, 1e-6)
    end
    assert.is_false(vicFct.Visible)

    view:PushFxEvent({ type = "player_hit", attackerId = "e1", victimId = "e2", damage = 48, maxHealth = 100 }, nil, 12.0)
    view:PushFxEvent({ type = "ice_hit", iceId = "ice_9", attackerId = "e2", damage = 15 }, nil, 12.0)
    view:PushFxEvent({ type = "blade_break", ownerId = "e2", remainingBlades = 2 }, nil, 12.0)
    view:PushFxEvent({ type = "player_kill", killerId = "e1", victimId = "e2" }, nil, 12.0)
    for _, name in ipairs(vignetteNames) do
      assert.is_false(env.byName[name].Visible)
    end
    for i = 1, 10 do
      assert.is_false(env.byName["label_fct_" .. i].Visible)
    end

    view:PushFxEvent({ type = "player_hit", attackerId = "p1", victimId = "e1", damage = 12, maxHealth = 100 }, nil, 14.0)
    view:PushFxEvent({ type = "player_hit", attackerId = "p1", victimId = "e1", damage = 30, maxHealth = 100 }, nil, 14.0)
    view:PushFxEvent({ type = "ice_hit", iceId = "ice_1", attackerId = "p1", damage = 15 }, nil, 14.0)
    view:PushFxEvent({ type = "blade_break", ownerId = "p1", remainingBlades = 3 }, nil, 14.0)
    view:PushFxEvent({ type = "player_kill", killerId = "p1", victimId = "e1", isMutualKill = true }, nil, 14.0)
    assert.is_not_nil(find_visible_fct_by_text("-12"))
    assert.is_not_nil(find_visible_fct_by_text("-30!"))
    assert.is_not_nil(find_visible_fct_by_text("-15"))
    assert.is_not_nil(find_visible_fct_by_text("碎刀!"))
    assert.is_not_nil(find_visible_fct_by_text("同归于尽!"))

    view:Step(15.0, 1.0)
    for i = 1, 10 do
      assert.is_false(env.byName["label_fct_" .. i].Visible)
    end

    for i = 1, 12 do
      view:PushFxEvent({
        type = "player_hit",
        attackerId = "p1",
        victimId = "e1",
        damage = 10 + i,
        maxHealth = 500,
      }, nil, 16.0 + i * 0.01)
    end

    assert.are.equal(prebuiltNodeCount, #env.created, "FCT 池复用不得触发任何运行时 CreateUnit")
    assert.are.equal(0, env.get_find_count(), "运行期不得调用 FindFirstChild")
    for i = 1, 10 do
      assert.is_true(env.byName["label_fct_" .. i].Visible)
    end
    assert.is_nil(find_visible_fct_by_text("-11"), "第 11 条并发事件应覆盖淘汰最老槽位")
    assert.is_nil(find_visible_fct_by_text("-12"), "第 12 条并发事件应覆盖淘汰次老槽位")
    assert.are.equal("-21", env.byName.label_fct_1.Text)
    assert.are.equal("-22", env.byName.label_fct_2.Text)

    view:Step(17.0, 0.88)
    for i = 1, 10 do
      assert.is_false(env.byName["label_fct_" .. i].Visible)
    end
    view:Destroy()
  end)

  it("生存区状态胶囊区分金色无敌与独立配色保护，并存时无敌优先且无敌独享金色血条覆层", function()
    local env = make_mock_eui_env(1920, 1080)
    local view = UiHudView.new()
    view:Init({
      world = env.world,
      rootNode = env.rootNode,
      euiManager = env.euiManager,
      Vector2 = env.api.Vector2,
      Vector4 = env.api.Vector4,
      Color = env.api.Color,
      Enums = env.api.Enums,
    })

    local baseStats = {
      state = Config.PLAYER_STATE.ALIVE,
      bladeLevel = 2,
      bladeMaxDur = 20,
      bladeCount = 3,
      aliveBladeCount = 3,
      health = 100,
      maxHealth = 100,
      invulnerableRemain = 0.0,
      protectedRemain = 4.5,
      stunRemain = 0.0,
      slowRemain = 0.0,
      reforgeRemain = 0.0,
      heldItem = "",
      canUseHeldItem = false,
      caps = {},
    }

    view:UpdateHud(baseStats, 7, 10.0)
    assert.is_not_nil(env.byName.panel_ctrlProtected)
    assert.is_true(env.byName.panel_ctrlProtected.Visible)
    assert.are.equal("保护 4.5s", env.byName.panel_ctrlProtected_label.Text)
    assert.is_false(env.byName.panel_ctrlShield.Visible)
    assert.is_false(env.byName.bar_shieldOverlay.Visible)
    assert.is_near(view.layout.hud.capsules.rightX, env.byName.panel_ctrlProtected.Position.x, 1.0)
    assert.is_false(
      env.byName.panel_ctrlProtected.Color.r == env.byName.panel_ctrlShield.Color.r
        and env.byName.panel_ctrlProtected.Color.g == env.byName.panel_ctrlShield.Color.g
        and env.byName.panel_ctrlProtected.Color.b == env.byName.panel_ctrlShield.Color.b,
      "保护胶囊颜色必须区别于无敌金色"
    )

    env.reset_writes()
    view:UpdateHud(baseStats, 7, 10.0)
    assert.are.equal(0, env.get_write_count("panel_ctrlProtected", "Visible"))
    assert.are.equal(0, env.get_write_count("panel_ctrlProtected_label", "Text"))

    baseStats.protectedRemain = 0.2
    baseStats.slowRemain = 5.4
    view:UpdateHud(baseStats, 7, 10.1)
    assert.is_true(env.byName.panel_ctrlProtected.Visible)
    assert.are.equal("保护 0.2s", env.byName.panel_ctrlProtected_label.Text)
    assert.is_false(env.byName.panel_ctrlSlow.Visible, "保护期间不显示已有减速胶囊")

    baseStats.protectedRemain = 0.0
    view:UpdateHud(baseStats, 7, 10.15)
    assert.is_true(env.byName.panel_ctrlSlow.Visible)

    baseStats.invulnerableRemain = 9.0
    baseStats.protectedRemain = 0.2
    baseStats.slowRemain = 0.0
    view:UpdateHud(baseStats, 7, 10.2)
    assert.is_true(env.byName.panel_ctrlShield.Visible)
    assert.are.equal("无敌 9.0s", env.byName.panel_ctrlShield_label.Text)
    assert.is_false(env.byName.panel_ctrlProtected.Visible)
    assert.is_true(env.byName.bar_shieldOverlay.Visible)
    assert.is_near(60.0, env.byName.bar_shieldOverlay.Percent, 1e-6)

    baseStats.invulnerableRemain = 0.0
    baseStats.protectedRemain = 0.0
    view:UpdateHud(baseStats, 7, 20.0)
    assert.is_false(env.byName.panel_ctrlShield.Visible)
    assert.is_false(env.byName.panel_ctrlProtected.Visible)
    assert.is_false(env.byName.bar_shieldOverlay.Visible)

    view:Destroy()
  end)

  it("属性面板第 1 项显示刀攻口径，缺省 bladeMaxDur 时按 bladeLevel 兜底且同值脏检查零写入", function()
    local env = make_mock_eui_env(1920, 1080)
    local view = UiHudView.new()
    view:Init({
      world = env.world,
      rootNode = env.rootNode,
      euiManager = env.euiManager,
      Vector2 = env.api.Vector2,
      Vector4 = env.api.Vector4,
      Color = env.api.Color,
      Enums = env.api.Enums,
    })

    assert.are.equal("刀攻", env.byName.label_statName_lv.Text)

    view:UpdateHud({
      state = Config.PLAYER_STATE.ALIVE,
      bladeLevel = 4,
      bladeMaxDur = 27,
      bladeCount = 4,
      aliveBladeCount = 4,
      health = 100,
      maxHealth = 100,
      caps = {},
    }, 15, 1.0)
    assert.are.equal("27/210", env.byName.label_stat_lv.Text)

    env.reset_writes()
    view:UpdateHud({
      state = Config.PLAYER_STATE.ALIVE,
      bladeLevel = 5,
      bladeMaxDur = 27,
      bladeCount = 4,
      aliveBladeCount = 4,
      health = 100,
      maxHealth = 100,
      caps = {},
    }, 15, 1.1)
    assert.are.equal(0, env.get_write_count("label_stat_lv", "Text"))

    view:UpdateHud({
      state = Config.PLAYER_STATE.ALIVE,
      bladeLevel = 6,
      bladeMaxDur = 54,
      bladeCount = 4,
      aliveBladeCount = 4,
      health = 100,
      maxHealth = 100,
      caps = {},
    }, 15, 1.2)
    assert.are.equal("54/210", env.byName.label_stat_lv.Text)

    view:UpdateHud({
      state = Config.PLAYER_STATE.ALIVE,
      bladeLevel = 3,
      bladeCount = 4,
      aliveBladeCount = 4,
      health = 100,
      maxHealth = 100,
      caps = {},
    }, 15, 1.3)
    assert.are.equal("40/210", env.byName.label_stat_lv.Text)

    env.reset_writes()
    view:UpdateHud({
      state = Config.PLAYER_STATE.ALIVE,
      bladeLevel = 3,
      bladeCount = 4,
      aliveBladeCount = 4,
      health = 100,
      maxHealth = 100,
      caps = {},
    }, 15, 1.4)
    assert.are.equal(0, env.get_write_count("label_stat_lv", "Text"))

    view:Destroy()
  end)
end)

describe("blade100 client UiRespawnShopView", function()
  it("左右分栏、倒计时与 15s 支付暂停、强引导保级摘要、满档置灰锁印及 Destroy 清理", function()
    local env = make_mock_eui_env(1920, 1080)
    local boughtGoods = {}
    local cancelCount = 0

    local view = UiRespawnShopView.new()
    view:Init({
      world = env.world,
      rootNode = env.rootNode,
      euiManager = env.euiManager,
      Vector2 = env.api.Vector2,
      Vector4 = env.api.Vector4,
      Color = env.api.Color,
      Enums = env.api.Enums,
      onBuyShopItem = function(goodsId) boughtGoods[#boughtGoods + 1] = goodsId end,
      onCancelPause = function() cancelCount = cancelCount + 1 end,
    })

    assert.are.equal(0, env.get_find_count())
    env.assert_no_euilabel()
    assert.is_false(env.byName.mask_respawn.Visible)
    assert.is_false(env.byName.panel_pauseLockBanner.Visible)

    local permStats = { lv = Config.MAX_PERM_STEPS, cnt = 1, spd = 0, len = 0, move = Config.MAX_PERM_STEPS, hp = 0 }
    local runStats = { lv = 2, cnt = 2, spd = 3, len = 2, move = 3, hp = 2 }
    local hudStats = {
      state = Config.PLAYER_STATE.DEAD,
      bladeLevel = 5,
      bladeCount = 6,
      bladeSpeedDeg = 150,
      bladeLength = 4.0,
      walkSpeed = 9.0,
      maxHealth = 160,
      heldItem = "Snowball",
      permStats = permStats,
      runStats = runStats,
    }
    local rsNormal = {
      kind = "respawn_state",
      visible = true,
      state = Config.PLAYER_STATE.DEAD,
      respawnRemain = 12.0,
      respawnTotal = 20.0,
      displaySeconds = 12,
      respawnCount = 36,
      permRespawnCharmCount = 12,
      permStats = permStats,
      isPaused = false,
      pauseRemain = 0.0,
    }

    view:UpdateRespawn(rsNormal, hudStats)
    assert.is_true(env.byName.mask_respawn.Visible)
    assert.is_false(env.byName.panel_pauseLockBanner.Visible)
    assert.matches("12s", env.byName.label_respawnCountdown.Text)
    assert.is_near(60.0, env.byName.bar_respawnProgress.Percent, 0.5)
    local charmCard = view.nodes.shopCards[Config.GOODS_ID.RESPAWN_CHARM]
    assert.are.equal("12s → 12s", charmCard.totalLabel.Text)
    assert.are.equal("MAX", charmCard.preDeathLabel.Text)
    assert.is_nil(env.byName.label_respawnCount)

    local lossTxt = env.byName.label_keepLossSummary.Text
    assert.matches("冰雪球", lossTxt)
    assert.is_nil(lossTxt:find("自动冻结倒计时", 1, true))
    assert.matches("等级%+2", lossTxt)
    assert.is_nil(env.byName.badge_keepRecommend)
    assert.is_nil(env.byName.badge_deathPill)

    assert.are.equal("EUILayout", env.byName.mask_respawn.ClassName)
    assert.is_near(1.0, env.byName.mask_respawn.Opacity, 1e-6)
    assert.are.equal(UiStyle.STYLE.ASSET_SOLID, env.byName.scrim_respawn.Image)
    assert.is_near(UiStyle.STYLE.RESPAWN_SCRIM_OPACITY, env.byName.scrim_respawn.Opacity, 1e-6)
    assert.is_near(1.0, env.byName.panel_respawnShop.Opacity, 1e-6)
    assert.are.equal(env.byName.mask_respawn, env.byName.panel_respawnShop.Parent)

    local permLvBtn = env.byName["btn_shop_" .. Config.GOODS_ID.PERM_LV]
    local permLvLbl = env.byName["label_shopBtn_" .. Config.GOODS_ID.PERM_LV]
    assert.are.equal("EUIImage", permLvBtn.ClassName)
    assert.are.equal("MAX", permLvLbl.Text)
    assert.are.equal(UiStyle.STYLE.RESPAWN_BUY_CAPPED_BG_COLOR.r, permLvBtn.Color.r)
    assert.is_nil(env.byName["img_shopCapped_" .. Config.GOODS_ID.PERM_LV])

    local charmBtn = env.byName["btn_shop_" .. Config.GOODS_ID.RESPAWN_CHARM]
    local charmLbl = env.byName["label_shopBtn_" .. Config.GOODS_ID.RESPAWN_CHARM]
    assert.are.equal("MAX", charmLbl.Text)
    assert.are.equal(UiStyle.STYLE.RESPAWN_BUY_CAPPED_BG_COLOR.r, charmBtn.Color.r)
    assert.is_nil(env.byName["img_shopCapped_" .. Config.GOODS_ID.RESPAWN_CHARM])

    local permCntBtn = env.byName["btn_shop_" .. Config.GOODS_ID.PERM_CNT]
    local permCntLbl = env.byName["label_shopBtn_" .. Config.GOODS_ID.PERM_CNT]
    assert.are.equal("购买", permCntLbl.Text)
    assert.are.equal(UiStyle.STYLE.RESPAWN_BUY_OPEN_BG_COLOR.r, permCntBtn.Color.r)

    permLvBtn.OnClicked:Fire("p1")
    charmBtn.OnClicked:Fire("p1")
    assert.are.equal(0, #boughtGoods)

    assert.is_true(view.nodes.leftPanel.Position.x < view.nodes.rightPanel.Position.x)

    local leftSummary = env.byName.label_respawnSummary
    local midCountdown = env.byName.label_respawnCountdown
    local rightTimes = env.byName.label_respawnTimes
    assert.is_true(leftSummary.Position.y > midCountdown.Position.y)
    assert.is_true(rightTimes.Position.y > midCountdown.Position.y)
    assert.is_true(env.byName.img_respawnProgressBg.Position.y > env.byName.panel_pauseLockBanner.Position.y)

    local coinBtn = env.byName["btn_shop_" .. Config.GOODS_ID.COIN_RESPAWN]
    local keepBtn = env.byName["btn_shop_" .. Config.GOODS_ID.KEEP_RESPAWN]
    assert.is_nil(env.byName.panel_coinRespawnBorder)
    assert.is_nil(env.byName.panel_keepRespawnBorder)
    assert.are.equal("EUIImage", coinBtn.ClassName)
    assert.are.equal("EUIImage", keepBtn.ClassName)
    assert.are.equal(UiStyle.STYLE.RESPAWN_CTA_BLUE_BG_COLOR.r, coinBtn.Color.r)
    assert.are.equal(UiStyle.STYLE.RESPAWN_CTA_GOLD_BG_COLOR.r, keepBtn.Color.r)
    assert.is_true(coinBtn.Position.y > keepBtn.Position.y)
    assert.is_near(coinBtn.Size.x, keepBtn.Size.x, 1e-6)
    assert.are.equal("立即复活", env.byName.label_coinCardTitle.Text)

    env.reset_writes()
    view:UpdateRespawn(rsNormal, hudStats)
    assert.are.equal(0, env.get_write_count("label_respawnCountdown", "Text"))
    assert.are.equal(0, env.get_write_count("bar_respawnProgress", "Percent"))
    assert.are.equal(0, env.get_write_count("btn_shop_" .. Config.GOODS_ID.PERM_LV, "Color"))

    local hudZeroLoss = {
      state = Config.PLAYER_STATE.DEAD,
      bladeLevel = 1,
      bladeCount = 3,
      heldItem = "",
      permStats = permStats,
      runStats = { lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 },
    }
    view:UpdateRespawn(rsNormal, hudZeroLoss)
    assert.are.equal("本局暂无局内损失", env.byName.label_lossCompareTitle.Text)
    assert.matches("无需保级", env.byName.label_keepLossSummary.Text)

    local rsPaused = {
      kind = "respawn_state",
      visible = true,
      state = Config.PLAYER_STATE.DEAD,
      respawnRemain = 12.0,
      respawnTotal = 20.0,
      displaySeconds = 12,
      respawnCount = 36,
      permRespawnCharmCount = 12,
      permStats = permStats,
      isPaused = true,
      pauseRemain = 11.4,
    }
    view:UpdateRespawn(rsPaused, hudStats)
    assert.is_true(env.byName.panel_pauseLockBanner.Visible)
    assert.matches("11%.4s", env.byName.label_pauseLockText.Text)
    assert.is_nil(env.byName.label_pauseLockText.Text:find("支付暂停锁", 1, true))
    assert.are.equal(UiStyle.STYLE.RESPAWN_CANCEL_BG_COLOR.r, env.byName.btn_cancelPause.Color.r)

    env.byName.btn_cancelPause.OnClicked:Fire("p1")
    env.byName["btn_shop_" .. Config.GOODS_ID.PERM_CNT].OnClicked:Fire("p1")
    env.byName.btn_shopDetailConfirm.OnClicked:Fire("p1")
    env.byName["btn_shop_" .. Config.GOODS_ID.KEEP_RESPAWN].OnClicked:Fire("p1")
    assert.are.equal(1, cancelCount)
    assert.are.same({ Config.GOODS_ID.PERM_CNT, Config.GOODS_ID.KEEP_RESPAWN }, boughtGoods)

    local cancelBtn = env.byName.btn_cancelPause
    permCntBtn = env.byName["btn_shop_" .. Config.GOODS_ID.PERM_CNT]
    view:Destroy()
    assert.is_true(env.byName.mask_respawn.removed)
    assert.are.equal(0, cancelBtn.OnClicked.count())
    assert.are.equal(0, permCntBtn.OnClicked.count())
    cancelBtn.OnClicked:Fire("p1")
    permCntBtn.OnClicked:Fire("p1")
    assert.are.equal(1, cancelCount)
    assert.are.equal(2, #boughtGoods)
  end)

  it("支付暂停时触摸面板空白或恢复按钮恢复倒计时，暗幕死绑定移除且销毁后断开连接", function()
    local env = make_mock_eui_env(1920, 1080)
    local cancelCount = 0

    local view = UiRespawnShopView.new()
    view:Init({
      world = env.world,
      rootNode = env.rootNode,
      euiManager = env.euiManager,
      Vector2 = env.api.Vector2,
      Vector4 = env.api.Vector4,
      Color = env.api.Color,
      Enums = env.api.Enums,
      onCancelPause = function()
        cancelCount = cancelCount + 1
      end,
    })

    local permStats = { lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 }
    local hudStats = {
      state = Config.PLAYER_STATE.DEAD,
      killCount = 1,
      bladeLevel = 3,
      bladeCount = 4,
      permStats = permStats,
    }
    local rsUnpaused = {
      kind = "respawn_state",
      visible = true,
      state = Config.PLAYER_STATE.DEAD,
      respawnRemain = 10.0,
      respawnTotal = 16.0,
      displaySeconds = 10,
      respawnCount = 1,
      permRespawnCharmCount = 0,
      permStats = permStats,
      isPaused = false,
      pauseRemain = 0.0,
    }

    view:UpdateRespawn(rsUnpaused, hudStats)
    env.byName.panel_respawnShop.OnTouchBegan:Fire("p1")
    env.byName.scrim_respawn.OnTouchBegan:Fire("p1")
    env.byName.panel_pauseLockBanner.OnClicked:Fire("p1")
    assert.are.equal(0, cancelCount)

    local rsPaused1 = {
      kind = "respawn_state",
      visible = true,
      state = Config.PLAYER_STATE.DEAD,
      respawnRemain = 10.0,
      respawnTotal = 16.0,
      displaySeconds = 10,
      respawnCount = 1,
      permRespawnCharmCount = 0,
      permStats = permStats,
      isPaused = true,
      pauseRemain = 12.3,
    }
    view:UpdateRespawn(rsPaused1, hudStats)
    assert.is_true(env.byName.panel_pauseLockBanner.TouchEnabled)
    assert.matches("12%.3s", env.byName.label_pauseLockText.Text)
    assert.matches("点面板空白或恢复按钮", env.byName.label_pauseLockText.Text)
    assert.are.equal(0, env.byName.scrim_respawn.OnTouchBegan.count(), "暗幕 scrim 不得保留触摸绑定")

    env.byName.panel_respawnShop.OnTouchBegan:Fire("p1")
    env.byName.panel_respawnShop.OnTouchBegan:Fire("p1")
    env.byName.scrim_respawn.OnTouchBegan:Fire("p1")
    assert.are.equal(1, cancelCount)

    env.byName.panel_pauseLockBanner.OnClicked:Fire("p1")
    assert.are.equal(1, cancelCount, "同一段暂停在收到恢复回包前重复触摸或点击横幅不重复发取消")

    view:UpdateRespawn(rsUnpaused, hudStats)
    local rsPaused2 = {
      kind = "respawn_state",
      visible = true,
      state = Config.PLAYER_STATE.DEAD,
      respawnRemain = 8.0,
      respawnTotal = 16.0,
      displaySeconds = 8,
      respawnCount = 1,
      permRespawnCharmCount = 0,
      permStats = permStats,
      isPaused = true,
      pauseRemain = 9.0,
    }
    view:UpdateRespawn(rsPaused2, hudStats)
    env.byName.scrim_respawn.OnTouchBegan:Fire("p1")
    env.byName.panel_respawnShop.OnTouchBegan:Fire("p1")
    assert.are.equal(2, cancelCount)

    view:UpdateRespawn(rsUnpaused, hudStats)
    view:UpdateRespawn(rsPaused2, hudStats)
    env.byName.btn_cancelPause.OnClicked:Fire("p1")
    assert.are.equal(3, cancelCount)

    local panel = env.byName.panel_respawnShop
    local scrim = env.byName.scrim_respawn
    local banner = env.byName.panel_pauseLockBanner
    view:Destroy()
    assert.are.equal(0, panel.OnTouchBegan.count())
    assert.are.equal(0, scrim.OnTouchBegan.count())
    assert.are.equal(0, banner.OnClicked.count())
  end)
end)

describe("blade100 client UiLeaderboardView", function()
  it("2 Tab 切换、room/global 切换、10 行复用池、缺省昵称兜底、tostring 本人高亮与非法 tab 兜底", function()
    local env = make_mock_eui_env(1920, 1080)
    local selectedTabs = {}
    local selectEvents = {}

    local view = UiLeaderboardView.new()
    view:Init({
      world = env.world,
      rootNode = env.rootNode,
      euiManager = env.euiManager,
      Vector2 = env.api.Vector2,
      Vector4 = env.api.Vector4,
      Color = env.api.Color,
      Enums = env.api.Enums,
      localUserId = 1002,
      onSelectTab = function(tabKey)
        selectedTabs[#selectedTabs + 1] = tabKey
        selectEvents[#selectEvents + 1] = {
          tabKey = tabKey,
        }
      end,
    })

    assert.are.equal(0, env.get_find_count())
    env.assert_no_euilabel()
    assert.is_false(env.byName.mask_leaderboards.Visible)
    assert.is_false(view:IsOpen())

    for i = 1, 10 do
      local rowNode = env.byName["row_board_" .. i]
      assert.is_not_nil(rowNode)
      assert.is_false(rowNode.TouchEnabled)
      assert.is_false(env.byName["label_rowName_" .. i].TouchEnabled)
      assert.is_false(env.byName["label_rowScore_" .. i].TouchEnabled)
    end

    local boardState = {
      leader = { userId = "1001", name = "KingEggy" },
      boards = {
        kill = {
          room = {
            { rank = 1, userId = "1001", name = "KingEggy", score = 15, isLeader = true },
            { rank = 2, userId = "1002", name = "HeroB", score = 9 },
          },
          global = {
            { rank = 1, userId = "9001", score = 99 },
            { rank = 2, userId = "1001", score = 40 },
          },
        },
        respawn = {
          room = {
            { rank = 1, userId = "1002", name = "HeroB", score = 5 },
          },
          global = {
            { rank = 1, userId = "8888", score = 77 },
          },
        },
      },
    }

    view:UpdateLeaderboards(boardState, 1002)
    view:Open("kill")
    assert.is_true(view:IsOpen())
    assert.is_true(env.byName.mask_leaderboards.Visible)
    assert.is_true(env.byName.panel_scopeBar.Visible)
    assert.is_true(env.byName.list_boardRows.Visible)
    assert.is_nil(env.byName.panel_platformBoardHint)
    assert.is_nil(env.byName.btn_tab_contribution)
    assert.is_nil(env.byName.btn_tab_coin)
    assert.is_nil(env.byName.btn_openPlatformBoard)
    assert.are.equal("百人转刀 · 排行榜", view.nodes.titleLabel.Text)

    assert.is_true(env.byName.row_board_1.Visible)
    assert.is_true(env.byName.row_board_2.Visible)
    assert.is_false(env.byName.row_board_3.Visible)
    assert.are.equal("KingEggy", env.byName.label_rowName_1.Text)
    assert.are.equal("HeroB (你)", env.byName.label_rowName_2.Text)
    assert.are.equal(UiStyle.STYLE.ROW_SELF_BG_COLOR.r, env.byName.row_boardBg_2.Color.r)
    assert.are.equal(UiStyle.STYLE.ROW_SELF_BG_COLOR.g, env.byName.row_boardBg_2.Color.g)

    env.byName.btn_scope_global.OnClicked:Fire("p1")
    assert.are.equal("9001", env.byName.label_rowName_1.Text)
    assert.are.equal("KingEggy", env.byName.label_rowName_2.Text)

    env.byName.btn_scope_room.OnClicked:Fire("p1")
    env.byName.btn_tab_respawn.OnClicked:Fire("p1")
    assert.are.equal("HeroB (你)", env.byName.label_rowName_1.Text)
    assert.matches("5 复活", env.byName.label_rowScore_1.Text)
    assert.is_true(env.byName.bar_tabAccent_respawn.Visible)
    assert.is_false(env.byName.bar_tabAccent_kill.Visible)

    view:Open("contribution")
    assert.are.equal("respawn", view._activeTab)
    assert.is_true(env.byName.panel_scopeBar.Visible)
    assert.is_true(env.byName.list_boardRows.Visible)

    env.byName.btn_tab_kill.OnClicked:Fire("p1")
    assert.are.same({ "respawn", "kill" }, selectedTabs)
    assert.are.same({
      { tabKey = "respawn" },
      { tabKey = "kill" },
    }, selectEvents)

    env.byName.btn_closeBoards.OnClicked:Fire("p1")
    assert.is_false(view:IsOpen())
    assert.is_false(env.byName.mask_leaderboards.Visible)

    local closeBtn = env.byName.btn_closeBoards
    local tabKillBtn = env.byName.btn_tab_kill
    view:Destroy()
    assert.is_true(env.byName.mask_leaderboards.removed)
    assert.are.equal(0, closeBtn.OnClicked.count())
    assert.are.equal(0, tabKillBtn.OnClicked.count())
  end)
end)

describe("blade100 client HudController step 增强", function()
  it("战斗态 4 项倒计时按 0.1s 刻度节流递减，实时 B_*End 属性下由结束时间戳驱动且不重复扣时", function()
    local timerCalls = 0
    local hud = HudController.new({})
    hud.signals.hudTimersTick:subscribe(function()
      timerCalls = timerCalls + 1
    end)

    hud:on_state_message({
      kind = "hud_stats",
      state = Config.PLAYER_STATE.ALIVE,
      invulnerableRemain = 1.0,
      stunRemain = 0.5,
      slowRemain = 1.0,
      reforgeRemain = 0.3,
      heldItem = "Snowball",
      isInvulnerable = true,
      isStunned = true,
      isSlowed = true,
      canUseHeldItem = false,
    })

    hud:step(0.02)
    hud:step(0.02)
    assert.are.equal(0, timerCalls)

    hud:step(0.07)
    assert.are.equal(1, timerCalls)

    hud:step(0.45)
    local st = hud.signals.hudStats:now()
    assert.is_near(0.0, st.stunRemain, 1e-9)
    assert.is_false(st.isStunned)
    assert.is_true(st.canUseHeldItem)
    assert.is_near(0.0, st.reforgeRemain, 1e-9)

    local liveChanges = 0
    local liveHud = HudController.new({})
    liveHud.signals.hudTimersTick:subscribe(function()
      liveChanges = liveChanges + 1
    end)
    liveHud.signals.bladeMask:subscribe(function()
      liveChanges = liveChanges + 1
    end)
    liveHud:on_state_message({
      kind = "hud_stats",
      state = Config.PLAYER_STATE.ALIVE,
      invulnerableRemain = 2.0,
      stunRemain = 1.0,
      slowRemain = 0.0,
      reforgeRemain = 0.0,
    }, nil, 100.0)
    local liveAttrs = {
      [Config.ATTRS.INVULNERABLE_END] = 102.0,
      [Config.ATTRS.STUN_END] = 101.0,
    }
    liveHud:step_frame(100.0, nil, liveAttrs)
    assert.are.equal(0, liveChanges)
    liveHud:step_frame(100.02, 0.02, liveAttrs)
    assert.are.equal(0, liveChanges, "同一 0.1s 刻度桶内不得触发冗余重绘")
    liveHud:step_frame(100.5, 0.48, liveAttrs)
    assert.are.equal(1, liveChanges)
    local liveStats = liveHud.signals.hudStats:now()
    assert.is_near(1.5, liveStats.invulnerableRemain, 1e-9)
    assert.is_near(0.5, liveStats.stunRemain, 1e-9)
  end)

  it("阵亡态 0.05s 防空刷通知并在 isPaused 时冻结 respawnRemain 同时推进 pauseRemain", function()
    local respawnUiCalls = 0
    local hud = HudController.new({})
    hud.signals.respawnState:subscribe(function()
      respawnUiCalls = respawnUiCalls + 1
    end)
    hud.signals.respawnTick:subscribe(function()
      respawnUiCalls = respawnUiCalls + 1
    end)

    hud:on_state_message({
      kind = "respawn_state",
      serverTime = 10.0,
      visible = true,
      state = Config.PLAYER_STATE.DEAD,
      respawnRemain = 10.0,
      respawnTotal = 10.0,
      displaySeconds = 10,
      isPaused = false,
      pauseRemain = 0.0,
    })
    assert.are.equal(1, respawnUiCalls)

    hud:step(0.016)
    hud:step(0.016)
    assert.are.equal(1, respawnUiCalls)

    hud:step(0.020)
    assert.are.equal(2, respawnUiCalls)

    hud:on_state_message({
      kind = "respawn_state",
      serverTime = 12.0,
      visible = true,
      state = Config.PLAYER_STATE.DEAD,
      respawnRemain = 8.0,
      respawnTotal = 10.0,
      displaySeconds = 8,
      isPaused = true,
      pauseRemain = 15.0,
    })
    assert.are.equal(3, respawnUiCalls)

    hud:step(0.02)
    assert.are.equal(3, respawnUiCalls)
    assert.is_near(8.0, hud.signals.respawnState:now().respawnRemain, 1e-9)

    hud:step(0.15)
    assert.are.equal(4, respawnUiCalls)
    local pausedRs = hud.signals.respawnState:now()
    assert.is_near(8.0, pausedRs.respawnRemain, 1e-9)
    assert.is_near(14.83, pausedRs.pauseRemain, 1e-6)
  end)

  it("移动端 HUD 专项：属性板收展、生命环闪色与跳字、环心字号适配且无残留旧刀数文案", function()
    local env = make_mock_eui_env(1920, 1080)
    local hudView = UiHudView.new()
    hudView:Init({
      world = env.world,
      rootNode = env.rootNode,
      euiManager = env.euiManager,
      api = env.api,
      localUserId = "p1",
    })

    assert.is_false(hudView:IsStatsExpanded())
    assert.is_false(env.byName.panel_statsGrid.Visible)
    env.byName.btn_statsToggle.OnClicked:Fire("p1")
    assert.is_true(hudView:IsStatsExpanded())
    assert.is_true(env.byName.panel_statsGrid.Visible)
    env.byName.btn_statsToggle.OnClicked:Fire("p1")
    assert.is_false(hudView:IsStatsExpanded())
    assert.is_false(env.byName.panel_statsGrid.Visible)

    hudView:UpdateHud({
      state = Config.PLAYER_STATE.ALIVE,
      health = 100,
      maxHealth = 100,
      bladeCount = 3,
      aliveBladeCount = 3,
    }, 7, 1.0)
    assert.is_false(env.byName.label_hpDelta.Visible)

    hudView:UpdateHud({
      state = Config.PLAYER_STATE.ALIVE,
      health = 75,
      maxHealth = 100,
      bladeCount = 3,
      aliveBladeCount = 3,
    }, 7, 1.1)
    assert.is_true(env.byName.label_hpDelta.Visible)
    assert.are.equal("-25", env.byName.label_hpDelta.Text)
    assert.is_true(env.byName.bar_hpFlash.Visible)
    assert.are.equal(UiStyle.COLOR.HP_FLASH_DAMAGE[1], env.byName.bar_hpFlash.Color.r)
    assert.is_near(75, env.byName.bar_hp.Percent, 1e-6)
    assert.is_near(100, env.byName.bar_hpGhost.Percent, 1e-6)

    hudView:Step(2.5, 1.4)
    assert.is_near(75, env.byName.bar_hpGhost.Percent, 1e-6)
    assert.is_false(env.byName.bar_hpFlash.Visible)
    assert.are.equal(UiStyle.STYLE.HP_RING_BG_COLOR.r, env.byName.img_hpBg.Color.r)
    assert.is_false(env.byName.label_hpDelta.Visible)

    hudView:UpdateHud({
      state = Config.PLAYER_STATE.ALIVE,
      health = 90,
      maxHealth = 100,
      bladeCount = 3,
      aliveBladeCount = 3,
    }, 7, 2.6)
    assert.is_true(env.byName.label_hpDelta.Visible)
    assert.are.equal("+15", env.byName.label_hpDelta.Text)
    assert.is_true(env.byName.bar_hpFlash.Visible)
    assert.are.equal(UiStyle.COLOR.HP_FLASH_HEAL[2], env.byName.bar_hpFlash.Color.g)

    for _, node in ipairs(env.created) do
      if node.ClassName == "EUITextLabel" and node.FontSize ~= nil then
        local name = tostring(node.Name or "")
        local isStatCellLabel = name:match("^label_statName_") ~= nil
          or name:match("^label_stat_") ~= nil
          or name:match("^label_statCap_") ~= nil
          or name:match("^label_statPlus_") ~= nil
          or name:match("^label_statDetail") ~= nil
        if node.Parent == env.byName.panel_hudCenter or name == "label_leaderTag" then
          local minimum = name == "label_hudMeta" and 9 or 14
          assert.is_true(node.FontSize >= minimum and node.FontSize <= node.Size.y, "环心字号不适配：" .. name)
        elseif isStatCellLabel then
          local rowH = node.Size and node.Size.y or math.huge
          assert.is_true(node.FontSize >= 11 and node.FontSize <= rowH + 1e-4,
            "属性格字号须满足行高防裁切范围 [11, rowH]: " .. name .. "=" .. tostring(node.FontSize) .. " rowH=" .. tostring(rowH))
        else
          assert.is_true(node.FontSize >= 20, "字号低于 20px: " .. name .. "=" .. tostring(node.FontSize))
        end
      end
      if type(node.Text) == "string" then
        assert.is_nil(node.Text:find("存活", 1, true), "发现残留“存活”文案: " .. tostring(node.Name) .. "=" .. node.Text)
      end
    end

    hudView:Destroy()
  end)

  it("UiStyle.STAT_META 上限文案与 Config 单源配置严格一致", function()
    local expectedMaxLabels = {
      lv   = string.format("%d", math.floor(Stats.blade_max_dur(Config.MAX_LEVEL) + 0.5)),
      cnt  = string.format("%d把", Config.MAX_BLADE_COUNT),
      spd  = string.format("%d°/s", Config.MAX_BLADE_SPEED_DEG),
      len  = string.format("%.1fm", Config.MAX_BLADE_LENGTH),
      move = string.format("Lv.%d", Config.BASE_LEVEL + Config.MAX_MOVE_STEPS),
      hp   = string.format("%dHP", Config.MAX_HEALTH_CAP),
    }

    assert.are.equal(6, #UiStyle.STAT_META)
    for _, meta in ipairs(UiStyle.STAT_META) do
      assert.is_not_nil(expectedMaxLabels[meta.key], "未知 STAT_META.key: " .. tostring(meta.key))
      assert.are.equal(expectedMaxLabels[meta.key], meta.maxLabel, "maxLabel 与 Config 不一致: " .. tostring(meta.key))
    end
  end)

  it("UiLeaderboardView 仅按服务端下发的榜首判定显示“榜首”标签，0 击杀第 1 名不标榜首", function()
    local env = make_mock_eui_env(1920, 1080)
    local view = UiLeaderboardView.new()
    view:Init({
      world = env.world,
      rootNode = env.rootNode,
      euiManager = env.euiManager,
      Vector2 = env.api.Vector2,
      Vector4 = env.api.Vector4,
      Color = env.api.Color,
      Enums = env.api.Enums,
      localUserId = 1001,
    })

    view:UpdateLeaderboards({
      leader = nil,
      leaderUserId = nil,
      boards = {
        kill = {
          room = {
            { rank = 1, userId = "1001", name = "ZeroSelf", score = 0, isLeader = false },
            { rank = 2, userId = "1002", name = "ZeroOther", score = 0, isLeader = false },
          },
          global = {},
        },
        respawn = { room = {}, global = {} },
      },
    }, 1001)
    view:Open("kill")
    assert.are.equal("我", env.byName.label_rowTag_1.Text)
    assert.are.equal("", env.byName.label_rowTag_2.Text)

    view:UpdateLeaderboards({
      leader = nil,
      leaderUserId = nil,
      boards = {
        kill = {
          room = {
            { rank = 1, userId = "1002", name = "ZeroOther", score = 0, isLeader = false },
            { rank = 2, userId = "1001", name = "ZeroSelf", score = 0, isLeader = false },
          },
          global = {},
        },
        respawn = { room = {}, global = {} },
      },
    }, 1001)
    assert.are.equal("", env.byName.label_rowTag_1.Text)
    assert.are.equal("我", env.byName.label_rowTag_2.Text)

    view:UpdateLeaderboards({
      leader = { userId = "1002", name = "KingEggy", killCount = 1 },
      leaderUserId = "1002",
      boards = {
        kill = {
          room = {
            { rank = 1, userId = "1002", name = "KingEggy", score = 1, isLeader = true },
            { rank = 2, userId = "1001", name = "ZeroSelf", score = 0, isLeader = false },
          },
          global = {},
        },
        respawn = { room = {}, global = {} },
      },
    }, 1001)
    assert.are.equal("榜首", env.byName.label_rowTag_1.Text)
    assert.are.equal("我", env.byName.label_rowTag_2.Text)

    view:Destroy()
  end)
end)

describe("blade100 client UiRespawnShopView runtime truth", function()
  local function make_view_with_quote(getGoodsQuote)
    local env = make_mock_eui_env(1920, 1080)
    local view = UiRespawnShopView.new()
    view:Init({
      world = env.world,
      rootNode = env.rootNode,
      euiManager = env.euiManager,
      Vector2 = env.api.Vector2,
      Vector4 = env.api.Vector4,
      Color = env.api.Color,
      Enums = env.api.Enums,
      getGoodsQuote = getGoodsQuote,
    })
    local permStats = { lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 }
    local hudStats = {
      state = Config.PLAYER_STATE.DEAD,
      bladeLevel = 1,
      bladeCount = 1,
      permStats = permStats,
      runStats = { lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 },
    }
    return env, view, hudStats, permStats
  end

  it("减时卡「本次等待」与顶栏总等待同源读取 respawnTotal，覆盖 1s/0.5s 下限、已耗时购卡且逐帧倒计时不跳字", function()
    local env, view, hudStats, permStats = make_view_with_quote(nil)
    local charmCard = view.nodes.shopCards[Config.GOODS_ID.RESPAWN_CHARM]
    local cdSubLabel = env.byName.label_respawnCountdownSub

    view:UpdateRespawn({
      visible = true,
      state = Config.PLAYER_STATE.DEAD,
      respawnRemain = 1.0,
      respawnTotal = 1.0,
      displaySeconds = 1,
      respawnCount = 2,
      permRespawnCharmCount = 12,
      permStats = permStats,
    }, hudStats)
    assert.are.equal("1s → 1s", charmCard.totalLabel.Text)
    assert.are.equal("后免费复活（总 1s）", cdSubLabel.Text)

    view:UpdateRespawn({
      visible = true,
      state = Config.PLAYER_STATE.DEAD,
      respawnRemain = 0.5,
      respawnTotal = 0.5,
      displaySeconds = 1,
      respawnCount = 0,
      permRespawnCharmCount = 2,
      permStats = permStats,
    }, hudStats)
    assert.are.equal("0.5s → 0.5s", charmCard.totalLabel.Text)
    assert.are.equal("后免费复活（总 0.5s）", cdSubLabel.Text)

    view:UpdateRespawn({
      visible = true,
      state = Config.PLAYER_STATE.DEAD,
      respawnRemain = 0.5,
      respawnTotal = 6.5,
      displaySeconds = 1,
      respawnCount = 0,
      permRespawnCharmCount = 1,
      permStats = permStats,
    }, hudStats)
    assert.are.equal("0.5s → 0.5s", charmCard.totalLabel.Text)
    assert.are.equal("后免费复活（总 6.5s）", cdSubLabel.Text)

    local hud = HudController.new({
      localUserId = "p1",
      respawn_hud_memo = UiRespawnShopView.respawn_hud_memo,
    })
    local function sync_from_hud()
      view:UpdateRespawn(hud.signals.respawnState:now(), hud.signals.hudStats:now() or hudStats)
    end
    hud.signals.respawnState:subscribe(sync_from_hud)
    hud.signals.respawnTick:subscribe(sync_from_hud)
    hud:on_state_message({
      kind = "respawn_state",
      serverTime = 10.0,
      visible = true,
      state = Config.PLAYER_STATE.DEAD,
      respawnRemain = 8.0,
      respawnTotal = 8.0,
      displaySeconds = 8,
      respawnCount = 0,
      permRespawnCharmCount = 0,
      permStats = permStats,
    })
    assert.are.equal("8s → 3s", charmCard.totalLabel.Text)
    assert.are.equal("后免费复活（总 8s）", cdSubLabel.Text)

    env.reset_writes()
    hud:step(0.1)
    hud:step(2.2)
    assert.are.equal("6s", env.byName.label_respawnCountdown.Text)
    assert.is_truthy(charmCard.totalLabel.Text:match("^5%.%ds → 0%.%ds$"))

    hud:destroy()
    view:Destroy()
  end)

  it("减时卡与减时详情保留 0.5s 精度且同一格式化桶内多次 tick 零格式化并复用缓存字符串", function()
    local _, view, hudStats = make_view_with_quote(nil)
    view:OpenDetail(Config.GOODS_ID.RESPAWN_CHARM)
    local baseRs = {
      visible = true,
      state = Config.PLAYER_STATE.DEAD,
      respawnRemain = 8.04,
      respawnTotal = 10.0,
      displaySeconds = 9,
      respawnCount = 1,
      permRespawnCharmCount = 1,
      isPaused = false,
      pauseRemain = 0.0,
    }
    view:UpdateRespawn(baseRs, hudStats)

    local origFormat = string.format
    local origTostring = tostring
    local formatCalls, numToStringCalls = 0, 0
    local function restore()
      rawset(string, "format", origFormat)
      _G.tostring = origTostring
    end
    rawset(string, "format", function(...)
      formatCalls = formatCalls + 1
      return origFormat(...)
    end)
    _G.tostring = function(v, ...)
      if type(v) == "number" then
        numToStringCalls = numToStringCalls + 1
      end
      return origTostring(v, ...)
    end
    local ok, err = pcall(function()
      local sameBucket = { 8.04, 8.03, 8.02, 8.01 }
      for i = 1, 12 do
        local rs = setmetatable({ respawnRemain = sameBucket[(i % 4) + 1] }, { __index = baseRs })
        view:UpdateRespawnTick(rs, hudStats)
      end
      assert.are.equal(0, formatCalls, "同一十分之一秒桶内不得重复 string.format")
      assert.are.equal(0, numToStringCalls, "同一十分之一秒桶内不得重复 tostring")

      formatCalls = 0
      local crossRs = setmetatable({ respawnRemain = 7.94 }, { __index = baseRs })
      view:UpdateRespawnTick(crossRs, hudStats)
      assert.is_true(formatCalls <= 2, "跨桶只格式化前后两个时间值，实际 format=" .. tostring(formatCalls))
    end)
    restore()
    if not ok then
      error(err, 2)
    end
    local charmCard = view.nodes.shopCards[Config.GOODS_ID.RESPAWN_CHARM]
    assert.matches("7%.9s", charmCard.totalLabel.Text)
    view:Destroy()
  end)

  it("复活按钮按 quote.currency 切换货币图标，无报价时隐藏图标并保持合法 URI 与标题居中", function()
    local env, view, hudStats, permStats = make_view_with_quote(function(goodsId)
      if goodsId == Config.GOODS_ID.COIN_RESPAWN then return { amount = 100, currency = "gold" } end
      if goodsId == Config.GOODS_ID.KEEP_RESPAWN then return { amount = 5, currency = "gallery" } end
      return nil
    end)
    local coinBtn = env.byName["btn_shop_" .. Config.GOODS_ID.COIN_RESPAWN]
    local keepBtn = env.byName["btn_shop_" .. Config.GOODS_ID.KEEP_RESPAWN]
    assert.is_false(view.nodes.coinIcon.Visible)
    assert.is_false(view.nodes.keepIcon.Visible)
    assert.is_false(view.nodes.coinPriceLabel.Visible)
    assert.is_false(view.nodes.keepPriceLabel.Visible)
    assert.matches("^official://image/%d+$", view.nodes.coinIcon.Image)
    assert.matches("^official://image/%d+$", view.nodes.keepIcon.Image)
    assert.is_near(coinBtn.Size.x * 0.5, env.byName.label_coinCardTitle.Position.x, 1e-3)
    assert.is_near(keepBtn.Size.x * 0.5, env.byName.label_keepCardTitle.Position.x, 1e-3)

    view:UpdateRespawn({
      visible = true,
      state = Config.PLAYER_STATE.DEAD,
      respawnRemain = 8.0,
      respawnTotal = 8.0,
      displaySeconds = 8,
      respawnCount = 0,
      permRespawnCharmCount = 0,
      permStats = permStats,
    }, hudStats)
    assert.are.equal(UiStyle.STYLE.ASSET_GOLD_BEAN, view.nodes.coinIcon.Image)
    assert.are.equal(UiStyle.STYLE.ASSET_GALLERY_COIN, view.nodes.keepIcon.Image)
    assert.is_true(view.nodes.coinIcon.Visible)
    assert.is_true(view.nodes.keepIcon.Visible)
    assert.are.equal("立即复活", env.byName.label_coinCardTitle.Text)
    assert.are.equal("保级复活", env.byName.label_keepCardTitle.Text)
    assert.is_true(view.nodes.coinPriceLabel.Visible)
    assert.is_true(view.nodes.keepPriceLabel.Visible)
    assert.are.equal("100", view.nodes.coinPriceLabel.Text)
    assert.are.equal("5", view.nodes.keepPriceLabel.Text)
    assert.is_true(env.byName.label_coinCardTitle.Position.x < coinBtn.Size.x * 0.5)
    assert.is_true(env.byName.label_keepCardTitle.Position.x < keepBtn.Size.x * 0.5)

    view.ctx.getGoodsQuote = nil
    view:UpdateRespawn({
      visible = true,
      state = Config.PLAYER_STATE.DEAD,
      respawnRemain = 8.0,
      respawnTotal = 8.0,
      displaySeconds = 8,
      respawnCount = 0,
      permRespawnCharmCount = 0,
      permStats = permStats,
    }, hudStats)
    assert.is_false(view.nodes.coinIcon.Visible)
    assert.is_false(view.nodes.keepIcon.Visible)
    assert.is_false(view.nodes.coinPriceLabel.Visible)
    assert.is_false(view.nodes.keepPriceLabel.Visible)
    assert.are.equal("", view.nodes.coinPriceLabel.Text)
    assert.are.equal("", view.nodes.keepPriceLabel.Text)
    assert.matches("^official://image/%d+$", view.nodes.coinIcon.Image)
    assert.matches("^official://image/%d+$", view.nodes.keepIcon.Image)
    assert.are.equal("立即复活", env.byName.label_coinCardTitle.Text)
    assert.are.equal("保级复活", env.byName.label_keepCardTitle.Text)
    assert.is_near(coinBtn.Size.x * 0.5, env.byName.label_coinCardTitle.Position.x, 1e-3)
    assert.is_near(keepBtn.Size.x * 0.5, env.byName.label_keepCardTitle.Position.x, 1e-3)

    view:ApplyLayout(1440, 1080)
    assert.is_near(coinBtn.Size.x * 0.5, env.byName.label_coinCardTitle.Position.x, 1e-3)
    assert.is_near(keepBtn.Size.x * 0.5, env.byName.label_keepCardTitle.Position.x, 1e-3)
    view:Destroy()
  end)

  it("属性行与加号热区独立：点行只查看不购买、点加号预览并确认购买，销毁时解绑", function()
    local env = make_mock_eui_env(1920, 1080)
    local hudView = UiHudView.new()
    local bought = {}
    assert.is_true(hudView:Init({
      world = env.world,
      rootNode = env.rootNode,
      euiManager = env.euiManager,
      api = env.api,
      onBuyShopItem = function(goodsId)
        bought[#bought + 1] = goodsId
      end,
    }))

    env.byName.btn_statsToggle.OnClicked:Fire("p1")
    assert.is_true(env.byName.panel_statsGrid.Visible)

    for _, meta in ipairs(UiStyle.STAT_META) do
      local card = env.byName["panel_stat_" .. meta.key]
      local inner = env.byName["panel_stat_" .. meta.key .. "_inner"]
      local row = env.byName["btn_statRow_" .. meta.key]
      local plus = env.byName["btn_statPlus_" .. meta.key]
      assert.is_false(card.TouchEnabled, "属性格外框不承担热区: " .. meta.key)
      assert.is_false(inner.TouchEnabled)
      assert.is_true(row.TouchEnabled, "属性行须开启触摸: " .. meta.key)
      assert.is_true(plus.TouchEnabled, "独立加号须开启触摸: " .. meta.key)
      row.OnTouchBegan:Fire("p1")
      assert.are.equal(UiStyle.STYLE.ICE_CARD_PRESS_COLOR.r, inner.Color.r)
      row.OnTouchEnded:Fire("p1")
      assert.are.equal(UiStyle.STYLE.ICE_CARD_BG_COLOR.r, inner.Color.r)
      row.OnClicked:Fire("p1")
      assert.is_false(env.byName.panel_statDetail.Visible)
    end
    assert.are.equal(0, #bought, "点属性行不得购买")

    for idx, meta in ipairs(UiStyle.STAT_META) do
      env.byName["btn_statPlus_" .. meta.key].OnClicked:Fire("p1")
      assert.is_true(env.byName.panel_statDetail.Visible)
      assert.are.equal(meta.icon, env.byName.img_statDetailIcon.Image)
      assert.are.equal(idx - 1, #bought, "点加号只预览不直接购买")
      env.byName.btn_statDetailConfirm.OnClicked:Fire("p1")
      assert.are.equal(idx, #bought)
      assert.are.equal(meta.goodsId, bought[idx])
      env.byName.btn_statDetailCancel.OnClicked:Fire("p1")
    end

    hudView:Destroy()
    env.byName.btn_statRow_lv.OnClicked:Fire("p1")
    env.byName.btn_statPlus_lv.OnClicked:Fire("p1")
    env.byName.btn_statDetailConfirm.OnClicked:Fire("p1")
    assert.are.equal(#UiStyle.STAT_META, #bought)
  end)

  it("教学期间展示单行提示、保护倒计时与跳过按钮，收起排行和属性详情，结束后恢复", function()
    local env = make_mock_eui_env(1920, 1080)
    local skipCalls = 0
    local relearnCalls = 0
    local hudView = UiHudView.new()
    hudView:Init({
      world = env.world,
      rootNode = env.rootNode,
      euiManager = env.euiManager,
      api = env.api,
      localUserId = "p1",
      onSkipTutorial = function()
        skipCalls = skipCalls + 1
      end,
      onRelearnTutorial = function()
        relearnCalls = relearnCalls + 1
      end,
    })

    hudView:UpdateTutorial({
      kind = "tutorial_progress",
      serverTime = 10.0,
      status = "active",
      step = "move",
      active = true,
      finished = false,
      protectionRemain = 20.0,
      hint = "拖动摇杆，靠近冰块",
      canSkip = true,
      relearnAvailable = false,
    }, 10.0)

    assert.is_true(env.byName.panel_tutorialBanner.Visible)
    assert.are.equal("拖动摇杆，靠近冰块", env.byName.label_tutorialHint.Text)
    assert.is_true(env.byName.label_tutorialProtection.Text:find("20", 1, true) ~= nil)
    assert.is_true(env.byName.label_tutorialProtection.Text:find("保护", 1, true) ~= nil)
    assert.is_true(env.byName.btn_skipTutorial.Visible)
    assert.are.equal("跳过", env.byName.label_skipTutorial.Text)
    assert.is_false(env.byName.panel_miniBoard.Visible)
    assert.is_false(env.byName.btn_statsToggle.Visible)
    assert.is_false(env.byName.panel_statsGrid.Visible)
    assert.is_false(hudView:IsStatsExpanded())
    assert.is_false(hudView:SetStatsExpanded(true))
    assert.is_false(env.byName.panel_statsGrid.Visible)

    env.byName.btn_skipTutorial.OnClicked:Fire("p1")
    assert.are.equal(1, skipCalls)

    hudView:Step(11.0, 1.0)
    assert.is_true(env.byName.label_tutorialProtection.Text:find("19", 1, true) ~= nil)

    hudView:UpdateTutorial({
      kind = "tutorial_progress",
      serverTime = 11.0,
      status = "active",
      step = "break_ice",
      active = true,
      finished = false,
      protectionRemain = 15.0,
      hint = "让旋转的刀碰到冰块！",
      canSkip = true,
      event = "step_completed",
      completedStep = "move",
      nextStep = "break_ice",
      feedback = "移动完成！",
      feedbackUntil = 12.6,
    }, 11.0)
    assert.are.equal("让旋转的刀碰到冰块！", env.byName.label_tutorialHint.Text)
    assert.is_true(env.byName.label_tutorialFeedback.Visible)
    assert.are.equal("移动完成！", env.byName.label_tutorialFeedback.Text)
    assert.is_false(env.byName.panel_miniBoard.Visible)

    hudView:Step(12.7, 0.1)
    assert.is_false(env.byName.label_tutorialFeedback.Visible)

    hudView:UpdateTutorial({
      kind = "tutorial_progress",
      serverTime = 12.7,
      status = "skipped",
      step = "break_ice",
      active = false,
      finished = true,
      skipped = true,
      protectionRemain = 0.0,
      hint = "让旋转的刀碰到冰块！",
      canSkip = false,
      relearnAvailable = true,
      event = "skipped",
      feedback = "已跳过教学",
      feedbackUntil = 14.3,
    }, 12.7)
    assert.is_false(env.byName.panel_tutorialBanner.Visible)
    assert.is_true(env.byName.panel_miniBoard.Visible)
    assert.is_true(env.byName.btn_statsToggle.Visible)
    assert.is_false(env.byName.btn_skipTutorial.Visible)
    assert.is_true(env.byName.btn_relearnTutorial.Visible)
    assert.are.equal("重学教学", env.byName.label_relearnTutorial.Text)
    env.byName.btn_relearnTutorial.OnClicked:Fire("p1")
    assert.are.equal(1, relearnCalls)
    env.byName.btn_statsToggle.OnClicked:Fire("p1")
    assert.is_true(hudView:IsStatsExpanded())
    assert.is_true(env.byName.panel_statsGrid.Visible)

    hudView:Destroy()
  end)
end)
