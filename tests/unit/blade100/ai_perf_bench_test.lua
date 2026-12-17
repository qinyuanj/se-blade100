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

    local allBotIds = {}
    for _ = 1, 99 do
      local bot = rt:spawn_bot()
      assert.is_not_nil(bot)
      allBotIds[#allBotIds + 1] = bot.userId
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

    collectgarbage("collect")
    local fullElapsedSec = 0.0
    local prevPos = {}
    local stuckNearObstacleCount = 0
    local sampleCount = 0
    local lod2AirTicks = {}
    local lod2SampleTicks = 0
    local lod2MidAirStuckCount = 0
    local lod2Uids = {}
    local lod2Count = 0
    local lodRefreshTicks = AiConfig.LOD.REFRESH_TICKS
    local lod2DistSq = AiConfig.LOD.MID_DIST * AiConfig.LOD.MID_DIST
    for tick = 1, totalTicks do
      if tick == 301 then
        host:set_player_position("real_host", 85.0, Config.SPAWN_DEFAULT_Y, -85.0)
      end

      local tStepStart = os.clock()
      host:advance(dt)
      if host.step_physics then
        host:step_physics(dt, rt)
      end
      rt:on_step(dt)
      fullElapsedSec = fullElapsedSec + (os.clock() - tStepStart)

      local thinkCount = lastThinkCount
      assert.is_true(thinkCount <= AiConfig.MAX_THINKS_PER_TICK)
      if thinkCount > maxThinkPerTick then
        maxThinkPerTick = thinkCount
      end
      totalThinkCount = totalThinkCount + thinkCount

      -- 与 LOD 刷新周期同步，基于公开宿主坐标与 MID_DIST=130m 识别 LOD2 个体（零额外快照 GC 污染基准）
      if tick == 1 or tick % lodRefreshTicks == 0 then
        local hx, _, hz = host.ports.world.get_player_position("real_host")
        lod2Count = 0
        for i = 1, #allBotIds do
          local uid = allBotIds[i]
          local bx, _, bz = host.ports.world.get_player_position(uid)
          if bx ~= nil and hx ~= nil then
            local dx = bx - hx
            local dz = bz - hz
            if (dx * dx + dz * dz) > lod2DistSq then
              lod2Count = lod2Count + 1
              lod2Uids[lod2Count] = uid
            end
          end
        end
      end

      for i = 1, lod2Count do
        local uid = lod2Uids[i]
        local char = host:get_character(uid)
        local isAlive = char and char.attrs and char.attrs[Config.ATTRS.STATE] == Config.PLAYER_STATE.ALIVE
        if isAlive then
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

      if tick % 60 == 0 then
        local roomSnap = rt:get_room_snapshot()
        allBotIds = roomSnap.ai.botIds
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
    local avgMsPerTick = (fullElapsedSec * 1000.0) / totalTicks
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
