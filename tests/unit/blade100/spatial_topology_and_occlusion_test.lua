local KernelApi = require("common.kernel.api")
local Config = KernelApi.Config
local Stats = KernelApi.Stats
local SpatialGrid = require("server.core.api").SpatialGrid
local Combat = require("server.combat_arena.combat")

local function make_full_red_player(userId, x, y, z, theta, opts)
  opts = opts or {}
  local player = {
    userId = userId,
    x = x,
    y = y or 0.0,
    z = z,
    theta = theta or 0.0,
    alive = true,
    state = Config.PLAYER_STATE.ALIVE,
    health = opts.health or 1000,
    killStreak = opts.killStreak or Config.RED_NAME_KILL_STREAK_THRESHOLD,
    invulnUntil = 0,
    stats = {
      bladeCount = opts.bladeCount or Config.MAX_BLADE_COUNT,
      bladeMaxDur = opts.bladeMaxDur or (Config.BLADE_BASE_ATTACK + (Config.SKILL_MAX_LEVEL - 1) * Config.BLADE_ATTACK_PER_LEVEL),
      bladeLength = opts.bladeLength or Config.MAX_BLADE_LENGTH,
      bladeSpeedDeg = opts.bladeSpeedDeg or Config.MAX_BLADE_SPEED_DEG,
      bladeSpeedRad = math.rad(opts.bladeSpeedDeg or Config.MAX_BLADE_SPEED_DEG),
      bodyRadius = opts.bodyRadius or (Config.BODY_RADIUS * Config.RED_NAME_SCALE),
      maxHealth = opts.maxHealth or Config.MAX_HEALTH_CAP,
      isRedName = true,
    },
    blades = {},
  }
  for i = 1, player.stats.bladeCount do
    player.blades[i] = player.stats.bladeMaxDur
  end
  return player
end

local function make_snap(player, dTheta, prevX, prevZ)
  local rIn = player.stats.bodyRadius
  local rOut = rIn + player.stats.bladeLength
  return {
    userId = player.userId,
    player = player,
    x = player.x,
    y = player.y,
    z = player.z,
    prevX = prevX or player.x,
    prevZ = prevZ or player.z,
    rIn = rIn,
    rOut = rOut,
    bodyRadius = rIn,
    thetaPrev = player.theta,
    dTheta = dTheta or (player.stats.bladeSpeedRad * Config.FIXED_DT),
  }
end

