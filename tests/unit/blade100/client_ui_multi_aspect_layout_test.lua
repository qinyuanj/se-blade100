local UiKit = require("client.ui_kit.api")
local UiLayout = UiKit.UiLayout
local EuiPrimitives = UiKit.EuiPrimitives
local UiHudView = require("client.hud.api").UiHudView
local UiRespawnShopView = require("client.menus.api").UiRespawnShopView
local UiLeaderboardView = require("client.menus.api").UiLeaderboardView
local UiGmPanel = require("client.devtools.gm.api").UiGmPanel

local function is_finite(v)
  return type(v) == "number" and v == v and v > -math.huge and v < math.huge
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

local function assert_valid_rect(r, sw, sh, label)
  assert.is_true(is_finite(r.x1) and is_finite(r.y1) and is_finite(r.x2) and is_finite(r.y2), label .. " 含非有限坐标")
  assert.is_true(r.x2 >= r.x1 - 1e-6 and r.y2 >= r.y1 - 1e-6, label .. " 出现负尺寸")
  assert.is_true(r.x1 >= -1e-4 and r.y1 >= -1e-4 and r.x2 <= sw + 1e-4 and r.y2 <= sh + 1e-4,
    string.format("%s 越出屏幕 [0..%d, 0..%d]: (%.2f,%.2f)-(%.2f,%.2f)", label, sw, sh, r.x1, r.y1, r.x2, r.y2))
end

local FIVE_PRESETS = {
  { sw = 1920, sh = 1441, label = "4:3 实机 1920x1441",   wide = false },
  { sw = 1920, sh = 1199, label = "16:10 实机 1920x1199", wide = false },
  { sw = 1922, sh = 1080, label = "16:9 实机 1922x1080",  wide = false },
  { sw = 2280, sh = 1080, label = "19:9 实机 2280x1080",  wide = true  },
  { sw = 2402, sh = 1080, label = "20:9 实机 2402x1080",  wide = true  },
}

local REFERENCE_RES = {
  { sw = 1440, sh = 1080, label = "4:3 参考 1440x1080",    wide = false },
  { sw = 1024, sh = 768,  label = "4:3 参考 1024x768",     wide = false },
  { sw = 1728, sh = 1080, label = "16:10 参考 1728x1080",  wide = false },
  { sw = 1280, sh = 800,  label = "16:10 参考 1280x800",   wide = false },
  { sw = 1920, sh = 1080, label = "16:9 参考 1920x1080",   wide = false },
  { sw = 1280, sh = 720,  label = "16:9 参考 1280x720",    wide = false },
  { sw = 2340, sh = 1080, label = "19.5:9 参考 2340x1080", wide = true  },
  { sw = 2400, sh = 1080, label = "20:9 参考 2400x1080",   wide = true  },
}

