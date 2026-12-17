local KernelApi = require("common.kernel.api")
local Config = KernelApi.Config
local SpatialTopology = KernelApi.SpatialTopology
local Stats = KernelApi.Stats
local FakeHost = require("tests.support.fake_host")
local Runtime = require("server.app.api").Runtime

local function step_sim_ticks(host, rt, count)
  local dt = Config.FIXED_DT
  for _ = 1, count do
    host:advance(dt)
    host:step_physics(dt, rt)
    rt:on_step(dt)
  end
end

describe("按需动态攀爬门控、全生命周期复位与离线三维运动物理仿真 (#109)", function()
  it("玩家常开攀爬、假人静止与巡逻均永禁攀爬、AI 蛋仔常规移动破冰拼刀保持门控关闭且切换幂等", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 1091 })
    local rt = Runtime.new(host.ports, { aiEnabled = true })
    rt:set_ai_target_population(0)

    rt:on_player_join("p1", "Alice")
    host:set_player_position("p1", 50.0, 0.0, 50.0)
    local pChar = host:get_character("p1")
    assert.is_true(pChar.controller.climbEnabled)
    assert.is_true(pChar.controller.states.Climbing)
    assert.are.equal(Config.CLIMB_SPEED, pChar.controller.climbSpeed)
    assert.is_true(host.ports.world.set_climb_enabled("p1", false))
    assert.is_true(pChar.controller.climbEnabled)

    rt:on_gm_command("p1", { action = "spawn_dummy", preset = "normal" }, true)
    local dummyUid = nil
    for uid, p in pairs(rt.players) do
      if p.isDummy then
        dummyUid = uid
        break
      end
    end
    assert.is_not_nil(dummyUid)
    local dChar = host:get_character(dummyUid)
    assert.is_false(dChar.controller.climbEnabled)
    assert.is_false(dChar.controller.states.Climbing)
    assert.are.equal(Config.CLIMB_SPEED, dChar.controller.climbSpeed)
    assert.is_false(host.ports.world.set_climb_enabled(dummyUid, true))
    assert.is_false(dChar.controller.climbEnabled)

    rt:on_gm_command("p1", { action = "dummy_action", op = "toggle_patrol" }, true)
    step_sim_ticks(host, rt, 30)
    assert.is_false(dChar.controller.climbEnabled)
    assert.is_false(dChar.controller.states.Climbing)
    assert.is_false(host.ports.world.set_climb_enabled(dummyUid, true))
    assert.is_false(dChar.controller.climbEnabled)

    local bot1 = rt:spawn_bot({ x = 0.0, y = 0.0, z = -34.5 })
    local bot2 = rt:spawn_bot({ x = 2.5, y = 0.0, z = -34.5 })
    assert.is_not_nil(bot1)
    assert.is_not_nil(bot2)
    bot1.runStats = { lv = 2, cnt = 2 }
    bot1.stats = Stats.compute(bot1.permStats, bot1.runStats, false, false, false)
    Stats.refill_blades(bot1)
    bot2.runStats = { lv = 2, cnt = 2 }
    bot2.stats = Stats.compute(bot2.permStats, bot2.runStats, false, false, false)
    Stats.refill_blades(bot2)
    local b1Char = host:get_character(bot1.userId)
    local b2Char = host:get_character(bot2.userId)
    assert.is_false(b1Char.controller.climbEnabled)
    assert.is_false(b1Char.controller.states.Climbing)
    assert.are.equal(Config.CLIMB_SPEED, b1Char.controller.climbSpeed)

    rt.arena:spawn_gm_ice(Config.ICE_KIND.NORMAL, 1.2, 0.0, -33.5, host.ports.clock.rand)
    bot1.protectedEnd = 0.0
    bot2.protectedEnd = 0.0
    for _ = 1, 60 do
      step_sim_ticks(host, rt, 1)
      assert.is_false(b1Char.controller.climbEnabled)
      assert.is_false(b2Char.controller.climbEnabled)
    end

    local ports = rt.botManager.ports
    assert.is_function(ports.set_climb_enabled)
    assert.is_function(ports.roll_player)

    local writes0 = b1Char.controller.climbWriteCount or 0
    assert.is_false(ports.set_climb_enabled(bot1.userId, false))
    assert.are.equal(writes0, b1Char.controller.climbWriteCount or 0)

    assert.is_true(ports.set_climb_enabled(bot1.userId, true))
    assert.is_true(b1Char.controller.climbEnabled)
    assert.are.equal(writes0 + 1, b1Char.controller.climbWriteCount)
    assert.is_true(ports.set_climb_enabled(bot1.userId, true))
    assert.are.equal(writes0 + 1, b1Char.controller.climbWriteCount)

    local rollsBefore = #host:get_roll_calls()
    assert.is_true(ports.roll_player(bot1.userId))
    assert.are.equal(rollsBefore + 1, #host:get_roll_calls())
  end)

  it("已开启攀爬门控的 AI 蛋仔遭遇眩晕、阵亡、复活重刷或退场移除时立即强制复位为 false", function()
    local host = FakeHost.new({ start_time = 10.0, seed = 1092 })
    local rt = Runtime.new(host.ports, { aiEnabled = true })
    rt:set_ai_target_population(0)

    rt:on_player_join("caster", "Caster")
    host:set_player_position("caster", 0.0, 0.0, -33.0)
    local caster = rt:get_player("caster")
    caster.protectedEnd = 0.0

    local bot = rt:spawn_bot({ x = 0.0, y = 0.0, z = -30.0 })
    bot.protectedEnd = 0.0
    bot.invulnerableEnd = 0.0
    local bChar = host:get_character(bot.userId)
    local ports = rt.botManager.ports

    assert.is_true(ports.set_climb_enabled(bot.userId, true))
    assert.is_true(bChar.controller.climbEnabled)
    Stats.apply_held_item(caster, Config.HELD_ITEM.FLASHBANG)
    local stunRes = rt:on_intent("caster", { kind = Config.INTENT_KIND.USE_HELD_ITEM })
    assert.is_true(stunRes.used)
    assert.is_false(bChar.controller.climbEnabled)
    assert.is_false(bChar.controller.states.Climbing)
    assert.is_false(ports.roll_player(bot.userId))

    step_sim_ticks(host, rt, math.ceil(Config.FLASHBANG_DURATION / Config.FIXED_DT) + 5)

    assert.is_true(ports.set_climb_enabled(bot.userId, true))
    assert.is_true(bChar.controller.climbEnabled)
    bot.blades = { 0, 0 }
    bot.health = 1
    bot.protectedEnd = 0.0
    bot.invulnerableEnd = 0.0
    caster.protectedEnd = 0.0
    Stats.refill_blades(caster)
    for _ = 1, 95 do
      host:set_player_position("caster", 0.0, 0.0, -32.0)
      host:set_player_position(bot.userId, 0.0, 0.0, -30.5)
      step_sim_ticks(host, rt, 1)
      if bot.state == Config.PLAYER_STATE.DEAD then
        break
      end
    end
    assert.are.equal(Config.PLAYER_STATE.DEAD, bot.state)
    assert.is_false(bChar.controller.climbEnabled)
    assert.is_false(bChar.controller.states.Climbing)
    assert.is_false(ports.roll_player(bot.userId))

    bChar.controller.climbEnabled = true
    bChar.controller.states.Climbing = true
    local respRes = rt:respawn_player(bot.userId, Config.RESPAWN_MODE.AUTO, host.ports.clock.now())
    assert.is_true(respRes.respawned)
    assert.is_false(bChar.controller.climbEnabled)
    assert.is_false(bChar.controller.states.Climbing)

    assert.is_true(ports.set_climb_enabled(bot.userId, true))
    assert.is_true(bChar.controller.climbEnabled)
    rt:on_player_leave(bot.userId)
    assert.is_nil(rt:get_player_snapshot(bot.userId))
    local destroyed = host:get_destroyed_history()
    assert.are.equal(bot.userId, destroyed[#destroyed].userId)
    assert.is_false(destroyed[#destroyed].climbEnabledBeforeDestroy)
  end)
end)
