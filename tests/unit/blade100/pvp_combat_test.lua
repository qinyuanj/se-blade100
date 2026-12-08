local Config = require("common.blade100.config")
local Geometry = require("common.blade100.geometry")
local Protocol = require("common.blade100.protocol")
local SpatialGrid = require("server.blade100.domain.spatial_grid")
local Combat = require("server.blade100.domain.combat")

describe("blade100 pvp combat core: SpatialGrid, tunnel-free substep & unbiased hash (R-022, R-023)", function()
  it("20x20 SpatialGrid 精确映射 [-200, 200]^2 并确保 15.2m 内极限满配近邻不漏检（含增删/换桶/环形查询）", function()
    local cx0, cz0 = SpatialGrid.cell_coords(-200.0, -200.0)
    assert.are.equal(0, cx0)
    assert.are.equal(0, cz0)

    local cx1, cz1 = SpatialGrid.cell_coords(200.0, 200.0)
    assert.are.equal(19, cx1)
    assert.are.equal(19, cz1)

    -- 验证增量 SpatialGrid 的 add / relocate / remove / query_radius / query_ring_raw
    local dynGrid = SpatialGrid.new()
    local e1 = { id = "e1", x = 5.0, z = 5.0 }
    local e2 = { id = "e2", x = 45.0, z = 5.0 }
    SpatialGrid.add(dynGrid, e1)
    SpatialGrid.add(dynGrid, e2)
    local near1, n1 = SpatialGrid.query_radius(dynGrid, 6.0, 5.0, 3.0)
    assert.are.equal(1, n1)
    assert.are.equal("e1", near1[1].id)

    -- e2 跨格迁到 (7.0, 5.0)
    e2.x = 7.0
    assert.is_true(SpatialGrid.relocate(dynGrid, e2))
    assert.is_false(SpatialGrid.relocate(dynGrid, e2))
    local near2, n2 = SpatialGrid.query_radius(dynGrid, 6.0, 5.0, 3.0)
    assert.are.equal(2, n2)
    assert.is_true(SpatialGrid.has_any_in_radius(dynGrid, 6.0, 5.0, 3.0))

    SpatialGrid.remove(dynGrid, e1)
    SpatialGrid.remove(dynGrid, e2)
    assert.is_false(SpatialGrid.has_any_in_radius(dynGrid, 6.0, 5.0, 3.0))

    -- 玩家 A 在格边界左侧 (-0.1, 0)，玩家 B 在格边界右侧 (15.0, 0) 相距 15.1m < 15.2m
    -- 跨越格子 (9, 10) 与 (10, 10)，仍处于 3x3 邻域中
    local snapshots = {
      { userId = "pA", x = -0.1, y = 2.0, z = 0.0, rOut = 7.6 },
      { userId = "pB", x = 15.0, y = 2.0, z = 0.0, rOut = 7.6 },
      { userId = "pFar", x = 50.0, y = 2.0, z = 50.0, rOut = 7.6 },
    }
    local pairsFlat = Combat.collect_neighbor_pairs_flat(snapshots, nil, nil)
    assert.are.equal(1, pairsFlat.count)
    local aId = pairsFlat.a[1].userId
    local bId = pairsFlat.b[1].userId
    assert.is_true((aId == "pA" and bId == "pB") or (aId == "pB" and bId == "pA"))
  end)

  it("极限满配（10 刀 / 7.5m / 270°/s）在 2 子步热路径 step_blade_clash 下交叉扫掠无隧穿且 FX 均合协议", function()
    -- 两名极限满配玩家相距 10.0m（刀尖半径 rOut = 8.1m，2*rOut = 16.2m < 20.0m 网格边长）
    local maxROut = Config.BODY_RADIUS + Config.MAX_BLADE_LENGTH
    assert.is_near(8.1, maxROut, 1e-9)
    assert.is_true(2 * maxROut < Config.GRID_CELL_SIZE)

    local omegaRad = math.rad(Config.MAX_BLADE_SPEED_DEG)
    local dt = Config.FIXED_DT
    local dTheta = omegaRad * dt -- 9 度 = 0.1570796 rad

    local function run_pair(xB, thetaPrevA, thetaPrevB)
      local st = Combat.new_state()
      local pA = { userId = "pA", state = Config.PLAYER_STATE.ALIVE, shieldEnd = 0.0, blades = { 20 }, stats = { bladeCount = 1, bladeMaxDur = 20 } }
      local pB = { userId = "pB", state = Config.PLAYER_STATE.ALIVE, shieldEnd = 0.0, blades = { 20 }, stats = { bladeCount = 1, bladeMaxDur = 20 } }
      local sA = { userId = "pA", player = pA, x = 0.0, y = 2.0, z = 0.0, thetaPrev = thetaPrevA, dTheta = dTheta, rIn = Config.BODY_RADIUS, rOut = maxROut }
      local sB = { userId = "pB", player = pB, x = xB, y = 2.0, z = 0.0, thetaPrev = thetaPrevB, dTheta = dTheta, rIn = Config.BODY_RADIUS, rOut = maxROut }
      local fx = {}
      Combat.step_blade_clash(st, { sA, sB }, 1, 10.0, fx)
      for _, ev in ipairs(fx) do
        assert.is_true(Protocol.validate_fx_event(ev))
      end
      return pA.blades[1], pB.blades[1], fx
    end

    -- 构造在 subStep 1（u = 0.25 时刻）互相穿过但端点刚好错开的情景
    local remA1, remB1, fx1 = run_pair(10.0, math.rad(-2.25), math.pi + math.rad(-2.25))
    assert.are.equal(0, remA1)
    assert.are.equal(0, remB1)
    assert.are.equal("blade_clash", fx1[1].type)
    assert.are.equal(1, fx1[1].subStep)

    -- 同样在 subStep 2（u = 0.75 时刻）交叉穿过也必须命中
    local remA2, remB2, fx2 = run_pair(10.0, math.rad(-6.75), math.pi + math.rad(-6.75))
    assert.are.equal(0, remA2)
    assert.are.equal(0, remB2)
    assert.are.equal("blade_clash", fx2[1].type)
    assert.are.equal(2, fx2[1].subStep)

    -- 非相交对照：相距 17.0m > 8.1 + 8.1 = 16.2m，必不命中
    local remA3, remB3, fx3 = run_pair(17.0, math.rad(-2.25), math.pi + math.rad(-2.25))
    assert.are.equal(20, remA3)
    assert.are.equal(20, remB3)
    assert.are.equal(0, #fx3)
  end)

  it("同子步多碰撞确定性伪随机 hash 连续 1000 帧无静态 ID 偏置（误差 < 5%）且对称可复现", function()
    -- 对称性检查：交换两对输入顺序 hash 值相同
    local h1 = Combat.clash_hash(10, 1, "p_001", 0, "p_999", 2)
    local h2 = Combat.clash_hash(10, 1, "p_999", 2, "p_001", 0)
    assert.are.equal(h1, h2)

    -- 同一玩家不同槽位对应产生不同 hash
    local h3 = Combat.clash_hash(10, 1, "p_001", 2, "p_999", 0)
    assert.are_not.equal(h1, h3)

    -- 连续 1000 帧：小 ID "p_001" 的某把刀同时与中 ID "p_050" 和大 ID "p_999" 碰撞（或三角同时碰撞）
    -- 若把 p_001 与 p_999 作为两个候选对先手竞争（比如共用 p_050 的同一把刀分别撞 p_001 和 p_999）
    -- p_001 优先与 p_999 优先的概率应接近 50% vs 50%（偏置 < 5%）
    local firstSmall = 0
    local trials = 1000
    for tick = 1, trials do
      local kSmall = Combat.clash_hash(tick, 1, "p_001", 0, "p_050", 0)
      local kLarge = Combat.clash_hash(tick, 1, "p_050", 0, "p_999", 0)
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
  local Stats = require("common.blade100.stats")
  local Runtime = require("server.blade100.runtime")

  it("D2 守恒扣减（1 耐久换 80 耐久剩 79）且同子步先碎的刀跳过后续碰撞", function()
    local state = Combat.new_state()
    local pA = {
      userId = "pA",
      state = Config.PLAYER_STATE.ALIVE,
      shieldEnd = 0.0,
      stats = { bladeCount = 1, bladeMaxDur = 80, bladeLength = 7.0, bodyRadius = 0.6 },
      blades = { 1 },
      anchor = Geometry.create_anchor(0.0, 0.0, math.rad(90)),
      reforgeEnd = 0.0,
    }
    local pB = {
      userId = "pB",
      state = Config.PLAYER_STATE.ALIVE,
      shieldEnd = 0.0,
      stats = { bladeCount = 1, bladeMaxDur = 80, bladeLength = 7.0, bodyRadius = 0.6 },
      blades = { 80 },
      anchor = Geometry.create_anchor(0.0, math.pi, math.rad(90)),
      reforgeEnd = 0.0,
    }
    local pC = {
      userId = "pC",
      state = Config.PLAYER_STATE.ALIVE,
      shieldEnd = 0.0,
      stats = { bladeCount = 1, bladeMaxDur = 80, bladeLength = 7.0, bodyRadius = 0.6 },
      blades = { 80 },
      anchor = Geometry.create_anchor(0.0, math.pi, math.rad(90)),
      reforgeEnd = 0.0,
    }

    local now = 1.0
    local tPrev = now - Config.FIXED_DT
    -- 将 pA(0,0) 刀指向 0°(范围 x∈[0.6,7.6], z=0)
    -- pB(2.0,-5.0) 刀指向 90°(x=2.0, z∈[-4.4,2.6]) 与 pA 交于 (2,0)
    -- pC(6.0, 5.0) 刀指向 270°(x=6.0, z∈[-2.6,4.4]) 与 pA 交于 (6,0)；pB 与 pC 平行相距 4m 绝不互撞
    pA.anchor = Geometry.create_anchor(tPrev, 0.0, math.rad(90))
    pB.anchor = Geometry.create_anchor(tPrev, math.pi * 0.5, math.rad(90))
    pC.anchor = Geometry.create_anchor(tPrev, math.pi * 1.5, math.rad(90))
    local snaps = {
      {
        player = pA, userId = "pA", x = 0.0, y = 2.0, z = 0.0,
        thetaPrev = 0.0,
        dTheta = pA.anchor.omegaRad * Config.FIXED_DT,
        rIn = 0.6, rOut = 7.6,
      },
      {
        player = pB, userId = "pB", x = 2.0, y = 2.0, z = -5.0,
        thetaPrev = math.pi * 0.5,
        dTheta = pB.anchor.omegaRad * Config.FIXED_DT,
        rIn = 0.6, rOut = 7.6,
      },
      {
        player = pC, userId = "pC", x = 6.0, y = 2.0, z = 5.0,
        thetaPrev = math.pi * 1.5,
        dTheta = pC.anchor.omegaRad * Config.FIXED_DT,
        rIn = 0.6, rOut = 7.6,
      },
    }

    local fx = {}
    local changed = Combat.step_blade_clash(state, snaps, 1, now, fx)
    assert.is_true(changed.pA)
    assert.are.equal(0, pA.blades[1])
    -- B 与 C 中按 hash 先与 A 碰撞的一把扣除 1 耐久剩 79，另一把因为 A 已碎裂而跳过（仍保持 80）
    assert.are.equal(159, pB.blades[1] + pC.blades[1])
    assert.is_true((pB.blades[1] == 79 and pC.blades[1] == 80) or (pB.blades[1] == 80 and pC.blades[1] == 79))
  end)

  it("任一方有无敌保护罩时不撞刀；无敌失效后撞刀按 D2 互扣、遵守 0.10s 冷却且碎刀保留物理缺口", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 42 })
    local rt = Runtime.new(host)

    rt:on_player_join("p1", "Alice")
    rt:on_player_join("p2", "Bob")

    local p1 = rt:get_player("p1")
    local p2 = rt:get_player("p2")
    local char1 = host:get_character("p1")
    local char2 = host:get_character("p2")

    -- 让 p1 通过标准升级接口升至 Lv2（20 耐久）
    Stats.apply_upgrade(p1, Config.UPGRADE_TYPE.BLADE_LEVEL, host.now())
    rt:_sync_player(p1, host.now())
    assert.are.equal(20, p1.stats.bladeMaxDur)

    -- 1) 无敌期间（t < 5.0s）：将两人放到相距 5.0m 且 0 号槽在 0 / pi 交叉的位置，推进 1 帧不得发生撞刀
    -- 先把时间推到 t = 4.0s（此时双方各自旋转了 360°，theta = 0 回到 +X，且仍有 1.0s 无敌罩）
    host:set_player_position("p1", -100.0, 2.0, 0.0)
    host:set_player_position("p2", 100.0, 2.0, 0.0)
    host:tick_frames(rt, 120, 1 / 30) -- t = 4.0s, theta = 0 (槽 0 指 +X, 槽 1 指 120°, 槽 2 指 240°)
    assert.is_true(char1.attrs.B_ShieldEnd > host.now())
    assert.is_true(char2.attrs.B_ShieldEnd > host.now())

    -- 放在 (0, 0) 与 (5.0, 0)，当 theta 转过约 60° 时槽位交错碰撞；无敌罩下均不得受损
    host:set_player_position("p1", 0.0, 2.0, 0.0)
    host:set_player_position("p2", 5.0, 2.0, 0.0)
    host:tick_frames(rt, 29, 1 / 30) -- 到 t = 4.9667s（总 149 帧），无敌罩仍在
    assert.same({ 20, 20, 20 }, p1.blades)
    assert.same({ 10, 10, 10 }, p2.blades)

    -- 2) 先拉开，走完第 150 帧让无敌失效（t = 5.0s），再在已知交汇角测试撞刀（t = 8.0s 时 theta = 0）
    host:set_player_position("p1", -100.0, 2.0, 0.0)
    host:set_player_position("p2", 100.0, 2.0, 0.0)
    host:tick_frames(rt, 91, 1 / 30) -- t = 8.0s，双方无敌皆为 0 且 base_theta 刚好是 0 rad!
    assert.are.equal(0.0, char1.attrs.B_ShieldEnd)
    assert.are.equal(0.0, char2.attrs.B_ShieldEnd)

    -- 在 t = 8.0s，baseTheta = 0：p1 槽 0 指向 +X (0 rad)，p2 的 3 刀在 0°, 120°, 240°
    -- 如果让 p2 转角与 p1 相差 pi（或者让 p1 槽 0 指向 +X、p2 在 (3.5, 0) 偏移一点使 p2 某把刀与 p1 槽 0 交叉）：
    -- 在 t = 8.0s 之后的一帧（theta 从 0° 转到 3°），把 p1 放 (0, 0)，p2 放 (4.0, -2.5)：
    -- p2 槽 2（240° -> dir = (-0.5, -0.866)）不对，槽 1（120° -> dir = (-0.5, +0.866)）从 (4.0, -2.5) 指向 (4 - 0.3..1.8, -2.5 + 0.52..3.12) = (3.7..2.2, -1.98..+0.62)，精准横穿 p1 槽 0 在 X∈[0.6, 3.6], Z≈0 的刀身！
    host:set_player_position("p1", 0.0, 2.0, 0.0)
    host:set_player_position("p2", 4.0, 2.0, -2.5)
    host:tick_frames(rt, 1, 1 / 30)

    -- p1(Lv2: 20耐) 槽0 应剩 10 耐久；p2(Lv1: 10耐) 槽1 应归零碎裂并在 B_Mask 留下缺口 (1 + 4 = 5)
    assert.same({ 10, 20, 20 }, p1.blades)
    assert.same({ 10, 0, 10 }, p2.blades)
    assert.are.equal(5, char2.attrs.B_Mask)
    assert.are.equal(3, char2.attrs.B_Count)

    -- 验证剩余存活槽位仍按原始 2π * slot / 3 保持角度缺口而不重排（槽 0 与槽 2 圆周角差仍为 120° 而非 180°）
    local angle0 = Geometry.slot_angle(Geometry.base_angle(p2.anchor, host.now()), 0, 3)
    local angle2 = Geometry.slot_angle(Geometry.base_angle(p2.anchor, host.now()), 2, 3)
    assert.is_near(2 * math.pi / 3, Geometry.angle_diff(angle0, angle2), 1e-6)

    -- 3) 另一把未碎的刀对在 0.10s 冷却验证：两把存活刀（比如 p1 槽 2 与 p2 槽 2）保持交叉位置 < 0.10s 内不二次碰撞
    -- 移动 p1 的槽 1（14耐）与 p2 的槽 0（10耐）刚相交但尚未碎的那种？
    -- 换个更直接的验证：p1 槽 0 剩 4 耐，立刻与新加入满血过无敌的 p3 槽 1 相撞 -> p1 槽 0 碎，p3 槽 1 剩 6 耐
    -- 但如果 p1 槽 1 (14耐) 先撞 p2 槽 0 (10耐)? No, 10会碎。让 p1 槽 0 (4耐) 刚跟 p2 撞时 p2 槽 1 碎了；
    -- 再建一个 Lv2 的 p3（14耐），让 p1 槽 1（14耐）在 t_hit 与 p3 槽 0（14耐）？14 vs 14 会同碎。
    -- 让 p1 升到 Lv3（20耐）？会回满刀！那让 p3 升到 Lv3（20耐），用 p1 槽 2（14耐）和 p3 槽 1（20耐）撞：p1 碎、p3 剩 6 耐！
    -- 我们先测 0.10s 冷却：把 p1 槽 1（14耐）放进 p3（Lv3, 20耐），第 1 帧撞后 p1 槽 1 碎？不对，要测**同一刀对**冷却需要两把刀都没碎！
    -- 设 p3 为 Lv3（20耐），但前面已经被削过？可以用 Lv3 (20耐) 撞 Lv2 (14耐) -> Lv3 剩 6 耐；
    -- 为了测试冷却期间不扣第二次，用 Lv4（27耐）vs Lv2（14耐）？No, Lv2 会碎。
    -- 最简单：p1 已有槽 0 (4耐)，p2 有槽 0 (10耐)。我们先不让槽 0 碎：
    -- 让 Lv3 p3 (20耐) 的槽 0 撞 Lv1 (10耐) -> p3 剩 10；或者让 p3 (Lv3, 20耐) 和 p4 (Lv3, 20耐) 中一个先撞过一次掉耐久剩 18? Wait: 20 - 10 = 10，20 - 14 = 6!
    -- Lv3 (20耐) 撞 Lv1 (10耐) -> Lv3 剩 10耐；另一个 Lv4 (27耐) 撞 Lv2 (14耐) -> Lv4 剩 13耐；然后 Lv3 剩 10耐 撞 Lv4 剩 13耐 -> Lv3 碎、Lv4 剩 3！
    -- 要两把刀**都没碎**然后测 0.10s 冷却，根本不可能同时“D2互扣后双方都 > 0”！！
    -- 等一下！！我刚发现了什么数学事实？！
    -- D2 模型：`loss = min(durA, durB)`，所以 `durA - loss` 和 `durB - loss` 中**至少有一个必然等于 0**！！
    -- 也就是说在 D2 下，两把刀只要相撞一次，**必有一把（或两把）归零碎裂**！
    -- 除非……在碎裂后立刻通过破冰/回刀修复了该槽位，或者保底重铸了 0 号槽位，在 0.10s 内又回到原位置才可能触发同一个 `(idA, slotA, idB, slotB)` 的 0.10s 冷却！
    -- 测这个太简单了：在 0.10s 内给 p2 `Stats.apply_upgrade(p2, Config.UPGRADE_TYPE.HEAL_ALL, host.now())` 回满槽 1（10耐），此时 `p1 槽0 (4耐)` 与 `p2 槽1 (10耐)` 在 `< 0.10s`（接下来的 2 帧）仍交叉位置时受 0.10s 冷却保护不得再撞！等到第 3 帧满 0.10s 时立即再次撞击，p1 槽 0 (4耐) 碎裂，p2 槽 1 剩 6 耐！
    Stats.apply_upgrade(p2, Config.UPGRADE_TYPE.HEAL_ALL, host.now())
    rt:_sync_player(p2, host.now())
    assert.same({ 10, 10, 10 }, p2.blades)

    -- 推进 2 帧（elapsed = 2/30 = 0.0667s < 0.10s）：即使把位置维持在交叉处仍受冷却保护不二次扣减
    -- 注意：为了确保第 3 帧时刀还在交叉处，保持刚相撞后的位置即可（仅转过 6°~9°，线段依然横穿）
    host:tick_frames(rt, 2, 1 / 30)
    assert.same({ 10, 20, 20 }, p1.blades)
    assert.same({ 10, 10, 10 }, p2.blades)

    -- 推进第 3 帧（elapsed = 3/30 = 0.10s），冷却到期，再次触发碰撞：p1 槽 0 (10耐) 与 p2 槽 1 (10耐) 同碎！
    host:tick_frames(rt, 1, 1 / 30)
    assert.same({ 0, 20, 20 }, p1.blades)
    assert.same({ 10, 0, 10 }, p2.blades)
    assert.are.equal(6, char1.attrs.B_Mask) -- 2 + 4 = 6（槽 0 缺口）
  end)
