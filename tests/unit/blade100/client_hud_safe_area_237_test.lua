local UiKit = require("client.ui_kit.api")
local UiLayout = UiKit.UiLayout
local UiStyle = UiKit.UiStyle
local Config = require("common.kernel.api").Config
local ClientInit = require("client.app.api").Bootstrap
local Runtime = require("server.app.api").Runtime
local FakeHost = require("tests.support.fake_host")
local CombatTestHelpers = require("tests.support.combat_test_helpers")
local RelayoutEnv = require("tests.support.relayout_test_env")
local compute_screen_rect = RelayoutEnv.compute_screen_rect

local EPS = 1e-4

local PRESETS = {
  { sw = 1920, sh = 1441, label = "4:3 实机 1920x1441" },
  { sw = 1920, sh = 1199, label = "16:10 实机 1920x1199" },
  { sw = 1922, sh = 1080, label = "16:9 实机 1922x1080" },
  { sw = 2280, sh = 1080, label = "19:9 实机 2280x1080" },
  { sw = 2402, sh = 1080, label = "20:9 实机 2402x1080" },
  { sw = 1440, sh = 1080, label = "4:3 参考 1440x1080" },
  { sw = 1024, sh = 768, label = "4:3 参考 1024x768" },
  { sw = 1728, sh = 1080, label = "16:10 参考 1728x1080" },
  { sw = 1280, sh = 800, label = "16:10 参考 1280x800" },
  { sw = 1920, sh = 1080, label = "16:9 参考 1920x1080" },
  { sw = 1280, sh = 720, label = "16:9 参考 1280x720" },
  { sw = 2340, sh = 1080, label = "19.5:9 参考 2340x1080" },
  { sw = 2400, sh = 1080, label = "20:9 参考 2400x1080" },
  { sw = 2134, sh = 960, label = "自由 20:9 低像素 2134x960" },
  { sw = 1680, sh = 1050, label = "自由 16:10 1680x1050" },
}

local function center_rect(cx, cy, w, h)
  return { x1 = cx - w * 0.5, y1 = cy - h * 0.5, x2 = cx + w * 0.5, y2 = cy + h * 0.5, w = w, h = h }
end

local function overlap_area(a, b)
  local ox = math.min(a.x2, b.x2) - math.max(a.x1, b.x1)
  local oy = math.min(a.y2, b.y2) - math.max(a.y1, b.y1)
  if ox <= 1e-3 or oy <= 1e-3 then
    return 0
  end
  return ox * oy
end

local function assert_inside(inner, outer, label)
  label = label or "rect"
  assert.is_true(inner.x1 >= outer.x1 - EPS, label .. " 左界越界")
  assert.is_true(inner.x2 <= outer.x2 + EPS, label .. " 右界越界")
  assert.is_true(inner.y1 >= outer.y1 - EPS, label .. " 下界越界")
  assert.is_true(inner.y2 <= outer.y2 + EPS, label .. " 上界越界")
end

local function assert_disjoint(a, b, label)
  assert.are.equal(0.0, overlap_area(a, b), label .. " 发生重叠")
end

local function assert_point_in_rect(px, py, rect, label)
  assert.is_true(px >= rect.x1 - EPS and px <= rect.x2 + EPS, label .. " 点不在矩形 X 内")
  assert.is_true(py >= rect.y1 - EPS and py <= rect.y2 + EPS, label .. " 点不在矩形 Y 内")
end

