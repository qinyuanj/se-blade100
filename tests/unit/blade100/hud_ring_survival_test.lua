local Config = require("common.kernel.api").Config
local UiLayout = require("client.ui_kit.api").UiLayout
local UiStyle = require("client.ui_kit.api").UiStyle
local EuiPrimitives = require("client.ui_kit.api").EuiPrimitives
local UiHudView = require("client.hud.api").UiHudView
local ClientInit = require("client.app.api").Bootstrap
local RelayoutEnv = require("tests.support.relayout_test_env")

local compute_screen_rect = RelayoutEnv.compute_screen_rect
local overlap_area = RelayoutEnv.overlap_area
local assert_inside = RelayoutEnv.assert_inside

local PRESETS = {
  { 1920, 1441, "4:3 实机" },
  { 1920, 1199, "16:10 实机" },
  { 1922, 1080, "16:9 实机" },
  { 2280, 1080, "19:9 实机" },
  { 2402, 1080, "20:9 实机" },
  { 1920, 1080, "16:9 参考" },
  { 1280, 720, "16:9 720p" },
  { 1024, 768, "4:3 小屏参考" },
}

local EXTREMES = {
  { 800, 480, "窄横屏" },
  { 720, 720, "方屏" },
  { 720, 1280, "竖屏" },
  { 360, 640, "极窄竖屏" },
  { 3440, 1080, "超宽 21:9+" },
  { 3840, 1080, "超宽带鱼屏" },
}

local function rect_from_center(cx, cy, w, h)
  return { x1 = cx - w * 0.5, y1 = cy - h * 0.5, x2 = cx + w * 0.5, y2 = cy + h * 0.5 }
end

local function make_view(sw, sh)
  local fx = RelayoutEnv.make_relayout_env({ sw = sw or 1920, sh = sh or 1080, syncCameraOnResize = true })
  local v = UiHudView.new()
  assert.is_true(v:Init({
    world = fx.env.game:GetService("World"),
    rootNode = fx.rootNode,
    euiManager = fx.env.game:GetService("Players").LocalPlayer.PlayerGui.EuiManager,
    Vector2 = fx.env.Vector2,
    Vector4 = fx.env.Vector4,
    Color = fx.env.Color,
    Enums = fx.env.Enums,
    localUserId = "p1",
  }))
  return fx, v
end

local function base_stats(overrides)
  local s = {
    kind = "hud_stats",
    state = Config.PLAYER_STATE.ALIVE,
    bladeLevel = 5,
    bladeMaxDur = 60,
    bladeCount = 4,
    aliveBladeCount = 4,
    health = 200,
    maxHealth = 200,
    killCount = 7,
    isLeader = false,
    invulnerableRemain = 0,
    protectedRemain = 0,
    stunRemain = 0,
    slowRemain = 0,
    speedBoostRemain = 0,
    reforgeRemain = 0,
    caps = {},
  }
  for k, v in pairs(overrides or {}) do s[k] = v end
  return s
end

