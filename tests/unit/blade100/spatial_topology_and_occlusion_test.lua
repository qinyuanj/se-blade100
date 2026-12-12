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

  it("西南象限一层精确建模为 5 座独立悬空浮岛，岛间窄/宽断隙无假支撑且 29 处刷冰锚点均在实心台面内 (#109)", function()
    local SpatialTopology = KernelApi.SpatialTopology
    local swRects = {}
    for _, rect in ipairs(SpatialTopology.FLOOR_SUPPORTS.L1) do
      if rect.id:match("^sw_") then
        swRects[rect.id] = rect
      end
    end
    -- 原粗粒度整块 sw_l1 已拆解为 5 座独立浮岛
    assert.is_nil(swRects.sw_l1)
    assert.is_not_nil(swRects.sw_island_east)
    assert.is_not_nil(swRects.sw_island_center)
    assert.is_not_nil(swRects.sw_island_north)
    assert.is_not_nil(swRects.sw_island_nw)
    assert.is_not_nil(swRects.sw_island_south)

    -- 5 座浮岛中心点均受一层承重支撑
    assert.is_true(SpatialTopology.is_point_supported(-43.5, 3.6, 54.0, 0.4)) -- 东岛
    assert.is_true(SpatialTopology.is_point_supported(-54.0, 3.6, 54.0, 0.4)) -- 中心岛
    assert.is_true(SpatialTopology.is_point_supported(-50.0, 3.6, 43.5, 0.4)) -- 北岛
    assert.is_true(SpatialTopology.is_point_supported(-64.0, 3.6, 44.0, 0.4)) -- 西北孤岛
    assert.is_true(SpatialTopology.is_point_supported(-54.0, 3.6, 67.5, 0.4)) -- 南侧孤岛（Z 延伸至 70.0m）

    -- 浮岛间 4.5m 窄断隙与 8.0m 宽断隙悬空区严禁被误判为有支撑
    assert.is_false(SpatialTopology.is_point_supported(-48.75, 3.6, 54.0, 0.0)) -- 东岛与中心岛之间 4.5m 窄断隙
    assert.is_false(SpatialTopology.is_point_supported(-52.0, 3.6, 48.75, 0.0)) -- 北岛与中心岛之间 4.5m 窄断隙
    assert.is_false(SpatialTopology.is_point_supported(-57.0, 3.6, 44.0, 0.0))  -- 北岛与西北孤岛之间 8.0m 宽断隙
    assert.is_false(SpatialTopology.is_point_supported(-54.0, 3.6, 61.0, 0.0))  -- 中心岛与南侧孤岛之间 8.0m 宽断隙
    assert.is_false(SpatialTopology.is_point_supported(-64.0, 3.6, 60.0, 0.0))  -- 西南四角空白悬空区

    -- 全部三层 29 处刷冰锚点均严格落在有效承重台面内（含 0.5m 内缩安全裕度）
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
    -- 包含 6 处 L0<->L1 宽坡与 1 处 L1<->L2 二层东侧斜桥
    assert.is_not_nil(rampById.ramp_sw_east)
    assert.is_not_nil(rampById.ramp_l2_east)
    assert.is_near(3.6, rampById.ramp_l2_east.lowY, 1e-6)
    assert.is_near(7.2, rampById.ramp_l2_east.highY, 1e-6)

    -- 二层东侧斜桥（X: 18.0 -> 7.0, Z in [-2, 2]）与西南东岛宽坡（X: -31.0 -> -40.5, Z in [51, 57]）坡面线性插值连续
    assert.is_near(3.6, SpatialTopology.sample_ramp_y(18.0, 3.6, 0.0), 1e-5)
    assert.is_near(5.4, SpatialTopology.sample_ramp_y(12.5, 5.4, 0.0), 1e-5)
    assert.is_near(7.2, SpatialTopology.sample_ramp_y(7.0, 7.2, 0.0), 1e-5)
    assert.is_near(1.8, SpatialTopology.sample_ramp_y(-35.75, 1.8, 54.0), 1e-5)

    -- 10 组两段式攀爬墙起爬点与登顶安全锚点均落在实心承重台面内（含二层南北连廊与西跳板）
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

  it("10 组攀爬墙固定槽位、横向分道（含 climb_l2_west 红名实心承重钳制）、同台天井绕行与跨层零分配下一跳查询（拥堵分流/拉黑改道）自洽 (#110)", function()
    local SpatialTopology = KernelApi.SpatialTopology

    -- 1. 10 组攀爬墙均具备 1..10 唯一 slotIndex 与起爬底线中心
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

    -- 2. 横向分道：6m 标准墙覆盖 ±1.8m 分道；climb_l2_west 严格落在 main_l1_w [-26, -18] 实心承重区（含 0.9m 红名半径）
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

    -- 3. 平台识别：地面、一层环廊/连廊/卫星台/五浮岛、二层王座与西跳板
    assert.are.equal("plat_l0", SpatialTopology.resolve_platform_id(0.0, 0.0, -32.0))
    assert.are.equal("plat_main_l1", SpatialTopology.resolve_platform_id(0.0, 3.6, -22.0))
    assert.are.equal("plat_main_l1", SpatialTopology.resolve_platform_id(0.0, 3.6, -12.0))
    assert.are.equal("plat_ne_l1", SpatialTopology.resolve_platform_id(54.0, 3.6, -54.0))
    assert.are.equal("plat_sw_north", SpatialTopology.resolve_platform_id(-50.0, 3.6, 43.5))
    assert.are.equal("plat_l2_throne", SpatialTopology.resolve_platform_id(0.0, 7.2, 0.0))
    assert.are.equal("plat_l2_west_pad", SpatialTopology.resolve_platform_id(-19.0, 7.2, 0.0))

    -- 4. L1 中央环廊绕天井过渡：从北环偏东 (16, -22) 前往 climb_l2_n (0, -10.9) 先对准北连廊口，不横穿天井悬空区
    local wx, wz, detour = SpatialTopology.resolve_same_platform_waypoint("plat_main_l1", 16.0, -22.0, 0.0, -10.9)
    assert.is_true(detour)
    assert.is_true(SpatialTopology.is_point_supported(wx, 3.6, wz, 0.9))
    local midX = 0.5 * (16.0 + wx)
    local midZ = 0.5 * (-22.0 + wz)
    assert.is_true(SpatialTopology.is_point_supported(midX, 3.6, midZ, 0.9))

    -- 5. 跨层下一跳查询：1 跳 (L0 -> L1)、2 跳 (L0 -> L2)，以及同墙 >= 2 人拥堵分流与局部黑名单改道
    local activeCounts = { 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 }
    local blacklist = { 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 }

    -- L0 北侧近 climb_main_n 前往 L1 北环：默认选 climb_main_n
    local kind1, portal1 = SpatialTopology.query_cross_layer_next_hop(
      0.0, 0.0, -34.0,
      0.0, 3.6, -22.0,
      activeCounts, blacklist, 10.0
    )
    assert.are.equal("climb", kind1)
    assert.are.equal("climb_main_n", portal1.id)

    -- 当 climb_main_n 活跃在爬人数 >= 2 时，自动分流改走东/西宽坡
    activeCounts[climbById.climb_main_n.slotIndex] = 2
    local kindCongested, portalCongested = SpatialTopology.query_cross_layer_next_hop(
      2.0, 0.0, -34.0,
      2.0, 3.6, -22.0,
      activeCounts, blacklist, 10.0
    )
    assert.are.equal("ramp", kindCongested)
    assert.are.equal("ramp_main_east", portalCongested.id)

    -- 恢复计数但将 climb_main_n 拉黑至 t=15.0（当前 now=10.0），必须跳过拉黑口改走备选宽坡
    activeCounts[climbById.climb_main_n.slotIndex] = 0
    blacklist[climbById.climb_main_n.slotIndex] = 15.0
    local kindBlacklisted, portalBlacklisted = SpatialTopology.query_cross_layer_next_hop(
      -2.0, 0.0, -34.0,
      -2.0, 3.6, -22.0,
      activeCounts, blacklist, 10.0
    )
    assert.are.equal("ramp", kindBlacklisted)
    assert.are.equal("ramp_main_west", portalBlacklisted.id)

    -- 黑名单过期后（now=16.0 > 15.0）恢复选用最近攀爬墙；且 L0 -> L2 王座 2 跳能给出第 1 跳 L0->L1 门户
    local kindL2Hop1, portalL2Hop1 = SpatialTopology.query_cross_layer_next_hop(
      0.0, 0.0, -34.0,
      0.0, 7.2, 0.0,
      activeCounts, blacklist, 16.0
    )
    assert.are.equal("climb", kindL2Hop1)
    assert.are.equal("climb_main_n", portalL2Hop1.id)

    -- 登上 L1 北环后继续前往 L2 王座：第 2 跳命中 climb_l2_n；若 climb_l2_n 拥堵 >= 2 则分流至 ramp_l2_east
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

    -- 1. 16 处单向跳落口（中央主区 8 处 + 四卫星区各 2 处）：切入点支持 0.9m 红名承重，落点在地面且零障碍重叠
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
    -- SE 西向跳落口须位于东翼 L 形内折西缘 X=57.5，而非与 SE 宽坡顶重合
    assert.is_not_nil(dropById.drop_se_w)
    assert.is_true(dropById.drop_se_w.entryX > 57.5 and dropById.drop_se_w.landingX < 57.5)

    -- 2. 零分配高台无护栏外缘距离与向内法线查询：有护栏边与宽坡口不误报，无护栏悬崖与天井边精准返回向台内法线
    assert.is_function(SpatialTopology.query_unguarded_edge)
    -- L0 地面直接返回 nil
    local d0 = SpatialTopology.query_unguarded_edge(0.0, 0.0, -25.2, 3.0)
    assert.is_nil(d0)
    -- 主区北缘有 0.8m 物理护栏段 X=-22, Z=-25.2（N1 [-26, -18] 有护栏）：不应触发无护栏悬崖报警
    local dGuarded = SpatialTopology.query_unguarded_edge(-22.0, 3.6, -25.2, 2.5)
    assert.is_nil(dGuarded)
    -- 主区东缘宽坡交接口 X=25.3, Z=0.0（ramp_main_east [-4, 4]）：不应误报悬崖
    local dRampMouth = SpatialTopology.query_unguarded_edge(25.3, 3.6, 0.0, 2.5)
    assert.is_nil(dRampMouth)
    -- 主区北缘跳落口缺口 X=-14.0, Z=-25.2（距 Z=-26 无护栏台缘 0.8m）：向台内法线指向 +Z (0, 1)
    local dDropGap, inNx1, inNz1 = SpatialTopology.query_unguarded_edge(-14.0, 3.6, -25.2, 2.5)
    assert.is_near(0.8, dDropGap, 1e-4)
    assert.is_near(0.0, inNx1, 1e-4)
    assert.is_near(1.0, inNz1, 1e-4)
    -- 主区天井北内缘 X=10.0, Z=-18.7（距 Z=-18 天井悬崖 0.7m）：向台内法线指向 -Z (0, -1)
    local dCourtyard, inNx2, inNz2 = SpatialTopology.query_unguarded_edge(10.0, 3.6, -18.7, 2.5)
    assert.is_near(0.7, dCourtyard, 1e-4)
    assert.is_near(0.0, inNx2, 1e-4)
    assert.is_near(-1.0, inNz2, 1e-4)
    -- 二层王座西无护栏边 X=-6.4, Y=7.2, Z=0.0（距 X=-7.0 台缘 0.6m）：向台内法线指向 +X (1, 0)
    local dThrone, inNx3, inNz3 = SpatialTopology.query_unguarded_edge(-6.4, 7.2, 0.0, 2.5)
    assert.is_near(0.6, dThrone, 1e-4)
    assert.is_near(1.0, inNx3, 1e-4)
    assert.is_near(0.0, inNz3, 1e-4)

    -- 3. 上行实时移速动态择优：同一位置高移速时优选顺路宽坡，被冰雪球减速 50% 后自动切换近处攀爬墙
    local zeroActive = { 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 }
    local zeroBlack = { 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 }
    -- 起点位于主区东北象限 L0 (25.0, 0.0, -24.0)，目标在主区北环偏东 (14.0, 3.6, -22.0)：
    -- 经东宽坡总步行路程比经北攀爬墙约多 ~8m，高移速 (12.0 m/s) 时宽坡省去爬升固定耗时占优；减速至 3.0 m/s 后北攀爬墙反超占优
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

    -- 4. 下行路线择优：优先走最近跳落口或顺路宽坡，绝不反向走向攀爬墙顶口倒爬
    -- 站在 climb_main_n 顶口正后方 (0.0, 3.6, -24.5) 前往台下正北方 (0.0, 0.0, -35.0)：绝不返回 "climb"，应选最近北跳落口
    local kDownNorth, pDownNorth = SpatialTopology.query_cross_layer_next_hop(
      0.0, 3.6, -24.5,
      0.0, 0.0, -35.0,
      zeroActive, zeroBlack, 10.0, 6.0
    )
    assert.are.equal("drop", kDownNorth)
    assert.is_true(pDownNorth.id == "drop_c_n1" or pDownNorth.id == "drop_c_n2")

    -- 站在东宽坡坡顶旁 (24.5, 3.6, 0.0) 前往坡脚东侧 (38.0, 0.0, 0.0)：顺路走东宽坡比绕跳落口更快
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

      -- 起跳锚点与落台锚点均须在各自平台上满足 0.9m 红名承重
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

      -- 断隙正中必须为真实无支撑悬空区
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
        -- 校验 entry 处 +10.0m 传送符落点支持 0.9m 红名体型
        local tpEntryX = gp.entryX + gp.normalX * Config.TELEPORT_DISTANCE
        local tpEntryZ = gp.entryZ + gp.normalZ * Config.TELEPORT_DISTANCE
        assert.is_true(
          SpatialTopology.is_point_supported(tpEntryX, gp.y, tpEntryZ, 0.9),
          "wide gap entry +10m teleport landing unsupported for 0.9m body: " .. gp.id
        )
        assert.are.equal(gp.toPlatformId, SpatialTopology.resolve_platform_id(tpEntryX, gp.y, tpEntryZ))

        -- 校验 [0.4m, 1.5m] 起跳边缘窗口全区间施放 +10.0m 传送符均落在目标承重台面内（含 0.4m 安全内缩）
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

    -- 西南北岛 <-> 中心岛 4.5m 窄断隙必须精确对齐在重叠走廊中轴 X = -52.0
    assert.is_not_nil(gapById.gap_sw_n_to_c)
    assert.is_not_nil(gapById.gap_sw_c_to_n)
    assert.is_near(-52.0, gapById.gap_sw_n_to_c.entryX, 1e-6)
    assert.is_near(-52.0, gapById.gap_sw_n_to_c.landingX, 1e-6)
    assert.is_near(-52.0, gapById.gap_sw_c_to_n.entryX, 1e-6)
    assert.is_near(-52.0, gapById.gap_sw_c_to_n.landingX, 1e-6)

    -- 分级可达性与跨隙多跳路由校验
    local zeroActive = { 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 }
    local zeroBlack = { 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 }

    -- 1) novice（allowNarrowGap=false, allowWideGap=false）：中心岛、西北孤岛、南侧孤岛均不可达
    assert.is_false(SpatialTopology.is_platform_reachable("plat_l0", "plat_sw_center", false, false))
    assert.is_false(SpatialTopology.is_platform_reachable("plat_sw_east", "plat_sw_center", false, false))
    assert.is_false(SpatialTopology.is_platform_reachable("plat_sw_north", "plat_sw_nw", false, false))
    assert.is_false(SpatialTopology.is_platform_reachable("plat_l0", "plat_sw_south", false, false))
    assert.is_nil((SpatialTopology.query_cross_layer_next_hop(
      -43.5, 3.6, 54.0, -54.0, 3.6, 54.0,
      zeroActive, zeroBlack, 10.0, 6.0, 2, 18.0, 0.0, false, false
    )))
    -- 二层西跳板为 8m 宽断隙孤立跳板（全图严格 16 处跳落口，无私增第 17 处跳落口），无传送符时跨隙不可达
    assert.are.equal(16, SpatialTopology.DROP_PORTAL_COUNT)
    assert.is_false(SpatialTopology.is_platform_reachable("plat_l2_west_pad", "plat_l2_throne", true, false))
    assert.is_false(SpatialTopology.is_platform_reachable("plat_l2_west_pad", "plat_main_l1", true, false))
    assert.is_nil((SpatialTopology.query_cross_layer_next_hop(
      -18.5, 7.2, 0.0, 0.0, 7.2, 0.0,
      zeroActive, zeroBlack, 10.0, 6.0, 2, 18.0, 0.0, true, false
    )))

    -- plat_main_l1 濒死跨层脱战门户检索：支持择近翻上二层攀爬墙（climb_l2_n / climb_l2_s / climb_l2_west）
    local escKindL1, escPortalL1 = SpatialTopology.find_nearest_escape_portal(
      0.0, 3.6, -11.5,
      0.0, -20.0,
      32.0, zeroActive, zeroBlack, 10.0, 2
    )
    assert.are.equal("climb", escKindL1)
    assert.are.equal("climb_l2_n", escPortalL1.id)

    -- 2) standard（allowNarrowGap=true, allowWideGap=false）：可达中心岛，不可达西北孤岛与南侧孤岛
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

    -- 3) elite + TELEPORT（allowNarrowGap=true, allowWideGap=true）：全孤岛可达，且单路径至多消耗 1 次宽断隙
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

    -- 站在西北孤岛仅持 1 张传送符前往南侧孤岛：第 1 跳必须走 drop_sw_w 下到 L0 省出传送符，而非走 gap_sw_nw_to_n 耗光唯一传送符
    local kNwToSouth, pNwToSouth = SpatialTopology.query_cross_layer_next_hop(
      -64.0, 3.6, 44.0, -54.0, 3.6, 67.5,
      zeroActive, zeroBlack, 10.0, 6.0, 2, 18.0, 0.0, true, true
    )
    assert.are.equal("drop", kNwToSouth)
    assert.are.equal("drop_sw_w", pNwToSouth.id)
  end)
end)
