local Protocol = require("common.protocol.api").Protocol
local ClientInit = require("client.app.api").Bootstrap
local UiLeaderboardView = require("client.menus.api").UiLeaderboardView
local RelayoutEnv = require("tests.support.relayout_test_env")

local make_relayout_env = RelayoutEnv.make_relayout_env
local compute_screen_rect = RelayoutEnv.compute_screen_rect
local overlap_area = RelayoutEnv.overlap_area
local assert_inside = RelayoutEnv.assert_inside
local estimate_line_px = RelayoutEnv.estimate_line_px

local function make_view(sw, sh, localUserId)
  local fx = make_relayout_env({
    sw = sw or 1922,
    sh = sh or 1080,
    localUserId = localUserId or "local_999",
  })
  local view = UiLeaderboardView.new()
  view:Init({
    world = fx.env.game:GetService("World"),
    rootNode = fx.rootNode,
    euiManager = fx.env.game:GetService("Players").LocalPlayer.PlayerGui.EuiManager,
    sw = sw or 1922,
    sh = sh or 1080,
    Vector2 = fx.env.Vector2,
    Vector4 = fx.env.Vector4,
    Color = fx.env.Color,
    Enums = fx.env.Enums,
    localUserId = localUserId or "local_999",
  })
  return fx, view
end

local function assert_global_hint_layout(fx, tag, sw, sh)
  local hint = fx.byName.label_scopeHint
  assert.is_not_nil(hint.Text:find("约 10 分钟同步", 1, true), tag .. " 提示文案")
  local estW = estimate_line_px(hint.Text, hint.FontSize or 0)
  assert.is_true(estW <= hint.Size.x + 0.5,
    string.format("%s 提示文案溢出: est=%.1f box=%.1f", tag, estW, hint.Size.x))
  assert.is_true((hint.FontSize or 0) >= 10, tag .. " 提示字号过小: " .. tostring(hint.FontSize))
  assert.is_true((hint.FontSize or 0) <= hint.Size.y + 0.5, tag .. " 提示字号高于标签框")

  local scopeBarRect = compute_screen_rect(fx.byName.panel_scopeBar, fx.rootNode)
  local roomRect = compute_screen_rect(fx.byName.btn_scope_room, fx.rootNode)
  local globalRect = compute_screen_rect(fx.byName.btn_scope_global, fx.rootNode)
  local hintRect = compute_screen_rect(hint, fx.rootNode)
  local listRect = compute_screen_rect(fx.byName.list_boardRows, fx.rootNode)
  local panelRect = compute_screen_rect(fx.byName.panel_leaderboards, fx.rootNode)
  assert_inside(hintRect, scopeBarRect, tag .. " hint in scopeBar", 0.5)
  assert_inside(roomRect, scopeBarRect, tag .. " room in scopeBar", 0.5)
  assert_inside(globalRect, scopeBarRect, tag .. " global in scopeBar", 0.5)
  assert_inside(scopeBarRect, panelRect, tag .. " scopeBar in panel", 0.5)
  assert_inside(listRect, panelRect, tag .. " list in panel", 0.5)
  assert.are.equal(0, overlap_area(roomRect, globalRect, 0.5), tag .. " room vs global")
  assert.are.equal(0, overlap_area(globalRect, hintRect, 0.5), tag .. " global vs hint")
  assert.are.equal(0, overlap_area(roomRect, hintRect, 0.5), tag .. " room vs hint")
  assert.are.equal(0, overlap_area(scopeBarRect, listRect, 0.5), tag .. " scopeBar vs list")
  assert.is_true(
    hintRect.x1 >= -0.5 and hintRect.y1 >= -0.5
      and hintRect.x2 <= sw + 0.5 and hintRect.y2 <= sh + 0.5,
    tag .. " hint 越屏"
  )
end