local function obb_corners(cx, cy, w, h, rotDeg)
  local rad = math.rad(rotDeg)
  local ux, uy = math.sin(rad), math.cos(rad)
  local vx, vy = math.cos(rad), -math.sin(rad)
  local pts = {}
  for _, sw in ipairs({ -1, 1 }) do
    for _, sh in ipairs({ -1, 1 }) do
      pts[#pts + 1] = { x = cx + sw * w * 0.5 * vx + sh * h * 0.5 * ux, y = cy + sw * w * 0.5 * vy + sh * h * 0.5 * uy }
    end
  end
  pts[3], pts[4] = pts[4], pts[3]
  return pts
end

local function sat_overlap(ptsA, ptsB)
  local axes = {}
  for _, pts in ipairs({ ptsA, ptsB }) do
    for i = 1, 4 do
      local a, b = pts[i], pts[(i % 4) + 1]
      local dx, dy = b.x - a.x, b.y - a.y
      local len = math.sqrt(dx * dx + dy * dy)
      if len > 1e-9 then
        axes[#axes + 1] = { x = -dy / len, y = dx / len }
      end
    end
  end
  for _, ax in ipairs(axes) do
    local a1, a2, b1, b2 = math.huge, -math.huge, math.huge, -math.huge
    for _, p in ipairs(ptsA) do
      local t = p.x * ax.x + p.y * ax.y
      if t < a1 then a1 = t end
      if t > a2 then a2 = t end
    end
    for _, p in ipairs(ptsB) do
      local t = p.x * ax.x + p.y * ax.y
      if t < b1 then b1 = t end
      if t > b2 then b2 = t end
    end
    if a2 <= b1 + 1e-4 or b2 <= a1 + 1e-4 then
      return false
    end
  end
  return true
end

local function capsule_slot_rects(l)
  local c = l.hud.capsules
  local w, h = c.pillW, c.pillH
  local cy = c.centerY
  return {
    shield = rect_from_center(c.leftX, cy + c.stepY, w, h),
    protected = rect_from_center(c.rightX, cy + c.stepY, w, h),
    stun = rect_from_center(c.leftX, cy, w, h),
    slow = rect_from_center(c.rightX, cy, w, h),
    speedBoost = rect_from_center(c.leftX, cy - c.stepY, w, h),
  }
end

describe("blade100 方案 A 环形生存 HUD 几何与视图契约 (#217)", function()
  local view = nil

  after_each(function()
    if view then
      view:Destroy()
      view = nil
    end
    ClientInit.Destroy()
  end)

  it("UiLayout 环形快照在实机、参考与极端自由比例下位于底部安全带与左右操作区之间且不侵 centerClear", function()
    local all = {}
    for _, item in ipairs(PRESETS) do all[#all + 1] = item end
    for _, item in ipairs(EXTREMES) do all[#all + 1] = item end

    for _, item in ipairs(all) do
      local sw, sh = item[1], item[2]
      local tag = item[3] .. string.format("(%dx%d)", sw, sh)
      local l = UiLayout.Compute(sw, sh)
      local h = l.hud
      local z = l.zones

      assert.is_not_nil(h.ringCenter, tag .. " ringCenter")
      assert.is_true(h.ringOuterDiameter > 0, tag .. " 外径为正")
      assert.is_true(h.hpRingDiameter > 0 and h.hpRingDiameter < h.ringOuterDiameter, tag .. " 内环生命环径小于外径")
      assert.is_true(h.centerInnerDiameter > 0 and h.centerInnerDiameter < h.hpRingDiameter, tag .. " 环心内径小于生命环径")
      assert.is_true(h.bladeTickLength > 0 and h.bladeTickLength <= h.ringOuterDiameter * 0.5, tag .. " 刻度长度合理")
      assert.is_true(h.bladeTickMinW >= 1 and h.bladeTickMaxW >= h.bladeTickMinW, tag .. " 刻度宽度上下限合理")

      local ringRect = rect_from_center(h.ringCenter.x, h.ringCenter.y, h.ringOuterDiameter, h.ringOuterDiameter)
      assert_inside(ringRect, { x1 = 0, y1 = 0, x2 = sw, y2 = sh }, tag .. " 外环包围盒")
      assert.is_true(ringRect.y1 >= l.safeBottom - 1e-4, tag .. " 外环不低于底部安全上提")
      assert.are.equal(0, overlap_area(ringRect, z.centerClear), tag .. " 外环不侵 centerClear")
      assert.are.equal(0, overlap_area(ringRect, z.joystick), tag .. " 外环不撞摇杆")
      assert.are.equal(0, overlap_area(ringRect, z.jump), tag .. " 外环不撞跳跃区")
      assert.is_true(ringRect.x1 >= z.joystick.x2 - 1e-4, tag .. " 外环左缘在摇杆右缘以右")
      assert.is_true(ringRect.x2 <= math.min(z.jump.x1, z.rollCore.cx - z.rollCore.radius) + 1e-4, tag .. " 外环右缘避让跳跃/滚动")

      local capSlots = capsule_slot_rects(l)
      local screenRect = { x1 = 0, y1 = 0, x2 = sw, y2 = sh }
      local list = { capSlots.shield, capSlots.protected, capSlots.stun, capSlots.slow, capSlots.speedBoost }
      for idx, r in ipairs(list) do
        assert_inside(r, screenRect, tag .. " 胶囊槽 " .. idx)
        assert.are.equal(0, overlap_area(r, z.centerClear), tag .. " 胶囊槽不侵 centerClear")
        assert.are.equal(0, overlap_area(r, z.joystick), tag .. " 胶囊槽不撞摇杆")
        assert.are.equal(0, overlap_area(r, z.jump), tag .. " 胶囊槽不撞跳跃区")
        assert.are.equal(0, overlap_area(r, ringRect), tag .. " 胶囊槽不遮挡环形 HUD")
        for j = idx + 1, #list do
          assert.are.equal(0, overlap_area(r, list[j]), tag .. " 胶囊槽两两不重叠")
        end
      end

      assert.is_true(h.hpDeltaAnchor and h.hpDeltaAnchor.x > 0 and h.hpDeltaAnchor.x < sw
        and h.hpDeltaAnchor.y > 0 and h.hpDeltaAnchor.y < z.centerClear.y1, tag .. " 跳字锚点有效且在环顶安全带内")
    end

    local l199 = UiLayout.Compute(2280, 1080)
    local l169 = UiLayout.Compute(1920, 1080)
    assert.is_true(l199.hud.ringCenter.y > l169.hud.ringCenter.y, "19:9 全面屏底部上提须抬高环心")
  end)

  it("底部榜首箭头与距离文本避让环及两侧胶囊", function()
    for _, dimensions in ipairs(PRESETS) do
      local layout = UiLayout.Compute(dimensions[1], dimensions[2])
      local hud, scale = layout.hud, layout.scale
      for _, edgeX in ipairs({ hud.ringCenter.x, hud.capsules.leftX, hud.capsules.rightX }) do
        local arrowX, arrowY, distY = UiLayout.ResolveLeaderArrowLayout(edgeX, 0, 0, -1, layout)
        assert.are.equal(0, overlap_area(rect_from_center(arrowX, arrowY, 64 * scale, 64 * scale), hud.statusCapsuleArea))
        assert.are.equal(0, overlap_area(rect_from_center(arrowX, distY, 80 * scale, 22 * scale), hud.statusCapsuleArea))
      end
    end
  end)

  it("扩容后从十二点顺时针等分，刻度旋转后互不重叠且自内向外填充", function()
    local fx
    fx, view = make_view(1920, 1080)
    fx.reset_create_count()
    local sparseWidth, sparseLength
    -- 兼容 Config 上限 22，同时显式保留 21 与上限边界代表检查
    local maxSlots = Config.MAX_BLADE_COUNT
    for count = 2, maxSlots do
      view:UpdateHud(base_stats({ bladeCount = count }), 2 ^ count - 1, 10)
      local tick = fx.byName.img_bladeSlot_1.Size
      if count == 2 then
        sparseWidth, sparseLength = tick.x, tick.y
      elseif count == 21 or count == maxSlots then
        assert.is_true(tick.x < sparseWidth and tick.y < sparseLength, "密集时缩短并收窄刻度")
      end
      local hud = view.layout.hud
      local boxes = {}
      for index = 1, 21 do
        local slot = fx.byName["img_bladeSlot_" .. index]
        local fill = fx.byName["img_bladeSlotFill_" .. index]
        assert.are.equal(index <= count, slot.Visible)
        assert.are.equal(index <= count, fill.Visible)
        if index <= count then
          local rect = compute_screen_rect(slot, fx.rootNode)
          local dx, dy = rect.cx - hud.ringCenter.x, rect.cy - hud.ringCenter.y
          local angle = (index - 1) * 360 / count
          local radius = math.sqrt(dx ^ 2 + dy ^ 2)
          assert.is_near(angle, slot.Rotation, 0.001)
          assert.is_near(radius * math.sin(math.rad(angle)), dx, 0.01)
          assert.is_near(radius * math.cos(math.rad(angle)), dy, 0.01)
          assert.is_true(radius - rect.h / 2 > hud.hpRingDiameter / 2)
          assert.is_true(rect.w < 1.7 * radius * math.sin(math.pi / count))
          assert.is_true(fill.Parent == slot)
          assert.are.equal(0.5, fill.Anchor.x)
          assert.are.equal(0, fill.Anchor.y)
          assert.is_near(rect.w / 2, fill.Position.x, 0.001)
          assert.are.equal(0, fill.Position.y)
          assert.is_near(rect.h, fill.Size.y, 0.001)
          boxes[index] = obb_corners(rect.cx, rect.cy, rect.w, rect.h, slot.Rotation)
          for _, point in ipairs(boxes[index]) do
            local distance = math.sqrt((point.x - hud.ringCenter.x)^2 + (point.y - hud.ringCenter.y)^2)
            assert.is_true(distance <= hud.ringOuterDiameter / 2 + 0.01)
          end
          for prior = 1, index - 1 do
            assert.is_false(sat_overlap(boxes[index], boxes[prior]))
          end
        end
      end
    end
    assert.are.equal(0, fx.get_create_count())
  end)

  it("同心生命环保留受击缓冲、无敌覆层，复活首帧不残留上次扣血", function()
    local fx
    fx, view = make_view(1920, 1080)
    local nodes = fx.byName
    view:UpdateHud(base_stats({ lifeId = 1 }), nil, 1)
    view:UpdateHud(base_stats({ lifeId = 1, health = 80, invulnerableRemain = 7.5 }), nil, 1.1)
    local previousOrder = 0
    for _, name in ipairs({ "img_hpBg", "bar_hpGhost", "bar_hp", "bar_shieldOverlay", "bar_hpFlash" }) do
      local layer = nodes[name]
      assert.are.equal("EUIProgressTimer", layer.ClassName)
      assert.are.equal("official://image/30011", layer.Image)
      assert.are.equal(fx.env.Enums.EUIProgressDirection.Normal, layer.Direction)
      assert.is_true(layer.LocalZOrder > previousOrder)
      previousOrder = layer.LocalZOrder
      if name ~= "bar_hpFlash" then
        local bounds = compute_screen_rect(layer, fx.rootNode)
        assert.is_near(view.layout.hud.ringCenter.x, bounds.cx, 0.01)
        assert.is_near(view.layout.hud.ringCenter.y, bounds.cy, 0.01)
        assert.is_near(view.layout.hud.hpRingDiameter, bounds.w, 0.01)
        assert.are.equal(bounds.w, bounds.h)
      end
    end
    assert.are.equal(100, nodes.img_hpBg.Percent)
    assert.are.equal(100, nodes.bar_hpGhost.Percent)
    assert.are.equal(40, nodes.bar_hp.Percent)
    assert.are.equal(50, nodes.bar_shieldOverlay.Percent)
    assert.is_true(nodes.bar_shieldOverlay.Opacity < 1 and nodes.bar_shieldOverlay.Opacity > 0)
    assert.is_true(nodes.bar_shieldOverlay.Opacity >= 0.8)
    assert.are.equal("-120", nodes.label_hpDelta.Text)
    assert.is_true(nodes.bar_hpFlash.Visible)
    assert.is_true(nodes.bar_hpFlash.LocalZOrder > nodes.bar_hp.LocalZOrder)
    assert.are.equal(UiStyle.COLOR.HP_FLASH_DAMAGE[1], nodes.bar_hpFlash.Color.r)
    assert.are.equal(UiStyle.STYLE.HUD_HP_FILL_COLOR.r, nodes.bar_hp.Color.r)
    assert.are.equal(UiStyle.STYLE.HUD_HP_GHOST_COLOR.r, nodes.bar_hpGhost.Color.r)
    view:Step(2.0, 0.9)
    assert.is_false(nodes.bar_hpFlash.Visible, "闪色结束顶层闪色环隐藏")

    view:UpdateHud(base_stats({ lifeId = 1, health = 200, invulnerableRemain = 7.5 }), nil, 2.1)
    assert.is_true(nodes.bar_hpFlash.Visible)
    assert.are.equal(100, nodes.bar_hp.Percent)
    assert.is_true(nodes.bar_hp.LocalZOrder < nodes.bar_hpFlash.LocalZOrder)
    assert.are.equal(UiStyle.COLOR.HP_FLASH_HEAL[2], nodes.bar_hpFlash.Color.g, "满血回血绿闪在顶层可见")
    assert.are.equal(UiStyle.STYLE.HUD_HP_FILL_COLOR.r, nodes.bar_hp.Color.r)
    view:Step(2.6, 0.5)
    assert.is_false(nodes.bar_hpFlash.Visible)
    assert.are.equal(UiStyle.STYLE.HP_RING_BG_COLOR.r, nodes.img_hpBg.Color.r)

    view:UpdateHud(base_stats({ lifeId = 1, health = 80, invulnerableRemain = 7.5 }), nil, 2.7)
    view:UpdateHud(base_stats({ lifeId = 1, state = Config.PLAYER_STATE.DEAD, health = 0 }), nil, 2.8)
    view:UpdateHud(base_stats({ lifeId = 2, health = 120 }), nil, 2.9)
    assert.are.equal(60, nodes.bar_hpGhost.Percent)
    assert.is_false(nodes.label_hpDelta.Visible)
    assert.are.equal(UiStyle.STYLE.HP_RING_BG_COLOR.r, nodes.img_hpBg.Color.r)
    assert.is_false(nodes.bar_hpFlash.Visible)
  end)

  it("环心摘要与榜首分行，全碎脉动、修刀和阵亡切换不残留倒计时", function()
    local fx
    fx, view = make_view(1920, 1080)
    local nodes = fx.byName
    view:UpdateHud(base_stats({ isLeader = true, blades = { 60, 0, 30, 5 } }), nil, 1)
    assert.are.equal("Lv.5", nodes.label_topSummary.Text)
    assert.are.equal("刀数 3/4", nodes.label_bladeAlive.Text)
    assert.are.equal("HP 200/200", nodes.label_hp.Text)
    assert.are.equal("击杀 7 · 60攻/耐", nodes.label_hudMeta.Text)
    assert.is_true(nodes.badge_leaderTop.Visible)
    local previous = compute_screen_rect(nodes.badge_leaderTop, fx.rootNode)
    for _, name in ipairs({ "label_topSummary", "label_bladeAlive", "label_hp", "label_hudMeta" }) do
      local label = nodes[name]
      local bounds = compute_screen_rect(label, fx.rootNode)
      assert_inside(bounds, compute_screen_rect(nodes.panel_hudCenter, fx.rootNode), name)
      assert.is_true(bounds.y2 <= previous.y1)
      assert.is_true(RelayoutEnv.estimate_line_px(label.Text, label.FontSize) <= bounds.w + 0.5)
      assert.is_true(label.FontSize >= 8 and label.FontSize <= bounds.h)
      previous = bounds
    end
    local broken = base_stats({ blades = { 0, 0, 0, 0 }, reforgeRemain = 1.5 })
    view:UpdateHud(broken, nil, 2)
    assert.is_false(nodes.badge_leaderTop.Visible)
    assert.is_false(nodes.label_bladeAlive.Visible)
    assert.is_true(nodes.panel_reforge.Visible)
    assert.are.equal(75, nodes.ring_reforge.Percent)
    assert.are.equal("official://image/30011", nodes.ring_reforge.Image)
    assert.are.equal(fx.env.Enums.EUIProgressDirection.Normal, nodes.ring_reforge.Direction)
    assert.are.equal("1.5s", nodes.label_reforge.Text)
    assert.is_true(nodes.fx_reforgeWarn.Visible)
    local timer = compute_screen_rect(nodes.ring_reforge, fx.rootNode)
    assert_inside(timer, compute_screen_rect(nodes.panel_reforge, fx.rootNode), "重铸进度环")
    for _, label in ipairs({ nodes.label_topSummary, nodes.label_reforge, nodes.label_hp, nodes.label_hudMeta }) do
      assert.are.equal(0, overlap_area(timer, compute_screen_rect(label, fx.rootNode)))
    end
    local opacity = nodes.ring_reforge.Opacity
    view:UpdateHud(broken, nil, 2.15)
    assert.is_true(math.abs(nodes.ring_reforge.Opacity - opacity) > 0.01)
    view:UpdateHud(broken, 1, 2.2)
    assert.is_false(nodes.panel_reforge.Visible)
    assert.is_true(nodes.label_bladeAlive.Visible)
    assert.are.equal("刀数 1/4", nodes.label_bladeAlive.Text)
    -- 先把重铸倒计时驱动回可见状态，再直接切换阵亡验证阵亡主动抑制倒计时
    broken.state = Config.PLAYER_STATE.ALIVE
    view:UpdateHud(broken, 0, 2.25)
    assert.is_true(nodes.panel_reforge.Visible)
    assert.is_true(nodes.ring_reforge.Visible)
    assert.is_true(nodes.label_reforge.Visible)
    broken.state = Config.PLAYER_STATE.DEAD
    view:UpdateHud(broken, 0, 2.3)
    assert.is_false(nodes.panel_reforge.Visible)
    assert.is_false(nodes.ring_reforge.Visible)
    assert.is_false(nodes.label_reforge.Visible)
    assert.is_false(nodes.fx_reforgeWarn.Visible)
  end)

  it("环心长文案在 1920x1080 与 2401x1080 下按实际估算宽度适配字号且四行互不重叠、不越内环", function()
    local samples = {
      { 1920, 1080, 100, 210, 21, Config.MAX_BLADE_COUNT, 2500, "1920x1080 长值" },
      { 2401, 1080, 12, 210, 21, Config.MAX_BLADE_COUNT, 2500, "2401x1080 宽屏长值" },
      { 1280, 720, 100, 210, 21, Config.MAX_BLADE_COUNT, 2500, "1280x720 长值" },
    }
    for _, s in ipairs(samples) do
      local sw, sh, kills, maxDur, aliveCnt, bladeCnt, maxHp, tag = s[1], s[2], s[3], s[4], s[5], s[6], s[7], s[8]
      local fx
      fx, view = make_view(sw, sh)
      local blades = {}
      for i = 1, bladeCnt do
        blades[i] = i <= aliveCnt and maxDur or 0
      end
      view:UpdateHud(base_stats({
        bladeLevel = 20,
        bladeMaxDur = maxDur,
        bladeCount = bladeCnt,
        aliveBladeCount = aliveCnt,
        blades = blades,
        health = maxHp,
        maxHealth = maxHp,
        killCount = kills,
        isLeader = true,
      }), nil, 10.0)
      local centerRect = compute_screen_rect(fx.byName.panel_hudCenter, fx.rootNode)
      local labels = {
        fx.byName.label_topSummary,
        fx.byName.label_bladeAlive,
        fx.byName.label_hp,
        fx.byName.label_hudMeta,
      }
      local rects = {}
      for idx, node in ipairs(labels) do
        local estW = EuiPrimitives.estimate_text_width(node.Text, node.FontSize)
        assert.is_true(
          estW <= node.Size.x + 1e-4,
          string.format("%s %s 估算宽超框: text=%q fs=%d est=%.2f boxW=%.2f", tag, node.Name, node.Text, node.FontSize, estW, node.Size.x)
        )
        assert.is_true(node.FontSize >= 1 and node.FontSize <= node.Size.y + 1e-4, tag .. " 字号超过行高 " .. node.Name)
        local rc = compute_screen_rect(node, fx.rootNode)
        assert_inside(rc, centerRect, tag .. " " .. node.Name .. " 越出环心容器")
        for prev = 1, idx - 1 do
          assert.are.equal(0, overlap_area(rects[prev], rc), tag .. " 环心行重叠 " .. labels[prev].Name .. "/" .. node.Name)
        end
        rects[idx] = rc
      end
      view:Destroy()
      view = nil
    end
  end)

  it("极小自由比例下外径大于内径、刻度宽高为正且外环整体在屏幕内", function()
    for _, dims in ipairs({ { 200, 100 }, { 240, 120 }, { 320, 180 } }) do
      local sw, sh = dims[1], dims[2]
      local h = UiLayout.Compute(sw, sh).hud
      assert.is_true(h.ringOuterDiameter > h.hpRingDiameter, sw .. "x" .. sh .. " 外径大于生命环径")
      assert.is_true(h.hpRingDiameter > h.centerInnerDiameter, sw .. "x" .. sh .. " 生命环径大于环心内径")
      assert.is_true(h.centerInnerDiameter > 0)
      assert.is_true(h.bladeTickLength > 0 and h.bladeTickMinW > 0 and h.bladeTickMaxW > 0)
      local ringRect = rect_from_center(h.ringCenter.x, h.ringCenter.y, h.ringOuterDiameter, h.ringOuterDiameter)
      assert_inside(ringRect, { x1 = 0, y1 = 0, x2 = sw, y2 = sh }, "极小画幅外环包围盒")
      local fx
      fx, view = make_view(sw, sh)
      view:UpdateHud(base_stats({ bladeCount = 2, blades = { 10, 5 } }), 3, 10)
      for i = 1, 2 do
        local slot = fx.byName["img_bladeSlot_" .. i]
        assert.is_true(slot.Size.x > 0 and slot.Size.y > 0, "极小画幅刻度尺寸为正")
      end
    end
  end)

  it("全部配置上限槽位在五档画幅旋转后 SAT 互不重叠且保留 21/22 代表排布", function()
    local maxSlots = Config.MAX_BLADE_COUNT
    for _, dims in ipairs({ PRESETS[1], PRESETS[2], PRESETS[3], PRESETS[4], PRESETS[5] }) do
      local fx
      fx, view = make_view(dims[1], dims[2])
      for _, count in ipairs({ 21, maxSlots }) do
        view:UpdateHud(base_stats({
          bladeCount = count,
          blades = (function()
            local arr = {}
            for i = 1, count do arr[i] = 60 end
            return arr
          end)(),
        }), 2 ^ count - 1, 10)
        local boxes = {}
        for index = 1, maxSlots do
          local slot = fx.byName["img_bladeSlot_" .. index]
          assert.are.equal(index <= count, slot.Visible, dims[3] .. " 槽位显隐 " .. index)
          if index <= count then
            local rect = compute_screen_rect(slot, fx.rootNode)
            assert.is_true(rect.w > 0 and rect.h > 0)
            boxes[#boxes + 1] = obb_corners(rect.cx, rect.cy, rect.w, rect.h, slot.Rotation)
          end
        end
        for i = 1, #boxes do
          for j = i + 1, #boxes do
            assert.is_false(sat_overlap(boxes[i], boxes[j]), dims[3] .. " SAT 刻度重叠 " .. i .. "/" .. j)
          end
        end
        local aliveText = "刀数 " .. tostring(count) .. "/" .. tostring(count)
        assert.are.equal(aliveText, fx.byName.label_bladeAlive.Text)
      end
      view:Destroy()
      view = nil
    end
  end)

  it("可见跳字矩形在多画幅下不碰胶囊、外圈刻度旋转包围盒与 centerClear", function()
    local all = {}
    for _, item in ipairs(PRESETS) do all[#all + 1] = item end
    for _, item in ipairs(EXTREMES) do all[#all + 1] = item end
    for _, dims in ipairs(all) do
      local sw, sh = dims[1], dims[2]
      local fx
      fx, view = make_view(sw, sh)
      local bladeCount = math.min(Config.MAX_BLADE_COUNT, 21)
      local blades = {}
      for i = 1, bladeCount do blades[i] = 60 end
      view:UpdateHud(base_stats({ bladeCount = bladeCount, blades = blades }), 2 ^ bladeCount - 1, 1.0)
      view:UpdateHud(base_stats({ bladeCount = bladeCount, blades = blades, health = 100 }), 2 ^ bladeCount - 1, 1.1)
      local deltaNode = fx.byName.label_hpDelta
      assert.is_true(deltaNode.Visible)
      local deltaRect = compute_screen_rect(deltaNode, fx.rootNode)
      local z = view.layout.zones
      local tag = dims[3] .. string.format("(%dx%d)", sw, sh)
      assert_inside(deltaRect, { x1 = 0, y1 = 0, x2 = sw, y2 = sh }, tag .. " 跳字在屏幕内")
      assert.are.equal(0, overlap_area(deltaRect, z.centerClear), tag .. " 跳字不侵 centerClear")
      assert.are.equal(0, overlap_area(deltaRect, z.joystick), tag .. " 跳字不压摇杆")
      assert.are.equal(0, overlap_area(deltaRect, z.jump), tag .. " 跳字不压跳跃区")
      for _, capsuleNode in ipairs({
        fx.byName.panel_ctrlShield, fx.byName.panel_ctrlProtected,
        fx.byName.panel_ctrlStun, fx.byName.panel_ctrlSlow,
        fx.byName.panel_ctrlSpeedBoost,
      }) do
        local cr = compute_screen_rect(capsuleNode, fx.rootNode)
        assert.are.equal(0, overlap_area(deltaRect, cr), tag .. " 跳字不压胶囊 " .. tostring(capsuleNode.Name))
      end
      local deltaPoly = obb_corners(deltaRect.cx, deltaRect.cy, deltaRect.w, deltaRect.h, 0)
      for i = 1, bladeCount do
        local slot = fx.byName["img_bladeSlot_" .. i]
        local r = compute_screen_rect(slot, fx.rootNode)
        local slotPoly = obb_corners(r.cx, r.cy, r.w, r.h, slot.Rotation)
        assert.is_false(sat_overlap(deltaPoly, slotPoly), tag .. " 跳字不压刻度 " .. i)
      end
      view:Destroy()
      view = nil
    end
  end)

  it("榜首箭头与距离标签只在局部碰撞时避让且不推入 centerClear", function()
    for _, dims in ipairs(PRESETS) do
      local sw, sh = dims[1], dims[2]
      local layout = UiLayout.Compute(sw, sh)
      local scale = layout.scale
      local cx, cy, distY = UiLayout.ResolveLeaderArrowLayout(sw * 0.5, 0, 0, -1, layout)
      local arrowRect = rect_from_center(cx, cy, 42 * scale, 42 * scale)
      local distRect = rect_from_center(cx, distY, 68 * scale, 22 * scale)
      local cc = layout.zones.centerClear
      assert.are.equal(0, overlap_area(arrowRect, cc), dims[3] .. " 箭头不入 centerClear")
      assert.are.equal(0, overlap_area(distRect, cc), dims[3] .. " 距离标签不入 centerClear")
      local ringRect = rect_from_center(layout.hud.ringCenter.x, layout.hud.ringCenter.y, layout.hud.ringOuterDiameter, layout.hud.ringOuterDiameter)
      assert.are.equal(0, overlap_area(arrowRect, ringRect), dims[3] .. " 箭头不压环")
      assert.are.equal(0, overlap_area(distRect, ringRect), dims[3] .. " 距离标签不压环")
      local capSlots = capsule_slot_rects(layout)
      for _, r in pairs(capSlots) do
        assert.are.equal(0, overlap_area(arrowRect, r), dims[3] .. " 箭头不压胶囊")
        assert.are.equal(0, overlap_area(distRect, r), dims[3] .. " 距离标签不压胶囊")
      end
      local freeX, freeY = UiLayout.ResolveLeaderArrowLayout(layout.sw * 0.5, layout.sh * 0.5, 0, -1, layout)
      local rawClampedX, rawClampedY = UiLayout.ClampLeaderArrow(layout.sw * 0.5, layout.sh * 0.5, layout, 46 * scale)
      assert.is_near(rawClampedX, freeX, 1e-6)
      assert.is_near(rawClampedY, freeY, 1e-6)
    end
  end)

  local function fire_hud(fx, t, payload)
    payload.kind = "hud_stats"
    payload.serverTime = t
    fx.set_time(t)
    fx.stateSignal:Fire(payload)
  end

  local function life_hud(lifeId, health, overrides)
    local s = base_stats(overrides or {})
    s.lifeId = lifeId
    s.health = health
    s.maxHealth = 500
    s.bladeCount = 2
    s.bladeMaxDur = 50
    s.aliveBladeCount = 2
    s.blades = { 50, 50 }
    return s
  end

  local function make_bootstrap_hud()
    local fx = RelayoutEnv.make_relayout_env({ sw = 1920, sh = 1080, syncCameraOnResize = true })
    local rtClient = ClientInit.Init({ env = fx.env })
    return fx, rtClient.views.hud
  end

  it("新命 hud_stats 先到时忽略生命序落后的旧 B_Mask 且同命掩码保持实时", function()
    local fx = make_bootstrap_hud()
    local attrs = fx.env.game:GetService("Players").LocalPlayer.Character.attrs
    attrs[Config.ATTRS.LIFE_ID] = 1
    attrs[Config.ATTRS.MASK] = 0
    fire_hud(fx, 10.0, life_hud(2, 500, { bladeLevel = 0 }))
    assert.are.equal("刀数 2/2", fx.byName.label_bladeAlive.Text)
    assert.is_true(fx.byName.img_bladeSlotFill_1.Visible)
    assert.is_true(fx.byName.img_bladeSlotFill_2.Visible)

    attrs[Config.ATTRS.LIFE_ID] = 2
    attrs[Config.ATTRS.MASK] = 1
    fx.set_time(10.2)
    fx.frameSignal:Fire(0.05)
    assert.are.equal("刀数 1/2", fx.byName.label_bladeAlive.Text)
    assert.is_false(fx.byName.img_bladeSlotFill_2.Visible)
  end)

  it("复活 FX 先到后重放旧阵亡 HUD 不污染新命生命反馈基线", function()
    local fx = make_bootstrap_hud()
    local attrs = fx.env.game:GetService("Players").LocalPlayer.Character.attrs
    attrs[Config.ATTRS.LIFE_ID] = 1
    attrs[Config.ATTRS.MASK] = 3
    fire_hud(fx, 20.0, life_hud(1, 500))
    fire_hud(fx, 20.2, life_hud(1, 350))
    fire_hud(fx, 20.4, life_hud(1, 0, { state = Config.PLAYER_STATE.DEAD, aliveBladeCount = 0, blades = { 0, 0 } }))
    attrs[Config.ATTRS.MASK] = 0

    fx.set_time(20.5)
    fx.fxSignal:Fire({ events = { { type = "player_respawn", userId = "p1", lifeId = 2, serverTime = 20.5 } } })
    attrs[Config.ATTRS.MASK] = 1
    fx.set_time(20.6)
    fx.frameSignal:Fire(0.05)

    attrs[Config.ATTRS.LIFE_ID] = 2
    attrs[Config.ATTRS.MASK] = 3
    fire_hud(fx, 20.7, life_hud(2, 500))
    assert.is_false(fx.byName.label_hpDelta.Visible, "复活首帧不得误报回血跳字")
    assert.are.equal(100, fx.byName.bar_hp.Percent)
    assert.are.equal(100, fx.byName.bar_hpGhost.Percent, "不得残留上一命扣血缓冲")
  end)

  it("新命 hud_stats 先于复活 FX 到达时不误报回血扣血闪色和跳字", function()
    local fx = make_bootstrap_hud()
    local attrs = fx.env.game:GetService("Players").LocalPlayer.Character.attrs
    attrs[Config.ATTRS.LIFE_ID] = 1
    attrs[Config.ATTRS.MASK] = 3
    fire_hud(fx, 30.0, life_hud(1, 500))
    fire_hud(fx, 30.2, life_hud(1, 0, { state = Config.PLAYER_STATE.DEAD, aliveBladeCount = 0, blades = { 0, 0 } }))

    attrs[Config.ATTRS.LIFE_ID] = 2
    fire_hud(fx, 30.4, life_hud(2, 500))
    assert.is_false(fx.byName.label_hpDelta.Visible)
    fx.set_time(30.5)
    fx.fxSignal:Fire({ events = { { type = "player_respawn", userId = "p1", lifeId = 2, serverTime = 30.5 } } })
    attrs[Config.ATTRS.MASK] = 1
    fx.set_time(30.6)
    fx.frameSignal:Fire(0.05)
    assert.is_false(fx.byName.label_hpDelta.Visible)
    assert.are.equal(100, fx.byName.bar_hpGhost.Percent)
  end)
end)
