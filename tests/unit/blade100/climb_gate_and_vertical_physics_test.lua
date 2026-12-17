local KernelApi = require("common.kernel.api")
local Config = KernelApi.Config
local SpatialTopology = KernelApi.SpatialTopology
local Stats = KernelApi.Stats
local AiConfig = require("server.ai_bots.ai_config")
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
    local rt = Runtime.new(host.ports, { aiEnabled = true, targetPopulation = 0 })

    rt:on_player_join("p1", "Alice")
    host:set_player_position("p1", 50.0, 0.0, 50.0)
    local pChar = host:get_character("p1")
    assert.is_true(pChar.controller.climbEnabled)
    assert.is_true(pChar.controller.states.Climbing)
    assert.are.equal(Config.CLIMB_SPEED, pChar.controller.climbSpeed)
    assert.is_true(host.ports.world.set_climb_enabled("p1", false))
    assert.is_true(pChar.controller.climbEnabled)

    local dummyRes = rt:on_gm_command("p1", { action = "spawn_dummy", preset = "normal" }, true)
    assert.is_true(dummyRes.ok)
    local dummyUid = dummyRes.dummyId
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

    -- 经标准 GM 水位指令自然填房产出 2 只 AI 蛋仔，待出生保护过期后放置到平地冰块旁测试常规破冰/拼刀
    assert.is_true(rt:on_gm_command("p1", { action = "ai_set_target", count = 3 }, true).ok)
    step_sim_ticks(host, rt, AiConfig.POPULATION_STEP_TICKS)
    assert.is_true(rt:on_gm_command("p1", { action = "ai_set_target", count = 0 }, true).ok)
    local botIds = rt:get_room_snapshot().ai.botIds
    assert.are.equal(2, #botIds)
    local bot1Id, bot2Id = botIds[1], botIds[2]

    local b1Char = host:get_character(bot1Id)
    local b2Char = host:get_character(bot2Id)
    assert.is_false(b1Char.controller.climbEnabled)
    assert.is_false(b1Char.controller.states.Climbing)
    assert.are.equal(Config.CLIMB_SPEED, b1Char.controller.climbSpeed)

    -- 推进出生保护自然过期并将两只 Bot 放置于平地常规破冰与拼刀区域（避开高台攀爬墙触发）
    step_sim_ticks(host, rt, 155)
    host:set_player_position(bot1Id, 0.0, 0.0, -34.5)
    host:set_player_position(bot2Id, 2.5, 0.0, -34.5)
    rt.arena:spawn_gm_ice(Config.ICE_KIND.NORMAL, 1.2, 0.0, -33.5, host.ports.clock.rand)
    for _ = 1, 60 do
      step_sim_ticks(host, rt, 1)
      assert.is_false(b1Char.controller.climbEnabled)
      assert.is_false(b2Char.controller.climbEnabled)
    end

    local ports = rt.botManager.ports
    assert.is_function(ports.set_climb_enabled)
    assert.is_function(ports.roll_player)

    local writes0 = b1Char.controller.climbWriteCount or 0
    assert.is_false(ports.set_climb_enabled(bot1Id, false))
    assert.are.equal(writes0, b1Char.controller.climbWriteCount or 0)

    assert.is_true(ports.set_climb_enabled(bot1Id, true))
    assert.is_true(b1Char.controller.climbEnabled)
    assert.are.equal(writes0 + 1, b1Char.controller.climbWriteCount)
    assert.is_true(ports.set_climb_enabled(bot1Id, true))
    assert.are.equal(writes0 + 1, b1Char.controller.climbWriteCount)

    local rollsBefore = #host:get_roll_calls()
    assert.is_true(ports.roll_player(bot1Id))
    assert.are.equal(rollsBefore + 1, #host:get_roll_calls())
  end)

  it("已开启攀爬门控的 AI 蛋仔遭遇眩晕、阵亡、复活重刷或退场移除时立即强制复位为 false", function()
    local host = FakeHost.new({ start_time = 10.0, seed = 1092 })
    local rt = Runtime.new(host.ports, { aiEnabled = true, targetPopulation = 2 })

    rt:on_player_join("caster", "Caster")
    host:set_player_position("caster", 0.0, 0.0, -33.0)
    -- 自然填房 1 只 AI 蛋仔并等待双方出生保护过期（保持 targetPopulation=2 使 Bot 阵亡后走正常自动复活而非超额淘汰）
    step_sim_ticks(host, rt, AiConfig.POPULATION_STEP_TICKS)
    local botIds = rt:get_room_snapshot().ai.botIds
    assert.are.equal(1, #botIds)
    local botId = botIds[1]
    step_sim_ticks(host, rt, 155)
    assert.is_false(rt:get_player_snapshot("caster").isProtected)
    assert.is_false(rt:get_player_snapshot(botId).isProtected)

    host:set_player_position("caster", 0.0, 0.0, -33.0)
    host:set_player_position(botId, 0.0, 0.0, -30.0)
    local bChar = host:get_character(botId)
    local ports = rt.botManager.ports

    assert.is_true(ports.set_climb_enabled(botId, true))
    assert.is_true(bChar.controller.climbEnabled)
    assert.is_true(rt:on_gm_command("caster", { action = "give_held_item", itemId = Config.HELD_ITEM.FLASHBANG }, true).ok)
    local stunRes = rt:on_intent("caster", { kind = Config.INTENT_KIND.USE_HELD_ITEM })
    assert.is_true(stunRes.used)
    assert.is_false(bChar.controller.climbEnabled)
    assert.is_false(bChar.controller.states.Climbing)
    assert.is_false(ports.roll_player(botId))

    step_sim_ticks(host, rt, math.ceil(Config.FLASHBANG_DURATION / Config.FIXED_DT) + 5)

    assert.is_true(ports.set_climb_enabled(botId, true))
    assert.is_true(bChar.controller.climbEnabled)
    assert.is_true(rt:on_gm_command("caster", { action = "max_all_stats" }, true).ok)
    assert.is_true(rt:on_gm_command("caster", { action = "apply_shield" }, true).ok)
    for _ = 1, 95 do
      host:set_player_position("caster", 0.0, 0.0, -32.0)
      host:set_player_position(botId, 0.0, 0.0, -30.5)
      step_sim_ticks(host, rt, 1)
      if rt:get_player_snapshot(botId).state == Config.PLAYER_STATE.DEAD then
        break
      end
    end
    assert.are.equal(Config.PLAYER_STATE.DEAD, rt:get_player_snapshot(botId).state)
    assert.is_false(bChar.controller.climbEnabled)
    assert.is_false(bChar.controller.states.Climbing)
    assert.is_false(ports.roll_player(botId))

    -- 模拟复活前控制器残留攀爬标志，验证标准自动复活倒计时完成后强制复位为 false
    bChar.controller.climbEnabled = true
    bChar.controller.states.Climbing = true
    local waitTicks = math.ceil((Stats.respawn_wait_seconds(0, 0) + 1.5) * Config.TICK_RATE)
    for _ = 1, waitTicks do
      step_sim_ticks(host, rt, 1)
      local s = rt:get_player_snapshot(botId)
      if s and s.state == Config.PLAYER_STATE.ALIVE then
        break
      end
    end
    assert.are.equal(Config.PLAYER_STATE.ALIVE, rt:get_player_snapshot(botId).state)
    assert.is_false(bChar.controller.climbEnabled)
    assert.is_false(bChar.controller.states.Climbing)

    assert.is_true(ports.set_climb_enabled(botId, true))
    assert.is_true(bChar.controller.climbEnabled)
    rt:on_player_leave(botId)
    assert.is_nil(rt:get_player_snapshot(botId))
    local destroyed = host:get_destroyed_history()
    assert.are.equal(botId, destroyed[#destroyed].userId)
    assert.is_false(destroyed[#destroyed].climbEnabledBeforeDestroy)
  end)
end)