describe("blade100 client 排行榜全服历史展示 (#229)", function()
  after_each(function()
    ClientInit.Destroy()
  end)

  it("全服历史范围在人屠榜与复活榜渲染 Top10、空表展示空态并显示约 10 分钟同步提示", function()
    local fx, view = make_view(1922, 1080, "1002")
    local killRows = {}
    for i = 1, 11 do
      killRows[i] = { rank = i, rank_key = "gk" .. i, userId = "gk" .. i, name = "离线人屠" .. i, score = 100 - i }
    end
    local respawnRows = {}
    for i = 1, 10 do
      respawnRows[i] = { rank = i, rank_key = "gr" .. i, userId = "gr" .. i, name = "离线复活" .. i, score = 50 - i }
    end
    local payload = Protocol.build_room_leaderboards_payload({
      killBoard = {
        { rank = 1, userId = "1001", name = "房内刀王", score = 8, isLeader = true },
      },
      respawnBoard = {},
      globalKillBoard = killRows,
      globalRespawnBoard = respawnRows,
    })

    view:UpdateLeaderboards(payload, "1002")
    view:Open("kill")
    assert.are.equal("本局战绩排行", fx.byName.label_scopeHint.Text)

    fx.byName.btn_scope_global.OnClicked:Fire("1002")
    assert.is_not_nil(fx.byName.label_scopeHint.Text:find("约 10 分钟同步", 1, true))
    assert.is_true(fx.byName.list_boardRows.Visible)
    assert.is_false(fx.byName.label_boardEmptyHint.Visible)
    assert.are.equal("离线人屠1", fx.byName.label_rowName_1.Text)
    assert.are.equal("99 击杀", fx.byName.label_rowScore_1.Text)
    for i = 1, 10 do
      assert.is_true(fx.byName["row_board_" .. i].Visible)
      assert.are.equal("离线人屠" .. i, fx.byName["label_rowName_" .. i].Text)
    end
    assert.is_nil(fx.byName.row_board_11)

    fx.byName.btn_tab_respawn.OnClicked:Fire("1002")
    assert.is_not_nil(fx.byName.label_scopeHint.Text:find("约 10 分钟同步", 1, true))
    assert.are.equal("离线复活1", fx.byName.label_rowName_1.Text)
    assert.are.equal("49 复活", fx.byName.label_rowScore_1.Text)
    for i = 1, 10 do
      assert.is_true(fx.byName["row_board_" .. i].Visible)
      assert.are.equal("离线复活" .. i, fx.byName["label_rowName_" .. i].Text)
    end

    view:UpdateLeaderboards(Protocol.build_room_leaderboards_payload({
      killBoard = { { rank = 1, userId = "1001", name = "房内刀王", score = 8 } },
      globalKillBoard = {},
      globalRespawnBoard = {},
    }), "1002")
    assert.is_true(fx.byName.label_boardEmptyHint.Visible)
    assert.is_false(fx.byName.list_boardRows.Visible)
    for i = 1, 10 do
      assert.is_false(fx.byName["row_board_" .. i].Visible)
    end

    fx.byName.btn_tab_kill.OnClicked:Fire("1002")
    assert.is_true(fx.byName.label_boardEmptyHint.Visible)
    assert.is_false(fx.byName.list_boardRows.Visible)

    fx.byName.btn_scope_room.OnClicked:Fire("1002")
    assert.is_true(fx.byName.list_boardRows.Visible)
    assert.are.equal("房内刀王", fx.byName.label_rowName_1.Text)
    assert.are.equal("本局战绩排行", fx.byName.label_scopeHint.Text)

    view:Destroy()
  end)

  it("全服历史名称按条目显示名 > 当前房间名称表 > rank_key > userId 的安全优先级展示", function()
    local fx, view = make_view(1922, 1080, "local_999")
    local payload = Protocol.build_room_leaderboards_payload({
      leaderUserId = "room_leader",
      leader = { userId = "room_leader", name = "房主名", killCount = 3 },
      killBoard = {
        { rank = 1, userId = "room_u1", name = "房间名甲", score = 3 },
        { rank = 2, userId = "room_u2", name = "房间名乙", score = 2 },
      },
      respawnBoard = {
        { rank = 1, userId = "room_r1", name = "复活房名", score = 1 },
      },
      globalKillBoard = {
        { rank = 1, name = "离线名", rank_key = "room_u1", userId = "room_u1", score = 90 },
        { rank = 2, name = "", rank_key = "room_u1", userId = "room_u1", score = 80 },
        { rank = 3, name = nil, rank_key = "room_u2", userId = "other_uid", score = 70 },
        { rank = 4, name = 123, rank_key = "room_leader", userId = "other_uid_2", score = 60 },
        { rank = 5, name = nil, rank_key = "rk_only", userId = "room_u2", score = 50 },
        { rank = 6, name = nil, rank_key = "rk_offline_888", userId = "some_other", score = 40 },
        { rank = 7, name = nil, rank_key = nil, userId = "legacy_uid_777", score = 30 },
        { rank = 8, name = "", rank_key = "", userId = "", score = 20 },
        { rank = 9, name = {}, rank_key = {}, userId = 9007199254740993, score = 10 },
        { rank = 10, name = nil, rank_key = "room_u1", userId = "other_uid_3", score = 5 },
      },
      globalRespawnBoard = {
        { rank = 1, rank_key = "room_r1", userId = "other_uid_4", score = 6 },
      },
    })

    view:UpdateLeaderboards(payload, "local_999")
    view:Open("kill")
    fx.byName.btn_scope_global.OnClicked:Fire("local_999")

    local expected = {
      "离线名",
      "房间名甲",
      "房间名乙",
      "房主名",
      "房间名乙",
      "rk_offline_888",
      "legacy_uid_777",
      "未知玩家",
      "9007199254740993",
      "房间名甲",
    }
    for i = 1, 10 do
      assert.are.equal(expected[i], fx.byName["label_rowName_" .. i].Text, "全服人屠榜第 " .. i .. " 行显示名")
    end

    fx.byName.btn_tab_respawn.OnClicked:Fire("local_999")
    assert.are.equal("复活房名", fx.byName.label_rowName_1.Text)
    assert.are.equal("6 复活", fx.byName.label_rowScore_1.Text)

    view:Destroy()
  end)

  it("全服历史遇到缺失字段、非整数分数与异常行数据时逐行安全兜底且不导致整榜空白", function()
    local fx, view = make_view(1922, 1080, "local_999")
    local payload = Protocol.build_room_leaderboards_payload({
      killBoard = {},
      globalKillBoard = {
        {},
        { rank = 2, rank_key = "rk2", score = nil },
        { rank = 3.9, rank_key = "rk3", score = 3.9 },
        { rank = "oops", rank_key = "rk4", score = "abc" },
        { rank = 5, rank_key = "rk5", score = "12.9" },
        { rank = 6, rank_key = "rk6", score = 0 / 0 },
        { rank = 7, rank_key = "rk7", score = math.huge },
        { rank = 8, rank_key = "rk8", score = -math.huge },
        { rank = 9, rank_key = "rk9", score = 1e30 },
        42,
      },
      globalRespawnBoard = { 42, "oops" },
    })

    view:UpdateLeaderboards(payload, "local_999")
    view:Open("kill")
    fx.byName.btn_scope_global.OnClicked:Fire("local_999")

    assert.is_true(fx.byName.list_boardRows.Visible)
    assert.is_false(fx.byName.label_boardEmptyHint.Visible)
    assert.are.equal("#1", fx.byName.label_rowRank_1.Text)
    assert.are.equal("未知玩家", fx.byName.label_rowName_1.Text)
    assert.are.equal("0 击杀", fx.byName.label_rowScore_1.Text)
    assert.are.equal("#2", fx.byName.label_rowRank_2.Text)
    assert.are.equal("rk2", fx.byName.label_rowName_2.Text)
    assert.are.equal("0 击杀", fx.byName.label_rowScore_2.Text)
    assert.are.equal("#3", fx.byName.label_rowRank_3.Text)
    assert.are.equal("3 击杀", fx.byName.label_rowScore_3.Text)
    assert.are.equal("#4", fx.byName.label_rowRank_4.Text)
    assert.are.equal("0 击杀", fx.byName.label_rowScore_4.Text)
    assert.are.equal("12 击杀", fx.byName.label_rowScore_5.Text)
    assert.are.equal("0 击杀", fx.byName.label_rowScore_6.Text)
    assert.are.equal("0 击杀", fx.byName.label_rowScore_7.Text)
    assert.are.equal("0 击杀", fx.byName.label_rowScore_8.Text)
    assert.are.equal("9007199254740991 击杀", fx.byName.label_rowScore_9.Text)
    assert.is_false(fx.byName.row_board_10.Visible)
    for i = 1, 9 do
      assert.is_true(fx.byName["row_board_" .. i].Visible)
    end

    fx.byName.btn_tab_respawn.OnClicked:Fire("local_999")
    assert.is_true(fx.byName.label_boardEmptyHint.Visible)
    assert.is_false(fx.byName.list_boardRows.Visible)
    for i = 1, 10 do
      assert.is_false(fx.byName["row_board_" .. i].Visible)
    end

    view:Destroy()
  end)

  it("本局范围文案、排名标签与本人高亮不受全服历史提示影响，范围与页签切换保持一致", function()
    local fx, view = make_view(1922, 1080, "p2")
    local payload = Protocol.build_room_leaderboards_payload({
      leaderUserId = "p1",
      leader = { userId = "p1", name = "房主", killCount = 10 },
      killBoard = {
        { rank = 1, userId = "p1", name = "房主", score = 10, isLeader = true },
        { rank = 2, userId = "p2", name = "自己名", score = 6, isLeader = false },
      },
      respawnBoard = {
        { rank = 1, userId = "p2", name = "自己名", score = 3 },
      },
      globalKillBoard = {
        { rank = 1, rank_key = "g1", userId = "g1", name = "全服人屠", score = 99 },
      },
      globalRespawnBoard = {
        { rank = 1, rank_key = "g2", userId = "g2", name = "全服复活", score = 88 },
      },
    })

    view:UpdateLeaderboards(payload, "p2")
    view:Open("kill")
    assert.are.equal("本局战绩排行", fx.byName.label_scopeHint.Text)
    assert.are.equal("房主", fx.byName.label_rowName_1.Text)
    assert.are.equal("榜首", fx.byName.label_rowTag_1.Text)
    assert.are.equal("10 击杀", fx.byName.label_rowScore_1.Text)
    assert.are.equal("自己名 (你)", fx.byName.label_rowName_2.Text)
    assert.are.equal("我", fx.byName.label_rowTag_2.Text)
    assert.are.equal("6 击杀", fx.byName.label_rowScore_2.Text)

    fx.byName.btn_scope_global.OnClicked:Fire("p2")
    assert.are.equal("全服历史排行 · 约 10 分钟同步", fx.byName.label_scopeHint.Text)
    assert.are.equal("全服人屠", fx.byName.label_rowName_1.Text)
    assert.are.equal("99 击杀", fx.byName.label_rowScore_1.Text)
    assert.is_false(fx.byName.row_board_2.Visible)

    fx.byName.btn_tab_respawn.OnClicked:Fire("p2")
    assert.are.equal("全服历史排行 · 约 10 分钟同步", fx.byName.label_scopeHint.Text)
    assert.are.equal("全服复活", fx.byName.label_rowName_1.Text)
    assert.are.equal("88 复活", fx.byName.label_rowScore_1.Text)

    fx.byName.btn_scope_room.OnClicked:Fire("p2")
    assert.are.equal("本局战绩排行", fx.byName.label_scopeHint.Text)
    assert.are.equal("自己名 (你)", fx.byName.label_rowName_1.Text)
    assert.are.equal("我", fx.byName.label_rowTag_1.Text)
    assert.are.equal("3 复活", fx.byName.label_rowScore_1.Text)

    fx.byName.btn_tab_kill.OnClicked:Fire("p2")
    assert.are.equal("本局战绩排行", fx.byName.label_scopeHint.Text)
    assert.are.equal("房主", fx.byName.label_rowName_1.Text)
    assert.are.equal("榜首", fx.byName.label_rowTag_1.Text)
    assert.are.equal("自己名 (你)", fx.byName.label_rowName_2.Text)
    assert.are.equal("我", fx.byName.label_rowTag_2.Text)

    view:Destroy()
  end)

  it("全服历史延迟提示在 4:3/16:9/20:9 与窄屏下完整可读且不与按钮或列表重叠", function()
    local fx, view = make_view(1922, 1080, "p2")
    view:UpdateLeaderboards(Protocol.build_room_leaderboards_payload({
      killBoard = {},
      globalKillBoard = {
        { rank = 1, rank_key = "g1", userId = "g1", name = "离线榜首", score = 123 },
      },
    }), "p2")
    view:Open("kill")
    fx.byName.btn_scope_global.OnClicked:Fire("p2")

    local cases = {
      { name = "4:3 实机 1920x1441", sw = 1920, sh = 1441 },
      { name = "4:3 参考 1440x1080", sw = 1440, sh = 1080 },
      { name = "4:3 参考 1024x768", sw = 1024, sh = 768 },
      { name = "16:9 实机 1922x1080", sw = 1922, sh = 1080 },
      { name = "16:9 参考 1280x720", sw = 1280, sh = 720 },
      { name = "20:9 实机 2402x1080", sw = 2402, sh = 1080 },
      { name = "窄屏 480x800", sw = 480, sh = 800 },
      { name = "窄屏 360x640", sw = 360, sh = 640 },
      { name = "极端 320x240", sw = 320, sh = 240 },
    }

    for _, c in ipairs(cases) do
      assert.is_true(view:ApplyLayout(c.sw, c.sh))
      assert_global_hint_layout(fx, c.name, c.sw, c.sh)
      assert.are.equal("离线榜首", fx.byName.label_rowName_1.Text)
      assert.is_true(fx.byName.list_boardRows.Visible)
    end

    view:Destroy()
  end)

  it("运行期窗口缩放重排时全服历史延迟提示保持完整可读、零新建零查找", function()
    local fx = make_relayout_env({ sw = 1922, sh = 1080, localUserId = "p2" })
    local rt = ClientInit.Init({ env = fx.env })
    fx.stateSignal:Fire(Protocol.build_room_leaderboards_payload({
      killBoard = {
        { rank = 1, userId = "p2", name = "房内自己", score = 1 },
      },
      globalKillBoard = {
        { rank = 1, rank_key = "g1", userId = "g1", name = "全服离线王", score = 999 },
      },
    }))
    rt.views.leaderboard:Open("kill")
    fx.byName.btn_scope_global.OnClicked:Fire("p2")
    assert.are.equal("全服历史排行 · 约 10 分钟同步", fx.byName.label_scopeHint.Text)
    assert.are.equal("全服离线王", fx.byName.label_rowName_1.Text)

    fx.reset_create_count()
    fx.reset_find_count()
    local resizeSeq = {
      { 1920, 1441, "4:3" },
      { 2402, 1080, "20:9" },
      { 1280, 720, "16:9" },
      { 1024, 768, "4:3 参考" },
      { 360, 640, "窄屏" },
    }
    for i, dim in ipairs(resizeSeq) do
      fx.set_device_resolution(dim[1], dim[2])
      fx.set_time(30.0 + i * 0.1)
      fx.frameSignal:Fire()
      assert.are.equal(0, fx.get_create_count())
      assert.are.equal(0, fx.get_find_count())
      assert.are.equal("全服历史排行 · 约 10 分钟同步", fx.byName.label_scopeHint.Text)
      assert.are.equal("全服离线王", fx.byName.label_rowName_1.Text)
      assert_global_hint_layout(fx, dim[3] .. " " .. dim[1] .. "x" .. dim[2], dim[1], dim[2])
    end
  end)

  it("服务端未解析名称或回退编号不遮住当前房间真实显示名", function()
    local fx, view = make_view(1922, 1080, "local_999")
    local payload = Protocol.build_room_leaderboards_payload({
      killBoard = {
        { rank = 1, userId = "u1", name = "本房真名", score = 2 },
      },
      globalKillBoard = {
        { rank = 1, rank_key = "u1", userId = "u1", name = nil, score = 10 },
        { rank = 2, rank_key = "u1", userId = "u1", name = "u1", score = 9 },
        { rank = 3, rank_key = "u2", userId = "u2", name = nil, score = 8 },
      },
    })
    view:UpdateLeaderboards(payload, "local_999")
    view:Open("kill")
    fx.byName.btn_scope_global.OnClicked:Fire("local_999")
    assert.are.equal("本房真名", fx.byName.label_rowName_1.Text)
    assert.are.equal("本房真名", fx.byName.label_rowName_2.Text)
    assert.are.equal("u2", fx.byName.label_rowName_3.Text)
    view:Destroy()
  end)

  it("窄屏本局范围保持非堆叠布局，切到全服再切回本局时正确重排", function()
    local fx, view = make_view(360, 640, "local_999")
    local payload = Protocol.build_room_leaderboards_payload({
      killBoard = {
        { rank = 1, userId = "u1", name = "本房玩家", score = 2 },
      },
      globalKillBoard = {
        { rank = 1, rank_key = "g1", userId = "g1", name = "全服玩家", score = 10 },
      },
    })
    view:UpdateLeaderboards(payload, "local_999")
    view:Open("kill")
    local function center_y(rect)
      return (rect.y1 + rect.y2) * 0.5
    end
    local function assert_same_row(tag)
      local hintRect = compute_screen_rect(fx.byName.label_scopeHint, fx.rootNode)
      local roomRect = compute_screen_rect(fx.byName.btn_scope_room, fx.rootNode)
      local globalRect = compute_screen_rect(fx.byName.btn_scope_global, fx.rootNode)
      assert.is_true(math.abs(center_y(hintRect) - center_y(roomRect)) <= 1.0, tag .. " hint/room row")
      assert.is_true(math.abs(center_y(hintRect) - center_y(globalRect)) <= 1.0, tag .. " hint/global row")
      assert.are.equal(0, overlap_area(roomRect, globalRect, 0.5))
      assert.are.equal(0, overlap_area(hintRect, roomRect, 0.5))
    end

    local roomBarH = fx.byName.panel_scopeBar.Size.y
    assert_same_row("窄屏本局初始")

    fx.byName.btn_scope_global.OnClicked:Fire("local_999")
    local globalBarH = fx.byName.panel_scopeBar.Size.y
    assert.is_true(globalBarH > roomBarH + 0.5, "全服长提示在窄屏应触发堆叠加高")
    local hintRect = compute_screen_rect(fx.byName.label_scopeHint, fx.rootNode)
    local globalRect = compute_screen_rect(fx.byName.btn_scope_global, fx.rootNode)
    assert.is_true(center_y(hintRect) < center_y(globalRect) - 1.0, "全服窄屏提示应堆叠在按钮上方")

    fx.byName.btn_scope_room.OnClicked:Fire("local_999")
    assert.are.equal(roomBarH, fx.byName.panel_scopeBar.Size.y)
    assert_same_row("窄屏切回本局")
    view:Destroy()
  end)
end)