describe("issue-237 HUD 原生控件局部避让与右下操作预留几何", function()
  it("左右两块局部原生包络覆盖图标与图标间隙且左右对称，不占满全高侧栏", function()
    for _, item in ipairs(PRESETS) do
      local l = UiLayout.Compute(item.sw, item.sh)
      local cs = math.min(item.sh / 1080, item.sw / 1920, 1.0)
      local z = l.zones
      assert.is_table(z.topLeftSys, item.label .. " topLeftSys")
      assert.is_table(z.topRightSys, item.label .. " topRightSys")
      assert.is_near(z.topLeftSys.x2, item.sw - z.topRightSys.x1, EPS, item.label .. " 局部原生包络左右对称")
      local refLeft = { x1 = 0, y1 = item.sh - 428 * cs, x2 = 147 * cs, y2 = item.sh - 62 * cs }
      local refRight = { x1 = item.sw - 163 * cs, y1 = item.sh - 586 * cs, x2 = item.sw - 27 * cs, y2 = item.sh - 62 * cs }
      assert_inside(refLeft, z.topLeftSys, item.label .. " 左侧原生整框")
      assert_inside(refRight, z.topRightSys, item.label .. " 右侧原生整框")
      for _, gapY in ipairs({ 170, 250 }) do
        assert_point_in_rect(80 * cs, item.sh - gapY * cs, z.topLeftSys, item.label .. " 左原生图标间隙")
      end
      for _, gapY in ipairs({ 128, 205, 282 }) do
        assert_point_in_rect(item.sw - 110 * cs, item.sh - gapY * cs, z.topRightSys, item.label .. " 右原生图标间隙")
      end
      assert.is_true(z.topLeftSys.y1 > item.sh * 0.4, item.label .. " 左上原生包络不应拉通全高")
      assert.is_true(z.topRightSys.y1 > item.sh * 0.4, item.label .. " 右上原生包络不应拉通全高")
      assert_disjoint(z.topLeftSys, z.topRightSys, item.label .. " 左右原生包络互不重叠")
      assert_disjoint(z.topLeftSys, z.centerClear, item.label .. " 左上原生包络避开中央净空")
      assert_disjoint(z.topRightSys, z.centerClear, item.label .. " 右上原生包络避开中央净空")
    end
  end)

  it("右下道具槽与两枚圆形圆钮预留区避开摇杆、跳跃、滚动、前扑、局部原生栏与中央净空", function()
    for _, item in ipairs(PRESETS) do
      local l = UiLayout.Compute(item.sw, item.sh)
      local z = l.zones
      local h = l.hud
      local screen = { x1 = 0, y1 = 0, x2 = item.sw, y2 = item.sh }
      assert.is_table(h.skills, item.label .. " hud.skills 公开几何接口")
      assert.is_table(h.skills.attack, item.label .. " skills.attack")
      assert.is_table(h.skills.defense, item.label .. " skills.defense")
      local atk = h.skills.attack
      local def = h.skills.defense
      for name, slot in pairs({ attack = atk, defense = def }) do
        assert.is_true(slot.size.w >= 56 - EPS and slot.size.h >= 56 - EPS, item.label .. " " .. name .. " 槽位直径过小")
        assert.is_near(slot.size.w, slot.diameter, EPS, item.label .. " " .. name .. " 圆形直径一致")
        assert.is_near(slot.size.h, slot.diameter, EPS, item.label .. " " .. name .. " 圆形高度一致")
      end
      assert.is_true(atk.center.x > def.center.x, item.label .. " 攻击(Q)圆钮在防御(R)右侧")
      local useRect = center_rect(h.useItemCenter.x, h.useItemCenter.y, h.useItemSize.w, h.useItemSize.h)
      local atkRect = center_rect(atk.center.x, atk.center.y, atk.size.w, atk.size.h)
      local defRect = center_rect(def.center.x, def.center.y, def.size.w, def.size.h)
      assert.is_true(h.useItemSize.w >= 80 - EPS and h.useItemSize.h >= 80 - EPS, item.label .. " 道具槽 >= 80x80")
      local nativeBlockers = {
        topLeftSys = z.topLeftSys,
        topRightSys = z.topRightSys,
        centerClear = z.centerClear,
        joystick = z.joystick,
        jumpZone = z.jump,
      }
      for name, rect in pairs({ useItem = useRect, skillAttack = atkRect, skillDefense = defRect }) do
        assert_inside(rect, screen, item.label .. " " .. name)
        for bName, bRect in pairs(nativeBlockers) do
          assert_disjoint(rect, bRect, item.label .. " " .. name .. " 与 " .. bName)
        end
      end
      assert_disjoint(atkRect, defRect, item.label .. " 两技能预留圆槽互不重叠")
      assert_disjoint(useRect, atkRect, item.label .. " 道具与攻击技能预留不重叠")
      assert_disjoint(useRect, defRect, item.label .. " 道具与防御技能预留不重叠")
      assert.is_table(z.rushCore, item.label .. " zones.rushCore 前扑核心圆")
      local rushSize = z.rushCore.radius * 2
      local rushRect = center_rect(z.rushCore.cx, z.rushCore.cy, z.rushCore.w or rushSize, z.rushCore.h or rushSize)
      assert_inside(rushRect, z.jump, item.label .. " 前扑核心包在右下动作包络内")
      local hudRects = {
        miniBoard = center_rect(h.miniBoardCenter.x, h.miniBoardCenter.y, h.miniBoardSize.w, h.miniBoardSize.h),
        statsToggle = center_rect(h.statsToggleCenter.x, h.statsToggleCenter.y, h.statsToggleSize.w, h.statsToggleSize.h),
        statsPanel = center_rect(h.statsPanelCenter.x, h.statsPanelCenter.y, h.statsPanelSize.w, h.statsPanelSize.h),
        fxBanner = center_rect(h.fxBannerCenter.x, h.fxBannerCenter.y, h.fxBannerSize.w, h.fxBannerSize.h),
        useItem = useRect,
        skillAttack = atkRect,
        skillDefense = defRect,
      }
      for aName, aRect in pairs(hudRects) do
        assert_inside(aRect, screen, item.label .. " " .. aName)
        assert_disjoint(aRect, z.topLeftSys, aName .. " vs 左上原生局部区")
        assert_disjoint(aRect, z.topRightSys, aName .. " vs 右上原生局部区")
        for bName, bRect in pairs(hudRects) do
          if aName ~= bName then
            assert_disjoint(aRect, bRect, item.label .. " HUD " .. aName .. " vs " .. bName)
          end
        end
      end
      local reserve = h.skills.reserveArea
      assert.is_table(reserve, item.label .. " skills.reserveArea")
      assert_inside(atkRect, reserve, item.label .. " reserveArea 包含攻击预留")
      assert_inside(defRect, reserve, item.label .. " reserveArea 包含防御预留")
      assert_disjoint(reserve, z.topRightSys, item.label .. " 技能预留区避开右上原生局部区")
      assert_disjoint(reserve, z.centerClear, item.label .. " 技能预留区避开中央净空")
    end
  end)
end)

