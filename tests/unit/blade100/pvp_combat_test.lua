local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
local Protocol = require("common.protocol.api").Protocol
local SpatialGrid = require("server.core.api").SpatialGrid
local Arena = require("server.combat_arena.api").Arena

describe("blade100 pvp combat core: SpatialGrid, tunnel-free substep & unbiased hash (R-022, R-023)", function()
  it("盒查询不漏掉恰好在查询半径且位于格线另一侧的快照", function()
    local center = { x = 15.440000999999988, z = 40.0 }
    local neighbor = { x = -10.000000000000009, z = center.z }
    local grid = SpatialGrid.rebuild_snapshots(SpatialGrid.new(), { center, neighbor })
    local radius = center.x - neighbor.x

    assert.are.equal(2, SpatialGrid.query_box_raw(grid, center.x, center.z, radius, {}))
  end)

  it("7x7 SpatialGrid 精确映射 [-100, 100]^2 并确保满配近邻不漏检（含增删、换桶和盒查询）", function()
    local cx0, cz0 = SpatialGrid.cell_coords(-100.0, -100.0)
    assert.are.equal(0, cx0)
    assert.are.equal(0, cz0)

    local cx1, cz1 = SpatialGrid.cell_coords(100.0, 100.0)
    assert.are.equal(6, cx1)
    assert.are.equal(6, cz1)
    assert.are.equal(1, SpatialGrid.cell_key(0, 0))
    assert.are.equal(10, SpatialGrid.cell_key(1, 2))
    assert.are.equal(49, SpatialGrid.cell_key(6, 6))

    local dynGrid = SpatialGrid.new()
    local cornerMin = { id = "cornerMin", x = -100.0, z = -100.0 }
    local cornerMax = { id = "cornerMax", x = 100.0, z = 100.0 }
    SpatialGrid.add(dynGrid, cornerMin)
    SpatialGrid.add(dynGrid, cornerMax)
    assert.is_nil(dynGrid.cells[0])
    assert.is_nil(dynGrid.lens[0])
    assert.are.equal(1, dynGrid.lens[1])
    assert.are.equal(1, dynGrid.lens[49])
    local cornerBuf = {}
    assert.are.equal(1, SpatialGrid.query_box_raw(dynGrid, -100.0, -100.0, 0.0, cornerBuf))
    assert.are.equal("cornerMin", cornerBuf[1].id)
    assert.are.equal(1, SpatialGrid.query_box_raw(dynGrid, 100.0, 100.0, 1.0, cornerBuf))
    assert.are.equal("cornerMax", cornerBuf[1].id)
    SpatialGrid.remove(dynGrid, cornerMin)
    SpatialGrid.remove(dynGrid, cornerMax)
    assert.are.equal(0, dynGrid.lens[1])
    assert.are.equal(0, dynGrid.lens[49])

    local snapGrid = SpatialGrid.new()
    local sCorner = { userId = "sCorner", x = -100.0, z = -100.0, rOut = 2.0 }
    SpatialGrid.rebuild_snapshots(snapGrid, { sCorner }, 1)
    assert.is_nil(snapGrid.cells[0])
    assert.is_nil(snapGrid.lens[0])
    assert.are.equal(1, snapGrid.lens[1])
    sCorner.x = 100.0
    sCorner.z = 100.0
    assert.is_true(SpatialGrid.relocate_snapshot(snapGrid, sCorner))
    assert.are.equal(0, snapGrid.lens[1])
    assert.are.equal(1, snapGrid.lens[49])
    assert.are.equal(0, SpatialGrid.query_box_raw(snapGrid, -100.0, -100.0, 0.0, cornerBuf))
    assert.are.equal(1, SpatialGrid.query_box_raw(snapGrid, 100.0, 100.0, 0.0, cornerBuf))
    assert.are.equal("sCorner", cornerBuf[1].userId)
    local e1 = { id = "e1", x = 5.0, z = 5.0 }
    local e2 = { id = "e2", x = 45.0, z = 5.0 }
    SpatialGrid.add(dynGrid, e1)
    SpatialGrid.add(dynGrid, e2)
    local near1, n1 = SpatialGrid.query_radius(dynGrid, 6.0, 5.0, 3.0)
    assert.are.equal(1, n1)
    assert.are.equal("e1", near1[1].id)

    e2.x = 7.0
    assert.is_true(SpatialGrid.relocate(dynGrid, e2))
    assert.is_false(SpatialGrid.relocate(dynGrid, e2))
    local _, n2 = SpatialGrid.query_radius(dynGrid, 6.0, 5.0, 3.0)
    assert.are.equal(2, n2)
    assert.is_true(SpatialGrid.has_any_in_radius(dynGrid, 6.0, 5.0, 3.0))

    SpatialGrid.remove(dynGrid, e1)
    SpatialGrid.remove(dynGrid, e2)
    assert.is_false(SpatialGrid.has_any_in_radius(dynGrid, 6.0, 5.0, 3.0))

    local function make_simple_player(uid)
      return {
        userId = uid,
        state = Config.PLAYER_STATE.ALIVE,
        invulnerableEnd = 0.0,
        health = 100,
        blades = { 20 },
        stats = { bladeCount = 1, bladeMaxDur = 20, maxHealth = 100, bodyRadius = Config.BODY_RADIUS },
      }
    end
    local pA = make_simple_player("pA")
    local pB = make_simple_player("pB")
    local pFar = make_simple_player("pFar")
    local snapshots = {
      { userId = "pA", player = pA, x = -0.1, y = 4.0, z = 40.0, thetaPrev = 0.0, dTheta = 0.05, rIn = 0.6, rOut = 7.6 },
      { userId = "pB", player = pB, x = 15.0, y = 4.0, z = 40.0, thetaPrev = math.pi, dTheta = 0.05, rIn = 0.6, rOut = 7.6 },
      { userId = "pFar", player = pFar, x = 50.0, y = 4.0, z = 50.0, thetaPrev = 0.0, dTheta = 0.05, rIn = 0.6, rOut = 7.6 },
    }
    local arena = Arena.new()
    local fx = {}
    local changed = arena:step_pvp(snapshots, nil, 1, 10.0, fx)
    assert.is_true(changed.pA)
    assert.is_true(changed.pB)
    assert.is_nil(changed.pFar)
    assert.are.equal(0, pA.blades[1])
    assert.are.equal(0, pB.blades[1])
    assert.are.equal(20, pFar.blades[1])
  end)

  it("极限满配（21 刀 / 12.0m / 360°/s）在自适应子步热路径 Arena:step_pvp 下交叉扫掠无隧穿且 FX 均合协议", function()
    local maxROut = Config.BODY_RADIUS + Config.MAX_BLADE_LENGTH
    assert.is_near(12.6, maxROut, 1e-9)
    assert.is_true(2 * maxROut < Config.GRID_CELL_SIZE)

    local omegaRad = math.rad(Config.MAX_BLADE_SPEED_DEG)
    local dt = Config.FIXED_DT
    local dTheta = omegaRad * dt

    local function run_pair(xB, thetaPrevA, thetaPrevB)
      local arena = Arena.new()
      local pA = { userId = "pA", state = Config.PLAYER_STATE.ALIVE, invulnerableEnd = 0.0, health = 100, blades = { 20 }, stats = { bladeCount = 1, bladeMaxDur = 20, maxHealth = 100 } }
      local pB = { userId = "pB", state = Config.PLAYER_STATE.ALIVE, invulnerableEnd = 0.0, health = 100, blades = { 20 }, stats = { bladeCount = 1, bladeMaxDur = 20, maxHealth = 100 } }
      local sA = { userId = "pA", player = pA, x = 0.0, y = 4.0, z = 40.0, thetaPrev = thetaPrevA, dTheta = dTheta, rIn = Config.BODY_RADIUS, rOut = maxROut }
      local sB = { userId = "pB", player = pB, x = xB, y = 4.0, z = 40.0, thetaPrev = thetaPrevB, dTheta = dTheta, rIn = Config.BODY_RADIUS, rOut = maxROut }
      local fx = {}
      arena:step_pvp({ sA, sB }, nil, 1, 10.0, fx)
      for _, ev in ipairs(fx) do
        assert.is_true(Protocol.validate_fx_event(ev))
      end
      return pA.blades[1], pB.blades[1], fx
    end

    local remA1, remB1, fx1 = run_pair(10.0, math.rad(-1.5), math.pi + math.rad(-1.5))
    assert.are.equal(0, remA1)
    assert.are.equal(0, remB1)
    assert.are.equal("blade_clash", fx1[1].type)
    assert.are.equal(1, fx1[1].subStep)

    local remA2, remB2, fx2 = run_pair(10.0, math.rad(-4.0), math.pi + math.rad(-4.0))
    assert.are.equal(0, remA2)
    assert.are.equal(0, remB2)
    assert.are.equal("blade_clash", fx2[1].type)
    assert.are.equal(2, fx2[1].subStep)

    local remA3, remB3, fx3 = run_pair(26.0, math.rad(-1.5), math.pi + math.rad(-1.5))
    assert.are.equal(20, remA3)
    assert.are.equal(20, remB3)
    assert.are.equal(0, #fx3)
  end)

  it("同子步多碰撞通过 Arena:step_pvp 确定性仲裁：连续 1000 帧无静态 ID 偏置（误差 < 5%）且输入顺序对称可复现", function()
    local function run_three_way(tick, reverseOrder)
      local arena = Arena.new()
      local pMid = { userId = "p_050", state = Config.PLAYER_STATE.ALIVE, invulnerableEnd = 0.0, health = 100, blades = { 1 }, stats = { bladeCount = 1, bladeMaxDur = 20, maxHealth = 100 } }
      local pSmall = { userId = "p_001", state = Config.PLAYER_STATE.ALIVE, invulnerableEnd = 0.0, health = 100, blades = { 20 }, stats = { bladeCount = 1, bladeMaxDur = 20, maxHealth = 100 } }
      local pLarge = { userId = "p_999", state = Config.PLAYER_STATE.ALIVE, invulnerableEnd = 0.0, health = 100, blades = { 20 }, stats = { bladeCount = 1, bladeMaxDur = 20, maxHealth = 100 } }
      local sMid = { userId = "p_050", player = pMid, x = 0.0, y = 4.0, z = 40.0, thetaPrev = math.rad(-2.0), dTheta = math.rad(4.0), rIn = 0.6, rOut = 7.6 }
      local sSmall = { userId = "p_001", player = pSmall, x = 2.5, y = 4.0, z = 36.0, thetaPrev = math.rad(88.0), dTheta = math.rad(4.0), rIn = 0.6, rOut = 5.0 }
      local sLarge = { userId = "p_999", player = pLarge, x = 6.0, y = 4.0, z = 44.0, thetaPrev = math.rad(268.0), dTheta = math.rad(4.0), rIn = 0.6, rOut = 5.0 }
      local snaps = reverseOrder and { sLarge, sMid, sSmall } or { sSmall, sMid, sLarge }
      arena:step_pvp(snaps, nil, tick, 10.0 + tick * Config.FIXED_DT, {})
      return pSmall.blades[1], pLarge.blades[1], pMid.blades[1]
    end

    local firstSmall = 0
    local trials = 1000
    for tick = 1, trials do
      local remSmall, remLarge, remMid = run_three_way(tick, false)
      assert.are.equal(0, remMid)
      assert.is_true((remSmall == 19 and remLarge == 20) or (remSmall == 20 and remLarge == 19))
      if remSmall == 19 then
        firstSmall = firstSmall + 1
      end
      if tick <= 20 then
        local revSmall, revLarge = run_three_way(tick, true)
        assert.are.equal(remSmall, revSmall)
        assert.are.equal(remLarge, revLarge)
      end
    end
    local ratio = firstSmall / trials
    assert.is_true(math.abs(ratio - 0.5) < 0.05, "碰撞仲裁静态 ID 偏置过大: " .. tostring(ratio))
  end)
end)

describe("blade100 pvp blade-vs-blade clash, D2 conservation & slot gap (R-011, R-022~024)", function()
  local FakeHost = require("tests.support.fake_host")
  local CombatTestHelpers = require("tests.support.combat_test_helpers")
  local Runtime = require("server.app.api").Runtime

  it("D2 守恒扣减（1 耐久换 80 耐久剩 79）且同子步先碎的刀跳过后续碰撞", function()
    local arena = Arena.new()
    local pA = {
      userId = "pA",
      state = Config.PLAYER_STATE.ALIVE,
      invulnerableEnd = 0.0,
      health = 100,
      stats = { bladeCount = 1, bladeMaxDur = 80, bladeLength = 7.0, bodyRadius = 0.6, maxHealth = 100 },
      blades = { 1 },
      anchor = Geometry.create_anchor(0.0, 0.0, math.rad(90)),
      reforgeEnd = 0.0,
    }
    local pB = {
      userId = "pB",
      state = Config.PLAYER_STATE.ALIVE,
      invulnerableEnd = 0.0,
      health = 100,
      stats = { bladeCount = 1, bladeMaxDur = 80, bladeLength = 7.0, bodyRadius = 0.6, maxHealth = 100 },
      blades = { 80 },
      anchor = Geometry.create_anchor(0.0, math.pi, math.rad(90)),
      reforgeEnd = 0.0,
    }
    local pC = {
      userId = "pC",
      state = Config.PLAYER_STATE.ALIVE,
      invulnerableEnd = 0.0,
      health = 100,
      stats = { bladeCount = 1, bladeMaxDur = 80, bladeLength = 7.0, bodyRadius = 0.6, maxHealth = 100 },
      blades = { 80 },
      anchor = Geometry.create_anchor(0.0, math.pi, math.rad(90)),
      reforgeEnd = 0.0,
    }

    local now = 1.0
    local tPrev = now - Config.FIXED_DT
    pA.anchor = Geometry.create_anchor(tPrev, 0.0, math.rad(90))
    pB.anchor = Geometry.create_anchor(tPrev, math.pi * 0.5, math.rad(90))
    pC.anchor = Geometry.create_anchor(tPrev, math.pi * 1.5, math.rad(90))
    local snaps = {
      {
        player = pA, userId = "pA", x = 0.0, y = 4.0, z = 40.0,
        thetaPrev = 0.0,
        dTheta = pA.anchor.omegaRad * Config.FIXED_DT,
        rIn = 0.6, rOut = 7.6,
      },
      {
        player = pB, userId = "pB", x = 2.0, y = 4.0, z = 35.0,
        thetaPrev = math.pi * 0.5,
        dTheta = pB.anchor.omegaRad * Config.FIXED_DT,
        rIn = 0.6, rOut = 7.6,
      },
      {
        player = pC, userId = "pC", x = 6.0, y = 4.0, z = 45.0,
        thetaPrev = math.pi * 1.5,
        dTheta = pC.anchor.omegaRad * Config.FIXED_DT,
        rIn = 0.6, rOut = 7.6,
      },
    }

    local fx = {}
    local changed = arena:step_pvp(snaps, nil, 1, now, fx)
    assert.is_true(changed.pA)
    assert.are.equal(0, pA.blades[1])
    assert.are.equal(159, pB.blades[1] + pC.blades[1])
    assert.is_true((pB.blades[1] == 79 and pC.blades[1] == 80) or (pB.blades[1] == 80 and pC.blades[1] == 79))
  end)

  it("任一方处于出生保护时不拼刀；保护失效后拼刀按 D2 互扣、遵守 0.10s 冷却且碎刀保留物理缺口", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 42 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("p1", "Alice")
    rt:on_player_join("p2", "Bob")
    CombatTestHelpers.skip_tutorial(rt, "p1")
    CombatTestHelpers.skip_tutorial(rt, "p2")

    local char1 = host:get_character("p1")
    local char2 = host:get_character("p2")

    CombatTestHelpers.gm_upgrade(rt, "p1", "lv", 1)
    CombatTestHelpers.gm_upgrade(rt, "p1", "cnt", 1)
    CombatTestHelpers.gm_upgrade(rt, "p2", "cnt", 1)
    assert.are.equal(20, rt:get_player_snapshot("p1").stats.bladeMaxDur)

    host:set_player_position("p1", -100.0, 4.0, 0.0)
    host:set_player_position("p2", 100.0, 4.0, 0.0)
    host:tick_frames(rt, 120, 1 / 30)
    assert.is_true(char1.attrs.B_ProtectedEnd > host.ports.clock.now())
    assert.is_true(char2.attrs.B_ProtectedEnd > host.ports.clock.now())
    assert.are.equal(0.0, char1.attrs.B_InvulnerableEnd)
    assert.are.equal(0.0, char2.attrs.B_InvulnerableEnd)

    host:set_player_position("p1", 0.0, 4.0, 40.0)
    host:set_player_position("p2", 3.5, 4.0, 40.0)
    host:tick_frames(rt, 29, 1 / 30)
    assert.same({ 20, 20, 20 }, rt:get_player_snapshot("p1").blades)
    assert.same({ 10, 10, 10 }, rt:get_player_snapshot("p2").blades)

    host:set_player_position("p1", -100.0, 4.0, 40.0)
    host:set_player_position("p2", 100.0, 4.0, 40.0)
    host:tick_frames(rt, 31, 1 / 30)
    assert.are.equal(0.0, char1.attrs.B_ProtectedEnd)
    assert.are.equal(0.0, char2.attrs.B_ProtectedEnd)

    local ang0 = Geometry.base_angle(CombatTestHelpers.get_anchor(host, "p1"), host.ports.clock.now())
    local c0, s0 = math.cos(ang0), math.sin(ang0)
    local rx = 2.5 * c0 - (-1.6) * s0
    local rz = 2.5 * s0 + (-1.6) * c0

    host:set_player_position("p1", 0.0, 4.0, 40.0)
    host:set_player_position("p2", rx, 4.0, 40.0 + rz)
    host:tick_frames(rt, 1, 1 / 30)

    assert.same({ 10, 20, 20 }, rt:get_player_snapshot("p1").blades)
    assert.same({ 10, 0, 10 }, rt:get_player_snapshot("p2").blades)
    assert.are.equal(5, char2.attrs.B_Mask)
    assert.are.equal(3, char2.attrs.B_Count)

    local p2Anchor = CombatTestHelpers.get_anchor(host, "p2")
    local angle0 = Geometry.slot_angle(Geometry.base_angle(p2Anchor, host.ports.clock.now()), 0, 3)
    local angle2 = Geometry.slot_angle(Geometry.base_angle(p2Anchor, host.ports.clock.now()), 2, 3)
    assert.is_near(2 * math.pi / 3, Geometry.angle_diff(angle0, angle2), 1e-6)

    CombatTestHelpers.gm_upgrade(rt, "p2", "hp", 1)
    assert.same({ 10, 10, 10 }, rt:get_player_snapshot("p2").blades)

    host:tick_frames(rt, 2, 1 / 30)
    assert.same({ 10, 20, 20 }, rt:get_player_snapshot("p1").blades)
    assert.same({ 10, 10, 10 }, rt:get_player_snapshot("p2").blades)

    host:tick_frames(rt, 1, 1 / 30)
    assert.same({ 0, 20, 20 }, rt:get_player_snapshot("p1").blades)
    assert.same({ 10, 0, 10 }, rt:get_player_snapshot("p2").blades)
    assert.are.equal(6, char1.attrs.B_Mask)
  end)
end)

describe("blade100 pvp body damage, hit guard, no-damage on broken blade & mutual kill (R-023~029, R-030)", function()
  local FakeHost = require("tests.support.fake_host")
  local CombatTestHelpers = require("tests.support.combat_test_helpers")
  local Runtime = require("server.app.api").Runtime

  it("同帧阶段 2 碎裂的刀不再于阶段 3 伤害本体；完好刀伤人扣 bladeMaxDur 且不耗刀耐久", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 42 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("p1", "Alice")
    rt:on_player_join("p2", "Bob")
    CombatTestHelpers.skip_tutorial(rt, "p1")
    CombatTestHelpers.skip_tutorial(rt, "p2")

    CombatTestHelpers.gm_upgrade(rt, "p2", "lv", 1)

    host:set_player_position("p1", -100.0, 4.0, 0.0)
    host:set_player_position("p2", 100.0, 4.0, 0.0)
    host:tick_frames(rt, 180, 1 / 30)

    local function place_clash_body_pair()
      local ang = Geometry.base_angle(CombatTestHelpers.get_anchor(host, "p1"), host.ports.clock.now())
      local c, s = math.cos(ang), math.sin(ang)
      local rx = 3.0 * c - 0.15 * s
      local rz = 3.0 * s + 0.15 * c
      host:set_player_position("p1", 0.0, 4.0, 40.0)
      host:set_player_position("p2", rx, 4.0, 40.0 + rz)
    end

    place_clash_body_pair()
    host:tick_frames(rt, 1, 1 / 30)

    local p1Snap1 = rt:get_player_snapshot("p1")
    local p2Snap1 = rt:get_player_snapshot("p2")
    assert.are.equal(0, p1Snap1.blades[1])
    assert.are.equal(10, p2Snap1.blades[2])
    assert.are.equal(Config.BASE_MAX_HEALTH, p2Snap1.health)
    assert.are.equal(Config.BASE_MAX_HEALTH, host:get_character("p2").controller.health)

    CombatTestHelpers.gm_upgrade(rt, "p1", "lv", 2)
    assert.are.equal(30, rt:get_player_snapshot("p1").stats.bladeMaxDur)
    CombatTestHelpers.gm_upgrade(rt, "p2", "hp", 1)
    local p2HpBefore = rt:get_player_snapshot("p2").health

    host:set_player_position("p1", -100.0, 4.0, 40.0)
    host:set_player_position("p2", 100.0, 4.0, 40.0)
    host:tick_frames(rt, 119, 1 / 30)
    place_clash_body_pair()
    host:tick_frames(rt, 1, 1 / 30)

    local p1Snap2 = rt:get_player_snapshot("p1")
    local p2Snap2 = rt:get_player_snapshot("p2")
    assert.are.equal(10, p1Snap2.blades[1])
    assert.are.equal(0, p2Snap2.blades[2])
    assert.are.equal(p2HpBefore - 30, p2Snap2.health)
    assert.are.equal(p2HpBefore - 30, host:get_character("p2").controller.health)

    local sawBreakY, sawHitY = false, false
    local lastBatch = host:get_fx_batches()[#host:get_fx_batches()]
    for _, ev in ipairs(lastBatch or {}) do
      if ev.type == "blade_break" and ev.ownerId == "p2" then
        assert.is_number(ev.y)
        assert.is_near(4.0 + (Config.BLADE_HEIGHT_OFFSET or 0.0), ev.y, 1e-6)
        sawBreakY = true
      elseif ev.type == "player_hit" and ev.victimId == "p2" then
        assert.is_number(ev.y)
        assert.is_near(4.0, ev.y, 1e-6)
        sawHitY = true
      end
    end
    assert.is_true(sawBreakY)
    assert.is_true(sawHitY)
  end)

  it("Red Name real PvP uses the victim radius and shifts the attacker Blade Ring outward", function()
    local function run_body_hit(redAttacker, redVictim)
      local host = FakeHost.new({ start_time = 0.0, seed = 47 })
      local rt = Runtime.new(host.ports)
      rt:on_player_join("atk", "Attacker")
      rt:on_player_join("def", "Defender")
      CombatTestHelpers.skip_tutorial(rt, "atk")
      CombatTestHelpers.skip_tutorial(rt, "def")
      CombatTestHelpers.gm_reset_stats(rt, "atk")
      CombatTestHelpers.gm_reset_stats(rt, "def")

      if redAttacker then
        CombatTestHelpers.grant_kill_streak(host, rt, "atk", 5, { expireMultiKill = true })
      end
      if redVictim then
        CombatTestHelpers.grant_kill_streak(host, rt, "def", 5, { expireMultiKill = true })
      end

      CombatTestHelpers.reforge_to_single_blade(host, rt, "atk")
      CombatTestHelpers.gm_break_all_blades(rt, "def")

      local tMid = host.ports.clock.now() + Config.FIXED_DT * 0.5
      local ang = Geometry.base_angle(CombatTestHelpers.get_anchor(host, "atk"), tMid)
      host:set_player_position("atk", 0.0, 4.0, 40.0)
      local hitDist = Config.BODY_RADIUS + Config.BASE_BLADE_LENGTH + Config.BODY_RADIUS + 0.15
      host:set_player_position("def", hitDist * math.cos(ang), 4.0, 40.0 + hitDist * math.sin(ang))
      host:tick_frames(rt, 1, Config.FIXED_DT)
      return rt:get_player_snapshot("atk"), rt:get_player_snapshot("def")
    end

    local normalAtk, normalDef = run_body_hit(false, false)
    assert.are.equal(Config.BASE_MAX_HEALTH, normalDef.health)
    assert.are.equal(Config.BODY_RADIUS, normalAtk.stats.bodyRadius)

    local _, enlargedDef = run_body_hit(false, true)
    assert.are.equal(Config.BASE_MAX_HEALTH - 10, enlargedDef.health)
    assert.is_near(0.9, enlargedDef.stats.bodyRadius, 1e-9)

    local enlargedAtk, defAgainstEnlargedRing = run_body_hit(true, false)
    assert.are.equal(Config.BASE_MAX_HEALTH - 10, defAgainstEnlargedRing.health)
    assert.is_near(0.9, enlargedAtk.stats.bodyRadius, 1e-9)
    assert.are.equal(Config.BASE_BLADE_LENGTH, enlargedAtk.stats.bladeLength)
  end)

  it("满配内战（Lv.20，刀攻 210 / 22 把 / 2500 HP）22 个刀位碰撞无越界且满配刀伤击杀边界正确", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 43 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("atk", "MaxAtk")
    rt:on_player_join("def", "MaxDef")
    CombatTestHelpers.skip_tutorial(rt, "atk")
    CombatTestHelpers.skip_tutorial(rt, "def")

    for _, uid in ipairs({ "atk", "def" }) do
      CombatTestHelpers.gm_reset_stats(rt, uid)
      CombatTestHelpers.gm_max_all_stats(rt, uid)
    end

    local atkSnap0 = rt:get_player_snapshot("atk")
    local defSnap0 = rt:get_player_snapshot("def")
    local fullMask = (2 ^ Config.MAX_BLADE_COUNT) - 1
    assert.are.equal(Config.MAX_BLADE_COUNT, atkSnap0.stats.bladeCount)
    assert.are.equal(210, atkSnap0.stats.bladeMaxDur)
    assert.are.equal(Config.MAX_HEALTH_CAP, defSnap0.stats.maxHealth)
    assert.are.equal(fullMask, host:get_character("atk").attrs.B_Mask)

    host:set_player_position("atk", 0.0, 4.0, 40.0)
    host:set_player_position("def", 12.0, 4.0, 40.0)
    host:tick_frames(rt, 1, 1 / 30)
    local maskAtk = host:get_character("atk").attrs.B_Mask
    local maskDef = host:get_character("def").attrs.B_Mask
    assert.is_true(maskAtk >= 0 and maskAtk <= fullMask)
    assert.is_true(maskDef >= 0 and maskDef <= fullMask)

    CombatTestHelpers.gm_give_item(rt, "atk", Config.HELD_ITEM.POTION)
    assert.is_true(rt:on_intent("atk", { kind = Config.INTENT_KIND.USE_HELD_ITEM }).used)
    CombatTestHelpers.gm_give_item(rt, "def", Config.HELD_ITEM.POTION)
    assert.is_true(rt:on_intent("def", { kind = Config.INTENT_KIND.USE_HELD_ITEM }).used)
    CombatTestHelpers.gm_break_all_blades(rt, "def")

    local maxHp = atkSnap0.stats.maxHealth
    local hitDmg = atkSnap0.stats.bladeMaxDur
    local expectedHits = math.ceil(maxHp / hitDmg)
    for hitIdx = 1, expectedHits do
      if rt:get_player_snapshot("def").aliveBladeCount > 0 then
        CombatTestHelpers.gm_break_all_blades(rt, "def")
      end
      local ang = Geometry.base_angle(CombatTestHelpers.get_anchor(host, "atk"), host.ports.clock.now() + 1 / 60)
      host:set_player_position("atk", 0.0, 4.0, 40.0)
      host:set_player_position("def", 3.0 * math.cos(ang), 4.0, 40.0 + 3.0 * math.sin(ang))
      host:tick_frames(rt, 1, 1 / 30)
      local defSnap = rt:get_player_snapshot("def")
      assert.are.equal(math.max(0, Config.MAX_HEALTH_CAP - hitIdx * hitDmg), defSnap.health)
      if hitIdx < expectedHits then
        assert.are.equal(Config.PLAYER_STATE.ALIVE, defSnap.state)
        host:set_player_position("def", -150.0, 4.0, -150.0)
        host:tick_frames(rt, 8, 1 / 30)
      else
        assert.are.equal(Config.PLAYER_STATE.DEAD, defSnap.state)
        assert.are.equal(1, rt:get_player_snapshot("atk").killCount)
      end
    end
  end)

  it("0.25s 同攻击者受击保护与多攻击者独立伤害结算；无敌单向伤人且自身免伤", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 42 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("atk1", "A1")
    rt:on_player_join("atk2", "A2")
    rt:on_player_join("vic", "Victim")
    CombatTestHelpers.skip_tutorial(rt, "atk1")
    CombatTestHelpers.skip_tutorial(rt, "atk2")
    CombatTestHelpers.skip_tutorial(rt, "vic")

    local charVic = host:get_character("vic")

    host:set_player_position("atk1", -100.0, 4.0, 40.0)
    host:set_player_position("atk2", -120.0, 4.0, 40.0)
    host:set_player_position("vic", 100.0, 4.0, 40.0)
    host:tick_frames(rt, 180, 1 / 30)
    CombatTestHelpers.gm_break_all_blades(rt, "vic")
    local hp0 = Config.BASE_MAX_HEALTH

    local angA1 = Geometry.base_angle(CombatTestHelpers.get_anchor(host, "atk1"), host.ports.clock.now() + 1 / 60)
    host:set_player_position("atk1", -2.0 * math.cos(angA1), 4.0, 40.0 - 2.0 * math.sin(angA1))
    host:set_player_position("vic", 0.0, 4.0, 40.0)
    host:set_player_position("atk2", 100.0, 4.0, 40.0)
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(hp0 - 10, rt:get_player_snapshot("vic").health)
    assert.are.equal(hp0 - 10, charVic.controller.health)
    assert.same({ 10, 10 }, rt:get_player_snapshot("atk1").blades)

    local angA1Next = Geometry.base_angle(CombatTestHelpers.get_anchor(host, "atk1"), host.ports.clock.now() + 1 / 60)
    host:set_player_position("atk1", -2.0 * math.cos(angA1Next), 4.0, 40.0 - 2.0 * math.sin(angA1Next))
    host:tick_frames(rt, 2, 1 / 30)
    assert.are.equal(hp0 - 10, rt:get_player_snapshot("vic").health)

    host:set_player_position("atk1", -100.0, 4.0, 40.0)
    local ang = Geometry.base_angle(CombatTestHelpers.get_anchor(host, "atk2"), host.ports.clock.now() + 1 / 60)
    host:set_player_position("atk2", -2.0 * math.cos(ang), 4.0, 40.0 - 2.0 * math.sin(ang))
    host:set_player_position("vic", 0.0, 4.0, 40.0)
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(hp0 - 20, rt:get_player_snapshot("vic").health)

    host:set_player_position("atk2", 100.0, 4.0, 40.0)
    host:tick_frames(rt, 4, 1 / 30)
    local ang8 = Geometry.base_angle(CombatTestHelpers.get_anchor(host, "atk1"), host.ports.clock.now() + 1 / 60)
    host:set_player_position("atk1", -2.0 * math.cos(ang8), 4.0, 40.0 - 2.0 * math.sin(ang8))
    host:set_player_position("vic", 0.0, 4.0, 40.0)
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(hp0 - 30, rt:get_player_snapshot("vic").health)

    CombatTestHelpers.gm_apply_shield(rt, "atk1")
    host:set_player_position("atk1", -100.0, 4.0, 40.0)
    host:tick_frames(rt, 8, 1 / 30)
    if rt:get_player_snapshot("vic").aliveBladeCount > 0 then
      CombatTestHelpers.gm_break_all_blades(rt, "vic")
    end
    local angShield = Geometry.base_angle(CombatTestHelpers.get_anchor(host, "atk1"), host.ports.clock.now() + 1 / 60)
    host:set_player_position("atk1", -2.0 * math.cos(angShield), 4.0, 40.0 - 2.0 * math.sin(angShield))
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(hp0 - 40, rt:get_player_snapshot("vic").health)

    CombatTestHelpers.gm_apply_shield(rt, "vic")
    host:set_player_position("atk1", -100.0, 4.0, 40.0)
    host:tick_frames(rt, 8, 1 / 30)
    local angInvVsInv = Geometry.base_angle(CombatTestHelpers.get_anchor(host, "atk1"), host.ports.clock.now() + 1 / 60)
    host:set_player_position("atk1", -2.0 * math.cos(angInvVsInv), 4.0, 40.0 - 2.0 * math.sin(angInvVsInv))
    local angVicShield = Geometry.base_angle(CombatTestHelpers.get_anchor(host, "atk2"), host.ports.clock.now() + 1 / 60)
    host:set_player_position("atk2", -2.0 * math.cos(angVicShield), 4.0, 40.0 - 2.0 * math.sin(angVicShield))
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(hp0 - 40, rt:get_player_snapshot("vic").health)
  end)

  it("延迟扣血在双方同帧生命归零时判定为同归于尽，各自 killCount + 1 并进入 Dead 状态清理增益控制", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 42 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("p1", "Alice")
    CombatTestHelpers.skip_tutorial(rt, "p1")
    host:set_player_position("p1", -100.0, 4.0, 0.0)
    host:tick_frames(rt, math.floor(math.pi / (math.rad(Config.BASE_BLADE_SPEED_DEG) * Config.FIXED_DT) + 0.5), 1 / 30)

    rt:on_player_join("p2", "Bob")
    CombatTestHelpers.skip_tutorial(rt, "p2")
    host:set_player_position("p2", 100.0, 4.0, 0.0)
    host:tick_frames(rt, 180, 1 / 30)

    CombatTestHelpers.damage_player_to(host, rt, "p1", 10, { allowClash = true })
    CombatTestHelpers.damage_player_to(host, rt, "p2", 10, { allowClash = true })
    CombatTestHelpers.reforge_to_single_blade(host, rt, "p1")
    CombatTestHelpers.reforge_to_single_blade(host, rt, "p2")

    rt:on_player_join("caster", "Caster")
    CombatTestHelpers.skip_tutorial(rt, "caster")
    CombatTestHelpers.gm_reset_stats(rt, "caster")
    host:set_player_position("p1", -120.0, 4.0, -120.0)
    host:set_player_position("p2", 120.0, 4.0, 120.0)
    host:set_player_position("caster", -114.0, 4.0, -120.0)
    CombatTestHelpers.gm_give_item(rt, "caster", Config.HELD_ITEM.SNOWBALL)
    assert.is_true(rt:on_intent("caster", { kind = Config.INTENT_KIND.USE_HELD_ITEM }).used)
    host:set_player_position("caster", 114.0, 4.0, 120.0)
    CombatTestHelpers.gm_give_item(rt, "caster", Config.HELD_ITEM.FLASHBANG)
    assert.is_true(rt:on_intent("caster", { kind = Config.INTENT_KIND.USE_HELD_ITEM }).used)
    rt:on_player_leave("caster")
    assert.is_true(rt:get_player_snapshot("p1").isSlowed)
    assert.is_true(rt:get_player_snapshot("p2").isStunned)

    local tNow = host.ports.clock.now()
    local ang = Geometry.base_angle(CombatTestHelpers.get_anchor(host, "p1"), tNow)
    local dx, dz = math.cos(ang), math.sin(ang)
    local nx, nz = -dz, dx

    host:set_player_position("p1", 0.28 * nx, 4.0, 40.0 + 0.28 * nz)
    host:set_player_position("p2", 2.0 * dx - 0.28 * nx, 4.0, 40.0 + 2.0 * dz - 0.28 * nz)
    host:tick_frames(rt, 1, 1 / 30)

    local p1Dead = rt:get_player_snapshot("p1")
    local p2Dead = rt:get_player_snapshot("p2")
    assert.are.equal(0, p1Dead.health)
    assert.are.equal(0, p2Dead.health)
    assert.are.equal(1, p1Dead.killCount)
    assert.are.equal(1, p2Dead.killCount)
    assert.are.equal(Config.PLAYER_STATE.DEAD, p1Dead.state)
    assert.are.equal(Config.PLAYER_STATE.DEAD, p2Dead.state)

    local char1 = host:get_character("p1")
    local char2 = host:get_character("p2")
    assert.are.equal("Dead", char1.attrs.B_State)
    assert.are.equal("Dead", char2.attrs.B_State)
    assert.are.equal(0, char1.attrs.B_Mask)
    assert.are.equal(0, char2.attrs.B_Mask)
    assert.are.equal(0.0, char1.attrs.B_SlowEnd)
    assert.are.equal(0.0, char2.attrs.B_StunEnd)
    assert.is_false(char1.visible)
    assert.is_false(char2.visible)

    local lastBatch = host:get_fx_batches()[#host:get_fx_batches()]
    local killEvents = 0
    for _, ev in ipairs(lastBatch) do
      if ev.type == "player_kill" then
        killEvents = killEvents + 1
        assert.is_true(ev.isMutualKill)
      end
    end
    assert.are.equal(2, killEvents)
  end)
end)

describe("blade100 zero-blade reforge & cancellation (R-014)", function()
  local FakeHost = require("tests.support.fake_host")
  local CombatTestHelpers = require("tests.support.combat_test_helpers")
  local Runtime = require("server.app.api").Runtime

  it("全碎状态自动开启 2.0s 重铸，到期在 0 号刀位再生 1 把当前刀具等级满耐久刀", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 42 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("p1", "Alice")
    rt:on_player_join("p2", "Bob")
    CombatTestHelpers.skip_tutorial(rt, "p1")
    CombatTestHelpers.skip_tutorial(rt, "p2")
    local char1 = host:get_character("p1")

    CombatTestHelpers.gm_upgrade(rt, "p1", "lv", 1)
    CombatTestHelpers.gm_upgrade(rt, "p2", "lv", 2)

    host:set_player_position("p1", -100.0, 4.0, 40.0)
    host:set_player_position("p2", 100.0, 4.0, 40.0)
    host:tick_frames(rt, 180, 1 / 30)

    CombatTestHelpers.reforge_to_single_blade(host, rt, "p1")

    local ang = Geometry.base_angle(CombatTestHelpers.get_anchor(host, "p1"), host.ports.clock.now())
    host:set_player_position("p1", 0.0, 4.0, 40.0)
    host:set_player_position("p2", 3.2 * math.cos(ang), 4.0, 40.0 + 3.2 * math.sin(ang))
    host:tick_frames(rt, 1, 1 / 30)
    local reforgeStart = host.ports.clock.now()

    assert.are.equal(0, char1.attrs.B_Mask)
    assert.same({ 0, 0 }, rt:get_player_snapshot("p1").blades)
    assert.is_near(reforgeStart + Config.REFORGE_DURATION, char1.attrs.B_ReforgeEnd, 1e-6)

    host:set_player_position("p1", -100.0, 4.0, 40.0)
    host:tick_frames(rt, 59, 1 / 30)
    assert.are.equal(0, char1.attrs.B_Mask)
    assert.same({ 0, 0 }, rt:get_player_snapshot("p1").blades)

    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(1, char1.attrs.B_Mask)
    assert.same({ 20, 0 }, rt:get_player_snapshot("p1").blades)
    assert.are.equal(0.0, char1.attrs.B_ReforgeEnd)

    local lastBatch = host:get_fx_batches()[#host:get_fx_batches()]
    local sawReforge = false
    for _, ev in ipairs(lastBatch) do
      if ev.type == "blade_reforge" and ev.userId == "p1" then
        sawReforge = true
        assert.are.equal(0, ev.slot)
        assert.are.equal(20, ev.bladeMaxDur)
      end
    end
    assert.is_true(sawReforge)
  end)

  it("重铸期间若通过回刀升级取消，或玩家阵亡则立即取消且阵亡后不再再生", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 42 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("p1", "Alice")
    rt:on_player_join("p2", "Bob")
    CombatTestHelpers.skip_tutorial(rt, "p1")
    CombatTestHelpers.skip_tutorial(rt, "p2")
    local char1 = host:get_character("p1")

    host:set_player_position("p1", -100.0, 4.0, 0.0)
    host:set_player_position("p2", 100.0, 4.0, 0.0)
    host:tick_frames(rt, 180, 1 / 30)

    CombatTestHelpers.gm_upgrade(rt, "p2", "lv", 1)
    CombatTestHelpers.reforge_to_single_blade(host, rt, "p1")

    local ang = Geometry.base_angle(CombatTestHelpers.get_anchor(host, "p1"), host.ports.clock.now())
    host:set_player_position("p1", 0.0, 4.0, 40.0)
    host:set_player_position("p2", 3.2 * math.cos(ang), 4.0, 40.0 + 3.2 * math.sin(ang))
    host:tick_frames(rt, 1, 1 / 30)
    assert.is_true(char1.attrs.B_ReforgeEnd > host.ports.clock.now())

    host:set_player_position("p1", -100.0, 4.0, 40.0)
    host:tick_frames(rt, 30, 1 / 30)
    CombatTestHelpers.gm_upgrade(rt, "p1", "spd", 1)
    assert.are.equal(0.0, char1.attrs.B_ReforgeEnd)
    assert.are.equal(1, char1.attrs.B_Mask)
    assert.same({ 10, 0 }, rt:get_player_snapshot("p1").blades)

    CombatTestHelpers.damage_player_to(host, rt, "p1", 10, { allowClash = true })
    CombatTestHelpers.gm_break_all_blades(rt, "p1")
    assert.is_true(char1.attrs.B_ReforgeEnd > host.ports.clock.now())

    local angP2 = Geometry.base_angle(CombatTestHelpers.get_anchor(host, "p2"), host.ports.clock.now() + 1 / 60)
    host:set_player_position("p2", 4.2, 4.0, 40.0)
    host:set_player_position("p1", 4.2 + 2.0 * math.cos(angP2), 4.0, 40.0 + 2.0 * math.sin(angP2))
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(Config.PLAYER_STATE.DEAD, rt:get_player_snapshot("p1").state)
    assert.are.equal(0.0, char1.attrs.B_ReforgeEnd)

    host:tick_frames(rt, 105, 1 / 30)
    assert.are.equal(Config.PLAYER_STATE.DEAD, rt:get_player_snapshot("p1").state)
    assert.are.equal(0, char1.attrs.B_Mask)
  end)
end)

describe("blade100 loot drop, expiry, pickup & tie-break (R-029a)", function()
  local FakeHost = require("tests.support.fake_host")
  local CombatTestHelpers = require("tests.support.combat_test_helpers")
  local Runtime = require("server.app.api").Runtime

  local function count_map(tbl)
    local n = 0
    for _ in pairs(tbl) do
      n = n + 1
    end
    return n
  end

  it("安全区外阵亡产生的掉落物被钳制在 [-185, 185]^2 内，且无人拾取 25.0s 后自动消失", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 42 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("killer", "K")
    CombatTestHelpers.skip_tutorial(rt, "killer")
    host:set_player_position("killer", -100.0, 4.0, 0.0)
    host:tick_frames(rt, 60, 1 / 30)

    rt:on_player_join("vic", "V")
    CombatTestHelpers.skip_tutorial(rt, "vic")
    host:set_player_position("vic", 195.0, 4.0, -192.0)
    host:tick_frames(rt, 180, 1 / 30)

    CombatTestHelpers.gm_upgrade(rt, "vic", "lv", 1)
    CombatTestHelpers.damage_player_to(host, rt, "vic", 10, { allowClash = true })
    CombatTestHelpers.gm_break_all_blades(rt, "vic")

    local angK = Geometry.base_angle(CombatTestHelpers.get_anchor(host, "killer"), host.ports.clock.now() + 1 / 60)
    host:set_player_position("vic", 195.0, 4.0, -192.0)
    host:set_player_position("killer", 195.0 - 2.0 * math.cos(angK), 4.0, -192.0 - 2.0 * math.sin(angK))
    host:tick_frames(rt, 1, 1 / 30)

    assert.are.equal(Config.PLAYER_STATE.DEAD, rt:get_player_snapshot("vic").state)
    assert.are.equal(1, rt:get_player_snapshot("killer").killCount)

    local drops = host:get_world_drops()
    assert.are.equal(1, count_map(drops))
    local _, drop = next(drops)
    assert.is_true(Geometry.is_in_safe_zone(drop.x, drop.z))

    host:set_player_position("killer", -100.0, 4.0, 0.0)
    host:tick_frames(rt, 749, 1 / 30)
    assert.are.equal(1, count_map(host:get_world_drops()))
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(0, count_map(host:get_world_drops()))
  end)

  it("全碎玩家度过防瞬吸后本体圆触碰拾取掉落物取消重铸并恢复 1 把满耐久刀，刀锋不吸取且满上限转化 +100 HP", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 42 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("killer", "K")
    rt:on_player_join("vic", "V")
    rt:on_player_join("picker", "P")
    CombatTestHelpers.skip_tutorial(rt, "killer")
    CombatTestHelpers.skip_tutorial(rt, "vic")
    CombatTestHelpers.skip_tutorial(rt, "picker")
    host:set_player_position("killer", -100.0, 4.0, 0.0)
    host:set_player_position("vic", 100.0, 4.0, 0.0)
    host:set_player_position("picker", -120.0, 4.0, 0.0)
    host:tick_frames(rt, 240, 1 / 30)

    CombatTestHelpers.gm_upgrade(rt, "vic", "lv", 1)
    CombatTestHelpers.damage_player_to(host, rt, "vic", 10, { allowClash = true })
    CombatTestHelpers.gm_break_all_blades(rt, "vic")

    local angK1 = Geometry.base_angle(CombatTestHelpers.get_anchor(host, "killer"), host.ports.clock.now() + 1 / 60)
    host:set_player_position("vic", 50.0, 4.0, 0.0)
    host:set_player_position("killer", 50.0 - 2.0 * math.cos(angK1), 4.0, -2.0 * math.sin(angK1))
    host:set_player_position("picker", -120.0, 4.0, 0.0)
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(1, count_map(host:get_world_drops()))
    local _, drop1 = next(host:get_world_drops())

    CombatTestHelpers.gm_break_all_blades(rt, "picker")

    host:set_player_position("killer", -100.0, 4.0, 0.0)
    host:tick_frames(rt, 12, 1 / 30)
    host:set_player_position("picker", drop1.x + 1.7, drop1.y or 2.0, drop1.z)
    host:tick_frames(rt, 1, 1 / 30)

    local pickerSnap1 = rt:get_player_snapshot("picker")
    assert.are.equal(0, count_map(host:get_world_drops()))
    assert.are.equal(1, pickerSnap1.stats.bladeLevel)
    assert.same({ 20, 0 }, pickerSnap1.blades)
    assert.are.equal(0.0, pickerSnap1.reforgeEnd)
    assert.are.equal(1, host:get_character("picker").attrs.B_Mask)

    CombatTestHelpers.gm_upgrade(rt, "picker", "lv", Config.MAX_PERM_STEPS)
    CombatTestHelpers.damage_player_to(host, rt, "picker", 60, { allowClash = true })
    CombatTestHelpers.reforge_to_single_blade(host, rt, "picker")

    rt:on_player_join("vic2", "V2")
    CombatTestHelpers.skip_tutorial(rt, "vic2")
    CombatTestHelpers.gm_reset_stats(rt, "vic2")
    CombatTestHelpers.gm_upgrade(rt, "vic2", "lv", 1)
    CombatTestHelpers.damage_player_to(host, rt, "vic2", 10, { allowClash = true })
    CombatTestHelpers.gm_break_all_blades(rt, "vic2")
    local angK2 = Geometry.base_angle(CombatTestHelpers.get_anchor(host, "killer"), host.ports.clock.now() + 1 / 60)
    host:set_player_position("picker", -120.0, 4.0, 0.0)
    host:set_player_position("killer", -2.0 * math.cos(angK2), 4.0, 40.0 - 2.0 * math.sin(angK2))
    host:set_player_position("vic2", 0.0, 4.0, 40.0)
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(1, count_map(host:get_world_drops()))
    local _, drop2 = next(host:get_world_drops())

    host:set_player_position("killer", -100.0, 4.0, 0.0)
    host:tick_frames(rt, 12, 1 / 30)
    local angP = Geometry.base_angle(CombatTestHelpers.get_anchor(host, "picker"), host.ports.clock.now() + 1 / 60)
    host:set_player_position("picker", drop2.x - 2.3 * math.cos(angP), 4.0, drop2.z - 2.3 * math.sin(angP))
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(1, count_map(host:get_world_drops()))

    host:set_player_position("picker", drop2.x + 1.0, drop2.y or 2.0, drop2.z)
    host:tick_frames(rt, 1, 1 / 30)

    local pickerSnap2 = rt:get_player_snapshot("picker")
    assert.are.equal(0, count_map(host:get_world_drops()))
    assert.are.equal(60 + Config.OVERFLOW_FLAT_HEAL, pickerSnap2.health)
    assert.same({ 210, 210 }, pickerSnap2.blades)
  end)
end)

describe("blade100 client gap sync, combat FX feedback & loot drop rendering", function()
  local FakeHost = require("tests.support.fake_host")
  local CombatTestHelpers = require("tests.support.combat_test_helpers")
  local Runtime = require("server.app.api").Runtime
  local BladeRenderer = require("client.world_fx.api").BladeRenderer
  local HudController = require("client.hud.api").HudController

  it("客户端渲染器依据服务端同步 B_Mask 实时隐藏碎裂刀位并保持其余刀位角度缺口", function()
    local sHost = FakeHost.new({ start_time = 0.0, seed = 42 })
    local rt = Runtime.new(sHost.ports)
    rt:on_player_join("p1", "Alice")
    rt:on_player_join("p2", "Bob")
    CombatTestHelpers.skip_tutorial(rt, "p1")
    CombatTestHelpers.skip_tutorial(rt, "p2")
    CombatTestHelpers.gm_upgrade(rt, "p1", "lv", 1)
    CombatTestHelpers.gm_upgrade(rt, "p1", "cnt", 1)
    CombatTestHelpers.gm_upgrade(rt, "p2", "cnt", 1)
    sHost:set_player_position("p1", -100.0, 4.0, 0.0)
    sHost:set_player_position("p2", 100.0, 4.0, 0.0)
    sHost:tick_frames(rt, 180, 1 / 30)
    local ang0 = Geometry.base_angle(CombatTestHelpers.get_anchor(sHost, "p1"), sHost.ports.clock.now())
    local c0, s0 = math.cos(ang0), math.sin(ang0)
    sHost:set_player_position("p1", 0.0, 4.0, 40.0)
    sHost:set_player_position("p2", 2.5 * c0 - (-1.6) * s0, 4.0, 40.0 + 2.5 * s0 + (-1.6) * c0)
    sHost:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(5, sHost:get_character("p2").attrs.B_Mask)

    local MemoryWorldFxAdapter = require("tests.support.memory_world_fx_adapter")
    local now = sHost.ports.clock.now()
    local snapshots = {
      {
        userId = "p2",
        x = 4.0,
        y = 4.0,
        z = -2.5,
        attrs = sHost:get_character("p2").attrs,
      },
    }

    local cHost = MemoryWorldFxAdapter.new({
      start_time = now,
      local_pos = { x = 0.0, y = 4.0, z = 0.0 },
      snapshots = snapshots,
    })

    local renderer = BladeRenderer.new(cHost)
    renderer:on_frame()

    local visibleBlades = cHost:get_visible_blades()
    assert.are.equal(2, #visibleBlades)
    local bySlot = {}
    for _, spec in ipairs(visibleBlades) do
      bySlot[spec.slot] = spec
    end
    assert.is_not_nil(bySlot[0])
    assert.is_nil(bySlot[1])
    assert.is_not_nil(bySlot[2])
    assert.is_near(2 * math.pi / 3, Geometry.angle_diff(bySlot[0].theta, bySlot[2].theta), 1e-6)
  end)

  it("HudController 展示碎刀/重铸/受击/击杀与掉落物拾取反馈，并透传战斗 FX 事件", function()
    local HudTestHelpers = require("tests.support.hud_test_helpers")
    local tips = {}
    local fxLog = {}
    local hud = HudController.new({
      localUserId = "p1",
      on_fx_batch = HudTestHelpers.make_fx_tip_batch(tips, { fxSink = fxLog }),
    })

    hud:on_fx_message({
      events = {
        { type = "blade_clash", playerA = "p1", playerB = "p2", loss = 10 },
        { type = "blade_break", ownerId = "p1", remainingBlades = 0 },
        { type = "blade_reforge", userId = "p1", slot = 0, bladeMaxDur = 14 },
        { type = "player_hit", attackerId = "p2", victimId = "p1", damage = 14 },
        { type = "player_kill", killerId = "p1", victimId = "p2", isMutualKill = true },
        { type = "loot_drop_pickup", userId = "p1", dropId = "drop_1", rewardKind = "upgrade", rewardId = "blade_speed", overflow = false },
      },
    })

    assert.are.equal(6, #fxLog)
    assert.are.equal("player_hit", fxLog[4].type)
    assert.are.equal(14, fxLog[4].damage)
    assert.are.equal(4, #tips)
    assert.matches("自动恢复1把刀", tips[1].msg)
    assert.matches("重铸完成", tips[2].msg)
    assert.matches("同归于尽", tips[3].msg)
    assert.matches("转速", tips[4].msg)
  end)
end)

describe("blade100 Round 2B: 子步 1 碎刀剔除与槽位紧凑复用、宽相过滤与网格复用一致性", function()
  local function make_clash_player(uid, blades, maxDur)
    return {
      userId = uid,
      state = Config.PLAYER_STATE.ALIVE,
      invulnerableEnd = 0.0,
      health = 100,
      stats = {
        bladeCount = #blades,
        bladeMaxDur = maxDur or 50,
        bladeLength = 7.0,
        bodyRadius = 0.6,
        maxHealth = 100,
      },
      blades = blades,
      reforgeEnd = 0.0,
    }
  end

  local function make_snap(p, x, z, thetaPrev, dTheta, rOut)
    return {
      player = p,
      userId = p.userId,
      x = x,
      y = 4.0,
      z = z + 40.0,
      thetaPrev = thetaPrev,
      dTheta = dTheta,
      rIn = 0.6,
      rOut = rOut or 7.6,
    }
  end

  it("子步 1 前置槽位碎刀后不参与子步 2，紧凑完好刀位保留精确刀位号、冷却键与耐久守恒，且不跨 tick 泄漏", function()
    local arena = Arena.new()
    local now = 10.0

    local pA = make_clash_player("pA", { 1, 50 }, 50)
    local pB = make_clash_player("pB", { 40 }, 40)
    local pC = make_clash_player("pC", { 30 }, 30)
    local pD = make_clash_player("pD", { 20 }, 20)

    local snapA = make_snap(pA, 0.0, 0.0, math.rad(-1.5), math.rad(6.0), 7.6)
    local snapB = make_snap(pB, 3.0, -3.0, math.rad(88.5), math.rad(6.0), 7.6)
    local snapC = make_snap(pC, 6.0, 3.0, math.rad(267.0), math.rad(4.0), 2.55)
    local snapD = make_snap(pD, -6.0, -3.0, math.rad(87.0), math.rad(4.0), 2.55)

    local fx = {}
    local changed = arena:step_pvp({ snapA, snapB, snapC, snapD }, nil, 1, now, fx)

    assert.is_true(changed.pA)
    assert.is_true(changed.pB)
    assert.is_nil(changed.pC)
    assert.is_true(changed.pD)

    assert.are.equal(0, pA.blades[1])
    assert.are.equal(30, pA.blades[2])
    assert.are.equal(39, pB.blades[1])
    assert.are.equal(30, pC.blades[1])
    assert.are.equal(0, pD.blades[1])

    local totalDur = pA.blades[1] + pA.blades[2] + pB.blades[1] + pC.blades[1] + pD.blades[1]
    assert.are.equal(99, totalDur)

    local clashEvents = {}
    local breakEvents = {}
    for _, ev in ipairs(fx) do
      if ev.type == "blade_clash" then
        clashEvents[#clashEvents + 1] = ev
      elseif ev.type == "blade_break" then
        breakEvents[#breakEvents + 1] = ev
      end
    end
    assert.are.equal(2, #clashEvents)
    assert.are.equal(1, clashEvents[1].subStep)
    assert.are.equal(2, clashEvents[2].subStep)
    local sub2SlotA = (clashEvents[2].playerA == "pA") and clashEvents[2].slotA or clashEvents[2].slotB
    assert.are.equal(1, sub2SlotA)
    assert.are.equal(2, #breakEvents)

    pD.blades[1] = 20
    arena:step_pvp({ snapA, snapD }, nil, 2, now + 0.05, {})
    assert.are.equal(30, pA.blades[2])
    assert.are.equal(20, pD.blades[1])

    pA.blades[1] = 10
    arena:step_pvp({ snapA, snapC }, nil, 2, now + 0.05, {})
    assert.are.equal(0, pA.blades[1])
    assert.are.equal(20, pC.blades[1])

    arena:step_pvp({ snapA, snapD }, nil, 3, now + 0.15, {})
    assert.are.equal(10, pA.blades[2])
    assert.are.equal(0, pD.blades[1])
  end)

  it("Arena:step_pvp 宽相严格执行高度差过滤、保护过滤、SpatialGrid 复用与 snapCount 失配回退", function()
    local now = 10.0

    local function run_filter_case(gridMode)
      local arena = Arena.new()
      local p1 = make_clash_player("u1", { 20 }, 20)
      local p2 = make_clash_player("u2", { 20 }, 20)
      local p3 = make_clash_player("u3", { 20 }, 20)
      p3.protectedEnd = now + 2.0
      local p4 = make_clash_player("u4", { 20 }, 20)

      local s1 = make_snap(p1, -0.1, 0.0, 0.0, 0.05, 7.6)
      local s2 = make_snap(p2, 15.0, 0.0, math.pi, 0.05, 7.6)
      local s3 = make_snap(p3, 4.0, 3.0, 0.0, 0.1, 7.6)
      local s4 = make_snap(p4, 0.0, 0.0, 0.0, 0.1, 7.6)
      s4.y = 4.0 + Config.MAX_HEIGHT_DIFF + 1.0
      local snaps = { s1, s2, s3, s4 }

      local grid = nil
      if gridMode == "prebuilt" then
        grid = SpatialGrid.rebuild_snapshots(SpatialGrid.new(), snaps)
      elseif gridMode == "mismatch" then
        grid = SpatialGrid.rebuild_snapshots(SpatialGrid.new(), snaps)
        grid.snapCount = 0
      end

      local fx = {}
      local changed, damaged, deaths = arena:step_pvp(snaps, grid, 1, now, fx)
      for _, ev in ipairs(fx) do
        assert.is_true(Protocol.validate_fx_event(ev))
      end
      return {
        b1 = p1.blades[1],
        b2 = p2.blades[1],
        b3 = p3.blades[1],
        b4 = p4.blades[1],
        hp1 = p1.health,
        hp2 = p2.health,
        hp3 = p3.health,
        hp4 = p4.health,
        changed = changed,
        damaged = damaged,
        deathsN = #deaths,
        fxN = #fx,
      }
    end

    local resNil = run_filter_case("nil")
    local resGrid = run_filter_case("prebuilt")
    local resMismatch = run_filter_case("mismatch")

    assert.are.same(resNil, resGrid)
    assert.are.same(resNil, resMismatch)
    assert.are.equal(0, resGrid.b1)
    assert.are.equal(0, resGrid.b2)
    assert.are.equal(20, resGrid.b3)
    assert.are.equal(20, resGrid.b4)
    assert.are.equal(100, resGrid.hp3)
    assert.are.equal(100, resGrid.hp4)
    assert.is_true(resGrid.changed.u1)
    assert.is_true(resGrid.changed.u2)
    assert.is_nil(resGrid.changed.u3)
    assert.is_nil(resGrid.changed.u4)
  end)
end)

describe("blade100 2D Capsule clash, glancing collision, adaptive substeps & Contact Manifold", function()
  local FakeHost = require("tests.support.fake_host")
  local Runtime = require("server.app.api").Runtime

  local function make_p(uid, dur, rOut)
    local len = (rOut or 8.1) - Config.BODY_RADIUS
    return {
      userId = uid,
      state = Config.PLAYER_STATE.ALIVE,
      invulnerableEnd = 0.0,
      health = 100,
      stats = {
        bladeCount = 1,
        bladeMaxDur = dur or 20,
        bladeLength = len,
        bodyRadius = Config.BODY_RADIUS,
        maxHealth = 100,
      },
      blades = { dur or 20 },
      reforgeEnd = 0.0,
    }
  end

  it("外围极限距离 d ≈ rOutA + rOutB 刀尖旋转掠射在 2D Capsule 下零漏判，并严格遵守 Contact Offset 边界", function()
    local maxROut = Config.BODY_RADIUS + Config.MAX_BLADE_LENGTH
    local dTheta = math.rad(Config.MAX_BLADE_SPEED_DEG) * Config.FIXED_DT
    local off = Config.BLADE_CLASH_CONTACT_OFFSET

    for _, xB in ipairs({ 2 * maxROut, 2 * maxROut + off * 1.65 }) do
      for _, uTrue in ipairs({ 0.13, 0.37, 0.61, 0.89 }) do
        local arena = Arena.new()
        local pA = make_p("pA", 20, maxROut)
        local pB = make_p("pB", 20, maxROut)
        local sA = {
          userId = "pA", player = pA, x = 0.0, y = 4.0, z = 40.0,
          thetaPrev = -dTheta * uTrue, dTheta = dTheta,
          rIn = Config.BODY_RADIUS, rOut = maxROut,
        }
        local sB = {
          userId = "pB", player = pB, x = xB, y = 4.0, z = 40.0,
          thetaPrev = math.pi - dTheta * uTrue, dTheta = dTheta,
          rIn = Config.BODY_RADIUS, rOut = maxROut,
        }
        local fx = {}
        arena:step_pvp({ sA, sB }, nil, 1, 10.0, fx)
        assert.are.equal(0, pA.blades[1], "glancing clash missed at xB=" .. tostring(xB) .. " u=" .. tostring(uTrue))
        assert.are.equal(0, pB.blades[1])
        assert.are.equal("blade_clash", fx[1].type)
        assert.is_true(fx[1].toi >= 0.0 and fx[1].toi <= 1.0)
        assert.is_true(Protocol.validate_fx_event(fx[1]))
      end
    end

    do
      local arena = Arena.new()
      local pA = make_p("pA", 20, maxROut)
      local pB = make_p("pB", 20, maxROut)
      local sA = {
        userId = "pA", player = pA, x = 0.0, y = 4.0, z = 40.0,
        thetaPrev = -dTheta * 0.37, dTheta = dTheta,
        rIn = Config.BODY_RADIUS, rOut = maxROut, contactOffset = 0.0,
      }
      local sB = {
        userId = "pB", player = pB, x = 2 * maxROut + off * 1.65, y = 4.0, z = 40.0,
        thetaPrev = math.pi - dTheta * 0.37, dTheta = dTheta,
        rIn = Config.BODY_RADIUS, rOut = maxROut, contactOffset = 0.0,
      }
      local fx = {}
      arena:step_pvp({ sA, sB }, nil, 1, 10.0, fx)
      assert.are.equal(20, pA.blades[1])
      assert.are.equal(20, pB.blades[1])
      assert.are.equal(0, #fx)
    end

    do
      local arena = Arena.new()
      local pA = make_p("pA", 20, maxROut)
      local pB = make_p("pB", 20, maxROut)
      local sA = {
        userId = "pA", player = pA, x = 0.0, y = 4.0, z = 40.0,
        thetaPrev = -dTheta * 0.5, dTheta = dTheta,
        rIn = Config.BODY_RADIUS, rOut = maxROut,
      }
      local sB = {
        userId = "pB", player = pB, x = 2 * maxROut + off * 2.0 + 0.05, y = 4.0, z = 40.0,
        thetaPrev = math.pi - dTheta * 0.5, dTheta = dTheta,
        rIn = Config.BODY_RADIUS, rOut = maxROut,
      }
      local fx = {}
      arena:step_pvp({ sA, sB }, nil, 1, 10.0, fx)
      assert.are.equal(20, pA.blades[1])
      assert.are.equal(20, pB.blades[1])
      assert.are.equal(0, #fx)
    end
  end)

  it("跨格非对称刀长拼刀输出精确 TOI 与 Contact Manifold 交点（落在刀尖接触处而非玩家连线中点）", function()
    local rOutA = Config.BODY_RADIUS + Config.BASE_BLADE_LENGTH
    local rOutB = Config.BODY_RADIUS + Config.MAX_BLADE_LENGTH
    local tipGap = 0.05
    local tipReach = rOutA + rOutB
    local centerDistance = tipReach + tipGap
    local xB = 4 * Config.GRID_CELL_SIZE - Config.ARENA_HALF_EXTENT
    local xA = xB - centerDistance
    local dTheta = math.rad(180) * Config.FIXED_DT
    local alignedU = 0.72
    local capsuleReach = 2 * Config.BLADE_CLASH_CONTACT_OFFSET
    local contactAngle = math.acos(1 - (capsuleReach ^ 2 - tipGap ^ 2) / (2 * centerDistance * tipReach))
    local expectedToi = alignedU - contactAngle / dTheta

    local arena = Arena.new()
    local pA = make_p("pA", 20, rOutA)
    local pB = make_p("pB", 20, rOutB)
    local sA = {
      userId = "pA", player = pA, x = xA, y = 4.0, z = 40.0,
      thetaPrev = -dTheta * alignedU, dTheta = dTheta,
      rIn = Config.BODY_RADIUS, rOut = rOutA,
    }
    local sB = {
      userId = "pB", player = pB, x = xB, y = 4.0, z = 40.0,
      thetaPrev = math.pi - dTheta * alignedU, dTheta = dTheta,
      rIn = Config.BODY_RADIUS, rOut = rOutB,
    }
    local fx = {}
    local snapshots = { sA, sB }
    local grid = SpatialGrid.rebuild_snapshots(SpatialGrid.new(), snapshots, #snapshots)
    arena:step_pvp(snapshots, grid, 1, 10.0, fx)
    assert.are.equal(0, pA.blades[1])
    assert.are.equal(0, pB.blades[1])
    local clashEv = fx[1]
    assert.are.equal("blade_clash", clashEv.type)
    assert.is_near(xA + rOutA + tipGap * 0.5, clashEv.x, 0.20)
    assert.is_true(math.abs(clashEv.x - (xA + xB) * 0.5) > 1.5, "交点应位于刀尖接触处而非玩家中点")
    assert.is_near(4.0 + Config.BLADE_HEIGHT_OFFSET, clashEv.y, 1e-6)
    assert.is_near(40.0, clashEv.z, 0.30)
    assert.is_near(expectedToi, clashEv.toi, 0.01)
  end)

  it("Broad-Phase 扩展距离纳入胶囊半径与本 tick 位移且跨 25m 网格边界不漏对，同时自适应 Sub-stepping 按最大刀尖弧长动态扩步", function()
    local maxROut = Config.BODY_RADIUS + Config.MAX_BLADE_LENGTH
    local off = Config.BLADE_CLASH_CONTACT_OFFSET
    do
      local arena = Arena.new()
      local pA = make_p("pA", 20, maxROut)
      local pB = make_p("pB", 20, maxROut)
      local sA = {
        userId = "pA", player = pA, x = -0.1, y = 4.0, z = 40.0,
        prevX = 1.9, prevZ = 40.0, disp = 2.0,
        thetaPrev = 0.0, dTheta = math.rad(330) * Config.FIXED_DT,
        rIn = Config.BODY_RADIUS, rOut = maxROut, contactOffset = off,
      }
      local sB = {
        userId = "pB", player = pB, x = 29.2, y = 4.0, z = 40.0,
        prevX = 27.2, prevZ = 40.0, disp = 2.0,
        thetaPrev = math.pi, dTheta = math.rad(330) * Config.FIXED_DT,
        rIn = Config.BODY_RADIUS, rOut = maxROut, contactOffset = off,
      }
      local fxHit = {}
      local changed = arena:step_pvp({ sA, sB }, nil, 1, 10.0, fxHit)
      assert.is_true(changed.pA)
      assert.is_true(changed.pB)
      assert.are.equal(0, pA.blades[1])
      assert.are.equal(0, pB.blades[1])
    end

    do
      local arena = Arena.new()
      local pA = make_p("pA", 20, maxROut)
      local pFar = make_p("pFar", 20, maxROut)
      local sA = {
        userId = "pA", player = pA, x = -0.1, y = 4.0, z = 40.0,
        prevX = 1.9, prevZ = 40.0, disp = 2.0,
        thetaPrev = 0.0, dTheta = math.rad(330) * Config.FIXED_DT,
        rIn = Config.BODY_RADIUS, rOut = maxROut, contactOffset = off,
      }
      local sFar = {
        userId = "pFar", player = pFar, x = 29.6, y = 4.0, z = 40.0,
        prevX = 27.6, prevZ = 40.0, disp = 2.0,
        thetaPrev = math.pi, dTheta = math.rad(330) * Config.FIXED_DT,
        rIn = Config.BODY_RADIUS, rOut = maxROut, contactOffset = off,
      }
      local fxMiss = {}
      local changed = arena:step_pvp({ sA, sFar }, nil, 1, 10.0, fxMiss)
      assert.is_nil(changed)
      assert.are.equal(20, pA.blades[1])
      assert.are.equal(20, pFar.blades[1])
      assert.are.equal(0, #fxMiss)
    end

    do
      local arenaLow = Arena.new()
      local pA = make_p("pA", 20, 3.6)
      local pB = make_p("pB", 20, 3.6)
      local dThetaLow = math.rad(90) * Config.FIXED_DT
      local sA = {
        userId = "pA", player = pA, x = 0.0, y = 4.0, z = 40.0,
        thetaPrev = -dThetaLow * 0.9, dTheta = dThetaLow,
        rIn = Config.BODY_RADIUS, rOut = 3.6, contactOffset = 0.0,
      }
      local sB = {
        userId = "pB", player = pB, x = 6.0, y = 4.0, z = 40.0,
        thetaPrev = math.pi - dThetaLow * 0.9, dTheta = dThetaLow,
        rIn = Config.BODY_RADIUS, rOut = 3.6, contactOffset = 0.0,
      }
      local fxLow = {}
      arenaLow:step_pvp({ sA, sB }, nil, 1, 10.0, fxLow)
      assert.are.equal("blade_clash", fxLow[1].type)
      assert.are.equal(Config.CLASH_SUBSTEPS_MIN, fxLow[1].subStep)
    end

    do
      local arenaMid = Arena.new()
      local pA = make_p("pA", 20, maxROut)
      local pB = make_p("pB", 20, maxROut)
      local dThetaMid = math.rad(330) * Config.FIXED_DT
      local sA = {
        userId = "pA", player = pA, x = 0.0, y = 4.0, z = 40.0,
        thetaPrev = -dThetaMid * 0.92, dTheta = dThetaMid,
        rIn = Config.BODY_RADIUS, rOut = maxROut, contactOffset = 0.0,
      }
      local sB = {
        userId = "pB", player = pB, x = 18.0, y = 4.0, z = 40.0,
        thetaPrev = math.pi - dThetaMid * 0.92, dTheta = dThetaMid,
        rIn = Config.BODY_RADIUS, rOut = maxROut, contactOffset = 0.0,
      }
      local fxMid = {}
      arenaMid:step_pvp({ sA, sB }, nil, 1, 10.0, fxMid)
      assert.are.equal("blade_clash", fxMid[1].type)
      assert.is_true(fxMid[1].subStep > Config.CLASH_SUBSTEPS_MIN and fxMid[1].subStep < Config.CLASH_SUBSTEPS_MAX)
    end

    do
      local arenaHigh = Arena.new()
      local pA = make_p("pA", 20, maxROut)
      local pB = make_p("pB", 20, maxROut)
      local dThetaHigh = math.rad(900) * Config.FIXED_DT
      local sA = {
        userId = "pA", player = pA, x = 0.0, y = 4.0, z = 40.0,
        prevX = -2.0, prevZ = 40.0, disp = 2.0,
        thetaPrev = -dThetaHigh * 0.95, dTheta = dThetaHigh,
        rIn = Config.BODY_RADIUS, rOut = maxROut,
      }
      local sB = {
        userId = "pB", player = pB, x = 18.0, y = 4.0, z = 40.0,
        thetaPrev = math.pi - dThetaHigh * 0.95, dTheta = dThetaHigh,
        rIn = Config.BODY_RADIUS, rOut = maxROut,
      }
      local fxHigh = {}
      arenaHigh:step_pvp({ sA, sB }, nil, 1, 10.0, fxHigh)
      assert.are.equal("blade_clash", fxHigh[1].type)
      assert.are.equal(Config.CLASH_SUBSTEPS_MAX, fxHigh[1].subStep)
    end
  end)

  it("Runtime 移动态连续扫掠捕获 tick 中途外围掠射，超单 tick 位移上限瞬移退化为静止点不误判", function()
    local CombatTestHelpers = require("tests.support.combat_test_helpers")
    local host = FakeHost.new({ start_time = 0.0, seed = 901 })
    local rt = Runtime.new(host.ports)
    rt:on_player_join("p1", "RunnerA")
    CombatTestHelpers.skip_tutorial(rt, "p1")
    host:set_player_position("p1", -100.0, 4.0, 40.0)
    host:tick_frames(rt, math.floor(math.pi / (math.rad(Config.BASE_BLADE_SPEED_DEG) * Config.FIXED_DT) + 0.5), 1 / 30)
    rt:on_player_join("p2", "RunnerB")
    CombatTestHelpers.skip_tutorial(rt, "p2")
    host:set_player_position("p2", 100.0, 4.0, 40.0)
    host:tick_frames(rt, 180, 1 / 30)

    CombatTestHelpers.reforge_to_single_blade(host, rt, "p1")
    CombatTestHelpers.reforge_to_single_blade(host, rt, "p2")

    local p1Snap0 = rt:get_player_snapshot("p1")
    local rOut = p1Snap0.stats.bodyRadius + p1Snap0.stats.bladeLength
    local xDist = 2 * rOut + 0.08

    local tHitMid = host.ports.clock.now() + Config.FIXED_DT * 1.5
    local ang = Geometry.base_angle(CombatTestHelpers.get_anchor(host, "p1"), tHitMid)
    local dx, dz = math.cos(ang), math.sin(ang)
    local nx, nz = -dz, dx

    host:set_player_position("p1", -0.9 * nx, 4.0, 40.0 - 0.9 * nz)
    host:set_player_position("p2", xDist * dx + 0.9 * nx, 4.0, 40.0 + xDist * dz + 0.9 * nz)
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(10, rt:get_player_snapshot("p1").blades[1])
    assert.are.equal(10, rt:get_player_snapshot("p2").blades[1])

    host:set_player_position("p1", 0.9 * nx, 4.0, 40.0 + 0.9 * nz)
    host:set_player_position("p2", xDist * dx - 0.9 * nx, 4.0, 40.0 + xDist * dz - 0.9 * nz)
    host:tick_frames(rt, 1, 1 / 30)

    assert.are.equal(0, rt:get_player_snapshot("p1").blades[1])
    assert.are.equal(0, rt:get_player_snapshot("p2").blades[1])

    host:set_player_position("p1", 0.0, 4.0, 30.0)
    host:set_player_position("p2", 0.0, 4.0, 40.0)
    host:tick_frames(rt, 64, 1 / 30)
    assert.are.equal(10, rt:get_player_snapshot("p1").blades[1])
    assert.are.equal(10, rt:get_player_snapshot("p2").blades[1])

    host:set_player_position("p1", 0.0, 4.0, 50.0)
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(10, rt:get_player_snapshot("p1").blades[1])
    assert.are.equal(10, rt:get_player_snapshot("p2").blades[1])
  end)
end)

describe("blade100 进攻型无敌与保护 PvP 管线 (#102)", function()
  local Runtime = require("server.app.api").Runtime
  local FakeHost = require("tests.support.fake_host")
  local CombatTestHelpers = require("tests.support.combat_test_helpers")

  local function collect_fx_since(host, startBatchIdx, eventType)
    local out = {}
    local batches = host:get_fx_batches()
    for i = startBatchIdx + 1, #batches do
      for _, ev in ipairs(batches[i]) do
        if ev.type == eventType then
          out[#out + 1] = ev
        end
      end
    end
    return out
  end

  it("进攻型无敌 vs 普通：弱刀开盾单向免损拼碎强敌全刀触发重铸、单向砍伤击杀且保留拼刀事件 (#102)", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 1021 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("weak", "WeakShield")
    CombatTestHelpers.skip_tutorial(rt, "weak")
    host:set_player_position("weak", -100.0, 4.0, 40.0)
    host:tick_frames(rt, math.floor(math.pi / (math.rad(Config.BASE_BLADE_SPEED_DEG) * Config.FIXED_DT) + 0.5), 1 / 30)
    rt:on_player_join("strong", "StrongNormal")
    CombatTestHelpers.skip_tutorial(rt, "strong")
    CombatTestHelpers.gm_reset_stats(rt, "weak")
    CombatTestHelpers.gm_reset_stats(rt, "strong")

    CombatTestHelpers.gm_upgrade(rt, "strong", "lv", 2)
    CombatTestHelpers.reforge_to_single_blade(host, rt, "weak")
    CombatTestHelpers.reforge_to_single_blade(host, rt, "strong")
    CombatTestHelpers.gm_apply_shield(rt, "weak")

    local function clash_once()
      local batchMark = #host:get_fx_batches()
      local ang = Geometry.base_angle(CombatTestHelpers.get_anchor(host, "weak"), host.ports.clock.now() + 1 / 60)
      host:set_player_position("weak", 0.0, 4.0, 40.0)
      host:set_player_position("strong", 4.6 * math.cos(ang), 4.0, 40.0 + 4.6 * math.sin(ang))
      host:tick_frames(rt, 1, 1 / 30)
      local clashEvs = collect_fx_since(host, batchMark, "blade_clash")
      local breakEvs = collect_fx_since(host, batchMark, "blade_break")
      return clashEvs, breakEvs
    end

    local clash1, break1 = clash_once()
    assert.are.equal(1, #clash1)
    assert.are.equal(10, clash1[1].loss)
    assert.are.equal(0, #break1)
    assert.are.equal(10, rt:get_player_snapshot("weak").blades[1])
    assert.are.equal(20, rt:get_player_snapshot("strong").blades[1])

    host:set_player_position("strong", 80.0, 4.0, 40.0)
    host:tick_frames(rt, 4, 1 / 30)
    local clash2 = clash_once()
    assert.are.equal(1, #clash2)
    assert.are.equal(10, rt:get_player_snapshot("weak").blades[1])
    assert.are.equal(10, rt:get_player_snapshot("strong").blades[1])

    host:set_player_position("strong", 80.0, 4.0, 40.0)
    host:tick_frames(rt, 4, 1 / 30)
    local clash3, break3 = clash_once()
    assert.are.equal(1, #clash3)
    assert.are.equal(1, #break3)
    assert.are.equal("strong", break3[1].ownerId)
    assert.are.equal(10, rt:get_player_snapshot("weak").blades[1])
    local strongBroken = rt:get_player_snapshot("strong")
    assert.are.equal(0, strongBroken.blades[1])
    assert.is_true((strongBroken.reforgeEnd or 0.0) > host.ports.clock.now())

    CombatTestHelpers.park_other_players(host, rt, nil)
    host:tick_frames(rt, 60, 1 / 30)
    CombatTestHelpers.damage_player_to(host, rt, "strong", 10)
    local weakHpBefore = rt:get_player_snapshot("weak").health
    local angW = Geometry.base_angle(CombatTestHelpers.get_anchor(host, "weak"), host.ports.clock.now() + 1 / 60)
    host:set_player_position("weak", 0.0, 4.0, 40.0)
    host:set_player_position("strong", 2.0 * math.cos(angW), 4.0, 40.0 + 2.0 * math.sin(angW))
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(Config.PLAYER_STATE.DEAD, rt:get_player_snapshot("strong").state)
    local weakAfter = rt:get_player_snapshot("weak")
    assert.are.equal(weakHpBefore, weakAfter.health)
    assert.are.equal(1, weakAfter.killCount)
  end)

  it("无敌 vs 无敌、无敌 vs 保护、保护 vs 普通全部互不生效；无敌期间使用传送符叠加 0.2s 保护不打断伤人与拼刀 (#102)", function()
    local function run_contact_case(seed, setupFn)
      local host = FakeHost.new({ start_time = 0.0, seed = seed })
      local rt = Runtime.new(host.ports)
      rt:on_player_join("a", "Alpha")
      rt:on_player_join("b", "Beta")
      CombatTestHelpers.skip_tutorial(rt, "a")
      CombatTestHelpers.skip_tutorial(rt, "b")
      CombatTestHelpers.gm_upgrade(rt, "a", "lv", 1)
      CombatTestHelpers.gm_upgrade(rt, "b", "lv", 1)
      setupFn(host, rt)
      local ang = Geometry.base_angle(CombatTestHelpers.get_anchor(host, "a"), host.ports.clock.now() + 1 / 60)
      host:set_player_position("a", 0.0, 4.0, 40.0)
      host:set_player_position("b", 2.0 * math.cos(ang), 4.0, 40.0 + 2.0 * math.sin(ang))
      host:tick_frames(rt, 1, 1 / 30)
      host:set_player_position("b", 80.0, 4.0, 40.0)
      host:tick_frames(rt, 8, 1 / 30)
      return rt:get_player_snapshot("a"), rt:get_player_snapshot("b")
    end

    local a1, b1 = run_contact_case(1022, function(_, rt)
      CombatTestHelpers.gm_apply_shield(rt, "a")
      CombatTestHelpers.gm_apply_shield(rt, "b")
    end)
    assert.are.equal(Config.BASE_MAX_HEALTH, a1.health)
    assert.are.equal(Config.BASE_MAX_HEALTH, b1.health)
    assert.same({ 20, 20 }, a1.blades)
    assert.same({ 20, 20 }, b1.blades)

    local a2, b2 = run_contact_case(1023, function(_, rt)
      CombatTestHelpers.gm_apply_shield(rt, "a")
    end)
    assert.are.equal(Config.BASE_MAX_HEALTH, a2.health)
    assert.are.equal(Config.BASE_MAX_HEALTH, b2.health)
    assert.same({ 20, 20 }, a2.blades)
    assert.same({ 20, 20 }, b2.blades)

    local a3, b3 = run_contact_case(1024, function(_, rt)
      CombatTestHelpers.gm_reset_stats(rt, "b")
      CombatTestHelpers.gm_upgrade(rt, "b", "lv", 1)
    end)
    assert.are.equal(Config.BASE_MAX_HEALTH, a3.health)
    assert.are.equal(Config.BASE_MAX_HEALTH, b3.health)
    assert.same({ 20, 20 }, a3.blades)
    assert.same({ 20, 20 }, b3.blades)

    local host = FakeHost.new({ start_time = 0.0, seed = 1025 })
    local rt = Runtime.new(host.ports)
    rt:on_player_join("a", "Alpha")
    rt:on_player_join("b", "Beta")
    CombatTestHelpers.skip_tutorial(rt, "a")
    CombatTestHelpers.skip_tutorial(rt, "b")
    CombatTestHelpers.gm_reset_stats(rt, "a")
    CombatTestHelpers.gm_reset_stats(rt, "b")
    CombatTestHelpers.gm_apply_shield(rt, "a")
    CombatTestHelpers.gm_give_item(rt, "a", Config.HELD_ITEM.TELEPORT)

    local ang = Geometry.base_angle(CombatTestHelpers.get_anchor(host, "a"), host.ports.clock.now() + 1 / 60)
    local dx, dz = math.cos(ang), math.sin(ang)
    host:set_player_position("a", -10.0 * dx, 4.0, 40.0 - 10.0 * dz)
    host:set_player_position("b", 2.0 * dx, 4.0, 40.0 + 2.0 * dz)
    local tpRes = rt:on_intent("a", { kind = "UseHeldItem", dir = { x = dx, z = dz } })
    assert.is_true(tpRes.used)
    local aAfterTp = rt:get_player_snapshot("a")
    assert.is_true(aAfterTp.isProtected)
    assert.is_true(aAfterTp.isInvulnerable)

    host:tick_frames(rt, 1, 1 / 30)

    local aFinal = rt:get_player_snapshot("a")
    local bFinal = rt:get_player_snapshot("b")
    assert.are.equal(Config.BASE_MAX_HEALTH, aFinal.health)
    assert.are.equal(Config.BASE_MAX_HEALTH - 10, bFinal.health)
    assert.same({ 10, 10 }, aFinal.blades)
    assert.is_true(bFinal.blades[1] < 10 or bFinal.blades[2] < 10)
  end)
end)
