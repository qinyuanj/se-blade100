local Config = require("common.kernel.api").Config
local GmProtocol = require("common.protocol.api").GmProtocol
local ClientInit = require("client.app.api").Bootstrap
local UiLayout = require("client.ui_kit.api").UiLayout
local UiStyle = require("client.ui_kit.api").UiStyle
local UiGmPanel = require("client.devtools.gm.api").UiGmPanel
local RelayoutEnv = require("tests.support.relayout_test_env")

local make_relayout_env = RelayoutEnv.make_relayout_env
local compute_screen_rect = RelayoutEnv.compute_screen_rect
local overlap_area = RelayoutEnv.overlap_area
local assert_inside = RelayoutEnv.assert_inside

local function local_rect(node)
  local x1 = (node.Position and node.Position.x or 0) - (node.Size and node.Size.x or 0) * 0.5
  local y1 = (node.Position and node.Position.y or 0) - (node.Size and node.Size.y or 0) * 0.5
  local w = node.Size and node.Size.x or 0
  local h = node.Size and node.Size.y or 0
  return { x1 = x1, y1 = y1, x2 = x1 + w, y2 = y1 + h, w = w, h = h }
end

local function rect_from_center(cx, cy, w, h)
  return {
    x1 = cx - w * 0.5,
    y1 = cy - h * 0.5,
    x2 = cx + w * 0.5,
    y2 = cy + h * 0.5,
    w = w,
    h = h,
  }
end

local function assert_gm_zero_overlap_with_hud_and_coregui(toggleRect, drawerRect, layout, sw, tag, minDrawerW, fx)
  local gm = layout.gm
  assert.is_table(gm, tag .. " UiLayout.Compute 缺少 gm 字段")
  assert.is_true(toggleRect.h >= 44 - 1e-2, tag .. " toggle 高度须 >= 44px")
  assert.is_true(drawerRect.w >= minDrawerW - 1e-2, tag .. " drawer 宽度须 >= " .. tostring(minDrawerW) .. "px")
  assert.is_true(drawerRect.h > 0, tag .. " drawer 高度须 > 0")

  for name, r in pairs({ toggle = toggleRect, drawer = drawerRect }) do
    assert.is_true(r.x1 >= layout.safeX - 1e-2, tag .. " " .. name .. " 越过左安全边")
    assert.is_true(r.x2 <= sw - layout.safeX + 1e-2, tag .. " " .. name .. " 越过右安全边")
    assert.is_true(r.y1 >= -1e-2, tag .. " " .. name .. " 越过底边")
    assert.is_true(r.y2 <= layout.topSafeY + 1e-2, tag .. " " .. name .. " 越过 topSafeY")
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
    hudRing     = rect_from_center(h.ringCenter.x, h.ringCenter.y, h.ringOuterDiameter, h.ringOuterDiameter),
    survival    = h.statusCapsuleArea,
    fxBanner    = rect_from_center(h.fxBannerCenter.x, h.fxBannerCenter.y, h.fxBannerSize.w, h.fxBannerSize.h),
    miniBoard   = rect_from_center(h.miniBoardCenter.x, h.miniBoardCenter.y, h.miniBoardSize.w, h.miniBoardSize.h),
    useItem     = rect_from_center(h.useItemCenter.x, h.useItemCenter.y, h.useItemSize.w, h.useItemSize.h),
    statsCol    = rect_from_center(h.statsColCenter.x, h.statsColCenter.y, h.statsItemSize.w, statsTotalH),
  }
  if fx and fx.byName and fx.byName.ring_reforge then
    blockers.reforgeRing = compute_screen_rect(fx.byName.ring_reforge, fx.rootNode)
  end
  if fx and fx.byName and fx.byName.label_bladeAlive then
    blockers.bladeAlive = compute_screen_rect(fx.byName.label_bladeAlive, fx.rootNode)
  end

  for blockerName, blockerRect in pairs(blockers) do
    local toggleArea = overlap_area(toggleRect, blockerRect)
    local drawerArea = overlap_area(drawerRect, blockerRect)
    assert.are.equal(0.0, toggleArea, string.format("%s btn_gmToggle 与 %s 重叠 %.4f px²", tag, blockerName, toggleArea))
    assert.are.equal(0.0, drawerArea, string.format("%s panel_gmDrawer 与 %s 重叠 %.4f px²", tag, blockerName, drawerArea))
  end
