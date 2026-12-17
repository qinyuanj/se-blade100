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
  it("common.kernel.api 暴露 SpatialTopology 且与 Config 200m/30m/7x7 保持单一真源", function()
    local SpatialTopology = KernelApi.SpatialTopology
    assert.is_table(SpatialTopology)

    assert.are.equal(100.0, SpatialTopology.ARENA_HALF_EXTENT)
    assert.are.equal(94.0, SpatialTopology.SAFE_HALF_EXTENT)
    assert.are.equal(SpatialTopology.ARENA_HALF_EXTENT, Config.ARENA_HALF_EXTENT)
    assert.are.equal(SpatialTopology.SAFE_HALF_EXTENT, Config.SAFE_HALF_EXTENT)
    assert.are.equal(30.0, Config.GRID_CELL_SIZE)
    assert.are.equal(7, Config.GRID_SIZE)
    assert.are.equal(7, SpatialGrid.GRID_SIZE)

    assert.are.equal(0.0, SpatialTopology.L0_Y)
    assert.are.equal(3.6, SpatialTopology.L1_Y)
    assert.are.equal(7.2, SpatialTopology.L2_Y)
    assert.are.equal(0.4, SpatialTopology.SLAB_THICKNESS)
    assert.are.equal(3.2, SpatialTopology.STANDARD_CLEARANCE)
  end)

  it("完整编码 23 个静态实体障碍 AABB（含 8 根 L0 支撑柱、3 根 L1 支撑柱、1 根 L2 中心柱）、外环/干道安全区与三层 POI 锚点", function()
    local SpatialTopology = KernelApi.SpatialTopology
    assert.is_table(SpatialTopology.OBSTACLES)
    assert.are.equal(23, #SpatialTopology.OBSTACLES)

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

    -- #4 新增 8 根 L0 支撑柱与 3 根 L1 支撑柱 + #1 L2 中心柱
    for _, id in ipairs({
      "l1_pillar_nw", "l1_pillar_ne", "l1_pillar_sw", "l1_pillar_se",
      "ne_pillar_nw", "ne_pillar_ne", "ne_pillar_sw", "ne_pillar_se",
      "l2_center_support", "l2_west_support_n", "l2_west_support_s",
      "l2_throne_shaft",
    }) do
      assert.is_not_nil(byId[id], "missing obstacle " .. id)
    end
    assert.are.equal(-1.38, byId.l2_throne_shaft.minX)
    assert.are.equal(1.38, byId.l2_throne_shaft.maxX)
    assert.are.equal(7.2, byId.l2_throne_shaft.minY)
    assert.are.equal(11.76, byId.l2_throne_shaft.maxY)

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
    assert.is_near(3.5, SpatialTopology.POI_ANCHORS.L2[1].x, 1e-6)
    assert.is_near(-3.5, SpatialTopology.POI_ANCHORS.L2[1].z, 1e-6)

    for _, list in pairs(SpatialTopology.POI_ANCHORS) do
      for _, pt in ipairs(list) do
        assert.is_false(SpatialTopology.is_point_blocked(pt.x, pt.y, pt.z, 0.5))
      end
    end
  end)

  it("纯几何查询 helper（is_point_blocked / is_spawn_point_blocked / raycast_obstacles_2d / segment_occluded_2d / get_floor_y）准确", function()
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
    assert.is_true(SpatialTopology.is_point_blocked(0.0, 3.6, 0.0, 0.0))
    assert.is_true(SpatialTopology.is_point_blocked(0.0, 7.2, 0.0, 0.0))
    assert.is_false(SpatialTopology.is_point_blocked(3.5, 7.2, -3.5, 1.0))

    local hit, t, nx, nz, ob = SpatialTopology.raycast_obstacles_2d(-10.0, 0.0, 10.0, 0.0, 1.0, 0.0)
    assert.is_true(hit)
    assert.are.equal("central_core", ob.id)
    assert.is_near(0.2, t, 1e-6)
    assert.is_near(-1.0, nx, 1e-6)
    assert.is_near(0.0, nz, 1e-6)

    assert.is_true(SpatialTopology.segment_occluded_2d(-10.0, 0.0, 10.0, 0.0, 0.0))
    assert.is_true(SpatialTopology.segment_occluded_2d(-10.0, 0.0, 10.0, 0.0, 3.6))
    assert.is_false(SpatialTopology.segment_occluded_2d(-10.0, -22.0, 10.0, -22.0, 3.6))
    assert.is_true(SpatialTopology.segment_occluded_2d(-3.5, 0.0, 3.5, 0.0, 7.2))
    assert.is_false(SpatialTopology.segment_occluded_2d(8.0, -5.0, 8.0, 5.0, 0.0))

    -- #4 SPAWN_FORBIDDEN_BOXES（7 台阶 + 6 斜坡 + 17 L1 楼板投影 = 30 项）与 is_spawn_point_blocked
    assert.are.equal(30, #SpatialTopology.SPAWN_FORBIDDEN_BOXES)
    assert.is_true(SpatialTopology.is_spawn_point_blocked(0.0, -27.5, 0.0))   -- L1_Climb_North_Step1
    assert.is_true(SpatialTopology.is_spawn_point_blocked(30.6, 0.0, 0.0))    -- L1_Ramp_East
    assert.is_true(SpatialTopology.is_spawn_point_blocked(-30.6, 0.0, 0.0))   -- L1_Ramp_West
    assert.is_true(SpatialTopology.is_spawn_point_blocked(24.5, 24.5, 0.0))   -- L1_Pillar_SE
    assert.is_true(SpatialTopology.is_spawn_point_blocked(0.0, -22.0, 0.0))   -- L1 楼板空心底座投影
    assert.is_true(SpatialTopology.is_spawn_point_blocked(54.0, -38.0, 0.0))  -- NE_Ramp_South
    assert.is_true(SpatialTopology.is_spawn_point_blocked(-54.0, -69.5, 0.0)) -- NW_Climb_North_Step1
    assert.is_false(SpatialTopology.is_spawn_point_blocked(0.0, -45.0, 1.8))  -- 兜底安全点
    assert.is_false(SpatialTopology.is_spawn_point_blocked(85.0, 0.0, 1.8))   -- 外环开阔点
  end)

  it("Plan C_opt 隔板拦截（is_combat_interaction_clear）精确拦截穿板/台阶扫深/悬崖偷袭，同时放行同层与斜坡/爬墙顶口合法交互 (#3A)", function()
    local SpatialTopology = KernelApi.SpatialTopology

    -- 1. 同层无障碍放行，同层隔柱（L0/L1/L2）拦截
    assert.is_true(SpatialTopology.is_combat_interaction_clear(8.0, 0.0, -4.0, 8.0, 1.2, 4.0))
    assert.is_false(SpatialTopology.is_combat_interaction_clear(-8.0, 0.0, 0.0, 8.0, 0.0, 0.0))
    assert.is_false(SpatialTopology.is_combat_interaction_clear(-5.0, 3.6, 0.0, 5.0, 3.6, 0.0))
    assert.is_false(SpatialTopology.is_combat_interaction_clear(-3.5, 7.2, 0.0, 3.5, 7.2, 0.0))
    assert.is_true(SpatialTopology.is_combat_interaction_clear(-3.5, 7.2, -3.5, 3.5, 7.2, -3.5))

    -- 2. 楼板正下方起跳攻击楼板上方（L0->L1、L1->L2）必须拦截
    assert.is_false(SpatialTopology.is_combat_interaction_clear(0.0, 1.5, -22.0, 0.0, 3.6, -22.0))
    assert.is_false(SpatialTopology.is_combat_interaction_clear(10.0, 1.8, -22.0, 12.0, 3.6, -22.0))
    assert.is_false(SpatialTopology.is_combat_interaction_clear(3.5, 5.0, 3.5, 3.5, 7.2, 3.5))

    -- 3. 站在 Step1 (y=1.8) 用长刀隔墙扫 L1 纵深（距顶口 > 2.5m）必须拦截
    assert.is_false(SpatialTopology.is_combat_interaction_clear(0.0, 1.8, -27.5, 6.0, 3.6, -19.5))

    -- 4. 板外悬崖边起跳偷袭 L1（|dy| > 1.6 且非斜坡/爬墙顶口）必须拦截
    assert.is_false(SpatialTopology.is_combat_interaction_clear(15.0, 1.4, -29.0, 15.0, 3.6, -23.0))

    -- 5. 合法斜坡上下交互 & 爬墙顶口近身交互必须放行
    assert.is_true(SpatialTopology.is_combat_interaction_clear(28.0, 2.84, 0.0, 24.8, 3.6, 0.0))
    assert.is_true(SpatialTopology.is_combat_interaction_clear(33.5, 0.76, 0.0, 36.5, 0.0, 0.0))
    assert.is_true(SpatialTopology.is_combat_interaction_clear(0.0, 1.8, -27.5, 0.0, 3.6, -24.5))

    -- 6. 超过最大高度差 2.5m 直接拦截
    assert.is_false(SpatialTopology.is_combat_interaction_clear(85.0, 0.0, 0.0, 85.0, 3.0, 0.0))
  end)

  it("西南象限一层精确建模为 5 座独立悬空浮岛，岛间窄/宽断隙无假支撑且 29 处刷冰锚点均在实心台面内 (#109)", function()
    local SpatialTopology = KernelApi.SpatialTopology
    local swRects = {}
    for _, rect in ipairs(SpatialTopology.FLOOR_SUPPORTS.L1) do
      if rect.id:match("^sw_") then
        swRects[rect.id] = rect
      end
    end
    assert.is_nil(swRects.sw_l1)
    assert.is_not_nil(swRects.sw_island_east)
    assert.is_not_nil(swRects.sw_island_center)
    assert.is_not_nil(swRects.sw_island_north)
    assert.is_not_nil(swRects.sw_island_nw)
    assert.is_not_nil(swRects.sw_island_south)

    assert.is_true(SpatialTopology.is_point_supported(-43.5, 3.6, 54.0, 0.4))
    assert.is_true(SpatialTopology.is_point_supported(-54.0, 3.6, 54.0, 0.4))
    assert.is_true(SpatialTopology.is_point_supported(-50.0, 3.6, 43.5, 0.4))
    assert.is_true(SpatialTopology.is_point_supported(-64.0, 3.6, 44.0, 0.4))
    assert.is_true(SpatialTopology.is_point_supported(-54.0, 3.6, 67.5, 0.4))

    assert.is_false(SpatialTopology.is_point_supported(-48.75, 3.6, 54.0, 0.0))
    assert.is_false(SpatialTopology.is_point_supported(-52.0, 3.6, 48.75, 0.0))
    assert.is_false(SpatialTopology.is_point_supported(-57.0, 3.6, 44.0, 0.0))
    assert.is_false(SpatialTopology.is_point_supported(-54.0, 3.6, 61.0, 0.0))
    assert.is_false(SpatialTopology.is_point_supported(-64.0, 3.6, 60.0, 0.0))

    for _, layerName in ipairs({ "L0", "L1", "L2" }) do
      for _, pt in ipairs(SpatialTopology.POI_ANCHORS[layerName]) do
        assert.is_true(
          SpatialTopology.is_point_supported(pt.x, pt.y, pt.z, 0.5),
          string.format("POI anchor (%s: %.1f, %.1f, %.1f) must be supported", layerName, pt.x, pt.y, pt.z)
        )
      end
    end
  end)

  it("编码 7 处宽坡双向门户（含二层东侧斜桥）与 10 组两段式攀爬墙，起终点承重与坡面高度插值自洽 (#109)", function()
    local SpatialTopology = KernelApi.SpatialTopology
    assert.is_table(SpatialTopology.RAMP_PORTALS)
    assert.are.equal(7, #SpatialTopology.RAMP_PORTALS)

    local rampById = {}
    for _, ramp in ipairs(SpatialTopology.RAMP_PORTALS) do
      rampById[ramp.id] = ramp
      assert.is_true(SpatialTopology.is_point_supported(ramp.lowAnchorX, ramp.lowY, ramp.lowAnchorZ, 0.4))
      assert.is_true(SpatialTopology.is_point_supported(ramp.highAnchorX, ramp.highY, ramp.highAnchorZ, 0.4))
    end
    assert.is_not_nil(rampById.ramp_sw_east)
    assert.is_not_nil(rampById.ramp_l2_east)
    assert.is_near(3.6, rampById.ramp_l2_east.lowY, 1e-6)
    assert.is_near(7.2, rampById.ramp_l2_east.highY, 1e-6)

    assert.is_near(3.6, SpatialTopology.sample_ramp_y(18.0, 3.6, 0.0), 1e-5)
    assert.is_near(5.4, SpatialTopology.sample_ramp_y(12.5, 5.4, 0.0), 1e-5)
    assert.is_near(7.2, SpatialTopology.sample_ramp_y(7.0, 7.2, 0.0), 1e-5)
    assert.is_near(1.8, SpatialTopology.sample_ramp_y(-35.75, 1.8, 54.0), 1e-5)

    assert.is_table(SpatialTopology.CLIMB_PORTALS)
    assert.are.equal(10, #SpatialTopology.CLIMB_PORTALS)
    for _, climb in ipairs(SpatialTopology.CLIMB_PORTALS) do
      assert.is_true(
        SpatialTopology.is_point_supported(climb.entryX, climb.baseY, climb.entryZ, 0.5),
        "climb entry unsupported: " .. tostring(climb.id)
      )
      assert.is_true(
        SpatialTopology.is_point_supported(climb.topAnchorX, climb.topY, climb.topAnchorZ, 0.5),
        "climb topAnchor unsupported: " .. tostring(climb.id)
      )
    end
  end)

  it("双满配红名在 30m 跨格边界、近 25.8m 中心距与 360°/s 转速下拼刀与砍身稳定命中", function()
    local combatState = Combat.new_state()
    -- 30m 格界在 x = -10.0（-100 + 3*30），两人中心距 25.0 < 25.8
    local pA = make_full_red_player("redA", -22.5, 0.0, 35.0, 0.0)
    local pB = make_full_red_player("redB", 2.5, 0.0, 35.0, math.pi)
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

    local combatState2 = Combat.new_state()
    local atk = make_full_red_player("atk", -16.5, 0.0, 35.0, 0.0)
    local def = make_full_red_player("def", -3.5, 0.0, 35.0, 0.0, { bladeCount = 1, bladeLength = 1.0 })
    def.blades[1] = 0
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
    local combatState = Combat.new_state()
    local pA = make_full_red_player("coreA", -8.0, 0.0, 0.0, 0.0)
    local pB = make_full_red_player("coreB", 8.0, 0.0, 0.0, math.pi)
    local fx = {}
    Combat.step_pvp(combatState, { make_snap(pA), make_snap(pB) }, nil, 1, 1.0, fx)
    assert.are.equal(1000, pA.health)
    assert.are.equal(1000, pB.health)
    assert.are.equal(Config.MAX_BLADE_COUNT, Stats.count_alive_blades(pA))
    assert.are.equal(Config.MAX_BLADE_COUNT, Stats.count_alive_blades(pB))

    local combatState2 = Combat.new_state()
    local atk = make_full_red_player("coreAtk", -6.3, 0.0, 0.0, 0.0)
    local def = make_full_red_player("coreDef", 6.3, 0.0, 0.0, 0.0)
    for i = 1, #def.blades do def.blades[i] = 0 end
    Combat.step_pvp(combatState2, { make_snap(atk), make_snap(def) }, nil, 1, 1.0, {})
    assert.are.equal(1000, def.health)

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

    local combatState4 = Combat.new_state()
    local l1A = make_full_red_player("l1A", -8.0, 3.6, -22.0, 0.0)
    local l1B = make_full_red_player("l1B", 8.0, 3.6, -22.0, math.pi)
    local l1Clash = Combat.step_pvp(combatState4, { make_snap(l1A), make_snap(l1B) }, nil, 1, 1.0, {})
    assert.is_true(l1Clash.l1A == true and l1Clash.l1B == true)
  end)

  it("同层隔着 SE 5.5m x 5.5m 粗柱无法隔柱砍身或隔柱拼刀", function()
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

  it("10 组攀爬墙固定槽位、横向分道（含 climb_l2_west 红名实心承重钳制）、同台天井绕行与跨层零分配下一跳查询（拥堵分流/拉黑改道）自洽 (#110)", function()
    local SpatialTopology = KernelApi.SpatialTopology

    local seenSlots = {}
    local climbById = {}
    for idx, climb in ipairs(SpatialTopology.CLIMB_PORTALS) do
      assert.are.equal(idx, climb.slotIndex)
      seenSlots[climb.slotIndex] = true
      climbById[climb.id] = climb
      assert.is_number(climb.baseCenterX)
      assert.is_number(climb.baseCenterZ)
    end
    assert.are.equal(10, #seenSlots)

    local axLeft, azLeft, txLeft, tzLeft = SpatialTopology.compute_climb_waypoints(climbById.climb_main_n, -1.0, 0.9)
    local axRight, azRight, txRight, tzRight = SpatialTopology.compute_climb_waypoints(climbById.climb_main_n, 1.0, 0.9)
    assert.is_near(-1.8, axLeft, 1e-5)
    assert.is_near(1.8, axRight, 1e-5)
    assert.is_true(azLeft < climbById.climb_main_n.outerCoord)
    assert.is_true(tzLeft >= climbById.climb_main_n.wall2Coord + 1.0)
    assert.is_true(SpatialTopology.is_point_supported(txRight, 3.6, tzRight, 0.9))

    for _, bias in ipairs({ -1.0, -0.5, 0.0, 0.5, 1.0 }) do
      local wx, wz, wTopX, wTopZ = SpatialTopology.compute_climb_waypoints(climbById.climb_l2_west, bias, 0.9)
      assert.is_true(
        SpatialTopology.is_point_supported(wx, 3.6, wz, 0.9),
        string.format("climb_l2_west approach (%.2f, %.2f) must support 0.9m red-name body", wx, wz)
      )
      assert.is_true(
        SpatialTopology.is_point_supported(wTopX, 7.2, wTopZ, 0.9),
        string.format("climb_l2_west topOut (%.2f, %.2f) must support 0.9m red-name body", wTopX, wTopZ)
      )
    end

    assert.are.equal("plat_l0", SpatialTopology.resolve_platform_id(0.0, 0.0, -32.0))
    assert.are.equal("plat_main_l1", SpatialTopology.resolve_platform_id(0.0, 3.6, -22.0))
    assert.are.equal("plat_main_l1", SpatialTopology.resolve_platform_id(0.0, 3.6, -12.0))
    assert.are.equal("plat_ne_l1", SpatialTopology.resolve_platform_id(54.0, 3.6, -54.0))
    assert.are.equal("plat_sw_north", SpatialTopology.resolve_platform_id(-50.0, 3.6, 43.5))
    assert.are.equal("plat_l2_throne", SpatialTopology.resolve_platform_id(0.0, 7.2, 0.0))
    assert.are.equal("plat_l2_west_pad", SpatialTopology.resolve_platform_id(-19.0, 7.2, 0.0))

    local wx, wz, detour = SpatialTopology.resolve_same_platform_waypoint("plat_main_l1", 16.0, -22.0, 0.0, -10.9)
    assert.is_true(detour)
    assert.is_true(SpatialTopology.is_point_supported(wx, 3.6, wz, 0.9))
    local midX = 0.5 * (16.0 + wx)
    local midZ = 0.5 * (-22.0 + wz)
    assert.is_true(SpatialTopology.is_point_supported(midX, 3.6, midZ, 0.9))

    local activeCounts = { 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 }
    local blacklist = { 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 }

    local kind1, portal1 = SpatialTopology.query_cross_layer_next_hop(
      0.0, 0.0, -34.0,
      0.0, 3.6, -22.0,
      activeCounts, blacklist, 10.0
    )
    assert.are.equal("climb", kind1)
    assert.are.equal("climb_main_n", portal1.id)

    activeCounts[climbById.climb_main_n.slotIndex] = 2
    local kindCongested, portalCongested = SpatialTopology.query_cross_layer_next_hop(
      2.0, 0.0, -34.0,
      2.0, 3.6, -22.0,
      activeCounts, blacklist, 10.0
    )
    assert.are.equal("ramp", kindCongested)
    assert.are.equal("ramp_main_east", portalCongested.id)

    activeCounts[climbById.climb_main_n.slotIndex] = 0
    blacklist[climbById.climb_main_n.slotIndex] = 15.0
    local kindBlacklisted, portalBlacklisted = SpatialTopology.query_cross_layer_next_hop(
      -2.0, 0.0, -34.0,
      -2.0, 3.6, -22.0,
      activeCounts, blacklist, 10.0
    )
    assert.are.equal("ramp", kindBlacklisted)
    assert.are.equal("ramp_main_west", portalBlacklisted.id)

    local kindL2Hop1, portalL2Hop1 = SpatialTopology.query_cross_layer_next_hop(
      0.0, 0.0, -34.0,
      0.0, 7.2, 0.0,
      activeCounts, blacklist, 16.0
    )
    assert.are.equal("climb", kindL2Hop1)
    assert.are.equal("climb_main_n", portalL2Hop1.id)

    local kindL2Hop2, portalL2Hop2 = SpatialTopology.query_cross_layer_next_hop(
      2.0, 3.6, -22.0,
      0.0, 7.2, 0.0,
      activeCounts, blacklist, 16.0
    )
    assert.are.equal("climb", kindL2Hop2)
    assert.are.equal("climb_l2_n", portalL2Hop2.id)

    activeCounts[climbById.climb_l2_n.slotIndex] = 2
    local kindL2Alt, portalL2Alt = SpatialTopology.query_cross_layer_next_hop(
      8.0, 3.6, -22.0,
      0.0, 7.2, 0.0,
      activeCounts, blacklist, 16.0
    )
    assert.are.equal("ramp", kindL2Alt)
    assert.are.equal("ramp_l2_east", portalL2Alt.id)
  end)

  it("16 处无护栏跳落口几何净空、高台无护栏外缘距离+向内法线查询及实时移速/下行择优自洽 (#111)", function()
    local SpatialTopology = KernelApi.SpatialTopology

    assert.is_table(SpatialTopology.DROP_PORTALS)
    assert.are.equal(16, #SpatialTopology.DROP_PORTALS)
    local dropById = {}
    local mainCount = 0
    local satCount = 0
    for _, dp in ipairs(SpatialTopology.DROP_PORTALS) do
      assert.is_nil(dropById[dp.id], "duplicate drop portal: " .. tostring(dp.id))
      dropById[dp.id] = dp
      if dp.fromPlatformId == "plat_main_l1" then
        mainCount = mainCount + 1
      else
        satCount = satCount + 1
      end
      assert.are.equal("plat_l0", dp.toPlatformId)
      assert.is_true(
        SpatialTopology.is_point_supported(dp.entryX, SpatialTopology.L1_Y, dp.entryZ, 0.9),
        "drop entry unsupported for 0.9m red-name: " .. dp.id
      )
      assert.is_true(
        SpatialTopology.is_point_supported(dp.landingX, SpatialTopology.L0_Y, dp.landingZ, 0.9),
        "drop landing unsupported: " .. dp.id
      )
      assert.is_false(
        SpatialTopology.is_point_blocked(dp.landingX, SpatialTopology.L0_Y, dp.landingZ, 0.9),
        "drop landing blocked by L0 obstacle: " .. dp.id
      )
    end
    assert.are.equal(8, mainCount)
    assert.are.equal(8, satCount)
    assert.is_not_nil(dropById.drop_se_w)
    assert.is_true(dropById.drop_se_w.entryX > 57.5 and dropById.drop_se_w.landingX < 57.5)

    assert.is_function(SpatialTopology.query_unguarded_edge)
    local d0 = SpatialTopology.query_unguarded_edge(0.0, 0.0, -25.2, 3.0)
    assert.is_nil(d0)
    local dGuarded = SpatialTopology.query_unguarded_edge(-22.0, 3.6, -25.2, 2.5)
    assert.is_nil(dGuarded)
    local dRampMouth = SpatialTopology.query_unguarded_edge(25.3, 3.6, 0.0, 2.5)
    assert.is_nil(dRampMouth)
    local dDropGap, inNx1, inNz1 = SpatialTopology.query_unguarded_edge(-14.0, 3.6, -25.2, 2.5)
    assert.is_near(0.8, dDropGap, 1e-4)
    assert.is_near(0.0, inNx1, 1e-4)
    assert.is_near(1.0, inNz1, 1e-4)
    local dCourtyard, inNx2, inNz2 = SpatialTopology.query_unguarded_edge(10.0, 3.6, -18.7, 2.5)
    assert.is_near(0.7, dCourtyard, 1e-4)
    assert.is_near(0.0, inNx2, 1e-4)
    assert.is_near(-1.0, inNz2, 1e-4)
    local dThrone, inNx3, inNz3 = SpatialTopology.query_unguarded_edge(-6.4, 7.2, 0.0, 2.5)
    assert.is_near(0.6, dThrone, 1e-4)
    assert.is_near(1.0, inNx3, 1e-4)
    assert.is_near(0.0, inNz3, 1e-4)

    local zeroActive = { 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 }
    local zeroBlack = { 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 }
    local kFast, pFast = SpatialTopology.query_cross_layer_next_hop(
      25.0, 0.0, -24.0,
      14.0, 3.6, -22.0,
      zeroActive, zeroBlack, 10.0, 12.0
    )
    assert.are.equal("ramp", kFast)
    assert.are.equal("ramp_main_east", pFast.id)

    local kSlowed, pSlowed = SpatialTopology.query_cross_layer_next_hop(
      25.0, 0.0, -24.0,
      14.0, 3.6, -22.0,
      zeroActive, zeroBlack, 10.0, 3.0
    )
    assert.are.equal("climb", kSlowed)
    assert.are.equal("climb_main_n", pSlowed.id)

    local kDownNorth, pDownNorth = SpatialTopology.query_cross_layer_next_hop(
      0.0, 3.6, -24.5,
      0.0, 0.0, -35.0,
      zeroActive, zeroBlack, 10.0, 6.0
    )
    assert.are.equal("drop", kDownNorth)
    assert.is_true(pDownNorth.id == "drop_c_n1" or pDownNorth.id == "drop_c_n2")

    local kDownRamp, pDownRamp = SpatialTopology.query_cross_layer_next_hop(
      24.5, 3.6, 0.0,
      38.0, 0.0, 0.0,
      zeroActive, zeroBlack, 10.0, 6.0
    )
    assert.are.equal("ramp", kDownRamp)
    assert.are.equal("ramp_main_east", pDownRamp.id)
  end)

  it("10 处窄/宽断隙门户几何自洽（X=-52 对齐走廊与 10m 传送符 [0.4m, 1.5m] 落台窗口）及单传送符多跳跨隙路由 (#112)", function()
    local SpatialTopology = KernelApi.SpatialTopology
    assert.is_table(SpatialTopology.GAP_PORTALS)
    assert.are.equal(10, #SpatialTopology.GAP_PORTALS)

    local gapById = {}
    local narrowCount = 0
    local wideCount = 0
    for idx, gp in ipairs(SpatialTopology.GAP_PORTALS) do
      assert.is_nil(gapById[gp.id], "duplicate gap portal: " .. tostring(gp.id))
      gapById[gp.id] = gp
      assert.are.equal(idx, gp.slotIndex)

      assert.is_true(
        SpatialTopology.is_point_supported(gp.entryX, gp.y, gp.entryZ, 0.9),
        "gap entry unsupported for 0.9m red-name: " .. gp.id
      )
      assert.is_true(
        SpatialTopology.is_point_supported(gp.landingX, gp.y, gp.landingZ, 0.9),
        "gap landing unsupported for 0.9m red-name: " .. gp.id
      )
      assert.are.equal(gp.fromPlatformId, SpatialTopology.resolve_platform_id(gp.entryX, gp.y, gp.entryZ))
      assert.are.equal(gp.toPlatformId, SpatialTopology.resolve_platform_id(gp.landingX, gp.y, gp.landingZ))

      local midX = (gp.widthAxis == "x") and gp.entryX or (gp.edgeCoord + gp.normalX * gp.gapSpan * 0.5)
      local midZ = (gp.widthAxis == "z") and gp.entryZ or (gp.edgeCoord + gp.normalZ * gp.gapSpan * 0.5)
      assert.is_false(
        SpatialTopology.is_point_supported(midX, gp.y, midZ, 0.0),
        "gap midpoint must be void: " .. gp.id
      )

      if gp.gapKind == "gap_narrow" then
        narrowCount = narrowCount + 1
        assert.is_near(4.5, gp.gapSpan, 1e-6)
      elseif gp.gapKind == "gap_wide" then
        wideCount = wideCount + 1
        assert.is_near(8.0, gp.gapSpan, 1e-6)
        local tpEntryX = gp.entryX + gp.normalX * Config.TELEPORT_DISTANCE
        local tpEntryZ = gp.entryZ + gp.normalZ * Config.TELEPORT_DISTANCE
        assert.is_true(
          SpatialTopology.is_point_supported(tpEntryX, gp.y, tpEntryZ, 0.9),
          "wide gap entry +10m teleport landing unsupported for 0.9m body: " .. gp.id
        )
        assert.are.equal(gp.toPlatformId, SpatialTopology.resolve_platform_id(tpEntryX, gp.y, tpEntryZ))

        local centerLat = 0.5 * (gp.usableMinLateral + gp.usableMaxLateral)
        for _, dEdge in ipairs({ 0.4, 0.9, 1.5 }) do
          local ox, oz
          if gp.widthAxis == "x" then
            ox = centerLat
            oz = gp.edgeCoord - gp.normalZ * dEdge
          else
            ox = gp.edgeCoord - gp.normalX * dEdge
            oz = centerLat
          end
          assert.is_true(
            SpatialTopology.is_point_supported(ox, gp.y, oz, 0.35),
            string.format("wide gap takeoff origin unsupported at d=%.2f: %s", dEdge, gp.id)
          )
          local lx = ox + gp.normalX * Config.TELEPORT_DISTANCE
          local lz = oz + gp.normalZ * Config.TELEPORT_DISTANCE
          assert.is_true(
            SpatialTopology.is_point_supported(lx, gp.y, lz, 0.4),
            string.format("wide gap +10m landing unsupported at d=%.2f: %s -> (%.2f, %.2f)", dEdge, gp.id, lx, lz)
          )
          assert.are.equal(gp.toPlatformId, SpatialTopology.resolve_platform_id(lx, gp.y, lz))
        end
      else
        error("unexpected gapKind: " .. tostring(gp.gapKind))
      end
    end
    assert.are.equal(4, narrowCount)
    assert.are.equal(6, wideCount)

    assert.is_not_nil(gapById.gap_sw_n_to_c)
    assert.is_not_nil(gapById.gap_sw_c_to_n)
    assert.is_near(-52.0, gapById.gap_sw_n_to_c.entryX, 1e-6)
    assert.is_near(-52.0, gapById.gap_sw_n_to_c.landingX, 1e-6)
    assert.is_near(-52.0, gapById.gap_sw_c_to_n.entryX, 1e-6)
    assert.is_near(-52.0, gapById.gap_sw_c_to_n.landingX, 1e-6)

    local zeroActive = { 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 }
    local zeroBlack = { 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 }

    assert.is_false(SpatialTopology.is_platform_reachable("plat_l0", "plat_sw_center", false, false))
    assert.is_false(SpatialTopology.is_platform_reachable("plat_sw_east", "plat_sw_center", false, false))
    assert.is_false(SpatialTopology.is_platform_reachable("plat_sw_north", "plat_sw_nw", false, false))
    assert.is_false(SpatialTopology.is_platform_reachable("plat_l0", "plat_sw_south", false, false))
    assert.is_nil((SpatialTopology.query_cross_layer_next_hop(
      -43.5, 3.6, 54.0, -54.0, 3.6, 54.0,
      zeroActive, zeroBlack, 10.0, 6.0, 2, 18.0, 0.0, false, false
    )))
    assert.are.equal(16, #SpatialTopology.DROP_PORTALS)
    assert.is_false(SpatialTopology.is_platform_reachable("plat_l2_west_pad", "plat_l2_throne", true, false))
    assert.is_false(SpatialTopology.is_platform_reachable("plat_l2_west_pad", "plat_main_l1", true, false))
    assert.is_nil((SpatialTopology.query_cross_layer_next_hop(
      -18.5, 7.2, 0.0, 0.0, 7.2, 0.0,
      zeroActive, zeroBlack, 10.0, 6.0, 2, 18.0, 0.0, true, false
    )))

    local escKindL1, escPortalL1 = SpatialTopology.find_nearest_escape_portal(
      0.0, 3.6, -11.5,
      0.0, -20.0,
      32.0, zeroActive, zeroBlack, 10.0, 2
    )
    assert.are.equal("climb", escKindL1)
    assert.are.equal("climb_l2_n", escPortalL1.id)

    assert.is_true(SpatialTopology.is_platform_reachable("plat_l0", "plat_sw_center", true, false))
    assert.is_false(SpatialTopology.is_platform_reachable("plat_l0", "plat_sw_nw", true, false))
    assert.is_false(SpatialTopology.is_platform_reachable("plat_sw_center", "plat_sw_south", true, false))

    local kEastToCenter, pEastToCenter = SpatialTopology.query_cross_layer_next_hop(
      -43.5, 3.6, 54.0, -54.0, 3.6, 54.0,
      zeroActive, zeroBlack, 10.0, 6.0, 2, 18.0, 0.0, true, false
    )
    assert.are.equal("gap_narrow", kEastToCenter)
    assert.are.equal("gap_sw_e_to_c", pEastToCenter.id)

    local kL0ToCenter, pL0ToCenter = SpatialTopology.query_cross_layer_next_hop(
      -28.0, 0.0, 54.0, -54.0, 3.6, 54.0,
      zeroActive, zeroBlack, 10.0, 6.0, 2, 18.0, 0.0, true, false
    )
    assert.are.equal("ramp", kL0ToCenter)
    assert.are.equal("ramp_sw_east", pL0ToCenter.id)

    assert.is_nil((SpatialTopology.query_cross_layer_next_hop(
      -54.0, 3.6, 54.0, -54.0, 3.6, 67.5,
      zeroActive, zeroBlack, 10.0, 6.0, 2, 18.0, 0.0, true, false
    )))

    assert.is_true(SpatialTopology.is_platform_reachable("plat_l0", "plat_sw_nw", true, true))
    assert.is_true(SpatialTopology.is_platform_reachable("plat_l0", "plat_sw_south", true, true))

    local kPadTp, pPadTp = SpatialTopology.query_cross_layer_next_hop(
      -18.5, 7.2, 0.0, 0.0, 7.2, 0.0,
      zeroActive, zeroBlack, 10.0, 6.0, 2, 18.0, 0.0, true, true
    )
    assert.are.equal("gap_wide", kPadTp)
    assert.are.equal("gap_l2_pad_to_throne", pPadTp.id)

    local kL0ToSouth, pL0ToSouth = SpatialTopology.query_cross_layer_next_hop(
      -50.0, 0.0, 34.0, -54.0, 3.6, 67.5,
      zeroActive, zeroBlack, 10.0, 6.0, 2, 18.0, 0.0, true, true
    )
    assert.are.equal("climb", kL0ToSouth)
    assert.are.equal("climb_sw_north", pL0ToSouth.id)

    local kNwToSouth, pNwToSouth = SpatialTopology.query_cross_layer_next_hop(
      -64.0, 3.6, 44.0, -54.0, 3.6, 67.5,
      zeroActive, zeroBlack, 10.0, 6.0, 2, 18.0, 0.0, true, true
    )
    assert.are.equal("drop", kNwToSouth)
    assert.are.equal("drop_sw_w", pNwToSouth.id)
  end)

  it("高台物理接地容差（sy≈3.59/7.19）、宽坡豁口连通、跨高差 3D 障碍求交与地面东北象限锚点校准 (#130)", function()
    local SpatialTopology = KernelApi.SpatialTopology

    -- 1. 高台与王座真实接地脚底存在 ~0.01m 物理下沉：不得误命中脚底顶面平齐的底层承重墩
    assert.is_false(SpatialTopology.is_point_blocked(54.0, 3.59, -54.0, 0.0))
    assert.is_false(SpatialTopology.is_point_blocked(61.5, 3.59, 46.5, 0.0))
    assert.is_false(SpatialTopology.is_point_blocked(61.5, 3.59, 61.5, 0.0))
    assert.is_false(SpatialTopology.is_point_blocked(-54.0, 3.59, 54.0, 0.0))
    local hitUnderNe = SpatialTopology.raycast_obstacles_2d(56.4, -54.0, 46.4, -54.0, 3.59, 0.0, false)
    assert.is_false(hitUnderNe, "L1 真实接地 sy=3.59 水平射线不得被底层 ne_core 拦截")

    -- 2. 双向守卫：真实接地 sy=3.59 / 7.19 下本层真实凸起立柱（l2_center_support / l2_throne_shaft）仍严格拦截
    assert.is_true(SpatialTopology.is_point_blocked(0.0, 3.59, 0.0, 0.0))
    assert.is_true(SpatialTopology.is_point_blocked(0.0, 7.19, 0.0, 0.0))
    local hitL1Pillar, _, _, _, obL1 = SpatialTopology.raycast_obstacles_2d(-5.0, 0.0, 5.0, 0.0, 3.59, 0.0, false)
    assert.is_true(hitL1Pillar)
    assert.are.equal("l2_center_support", obL1.id)
    local hitL2Pillar, _, _, _, obL2 = SpatialTopology.raycast_obstacles_2d(-4.0, 0.0, 4.0, 0.0, 7.19, 0.0, false)
    assert.is_true(hitL2Pillar)
    assert.are.equal("l2_throne_shaft", obL2.id)

    -- 2b. 2D 快路径边界（|y2 - y1| <= SAME_PLANE_Y_TOL = 0.15）：
    -- 高台真实接地 3.59m 与坡顶/接触点 3.44m（或 yA=3.59 vs yB=3.30 半高差 3.445m）交互时，
    -- 探测基准高度应取 max(y1, y2) 以避免跌至 < 3.60m 重新触发底层承重墩自锁，同时继续拦截本层立柱。
    assert.is_false(
      SpatialTopology.segment_occluded_2d(56.4, -54.0, 46.4, -54.0, 3.59, 3.44),
      "2D 快路径边界 y1=3.59, y2=3.44 不得误命中底层 ne_core"
    )
    assert.is_false(
      SpatialTopology.segment_occluded_2d(54.0, -50.0, 54.0, -46.1, 3.59, 3.445),
      "yA=3.59, yB=3.30 半高差接触点 3.445 不得误命中底层 ne_core"
    )
    local hitSamePlanePillar, obSamePlane = SpatialTopology.segment_occluded_2d(-3.5, 0.0, 3.5, 0.0, 3.59, 3.44)
    assert.is_true(hitSamePlanePillar, "2D 快路径边界 y1=3.59, y2=3.44 下本层 l2_center_support 必须继续拦截")
    assert.are.equal("l2_center_support", obSamePlane.id)

    -- 拼刀边界回归：yA=3.59（ne_core 上方）vs yB=3.30（东北宽坡近顶），半高差接触点恰好落入 2D 快路径窗口
    local clashEdgeState = Combat.new_state()
    local pEdgeA = make_full_red_player("edgeA", 54.0, 3.59, -50.0, math.pi * 0.5, { bladeCount = 1, bladeLength = 5.0 })
    local pEdgeB = make_full_red_player("edgeB", 54.0, 3.30, -42.2, -math.pi * 0.5, { bladeCount = 1, bladeLength = 5.0 })
    local edgeChanged = Combat.step_pvp(clashEdgeState, { make_snap(pEdgeA), make_snap(pEdgeB) }, nil, 1, 1.0, {})
    assert.is_not_nil(edgeChanged)
    assert.is_true(edgeChanged.edgeA == true and edgeChanged.edgeB == true, "yA=3.59 vs yB=3.30 宽坡近顶拼刀不得被底层 ne_core 误遮挡")

    -- 3. 宽坡正对坡口纵深开阔区、同坡交界带与斜坡攻承重墩上方台面放行；侧翼穿板与大高差悬崖偷袭保持拦截
    assert.is_true(SpatialTopology.is_combat_interaction_clear(29.8, 2.159, 0.0, 20.5, 3.59, 0.0, Config.MAX_HEIGHT_DIFF))
    assert.is_true(SpatialTopology.is_combat_interaction_clear(28.0, 2.84, 0.0, 26.5, 3.41, 0.0, Config.MAX_HEIGHT_DIFF))
    assert.is_true(SpatialTopology.is_combat_interaction_clear(54.0, 2.16, -39.2, 54.0, 3.59, -50.0, Config.MAX_HEIGHT_DIFF))
    assert.is_false(SpatialTopology.is_combat_interaction_clear(32.0, 1.32, 3.5, 22.0, 3.59, 12.0, Config.MAX_HEIGHT_DIFF))
    assert.is_false(SpatialTopology.is_combat_interaction_clear(15.0, 1.4, -29.0, 15.0, 3.59, -23.0, Config.MAX_HEIGHT_DIFF))
    assert.is_false(SpatialTopology.is_combat_interaction_clear(-3.5, 3.59, 0.0, 3.5, 3.59, 0.0, Config.MAX_HEIGHT_DIFF))
    assert.is_false(SpatialTopology.is_combat_interaction_clear(-3.5, 7.19, 0.0, 3.5, 7.19, 0.0, Config.MAX_HEIGHT_DIFF))

    -- 4. 地面东北象限刷冰锚点已外移至宽坡坡脚前方开阔平地 z=-30.0，且全图 L0/L1/L2 全部 29 处固定刷冰锚点均不侵入同层柱体/宽坡/攀爬墙禁区
    local foundNeCorridorAnchor = false
    local totalAnchors = 0
    for _, layerName in ipairs({ "L0", "L1", "L2" }) do
      for idx, pt in ipairs(SpatialTopology.POI_ANCHORS[layerName]) do
        totalAnchors = totalAnchors + 1
        if layerName == "L0" and pt.zone == "ne_quad" and math.abs(pt.x - 54.0) < 1e-6 then
          foundNeCorridorAnchor = true
          assert.is_near(-30.0, pt.z, 1e-6)
        end
        -- 稀有/高台锚点按稀有冰块受击半径 1.50m 验证净距，普通地面锚点按普通冰块半径 1.20m 验证净距
        local pad = (pt.scarce or pt.layer >= 1) and Config.ICE_RARE_BLOCK_RADIUS or Config.ICE_BLOCK_RADIUS
        assert.is_false(
          SpatialTopology.is_point_blocked(pt.x, pt.y, pt.z, pad),
          string.format("%s POI #%d (%.1f, %.1f, %.1f) 不得侵入同层静态柱体（pad=%.2f）", layerName, idx, pt.x, pt.y, pt.z, pad)
        )
        for _, ramp in ipairs(SpatialTopology.RAMP_PORTALS) do
          if pt.y >= (ramp.lowY - 0.1) and pt.y <= (ramp.highY + 0.1) then
            local insideRamp = pt.x >= (ramp.minX - pad) and pt.x <= (ramp.maxX + pad)
              and pt.z >= (ramp.minZ - pad) and pt.z <= (ramp.maxZ + pad)
            assert.is_false(
              insideRamp,
              string.format("%s POI #%d (%.1f, %.1f) 不得侵入同层宽坡 %s（pad=%.2f）", layerName, idx, pt.x, pt.z, tostring(ramp.id), pad)
            )
          end
        end
        for _, climb in ipairs(SpatialTopology.CLIMB_PORTALS) do
          if pt.y >= (climb.baseY - 0.1) and pt.y <= (climb.topY + 0.1) then
            local minA = math.min(climb.outerCoord, climb.wall2Coord)
            local maxA = math.max(climb.outerCoord, climb.wall2Coord)
            local cMinX, cMaxX, cMinZ, cMaxZ
            if climb.widthAxis == "x" then
              cMinX, cMaxX = climb.minLateral, climb.maxLateral
              cMinZ, cMaxZ = minA, maxA
            else
              cMinX, cMaxX = minA, maxA
              cMinZ, cMaxZ = climb.minLateral, climb.maxLateral
            end
            local insideClimb = pt.x >= (cMinX - pad) and pt.x <= (cMaxX + pad)
              and pt.z >= (cMinZ - pad) and pt.z <= (cMaxZ + pad)
            assert.is_false(
              insideClimb,
              string.format("%s POI #%d (%.1f, %.1f) 不得侵入同层攀爬墙 %s（pad=%.2f）", layerName, idx, pt.x, pt.z, tostring(climb.id), pad)
            )
          end
        end
        if layerName == "L0" then
          for _, box in ipairs(SpatialTopology.SPAWN_FORBIDDEN_BOXES) do
            if box.kind == "ramp" or box.kind == "climb_step" then
              local inside = pt.x >= (box.minX - pad) and pt.x <= (box.maxX + pad)
                and pt.z >= (box.minZ - pad) and pt.z <= (box.maxZ + pad)
              assert.is_false(
                inside,
                string.format("L0 POI #%d (%.1f, %.1f) 不得侵入斜坡/台阶禁区 %s", idx, pt.x, pt.z, tostring(box.id))
              )
            end
          end
        end
      end
    end
    assert.are.equal(29, totalAnchors)
    assert.is_true(foundNeCorridorAnchor)
  end)
end)
