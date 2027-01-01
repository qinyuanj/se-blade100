local Config = require("common.kernel.api").Config
local Protocol = require("common.protocol.api").Protocol
local ClientInit = require("client.app.api").Bootstrap
local UiLayout = require("client.ui_kit.api").UiLayout
local UiStyle = require("client.ui_kit.api").UiStyle
local Runtime = require("server.app.api").Runtime
local FakeHost = require("tests.support.fake_host")
local CombatTestHelpers = require("tests.support.combat_test_helpers")
local RelayoutEnv = require("tests.support.relayout_test_env")

local compute_screen_rect = RelayoutEnv.compute_screen_rect
local overlap_area = RelayoutEnv.overlap_area
local estimate_line_px = RelayoutEnv.estimate_line_px

local ASPECTS = {
  { "4:3", 1920, 1441 },
  { "16:10", 1920, 1199 },
  { "16:9", 1922, 1080 },
  { "19:9", 2280, 1080 },
  { "20:9", 2402, 1080 },
  { "自由 21:9", 2520, 1080 },
}

local function make_env(sw, sh)
  return RelayoutEnv.make_relayout_env({
    sw = sw,
    sh = sh,
    syncCameraOnResize = true,
  })
end

local function full_stats(overrides)
  local stats = {
    kind = "hud_stats",
    state = Config.PLAYER_STATE.ALIVE,
    lifeId = 1,
    bladeLevel = 4,
    bladeMaxDur = 60,
    bladeCount = 2,
    aliveBladeCount = 2,
    blades = { 60, 60 },
    health = 80,
    maxHealth = 100,
    killCount = 12,
    reforgeRemain = 0,
    invulnerableRemain = 0,
    protectedRemain = 0,
    stunRemain = 0,
    slowRemain = 0,
    speedBoostRemain = 0,
    caps = {},
  }
  for key, value in pairs(overrides or {}) do
    stats[key] = value
  end
  return stats
end

local function rect_from_center(cx, cy, w, h)
  return { x1 = cx - w * 0.5, y1 = cy - h * 0.5, x2 = cx + w * 0.5, y2 = cy + h * 0.5, w = w, h = h }
end

local DT = Config.FIXED_DT
local CLASH_FIGHT_Z = 38.0
local CLASH_OPPONENT_X = 2.6
local CLASH_MAX_FRAMES = 900

local function last_hud_for(host, userId)
  local msgs = host:get_ui_messages()
  for i = #msgs, 1, -1 do
    local message = msgs[i]
    if message.target == userId and type(message.payload) == "table" and message.payload.kind == "hud_stats" then
      return message.payload
    end
  end
  return nil
end

local function sync_client_from_host(host, fx, userId, fxMark)
  local batches = host:get_fx_batches()
  fx.set_time(host.ports.clock.now())
  for i = fxMark, #batches do
    fx.fxSignal:Fire(Protocol.build_fx_envelope(batches[i]))
  end
  local payload = last_hud_for(host, userId)
  assert.is_not_nil(payload, "expected hud_stats payload for " .. userId)
  local charAttrs = host:get_character(userId).attrs
  local localAttrs = fx.env.game.GetService(nil, "Players").LocalPlayer.Character.attrs
  localAttrs[Config.ATTRS.MASK] = charAttrs[Config.ATTRS.MASK]
  localAttrs[Config.ATTRS.LIFE_ID] = charAttrs[Config.ATTRS.LIFE_ID]
  fx.set_time(host.ports.clock.now())
  fx.stateSignal:Fire(payload)
  return payload, #batches + 1
end

local function drive_clash_until(host, rt, uid, opponentId, predicate, label)
  local spawnY = Config.SPAWN_DEFAULT_Y
  for _ = 1, CLASH_MAX_FRAMES do
    host:set_player_position(uid, 0.0, spawnY, CLASH_FIGHT_Z)
    host:set_player_position(opponentId, CLASH_OPPONENT_X, spawnY, CLASH_FIGHT_Z)
    host:tick_frames(rt, 1, DT)
    local snap = rt:get_player_snapshot(uid)
    if predicate(snap) then
      return snap
    end
  end
  error("timed out waiting for clash condition: " .. label)
