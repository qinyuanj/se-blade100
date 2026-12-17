local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
local Protocol = require("common.protocol.api").Protocol
local SpatialGrid = require("server.core.api").SpatialGrid
local Arena = require("server.combat_arena.api").Arena

describe("blade100 pvp combat core: SpatialGrid, tunnel-free substep & unbiased hash (R-022, R-023)", function()
  it("7x7 SpatialGrid 精确映射 [-100, 100]^2 并确保满配近邻不漏检（含增删/换桶/环形查询）", function()
    local cx0, cz0 = SpatialGrid.cell_coords(-100.0, -100.0)
    assert.are.equal(0, cx0)
    assert.are.equal(0, cz0)

    local cx1, cz1 = SpatialGrid.cell_coords(100.0, 100.0)
    assert.are.equal(6, cx1)
    assert.are.equal(6, cz1)

    local dynGrid = SpatialGrid.new()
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
    local near2, n2 = SpatialGrid.query_radius(dynGrid, 6.0, 5.0, 3.0)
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
  local Stats = require("common.kernel.api").Stats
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

    local p1 = rt:get_player("p1")
    local p2 = rt:get_player("p2")
    local char1 = host:get_character("p1")
    local char2 = host:get_character("p2")

    Stats.apply_upgrade(p1, Config.UPGRADE_TYPE.BLADE_LEVEL, host.ports.clock.now())
    Stats.apply_upgrade(p1, Config.UPGRADE_TYPE.BLADE_COUNT, host.ports.clock.now())
    Stats.apply_upgrade(p2, Config.UPGRADE_TYPE.BLADE_COUNT, host.ports.clock.now())
    rt:sync_player(p1, host.ports.clock.now())
    rt:sync_player(p2, host.ports.clock.now())
    assert.are.equal(20, p1.stats.bladeMaxDur)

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
    assert.same({ 20, 20, 20 }, p1.blades)
    assert.same({ 10, 10, 10 }, p2.blades)

    host:set_player_position("p1", -100.0, 4.0, 40.0)
    host:set_player_position("p2", 100.0, 4.0, 40.0)
    host:tick_frames(rt, 31, 1 / 30)
    assert.are.equal(0.0, char1.attrs.B_ProtectedEnd)
    assert.are.equal(0.0, char2.attrs.B_ProtectedEnd)

    p1.anchor = Geometry.create_anchor(host.ports.clock.now(), 0.0, p1.stats.bladeSpeedRad)
    p2.anchor = Geometry.create_anchor(host.ports.clock.now(), 0.0, p2.stats.bladeSpeedRad)
    rt:sync_player(p1, host.ports.clock.now())
    rt:sync_player(p2, host.ports.clock.now())

    host:set_player_position("p1", 0.0, 4.0, 40.0)
    host:set_player_position("p2", 2.5, 4.0, 38.4)
    host:tick_frames(rt, 1, 1 / 30)

    assert.same({ 10, 20, 20 }, p1.blades)
    assert.same({ 10, 0, 10 }, p2.blades)
    assert.are.equal(5, char2.attrs.B_Mask)
    assert.are.equal(3, char2.attrs.B_Count)

    local angle0 = Geometry.slot_angle(Geometry.base_angle(p2.anchor, host.ports.clock.now()), 0, 3)
    local angle2 = Geometry.slot_angle(Geometry.base_angle(p2.anchor, host.ports.clock.now()), 2, 3)
    assert.is_near(2 * math.pi / 3, Geometry.angle_diff(angle0, angle2), 1e-6)

    Stats.repair_one_blade(p2)
    rt:sync_player(p2, host.ports.clock.now())
    assert.same({ 10, 10, 10 }, p2.blades)

    host:tick_frames(rt, 2, 1 / 30)
    assert.same({ 10, 20, 20 }, p1.blades)
    assert.same({ 10, 10, 10 }, p2.blades)

    host:tick_frames(rt, 1, 1 / 30)
    assert.same({ 0, 20, 20 }, p1.blades)
    assert.same({ 10, 0, 10 }, p2.blades)
    assert.are.equal(6, char1.attrs.B_Mask)
  end)
end)

