local Config = require("common.kernel.api").Config
local Stats = require("common.kernel.api").Stats
local HudController = require("client.hud.api").HudController
local RespawnHudMemo = require("client.ui_kit.api").RespawnHudMemo
local spoke = require("common.packages.spoke.api")

describe("blade100 HudController reactive session store signals", function()
  it("支持无外部树独立构造与幂等 destroy，并注入父 Dock 挂载派生计算", function()
    local standalone = HudController.new({ localUserId = "u1" })
    assert.is_function(standalone.destroy)
    assert.are.equal("u1", standalone.signals.localUserId:now())
    assert.is_false(standalone.signals.combatHudSuppressed:now())
    standalone:destroy()
    standalone:destroy()

    local dock = spoke.Dock.new("HudStore")
    local tree = spoke.SpokeTree.spawn("ClientSessionTree", spoke.LambdaEpoch.new("Root", function(s)
      s:call(dock)
    end))
    local mounted = HudController.new({ dock = dock, localUserId = "u2" })
    assert.are.equal("u2", mounted.signals.localUserId:now())
    mounted:set_leaderboard_open(true)
    assert.is_true(mounted.signals.combatHudSuppressed:now())
    assert.is_true(mounted:is_combat_hud_suppressed())
    mounted:set_leaderboard_open(false)
    assert.is_false(mounted.signals.combatHudSuppressed:now())
    tree:dispose()
    mounted:destroy()
  end)

  it("复活等待状态引用仅在可见态切换或新包到达时替换，节流倒计时原地推进并递增 respawnTick", function()
    local hud = HudController.new({ localUserId = "p1" })
    local stateEvents = 0
    local tickEvents = 0
    local suppressedEvents = {}
    hud.signals.respawnState:subscribe(function()
      stateEvents = stateEvents + 1
    end)
    hud.signals.respawnTick:subscribe(function()
      tickEvents = tickEvents + 1
    end)
    hud.signals.combatHudSuppressed:subscribe(function(v)
      suppressedEvents[#suppressedEvents + 1] = v
    end)

    hud:on_state_message({
      kind = "respawn_state",
      serverTime = 10.0,
      visible = true,
      state = Config.PLAYER_STATE.DEAD,
      respawnRemain = 10.0,
      respawnTotal = 10.0,
      displaySeconds = 10,
    })
    local firstRef = hud.signals.respawnState:now()
    assert.are.equal(1, stateEvents)
    assert.are.equal(0, tickEvents)
    assert.is_true(hud.signals.combatHudSuppressed:now())
    assert.are.equal(1, #suppressedEvents)

    hud:step(0.016)
    hud:step(0.016)
    assert.are.equal(1, stateEvents)
    assert.are.equal(0, tickEvents)
    assert.are.equal(firstRef, hud.signals.respawnState:now())

    hud:step(0.02)
    assert.are.equal(1, stateEvents)
    assert.are.equal(1, tickEvents)
    assert.are.equal(firstRef, hud.signals.respawnState:now())
    assert.is_near(9.948, firstRef.respawnRemain, 1e-6)

    local nextPayload = {
      kind = "respawn_state",
      serverTime = 12.0,
      visible = true,
      state = Config.PLAYER_STATE.DEAD,
      respawnRemain = 8.0,
      respawnTotal = 10.0,
      displaySeconds = 8,
    }
    hud:on_state_message(nextPayload)
    local secondRef = hud.signals.respawnState:now()
    assert.are_not.equal(firstRef, secondRef)
    assert.are.equal(2, stateEvents)
    assert.are.equal(1, #suppressedEvents, "可见态持续为真时不重复触发压制信号")

    hud:on_state_message({
      kind = "hud_stats",
      state = Config.PLAYER_STATE.ALIVE,
      health = 100,
      maxHealth = 100,
    })
    local thirdRef = hud.signals.respawnState:now()
    assert.are_not.equal(secondRef, thirdRef)
    assert.is_false(thirdRef.visible)
    assert.are.equal(3, stateEvents)
    assert.is_false(hud.signals.combatHudSuppressed:now())
    assert.are.equal(2, #suppressedEvents)
    hud:destroy()
  end)

  it("spoke.batch 内同步压制态查询读取基础状态实时结果，flush 后派生 Memo 与订阅者一致", function()
    local hud = HudController.new({ localUserId = "p1" })
    local suppressedEvents = {}
    hud.signals.combatHudSuppressed:subscribe(function(v)
      suppressedEvents[#suppressedEvents + 1] = v
    end)

    spoke.batch(function()
      hud:on_state_message({
        kind = "respawn_state",
        serverTime = 10.0,
        visible = true,
        state = Config.PLAYER_STATE.DEAD,
        respawnRemain = 5.0,
        respawnTotal = 5.0,
        displaySeconds = 5,
      })
      assert.is_true(hud:is_combat_hud_suppressed(), "batch 内不得读取未 flush 的旧 Memo 值")
      assert.is_false(hud.signals.combatHudSuppressed:now(), "Memo 在 batch 内尚未 flush")
    end)
    assert.is_true(hud.signals.combatHudSuppressed:now())
    assert.are.same({ true }, suppressedEvents)

    spoke.batch(function()
      hud:set_leaderboard_open(true)
      assert.is_true(hud:is_combat_hud_suppressed())
      hud:set_leaderboard_open(false)
      assert.is_true(hud:is_combat_hud_suppressed(), "复活等待仍可见时关闭排行榜仍处于压制态")
    end)
    assert.is_true(hud.signals.combatHudSuppressed:now())
    assert.are.equal(1, #suppressedEvents, "压制态净结果不变时 Memo 不重复触发")

    hud:on_state_message({
      kind = "hud_stats",
      state = Config.PLAYER_STATE.ALIVE,
      health = 100,
      maxHealth = 100,
    })
    assert.is_false(hud.signals.combatHudSuppressed:now())
    assert.are.equal(2, #suppressedEvents)

    spoke.batch(function()
      hud:set_leaderboard_open(true)
      assert.is_true(hud:is_combat_hud_suppressed())
      assert.is_false(hud.signals.combatHudSuppressed:now(), "batch 内 Memo 尚未 flush")
    end)
    assert.is_true(hud.signals.combatHudSuppressed:now())
    assert.are.equal(3, #suppressedEvents)

    hud:set_leaderboard_open(false)
    assert.is_false(hud.signals.combatHudSuppressed:now())
    assert.are.equal(4, #suppressedEvents)
    hud:destroy()
  end)

  it("信号全部只读：仅暴露 now/subscribe/unsubscribe，外部无法写回内部状态", function()
    local hud = HudController.new({ localUserId = "p1" })
    for name, signal in pairs(hud.signals) do
      assert.is_function(signal.now, name .. ".now")
      assert.is_function(signal.subscribe, name .. ".subscribe")
      assert.is_function(signal.unsubscribe, name .. ".unsubscribe")
      assert.is_nil(signal.set, name .. " 不得暴露 set")
      assert.is_nil(signal.update, name .. " 不得暴露 update")
    end
    hud:on_state_message({
      kind = "hud_stats",
      state = Config.PLAYER_STATE.ALIVE,
      invulnerableRemain = 3.0,
      protectedRemain = 2.0,
      isInvulnerable = true,
      isProtected = true,
      stunRemain = 1.0,
      isStunned = true,
      slowRemain = 2.0,
      isSlowed = true,
      speedBoostRemain = 4.0,
      isSpeedBoosted = true,
      heldItem = Config.HELD_ITEM.TELEPORT,
      canUseHeldItem = false,
    }, { [Config.ATTRS.MASK] = 7 }, 20.0)
    local stats = hud.signals.hudStats:now()
    assert.are.equal(Config.PLAYER_STATE.ALIVE, stats.state)
    assert.is_true(stats.isInvulnerable)
    assert.is_true(stats.isProtected)
    assert.is_true(stats.isStunned)
    assert.is_true(stats.isSlowed)
    assert.is_true(stats.isSpeedBoosted)
    assert.is_near(3.0, stats.invulnerableRemain, 1e-9)
    assert.is_near(2.0, stats.protectedRemain, 1e-9)
    assert.are.equal(7, hud.signals.bladeMask:now())
    assert.are.equal(Config.HELD_ITEM.TELEPORT, stats.heldItem)
    assert.is_false(stats.canUseHeldItem)
    hud:destroy()
  end)


  it("高9 深拷贝订阅对同一回调重复订阅 3 次后一次退订全部移除", function()
    local hud = HudController.new({ localUserId = "p1" })
    local signal = hud.signals.tutorial
    local calls = 0
    local fn = function()
      calls = calls + 1
    end
    signal:subscribe(fn)
    signal:subscribe(fn)
    signal:subscribe(fn)
    hud:on_state_message({
      kind = "tutorial_progress",
      serverTime = 10.0,
      status = "active",
      step = "move",
      active = true,
    }, nil, 10.0)
    assert.are.equal(3, calls, "重复订阅 3 次每次通知应触发 3 次")

    signal:unsubscribe(fn)
    hud:on_state_message({
      kind = "tutorial_progress",
      serverTime = 10.2,
      status = "active",
      step = "pickup",
      active = true,
    }, nil, 10.2)
    assert.are.equal(3, calls, "一次按原回调退订必须移除全部包装订阅")
    hud:destroy()
  end)

  it("respawnHudMemo 只读值指纹覆盖商城全部消费字段并截断无关 hud_stats 变化", function()
    local hud = HudController.new({ localUserId = "p1" })
    local memo = hud.signals.respawnHudMemo
    assert.is_function(memo.now)
    assert.is_nil(memo.set, "respawnHudMemo 不得暴露写入口")
    assert.is_nil(memo.update)
    local notifyCount = 0
    memo:subscribe(function()
      notifyCount = notifyCount + 1
    end)

    local NIL = {}
    local function hud_payload(overrides)
      local p = {
        kind = "hud_stats",
        state = Config.PLAYER_STATE.DEAD,
        bladeLevel = 4,
        bladeMaxDur = 30,
        bladeCount = 6,
        aliveBladeCount = 0,
        bladeSpeedDeg = 120,
        bladeLength = 4.0,
        walkSpeed = 6.0,
        moveSteps = 2,
        hpSteps = 1,
        deathId = "p1#2",
        health = 0,
        maxHealth = 200,
        slowRemain = 0.0,
        speedBoostRemain = 0.0,
        isSlowed = false,
        isSpeedBoosted = false,
        heldItem = "Snowball",
        killCount = 3,
        permRespawnCharmCount = 1,
        permStats = { lv = 1, cnt = 1, spd = 0, len = 0, move = 0, hp = 0 },
        runStats = { lv = 2, cnt = 1, spd = 0, len = 0, move = 0, hp = 0 },
        caps = {},
      }
      for k, v in pairs(overrides or {}) do
        if v == NIL then
          p[k] = nil
        else
          p[k] = v
        end
      end
      return p
    end

    hud:on_state_message(hud_payload())
    local baseMemo = memo:now()
    assert.is_string(baseMemo)
    local afterBaseNotify = notifyCount
    assert.is_true(afterBaseNotify >= 1)

    hud:on_state_message(hud_payload({
      isLeader = true,
      health = 10,
      aliveBladeCount = 2,
      reforgeRemain = 2.5,
      invulnerableRemain = 1.0,
      isInvulnerable = true,
      protectedRemain = 3.0,
      isProtected = true,
      stunRemain = 0.5,
      isStunned = true,
      canUseHeldItem = true,
      caps = { bladeLevel = true },
    }))
    assert.are.equal(baseMemo, memo:now(), "无关 hud_stats 变化不得改变 respawnHudMemo")
    assert.are.equal(afterBaseNotify, notifyCount, "无关 hud_stats 变化不得触发 respawnHudMemo 订阅")

    local function expect_change(label, overrides)
      local prev = memo:now()
      hud:on_state_message(hud_payload(overrides))
      assert.are_not.equal(prev, memo:now(), label)
    end
    expect_change("killCount", { killCount = 4 })
    expect_change("heldItem 空串", { heldItem = "" })
    expect_change("heldItem nil 与空串区分", { heldItem = NIL })
    expect_change("runStats 缺失与全零表区分", { runStats = NIL })
    expect_change("runStats 全零表", { runStats = { lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 } })
    expect_change("permStats 缺失与全零表区分", { permStats = NIL })
    expect_change("permStats 全零表", { permStats = { lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 } })
    expect_change("减时卡数量", { permRespawnCharmCount = 2 })
    expect_change("deathId", { deathId = "p1#3" })
    expect_change("bladeLevel", { bladeLevel = 5 })
    expect_change("bladeMaxDur", { bladeMaxDur = 36 })
    expect_change("bladeCount", { bladeCount = 7 })
    expect_change("bladeSpeedDeg", { bladeSpeedDeg = 135 })
    expect_change("bladeLength", { bladeLength = 4.5 })
    expect_change("walkSpeed", { walkSpeed = 6.6 })
    expect_change("moveSteps", { moveSteps = 3 })
    expect_change("maxHealth", { maxHealth = 300 })
    expect_change("hpSteps", { hpSteps = 2 })
    expect_change("临时减速标记", { isSlowed = true })
    expect_change("临时移速标记清除", { isSlowed = false, slowRemain = 0.0, isSpeedBoosted = false, speedBoostRemain = 0.0 })
    expect_change("临时加速标记", { isSpeedBoosted = true })
    hud:destroy()
  end)

  it("respawnHudMemo 响应 step_frame/step 原地临时移速字段变化并截断无关变化", function()
    local hud = HudController.new({ localUserId = "p1" })
    local memo = hud.signals.respawnHudMemo
    local notifyCount = 0
    memo:subscribe(function()
      notifyCount = notifyCount + 1
    end)
    local function dead_stats(overrides)
      local p = {
        kind = "hud_stats",
        state = Config.PLAYER_STATE.DEAD,
        bladeLevel = 4,
        bladeMaxDur = 30,
        bladeCount = 6,
        aliveBladeCount = 0,
        bladeSpeedDeg = 120,
        bladeLength = 4.0,
        walkSpeed = 6.0,
        moveSteps = 2,
        hpSteps = 1,
        deathId = "p1#2",
        health = 0,
        maxHealth = 200,
        slowRemain = 2.0,
        speedBoostRemain = 0.0,
        isSlowed = true,
        isSpeedBoosted = false,
        heldItem = "Snowball",
        killCount = 3,
        permRespawnCharmCount = 1,
        permStats = { lv = 1, cnt = 1, spd = 0, len = 0, move = 0, hp = 0 },
        runStats = { lv = 2, cnt = 1, spd = 0, len = 0, move = 0, hp = 0 },
        caps = {},
      }
      for k, v in pairs(overrides or {}) do
        p[k] = v
      end
      return p
    end
    hud:on_state_message(dead_stats())
    local base = memo:now()
    local baseNotify = notifyCount
    assert.is_true(baseNotify >= 1)
    assert.are.equal("1", memo:now():sub(-1), "初始临时减速标记应为 1")

    local liveAttrs = {
      [Config.ATTRS.MASK] = 15,
      [Config.ATTRS.SLOW_END] = 102.0,
      [Config.ATTRS.INVULNERABLE_END] = 105.0,
      [Config.ATTRS.STUN_END] = 0.0,
      [Config.ATTRS.REFORGE_END] = 0.0,
    }
    hud:step_frame(100.5, 0.5, liveAttrs, "p1")
    assert.is_true(hud.signals.hudStats:now().isSlowed)
    assert.are.equal(base, memo:now(), "临时移速仍生效时不得重复更新指纹")
    assert.are.equal(baseNotify, notifyCount)

    hud:step_frame(102.5, 2.0, liveAttrs, "p1")
    assert.is_false(hud.signals.hudStats:now().isSlowed)
    assert.is_near(0.0, hud.signals.hudStats:now().slowRemain, 1e-9)
    assert.are_not.equal(base, memo:now(), "step_frame 原地清除临时移速后 respawnHudMemo 须更新")
    assert.are.equal(baseNotify + 1, notifyCount)
    hud:destroy()

    local offline = HudController.new({ localUserId = "p2" })
    local offlineMemo = offline.signals.respawnHudMemo
    local offlineNotify = 0
    offlineMemo:subscribe(function()
      offlineNotify = offlineNotify + 1
    end)
    offline:on_state_message({
      kind = "hud_stats",
      state = Config.PLAYER_STATE.ALIVE,
      health = 100,
      maxHealth = 100,
      slowRemain = 0.2,
      isSlowed = true,
      speedBoostRemain = 0.0,
      isSpeedBoosted = false,
      heldItem = "",
      killCount = 1,
      caps = {},
    })
    local offlineBase = offlineMemo:now()
    local offlineBaseNotify = offlineNotify
    offline:step(0.1)
    assert.is_true(offline.signals.hudStats:now().isSlowed)
    assert.are.equal(offlineBase, offlineMemo:now())
    assert.are.equal(offlineBaseNotify, offlineNotify)
    offline:step(0.2)
    assert.is_false(offline.signals.hudStats:now().isSlowed)
    assert.is_near(0.0, offline.signals.hudStats:now().slowRemain, 1e-9)
    assert.are_not.equal(offlineBase, offlineMemo:now())
    assert.are.equal(offlineBaseNotify + 1, offlineNotify)
    offline:destroy()
  end)

  it("RespawnHudMemo 精确区分空值/假值/分隔符与属性表缺省，且热路径零临时表分配", function()
    assert.is_true(Stats.has_temp_speed_mod(nil, { isSlowed = true }))
    assert.is_true(Stats.has_temp_speed_mod({}, { slowRemain = 0.25 }))
    assert.is_false(Stats.has_temp_speed_mod(nil, nil))

    assert.are_not.equal(RespawnHudMemo.build({ deathId = nil }), RespawnHudMemo.build({ deathId = "" }))
    assert.are_not.equal(RespawnHudMemo.build({ deathId = "" }), RespawnHudMemo.build({ deathId = false }))
    assert.are_not.equal(RespawnHudMemo.build({ heldItem = "a|b", deathId = "c" }), RespawnHudMemo.build({ heldItem = "a", deathId = "b|c" }))
    assert.are_not.equal(RespawnHudMemo.build({ runStats = nil }), RespawnHudMemo.build({ runStats = {} }))

    local perm = { lv = 1, cnt = 1, spd = 0, len = 0, move = 0, hp = 0 }
    local run = { lv = 2, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 }
    local sampleA = { kind = "hud_stats", state = Config.PLAYER_STATE.ALIVE, killCount = 3, heldItem = "Snowball", permStats = perm, runStats = run, deathId = "p1#1", bladeLevel = 4 }
    local sampleB = { kind = "hud_stats", state = Config.PLAYER_STATE.ALIVE, killCount = 3, heldItem = "Snowball", permStats = perm, runStats = run, deathId = "p1#1", bladeLevel = 4 }
    assert.are.equal(RespawnHudMemo.build(sampleA), RespawnHudMemo.build(sampleB))

    collectgarbage("collect")
    collectgarbage("collect")
    collectgarbage("stop")
    local before = collectgarbage("count")
    for i = 1, 240 do
      RespawnHudMemo.build((i % 2 == 0) and sampleA or sampleB)
    end
    local after = collectgarbage("count")
    collectgarbage("restart")
    assert.is_true(after - before < 36, "RespawnHudMemo.build 须保持零临时表分配，实测 240 次增长 " .. tostring(after - before) .. " KB")

    local hud = HudController.new({ localUserId = "p1" })
    for i = 1, 10 do
      hud:on_state_message((i % 2 == 0) and sampleA or sampleB)
    end
    collectgarbage("collect")
    collectgarbage("collect")
    collectgarbage("stop")
    local hudBefore = collectgarbage("count")
    for i = 1, 240 do
      hud:on_state_message((i % 2 == 0) and sampleA or sampleB)
    end
    local hudAfter = collectgarbage("count")
    collectgarbage("restart")
    hud:destroy()
    assert.is_true(hudAfter - hudBefore < 128, "交替传入新反序列化 hud_stats 表时不应退化出多层临时表分配，实测增长 " .. tostring(hudAfter - hudBefore) .. " KB")
  end)

  it("30Hz 帧步进与 hud_stats 批量消息热路径不分配桥接快照或脏位表", function()
    local hud = HudController.new({ localUserId = "p1" })
    hud:on_state_message({
      kind = "hud_stats",
      state = Config.PLAYER_STATE.ALIVE,
      bladeLevel = 3,
      bladeCount = 4,
      aliveBladeCount = 4,
      health = 100,
      maxHealth = 100,
      invulnerableRemain = 5.0,
      stunRemain = 0.0,
      slowRemain = 0.0,
      reforgeRemain = 0.0,
      heldItem = "",
      canUseHeldItem = false,
      caps = {},
    }, { [Config.ATTRS.MASK] = 15 }, 100.0)
    local liveAttrs = {
      [Config.ATTRS.MASK] = 15,
      [Config.ATTRS.INVULNERABLE_END] = 105.0,
      [Config.ATTRS.STUN_END] = 0.0,
      [Config.ATTRS.SLOW_END] = 0.0,
      [Config.ATTRS.REFORGE_END] = 0.0,
    }
    local payload = {
      kind = "hud_stats",
      state = Config.PLAYER_STATE.ALIVE,
      bladeLevel = 3,
      bladeCount = 4,
      aliveBladeCount = 4,
      health = 100,
      maxHealth = 100,
      invulnerableRemain = 5.0,
      stunRemain = 0.0,
      slowRemain = 0.0,
      reforgeRemain = 0.0,
      heldItem = "",
      canUseHeldItem = false,
      caps = {},
    }
    local ticks = 0
    hud.signals.hudTimersTick:subscribe(function()
      ticks = ticks + 1
    end)
    local now = 100.0
    for _ = 1, 10 do
      now = now + 1 / 30
      hud:step_frame(now, 1 / 30, liveAttrs, "p1")
      spoke.batch(function()
        hud:on_state_message(payload, liveAttrs, now)
      end)
    end
    assert.is_true(ticks > 0)
    collectgarbage("collect")
    collectgarbage("collect")
    collectgarbage("stop")
    local before = collectgarbage("count")
    for _ = 1, 240 do
      now = now + 1 / 30
      hud:step_frame(now, 1 / 30, liveAttrs, "p1")
      spoke.batch(function()
        hud:on_state_message(payload, liveAttrs, now)
      end)
    end
    local after = collectgarbage("count")
    collectgarbage("restart")
    assert.is_true(after - before < 24, "热路径桥接表分配应接近零（仅余 spoke.batch 运行时开销），实测增长 " .. tostring(after - before) .. " KB")
    hud:destroy()
  end)

  it("tutorial_progress 保真到 signals.tutorial，跳过与重学发送对应 intent，切换本地身份清空教学状态", function()
    local sent = {}
    local hud = HudController.new({
      localUserId = "p1",
      on_command = function(cmd)
        sent[#sent + 1] = cmd
      end,
    })
    local tutorialUpdates = {}
    hud.signals.tutorial:subscribe(function(state)
      tutorialUpdates[#tutorialUpdates + 1] = state
    end)

    hud:on_state_message({
      kind = "tutorial_progress",
      serverTime = 10.0,
      status = "active",
      step = "move",
      active = true,
      finished = false,
      completed = false,
      skipped = false,
      stepIndex = 1,
      stepCount = 5,
      protectionRemain = 20.0,
      rewardClaimed = false,
      hint = "拖动摇杆，靠近冰块",
      canSkip = true,
      relearnAvailable = false,
      hintOnly = false,
      event = "step_completed",
      completedStep = "move",
      nextStep = "break_ice",
      feedback = "移动完成！",
      feedbackUntil = 11.6,
    }, nil, 10.0)

    assert.are.equal(1, #tutorialUpdates)
    local state = hud.signals.tutorial:now()
    assert.is_table(state)
    assert.are.equal("active", state.status)
    assert.are.equal("move", state.step)
    assert.is_true(state.active)
    assert.is_false(state.finished)
    assert.is_near(20.0, state.protectionRemain, 1e-9)
    assert.is_false(state.rewardClaimed)
    assert.are.equal("拖动摇杆，靠近冰块", state.hint)
    assert.is_true(state.canSkip)
    assert.is_false(state.hintOnly)
    assert.are.equal("step_completed", state.event)
    assert.are.equal("move", state.completedStep)
    assert.are.equal("break_ice", state.nextStep)
    assert.are.equal("移动完成！", state.feedback)
    assert.is_near(11.6, state.feedbackUntil, 1e-9)
    assert.is_false(hud.signals.combatHudSuppressed:now())

    assert.is_true(hud:request_skip_tutorial())
    assert.are.equal("send_intent", sent[#sent].kind)
    assert.are.equal(Config.INTENT_KIND.SKIP_TUTORIAL, sent[#sent].payload.kind)

    assert.is_true(hud:request_relearn_tutorial())
    assert.are.equal("send_intent", sent[#sent].kind)
    assert.are.equal(Config.INTENT_KIND.RELEARN_TUTORIAL, sent[#sent].payload.kind)

    local sentBefore = #sent
    hud:on_state_message({
      kind = "tutorial_progress",
      serverTime = 12.0,
      status = "skipped",
      step = "move",
      active = false,
      finished = true,
      skipped = true,
      protectionRemain = 0.0,
      hint = "拖动摇杆，靠近冰块",
      canSkip = false,
      relearnAvailable = true,
      event = "skipped",
      feedback = "已跳过教学",
      feedbackUntil = 13.6,
    }, nil, 12.0)
    assert.are.equal("skipped", hud.signals.tutorial:now().status)
    assert.is_false(hud.signals.tutorial:now().active)
    local skipResult, skipReason = hud:request_skip_tutorial()
    assert.is_false(skipResult)
    assert.are.equal("tutorial_not_active", skipReason)
    assert.are.equal(sentBefore, #sent)

    assert.is_true(hud:request_relearn_tutorial())
    assert.are.equal(Config.INTENT_KIND.RELEARN_TUTORIAL, sent[#sent].payload.kind)

    assert.is_true(hud:set_local_user_id("p2"))
    assert.is_nil(hud.signals.tutorial:now())
    hud:destroy()
  end)
end)
