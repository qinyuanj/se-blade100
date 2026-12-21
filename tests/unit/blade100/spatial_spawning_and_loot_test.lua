local Config = require("common.kernel.api").Config
local SpatialTopology = require("common.kernel.api").SpatialTopology
local Rng = require("server.core.api").Rng
local Arena = require("server.combat_arena.api").Arena
local Runtime = require("server.app.api").Runtime
local FakeHost = require("tests.support.fake_host")
local CombatTestHelpers = require("tests.support.combat_test_helpers")

local spawnTick = 0
local function spawn_all_kill_drops(arena, victim, x, y, z, rand, now, opts)
  spawnTick = spawnTick + 1
  local drops = {}
  local function on_spawn(drop) drops[#drops + 1] = drop end
  arena:spawn_kill_drops(victim, x, y, z, rand, now, opts, nil, on_spawn, nil, spawnTick)
  spawnTick = spawnTick + 1
  arena:step_pending_kill_drops(now, on_spawn, nil, spawnTick)
  return drops
end

describe("Spec #68 3D 安全出生、双池 POI 冰块刷新与按层掉落物散布", function()
  it("连续 300 次安全出生采点全部在 200m 安全区内、零嵌入静态障碍且位于外环发育带或十字主干道", function()
    local arena = Arena.new()
    local rng = Rng.new(6801)
    local aliveOthers = {
      { x = 82.0, y = SpatialTopology.L0_Y, z = 0.0 },
      { x = -82.0, y = SpatialTopology.L0_Y, z = 0.0 },
      { x = 0.0, y = SpatialTopology.L0_Y, z = 50.0 },
    }

    local outerOrCorridorCount = 0
    for _ = 1, 300 do
      local sx, sy, sz = arena:pick_spawn_position(aliveOthers, rng.nextFloat)
      assert.is_not_nil(sx)
      assert.is_near(SpatialTopology.L0_Y, sy, 1e-6)
      assert.is_true(math.abs(sx) <= SpatialTopology.SAFE_HALF_EXTENT + 1e-6)
      assert.is_true(math.abs(sz) <= SpatialTopology.SAFE_HALF_EXTENT + 1e-6)
      assert.is_false(SpatialTopology.is_point_blocked(sx, sy, sz, 1.5))

      if SpatialTopology.is_in_outer_ring(sx, sz) or SpatialTopology.is_in_cross_corridor(sx, sz) then
        outerOrCorridorCount = outerOrCorridorCount + 1
      end
    end

    assert.is_true(outerOrCorridorCount >= 285)
  end)

  it("存在附近敌方蛋仔时，安全出生仍优先远离敌方蛋仔", function()
    local arena = Arena.new()
    local rng = Rng.new(6802)
    local crowdedEast = {}
    for i = 1, 12 do
      crowdedEast[i] = { x = 80.0, y = SpatialTopology.L0_Y, z = -30.0 + i * 5.0 }
    end

    local farCount = 0
    for _ = 1, 60 do
      local sx, sy, sz = arena:pick_spawn_position(crowdedEast, rng.nextFloat)
      assert.is_false(SpatialTopology.is_point_blocked(sx, sy, sz, 1.5))
      local minD2 = math.huge
      for i = 1, #crowdedEast do
        local dx = sx - crowdedEast[i].x
        local dz = sz - crowdedEast[i].z
        local d2 = dx * dx + dz * dz
        if d2 < minD2 then
          minD2 = d2
        end
      end
      if minD2 >= Config.SPAWN_SAFE_MIN_DIST * Config.SPAWN_SAFE_MIN_DIST then
        farCount = farCount + 1
      end
    end

    assert.is_true(farCount >= 55)
  end)

  it("双池 3D 冰块刷新同时覆盖 L0 避障随机点与 L0/L1/L2 POI 锚点，且 L2/L1 高台稳定产出高权重稀有冰块", function()
    local arena = Arena.new()
    local rng = Rng.new(6803)

    local byLayer = { [0] = 0, [1] = 0, [2] = 0 }
    local rareByLayer = { [0] = 0, [1] = 0, [2] = 0 }
    local highValueOnUpper = 0
    local function on_spawn(block)
      local ix, iy, iz = block.x, block.y, block.z
      assert.is_true(math.abs(ix) <= SpatialTopology.SAFE_HALF_EXTENT + 1e-6)
      assert.is_true(math.abs(iz) <= SpatialTopology.SAFE_HALF_EXTENT + 1e-6)
      assert.is_false(SpatialTopology.is_point_blocked(ix, iy, iz, Config.ICE_BLOCK_RADIUS))

      local layer = SpatialTopology.get_layer_index(iy)
      assert.is_near(SpatialTopology.FLOOR_LEVELS[layer + 1], iy, 1e-6)
      byLayer[layer] = byLayer[layer] + 1
      if block.kind == Config.ICE_KIND.RARE then
        rareByLayer[layer] = rareByLayer[layer] + 1
      end
      if layer >= 1 and (
        block.rewardId == Config.HELD_ITEM.INVULNERABLE_SHIELD
        or block.rewardId == Config.HELD_ITEM.SPEED_BOOST
        or block.rewardId == Config.HELD_ITEM.POTION
        or block.rewardId == Config.HELD_ITEM.FLASHBANG
      ) then
        highValueOnUpper = highValueOnUpper + 1
      end
    end

    for cycle = 1, 8 do
      local now = cycle * Config.ICE_REFILL_INTERVAL
      for _ = 1, Config.ICE_REFILL_TICKS do
        arena:step_ice_refill(30, {}, rng.nextFloat, now, on_spawn)
      end
    end

    assert.is_true(byLayer[0] > 0)
    assert.is_true(byLayer[1] > 0)
    assert.is_true(byLayer[2] > 0)
    assert.is_true((rareByLayer[2] / byLayer[2]) > (rareByLayer[0] / byLayer[0]))
    assert.is_true((rareByLayer[1] / byLayer[1]) > (rareByLayer[0] / byLayer[0]))
    assert.is_true(highValueOnUpper >= 1)
  end)

  it("L1/L2 与粗柱旁破冰、击杀及红名终结掉落保持来源高台高度、不嵌入障碍且 L0 无法跨层拾取", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 6804 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("p_l0", "L0蛋仔")
    host:set_player_position("p_l0", 60.0, SpatialTopology.L0_Y, 60.0)
    local iceDropId, iceDrop = CombatTestHelpers.spawn_kill_drop(host, rt, {
      killerId = "p_l2",
      killerName = "L2蛋仔",
      victimId = "v_l2",
      victimName = "L2目标",
      x = 3.5,
      y = SpatialTopology.L2_Y,
      z = -3.5,
      leaveVictim = true,
    })
    assert.is_not_nil(iceDrop)
    assert.is_near(SpatialTopology.L2_Y, iceDrop.y, 1e-6)

    local probeArena = Arena.new()
    local victimL1 = {
      userId = "victim_l1",
      runStats = { lv = 2, cnt = 2, spd = 1, len = 1, move = 0, hp = 0 },
    }
    local killDropsL1 = spawn_all_kill_drops(probeArena,
      victimL1, 54.0, SpatialTopology.L1_Y, -54.0, host.ports.clock.rand, host.ports.clock.now(), { shutdown = true }
    )
    assert.is_not_nil(killDropsL1)
    assert.are.equal(Config.KILL_DROP_MAX_COUNT + Config.SHUTDOWN_EXTRA_DROP_COUNT, #killDropsL1)
    for i = 1, #killDropsL1 do
      assert.is_near(SpatialTopology.L1_Y, killDropsL1[i].y, 1e-6)
    end

    local victimPillar = {
      userId = "victim_pillar",
      runStats = { lv = 2, cnt = 2, spd = 1, len = 0, move = 0, hp = 0 },
    }
    for _ = 1, 20 do
      local drops = spawn_all_kill_drops(probeArena,
        victimPillar, 43.2, SpatialTopology.L0_Y, 46.5, host.ports.clock.rand, host.ports.clock.now(), { shutdown = true }
      )
      for i = 1, #drops do
        local sp = drops[i]
        assert.is_near(SpatialTopology.L0_Y, sp.y, 1e-6)
        assert.is_true(math.abs(sp.x) <= SpatialTopology.SAFE_HALF_EXTENT + 1e-6)
        assert.is_true(math.abs(sp.z) <= SpatialTopology.SAFE_HALF_EXTENT + 1e-6)
        assert.is_false(SpatialTopology.is_point_blocked(sp.x, sp.y, sp.z, 0.5))
      end
    end

    host:set_player_position("p_l0", iceDrop.x, SpatialTopology.L0_Y, iceDrop.z)
    host:set_player_position("p_l2", iceDrop.x + 10.0, SpatialTopology.L2_Y, iceDrop.z)

    host:tick_frames(rt, 18, Config.FIXED_DT)
    assert.is_not_nil(host:get_world_drops()[iceDropId])

    host:set_player_position("p_l2", iceDrop.x, SpatialTopology.L2_Y, iceDrop.z)
    host:tick_frames(rt, 1, Config.FIXED_DT)
    assert.is_nil(host:get_world_drops()[iceDropId])
  end)

  it("L2 王座边缘与 L1 高台边缘破冰/击杀掉落物全部落在有效高台支撑范围内，绝不悬空", function()
    local arena = Arena.new()
    local rng = Rng.new(6805)
    local now = 0.0

    local victimL2Edge = {
      userId = "victim_l2_edge",
      runStats = { lv = 2, cnt = 2, spd = 2, len = 1, move = 0, hp = 0 },
    }
    for _ = 1, 20 do
      local iceEdgeL2 = {
        id = "ice_l2_edge",
        kind = Config.ICE_KIND.RARE,
        x = 6.6,
        y = SpatialTopology.L2_Y,
        z = 6.6,
        rewardKind = "held",
        rewardId = Config.HELD_ITEM.INVULNERABLE_SHIELD,
      }
      local iceDrop = arena:spawn_ice_drop(iceEdgeL2.id, iceEdgeL2, rng.nextFloat, now)
      assert.is_near(SpatialTopology.L2_Y, iceDrop.y, 1e-6)
      assert.is_true(SpatialTopology.is_point_supported(iceDrop.x, iceDrop.y, iceDrop.z, 0.4))

      local killDrops = spawn_all_kill_drops(arena,
        victimL2Edge, 6.6, SpatialTopology.L2_Y, 6.6, rng.nextFloat, now, { shutdown = true }
      )
      for i = 1, #killDrops do
        local sp = killDrops[i]
        assert.is_near(SpatialTopology.L2_Y, sp.y, 1e-6)
        assert.is_true(SpatialTopology.is_point_supported(sp.x, sp.y, sp.z, 0.4))
      end
    end

    local victimL1Edge = {
      userId = "victim_l1_edge",
      runStats = { lv = 2, cnt = 2, spd = 1, len = 1, move = 0, hp = 0 },
    }
    for _ = 1, 20 do
      local killDropsL1 = spawn_all_kill_drops(arena,
        victimL1Edge, 25.6, SpatialTopology.L1_Y, -18.4, rng.nextFloat, now, { shutdown = false }
      )
      for i = 1, #killDropsL1 do
        local sp = killDropsL1[i]
        assert.is_near(SpatialTopology.L1_Y, sp.y, 1e-6)
        assert.is_true(SpatialTopology.is_point_supported(sp.x, sp.y, sp.z, 0.4))
      end
    end

    local swIslandEdges = {
      { id = "east", x = -46.2, z = 54.0 },
      { id = "center", x = -54.0, z = 56.8 },
      { id = "north", x = -52.8, z = 43.5 },
      { id = "nw", x = -61.2, z = 44.0 },
      { id = "south", x = -54.0, z = 69.8 },
    }
    for _, pt in ipairs(swIslandEdges) do
      for _ = 1, 16 do
        local iceSw = {
          id = "ice_sw_" .. pt.id,
          kind = Config.ICE_KIND.RARE,
          x = pt.x,
          y = SpatialTopology.L1_Y,
          z = pt.z,
          rewardKind = "held",
          rewardId = Config.HELD_ITEM.TELEPORT,
        }
        local iceDropSw = arena:spawn_ice_drop(iceSw.id, iceSw, rng.nextFloat, now)
        assert.is_near(SpatialTopology.L1_Y, iceDropSw.y, 1e-6)
        assert.is_true(
          SpatialTopology.is_point_supported(iceDropSw.x, iceDropSw.y, iceDropSw.z, 0.4),
          string.format("SW %s ice drop (%f, %f) fell into chasm", pt.id, iceDropSw.x, iceDropSw.z)
        )

        local killDropsSw = spawn_all_kill_drops(arena,
          victimL1Edge, pt.x, SpatialTopology.L1_Y, pt.z, rng.nextFloat, now, { shutdown = true }
        )
        for i = 1, #killDropsSw do
          local sp = killDropsSw[i]
          assert.is_near(SpatialTopology.L1_Y, sp.y, 1e-6)
          assert.is_true(
            SpatialTopology.is_point_supported(sp.x, sp.y, sp.z, 0.4),
            string.format("SW %s kill drop (%f, %f) fell into chasm", pt.id, sp.x, sp.z)
          )
        end
      end
    end
  end)
end)
