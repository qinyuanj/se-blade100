local Config = require("common.kernel.api").Config
local Protocol = require("common.protocol.api").Protocol
local Runtime = require("server.app.api").Runtime
local FakeHost = require("tests.support.fake_host")
local CombatTestHelpers = require("tests.support.combat_test_helpers")
local ClientInit = require("client.app.api").Bootstrap
local StateMatrix = require("server.core.api").StateMatrix
local SyncBroadcast = require("server.app.sync_broadcast")
local RelayoutEnv = require("tests.support.relayout_test_env")
local MemoryWorldFxAdapter = require("tests.support.memory_world_fx_adapter")
local UiLayout = require("client.ui_kit.api").UiLayout

local DT = Config.FIXED_DT

local function find_last_ui_message(host, userId, kind)
  local messages = host:get_ui_messages()
  for i = #messages, 1, -1 do
    local msg = messages[i]
    if (msg.target == userId or msg.userId == userId)
      and type(msg.payload) == "table"
      and msg.payload.kind == kind
    then
      return msg.payload
    end
  end
  return nil
end

local function overlap_area(a, b)
  local ox = math.min(a.x2, b.x2) - math.max(a.x1, b.x1)
  local oy = math.min(a.y2, b.y2) - math.max(a.y1, b.y1)
  if ox <= 1e-3 or oy <= 1e-3 then
    return 0
  end
  return ox * oy
end

local function park_bystanders(host, keepSet)
  keepSet = keepSet or {}
  if not keepSet.p1 then
    host:set_player_position("p1", 120.0, 2.0, 120.0)
  end
  if not keepSet.p2 then
    host:set_player_position("p2", -150.0, 2.0, -150.0)
  end
  if not keepSet.p3 then
    host:set_player_position("p3", 160.0, 2.0, -160.0)
  end
end

local function make_server_with_added_blade()
  local host = FakeHost.new({ start_time = 100.0, seed = 24601 })
  local rt = Runtime.new(host.ports, { aiEnabled = false, targetPopulation = 0, maxBots = 0 })
  assert.is_true(rt:on_player_join("p1", "Hero"))
  assert.is_true(rt:on_player_join("p2", "Foe"))
  assert.is_true(rt:on_player_join("p3", "Third"))
  CombatTestHelpers.skip_tutorial(rt, "p2")
  CombatTestHelpers.skip_tutorial(rt, "p3")
  host:set_player_position("p1", 120.0, 2.0, 120.0)
  host:set_player_position("p2", -150.0, 2.0, -150.0)
  host:set_player_position("p3", 160.0, 2.0, -160.0)
  CombatTestHelpers.gm_upgrade(rt, "p1", "cnt", 1)
  assert.are.equal("combat", rt:get_player_snapshot("p1").tutorial.step)
  for _ = 1, 660 do
    host:tick_frames(rt, 1, DT)
  end
  assert.is_false(rt:get_player_snapshot("p1").isProtected)
  park_bystanders(host, {})
  return host, rt
end

local function advance_clock(host, rt, seconds)
  host:set_time(host.ports.clock.now() + seconds)
  host:tick_frames(rt, 1, DT)
end

local function place_at_distance(host, userId, cx, cz, dist)
  host:set_player_position(userId, cx + dist, 2.0, cz)
end

local function start_client(sw, sh)
  local fx = RelayoutEnv.make_relayout_env({
    sw = sw or 1922,
    sh = sh or 1080,
    localUserId = "p1",
    syncCameraOnResize = true,
  })
  ClientInit.start({ env = fx.env, isStudio = false })
  return fx
end

local function copy_attrs(attrs)
  local out = {}
  for k, v in pairs(attrs or {}) do
    out[k] = v
  end
  return out
end