end)

describe("blade100 pvp body damage, hit guard, no-damage on broken blade & mutual kill (R-023~029, R-030)", function()
  local FakeHost = require("tests.support.fake_host")
  local Stats = require("common.blade100.stats")
  local Runtime = require("server.blade100.runtime")

  it("同帧阶段 2 碎裂的刀不再于阶段 3 伤害本体；存活刀伤人扣 bladeMaxDur 且不耗刀耐", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 42 })
    local rt = Runtime.new(host)

    rt:on_player_join("p1", "Alice")
    rt:on_player_join("p2", "Bob")
    local p1 = rt:get_player("p1")
    local p2 = rt:get_player("p2")

    -- 让 p2 升到 Lv2（14 耐），p1 保持 Lv1（10 耐）
    Stats.apply_upgrade(p2, Config.UPGRADE_TYPE.BLADE_LEVEL, host.now())
    rt:_sync_player(p2, host.now())

    -- 拉开并走完 8.0s（无敌均已过期且 baseTheta = 0 rad）
    host:set_player_position("p1", -100.0, 2.0, 0.0)
    host:set_player_position("p2", 100.0, 2.0, 0.0)
    host:tick_frames(rt, 240, 1 / 30) -- t = 8.0s

    -- p1 在 (0, 0)，p2 在 (2.8, 0.55)：
    -- p1 槽 0 (0°->3°) 本帧扫掠在坐标上经过 p2 本体 (半径0.6覆盖z∈[-0.05,1.15])，
    -- 但阶段 2 中 p2 槽 2 (240°, 14耐) 先在 (2.5, 0.03) 撞碎 p1 槽 0 (10耐)，
    -- 因此阶段 3 时 p1 槽 0 已碎，p2 必须保持满血 100 HP！
    host:set_player_position("p1", 0.0, 2.0, 0.0)
    host:set_player_position("p2", 2.8, 2.0, 0.55)
    host:tick_frames(rt, 1, 1 / 30)

    assert.are.equal(0, p1.blades[1])
    assert.are.equal(10, p2.blades[3])
    assert.are.equal(100, p2.health)
    assert.are.equal(100, host:get_character("p2").controller.health)

    -- 对照验证：把 p1 升至 Lv3（30 耐回满刀），再次在完全相同相对位置对撞（t=12.0s 时 baseTheta=0）：
    -- 此时 p1 槽 0 (30耐) 反过来打碎 p2 槽 2 (20耐) 后自身仍剩 10 耐存活，
    -- 因此阶段 3 存活刀命中 p2 本体扣 30 HP（剩 70），且刀碰人不额外消耗刀耐久（仍剩 10 耐）！
    Stats.apply_upgrade(p1, Config.UPGRADE_TYPE.BLADE_LEVEL, host.now())
    Stats.apply_upgrade(p1, Config.UPGRADE_TYPE.BLADE_LEVEL, host.now())
    rt:_sync_player(p1, host.now())
    assert.are.equal(30, p1.stats.bladeMaxDur)
    Stats.apply_upgrade(p2, Config.UPGRADE_TYPE.HEAL_ALL, host.now())
    rt:_sync_player(p2, host.now())

    host:set_player_position("p1", -100.0, 2.0, 0.0)
    host:set_player_position("p2", 100.0, 2.0, 0.0)
    host:tick_frames(rt, 119, 1 / 30) -- 1 + 119 = 120 帧 -> t = 12.0s, baseTheta = 0
    host:set_player_position("p1", 0.0, 2.0, 0.0)
    host:set_player_position("p2", 2.8, 2.0, 0.55)
    host:tick_frames(rt, 1, 1 / 30)

    assert.are.equal(10, p1.blades[1])
    assert.are.equal(0, p2.blades[3])
    assert.are.equal(70, p2.health)
    assert.are.equal(70, host:get_character("p2").controller.health)
  end)

  it("满配内战（Lv10=100攻 / 10刀 / 400 HP）10 刀位碰撞无越界且 400 HP 需 4 刀击杀", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 43 })
    local rt = Runtime.new(host)

    rt:on_player_join("atk", "MaxAtk")
    rt:on_player_join("def", "MaxDef")
    local atk = rt:get_player("atk")
    local def = rt:get_player("def")

    -- 双方全部升满至 Lv10（10刀/100攻/270°/7.5m/400HP）
    for _, p in ipairs({ atk, def }) do
      for _ = 1, 10 do
        Stats.apply_upgrade(p, Config.UPGRADE_TYPE.BLADE_LEVEL, host.now())
        Stats.apply_upgrade(p, Config.UPGRADE_TYPE.BLADE_COUNT, host.now())
        Stats.apply_upgrade(p, Config.UPGRADE_TYPE.BLADE_SPEED, host.now())
        Stats.apply_upgrade(p, Config.UPGRADE_TYPE.BLADE_LENGTH, host.now())
        Stats.apply_upgrade(p, Config.UPGRADE_TYPE.MAX_HEALTH, host.now())
      end
      p.shieldEnd = 0.0
      rt:_sync_player(p, host.now())
    end

    assert.are.equal(10, atk.stats.bladeCount)
    assert.are.equal(100, atk.stats.bladeMaxDur)
    assert.are.equal(400, def.stats.maxHealth)
    assert.are.equal(1023, host:get_character("atk").attrs.B_Mask)

    -- 1) 双方 10 刀交错对撞 1 帧无越界、发生正常碎刀并同步有效 10 位 bitmask
    host:set_player_position("atk", 0.0, 2.0, 0.0)
    host:set_player_position("def", 12.0, 2.0, 0.0)
    host:tick_frames(rt, 1, 1 / 30)
    local maskAtk = host:get_character("atk").attrs.B_Mask
    local maskDef = host:get_character("def").attrs.B_Mask
    assert.is_true(maskAtk >= 0 and maskAtk <= 1023)
    assert.is_true(maskDef >= 0 and maskDef <= 1023)

    -- 2) 验证 400 HP 面对 Lv10 单刀 100 攻需精确 4 刀击杀（遵守 0.25s 受击保护窗）
    Stats.refill_blades(atk)
    def.blades = { 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 }
    def.health = 400
    rt:_sync_player(atk, host.now())
    rt:_sync_player(def, host.now())

    local expectedHpAfterHit = { 300, 200, 100, 0 }
    for hitIdx = 1, 4 do
      local ang = Geometry.base_angle(atk.anchor, host.now() + 1 / 60)
      host:set_player_position("atk", 0.0, 2.0, 0.0)
      host:set_player_position("def", 3.0 * math.cos(ang), 2.0, 3.0 * math.sin(ang))
      host:tick_frames(rt, 1, 1 / 30)
      assert.are.equal(expectedHpAfterHit[hitIdx], def.health)
      if hitIdx < 4 then
        assert.are.equal(Config.PLAYER_STATE.ALIVE, def.state)
        -- 拉开 8 帧超过 0.25s 受击保护窗
        host:set_player_position("def", -150.0, 2.0, -150.0)
        host:tick_frames(rt, 8, 1 / 30)
      else
        assert.are.equal(Config.PLAYER_STATE.DEAD, def.state)
        assert.are.equal(1, atk.killCount)
      end
    end
  end)

  it("0.25s 同攻击者受击保护与多攻击者独立伤害结算；无敌保护罩不伤人也不受伤", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 42 })
    local rt = Runtime.new(host)

    rt:on_player_join("atk1", "A1")
    rt:on_player_join("atk2", "A2")
    rt:on_player_join("vic", "Victim")

    local vic = rt:get_player("vic")
    local charVic = host:get_character("vic")

    -- t = 8.0s 无敌均失效，所有人 baseTheta = 0；清除 vic 的刀以专注测试纯刀碰人本体与受击保护
    host:set_player_position("atk1", -100.0, 2.0, 0.0)
    host:set_player_position("atk2", -120.0, 2.0, 0.0)
    host:set_player_position("vic", 100.0, 2.0, 0.0)
    host:tick_frames(rt, 240, 1 / 30)
    vic.blades = { 0, 0, 0 }

    -- atk1 站在 (-2.0, 0)，vic 站在 (0.0, 0.3)，atk1 槽 0 (0°->3°) 扫中 vic 本体扣 10 血 (100->90) 且不耗刀耐
    host:set_player_position("atk1", -2.0, 2.0, 0.0)
    host:set_player_position("vic", 0.0, 2.0, 0.3)
    host:set_player_position("atk2", 100.0, 2.0, 0.0)
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(90, vic.health)
    assert.are.equal(90, charVic.controller.health)
    assert.same({ 10, 10, 10 }, rt:get_player("atk1").blades)

    -- 接下来 2 帧仍在 0.25s 保护期内（累计 3/30 = 0.10s < 0.25s）：即使把 vic 保持在 atk1 扫掠区内仍不掉血
    host:set_player_position("vic", 2.0 * math.cos(math.rad(4.5)) - 2.0, 2.0, 2.0 * math.sin(math.rad(4.5)))
    host:tick_frames(rt, 2, 1 / 30)
    assert.are.equal(90, vic.health)

    -- 同一保护窗内由第 2 个攻击者 atk2 命中 vic：不同攻击者独立计时，立即扣 10 血 (90->80)
    host:set_player_position("atk1", -100.0, 2.0, 0.0)
    local ang = math.rad(10)
    host:set_player_position("atk2", -2.0 * math.cos(ang), 2.0, -2.0 * math.sin(ang))
    host:set_player_position("vic", 0.0, 2.0, 0.0)
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(80, vic.health)

    -- 推进至满 0.25s 之后（距首次命中 atk1 共 8 帧 = 0.2667s >= 0.25s），atk1 保护到期，再次命中扣 10 血 (80->70)
    host:set_player_position("atk2", 100.0, 2.0, 0.0)
    host:tick_frames(rt, 4, 1 / 30)
    local ang8 = math.rad(90 * (8.0 + 8 / 30))
    host:set_player_position("atk1", -2.0 * math.cos(ang8), 2.0, -2.0 * math.sin(ang8))
    host:set_player_position("vic", 0.0, 2.0, 0.0)
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(70, vic.health)

    -- 若给 atk1 施加无敌保护罩（道具 7），atk1 不可伤害 vic；若给 vic 施加无敌保护罩，atk2 不可伤害 vic
    Stats.apply_upgrade(rt:get_player("atk1"), Config.UPGRADE_TYPE.SHIELD, host.now())
    rt:_sync_player(rt:get_player("atk1"), host.now())
    host:tick_frames(rt, 8, 1 / 30)
    local angShield = Geometry.base_angle(rt:get_player("atk1").anchor, host.now() + 1 / 60)
    host:set_player_position("atk1", -2.0 * math.cos(angShield), 2.0, -2.0 * math.sin(angShield))
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(70, vic.health)

    Stats.apply_upgrade(vic, Config.UPGRADE_TYPE.SHIELD, host.now())
    rt:_sync_player(vic, host.now())
    local angVicShield = Geometry.base_angle(rt:get_player("atk2").anchor, host.now() + 1 / 60)
    host:set_player_position("atk2", -2.0 * math.cos(angVicShield), 2.0, -2.0 * math.sin(angVicShield))
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(70, vic.health)
  end)

  it("延迟扣血在双方同帧生命归零时判定为双杀，各自 killCount + 1 并进入 Dead 状态清理增益控制", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 42 })
    local rt = Runtime.new(host)

    -- p1 于 t=0 加入（t=8.0s 时 baseTheta = 0 rad）
    rt:on_player_join("p1", "Alice")
    host:set_player_position("p1", -100.0, 2.0, 0.0)
    host:tick_frames(rt, 60, 1 / 30) -- 推进到 t = 2.0s

    -- p2 于 t=2.0s 加入（比 p1 晚 2s -> 90°/s 下相位永远与 p1 相差 180° = pi）
    rt:on_player_join("p2", "Bob")
    host:set_player_position("p2", 100.0, 2.0, 0.0)
    host:tick_frames(rt, 180, 1 / 30) -- 推进到 t = 8.0s，双方无敌均过期

    local p1 = rt:get_player("p1")
    local p2 = rt:get_player("p2")
    -- 将两人削至残血 10 HP，只保留各自槽 0 避免侧面备用槽位交叉格挡，并挂上减速/眩晕验证死亡清状态
    p1.health = 10
    p2.health = 10
    p1.blades = { 10, 0, 0 }
    p2.blades = { 10, 0, 0 }
    p1.slowEnd = host.now() + 5.0
    p2.stunEnd = host.now() + 3.0
    rt:_sync_player(p1, host.now())
    rt:_sync_player(p2, host.now())

    -- 站在 (0, +0.25) 与 (2.5, -0.25)：p1 槽0 向 +X 扫过 p2 本体，p2 槽0 向 -X 扫过 p1 本体，且两刀平行不互撞！
    host:set_player_position("p1", 0.0, 2.0, 0.25)
    host:set_player_position("p2", 2.5, 2.0, -0.25)
    host:tick_frames(rt, 1, 1 / 30)

    -- 双方同帧归零判定为双杀！
    assert.are.equal(0, p1.health)
    assert.are.equal(0, p2.health)
    assert.are.equal(1, p1.killCount)
    assert.are.equal(1, p2.killCount)
    assert.are.equal(Config.PLAYER_STATE.DEAD, p1.state)
    assert.are.equal(Config.PLAYER_STATE.DEAD, p2.state)

    -- 死亡状态清理增益控制并隐藏刀阵（B_State = Dead, B_Mask = 0, visible = false）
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

    -- 校验 FX 广播了双杀事件
    local lastBatch = host:get_fx_batches()[#host:get_fx_batches()]
    local killEvents = 0
    for _, ev in ipairs(lastBatch) do
      if ev.type == "player_kill" then
        killEvents = killEvents + 1
        assert.is_true(ev.isDoubleKill)
      end
    end
    assert.are.equal(2, killEvents)
  end)
