local Config = require("common.kernel.api").Config
local FakeHost = require("tests.support.fake_host")
local Runtime = require("server.app.api").Runtime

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

local function find_ui_events(host, userId, kind, eventName)
  local found = {}
  for _, msg in ipairs(host:get_ui_messages()) do
    if (msg.target == userId or msg.userId == userId)
      and type(msg.payload) == "table"
      and msg.payload.kind == kind
      and (eventName == nil or msg.payload.event == eventName)
    then
      found[#found + 1] = msg.payload
    end
  end
  return found
end

describe("blade100 新手教学基础 (#240 tutorial_base)", function()
  it("新玩家进房进入移动教学并获得 20 秒累计保护与教学进度消息", function()
    local host = FakeHost.new({ start_time = 10.0, seed = 24001 })
    local rt = Runtime.new(host.ports)

    assert.is_true(rt:on_player_join("p1", "Newbie"))

    local snap = rt:get_player_snapshot("p1")
    assert.is_table(snap.tutorial)
    assert.are.equal("active", snap.tutorial.status)
    assert.are.equal("move", snap.tutorial.step)
    assert.is_near(20.0, snap.tutorial.protectionRemain, 1e-6)
    assert.is_false(snap.tutorial.rewardClaimed)
    assert.is_true(snap.isProtected)
    assert.is_near(10.0 + 20.0, snap.protectedEnd, 1e-6)

    local progress = find_last_ui_message(host, "p1", "tutorial_progress")
    assert.is_not_nil(progress)
    assert.are.equal("active", progress.status)
    assert.are.equal("move", progress.step)
    assert.is_near(20.0, progress.protectionRemain, 1e-6)
    assert.is_true(progress.canSkip)
    assert.is_true(progress.active)
    assert.is_false(progress.finished)
    assert.is_string(progress.hint)
  end)

  it("静止不完成移动步骤，真实位移后给出完成反馈并记录下一步", function()
    local host = FakeHost.new({ start_time = 10.0, seed = 24002 })
    local rt = Runtime.new(host.ports)
    assert.is_true(rt:on_player_join("p1", "Newbie"))

    host:tick_frames(rt, 30, DT)
    local stillSnap = rt:get_player_snapshot("p1")
    assert.are.equal("move", stillSnap.tutorial.step)
    assert.is_near(19.0, stillSnap.tutorial.protectionRemain, 1e-6)
    assert.are.equal(0, #find_ui_events(host, "p1", "tutorial_progress", "step_completed"))

    host.ports.world.move_player("p1", 1.0, 0.0)
    host:tick_frames(rt, 1, DT)
    host:step_physics(DT, rt)
    host:tick_frames(rt, 1, DT)

    local movedSnap = rt:get_player_snapshot("p1")
    assert.are.equal("break_ice", movedSnap.tutorial.step)
    assert.is_true(movedSnap.tutorial.protectionRemain > 18.0)
    local completed = find_ui_events(host, "p1", "tutorial_progress", "step_completed")
    assert.is_true(#completed >= 1)
    local last = completed[#completed]
    assert.are.equal("move", last.completedStep)
    assert.are.equal("break_ice", last.nextStep)
    assert.is_string(last.feedback)
    assert.are.equal("break_ice", last.step)
  end)

  it("跳过教学切到 skipped 并回到正常出生保护，重复跳过不重置保护", function()
    local host = FakeHost.new({ start_time = 10.0, seed = 24003 })
    local rt = Runtime.new(host.ports)
    assert.is_true(rt:on_player_join("p1", "Newbie"))
    host:tick_frames(rt, 60, DT)

    local skip = rt:on_intent("p1", { kind = Config.INTENT_KIND.SKIP_TUTORIAL })
    assert.is_true(skip.handled)
    assert.is_true(skip.ok)
    local skipNow = host.ports.clock.now()
    local snap = rt:get_player_snapshot("p1")
    assert.are.equal("skipped", snap.tutorial.status)
    assert.is_true(snap.tutorial.finished)
    assert.is_false(snap.tutorial.active)
    assert.are.equal(0.0, snap.tutorial.protectionRemain)
    assert.is_true(snap.isProtected)
    assert.is_near(skipNow + Config.SPAWN_PROTECTED_DURATION, snap.protectedEnd, 1e-6)

    local progress = find_last_ui_message(host, "p1", "tutorial_progress")
    assert.is_not_nil(progress)
    assert.are.equal("skipped", progress.status)
    assert.are.equal("skipped", progress.event)
    assert.is_false(progress.canSkip)
    assert.is_true(progress.finished)
    assert.is_false(progress.active)

    host:tick_frames(rt, 30, DT)
    local beforeSecondSkip = host.ports.clock.now()
    local second = rt:on_intent("p1", { kind = Config.INTENT_KIND.SKIP_TUTORIAL })
    assert.is_false(second.ok)
    assert.are.equal("not_active", second.reason)
    local afterSecond = rt:get_player_snapshot("p1")
    assert.is_near(17.0, afterSecond.protectedEnd, 1e-6)
    assert.is_near(4.0, afterSecond.protectedEnd - beforeSecondSkip, 1e-6)
  end)

  it("教学保护最长 20 秒，到期后解除保护但教学步骤保持进行", function()
    local host = FakeHost.new({ start_time = 10.0, seed = 24004 })
    local rt = Runtime.new(host.ports)
    assert.is_true(rt:on_player_join("p1", "Newbie"))

    host:tick_frames(rt, 570, DT)
    local nearEnd = rt:get_player_snapshot("p1")
    assert.is_true(nearEnd.isProtected)
    assert.is_true(nearEnd.tutorial.protectionRemain > 0.0)
    assert.is_near(1.0, nearEnd.tutorial.protectionRemain, 1e-4)
    assert.are.equal(0, #find_ui_events(host, "p1", "tutorial_progress", "protection_expired"))

    host:tick_frames(rt, 30, DT)
    local ended = rt:get_player_snapshot("p1")
    assert.is_false(ended.isProtected)
    assert.are.equal(0.0, ended.tutorial.protectionRemain)
    assert.are.equal("active", ended.tutorial.status)
    assert.are.equal("move", ended.tutorial.step)
    local expired = find_ui_events(host, "p1", "tutorial_progress", "protection_expired")
    assert.are.equal(1, #expired)
    assert.are.equal(0.0, expired[1].protectionRemain)
    assert.is_true(expired[1].active)
    assert.are.equal("move", expired[1].step)
  end)

  it("教学保护期间双方互不受伤不拼刀，但可正常拾取掉落物与挥刀破冰", function()
    local host = FakeHost.new({ start_time = 10.0, seed = 24005 })
    local rt = Runtime.new(host.ports, { aiEnabled = true, targetPopulation = 0, maxBots = 4 })
    assert.is_true(rt:on_player_join("p1", "Newbie"))
    assert.is_true(rt:on_player_join("p2", "Skipper"))
    assert.is_true(rt:on_intent("p2", { kind = Config.INTENT_KIND.SKIP_TUTORIAL }).ok)

    host:tick_frames(rt, 180, DT)
    local now = host.ports.clock.now()
    local p1Snap = rt:get_player_snapshot("p1")
    local p2Snap = rt:get_player_snapshot("p2")
    assert.is_true(p1Snap.isProtected)
    assert.is_near(14.0, p1Snap.tutorial.protectionRemain, 1e-4)
    assert.is_false(p2Snap.isProtected)

    host:set_player_position("p2", 0.0, Config.SPAWN_DEFAULT_Y, -35.0)
    host:set_player_position("p1", 2.0, Config.SPAWN_DEFAULT_Y, -35.0)
    local p1HpBefore = p1Snap.health
    local p2HpBefore = p2Snap.health
    local p1BladesBefore = { p1Snap.blades[1], p1Snap.blades[2] }
    local p2BladesBefore = { p2Snap.blades[1], p2Snap.blades[2] }
    for _ = 1, 12 do
      host:set_player_position("p2", 0.0, Config.SPAWN_DEFAULT_Y, -35.0)
      host:set_player_position("p1", 2.0, Config.SPAWN_DEFAULT_Y, -35.0)
      host:tick_frames(rt, 1, DT)
    end
    local p1After = rt:get_player_snapshot("p1")
    local p2After = rt:get_player_snapshot("p2")
    assert.are.equal(p1HpBefore, p1After.health)
    assert.are.equal(p2HpBefore, p2After.health)
    assert.same(p1BladesBefore, p1After.blades)
    assert.same(p2BladesBefore, p2After.blades)
    assert.is_true(p1After.isProtected)

    local px, py, pz = host.ports.world.get_player_position("p1")
    local drop = rt.arena:spawn_drop({
      source = "gm",
      rewardKind = "upgrade",
      rewardId = "blade_level",
      rewardType = Config.UPGRADE_TYPE.BLADE_LEVEL,
      originX = px,
      originZ = pz,
      x = px,
      y = py,
      z = pz,
      pickupLockSec = 0.0,
      ttlSec = 30.0,
    }, now)
    assert.is_not_nil(drop)
    host:set_player_position("p1", px, py, pz)
    host:tick_frames(rt, 2, DT)
    assert.is_nil(rt.arena:get_drop_view()[drop.id], "教学保护期间应可拾取掉落物")
    assert.is_true(rt:get_player_snapshot("p1").runStats.lv >= 1)

    local targetIce = rt.arena:spawn_gm_ice(
      Config.ICE_KIND.NORMAL,
      0.0,
      Config.SPAWN_DEFAULT_Y,
      -45.0,
      host.ports.clock.rand,
      host.ports.clock.now()
    )
    assert.is_not_nil(targetIce)
    local iceId = targetIce.id
    local iceHpBefore = targetIce.hp
    local hitObserved = false
    for _ = 1, 45 do
      host:set_player_position("p1", targetIce.x - 2.2, targetIce.y, targetIce.z)
      host:tick_frames(rt, 1, DT)
      local cur = rt.arena:get_ice_view()[iceId]
      if cur == nil or cur.hp < iceHpBefore then
        hitObserved = true
        break
      end
    end
    assert.is_true(hitObserved, "教学保护期间应可挥刀破冰")
    assert.is_true(rt:get_player_snapshot("p1").isProtected)
  end)

  it("离开后跨房间续接当前步骤与剩余保护，不重置 20 秒", function()
    local host = FakeHost.new({ start_time = 10.0, seed = 24006 })
    local rt = Runtime.new(host.ports)
    assert.is_true(rt:on_player_join("p1", "Newbie"))
    host:tick_frames(rt, 30, DT)
    host.ports.world.move_player("p1", 1.0, 0.0)
    host:tick_frames(rt, 1, DT)
    host:step_physics(DT, rt)
    host:tick_frames(rt, 1, DT)
    local beforeLeave = rt:get_player_snapshot("p1")
    assert.are.equal("break_ice", beforeLeave.tutorial.step)
    local savedRemain = beforeLeave.tutorial.protectionRemain
    assert.is_near(18.9333, savedRemain, 1e-3)

    rt:on_player_leave("p1")
    local saves = host:get_perm_save_calls()
    assert.is_true(#saves >= 1)
    local savedRecord = saves[#saves].data
    assert.is_table(savedRecord.tutorial)
    assert.are.equal("active", savedRecord.tutorial.status)
    assert.are.equal("break_ice", savedRecord.tutorial.step)
    assert.is_near(savedRemain, savedRecord.tutorial.protectionRemain, 1e-6)
    assert.is_false(savedRecord.tutorial.rewardClaimed)

    local rt2 = Runtime.new(host.ports)
    assert.is_true(rt2:on_player_join("p1", "Newbie"))
    local rejoinNow = host.ports.clock.now()
    local joined = rt2:get_player_snapshot("p1")
    assert.are.equal("active", joined.tutorial.status)
    assert.are.equal("break_ice", joined.tutorial.step)
    assert.is_near(savedRemain, joined.tutorial.protectionRemain, 1e-6)
    assert.is_true(joined.isProtected)
    assert.is_near(rejoinNow + savedRemain, joined.protectedEnd, 1e-6)

    host:tick_frames(rt2, 30, DT)
    local afterSecond = rt2:get_player_snapshot("p1")
    assert.are.equal("break_ice", afterSecond.tutorial.step)
    assert.is_near(savedRemain - 1.0, afterSecond.tutorial.protectionRemain, 1e-4)
    assert.is_true(afterSecond.tutorial.protectionRemain < 19.0)
  end)

  it("已保存的步骤、剩余保护与一次性奖励领取状态随读档恢复并继续持久化", function()
    local host = FakeHost.new({
      start_time = 50.0,
      seed = 24007,
      perm_storage = {
        p1 = {
          version = 1,
          permStats = {},
          tutorial = {
            status = "active",
            step = "pickup",
            protectionRemain = 7.5,
            rewardClaimed = true,
          },
        },
      },
    })
    local rt = Runtime.new(host.ports)
    assert.is_true(rt:on_player_join("p1", "Returning"))
    local snap = rt:get_player_snapshot("p1")
    assert.are.equal("active", snap.tutorial.status)
    assert.are.equal("pickup", snap.tutorial.step)
    assert.is_near(7.5, snap.tutorial.protectionRemain, 1e-6)
    assert.is_true(snap.tutorial.rewardClaimed)
    assert.is_near(57.5, snap.protectedEnd, 1e-6)

    host:tick_frames(rt, 30, DT)
    local afterTick = rt:get_player_snapshot("p1")
    assert.is_near(6.5, afterTick.tutorial.protectionRemain, 1e-4)
    rt:on_player_leave("p1")
    local saves = host:get_perm_save_calls()
    local saved = saves[#saves].data.tutorial
    assert.is_table(saved)
    assert.are.equal("pickup", saved.step)
    assert.is_near(6.5, saved.protectionRemain, 1e-4)
    assert.is_true(saved.rewardClaimed)

    local rt2 = Runtime.new(host.ports)
    assert.is_true(rt2:on_player_join("p1", "Returning"))
    local reloaded = rt2:get_player_snapshot("p1")
    assert.are.equal("pickup", reloaded.tutorial.step)
    assert.is_near(6.5, reloaded.tutorial.protectionRemain, 1e-4)
    assert.is_true(reloaded.tutorial.rewardClaimed)
  end)

  it("阵亡期间暂停消耗保护，复活后续接剩余保护与当前步骤", function()
    local host = FakeHost.new({ start_time = 10.0, seed = 24008 })
    local rt = Runtime.new(host.ports)
    assert.is_true(rt:on_player_join("p1", "Newbie"))
    host:tick_frames(rt, 30, DT)
    host.ports.world.move_player("p1", 1.0, 0.0)
    host:tick_frames(rt, 1, DT)
    host:step_physics(DT, rt)
    host:tick_frames(rt, 1, DT)
    local beforeDeath = rt:get_player_snapshot("p1")
    assert.are.equal("break_ice", beforeDeath.tutorial.step)
    local remainAtDeath = beforeDeath.tutorial.protectionRemain

    assert.is_true(rt:on_gm_command("p1", { action = "kill_self" }, true).ok)
    host:tick_frames(rt, 1, DT)
    local deadSnap = rt:get_player_snapshot("p1")
    assert.are.equal(Config.PLAYER_STATE.DEAD, deadSnap.state)
    assert.is_near(remainAtDeath, deadSnap.tutorial.protectionRemain, 1e-6)
    host:tick_frames(rt, 60, DT)
    local stillDead = rt:get_player_snapshot("p1")
    assert.are.equal(Config.PLAYER_STATE.DEAD, stillDead.state)
    assert.is_near(remainAtDeath, stillDead.tutorial.protectionRemain, 1e-6)
    assert.are.equal("break_ice", stillDead.tutorial.step)

    local guard = 0
    while rt:get_player_snapshot("p1").state ~= Config.PLAYER_STATE.ALIVE and guard < 600 do
      guard = guard + 1
      host:tick_frames(rt, 1, DT)
    end
    local respawned = rt:get_player_snapshot("p1")
    assert.are.equal(Config.PLAYER_STATE.ALIVE, respawned.state)
    assert.are.equal("active", respawned.tutorial.status)
    assert.are.equal("break_ice", respawned.tutorial.step)
    assert.is_near(remainAtDeath, respawned.tutorial.protectionRemain, 1e-4)
    assert.is_true(respawned.isProtected)
    assert.is_near(host.ports.clock.now() + remainAtDeath, respawned.protectedEnd, 1e-4)

    host:tick_frames(rt, 30, DT)
    local afterRespawn = rt:get_player_snapshot("p1")
    assert.is_near(remainAtDeath - 1.0, afterRespawn.tutorial.protectionRemain, 1e-4)
  end)

  it("旧档已有永久强化时默认跳过教学，主动重学只发提示且不延长保护", function()
    local host = FakeHost.new({
      start_time = 30.0,
      seed = 24009,
      perm_storage = {
        p1 = {
          version = 1,
          permStats = { lv = 2 },
        },
      },
    })
    local rt = Runtime.new(host.ports)
    assert.is_true(rt:on_player_join("p1", "Veteran"))
    local joined = rt:get_player_snapshot("p1")
    assert.are.equal("skipped", joined.tutorial.status)
    assert.is_true(joined.tutorial.skipped)
    assert.is_true(joined.tutorial.finished)
    assert.is_false(joined.tutorial.active)
    assert.are.equal(0.0, joined.tutorial.protectionRemain)
    assert.is_near(35.0, joined.protectedEnd, 1e-6)
    assert.is_true(joined.isProtected)

    local saveCountBefore = #host:get_perm_save_calls()
    local relearn = rt:on_intent("p1", { kind = Config.INTENT_KIND.RELEARN_TUTORIAL })
    assert.is_true(relearn.handled)
    assert.is_true(relearn.ok)
    assert.is_true(relearn.hintOnly)
    assert.are.equal("hint_only", relearn.reason)
    local afterRelearn = rt:get_player_snapshot("p1")
    assert.are.equal("skipped", afterRelearn.tutorial.status)
    assert.are.equal("move", afterRelearn.tutorial.step)
    assert.are.equal(0.0, afterRelearn.tutorial.protectionRemain)
    assert.is_near(35.0, afterRelearn.protectedEnd, 1e-6)
    assert.are.equal(saveCountBefore, #host:get_perm_save_calls())
    local hint = find_last_ui_message(host, "p1", "tutorial_progress")
    assert.is_not_nil(hint)
    assert.are.equal("relearn_hint", hint.event)
    assert.is_true(hint.hintOnly)
    assert.are.equal("skipped", hint.status)
    assert.is_string(hint.feedback)
    assert.is_true(#hint.feedback > 0)

    host:tick_frames(rt, 30, DT)
    local later = rt:get_player_snapshot("p1")
    assert.is_near(35.0, later.protectedEnd, 1e-6)
    assert.are.equal(0.0, later.tutorial.protectionRemain)
    assert.are.equal("skipped", later.tutorial.status)
  end)

  it("已完成教学的玩家主动重学只给提示并保留完成记录与一次性奖励状态", function()
    local host = FakeHost.new({
      start_time = 40.0,
      seed = 24010,
      perm_storage = {
        p1 = {
          version = 1,
          permStats = { lv = 1 },
          tutorial = {
            status = "completed",
            step = "done",
            protectionRemain = 0.0,
            rewardClaimed = true,
          },
        },
      },
    })
    local rt = Runtime.new(host.ports)
    assert.is_true(rt:on_player_join("p1", "Graduate"))
    local before = rt:get_player_snapshot("p1")
    assert.are.equal("completed", before.tutorial.status)
    assert.are.equal("done", before.tutorial.step)
    assert.is_true(before.tutorial.completed)
    assert.is_true(before.tutorial.rewardClaimed)
    assert.is_near(45.0, before.protectedEnd, 1e-6)

    local relearn = rt:on_intent("p1", { kind = Config.INTENT_KIND.RELEARN_TUTORIAL })
    assert.is_true(relearn.handled)
    assert.is_true(relearn.ok)
    assert.is_true(relearn.hintOnly)
    assert.are.equal("hint_only", relearn.reason)
    local after = rt:get_player_snapshot("p1")
    assert.are.equal("completed", after.tutorial.status)
    assert.are.equal("done", after.tutorial.step)
    assert.is_true(after.tutorial.rewardClaimed)
    assert.is_near(45.0, after.protectedEnd, 1e-6)
    local hint = find_last_ui_message(host, "p1", "tutorial_progress")
    assert.are.equal("relearn_hint", hint.event)
    assert.is_true(hint.hintOnly)
    assert.are.equal("completed", hint.status)
    assert.is_true(hint.rewardClaimed)
    assert.is_string(hint.feedback)
  end)

  it("清空永久强化保留教学完成记录与一次性奖励状态", function()
    local host = FakeHost.new({
      start_time = 60.0,
      seed = 24011,
      perm_storage = {
        p1 = {
          version = 1,
          permStats = { lv = 4 },
          permRespawnCharmCount = 2,
          tutorial = {
            status = "completed",
            step = "done",
            protectionRemain = 0.0,
            rewardClaimed = true,
          },
        },
      },
    })
    local rt = Runtime.new(host.ports)
    assert.is_true(rt:on_player_join("p1", "Graduate"))
    local clear = rt:on_gm_command("p1", { action = "clear_perm_save" }, true)
    assert.is_true(clear.ok)
    local snap = rt:get_player_snapshot("p1")
    assert.are.equal(0, snap.permStats.lv)
    assert.are.equal(0, snap.permRespawnCharmCount)
    assert.are.equal("completed", snap.tutorial.status)
    assert.are.equal("done", snap.tutorial.step)
    assert.is_true(snap.tutorial.rewardClaimed)
    local saves = host:get_perm_save_calls()
    local saved = saves[#saves].data
    assert.are.equal(0, saved.permStats.lv)
    assert.are.equal(0, saved.permRespawnCharmCount)
    assert.are.equal("completed", saved.tutorial.status)
    assert.are.equal("done", saved.tutorial.step)
    assert.is_true(saved.tutorial.rewardClaimed)
  end)

  it("读档失败时教学不可用且不写回覆盖旧档教学或永久强化", function()
    local oldRecord = {
      version = 1,
      permStats = { lv = 3 },
      permRespawnCharmCount = 1,
      tutorial = {
        status = "active",
        step = "break_ice",
        protectionRemain = 12.0,
        rewardClaimed = true,
      },
    }
    local storage = { p1 = oldRecord }
    local host = FakeHost.new({
      start_time = 70.0,
      seed = 24012,
      perm_storage = storage,
    })
    host:set_load_perm_handler(function()
      error("simulated read failure")
    end)
    local rt = Runtime.new(host.ports)
    assert.is_true(rt:on_player_join("p1", "Unlucky"))
    local snap = rt:get_player_snapshot("p1")
    assert.is_true(snap.permLoadFailed)
    assert.are.equal("unavailable", snap.tutorial.status)
    assert.is_false(snap.tutorial.active)
    assert.is_false(snap.tutorial.finished)
    assert.are.equal(0.0, snap.tutorial.protectionRemain)
    assert.is_near(75.0, snap.protectedEnd, 1e-6)

    host:tick_frames(rt, 60, DT)
    local relearn = rt:on_intent("p1", { kind = Config.INTENT_KIND.RELEARN_TUTORIAL })
    assert.is_true(relearn.handled)
    assert.is_true(relearn.ok)
    assert.is_true(relearn.hintOnly)
    local skip = rt:on_intent("p1", { kind = Config.INTENT_KIND.SKIP_TUTORIAL })
    assert.is_false(skip.ok)
    assert.are.equal("not_active", skip.reason)
    rt:on_player_leave("p1")
    assert.are.equal(0, #host:get_perm_save_calls())
    local stored = storage.p1
    assert.are.equal(3, stored.permStats.lv)
    assert.are.equal(1, stored.permRespawnCharmCount)
    assert.are.equal("active", stored.tutorial.status)
    assert.are.equal("break_ice", stored.tutorial.step)
    assert.is_near(12.0, stored.tutorial.protectionRemain, 1e-6)
    assert.is_true(stored.tutorial.rewardClaimed)
  end)

  it("读档失败恢复后按旧档剩余保护续接，不重复延长 20 秒", function()
    local storage = {
      p1 = {
        version = 1,
        permStats = { lv = 3 },
        tutorial = {
          status = "active",
          step = "break_ice",
          protectionRemain = 12.0,
          rewardClaimed = true,
        },
      },
    }
    local host = FakeHost.new({ start_time = 80.0, seed = 24013, perm_storage = storage })
    host:set_load_perm_handler(function()
      error("simulated read failure")
    end)
    local rt = Runtime.new(host.ports)
    assert.is_true(rt:on_player_join("p1", "Unlucky"))
    host:tick_frames(rt, 30, DT)
    rt:on_player_leave("p1")
    assert.are.equal(0, #host:get_perm_save_calls())
    assert.is_near(12.0, storage.p1.tutorial.protectionRemain, 1e-6)

    host:set_load_perm_handler(nil)
    local rt2 = Runtime.new(host.ports)
    assert.is_true(rt2:on_player_join("p1", "Recovered"))
    local recoverNow = host.ports.clock.now()
    local recovered = rt2:get_player_snapshot("p1")
    assert.are.equal("active", recovered.tutorial.status)
    assert.are.equal("break_ice", recovered.tutorial.step)
    assert.is_near(12.0, recovered.tutorial.protectionRemain, 1e-6)
    assert.is_true(recovered.tutorial.rewardClaimed)
    assert.is_near(recoverNow + 12.0, recovered.protectedEnd, 1e-6)
    assert.is_true(recovered.protectedEnd < recoverNow + 20.0)
    host:tick_frames(rt2, 30, DT)
    local after = rt2:get_player_snapshot("p1")
    assert.is_near(11.0, after.tutorial.protectionRemain, 1e-4)
  end)

  it("离房保存失败时保留待写记录，快速重进不延长保护且后续重试成功写回", function()
    local host = FakeHost.new({ start_time = 90.0, seed = 24014 })
    local rt = Runtime.new(host.ports)
    assert.is_true(rt:on_player_join("p1", "Retry"))
    host:tick_frames(rt, 30, DT)
    host.ports.world.move_player("p1", 1.0, 0.0)
    host:tick_frames(rt, 1, DT)
    host:step_physics(DT, rt)
    host:tick_frames(rt, 1, DT)
    local beforeLeave = rt:get_player_snapshot("p1")
    assert.are.equal("break_ice", beforeLeave.tutorial.step)
    local remain = beforeLeave.tutorial.protectionRemain

    host:set_save_perm_handler(function()
      return false, "disk_full"
    end)
    rt:on_player_leave("p1")
    local failedSaves = host:get_perm_save_calls()
    assert.is_true(#failedSaves >= 1)

    assert.is_true(rt:on_player_join("p1", "Retry"))
    local rejoinNow = host.ports.clock.now()
    local rejoined = rt:get_player_snapshot("p1")
    assert.are.equal("active", rejoined.tutorial.status)
    assert.are.equal("break_ice", rejoined.tutorial.step)
    assert.is_near(remain, rejoined.tutorial.protectionRemain, 1e-6)
    assert.is_true(rejoined.protectedEnd < rejoinNow + 20.0)
    assert.is_near(rejoinNow + remain, rejoined.protectedEnd, 1e-6)

    host:tick_frames(rt, 30, DT)
    local afterTick = rt:get_player_snapshot("p1")
    assert.is_near(remain - 1.0, afterTick.tutorial.protectionRemain, 1e-4)
    host:set_save_perm_handler(nil)
    rt:on_player_leave("p1")
    local saves = host:get_perm_save_calls()
    local last = saves[#saves]
    assert.are.equal("p1", last.userId)
    assert.are.equal("break_ice", last.data.tutorial.step)
    assert.is_near(remain - 1.0, last.data.tutorial.protectionRemain, 1e-4)
    local rt2 = Runtime.new(host.ports)
    assert.is_true(rt2:on_player_join("p1", "Retry"))
    local reloaded = rt2:get_player_snapshot("p1")
    assert.are.equal("break_ice", reloaded.tutorial.step)
    assert.is_near(remain - 1.0, reloaded.tutorial.protectionRemain, 1e-4)
  end)
end)
