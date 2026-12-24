local Config = require("common.kernel.api").Config
local Protocol = require("common.protocol.api").Protocol
local ClientInit = require("client.app.api").Bootstrap
local UiLayout = require("client.ui_kit.api").UiLayout
local CombatJuice2D = require("client.ui_kit.api").CombatJuice2D
local RelayoutEnv = require("tests.support.relayout_test_env")

local compute_screen_rect = RelayoutEnv.compute_screen_rect
local overlap_area = RelayoutEnv.overlap_area
local assert_inside = RelayoutEnv.assert_inside
local estimate_line_px = RelayoutEnv.estimate_line_px

local function make_hud_env(opts)
  local merged = {}
  for k, v in pairs(opts or {}) do
    merged[k] = v
  end
  merged.syncCameraOnResize = true
  merged.worldToScreenPoint = function(sw, sh)
    return { x = sw * 0.95, y = sh * 0.05, z = 10 }, false
  end
  return RelayoutEnv.make_relayout_env(merged)
end

local function assert_vignette_full_screen(byName, rootNode, sw, sh, tag)
  local topR = compute_screen_rect(byName.img_hitVignetteTop, rootNode)
  local botR = compute_screen_rect(byName.img_hitVignetteBottom, rootNode)
  local leftR = compute_screen_rect(byName.img_hitVignetteLeft, rootNode)
  local rightR = compute_screen_rect(byName.img_hitVignetteRight, rootNode)

  assert.is_near(0, topR.x1, 0.5, tag .. " vignette top x1")
  assert.is_near(sw, topR.x2, 0.5, tag .. " vignette top x2")
  assert.is_near(sh, topR.y2, 0.5, tag .. " vignette top y2")
  assert.is_true(topR.h >= 1, tag .. " vignette top h")

  assert.is_near(0, botR.x1, 0.5, tag .. " vignette bot x1")
  assert.is_near(sw, botR.x2, 0.5, tag .. " vignette bot x2")
  assert.is_near(0, botR.y1, 0.5, tag .. " vignette bot y1")
  assert.is_true(botR.h >= 1, tag .. " vignette bot h")

  assert.is_near(0, leftR.x1, 0.5, tag .. " vignette left x1")
  assert.is_near(0, leftR.y1, 0.5, tag .. " vignette left y1")
  assert.is_near(sh, leftR.y2, 0.5, tag .. " vignette left y2")
  assert.is_true(leftR.w >= 1, tag .. " vignette left w")

  assert.is_near(sw, rightR.x2, 0.5, tag .. " vignette right x2")
  assert.is_near(0, rightR.y1, 0.5, tag .. " vignette right y1")
  assert.is_near(sh, rightR.y2, 0.5, tag .. " vignette right y2")
  assert.is_true(rightR.w >= 1, tag .. " vignette right w")
end

local function make_full_combat_stats()
  return {
    state = Config.PLAYER_STATE.ALIVE,
    bladeLevel = 6,
    bladeMaxDur = 54,
    bladeCount = 6,
    aliveBladeCount = 0,
    bladeSpeedDeg = 180,
    bladeLength = 5.0,
    walkSpeed = 7.8,
    health = 140,
    maxHealth = 200,
    invulnerableRemain = 4.2,
    stunRemain = 2.1,
    slowRemain = 6.5,
    reforgeRemain = 1.8,
    heldItem = "Flashbang",
    isStunned = true,
    canUseHeldItem = false,
    killCount = 9,
    isLeader = true,
    permStats = { lv = 2, cnt = 1, spd = 1, len = 0, move = 2, hp = 1 },
    runStats = { lv = 3, cnt = 2, spd = 2, len = 2, move = 1, hp = 2 },
    caps = {
      bladeLevel = true,
      bladeCount = false,
      bladeSpeed = true,
      bladeLength = false,
      walkSpeed = true,
      maxHealth = false,
    },
  }
end

local function assert_no_adapt_mode(created)
  local adaptKeys = {
    "LeftAdaptMode", "RightAdaptMode", "TopAdaptMode", "BottomAdaptMode",
    "AnchorXAdaptMode", "AnchorYAdaptMode",
  }
  for _, n in ipairs(created) do
    for _, k in ipairs(adaptKeys) do
      local v = n[k]
      assert.is_true(v == nil or v == 0, "禁止声明式 AdaptMode 冲突: " .. tostring(n.Name) .. "." .. k)
    end
  end
end

