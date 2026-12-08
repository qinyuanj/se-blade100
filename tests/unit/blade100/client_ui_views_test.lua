local Config = require("common.kernel.api").Config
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
      shieldRemain = 3.2,
      stunRemain = 0,
      slowRemain = 0,
      reforgeRemain = 0,
      heldItem = "Teleport",
      canUseHeldItem = true,
      killCount = 4,
      isLeader = true,
      caps = { bladeLevel = false, bladeCount = false, bladeSpeed = false, bladeLength = false, walkSpeed = false, maxHealth = false },
    }
    view:UpdateHud(stats, 23, 10.0) -- 0b10111
    assert.are.equal(0, env.get_find_count())

    -- 脏检查：重复下发完全相同的状态，不应重复写入属性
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

    -- 点击回调生效
    local useBtn = env.byName.btn_useHeldItem
    local openBtn = env.byName.btn_openBoards
    useBtn.OnClicked:Fire("p1")
    openBtn.OnClicked:Fire("p1")
    assert.are.equal(1, useCount)
    assert.are.equal(1, boardOpenCount)

    -- Destroy 后断开信号并 RemoveFromParent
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

  it("逐位渲染 B_Mask 刀槽缺口、0 刀 3s 重铸环、控制独立倒计时、6 项 MAX 印记与主动道具禁用", function()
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

    -- 1) 5 把刀槽，掩码 0b10101 = 21（槽位 1,3,5 存活，2,4 碎裂）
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
      shieldRemain = 4.2,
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
    assert.are.equal("1", env.byName.label_bladeSlot_1.Text)
    assert.is_true(env.byName.img_bladeSlot_2.Opacity < 0.8)
    assert.are.equal("✕", env.byName.label_bladeSlot_2.Text)
    assert.is_near(1.0, env.byName.img_bladeSlot_3.Opacity, 1e-6)
    assert.is_true(env.byName.img_bladeSlot_4.Opacity < 0.8)
    assert.is_near(1.0, env.byName.img_bladeSlot_5.Opacity, 1e-6)

    assert.is_false(env.byName.panel_reforge.Visible)
    assert.is_true(env.byName.label_bladeAlive.Visible)
    assert.are.equal("刀数 3/5", env.byName.label_bladeAlive.Text)

    -- 3 个控制胶囊独立倒计时且横向错开
    assert.is_true(env.byName.panel_ctrlShield.Visible)
    assert.matches("4%.2s", env.byName.panel_ctrlShield_label.Text)
    assert.is_true(env.byName.panel_ctrlStun.Visible)
    assert.matches("2%.1s", env.byName.panel_ctrlStun_label.Text)
    assert.is_true(env.byName.panel_ctrlSlow.Visible)
    assert.matches("7%.5s", env.byName.panel_ctrlSlow_label.Text)
    assert.is_true(env.byName.panel_ctrlShield.Position.x < env.byName.panel_ctrlStun.Position.x)
    assert.is_true(env.byName.panel_ctrlStun.Position.x < env.byName.panel_ctrlSlow.Position.x)

    -- 1A 左侧 6 微标 & MAX 印记
    assert.is_true(env.byName.badge_statCap_lv.Visible)
    assert.is_false(env.byName.badge_statCap_cnt.Visible)
    assert.is_true(env.byName.badge_statCap_spd.Visible)
    assert.is_false(env.byName.badge_statCap_len.Visible)
    assert.is_true(env.byName.badge_statCap_move.Visible)
    assert.is_false(env.byName.badge_statCap_hp.Visible)

    -- 4B 主动道具中文名/图标/眩晕禁用
    assert.are.equal("震撼弹", env.byName.label_heldItem.Text)
    assert.are.equal(UiStyle.HELD_ITEM_META.Flashbang.icon, env.byName.img_heldItemIcon.Image)
    assert.is_true(env.byName.btn_useHeldItem.Disabled)
    assert.is_true(env.byName.badge_heldLock.Visible)

    -- 2) 0 刀触发 3s 扇形重铸环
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
    assert.is_near(50.0, env.byName.ring_reforge.Percent, 1e-6)
    assert.are.equal("1.5s", env.byName.label_reforge.Text)
    assert.is_false(env.byName.label_bladeAlive.Visible)
    assert.are.equal("传送符", env.byName.label_heldItem.Text)
    assert.is_false(env.byName.btn_useHeldItem.Disabled)
    assert.is_false(env.byName.badge_heldLock.Visible)

    -- 3) 恢复 1 把刀后收起重铸环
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

    -- 4) MAJOR-2 回归：hudStats.aliveBladeCount 滞后为 5，但实时 maskOverride = 0 时优先按 maskOverride 重算存活刀数并触发重铸环
    view:UpdateHud({
      state = Config.PLAYER_STATE.ALIVE,
      bladeLevel = 6,
      bladeMaxDur = 54,
      bladeCount = 5,
      aliveBladeCount = 5, -- 故意给滞后的旧值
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
      aliveBladeCount = 5, -- 故意给滞后的旧值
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

    -- 榜首箭：原始坐标在左下摇杆内部 (10, 10)，必须被推出摇杆区并低于 topSafeY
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

    -- 右上迷你榜刷新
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

    -- 高优事件走 panel_fxBanner，1.8s 后 Step 自动隐藏
    view:PushFxEvent({ type = "player_kill", killerId = "p1", isDoubleKill = true }, "p1", 10.0)
    assert.is_true(env.byName.panel_fxBanner.Visible)
    assert.matches("双杀", env.byName.label_fxBanner.Text)
    assert.are.equal(0, #tips)

    view:Step(11.0)
    assert.is_true(env.byName.panel_fxBanner.Visible)
    view:Step(11.85)
    assert.is_false(env.byName.panel_fxBanner.Visible)

    -- control_applied(stun) 高优走播报条，control_applied(slow) 低优走 tips
    view:PushFxEvent({ type = "control_applied", targetId = "p1", controlKind = "stun" }, "p1", 12.0)
    assert.is_true(env.byName.panel_fxBanner.Visible)
    assert.are.equal("眩晕", env.byName.label_fxBannerTag.Text)
    view:Step(14.0)
    assert.is_false(env.byName.panel_fxBanner.Visible)

    view:PushFxEvent({ type = "control_applied", targetId = "p1", controlKind = "slow" }, "p1", 14.0)
    assert.are.equal(1, #tips)
    assert.matches("减速", tips[1].msg)

    -- 低优高频事件 0.8s 冷却节流；ice_break 按 dropKind 独立节流
    view:PushFxEvent({ type = "blade_break", ownerId = "p1", remainingBlades = 4 }, "p1", 20.0)
    view:PushFxEvent({ type = "blade_break", ownerId = "p1", remainingBlades = 3 }, "p1", 20.4) -- 被节流
    view:PushFxEvent({ type = "blade_break", ownerId = "p1", remainingBlades = 2 }, "p1", 20.85) -- 放行
    assert.are.equal(3, #tips)

    view:PushFxEvent({ type = "ice_break", killerId = "p1", dropId = "drop_18", dropKind = "upgrade", rewardKind = "upgrade", rewardId = "blade_level", dropType = 1 }, "p1", 30.0)
    view:PushFxEvent({ type = "ice_break", killerId = "p1", dropId = "drop_19", dropKind = "held", rewardKind = "held", rewardId = "Snowball" }, "p1", 30.0) -- 不同 dropKind 不互相阻塞
    view:PushFxEvent({ type = "ice_break", killerId = "p1", dropId = "drop_20", dropKind = "upgrade", rewardKind = "upgrade", rewardId = "blade_count", dropType = 2 }, "p1", 30.2) -- 同 dropKind 被节流
    assert.are.equal(5, #tips)
    assert.are.equal("破冰掉落：刀攻耐久+10", tips[4].msg)
    assert.are.equal("破冰掉落：冰雪球", tips[5].msg)
    assert.is_nil(tips[4].msg:find("drop_", 1, true))
    assert.is_nil(tips[5].msg:find("drop_", 1, true))

    -- 拾取世界掉落物弹出正式道具名提示（不泄露 drop_xx）
    view:PushFxEvent({ type = "loot_drop_pickup", userId = "p1", dropId = "drop_18", rewardKind = "upgrade", rewardId = "blade_level", dropType = 1 }, "p1", 30.1)
    view:PushFxEvent({ type = "loot_drop_pickup", userId = "p1", dropId = "drop_19", rewardKind = "held", rewardId = "Teleport" }, "p1", 30.1)
    assert.are.equal(7, #tips)
    assert.are.equal("拾取强化：刀攻耐久+10", tips[6].msg)
    assert.are.equal("拾取道具：传送符", tips[7].msg)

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

    -- 初始满血：主血条与 Ghost Bar 均对齐 100%
    view:UpdateHud(make_stats(200, 200), 15, 1.0)
    assert.is_near(100.0, env.byName.bar_hp.Percent, 1e-6)
    assert.is_near(100.0, env.byName.bar_hpGhost.Percent, 1e-6)

    -- 受击掉血至 40%：主血条立即跌落，Ghost Bar 在滞留期（0.28s）内停留在高位
    view:UpdateHud(make_stats(80, 200), 15, 1.0)
    assert.is_near(40.0, env.byName.bar_hp.Percent, 1e-6)
    assert.is_near(100.0, env.byName.bar_hpGhost.Percent, 1e-6)

    view:Step(1.20, 0.20)
    assert.is_near(100.0, env.byName.bar_hpGhost.Percent, 1e-6, "滞留期内 Ghost Bar 应维持原高位")

    -- 超过滞留期后按步进平滑追赶（约 55%/s）
    view:Step(1.48, 0.28)
    assert.is_true(env.byName.bar_hpGhost.Percent > 40.0 and env.byName.bar_hpGhost.Percent < 100.0,
      "超过滞留期后 Ghost Bar 应开始平滑追赶")

    -- 继续推进直至完全追平主血条
    view:Step(2.00, 0.52)
    view:Step(2.60, 0.60)
    assert.is_near(40.0, env.byName.bar_hpGhost.Percent, 1e-6)

    -- 追平静止后继续 Step 不应再触发冗余属性写入
    env.reset_writes()
    view:Step(2.70, 0.10)
    view:Step(2.85, 0.15)
    view:Step(3.00, 0.15)
    assert.are.equal(0, env.get_write_count("bar_hpGhost", "Percent"), "Ghost Bar 静态后须零冗余写入")

    -- 再次掉血并进入追赶后，回血/复活高于当前 Ghost 值时立即同步，绝不反向拖影
    view:UpdateHud(make_stats(40, 200), 15, 3.0)
    assert.is_near(20.0, env.byName.bar_hp.Percent, 1e-6)
    assert.is_near(40.0, env.byName.bar_hpGhost.Percent, 1e-6)

    view:Step(3.40, 0.40) -- Ghost 下滑至约 33.4%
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

    -- 1) 本地受击 player_hit：激活方向加权红晕 + 红色 FCT，且不再弹纯文本受击 ShowTips / Banner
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

    -- Step 推进：红晕衰减、FCT 上浮，衰减完毕后归零隐藏
    view:Step(10.2, 0.2)
    assert.is_true(env.byName.img_hitVignetteRight.Opacity < initRightOp)
    assert.is_true(vicFct.Position.y > spawnY, "EggyUI +Y 向上漂浮")

    view:Step(10.8, 0.6)
    for _, name in ipairs(vignetteNames) do
      assert.is_false(env.byName[name].Visible)
      assert.is_near(0.0, env.byName[name].Opacity, 1e-6)
    end
    assert.is_false(vicFct.Visible)

    -- 2) 路人事件完全忽略，不激活红晕也不占用 FCT 槽位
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

    -- 3) 本地攻击轻击/重击、敲冰、断刀与击杀均能从对象池弹出对应 FCT
    view:PushFxEvent({ type = "player_hit", attackerId = "p1", victimId = "e1", damage = 12, maxHealth = 100 }, nil, 14.0)
    view:PushFxEvent({ type = "player_hit", attackerId = "p1", victimId = "e1", damage = 30, maxHealth = 100 }, nil, 14.0)
    view:PushFxEvent({ type = "ice_hit", iceId = "ice_1", attackerId = "p1", damage = 15 }, nil, 14.0)
    view:PushFxEvent({ type = "blade_break", ownerId = "p1", remainingBlades = 3 }, nil, 14.0)
    view:PushFxEvent({ type = "player_kill", killerId = "p1", victimId = "e1" }, nil, 14.0)
    assert.is_not_nil(find_visible_fct_by_text("-12"))
    assert.is_not_nil(find_visible_fct_by_text("-30!"))
    assert.is_not_nil(find_visible_fct_by_text("-15"))
    assert.is_not_nil(find_visible_fct_by_text("断刀!"))
    assert.is_not_nil(find_visible_fct_by_text("击杀!"))

    -- 清空上批 FCT
    view:Step(15.0, 1.0)
    for i = 1, 10 do
      assert.is_false(env.byName["label_fct_" .. i].Visible)
    end

    -- 4) 超过 10 条并发事件：淘汰复用最老槽位，运行期 0 次 CreateUnit 且 0 次 FindFirstChild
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
end)

describe("blade100 client UiRespawnShopView", function()
  it("左右分栏、倒计时与 15s 支付暂停锁、强引导保级摘要、满档置灰锁印及 Destroy 清理", function()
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

    local permStats = { lv = 2, cnt = 1, spd = 0, len = 0, move = 2, hp = 0 }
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
      respawnCount = 2,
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
    assert.matches("12/12", env.byName.label_respawnCount.Text)

    -- 强引导损失预警卡：列出清零局内成长、持有道具中文名及冻结倒计时说明（去工程黑话）
    local lossTxt = env.byName.label_keepLossSummary.Text
    assert.matches("冰雪球", lossTxt)
    assert.matches("自动冻结倒计时", lossTxt)
    assert.matches("等级%+2", lossTxt) -- Lv5 - 基础1 - 永久2 = 局内+2
    assert.is_true(env.byName.badge_keepRecommend.Visible)

    -- 满档翠绿成就态与锁印（lv=2/2, move=2/2, charm=12/12 满档；cnt=1/2, hp=0/2 未满）
    assert.is_true(env.byName["btn_shop_" .. Config.GOODS_ID.PERM_LV].Disabled)
    assert.are.equal("✓ 已满档", env.byName["btn_shop_" .. Config.GOODS_ID.PERM_LV].ButtonText)
    assert.is_true(env.byName["img_shopCapped_" .. Config.GOODS_ID.PERM_LV].Visible)

    assert.is_true(env.byName["btn_shop_" .. Config.GOODS_ID.RESPAWN_CHARM].Disabled)
    assert.is_true(env.byName["img_shopCapped_" .. Config.GOODS_ID.RESPAWN_CHARM].Visible)

    assert.is_false(env.byName["btn_shop_" .. Config.GOODS_ID.PERM_CNT].Disabled)
    assert.are.equal("+1 永久强化", env.byName["btn_shop_" .. Config.GOODS_ID.PERM_CNT].ButtonText)
    assert.is_false(env.byName["img_shopCapped_" .. Config.GOODS_ID.PERM_CNT].Visible)

    -- 全屏三段垂直顺序（EggyUI y 向上：topSection > midSection > bottomSection）
    assert.is_true(view.nodes.topSection.Position.y > view.nodes.midSection.Position.y)
    assert.is_true(view.nodes.midSection.Position.y > view.nodes.bottomSection.Position.y)

    -- 顶栏物理三列零重叠：左战绩 < 中倒计时 < 右复活进度；进度条在暂停锁上方不被遮挡
    local leftSummary = env.byName.label_respawnSummary
    local midCountdown = env.byName.label_respawnCountdown
    local rightCount = env.byName.label_respawnCount
    assert.is_true((leftSummary.Position.x + leftSummary.Size.x * 0.5) < (midCountdown.Position.x - midCountdown.Size.x * 0.5))
    assert.is_true((midCountdown.Position.x + midCountdown.Size.x * 0.5) < (rightCount.Position.x - rightCount.Size.x * 0.5))
    assert.is_true(env.byName.img_respawnProgressBg.Position.y > env.byName.panel_pauseLockBanner.Position.y)

    -- 下段非对称主次 CTA：左次(42% 快速复活) < 右主(58% 金豆保级复活)
    local coinBorder = env.byName.panel_coinRespawnBorder
    local keepBorder = env.byName.panel_keepRespawnBorder
    assert.is_true(coinBorder.Position.x < keepBorder.Position.x)
    assert.is_true(keepBorder.Size.x > coinBorder.Size.x)

    -- 脏检查：相同状态再次刷新零写入
    env.reset_writes()
    view:UpdateRespawn(rsNormal, hudStats)
    assert.are.equal(0, env.get_write_count("label_respawnCountdown", "Text"))
    assert.are.equal(0, env.get_write_count("bar_respawnProgress", "Percent"))
    assert.are.equal(0, env.get_write_count("btn_shop_" .. Config.GOODS_ID.PERM_LV, "Disabled"))

    -- 开局零损失诚实引导态：隐藏推荐保级徽标，提示无需保级
    local hudZeroLoss = {
      state = Config.PLAYER_STATE.DEAD,
      bladeLevel = 1,
      bladeCount = 3,
      heldItem = "",
      permStats = permStats,
      runStats = { lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 },
    }
    view:UpdateRespawn(rsNormal, hudZeroLoss)
    assert.is_false(env.byName.badge_keepRecommend.Visible)
    assert.are.equal("本局暂无局内损失", env.byName.label_lossCompareTitle.Text)
    assert.matches("无需保级", env.byName.label_keepLossSummary.Text)

    -- 15s 支付暂停锁显隐与 btn_cancelPause 触发
    local rsPaused = {
      kind = "respawn_state",
      visible = true,
      state = Config.PLAYER_STATE.DEAD,
      respawnRemain = 12.0,
      respawnTotal = 20.0,
      displaySeconds = 12,
      respawnCount = 2,
      permRespawnCharmCount = 12,
      permStats = permStats,
      isPaused = true,
      pauseRemain = 11.4,
    }
    view:UpdateRespawn(rsPaused, hudStats)
    assert.is_true(env.byName.panel_pauseLockBanner.Visible)
    assert.matches("11%.4s", env.byName.label_pauseLockText.Text)
    assert.is_false(env.byName.btn_cancelPause.Disabled)

    env.byName.btn_cancelPause.OnClicked:Fire("p1")
    env.byName["btn_shop_" .. Config.GOODS_ID.PERM_CNT].OnClicked:Fire("p1")
    env.byName["btn_shop_" .. Config.GOODS_ID.KEEP_RESPAWN].OnClicked:Fire("p1")
    assert.are.equal(1, cancelCount)
    assert.are.same({ Config.GOODS_ID.PERM_CNT, Config.GOODS_ID.KEEP_RESPAWN }, boughtGoods)

    -- Destroy 断开信号并 RemoveFromParent
    local cancelBtn = env.byName.btn_cancelPause
    local permCntBtn = env.byName["btn_shop_" .. Config.GOODS_ID.PERM_CNT]
    view:Destroy()
    assert.is_true(env.byName.mask_respawn.removed)
    assert.are.equal(0, cancelBtn.OnClicked.count())
    assert.are.equal(0, permCntBtn.OnClicked.count())
    cancelBtn.OnClicked:Fire("p1")
    permCntBtn.OnClicked:Fire("p1")
    assert.are.equal(1, cancelCount)
    assert.are.equal(2, #boughtGoods)
  end)
end)

describe("blade100 client UiLeaderboardView", function()
  it("4 Tab 切换、room/global 切换、10 行复用池、缺省昵称兜底、tostring 本人高亮与平台入口回调", function()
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
      localUserId = 1002, -- 刻意传入数字，测试 tostring(userId) 与字符串匹配
      onSelectTab = function(tabKey, meta)
        selectedTabs[#selectedTabs + 1] = tabKey
        selectEvents[#selectEvents + 1] = {
          tabKey = tabKey,
          fromHintButton = meta and meta.fromHintButton,
        }
      end,
    })

    assert.are.equal(0, env.get_find_count())
    env.assert_no_euilabel()
    assert.is_false(env.byName.mask_leaderboards.Visible)
    assert.is_false(view:IsOpen())

    -- 校验 10 行固定复用池内行及其子元素均为 TouchEnabled = false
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
            { rank = 1, userId = "9001", score = 99 }, -- 缺 name 且不在房间 -> 兜底 UID
            { rank = 2, userId = "1001", score = 40 }, -- 缺 name 但房间有缓存 -> 回退 KingEggy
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
    assert.is_false(env.byName.panel_platformBoardHint.Visible)

    -- room 模式：第 1、2 行可见，第 3~10 行隐藏；第 2 行为本人高亮
    assert.is_true(env.byName.row_board_1.Visible)
    assert.is_true(env.byName.row_board_2.Visible)
    assert.is_false(env.byName.row_board_3.Visible)
    assert.are.equal("KingEggy", env.byName.label_rowName_1.Text)
    assert.are.equal("HeroB (你)", env.byName.label_rowName_2.Text)
    assert.are.equal(UiStyle.STYLE.ROW_SELF_BG_COLOR.r, env.byName.row_boardBg_2.Color.r)
    assert.are.equal(UiStyle.STYLE.ROW_SELF_BG_COLOR.g, env.byName.row_boardBg_2.Color.g)

    -- 切换至全服历史 Top10
    env.byName.btn_scope_global.OnClicked:Fire("p1")
    assert.are.equal("9001", env.byName.label_rowName_1.Text)
    assert.are.equal("KingEggy", env.byName.label_rowName_2.Text)

    -- 切回 room，再切到复活榜 Tab
    env.byName.btn_scope_room.OnClicked:Fire("p1")
    env.byName.btn_tab_respawn.OnClicked:Fire("p1")
    assert.are.equal("HeroB (你)", env.byName.label_rowName_1.Text)
    assert.matches("5 复活", env.byName.label_rowScore_1.Text)

    -- 切到贡献榜 / 投币榜，显示平台引导面板并响应 btn_openPlatformBoard
    env.byName.btn_tab_contribution.OnClicked:Fire("p1")
    assert.is_false(env.byName.panel_scopeBar.Visible)
    assert.is_false(env.byName.list_boardRows.Visible)
    assert.is_true(env.byName.panel_platformBoardHint.Visible)
    assert.is_true(env.byName.bar_tabAccent_contribution.Visible)
    assert.is_false(env.byName.bar_tabAccent_kill.Visible)

    env.byName.btn_openPlatformBoard.OnClicked:Fire("p1")
    env.byName.btn_tab_coin.OnClicked:Fire("p1")
    env.byName.btn_openPlatformBoard.OnClicked:Fire("p1")
    assert.are.same({ "respawn", "contribution", "contribution", "coin", "coin" }, selectedTabs)
    assert.are.same({
      { tabKey = "respawn", fromHintButton = false },
      { tabKey = "contribution", fromHintButton = false },
      { tabKey = "contribution", fromHintButton = true },
      { tabKey = "coin", fromHintButton = false },
      { tabKey = "coin", fromHintButton = true },
    }, selectEvents)

    -- 关闭弹窗
    env.byName.btn_closeBoards.OnClicked:Fire("p1")
    assert.is_false(view:IsOpen())
    assert.is_false(env.byName.mask_leaderboards.Visible)

    -- Destroy 断开信号并移除节点
    local closeBtn = env.byName.btn_closeBoards
    local tabKillBtn = env.byName.btn_tab_kill
    view:Destroy()
    assert.is_true(env.byName.mask_leaderboards.removed)
    assert.are.equal(0, closeBtn.OnClicked.count())
    assert.are.equal(0, tabKillBtn.OnClicked.count())
  end)
end)

describe("blade100 client HudController step 增强", function()
  it("战斗态 4 项倒计时按 0.1s 刻度节流递减，externalHudTimers 下不重复扣时", function()
    local timerCalls = 0
    local hud = HudController.new({
      update_hud_timers = function()
        timerCalls = timerCalls + 1
      end,
    })

    hud:on_state_message({
      kind = "hud_stats",
      state = Config.PLAYER_STATE.ALIVE,
      shieldRemain = 1.0,
      stunRemain = 0.5,
      slowRemain = 1.0,
      reforgeRemain = 0.3,
      heldItem = "Snowball",
      isShielded = true,
      isStunned = true,
      isSlowed = true,
      canUseHeldItem = false,
    })

    -- 同 0.1s 桶内的微步进（1.0 -> 0.98 -> 0.96 -> 0.94）不触发回调
    hud:step(0.02)
    hud:step(0.02)
    assert.are.equal(0, timerCalls)

    -- 跨越 0.1s 刻度线（如 stunRemain 0.46 -> 0.39）触发回调
    hud:step(0.07)
    assert.are.equal(1, timerCalls)

    -- 推进总计超过 0.5s 后 stun 归零并恢复 canUseHeldItem
    hud:step(0.45)
    local st = hud:get_hud_state()
    assert.is_near(0.0, st.stunRemain, 1e-9)
    assert.is_false(st.isStunned)
    assert.is_true(st.canUseHeldItem)
    assert.is_near(0.0, st.reforgeRemain, 1e-9)

    -- externalHudTimers 模式下不重复扣除本地倒计时
    local extCalls = 0
    local extHud = HudController.new({
      externalHudTimers = true,
      update_hud_timers = function() extCalls = extCalls + 1 end,
    })
    extHud:on_state_message({
      kind = "hud_stats",
      state = Config.PLAYER_STATE.ALIVE,
      shieldRemain = 2.0,
      stunRemain = 1.0,
    })
    extHud:step(0.5)
    assert.is_near(2.0, extHud:get_hud_state().shieldRemain, 1e-9)
    assert.is_near(1.0, extHud:get_hud_state().stunRemain, 1e-9)
    assert.are.equal(0, extCalls)
  end)

  it("死亡态 0.05s 防空刷通知并在 isPaused 时冻结 respawnRemain 同时推进 pauseRemain", function()
    local respawnUiCalls = 0
    local hud = HudController.new({
      update_respawn_ui = function()
        respawnUiCalls = respawnUiCalls + 1
      end,
    })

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

    -- 小于 0.05s 且不跨整数秒的步进不触发刷新
    hud:step(0.016)
    hud:step(0.016)
    assert.are.equal(1, respawnUiCalls)

    -- 累计达到 >= 0.05s 触发一次刷新
    hud:step(0.020)
    assert.are.equal(2, respawnUiCalls)

    -- isPaused = true 时冻结 respawnRemain，同时按 0.1s 刻度推进 pauseRemain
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

    hud:step(0.02) -- 同 0.1s 桶内不刷
    assert.are.equal(3, respawnUiCalls)
    assert.is_near(8.0, hud:get_respawn_state().respawnRemain, 1e-9)

    hud:step(0.15) -- 跨 0.1s 桶推进 pauseRemain，respawnRemain 仍冻结
    assert.are.equal(4, respawnUiCalls)
    assert.is_near(8.0, hud:get_respawn_state().respawnRemain, 1e-9)
    assert.is_near(14.83, hud:get_respawn_state().pauseRemain, 1e-6)
  end)

  it("移动端 HUD 专项：右侧技能板默认展开可收放、血量增减跳字与边框闪红闪绿、1080p 全字号 >= 20px 且无残留“存活”", function()
    local env = make_mock_eui_env(1920, 1080)
    local hudView = UiHudView.new()
    hudView:Init({
      world = env.world,
      rootNode = env.rootNode,
      euiManager = env.euiManager,
      api = env.api,
      localUserId = "p1",
    })

    -- 1) 技能板默认展开（D6=A），点击切换按钮一键收起/放出
    assert.is_true(hudView:IsStatsExpanded())
    assert.is_true(env.byName.panel_statsGrid.Visible)
    env.byName.btn_statsToggle.OnClicked:Fire("p1")
    assert.is_false(hudView:IsStatsExpanded())
    assert.is_false(env.byName.panel_statsGrid.Visible)
    env.byName.btn_statsToggle.OnClicked:Fire("p1")
    assert.is_true(hudView:IsStatsExpanded())
    assert.is_true(env.byName.panel_statsGrid.Visible)

    -- 2) 血量减少触发 Ghost Bar、边框闪红与右上角 -25 跳字；回血触发边框闪绿与 +15 跳字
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
    assert.are.equal(UiStyle.COLOR.HP_FLASH_DAMAGE[1], env.byName.panel_topBarOuter.Color.r)
    assert.is_near(75, env.byName.bar_hp.Percent, 1e-6)
    assert.is_near(100, env.byName.bar_hpGhost.Percent, 1e-6)

    -- 推进 Step 后 Ghost Bar 追平、边框还原、跳字隐藏
    hudView:Step(2.5, 1.4)
    assert.is_near(75, env.byName.bar_hpGhost.Percent, 1e-6)
    assert.are.equal(UiStyle.STYLE.WOOD_OUTER_COLOR.r, env.byName.panel_topBarOuter.Color.r)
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
    assert.are.equal(UiStyle.COLOR.HP_FLASH_HEAL[2], env.byName.panel_topBarOuter.Color.g)

    -- 3) 1080p 基准所有文本节点字号 >= 20px 且无残留“存活”
    for _, node in ipairs(env.created) do
      if node.ClassName == "EUITextLabel" and node.FontSize ~= nil then
        assert.is_true(node.FontSize >= 20, "字号低于 20px: " .. tostring(node.Name) .. "=" .. tostring(node.FontSize))
      end
      if type(node.Text) == "string" then
        assert.is_nil(node.Text:find("存活", 1, true), "发现残留“存活”文案: " .. tostring(node.Name) .. "=" .. node.Text)
      end
    end

    hudView:Destroy()
  end)

  it("UiStyle.STAT_META 上限文案与 Config 单源配置严格一致", function()
    local expectedMaxLabels = {
      lv   = string.format("Lv.%d", Config.MAX_LEVEL),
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
end)
