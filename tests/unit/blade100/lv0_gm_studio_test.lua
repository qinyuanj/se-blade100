local Config = require("common.kernel.api").Config
local Stats = require("common.kernel.api").Stats
local Protocol = require("common.protocol.api").Protocol
local HostTestEnv = require("tests.support.host_test_env")

describe("blade100 #204 Lv.0 初始基准与 20 步上限", function()
  it("零永久强化与零局内成长时 Stats.compute 返回 Lv.0 六项基础值", function()
    local s = Stats.compute(nil, nil, false)
    assert.are.equal(0, Config.BASE_LEVEL)
    assert.are.equal(0, s.bladeLevel)
    assert.are.equal(10, s.bladeMaxDur)
    assert.are.equal(2, s.bladeCount)
    assert.are.equal(60, s.bladeSpeedDeg)
    assert.is_near(2.0, s.bladeLength, 1e-9)
    assert.are.equal(0, s.moveSteps)
    assert.is_near(Config.BASE_WALK_SPEED, s.walkSpeed, 1e-9)
    assert.are.equal(500, s.maxHealth)

    assert.are.equal(10, Stats.blade_max_dur(0))
    assert.are.equal(20, Stats.blade_max_dur(1))
    assert.are.equal(210, Stats.blade_max_dur(20))

    local permLv2 = Stats.compute({ lv = 2 }, nil, false)
    assert.are.equal(2, permLv2.bladeLevel)
    assert.are.equal(30, permLv2.bladeMaxDur)
  end)

  it("六项属性统一 20 步到 Lv.20 满配边界", function()
    assert.are.equal(20, Config.SKILL_MAX_LEVEL)
    assert.are.equal(20, Config.MAX_LEVEL)
    assert.are.equal(20, Config.MAX_PERM_STEPS)
    assert.are.equal(20, Config.MAX_HP_STEPS)
    assert.are.equal(20, Config.MAX_MOVE_STEPS)
    assert.are.equal(2.0, Config.MAX_WALK_SPEED_BONUS)
    assert.are.equal(22, Config.MAX_BLADE_COUNT)
    assert.are.equal(2500, Config.MAX_HEALTH_CAP)

    local maxed = Stats.compute(
      { lv = 20, cnt = 20, spd = 20, len = 20, move = 20, hp = 20 },
      nil,
      false
    )
    assert.are.equal(20, maxed.bladeLevel)
    assert.are.equal(210, maxed.bladeMaxDur)
    assert.are.equal(22, maxed.bladeCount)
    assert.are.equal(360, maxed.bladeSpeedDeg)
    assert.is_near(12.0, maxed.bladeLength, 1e-9)
    assert.are.equal(20, maxed.moveSteps)
    assert.is_near(Config.BASE_WALK_SPEED * 3, maxed.walkSpeed, 1e-9)
    assert.are.equal(2500, maxed.maxHealth)
  end)

  it("BLADE_TIERS 与 BLADE_VISUAL_BY_LEVEL 覆盖 Lv.0 并返回 tier 1 视觉配置", function()
    assert.is_not_nil(Config.BLADE_TIERS[#Config.BLADE_TIERS])
    assert.are.equal(0, Config.BLADE_TIERS[#Config.BLADE_TIERS].minLevel)
    assert.is_not_nil(Protocol.BLADE_VISUAL_BY_LEVEL[0])
    assert.are.equal(1, Protocol.BLADE_VISUAL_BY_LEVEL[0].tier)
    local v0 = Protocol.blade_visual_readonly(0)
    assert.is_not_nil(v0)
    assert.are.equal(1, v0.tier)
  end)
end)

describe("blade100 #204 GM 仅凭 RunService:IsStudio() 自动开关", function()
  it("服务端不传 opts.isStudio 时由 RunService:IsStudio() 决定 GM RemoteEvent 绑定与执行", function()
    local _, drvStudio = HostTestEnv.create({ isStudio = true })
    local startedStudio = drvStudio.start_host({ aiEnabled = false })
    local studioPlayer = drvStudio.add_player("studio_op", "Operator")
    local gmEv = drvStudio.get_remote_event(Config.EVENTS.GM)
    assert.is_not_nil(gmEv)
    gmEv.OnServerEvent:Fire(studioPlayer, { action = "max_all_stats" })
    assert.are.equal(20, startedStudio.runtime:get_player_snapshot("studio_op").stats.bladeLevel)
    local stateEv = drvStudio.get_remote_event(Config.EVENTS.STATE)
    local sawOkAck = false
    for _, msg in ipairs(stateEv.sentClient or {}) do
      if msg.userId == "studio_op" and msg.args and msg.args.kind == "gm_ack" then
        sawOkAck = msg.args.ok == true
      end
    end
    assert.is_true(sawOkAck)
    startedStudio.stop()

    local _, drvRelease = HostTestEnv.create({ isStudio = false })
    local startedRelease = drvRelease.start_host({ aiEnabled = false })
    drvRelease.add_player("prod_u", "ProdPlayer")
    assert.is_nil(drvRelease.get_remote_event(Config.EVENTS.GM))
    assert.is_false(startedRelease.runtime:on_gm_command("prod_u", { action = "max_all_stats" }, false).ok)
    local prodSnap = startedRelease.runtime:get_player_snapshot("prod_u")
    assert.are.equal(0, prodSnap.stats.bladeLevel)
    startedRelease.stop()

    local _, drvNoMethod = HostTestEnv.create({ isStudio = nil })
    local startedNoMethod = drvNoMethod.start_host({ aiEnabled = false })
    assert.is_nil(drvNoMethod.get_remote_event(Config.EVENTS.GM))
    startedNoMethod.stop()
  end)
end)

local ZERO_PERM = { lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 }

local function find_last_client_msg(driver, userId, kind)
  local stateEv = driver.get_remote_event(Config.EVENTS.STATE)
  local messages = stateEv and stateEv.sentClient or {}
  for i = #messages, 1, -1 do
    local entry = messages[i]
    if entry.userId == userId and type(entry.args) == "table" and entry.args.kind == kind then
      return entry.args
    end
  end
  return nil
end

local function assert_zero_perm(perm)
  assert.is_table(perm)
  for k, expected in pairs(ZERO_PERM) do
    assert.are.equal(expected, perm[k], "permStats." .. tostring(k))
  end
end

local function assert_baseline_stats(stats)
  assert.are.equal(0, stats.bladeLevel)
  assert.are.equal(10, stats.bladeMaxDur)
  assert.are.equal(2, stats.bladeCount)
  assert.are.equal(60, stats.bladeSpeedDeg)
  assert.is_near(2.0, stats.bladeLength, 1e-9)
  assert.is_near(Config.BASE_WALK_SPEED, stats.walkSpeed, 1e-9)
  assert.are.equal(500, stats.maxHealth)
end

describe("blade100 Studio 清空永久存档 clear_perm_save", function()
  it("同时清零 permStats 与减时卡、不动本局计数，落盘并在同服重进与跨房间读盘后保持全零", function()
    local permTable = {}
    local _, drv = HostTestEnv.create({ isStudio = true, permTable = permTable })
    local started = drv.start_host({ aiEnabled = false })
    local player = drv.add_player("reset_user", "ResetUser")
    drv.fire_goods_purchase(Config.GOODS_ID.PERM_LV, 2, player)
    drv.fire_goods_purchase(Config.GOODS_ID.PERM_SPD, 3, player)
    drv.fire_goods_purchase(Config.GOODS_ID.PERM_LEN, 2, player)
    drv.fire_goods_purchase(Config.GOODS_ID.RESPAWN_CHARM, 4, player)
    assert.is_true(started.runtime:on_gm_command("reset_user", { action = "add_kill" }, true).ok)

    local beforeReset = started.runtime:get_player_snapshot("reset_user")
    assert.are.equal(2, beforeReset.permStats.lv)
    assert.are.equal(4, beforeReset.permRespawnCharmCount)
    assert.are.equal(1, beforeReset.killCount)

    local gmEv = drv.get_remote_event(Config.EVENTS.GM)
    assert.is_not_nil(gmEv)
    gmEv.OnServerEvent:Fire(player, { action = "clear_perm_save" })

    local afterReset = started.runtime:get_player_snapshot("reset_user")
    assert_zero_perm(afterReset.permStats)
    assert.are.equal(0, afterReset.permRespawnCharmCount)
    assert.is_false(afterReset.permDirty)
    assert_baseline_stats(afterReset.stats)
    assert.are.equal(1, afterReset.killCount)
    for i = 1, 2 do
      assert.are.equal(10, afterReset.blades[i])
    end
    assert.is_nil(afterReset.blades[3])

    local hud = find_last_client_msg(drv, "reset_user", "hud_stats")
    assert.is_not_nil(hud)
    assert.are.equal(0, hud.bladeLevel)
    assert.are.equal(60, hud.bladeSpeedDeg)
    assert.are.equal(0, hud.permRespawnCharmCount)
    local respawnState = find_last_client_msg(drv, "reset_user", "respawn_state")
    assert.is_not_nil(respawnState)
    assert_zero_perm(respawnState.permStats)
    assert.are.equal(0, respawnState.permRespawnCharmCount)

    assert.is_table(permTable.reset_user)
    assert_zero_perm(permTable.reset_user.permStats)
    assert.are.equal(0, permTable.reset_user.permRespawnCharmCount)

    gmEv.OnServerEvent:Fire(player, { action = "clear_perm_save" })

    drv.remove_player(player)
    local rejoinPlayer = drv.add_player("reset_user", "ResetUser")
    local rejoinSnap = started.runtime:get_player_snapshot("reset_user")
    assert_zero_perm(rejoinSnap.permStats)
    assert.are.equal(0, rejoinSnap.permRespawnCharmCount)
    assert_baseline_stats(rejoinSnap.stats)
    started.stop()

    local _, drvReload = HostTestEnv.create({ isStudio = true, permTable = permTable })
    local startedReload = drvReload.start_host({ aiEnabled = false })
    drvReload.add_player("reset_user", "ResetUser")
    local reloadSnap = startedReload.runtime:get_player_snapshot("reset_user")
    assert_zero_perm(reloadSnap.permStats)
    assert.are.equal(0, reloadSnap.permRespawnCharmCount)
    assert_baseline_stats(reloadSnap.stats)
    assert.is_not_nil(rejoinPlayer)
    startedReload.stop()
  end)

  it("旧重置动作不再被白名单接受，且不做任何状态变更或写盘", function()
    local permTable = {
      legacy_user = {
        version = 1,
        permStats = { lv = 3, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 },
        permRespawnCharmCount = 2,
      },
    }
    local _, drv = HostTestEnv.create({ isStudio = true, permTable = permTable })
    local started = drv.start_host({ aiEnabled = false })
    drv.add_player("legacy_user", "LegacyUser")
    local setsBefore = #drv.storeSets
    local res = started.runtime:on_gm_command("legacy_user", { action = "reset_perm_stats" }, true)
    assert.is_false(res.ok)
    assert.are.equal("unknown_action", res.reason)
    assert.are.equal(setsBefore, #drv.storeSets)
    local snap = started.runtime:get_player_snapshot("legacy_user")
    assert.are.equal(3, snap.permStats.lv)
    assert.are.equal(2, snap.permRespawnCharmCount)
    started.stop()
  end)

  it("clear_perm_save 写盘失败时返回失败回执、待写记录保持全零且下次离房保存不回写旧值", function()
    local permTable = {
      fail_user = {
        version = 1,
        permStats = { lv = 5, cnt = 3, spd = 1, len = 2, move = 4, hp = 6 },
        permRespawnCharmCount = 2,
      },
    }
    local _, drv = HostTestEnv.create({ isStudio = true, permTable = permTable })
    local originalSetAsync = drv.permDataStore.SetAsync
    local failWrites = true
    drv.permDataStore.SetAsync = function(self, key, val)
      if failWrites then
        error("simulated write failure")
      end
      return originalSetAsync(self, key, val)
    end
    local originalUpdateAsync = drv.permDataStore.UpdateAsync
    drv.permDataStore.UpdateAsync = function(self, key, transform)
      if failWrites then
        error("simulated write failure")
      end
      return originalUpdateAsync(self, key, transform)
    end

    local started = drv.start_host({ aiEnabled = false })
    local player = drv.add_player("fail_user", "FailUser")
    drv.fire_goods_purchase(Config.GOODS_ID.PERM_LV, 2, player)
    local gmRes = started.runtime:on_gm_command("fail_user", { action = "clear_perm_save" }, true)
    assert.is_false(gmRes.ok)
    assert.are.equal("save_perm_failed", gmRes.reason)
    local snap = started.runtime:get_player_snapshot("fail_user")
    assert_zero_perm(snap.permStats)
    assert.are.equal(0, snap.permRespawnCharmCount)
    assert.is_true(snap.permDirty)
    assert.are.equal(5, permTable.fail_user.permStats.lv)
    assert.are.equal(2, permTable.fail_user.permRespawnCharmCount)

    failWrites = false
    drv.remove_player(player)
    assert_zero_perm(permTable.fail_user.permStats)
    assert.are.equal(0, permTable.fail_user.permRespawnCharmCount)
    started.stop()

    local _, drvReload = HostTestEnv.create({ isStudio = true, permTable = permTable })
    local startedReload = drvReload.start_host({ aiEnabled = false })
    drvReload.add_player("fail_user", "FailUser")
    local reloadFailSnap = startedReload.runtime:get_player_snapshot("fail_user")
    assert_baseline_stats(reloadFailSnap.stats)
    assert.are.equal(0, reloadFailSnap.permRespawnCharmCount)
    startedReload.stop()
  end)

  it("permLoadFailed 读档失败时拒绝 clear_perm_save 且不覆盖原减时卡或永久强化", function()
    local permTable = {
      load_fail_user = {
        version = 1,
        permStats = { lv = 5, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 },
        permRespawnCharmCount = 4,
      },
    }
    local _, drv = HostTestEnv.create({ isStudio = true, permTable = permTable })
    drv.permDataStore.GetAsync = function()
      error("simulated read failure")
    end

    local started = drv.start_host({ aiEnabled = false })
    drv.add_player("load_fail_user", "LoadFailUser")
    local before = started.runtime:get_player_snapshot("load_fail_user")
    assert.is_true(before.permLoadFailed)

    local res = started.runtime:on_gm_command("load_fail_user", { action = "clear_perm_save" }, true)
    assert.is_false(res.ok)
    assert.are.equal("perm_load_failed", res.reason)
    assert.are.equal(0, #drv.storeSets)
    assert.are.equal(5, permTable.load_fail_user.permStats.lv)
    assert.are.equal(4, permTable.load_fail_user.permRespawnCharmCount)
    local after = started.runtime:get_player_snapshot("load_fail_user")
    assert.is_true(after.permLoadFailed)
    assert.are.equal(before.permStats.lv, after.permStats.lv)
    started.stop()
  end)

  it("阵亡时 clear_perm_save 清零永久强化与减时卡且不恢复当前生命或刀阵、不改当前复活倒计时", function()
    local permTable = {}
    local _, drv = HostTestEnv.create({ isStudio = true, permTable = permTable })
    local started = drv.start_host({ aiEnabled = false })
    local player = drv.add_player("dead_user", "DeadUser")
    drv.fire_goods_purchase(Config.GOODS_ID.PERM_LV, 2, player)
    drv.fire_goods_purchase(Config.GOODS_ID.RESPAWN_CHARM, 3, player)
    assert.is_true(started.runtime:on_gm_command("dead_user", { action = "kill_self" }, true).ok)

    local deadBefore = started.runtime:get_player_snapshot("dead_user")
    assert.are.equal(Config.PLAYER_STATE.DEAD, deadBefore.state)
    assert.are.equal(0, deadBefore.health)
    assert.are.equal(0, deadBefore.aliveBladeCount)
    assert.is_true((deadBefore.respawnRemain or 0) > 0)
    local remainBefore = deadBefore.respawnRemain

    local res = started.runtime:on_gm_command("dead_user", { action = "clear_perm_save" }, true)
    assert.is_true(res.ok)
    local deadAfter = started.runtime:get_player_snapshot("dead_user")
    assert.are.equal(Config.PLAYER_STATE.DEAD, deadAfter.state)
    assert_zero_perm(deadAfter.permStats)
    assert.are.equal(0, deadAfter.permRespawnCharmCount)
    assert.are.equal(0, deadAfter.health)
    assert.are.equal(0, deadAfter.aliveBladeCount)
    assert.are.equal(remainBefore, deadAfter.respawnRemain)
    for _, durability in ipairs(deadAfter.blades) do
      assert.are.equal(0, durability)
    end
    assert.are.equal(500, deadAfter.maxHealth)

    local respawnState = find_last_client_msg(drv, "dead_user", "respawn_state")
    assert.is_not_nil(respawnState)
    assert_zero_perm(respawnState.permStats)
    assert.are.equal(0, respawnState.permRespawnCharmCount)
    started.stop()
  end)

  it("非 Studio 调用 clear_perm_save 返回 not_studio 且零写盘零变更", function()
    local permTable = {
      prod_user = {
        version = 1,
        permStats = { lv = 2, cnt = 1, spd = 0, len = 0, move = 0, hp = 0 },
        permRespawnCharmCount = 1,
      },
    }
    local _, drv = HostTestEnv.create({ isStudio = false, permTable = permTable })
    local started = drv.start_host({ aiEnabled = false })
    drv.add_player("prod_user", "ProdUser")
    local setsBefore = #drv.storeSets

    local res = started.runtime:on_gm_command("prod_user", { action = "clear_perm_save" }, false)
    assert.is_false(res.ok)
    assert.are.equal("not_studio", res.reason)
    assert.are.equal(setsBefore, #drv.storeSets)
    local snap = started.runtime:get_player_snapshot("prod_user")
    assert.are.equal(2, snap.permStats.lv)
    assert.are.equal(1, snap.permRespawnCharmCount)
    assert.are.equal(2, permTable.prod_user.permStats.lv)
    started.stop()
  end)

  it("主线程不可挂起时进房仍能加载永久强化并执行 clear_perm_save 落盘", function()
    local permTable = {
      live_buyer = {
        version = 1,
        permStats = { lv = 2, cnt = 1, spd = 0, len = 0, move = 0, hp = 0 },
        permRespawnCharmCount = 3,
      },
    }
    local _, drv = HostTestEnv.create({ isStudio = true, permTable = permTable })
    local rawGet = drv.permDataStore.GetAsync
    local rawSet = drv.permDataStore.SetAsync
    drv.permDataStore.GetAsync = function(self, key, opts)
      if coroutine.isyieldable() ~= true then
        error("Awaitable function must be called from a coroutine")
      end
      return rawGet(self, key, opts)
    end
    drv.permDataStore.SetAsync = function(self, key, val)
      if coroutine.isyieldable() ~= true then
        error("Awaitable function must be called from a coroutine")
      end
      return rawSet(self, key, val)
    end
    local rawUpdate = drv.permDataStore.UpdateAsync
    drv.permDataStore.UpdateAsync = function(self, key, transform)
      if coroutine.isyieldable() ~= true then
        error("Awaitable function must be called from a coroutine")
      end
      return rawUpdate(self, key, transform)
    end

    local started = drv.start_host({ aiEnabled = false })
    local player = drv.add_player("live_buyer", "LiveBuyer")
    local snap = started.runtime:get_player_snapshot("live_buyer")
    assert.is_false(snap.permLoadFailed)
    assert.are.equal(2, snap.permStats.lv)
    assert.are.equal(2, snap.stats.bladeLevel)
    assert.are.equal(30, snap.stats.bladeMaxDur)
    assert.are.equal(3, snap.permRespawnCharmCount)

    drv.get_remote_event(Config.EVENTS.GM).OnServerEvent:Fire(player, { action = "clear_perm_save" })
    local stateEv = drv.get_remote_event(Config.EVENTS.STATE)
    local sawOk = false
    for _, msg in ipairs(stateEv.sentClient) do
      if msg.userId == "live_buyer" and msg.args and msg.args.kind == "gm_ack"
        and msg.args.action == "clear_perm_save" and msg.args.ok == true then
        sawOk = true
      end
    end
    assert.is_true(sawOk)
    assert_zero_perm(permTable.live_buyer.permStats)
    assert.are.equal(0, permTable.live_buyer.permRespawnCharmCount)
    started.stop()
  end)

  it("清档写盘挂起期间若有新的永久购买，旧写盘完成后不得清掉新待写记录", function()
    local permTable = {
      race_user = {
        version = 1,
        permStats = { lv = 3, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 },
        permRespawnCharmCount = 2,
      },
    }
    local _, drv = HostTestEnv.create({ isStudio = true, permTable = permTable })
    local started = drv.start_host({ aiEnabled = false })
    local player = drv.add_player("race_user", "RaceUser")

    local rawSetAsync = drv.permDataStore.SetAsync
    local reentered = false
    drv.permDataStore.SetAsync = function(self, key, val)
      if not reentered then
        reentered = true
        drv.fire_goods_purchase(Config.GOODS_ID.PERM_CNT, 2, player)
      end
      return rawSetAsync(self, key, val)
    end
    local rawUpdateAsync = drv.permDataStore.UpdateAsync
    drv.permDataStore.UpdateAsync = function(self, key, transform)
      if not reentered then
        reentered = true
        drv.fire_goods_purchase(Config.GOODS_ID.PERM_CNT, 2, player)
      end
      return rawUpdateAsync(self, key, transform)
    end

    local res = started.runtime:on_gm_command("race_user", { action = "clear_perm_save" }, true)
    assert.is_true(res.ok)
    drv.remove_player(player)

    assert.is_table(permTable.race_user)
    assert.are.equal(0, permTable.race_user.permStats.lv)
    assert.are.equal(2, permTable.race_user.permStats.cnt, "清档后新购买的刀数上限必须在离房时落盘，不被旧清档覆盖")
    assert.are.equal(0, permTable.race_user.permRespawnCharmCount)
    started.stop()
  end)

  it("清档写盘挂起期间时钟前进后，同步 HUD 使用写盘完成后的最新时钟时间", function()
    local permTable = {
      slow_write_user = {
        version = 1,
        permStats = { lv = 4, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 },
        permRespawnCharmCount = 1,
      },
    }
    local _, drv = HostTestEnv.create({ isStudio = true, permTable = permTable })
    local started = drv.start_host({ aiEnabled = false })
    drv.add_player("slow_write_user", "SlowWriteUser")

    local rawSetAsync = drv.permDataStore.SetAsync
    local advanced = false
    drv.permDataStore.SetAsync = function(self, key, val)
      if not advanced then
        advanced = true
        drv.tick(5)
      end
      return rawSetAsync(self, key, val)
    end
    local rawUpdateAsync = drv.permDataStore.UpdateAsync
    drv.permDataStore.UpdateAsync = function(self, key, transform)
      if not advanced then
        advanced = true
        drv.tick(5)
      end
      return rawUpdateAsync(self, key, transform)
    end

    local beforeServerTime = drv.now()
    local res = started.runtime:on_gm_command("slow_write_user", { action = "clear_perm_save" }, true)
    assert.is_true(res.ok)
    local hud = find_last_client_msg(drv, "slow_write_user", "hud_stats")
    assert.is_not_nil(hud)
    assert.is_true((hud.serverTime or 0) >= beforeServerTime, "清档后的 HUD 时间戳不得停留在写盘挂起前的旧时间: " .. tostring(hud.serverTime))
    started.stop()
  end)
end)