local function is_effectively_visible(node, rootNode)
  local cur = node
  while cur ~= nil do
    if cur.Visible == false then
      return false
    end
    if cur == rootNode then
      return true
    end
    cur = cur.Parent
  end
  return true
end

local function assert_native_hit_zones_clear(fx, sw, sh, label)
  local cs = math.min(sh / 1080, sw / 1920, 1.0)
  local probes = {
    { x = 78 * cs, y = sh - 95 * cs, tag = "左返回/相机中心" },
    { x = 78 * cs, y = sh - 170 * cs, tag = "左图标间隙一" },
    { x = 78 * cs, y = sh - 285 * cs, tag = "左购物车中心" },
    { x = sw - 85 * cs, y = sh - 90 * cs, tag = "右警报中心" },
    { x = sw - 85 * cs, y = sh - 165 * cs, tag = "右图标间隙一" },
    { x = sw - 85 * cs, y = sh - 242 * cs, tag = "右语音中心" },
    { x = sw - 85 * cs, y = sh - 320 * cs, tag = "右聊天/表情区域" },
  }
  for _, probe in ipairs(probes) do
    for _, node in ipairs(fx.created) do
      if node.TouchEnabled and not node.removed and is_effectively_visible(node, fx.rootNode) then
        local r = compute_screen_rect(node, fx.rootNode)
        local inside = probe.x > r.x1 + EPS and probe.x < r.x2 - EPS
          and probe.y > r.y1 + EPS and probe.y < r.y2 - EPS
        assert.is_false(inside, string.format("%s 原生热区[%s]被可触摸控件 %s 覆盖", label, probe.tag, tostring(node.Name)))
      end
    end
  end
end