local ALL_STANDARD = {}
for _, item in ipairs(FIVE_PRESETS) do ALL_STANDARD[#ALL_STANDARD + 1] = item end
for _, item in ipairs(REFERENCE_RES) do ALL_STANDARD[#ALL_STANDARD + 1] = item end

local function expected_scale(sw, sh)
  local s = math.min(sh / 1080, sw / 1728)
  if s < 0.55 then return 0.55 end
  if s > 1.35 then return 1.35 end
  return s
end

local function assert_hud_invariants(layout, label, requireMinItem80)
  local sw, sh = layout.sw, layout.sh
  local z = layout.zones
  local h = layout.hud

  local ringRect = rect_from_center(h.ringCenter.x, h.ringCenter.y, h.ringOuterDiameter, h.ringOuterDiameter)
  local bannerRect = rect_from_center(h.fxBannerCenter.x, h.fxBannerCenter.y, h.fxBannerSize.w, h.fxBannerSize.h)
  local miniRect = rect_from_center(h.miniBoardCenter.x, h.miniBoardCenter.y, h.miniBoardSize.w, h.miniBoardSize.h)
  local toggleRect = rect_from_center(h.statsToggleCenter.x, h.statsToggleCenter.y, h.statsToggleSize.w, h.statsToggleSize.h)
  local statsRect = rect_from_center(h.statsPanelCenter.x, h.statsPanelCenter.y, h.statsPanelSize.w, h.statsPanelSize.h)
  local useRect = rect_from_center(h.useItemCenter.x, h.useItemCenter.y, h.useItemSize.w, h.useItemSize.h)
  local jumpCoreRect = rect_from_center(z.jumpCore.cx, z.jumpCore.cy, z.jumpCore.w, z.jumpCore.h)
  local rollCoreRect = rect_from_center(z.rollCore.cx, z.rollCore.cy, z.rollCore.w, z.rollCore.h)

  local hudRects = {
    ring = ringRect, survival = h.statusCapsuleArea, banner = bannerRect,
    mini = miniRect, statsToggle = toggleRect, statsPanel = statsRect, useItem = useRect,
  }
  for name, r in pairs(hudRects) do
    assert_valid_rect(r, sw, sh, label .. " " .. name)
    assert.are.equal(0.0, intersection_area(r, z.topLeftSys), label .. " " .. name .. " 与 topLeftSys 重叠")
    assert.are.equal(0.0, intersection_area(r, z.topRightSys), label .. " " .. name .. " 与 topRightSys 重叠")
    assert.are.equal(0.0, intersection_area(r, z.joystick), label .. " " .. name .. " 与 joystick 重叠")
    assert.are.equal(0.0, intersection_area(r, jumpCoreRect), label .. " " .. name .. " 与 jumpCore 重叠")
    assert.are.equal(0.0, intersection_area(r, rollCoreRect), label .. " " .. name .. " 与 rollCore 重叠")
    assert.are.equal(0.0, intersection_area(r, z.centerClear), label .. " " .. name .. " 侵入 centerClear")
  end

  local pairsToCheck = {
    { "ring", ringRect, "useItem", useRect },
    { "survival", h.statusCapsuleArea, "useItem", useRect },
    { "banner", bannerRect, "mini", miniRect },
    { "mini", miniRect, "statsToggle", toggleRect },
    { "mini", miniRect, "statsPanel", statsRect },
    { "mini", miniRect, "useItem", useRect },
    { "statsToggle", toggleRect, "statsPanel", statsRect },
    { "statsToggle", toggleRect, "useItem", useRect },
    { "statsPanel", statsRect, "useItem", useRect },
  }
  for _, p in ipairs(pairsToCheck) do
    assert.are.equal(0.0, intersection_area(p[2], p[4]),
      string.format("%s %s 与 %s 重叠", label, p[1], p[3]))
  end

  assert.is_true(miniRect.x1 >= layout.leftSysRailX - 1e-5, label .. " miniBoard 与左系统栏重叠")
  assert.is_true(statsRect.x2 <= layout.rightSysRailX + 1e-5, label .. " statsPanel 与右系统栏重叠")
  assert.is_true(toggleRect.x2 <= layout.rightSysRailX + 1e-5, label .. " statsToggle 与右系统栏重叠")
  assert.is_true(useRect.x2 <= layout.rightSysRailX + 1e-5, label .. " useItem 与右系统栏重叠")
  assert.is_true(miniRect.x2 <= bannerRect.x1 + 1e-5, label .. " miniBoard 须在 banner 左侧")
  assert.is_true(bannerRect.x2 <= statsRect.x1 + 1e-5, label .. " statsPanel 须在 banner 右侧")
  assert.is_true(useRect.y1 >= z.jumpCore.cy + z.jumpCore.radius - 1e-4, label .. " useItem 未避让跳跃键顶缘")
  if requireMinItem80 then
    assert.is_true(h.useItemSize.w >= 80 - 1e-4 and h.useItemSize.h >= 80 - 1e-4,
      string.format("%s useItem 尺寸 %.1fx%.1f 小于 80x80", label, h.useItemSize.w, h.useItemSize.h))
  end
end

describe("blade100 多画幅双轴缩放与全画幅安全区几何契约 (#53)", function()
  it("五档实机与八档参考分辨率严格遵守双轴缩放公式与 aspect>=1.95 全面屏安全边距", function()
    for _, item in ipairs(ALL_STANDARD) do
      local l = UiLayout.Compute(item.sw, item.sh)
      assert.are.equal(item.sw, l.sw, item.label)
      assert.are.equal(item.sh, l.sh, item.label)
      assert.is_near(expected_scale(item.sw, item.sh), l.scale, 1e-6, item.label .. " scale")
      assert.are.equal(item.wide, l.isWide, item.label .. " isWide")

      local expectedSafeX = item.wide and (item.sw * 0.045) or (item.sw * 0.025)
      assert.is_near(expectedSafeX, l.safeX, 1e-6, item.label .. " safeX")
      assert.is_true(is_finite(l.safeBottom), item.label .. " safeBottom")
      if item.wide then
        assert.is_true(l.safeBottom > 0, item.label .. " 全面屏须启用底部安全上提")
      else
        assert.are.equal(0, l.safeBottom, item.label .. " 非全面屏底部安全上提为 0")
      end

      assert.is_true(is_finite(l.topLeftSafeY) and l.topLeftSafeY <= l.topSafeY + 1e-6, item.label .. " topLeftSafeY")
    end

    local l199 = UiLayout.Compute(2280, 1080)
    local l169 = UiLayout.Compute(1920, 1080)
    assert.is_true(l199.hud.ringCenter.y > l169.hud.ringCenter.y, "19:9 全面屏底部生命环须高于 16:9")

    local l43Real = UiLayout.Compute(1920, 1441)
    local l43Ref = UiLayout.Compute(1440, 1080)
    assert.is_near(l43Real.scale / l43Real.sw, l43Ref.scale / l43Ref.sw, 1e-6, "4:3 实机与参考画幅尺度不变性")
  end)

  it("五档实机与八档参考分辨率 HUD 零重叠、退出中心净空区、避让实机校准 CoreGui 且道具键 >= 80x80", function()
    for _, item in ipairs(ALL_STANDARD) do
      local l = UiLayout.Compute(item.sw, item.sh)
      assert_hud_invariants(l, item.label, true)

      local cs = math.min(item.sh / 1080, item.sw / 1920, 1.0)
      assert.is_near(item.sw - 246 * cs, l.zones.jumpCore.cx, 1e-4, item.label .. " jumpCore.cx")
      assert.is_near(296 * cs, l.zones.jumpCore.cy, 1e-4, item.label .. " jumpCore.cy")
      assert.is_near(140 * cs, l.zones.jumpCore.radius, 1e-4, item.label .. " jumpCore.radius")
      assert.is_near(item.sw - 393 * cs, l.zones.rollCore.cx, 1e-4, item.label .. " rollCore.cx")
      assert.is_near(94 * cs, l.zones.rollCore.cy, 1e-4, item.label .. " rollCore.cy")
      assert.is_near(78 * cs, l.zones.rollCore.radius, 1e-4, item.label .. " rollCore.radius")
      local useBottom = l.hud.useItemCenter.y - l.hud.useItemSize.h * 0.5
      assert.is_true(useBottom >= 452 * cs - 1e-4, item.label .. " useItem 底缘须 >= 452*coreScale")
    end
  end)

  it("复活商城按满屏布置且水平避开左右系统栏、超宽屏受 2280*scale 上限约束居中，全画幅 4 列卡片与双 CTA 无负尺寸/重叠/越屏", function()
    local shopCases = {}
    for _, item in ipairs(ALL_STANDARD) do shopCases[#shopCases + 1] = item end
    shopCases[#shopCases + 1] = { sw = 3440, sh = 1080, label = "超宽 3440x1080", wide = true }
    shopCases[#shopCases + 1] = { sw = 800,  sh = 480,  label = "极小 800x480",  wide = false }

    for _, item in ipairs(shopCases) do
      local l = UiLayout.Compute(item.sw, item.sh)
      local r = l.respawn
      local panelRect = rect_from_center(r.modalCenter.x, r.modalCenter.y, r.modalW, r.modalH)
      assert.is_true(r.safeSide >= l.leftSysRailX - 1e-5, item.label .. " safeSide 未避开左系统栏")
      assert.is_true(r.safeSide >= item.sw - l.rightSysRailX - 1e-5, item.label .. " safeSide 未避开右系统栏")
      assert.is_true(r.modalW <= 2280 * l.scale + 1e-5, item.label .. " modalW 超过 2280*scale 上限")
      assert.is_true(r.modalW <= item.sw - 2 * l.safeX + 1e-5, item.label .. " modalW 越出左右安全区")
      assert.is_true(r.modalW <= l.rightSysRailX - l.leftSysRailX + 1e-5, item.label .. " modalW 越出左右系统栏间距")
      assert.is_true(r.safeSide >= l.zones.topLeftSys.x2 - 1e-5 and r.safeSide >= item.sw - l.zones.topRightSys.x1 - 1e-5, item.label .. " safeSide 未避开完整原生局部栏")
      assert.is_true(intersection_area(panelRect, l.zones.topLeftSys) <= 1e-6, item.label .. " 复活面板与左上原生包络重叠")
      assert.is_true(intersection_area(panelRect, l.zones.topRightSys) <= 1e-6, item.label .. " 复活面板与右上原生包络重叠")
      assert.is_true(intersection_area(panelRect, l.zones.leftSysRail) <= 1e-6, item.label .. " 复活面板与 leftSysRail 重叠")
      assert.is_true(intersection_area(panelRect, l.zones.rightSysRail) <= 1e-6, item.label .. " 复活面板与 rightSysRail 重叠")
      assert.is_true(r.modalH <= item.sh + 1e-5, item.label .. " modalH 越出屏高")
      assert.is_true(panelRect.y1 >= l.safeBottom - 1e-5, item.label .. " 复活面板侵入底部安全区")
      assert.is_true(panelRect.y2 <= l.topSafeY + 1e-5, item.label .. " 复活面板侵入顶部安全区")
      assert.is_true(r.modalTopY <= math.min(l.topSafeY, l.zones.topLeftHat.y1) + 1e-5, item.label .. " modalTopY 避开 topSafeY 与左上帽区包络")
      assert.is_true(intersection_area(panelRect, l.zones.topLeftHat) <= 1e-6, item.label .. " 复活面板与左上帽区包络零重叠")
      assert.is_near(r.modalBottomY, l.safeBottom, 1e-5, item.label .. " modalBottomY 对齐 safeBottom")
      assert.is_near(r.modalW, r.leftColW + r.rightColW + 2 * r.pad + r.colGap, 1e-6, item.label .. " modalW 恒等式")
      assert.is_true(r.leftColW > 0 and r.rightColW > 0, item.label .. " CTA 宽度须为正")
      local leftRect = rect_from_center(r.leftPanel.x, r.leftPanel.y, r.leftPanel.w, r.leftPanel.h)
      local rightRect = rect_from_center(r.rightPanel.x, r.rightPanel.y, r.rightPanel.w, r.rightPanel.h)
      assert.is_true(r.leftPanel.w > 0 and r.leftPanel.h > 0 and r.rightPanel.w > 0 and r.rightPanel.h > 0, item.label .. " 左右栏尺寸须为正")
      assert.is_true(leftRect.x2 <= rightRect.x1 + 1e-5, item.label .. " 左右栏须左右分栏")
      assert.is_true(intersection_area(leftRect, rightRect) <= 1e-6, item.label .. " 左右栏不得重叠")
      assert.is_true(r.leftPanel.w / r.modalW >= 0.28 and r.leftPanel.w / r.modalW <= 0.42, item.label .. " 左栏约三分之一")
      assert.is_true(r.rightPanel.w > r.leftPanel.w, item.label .. " 右栏宽于左栏")
      assert.are.equal(3, r.rightGrid.cols, item.label .. " 右栏商品 3 列")
      assert.are.equal(2, r.rightGrid.rows, item.label .. " 右栏商品 2 行")
      assert.is_true(r.rightGrid.cellW > 0 and r.rightGrid.rowH > 0 and r.rightGrid.bottomRowH > 0, item.label .. " 商品网格尺寸须为正")
      assert.is_true(l.leaderboard.modalW > 0 and l.leaderboard.modalW <= item.sw - 2 * l.safeX + 1e-5, item.label .. " 榜单宽越界")
      assert.is_true(l.leaderboard.modalH > 0 and l.leaderboard.modalH <= item.sh + 1e-5, item.label .. " 榜单高越界")
    end

    local lWide = UiLayout.Compute(3440, 1080)
    assert.is_near(2280, lWide.respawn.modalW, 1e-4, "3440x1080 复活商城受 2280*scale 上限约束")
    local l1080 = UiLayout.Compute(1920, 1080)
    assert.is_near(1920 - 2 * l1080.respawn.safeSide, l1080.respawn.modalW, 1e-4, "1920x1080 复活商城铺满完整原生局部栏之间宽度")
    local l720 = UiLayout.Compute(1280, 720)
    assert.is_near(1280 - 2 * l720.respawn.safeSide, l720.respawn.modalW, 1e-4, "1280x720 复活商城铺满完整原生局部栏之间宽度")
    local l209 = UiLayout.Compute(2402, 1080)
    assert.is_near(2402 - 2 * l209.respawn.safeSide, l209.respawn.modalW, 1e-4, "2402x1080 复活商城铺满完整原生局部栏之间宽度")
    assert.is_true(l209.respawn.modalW >= 2000, "2402x1080 复活商城保持宽敞满屏观感")
  end)

  it("GM 抽屉常规五档贴左上安全区不侵 centerClear，极端窄屏保持最小可用宽保底且开关不越界", function()
    for _, item in ipairs(FIVE_PRESETS) do
      local l = UiLayout.Compute(item.sw, item.sh)
      local gm = l.gm
      local toggleRect = rect_from_center(gm.toggleCenter.x, gm.toggleCenter.y, gm.toggleSize.w, gm.toggleSize.h)
      local drawerRect = rect_from_center(gm.drawerCenter.x, gm.drawerCenter.y, gm.drawerSize.w, gm.drawerSize.h)

      assert_valid_rect(toggleRect, item.sw, item.sh, item.label .. " gm.toggle")
      assert_valid_rect(drawerRect, item.sw, item.sh, item.label .. " gm.drawer")
      assert.is_true(toggleRect.x1 >= l.safeX - 1e-5, item.label .. " toggle 左越界")
      assert.is_true(toggleRect.y2 <= l.topLeftSafeY + 1e-5, item.label .. " toggle 越过 topLeftSafeY")
      assert.is_true(drawerRect.x1 >= l.safeX - 1e-5, item.label .. " drawer 左越界")
      assert.is_true(drawerRect.y2 <= l.topLeftSafeY + 1e-5, item.label .. " drawer 越过 topLeftSafeY")
      assert.are.equal(0.0, intersection_area(drawerRect, l.zones.topLeftSys), item.label .. " drawer 撞 topLeftSys")
      assert.are.equal(0.0, intersection_area(drawerRect, l.zones.joystick), item.label .. " drawer 撞 joystick")
      assert.are.equal(0.0, intersection_area(drawerRect, l.zones.centerClear), item.label .. " drawer 侵 centerClear")
    end

    local narrowCases = {
      { sw = 800, sh = 480,  label = "800x480" },
      { sw = 720, sh = 720,  label = "720x720" },
      { sw = 720, sh = 1280, label = "720x1280" },
      { sw = 500, sh = 480,  label = "500x480" },
    }
    for _, item in ipairs(narrowCases) do
      local l = UiLayout.Compute(item.sw, item.sh)
      local gm = l.gm
      local availSafeW = math.max(1, l.rightSysRailX - l.leftSysRailX)
      local expectedMinW = math.min(180 * l.scale, availSafeW)
      assert.is_true(gm.drawerSize.w >= expectedMinW - 1e-4,
        string.format("%s GM 抽屉宽 %.2f 小于保底 %.2f", item.label, gm.drawerSize.w, expectedMinW))
      assert.is_true(gm.drawerSize.w <= availSafeW + 1e-4, item.label .. " GM 抽屉越出安全宽")
      assert.is_true(gm.drawerSize.h > 0, item.label .. " GM 抽屉高度须为正")

      local toggleRect = rect_from_center(gm.toggleCenter.x, gm.toggleCenter.y, gm.toggleSize.w, gm.toggleSize.h)
      local drawerRect = rect_from_center(gm.drawerCenter.x, gm.drawerCenter.y, gm.drawerSize.w, gm.drawerSize.h)
      assert_valid_rect(toggleRect, item.sw, item.sh, item.label .. " gm.toggle")
      assert_valid_rect(drawerRect, item.sw, item.sh, item.label .. " gm.drawer")
      assert.is_true(toggleRect.x1 >= l.safeX - 1e-5, item.label .. " toggle 左越界")
      assert.is_true(toggleRect.y2 <= l.topLeftSafeY + 1e-5, item.label .. " toggle 上越界")
    end
  end)

  it("4:3 ~ 21:9 横屏连续抽样（12 组）全部满足零重叠与安全区不变量", function()
    local samples = {
      { 1440, 1080 }, { 1520, 1080 }, { 1600, 1080 }, { 1728, 1080 },
      { 1840, 1080 }, { 1920, 1080 }, { 2040, 1080 }, { 2160, 1080 },
      { 2280, 1080 }, { 2400, 1080 }, { 2520, 1080 }, { 1920, 1254 },
    }
    for _, res in ipairs(samples) do
      local sw, sh = res[1], res[2]
      local tag = string.format("%dx%d", sw, sh)
      local l = UiLayout.Compute(sw, sh)
      assert_hud_invariants(l, tag, true)

      local margin = 36 * l.scale
      local arrowProbes = {
        { sw - 10, 10 },
        { 0, sh * 0.65 },
        { sw, sh * 0.65 },
      }
      for _, pt in ipairs(arrowProbes) do
        local cx, cy = UiLayout.ClampLeaderArrow(pt[1], pt[2], l)
        assert.is_true(is_finite(cx) and is_finite(cy), tag .. " ClampLeaderArrow 须有限")
        assert.is_true(cx >= l.leftSysRailX + margin - 1e-4 and cx <= l.rightSysRailX - margin + 1e-4, tag .. " arrow x 侵入左右系统栏")
        assert.is_true(cy >= l.safeBottom + margin - 1e-4 and cy <= l.topSafeY - margin + 1e-4, tag .. " arrow y 越界")
      end
    end
  end)

  it("极端比例与非法输入不抛错、无 NaN/负尺寸且全组件不越屏", function()
    local extremes = {
      { 640,  480,  "小屏 640x480" },
      { 720,  720,  "方屏 720x720" },
      { 720,  1280, "竖屏 720x1280" },
      { 360,  640,  "窄竖屏 360x640" },
      { 3440, 1080, "超宽 3440x1080" },
      { 3840, 1080, "带鱼屏 3840x1080" },
      { nil, nil, "nil" },
      { 0, 1080, "zero-w" },
      { 1920, -1, "neg-h" },
      { 0 / 0, 1080, "nan-w" },
      { math.huge, 720, "inf-w" },
      { "bad", "worse", "str" },
    }
    for i, e in ipairs(extremes) do
      local l = UiLayout.Compute(e[1], e[2])
      assert.is_true(is_finite(l.sw) and l.sw > 0 and is_finite(l.sh) and l.sh > 0, e[3] .. " sw/sh")
      if i >= 7 then
        assert.are.equal(1280, l.sw, e[3] .. " fallback sw")
        assert.are.equal(720, l.sh, e[3] .. " fallback sh")
      end
      assert.is_true(is_finite(l.scale) and l.scale >= 0.55 and l.scale <= 1.35, e[3] .. " scale")

      local h = l.hud
      local rects = {
        ring = rect_from_center(h.ringCenter.x, h.ringCenter.y, h.ringOuterDiameter, h.ringOuterDiameter),
        survival = h.statusCapsuleArea,
        banner = rect_from_center(h.fxBannerCenter.x, h.fxBannerCenter.y, h.fxBannerSize.w, h.fxBannerSize.h),
        mini = rect_from_center(h.miniBoardCenter.x, h.miniBoardCenter.y, h.miniBoardSize.w, h.miniBoardSize.h),
        toggle = rect_from_center(h.statsToggleCenter.x, h.statsToggleCenter.y, h.statsToggleSize.w, h.statsToggleSize.h),
        stats = rect_from_center(h.statsPanelCenter.x, h.statsPanelCenter.y, h.statsPanelSize.w, h.statsPanelSize.h),
        useItem = rect_from_center(h.useItemCenter.x, h.useItemCenter.y, h.useItemSize.w, h.useItemSize.h),
        gmToggle = rect_from_center(l.gm.toggleCenter.x, l.gm.toggleCenter.y, l.gm.toggleSize.w, l.gm.toggleSize.h),
        gmDrawer = rect_from_center(l.gm.drawerCenter.x, l.gm.drawerCenter.y, l.gm.drawerSize.w, l.gm.drawerSize.h),
      }
      for name, r in pairs(rects) do
        assert_valid_rect(r, l.sw, l.sh, e[3] .. " " .. name)
      end
      assert.is_true(l.respawn.modalW > 0 and l.respawn.modalW <= l.sw + 1e-4, e[3] .. " respawn.modalW")
      assert.is_true(l.respawn.modalH > 0 and l.respawn.modalH <= l.sh + 1e-4, e[3] .. " respawn.modalH")
      assert.is_true(l.respawn.leftColW > 0 and l.respawn.rightColW > 0, e[3] .. " respawn CTA")
      assert.is_near(l.respawn.modalW, l.respawn.leftColW + l.respawn.rightColW + 2 * l.respawn.pad + l.respawn.colGap, 1e-6)
      assert.is_true(l.leaderboard.modalW > 0 and l.leaderboard.modalW <= l.sw + 1e-4, e[3] .. " leaderboard.modalW")
      assert.is_true(l.leaderboard.modalH > 0 and l.leaderboard.modalH <= l.sh + 1e-4, e[3] .. " leaderboard.modalH")

      local ax, ay = UiLayout.ClampLeaderArrow(0 / 0, -math.huge, l)
      assert.is_true(is_finite(ax) and is_finite(ay) and ax >= 0 and ax <= l.sw and ay >= 0 and ay <= l.sh, e[3] .. " arrow")
    end
  end)

  it("EuiPrimitives 脏检查写助手 set_size / set_font_size 去重、精度与非法值拦截", function()
    local api = {
      Vector2 = {
        New = function(x, y)
          return { x = x, y = y, _kind = "Vector2" }
        end,
      },
    }
    local writes = { Size = 0, FontSize = 0 }
    local raw = {}
    local node = setmetatable({}, {
      __index = raw,
      __newindex = function(_, k, v)
        raw[k] = v
        if writes[k] ~= nil then
          writes[k] = writes[k] + 1
        end
      end,
    })
    local cache = {}

    assert.is_function(EuiPrimitives.set_size)
    assert.is_function(EuiPrimitives.set_font_size)
    assert.is_nil(EuiPrimitives.set_scale)

    assert.is_true(EuiPrimitives.set_size(cache, "sz", node, 320, 120, api))
    assert.are.equal(1, writes.Size)
    assert.are.equal(320, node.Size.x)
    assert.are.equal(120, node.Size.y)

    assert.is_false(EuiPrimitives.set_size(cache, "sz", node, 320.2, 119.8, api))
    assert.are.equal(1, writes.Size)

    assert.is_true(EuiPrimitives.set_size(cache, "sz", node, 322, 120, api))
    assert.are.equal(2, writes.Size)
    assert.are.equal(322, node.Size.x)

    assert.is_false(EuiPrimitives.set_size(cache, "sz", node, -10, 120, api))
    assert.is_false(EuiPrimitives.set_size(cache, "sz", node, 0 / 0, 120, api))
    assert.is_false(EuiPrimitives.set_size(cache, "sz", nil, 400, 200, api))
    assert.are.equal(2, writes.Size)

    assert.is_true(EuiPrimitives.set_font_size(cache, "fs", node, 24.4))
    assert.are.equal(1, writes.FontSize)
    assert.are.equal(24, node.FontSize)

    assert.is_false(EuiPrimitives.set_font_size(cache, "fs", node, 23.8))
    assert.are.equal(1, writes.FontSize)

    assert.is_true(EuiPrimitives.set_font_size(cache, "fs", node, 26.6))
    assert.are.equal(2, writes.FontSize)
    assert.are.equal(27, node.FontSize)

    assert.is_false(EuiPrimitives.set_font_size(cache, "fs", node, 0))
    assert.is_false(EuiPrimitives.set_font_size(cache, "fs", node, -5))
    assert.is_false(EuiPrimitives.set_font_size(cache, "fs", node, math.huge))
    assert.are.equal(2, writes.FontSize)
  end)

  it("EuiPrimitives 共享纯 Lua 字号适配与节点/文本/按钮/槽位原地重排原语行为与脏写去重", function()
    assert.is_function(EuiPrimitives.compact_font)
    assert.is_function(EuiPrimitives.fit_font)
    assert.is_function(EuiPrimitives.set_rect)
    assert.is_function(EuiPrimitives.relayout_label)
    assert.is_function(EuiPrimitives.relayout_color_btn)
    assert.is_function(EuiPrimitives.relayout_wood_slot)
    assert.is_nil(EuiPrimitives.set_scale)

    assert.are.equal(16, EuiPrimitives.compact_font(16, 1.0, 11))
    assert.are.equal(11, EuiPrimitives.compact_font(16, 0.5, 11))
    assert.are.equal(10, EuiPrimitives.compact_font(13, 0.5, 10))
    assert.are.equal(13, EuiPrimitives.compact_font(16, 0.8, 11))

    assert.are.equal(20, EuiPrimitives.fit_font(28, 24, 0.85, 11))
    assert.are.equal(11, EuiPrimitives.fit_font(28, 10, 0.85, 11))
    assert.are.equal(18, EuiPrimitives.fit_font(18, 40, 0.85, 11))
    assert.are.equal(14, EuiPrimitives.fit_font(24, 16))
    assert.are.equal(8, EuiPrimitives.fit_font(24, 6))
    assert.are.equal(22, EuiPrimitives.fit_font(22, 0, 0.85, 11))

    local api = {
      Vector2 = {
        New = function(x, y) return { x = x, y = y } end,
      },
    }
    local writes = { Position = 0, Size = 0, FontSize = 0 }
    local function mk_tracked()
      local raw = {}
      return setmetatable({}, {
        __index = raw,
        __newindex = function(_, k, v)
          raw[k] = v
          if writes[k] ~= nil then
            writes[k] = writes[k] + 1
          end
        end,
      })
    end

    local cache = {}
    local box = mk_tracked()
    assert.is_true(EuiPrimitives.set_rect(cache, "box", box, 120, 60, 240, 80, api))
    assert.are.equal(120, box.Position.x)
    assert.are.equal(60, box.Position.y)
    assert.are.equal(240, box.Size.x)
    assert.are.equal(80, box.Size.y)
    assert.are.equal(1, writes.Position)
    assert.are.equal(1, writes.Size)

    assert.is_false(EuiPrimitives.set_rect(cache, "box", box, 120.3, 59.7, 240.2, 79.8, api))
    assert.are.equal(1, writes.Position)
    assert.are.equal(1, writes.Size)

    assert.is_true(EuiPrimitives.set_rect(cache, "box", box, 122, 60, 240, 80, api))
    assert.are.equal(2, writes.Position)
    assert.are.equal(1, writes.Size)

    local lbl = mk_tracked()
    assert.is_true(EuiPrimitives.relayout_label(cache, "lbl1", lbl, 100, 50, 200, 40, 22.4, api))
    assert.are.equal(100, lbl.Position.x)
    assert.are.equal(50, lbl.Position.y)
    assert.are.equal(200, lbl.Size.x)
    assert.are.equal(40, lbl.Size.y)
    assert.are.equal(22, lbl.FontSize)
    local pBefore, sBefore, fBefore = writes.Position, writes.Size, writes.FontSize

    assert.is_false(EuiPrimitives.relayout_label(cache, "lbl1", lbl, 100, 50, 200, 40, 22.1, api))
    assert.are.equal(pBefore, writes.Position)
    assert.are.equal(sBefore, writes.Size)
    assert.are.equal(fBefore, writes.FontSize)

    local btn = { root = mk_tracked(), label = mk_tracked() }
    assert.is_true(EuiPrimitives.relayout_color_btn(nil, nil, btn, 300, 80, 160, 48, 19.6, api))
    assert.are.equal(300, btn.root.Position.x)
    assert.are.equal(80, btn.root.Position.y)
    assert.are.equal(160, btn.root.Size.x)
    assert.are.equal(48, btn.root.Size.y)
    assert.are.equal(80, btn.label.Position.x)
    assert.are.equal(24, btn.label.Position.y)
    assert.are.equal(160, btn.label.Size.x)
    assert.are.equal(48, btn.label.Size.y)
    assert.are.equal(20, btn.label.FontSize)

    assert.is_true(EuiPrimitives.relayout_color_btn(cache, "btn1", btn, 300, 80, 160, 48, 20, api))
    pBefore, sBefore, fBefore = writes.Position, writes.Size, writes.FontSize
    assert.is_false(EuiPrimitives.relayout_color_btn(cache, "btn1", btn, 300, 80, 160, 48, 20, api))
    assert.are.equal(pBefore, writes.Position)
    assert.are.equal(sBefore, writes.Size)
    assert.are.equal(fBefore, writes.FontSize)

    local slot = { root = mk_tracked(), border = mk_tracked(), icon = mk_tracked() }
    assert.is_true(EuiPrimitives.relayout_wood_slot(cache, "slot1", slot, 50, 60, 64, api))
    assert.are.equal(50, slot.root.Position.x)
    assert.are.equal(64, slot.border.Size.x)
    assert.is_near(64 * 0.68, slot.icon.Size.x, 1e-6)
    pBefore, sBefore = writes.Position, writes.Size
    assert.is_false(EuiPrimitives.relayout_wood_slot(cache, "slot1", slot, 50, 60, 64, api))
    assert.are.equal(pBefore, writes.Position)
    assert.are.equal(sBefore, writes.Size)

    assert.is_false(EuiPrimitives.set_rect(cache, "nilRect", nil, 1, 2, 3, 4, api))
    assert.is_false(EuiPrimitives.relayout_label(cache, "nilLbl", nil, 1, 2, 3, 4, 14, api))
    assert.is_false(EuiPrimitives.relayout_color_btn(cache, "nilBtn", nil, 1, 2, 3, 4, 14, api))
    assert.is_false(EuiPrimitives.relayout_wood_slot(cache, "nilSlot", nil, 1, 2, 48, api))
  end)

  it("四大面板原地重排脏写缓存：相同画幅二次 Relayout 零重复写入，切换画幅与销毁重建后正确写入", function()
    local function make_tracked_world(sw, sh)
      local counts = { Position = 0, Size = 0, FontSize = 0, CreateUnit = 0, FindFirstChild = 0 }
      local allNodes = {}
      local function make_signal()
        return {
          Connect = function(_, fn)
            return {
              Disconnect = function() end,
              _fn = fn,
            }
          end,
        }
      end
      local function new_node(cls, desc)
        local raw = {
          ClassName = cls,
          Name = (desc and desc.Name) or cls,
          Children = {},
          OnClicked = make_signal(),
          OnTouchBegin = make_signal(),
          OnTouchEnd = make_signal(),
          OnTouchCancel = make_signal(),
        }
        local node = setmetatable({}, {
          __index = function(_, k)
            if k == "RemoveFromParent" then
              return function(selfNode)
                raw.Parent = nil
                raw._removed = true
                return selfNode
              end
            elseif k == "FindFirstChild" then
              return function()
                counts.FindFirstChild = counts.FindFirstChild + 1
                return nil
              end
            end
            return raw[k]
          end,
          __newindex = function(_, k, v)
            raw[k] = v
            if counts[k] ~= nil then
              counts[k] = counts[k] + 1
            end
          end,
        })
        if type(desc) == "table" then
          for k, v in pairs(desc) do
            raw[k] = v
          end
        end
        allNodes[#allNodes + 1] = raw
        return node
      end
      local rootNode = new_node("EUILayout", { Name = "Root", Size = { x = sw, y = sh } })
      local world = {
        CreateUnit = function(_, cls, desc)
          counts.CreateUnit = counts.CreateUnit + 1
          return new_node(cls, desc)
        end,
      }
      local api = {
        Vector2 = { New = function(x, y) return { x = x, y = y } end },
        Vector4 = { New = function(a, b, c, d) return { x = a, y = b, z = c, w = d } end },
        Color = { New = function(r, g, b, a) return { r = r, g = g, b = b, a = a or 255 } end },
        Enums = {
          EUITextHorizontalAlignment = { Left = 0, Center = 1, Right = 2 },
          EUITextVerticalAlignment = { Top = 0, Center = 1, Bottom = 2 },
          EUIProgressDirection = { Normal = 0 },
          EUILayoutDirection = { Vertical = 1 },
        },
      }
      local function reset_counts()
        counts.Position = 0
        counts.Size = 0
        counts.FontSize = 0
        counts.CreateUnit = 0
        counts.FindFirstChild = 0
      end
      return {
        world = world,
        rootNode = rootNode,
        api = api,
        counts = counts,
        allNodes = allNodes,
        reset = reset_counts,
        ctx = {
          world = world,
          rootNode = rootNode,
          sw = sw,
          sh = sh,
          api = api,
          isStudio = true,
          localUserId = "p1",
        },
      }
    end

    local function verify_panel(name, createPanelFn, afterInitFn)
      local env = make_tracked_world(1922, 1080)
      local panel = createPanelFn()
      panel:Init(env.ctx)
      if afterInitFn then
        afterInitFn(panel)
      end

      assert.is_true(panel:ApplyLayout(1922, 1080))
      env.reset()

      assert.is_true(panel:ApplyLayout(1922, 1080))
      assert.are.equal(0, env.counts.CreateUnit, name .. " 二次 Relayout 禁新建节点")
      assert.are.equal(0, env.counts.FindFirstChild, name .. " 二次 Relayout 禁查找节点")
      assert.are.equal(0, env.counts.Position, name .. " 相同画幅二次 Relayout 不应重复写 Position")
      assert.are.equal(0, env.counts.Size, name .. " 相同画幅二次 Relayout 不应重复写 Size")
      assert.are.equal(0, env.counts.FontSize, name .. " 相同画幅二次 Relayout 不应重复写 FontSize")

      assert.is_true(panel:ApplyLayout(1920, 1441))
      assert.are.equal(0, env.counts.CreateUnit, name .. " 切画幅禁新建节点")
      assert.are.equal(0, env.counts.FindFirstChild, name .. " 切画幅禁查找节点")
      assert.is_true(env.counts.Position > 0, name .. " 切换画幅后应写入 Position")
      assert.is_true(env.counts.Size > 0, name .. " 切换画幅后应写入 Size")
      assert.is_true(env.counts.FontSize > 0, name .. " 切换画幅后应写入 FontSize")

      env.reset()
      assert.is_true(panel:ApplyLayout(1920, 1441))
      assert.are.equal(0, env.counts.Position, name .. " 4:3 二次 Relayout 不应重复写 Position")
      assert.are.equal(0, env.counts.Size, name .. " 4:3 二次 Relayout 不应重复写 Size")
      assert.are.equal(0, env.counts.FontSize, name .. " 4:3 二次 Relayout 不应重复写 FontSize")

      panel:Destroy()
      local env2 = make_tracked_world(1922, 1080)
      panel:Init(env2.ctx)
      env2.reset()
      assert.is_true(panel:ApplyLayout(1920, 1441))
      assert.is_true(env2.counts.Position > 0, name .. " 销毁重建后首轮 Relayout 应重置缓存并写入 Position")
      assert.is_true(env2.counts.Size > 0, name .. " 销毁重建后首轮 Relayout 应重置缓存并写入 Size")
      assert.is_true(env2.counts.FontSize > 0, name .. " 销毁重建后首轮 Relayout 应重置缓存并写入 FontSize")

      panel:Destroy()
    end

    verify_panel("UiHudView", function() return UiHudView.new() end, function(p)
      p:UpdateLeaderArrow({
        visible = true,
        edgeX = 1600,
        edgeY = 600,
        distance = 32,
        angleDeg = 45,
        viewportWidth = 1922,
        viewportHeight = 1080,
      })
    end)
    verify_panel("UiRespawnShopView", function() return UiRespawnShopView.new() end)
    verify_panel("UiLeaderboardView", function() return UiLeaderboardView.new() end, function(p)
      p:Open("respawn")
    end)
    verify_panel("UiGmPanel", function() return UiGmPanel.new() end)
  end)
end)
