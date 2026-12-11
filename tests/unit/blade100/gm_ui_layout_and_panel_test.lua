local GmProtocol = require("common.protocol.api").GmProtocol
local UiLayout = require("client.ui_kit.api").UiLayout
local UiStyle = require("client.ui_kit.api").UiStyle
local Config = require("common.kernel.api").Config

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

local function make_mock_eui_env(sw, sh)
  local created = {}
  local byName = {}
  local findCount = 0

  local api = {
    Vector2 = { New = function(x, y) return { x = x, y = y, _kind = "Vector2" } end },
    Vector4 = { New = function(t, b, l, r) return { x = t, y = b, z = l, w = r, top = t, bottom = b, left = l, right = r, _kind = "Vector4" } end },
    Color = { New = function(r, g, b, a) return { r = r, g = g, b = b, a = a, _kind = "Color" } end },
    Enums = {
      TextFontType = { YUANTI_BOLD = "YUANTI_BOLD", HKXZYT_W9_GB = "HKXZYT_W9_GB" },
      EUITextHorizontalAlignment = { Left = "Left", Center = "Center", Right = "Right" },
      EUITextVerticalAlignment = { Top = "Top", Center = "Center", Bottom = "Bottom" },
      EUIProgressDirection = { Normal = "Normal", Reverse = "Reverse" },
      EUIScrollDirection = { Vertical = "Vertical" },
      EUIListviewGravity = { Left = "Left" },
    },
  }

  local function make_node(className, name, initProps)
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
    end
    return setmetatable(node, {
      __index = function(_, k) return raw[k] end,
      __newindex = function(_, k, v) raw[k] = v end,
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
    GetDeviceResolution = function() return { x = sw or 1920, y = sh or 1080 } end,
    GetRootNode = function() return rootNode end,
  }

  return {
    api = api,
    world = world,
    rootNode = rootNode,
    euiManager = euiManager,
    created = created,
    byName = byName,
    get_find_count = function() return findCount end,
  }
end

local function rect_from_center(cx, cy, w, h)
  return {
    x1 = cx - w * 0.5,
    y1 = cy - h * 0.5,
    x2 = cx + w * 0.5,
    y2 = cy + h * 0.5,
  }
end

local function intersection_area(a, b)
  local ox = math.max(0.0, math.min(a.x2, b.x2) - math.max(a.x1, b.x1))
  local oy = math.max(0.0, math.min(a.y2, b.y2) - math.max(a.y1, b.y1))
  return ox * oy
end

describe("blade100 GM UI 面板结构、生命周期与全按钮指令分发", function()
  it("require client.devtools.gm.api.UiGmPanel 零引擎依赖且零全局副作用", function()
    package.loaded["client.devtools.gm.api"] = nil
    package.loaded["client.devtools.gm.ui_gm_panel"] = nil
    local beforeKeys = {}
    for k, _ in pairs(_G) do
      beforeKeys[k] = true
    end

    local UiGmPanel = require("client.devtools.gm.api").UiGmPanel
    assert.is_table(UiGmPanel)
    assert.is_function(UiGmPanel.new)

    for k, _ in pairs(_G) do
      assert.is_true(beforeKeys[k] == true, "require ui_gm_panel 不得污染全局命名空间: " .. tostring(k))
    end
  end)

  it("LocalZOrder=70、Init/Destroy 幂等、折叠/展开互斥显隐、3 Tab 切换与全量按钮唯一命名及分发", function()
    local UiGmPanel = require("client.devtools.gm.api").UiGmPanel
    local env = make_mock_eui_env(1920, 1080)
    local dispatched = {}

    local panel = UiGmPanel.new()
    local ok = panel:Init({
      world = env.world,
      rootNode = env.rootNode,
      euiManager = env.euiManager,
      Vector2 = env.api.Vector2,
      Vector4 = env.api.Vector4,
      Color = env.api.Color,
      Enums = env.api.Enums,
      isStudio = true,
      onCommand = function(cmd)
        dispatched[#dispatched + 1] = cmd
      end,
    })
    assert.is_true(ok)
    assert.are.equal(0, env.get_find_count())

    local seenNames = {}
    for _, node in ipairs(env.created) do
      assert.are_not.equal("EUILabel", node.ClassName)
      assert.is_string(node.Name)
      assert.is_true(#node.Name > 0)
      assert.is_nil(seenNames[node.Name], "GM UI 节点 Name 必须唯一: " .. tostring(node.Name))
      seenNames[node.Name] = true
    end

    local btnToggle = env.byName.btn_gmToggle
    local drawer = env.byName.panel_gmDrawer
    assert.is_not_nil(btnToggle)
    assert.is_not_nil(drawer)
    assert.are.equal(env.rootNode, btnToggle.Parent)
    assert.are.equal(env.rootNode, drawer.Parent)
    assert.are.equal(70, btnToggle.LocalZOrder)
    assert.are.equal(70, drawer.LocalZOrder)

    assert.is_false(panel:GetExpanded())
    assert.is_true(btnToggle.Visible)
    assert.is_false(drawer.Visible)
    assert.are.equal("--", env.byName.label_gmStatus.Text)

    btnToggle.OnClicked:Fire("p1")
    assert.is_true(panel:GetExpanded())
    assert.is_false(btnToggle.Visible)
    assert.is_true(drawer.Visible)

    env.byName.btn_gmClose.OnClicked:Fire("p1")
    assert.is_false(panel:GetExpanded())
    assert.is_true(btnToggle.Visible)
    assert.is_false(drawer.Visible)
    assert.are.equal("--", env.byName.label_gmStatus.Text)

    panel:ToggleExpanded()
    assert.is_true(panel:GetExpanded())
    assert.is_false(btnToggle.Visible)
    assert.is_true(drawer.Visible)

    panel:SetExpanded(false)
    assert.is_false(panel:GetExpanded())
    panel:SetExpanded(true)
    assert.is_true(panel:GetExpanded())

    assert.are.equal("self", panel:GetActiveTab())
    assert.is_true(env.byName.list_gmActions_self.Visible)
    assert.is_false(env.byName.list_gmActions_items.Visible)
    assert.is_false(env.byName.list_gmActions_range.Visible)
    assert.is_true(env.byName.bar_gmTabAccent_self.Visible)
    assert.is_false(env.byName.bar_gmTabAccent_items.Visible)
    assert.is_false(env.byName.bar_gmTabAccent_range.Visible)

    env.byName.btn_gmTab_items.OnClicked:Fire("p1")
    assert.are.equal("items", panel:GetActiveTab())
    assert.is_false(env.byName.list_gmActions_self.Visible)
    assert.is_true(env.byName.list_gmActions_items.Visible)
    assert.is_false(env.byName.list_gmActions_range.Visible)
    assert.is_false(env.byName.bar_gmTabAccent_self.Visible)
    assert.is_true(env.byName.bar_gmTabAccent_items.Visible)

    panel:SelectTab("range")
    assert.are.equal("range", panel:GetActiveTab())
    assert.is_false(env.byName.list_gmActions_self.Visible)
    assert.is_false(env.byName.list_gmActions_items.Visible)
    assert.is_true(env.byName.list_gmActions_range.Visible)
    assert.is_true(env.byName.bar_gmTabAccent_range.Visible)

    env.byName.btn_gmTab_self.OnClicked:Fire("p1")
    assert.are.equal("self", panel:GetActiveTab())

    for _, item in ipairs(GmProtocol.PANEL_ITEMS) do
      local btnName = "btn_gmAct_" .. item.id
      local actBtn = env.byName[btnName]
      assert.is_not_nil(actBtn, "缺少面板按钮: " .. btnName)
      local countBefore = #dispatched
      actBtn.OnClicked:Fire("p1")
      assert.are.equal(countBefore + 1, #dispatched, "点击未派发命令: " .. btnName)
      local sent = dispatched[#dispatched]
      assert.are.equal(item.action, sent.action)
      if type(item.args) == "table" then
        for k, v in pairs(item.args) do
          assert.are.equal(v, sent[k], btnName .. "." .. k)
        end
      end
      local validOk = GmProtocol.validate_command(sent)
      assert.is_true(validOk, "派发命令未通过白名单校验: " .. btnName)
    end

    for _, targetCount in ipairs({ 0, 15, 30, 60, 100 }) do
      local aiBtnName = "btn_gmAiTarget_" .. tostring(targetCount)
      local aiBtn = env.byName[aiBtnName]
      assert.is_not_nil(aiBtn, "缺少 AI 水位快捷按钮: " .. aiBtnName)
      local beforeAi = #dispatched
      aiBtn.OnClicked:Fire("p1")
      assert.are.equal(beforeAi + 1, #dispatched)
      local sent = dispatched[#dispatched]
      assert.are.equal("ai_set_target", sent.action)
      assert.are.equal(targetCount, sent.count)
      assert.is_true(GmProtocol.validate_command(sent))
    end

    local resetBtn = env.byName.btn_gmResetAll
    assert.is_not_nil(resetBtn)
    local beforeReset = #dispatched
    resetBtn.OnClicked:Fire("p1")
    assert.are.equal(beforeReset + 1, #dispatched)
    assert.are.equal("reset_sandbox", dispatched[#dispatched].action)

    panel:UpdateState({
      state = Config.PLAYER_STATE.ALIVE,
      health = 120,
      maxHealth = 160,
      invulnerableRemain = 4.2,
      stunRemain = 0,
      slowRemain = 1.5,
      aliveBladeCount = 4,
      bladeCount = 5,
    })
    assert.is_string(env.byName.label_gmStatus.Text)
    assert.is_true(#env.byName.label_gmStatus.Text > 0)

    for _, removedId in ipairs({ "clear_held_item", "spawn_ice_normal", "spawn_loot_drop", "clear_spawned" }) do
      assert.is_nil(env.byName["btn_gmAct_" .. removedId], "已删道具页按钮不应创建: " .. removedId)
    end
    for _, item in ipairs({
      { id = "give_snowball", label = "冰雪球" },
      { id = "give_flashbang", label = "震撼弹" },
      { id = "give_teleport", label = "传送符" },
      { id = "give_potion", label = "恢复药" },
      { id = "spawn_ice_rare", label = "刷稀有冰块" },
    }) do
      local lbl = env.byName["label_gmAct_" .. item.id]
      assert.is_not_nil(lbl, "缺少道具页按钮文案节点: " .. item.id)
      assert.are.equal(item.label, lbl.Text)
    end

    panel:OnAck({ kind = "gm_ack", ok = true, action = "spawn_ice" })
    assert.are.equal("已执行: 刷稀有冰块", env.byName.label_gmStatus.Text)
    panel:OnAck({ kind = "gm_ack", ok = true, action = "max_all_stats" })
    assert.are.equal("已执行: 一键满配", env.byName.label_gmStatus.Text)
    panel:OnAck({ kind = "gm_ack", ok = true, action = "reset_stats" })
    assert.are.equal("已执行: 重置局内成长", env.byName.label_gmStatus.Text)
    panel:OnAck({ kind = "gm_ack", ok = true, action = "upgrade_stat" })
    assert.are.equal("已执行: 刀具等级+1", env.byName.label_gmStatus.Text)
    panel:OnAck({ kind = "gm_ack", ok = true, action = "spawn_dummy_batch", spawned = 10, requested = 10 })
    assert.are.equal("已执行: spawn_dummy_batch", env.byName.label_gmStatus.Text)
    panel:OnAck({ kind = "gm_ack", ok = false, action = "dummy_action", reason = "no_dummy" })

    -- 已移除的旧 AI 动作按钮不存在；清场按钮文案与 ACK 水位高亮同步对齐 GLOSSARY
    assert.is_nil(env.byName.btn_gmAct_ai_enable)
    assert.is_nil(env.byName.btn_gmAct_ai_disable)
    assert.is_nil(env.byName.btn_gmAct_ai_dummy_brain)
    assert.is_not_nil(env.byName.btn_gmAct_ai_clear_bots)
    assert.are.equal("清空AI蛋仔", env.byName.label_gmAct_ai_clear_bots.Text)

    local style = UiStyle.STYLE
    env.byName.btn_gmAiTarget_60.OnClicked:Fire("p1")
    assert.are.equal(style.BTN_CTA_BLUE_COLOR.r, env.byName.btn_gmAiTarget_60.Color.r)
    assert.are.equal(style.BTN_CTA_BLUE_COLOR.g, env.byName.btn_gmAiTarget_60.Color.g)
    assert.are.equal(style.BTN_CTA_BLUE_COLOR.b, env.byName.btn_gmAiTarget_60.Color.b)
    panel:OnAck({ kind = "gm_ack", ok = true, action = "ai_set_target", target = 60 })
    assert.are.equal("AI 目标人数: 60", env.byName.label_gmStatus.Text)

    local beforeClear = #dispatched
    env.byName.btn_gmAct_ai_clear_bots.OnClicked:Fire("p1")
    assert.are.equal(beforeClear + 1, #dispatched)
    assert.are.equal("ai_clear_bots", dispatched[#dispatched].action)
    panel:OnAck({ kind = "gm_ack", ok = true, action = "ai_clear_bots", target = 0 })
    assert.are.equal("已执行: 清空AI蛋仔", env.byName.label_gmStatus.Text)
    assert.are.equal(style.BTN_CTA_BLUE_COLOR.r, env.byName.btn_gmAiTarget_0.Color.r)
    assert.are.equal(style.BTN_CTA_BLUE_COLOR.g, env.byName.btn_gmAiTarget_0.Color.g)
    assert.are.equal(style.BTN_CTA_BLUE_COLOR.b, env.byName.btn_gmAiTarget_0.Color.b)
    assert.are.equal(style.TXT_ON_ACCENT_COLOR.r, env.byName.label_gmAiTarget_0.TextColor.r)
    assert.are.equal(style.PARCHMENT_INSET_COLOR.r, env.byName.btn_gmAiTarget_60.Color.r)
    assert.are.equal(style.TXT_INK_COLOR.r, env.byName.label_gmAiTarget_60.TextColor.r)

    assert.is_not_nil(env.byName.row_gm_self_6)
    assert.is_nil(env.byName.row_gm_self_7)
    for _, removedId in ipairs({
      "clear_shield",
      "apply_stun",
      "apply_slow",
      "clear_controls",
      "break_one_blade",
      "refill_blades",
      "damage_self_half",
    }) do
      assert.is_nil(env.byName["btn_gmAct_" .. removedId], "已删自身按钮不应被创建: " .. removedId)
    end
    for _, expectedSelf in ipairs({
      { id = "upgrade_lv", label = "刀具等级+1" },
      { id = "upgrade_cnt", label = "刀数上限+1" },
      { id = "upgrade_spd", label = "转速+30°" },
      { id = "upgrade_len", label = "刀长+1.0m" },
      { id = "upgrade_move", label = "移速+20%" },
      { id = "upgrade_hp", label = "生命+100%" },
      { id = "max_all_stats", label = "一键满配" },
      { id = "reset_stats", label = "重置局内成长" },
      { id = "apply_shield", label = "无敌+10s" },
      { id = "break_all_blades", label = "全碎(重铸)" },
      { id = "kill_self", label = "自杀(测复活)" },
      { id = "add_kill", label = "击杀+1" },
    }) do
      local lblNode = env.byName["label_gmAct_" .. expectedSelf.id]
      assert.is_not_nil(lblNode, "缺少自身按钮文案节点: " .. expectedSelf.id)
      assert.are.equal(expectedSelf.label, lblNode.Text)
    end

    assert.is_nil(panel._batchPreset)
    assert.is_nil(panel._batchCount)
    for _, removedNode in ipairs({
      "row_gm_batchPresets", "row_gm_batchStep", "row_gm_batchShortcuts",
      "btn_gmBatchMinus", "label_gmBatchCount", "btn_gmBatchPlus", "btn_gmBatchSpawn",
      "btn_gmAct_dummy_shield", "btn_gmAct_dummy_stun", "btn_gmAct_dummy_slow",
      "btn_gmAct_dummy_break_all", "btn_gmAct_dummy_refill", "btn_gmAct_dummy_pull",
    }) do
      assert.is_nil(env.byName[removedNode], "已移除控件不应再创建: " .. removedNode)
    end
    for _, keptNode in ipairs({
      "btn_gmAct_spawn_dummy_zero", "btn_gmAct_spawn_dummy_normal", "btn_gmAct_spawn_dummy_maxed",
      "btn_gmAct_clear_dummies", "btn_gmAct_dummy_patrol", "btn_gmAct_dummy_leader",
    }) do
      assert.is_not_nil(env.byName[keptNode], "保留靶场按钮缺失: " .. keptNode)
    end
    assert.are.equal(0, env.get_find_count())

    local oldToggle = btnToggle
    local oldDrawer = drawer
    local oldResetBtn = resetBtn
    local env2 = make_mock_eui_env(1280, 720)
    local dispatched2 = {}
    assert.is_true(panel:Init({
      world = env2.world,
      rootNode = env2.rootNode,
      euiManager = env2.euiManager,
      Vector2 = env2.api.Vector2,
      Vector4 = env2.api.Vector4,
      Color = env2.api.Color,
      Enums = env2.api.Enums,
      isStudio = true,
      onCommand = function(cmd) dispatched2[#dispatched2 + 1] = cmd end,
    }))
    assert.is_true(oldToggle.removed)
    assert.is_true(oldDrawer.removed)
    assert.are.equal(0, oldToggle.OnClicked.count())
    assert.are.equal(0, oldResetBtn.OnClicked.count())

    local newToggle = env2.byName.btn_gmToggle
    local newReset = env2.byName.btn_gmResetAll
    panel:Destroy()
    assert.is_true(newToggle.removed)
    assert.is_true(env2.byName.panel_gmDrawer.removed)
    assert.are.equal(0, newToggle.OnClicked.count())
    assert.are.equal(0, newReset.OnClicked.count())
    local countBeforeDeadClick = #dispatched2
    newReset.OnClicked:Fire("p1")
    assert.are.equal(countBeforeDeadClick, #dispatched2)
  end)
end)

describe("blade100 GM 双画幅安全区与零重叠几何扫描", function()
  local RESOLUTIONS = {
    { sw = 1920, sh = 1080, label = "16:9 1080p", minDrawerW = 180 },
    { sw = 1280, sh = 720,  label = "16:9 720p", minDrawerW = 180 },
    { sw = 2340, sh = 1080, label = "19.5:9 2340", minDrawerW = 180 },
    { sw = 2532, sh = 1170, label = "19.5:9 2532", minDrawerW = 180 },
    { sw = 1920, sh = 1441, label = "SE 预览 1920x1441", minDrawerW = 180 },
    { sw = 800,  sh = 480,  label = "极限小屏 800x480", minDrawerW = 132 },
  }

  it("六分辨率（含 800x480）下折叠态 btn_gmToggle (>=44px) 与展开态 panel_gmDrawer 与全量 CoreGui 热区及既有 HUD 严格 0.0 px² 重叠", function()
    local UiGmPanel = require("client.devtools.gm.api").UiGmPanel

    for _, res in ipairs(RESOLUTIONS) do
      local sw, sh = res.sw, res.sh
      local layout = UiLayout.Compute(sw, sh)
      local gm = layout.gm
      assert.is_table(gm, "UiLayout.Compute 缺少 gm 字段: " .. res.label)
      assert.is_true(gm.toggleSize.h >= 44, res.label .. " toggle 高度须 >= 44px")
      assert.is_true(gm.drawerSize.w >= res.minDrawerW, res.label .. " drawer 宽度须 >= " .. tostring(res.minDrawerW) .. "px")
      assert.is_true(gm.drawerSize.h > 0, res.label .. " drawer 高度须 > 0")

      local toggleRect = rect_from_center(gm.toggleCenter.x, gm.toggleCenter.y, gm.toggleSize.w, gm.toggleSize.h)
      local drawerRect = rect_from_center(gm.drawerCenter.x, gm.drawerCenter.y, gm.drawerSize.w, gm.drawerSize.h)

      for tag, r in pairs({ toggle = toggleRect, drawer = drawerRect }) do
        assert.is_true(r.x1 >= layout.safeX - 1e-6, res.label .. " " .. tag .. " 越过左安全边")
        assert.is_true(r.x2 <= sw - layout.safeX + 1e-6, res.label .. " " .. tag .. " 越过右安全边")
        assert.is_true(r.y1 >= -1e-6, res.label .. " " .. tag .. " 越过底边")
        assert.is_true(r.y2 <= layout.topSafeY + 1e-6, res.label .. " " .. tag .. " 越过 topSafeY")
      end

      local z = layout.zones
      local h = layout.hud
      local statsTotalH = 5 * h.statsItemStepY + h.statsItemSize.h

      local blockers = {
        joystick    = z.joystick,
        jump        = z.jump,
        jumpCore    = rect_from_center(z.jumpCore.cx, z.jumpCore.cy, z.jumpCore.w, z.jumpCore.h),
        topLeftSys  = z.topLeftSys,
        topRightSys = z.topRightSys,
        centerClear = z.centerClear,
        topBar      = rect_from_center(h.topCenterPos.x, h.topCenterPos.y, h.topPanelSize.w, h.topPanelSize.h),
        bladeSlots  = rect_from_center(h.bladeSlotsCenter.x, h.bladeSlotsCenter.y, h.bladeSlotsSize.w, h.bladeSlotsSize.h),
        reforgeRing = rect_from_center(h.reforgeRingCenter.x, h.reforgeRingCenter.y, h.reforgeRingSize, h.reforgeRingSize),
        fxBanner    = rect_from_center(h.fxBannerCenter.x, h.fxBannerCenter.y, h.fxBannerSize.w, h.fxBannerSize.h),
        miniBoard   = rect_from_center(h.miniBoardCenter.x, h.miniBoardCenter.y, h.miniBoardSize.w, h.miniBoardSize.h),
        useItem     = rect_from_center(h.useItemCenter.x, h.useItemCenter.y, h.useItemSize.w, h.useItemSize.h),
        statsCol    = rect_from_center(h.statsColCenter.x, h.statsColCenter.y, h.statsItemSize.w, statsTotalH),
      }

      for blockerName, blockerRect in pairs(blockers) do
        local toggleArea = intersection_area(toggleRect, blockerRect)
        local drawerArea = intersection_area(drawerRect, blockerRect)
        assert.are.equal(0.0, toggleArea, string.format("%s btn_gmToggle 与 %s 重叠 %.4f px²", res.label, blockerName, toggleArea))
        assert.are.equal(0.0, drawerArea, string.format("%s panel_gmDrawer 与 %s 重叠 %.4f px²", res.label, blockerName, drawerArea))
      end

      local env = make_mock_eui_env(sw, sh)
      local panel = UiGmPanel.new()
      assert.is_true(panel:Init({
        world = env.world,
        rootNode = env.rootNode,
        euiManager = env.euiManager,
        Vector2 = env.api.Vector2,
        Vector4 = env.api.Vector4,
        Color = env.api.Color,
        Enums = env.api.Enums,
        isStudio = true,
      }))
      local nToggle = env.byName.btn_gmToggle
      local nDrawer = env.byName.panel_gmDrawer
      assert.is_near(gm.toggleCenter.x, nToggle.Position.x, 1e-4)
      assert.is_near(gm.toggleCenter.y, nToggle.Position.y, 1e-4)
      assert.is_near(gm.toggleSize.w, nToggle.Size.x, 1e-4)
      assert.is_near(gm.toggleSize.h, nToggle.Size.y, 1e-4)
      assert.is_near(gm.drawerCenter.x, nDrawer.Position.x, 1e-4)
      assert.is_near(gm.drawerCenter.y, nDrawer.Position.y, 1e-4)
      assert.is_near(gm.drawerSize.w, nDrawer.Size.x, 1e-4)
      assert.is_near(gm.drawerSize.h, nDrawer.Size.y, 1e-4)

      local builtToggleRect = rect_from_center(nToggle.Position.x, nToggle.Position.y, nToggle.Size.x, nToggle.Size.y)
      local builtDrawerRect = rect_from_center(nDrawer.Position.x, nDrawer.Position.y, nDrawer.Size.x, nDrawer.Size.y)
      for blockerName, blockerRect in pairs(blockers) do
        assert.are.equal(0.0, intersection_area(builtToggleRect, blockerRect),
          string.format("%s 实建 btn_gmToggle 与 %s 重叠", res.label, blockerName))
        assert.are.equal(0.0, intersection_area(builtDrawerRect, blockerRect),
          string.format("%s 实建 panel_gmDrawer 与 %s 重叠", res.label, blockerName))
      end
      panel:Destroy()
    end
  end)
end)

describe("blade100 Studio 客户端直挂 World 假人同步、渲染与断连回归", function()
  local function make_dummy_unit(name, x, z, initialAttrs)
    local attrs = {}
    for k, v in pairs(initialAttrs or {}) do
      attrs[k] = v
    end
    local fresnelCalls = {}
    local unit = {
      Name = name,
      Parent = nil,
      destroyed = false,
      fresnelCalls = fresnelCalls,
      GetPosition = function()
        return { x = x or 0, y = 2, z = z or 0 }
      end,
      GetAttribute = function(_, k)
        return attrs[k]
      end,
      SetAttribute = function(_, k, v)
        attrs[k] = v
      end,
      EnableFresnelEffect = function(_, scale, rgbInt, intensity)
        fresnelCalls[#fresnelCalls + 1] = {
          scale = scale,
          rgbInt = rgbInt,
          intensity = intensity,
        }
      end,
    }
    return unit, attrs
  end

  it("Blade100_SandboxDummies 为 nil 时仍从 World:GetChildren 与 ChildAdded(含1tick延迟属性) 发现假人、应用24位整数Fresnel、在ChildRemoved回收并在Destroy断开信号", function()
    local ClientInit = require("client.app.api").Bootstrap
    local Protocol = require("common.protocol.api").Protocol

    local frameSignal = make_signal()
    local childAddedSignal = make_signal()
    local childRemovedSignal = make_signal()
    local stateSignal = make_signal()
    local fxSignal = make_signal()
    local inputSignal = make_signal()

    local rootNode = {
      ClassName = "EUILayout",
      Name = "Root",
      Visible = true,
      children = {},
      GetChildren = function(self) return self.children end,
      FindFirstChild = function() return nil end,
    }

    local renderUnits = {}
    local worldChildren = {}
    local sandboxFolderQueries = 0

    local localChar = {
      GetPosition = function() return { x = 0, y = 2, z = 0 } end,
      GetAttribute = function(_, k)
        local defaults = {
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
        }
        return defaults[k]
      end,
      EnableFresnelEffect = function() end,
    }

    local localPlayer = {
      UserId = "p_local",
      Character = localChar,
      PlayerGui = {
        ScreenGui = { ShowTips = function() end },
        EuiManager = {
          GetRootNode = function() return rootNode end,
          GetDeviceResolution = function() return { x = 1280, y = 720 } end,
        },
      },
    }

    local worldObj = {
      ChildAdded = childAddedSignal,
      ChildRemoved = childRemovedSignal,
      GetServerTime = function() return 10.0 end,
      FindFirstChild = function(_, name)
        if name == Config.GM_DUMMY_CONTAINER_NAME then
          sandboxFolderQueries = sandboxFolderQueries + 1
          return nil
        end
        return nil
      end,
      GetChildren = function()
        return worldChildren
      end,
      CreateUnit = function(_, className)
        if className == "RenderUnit" then
          local ru = {
            ModelVisible = false,
            Scale = nil,
            PivotTo = function() end,
          }
          renderUnits[#renderUnits + 1] = ru
          return ru
        end
        return {
          ClassName = className,
          children = {},
          GetChildren = function(self) return self.children end,
          SetAttribute = function() end,
        }
      end,
    }

    local dummyInit = make_dummy_unit("Dummy___gm_dummy_init", 4.0, 0.0, {
      B_DummyId = "__gm_dummy_init",
      B_IsDummy = true,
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
      B_SlowEnd = 20.0,
      B_ReforgeEnd = 0,
      B_IsLeader = false,
    })
    dummyInit.Parent = worldObj
    worldChildren[#worldChildren + 1] = dummyInit

    local services = {
      World = worldObj,
      Players = {
        LocalPlayer = localPlayer,
        GetPlayers = function() return { localPlayer } end,
        GetPlayerByUserId = function(_, uid) return uid == localPlayer.UserId and localPlayer or nil end,
      },
      CameraService = {
        ViewportSize = { x = 1280, y = 720 },
        WorldToScreenPoint = function() return { x = 640, y = 360, z = 10 }, true end,
      },
      StarterGui = { SetCoreGuiEnabled = function() end },
      UserInputService = { InputBegan = inputSignal },
      RunService = {
        FrameUpdate = frameSignal,
        IsStudio = function() return true end,
      },
    }

    local cfMt = {
      __mul = function(a, b)
        return setmetatable({ pos = a.pos, dir = a.dir, mul = b }, getmetatable(a))
      end,
    }
    local env = {
      Enums = {
        CoreGuiType = { RollButton = 1, RushButton = 2, LiftButton = 3, BattleButton = 4 },
        KeyCode = { E = "E", G = "G" },
      },
      Vector2 = { New = function(x, y) return { x = x, y = y } end },
      Vector4 = { New = function(t, b, l, r) return { x = t, y = b, z = l, w = r, top = t, bottom = b, left = l, right = r } end },
      Vector3 = { New = function(x, y, z) return { x = x, y = y, z = z } end },
      CFrame = {
        New = function(v) return setmetatable({ pos = v }, cfMt) end,
        LookAlong = function(pos, dir) return setmetatable({ pos = pos, dir = dir }, cfMt) end,
        FromEulerAnglesXYZ = function(rx, ry, rz) return setmetatable({ rx = rx, ry = ry, rz = rz }, cfMt) end,
      },
      Color = { New = function(r, g, b, a) return { r = r, g = g, b = b, a = a } end },
      Color3 = { FromRGB = function(r, g, b) return { r = r, g = g, b = b } end },
      RemoteEvent = {
        New = function(name)
          if name == Config.EVENTS.STATE then
            return { OnClientEvent = stateSignal }
          elseif name == Config.EVENTS.FX then
            return { OnClientEvent = fxSignal }
          end
          return { FireServer = function() end, OnClientEvent = make_signal() }
        end,
      },
      game = { GetService = function(_, name) return services[name] end },
    }

    local function count_visible_render_units()
      local n = 0
      for _, ru in ipairs(renderUnits) do
        if ru.ModelVisible == true then
          n = n + 1
        end
      end
      return n
    end

    ClientInit.Destroy()
    local ok, err = pcall(function()
      ClientInit.Init({
        env = env,
        rootNode = rootNode,
        isStudio = true,
        uiHost = {
          init = function() end,
          set_local_user_id = function() end,
          set_hud_controller = function() end,
          update_hud = function() end,
          step_time = function() end,
          update_boards = function() end,
          open_respawn = function() end,
          close_respawn = function() end,
          show_toast = function() end,
          update_leader_banner = function() end,
        },
      })

      frameSignal:Fire(1 / 60)
      assert.are.equal(6, count_visible_render_units())
      assert.are.equal(1, sandboxFolderQueries)
      assert.is_true(childAddedSignal.count() >= 1)
      assert.is_true(childRemovedSignal.count() >= 1)

      local slowSpec = Protocol.fresnel_spec("slow")
      local expectedSlowRgb = math.floor(slowSpec.color.r) * 65536
        + math.floor(slowSpec.color.g) * 256
        + math.floor(slowSpec.color.b)
      assert.is_true(#dummyInit.fresnelCalls >= 1)
      local initFresnel = dummyInit.fresnelCalls[#dummyInit.fresnelCalls]
      assert.are.equal("number", type(initFresnel.rgbInt))
      assert.are.equal(expectedSlowRgb, initFresnel.rgbInt)

      local dummyDyn = make_dummy_unit("Dummy___gm_dummy_dyn", -5.0, 0.0, {})
      dummyDyn.Parent = worldObj
      worldChildren[#worldChildren + 1] = dummyDyn
      childAddedSignal:Fire(dummyDyn)

      frameSignal:Fire(1 / 60)
      assert.are.equal(6, count_visible_render_units())

      dummyDyn:SetAttribute("B_DummyId", "__gm_dummy_dyn")
      dummyDyn:SetAttribute("B_IsDummy", true)
      dummyDyn:SetAttribute("B_State", Config.PLAYER_STATE.ALIVE)
      dummyDyn:SetAttribute("B_AnchorTime", 0)
      dummyDyn:SetAttribute("B_AnchorTheta", 0)
      dummyDyn:SetAttribute("B_Omega", math.rad(90))
      dummyDyn:SetAttribute("B_Count", 2)
      dummyDyn:SetAttribute("B_Len", 3.0)
      dummyDyn:SetAttribute("B_Level", 1)
      dummyDyn:SetAttribute("B_Mask", 3)
      dummyDyn:SetAttribute("B_InvulnerableEnd", 0)
      dummyDyn:SetAttribute("B_StunEnd", 20.0)
      dummyDyn:SetAttribute("B_SlowEnd", 0)
      dummyDyn:SetAttribute("B_ReforgeEnd", 0)
      dummyDyn:SetAttribute("B_IsLeader", false)

      frameSignal:Fire(1 / 60)
      assert.are.equal(8, count_visible_render_units())

      local stunSpec = Protocol.fresnel_spec("stun")
      local expectedStunRgb = math.floor(stunSpec.color.r) * 65536
        + math.floor(stunSpec.color.g) * 256
        + math.floor(stunSpec.color.b)
      assert.is_true(#dummyDyn.fresnelCalls >= 1)
      assert.are.equal(expectedStunRgb, dummyDyn.fresnelCalls[#dummyDyn.fresnelCalls].rgbInt)

      dummyDyn.Parent = nil
      childRemovedSignal:Fire(dummyDyn)
      frameSignal:Fire(1 / 60)
      assert.are.equal(6, count_visible_render_units())
    end)

    ClientInit.Destroy()
    assert.is_true(ok, tostring(err))
    assert.are.equal(0, childAddedSignal.count(), "ClientInit.Destroy 必须断开 World.ChildAdded")
    assert.are.equal(0, childRemovedSignal.count(), "ClientInit.Destroy 必须断开 World.ChildRemoved")
  end)

  it("非 Studio 线上环境持续追踪 Blade100_Bots 容器并渲染 Bot 刀阵与 Fresnel，同时忽略 Blade100_SandboxDummies", function()
    local ClientInit = require("client.app.api").Bootstrap
    local Protocol = require("common.protocol.api").Protocol

    local frameSignal = make_signal()
    local worldChildAdded = make_signal()
    local worldChildRemoved = make_signal()
    local botChildAdded = make_signal()
    local botChildRemoved = make_signal()
    local stateSignal = make_signal()
    local fxSignal = make_signal()
    local inputSignal = make_signal()

    local rootNode = {
      ClassName = "EUILayout",
      Name = "Root",
      Visible = true,
      children = {},
      GetChildren = function(self) return self.children end,
      FindFirstChild = function() return nil end,
    }

    local renderUnits = {}
    local botChildren = {}
    local sandboxFolderQueries = 0

    local localChar = {
      GetPosition = function() return { x = 0, y = 2, z = 0 } end,
      GetAttribute = function(_, k)
        local defaults = {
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
        }
        return defaults[k]
      end,
      EnableFresnelEffect = function() end,
    }

    local localPlayer = {
      UserId = "p_online",
      Character = localChar,
      PlayerGui = {
        ScreenGui = { ShowTips = function() end },
        EuiManager = {
          GetRootNode = function() return rootNode end,
          GetDeviceResolution = function() return { x = 1280, y = 720 } end,
        },
      },
    }

    local botContainer = {
      Name = Config.BOT_CONTAINER_NAME,
      Parent = nil,
      ChildAdded = botChildAdded,
      ChildRemoved = botChildRemoved,
      GetChildren = function() return botChildren end,
    }

    local dummyContainer = {
      Name = Config.GM_DUMMY_CONTAINER_NAME,
      Parent = nil,
      GetChildren = function()
        return {
          make_dummy_unit("Dummy___gm_dummy_ignored", 3.0, 0.0, {
            B_DummyId = "__gm_dummy_ignored",
            B_IsDummy = true,
            B_State = Config.PLAYER_STATE.ALIVE,
            B_AnchorTime = 0,
            B_AnchorTheta = 0,
            B_Omega = math.rad(90),
            B_Count = 3,
            B_Len = 3.0,
            B_Level = 1,
            B_Mask = 7,
          }),
        }
      end,
    }

    local worldObj = {
      ChildAdded = worldChildAdded,
      ChildRemoved = worldChildRemoved,
      GetServerTime = function() return 10.0 end,
      FindFirstChild = function(_, name)
        if name == Config.BOT_CONTAINER_NAME then
          return botContainer
        end
        if name == Config.GM_DUMMY_CONTAINER_NAME then
          sandboxFolderQueries = sandboxFolderQueries + 1
          return dummyContainer
        end
        return nil
      end,
      GetChildren = function()
        return { botContainer, dummyContainer }
      end,
      CreateUnit = function(_, className)
        if className == "RenderUnit" then
          local ru = {
            ModelVisible = false,
            Scale = nil,
            PivotTo = function() end,
          }
          renderUnits[#renderUnits + 1] = ru
          return ru
        end
        return {
          ClassName = className,
          children = {},
          GetChildren = function(self) return self.children end,
          SetAttribute = function() end,
        }
      end,
    }
    botContainer.Parent = worldObj
    dummyContainer.Parent = worldObj

    local botUnit = make_dummy_unit("Bot___bot_1", 8.0, 0.0, {
      B_UnitId = "__bot_1",
      B_IsBot = true,
      B_State = Config.PLAYER_STATE.ALIVE,
      B_AnchorTime = 0,
      B_AnchorTheta = 0,
      B_Omega = math.rad(90),
      B_Count = 4,
      B_Len = 3.0,
      B_Level = 2,
      B_Mask = 15,
      B_InvulnerableEnd = 20.0,
      B_StunEnd = 0,
      B_SlowEnd = 0,
      B_ReforgeEnd = 0,
      B_IsLeader = false,
    })
    botUnit.Parent = botContainer
    botChildren[#botChildren + 1] = botUnit

    local services = {
      World = worldObj,
      Players = {
        LocalPlayer = localPlayer,
        GetPlayers = function() return { localPlayer } end,
        GetPlayerByUserId = function(_, uid) return uid == localPlayer.UserId and localPlayer or nil end,
      },
      CameraService = {
        ViewportSize = { x = 1280, y = 720 },
        WorldToScreenPoint = function() return { x = 640, y = 360, z = 10 }, true end,
      },
      StarterGui = { SetCoreGuiEnabled = function() end },
      UserInputService = { InputBegan = inputSignal },
      RunService = {
        FrameUpdate = frameSignal,
        IsStudio = function() return false end,
      },
    }

    local cfMt = {
      __mul = function(a, b)
        return setmetatable({ pos = a.pos, dir = a.dir, mul = b }, getmetatable(a))
      end,
    }
    local env = {
      Enums = {
        CoreGuiType = { RollButton = 1, RushButton = 2, LiftButton = 3, BattleButton = 4 },
        KeyCode = { E = "E", G = "G" },
      },
      Vector2 = { New = function(x, y) return { x = x, y = y } end },
      Vector4 = { New = function(t, b, l, r) return { x = t, y = b, z = l, w = r, top = t, bottom = b, left = l, right = r } end },
      Vector3 = { New = function(x, y, z) return { x = x, y = y, z = z } end },
      CFrame = {
        New = function(v) return setmetatable({ pos = v }, cfMt) end,
        LookAlong = function(pos, dir) return setmetatable({ pos = pos, dir = dir }, cfMt) end,
        FromEulerAnglesXYZ = function(rx, ry, rz) return setmetatable({ rx = rx, ry = ry, rz = rz }, cfMt) end,
      },
      Color = { New = function(r, g, b, a) return { r = r, g = g, b = b, a = a } end },
      Color3 = { FromRGB = function(r, g, b) return { r = r, g = g, b = b } end },
      RemoteEvent = {
        New = function(name)
          if name == Config.EVENTS.STATE then
            return { OnClientEvent = stateSignal }
          elseif name == Config.EVENTS.FX then
            return { OnClientEvent = fxSignal }
          end
          return { FireServer = function() end, OnClientEvent = make_signal() }
        end,
      },
      game = { GetService = function(_, name) return services[name] end },
    }

    local function count_visible_render_units()
      local n = 0
      for _, ru in ipairs(renderUnits) do
        if ru.ModelVisible == true then
          n = n + 1
        end
      end
      return n
    end

    ClientInit.Destroy()
    local ok, err = pcall(function()
      ClientInit.Init({
        env = env,
        rootNode = rootNode,
        isStudio = false,
        uiHost = {
          init = function() end,
          set_local_user_id = function() end,
          set_hud_controller = function() end,
          update_hud = function() end,
          step_time = function() end,
          update_boards = function() end,
          open_respawn = function() end,
          close_respawn = function() end,
          show_toast = function() end,
          update_leader_banner = function() end,
        },
      })

      frameSignal:Fire(1 / 60)
      assert.are.equal(7, count_visible_render_units())
      assert.are.equal(0, sandboxFolderQueries)

      local shieldSpec = Protocol.fresnel_spec("shield")
      local expectedShieldRgb = math.floor(shieldSpec.color.r) * 65536
        + math.floor(shieldSpec.color.g) * 256
        + math.floor(shieldSpec.color.b)
      assert.is_true(#botUnit.fresnelCalls >= 1)
      assert.are.equal(expectedShieldRgb, botUnit.fresnelCalls[#botUnit.fresnelCalls].rgbInt)

      botUnit.Parent = nil
      botChildRemoved:Fire(botUnit)
      frameSignal:Fire(1 / 60)
      assert.are.equal(3, count_visible_render_units())
    end)

    ClientInit.Destroy()
    assert.is_true(ok, tostring(err))
    assert.are.equal(0, botChildAdded.count())
    assert.are.equal(0, botChildRemoved.count())
  end)
end)