local function assert_hud_geometry_compliant(byName, rootNode, sw, sh, tag)
  local layout = UiLayout.Compute(sw, sh)
  local screenRect = { x1 = 0, y1 = 0, x2 = sw, y2 = sh }

  local regions = {
    { key = "ring",        node = byName.panel_hudRing },
    { key = "shield",      node = byName.panel_ctrlShield },
    { key = "protected",   node = byName.panel_ctrlProtected },
    { key = "speedBoost",  node = byName.panel_ctrlSpeedBoost },
    { key = "ctrlStun",    node = byName.panel_ctrlStun },
    { key = "ctrlSlow",    node = byName.panel_ctrlSlow },
    { key = "miniBoard",   node = byName.panel_miniBoard },
    { key = "statsToggle", node = byName.btn_statsToggle },
    { key = "statsGrid",   node = byName.panel_statsGrid },
    { key = "useItem",     node = byName.btn_useHeldItem },
    { key = "fxBanner",    node = byName.panel_fxBanner },
  }

  local rects = {}
  for _, r in ipairs(regions) do
    assert.is_not_nil(r.node, tag .. " missing node " .. r.key)
    local rc = compute_screen_rect(r.node, rootNode)
    assert_inside(rc, screenRect, tag .. " " .. r.key)
    rects[r.key] = rc
  end

  for i = 1, #regions do
    for j = i + 1, #regions do
      local a, b = regions[i], regions[j]
      assert.are.equal(0, overlap_area(rects[a.key], rects[b.key]),
        tag .. " HUD overlap: " .. a.key .. " vs " .. b.key)
    end
  end

  local coreZones = {
    { name = "joystick",    rect = layout.zones.joystick },
    { name = "jump",        rect = layout.zones.jump },
    { name = "topLeftSys",  rect = layout.zones.topLeftSys },
    { name = "topRightSys", rect = layout.zones.topRightSys },
    { name = "centerClear", rect = layout.zones.centerClear },
  }
  local jumpCoreRect = {
    x1 = layout.zones.jumpCore.cx - layout.zones.jumpCore.radius,
    y1 = layout.zones.jumpCore.cy - layout.zones.jumpCore.radius,
    x2 = layout.zones.jumpCore.cx + layout.zones.jumpCore.radius,
    y2 = layout.zones.jumpCore.cy + layout.zones.jumpCore.radius,
  }
  local rollCoreRect = {
    x1 = layout.zones.rollCore.cx - layout.zones.rollCore.radius,
    y1 = layout.zones.rollCore.cy - layout.zones.rollCore.radius,
    x2 = layout.zones.rollCore.cx + layout.zones.rollCore.radius,
    y2 = layout.zones.rollCore.cy + layout.zones.rollCore.radius,
  }
  coreZones[#coreZones + 1] = { name = "jumpCore", rect = jumpCoreRect }
  coreZones[#coreZones + 1] = { name = "rollCore", rect = rollCoreRect }

  for _, r in ipairs(regions) do
    for _, cz in ipairs(coreZones) do
      if not (r.key == "useItem" and cz.name == "jump") then
        assert.are.equal(0, overlap_area(rects[r.key], cz.rect),
          tag .. " " .. r.key .. " overlaps " .. cz.name)
      end
    end
  end

  local jdx = rects.useItem.cx - layout.zones.jumpCore.cx
  local jdy = rects.useItem.cy - layout.zones.jumpCore.cy
  assert.is_true(math.sqrt(jdx * jdx + jdy * jdy) >= 160 * layout.scale,
    tag .. " useItem vs jumpCore center distance >= 160*scale")

  assert.is_true(rects.ctrlStun.x2 <= rects.ctrlSlow.x1 + 1e-2, tag .. " ctrl stun/slow gap")
  assert.is_near(sw * 0.5, (rects.ctrlStun.x1 + rects.ctrlSlow.x2) * 0.5, 1.0, tag .. " ctrl center")

  assert.is_near(sw * 0.5, rects.fxBanner.cx, 1.0, tag .. " banner center")
  assert.is_true(rects.miniBoard.x2 <= rects.fxBanner.x1 + 1e-2, tag .. " miniBoard left of banner")
  assert.is_true(rects.fxBanner.x2 <= rects.statsGrid.x1 + 1e-2, tag .. " statsGrid right of banner")
  assert.is_true(rects.miniBoard.x1 >= layout.leftSysRailX - 0.5, tag .. " miniBoard clears leftSysRail")
  assert.is_true(rects.statsGrid.x2 <= layout.rightSysRailX + 0.5, tag .. " statsGrid clears rightSysRail")
  assert.is_true(rects.useItem.x2 <= layout.rightSysRailX + 0.5, tag .. " useItem clears rightSysRail")

  if sw >= 1024 and sh >= 720 then
    assert.is_true(rects.useItem.w >= 80 - 1e-3 and rects.useItem.h >= 80 - 1e-3,
      tag .. " useItem touch >= 80x80, got " .. tostring(rects.useItem.w) .. "x" .. tostring(rects.useItem.h))
  end

  local miniBtnRect = compute_screen_rect(byName.btn_openBoards, rootNode)
  local miniRow3Rect = compute_screen_rect(byName.label_miniRow_3, rootNode)
  local miniSelfRect = compute_screen_rect(byName.bg_miniSelf, rootNode)
  assert_inside(miniRow3Rect, miniBtnRect, tag .. " miniRow3 inside")
  assert_inside(miniSelfRect, miniBtnRect, tag .. " miniSelf inside")
  assert.are.equal(0, overlap_area(miniRow3Rect, miniSelfRect), tag .. " miniRow3 vs miniSelf")

  local statInnerRect = compute_screen_rect(byName.panel_stat_lv_inner, rootNode)
  local statNameRect = compute_screen_rect(byName.label_statName_lv, rootNode)
  local statValRect = compute_screen_rect(byName.label_stat_lv, rootNode)
  assert_inside(statNameRect, statInnerRect, tag .. " statName inside")
  assert_inside(statValRect, statInnerRect, tag .. " statVal inside")
  assert.are.equal(0, overlap_area(statNameRect, statValRect), tag .. " statName vs statVal")

  local lockRect = compute_screen_rect(byName.badge_heldLock, rootNode)
  assert_inside(lockRect, rects.useItem, tag .. " heldLock inside useItem")

  assert_vignette_full_screen(byName, rootNode, sw, sh, tag)
end

describe("blade100 combat HUD & CombatJuice2D multi-aspect relayout (#55)", function()
  after_each(function()
    ClientInit.Destroy()
  end)

  it("A1. 5 档固定预设与 4:3~21:9 连续自由比例：全功能区零重叠、退出中心净空、无 AdaptMode 冲突", function()
    local fx = make_hud_env({ sw = 1922, sh = 1080 })
    local rt = ClientInit.Init({ env = fx.env })
    local hudView = rt.views.hud
    assert.is_function(hudView.ApplyLayout)

    hudView:SetStatsExpanded(true)
    local st = make_full_combat_stats()
    st.invulnerableRemain = 0.0
    hudView:UpdateHud(st, 0, 10.0)
    hudView:PushFxEvent({ type = "red_name_enter", userId = "p2", nickname = "刀王" }, "p1", 10.0)
    assert_no_adapt_mode(fx.created)

    local aspects = {
      { "4:3 real",   1920, 1441 },
      { "4:3 ref",    1440, 1080 },
      { "4:3 small",  1024, 768  },
      { "16:10 real", 1920, 1199 },
      { "16:10 ref",  1728, 1080 },
      { "16:10 sm",   1280, 800  },
      { "16:9 real",  1922, 1080 },
      { "16:9 ref",   1920, 1080 },
      { "16:9 720p",  1280, 720  },
      { "19:9 real",  2280, 1080 },
      { "20:9 real",  2402, 1080 },
      { "20:9 ref",   2400, 1080 },
      { "free 1.45",  1920, 1324 },
      { "free 1.50",  1920, 1280 },
      { "free 1.85",  2000, 1080 },
      { "free 2.33",  2520, 1080 },
    }

    fx.reset_create_count()
    fx.reset_find_count()
    local t = 10.1
    for _, item in ipairs(aspects) do
      local tag, w, h = item[1], item[2], item[3]
      fx.set_device_resolution(w, h)
      t = t + 0.05
      fx.set_time(t)
      fx.frameSignal:Fire(0.05)
      assert_hud_geometry_compliant(fx.byName, fx.rootNode, w, h, tag)
    end

    assert.are.equal(0, fx.get_create_count(), "运行期多画幅重排不得新建节点")
    assert.are.equal(0, fx.get_find_count(), "运行期多画幅重排不得调用 FindFirstChild")
  end)

  it("A2. 极端自由比例 (<4:3 与 >21:9) 不崩溃、核心交互按钮不越屏且暗角满屏无漏边", function()
    local fx = make_hud_env({ sw = 1922, sh = 1080 })
    local rt = ClientInit.Init({ env = fx.env })
    local hudView = rt.views.hud
    hudView:SetStatsExpanded(true)
    hudView:UpdateHud(make_full_combat_stats(), 0, 10.0)

    local extremes = {
      { "narrow 800x480",    800,  480  },
      { "square 900x900",    900,  900  },
      { "portrait 600x800",  600,  800  },
      { "ultrawide 3440",    3440, 1080 },
      { "ultrawide 2560x800",2560, 800  },
    }

    fx.reset_create_count()
    fx.reset_find_count()
    local t = 10.1
    for _, item in ipairs(extremes) do
      local tag, w, h = item[1], item[2], item[3]
      fx.set_device_resolution(w, h)
      t = t + 0.05
      fx.set_time(t)
      fx.frameSignal:Fire(0.05)

      local screenRect = { x1 = 0, y1 = 0, x2 = w, y2 = h }
      for _, key in ipairs({ "btn_useHeldItem", "btn_statsToggle", "btn_openBoards", "panel_hudRing", "panel_hudCenter" }) do
        local rc = compute_screen_rect(fx.byName[key], fx.rootNode)
        assert_inside(rc, screenRect, tag .. " " .. key)
        assert.is_true(rc.w > 0 and rc.h > 0, tag .. " " .. key .. " positive size")
      end
      assert_vignette_full_screen(fx.byName, fx.rootNode, w, h, tag)
    end

    assert.are.equal(0, fx.get_create_count())
    assert.are.equal(0, fx.get_find_count())
  end)

  it("B1. 战斗中运行期连续缩放：零新建/销毁/Find，完整保留属性展开、道具、重铸、控制胶囊、横幅、压制态与在播 2D 动效", function()
    local fx = make_hud_env({ sw = 1922, sh = 1080 })
    local rt = ClientInit.Init({ env = fx.env })
    local hudView = rt.views.hud

    hudView:SetLocalUserId("p1")
    hudView:SetStatsExpanded(true)
    local preShieldStats = make_full_combat_stats()
    preShieldStats.invulnerableRemain = 0.0
    hudView:UpdateHud(preShieldStats, 0, 10.0)
    hudView:PushFxEvent({
      type = "player_hit", attackerId = "p2", victimId = "p1",
      damage = 36, maxHealth = 200, hitDirX = -1, hitDirZ = 0,
    }, "p1", 10.0)
    hudView:UpdateHud(make_full_combat_stats(), 0, 10.0)
    hudView:UpdateMiniBoard({ userId = "p2", name = "刀王", killCount = 12 }, Protocol.build_room_leaderboards_payload({
      killBoard = {
        { rank = 1, userId = "p2", name = "刀王", score = 12, isLeader = true },
        { rank = 2, userId = "p1", name = "我", score = 9 },
      },
    }), "p1")
    hudView:UpdateLeaderArrow({ visible = true, edgeX = 1880, edgeY = 900, alpha = 1.0, distance = 42, screenAngleDeg = 45 })

    hudView:PushFxEvent({ type = "red_name_enter", userId = "p2", nickname = "刀王" }, "p1", 10.0)
    hudView:PushFxEvent({ type = "loot_drop_pickup", userId = "p1", rewardKind = "upgrade", rewardId = "blade_count" }, "p1", 10.0)

    local fctNode = fx.byName.label_fct_1
    local tipPanel = fx.byName.panel_whiteTip
    local tipLabel = fx.byName.label_whiteTip
    assert.is_nil(fx.byName.label_multiKill, "已删除死代码 label_multiKill 节点")
    assert.is_true(fctNode.Visible)
    assert.is_true(tipPanel.Visible)
    assert.are.equal("拾取强化：刀数+1", tipLabel.Text)
    assert.is_true(fx.byName.badge_fxBannerTag.Visible)
    assert.is_true(fx.byName.img_hitVignetteRight.Visible)
    local vignetteOpBefore = fx.byName.img_hitVignetteRight.Opacity

    fx.reset_create_count()
    fx.reset_find_count()

    local resizeSeq = {
      { 1920, 1441 },
      { 1280, 720  },
      { 2402, 1080 },
    }
    local now = 10.0
    for _, dim in ipairs(resizeSeq) do
      fx.set_device_resolution(dim[1], dim[2])
      now = now + 0.05
      fx.set_time(now)
      fx.frameSignal:Fire(0.05)

      assert.are.equal(0, fx.get_create_count())
      assert.are.equal(0, fx.get_find_count())
      for _, n in ipairs(fx.created) do
        assert.is_false(n.removed, "运行期重排不得销毁节点: " .. tostring(n.Name))
      end

      assert.is_true(hudView:IsStatsExpanded())
      assert.is_true(fx.byName.panel_statsGrid.Visible)
      assert.are.equal("属性面板 ▲", fx.byName.btn_statsToggle_label.Text)
      assert.are.equal("刀攻", fx.byName.label_statName_lv.Text)
      assert.are.equal("54/210", fx.byName.label_stat_lv.Text)
      assert.is_true(fx.byName.badge_statCap_lv.Visible)
      assert.are.equal("震撼弹", fx.byName.label_heldItem.Text)
      assert.is_true(fx.byName.badge_heldLock.Visible)
      assert.is_true(fx.byName.panel_reforge.Visible)
      assert.are.equal("1.8s", fx.byName.label_reforge.Text)
      assert.is_true(fx.byName.panel_ctrlShield.Visible)
      assert.is_false(fx.byName.panel_ctrlStun.Visible)
      assert.is_false(fx.byName.panel_ctrlSlow.Visible)
      assert.is_true(fx.byName.panel_fxBanner.Visible)
      assert.is_true(fx.byName.badge_fxBannerTag.Visible)
      assert.matches("刀王", fx.byName.label_fxBanner.Text)

      assert.is_true(fctNode.Visible)
      assert.is_true(tipPanel.Visible)
      assert.is_near(dim[1] * 0.5, tipPanel.Position.x, 1.5)
      local bannerRect = compute_screen_rect(fx.byName.panel_fxBanner, fx.rootNode)
      local tipRect = compute_screen_rect(tipPanel, fx.rootNode)
      assert_inside(tipRect, { x1 = 0, y1 = 0, x2 = dim[1], y2 = dim[2] }, dim[1] .. "x" .. dim[2] .. " whiteTip")
      assert.are.equal(0, overlap_area(bannerRect, tipRect), dim[1] .. "x" .. dim[2] .. " whiteTip vs fxBanner")
      assert.is_true(fx.byName.img_hitVignetteRight.Visible)
      assert.is_true(fx.byName.img_hitVignetteRight.Opacity > 0 and fx.byName.img_hitVignetteRight.Opacity <= vignetteOpBefore)
      assert_vignette_full_screen(fx.byName, fx.rootNode, dim[1], dim[2], dim[1] .. "x" .. dim[2])
    end

    hudView:SetCombatHudSuppressed(true)
    assert.is_false(fx.byName.panel_combatHud.Visible)
    fx.set_device_resolution(1920, 1199)
    fx.set_time(now + 0.05)
    fx.frameSignal:Fire(0.05)
    assert.is_true(hudView:IsCombatHudSuppressed())
    assert.is_false(fx.byName.panel_combatHud.Visible)
    assert.is_near(1920, fx.byName.panel_combatHud.Size.x, 0.5)
    assert.is_near(1199, fx.byName.panel_combatHud.Size.y, 0.5)

    hudView:SetCombatHudSuppressed(false)
    hudView:ApplyLayout(1440, 1080)
    assert.is_near(1440, fx.byName.panel_combatHud.Size.x, 0.5)
    assert.is_near(1080, fx.byName.panel_combatHud.Size.y, 0.5)
    assert.are.equal(0, fx.get_create_count())
    assert.are.equal(0, fx.get_find_count())
    fx.set_time(13.1)
    fx.frameSignal:Fire(0.1)
    assert.is_true(tipPanel.Visible, "白字提示在 3.1s 时仍须保持显示")
    assert.is_true(fx.byName.panel_fxBanner.Visible)
    assert.matches("刀王", fx.byName.label_fxBanner.Text)
    fx.set_time(13.25)
    fx.frameSignal:Fire(0.15)
    assert.is_false(tipPanel.Visible, "白字提示在 3.25s 时自动隐藏")
    assert.is_true(fx.byName.panel_fxBanner.Visible)
    fx.set_time(14.0)
    fx.frameSignal:Fire(0.1)
    assert.is_false(fx.byName.panel_fxBanner.Visible)
    assert.is_false(fx.byName.badge_fxBannerTag.Visible)
  end)

  it("B2. 弹窗压制期间缩放后解除压制，榜首箭头立即以新画布安全区落位且无单帧回弹", function()
    local fx = make_hud_env({ sw = 1922, sh = 1080 })
    local rt = ClientInit.Init({ env = fx.env })
    local hudView = rt.views.hud

    hudView:UpdateLeaderArrow({
      visible = true,
      edgeX = 1880,
      edgeY = 620,
      angleDeg = 15,
      distance = 42,
      viewportWidth = 1922,
      viewportHeight = 1080,
    })
    assert.is_true(fx.byName.img_leaderArrow.Visible)

    hudView:SetCombatHudSuppressed(true)
    assert.is_false(fx.byName.img_leaderArrow.Visible)

    assert.is_true(hudView:ApplyLayout(1280, 720))

    hudView:SetCombatHudSuppressed(false)
    assert.is_true(fx.byName.img_leaderArrow.Visible)
    local newLayout = UiLayout.Compute(1280, 720)
    local arrowPos = fx.byName.img_leaderArrow.Position
    local arrowSize = fx.byName.img_leaderArrow.Size
    local expectedEdge = 42 * newLayout.scale
    local pad = 46 * newLayout.scale
    assert.is_near(expectedEdge, arrowSize.x, 1.0, "解除压制后箭头尺寸应为新画布尺度")
    assert.is_near(expectedEdge, arrowSize.y, 1.0, "解除压制后箭头高度应为新画布尺度")
    assert.is_true(arrowPos.x >= newLayout.safeX + pad - 1.0 and arrowPos.x <= 1280 - newLayout.safeX - pad + 1.0,
      "解除压制后箭头 x 须在 1280x720 安全区内，实际=" .. tostring(arrowPos.x))
    assert.is_true(arrowPos.y >= newLayout.safeBottom + pad - 1.0 and arrowPos.y <= newLayout.topSafeY - pad + 1.0,
      "解除压制后箭头 y 须在 1280x720 安全区内，实际=" .. tostring(arrowPos.y))
  end)

  it("B3. 1080p 与五档实机分辨率下属性展开面板名称/数值/封顶标签字号不超过各自子行高度", function()
    local fx = make_hud_env({ sw = 1920, sh = 1080 })
    local rt = ClientInit.Init({ env = fx.env })
    local hudView = rt.views.hud
    hudView:SetStatsExpanded(true)
    hudView:UpdateHud(make_full_combat_stats(), 0, 10.0)

    local presets = {
      { "16:9 ref",   1920, 1080 },
      { "16:9 real",  1922, 1080 },
      { "19:9 real",  2280, 1080 },
      { "20:9 real",  2402, 1080 },
      { "4:3 real",   1920, 1441 },
    }
    local statKeys = { "lv", "cnt", "spd", "len", "move", "hp" }
    local t = 10.1
    for _, p in ipairs(presets) do
      local tag, w, h = p[1], p[2], p[3]
      fx.set_device_resolution(w, h)
      t = t + 0.05
      fx.set_time(t)
      fx.frameSignal:Fire(0.05)
      for _, k in ipairs(statKeys) do
        local nameLbl = fx.byName["label_statName_" .. k]
        local valLbl = fx.byName["label_stat_" .. k]
        local capLbl = fx.byName["label_statCap_" .. k]
        assert.is_not_nil(nameLbl)
        assert.is_not_nil(valLbl)
        assert.is_not_nil(capLbl)
        assert.is_true(nameLbl.FontSize >= 11 and nameLbl.FontSize <= nameLbl.Size.y + 1e-4,
          string.format("%s statName_%s FontSize=%s 超过行高=%s", tag, k, tostring(nameLbl.FontSize), tostring(nameLbl.Size.y)))
        assert.is_true(valLbl.FontSize >= 11 and valLbl.FontSize <= valLbl.Size.y + 1e-4,
          string.format("%s stat_%s FontSize=%s 超过行高=%s", tag, k, tostring(valLbl.FontSize), tostring(valLbl.Size.y)))
        assert.is_true(capLbl.FontSize >= 11 and capLbl.FontSize <= capLbl.Size.y + 1e-4,
          string.format("%s statCap_%s FontSize=%s 超过行高=%s", tag, k, tostring(capLbl.FontSize), tostring(capLbl.Size.y)))
      end
    end
  end)

  it("C1. CombatJuice2D:Relayout 独立验证：在播 FCT 按比例平滑重映射且自然结束，死代码 spawn_multi_kill 已移除", function()
    assert.is_nil(CombatJuice2D.spawn_multi_kill)
    local function mk_node()
      return { Visible = false, Opacity = 0, Text = "", Percent = 100, FontSize = 24, Position = { x = 0, y = 0 }, Size = { x = 10, y = 10 } }
    end
    local nodes = {
      bar_hpGhost = mk_node(),
      img_hpBg = mk_node(),
      label_hpDelta = mk_node(),
      img_hitVignetteTop = mk_node(),
      img_hitVignetteBottom = mk_node(),
      img_hitVignetteLeft = mk_node(),
      img_hitVignetteRight = mk_node(),
      fctLabels = { mk_node(), mk_node() },
    }
    local l1 = UiLayout.Compute(1920, 1080)
    local l2 = UiLayout.Compute(1280, 720)
    local juice = CombatJuice2D.new({ nodes = nodes, layout = l1, localUserId = "p1" })
    assert.is_function(juice.Relayout)

    juice:push_fx_event({ type = "player_hit", attackerId = "p1", victimId = "e1", damage = 28, maxHealth = 100 }, "p1", 1.0)
    juice:step(1.2, 0.2)
    local oldX, oldY = nodes.fctLabels[1].Position.x, nodes.fctLabels[1].Position.y
    local oldFs = nodes.fctLabels[1].FontSize

    juice:Relayout(l2)
    assert.is_true(nodes.fctLabels[1].Visible)
    assert.is_near(oldX * (1280 / 1920), nodes.fctLabels[1].Position.x, 1.5)
    assert.is_near(oldY * (720 / 1080), nodes.fctLabels[1].Position.y, 1.5)
    assert.is_true(nodes.fctLabels[1].FontSize < oldFs)

    juice:step(4.2, 3.0)
    assert.is_false(nodes.fctLabels[1].Visible)
  end)

  it("C2. 保护态状态胶囊在多宽高比与运行期重排中界内、居中、零重叠且零节点重建", function()
    local resolutions = {
      { "16:9", 1920, 1080 },
      { "21:9", 2402, 1080 },
      { "4:3",  1920, 1441 },
      { "720p", 1280, 720  },
    }
    local fx = make_hud_env({ sw = 1920, sh = 1080 })
    local rt = ClientInit.Init({ env = fx.env })
    local hudView = rt.views.hud

    local stats = make_full_combat_stats()
    stats.invulnerableRemain = 0.0
    stats.protectedRemain = 4.6
    hudView:UpdateHud(stats, 0, 10.0)
    fx.reset_create_count()
    fx.reset_find_count()

    local t = 10.1
    for _, res in ipairs(resolutions) do
      local tag, sw, sh = res[1], res[2], res[3]
      fx.set_device_resolution(sw, sh)
      t = t + 0.05
      fx.set_time(t)
      fx.frameSignal:Fire(0.05)

      assert.are.equal(0, fx.get_create_count(), tag .. " 重排不得重建节点")
      assert.are.equal(0, fx.get_find_count(), tag .. " 重排不得调用 FindFirstChild")
      assert_no_adapt_mode(fx.created)

      assert.is_not_nil(fx.byName.panel_ctrlProtected, tag .. " missing panel_ctrlProtected")
      local screenRect = { x1 = 0, y1 = 0, x2 = sw, y2 = sh }
      local rProt = compute_screen_rect(fx.byName.panel_ctrlProtected, fx.rootNode)
      local ringRect = compute_screen_rect(fx.byName.panel_hudRing, fx.rootNode)

      assert.is_true(fx.byName.panel_ctrlProtected.Visible, tag .. " protected visible")
      assert.is_false(fx.byName.panel_ctrlShield.Visible, tag .. " shield hidden")
      assert.is_false(fx.byName.panel_ctrlStun.Visible, tag .. " protected suppresses stun capsule")
      assert.is_false(fx.byName.panel_ctrlSlow.Visible, tag .. " protected suppresses slow capsule")
      assert_inside(rProt, screenRect, tag .. " ctrlProtected inside")
      assert.are.equal(0, overlap_area(rProt, ringRect), tag .. " 保护与环不重叠")
      assert.is_true(rProt.x1 > ringRect.x2, tag .. " 保护位于环右侧")
    end

    stats.protectedRemain = 0.0
    t = t + 0.05
    fx.set_time(t)
    hudView:UpdateHud(stats, 0, t)
    fx.frameSignal:Fire(0.05)
    assert.is_true(fx.byName.panel_ctrlStun.Visible, "保护到期后眩晕胶囊恢复显示")
    assert.is_true(fx.byName.panel_ctrlSlow.Visible, "保护到期后减速胶囊恢复显示")
    local sw, sh = 1280, 720
    local screenRect = { x1 = 0, y1 = 0, x2 = sw, y2 = sh }
    local rStun = compute_screen_rect(fx.byName.panel_ctrlStun, fx.rootNode)
    local rSlow = compute_screen_rect(fx.byName.panel_ctrlSlow, fx.rootNode)
    assert_inside(rStun, screenRect, "到期后 ctrlStun inside")
    assert.are.equal(0, overlap_area(rStun, rSlow), "到期后 stun vs slow")
    assert.is_true(rStun.x2 <= rSlow.x1 + 1e-2, "到期后 stun left of slow")
    assert.is_near(sw * 0.5, (rStun.cx + rSlow.cx) * 0.5, 1.0, "到期后 2-pill row centered")

    ClientInit.Destroy()
  end)

  it("1.2 21 刀位刻度无隐藏编号且可见填充正常，3 状态胶囊（含加速）全分辨率零折行零重叠", function()
    local fx = make_hud_env({ sw = 1920, sh = 1080 })
    local rt = ClientInit.Init({ env = fx.env })

    local stats = {
      kind = "hud_stats",
      state = Config.PLAYER_STATE.ALIVE,
      bladeLevel = 20,
      bladeMaxDur = 200,
      bladeCount = 21,
      aliveBladeCount = 21,
      bladeSpeedDeg = 360,
      bladeLength = 12.0,
      walkSpeed = 24.0,
      health = 2400,
      maxHealth = 2400,
      invulnerableRemain = 0.0,
      stunRemain = 3.0,
      slowRemain = 10.0,
      speedBoostRemain = 10.0,
      isInvulnerable = false,
      isStunned = true,
      isSlowed = true,
      isSpeedBoosted = true,
      heldItem = Config.HELD_ITEM.SPEED_BOOST,
      canUseHeldItem = false,
      caps = {},
    }
    rt.views.hud:UpdateHud(stats, (2 ^ 21) - 1, 20.0)
    fx.set_time(20.0)

    assert.are.equal("加速符", fx.byName.label_heldItem.Text)
    assert.are.equal("刀数 21/21", fx.byName.label_bladeAlive.Text)
    assert.are.equal("刀攻", fx.byName.label_statName_lv.Text)
    assert.are.equal("200/210", fx.byName.label_stat_lv.Text)
    assert.are.equal("400%", fx.byName.label_stat_move.Text)
    assert.is_false(fx.byName.panel_ctrlShield.Visible)
    assert.are.equal("眩晕 3.0s", fx.byName.panel_ctrlStun_label.Text)
    assert.are.equal("减速 10.0s", fx.byName.panel_ctrlSlow_label.Text)
    assert.are.equal("加速 10.0s", fx.byName.panel_ctrlSpeedBoost_label.Text)

    local resolutions = {
      { "4:3 1024x768",  1024, 768 },
      { "16:9 1280x720", 1280, 720 },
      { "16:9 1920x1080", 1920, 1080 },
      { "20:9 2402x1080", 2402, 1080 },
      { "21:9 2520x1080", 2520, 1080 },
    }

    for idx, res in ipairs(resolutions) do
      local tag, sw, sh = res[1], res[2], res[3]
      fx.set_device_resolution(sw, sh)
      fx.set_time(21.0 + idx * 0.1)
      fx.frameSignal:Fire(0.05)

      local slot1 = fx.byName.img_bladeSlot_1
      local slot21 = fx.byName.img_bladeSlot_21
      local slotFill21 = fx.byName.img_bladeSlotFill_21
      assert.is_true(slot1.Visible and slot21.Visible, tag .. " 21 slots visible")
      assert.is_true(slotFill21.Visible and slot21.Size.x > 0 and slot21.Size.y > 0, tag .. " 21 slot fill positive")
      assert.is_nil(fx.byName.label_bladeSlot_21, tag .. " hidden slot label removed")

      local rSlot21 = compute_screen_rect(slot21, fx.rootNode)
      local rAlive = compute_screen_rect(fx.byName.label_bladeAlive, fx.rootNode)
      assert.are.equal(0, overlap_area(rSlot21, rAlive), tag .. " slot 21 vs bladeAlive")

      local statLvLbl = fx.byName.label_stat_lv
      local statLvEstW = estimate_line_px(statLvLbl.Text or "", statLvLbl.FontSize or 0)
      assert.is_true(
        statLvEstW <= statLvLbl.Size.x + 0.5,
        string.format("%s label_stat_lv wrap: text=%q fs=%d est=%.1f boxW=%.1f", tag, statLvLbl.Text, statLvLbl.FontSize, statLvEstW, statLvLbl.Size.x)
      )

      local screenRect = { x1 = 0, y1 = 0, x2 = sw, y2 = sh }
      local pills = {
        { name = "ctrlStun",       root = fx.byName.panel_ctrlStun,       lbl = fx.byName.panel_ctrlStun_label },
        { name = "ctrlSlow",       root = fx.byName.panel_ctrlSlow,       lbl = fx.byName.panel_ctrlSlow_label },
        { name = "ctrlSpeedBoost", root = fx.byName.panel_ctrlSpeedBoost, lbl = fx.byName.panel_ctrlSpeedBoost_label },
      }
      local rects = {}
      for i, p in ipairs(pills) do
        assert.is_true(p.root.Visible, tag .. " " .. p.name .. " visible")
        local r = compute_screen_rect(p.root, fx.rootNode)
        rects[i] = r
        assert_inside(r, screenRect, tag .. " " .. p.name .. " inside screen")
        local estW = estimate_line_px(p.lbl.Text or "", p.lbl.FontSize or 0)
        assert.is_true(
          estW <= p.lbl.Size.x + 0.5,
          string.format("%s %s label wrap: text=%q fs=%d est=%.1f boxW=%.1f", tag, p.name, p.lbl.Text, p.lbl.FontSize, estW, p.lbl.Size.x)
        )
        if sw == 1920 and sh == 1080 then
          assert.is_true(p.lbl.FontSize >= 20, tag .. " 1080p pill font >= 20")
        end
      end
      for i = 1, #rects - 1 do
        for j = i + 1, #rects do
          assert.are.equal(0, overlap_area(rects[i], rects[j]), tag .. " 胶囊重叠 " .. i)
        end
      end
      assert.is_true(rects[3].y2 < rects[1].y1, tag .. " 加速在眩晕下方")
      assert.is_near(sw * 0.5, (rects[1].x1 + rects[2].x2) * 0.5, 1.0, tag .. " 两列胶囊居中")
    end

    ClientInit.Destroy()
  end)
end)