end)

describe("blade100 zero-blade reforge & cancellation (R-014)", function()
  local FakeHost = require("tests.support.fake_host")
  local Stats = require("common.blade100.stats")
  local Runtime = require("server.blade100.runtime")

  it("0 刀存活自动开启 3.0s 保底重铸，到期在 0 号槽再生 1 把当前等级满耐久刀", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 42 })
    local rt = Runtime.new(host)

    rt:on_player_join("p1", "Alice")
    rt:on_player_join("p2", "Bob")
    local p1 = rt:get_player("p1")
    local p2 = rt:get_player("p2")
    local char1 = host:get_character("p1")

    -- p1 升至 Lv2 (14 耐)，p2 升至 Lv3 (20 耐)，只保留 p1 槽 1 有 1 把刀等待撞碎归零
    Stats.apply_upgrade(p1, Config.UPGRADE_TYPE.BLADE_LEVEL, host.now())
    Stats.apply_upgrade(p2, Config.UPGRADE_TYPE.BLADE_LEVEL, host.now())
    Stats.apply_upgrade(p2, Config.UPGRADE_TYPE.BLADE_LEVEL, host.now())
    p1.blades = { 10, 0, 0 }
    rt:_sync_player(p1, host.now())
    rt:_sync_player(p2, host.now())

    -- 推进到 t = 8.0s 无敌失效且 baseTheta = 0
    host:set_player_position("p1", -100.0, 2.0, 0.0)
    host:set_player_position("p2", 100.0, 2.0, 0.0)
    host:tick_frames(rt, 240, 1 / 30)

    -- 撞碎 p1 最后 1 把刀，使其归零进入保底重铸
    host:set_player_position("p1", 0.0, 2.0, 0.0)
    host:set_player_position("p2", 4.0, 2.0, -2.5)
    host:tick_frames(rt, 1, 1 / 30)
    local reforgeStart = host.now()

    assert.are.equal(0, char1.attrs.B_Mask)
    assert.same({ 0, 0, 0 }, p1.blades)
    assert.is_near(reforgeStart + 3.0, char1.attrs.B_ReforgeEnd, 1e-6)

    -- 拉开两人避免干扰；推进 89 帧（2.9667s < 3.0s）仍为 0 刀
    host:set_player_position("p1", -100.0, 2.0, 0.0)
    host:tick_frames(rt, 89, 1 / 30)
    assert.are.equal(0, char1.attrs.B_Mask)
    assert.same({ 0, 0, 0 }, p1.blades)

    -- 第 90 帧（满 3.0s），0 号槽再生 1 把 Lv2 满耐久刀 (20 耐)，其余槽位仍为 0 (B_Mask = 1)
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(1, char1.attrs.B_Mask)
    assert.same({ 20, 0, 0 }, p1.blades)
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

    -- 推进至 8.0s 无敌过期
    host:set_player_position("p1", -100.0, 2.0, 0.0)
    host:set_player_position("p2", 100.0, 2.0, 0.0)
    host:tick_frames(rt, 240, 1 / 30)

    -- 让 p1 全部刀碎裂触发重铸
    p1.blades = { 10, 0, 0 }
    Stats.apply_upgrade(p2, Config.UPGRADE_TYPE.BLADE_LEVEL, host.now())
    rt:_sync_player(p1, host.now())
    rt:_sync_player(p2, host.now())
    host:set_player_position("p1", 0.0, 2.0, 0.0)
    host:set_player_position("p2", 4.0, 2.0, -2.5)
    host:tick_frames(rt, 1, 1 / 30)
    assert.is_true(char1.attrs.B_ReforgeEnd > host.now())

    -- 情况 A：1 秒后通过升级回刀，立即取消重铸并回满全刀
    host:set_player_position("p1", -100.0, 2.0, 0.0)
    host:tick_frames(rt, 30, 1 / 30)
    Stats.apply_upgrade(p1, Config.UPGRADE_TYPE.HEAL_ALL, host.now())
    rt:_sync_player(p1, host.now())
    assert.are.equal(0.0, char1.attrs.B_ReforgeEnd)
    assert.are.equal(7, char1.attrs.B_Mask)

    -- 情况 B：再次碎至 0 刀开启重铸后被 p2 击杀进入 Dead，重铸取消且过 3.0s 仍保持 Dead 无刀
    host:tick_frames(rt, 80, 1 / 30) -- 等到 t=12.0s 附近（准确推至 12.0s 方便定位）
    while math.abs((host.now() % 4.0)) > 0.02 do
      host:tick_frames(rt, 1, 1 / 30)
    end
    p1.blades = { 10, 0, 0 }
    p1.health = 10
    Stats.apply_upgrade(p2, Config.UPGRADE_TYPE.HEAL_ALL, host.now())
    rt:_sync_player(p1, host.now())
    rt:_sync_player(p2, host.now())

    -- 下一帧 p1 刀先碎触发重铸或直接被 p2 砍死（分两步：先撞碎触发重铸，再被砍死）
    host:set_player_position("p1", 0.0, 2.0, 0.0)
    host:set_player_position("p2", 4.0, 2.0, -2.5)
    host:tick_frames(rt, 1, 1 / 30)
    assert.is_true(char1.attrs.B_ReforgeEnd > host.now())

    -- 移动 p1 到 p2 当前槽 0 扫描线前被击杀
    local angP2 = Geometry.base_angle(p2.anchor, host.now() + 1 / 60)
    host:set_player_position("p1", 4.0 + 2.0 * math.cos(angP2), 2.0, -2.5 + 2.0 * math.sin(angP2))
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(Config.PLAYER_STATE.DEAD, p1.state)
    assert.are.equal(0.0, char1.attrs.B_ReforgeEnd)

    -- 经过 3.5s 后仍为 Dead 且 0 刀（绝不重生出刀）
    host:tick_frames(rt, 105, 1 / 30)
    assert.are.equal(Config.PLAYER_STATE.DEAD, p1.state)
    assert.are.equal(0, char1.attrs.B_Mask)
  end)