end

describe("Issue #238 本人横向血条与刀数变化反馈", function()
  after_each(function()
    ClientInit.Destroy()
  end)

  it("横向血条在六种画幅下居中位于底部、宽度占有效屏宽 28%~35%、深色描边且条内显示当前与上限生命", function()
    for _, aspect in ipairs(ASPECTS) do
      local tag, sw, sh = aspect[1], aspect[2], aspect[3]
      local fx = make_env(sw, sh)
      local rt = ClientInit.Init({ env = fx.env })
      local view = rt.views.hud
      view:UpdateHud(full_stats(), 3, 10.0)

      local layout = UiLayout.Compute(sw, sh)
      local hud = layout.hud
      local byName = fx.byName
      local root = fx.rootNode

      local bar = byName.panel_selfHealthBar
      local track = byName.img_selfHealthTrack
      local ghost = byName.bar_selfHealthGhost
      local fill = byName.bar_selfHealthFill
      local value = byName.label_selfHealthValue
      local counts = byName.panel_selfHealthCounts
      local blades = byName.label_selfHealthBlades
      local kills = byName.label_selfHealthKills

      assert.is_not_nil(bar, tag .. " 缺少横向血条外框")
      assert.is_not_nil(track, tag .. " 缺少横向血条底槽")
      assert.is_not_nil(ghost, tag .. " 缺少横向血条残影层")
      assert.is_not_nil(fill, tag .. " 缺少横向血条填充层")
      assert.is_not_nil(value, tag .. " 缺少条内生命文本")
      assert.is_not_nil(counts, tag .. " 缺少刀数与击杀底栏")
      assert.is_not_nil(blades, tag .. " 缺少刀数文本")
      assert.is_not_nil(kills, tag .. " 缺少击杀文本")

      local barRect = compute_screen_rect(bar, root)
      local trackRect = compute_screen_rect(track, root)
      local ghostRect = compute_screen_rect(ghost, root)
      local fillRect = compute_screen_rect(fill, root)
      local valueRect = compute_screen_rect(value, root)
      local countsRect = compute_screen_rect(counts, root)
      local bladesRect = compute_screen_rect(blades, root)
      local killsRect = compute_screen_rect(kills, root)
      local screenRect = { x1 = 0, y1 = 0, x2 = sw, y2 = sh }

      local effectiveW = sw - 2 * layout.safeX
      local widthRatio = barRect.w / effectiveW
      assert.is_true(widthRatio >= 0.28 - 1e-6 and widthRatio <= 0.35 + 1e-6,
        string.format("%s 横向血条宽度占有效屏宽 %.4f，须在 28%%~35%%", tag, widthRatio))
      assert.is_true(barRect.w >= barRect.h * 2.0, tag .. " 血条须为横向长条")
      assert.is_near(sw * 0.5, barRect.cx, 1.5, tag .. " 血条须底部居中")
      assert.is_true(barRect.y1 >= layout.safeBottom - 1e-4, tag .. " 血条不得越过底部安全区")
      assert.is_true(barRect.y2 < layout.zones.centerClear.y1 + 1e-4, tag .. " 血条不得侵入中央净空区")

      local border = bar.Color
      assert.is_not_nil(border, tag .. " 血条缺少描边颜色")
      assert.is_true(border.r <= 64 and border.g <= 80 and border.b <= 110,
        tag .. " 血条须使用深色描边")
      assert.is_true(border.a >= 220, tag .. " 血条描边须保持不透明")

      RelayoutEnv.assert_inside(trackRect, barRect, tag .. " 血条底槽")
      RelayoutEnv.assert_inside(ghostRect, trackRect, tag .. " 血条残影")
      RelayoutEnv.assert_inside(fillRect, trackRect, tag .. " 血条填充")
      RelayoutEnv.assert_inside(valueRect, barRect, tag .. " 条内生命文本")
      RelayoutEnv.assert_inside(countsRect, screenRect, tag .. " 刀数击杀底栏")
      RelayoutEnv.assert_inside(bladesRect, countsRect, tag .. " 刀数文本")
      RelayoutEnv.assert_inside(killsRect, countsRect, tag .. " 击杀文本")
      assert.is_true(countsRect.y2 <= barRect.y1 + 1e-3, tag .. " 刀数击杀底栏须位于血条下方")

      assert.are.equal("80/100", value.Text, tag .. " 条内须显示当前生命与生命上限")
      assert.is_true(estimate_line_px(value.Text, value.FontSize) <= valueRect.w + 0.5,
        tag .. " 条内生命文本不得横向溢出")
      assert.is_true(value.FontSize >= 18 and value.FontSize <= valueRect.h + 1e-4,
        tag .. " 条内生命文本字号须可读且不越出条高")
      assert.are.equal("刀数 2/2", blades.Text, tag .. " 刀数文本")
      assert.are.equal("击杀 12", kills.Text, tag .. " 击杀文本")

      local ringRect = rect_from_center(hud.ringCenter.x, hud.ringCenter.y, hud.ringOuterDiameter, hud.ringOuterDiameter)
      local regions = {
        { name = "ring", rect = ringRect },
        { name = "miniBoard", rect = compute_screen_rect(byName.panel_miniBoard, root) },
        { name = "statsToggle", rect = compute_screen_rect(byName.btn_statsToggle, root) },
        { name = "useItem", rect = compute_screen_rect(byName.btn_useHeldItem, root) },
        { name = "fxBanner", rect = compute_screen_rect(byName.panel_fxBanner, root) },
        { name = "ctrlShield", rect = compute_screen_rect(byName.panel_ctrlShield, root) },
        { name = "ctrlProtected", rect = compute_screen_rect(byName.panel_ctrlProtected, root) },
        { name = "ctrlStun", rect = compute_screen_rect(byName.panel_ctrlStun, root) },
        { name = "ctrlSlow", rect = compute_screen_rect(byName.panel_ctrlSlow, root) },
        { name = "ctrlSpeedBoost", rect = compute_screen_rect(byName.panel_ctrlSpeedBoost, root) },
      }
      for _, region in ipairs(regions) do
        assert.are.equal(0, overlap_area(barRect, region.rect), tag .. " 横向血条与 " .. region.name .. " 重叠")
        assert.are.equal(0, overlap_area(countsRect, region.rect), tag .. " 刀数底栏与 " .. region.name .. " 重叠")
      end

      local jumpCoreRect = rect_from_center(
        layout.zones.jumpCore.cx, layout.zones.jumpCore.cy, layout.zones.jumpCore.w, layout.zones.jumpCore.h
      )
      local rollCoreRect = rect_from_center(
        layout.zones.rollCore.cx, layout.zones.rollCore.cy, layout.zones.rollCore.w, layout.zones.rollCore.h
      )
      local blockers = {
        { name = "joystick", rect = layout.zones.joystick },
        { name = "jump", rect = layout.zones.jump },
        { name = "jumpCore", rect = jumpCoreRect },
        { name = "rollCore", rect = rollCoreRect },
        { name = "topLeftSys", rect = layout.zones.topLeftSys },
        { name = "topRightSys", rect = layout.zones.topRightSys },
        { name = "centerClear", rect = layout.zones.centerClear },
      }
      for _, blocker in ipairs(blockers) do
        assert.are.equal(0, overlap_area(barRect, blocker.rect), tag .. " 横向血条与操作区 " .. blocker.name .. " 重叠")
        assert.are.equal(0, overlap_area(countsRect, blocker.rect), tag .. " 刀数底栏与操作区 " .. blocker.name .. " 重叠")
      end
    end
  end)

  it("生命 61%、60%、30%、29% 分别显示绿、黄、黄、红，低血红色轻微呼吸且高血不呼吸", function()
    local fx = make_env(1920, 1080)
    local rt = ClientInit.Init({ env = fx.env })
    local view = rt.views.hud
    local fill = fx.byName.bar_selfHealthFill
    local green = UiStyle.STYLE.HUD_SELF_HEALTH_GREEN_COLOR
    local yellow = UiStyle.STYLE.HUD_SELF_HEALTH_YELLOW_COLOR
    local red = UiStyle.STYLE.HUD_SELF_HEALTH_RED_COLOR
    local depth = UiStyle.HUD_SELF_HEALTH_BREATH_DEPTH

    local function assert_fill_color(health, expected, tag)
      view:UpdateHud(full_stats({ health = health, maxHealth = 100 }), 3, 10.0)
      local color = fill.Color
      assert.is_not_nil(color, tag .. " 缺少填充颜色")
      assert.are.equal(expected.r, color.r, tag .. " 红色通道")
      assert.are.equal(expected.g, color.g, tag .. " 绿色通道")
      assert.are.equal(expected.b, color.b, tag .. " 蓝色通道")
      assert.are.equal(expected.a, color.a, tag .. " 透明度")
    end

    assert_fill_color(61, green, "61% 须为绿色")
    view:Step(10.5, 0.5)
    assert.is_near(1.0, fill.Opacity, 0.01, "高血绿色不得呼吸闪烁")

    assert_fill_color(60, yellow, "60% 须为黄色")
    view:Step(10.5, 0.5)
    assert.is_near(1.0, fill.Opacity, 0.01, "60% 黄色不得呼吸闪烁")

    assert_fill_color(30, yellow, "30% 须为黄色")
    view:Step(10.5, 0.5)
    assert.is_near(1.0, fill.Opacity, 0.01, "30% 黄色不得呼吸闪烁")

    assert_fill_color(29, red, "29% 须为红色")
    local baseOpacity = fill.Opacity
    assert.is_near(1.0, baseOpacity, 0.01, "低血进入时呼吸由满不透明开始")
    view:Step(10.5, 0.5)
    local trough = fill.Opacity
    assert.is_true(trough <= 1.0 - depth + 0.02, "低血红色须出现轻微呼吸变暗")
    assert.is_true(trough >= 1.0 - depth - 0.02, "低血呼吸须轻微，不得闪成透明")
    view:Step(11.0, 0.5)
    assert.is_near(1.0, fill.Opacity, 0.02, "低血呼吸须回到满不透明")
    assert.are.equal(red.r, fill.Color.r, "呼吸期间填充颜色保持红色")
  end)

  it("扣血保留白色残影并在短暂停留后追赶，回血立即同步", function()
    local fx = make_env(1920, 1080)
    local rt = ClientInit.Init({ env = fx.env })
    local view = rt.views.hud
    local fill = fx.byName.bar_selfHealthFill
    local ghost = fx.byName.bar_selfHealthGhost

    view:UpdateHud(full_stats({ health = 100, maxHealth = 100 }), 3, 10.0)
    assert.are.equal(100, fill.Percent)
    assert.are.equal(100, ghost.Percent)

    view:UpdateHud(full_stats({ health = 60, maxHealth = 100 }), 3, 10.1)
    assert.are.equal(60, fill.Percent)
    assert.is_true(ghost.Percent >= 99.9, "扣血瞬间白色残影须保留旧生命段")
    assert.is_true(ghost.Color.r >= 230 and ghost.Color.g >= 230 and ghost.Color.b >= 230,
      "扣血残影须为白色")
    assert.is_true(ghost.LocalZOrder < fill.LocalZOrder, "白色残影须位于实血填充下方")

    view:Step(10.2, 0.1)
    assert.is_true(ghost.Percent >= 99.9, "短暂停留内残影不得立即追赶")
    view:Step(10.5, 0.3)
    assert.is_true(ghost.Percent < 100 and ghost.Percent > 60, "停留结束后残影须平滑追赶")
    view:Step(12.0, 1.5)
    assert.is_near(60, ghost.Percent, 0.2, "残影最终须追平当前生命")

    view:UpdateHud(full_stats({ health = 80, maxHealth = 100 }), 3, 12.1)
    assert.are.equal(80, fill.Percent)
    assert.is_near(80, ghost.Percent, 0.2, "回血须立即同步残影，不保留多余白色")
  end)

  it("普通拾取使 1/2 恢复到 2/2 显示修刀反馈并保留至重排后，不触发新刀加入动画", function()
    local fx = make_env(1920, 1080)
    local rt = ClientInit.Init({ env = fx.env })
    local view = rt.views.hud
    local blades = fx.byName.label_selfHealthBlades
    local feedback = fx.byName.label_bladeFeedback
    local joinFx = fx.byName.img_bladeJoinFx
    assert.is_not_nil(feedback, "缺少刀数变化反馈文本")
    assert.is_not_nil(joinFx, "缺少新刀加入动画节点")

    view:UpdateHud(full_stats({ bladeCount = 2, aliveBladeCount = 1, blades = { 60, 0 } }), nil, 10.0)
    assert.are.equal("刀数 1/2", blades.Text)
    assert.is_false(feedback.Visible)
    assert.is_false(joinFx.Visible)

    view:UpdateHud(full_stats({ bladeCount = 2, aliveBladeCount = 2, blades = { 60, 60 } }), nil, 10.1)
    assert.are.equal("刀数 2/2", blades.Text)
    assert.is_true(feedback.Visible, "普通拾取修刀须显示修刀反馈")
    assert.are.equal("修刀", feedback.Text)
    assert.is_true(feedback.Opacity > 0.9)
    assert.is_false(joinFx.Visible, "普通修刀不得播放新刀加入动画")

    fx.reset_create_count()
    fx.reset_find_count()
    view:ApplyLayout(1922, 1080)
    assert.are.equal(0, fx.get_create_count(), "重排不得新建节点")
    assert.are.equal(0, fx.get_find_count(), "重排不得查找节点")
    assert.is_true(feedback.Visible, "重排须保留当前修刀反馈")
    assert.are.equal("修刀", feedback.Text)
    assert.is_true(feedback.Opacity > 0.5)

    local half = UiStyle.HUD_SELF_HEALTH_FEEDBACK_SEC * 0.5
    view:Step(10.1 + half, half)
    assert.is_true(feedback.Visible, "修刀反馈在持续时间内须保持可见")
    view:Step(10.1 + UiStyle.HUD_SELF_HEALTH_FEEDBACK_SEC + 0.05, half + 0.05)
    assert.is_false(feedback.Visible, "修刀反馈到期后须隐藏")
  end)

  it("刀数上限强化使 2/2 变为 3/3 放大刀数并播放新刀加入动画，重排保留动画状态", function()
    local fx = make_env(1920, 1080)
    local rt = ClientInit.Init({ env = fx.env })
    local view = rt.views.hud
    local blades = fx.byName.label_selfHealthBlades
    local feedback = fx.byName.label_bladeFeedback
    local joinFx = fx.byName.img_bladeJoinFx

    view:UpdateHud(full_stats(), 3, 10.0)
    local baseFont = blades.FontSize
    assert.is_false(feedback.Visible)
    assert.is_false(joinFx.Visible)

    view:UpdateHud(full_stats({ bladeCount = 3, aliveBladeCount = 3, blades = { 60, 60, 60 } }), nil, 10.1)
    assert.are.equal("刀数 3/3", blades.Text)
    assert.is_true(feedback.Visible, "刀数上限强化须显示新刀加入反馈")
    assert.is_true(feedback.Text:find("新刀", 1, true) ~= nil, "新刀反馈须明确提示新刀加入")
    assert.is_true(blades.FontSize > baseFont, "刀数变化须放大显示")
    assert.is_true(joinFx.Visible, "新刀加入须显示动画节点")
    assert.is_true(joinFx.Opacity > 0.2)

    fx.reset_create_count()
    fx.reset_find_count()
    view:ApplyLayout(1922, 1080)
    assert.are.equal(0, fx.get_create_count(), "重排不得新建节点")
    assert.are.equal(0, fx.get_find_count(), "重排不得查找节点")
    assert.is_true(feedback.Visible, "重排须保留新刀反馈文本")
    assert.is_true(feedback.Text:find("新刀", 1, true) ~= nil)
    assert.is_true(joinFx.Visible, "重排须保留新刀加入动画")
    assert.is_true(joinFx.Opacity > 0.2)
    local pulseFontAfterLayout = blades.FontSize

    local newFxDur = UiStyle.HUD_SELF_HEALTH_NEW_BLADE_FX_SEC
    view:Step(10.1 + newFxDur + 0.05, newFxDur + 0.05)
    assert.is_false(joinFx.Visible, "新刀加入动画到期后须隐藏")
    assert.is_true(blades.FontSize < pulseFontAfterLayout, "放大刀数须随动画回落")
    assert.is_true(feedback.Visible, "新刀反馈文本持续时间长于加入动画")
    view:Step(10.1 + UiStyle.HUD_SELF_HEALTH_FEEDBACK_SEC + 0.05, UiStyle.HUD_SELF_HEALTH_FEEDBACK_SEC + 0.05)
    assert.is_false(feedback.Visible, "新刀反馈文本到期后须隐藏")
  end)

  it("六种画幅重排保留当前新刀反馈与动画，且不新建或查找节点", function()
    local fx = make_env(1920, 1080)
    local rt = ClientInit.Init({ env = fx.env })
    local view = rt.views.hud
    local feedback = fx.byName.label_bladeFeedback
    local joinFx = fx.byName.img_bladeJoinFx
    local blades = fx.byName.label_selfHealthBlades

    view:UpdateHud(full_stats(), 3, 10.0)
    view:UpdateHud(full_stats({ bladeCount = 3, aliveBladeCount = 3, blades = { 60, 60, 60 } }), nil, 10.1)
    local feedbackText = feedback.Text
    fx.reset_create_count()
    fx.reset_find_count()
    for _, aspect in ipairs(ASPECTS) do
      local tag, sw, sh = aspect[1], aspect[2], aspect[3]
      view:ApplyLayout(sw, sh)
      assert.are.equal(sw, view.layout.sw, tag .. " 重排后布局宽度")
      assert.are.equal(0, fx.get_create_count(), tag .. " 重排不得新建节点")
      assert.are.equal(0, fx.get_find_count(), tag .. " 重排不得查找节点")
      assert.is_true(feedback.Visible, tag .. " 重排后须保留当前反馈可见")
      assert.are.equal(feedbackText, feedback.Text, tag .. " 重排后须保留当前反馈文本")
      assert.is_true(joinFx.Visible, tag .. " 重排后须保留新刀加入动画")
      assert.is_true(joinFx.Opacity > 0.2, tag .. " 重排后须保留动画透明度")
      assert.is_true(blades.FontSize > 0, tag .. " 重排后刀数字号须有效")
    end
  end)

  it("Runtime 与 FakeHost 经 Protocol 和 Bootstrap 驱动受击、回血、拼刀、拾取、重铸和复活并同步真实 HUD", function()
    local host = FakeHost.new({ start_time = 500.0, seed = 71 })
    local rt = Runtime.new(host.ports, { targetPopulation = 0, maxBots = 0 })
    rt:on_player_join("p1", "Alpha")
    rt:on_player_join("p2", "Beta")
    CombatTestHelpers.wait_immunity_end(host, rt, { "p1", "p2" })

    local fx = make_env(1920, 1080)
    local rtClient = ClientInit.Init({ env = fx.env })
    local view = rtClient.views.hud
    local byName = fx.byName
    local fill = byName.bar_selfHealthFill
    local ghost = byName.bar_selfHealthGhost
    local value = byName.label_selfHealthValue
    local blades = byName.label_selfHealthBlades
    local kills = byName.label_selfHealthKills
    local feedback = byName.label_bladeFeedback
    local joinFx = byName.img_bladeJoinFx

    local _, repairDrop = CombatTestHelpers.spawn_ice_drop(host, rt, {
      rewardKind = "upgrade",
      rewardId = "blade_speed",
      gmUserId = "p2",
    })
    local _, expandDrop = CombatTestHelpers.spawn_ice_drop(host, rt, {
      rewardKind = "upgrade",
      rewardId = "blade_count",
      gmUserId = "p2",
    })
    CombatTestHelpers.park_other_players(host, rt, { p1 = true, p2 = true })

    local fxMark = #host:get_fx_batches() + 1
    local pInit = sync_client_from_host(host, fx, "p1", fxMark)
    assert.are.equal(string.format("%d/%d", pInit.health, pInit.maxHealth), value.Text)
    assert.are.equal(string.format("刀数 %d/%d", pInit.aliveBladeCount, pInit.bladeCount), blades.Text)

    local maxHp = pInit.maxHealth
    local hurtHp = math.max(10, maxHp - 300)
    assert.are.equal(0, (maxHp - hurtHp) % 10, "受击差值须满足真实拼刀 10 点步进")
    CombatTestHelpers.damage_player_to(host, rt, "p1", hurtHp)
    local pHurt
    pHurt, fxMark = sync_client_from_host(host, fx, "p1", fxMark)
    assert.are.equal(hurtHp, pHurt.health)
    assert.are.equal(string.format("%d/%d", hurtHp, maxHp), value.Text)
    assert.is_near((hurtHp / maxHp) * 100, fill.Percent, 0.2, "受击后横向血条须同步当前生命")
    assert.are.equal(UiStyle.STYLE.HUD_SELF_HEALTH_YELLOW_COLOR.r, fill.Color.r, "40% 生命须显示黄色")
    assert.is_true(ghost.Percent >= 99.9, "受击后白色残影须保留旧生命段")
    assert.is_near(fill.Percent, byName.bar_hp.Percent, 0.2, "旧环形血条契约须同步保留")

    CombatTestHelpers.gm_give_item(rt, "p1", Config.HELD_ITEM.POTION)
    local potionRes = rt:on_intent("p1", { kind = Config.INTENT_KIND.USE_HELD_ITEM })
    assert.is_true(potionRes.used, "恢复药须成功使用")
    host:tick_frames(rt, 1, DT)
    local pHealed
    pHealed, fxMark = sync_client_from_host(host, fx, "p1", fxMark)
    assert.are.equal(maxHp, pHealed.health)
    assert.are.equal(string.format("%d/%d", maxHp, maxHp), value.Text)
    assert.is_near(100, fill.Percent, 0.2, "回血后横向血条须立即回满")
    assert.are.equal(UiStyle.STYLE.HUD_SELF_HEALTH_GREEN_COLOR.r, fill.Color.r, "回满生命须显示绿色")
    assert.is_near(100, ghost.Percent, 0.2, "回血后白色残影须立即同步")
    assert.is_near(100, byName.bar_hp.Percent, 0.2, "旧环形血条回血契约须保留")

    view:Step(host.ports.clock.now(), 10.0)
    CombatTestHelpers.gm_upgrade(rt, "p2", "lv", 5)
    CombatTestHelpers.gm_upgrade(rt, "p2", "cnt", 4)
    drive_clash_until(host, rt, "p1", "p2", function(snap)
      return snap.aliveBladeCount == 0
    end, "real clash breaks all blades")
    local pAllBroken
    pAllBroken, fxMark = sync_client_from_host(host, fx, "p1", fxMark)
    assert.are.equal(0, pAllBroken.aliveBladeCount)
    assert.are.equal("刀数 0/2", blades.Text)
    assert.is_true(byName.panel_reforge.Visible, "全碎须保留重铸倒计时面板")
    assert.is_not_nil(string.match(byName.label_reforge.Text, "^%d+%.%d+s$"), "重铸倒计时文本须保留")
    assert.is_false(byName.label_bladeAlive.Visible, "重铸期间旧环刀数文本须隐藏")

    CombatTestHelpers.park_other_players(host, rt, { p1 = true, p2 = true })
    host:set_player_position("p1", repairDrop.x, repairDrop.y, repairDrop.z)
    host:tick_frames(rt, 2, DT)
    local pRepair
    pRepair, fxMark = sync_client_from_host(host, fx, "p1", fxMark)
    assert.are.equal(1, pRepair.aliveBladeCount, "拾取普通强化须修复一把刀")
    assert.are.equal("刀数 1/2", blades.Text)
    assert.is_false(byName.panel_reforge.Visible, "拾取修刀须取消重铸倒计时")
    assert.is_true(feedback.Visible, "普通拾取修刀须显示修刀反馈")
    assert.are.equal("修刀", feedback.Text)
    assert.is_true(byName.label_bladeAlive.Visible, "取消重铸后旧环刀数文本须恢复")

    local baseFontBeforeExpand = blades.FontSize
    host:set_player_position("p1", expandDrop.x, expandDrop.y, expandDrop.z)
    host:tick_frames(rt, 2, DT)
    local pExpand
    pExpand, fxMark = sync_client_from_host(host, fx, "p1", fxMark)
    assert.are.equal(3, pExpand.bladeCount, "拾取刀数上限强化须新增刀位")
    assert.are.equal(string.format("刀数 %d/%d", pExpand.aliveBladeCount, pExpand.bladeCount), blades.Text)
    assert.is_true(feedback.Visible, "刀数上限强化须显示新刀反馈")
    assert.is_true(feedback.Text:find("新刀", 1, true) ~= nil)
    assert.is_true(joinFx.Visible, "刀数上限强化须播放新刀加入动画")
    assert.is_true(blades.FontSize > baseFontBeforeExpand, "新刀加入须放大刀数变化")

    view:Step(host.ports.clock.now(), 10.0)
    CombatTestHelpers.gm_break_all_blades(rt, "p1")
    host:tick_frames(rt, 1, DT)
    local pReforge
    pReforge, fxMark = sync_client_from_host(host, fx, "p1", fxMark)
    assert.are.equal(0, pReforge.aliveBladeCount)
    assert.are.equal("刀数 0/3", blades.Text)
    assert.is_true(byName.panel_reforge.Visible, "全碎重铸倒计时须显示")
    assert.is_not_nil(string.match(byName.label_reforge.Text, "^%d+%.%d+s$"), "重铸倒计时文本须保留")

    CombatTestHelpers.reforge_to_single_blade(host, rt, "p1", DT)
    local pReforged
    pReforged, fxMark = sync_client_from_host(host, fx, "p1", fxMark)
    assert.are.equal(1, pReforged.aliveBladeCount, "重铸完成须交付一把完好刀")
    assert.are.equal("刀数 1/3", blades.Text)
    assert.is_false(byName.panel_reforge.Visible, "重铸完成后须隐藏倒计时")
    assert.is_true(byName.label_bladeAlive.Visible, "重铸完成后旧环刀数文本须恢复")

    view:Step(host.ports.clock.now(), 10.0)
    CombatTestHelpers.gm_kill_self(rt, "p1")
    host:tick_frames(rt, 2, DT)
    local pDead
    pDead, fxMark = sync_client_from_host(host, fx, "p1", fxMark)
    assert.are.equal(Config.PLAYER_STATE.DEAD, pDead.state)
    assert.are.equal("刀数 0/3", blades.Text)
    assert.are.equal(string.format("0/%d", maxHp), value.Text)
    assert.is_near(0, fill.Percent, 0.2, "阵亡后横向血条须清零")
    assert.are.equal(UiStyle.STYLE.HUD_SELF_HEALTH_RED_COLOR.r, fill.Color.r, "阵亡空血须显示红色")
    assert.is_false(byName.panel_reforge.Visible, "阵亡后不得显示重铸倒计时")

    local okRes = CombatTestHelpers.purchase_respawn(rt, "p1", Config.GOODS_ID.COIN_RESPAWN, 1, "tx_self_health_238")
    assert.is_true(okRes.ok, "付费复活须成功")
    host:tick_frames(rt, 1, DT)
    local pBack
    pBack = sync_client_from_host(host, fx, "p1", fxMark)
    assert.are.equal(Config.PLAYER_STATE.ALIVE, pBack.state)
    assert.are.equal(string.format("%d/%d", pBack.health, pBack.maxHealth), value.Text)
    assert.is_near(100, fill.Percent, 0.2, "复活后横向血条须回满")
    assert.are.equal(UiStyle.STYLE.HUD_SELF_HEALTH_GREEN_COLOR.r, fill.Color.r, "复活满血须显示绿色")
    assert.are.equal(string.format("刀数 %d/%d", pBack.aliveBladeCount, pBack.bladeCount), blades.Text)
    assert.is_false(feedback.Visible, "复活不得误触发修刀或新刀反馈")
    assert.are.equal(string.format("击杀 %d", pBack.killCount or 0), kills.Text)

    rt:on_close()
  end)
end)
