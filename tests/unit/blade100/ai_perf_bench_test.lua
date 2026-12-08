local Config = require("common.kernel.api").Config
local AiConfig = require("server.ai_bots.api").AiConfig
local FakeHost = require("tests.support.fake_host")
local Runtime = require("server.app.api").Runtime

local function is_finite_number(v)
  return type(v) == "number" and v == v and math.abs(v) < math.huge
end

describe("blade100 AI 100-player performance benchmark & quota guard (R-069)", function()
  it("1 真人 + 99 Bot 连续步进 600 ticks：每帧 think 数 <= 16、平均耗时可控、全部 Bot 无 NaN 且无越界", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 9001 })
    local rt = Runtime.new(host, { aiEnabled = true })
    rt:set_ai_target_population(100)

    rt:on_player_join("real_host", "BenchPlayer")
    host:set_player_position("real_host", 0.0, Config.SPAWN_DEFAULT_Y, 0.0)

    for _ = 1, 99 do
      local bot = rt:spawn_bot()
      assert.is_not_nil(bot)
    end
    assert.are.equal(99, rt:get_bot_count())

    local totalTicks = 600
    local dt = Config.FIXED_DT
    local maxThinkPerTick = 0
    local totalThinkCount = 0
    local arenaLimit = Config.ARENA_HALF_EXTENT + 1e-6

    local aiElapsedSec = 0.0
    local origStepTick = rt.botManager.step_tick
    rt.botManager.step_tick = function(mgr, ...)
      local t0 = os.clock()
      local ret = origStepTick(mgr, ...)
      aiElapsedSec = aiElapsedSec + (os.clock() - t0)
      return ret
    end

    local tStart = os.clock()
    for tick = 1, totalTicks do
      host:advance(dt)
      if host.step_physics then
        host.step_physics(dt, rt)
      end
      rt:on_step(dt)

      local thinkCount = rt.botManager and rt.botManager.lastTickThinkCount or 0
      assert.is_true(thinkCount <= AiConfig.MAX_THINKS_PER_TICK)
      if thinkCount > maxThinkPerTick then
        maxThinkPerTick = thinkCount
      end
      totalThinkCount = totalThinkCount + thinkCount

      if tick % 60 == 0 then
        for uid, p in pairs(rt.players or {}) do
          if p and (p.isBot == true or Config.is_bot_user_id(uid)) then
            local x, y, z = host.get_player_position(uid)
            assert.is_true(is_finite_number(x))
            assert.is_true(is_finite_number(y))
            assert.is_true(is_finite_number(z))
            assert.is_true(math.abs(x) <= arenaLimit)
            assert.is_true(math.abs(z) <= arenaLimit)
          end
        end
      end
    end
    local elapsedSec = os.clock() - tStart
    local avgMsPerTick = (elapsedSec * 1000.0) / totalTicks
    local aiAvgMsPerTick = (aiElapsedSec * 1000.0) / totalTicks

    print(string.format(
      "[ai_perf_bench] 100-player x %d ticks: fullAvg=%.4fms/tick, aiOnlyAvg=%.4fms/tick, totalThinks=%d, maxThinks/tick=%d (cap=%d)",
      totalTicks,
      avgMsPerTick,
      aiAvgMsPerTick,
      totalThinkCount,
      maxThinkPerTick,
      AiConfig.MAX_THINKS_PER_TICK
    ))

    assert.is_true(totalThinkCount > 0)
    assert.is_true(maxThinkPerTick <= AiConfig.MAX_THINKS_PER_TICK)
    assert.is_true(avgMsPerTick < 15.0)
    assert.is_true(aiAvgMsPerTick < 5.0)

    for uid, p in pairs(rt.players or {}) do
      if p and (p.isBot == true or Config.is_bot_user_id(uid)) then
        local x, y, z = host.get_player_position(uid)
        assert.is_true(is_finite_number(x))
        assert.is_true(is_finite_number(y))
        assert.is_true(is_finite_number(z))
        assert.is_true(math.abs(x) <= arenaLimit)
        assert.is_true(math.abs(z) <= arenaLimit)
      end
    end
  end)
end)
