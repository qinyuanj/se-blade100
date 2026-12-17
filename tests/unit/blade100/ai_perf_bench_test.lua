local Config = require("common.kernel.api").Config
local SpatialTopology = require("common.kernel.api").SpatialTopology
local AiConfig = require("server.ai_bots.ai_config")
local FakeHost = require("tests.support.fake_host")
local Runtime = require("server.app.api").Runtime

local function is_finite_number(v)
  return type(v) == "number" and v == v and math.abs(v) < math.huge
end

describe("blade100 AI 100-player performance benchmark & quota guard (R-069)", function()
  it("1 真人 + 99 Bot 连续步进 600 ticks：每帧 think 数 <= 16、LOD2 零半空卡滞、全员无 NaN 无越界（可选 perf gate）", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 9001 })
    local rt = Runtime.new(host.ports, { aiEnabled = true, targetPopulation = 100 })

    rt:on_player_join("real_host", "BenchPlayer")
    host:set_player_position("real_host", 0.0, Config.SPAWN_DEFAULT_Y, 0.0)

    for _ = 1, 99 do
      local bot = rt:spawn_bot()
      assert.is_not_nil(bot)
    end
    assert.are.equal(99, rt:get_room_snapshot().counts.bots)

    local totalTicks = 600
    local dt = Config.FIXED_DT
    local maxThinkPerTick = 0
    local totalThinkCount = 0
    local arenaLimit = Config.ARENA_HALF_EXTENT + 1e-6

    local aiElapsedSec = 0.0
    local lastThinkCount = 0
    local origStepTick = rt.botManager.step_tick
    rt.botManager.step_tick = function(mgr, ...)
      local t0 = os.clock()
      local ret = origStepTick(mgr, ...)
      aiElapsedSec = aiElapsedSec + (os.clock() - t0)
      lastThinkCount = ret or 0
      return ret
    end

    local tStart = os.clock()
    local prevPos = {}
    local stuckNearObstacleCount = 0
    local sampleCount = 0
    local lod2AirTicks = {}
    local lod2SampleTicks = 0
    local lod2MidAirStuckCount = 0
    for tick = 1, totalTicks do
      if tick == 301 then
        host:set_player_position("real_host", 85.0, Config.SPAWN_DEFAULT_Y, -85.0)
      end

      host:advance(dt)
      if host.step_physics then
        host:step_physics(dt, rt)
      end
      rt:on_step(dt)

      local thinkCount = lastThinkCount
      assert.is_true(thinkCount <= AiConfig.MAX_THINKS_PER_TICK)
      if thinkCount > maxThinkPerTick then
        maxThinkPerTick = thinkCount
      end
      totalThinkCount = totalThinkCount + thinkCount

      local botEntries = rt.botManager and rt.botManager.botEntries or {}
      for i = 1, #botEntries do
        local entry = botEntries[i]
        if entry and (entry.lodLevel or 0) >= 2 then
          local uid = entry.userId
          local p = rt.players and rt.players[uid]
          if p and p.state == Config.PLAYER_STATE.ALIVE then
            lod2SampleTicks = lod2SampleTicks + 1
            local x, y, z = host.ports.world.get_player_position(uid)
            local unsupportedMidAir = (y > 0.15)
              and (not SpatialTopology.is_point_supported(x, y, z, 0.50))
              and (SpatialTopology.sample_ramp_y(x, y, z, 0.50) == nil)
            if unsupportedMidAir then
              local curAir = (lod2AirTicks[uid] or 0) + 1
              lod2AirTicks[uid] = curAir
              if curAir == 75 then
                lod2MidAirStuckCount = lod2MidAirStuckCount + 1
              end
            else
              lod2AirTicks[uid] = 0
            end
          else
            lod2AirTicks[uid] = 0
          end
        end
      end

      if tick % 60 == 0 then
        local roomSnap = rt:get_room_snapshot()
        for uid, p in pairs(roomSnap.players) do
          if p and (p.isBot == true or Config.is_bot_user_id(uid)) then
            local x, y, z = host.ports.world.get_player_position(uid)
            assert.is_true(is_finite_number(x))
            assert.is_true(is_finite_number(y))
            assert.is_true(is_finite_number(z))
            assert.is_true(math.abs(x) <= arenaLimit)
            assert.is_true(math.abs(z) <= arenaLimit)
            if p.state == Config.PLAYER_STATE.ALIVE then
              local last = prevPos[uid]
              if last then
                sampleCount = sampleCount + 1
                local ddx = x - last.x
                local ddz = z - last.z
                local movedSq = ddx * ddx + ddz * ddz
                if movedSq < 0.25 and SpatialTopology.is_point_blocked(x, y, z, 2.0) then
                  stuckNearObstacleCount = stuckNearObstacleCount + 1
                end
              end
              prevPos[uid] = { x = x, z = z }
            end
          end
        end
      end
    end
    local elapsedSec = os.clock() - tStart
    local avgMsPerTick = (elapsedSec * 1000.0) / totalTicks
    local aiAvgMsPerTick = (aiElapsedSec * 1000.0) / totalTicks
    local stuckRatio = sampleCount > 0 and (stuckNearObstacleCount / sampleCount) or 0.0

    print(string.format(
      "[ai_perf_bench] 100-player x %d ticks: fullAvg=%.4fms/tick, aiOnlyAvg=%.4fms/tick, totalThinks=%d, maxThinks/tick=%d (cap=%d), lod2Samples=%d, lod2MidAirStuck=%d, wallStuckRatio=%.4f",
      totalTicks,
      avgMsPerTick,
      aiAvgMsPerTick,
      totalThinkCount,
      maxThinkPerTick,
      AiConfig.MAX_THINKS_PER_TICK,
      lod2SampleTicks,
      lod2MidAirStuckCount,
      stuckRatio
    ))

    assert.is_true(totalThinkCount > 0)
    assert.is_true(maxThinkPerTick <= AiConfig.MAX_THINKS_PER_TICK)
    if os.getenv("BLADE100_PERF_GATE") == "1" then
      assert.is_true(avgMsPerTick < 15.0)
      assert.is_true(
        aiAvgMsPerTick < 1.0,
        string.format("expected aiOnlyAvg < 1.0ms/tick, got %.4fms/tick", aiAvgMsPerTick)
      )
    end
    assert.is_true(lod2SampleTicks > 0, "expected active LOD2 samples in benchmark")
    assert.are.equal(0, lod2MidAirStuckCount, "expected zero LOD2 mid-air stuck bots")
    assert.is_true(stuckRatio <= 0.08, "wallStuckRatio=" .. tostring(stuckRatio))

    local finalSnap = rt:get_room_snapshot()
    for uid, p in pairs(finalSnap.players) do
      if p and (p.isBot == true or Config.is_bot_user_id(uid)) then
        local x, y, z = host.ports.world.get_player_position(uid)
        assert.is_true(is_finite_number(x))
        assert.is_true(is_finite_number(y))
        assert.is_true(is_finite_number(z))
        assert.is_true(math.abs(x) <= arenaLimit)
        assert.is_true(math.abs(z) <= arenaLimit)
      end
    end
  end)
end)