end)

describe("blade100 soul orb drop, expiry, pickup & tie-break (R-029a)", function()
  local FakeHost = require("tests.support.fake_host")
  local Stats = require("common.blade100.stats")
  local Runtime = require("server.blade100.runtime")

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
    host:set_player_position("killer", -100.0, 2.0, 0.0)
    host:tick_frames(rt, 60, 1 / 30) -- t=2.0

    rt:on_player_join("vic", "V")
    host:set_player_position("vic", 195.0, 2.0, -192.0)
    host:tick_frames(rt, 180, 1 / 30) -- t=8.0, 双方无敌过期，killer 相位 0°，vic 相位 180°

    local vic = rt:get_player("vic")
    vic.runStats.lv = 1
    vic.health = 10
    vic.blades = { 0, 0, 0 }
    -- 把 killer 放在安全区边外 (193.0, -192.0) 一刀斩杀位于 (195.0, -192.0) 的 vic
    host:set_player_position("killer", 193.0, 2.0, -192.0)
    host:set_player_position("vic", 195.0, 2.0, -192.0)
    host:tick_frames(rt, 1, 1 / 30)

    assert.are.equal(Config.PLAYER_STATE.DEAD, vic.state)
    assert.are.equal(1, rt:get_player("killer").killCount)

    local drops = host:get_world_drops()
    assert.are.equal(1, count_map(drops))
    local _, drop = next(drops)
    assert.is_true(Geometry.is_in_safe_zone(drop.x, drop.z))

    -- 移开 killer；24.9s (749 帧) 仍在场，满 25.0s (第 750 帧) 自动销毁
    host:set_player_position("killer", -100.0, 2.0, 0.0)
    host:tick_frames(rt, 749, 1 / 30)
    assert.are.equal(1, count_map(host:get_world_drops()))
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(0, count_map(host:get_world_drops()))
  end)

  it("0 刀玩家度过防瞬吸后本体圆触碰拾取掉落物取消重铸并回满全刀，刀锋不吸取且满上限转化 +30 HP", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 42 })
    local rt = Runtime.new(host)

    rt:on_player_join("killer", "K")
    rt:on_player_join("vic", "V")
    rt:on_player_join("picker", "P")
    host:set_player_position("killer", -100.0, 2.0, 0.0)
    host:set_player_position("vic", 100.0, 2.0, 0.0)
    host:set_player_position("picker", -120.0, 2.0, 0.0)
    host:tick_frames(rt, 240, 1 / 30) -- t = 8.0s 无敌失效

    local vic = rt:get_player("vic")
    vic.runStats.lv = 1
    vic.health = 10
    vic.blades = { 0, 0, 0 }
    host:set_player_position("killer", 48.0, 2.0, 0.0)
    host:set_player_position("vic", 50.0, 2.0, 0.0)
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(1, count_map(host:get_world_drops()))
    local _, drop1 = next(host:get_world_drops())

    -- 让 picker 为 0 刀且正在重铸，度过 0.35s 击杀防瞬吸后移至距掉落物 1.7m (<= 1.8m) 本体触碰拾取
    local picker = rt:get_player("picker")
    picker.blades = { 0, 0, 0 }
    picker.reforgeEnd = host.now() + 2.5
    rt:_sync_player(picker, host.now())

    host:set_player_position("killer", -100.0, 2.0, 0.0)
    host:tick_frames(rt, 12, 1 / 30) -- 0.40s > 0.35s
    host:set_player_position("picker", drop1.x + 1.7, 2.0, drop1.z)
    host:tick_frames(rt, 1, 1 / 30)

    assert.are.equal(0, count_map(host:get_world_drops()))
    assert.are.equal(2, picker.stats.bladeLevel)
    assert.same({ 20, 20, 20 }, picker.blades)
    assert.are.equal(0.0, picker.reforgeEnd)
    assert.are.equal(7, host:get_character("picker").attrs.B_Mask)

    -- 升至满级 Lv10 后验证：刀锋距离 3.0m 不吸取，本体靠近 <= 1.8m 拾取并触发满级转 +30 HP
    for _ = 1, 8 do
      Stats.apply_upgrade(picker, Config.UPGRADE_TYPE.BLADE_LEVEL, host.now())
    end
    picker.health = 60
    picker.blades[2] = 0
    rt:_sync_player(picker, host.now())

    rt:on_player_join("vic2", "V2")
    local v2 = rt:get_player("vic2")
    v2.shieldEnd = 0.0
    v2.runStats.lv = 1
    v2.health = 10
    v2.blades = { 0, 0, 0 }
    local angK = Geometry.base_angle(rt:get_player("killer").anchor, host.now() + 1 / 60)
    host:set_player_position("killer", -2.0 * math.cos(angK), 2.0, -2.0 * math.sin(angK))
    host:set_player_position("vic2", 0.0, 2.0, 0.0)
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(1, count_map(host:get_world_drops()))
    local _, drop2 = next(host:get_world_drops())

    -- 推进过防瞬吸期：放在 3.0m 处即使刀锋扫过也不吸取
    host:set_player_position("killer", -100.0, 2.0, 0.0)
    host:tick_frames(rt, 12, 1 / 30)
    local angP = Geometry.base_angle(picker.anchor, host.now() + 1 / 60)
    host:set_player_position("picker", drop2.x - 3.0 * math.cos(angP), 2.0, drop2.z - 3.0 * math.sin(angP))
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(1, count_map(host:get_world_drops()))

    -- 本体靠近至 1.0m 内拾取 -> 满级转 +30 HP（60 + 30 = 90）且修满全刀
    host:set_player_position("picker", drop2.x + 1.0, 2.0, drop2.z)
    host:tick_frames(rt, 1, 1 / 30)

    assert.are.equal(0, count_map(host:get_world_drops()))
    assert.are.equal(90, picker.health) -- 60 + 30（D7 满级溢出转 +30 HP）
    assert.same({ 100, 100, 100 }, picker.blades) -- M3 线性满级耐久 100
  end)

  it("同帧多人本体触碰同一世界掉落物时优先归属距离最近者，距离相等按 UserId 字典序裁决", function()
    -- 1) 距离最近优先：u_alpha 在 1.5m，u_beta 在 1.0m -> 归属 u_beta
    local host1 = FakeHost.new({ start_time = 0.0, seed = 42 })
    local rt1 = Runtime.new(host1)
    rt1:on_player_join("killer", "K")
    rt1:on_player_join("vic", "V")
    rt1:on_player_join("u_alpha", "A")
    rt1:on_player_join("u_beta", "B")
    host1:set_player_position("killer", -100.0, 2.0, 0.0)
    host1:set_player_position("vic", 100.0, 2.0, 0.0)
    host1:set_player_position("u_alpha", -120.0, 2.0, 0.0)
    host1:set_player_position("u_beta", -140.0, 2.0, 0.0)
    host1:tick_frames(rt1, 240, 1 / 30)

    local v1 = rt1:get_player("vic")
    v1.runStats.lv = 1
    v1.health = 10
    v1.blades = { 0, 0, 0 }
    host1:set_player_position("killer", -2.0, 2.0, 0.0)
    host1:set_player_position("vic", 0.0, 2.0, 0.0)
    host1:tick_frames(rt1, 1, 1 / 30)
    assert.are.equal(1, count_map(host1:get_world_drops()))
    local _, d1 = next(host1:get_world_drops())

    host1:set_player_position("killer", -100.0, 2.0, 0.0)
    host1:tick_frames(rt1, 12, 1 / 30) -- 度过 0.35s 锁定期
    host1:set_player_position("u_alpha", d1.x - 1.5, 2.0, d1.z)
    host1:set_player_position("u_beta", d1.x + 1.0, 2.0, d1.z)
    host1:tick_frames(rt1, 1, 1 / 30)

    assert.are.equal(0, count_map(host1:get_world_drops()))
    assert.are.equal(2, rt1:get_player("u_beta").stats.bladeLevel)
    assert.are.equal(1, rt1:get_player("u_alpha").stats.bladeLevel)

    -- 2) 距离相等（均距掉落物 1.2m）按 UserId 字典序裁决：u_alpha 先于 u_beta
    local host2 = FakeHost.new({ start_time = 0.0, seed = 42 })
    local rt2 = Runtime.new(host2)
    rt2:on_player_join("killer", "K")
    rt2:on_player_join("vic", "V")
    rt2:on_player_join("u_beta", "B")
    rt2:on_player_join("u_alpha", "A")
    host2:set_player_position("killer", -100.0, 2.0, 0.0)
    host2:set_player_position("vic", 100.0, 2.0, 0.0)
    host2:set_player_position("u_beta", -120.0, 2.0, 0.0)
    host2:set_player_position("u_alpha", -140.0, 2.0, 0.0)
    host2:tick_frames(rt2, 240, 1 / 30)

    local v2 = rt2:get_player("vic")
    v2.runStats.lv = 1
    v2.health = 10
    v2.blades = { 0, 0, 0 }
    host2:set_player_position("killer", -2.0, 2.0, 0.0)
    host2:set_player_position("vic", 0.0, 2.0, 0.0)
    host2:tick_frames(rt2, 1, 1 / 30)
    assert.are.equal(1, count_map(host2:get_world_drops()))
    local _, d2 = next(host2:get_world_drops())

    host2:set_player_position("killer", -100.0, 2.0, 0.0)
    host2:tick_frames(rt2, 12, 1 / 30)
    host2:set_player_position("u_beta", d2.x + 1.2, 2.0, d2.z)
    host2:set_player_position("u_alpha", d2.x - 1.2, 2.0, d2.z)
    host2:tick_frames(rt2, 1, 1 / 30)

    assert.are.equal(0, count_map(host2:get_world_drops()))
    assert.are.equal(2, rt2:get_player("u_alpha").stats.bladeLevel)
    assert.are.equal(1, rt2:get_player("u_beta").stats.bladeLevel)
  end)
