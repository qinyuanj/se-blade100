local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
local Protocol = require("common.protocol.api").Protocol
local SpatialGrid = require("server.core.api").SpatialGrid
local Arena = require("server.combat_arena.api").Arena
local ClashSolver = require("server.combat_arena.clash_solver")

describe("blade100 pvp combat core: SpatialGrid, tunnel-free substep & unbiased hash (R-022, R-023)", function()
  it("8x8 SpatialGrid 精确映射 [-100, 100]^2 并确保满配近邻不漏检（含增删/换桶/环形查询）", function()
    local cx0, cz0 = SpatialGrid.cell_coords(-100.0, -100.0)
    assert.are.equal(0, cx0)
    assert.are.equal(0, cz0)

    local cx1, cz1 = SpatialGrid.cell_coords(100.0, 100.0)
    assert.are.equal(7, cx1)
    assert.are.equal(7, cz1)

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
      { userId = "pA", player = pA, x = -0.1, y = 4.0, z = 0.0, thetaPrev = 0.0, dTheta = 0.05, rIn = 0.6, rOut = 7.6 },
      { userId = "pB", player = pB, x = 15.0, y = 4.0, z = 0.0, thetaPrev = math.pi, dTheta = 0.05, rIn = 0.6, rOut = 7.6 },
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

  it("极限满配（11 刀 / 11.0m / 330°/s）在 2 子步热路径 Arena:step_pvp 下交叉扫掠无隧穿且 FX 均合协议", function()
    local maxROut = Config.BODY_RADIUS + Config.MAX_BLADE_LENGTH
    assert.is_near(11.6, maxROut, 1e-9)
    assert.is_true(2 * maxROut < Config.GRID_CELL_SIZE)

    local omegaRad = math.rad(Config.MAX_BLADE_SPEED_DEG)
    local dt = Config.FIXED_DT
    local dTheta = omegaRad * dt

    local function run_pair(xB, thetaPrevA, thetaPrevB)
      local arena = Arena.new()
      local pA = { userId = "pA", state = Config.PLAYER_STATE.ALIVE, invulnerableEnd = 0.0, health = 100, blades = { 20 }, stats = { bladeCount = 1, bladeMaxDur = 20, maxHealth = 100 } }
      local pB = { userId = "pB", state = Config.PLAYER_STATE.ALIVE, invulnerableEnd = 0.0, health = 100, blades = { 20 }, stats = { bladeCount = 1, bladeMaxDur = 20, maxHealth = 100 } }
      local sA = { userId = "pA", player = pA, x = 0.0, y = 4.0, z = 0.0, thetaPrev = thetaPrevA, dTheta = dTheta, rIn = Config.BODY_RADIUS, rOut = maxROut }
      local sB = { userId = "pB", player = pB, x = xB, y = 4.0, z = 0.0, thetaPrev = thetaPrevB, dTheta = dTheta, rIn = Config.BODY_RADIUS, rOut = maxROut }
      local fx = {}
      arena:step_pvp({ sA, sB }, nil, 1, 10.0, fx)
      for _, ev in ipairs(fx) do
        assert.is_true(Protocol.validate_fx_event(ev))
      end
      return pA.blades[1], pB.blades[1], fx
    end

    local remA1, remB1, fx1 = run_pair(10.0, math.rad(-2.25), math.pi + math.rad(-2.25))
    assert.are.equal(0, remA1)
    assert.are.equal(0, remB1)
    assert.are.equal("blade_clash", fx1[1].type)
    assert.are.equal(1, fx1[1].subStep)

    local remA2, remB2, fx2 = run_pair(10.0, math.rad(-6.75), math.pi + math.rad(-6.75))
    assert.are.equal(0, remA2)
    assert.are.equal(0, remB2)
    assert.are.equal("blade_clash", fx2[1].type)
    assert.are.equal(2, fx2[1].subStep)

    local remA3, remB3, fx3 = run_pair(24.0, math.rad(-2.25), math.pi + math.rad(-2.25))
    assert.are.equal(20, remA3)
    assert.are.equal(20, remB3)
    assert.are.equal(0, #fx3)
  end)

  it("同子步多碰撞确定性伪随机 hash 连续 1000 帧无静态 ID 偏置（误差 < 5%）且对称可复现", function()
    local h1 = ClashSolver.clash_hash(10, 1, "p_001", 0, "p_999", 2)
    local h2 = ClashSolver.clash_hash(10, 1, "p_999", 2, "p_001", 0)
    assert.are.equal(h1, h2)

    local h3 = ClashSolver.clash_hash(10, 1, "p_001", 2, "p_999", 0)
    assert.are_not.equal(h1, h3)

    local firstSmall = 0
    local trials = 1000
    for tick = 1, trials do
      local kSmall = ClashSolver.clash_hash(tick, 1, "p_001", 0, "p_050", 0)
      local kLarge = ClashSolver.clash_hash(tick, 1, "p_050", 0, "p_999", 0)
      if kSmall < kLarge then
        firstSmall = firstSmall + 1
      end
    end
    local ratio = firstSmall / trials
    assert.is_true(math.abs(ratio - 0.5) < 0.05, "hash 偏置过大: " .. tostring(ratio))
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
        player = pA, userId = "pA", x = 0.0, y = 4.0, z = 0.0,
        thetaPrev = 0.0,
        dTheta = pA.anchor.omegaRad * Config.FIXED_DT,
        rIn = 0.6, rOut = 7.6,
      },
      {
        player = pB, userId = "pB", x = 2.0, y = 4.0, z = -5.0,
        thetaPrev = math.pi * 0.5,
        dTheta = pB.anchor.omegaRad * Config.FIXED_DT,
        rIn = 0.6, rOut = 7.6,
      },
      {
        player = pC, userId = "pC", x = 6.0, y = 4.0, z = 5.0,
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

  it("任一方处于出生保护时不撞刀；保护失效后撞刀按 D2 互扣、遵守 0.10s 冷却且碎刀保留物理缺口", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 42 })
    local rt = Runtime.new(host)

    rt:on_player_join("p1", "Alice")
    rt:on_player_join("p2", "Bob")

    local p1 = rt:get_player("p1")
    local p2 = rt:get_player("p2")
    local char1 = host:get_character("p1")
    local char2 = host:get_character("p2")

    Stats.apply_upgrade(p1, Config.UPGRADE_TYPE.BLADE_LEVEL, host.now())
    Stats.apply_upgrade(p1, Config.UPGRADE_TYPE.BLADE_COUNT, host.now())
    Stats.apply_upgrade(p2, Config.UPGRADE_TYPE.BLADE_COUNT, host.now())
    rt:_sync_player(p1, host.now())
    rt:_sync_player(p2, host.now())
    assert.are.equal(20, p1.stats.bladeMaxDur)

    host:set_player_position("p1", -100.0, 4.0, 0.0)
    host:set_player_position("p2", 100.0, 4.0, 0.0)
    host:tick_frames(rt, 120, 1 / 30)
    assert.is_true(char1.attrs.B_ProtectedEnd > host.now())
    assert.is_true(char2.attrs.B_ProtectedEnd > host.now())
    assert.are.equal(0.0, char1.attrs.B_InvulnerableEnd)
    assert.are.equal(0.0, char2.attrs.B_InvulnerableEnd)

    host:set_player_position("p1", 0.0, 4.0, 0.0)
    host:set_player_position("p2", 3.5, 4.0, 0.0)
    host:tick_frames(rt, 29, 1 / 30)
    assert.same({ 20, 20, 20 }, p1.blades)
    assert.same({ 10, 10, 10 }, p2.blades)

    host:set_player_position("p1", -100.0, 4.0, 0.0)
    host:set_player_position("p2", 100.0, 4.0, 0.0)
    host:tick_frames(rt, 31, 1 / 30)
    assert.are.equal(0.0, char1.attrs.B_ProtectedEnd)
    assert.are.equal(0.0, char2.attrs.B_ProtectedEnd)

    p1.anchor = Geometry.create_anchor(host.now(), 0.0, p1.stats.bladeSpeedRad)
    p2.anchor = Geometry.create_anchor(host.now(), 0.0, p2.stats.bladeSpeedRad)
    rt:_sync_player(p1, host.now())
    rt:_sync_player(p2, host.now())

    host:set_player_position("p1", 0.0, 4.0, 0.0)
    host:set_player_position("p2", 2.5, 4.0, -1.6)
    host:tick_frames(rt, 1, 1 / 30)

    assert.same({ 10, 20, 20 }, p1.blades)
    assert.same({ 10, 0, 10 }, p2.blades)
    assert.are.equal(5, char2.attrs.B_Mask)
    assert.are.equal(3, char2.attrs.B_Count)

    local angle0 = Geometry.slot_angle(Geometry.base_angle(p2.anchor, host.now()), 0, 3)
    local angle2 = Geometry.slot_angle(Geometry.base_angle(p2.anchor, host.now()), 2, 3)
    assert.is_near(2 * math.pi / 3, Geometry.angle_diff(angle0, angle2), 1e-6)

    Stats.apply_upgrade(p2, Config.UPGRADE_TYPE.HEAL_ALL, host.now())
    rt:_sync_player(p2, host.now())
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
    local rt = Runtime.new(host)

    rt:on_player_join("p1", "Alice")
    rt:on_player_join("p2", "Bob")
    local p1 = rt:get_player("p1")
    local p2 = rt:get_player("p2")

    Stats.apply_upgrade(p2, Config.UPGRADE_TYPE.BLADE_LEVEL, host.now())
    rt:_sync_player(p2, host.now())

    host:set_player_position("p1", -100.0, 4.0, 0.0)
    host:set_player_position("p2", 100.0, 4.0, 0.0)
    host:tick_frames(rt, 180, 1 / 30)

    p1.anchor = Geometry.create_anchor(host.now(), 0.0, p1.stats.bladeSpeedRad)
    p2.anchor = Geometry.create_anchor(host.now(), 0.0, p2.stats.bladeSpeedRad)
    rt:_sync_player(p1, host.now())
    rt:_sync_player(p2, host.now())

    host:set_player_position("p1", 0.0, 4.0, 0.0)
    host:set_player_position("p2", 2.5, 4.0, 0.15)
    host:tick_frames(rt, 1, 1 / 30)

    assert.are.equal(0, p1.blades[1])
    assert.are.equal(10, p2.blades[2])
    assert.are.equal(100, p2.health)
    assert.are.equal(100, host:get_character("p2").controller.health)

    Stats.apply_upgrade(p1, Config.UPGRADE_TYPE.BLADE_LEVEL, host.now())
    Stats.apply_upgrade(p1, Config.UPGRADE_TYPE.BLADE_LEVEL, host.now())
    rt:_sync_player(p1, host.now())
    assert.are.equal(30, p1.stats.bladeMaxDur)
    Stats.apply_upgrade(p2, Config.UPGRADE_TYPE.HEAL_ALL, host.now())
    rt:_sync_player(p2, host.now())

    host:set_player_position("p1", -100.0, 4.0, 0.0)
    host:set_player_position("p2", 100.0, 4.0, 0.0)
    host:tick_frames(rt, 119, 1 / 30)
    p1.anchor = Geometry.create_anchor(host.now(), 0.0, p1.stats.bladeSpeedRad)
    p2.anchor = Geometry.create_anchor(host.now(), 0.0, p2.stats.bladeSpeedRad)
    rt:_sync_player(p1, host.now())
    rt:_sync_player(p2, host.now())
    host:set_player_position("p1", 0.0, 4.0, 0.0)
    host:set_player_position("p2", 2.5, 4.0, 0.15)
    host:tick_frames(rt, 1, 1 / 30)

    assert.are.equal(10, p1.blades[1])
    assert.are.equal(0, p2.blades[2])
    assert.are.equal(70, p2.health)
    assert.are.equal(70, host:get_character("p2").controller.health)
  end)

  it("Red Name real PvP uses the victim radius and shifts the attacker Blade Ring outward", function()
    local function run_body_hit(redAttacker, redVictim)
      local host = FakeHost.new({ start_time = 0.0, seed = 47 })
      local rt = Runtime.new(host)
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
      atk.anchor = Geometry.create_anchor(host.now(), 0.0, 0.0)

      for player, isRedName in pairs({ [atk] = redAttacker, [def] = redVictim }) do
        player.isRedName = isRedName
        player.stats = Stats.compute(player.permStats, player.runStats, false, isRedName)
        rt:_sync_player(player, host.now())
      end
      host:set_player_position("atk", 0.0, 4.0, 0.0)
      host:set_player_position("def", 3.35, 4.0, 0.0)
      host:tick_frames(rt, 1, Config.FIXED_DT)
      return atk, def
    end

    local normalAtk, normalDef = run_body_hit(false, false)
    assert.are.equal(100, normalDef.health)
    assert.are.equal(Config.BODY_RADIUS, normalAtk.stats.bodyRadius)

    local _, enlargedDef = run_body_hit(false, true)
    assert.are.equal(90, enlargedDef.health)
    assert.is_near(0.9, enlargedDef.stats.bodyRadius, 1e-9)

    local enlargedAtk, defAgainstEnlargedRing = run_body_hit(true, false)
    assert.are.equal(90, defAgainstEnlargedRing.health)
    assert.is_near(0.9, enlargedAtk.stats.bodyRadius, 1e-9)
    assert.are.equal(Config.BASE_BLADE_LENGTH, enlargedAtk.stats.bladeLength)
  end)

  it("满配内战（Lv11=110攻 / 11刀 / 1000 HP）11 刀位碰撞无越界且 1000 HP 需 10 刀击杀", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 43 })
    local rt = Runtime.new(host)

    rt:on_player_join("atk", "MaxAtk")
    rt:on_player_join("def", "MaxDef")
    local atk = rt:get_player("atk")
    local def = rt:get_player("def")

    for _, p in ipairs({ atk, def }) do
      for _ = 1, 10 do
        Stats.apply_upgrade(p, Config.UPGRADE_TYPE.BLADE_LEVEL, host.now())
        Stats.apply_upgrade(p, Config.UPGRADE_TYPE.BLADE_COUNT, host.now())
        Stats.apply_upgrade(p, Config.UPGRADE_TYPE.BLADE_SPEED, host.now())
        Stats.apply_upgrade(p, Config.UPGRADE_TYPE.BLADE_LENGTH, host.now())
        Stats.apply_upgrade(p, Config.UPGRADE_TYPE.MAX_HEALTH, host.now())
      end
      p.invulnerableEnd = 0.0
      p.protectedEnd = 0.0
      rt:_sync_player(p, host.now())
    end

    assert.are.equal(11, atk.stats.bladeCount)
    assert.are.equal(110, atk.stats.bladeMaxDur)
    assert.are.equal(1000, def.stats.maxHealth)
    assert.are.equal(2047, host:get_character("atk").attrs.B_Mask)

    host:set_player_position("atk", 0.0, 4.0, 0.0)
    host:set_player_position("def", 12.0, 4.0, 0.0)
    host:tick_frames(rt, 1, 1 / 30)
    local maskAtk = host:get_character("atk").attrs.B_Mask
    local maskDef = host:get_character("def").attrs.B_Mask
    assert.is_true(maskAtk >= 0 and maskAtk <= 2047)
    assert.is_true(maskDef >= 0 and maskDef <= 2047)

    Stats.refill_blades(atk)
    def.blades = { 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 }
    def.health = 1000
    rt:_sync_player(atk, host.now())
    rt:_sync_player(def, host.now())

    local expectedHpAfterHit = { 890, 780, 670, 560, 450, 340, 230, 120, 10, 0 }
    for hitIdx = 1, 10 do
      local ang = Geometry.base_angle(atk.anchor, host.now() + 1 / 60)
      host:set_player_position("atk", 0.0, 4.0, 0.0)
      host:set_player_position("def", 3.0 * math.cos(ang), 4.0, 3.0 * math.sin(ang))
      host:tick_frames(rt, 1, 1 / 30)
      assert.are.equal(expectedHpAfterHit[hitIdx], def.health)
      if hitIdx < 10 then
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
    local rt = Runtime.new(host)

    rt:on_player_join("atk1", "A1")
    rt:on_player_join("atk2", "A2")
    rt:on_player_join("vic", "Victim")

    local vic = rt:get_player("vic")
    local charVic = host:get_character("vic")

    host:set_player_position("atk1", -100.0, 4.0, 0.0)
    host:set_player_position("atk2", -120.0, 4.0, 0.0)
    host:set_player_position("vic", 100.0, 4.0, 0.0)
    host:tick_frames(rt, 180, 1 / 30)
    vic.blades = { 0, 0 }

    host:set_player_position("atk1", -2.0, 4.0, 0.0)
    host:set_player_position("vic", 0.0, 4.0, 0.3)
    host:set_player_position("atk2", 100.0, 4.0, 0.0)
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(90, vic.health)
    assert.are.equal(90, charVic.controller.health)
    assert.same({ 10, 10 }, rt:get_player("atk1").blades)

    host:set_player_position("vic", 2.0 * math.cos(math.rad(3.0)) - 2.0, 4.0, 2.0 * math.sin(math.rad(3.0)))
    host:tick_frames(rt, 2, 1 / 30)
    assert.are.equal(90, vic.health)

    host:set_player_position("atk1", -100.0, 4.0, 0.0)
    local ang = Geometry.base_angle(rt:get_player("atk2").anchor, host.now() + 1 / 60)
    host:set_player_position("atk2", -2.0 * math.cos(ang), 4.0, -2.0 * math.sin(ang))
    host:set_player_position("vic", 0.0, 4.0, 0.0)
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(80, vic.health)

    host:set_player_position("atk2", 100.0, 4.0, 0.0)
    host:tick_frames(rt, 4, 1 / 30)
    local ang8 = Geometry.base_angle(rt:get_player("atk1").anchor, host.now() + 1 / 60)
    host:set_player_position("atk1", -2.0 * math.cos(ang8), 4.0, -2.0 * math.sin(ang8))
    host:set_player_position("vic", 0.0, 4.0, 0.0)
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(70, vic.health)

    -- atk1 拾取护盾进入进攻型无敌，可以正常砍伤无保护的 vic
    Stats.apply_upgrade(rt:get_player("atk1"), Config.UPGRADE_TYPE.SHIELD, host.now())
    rt:_sync_player(rt:get_player("atk1"), host.now())
    host:tick_frames(rt, 8, 1 / 30)
    local angShield = Geometry.base_angle(rt:get_player("atk1").anchor, host.now() + 1 / 60)
    host:set_player_position("atk1", -2.0 * math.cos(angShield), 4.0, -2.0 * math.sin(angShield))
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(60, vic.health)

    -- vic 拾取护盾进入无敌后，无论是无敌 atk1 还是普通 atk2 均无法伤害 vic
    Stats.apply_upgrade(vic, Config.UPGRADE_TYPE.SHIELD, host.now())
    rt:_sync_player(vic, host.now())
    host:tick_frames(rt, 8, 1 / 30)
    local angInvVsInv = Geometry.base_angle(rt:get_player("atk1").anchor, host.now() + 1 / 60)
    host:set_player_position("atk1", -2.0 * math.cos(angInvVsInv), 4.0, -2.0 * math.sin(angInvVsInv))
    local angVicShield = Geometry.base_angle(rt:get_player("atk2").anchor, host.now() + 1 / 60)
    host:set_player_position("atk2", -2.0 * math.cos(angVicShield), 4.0, -2.0 * math.sin(angVicShield))
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(60, vic.health)
  end)

  it("延迟扣血在双方同帧生命归零时判定为双杀，各自 killCount + 1 并进入 Dead 状态清理增益控制", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 42 })
    local rt = Runtime.new(host)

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
    p1.anchor = Geometry.create_anchor(host.now(), 0.0, p1.stats.bladeSpeedRad)
    p2.anchor = Geometry.create_anchor(host.now(), math.pi, p2.stats.bladeSpeedRad)
    p1.slowEnd = host.now() + 5.0
    p2.stunEnd = host.now() + 3.0
    rt:_sync_player(p1, host.now())
    rt:_sync_player(p2, host.now())

    host:set_player_position("p1", 0.0, 4.0, 0.25)
    host:set_player_position("p2", 2.0, 4.0, -0.25)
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

  it("0 刀存活自动开启 3.0s 保底重铸，到期在 0 号槽再生 1 把当前等级满耐久刀", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 42 })
    local rt = Runtime.new(host)

    rt:on_player_join("p1", "Alice")
    rt:on_player_join("p2", "Bob")
    local p1 = rt:get_player("p1")
    local p2 = rt:get_player("p2")
    local char1 = host:get_character("p1")

    Stats.apply_upgrade(p1, Config.UPGRADE_TYPE.BLADE_LEVEL, host.now())
    Stats.apply_upgrade(p2, Config.UPGRADE_TYPE.BLADE_LEVEL, host.now())
    Stats.apply_upgrade(p2, Config.UPGRADE_TYPE.BLADE_LEVEL, host.now())
    p1.blades = { 10, 0 }
    rt:_sync_player(p1, host.now())
    rt:_sync_player(p2, host.now())

    host:set_player_position("p1", -100.0, 4.0, 0.0)
    host:set_player_position("p2", 100.0, 4.0, 0.0)
    host:tick_frames(rt, 180, 1 / 30)

    p1.anchor = Geometry.create_anchor(host.now(), 0.0, p1.stats.bladeSpeedRad)
    p2.anchor = Geometry.create_anchor(host.now(), 0.0, p2.stats.bladeSpeedRad)
    rt:_sync_player(p1, host.now())
    rt:_sync_player(p2, host.now())

    host:set_player_position("p1", 0.0, 4.0, 0.0)
    host:set_player_position("p2", 3.2, 4.0, 0.0)
    host:tick_frames(rt, 1, 1 / 30)
    local reforgeStart = host.now()

    assert.are.equal(0, char1.attrs.B_Mask)
    assert.same({ 0, 0 }, p1.blades)
    assert.is_near(reforgeStart + 3.0, char1.attrs.B_ReforgeEnd, 1e-6)

    host:set_player_position("p1", -100.0, 4.0, 0.0)
    host:tick_frames(rt, 89, 1 / 30)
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
    local rt = Runtime.new(host)

    rt:on_player_join("p1", "Alice")
    rt:on_player_join("p2", "Bob")
    local p1 = rt:get_player("p1")
    local p2 = rt:get_player("p2")
    local char1 = host:get_character("p1")

    host:set_player_position("p1", -100.0, 4.0, 0.0)
    host:set_player_position("p2", 100.0, 4.0, 0.0)
    host:tick_frames(rt, 180, 1 / 30)

    p1.blades = { 10, 0 }
    Stats.apply_upgrade(p2, Config.UPGRADE_TYPE.BLADE_LEVEL, host.now())
    p1.anchor = Geometry.create_anchor(host.now(), 0.0, p1.stats.bladeSpeedRad)
    p2.anchor = Geometry.create_anchor(host.now(), 0.0, p2.stats.bladeSpeedRad)
    rt:_sync_player(p1, host.now())
    rt:_sync_player(p2, host.now())
    host:set_player_position("p1", 0.0, 4.0, 0.0)
    host:set_player_position("p2", 3.2, 4.0, 0.0)
    host:tick_frames(rt, 1, 1 / 30)
    assert.is_true(char1.attrs.B_ReforgeEnd > host.now())

    host:set_player_position("p1", -100.0, 4.0, 0.0)
    host:tick_frames(rt, 30, 1 / 30)
    Stats.apply_upgrade(p1, Config.UPGRADE_TYPE.HEAL_ALL, host.now())
    rt:_sync_player(p1, host.now())
    assert.are.equal(0.0, char1.attrs.B_ReforgeEnd)
    assert.are.equal(1, char1.attrs.B_Mask)
    assert.same({ 10, 0 }, p1.blades)

    host:tick_frames(rt, 80, 1 / 30)
    p1.blades = { 10, 0 }
    p1.health = 10
    Stats.apply_upgrade(p2, Config.UPGRADE_TYPE.HEAL_ALL, host.now())
    p1.anchor = Geometry.create_anchor(host.now(), 0.0, p1.stats.bladeSpeedRad)
    p2.anchor = Geometry.create_anchor(host.now(), 0.0, p2.stats.bladeSpeedRad)
    rt:_sync_player(p1, host.now())
    rt:_sync_player(p2, host.now())

    host:set_player_position("p1", 0.0, 4.0, 0.0)
    host:set_player_position("p2", 3.5, 4.0, 0.0)
    host:tick_frames(rt, 1, 1 / 30)
    assert.is_true(char1.attrs.B_ReforgeEnd > host.now())

    local angP2 = Geometry.base_angle(p2.anchor, host.now() + 1 / 60)
    host:set_player_position("p1", 3.5 + 2.0 * math.cos(angP2), 4.0, 2.0 * math.sin(angP2))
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

  it("安全区外死亡掉落灵魂强化球被钳制在 [-185, 185]^2 内，且无人拾取 30.0s 后自动消失", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 42 })
    local rt = Runtime.new(host)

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
    killer.anchor = Geometry.create_anchor(host.now(), 0.0, killer.stats.bladeSpeedRad)
    rt:_sync_player(killer, host.now())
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

  it("0 刀玩家度过防瞬吸后本体圆触碰拾取掉落物取消重铸并恢复 1 把满耐久刀，刀锋不吸取且满上限转化 +30 HP", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 42 })
    local rt = Runtime.new(host)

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
    killer.anchor = Geometry.create_anchor(host.now(), 0.0, killer.stats.bladeSpeedRad)
    rt:_sync_player(killer, host.now())
    host:set_player_position("killer", 48.0, 4.0, 0.0)
    host:set_player_position("vic", 50.0, 4.0, 0.0)
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(1, count_map(host:get_world_drops()))
    local _, drop1 = next(host:get_world_drops())

    local picker = rt:get_player("picker")
    picker.blades = { 0, 0 }
    picker.reforgeEnd = host.now() + 2.5
    rt:_sync_player(picker, host.now())

    host:set_player_position("killer", -100.0, 4.0, 0.0)
    host:tick_frames(rt, 12, 1 / 30)
    host:set_player_position("picker", drop1.x + 1.7, drop1.y or 2.0, drop1.z)
    host:tick_frames(rt, 1, 1 / 30)

    assert.are.equal(0, count_map(host:get_world_drops()))
    assert.are.equal(2, picker.stats.bladeLevel)
    assert.same({ 20, 0 }, picker.blades)
    assert.are.equal(0.0, picker.reforgeEnd)
    assert.are.equal(1, host:get_character("picker").attrs.B_Mask)

    for _ = 1, 9 do
      Stats.apply_upgrade(picker, Config.UPGRADE_TYPE.BLADE_LEVEL, host.now())
    end
    picker.health = 60
    picker.blades[2] = 0
    rt:_sync_player(picker, host.now())

    rt:on_player_join("vic2", "V2")
    local v2 = rt:get_player("vic2")
    v2.invulnerableEnd = 0.0
    v2.protectedEnd = 0.0
    v2.runStats.lv = 1
    v2.health = 10
    v2.blades = { 0, 0 }
    local angK = Geometry.base_angle(rt:get_player("killer").anchor, host.now() + 1 / 60)
    host:set_player_position("killer", -2.0 * math.cos(angK), 4.0, -2.0 * math.sin(angK))
    host:set_player_position("vic2", 0.0, 4.0, 0.0)
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(1, count_map(host:get_world_drops()))
    local _, drop2 = next(host:get_world_drops())

    host:set_player_position("killer", -100.0, 4.0, 0.0)
    host:tick_frames(rt, 12, 1 / 30)
    local angP = Geometry.base_angle(picker.anchor, host.now() + 1 / 60)
    host:set_player_position("picker", drop2.x - 2.3 * math.cos(angP), 4.0, drop2.z - 2.3 * math.sin(angP))
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(1, count_map(host:get_world_drops()))

    host:set_player_position("picker", drop2.x + 1.0, drop2.y or 2.0, drop2.z)
    host:tick_frames(rt, 1, 1 / 30)

    assert.are.equal(0, count_map(host:get_world_drops()))
    assert.are.equal(90, picker.health)
    assert.same({ 110, 110 }, picker.blades)
  end)

  it("同帧多人本体触碰同一世界掉落物时优先归属距离最近者，距离相等按 UserId 字典序裁决", function()
    local host1 = FakeHost.new({ start_time = 0.0, seed = 42 })
    local rt1 = Runtime.new(host1)
    rt1:on_player_join("killer", "K")
    rt1:on_player_join("vic", "V")
    rt1:on_player_join("u_alpha", "A")
    rt1:on_player_join("u_beta", "B")
    host1:set_player_position("killer", -100.0, 4.0, 0.0)
    host1:set_player_position("vic", 100.0, 4.0, 0.0)
    host1:set_player_position("u_alpha", -120.0, 4.0, 0.0)
    host1:set_player_position("u_beta", -140.0, 4.0, 0.0)
    host1:tick_frames(rt1, 240, 1 / 30)

    local k1 = rt1:get_player("killer")
    local v1 = rt1:get_player("vic")
    v1.runStats.lv = 1
    v1.health = 10
    v1.blades = { 0, 0 }
    k1.anchor = Geometry.create_anchor(host1.now(), 0.0, k1.stats.bladeSpeedRad)
    rt1:_sync_player(k1, host1.now())
    host1:set_player_position("killer", -2.0, 4.0, 0.0)
    host1:set_player_position("vic", 0.0, 4.0, 0.0)
    host1:tick_frames(rt1, 1, 1 / 30)
    assert.are.equal(1, count_map(host1:get_world_drops()))
    local _, d1 = next(host1:get_world_drops())

    host1:set_player_position("killer", -100.0, 4.0, 0.0)
    host1:tick_frames(rt1, 12, 1 / 30)
    host1:set_player_position("u_alpha", d1.x - 1.5, d1.y or 2.0, d1.z)
    host1:set_player_position("u_beta", d1.x + 1.0, d1.y or 2.0, d1.z)
    host1:tick_frames(rt1, 1, 1 / 30)

    assert.are.equal(0, count_map(host1:get_world_drops()))
    assert.are.equal(2, rt1:get_player("u_beta").stats.bladeLevel)
    assert.are.equal(1, rt1:get_player("u_alpha").stats.bladeLevel)

    local host2 = FakeHost.new({ start_time = 0.0, seed = 42 })
    local rt2 = Runtime.new(host2)
    rt2:on_player_join("killer", "K")
    rt2:on_player_join("vic", "V")
    rt2:on_player_join("u_beta", "B")
    rt2:on_player_join("u_alpha", "A")
    host2:set_player_position("killer", -100.0, 4.0, 0.0)
    host2:set_player_position("vic", 100.0, 4.0, 0.0)
    host2:set_player_position("u_beta", -120.0, 4.0, 0.0)
    host2:set_player_position("u_alpha", -140.0, 4.0, 0.0)
    host2:tick_frames(rt2, 240, 1 / 30)

    local k2 = rt2:get_player("killer")
    local v2 = rt2:get_player("vic")
    v2.runStats.lv = 1
    v2.health = 10
    v2.blades = { 0, 0 }
    k2.anchor = Geometry.create_anchor(host2.now(), 0.0, k2.stats.bladeSpeedRad)
    rt2:_sync_player(k2, host2.now())
    host2:set_player_position("killer", -2.0, 4.0, 0.0)
    host2:set_player_position("vic", 0.0, 4.0, 0.0)
    host2:tick_frames(rt2, 1, 1 / 30)
    assert.are.equal(1, count_map(host2:get_world_drops()))
    local _, d2 = next(host2:get_world_drops())

    host2:set_player_position("killer", -100.0, 4.0, 0.0)
    host2:tick_frames(rt2, 12, 1 / 30)
    host2:set_player_position("u_beta", d2.x + 1.2, d2.y or 2.0, d2.z)
    host2:set_player_position("u_alpha", d2.x - 1.2, d2.y or 2.0, d2.z)
    host2:tick_frames(rt2, 1, 1 / 30)

    assert.are.equal(0, count_map(host2:get_world_drops()))
    assert.are.equal(2, rt2:get_player("u_alpha").stats.bladeLevel)
    assert.are.equal(1, rt2:get_player("u_beta").stats.bladeLevel)
  end)
