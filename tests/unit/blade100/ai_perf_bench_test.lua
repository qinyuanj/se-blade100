-- 百人同屏（1 真人 + 99 Bot）连续 600 ticks（20s）性能基准与帧耗时硬护栏（R-069）测试
local Config = require("common.blade100.config")
local AiConfig = require("server.blade100.domain.ai_config")
local FakeHost = require("tests.support.fake_host")
local Runtime = require("server.blade100.runtime")

local function is_finite_number(v)
  return type(v) == "number" and v == v and math.abs(v) < math.huge
end

describe("blade100 AI 100-player performance benchmark & quota guard (R-069)", function()
  it("1 真人 + 99 Bot 连续步进 600 ticks：每帧 think 数 <= 16、平均耗时可控、全部 Bot 无 NaN 且无越界", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 9001 })
    local rt = Runtime.new(host, { aiEnabled = true })
    rt:set_ai_target_population(100)

    -- 1 名真人入房并置于场地中心
    rt:on_player_join("real_host", "BenchPlayer")
    host:set_player_position("real_host", 0.0, Config.SPAWN_DEFAULT_Y, 0.0)

    -- 预生成 99 名 Bot 达到 100 人满载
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

      -- 每 60 tick 抽查一次所有 Bot 坐标完整性与边界约束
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

    -- 输出可读压测指标供报告采信
    print(string.format(
      "[ai_perf_bench] 100-player x %d ticks: fullAvg=%.4fms/tick, aiOnlyAvg=%.4fms/tick, totalThinks=%d, maxThinks/tick=%d (cap=%d)",
      totalTicks,
      avgMsPerTick,
      aiAvgMsPerTick,
      totalThinkCount,
      maxThinkPerTick,
      AiConfig.MAX_THINKS_PER_TICK
    ))

    -- 确认 AI 调度真实运行（非空转）且单帧耗时在红线内
    assert.is_true(totalThinkCount > 0)
    assert.is_true(maxThinkPerTick <= AiConfig.MAX_THINKS_PER_TICK)
    assert.is_true(avgMsPerTick < 15.0)
    assert.is_true(aiAvgMsPerTick < 5.0)

    -- 终态全量校验全部 Bot 无 NaN 坐标且未越出 ±200m 边界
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