local function make_pump_client(host, rt, sw, sh)
  local fx = RelayoutEnv.make_relayout_env({
    sw = sw or 1922,
    sh = sh or 1080,
    localUserId = "p1",
    syncCameraOnResize = true,
  })
  local memHost = MemoryWorldFxAdapter.new({
    start_time = host.ports.clock.now(),
    local_user_id = "p1",
  })
  ClientInit.start({
    env = fx.env,
    isStudio = false,
    clientHost = memHost,
    disableCoreGui = function() end,
  })

  local msgCursor, fxCursor, intentCursor = 1, 1, 1
  local function pump()
    local intents = fx.sentIntents
    for i = intentCursor, #intents do
      rt:on_intent("p1", intents[i])
    end
    intentCursor = #intents + 1

    local t = host.ports.clock.now()
    fx.set_time(t)
    memHost:set_time(t)
    local snaps = {}
    for uid in pairs(rt.players) do
      local char = host:get_character(uid)
      local x, y, z = host.ports.world.get_player_position(uid)
      local attrs = copy_attrs(char and char.attrs)
      local py = y or 2.0
      memHost:set_player_position(uid, x or 0, py, z or 0)
      if uid == "p1" then
        memHost:set_local_position(x or 0, py, z or 0)
        memHost:set_local_char_attrs(attrs)
      end
      snaps[#snaps + 1] = { userId = uid, x = x or 0, y = py, z = z or 0, attrs = attrs }
    end
    memHost:set_snapshots(snaps)

    local msgs = host:get_ui_messages()
    for i = msgCursor, #msgs do
      local m = msgs[i]
      if type(m.payload) == "table" and (m.target == "all" or m.target == "p1") then
        fx.stateSignal:Fire(m.payload)
      end
    end
    msgCursor = #msgs + 1

    local batches = host:get_fx_batches()
    for i = fxCursor, #batches do
      fx.fxSignal:Fire({ events = batches[i] })
    end
    fxCursor = #batches + 1
    fx.frameSignal:Fire(DT)
  end

  local function stepAndPump(frames)
    for _ = 1, (frames or 1) do
      host:tick_frames(rt, 1, DT)
      pump()
    end
  end

  pump()
  return { fx = fx, memHost = memHost, pump = pump, stepAndPump = stepAndPump }
end

describe("issue-246 招式情境提示：扩张首次提示", function()
  local host
  local rt

  after_each(function()
    ClientInit.Destroy()
    if rt then
      rt:on_close()
    end
    host = nil
    rt = nil
  end)

  it("加刀且保护结束后，首次接近正常刀长到扩张刀长之间的目标时提示扩张并锚定扩张按钮", function()
    host, rt = make_server_with_added_blade()
    host:set_player_position("p1", 120.0, 2.0, 120.0)
    host:set_player_position("p2", 124.5, 2.0, 120.0)
    host:tick_frames(rt, 1, DT)

    local progress = find_last_ui_message(host, "p1", "tutorial_progress")
    assert.is_table(progress)
    assert.is_table(progress.skillHint)
    assert.are.equal("expand", progress.skillHint.kind)
    assert.is_true(progress.skillHint.text:find("扩张", 1, true) ~= nil)
    assert.is_true(progress.skillHint.text:find("Q", 1, true) ~= nil)

    local fx = start_client(1922, 1080)
    fx.set_time(host.ports.clock.now())
    fx.stateSignal:Fire(Protocol.build_hud_payload(rt.players.p1, host.ports.clock.now()))
    fx.stateSignal:Fire(progress)
    fx.frameSignal:Fire(DT)

    local panel = fx.byName.panel_skillHint
    local label = fx.byName.label_skillHint
    assert.is_not_nil(panel, "应创建招式情境提示背景节点")
    assert.is_not_nil(label, "应创建招式情境提示文本节点")
    assert.is_true(panel.Visible)
    assert.is_true(label.Visible)
    assert.are.equal(progress.skillHint.text, label.Text)
    assert.is_false(panel.TouchEnabled)
    assert.is_false(panel.SwallowTouchEnabled)
    assert.is_false(label.TouchEnabled)
    assert.is_true(type(progress.hint) == "string" and progress.hint ~= "")
    assert.are.equal(progress.hint, fx.byName.label_tutorialHint.Text, "不得替换原有单行教学指令")
    assert.is_true(label.Text ~= fx.byName.label_tutorialHint.Text)

    local layout = UiLayout.Compute(1922, 1080)
    local hintRect = RelayoutEnv.compute_screen_rect(panel, fx.rootNode)
    local btnRect = RelayoutEnv.compute_screen_rect(fx.byName.btn_skillExpand, fx.rootNode)
    assert.is_true(math.abs(hintRect.cx - btnRect.cx) <= 140, "提示应锚定在扩张按钮附近")
    assert.is_true(hintRect.y1 >= btnRect.y2 - 2, "提示应位于扩张按钮上方")
    assert.are.equal(0.0, overlap_area(hintRect, btnRect), "提示不得遮挡扩张按钮热区")
    assert.are.equal(0.0, overlap_area(hintRect, layout.zones.centerClear), "提示不得遮挡战场中央")
  end)

  it("离开合适情境立即收起，扩张提示标记跨重进保留，主动重学后可再次触发", function()
    host, rt = make_server_with_added_blade()
    host:set_player_position("p1", 120.0, 2.0, 120.0)
    host:set_player_position("p2", 124.5, 2.0, 120.0)
    host:tick_frames(rt, 1, DT)
    local first = find_last_ui_message(host, "p1", "tutorial_progress")
    assert.is_table(first.skillHint)
    assert.are.equal("expand", first.skillHint.kind)
    assert.is_true(rt:get_player_snapshot("p1").tutorial.hintExpandShown)

    host:set_player_position("p2", 140.0, 2.0, 120.0)
    host:tick_frames(rt, 1, DT)
    local leftSituation = find_last_ui_message(host, "p1", "tutorial_progress")
    assert.is_nil(leftSituation.skillHint, "离开合适情境后提示应及时收起")

    rt:on_player_leave("p1")
    local saves = host:get_perm_save_calls()
    assert.is_true(#saves >= 1)
    local savedTutorial = saves[#saves].data.tutorial
    assert.is_table(savedTutorial)
    assert.is_true(savedTutorial.hintExpandShown)

    assert.is_true(rt:on_player_join("p1", "Hero"))
    host:set_player_position("p1", 120.0, 2.0, 120.0)
    host:set_player_position("p2", 124.5, 2.0, 120.0)
    host:tick_frames(rt, 1, DT)
    local afterRejoin = find_last_ui_message(host, "p1", "tutorial_progress")
    assert.is_table(afterRejoin)
    assert.is_nil(afterRejoin.skillHint, "重进后不得重复弹出已展示过的扩张首次提示")

    local relearn = rt:on_intent("p1", { kind = Config.INTENT_KIND.RELEARN_TUTORIAL })
    assert.is_true(relearn.ok)
    assert.is_false(rt:get_player_snapshot("p1").tutorial.hintExpandShown)
    host:tick_frames(rt, 1, DT)
    local afterRelearn = find_last_ui_message(host, "p1", "tutorial_progress")
    assert.is_table(afterRelearn.skillHint)
    assert.are.equal("expand", afterRelearn.skillHint.kind)
  end)
end)

describe("issue-246 招式情境提示：进阶条件与单动作聚焦", function()
  local host
  local rt

  after_each(function()
    ClientInit.Destroy()
    if rt then
      rt:on_close()
    end
    host = nil
    rt = nil
  end)

  it("无敌盾清除 protectedEnd 时同步清零教学保护额度并允许情境提示", function()
    host = FakeHost.new({ start_time = 100.0, seed = 24611 })
    rt = Runtime.new(host.ports, { aiEnabled = false, targetPopulation = 0, maxBots = 0 })
    assert.is_true(rt:on_player_join("p1", "Hero"))
    assert.is_true(rt:on_player_join("p2", "Foe"))
    CombatTestHelpers.skip_tutorial(rt, "p2")
    host:set_player_position("p1", 120.0, 2.0, 120.0)
    host:set_player_position("p2", -150.0, 2.0, -150.0)
    CombatTestHelpers.gm_upgrade(rt, "p1", "cnt", 1)
    advance_clock(host, rt, 6.0)
    host:set_player_position("p2", 124.5, 2.0, 120.0)
    host:tick_frames(rt, 1, DT)
    assert.is_true(rt:get_player_snapshot("p1").tutorial.protectionRemain > 12.0)
    assert.is_false(rt:get_player_snapshot("p2").isProtected)
    local session = make_pump_client(host, rt, 1922, 1080)
    session.stepAndPump(1)
    assert.is_false(session.fx.byName.panel_skillHint.Visible)

    CombatTestHelpers.gm_apply_shield(rt, "p1")
    assert.is_false(rt:get_player_snapshot("p1").isProtected)
    session.stepAndPump(2)
    assert.are.equal(0.0, rt:get_player_snapshot("p1").tutorial.protectionRemain)
    assert.is_true(session.fx.byName.panel_skillHint.Visible)
    assert.is_true(rt:get_player_snapshot("p1").tutorial.hintExpandShown)

    advance_clock(host, rt, 21.0)
    host:set_player_position("p2", 124.5, 2.0, 120.0)
    session.stepAndPump(1)
    assert.is_true(session.fx.byName.panel_skillHint.Visible)
    assert.is_true(session.fx.byName.label_skillHint.Text:find("扩张", 1, true) ~= nil)
  end)

  it("历史永久刀数但教学停在 MOVE 已跳过时不提示，推进到交战阶段后才具备提示资格", function()
    local storage = {
      p1 = {
        version = 1,
        permStats = { cnt = 2 },
        tutorial = {
          status = "skipped",
          step = "move",
          protectionRemain = 0.0,
          rewardClaimed = false,
          guaranteeEnded = true,
        },
      },
    }
    host = FakeHost.new({ start_time = 100.0, seed = 24612, perm_storage = storage })
    rt = Runtime.new(host.ports, { aiEnabled = false, targetPopulation = 0, maxBots = 0 })
    assert.is_true(rt:on_player_join("p1", "Veteran"))
    assert.is_true(rt:on_player_join("p2", "Foe"))
    CombatTestHelpers.skip_tutorial(rt, "p2")
    host:set_player_position("p1", 120.0, 2.0, 120.0)
    host:set_player_position("p2", -150.0, 2.0, -150.0)
    advance_clock(host, rt, 6.0)
    place_at_distance(host, "p2", 120.0, 120.0, 4.5)
    host:tick_frames(rt, 2, DT)
    assert.is_false(rt:get_player_snapshot("p1").isProtected)
    assert.are.equal("move", rt:get_player_snapshot("p1").tutorial.step)

    local progress = find_last_ui_message(host, "p1", "tutorial_progress")
    assert.is_table(progress)
    assert.is_nil(progress.skillHint, "未在本教学流程中加刀推进到交战阶段，不因历史 perm.cnt 弹招式提示")
    assert.is_false(rt:get_player_snapshot("p1").tutorial.hintExpandShown)
  end)

  it("当前扩张提示仍有效时不被新出现的防御情境抢占或提前消耗防御标记；原情境消失后再切到防御", function()
    host, rt = make_server_with_added_blade()
    local px, _, pz = 120.0, 2.0, 120.0
    host:set_player_position("p1", px, 2.0, pz)
    place_at_distance(host, "p2", px, pz, 4.5)
    place_at_distance(host, "p3", px, pz, 3.6)
    CombatTestHelpers.gm_upgrade(rt, "p3", "cnt", 2)
    host:set_player_position("p3", 160.0, 2.0, -160.0)
    host:tick_frames(rt, 1, DT)

    local first = find_last_ui_message(host, "p1", "tutorial_progress")
    assert.is_table(first.skillHint)
    assert.are.equal("expand", first.skillHint.kind)
    local hpBefore = rt:get_player_snapshot("p2").health

    place_at_distance(host, "p3", px, pz, 3.6)
    host:tick_frames(rt, 1, DT)
    local bothSituations = find_last_ui_message(host, "p1", "tutorial_progress")
    assert.is_table(bothSituations.skillHint)
    assert.are.equal("expand", bothSituations.skillHint.kind, "扩张情境仍成立且未处理时保持当前提示")
    assert.is_false(rt:get_player_snapshot("p1").tutorial.hintDefenseShown, "不得提前消耗未展示的防御标记")
    assert.are.equal(hpBefore, rt:get_player_snapshot("p2").health)

    place_at_distance(host, "p2", px, pz, 40.0)
    place_at_distance(host, "p3", px, pz, 3.2)
    host:tick_frames(rt, 1, DT)
    local defenseOnly = find_last_ui_message(host, "p1", "tutorial_progress")
    assert.is_table(defenseOnly.skillHint)
    assert.are.equal("defense", defenseOnly.skillHint.kind)
    assert.is_true(rt:get_player_snapshot("p1").tutorial.hintDefenseShown)
  end)
end)

describe("issue-246 招式情境提示：收刀提示、独立标记与写档保护", function()
  local host
  local rt
  local session

  after_each(function()
    ClientInit.Destroy()
    session = nil
    if rt then
      rt:on_close()
    end
    host = nil
    rt = nil
  end)

  it("近身防御情境在首次生命伤害前提示收刀并锚定防御按钮，不替代单行教学", function()
    host, rt = make_server_with_added_blade()
    session = make_pump_client(host, rt, 1922, 1080)
    session.stepAndPump(1)
    assert.is_false(session.fx.byName.panel_skillHint.Visible)

    local px, pz = 120.0, 120.0
    host:set_player_position("p1", px, 2.0, pz)
    place_at_distance(host, "p3", px, pz, 3.8)
    local hp1Before = rt:get_player_snapshot("p1").health
    local hp3Before = rt:get_player_snapshot("p3").health
    session.stepAndPump(1)

    local panel = session.fx.byName.panel_skillHint
    local label = session.fx.byName.label_skillHint
    assert.is_true(panel.Visible)
    assert.is_true(label.Visible)
    assert.is_true(label.Text:find("收刀", 1, true) ~= nil, "收刀提示文案应包含收刀")
    assert.is_true(label.Text:find("R", 1, true) ~= nil, "收刀提示文案应包含 R 键")
    assert.is_false(panel.TouchEnabled)
    assert.is_false(panel.SwallowTouchEnabled)
    assert.is_false(label.TouchEnabled)

    local p1Snap = rt:get_player_snapshot("p1")
    assert.is_true(p1Snap.tutorial.hintDefenseShown)
    assert.is_false(p1Snap.tutorial.hintExpandShown, "收刀首次提示不得提前消耗扩张标记")
    assert.is_true(p1Snap.tutorial.active)
    assert.are.equal("combat", p1Snap.tutorial.step)
    assert.are.equal(hp1Before, p1Snap.health, "提示出现时自身不应已因本次触提示而损失生命")
    assert.are.equal(hp3Before, rt:get_player_snapshot("p3").health, "首次提示收刀应早于首次生命伤害")

    local progress = find_last_ui_message(host, "p1", "tutorial_progress")
    assert.is_table(progress.skillHint)
    assert.are.equal(Config.BLADE_SKILL.DEFENSE, progress.skillHint.skillId)
    assert.are.equal("R", progress.skillHint.key)
    assert.are.equal(progress.hint, session.fx.byName.label_tutorialHint.Text)
    assert.is_true(label.Text ~= session.fx.byName.label_tutorialHint.Text)

    local hintRect = RelayoutEnv.compute_screen_rect(panel, session.fx.rootNode)
    local defBtn = RelayoutEnv.compute_screen_rect(session.fx.byName.btn_skillDefense, session.fx.rootNode)
    local expBtn = RelayoutEnv.compute_screen_rect(session.fx.byName.btn_skillExpand, session.fx.rootNode)
    local itemBtn = RelayoutEnv.compute_screen_rect(session.fx.byName.btn_useHeldItem, session.fx.rootNode)
    local layout = UiLayout.Compute(1922, 1080)
    assert.is_true(math.abs(hintRect.cx - defBtn.cx) <= 140, "收刀提示应靠近收刀防御按钮")
    assert.is_true(hintRect.y1 >= defBtn.y2 - 2, "收刀提示应位于按钮上方")
    assert.are.equal(0.0, overlap_area(hintRect, defBtn))
    assert.are.equal(0.0, overlap_area(hintRect, expBtn))
    assert.are.equal(0.0, overlap_area(hintRect, itemBtn))
    assert.are.equal(0.0, overlap_area(hintRect, layout.zones.centerClear))
  end)

  it("两种标记独立记录，写档失败保留待写并在重进与恢复后落盘", function()
    host, rt = make_server_with_added_blade()
    host:set_player_position("p1", 120.0, 2.0, 120.0)
    place_at_distance(host, "p2", 120.0, 120.0, 4.5)
    host:tick_frames(rt, 1, DT)
    local t1 = rt:get_player_snapshot("p1").tutorial
    assert.is_true(t1.hintExpandShown)
    assert.is_false(t1.hintDefenseShown)

    place_at_distance(host, "p2", 120.0, 120.0, 40.0)
    place_at_distance(host, "p3", 120.0, 120.0, 40.0)
    host:tick_frames(rt, 2, DT)
    CombatTestHelpers.gm_upgrade(rt, "p3", "cnt", 2)
    place_at_distance(host, "p3", 120.0, 120.0, 3.8)
    host:tick_frames(rt, 2, DT)
    local t2 = rt:get_player_snapshot("p1").tutorial
    assert.is_true(t2.hintExpandShown)
    assert.is_true(t2.hintDefenseShown)

    host:set_save_perm_handler(function()
      return false, "disk_full"
    end)
    rt:on_player_leave("p1")
    assert.is_true(#host:get_perm_save_calls() >= 1)

    assert.is_true(rt:on_player_join("p1", "Hero"))
    local rejoined = rt:get_player_snapshot("p1").tutorial
    assert.is_true(rejoined.hintExpandShown, "写档失败重进应从待写记录恢复扩张标记")
    assert.is_true(rejoined.hintDefenseShown, "写档失败重进应从待写记录恢复收刀标记")

    park_bystanders(host, {})
    host:set_player_position("p1", 120.0, 2.0, 120.0)
    place_at_distance(host, "p2", 120.0, 120.0, 4.5)
    advance_clock(host, rt, 6.0)
    place_at_distance(host, "p2", 120.0, 120.0, 4.5)
    host:tick_frames(rt, 1, DT)
    local progress = find_last_ui_message(host, "p1", "tutorial_progress")
    assert.is_table(progress)
    assert.is_nil(progress.skillHint, "两个标记均已持久保留时不重复弹提示")

    host:set_save_perm_handler(nil)
    rt:on_player_leave("p1")
    local saves = host:get_perm_save_calls()
    local lastSave = saves[#saves].data.tutorial
    assert.is_true(lastSave.hintExpandShown)
    assert.is_true(lastSave.hintDefenseShown)

    assert.is_true(rt:on_player_join("p1", "Hero"))
    local fromDisk = rt:get_player_snapshot("p1").tutorial
    assert.is_true(fromDisk.hintExpandShown)
    assert.is_true(fromDisk.hintDefenseShown)
  end)

  it("读档失败进入 UNAVAILABLE 保护时即使处于情境也不提示、不写档覆盖", function()
    local storage = {
      p1 = {
        version = 1,
        permStats = { lv = 2 },
        tutorial = {
          status = "active",
          step = "combat",
          protectionRemain = 0.0,
          rewardClaimed = true,
          hintExpandShown = false,
          hintDefenseShown = false,
        },
      },
    }
    host = FakeHost.new({ start_time = 100.0, seed = 24621, perm_storage = storage })
    host:set_load_perm_handler(function()
      error("simulated load failure")
    end)
    rt = Runtime.new(host.ports, { aiEnabled = false, targetPopulation = 0, maxBots = 0 })
    assert.is_true(rt:on_player_join("p1", "Unlucky"))
    assert.is_true(rt:on_player_join("p2", "Foe"))
    CombatTestHelpers.skip_tutorial(rt, "p2")
    host:set_player_position("p1", 120.0, 2.0, 120.0)
    place_at_distance(host, "p2", 120.0, 120.0, 4.5)
    advance_clock(host, rt, 6.0)
    place_at_distance(host, "p2", 120.0, 120.0, 4.5)
    host:tick_frames(rt, 5, DT)

    assert.are.equal("unavailable", rt:get_player_snapshot("p1").tutorial.status)
    local progress = find_last_ui_message(host, "p1", "tutorial_progress")
    assert.is_true(progress == nil or progress.skillHint == nil)
    assert.is_false(rt:get_player_snapshot("p1").tutorial.hintExpandShown)

    local saveCount = #host:get_perm_save_calls()
    rt:on_player_leave("p1")
    assert.are.equal(saveCount, #host:get_perm_save_calls(), "读档失败保护不得因招式提示写档")
    assert.is_nil(storage.p1.tutorial.hintExpandShown or nil)
  end)
end)

describe("issue-246 招式情境提示：禁发矩阵、恢复补提示与及时隐藏", function()
  local host
  local rt
  local session

  after_each(function()
    ClientInit.Destroy()
    session = nil
    if rt then
      rt:on_close()
    end
    host = nil
    rt = nil
  end)

  it("扩张冷却中与扩张生效锁另一招时不提示被锁招式，恢复后补提示未展示招式", function()
    host, rt = make_server_with_added_blade()
    session = make_pump_client(host, rt, 1922, 1080)
    host:set_player_position("p1", 120.0, 2.0, 120.0)
    host:set_player_position("p2", -150.0, 2.0, -150.0)
    host:set_player_position("p3", 160.0, 2.0, -160.0)
    CombatTestHelpers.gm_upgrade(rt, "p3", "cnt", 2)

    local cast = rt:on_intent("p1", {
      kind = Config.INTENT_KIND.USE_BLADE_SKILL,
      skillId = Config.BLADE_SKILL.EXPAND,
    })
    assert.is_true(cast.used, "前置条件：先在远离目标处发动扩张使其进入冷却")

    place_at_distance(host, "p2", 120.0, 120.0, 4.5)
    place_at_distance(host, "p3", 120.0, 120.0, 3.8)
    session.stepAndPump(2)
    assert.is_false(session.fx.byName.panel_skillHint.Visible, "扩张冷却中且互斥锁定收刀时不应弹任一提示")
    local duringBoth = rt:get_player_snapshot("p1").tutorial
    assert.is_false(duringBoth.hintExpandShown)
    assert.is_false(duringBoth.hintDefenseShown)

    advance_clock(host, rt, 2.2)
    host:set_player_position("p1", 120.0, 2.0, 120.0)
    place_at_distance(host, "p2", 120.0, 120.0, 4.5)
    place_at_distance(host, "p3", 120.0, 120.0, 3.8)
    session.stepAndPump(1)
    assert.is_true(session.fx.byName.panel_skillHint.Visible)
    assert.is_true(session.fx.byName.label_skillHint.Text:find("收刀", 1, true) ~= nil)
    local afterLock = rt:get_player_snapshot("p1").tutorial
    assert.is_true(afterLock.hintDefenseShown)
    assert.is_false(afterLock.hintExpandShown)

    place_at_distance(host, "p3", 120.0, 120.0, 40.0)
    host:set_player_position("p1", 120.0, 2.0, 120.0)
    place_at_distance(host, "p2", 120.0, 120.0, 4.5)
    session.stepAndPump(1)
    assert.is_false(session.fx.byName.panel_skillHint.Visible, "收刀情境消失且扩张仍冷却时不得残留提示")

    advance_clock(host, rt, 8.0)
    host:set_player_position("p1", 120.0, 2.0, 120.0)
    place_at_distance(host, "p2", 120.0, 120.0, 4.5)
    session.stepAndPump(1)
    assert.is_true(session.fx.byName.panel_skillHint.Visible)
    assert.is_true(session.fx.byName.label_skillHint.Text:find("扩张", 1, true) ~= nil)
    assert.is_true(rt:get_player_snapshot("p1").tutorial.hintExpandShown)
  end)

  it("发动对应招式或收到不可用 HUD 时立即隐藏提示，不依赖迟到的教学消息", function()
    host, rt = make_server_with_added_blade()
    session = make_pump_client(host, rt, 1922, 1080)
    host:set_player_position("p1", 120.0, 2.0, 120.0)
    place_at_distance(host, "p2", 120.0, 120.0, 4.5)
    session.stepAndPump(2)
    assert.is_true(session.fx.byName.panel_skillHint.Visible)

    session.fx.byName.btn_skillExpand.OnClicked:Fire("p1")
    session.pump()
    local hudAfterCast = Protocol.build_hud_payload(rt.players.p1, host.ports.clock.now())
    assert.is_false(hudAfterCast.canUseExpand)
    session.stepAndPump(2)
    assert.is_false(session.fx.byName.panel_skillHint.Visible, "触屏发动扩张后提示应及时隐藏")
    assert.is_nil(find_last_ui_message(host, "p1", "tutorial_progress").skillHint)
    assert.is_true(rt:get_player_snapshot("p1").tutorial.hintExpandShown)

    advance_clock(host, rt, 8.2)
    park_bystanders(host, {})
    host:set_player_position("p1", 120.0, 2.0, 120.0)
    place_at_distance(host, "p3", 120.0, 120.0, 3.8)
    session.stepAndPump(2)
    assert.is_true(session.fx.byName.panel_skillHint.Visible)
    assert.is_true(rt:get_player_snapshot("p1").tutorial.hintDefenseShown)

    local now = host.ports.clock.now() + DT
    host:set_time(now)
    rt.players.p1.stunEnd = 0.0
    local stunRes = StateMatrix.apply_stun(rt.players.p1, 3.0, now)
    assert.is_true(stunRes.applied)
    SyncBroadcast.sync_player(rt, rt.players.p1, now)
    SyncBroadcast.send_hud(rt, rt.players.p1, now)
    session.pump()
    assert.is_false(session.fx.byName.panel_skillHint.Visible, "HUD 报告眩晕/不可发动时应立即收起提示")
  end)

  it("保护中与眩晕中不提示被禁招式，保护/眩晕结束后在合适情境补提示未展示招式", function()
    host, rt = make_server_with_added_blade()
    session = make_pump_client(host, rt, 1922, 1080)
    host:set_player_position("p1", 120.0, 2.0, 120.0)
    place_at_distance(host, "p2", 120.0, 120.0, 4.5)

    StateMatrix.apply_protected(rt.players.p1, 3.0, host.ports.clock.now())
    session.stepAndPump(2)
    assert.is_false(session.fx.byName.panel_skillHint.Visible, "保护中不得提示扩张")
    assert.is_false(rt:get_player_snapshot("p1").tutorial.hintExpandShown)

    advance_clock(host, rt, 3.2)
    host:set_player_position("p1", 120.0, 2.0, 120.0)
    place_at_distance(host, "p2", 120.0, 120.0, 4.5)
    session.stepAndPump(1)
    assert.is_true(session.fx.byName.panel_skillHint.Visible, "保护结束后仍处扩张情境应补提示")
    assert.is_true(rt:get_player_snapshot("p1").tutorial.hintExpandShown)

    CombatTestHelpers.gm_upgrade(rt, "p3", "cnt", 2)
    place_at_distance(host, "p2", 120.0, 120.0, 40.0)
    place_at_distance(host, "p3", 120.0, 120.0, 3.8)
    StateMatrix.apply_stun(rt.players.p1, 3.0, host.ports.clock.now())
    session.stepAndPump(2)
    assert.is_false(session.fx.byName.panel_skillHint.Visible, "眩晕中不得提示不可发动招式")
    assert.is_false(rt:get_player_snapshot("p1").tutorial.hintDefenseShown)

    advance_clock(host, rt, 3.2)
    host:set_player_position("p1", 120.0, 2.0, 120.0)
    place_at_distance(host, "p3", 120.0, 120.0, 3.8)
    session.stepAndPump(1)
    assert.is_true(session.fx.byName.panel_skillHint.Visible, "眩晕恢复后应收刀情境补提示未展示的收刀")
    assert.is_true(session.fx.byName.label_skillHint.Text:find("收刀", 1, true) ~= nil)
    assert.is_true(rt:get_player_snapshot("p1").tutorial.hintDefenseShown)
  end)

  it("全碎时不提示，重铸恢复刀阵后仍可补提示", function()
    host, rt = make_server_with_added_blade()
    session = make_pump_client(host, rt, 1922, 1080)
    host:set_player_position("p1", 120.0, 2.0, 120.0)
    CombatTestHelpers.gm_break_all_blades(rt, "p1")
    place_at_distance(host, "p3", 120.0, 120.0, 3.8)
    session.stepAndPump(2)
    assert.is_false(session.fx.byName.panel_skillHint.Visible, "全碎时不得提示")
    assert.is_false(rt:get_player_snapshot("p1").tutorial.hintExpandShown)
    assert.is_false(rt:get_player_snapshot("p1").tutorial.hintDefenseShown)

    advance_clock(host, rt, Config.REFORGE_DURATION + 0.2)
    session.stepAndPump(2)
    local snap = rt:get_player_snapshot("p1")
    assert.is_true(snap.aliveBladeCount >= 1, "前置条件：重铸后已恢复存活刀")
    host:set_player_position("p1", 120.0, 2.0, 120.0)
    place_at_distance(host, "p2", 120.0, 120.0, 5.2)
    host:set_player_position("p3", 160.0, 2.0, -160.0)
    session.stepAndPump(1)
    assert.is_true(session.fx.byName.panel_skillHint.Visible)
    assert.is_true(rt:get_player_snapshot("p1").tutorial.hintExpandShown)
  end)

  it("劣势距离（敌耐久明显更高且逼近刀阵）优先提示收刀而非扩张", function()
    host, rt = make_server_with_added_blade()
    session = make_pump_client(host, rt, 1922, 1080)
    CombatTestHelpers.gm_upgrade(rt, "p2", "cnt", 2)
    host:set_player_position("p1", 120.0, 2.0, 120.0)
    place_at_distance(host, "p2", 120.0, 120.0, 4.5)
    session.stepAndPump(2)
    assert.is_true(session.fx.byName.panel_skillHint.Visible)
    assert.is_true(session.fx.byName.label_skillHint.Text:find("收刀", 1, true) ~= nil)
    assert.is_true(rt:get_player_snapshot("p1").tutorial.hintDefenseShown)
    assert.is_false(rt:get_player_snapshot("p1").tutorial.hintExpandShown)
  end)

  it("阵亡时不提示且当前提示立即清理，复活后未展示的另一招仍可触发", function()
    host, rt = make_server_with_added_blade()
    session = make_pump_client(host, rt, 1922, 1080)
    host:set_player_position("p1", 120.0, 2.0, 120.0)
    place_at_distance(host, "p2", 120.0, 120.0, 4.5)
    session.stepAndPump(2)
    assert.is_true(session.fx.byName.panel_skillHint.Visible)

    CombatTestHelpers.gm_kill_self(rt, "p1")
    session.stepAndPump(2)
    assert.is_false(session.fx.byName.panel_skillHint.Visible, "阵亡后提示必须收起不残留")

    local guard = 0
    while rt:get_player_snapshot("p1").state ~= Config.PLAYER_STATE.ALIVE and guard < 600 do
      guard = guard + 1
      host:set_player_position("p2", -150.0, 2.0, -150.0)
      host:tick_frames(rt, 1, DT)
      session.pump()
    end
    assert.are.equal(Config.PLAYER_STATE.ALIVE, rt:get_player_snapshot("p1").state)
    advance_clock(host, rt, 6.0)
    local px, _, pz = host.ports.world.get_player_position("p1")
    host:set_player_position("p1", px, 2.0, pz)
    place_at_distance(host, "p3", px, pz, 3.8)
    host:set_player_position("p2", px + 50.0, 2.0, pz)
    session.stepAndPump(2)
    assert.is_true(session.fx.byName.panel_skillHint.Visible)
    assert.is_true(session.fx.byName.label_skillHint.Text:find("收刀", 1, true) ~= nil)
    assert.is_true(rt:get_player_snapshot("p1").tutorial.hintDefenseShown)
  end)
end)

local ASPECTS = {
  { "4:3 real", 1920, 1441 },
  { "4:3 ref", 1440, 1080 },
  { "4:3 small", 1024, 768 },
  { "16:10 real", 1920, 1199 },
  { "16:10 ref", 1728, 1080 },
  { "16:10 sm", 1280, 800 },
  { "16:9 real", 1922, 1080 },
  { "16:9 ref", 1920, 1080 },
  { "16:9 720p", 1280, 720 },
  { "19:9 real", 2280, 1080 },
  { "20:9 real", 2402, 1080 },
  { "20:9 ref", 2400, 1080 },
  { "free 1.45", 1920, 1324 },
  { "free 1.50", 1920, 1280 },
  { "free 1.85", 2000, 1080 },
  { "free 2.33", 2520, 1080 },
}

describe("issue-246 招式情境提示：多画幅避让与触屏/键盘/道具独立", function()
  local host
  local rt
  local session

  after_each(function()
    ClientInit.Destroy()
    session = nil
    if rt then
      rt:on_close()
    end
    host = nil
    rt = nil
  end)

  it("双提示跨 16 种画幅原地重排跟随对应圆钮、零新建零查找且不遮原生操作与系统栏", function()
    host, rt = make_server_with_added_blade()
    session = make_pump_client(host, rt, 1922, 1080)
    local fx = session.fx

    local function assertGeometry(btnName, tag, sw, sh)
      local panel = fx.byName.panel_skillHint
      local label = fx.byName.label_skillHint
      assert.is_true(panel.Visible, tag .. " 提示面板应可见")
      assert.is_true(label.Visible, tag .. " 提示文本应可见")
      assert.is_false(panel.TouchEnabled)
      assert.is_false(panel.SwallowTouchEnabled)
      assert.is_false(label.TouchEnabled)

      local hintRect = RelayoutEnv.compute_screen_rect(panel, fx.rootNode)
      local labelRect = RelayoutEnv.compute_screen_rect(label, fx.rootNode)
      local btnRect = RelayoutEnv.compute_screen_rect(fx.byName[btnName], fx.rootNode)
      local layout = UiLayout.Compute(sw, sh)
      local z = layout.zones
      assert.is_true(hintRect.w > 40 and hintRect.h >= 20, tag .. " 提示尺寸应可读")
      assert.is_true(label.FontSize >= 10, tag .. " 提示字号不小于 10")
      assert.is_true(math.abs(hintRect.cx - btnRect.cx) <= 140, tag .. " 提示应跟随对应圆钮水平位置")
      assert.is_true(hintRect.y1 >= btnRect.y2 - 2, tag .. " 提示应位于对应圆钮上方且不压按钮")
      assert.is_true(labelRect.x1 >= hintRect.x1 - 1 and labelRect.x2 <= hintRect.x2 + 1, tag .. " 文本应在提示框水平内")
      assert.is_true(labelRect.y1 >= hintRect.y1 - 1 and labelRect.y2 <= hintRect.y2 + 1, tag .. " 文本应在提示框垂直内")

      local function zoneRect(r)
        return { x1 = r.cx - r.w * 0.5, y1 = r.cy - r.h * 0.5, x2 = r.cx + r.w * 0.5, y2 = r.cy + r.h * 0.5 }
      end
      local obstacles = {
        centerClear = z.centerClear,
        topLeftSys = z.topLeftSys,
        topRightSys = z.topRightSys,
        rightSysRail = z.rightSysRail,
        joystick = z.joystick,
        jump = z.jump,
        jumpCore = zoneRect(z.jumpCore),
        rollCore = zoneRect(z.rollCore),
        rushCore = zoneRect(z.rushCore),
        btnExpand = RelayoutEnv.compute_screen_rect(fx.byName.btn_skillExpand, fx.rootNode),
        btnDefense = RelayoutEnv.compute_screen_rect(fx.byName.btn_skillDefense, fx.rootNode),
        btnUseItem = RelayoutEnv.compute_screen_rect(fx.byName.btn_useHeldItem, fx.rootNode),
        statsGrid = RelayoutEnv.compute_screen_rect(fx.byName.panel_statsGrid, fx.rootNode),
      }
      for name, rect in pairs(obstacles) do
        assert.are.equal(0.0, overlap_area(hintRect, rect), tag .. " 不得遮挡 " .. name)
      end
    end

    host:set_player_position("p1", 120.0, 2.0, 120.0)
    place_at_distance(host, "p2", 120.0, 120.0, 4.5)
    session.stepAndPump(2)
    assert.is_true(fx.byName.label_skillHint.Text:find("扩张", 1, true) ~= nil)

    for _, item in ipairs(ASPECTS) do
      local tag, sw, sh = item[1], item[2], item[3]
      local createdBefore = #fx.created
      fx.reset_find_count()
      fx.set_device_resolution(sw, sh)
      session.pump()
      assert.are.equal(createdBefore, #fx.created, tag .. " 重排不得新建节点")
      assert.are.equal(0, fx.get_find_count(), tag .. " 重排不得触发 FindFirstChild")
      assertGeometry("btn_skillExpand", "扩张-" .. tag, sw, sh)
    end

    fx.set_device_resolution(1922, 1080)
    session.pump()
    place_at_distance(host, "p2", 120.0, 120.0, 40.0)
    place_at_distance(host, "p3", 120.0, 120.0, 40.0)
    session.stepAndPump(2)
    assert.is_false(fx.byName.panel_skillHint.Visible, "对手离开后原扩张提示应先收起")
    CombatTestHelpers.gm_upgrade(rt, "p3", "cnt", 2)
    place_at_distance(host, "p3", 120.0, 120.0, 3.8)
    session.stepAndPump(2)
    assert.is_true(fx.byName.label_skillHint.Text:find("收刀", 1, true) ~= nil)

    for _, item in ipairs(ASPECTS) do
      local tag, sw, sh = item[1], item[2], item[3]
      local createdBefore = #fx.created
      fx.reset_find_count()
      fx.set_device_resolution(sw, sh)
      session.pump()
      assert.are.equal(createdBefore, #fx.created, tag .. " 重排不得新建节点")
      assert.are.equal(0, fx.get_find_count(), tag .. " 重排不得触发 FindFirstChild")
      assertGeometry("btn_skillDefense", "收刀-" .. tag, sw, sh)
    end
  end)

  it("提示展示期间触屏双招式、Q/R 键盘与 E 道具均独立可用且互不替代", function()
    host, rt = make_server_with_added_blade()
    CombatTestHelpers.gm_give_item(rt, "p1", Config.HELD_ITEM.SNOWBALL)
    session = make_pump_client(host, rt, 1922, 1080)
    local fx = session.fx
    local uis = fx.env.game:GetService("UserInputService")

    host:set_player_position("p1", 120.0, 2.0, 120.0)
    place_at_distance(host, "p2", 120.0, 120.0, 4.5)
    session.stepAndPump(2)
    assert.is_true(fx.byName.panel_skillHint.Visible, "触屏点击前扩张提示应展示")

    fx.byName.btn_skillExpand.OnClicked:Fire("p1")
    session.stepAndPump(6)
    local hudAfterTouch = Protocol.build_hud_payload(rt.players.p1, host.ports.clock.now())
    assert.is_near(5.0, rt.players.p1.stats.bladeLength, 1e-4, "触屏扩张圆钮应正常发动到 +3m")
    assert.is_true(hudAfterTouch.expandCdRemain > 9.0)
    assert.is_near(0.0, hudAfterTouch.defenseCdRemain, 1e-6, "扩张不得影响收刀冷却")
    assert.is_false(fx.byName.panel_skillHint.Visible, "扩张发动后提示收起")
    assert.are.equal(Config.HELD_ITEM.SNOWBALL, rt.players.p1.heldItem, "触屏扩张不得消耗道具")

    advance_clock(host, rt, 2.2)
    session.pump()
    uis.InputBegan:Fire({ KeyCode = fx.env.Enums.KeyCode.E }, false)
    session.stepAndPump(2)
    local hudAfterE = Protocol.build_hud_payload(rt.players.p1, host.ports.clock.now())
    assert.are.equal("", rt.players.p1.heldItem, "E 键应独立释放手持道具")
    assert.is_true(hudAfterE.expandCdRemain > 0.0, "E 释放道具不得重置扩张冷却")
    assert.is_near(0.0, hudAfterE.defenseCdRemain, 1e-6, "E 释放道具不得触发收刀")

    park_bystanders(host, {})
    host:set_player_position("p1", 120.0, 2.0, 120.0)
    CombatTestHelpers.gm_upgrade(rt, "p3", "cnt", 2)
    place_at_distance(host, "p3", 120.0, 120.0, 3.8)
    session.stepAndPump(2)
    assert.is_true(fx.byName.panel_skillHint.Visible, "R 按下前收刀提示应展示")
    assert.is_true(fx.byName.label_skillHint.Text:find("收刀", 1, true) ~= nil)

    uis.InputBegan:Fire({ KeyCode = fx.env.Enums.KeyCode.R }, false)
    session.stepAndPump(6)
    local hudAfterR = Protocol.build_hud_payload(rt.players.p1, host.ports.clock.now())
    assert.is_true(hudAfterR.defenseCdRemain > 14.0, "R 键应独立发动收刀并进入 15s 冷却")
    assert.is_near(1.2, rt.players.p1.stats.bladeLength, 1e-3, "R 收刀后刀长应收至正常值 60%")
    assert.is_false(fx.byName.panel_skillHint.Visible, "R 发动收刀后提示收起")
    assert.is_true(hudAfterR.expandCdRemain > 0.0, "R 收刀不应清空仍在倒计时的扩张冷却")
    assert.is_true(hudAfterR.expandCdRemain < 10.0, "R 收刀不得重置扩张冷却")

    advance_clock(host, rt, 8.0)
    session.pump()
    local expandBeforeQ = Protocol.build_hud_payload(rt.players.p1, host.ports.clock.now()).expandCdRemain
    assert.is_near(0.0, expandBeforeQ, 1e-6, "前置条件：Q 按下前扩张冷却已结束")
    uis.InputBegan:Fire({ KeyCode = fx.env.Enums.KeyCode.Q }, false)
    session.stepAndPump(4)
    local hudAfterQ = Protocol.build_hud_payload(rt.players.p1, host.ports.clock.now())
    assert.is_true(hudAfterQ.expandCdRemain > 9.0, "Q 键应独立再次发动扩张")
    assert.is_true(hudAfterQ.defenseCdRemain < Config.BLADE_DEFENSE_COOLDOWN - 5.0, "Q 扩张不得刷新收刀冷却")
  end)
end)