end)

describe("blade100 client gap sync, combat FX feedback, loot drop rendering & SeHost wiring", function()
  local FakeHost = require("tests.support.fake_host")
  local Protocol = require("common.protocol.api").Protocol
  local Stats = require("common.kernel.api").Stats
  local Runtime = require("server.app.api").Runtime
  local BladeRenderer = require("client.world_fx.api").BladeRenderer
  local HudController = require("client.hud.api").HudController
  local SeHost = require("server.app.api").SeHost

  it("客户端渲染器依据服务端同步 B_Mask 实时隐藏碎裂刀槽并保持其余槽位角度缺口", function()
    local sHost = FakeHost.new({ start_time = 0.0, seed = 42 })
    local rt = Runtime.new(sHost)
    rt:on_player_join("p1", "Alice")
    rt:on_player_join("p2", "Bob")
    local p1 = rt:get_player("p1")
    local p2 = rt:get_player("p2")
    Stats.apply_upgrade(p1, Config.UPGRADE_TYPE.BLADE_LEVEL, sHost.now())
    Stats.apply_upgrade(p1, Config.UPGRADE_TYPE.BLADE_COUNT, sHost.now())
    Stats.apply_upgrade(p2, Config.UPGRADE_TYPE.BLADE_COUNT, sHost.now())
    rt:_sync_player(p1, sHost.now())
    rt:_sync_player(p2, sHost.now())
    sHost:set_player_position("p1", -100.0, 4.0, 0.0)
    sHost:set_player_position("p2", 100.0, 4.0, 0.0)
    sHost:tick_frames(rt, 180, 1 / 30)
    p1.anchor = Geometry.create_anchor(sHost.now(), 0.0, p1.stats.bladeSpeedRad)
    p2.anchor = Geometry.create_anchor(sHost.now(), 0.0, p2.stats.bladeSpeedRad)
    rt:_sync_player(p1, sHost.now())
    rt:_sync_player(p2, sHost.now())
    sHost:set_player_position("p1", 0.0, 4.0, 0.0)
    sHost:set_player_position("p2", 2.5, 4.0, -1.6)
    sHost:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(5, sHost:get_character("p2").attrs.B_Mask)

    local MemoryWorldFxAdapter = require("tests.support.memory_world_fx_adapter")
    local now = sHost.now()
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
    local tips = {}
    local fxLog = {}
    local hud = HudController.new({
      localUserId = "p1",
      show_tips = function(msg, dur)
        tips[#tips + 1] = { msg = msg, dur = dur }
      end,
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

    assert.are.equal(6, #fxLog)
    assert.are.equal(5, #tips)
    assert.matches("重铸", tips[1].msg)
    assert.matches("重铸完成", tips[2].msg)
    assert.matches("14", tips[3].msg)
    assert.matches("同归于尽", tips[4].msg)
    assert.matches("转速", tips[5].msg)
  end)

  it("SeHost 正确创建、更新与销毁掉落物 RenderUnit", function()
    local created = {}
    local env = {
      Vector3 = { New = function(x, y, z) return { x = x, y = y, z = z } end },
      Color = { New = function(r, g, b, a) return { r = r, g = g, b = b, a = a } end },
      Color3 = { FromRGB = function(r, g, b) return { r = r, g = g, b = b } end },
      Enums = { ControllerStateType = {}, RaycastFilterType = {} },
      game = {
        GetService = function(_, name)
          if name == "World" then
            return {
              GetServerTime = function() return 0 end,
              CreateUnit = function(_, unitType, props)
                local u = {
                  unitType = unitType,
                  props = props,
                  attrs = {},
                  destroyed = false,
                  SetAttribute = function(s, k, v) s.attrs[k] = v end,
                  Destroy = function(s) s.destroyed = true end,
                }
                created[#created + 1] = u
                return u
              end,
            }
          end
          return {
            GetPlayers = function() return {} end,
          }
        end,
      },
    }

    local host = SeHost.create(env)
    host.upsert_world_drop({ id = "drop_1", rewardKind = "upgrade", rewardId = "blade_speed", x = 12.0, y = 4.0, z = -8.0 })
    assert.are.equal(1, #created)
    assert.are.equal("RenderUnit", created[1].unitType)
    assert.are.equal("LootDrop_drop_1", created[1].props.Name)
    assert.are.equal("drop_1", created[1].attrs[Config.ATTRS.DROP_ID])
    assert.are.equal("upgrade", created[1].attrs[Config.ATTRS.DROP_KIND])
    assert.are.equal("blade_speed", created[1].attrs[Config.ATTRS.DROP_REWARD_ID])

    host.remove_world_drop("drop_1")
    assert.is_true(created[1].destroyed)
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
      z = z,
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

  it("Arena:step_pvp 在传入预构建网格与 nil 回退下拼刀/本体受击混合场景结果完全一致且 FX 合法", function()
    local now = 10.0

    local function run_scenario(useGrid)
      local arena = Arena.new()
      local p1 = make_clash_player("p1", { 20, 20, 20 }, 20)
      local p2 = make_clash_player("p2", { 10, 10, 10 }, 10)
      local p3 = make_clash_player("p3", { 10, 10, 10 }, 10)
      p3.protectedEnd = now + 3.0

      local s1 = make_snap(p1, 0.0, 0.0, 0.0, math.rad(3.0), 3.6)
      local s2 = make_snap(p2, 2.8, 0.55, math.rad(0.0), math.rad(3.0), 3.6)
      local s3 = make_snap(p3, 1.5, 0.0, 0.0, math.rad(3.0), 3.6)
      local snaps = { s1, s2, s3 }

      local grid = useGrid and SpatialGrid.rebuild_snapshots(SpatialGrid.new(), snaps) or nil
      local fx = {}
      local clashChanged, damaged, deaths = arena:step_pvp(snaps, grid, 1, now, fx)
      for _, ev in ipairs(fx) do
        assert.is_true(Protocol.validate_fx_event(ev))
      end
      return {
        b1 = p1.blades,
        b2 = p2.blades,
        b3 = p3.blades,
        hp1 = p1.health,
        hp2 = p2.health,
        hp3 = p3.health,
        clashChanged = clashChanged,
        damaged = damaged,
        deathsN = #deaths,
        fxN = #fx,
      }
    end

    local resNil = run_scenario(false)
    local resGrid = run_scenario(true)

    assert.are.same(resNil, resGrid)
    assert.are.equal(100, resGrid.hp3)
    assert.is_true(resGrid.hp2 < 100 or resGrid.fxN > 0)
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

    -- 覆盖多个非对称/非二分相位的掠射时刻，确认 d = 2*rOut 与 d = 2*rOut + 0.20 均不漏判
    for _, xB in ipairs({ 2 * maxROut, 2 * maxROut + off * 1.65 }) do
      for _, uTrue in ipairs({ 0.13, 0.37, 0.61, 0.89 }) do
        local arena = Arena.new()
        local pA = make_p("pA", 20, maxROut)
        local pB = make_p("pB", 20, maxROut)
        local sA = {
          userId = "pA", player = pA, x = 0.0, y = 4.0, z = 0.0,
          thetaPrev = -dTheta * uTrue, dTheta = dTheta,
          rIn = Config.BODY_RADIUS, rOut = maxROut,
        }
        local sB = {
          userId = "pB", player = pB, x = xB, y = 4.0, z = 0.0,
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

    -- 同一外扩距离下将 contactOffset 设为 0.0 时严格不命中
    do
      local arena = Arena.new()
      local pA = make_p("pA", 20, maxROut)
      local pB = make_p("pB", 20, maxROut)
      local sA = {
        userId = "pA", player = pA, x = 0.0, y = 4.0, z = 0.0,
        thetaPrev = -dTheta * 0.37, dTheta = dTheta,
        rIn = Config.BODY_RADIUS, rOut = maxROut, contactOffset = 0.0,
      }
      local sB = {
        userId = "pB", player = pB, x = 2 * maxROut + off * 1.65, y = 4.0, z = 0.0,
        thetaPrev = math.pi - dTheta * 0.37, dTheta = dTheta,
        rIn = Config.BODY_RADIUS, rOut = maxROut, contactOffset = 0.0,
      }
      local fx = {}
      arena:step_pvp({ sA, sB }, nil, 1, 10.0, fx)
      assert.are.equal(20, pA.blades[1])
      assert.are.equal(20, pB.blades[1])
      assert.are.equal(0, #fx)
    end

    -- 超出 2*rOut + 2*contactOffset 时不误判
    do
      local arena = Arena.new()
      local pA = make_p("pA", 20, maxROut)
      local pB = make_p("pB", 20, maxROut)
      local sA = {
        userId = "pA", player = pA, x = 0.0, y = 4.0, z = 0.0,
        thetaPrev = -dTheta * 0.5, dTheta = dTheta,
        rIn = Config.BODY_RADIUS, rOut = maxROut,
      }
      local sB = {
        userId = "pB", player = pB, x = 2 * maxROut + off * 2.0 + 0.05, y = 4.0, z = 0.0,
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
    local rOutA = Config.BODY_RADIUS + Config.BASE_BLADE_LENGTH -- 3.6m
    local rOutB = Config.BODY_RADIUS + Config.MAX_BLADE_LENGTH  -- 8.1m
    local xB = rOutA + rOutB + 0.05                             -- 11.75m（中点在 5.875m，实际刀尖交界在 3.625m）
    local dTheta = math.rad(180) * Config.FIXED_DT
    local uTrue = 0.72

    local arena = Arena.new()
    local pA = make_p("pA", 20, rOutA)
    local pB = make_p("pB", 20, rOutB)
    local sA = {
      userId = "pA", player = pA, x = 0.0, y = 4.0, z = 0.0,
      thetaPrev = -dTheta * uTrue, dTheta = dTheta,
      rIn = Config.BODY_RADIUS, rOut = rOutA,
    }
    local sB = {
      userId = "pB", player = pB, x = xB, y = 4.0, z = 0.0,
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
    assert.is_near(0.0, clashEv.z, 0.30)
    assert.is_true(clashEv.toi > 0.35 and clashEv.toi <= uTrue + 0.05)
  end)

  it("Broad-Phase 扩展距离纳入胶囊半径与本 tick 位移且跨 25m 网格边界不漏对，同时自适应 Sub-stepping 按最大刀尖弧长动态扩步", function()
    local maxROut = Config.BODY_RADIUS + Config.MAX_BLADE_LENGTH -- 11.6m
    local off = Config.BLADE_CLASH_CONTACT_OFFSET                -- 0.12m
    -- 双方各带 2.0m 单 tick 位移 => 单侧扩展半径 13.72m，双方总触达 27.44m > GRID_CELL_SIZE (25.0m)
    do
      local arena = Arena.new()
      local pA = make_p("pA", 20, maxROut)
      local pB = make_p("pB", 20, maxROut)
      local sA = {
        userId = "pA", player = pA, x = -0.1, y = 4.0, z = 0.0,
        prevX = 1.9, prevZ = 0.0, disp = 2.0,
        thetaPrev = 0.0, dTheta = math.rad(330) * Config.FIXED_DT,
        rIn = Config.BODY_RADIUS, rOut = maxROut, contactOffset = off,
      }
      local sB = {
        userId = "pB", player = pB, x = 27.2, y = 4.0, z = 0.0,
        prevX = 25.2, prevZ = 0.0, disp = 2.0,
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
        userId = "pA", player = pA, x = -0.1, y = 4.0, z = 0.0,
        prevX = 1.9, prevZ = 0.0, disp = 2.0,
        thetaPrev = 0.0, dTheta = math.rad(330) * Config.FIXED_DT,
        rIn = Config.BODY_RADIUS, rOut = maxROut, contactOffset = off,
      }
      local sFar = {
        userId = "pFar", player = pFar, x = 27.6, y = 4.0, z = 0.0,
        prevX = 25.6, prevZ = 0.0, disp = 2.0,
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

    local idle = { rOut = 3.6, dTheta = 0.0, disp = 0.0 }
    local lowSub = ClashSolver.compute_adaptive_substeps({
      count = 1,
      a = { { rOut = 3.6, dTheta = math.rad(90) * Config.FIXED_DT, disp = 0.0 } },
      b = { idle },
    })
    assert.are.equal(Config.CLASH_SUBSTEPS_MIN, lowSub)

    local midSub = ClashSolver.compute_adaptive_substeps({
      count = 1,
      a = { { rOut = maxROut, dTheta = math.rad(270) * Config.FIXED_DT, disp = 0.65 } },
      b = { idle },
    })
    assert.is_true(midSub >= 3 and midSub <= Config.CLASH_SUBSTEPS_MAX)

    local capSub = ClashSolver.compute_adaptive_substeps({
      count = 1,
      a = { { rOut = maxROut, dTheta = math.rad(900) * Config.FIXED_DT, disp = 2.0 } },
      b = { idle },
    })
    assert.are.equal(Config.CLASH_SUBSTEPS_MAX, capSub)
  end)

  it("Runtime 移动态连续扫掠捕获 tick 中途外围掠射，超单 tick 位移上限瞬移退化为静止点不误判", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 901 })
    local rt = Runtime.new(host)
    rt:on_player_join("p1", "RunnerA")
    rt:on_player_join("p2", "RunnerB")

    local p1 = rt:get_player("p1")
    local p2 = rt:get_player("p2")

    -- 消耗出生无敌并停靠远离
    host:set_player_position("p1", -100.0, 4.0, 0.0)
    host:set_player_position("p2", 100.0, 4.0, 0.0)
    host:tick_frames(rt, 180, 1 / 30)

    -- 将两玩家置于单刀对称状态：tick 起点 z=-0.9 与 z=+0.9 错开，tick 内相对擦肩而过（位移 1.8m <= 2.0m），
    -- 仅在 tick 中点 u=0.5 时两人均经过 z=0 且刀尖相向擦碰，tick 末两人已互相越过拉开距离
    p1.blades = { 10, 0, 0 }
    p2.blades = { 10, 0, 0 }
    local rOut = p1.stats.bodyRadius + p1.stats.bladeLength -- 3.6m
    local xDist = 2 * rOut + 0.08                           -- 7.28m（依赖 2D Capsule 容差）
    local now0 = host.now()
    local dTheta = p1.stats.bladeSpeedRad * Config.FIXED_DT
    p1.anchor = Geometry.create_anchor(now0, -dTheta * 0.5, p1.stats.bladeSpeedRad)
    p2.anchor = Geometry.create_anchor(now0, math.pi - dTheta * 0.5, p2.stats.bladeSpeedRad)
    rt:_sync_player(p1, now0)
    rt:_sync_player(p2, now0)

    -- 第 1 帧记录起点位置（此时相距较远不拼刀）
    host:set_player_position("p1", 0.0, 4.0, -0.9)
    host:set_player_position("p2", xDist, 4.0, 0.9)
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(10, p1.blades[1])
    assert.are.equal(10, p2.blades[1])

    -- 对齐下一帧中点相位并让双方各移动 1.8m 擦肩穿过 z=0
    local now1 = host.now()
    p1.anchor = Geometry.create_anchor(now1, -dTheta * 0.5, p1.stats.bladeSpeedRad)
    p2.anchor = Geometry.create_anchor(now1, math.pi - dTheta * 0.5, p2.stats.bladeSpeedRad)
    rt:_sync_player(p1, now1)
    rt:_sync_player(p2, now1)
    host:set_player_position("p1", 0.0, 4.0, 0.9)
    host:set_player_position("p2", xDist, 4.0, -0.9)
    host:tick_frames(rt, 1, 1 / 30)

    assert.are.equal(0, p1.blades[1])
    assert.are.equal(0, p2.blades[1])

    -- 验证超 BLADE_CLASH_MAX_TICK_DISP 瞬移穿越不产生横扫误判
    p1.blades = { 10, 0, 0 }
    p2.blades = { 10, 0, 0 }
    host:set_player_position("p1", 0.0, 4.0, -10.0)
    host:set_player_position("p2", 0.0, 4.0, 0.0)
    host:tick_frames(rt, 4, 1 / 30)
    assert.are.equal(10, p1.blades[1])
    assert.are.equal(10, p2.blades[1])

    -- p1 单 tick 瞬移 20m 直接跨过 p2（超过 2.0m 上限），两端均远离 p2，不应误触发拼刀
    host:set_player_position("p1", 0.0, 4.0, 10.0)
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(10, p1.blades[1])
    assert.are.equal(10, p2.blades[1])
  end)
end)

describe("blade100 进攻型无敌与保护免战 PvP 管线 (#102)", function()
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
    local rt = Runtime.new(host)

    rt:on_player_join("weak", "WeakShield")
    rt:on_player_join("strong", "StrongNormal")

    local pWeak = rt:get_player("weak")
    local pStrong = rt:get_player("strong")
    pWeak.invulnerableEnd = 0.0
    pWeak.protectedEnd = 0.0
    pStrong.invulnerableEnd = 0.0
    pStrong.protectedEnd = 0.0

    -- 强敌升至 Lv3（每把刀 30 耐久），仅保留 1 把刀以便连续 3 次拼刀验证全碎 + 重铸
    Stats.apply_upgrade(pStrong, Config.UPGRADE_TYPE.BLADE_LEVEL, host.now())
    Stats.apply_upgrade(pStrong, Config.UPGRADE_TYPE.BLADE_LEVEL, host.now())
    pStrong.blades = { 30, 0 }
    -- 弱方 Lv1（10 耐久），仅留 1 把刀并拾取护盾进入进攻型无敌
    pWeak.blades = { 10, 0 }
    Stats.apply_upgrade(pWeak, Config.UPGRADE_TYPE.SHIELD, host.now())
    rt:_sync_player(pWeak, host.now())
    rt:_sync_player(pStrong, host.now())

    local function clash_once()
      local batchMark = #host:get_fx_batches()
      local t0 = host.now()
      pWeak.anchor = Geometry.create_anchor(t0, 0.0, pWeak.stats.bladeSpeedRad)
      pStrong.anchor = Geometry.create_anchor(t0, math.pi, pStrong.stats.bladeSpeedRad)
      rt:_sync_player(pWeak, t0)
      rt:_sync_player(pStrong, t0)
      host:set_player_position("weak", 0.0, 4.0, 0.0)
      host:set_player_position("strong", 4.6, 4.0, 0.0)
      host:tick_frames(rt, 1, 1 / 30)
      local clashEvs = collect_fx_since(host, batchMark, "blade_clash")
      local breakEvs = collect_fx_since(host, batchMark, "blade_break")
      return clashEvs, breakEvs
    end

    -- 第 1 次拼刀：强敌扣 min(10, 30) = 10 剩余 20，无敌弱方仍为 10
    local clash1, break1 = clash_once()
    assert.are.equal(1, #clash1)
    assert.are.equal(10, clash1[1].loss)
    assert.are.equal(0, #break1)
    assert.are.equal(10, pWeak.blades[1])
    assert.are.equal(20, pStrong.blades[1])

    -- 隔开冷却（0.10s = 4 帧）后再撞 2 次，直至强敌全碎并启动重铸倒计时
    host:set_player_position("strong", 80.0, 4.0, 0.0)
    host:tick_frames(rt, 4, 1 / 30)
    local clash2 = clash_once()
    assert.are.equal(1, #clash2)
    assert.are.equal(10, pWeak.blades[1])
    assert.are.equal(10, pStrong.blades[1])

    host:set_player_position("strong", 80.0, 4.0, 0.0)
    host:tick_frames(rt, 4, 1 / 30)
    local clash3, break3 = clash_once()
    assert.are.equal(1, #clash3)
    assert.are.equal(1, #break3)
    assert.are.equal("strong", break3[1].ownerId)
    assert.are.equal(10, pWeak.blades[1])
    assert.are.equal(0, pStrong.blades[1])
    assert.is_true((pStrong.reforgeEnd or 0.0) > host.now())

    -- 砍身击杀：恢复强敌满刀（反砍无敌方零伤害），把强敌压低血量后由无敌弱方一刀单向击杀
    Stats.refill_blades(pStrong)
    pStrong.health = 10
    pWeak.health = 100
    local angW = Geometry.base_angle(pWeak.anchor, host.now() + 1 / 60)
    host:set_player_position("weak", 0.0, 4.0, 0.0)
    host:set_player_position("strong", 2.0 * math.cos(angW), 4.0, 2.0 * math.sin(angW))
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(Config.PLAYER_STATE.DEAD, pStrong.state)
    assert.are.equal(100, pWeak.health)
    assert.are.equal(1, pWeak.killCount)
  end)

  it("无敌 vs 无敌、无敌 vs 保护、保护 vs 普通全部互不生效；无敌期间使用传送符叠加 0.2s 保护不打断伤人与拼刀 (#102)", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 1022 })
    local rt = Runtime.new(host)

    rt:on_player_join("a", "Alpha")
    rt:on_player_join("b", "Beta")
    local pA = rt:get_player("a")
    local pB = rt:get_player("b")

    local function run_contact(invA, protA, invB, protB)
      local now = host.now()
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
      rt:_sync_player(pA, now)
      rt:_sync_player(pB, now)
      -- 既覆盖拼刀又覆盖砍身范围
      host:set_player_position("a", 0.0, 4.0, 0.0)
      host:set_player_position("b", 2.0, 4.0, 0.0)
      host:tick_frames(rt, 1, 1 / 30)
      host:set_player_position("b", 80.0, 4.0, 0.0)
      host:tick_frames(rt, 8, 1 / 30)
    end

    local t = host.now()
    -- 1. 无敌 vs 无敌：完全互不生效
    run_contact(t + 10.0, 0.0, t + 10.0, 0.0)
    assert.are.equal(100, pA.health)
    assert.are.equal(100, pB.health)
    assert.same({ 20, 20 }, pA.blades)
    assert.same({ 20, 20 }, pB.blades)

    -- 2. 无敌 vs 保护：完全互不生效
    t = host.now()
    run_contact(t + 10.0, 0.0, 0.0, t + 5.0)
    assert.are.equal(100, pA.health)
    assert.are.equal(100, pB.health)
    assert.same({ 20, 20 }, pA.blades)
    assert.same({ 20, 20 }, pB.blades)

    -- 3. 保护 vs 普通：完全互不生效
    t = host.now()
    run_contact(0.0, t + 5.0, 0.0, 0.0)
    assert.are.equal(100, pA.health)
    assert.are.equal(100, pB.health)
    assert.same({ 20, 20 }, pA.blades)
    assert.same({ 20, 20 }, pB.blades)

    -- 4. 无敌期间释放传送符（同时挂上 0.2s 保护），仍可立刻单向砍伤与免损拼刀普通对手
    t = host.now()
    pA.invulnerableEnd = t + 10.0
    pA.protectedEnd = 0.0
    pB.invulnerableEnd = 0.0
    pB.protectedEnd = 0.0
    pA.health = 100
    pB.health = 100
    pA.blades = { 10, 10 }
    pB.blades = { 10, 10 }
    Stats.apply_held_item(pA, Config.HELD_ITEM.TELEPORT)
    host:set_player_position("a", -10.0, 4.0, 0.0)
    host:set_player_position("b", 2.0, 4.0, 0.0)
    local tpRes = rt:on_intent("a", { kind = "UseHeldItem", dir = { x = 1.0, z = 0.0 } })
    assert.is_true(tpRes.used)
    assert.is_true(pA.protectedEnd > host.now())
    assert.is_true(pA.invulnerableEnd > host.now())

    local tAfterTp = host.now()
    pA.anchor = Geometry.create_anchor(tAfterTp, 0.0, pA.stats.bladeSpeedRad)
    pB.anchor = Geometry.create_anchor(tAfterTp, math.pi, pB.stats.bladeSpeedRad)
    rt:_sync_player(pA, tAfterTp)
    rt:_sync_player(pB, tAfterTp)
    host:tick_frames(rt, 1, 1 / 30)

    assert.are.equal(100, pA.health)
    assert.are.equal(90, pB.health)
    assert.same({ 10, 10 }, pA.blades)
    assert.is_true(pB.blades[1] < 10 or pB.blades[2] < 10)
  end)
end)

