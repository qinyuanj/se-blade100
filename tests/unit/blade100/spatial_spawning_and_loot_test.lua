local Config = require("common.kernel.api").Config
local SpatialTopology = require("common.kernel.api").SpatialTopology
local Rng = require("server.core.api").Rng
local Arena = require("server.combat_arena.api").Arena
local Runtime = require("server.app.api").Runtime
local FakeHost = require("tests.support.fake_host")
local CombatTestHelpers = require("tests.support.combat_test_helpers")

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
    local target = arena:target_ice_count(30)

    local byLayer = { [0] = 0, [1] = 0, [2] = 0 }
    local rareByLayer = { [0] = 0, [1] = 0, [2] = 0 }
    local highValueOnUpper = 0

    for _ = 1, 8 do
      arena:refill_ice(target, {}, rng.nextFloat, function(block)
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
        if layer >= 1 and (block.rewardId == "shield" or block.rewardId == "heal_all" or block.rewardId == "Potion") then
          highValueOnUpper = highValueOnUpper + 1
        end
      end)
    end

    assert.is_true(byLayer[0] > 0)
    assert.is_true(byLayer[1] > 0)
    assert.is_true(byLayer[2] > 0)
    assert.is_true((rareByLayer[2] / byLayer[2]) > (rareByLayer[0] / byLayer[0]))
    assert.is_true((rareByLayer[1] / byLayer[1]) > (rareByLayer[0] / byLayer[0]))
    assert.is_true(highValueOnUpper >= 1)
  end)

  it("L1/L2 与粗柱旁破冰、击杀及红名终结掉落保持来源楼层高度、不嵌入障碍且 L0 无法跨层拾取", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 6804 })
    local rt = Runtime.new(host)

    -- 1. L2 击杀掉落经正常战斗链路在 L2 生成，保持 L2 高度（离线无射线时回退到所在楼层标高）
    rt:on_player_join("p_l0", "L0蛋仔")
    host:set_player_position("p_l0", 60.0, SpatialTopology.L0_Y, 60.0)
    local iceDropId, iceDrop = CombatTestHelpers.spawn_kill_drop(host, rt, {
      killerId = "p_l2",
      killerName = "L2蛋仔",
      victimId = "v_l2",
      victimName = "L2目标",
      x = 0.0,
      y = SpatialTopology.L2_Y,
      z = 0.0,
      leaveVictim = true,
    })
    assert.is_not_nil(iceDrop)
    assert.is_near(SpatialTopology.L2_Y, iceDrop.y, 1e-6)

    -- 2. L1 击杀 + 红名终结额外掉落规格保持 L1 高度
    local victimL1 = {
      userId = "victim_l1",
      runStats = { lv = 2, cnt = 2, spd = 1, len = 1, move = 0, hp = 0 },
    }
    local killSpecsL1 = rt.arena:build_kill_drop_specs(
      victimL1, 54.0, SpatialTopology.L1_Y, -54.0, host.rand, { shutdown = true }
    )
    assert.is_not_nil(killSpecsL1)
    assert.are.equal(Config.KILL_DROP_MAX_COUNT + Config.SHUTDOWN_EXTRA_DROP_COUNT, #killSpecsL1)
    for i = 1, #killSpecsL1 do
      assert.is_near(SpatialTopology.L1_Y, killSpecsL1[i].y, 1e-6)
    end

    -- 3. 紧贴 L0 实体粗柱边缘触发红名终结击杀，所有散布落点均不嵌入静态障碍 AABB
    local victimPillar = {
      userId = "victim_pillar",
      runStats = { lv = 2, cnt = 2, spd = 1, len = 0, move = 0, hp = 0 },
    }
    for _ = 1, 20 do
      local specs = rt.arena:build_kill_drop_specs(
        victimPillar, 43.2, SpatialTopology.L0_Y, 46.5, host.rand, { shutdown = true }
      )
      for i = 1, #specs do
        local sp = specs[i]
        assert.is_near(SpatialTopology.L0_Y, sp.y, 1e-6)
        assert.is_true(math.abs(sp.x) <= SpatialTopology.SAFE_HALF_EXTENT + 1e-6)
        assert.is_true(math.abs(sp.z) <= SpatialTopology.SAFE_HALF_EXTENT + 1e-6)
        assert.is_false(SpatialTopology.is_point_blocked(sp.x, sp.y, sp.z, 0.5))
      end
    end

    -- 4. L0 蛋仔无法跨层拾取 L2 掉落物，同层蛋仔可正常拾取
    host:set_player_position("p_l0", iceDrop.x, SpatialTopology.L0_Y, iceDrop.z)
    host:set_player_position("p_l2", iceDrop.x + 10.0, SpatialTopology.L2_Y, iceDrop.z)

    host:tick_frames(rt, 18, Config.FIXED_DT)
    -- L0 蛋仔站在正下方但未能拾取 L2 掉落物
    assert.is_not_nil(host:get_world_drops()[iceDropId])

    -- L2 蛋仔走到掉落物处即可拾取
    host:set_player_position("p_l2", iceDrop.x, SpatialTopology.L2_Y, iceDrop.z)
    host:tick_frames(rt, 1, Config.FIXED_DT)
    assert.is_nil(host:get_world_drops()[iceDropId])
  end)

  it("L2 王座边缘与 L1 平台边缘破冰/击杀掉落物全部落在有效楼层支撑范围内，绝不悬空", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 6805 })
    local rt = Runtime.new(host)

    -- 1. L2 王座边缘 (6.6, 7.2, 6.6) 连续破冰与击杀散布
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
        rewardKind = "upgrade",
        rewardId = "shield",
        rewardType = Config.UPGRADE_TYPE.SHIELD,
      }
      local iceSpec = rt.arena:build_ice_drop_spec(iceEdgeL2.id, iceEdgeL2, host.rand)
      assert.is_near(SpatialTopology.L2_Y, iceSpec.y, 1e-6)
      assert.is_true(SpatialTopology.is_point_supported(iceSpec.x, iceSpec.y, iceSpec.z, 0.4))

      local killSpecs = rt.arena:build_kill_drop_specs(
        victimL2Edge, 6.6, SpatialTopology.L2_Y, 6.6, host.rand, { shutdown = true }
      )
      for i = 1, #killSpecs do
        local sp = killSpecs[i]
        assert.is_near(SpatialTopology.L2_Y, sp.y, 1e-6)
        assert.is_true(SpatialTopology.is_point_supported(sp.x, sp.y, sp.z, 0.4))
      end
    end

    -- 2. L1 主 Quad 环廊内沿 (25.6, 3.6, -18.4) 与略微出边源点回退钳制
    local victimL1Edge = {
      userId = "victim_l1_edge",
      runStats = { lv = 2, cnt = 2, spd = 1, len = 1, move = 0, hp = 0 },
    }
    for _ = 1, 20 do
      local killSpecsL1 = rt.arena:build_kill_drop_specs(
        victimL1Edge, 25.6, SpatialTopology.L1_Y, -18.4, host.rand, { shutdown = false }
      )
      for i = 1, #killSpecsL1 do
        local sp = killSpecsL1[i]
        assert.is_near(SpatialTopology.L1_Y, sp.y, 1e-6)
        assert.is_true(SpatialTopology.is_point_supported(sp.x, sp.y, sp.z, 0.4))
      end
    end

    -- 3. 西南 5 座独立悬空浮岛边缘破冰与击杀掉落散落点均严格落在浮岛承重面内，不落入断隙悬空 (#109)
    local swIslandEdges = {
      { id = "east", x = -46.2, z = 54.0 },   -- 东岛紧邻西侧 4.5m 窄断隙边缘
      { id = "center", x = -54.0, z = 56.8 }, -- 中心岛紧邻南侧 8.0m 宽断隙边缘
      { id = "north", x = -52.8, z = 43.5 },  -- 北岛紧邻西侧 8.0m 宽断隙边缘
      { id = "nw", x = -61.2, z = 44.0 },     -- 西北孤岛紧邻东侧断隙边缘
      { id = "south", x = -54.0, z = 69.8 },  -- 南侧孤岛南端边缘（Z=70.0m）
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
        local iceSpecSw = rt.arena:build_ice_drop_spec(iceSw.id, iceSw, host.rand)
        assert.is_near(SpatialTopology.L1_Y, iceSpecSw.y, 1e-6)
        assert.is_true(
          SpatialTopology.is_point_supported(iceSpecSw.x, iceSpecSw.y, iceSpecSw.z, 0.4),
          string.format("SW %s ice drop (%f, %f) fell into chasm", pt.id, iceSpecSw.x, iceSpecSw.z)
        )

        local killSpecsSw = rt.arena:build_kill_drop_specs(
          victimL1Edge, pt.x, SpatialTopology.L1_Y, pt.z, host.rand, { shutdown = true }
        )
        for i = 1, #killSpecsSw do
          local sp = killSpecsSw[i]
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