local function make_runtime_session(sw, sh)
  local host = FakeHost.new({ start_time = 100.0, seed = 237 })
  local serverRt = Runtime.new(host.ports, { targetPopulation = 0, maxBots = 0 })
  serverRt:on_player_join("p1", "Hero")
  serverRt:on_player_join("p2", "Ace")
  serverRt:on_player_join("p3", "Blade")
  CombatTestHelpers.skip_tutorial(serverRt, "p1")
  CombatTestHelpers.skip_tutorial(serverRt, "p2")
  CombatTestHelpers.skip_tutorial(serverRt, "p3")
  CombatTestHelpers.wait_immunity_end(host, serverRt, { "p1", "p2", "p3" })
  CombatTestHelpers.grant_kill_streak(host, serverRt, "p2", 4)
  CombatTestHelpers.grant_kill_streak(host, serverRt, "p3", 2)
  CombatTestHelpers.grant_kill_streak(host, serverRt, "p1", 1)
  CombatTestHelpers.gm_upgrade(serverRt, "p1", "lv", 4)
  CombatTestHelpers.gm_upgrade(serverRt, "p1", "cnt", 2)
  CombatTestHelpers.gm_give_item(serverRt, "p1", Config.HELD_ITEM.SNOWBALL)
  host:tick_frames(serverRt, 210, Config.FIXED_DT)

  local fx = RelayoutEnv.make_relayout_env({ sw = sw, sh = sh, localUserId = "p1", syncCameraOnResize = true })
  local clientRt = ClientInit.start({ env = fx.env, isStudio = false })
  local cursor = 1
  local function pump()
    local msgs = host:get_ui_messages()
    for i = cursor, #msgs do
      local m = msgs[i]
      if type(m.payload) == "table" and (m.target == "all" or m.target == "p1") then
        fx.stateSignal:Fire(m.payload)
      end
    end
    cursor = #msgs + 1
    fx.set_time(host.ports.clock.now())
    fx.frameSignal:Fire()
  end
  pump()
  return {
    host = host,
    serverRt = serverRt,
    clientRt = clientRt,
    fx = fx,
    pump = pump,
  }
end