end

local function assert_row_children_packed(rowNode, childNodes, tag)
  local rowRect = { x1 = 0, y1 = 0, x2 = rowNode.Size.x, y2 = rowNode.Size.y, w = rowNode.Size.x, h = rowNode.Size.y }
  assert.is_true(rowRect.w > 0 and rowRect.h > 0, tag .. " row size must be > 0")
  local rects = {}
  for idx, ch in ipairs(childNodes) do
    local r = local_rect(ch)
    assert.is_true(r.w > 0 and r.h > 0, tag .. " child " .. idx .. " non-positive size")
    assert_inside(r, rowRect, tag .. " child " .. idx)
    if idx > 1 then
      assert.are.equal(0, overlap_area(rects[idx - 1], r), tag .. " overlap between " .. (idx - 1) .. " and " .. idx)
      assert.is_true(rects[idx - 1].x2 <= r.x1 + 1e-2, tag .. " order broken at " .. idx)
    end
    rects[idx] = r
  end
end

local function assert_gm_internal_geometry(fx, tag)
  local drawerRect = compute_screen_rect(fx.byName.panel_gmDrawer, fx.rootNode)
  local innerNode = fx.byName.panel_gmDrawerInner
  local innerRect = compute_screen_rect(innerNode, fx.rootNode)
  assert_inside(innerRect, drawerRect, tag .. " drawerInner")

  local titleRect = compute_screen_rect(fx.byName.label_gmTitle, fx.rootNode)
  local statusRect = compute_screen_rect(fx.byName.label_gmStatus, fx.rootNode)
  local closeRect = compute_screen_rect(fx.byName.btn_gmClose, fx.rootNode)
  local tabsRect = compute_screen_rect(fx.byName.panel_gmTabs, fx.rootNode)
  local footerRect = compute_screen_rect(fx.byName.panel_gmFooter, fx.rootNode)
  local resetRect = compute_screen_rect(fx.byName.btn_gmResetAll, fx.rootNode)
  local listSelfRect = compute_screen_rect(fx.byName.list_gmActions_self, fx.rootNode)

  assert_inside(titleRect, innerRect, tag .. " title")
  assert_inside(statusRect, innerRect, tag .. " status")
  assert_inside(closeRect, innerRect, tag .. " close")
  assert_inside(tabsRect, innerRect, tag .. " tabs")
  assert_inside(footerRect, innerRect, tag .. " footer")
  assert_inside(resetRect, footerRect, tag .. " resetBtn")
  assert_inside(listSelfRect, innerRect, tag .. " listSelf")

  assert.are.equal(0, overlap_area(titleRect, statusRect), tag .. " title vs status")
  assert.are.equal(0, overlap_area(statusRect, closeRect), tag .. " status vs close")
  assert.are.equal(0, overlap_area(titleRect, tabsRect), tag .. " title vs tabs")
  assert.are.equal(0, overlap_area(closeRect, tabsRect), tag .. " close vs tabs")
  assert.are.equal(0, overlap_area(tabsRect, listSelfRect), tag .. " tabs vs list")
  assert.are.equal(0, overlap_area(listSelfRect, footerRect), tag .. " list vs footer")

  local tabNodes = {
    fx.byName.btn_gmTab_self,
    fx.byName.btn_gmTab_items,
    fx.byName.btn_gmTab_range,
  }
  assert_row_children_packed(fx.byName.panel_gmTabs, tabNodes, tag .. " tabBar")

  assert_row_children_packed(fx.byName.row_gm_aiTargets, {
    fx.byName.btn_gmAiTarget_0,
    fx.byName.btn_gmAiTarget_15,
    fx.byName.btn_gmAiTarget_30,
    fx.byName.btn_gmAiTarget_60,
    fx.byName.btn_gmAiTarget_100,
  }, tag .. " aiTargets")
  local firstRow = fx.byName.row_gm_self_1
  assert_row_children_packed(firstRow, firstRow.children, tag .. " actionRow1")
  local rangeRow1 = fx.byName.row_gm_range_1
  assert_row_children_packed(rangeRow1, rangeRow1.children, tag .. " rangeRow1")
end