describe("blade100 pvp body damage, hit guard, no-damage on broken blade & mutual kill (R-023~029, R-030)", function()
  local FakeHost = require("tests.support.fake_host")
  local Stats = require("common.kernel.api").Stats
  local Runtime = require("server.app.api").Runtime

  it("同帧阶段 2 碎裂的刀不再于阶段 3 伤害本体；存活刀伤人扣 bladeMaxDur 且不耗刀耐", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 42 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("p1", "Alice")
    rt:on_player_join("p2", "Bob")
    local p1 = rt:get_player("p1")
    local p2 = rt:get_player("p2")

    Stats.apply_upgrade(p2, Config.UPGRADE_TYPE.BLADE_LEVEL, host.ports.clock.now())
    rt:sync_player(p2, host.ports.clock.now())

    host:set_player_position("p1", -100.0, 4.0, 0.0)
    host:set_player_position("p2", 100.0, 4.0, 0.0)
    host:tick_frames(rt, 180, 1 / 30)

    p1.anchor = Geometry.create_anchor(host.ports.clock.now(), 0.0, p1.stats.bladeSpeedRad)
    p2.anchor = Geometry.create_anchor(host.ports.clock.now(), 0.0, p2.stats.bladeSpeedRad)
    rt:sync_player(p1, host.ports.clock.now())
    rt:sync_player(p2, host.ports.clock.now())

    host:set_player_position("p1", 0.0, 4.0, 40.0)
    host:set_player_position("p2", 3.0, 4.0, 40.15)
    host:tick_frames(rt, 1, 1 / 30)

    assert.are.equal(0, p1.blades[1])
    assert.are.equal(10, p2.blades[2])
    assert.are.equal(Config.BASE_MAX_HEALTH, p2.health)
    assert.are.equal(Config.BASE_MAX_HEALTH, host:get_character("p2").controller.health)

    Stats.apply_upgrade(p1, Config.UPGRADE_TYPE.BLADE_LEVEL, host.ports.clock.now())
    Stats.apply_upgrade(p1, Config.UPGRADE_TYPE.BLADE_LEVEL, host.ports.clock.now())
    rt:sync_player(p1, host.ports.clock.now())
    assert.are.equal(30, p1.stats.bladeMaxDur)
    Stats.refill_blades(p2)
    rt:sync_player(p2, host.ports.clock.now())

    host:set_player_position("p1", -100.0, 4.0, 40.0)
    host:set_player_position("p2", 100.0, 4.0, 40.0)
    host:tick_frames(rt, 119, 1 / 30)
    p1.anchor = Geometry.create_anchor(host.ports.clock.now(), 0.0, p1.stats.bladeSpeedRad)
    p2.anchor = Geometry.create_anchor(host.ports.clock.now(), 0.0, p2.stats.bladeSpeedRad)
    rt:sync_player(p1, host.ports.clock.now())
    rt:sync_player(p2, host.ports.clock.now())
    host:set_player_position("p1", 0.0, 4.0, 40.0)
    host:set_player_position("p2", 3.0, 4.0, 40.15)
    host:tick_frames(rt, 1, 1 / 30)

    assert.are.equal(10, p1.blades[1])
    assert.are.equal(0, p2.blades[2])
    assert.are.equal(Config.BASE_MAX_HEALTH - 30, p2.health)
    assert.are.equal(Config.BASE_MAX_HEALTH - 30, host:get_character("p2").controller.health)
  end)

  it("Red Name real PvP uses the victim radius and shifts the attacker Blade Ring outward", function()
    local function run_body_hit(redAttacker, redVictim)
      local host = FakeHost.new({ start_time = 0.0, seed = 47 })
      local rt = Runtime.new(host.ports)
      rt:on_player_join("atk", "Attacker")
      rt:on_player_join("def", "Defender")
      local atk = rt:get_player("atk")
      local def = rt:get_player("def")
      atk.invulnerableEnd = 0.0
      atk.protectedEnd = 0.0
      def.invulnerableEnd = 0.0
      def.protectedEnd = 0.0
      atk.blades = { 10, 0 }
      def.blades = { 0, 0 }
      atk.anchor = Geometry.create_anchor(host.ports.clock.now(), 0.0, 0.0)

      for player, isRedName in pairs({ [atk] = redAttacker, [def] = redVictim }) do
        player.isRedName = isRedName
        player.stats = Stats.compute(player.permStats, player.runStats, false, isRedName)
        rt:sync_player(player, host.ports.clock.now())
      end
      host:set_player_position("atk", 0.0, 4.0, 40.0)
      host:set_player_position("def", 3.85, 4.0, 40.0)
      host:tick_frames(rt, 1, Config.FIXED_DT)
      return atk, def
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

  it("满配内战（Lv20=200攻 / 21刀 / 2400 HP）21 刀位碰撞无越界且 2400 HP 需 12 刀击杀", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 43 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("atk", "MaxAtk")
    rt:on_player_join("def", "MaxDef")
    local atk = rt:get_player("atk")
    local def = rt:get_player("def")

    for _, p in ipairs({ atk, def }) do
      for _ = 1, 19 do
        Stats.apply_upgrade(p, Config.UPGRADE_TYPE.BLADE_LEVEL, host.ports.clock.now())
        Stats.apply_upgrade(p, Config.UPGRADE_TYPE.BLADE_COUNT, host.ports.clock.now())
        Stats.apply_upgrade(p, Config.UPGRADE_TYPE.BLADE_SPEED, host.ports.clock.now())
        Stats.apply_upgrade(p, Config.UPGRADE_TYPE.BLADE_LENGTH, host.ports.clock.now())
        Stats.apply_upgrade(p, Config.UPGRADE_TYPE.MAX_HEALTH, host.ports.clock.now())
      end
      p.invulnerableEnd = 0.0
      p.protectedEnd = 0.0
      rt:sync_player(p, host.ports.clock.now())
    end

    local fullMask = (2 ^ Config.MAX_BLADE_COUNT) - 1
    assert.are.equal(Config.MAX_BLADE_COUNT, atk.stats.bladeCount)
    assert.are.equal(200, atk.stats.bladeMaxDur)
    assert.are.equal(Config.MAX_HEALTH_CAP, def.stats.maxHealth)
    assert.are.equal(fullMask, host:get_character("atk").attrs.B_Mask)

    host:set_player_position("atk", 0.0, 4.0, 40.0)
    host:set_player_position("def", 12.0, 4.0, 40.0)
    host:tick_frames(rt, 1, 1 / 30)
    local maskAtk = host:get_character("atk").attrs.B_Mask
    local maskDef = host:get_character("def").attrs.B_Mask
    assert.is_true(maskAtk >= 0 and maskAtk <= fullMask)
    assert.is_true(maskDef >= 0 and maskDef <= fullMask)

    Stats.refill_blades(atk)
    for i = 1, Config.MAX_BLADE_COUNT do
      def.blades[i] = 0
    end
    def.health = Config.MAX_HEALTH_CAP
    rt:sync_player(atk, host.ports.clock.now())
    rt:sync_player(def, host.ports.clock.now())

    for hitIdx = 1, 12 do
      local ang = Geometry.base_angle(atk.anchor, host.ports.clock.now() + 1 / 60)
      host:set_player_position("atk", 0.0, 4.0, 40.0)
      host:set_player_position("def", 3.0 * math.cos(ang), 4.0, 40.0 + 3.0 * math.sin(ang))
      host:tick_frames(rt, 1, 1 / 30)
      assert.are.equal(Config.MAX_HEALTH_CAP - hitIdx * 200, def.health)
      if hitIdx < 12 then
        assert.are.equal(Config.PLAYER_STATE.ALIVE, def.state)
        host:set_player_position("def", -150.0, 4.0, -150.0)
        host:tick_frames(rt, 8, 1 / 30)
      else
        assert.are.equal(Config.PLAYER_STATE.DEAD, def.state)
        assert.are.equal(1, atk.killCount)
      end
    end
  end)

  it("0.25s 同攻击者受击保护与多攻击者独立伤害结算；无敌单向伤人且自身免伤", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 42 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("atk1", "A1")
    rt:on_player_join("atk2", "A2")
    rt:on_player_join("vic", "Victim")

    local vic = rt:get_player("vic")
    local charVic = host:get_character("vic")

    host:set_player_position("atk1", -100.0, 4.0, 40.0)
    host:set_player_position("atk2", -120.0, 4.0, 40.0)
    host:set_player_position("vic", 100.0, 4.0, 40.0)
    host:tick_frames(rt, 180, 1 / 30)
    vic.blades = { 0, 0 }
    local hp0 = Config.BASE_MAX_HEALTH

    local angA1 = Geometry.base_angle(rt:get_player("atk1").anchor, host.ports.clock.now() + 1 / 60)
    host:set_player_position("atk1", -2.0 * math.cos(angA1), 4.0, 40.0 - 2.0 * math.sin(angA1))
    host:set_player_position("vic", 0.0, 4.0, 40.0)
    host:set_player_position("atk2", 100.0, 4.0, 40.0)
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(hp0 - 10, vic.health)
    assert.are.equal(hp0 - 10, charVic.controller.health)
    assert.same({ 10, 10 }, rt:get_player("atk1").blades)

    local angA1Next = Geometry.base_angle(rt:get_player("atk1").anchor, host.ports.clock.now() + 1 / 60)
    host:set_player_position("atk1", -2.0 * math.cos(angA1Next), 4.0, 40.0 - 2.0 * math.sin(angA1Next))
    host:tick_frames(rt, 2, 1 / 30)
    assert.are.equal(hp0 - 10, vic.health)

    host:set_player_position("atk1", -100.0, 4.0, 40.0)
    local ang = Geometry.base_angle(rt:get_player("atk2").anchor, host.ports.clock.now() + 1 / 60)
    host:set_player_position("atk2", -2.0 * math.cos(ang), 4.0, 40.0 - 2.0 * math.sin(ang))
    host:set_player_position("vic", 0.0, 4.0, 40.0)
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(hp0 - 20, vic.health)

    host:set_player_position("atk2", 100.0, 4.0, 40.0)
    host:tick_frames(rt, 4, 1 / 30)
    local ang8 = Geometry.base_angle(rt:get_player("atk1").anchor, host.ports.clock.now() + 1 / 60)
    host:set_player_position("atk1", -2.0 * math.cos(ang8), 4.0, 40.0 - 2.0 * math.sin(ang8))
    host:set_player_position("vic", 0.0, 4.0, 40.0)
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(hp0 - 30, vic.health)

    Stats.apply_invulnerable_state(rt:get_player("atk1"), Config.INVULNERABLE_SHIELD_DURATION, host.ports.clock.now())
    rt:sync_player(rt:get_player("atk1"), host.ports.clock.now())
    host:tick_frames(rt, 8, 1 / 30)
    local angShield = Geometry.base_angle(rt:get_player("atk1").anchor, host.ports.clock.now() + 1 / 60)
    host:set_player_position("atk1", -2.0 * math.cos(angShield), 4.0, 40.0 - 2.0 * math.sin(angShield))
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(hp0 - 40, vic.health)

    Stats.apply_invulnerable_state(vic, Config.INVULNERABLE_SHIELD_DURATION, host.ports.clock.now())
    rt:sync_player(vic, host.ports.clock.now())
    host:tick_frames(rt, 8, 1 / 30)
    local angInvVsInv = Geometry.base_angle(rt:get_player("atk1").anchor, host.ports.clock.now() + 1 / 60)
    host:set_player_position("atk1", -2.0 * math.cos(angInvVsInv), 4.0, 40.0 - 2.0 * math.sin(angInvVsInv))
    local angVicShield = Geometry.base_angle(rt:get_player("atk2").anchor, host.ports.clock.now() + 1 / 60)
    host:set_player_position("atk2", -2.0 * math.cos(angVicShield), 4.0, 40.0 - 2.0 * math.sin(angVicShield))
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(hp0 - 40, vic.health)
  end)

  it("延迟扣血在双方同帧生命归零时判定为双杀，各自 killCount + 1 并进入 Dead 状态清理增益控制", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 42 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("p1", "Alice")
    host:set_player_position("p1", -100.0, 4.0, 0.0)
    host:tick_frames(rt, 60, 1 / 30)

    rt:on_player_join("p2", "Bob")
    host:set_player_position("p2", 100.0, 4.0, 0.0)
    host:tick_frames(rt, 180, 1 / 30)

    local p1 = rt:get_player("p1")
    local p2 = rt:get_player("p2")
    p1.health = 10
    p2.health = 10
    p1.blades = { 10, 0 }
    p2.blades = { 10, 0 }
    p1.anchor = Geometry.create_anchor(host.ports.clock.now(), 0.0, p1.stats.bladeSpeedRad)
    p2.anchor = Geometry.create_anchor(host.ports.clock.now(), math.pi, p2.stats.bladeSpeedRad)
    p1.slowEnd = host.ports.clock.now() + 5.0
    p2.stunEnd = host.ports.clock.now() + 3.0
    rt:sync_player(p1, host.ports.clock.now())
    rt:sync_player(p2, host.ports.clock.now())

    host:set_player_position("p1", 0.0, 4.0, 40.25)
    host:set_player_position("p2", 2.0, 4.0, 39.75)
    host:tick_frames(rt, 1, 1 / 30)

    assert.are.equal(0, p1.health)
    assert.are.equal(0, p2.health)
    assert.are.equal(1, p1.killCount)
    assert.are.equal(1, p2.killCount)
    assert.are.equal(Config.PLAYER_STATE.DEAD, p1.state)
    assert.are.equal(Config.PLAYER_STATE.DEAD, p2.state)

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
  local Stats = require("common.kernel.api").Stats
  local Runtime = require("server.app.api").Runtime

  it("0 刀存活自动开启 2.0s 保底重铸，到期在 0 号槽再生 1 把当前等级满耐久刀", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 42 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("p1", "Alice")
    rt:on_player_join("p2", "Bob")
    local p1 = rt:get_player("p1")
    local p2 = rt:get_player("p2")
    local char1 = host:get_character("p1")

    Stats.apply_upgrade(p1, Config.UPGRADE_TYPE.BLADE_LEVEL, host.ports.clock.now())
    Stats.apply_upgrade(p2, Config.UPGRADE_TYPE.BLADE_LEVEL, host.ports.clock.now())
    Stats.apply_upgrade(p2, Config.UPGRADE_TYPE.BLADE_LEVEL, host.ports.clock.now())
    p1.blades = { 10, 0 }
    rt:sync_player(p1, host.ports.clock.now())
    rt:sync_player(p2, host.ports.clock.now())

    host:set_player_position("p1", -100.0, 4.0, 40.0)
    host:set_player_position("p2", 100.0, 4.0, 40.0)
    host:tick_frames(rt, 180, 1 / 30)

    p1.anchor = Geometry.create_anchor(host.ports.clock.now(), 0.0, p1.stats.bladeSpeedRad)
    p2.anchor = Geometry.create_anchor(host.ports.clock.now(), 0.0, p2.stats.bladeSpeedRad)
    rt:sync_player(p1, host.ports.clock.now())
    rt:sync_player(p2, host.ports.clock.now())

    host:set_player_position("p1", 0.0, 4.0, 40.0)
    host:set_player_position("p2", 3.2, 4.0, 40.0)
    host:tick_frames(rt, 1, 1 / 30)
    local reforgeStart = host.ports.clock.now()

    assert.are.equal(0, char1.attrs.B_Mask)
    assert.same({ 0, 0 }, p1.blades)
    assert.is_near(reforgeStart + Config.REFORGE_DURATION, char1.attrs.B_ReforgeEnd, 1e-6)

    host:set_player_position("p1", -100.0, 4.0, 40.0)
    host:tick_frames(rt, 59, 1 / 30)
    assert.are.equal(0, char1.attrs.B_Mask)
    assert.same({ 0, 0 }, p1.blades)

    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(1, char1.attrs.B_Mask)
    assert.same({ 20, 0 }, p1.blades)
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

  it("保底重铸期间若通过回刀升级取消，或玩家死亡则立即取消且死后不再再生", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 42 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("p1", "Alice")
    rt:on_player_join("p2", "Bob")
    local p1 = rt:get_player("p1")
    local p2 = rt:get_player("p2")
    local char1 = host:get_character("p1")

    host:set_player_position("p1", -100.0, 4.0, 0.0)
    host:set_player_position("p2", 100.0, 4.0, 0.0)
    host:tick_frames(rt, 180, 1 / 30)

    p1.blades = { 10, 0 }
    Stats.apply_upgrade(p2, Config.UPGRADE_TYPE.BLADE_LEVEL, host.ports.clock.now())
    p1.anchor = Geometry.create_anchor(host.ports.clock.now(), 0.0, p1.stats.bladeSpeedRad)
    p2.anchor = Geometry.create_anchor(host.ports.clock.now(), 0.0, p2.stats.bladeSpeedRad)
    rt:sync_player(p1, host.ports.clock.now())
    rt:sync_player(p2, host.ports.clock.now())
    host:set_player_position("p1", 0.0, 4.0, 40.0)
    host:set_player_position("p2", 3.2, 4.0, 40.0)
    host:tick_frames(rt, 1, 1 / 30)
    assert.is_true(char1.attrs.B_ReforgeEnd > host.ports.clock.now())

    host:set_player_position("p1", -100.0, 4.0, 40.0)
    host:tick_frames(rt, 30, 1 / 30)
    Stats.apply_upgrade(p1, Config.UPGRADE_TYPE.BLADE_SPEED, host.ports.clock.now())
    rt:sync_player(p1, host.ports.clock.now())
    assert.are.equal(0.0, char1.attrs.B_ReforgeEnd)
    assert.are.equal(1, char1.attrs.B_Mask)
    assert.same({ 10, 0 }, p1.blades)

    host:tick_frames(rt, 80, 1 / 30)
    p1.blades = { 10, 0 }
    p1.health = 10
    Stats.refill_blades(p2)
    p1.anchor = Geometry.create_anchor(host.ports.clock.now(), 0.0, p1.stats.bladeSpeedRad)
    p2.anchor = Geometry.create_anchor(host.ports.clock.now(), 0.0, p2.stats.bladeSpeedRad)
    rt:sync_player(p1, host.ports.clock.now())
    rt:sync_player(p2, host.ports.clock.now())

    host:set_player_position("p1", 0.0, 4.0, 40.0)
    host:set_player_position("p2", 4.2, 4.0, 40.0)
    host:tick_frames(rt, 1, 1 / 30)
    assert.is_true(char1.attrs.B_ReforgeEnd > host.ports.clock.now())

    local angP2 = Geometry.base_angle(p2.anchor, host.ports.clock.now() + 1 / 60)
    host:set_player_position("p1", 4.2 + 2.0 * math.cos(angP2), 4.0, 40.0 + 2.0 * math.sin(angP2))
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(Config.PLAYER_STATE.DEAD, p1.state)
    assert.are.equal(0.0, char1.attrs.B_ReforgeEnd)

    host:tick_frames(rt, 105, 1 / 30)
    assert.are.equal(Config.PLAYER_STATE.DEAD, p1.state)
    assert.are.equal(0, char1.attrs.B_Mask)
  end)
end)

describe("blade100 loot drop, expiry, pickup & tie-break (R-029a)", function()
  local FakeHost = require("tests.support.fake_host")
  local Stats = require("common.kernel.api").Stats
  local Runtime = require("server.app.api").Runtime

  local function count_map(tbl)
    local n = 0
    for _ in pairs(tbl) do
      n = n + 1
    end
    return n
  end

  it("安全区外死亡掉落灵魂强化球被钳制在 [-185, 185]^2 内，且无人拾取 25.0s 后自动消失", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 42 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("killer", "K")
    host:set_player_position("killer", -100.0, 4.0, 0.0)
    host:tick_frames(rt, 60, 1 / 30)

    rt:on_player_join("vic", "V")
    host:set_player_position("vic", 195.0, 4.0, -192.0)
    host:tick_frames(rt, 180, 1 / 30)

    local killer = rt:get_player("killer")
    local vic = rt:get_player("vic")
    vic.runStats.lv = 1
    vic.health = 10
    vic.blades = { 0, 0 }
    killer.anchor = Geometry.create_anchor(host.ports.clock.now(), 0.0, killer.stats.bladeSpeedRad)
    rt:sync_player(killer, host.ports.clock.now())
    host:set_player_position("killer", 193.0, 4.0, -192.0)
    host:set_player_position("vic", 195.0, 4.0, -192.0)
    host:tick_frames(rt, 1, 1 / 30)

    assert.are.equal(Config.PLAYER_STATE.DEAD, vic.state)
    assert.are.equal(1, rt:get_player("killer").killCount)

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

  it("0 刀玩家度过防瞬吸后本体圆触碰拾取掉落物取消重铸并恢复 1 把满耐久刀，刀锋不吸取且满上限转化 +100 HP", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 42 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("killer", "K")
    rt:on_player_join("vic", "V")
    rt:on_player_join("picker", "P")
    host:set_player_position("killer", -100.0, 4.0, 0.0)
    host:set_player_position("vic", 100.0, 4.0, 0.0)
    host:set_player_position("picker", -120.0, 4.0, 0.0)
    host:tick_frames(rt, 240, 1 / 30)

    local killer = rt:get_player("killer")
    local vic = rt:get_player("vic")
    vic.runStats.lv = 1
    vic.health = 10
    vic.blades = { 0, 0 }
    killer.anchor = Geometry.create_anchor(host.ports.clock.now(), 0.0, killer.stats.bladeSpeedRad)
    rt:sync_player(killer, host.ports.clock.now())
    host:set_player_position("killer", 48.0, 4.0, 0.0)
    host:set_player_position("vic", 50.0, 4.0, 0.0)
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(1, count_map(host:get_world_drops()))
    local _, drop1 = next(host:get_world_drops())

    local picker = rt:get_player("picker")
    picker.blades = { 0, 0 }
    picker.reforgeEnd = host.ports.clock.now() + 2.5
    rt:sync_player(picker, host.ports.clock.now())

    host:set_player_position("killer", -100.0, 4.0, 0.0)
    host:tick_frames(rt, 12, 1 / 30)
    host:set_player_position("picker", drop1.x + 1.7, drop1.y or 2.0, drop1.z)
    host:tick_frames(rt, 1, 1 / 30)

    assert.are.equal(0, count_map(host:get_world_drops()))
    assert.are.equal(2, picker.stats.bladeLevel)
    assert.same({ 20, 0 }, picker.blades)
    assert.are.equal(0.0, picker.reforgeEnd)
    assert.are.equal(1, host:get_character("picker").attrs.B_Mask)

    for _ = 1, 18 do
      Stats.apply_upgrade(picker, Config.UPGRADE_TYPE.BLADE_LEVEL, host.ports.clock.now())
    end
    picker.health = 60
    picker.blades[2] = 0
    rt:sync_player(picker, host.ports.clock.now())

    rt:on_player_join("vic2", "V2")
    local v2 = rt:get_player("vic2")
    v2.invulnerableEnd = 0.0
    v2.protectedEnd = 0.0
    v2.runStats.lv = 1
    v2.health = 10
    v2.blades = { 0, 0 }
    local angK = Geometry.base_angle(rt:get_player("killer").anchor, host.ports.clock.now() + 1 / 60)
    host:set_player_position("killer", -2.0 * math.cos(angK), 4.0, 40.0 - 2.0 * math.sin(angK))
    host:set_player_position("vic2", 0.0, 4.0, 40.0)
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(1, count_map(host:get_world_drops()))
    local _, drop2 = next(host:get_world_drops())

    host:set_player_position("killer", -100.0, 4.0, 0.0)
    host:tick_frames(rt, 12, 1 / 30)
    local angP = Geometry.base_angle(picker.anchor, host.ports.clock.now() + 1 / 60)
    host:set_player_position("picker", drop2.x - 2.3 * math.cos(angP), 4.0, drop2.z - 2.3 * math.sin(angP))
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(1, count_map(host:get_world_drops()))

    host:set_player_position("picker", drop2.x + 1.0, drop2.y or 2.0, drop2.z)
    host:tick_frames(rt, 1, 1 / 30)

    assert.are.equal(0, count_map(host:get_world_drops()))
    assert.are.equal(60 + Config.OVERFLOW_FLAT_HEAL, picker.health)
    assert.same({ 200, 200 }, picker.blades)
  end)
end)

describe("blade100 client gap sync, combat FX feedback & loot drop rendering", function()
  local FakeHost = require("tests.support.fake_host")
  local Protocol = require("common.protocol.api").Protocol
  local Stats = require("common.kernel.api").Stats
  local Runtime = require("server.app.api").Runtime
  local BladeRenderer = require("client.world_fx.api").BladeRenderer
  local HudController = require("client.hud.api").HudController

  it("客户端渲染器依据服务端同步 B_Mask 实时隐藏碎裂刀槽并保持其余槽位角度缺口", function()
    local sHost = FakeHost.new({ start_time = 0.0, seed = 42 })
    local rt = Runtime.new(sHost.ports)
    rt:on_player_join("p1", "Alice")
    rt:on_player_join("p2", "Bob")
    local p1 = rt:get_player("p1")
    local p2 = rt:get_player("p2")
    Stats.apply_upgrade(p1, Config.UPGRADE_TYPE.BLADE_LEVEL, sHost.ports.clock.now())
    Stats.apply_upgrade(p1, Config.UPGRADE_TYPE.BLADE_COUNT, sHost.ports.clock.now())
    Stats.apply_upgrade(p2, Config.UPGRADE_TYPE.BLADE_COUNT, sHost.ports.clock.now())
    rt:sync_player(p1, sHost.ports.clock.now())
    rt:sync_player(p2, sHost.ports.clock.now())
    sHost:set_player_position("p1", -100.0, 4.0, 0.0)
    sHost:set_player_position("p2", 100.0, 4.0, 0.0)
    sHost:tick_frames(rt, 180, 1 / 30)
    p1.anchor = Geometry.create_anchor(sHost.ports.clock.now(), 0.0, p1.stats.bladeSpeedRad)
    p2.anchor = Geometry.create_anchor(sHost.ports.clock.now(), 0.0, p2.stats.bladeSpeedRad)
    rt:sync_player(p1, sHost.ports.clock.now())
    rt:sync_player(p2, sHost.ports.clock.now())
    sHost:set_player_position("p1", 0.0, 4.0, 40.0)
    sHost:set_player_position("p2", 2.5, 4.0, 38.4)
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

  it("HudController 展示碎刀/重铸/受击/击杀与灵魂球拾取反馈，并透传战斗 FX 事件", function()
    local HudTestHelpers = require("tests.support.hud_test_helpers")
    local tips = {}
    local onFxLog = {}
    local fxLog = {}
    local hud = HudController.new({
      localUserId = "p1",
      on_fx = HudTestHelpers.make_fx_tip_collector(tips, { fxSink = onFxLog }),
      on_combat_fx = function(ev)
        fxLog[#fxLog + 1] = ev
      end,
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

    assert.are.equal(6, #onFxLog)
    assert.are.equal(6, #fxLog)
    assert.are.equal("player_hit", onFxLog[4].type)
    assert.are.equal(14, onFxLog[4].damage)
    assert.are.equal("player_hit", fxLog[4].type)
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

  it("子步 1 前置槽位碎刀后不参与子步 2，紧凑存活槽位保留精确槽位号、冷却键与耐久守恒，且不跨 tick 泄漏", function()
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

  it("非对称刀长拼刀输出精确 TOI 与 Contact Manifold 交点（落在刀尖接触处而非玩家连线中点）", function()
    local rOutA = Config.BODY_RADIUS + Config.BASE_BLADE_LENGTH
    local rOutB = Config.BODY_RADIUS + Config.MAX_BLADE_LENGTH
    local xB = rOutA + rOutB + 0.05
    local dTheta = math.rad(180) * Config.FIXED_DT
    local uTrue = 0.72

    local arena = Arena.new()
    local pA = make_p("pA", 20, rOutA)
    local pB = make_p("pB", 20, rOutB)
    local sA = {
      userId = "pA", player = pA, x = 0.0, y = 4.0, z = 40.0,
      thetaPrev = -dTheta * uTrue, dTheta = dTheta,
      rIn = Config.BODY_RADIUS, rOut = rOutA,
    }
    local sB = {
      userId = "pB", player = pB, x = xB, y = 4.0, z = 40.0,
      thetaPrev = math.pi - dTheta * uTrue, dTheta = dTheta,
      rIn = Config.BODY_RADIUS, rOut = rOutB,
    }
    local fx = {}
    arena:step_pvp({ sA, sB }, nil, 1, 10.0, fx)
    assert.are.equal(0, pA.blades[1])
    assert.are.equal(0, pB.blades[1])
    local clashEv = fx[1]
    assert.are.equal("blade_clash", clashEv.type)
    assert.is_near(rOutA + 0.025, clashEv.x, 0.20)
    assert.is_true(math.abs(clashEv.x - xB * 0.5) > 1.5, "交点应位于刀尖接触处而非玩家中点")
    assert.is_near(4.0 + Config.BLADE_HEIGHT_OFFSET, clashEv.y, 1e-6)
    assert.is_near(40.0, clashEv.z, 0.30)
    assert.is_true(clashEv.toi > 0.35 and clashEv.toi <= uTrue + 0.05)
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
    local host = FakeHost.new({ start_time = 0.0, seed = 901 })
    local rt = Runtime.new(host.ports)
    rt:on_player_join("p1", "RunnerA")
    rt:on_player_join("p2", "RunnerB")

    local p1 = rt:get_player("p1")
    local p2 = rt:get_player("p2")

    host:set_player_position("p1", -100.0, 4.0, 40.0)
    host:set_player_position("p2", 100.0, 4.0, 40.0)
    host:tick_frames(rt, 180, 1 / 30)

    p1.blades = { 10, 0, 0 }
    p2.blades = { 10, 0, 0 }
    local rOut = p1.stats.bodyRadius + p1.stats.bladeLength
    local xDist = 2 * rOut + 0.08
    local now0 = host.ports.clock.now()
    local dTheta = p1.stats.bladeSpeedRad * Config.FIXED_DT
    p1.anchor = Geometry.create_anchor(now0, -dTheta * 0.5, p1.stats.bladeSpeedRad)
    p2.anchor = Geometry.create_anchor(now0, math.pi - dTheta * 0.5, p2.stats.bladeSpeedRad)
    rt:sync_player(p1, now0)
    rt:sync_player(p2, now0)

    host:set_player_position("p1", 0.0, 4.0, 39.1)
    host:set_player_position("p2", xDist, 4.0, 40.9)
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(10, p1.blades[1])
    assert.are.equal(10, p2.blades[1])

    local now1 = host.ports.clock.now()
    p1.anchor = Geometry.create_anchor(now1, -dTheta * 0.5, p1.stats.bladeSpeedRad)
    p2.anchor = Geometry.create_anchor(now1, math.pi - dTheta * 0.5, p2.stats.bladeSpeedRad)
    rt:sync_player(p1, now1)
    rt:sync_player(p2, now1)
    host:set_player_position("p1", 0.0, 4.0, 40.9)
    host:set_player_position("p2", xDist, 4.0, 39.1)
    host:tick_frames(rt, 1, 1 / 30)

    assert.are.equal(0, p1.blades[1])
    assert.are.equal(0, p2.blades[1])

    p1.blades = { 10, 0, 0 }
    p2.blades = { 10, 0, 0 }
    host:set_player_position("p1", 0.0, 4.0, 30.0)
    host:set_player_position("p2", 0.0, 4.0, 40.0)
    host:tick_frames(rt, 4, 1 / 30)
    assert.are.equal(10, p1.blades[1])
    assert.are.equal(10, p2.blades[1])

    host:set_player_position("p1", 0.0, 4.0, 50.0)
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(10, p1.blades[1])
    assert.are.equal(10, p2.blades[1])
  end)
end)

describe("blade100 进攻型无敌与保护 PvP 管线 (#102)", function()
  local Config = require("common.kernel.api").Config
  local Geometry = require("common.kernel.api").Geometry
  local Stats = require("common.kernel.api").Stats
  local Runtime = require("server.app.api").Runtime
  local FakeHost = require("tests.support.fake_host")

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
    rt:on_player_join("strong", "StrongNormal")

    local pWeak = rt:get_player("weak")
    local pStrong = rt:get_player("strong")
    pWeak.invulnerableEnd = 0.0
    pWeak.protectedEnd = 0.0
    pStrong.invulnerableEnd = 0.0
    pStrong.protectedEnd = 0.0

    Stats.apply_upgrade(pStrong, Config.UPGRADE_TYPE.BLADE_LEVEL, host.ports.clock.now())
    Stats.apply_upgrade(pStrong, Config.UPGRADE_TYPE.BLADE_LEVEL, host.ports.clock.now())
    pStrong.blades = { 30, 0 }
    pWeak.blades = { 10, 0 }
    Stats.apply_invulnerable_state(pWeak, Config.INVULNERABLE_SHIELD_DURATION, host.ports.clock.now())
    rt:sync_player(pWeak, host.ports.clock.now())
    rt:sync_player(pStrong, host.ports.clock.now())

    local function clash_once()
      local batchMark = #host:get_fx_batches()
      local t0 = host.ports.clock.now()
      pWeak.anchor = Geometry.create_anchor(t0, 0.0, pWeak.stats.bladeSpeedRad)
      pStrong.anchor = Geometry.create_anchor(t0, math.pi, pStrong.stats.bladeSpeedRad)
      rt:sync_player(pWeak, t0)
      rt:sync_player(pStrong, t0)
      host:set_player_position("weak", 0.0, 4.0, 40.0)
      host:set_player_position("strong", 4.6, 4.0, 40.0)
      host:tick_frames(rt, 1, 1 / 30)
      local clashEvs = collect_fx_since(host, batchMark, "blade_clash")
      local breakEvs = collect_fx_since(host, batchMark, "blade_break")
      return clashEvs, breakEvs
    end

    local clash1, break1 = clash_once()
    assert.are.equal(1, #clash1)
    assert.are.equal(10, clash1[1].loss)
    assert.are.equal(0, #break1)
    assert.are.equal(10, pWeak.blades[1])
    assert.are.equal(20, pStrong.blades[1])

    host:set_player_position("strong", 80.0, 4.0, 40.0)
    host:tick_frames(rt, 4, 1 / 30)
    local clash2 = clash_once()
    assert.are.equal(1, #clash2)
    assert.are.equal(10, pWeak.blades[1])
    assert.are.equal(10, pStrong.blades[1])

    host:set_player_position("strong", 80.0, 4.0, 40.0)
    host:tick_frames(rt, 4, 1 / 30)
    local clash3, break3 = clash_once()
    assert.are.equal(1, #clash3)
    assert.are.equal(1, #break3)
    assert.are.equal("strong", break3[1].ownerId)
    assert.are.equal(10, pWeak.blades[1])
    assert.are.equal(0, pStrong.blades[1])
    assert.is_true((pStrong.reforgeEnd or 0.0) > host.ports.clock.now())

    Stats.refill_blades(pStrong)
    pStrong.health = 10
    pWeak.health = 100
    local angW = Geometry.base_angle(pWeak.anchor, host.ports.clock.now() + 1 / 60)
    host:set_player_position("weak", 0.0, 4.0, 40.0)
    host:set_player_position("strong", 2.0 * math.cos(angW), 4.0, 40.0 + 2.0 * math.sin(angW))
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(Config.PLAYER_STATE.DEAD, pStrong.state)
    assert.are.equal(100, pWeak.health)
    assert.are.equal(1, pWeak.killCount)
  end)

  it("无敌 vs 无敌、无敌 vs 保护、保护 vs 普通全部互不生效；无敌期间使用传送符叠加 0.2s 保护不打断伤人与拼刀 (#102)", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 1022 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("a", "Alpha")
    rt:on_player_join("b", "Beta")
    local pA = rt:get_player("a")
    local pB = rt:get_player("b")

    local function run_contact(invA, protA, invB, protB)
      local now = host.ports.clock.now()
      pA.invulnerableEnd = invA
      pA.protectedEnd = protA
      pB.invulnerableEnd = invB
      pB.protectedEnd = protB
      pA.health = 100
      pB.health = 100
      pA.blades = { 20, 20 }
      pB.blades = { 20, 20 }
      pA.anchor = Geometry.create_anchor(now, 0.0, pA.stats.bladeSpeedRad)
      pB.anchor = Geometry.create_anchor(now, math.pi, pB.stats.bladeSpeedRad)
      rt:sync_player(pA, now)
      rt:sync_player(pB, now)
      host:set_player_position("a", 0.0, 4.0, 40.0)
      host:set_player_position("b", 2.0, 4.0, 40.0)
      host:tick_frames(rt, 1, 1 / 30)
      host:set_player_position("b", 80.0, 4.0, 40.0)
      host:tick_frames(rt, 8, 1 / 30)
    end

    local t = host.ports.clock.now()
    run_contact(t + 10.0, 0.0, t + 10.0, 0.0)
    assert.are.equal(100, pA.health)
    assert.are.equal(100, pB.health)
    assert.same({ 20, 20 }, pA.blades)
    assert.same({ 20, 20 }, pB.blades)

    t = host.ports.clock.now()
    run_contact(t + 10.0, 0.0, 0.0, t + 5.0)
    assert.are.equal(100, pA.health)
    assert.are.equal(100, pB.health)
    assert.same({ 20, 20 }, pA.blades)
    assert.same({ 20, 20 }, pB.blades)

    t = host.ports.clock.now()
    run_contact(0.0, t + 5.0, 0.0, 0.0)
    assert.are.equal(100, pA.health)
    assert.are.equal(100, pB.health)
    assert.same({ 20, 20 }, pA.blades)
    assert.same({ 20, 20 }, pB.blades)

    t = host.ports.clock.now()
    pA.invulnerableEnd = t + 10.0
    pA.protectedEnd = 0.0
    pB.invulnerableEnd = 0.0
    pB.protectedEnd = 0.0
    pA.health = 100
    pB.health = 100
    pA.blades = { 10, 10 }
    pB.blades = { 10, 10 }
    Stats.apply_held_item(pA, Config.HELD_ITEM.TELEPORT)
    host:set_player_position("a", -10.0, 4.0, 40.0)
    host:set_player_position("b", 2.0, 4.0, 40.0)
    local tpRes = rt:on_intent("a", { kind = "UseHeldItem", dir = { x = 1.0, z = 0.0 } })
    assert.is_true(tpRes.used)
    assert.is_true(pA.protectedEnd > host.ports.clock.now())
    assert.is_true(pA.invulnerableEnd > host.ports.clock.now())

    local tAfterTp = host.ports.clock.now()
    pA.anchor = Geometry.create_anchor(tAfterTp, 0.0, pA.stats.bladeSpeedRad)
    pB.anchor = Geometry.create_anchor(tAfterTp, math.pi, pB.stats.bladeSpeedRad)
    rt:sync_player(pA, tAfterTp)
    rt:sync_player(pB, tAfterTp)
    host:tick_frames(rt, 1, 1 / 30)

    assert.are.equal(100, pA.health)
    assert.are.equal(90, pB.health)
    assert.same({ 10, 10 }, pA.blades)
    assert.is_true(pB.blades[1] < 10 or pB.blades[2] < 10)
  end)
end)