describe("issue-237 HUD 左榜右属性跨画幅保留与蓝白竞技样式", function()
  local activeSession = nil
  after_each(function()
    ClientInit.Destroy()
    if activeSession and activeSession.serverRt then
      activeSession.serverRt:on_close()
    end
    activeSession = nil
  end)

  it("真实榜单驱动左栏 Top3 与本人排名、右栏折叠属性，展开后跨画幅原地重排保留且热区避让原生控件", function()
    activeSession = make_runtime_session(1922, 1080)
    local fx = activeSession.fx
    local clientRt = activeSession.clientRt
    local hudView = clientRt.views.hud
    local byName = fx.byName

    assert.matches("#1 Ace", byName.label_miniRow_1.Text)
    assert.matches("#2 Blade", byName.label_miniRow_2.Text)
    assert.matches("#3 Hero", byName.label_miniRow_3.Text)
    assert.matches("我的排名 #3", byName.label_miniSelf.Text)

    assert.is_false(hudView:IsStatsExpanded())
    assert.is_false(byName.panel_statsGrid.Visible)
    assert.are.equal("属性面板 ▼", byName.btn_statsToggle_label.Text)
    assert_native_hit_zones_clear(fx, 1922, 1080, "初始收起态")
    byName.btn_statsToggle.OnClicked:Fire("p1")
    assert.is_true(hudView:IsStatsExpanded())
    assert.is_true(byName.panel_statsGrid.Visible)
    assert.are.equal("属性面板 ▲", byName.btn_statsToggle_label.Text)

    hudView:PushFxEvent({ type = "red_name_enter", userId = "p2", nickname = "Ace" }, "p1", 100.0)
    assert.is_true(byName.panel_fxBanner.Visible)

    local presets = {
      { 1920, 1441 }, { 1920, 1199 }, { 1922, 1080 },
      { 2280, 1080 }, { 2402, 1080 }, { 2134, 960 },
      { 1280, 720 }, { 1024, 768 },
    }
    local createBefore = fx.get_create_count()
    local findBefore = fx.get_find_count()
    for _, dim in ipairs(presets) do
      local sw, sh = dim[1], dim[2]
      fx.set_device_resolution(sw, sh)
      activeSession.pump()
      local l = UiLayout.Compute(sw, sh)
      local z = l.zones
      local nodesToCheck = {
        mini = byName.panel_miniBoard,
        toggle = byName.btn_statsToggle,
        stats = byName.panel_statsGrid,
        banner = byName.panel_fxBanner,
        useItem = byName.btn_useHeldItem,
      }
      local rects = {}
      for name, node in pairs(nodesToCheck) do
        local r = compute_screen_rect(node, fx.rootNode)
        rects[name] = r
        assert_inside(r, { x1 = 0, y1 = 0, x2 = sw, y2 = sh }, string.format("%dx%d %s", sw, sh, name))
        assert_disjoint(r, z.topLeftSys, string.format("%dx%d %s 避开左上原生区", sw, sh, name))
        assert_disjoint(r, z.topRightSys, string.format("%dx%d %s 避开右上原生区", sw, sh, name))
      end
      assert.is_true(rects.mini.x1 >= z.topLeftSys.x2 - EPS)
      assert.is_true(rects.mini.x2 <= z.centerClear.x1 + EPS)
      assert.is_true(rects.toggle.x1 >= z.centerClear.x2 - EPS and rects.toggle.x2 <= z.topRightSys.x1 + EPS)
      assert.is_true(rects.stats.x1 >= z.centerClear.x2 - EPS and rects.stats.x2 <= z.topRightSys.x1 + EPS)
      assert.is_near(rects.banner.cx, sw * 0.5, 0.5)
      assert.is_true(rects.mini.x2 <= rects.banner.x1 + EPS and rects.banner.x2 <= rects.stats.x1 + EPS)
      assert.is_near(rects.banner.y1, math.max(rects.banner.y1, z.centerClear.y2), 1.0)

      assert.is_true(hudView:IsStatsExpanded(), sw .. "x" .. sh .. " 跨画幅保留属性展开态")
      assert.is_true(byName.panel_statsGrid.Visible)
      assert.are.equal("属性面板 ▲", byName.btn_statsToggle_label.Text)
      assert_native_hit_zones_clear(fx, sw, sh, sw .. "x" .. sh)
    end
    assert.are.equal(createBefore, fx.get_create_count(), "原地重排零新建节点")
    assert.are.equal(findBefore, fx.get_find_count(), "原地重排零 FindFirstChild")

    byName.btn_statsToggle.OnClicked:Fire("p1")
    assert.is_false(hudView:IsStatsExpanded())
    fx.set_device_resolution(1920, 1441)
    activeSession.pump()
    assert.is_false(hudView:IsStatsExpanded(), "收起态同样跨画幅保留")
    assert.is_false(byName.panel_statsGrid.Visible)
    assert_native_hit_zones_clear(fx, 1920, 1441, "切回收起态")
  end)

  it("榜单入口、属性面板与顶部播报应用蓝白竞技配色、文字深描边与按压缩放反馈", function()
    activeSession = make_runtime_session(1920, 1080)
    local fx = activeSession.fx
    local byName = fx.byName
    local hudView = activeSession.clientRt.views.hud

    assert.is_near(UiStyle.STYLE.ICE_DEEP_BG_COLOR.r, byName.btn_openBoards.Color.r, 1e-6, "迷你榜底板深海蓝")
    assert.is_near(UiStyle.STYLE.ICE_DEEP_BG_COLOR.b, byName.btn_openBoards.Color.b, 1e-6)
    assert.is_near(UiStyle.STYLE.ICE_CYAN_BORDER_COLOR.g, byName.panel_miniBoard.Color.g, 1e-6, "迷你榜亮边")
    assert.is_near(UiStyle.STYLE.ICE_DEEP_BG_COLOR.r, byName.btn_statsToggle.Color.r, 1e-6)
    assert.is_near(UiStyle.STYLE.ICE_DEEP_BG_COLOR.r, byName.panel_statsGrid.Color.r, 1e-6)

    for _, label in ipairs({
      byName.label_miniTitle, byName.label_miniRow_1, byName.label_miniSelf,
      byName.btn_statsToggle_label, byName.label_fxBanner,
    }) do
      assert.is_true(label.OutlineEnabled == true, tostring(label.Name) .. " 开启文字描边")
      assert.is_not_nil(label.OutlineColor)
      assert.is_true(label.OutlineColor.r < 40 and label.OutlineColor.b < 80, "描边为深海军蓝")
    end
    hudView:PushFxEvent({ type = "red_name_enter", userId = "p2", nickname = "Ace" }, "p1", 100.0)
    assert.is_true(byName.label_fxBanner.TextColor.r > 230 and byName.label_fxBanner.TextColor.b > 240)

    local function assert_press_scale(btn, tag)
      local normalR, normalG, normalB = btn.Color.r, btn.Color.g, btn.Color.b
      btn.OnTouchBegan:Fire("p1")
      assert.is_true(btn.Scale ~= nil and btn.Scale.x < 1.0 and btn.Scale.y < 1.0, tag .. " 按下缩放反馈")
      assert.is_false(math.abs(btn.Color.r - normalR) < 1 and math.abs(btn.Color.g - normalG) < 1 and math.abs(btn.Color.b - normalB) < 1)
      btn.OnTouchEnded:Fire("p1")
      assert.is_true(btn.Scale == nil or (btn.Scale.x == 1 and btn.Scale.y == 1), tag .. " 松手恢复缩放")
      assert.is_near(normalR, btn.Color.r, 1e-6)
      assert.is_near(normalG, btn.Color.g, 1e-6)
      assert.is_near(normalB, btn.Color.b, 1e-6)
    end
    assert_press_scale(byName.btn_statsToggle, "btn_statsToggle")
    assert_press_scale(byName.btn_openBoards, "btn_openBoards")
  end)

  it("右下道具触屏点击与 E 键均下发 USE_HELD_ITEM intent，跨画幅保留位置避让且圆钮预留接口带键位标识", function()
    activeSession = make_runtime_session(1922, 1080)
    local fx = activeSession.fx
    local byName = fx.byName

    assert.are.equal("冰雪球", byName.label_heldItem.Text)
    assert.is_false(byName.btn_useHeldItem.Disabled)
    local l0 = UiLayout.Compute(1922, 1080)
    assert.are.equal("Q", l0.hud.skills.attack.keyHint)
    assert.are.equal("R", l0.hud.skills.defense.keyHint)

    local function count_use_intents()
      local n = 0
      for _, payload in ipairs(fx.sentIntents) do
        if payload.kind == Config.INTENT_KIND.USE_HELD_ITEM then
          n = n + 1
        end
      end
      return n
    end

    local beforeTouch = count_use_intents()
    byName.btn_useHeldItem.OnClicked:Fire("p1")
    assert.are.equal(beforeTouch + 1, count_use_intents(), "触屏点击道具槽下发 USE_HELD_ITEM")

    local beforeKey = count_use_intents()
    local inputBegan = fx.env.game:GetService("UserInputService").InputBegan
    inputBegan:Fire({ KeyCode = fx.env.Enums.KeyCode.E }, false)
    assert.are.equal(beforeKey + 1, count_use_intents(), "按 E 键下发 USE_HELD_ITEM")
    inputBegan:Fire({ KeyCode = fx.env.Enums.KeyCode.E }, true)
    assert.are.equal(beforeKey + 1, count_use_intents(), "processed 输入不重复触发 E 键")

    for _, dim in ipairs({ { 1920, 1441 }, { 1920, 1199 }, { 2280, 1080 }, { 2402, 1080 }, { 1280, 720 } }) do
      local sw, sh = dim[1], dim[2]
      fx.set_device_resolution(sw, sh)
      activeSession.pump()
      local l = UiLayout.Compute(sw, sh)
      local useRect = compute_screen_rect(byName.btn_useHeldItem, fx.rootNode)
      local z = l.zones
      assert.is_true(useRect.w >= 80 - EPS and useRect.h >= 80 - EPS)
      assert_disjoint(useRect, z.jump, sw .. "x" .. sh .. " 道具槽避开右下动作包络")
      assert_disjoint(useRect, z.topRightSys, sw .. "x" .. sh .. " 道具槽避开右上原生局部区")
      assert_disjoint(useRect, l.hud.skills.reserveArea, sw .. "x" .. sh .. " 道具槽避开圆钮预留外框")
      assert.are.equal("Q", l.hud.skills.attack.keyHint)
      assert.are.equal("R", l.hud.skills.defense.keyHint)
      assert_inside(center_rect(
        l.hud.skills.attack.center.x, l.hud.skills.attack.center.y,
        l.hud.skills.attack.size.w, l.hud.skills.attack.size.h
      ), { x1 = 0, y1 = 0, x2 = sw, y2 = sh }, "攻击圆钮预留")
    end
  end)

  it("人屠榜与复活榜弹窗避开两侧局部原生区且不拦截原生点击，页签与范围跨画幅保留并采用蓝白主题", function()
    activeSession = make_runtime_session(1922, 1080)
    local fx = activeSession.fx
    local byName = fx.byName
    local hudView = activeSession.clientRt.views.hud
    local boardView = activeSession.clientRt.views.leaderboard
    byName.btn_statsToggle.OnClicked:Fire("p1")
    assert.is_true(hudView:IsStatsExpanded())
    byName.btn_openBoards.OnClicked:Fire("p1")
    assert.is_true(boardView:IsOpen())
    assert.is_true(byName.mask_leaderboards.Visible)
    assert.is_false(byName.panel_combatHud.Visible, "打开排行榜沿用 HUD 压制契约")
    byName.btn_tab_respawn.OnClicked:Fire("p1")
    assert.is_true(byName.bar_tabAccent_respawn.Visible)
    assert.is_false(byName.bar_tabAccent_kill.Visible)
    byName.btn_scope_global.OnClicked:Fire("p1")
    local globalHint = byName.label_scopeHint.Text
    assert.matches("全服历史排行", globalHint)
    assert.is_near(UiStyle.STYLE.ICE_DEEP_BG_COLOR.r, byName.panel_leaderboards.Color.r, 1e-6, "弹窗面板深海蓝")
    assert.is_near(UiStyle.STYLE.ICE_DEEP_BG_COLOR.b, byName.panel_leaderboards.Color.b, 1e-6)
    assert.is_true(byName.label_leaderboards_title.OutlineEnabled == true)
    assert.is_true(byName.label_rowName_1.OutlineEnabled == true)
    assert.is_true(byName.label_rowScore_1.OutlineEnabled == true)
    assert.is_near(UiStyle.STYLE.ICE_SNOW_TEXT_COLOR.r, byName.label_rowName_1.TextColor.r, 1e-6)
    assert.is_true(byName.row_boardBg_1.Color.r < 60, "列表行采用深色底")
    local function assert_press_scale(btn, tag)
      btn.OnTouchBegan:Fire("p1")
      assert.is_true(btn.Scale ~= nil and btn.Scale.x < 1.0, tag .. " 按下缩放反馈")
      btn.OnTouchEnded:Fire("p1")
      assert.is_true(btn.Scale == nil or btn.Scale.x == 1, tag .. " 松手恢复")
    end
    assert_press_scale(byName.btn_tab_respawn, "btn_tab_respawn")
    assert_press_scale(byName.btn_scope_global, "btn_scope_global")
    local scrim = byName.scrim_leaderboards
    assert.is_not_nil(scrim)
    assert.is_false(scrim.TouchEnabled, "排行榜半透明遮罩不吞触摸，点击穿透到原生控件")
    assert.is_false(scrim.SwallowTouchEnabled, "排行榜遮罩不吞掉指针事件")
    assert.is_false(byName.mask_leaderboards.TouchEnabled)
    local lastSw, lastSh = 1024, 768
    for _, dim in ipairs({
      { 1920, 1441 }, { 1920, 1199 }, { 1922, 1080 }, { 2280, 1080 },
      { 2402, 1080 }, { 2134, 960 }, { 1280, 720 }, { 1024, 768 },
    }) do
      local sw, sh = dim[1], dim[2]
      lastSw, lastSh = sw, sh
      fx.set_device_resolution(sw, sh)
      activeSession.pump()
      local l = UiLayout.Compute(sw, sh)
      local z = l.zones
      assert.is_true(boardView:IsOpen())
      assert.is_true(byName.bar_tabAccent_respawn.Visible, sw .. "x" .. sh .. " 保留复活榜页签")
      assert.is_false(byName.bar_tabAccent_kill.Visible)
      assert.are.equal(globalHint, byName.label_scopeHint.Text, sw .. "x" .. sh .. " 保留范围选择")
      local panelRect = compute_screen_rect(byName.panel_leaderboards, fx.rootNode)
      assert_inside(panelRect, { x1 = 0, y1 = 0, x2 = sw, y2 = sh })
      assert_disjoint(panelRect, z.topLeftSys, sw .. "x" .. sh .. " 弹窗本体避开左上原生区")
      assert_disjoint(panelRect, z.topRightSys, sw .. "x" .. sh .. " 弹窗本体避开右上原生区")
      for _, btn in ipairs({
        byName.btn_tab_kill, byName.btn_tab_respawn, byName.btn_scope_room,
        byName.btn_scope_global, byName.btn_closeBoards,
      }) do
        local br = compute_screen_rect(btn, fx.rootNode)
        assert_disjoint(br, z.topLeftSys, btn.Name .. " 避开左上原生区")
        assert_disjoint(br, z.topRightSys, btn.Name .. " 避开右上原生区")
      end
      assert_native_hit_zones_clear(fx, sw, sh, "排行榜打开 " .. sw .. "x" .. sh)
    end
    byName.btn_closeBoards.OnClicked:Fire("p1")
    assert.is_false(boardView:IsOpen())
    assert.is_true(byName.panel_combatHud.Visible)
    assert.is_true(hudView:IsStatsExpanded(), "关闭排行榜后属性展开态仍保留")
    assert_native_hit_zones_clear(fx, lastSw, lastSh, "关闭排行榜后")
  end)
end)