end)

describe("blade100 client gap sync, combat FX feedback, soul orb rendering & SeHost wiring", function()
  local FakeHost = require("tests.support.fake_host")
  local Protocol = require("common.blade100.protocol")
  local Stats = require("common.blade100.stats")
  local Runtime = require("server.blade100.runtime")
  local BladeRenderer = require("client.blade100.blade_renderer")
  local HudController = require("client.blade100.hud_controller")
  local SeHost = require("server.blade100.se_host")

  it("客户端渲染器依据服务端同步 B_Mask 实时隐藏碎裂刀槽并保持其余槽位角度缺口，同时 60m 视距池化渲染灵魂球", function()
    -- 先通过真实 Runtime 跑出一场碎刀（槽 1 碎裂 -> mask = 5）
    local sHost = FakeHost.new({ start_time = 0.0, seed = 42 })
    local rt = Runtime.new(sHost)
    rt:on_player_join("p1", "Alice")
    rt:on_player_join("p2", "Bob")
    local p1 = rt:get_player("p1")
    local p2 = rt:get_player("p2")
    Stats.apply_upgrade(p1, Config.UPGRADE_TYPE.BLADE_LEVEL, sHost.now())
    sHost:set_player_position("p1", -100.0, 2.0, 0.0)
    sHost:set_player_position("p2", 100.0, 2.0, 0.0)
    sHost:tick_frames(rt, 240, 1 / 30)
    sHost:set_player_position("p1", 0.0, 2.0, 0.0)
    sHost:set_player_position("p2", 4.0, 2.0, -2.5)
    sHost:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(5, sHost:get_character("p2").attrs.B_Mask)

    -- 构造客户端渲染宿主接收服务端同步属性与灵魂球
    local now = sHost.now()
    local nextBladeId, nextOrbId = 0, 0
    local createdBlades, createdOrbs = {}, {}
    local orbInputs = {
      { id = "soul_1", x = 10.0, y = 2.0, z = 0.0 },
      { id = "soul_far", x = 90.0, y = 2.0, z = 0.0 },
    }
    local snapshots = {
      {
        userId = "p2",
        x = 4.0,
        y = 2.0,
        z = -2.5,
        attrs = sHost:get_character("p2").attrs,
      },
    }

    local cHost = {
      get_server_time = function() return now end,
      get_local_position = function() return 0.0, 2.0, 0.0 end,
      get_player_render_inputs = function() return snapshots end,
      get_soul_orb_render_inputs = function() return orbInputs end,
      create_blade_unit = function()
        nextBladeId = nextBladeId + 1
        local u = { id = nextBladeId, visible = false, lastSpec = nil }
        createdBlades[#createdBlades + 1] = u
        return u
      end,
      update_blade_unit = function(u, spec) u.visible = true; u.lastSpec = spec end,
      hide_blade_unit = function(u) u.visible = false end,
      create_soul_orb_unit = function()
        nextOrbId = nextOrbId + 1
        local u = { id = nextOrbId, visible = false, lastSpec = nil }
        createdOrbs[#createdOrbs + 1] = u
        return u
      end,
      update_soul_orb_unit = function(u, spec) u.visible = true; u.lastSpec = spec end,
      hide_soul_orb_unit = function(u) u.visible = false end,
    }

    local renderer = BladeRenderer.new(cHost)
    renderer:on_frame()

    -- 仅渲染槽 0 与槽 2，槽 1 保持物理缺口且两把存活刀圆周角差为 120°
    local visibleBlades = {}
    for _, u in ipairs(createdBlades) do
      if u.visible then
        visibleBlades[#visibleBlades + 1] = u.lastSpec
      end
    end
    assert.are.equal(2, #visibleBlades)
    local bySlot = {}
    for _, spec in ipairs(visibleBlades) do
      bySlot[spec.slot] = spec
    end
    assert.is_not_nil(bySlot[0])
    assert.is_nil(bySlot[1])
    assert.is_not_nil(bySlot[2])
    assert.is_near(2 * math.pi / 3, Geometry.angle_diff(bySlot[0].theta, bySlot[2].theta), 1e-6)

    -- 灵魂球：仅在 60m 视距内创建 1 个（soul_far 超距不创建），且移出后池化隐藏复用
    assert.are.equal(1, #createdOrbs)
    assert.is_true(createdOrbs[1].visible)
    assert.are.equal("soul_1", createdOrbs[1].lastSpec.id)
    assert.is_true(createdOrbs[1].lastSpec.glow)

    orbInputs = {}
    renderer:on_frame()
    assert.is_false(createdOrbs[1].visible)
    orbInputs = { { id = "soul_2", x = 5.0, y = 2.0, z = 0.0 } }
    renderer:on_frame()
    assert.are.equal(1, #createdOrbs)
    assert.is_true(createdOrbs[1].visible)
    assert.are.equal("soul_2", createdOrbs[1].lastSpec.id)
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
        { type = "player_kill", killerId = "p1", victimId = "p2", isDoubleKill = true },
        { type = "soul_orb_pickup", userId = "p1", dropId = "blade_speed", overflow = false },
      },
    })

    assert.are.equal(6, #fxLog)
    assert.are.equal(5, #tips)
    assert.matches("重铸", tips[1].msg)
    assert.matches("重铸完成", tips[2].msg)
    assert.matches("14", tips[3].msg)
    assert.matches("双杀", tips[4].msg)
    assert.matches("灵魂强化球", tips[5].msg)
  end)

  it("SeHost 正确创建、更新与销毁灵魂强化球 RenderUnit", function()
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
    host.upsert_soul_orb("soul_1", 12.0, 2.0, -8.0)
    assert.are.equal(1, #created)
    assert.are.equal("RenderUnit", created[1].unitType)
    assert.are.equal("SoulOrb_soul_1", created[1].props.Name)
    assert.is_true(created[1].attrs.B_SoulOrb)
    assert.are.equal("soul_1", created[1].attrs.B_SoulOrbId)

    host.remove_soul_orb("soul_1")
    assert.is_true(created[1].destroyed)
  end)
end)

describe("blade100 Round 2B: 子步 1 碎刀剔除与槽位紧凑复用、flatPairsBuf 等价与双路径兼容", function()
  local function make_clash_player(uid, blades, maxDur)
    return {
      userId = uid,
      state = Config.PLAYER_STATE.ALIVE,
      shieldEnd = 0.0,
      stats = {
        bladeCount = #blades,
        bladeMaxDur = maxDur or 50,
        bladeLength = 7.0,
        bodyRadius = 0.6,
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
      y = 2.0,
      z = z,
      thetaPrev = thetaPrev,
      dTheta = dTheta,
      rIn = 0.6,
      rOut = rOut or 7.6,
    }
  end

  it("子步 1 前置槽位碎刀后不参与子步 2，紧凑存活槽位保留精确槽位号、冷却键与耐久守恒，且不跨 tick 泄漏", function()
    local state = Combat.new_state()
    local now = 10.0

    -- pA 双刀：槽 0 仅 1 耐（将在子步 1 撞碎），槽 1 有 50 耐（将在子步 2 撞碎 pD）
    local pA = make_clash_player("pA", { 1, 50 }, 50)
    local pB = make_clash_player("pB", { 40 }, 40)
    local pC = make_clash_player("pC", { 30 }, 30)
    local pD = make_clash_player("pD", { 20 }, 20)

    local snapA = make_snap(pA, 0.0, 0.0, math.rad(-1.5), math.rad(6.0), 7.6)
    local snapB = make_snap(pB, 3.0, -3.0, math.rad(88.5), math.rad(6.0), 7.6)
    local snapC = make_snap(pC, 6.0, 3.0, math.rad(267.0), math.rad(4.0), 2.75)
    local snapD = make_snap(pD, -6.0, -3.0, math.rad(87.0), math.rad(4.0), 2.75)

    local fx = {}
    local changed = Combat.step_blade_clash(state, { snapA, snapB, snapC, snapD }, 1, now, fx)

    assert.is_true(changed.pA)
    assert.is_true(changed.pB)
    assert.is_nil(changed.pC)
    assert.is_true(changed.pD)

    -- 槽 0 在子步 1 碎裂归零；pC 未在子步 2 被已碎的槽 0 二次命中；槽 1 在子步 2 与 pD 互扣 20
    assert.are.equal(0, pA.blades[1])
    assert.are.equal(30, pA.blades[2])
    assert.are.equal(39, pB.blades[1])
    assert.are.equal(30, pC.blades[1])
    assert.are.equal(0, pD.blades[1])

    -- D2 总耐久守恒：141 - (1*2 + 20*2) = 99
    local totalDur = pA.blades[1] + pA.blades[2] + pB.blades[1] + pC.blades[1] + pD.blades[1]
    assert.are.equal(99, totalDur)

    -- 验证 FX 中子步 2 碰撞精确记录的是 pA 槽位 1（而非紧凑后的数组索引 0）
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

    -- 0.05s (< 0.10s) 内修复 pD 并按相同子步位置重试：精确命中 (pA slot 1, pD slot 0) 冷却保护不得再扣
    pD.blades[1] = 20
    Combat.step_blade_clash(state, { snapA, snapD }, 2, now + 0.05, {})
    assert.are.equal(30, pA.blades[2])
    assert.are.equal(20, pD.blades[1])

    -- 同在 tick 2 修复 pA 槽 0 (10耐)：因上一帧子步 1 碎刀标记不得跨 tick 泄漏，且 pA 槽 0 与 pC 无冷却，应正常在子步 2 相撞
    pA.blades[1] = 10
    Combat.step_blade_clash(state, { snapA, snapC }, 2, now + 0.05, {})
    assert.are.equal(0, pA.blades[1])
    assert.are.equal(20, pC.blades[1])

    -- 满 0.15s (>= 0.10s) 后 (pA slot 1, pD slot 0) 冷却到期恢复碰撞
    Combat.step_blade_clash(state, { snapA, snapD }, 3, now + 0.15, {})
    assert.are.equal(10, pA.blades[2])
    assert.are.equal(0, pD.blades[1])
  end)

  it("collect_neighbor_pairs_flat 支持高度差过滤、护盾过滤、SpatialGrid 复用与 snapCount 失配回退", function()
    local now = 10.0
    local p1 = make_clash_player("u1", { 20 }, 20)
    local p2 = make_clash_player("u2", { 20 }, 20)
    local p3 = make_clash_player("u3", { 20 }, 20)
    p3.shieldEnd = now + 2.0 -- 护盾激活
    local p4 = make_clash_player("u4", { 20 }, 20)

    local s1 = make_snap(p1, -0.1, 0.0, 0.0, 0.1, 7.6)
    local s2 = make_snap(p2, 15.0, 0.0, 0.0, 0.1, 7.6)
    local s3 = make_snap(p3, 2.0, 3.0, 0.0, 0.1, 7.6)
    local s4 = make_snap(p4, 0.0, 0.0, 0.0, 0.1, 7.6)
    s4.y = 2.0 + Config.MAX_HEIGHT_DIFF + 1.0 -- 高度差超限应过滤
    local snaps = { s1, s2, s3, s4 }

    -- now = nil 时不过滤护盾，包含 (u1, u2)、(u1, u3)、(u2, u3) 共 3 对，且排除高度差超限的 u4
    local flatNoNow = Combat.collect_neighbor_pairs_flat(snaps, nil, nil)
    assert.is_true(flatNoNow.flat)
    assert.is_false(flatNoNow.shieldFiltered)
    assert.are.equal(3, flatNoNow.count)

    local pairKeys = {}
    for i = 1, flatNoNow.count do
      local a, b = flatNoNow.a[i].userId, flatNoNow.b[i].userId
      if a > b then a, b = b, a end
      pairKeys[a .. "|" .. b] = flatNoNow.distSq[i]
    end
    assert.is_not_nil(pairKeys["u1|u2"])
    assert.is_not_nil(pairKeys["u1|u3"])
    assert.is_not_nil(pairKeys["u2|u3"])

    -- 传 now 时过滤护盾玩家 u3，仅剩 (u1, u2)
    local flatShield = Combat.collect_neighbor_pairs_flat(snaps, nil, now)
    assert.is_true(flatShield.flat)
    assert.is_true(flatShield.shieldFiltered)
    assert.are.equal(1, flatShield.count)
    local uA, uB = flatShield.a[1].userId, flatShield.b[1].userId
    assert.is_true((uA == "u1" and uB == "u2") or (uA == "u2" and uB == "u1"))
    assert.is_near(15.1 * 15.1, flatShield.distSq[1], 1e-6)

    -- 经 SpatialGrid.rebuild_snapshots 构造 prebuiltGrid 并验证复用结果一致；snapCount 失配时回退产出相同结果
    local grid = SpatialGrid.rebuild_snapshots(SpatialGrid.new(), snaps)
    local flatGrid = Combat.collect_neighbor_pairs_flat(snaps, grid, now)
    assert.are.equal(1, flatGrid.count)
    assert.is_near(15.1 * 15.1, flatGrid.distSq[1], 1e-6)

    grid.snapCount = 0
    local flatFallback = Combat.collect_neighbor_pairs_flat(snaps, grid, now)
    assert.are.equal(1, flatFallback.count)
  end)

  it("step_blade_clash 与 step_body_combat 在 flatPairsBuf 与 nil 回退两条路径下结果完全一致且 FX 合法", function()
    local now = 10.0

    local function run_scenario(mode)
      local st = Combat.new_state()
      local p1 = make_clash_player("p1", { 20, 20, 20 }, 20)
      local p2 = make_clash_player("p2", { 10, 10, 10 }, 10)
      local p3 = make_clash_player("p3", { 10, 10, 10 }, 10)
      p1.health, p2.health, p3.health = 100, 100, 100
      p3.shieldEnd = now + 3.0 -- 含护盾玩家校验护盾免疫一致性

      local s1 = make_snap(p1, 0.0, 0.0, 0.0, math.rad(3.0), 3.6)
      local s2 = make_snap(p2, 2.8, 0.55, math.rad(0.0), math.rad(3.0), 3.6)
      local s3 = make_snap(p3, 1.5, 0.0, 0.0, math.rad(3.0), 3.6)
      local snaps = { s1, s2, s3 }

      local pairsArg = nil
      if mode == "flat" then
        pairsArg = Combat.collect_neighbor_pairs_flat(snaps, nil, now)
      end

      local clashFx = {}
      local bodyFx = {}
      Combat.step_blade_clash(st, snaps, 1, now, clashFx, pairsArg)
      local damaged, deaths = Combat.step_body_combat(st, snaps, now, bodyFx, pairsArg)
      for _, ev in ipairs(clashFx) do
        assert.is_true(Protocol.validate_fx_event(ev))
      end
      for _, ev in ipairs(bodyFx) do
        assert.is_true(Protocol.validate_fx_event(ev))
      end
      return {
        b1 = p1.blades,
        b2 = p2.blades,
        b3 = p3.blades,
        hp1 = p1.health,
        hp2 = p2.health,
        hp3 = p3.health,
        clashN = #clashFx,
        bodyN = #bodyFx,
        damaged = damaged,
        deathsN = #deaths,
      }
    end

    local resNil = run_scenario("nil")
    local resFlat = run_scenario("flat")

    assert.are.same(resNil, resFlat)
    assert.are.equal(100, resFlat.hp3)
    assert.is_true(resFlat.hp2 < 100 or resFlat.clashN > 0)
  end)
end)