describe("blade100 Studio GM 调试抽屉多画幅适配与窄屏保底原地重排 (#57)", function()
  after_each(function()
    ClientInit.Destroy()
  end)

  it("A. 非 Studio 环境下不挂载 GM 面板，运行期缩放与直接调用 ApplyLayout 均安全无报错", function()
    local fx = make_relayout_env({ sw = 1922, sh = 1080, isStudio = false })
    local rt = ClientInit.Init({ env = fx.env, isStudio = false })
    assert.is_nil(rt.views.gm)
    assert.is_nil(fx.byName.btn_gmToggle)
    assert.is_nil(fx.byName.panel_gmDrawer)

    local dims = { { 1920, 1441 }, { 2402, 1080 }, { 500, 480 } }
    for idx, dim in ipairs(dims) do
      fx.set_device_resolution(dim[1], dim[2])
      fx.set_time(11.0 + idx * 0.1)
      fx.frameSignal:Fire()
    end
    assert.is_nil(fx.byName.btn_gmToggle)
    assert.is_nil(fx.byName.panel_gmDrawer)

    local standalone = UiGmPanel.new()
    assert.is_false(standalone:Init({
      world = fx.env.game:GetService("World"),
      rootNode = fx.rootNode,
      isStudio = false,
    }))
    assert.is_false(standalone:ApplyLayout(1440, 1080))
    assert.is_false(standalone:ApplyLayout(UiLayout.Compute(500, 480)))
  end)

  it("B. Studio 模式下全 5 档固定预设（实机+参考）与 4:3~21:9 连续横屏：位于左上安全区、与全量 CoreGui 热区及 7 个既有 HUD 严格 0.0 重叠、内部零溢出且无声明式 AdaptMode", function()
    local cases = {
      { name = "4:3 real",       sw = 1920, sh = 1441 },
      { name = "4:3 ref",        sw = 1440, sh = 1080 },
      { name = "16:10 real",     sw = 1920, sh = 1199 },
      { name = "16:10 ref",      sw = 1728, sh = 1080 },
      { name = "16:9 real",      sw = 1922, sh = 1080 },
      { name = "16:9 720p",      sw = 1280, sh = 720 },
      { name = "16:9 1080p",     sw = 1920, sh = 1080 },
      { name = "19:9 real",      sw = 2280, sh = 1080 },
      { name = "19.5:9 2340",    sw = 2340, sh = 1080 },
      { name = "19.5:9 2532",    sw = 2532, sh = 1170 },
      { name = "20:9 real",      sw = 2402, sh = 1080 },
      { name = "free 1920x1254", sw = 1920, sh = 1254 },
      { name = "free 1920x1413", sw = 1920, sh = 1413 },
      { name = "free 2520x1080", sw = 2520, sh = 1080 },
      { name = "free 1600x1000", sw = 1600, sh = 1000 },
      { name = "free 1024x768",  sw = 1024, sh = 768 },
    }

    local fx = make_relayout_env({ sw = 1922, sh = 1080, isStudio = true })
    local rt = ClientInit.Init({ env = fx.env, isStudio = true })
    assert.is_not_nil(rt.views.gm)
    rt.views.gm:SetExpanded(true)
    rt.views.gm:SelectTab("range")

    for idx, c in ipairs(cases) do
      fx.set_device_resolution(c.sw, c.sh)
      fx.set_time(20.0 + idx * 0.1)
      fx.frameSignal:Fire()

      local layout = UiLayout.Compute(c.sw, c.sh)
      local tag = c.name .. "(" .. c.sw .. "x" .. c.sh .. ")"
      local toggleRect = compute_screen_rect(fx.byName.btn_gmToggle, fx.rootNode)
      local drawerRect = compute_screen_rect(fx.byName.panel_gmDrawer, fx.rootNode)

      assert.is_near(layout.gm.toggleCenter.x, fx.byName.btn_gmToggle.Position.x, 1e-2)
      assert.is_near(layout.gm.toggleCenter.y, fx.byName.btn_gmToggle.Position.y, 1e-2)
      assert.is_near(layout.gm.toggleSize.w, fx.byName.btn_gmToggle.Size.x, 1e-2)
      assert.is_near(layout.gm.toggleSize.h, fx.byName.btn_gmToggle.Size.y, 1e-2)
      assert.is_near(layout.gm.drawerCenter.x, fx.byName.panel_gmDrawer.Position.x, 1e-2)
      assert.is_near(layout.gm.drawerCenter.y, fx.byName.panel_gmDrawer.Position.y, 1e-2)
      assert.is_near(layout.gm.drawerSize.w, fx.byName.panel_gmDrawer.Size.x, 1e-2)
      assert.is_near(layout.gm.drawerSize.h, fx.byName.panel_gmDrawer.Size.y, 1e-2)

      assert.is_true(toggleRect.y2 <= layout.topLeftSafeY + 1e-2, tag .. " toggle topLeftSafeY")
      assert.is_true(toggleRect.y1 >= layout.zones.joystick.y2 - 1e-2, tag .. " toggle above joystick")
      assert.is_true(drawerRect.y2 <= layout.topLeftSafeY + 1e-2, tag .. " drawer topLeftSafeY")
      assert.is_true(drawerRect.y1 >= layout.zones.joystick.y2 - 1e-2, tag .. " drawer above joystick")

      assert.is_true(toggleRect.x1 >= layout.leftSysRailX - 1e-2, tag .. " toggle clears leftSysRail")
      assert.is_true(drawerRect.x1 >= layout.leftSysRailX - 1e-2, tag .. " drawer clears leftSysRail")
      assert_gm_zero_overlap_with_hud_and_coregui(toggleRect, drawerRect, layout, c.sw, tag, c.sw <= 1024 and 150 or 180, fx)
      assert_gm_internal_geometry(fx, tag)
    end

    for _, node in ipairs(fx.created) do
      assert.is_nil(node.LeftAdaptMode)
      assert.is_nil(node.RightAdaptMode)
      assert.is_nil(node.TopAdaptMode)
      assert.is_nil(node.BottomAdaptMode)
      assert.is_nil(node.AnchorXAdaptMode)
      assert.is_nil(node.AnchorYAdaptMode)
    end
  end)

  it("C. 极端窄自由比例下抽屉维持最小可用宽保底不坍塌不越屏、内部按钮零溢出零重叠，收起态开关仍在左上安全区内可点击", function()
    local extremes = {
      { name = "narrow 500x480",  sw = 500,  sh = 480 },
      { name = "square 640x640",  sw = 640,  sh = 640 },
      { name = "portrait 720x1280", sw = 720, sh = 1280 },
      { name = "small 800x480",   sw = 800,  sh = 480 },
      { name = "tiny 320x240",    sw = 320,  sh = 240 },
    }

    local fx = make_relayout_env({ sw = 1922, sh = 1080, isStudio = true })
    local rt = ClientInit.Init({ env = fx.env, isStudio = true })
    rt.views.gm:SetExpanded(true)

    for idx, c in ipairs(extremes) do
      fx.set_device_resolution(c.sw, c.sh)
      fx.set_time(30.0 + idx * 0.1)
      fx.frameSignal:Fire()

      local layout = UiLayout.Compute(c.sw, c.sh)
      local railInnerW = math.max(1, layout.rightSysRailX - layout.leftSysRailX)
      local minExpectedW = math.min(180 * layout.scale, railInnerW)
      local screenRect = { x1 = 0, y1 = 0, x2 = c.sw, y2 = c.sh, w = c.sw, h = c.sh }
      local tag = c.name .. "(" .. c.sw .. "x" .. c.sh .. ")"

      local toggleRect = compute_screen_rect(fx.byName.btn_gmToggle, fx.rootNode)
      local drawerRect = compute_screen_rect(fx.byName.panel_gmDrawer, fx.rootNode)

      assert_inside(toggleRect, screenRect, tag .. " toggle screen")
      assert_inside(drawerRect, screenRect, tag .. " drawer screen")

      if c.sw == 500 and c.sh == 480 then
        assert.is_true(layout.gm.isCompactFallback, tag .. " expected compact fallback")
      end
      if c.sw == 800 and c.sh == 480 then
        assert_gm_zero_overlap_with_hud_and_coregui(toggleRect, drawerRect, layout, c.sw, tag, 120, fx)
      end
      assert.is_true(drawerRect.w >= minExpectedW - 1e-2, tag .. " min usable width")
      assert.is_true(drawerRect.x1 >= layout.leftSysRailX - 1e-2, tag .. " drawer leftSysRail")
      assert.is_true(drawerRect.x2 <= layout.rightSysRailX + 1e-2, tag .. " drawer rightSysRail")

      assert.is_true(toggleRect.x1 >= layout.leftSysRailX - 1e-2, tag .. " toggle leftSysRail")
      assert.is_true(toggleRect.y2 <= layout.topLeftSafeY + 1e-2, tag .. " toggle topLeftSafeY")
      assert.is_true(toggleRect.w >= math.min(120, railInnerW) - 1e-2, tag .. " toggle clickable w")
      assert.is_true(toggleRect.h >= math.min(44, layout.topLeftSafeY) - 1e-2, tag .. " toggle clickable h")

      assert_gm_internal_geometry(fx, tag)
    end
  end)

  it("D. 展开并切至 range 页签修改 AI 水位与状态后连续缩放：零新建/销毁/查找，全部调试态完整保留且几何同步更新", function()
    local fx = make_relayout_env({ sw = 1922, sh = 1080, isStudio = true })
    local rt = ClientInit.Init({ env = fx.env, isStudio = true })
    local gm = rt.views.gm

    fx.byName.btn_gmToggle.OnClicked:Fire("p1")
    fx.byName.btn_gmTab_range.OnClicked:Fire("p1")
    fx.byName.btn_gmAiTarget_60.OnClicked:Fire("p1")

    gm:UpdateState({
      state = Config.PLAYER_STATE.ALIVE,
      bladeLevel = 7,
      aliveBladeCount = 12,
      bladeCount = 12,
      killCount = 9,
    })
    gm:OnAck({ kind = "gm_ack", ok = true, action = "ai_set_target", target = 60 })

    local origDrawerW = fx.byName.panel_gmDrawer.Size.x
    local origDrawerY = fx.byName.panel_gmDrawer.Position.y
    local origStatusTxt = fx.byName.label_gmStatus.Text
    assert.are.equal("AI 目标人数: 60", origStatusTxt)

    fx.reset_create_count()
    fx.reset_find_count()

    local resizeSeq = {
      { 1920, 1441 },
      { 500,  480 },
      { 2402, 1080 },
      { 1440, 1080 },
    }
    for i, dim in ipairs(resizeSeq) do
      fx.set_device_resolution(dim[1], dim[2])
      fx.set_time(40.0 + i * 0.1)
      fx.frameSignal:Fire()
    end

    assert.are.equal(0, fx.get_create_count())
    assert.are.equal(0, fx.get_find_count())
    for _, n in ipairs(fx.created) do
      assert.is_false(n.removed)
    end

    assert.is_true(gm:GetExpanded())
    assert.is_false(fx.byName.btn_gmToggle.Visible)
    assert.is_true(fx.byName.panel_gmDrawer.Visible)
    assert.are.equal("range", gm:GetActiveTab())
    assert.is_true(fx.byName.list_gmActions_range.Visible)
    assert.is_false(fx.byName.list_gmActions_self.Visible)
    assert.is_true(fx.byName.bar_gmTabAccent_range.Visible)
    assert.are.equal(origStatusTxt, fx.byName.label_gmStatus.Text)
    local style = UiStyle.STYLE
    assert.are.equal(style.BTN_CTA_BLUE_COLOR.r, fx.byName.btn_gmAiTarget_60.Color.r)
    assert.are.equal(style.PARCHMENT_INSET_COLOR.r, fx.byName.btn_gmAiTarget_0.Color.r)

    local finalLayout = UiLayout.Compute(1440, 1080)
    assert.is_true(math.abs(fx.byName.panel_gmDrawer.Size.x - origDrawerW) > 5 or math.abs(fx.byName.panel_gmDrawer.Position.y - origDrawerY) > 5)
    assert.is_near(finalLayout.gm.drawerSize.w, fx.byName.panel_gmDrawer.Size.x, 1e-2)
    assert.is_near(finalLayout.gm.drawerSize.h, fx.byName.panel_gmDrawer.Size.y, 1e-2)
    assert.is_near(finalLayout.gm.toggleCenter.x, fx.byName.btn_gmToggle.Position.x, 1e-2)
    assert.is_near(finalLayout.gm.toggleCenter.y, fx.byName.btn_gmToggle.Position.y, 1e-2)
    assert_gm_internal_geometry(fx, "after resize 1440x1080")

    local clearBefore = #fx.gmEventsSent
    fx.byName.btn_gmAct_ai_clear_bots.OnClicked:Fire("p1")
    assert.are.equal(clearBefore + 1, #fx.gmEventsSent)
    assert.are.equal("ai_clear_bots", fx.gmEventsSent[#fx.gmEventsSent].action)
    gm:OnAck({ kind = "gm_ack", ok = true, action = "ai_clear_bots", target = 0 })
    assert.are.equal("已执行: 清空AI蛋仔", fx.byName.label_gmStatus.Text)
    assert.are.equal(style.BTN_CTA_BLUE_COLOR.r, fx.byName.btn_gmAiTarget_0.Color.r)
    assert.are.equal(style.PARCHMENT_INSET_COLOR.r, fx.byName.btn_gmAiTarget_60.Color.r)
    assert.is_true(gm:ApplyLayout(1920, 1080))
    assert.are.equal(style.BTN_CTA_BLUE_COLOR.r, fx.byName.btn_gmAiTarget_0.Color.r)
    assert.are.equal(style.PARCHMENT_INSET_COLOR.r, fx.byName.btn_gmAiTarget_60.Color.r)
    assert.are.equal(0, fx.get_create_count())
    assert.are.equal(0, fx.get_find_count())

    local sentBefore = #fx.gmEventsSent
    fx.byName.btn_gmAct_dummy_patrol.OnClicked:Fire("p1")
    assert.are.equal(sentBefore + 1, #fx.gmEventsSent)
    local lastCmd = fx.gmEventsSent[#fx.gmEventsSent]
    assert.are.equal("dummy_action", lastCmd.action)
    assert.are.equal("toggle_patrol", lastCmd.op)
    assert.is_true(GmProtocol.validate_command(lastCmd))

    fx.byName.btn_gmClose.OnClicked:Fire("p1")
    assert.is_false(gm:GetExpanded())
    assert.is_true(gm:ApplyLayout(2280, 1080))
    assert.is_false(gm:GetExpanded())
    assert.is_true(fx.byName.btn_gmToggle.Visible)
    assert.is_false(fx.byName.panel_gmDrawer.Visible)
    local layout19 = UiLayout.Compute(2280, 1080)
    assert.is_near(layout19.gm.toggleCenter.x, fx.byName.btn_gmToggle.Position.x, 1e-2)
    assert.is_near(layout19.gm.toggleCenter.y, fx.byName.btn_gmToggle.Position.y, 1e-2)
    assert.are.equal(0, fx.get_create_count())
    assert.are.equal(0, fx.get_find_count())
  end)

  it("E. 顶栏标题与状态在五档下使用紧凑单行字号与精简格式，避免裁切与折行 (#59)", function()
    local fx = make_relayout_env({ sw = 1922, sh = 1080 })
    local rt = ClientInit.start({ env = fx.env, isStudio = true })
    local gm = rt.views.gm
    gm:SetExpanded(true)
    gm:UpdateState({
      state = Config.PLAYER_STATE.ALIVE,
      bladeLevel = 3,
      aliveBladeCount = 5,
      bladeCount = 5,
      killCount = 5,
      invulnerableRemain = 3.5,
    })

    assert.are.equal("Lv.3 刀5/5 杀5 [无敌]", fx.byName.label_gmStatus.Text)
    local presets = {
      { name = "4:3", sw = 1920, sh = 1440 },
      { name = "16:10", sw = 1920, sh = 1200 },
      { name = "16:9", sw = 1922, sh = 1080 },
      { name = "19:9", sw = 2280, sh = 1080 },
      { name = "20:9", sw = 2402, sh = 1080 },
    }
    for _, preset in ipairs(presets) do
      local layout = UiLayout.Compute(preset.sw, preset.sh)
      assert.is_true(gm:ApplyLayout(preset.sw, preset.sh))
      assert.is_true(fx.byName.label_gmTitle.FontSize <= math.ceil(17 * layout.scale), preset.name .. " title font")
      assert.is_true(fx.byName.label_gmStatus.FontSize <= math.ceil(14 * layout.scale), preset.name .. " status font")
      assert.is_true(fx.byName.label_gmStatus.Size.x > fx.byName.label_gmTitle.Size.x, preset.name .. " status wider than title")
    end
  end)
end)