describe("SpatialTopology 共享空间拓扑契约、200m 缩图与同层墙体遮挡战斗 (#67)", function()
  it("common.kernel.api 暴露 SpatialTopology 且与 Config 200m/25m/8x8 保持单一真源", function()
    local SpatialTopology = KernelApi.SpatialTopology
    assert.is_table(SpatialTopology)

    assert.are.equal(100.0, SpatialTopology.ARENA_HALF_EXTENT)
    assert.are.equal(94.0, SpatialTopology.SAFE_HALF_EXTENT)
    assert.are.equal(SpatialTopology.ARENA_HALF_EXTENT, Config.ARENA_HALF_EXTENT)
    assert.are.equal(SpatialTopology.SAFE_HALF_EXTENT, Config.SAFE_HALF_EXTENT)
    assert.are.equal(25.0, Config.GRID_CELL_SIZE)
    assert.are.equal(8, Config.GRID_SIZE)
    assert.are.equal(8, SpatialGrid.GRID_SIZE)

    assert.are.equal(0.0, SpatialTopology.L0_Y)
    assert.are.equal(3.6, SpatialTopology.L1_Y)
    assert.are.equal(7.2, SpatialTopology.L2_Y)
    assert.are.equal(0.4, SpatialTopology.SLAB_THICKNESS)
    assert.are.equal(3.2, SpatialTopology.STANDARD_CLEARANCE)
  end)

  it("完整编码 11 个静态实体障碍 AABB、外环/干道安全区与三层 POI 锚点", function()
    local SpatialTopology = KernelApi.SpatialTopology
    assert.is_table(SpatialTopology.OBSTACLES)
    assert.are.equal(11, #SpatialTopology.OBSTACLES)

    local byId = {}
    for _, ob in ipairs(SpatialTopology.OBSTACLES) do
      byId[ob.id] = ob
      assert.is_true(ob.occludesCombat)
      assert.is_true(ob.maxX > ob.minX)
      assert.is_true(ob.maxY > ob.minY)
      assert.is_true(ob.maxZ > ob.minZ)
    end

    assert.is_not_nil(byId.central_core)
    assert.are.equal(-6, byId.central_core.minX)
    assert.are.equal(6, byId.central_core.maxX)
    assert.are.equal(3.6, byId.central_core.maxY)

    assert.is_not_nil(byId.ne_core)
    assert.is_not_nil(byId.nw_pier_1)
    assert.is_not_nil(byId.nw_pier_2)
    assert.is_not_nil(byId.nw_pier_3)
    assert.is_not_nil(byId.nw_pier_4)
    assert.is_not_nil(byId.se_pillar_nw)
    assert.is_not_nil(byId.se_pillar_ne)
    assert.is_not_nil(byId.se_pillar_sw)
    assert.is_not_nil(byId.se_pillar_se)
    assert.is_not_nil(byId.sw_pier_c)

    assert.is_true(SpatialTopology.is_in_outer_ring(85.0, 0.0))
    assert.is_false(SpatialTopology.is_in_outer_ring(50.0, 0.0))
    assert.is_true(SpatialTopology.is_in_cross_corridor(0.0, 50.0))
    assert.is_true(SpatialTopology.is_in_cross_corridor(-60.0, 5.0))
    assert.is_false(SpatialTopology.is_in_cross_corridor(0.0, 10.0))

    assert.is_table(SpatialTopology.POI_ANCHORS.L0)
    assert.is_table(SpatialTopology.POI_ANCHORS.L1)
    assert.is_table(SpatialTopology.POI_ANCHORS.L2)
    assert.is_true(#SpatialTopology.POI_ANCHORS.L0 >= 12)
    assert.is_true(#SpatialTopology.POI_ANCHORS.L1 >= 14)
    assert.is_true(#SpatialTopology.POI_ANCHORS.L2 >= 3)

    for _, list in pairs(SpatialTopology.POI_ANCHORS) do
      for _, pt in ipairs(list) do
        assert.is_false(SpatialTopology.is_point_blocked(pt.x, pt.y, pt.z, 0.5))
      end
    end
  end)

  it("纯几何查询 helper（is_point_blocked / raycast_obstacles_2d / segment_occluded_2d / get_floor_y）准确", function()
    local SpatialTopology = KernelApi.SpatialTopology

    assert.are.equal(0, SpatialTopology.get_layer_index(0.0))
    assert.are.equal(1, SpatialTopology.get_layer_index(3.6))
    assert.are.equal(2, SpatialTopology.get_layer_index(7.2))
    assert.are.equal(0.0, SpatialTopology.get_floor_y(1.0))
    assert.are.equal(3.6, SpatialTopology.get_floor_y(3.6))
    assert.are.equal(7.2, SpatialTopology.get_floor_y(7.0))

    assert.is_true(SpatialTopology.is_point_blocked(0.0, 0.0, 0.0, 0.0))
    assert.is_true(SpatialTopology.is_point_blocked(6.5, 1.0, 0.0, 0.8))
    assert.is_false(SpatialTopology.is_point_blocked(6.5, 1.0, 0.0, 0.2))
    assert.is_false(SpatialTopology.is_point_blocked(0.0, 3.6, 0.0, 0.0))

    local hit, t, nx, nz, ob = SpatialTopology.raycast_obstacles_2d(-10.0, 0.0, 10.0, 0.0, 1.0, 0.0)
    assert.is_true(hit)
    assert.are.equal("central_core", ob.id)
    assert.is_near(0.2, t, 1e-6)
    assert.is_near(-1.0, nx, 1e-6)
    assert.is_near(0.0, nz, 1e-6)

    assert.is_true(SpatialTopology.segment_occluded_2d(-10.0, 0.0, 10.0, 0.0, 0.0))
    assert.is_false(SpatialTopology.segment_occluded_2d(-10.0, 0.0, 10.0, 0.0, 3.6))
    assert.is_false(SpatialTopology.segment_occluded_2d(8.0, -5.0, 8.0, 5.0, 0.0))
  end)

  it("双满配红名在 25m 跨格边界、近 23.8m 中心距与 330°/s 转速下拼刀与砍身稳定命中", function()
    -- 拼刀测试：跨 x=0 格边界（cell 3 与 cell 4），y=0，z=30 避开 central_core
    local combatState = Combat.new_state()
    local pA = make_full_red_player("redA", -11.8, 0.0, 30.0, 0.0)
    local pB = make_full_red_player("redB", 11.8, 0.0, 30.0, math.pi)
    local cxA = SpatialGrid.cell_coords(pA.x, pA.z)
    local cxB = SpatialGrid.cell_coords(pB.x, pB.z)
    assert.are_not.equal(cxA, cxB)

    local fx = {}
    local clashChanged = Combat.step_pvp(
      combatState,
      { make_snap(pA), make_snap(pB) },
      nil,
      1,
      1.0,
      fx
    )
    assert.is_not_nil(clashChanged)
    assert.is_true(clashChanged.redA == true and clashChanged.redB == true)

    -- 砍身测试：跨 x=0 格边界，距离 12.2m（< rOut 11.9 + bodyRadius 0.9 = 12.8m），330°/s 转速
    local combatState2 = Combat.new_state()
    local atk = make_full_red_player("atk", -6.1, 0.0, 30.0, 0.0)
    local def = make_full_red_player("def", 6.1, 0.0, 30.0, 0.0, { bladeCount = 1, bladeLength = 1.0 })
    def.blades[1] = 0 -- 受害者无刀，纯测砍身
    local _, damaged = Combat.step_pvp(
      combatState2,
      { make_snap(atk), make_snap(def) },
      nil,
      1,
      1.0,
      {}
    )
    assert.is_not_nil(damaged)
    assert.is_true(damaged.def == true)
    assert.is_true(def.health < 1000)
  end)

  it("L0 / L1 / L2 不同楼层且水平重合的蛋仔之间零跨层拼刀、零跨层砍身", function()
    local floors = { { 0.0, 3.6 }, { 3.6, 7.2 }, { 0.0, 7.2 } }
    for _, pair in ipairs(floors) do
      local combatState = Combat.new_state()
      local pA = make_full_red_player("floorA", 30.0, pair[1], 30.0, 0.0)
      local pB = make_full_red_player("floorB", 30.0, pair[2], 30.0, math.pi)
      local fx = {}
      local clashChanged, damaged = Combat.step_pvp(
        combatState,
        { make_snap(pA), make_snap(pB) },
        nil,
        1,
        1.0,
        fx
      )
      assert.is_nil(clashChanged)
      assert.is_nil(damaged)
      assert.are.equal(1000, pA.health)
      assert.are.equal(1000, pB.health)
      assert.are.equal(Config.MAX_BLADE_COUNT, Stats.count_alive_blades(pA))
      assert.are.equal(Config.MAX_BLADE_COUNT, Stats.count_alive_blades(pB))
    end
  end)

  it("同层隔着中央 12m x 12m 实体核心无法隔墙砍身或隔墙拼刀，绕过墙角与 L1 上方正常命中", function()
    -- 1. 隔着 central_core（[-6, 6]）拼刀被阻断
    local combatState = Combat.new_state()
    local pA = make_full_red_player("coreA", -8.0, 0.0, 0.0, 0.0)
    local pB = make_full_red_player("coreB", 8.0, 0.0, 0.0, math.pi)
    local fx = {}
    Combat.step_pvp(combatState, { make_snap(pA), make_snap(pB) }, nil, 1, 1.0, fx)
    assert.are.equal(1000, pA.health)
    assert.are.equal(1000, pB.health)
    assert.are.equal(Config.MAX_BLADE_COUNT, Stats.count_alive_blades(pA))
    assert.are.equal(Config.MAX_BLADE_COUNT, Stats.count_alive_blades(pB))

    -- 2. 隔着 central_core 砍身被阻断（距离 12.6m < 12.8m）
    local combatState2 = Combat.new_state()
    local atk = make_full_red_player("coreAtk", -6.3, 0.0, 0.0, 0.0)
    local def = make_full_red_player("coreDef", 6.3, 0.0, 0.0, 0.0)
    for i = 1, #def.blades do def.blades[i] = 0 end
    Combat.step_pvp(combatState2, { make_snap(atk), make_snap(def) }, nil, 1, 1.0, {})
    assert.are.equal(1000, def.health)

    -- 3. 绕过墙角同侧无遮挡时正常拼刀与砍身
    local combatState3 = Combat.new_state()
    local cA = make_full_red_player("cornerA", 8.0, 0.0, -3.0, math.pi * 0.5)
    local cB = make_full_red_player("cornerB", 8.0, 0.0, 3.0, -math.pi * 0.5)
    local clashChanged = Combat.step_pvp(
      combatState3,
      { make_snap(cA), make_snap(cB) },
      nil,
      1,
      1.0,
      {}
    )
    assert.is_true(clashChanged.cornerA == true and clashChanged.cornerB == true)

    local combatState3b = Combat.new_state()
    local cAtk = make_full_red_player("cornerAtk", 8.0, 0.0, -3.0, math.pi * 0.5)
    local cDef = make_full_red_player("cornerDef", 8.0, 0.0, 3.0, 0.0)
    for i = 1, #cDef.blades do cDef.blades[i] = 0 end
    local _, damaged = Combat.step_pvp(
      combatState3b,
      { make_snap(cAtk), make_snap(cDef) },
      nil,
      1,
      1.0,
      {}
    )
    assert.is_true(damaged.cornerDef == true)

    -- 4. L1 (y=3.6) 上方同一水平位置不被 L0 central_core 误挡
    local combatState4 = Combat.new_state()
    local l1A = make_full_red_player("l1A", -8.0, 3.6, 0.0, 0.0)
    local l1B = make_full_red_player("l1B", 8.0, 3.6, 0.0, math.pi)
    local l1Clash = Combat.step_pvp(combatState4, { make_snap(l1A), make_snap(l1B) }, nil, 1, 1.0, {})
    assert.is_true(l1Clash.l1A == true and l1Clash.l1B == true)
  end)

  it("同层隔着 SE 5.5m x 5.5m 粗柱无法隔柱砍身或隔柱拼刀", function()
    -- se_pillar_nw: X ∈ [43.75, 49.25], Z ∈ [43.75, 49.25]
    -- 使用正对粗柱穿柱方向的单刀验证隔柱拼刀与隔柱砍身均被阻断
    local combatState = Combat.new_state()
    local pA = make_full_red_player("seA", 42.0, 0.0, 46.5, 0.0, { bladeCount = 1 })
    local pB = make_full_red_player("seB", 51.0, 0.0, 46.5, math.pi, { bladeCount = 1 })
    Combat.step_pvp(combatState, { make_snap(pA, 0.01), make_snap(pB, 0.01) }, nil, 1, 1.0, {})
    assert.are.equal(1000, pA.health)
    assert.are.equal(1000, pB.health)
    assert.are.equal(1, Stats.count_alive_blades(pA))
    assert.are.equal(1, Stats.count_alive_blades(pB))
  end)

  it("墙角外合法拼刀：两人分居核心相邻两侧、中心连线擦过墙角但刀尖在墙角外开阔区相撞时必须成功拼刀", function()
    local SpatialTopology = KernelApi.SpatialTopology
    -- central_core: X ∈ [-6, 6], Z ∈ [-6, 6]
    -- 两人分别位于东侧 (8, 2) 与南侧 (2, 8)，中心连线经过 (5, 5) 被 central_core 阻断，
    -- 但 A 刀向 +Z、B 刀向 +X 扫过墙角外开阔区 (8, 8) 相撞，两条刀身射线均无遮挡。
    assert.is_true(SpatialTopology.segment_occluded_2d(8.0, 2.0, 2.0, 8.0, 0.0))
    assert.is_false(SpatialTopology.segment_occluded_2d(8.0, 2.0, 8.0, 8.0, 0.0))
    assert.is_false(SpatialTopology.segment_occluded_2d(2.0, 8.0, 8.0, 8.0, 0.0))

    local combatState = Combat.new_state()
    local pA = make_full_red_player("cornerValidA", 8.0, 0.0, 2.0, math.pi * 0.5 - 0.05, { bladeCount = 1 })
    local pB = make_full_red_player("cornerValidB", 2.0, 0.0, 8.0, -0.05, { bladeCount = 1 })
    local fx = {}
    local clashChanged = Combat.step_pvp(
      combatState,
      { make_snap(pA), make_snap(pB) },
      nil,
      1,
      1.0,
      fx
    )
    assert.is_not_nil(clashChanged)
    assert.is_true(clashChanged.cornerValidA == true and clashChanged.cornerValidB == true)
    assert.are.equal(0, Stats.count_alive_blades(pA))
    assert.are.equal(0, Stats.count_alive_blades(pB))
  end)
end)
