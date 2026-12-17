local Kernel = require("common.kernel.api")
local Config = Kernel.Config
local Geometry = Kernel.Geometry
local SpatialTopology = Kernel.SpatialTopology
local Stats = Kernel.Stats
local ServerCore = require("server.core.api")
local Rng = ServerCore.Rng
local SpatialGrid = ServerCore.SpatialGrid
local CombatArena = require("server.combat_arena.api")
local Spawner = require("server.combat_arena.spawner")
local IceField = require("server.combat_arena.ice_field")
local Runtime = require("server.app.api").Runtime
local FakeHost = require("tests.support.fake_host")
local CombatTestHelpers = require("tests.support.combat_test_helpers")

local function make_attacker_snap(userId, x, y, z, thetaPrev, dTheta, bladeLevel)
  local perm = Stats.copy_stats({})
  local run = Stats.copy_stats({})
  run.bladeLevel = bladeLevel or 1
  local stats = Stats.compute(perm, run, false)
  local player = {
    userId = userId,
    stats = stats,
    blades = {},
  }
  Stats.refill_blades(player)
  return {
    userId = userId,
    player = player,
    x = x,
    y = y or Config.SPAWN_DEFAULT_Y,
    z = z,
    prevX = x,
    prevZ = z,
    disp = 0.0,
    thetaPrev = thetaPrev or 0.0,
    dTheta = dTheta or (stats.bladeSpeedRad * Config.FIXED_DT),
    bodyRadius = stats.bodyRadius,
    rIn = stats.bodyRadius,
    rOut = stats.bodyRadius + stats.bladeLength,
  }
end

local function make_snap_hitting_at_u(userId, ice, dist, uTarget, bladeLevel)
  local snap = make_attacker_snap(userId, ice.x - dist, ice.y, ice.z, 0.0, nil, bladeLevel)
  local hitHalfAngle = math.asin(Config.ICE_BLOCK_RADIUS / dist)
  local dTheta = snap.dTheta
  snap.thetaPrev = -hitHalfAngle - uTarget * dTheta
  return snap
end

local function run_ice_refill_cycle(arena, playerCount, alivePositionsOrFn, rand, now, onSpawn, onRemoved, userCtx)
  local spawned, triggered, recycled = 0, false, 0
  for _ = 1, Config.ICE_REFILL_TICKS do
    spawned, triggered, recycled = arena:step_ice_refill(
      playerCount, alivePositionsOrFn, rand, now, onSpawn, onRemoved, userCtx
    )
  end
  return spawned, triggered, recycled
end

describe("Arena 门面：冰块子域（高阶周期步进、空间网格、破冰扫掠、冷却与离场清理）", function()
  it("高阶 step_ice_refill 内部完成节拍判定、动态目标数、闲置回收与补齐，并透传 userCtx 避免热路径闭包", function()
    local arena = CombatArena.new()
    local rng = Rng.new(2026076)
    local rand = rng.nextFloat
    local alivePlayers = {
      { x = 0.0, y = Config.SPAWN_DEFAULT_Y, z = 0.0 },
      { x = 35.0, y = Config.SPAWN_DEFAULT_Y, z = -25.0 },
    }
    local userCtx = {
      alive = alivePlayers,
      spawned = {},
      removed = {},
    }
    local function fail_if_called()
      error("未到补冰周期不得计算存活玩家列表")
    end
    local function get_alive(ctx)
      return ctx.alive
    end
    local function on_spawn(block, ctx)
      ctx.spawned[#ctx.spawned + 1] = block
    end
    local function on_removed(iceId, _, ctx)
      ctx.removed[#ctx.removed + 1] = iceId
    end

    for _ = 1, Config.ICE_REFILL_TICKS - 1 do
      local count, triggered, recycled = arena:step_ice_refill(
        2, fail_if_called, rand, 1.0, on_spawn, on_removed, userCtx
      )
      assert.are.equal(0, count)
      assert.is_false(triggered)
      assert.are.equal(0, recycled)
    end
    assert.are.equal(0, arena:get_ice_count())
    assert.is_false(arena:has_ice_blocks())

    local spawned, triggered, recycled = arena:step_ice_refill(
      2, get_alive, rand, 2.0, on_spawn, on_removed, userCtx
    )
    assert.is_true(triggered)
    assert.are.equal(0, recycled)
    assert.is_true(spawned > 0)
    assert.are.equal(spawned, arena:get_ice_count())
    assert.is_true(arena:has_ice_blocks())

    local blocks, iceGrid = arena:get_ice_view()
    assert.is_table(blocks)
    assert.is_table(iceGrid)
    assert.are.equal(spawned, #userCtx.spawned)

    local buf = {}
    local list = {}
    for _, b in pairs(blocks) do
      list[#list + 1] = b
      for _, p in ipairs(alivePlayers) do
        if Geometry.height_diff_ok(b.y, p.y) then
          local d2 = Geometry.xz_distance_sq(b.x, b.z, p.x, p.z)
          assert.is_true(d2 >= Config.ICE_MIN_PLAYER_DIST * Config.ICE_MIN_PLAYER_DIST - 1e-6)
        end
      end
      local n = SpatialGrid.query_box_raw(iceGrid, b.x, b.z, 1.0, buf)
      local foundInGrid = false
      for k = 1, n do
        if buf[k] == b then
          foundInGrid = true
          break
        end
      end
      assert.is_true(foundInGrid, "新生冰块必须同步写入冰块空间网格")
    end

    for i = 1, #list do
      for j = i + 1, #list do
        if Geometry.height_diff_ok(list[i].y, list[j].y) then
          local d2 = Geometry.xz_distance_sq(list[i].x, list[i].z, list[j].x, list[j].z)
          assert.is_true(d2 >= Config.ICE_MIN_BLOCK_DIST * Config.ICE_MIN_BLOCK_DIST - 1e-6)
        end
      end
    end

    -- 推进时间超过 L0/POI 闲置 TTL 且移除附近玩家，单次高阶步进应同时完成闲置回收与补齐
    userCtx.alive = {}
    local spawnedLater, triggeredLater, recycledLater = run_ice_refill_cycle(
      arena, 2, get_alive, rand, 60.0, on_spawn, on_removed, userCtx
    )
    assert.is_true(triggeredLater)
    assert.is_true(recycledLater > 0)
    assert.are.equal(recycledLater, #userCtx.removed)
    assert.is_true(spawnedLater > 0)
  end)

  it("破冰扫掠命中按最早 uHit 与 UserId 字典序确定性归属，破冰后同步清理冰块表与空间网格", function()
    local arena = CombatArena.new()
    local rng = Rng.new(7602)
    local rand = rng.nextFloat

    local ice1 = arena:spawn_gm_ice(Config.ICE_KIND.NORMAL, 10.0, Config.SPAWN_DEFAULT_Y, 10.0, rand)
    ice1.hp = 10
    local snapLate = make_snap_hitting_at_u("u_a_late", ice1, 3.0, 0.75, 1)
    local snapEarly = make_snap_hitting_at_u("u_z_early", ice1, 3.0, 0.25, 1)
    local snaps = { snapLate, snapEarly }
    local playerGrid = SpatialGrid.rebuild_snapshots(SpatialGrid.new(), snaps)

    local hits = {}
    arena:step_ice_combat(snaps, playerGrid, 1.0, function(iceId, ice, hit, dmg, broken)
      hits[#hits + 1] = { iceId = iceId, userId = hit.userId, dmg = dmg, broken = broken, hp = ice.hp }
    end)

    assert.are.equal(1, #hits)
    assert.are.equal(ice1.id, hits[1].iceId)
    assert.are.equal("u_z_early", hits[1].userId)
    assert.are.equal(10, hits[1].dmg)
    assert.is_true(hits[1].broken)

    local blocks, iceGrid = arena:get_ice_view()
    assert.is_nil(blocks[ice1.id])
    assert.are.equal(0, arena:get_ice_count())
    local buf = {}
    assert.are.equal(0, SpatialGrid.query_box_raw(iceGrid, ice1.x, ice1.z, 2.0, buf))

    local ice2 = arena:spawn_gm_ice(Config.ICE_KIND.NORMAL, -10.0, Config.SPAWN_DEFAULT_Y, -10.0, rand)
    ice2.hp = 10
    local snapBeta = make_snap_hitting_at_u("u_beta", ice2, 3.0, 0.50, 1)
    local snapAlpha = make_snap_hitting_at_u("u_alpha", ice2, 3.0, 0.50, 1)
    local snaps2 = { snapBeta, snapAlpha }
    local playerGrid2 = SpatialGrid.rebuild_snapshots(SpatialGrid.new(), snaps2)

    local hits2 = {}
    arena:step_ice_combat(snaps2, playerGrid2, 2.0, function(iceId, _, hit, _, broken)
      hits2[#hits2 + 1] = { iceId = iceId, userId = hit.userId, broken = broken }
    end)
    assert.are.equal(1, #hits2)
    assert.are.equal("u_alpha", hits2[1].userId)
    assert.is_true(hits2[1].broken)
    assert.are.equal(0, arena:get_ice_count())
  end)

  it("命中冷却去重在冷却窗口内拦截重复扣血，到期后可再次命中；玩家离场清理冷却后立即解除阻塞", function()
    local arena = CombatArena.new()
    local rng = Rng.new(7603)
    local rand = rng.nextFloat

    local ice = arena:spawn_gm_ice(Config.ICE_KIND.RARE, 0.0, Config.SPAWN_DEFAULT_Y, -45.0, rand)
    assert.are.equal(Config.ICE_RARE_HP, ice.hp)

    local snap = make_snap_hitting_at_u("p1", ice, 3.0, 0.30, 1)
    local snaps = { snap }
    local playerGrid = SpatialGrid.rebuild_snapshots(SpatialGrid.new(), snaps)

    local hitCount = 0
    local function onHit()
      hitCount = hitCount + 1
    end

    arena:step_ice_combat(snaps, playerGrid, 1.0, onHit)
    assert.are.equal(1, hitCount)
    assert.are.equal(Config.ICE_RARE_HP - 10, ice.hp)

    arena:step_ice_combat(snaps, playerGrid, 1.0 + Config.ICE_HIT_COOLDOWN * 0.5, onHit)
    assert.are.equal(1, hitCount)
    assert.are.equal(Config.ICE_RARE_HP - 10, ice.hp)

    local tSecond = 1.0 + Config.ICE_HIT_COOLDOWN
    arena:step_ice_combat(snaps, playerGrid, tSecond, onHit)
    assert.are.equal(2, hitCount)
    assert.are.equal(Config.ICE_RARE_HP - 20, ice.hp)

    arena:clear_player("p1")
    arena:step_ice_combat(snaps, playerGrid, tSecond + 0.01, onHit)
    assert.are.equal(3, hitCount)
    assert.are.equal(Config.ICE_RARE_HP - 30, ice.hp)
  end)

  it("GM 冰块清空仅移除 gmSpawned 冰块并同步清理空间网格，保留自然刷新的冰块", function()
    local arena = CombatArena.new()
    local rng = Rng.new(7604)
    local rand = rng.nextFloat

    local naturalSpawned = run_ice_refill_cycle(arena, 2, {}, rand, 0.0)
    assert.is_true(naturalSpawned > 0)
    local gmIce = arena:spawn_gm_ice(Config.ICE_KIND.NORMAL, 20.0, Config.SPAWN_DEFAULT_Y, 20.0, rand)
    assert.are.equal(naturalSpawned + 1, arena:get_ice_count())

    local removedIds = {}
    arena:clear_gm_ice(function(id)
      removedIds[#removedIds + 1] = id
    end)

    assert.are.same({ gmIce.id }, removedIds)
    assert.are.equal(naturalSpawned, arena:get_ice_count())
    local blocks, iceGrid = arena:get_ice_view()
    assert.is_nil(blocks[gmIce.id])
    local buf = {}
    local n = SpatialGrid.query_box_raw(iceGrid, gmIce.x, gmIce.z, 0.5, buf)
    for i = 1, n do
      assert.are_not.equal(gmIce.id, buf[i].id)
    end
  end)

  it("高阶 spawn_ice_drop 统一完成奖励兜底抽样、散落选点、地面高度回调、防瞬吸与入池淘汰", function()
    local arena = CombatArena.new()
    local rng = Rng.new(7605)
    local rand = rng.nextFloat
    local groundCtx = { calls = 0, fixedY = 1.25 }
    local function resolve_ground_y(_, _, _, ctx)
      ctx.calls = ctx.calls + 1
      return ctx.fixedY
    end

    local ice = {
      kind = Config.ICE_KIND.NORMAL,
      x = 12.0,
      y = SpatialTopology.L0_Y,
      z = -8.0,
      rewardKind = "held",
      rewardId = Config.HELD_ITEM.TELEPORT,
    }
    local drop, evicted = arena:spawn_ice_drop("ice_explicit", ice, rand, 10.0, resolve_ground_y, groundCtx)
    assert.is_not_nil(drop)
    assert.is_nil(evicted)
    assert.are.equal(1, groundCtx.calls)
    assert.are.equal("ice", drop.source)
    assert.are.equal("ice_explicit", drop.iceId)
    assert.are.equal("held", drop.rewardKind)
    assert.are.equal(Config.HELD_ITEM.TELEPORT, drop.rewardId)
    assert.is_near(1.25, drop.y, 1e-9)
    assert.is_near(10.0 + Config.ICE_PICKUP_LOCK_SEC, drop.unlockAt, 1e-9)
    assert.is_near(10.0 + Config.DROP_TTL_SEC, drop.expireAt, 1e-9)
    assert.are.equal(1, arena:get_drop_count())
    local drops = arena:get_drop_view()
    assert.are.equal(drop, drops[drop.id])

    -- 缺少预设奖励时内部自动抽样兜底，不暴露低阶 roll_ice_drop
    local fallbackIce = {
      kind = Config.ICE_KIND.RARE,
      x = -14.0,
      y = SpatialTopology.L1_Y,
      z = 16.0,
    }
    local drop2 = arena:spawn_ice_drop("ice_fallback", fallbackIce, rand, 12.0)
    assert.is_not_nil(drop2)
    assert.is_true(drop2.rewardKind == "upgrade" or drop2.rewardKind == "held")
    assert.is_not_nil(drop2.rewardId)
    assert.is_near(SpatialTopology.L1_Y, drop2.y, 1e-9)
    assert.are.equal(2, arena:get_drop_count())
  end)

  it("高阶 spawn_kill_drops 统一完成击杀抽样、终结红名额外掉落、假人豁免、散落高度与逐件回调", function()
    local arena = CombatArena.new()
    local rng = Rng.new(7606)
    local rand = rng.nextFloat
    local cbCtx = { groundCalls = 0, spawned = {}, evictedCount = 0 }
    local function resolve_ground_y(_, y, _, ctx)
      ctx.groundCalls = ctx.groundCalls + 1
      return y + 0.1
    end
    local function on_spawn(drop, evicted, ctx)
      ctx.spawned[#ctx.spawned + 1] = drop
      if evicted then
        ctx.evictedCount = ctx.evictedCount + 1
      end
    end

    -- 1. 无局内成长且非终结红名 -> 0 件掉落，返回空表且不触发回调
    local emptyVictim = {
      userId = "v_empty",
      runStats = { lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 },
    }
    local emptyDrops = arena:spawn_kill_drops(
      emptyVictim, 0.0, SpatialTopology.L0_Y, 0.0, rand, 5.0, nil, resolve_ground_y, on_spawn, cbCtx
    )
    assert.are.same({}, emptyDrops)
    assert.are.equal(0, cbCtx.groundCalls)
    assert.are.equal(0, #cbCtx.spawned)

    -- 2. 终结红名：局内成长最多 3 件 + 额外 3 件随机强化，共 6 件，均带 KILL_PICKUP_LOCK_SEC 与 DROP_TTL_SEC
    local redVictim = {
      userId = "v_red",
      runStats = { lv = 2, cnt = 2, spd = 1, len = 1, move = 0, hp = 0 },
    }
    local shutdownDrops = arena:spawn_kill_drops(
      redVictim, 10.0, SpatialTopology.L1_Y, -10.0, rand, 20.0, { shutdown = true }, resolve_ground_y, on_spawn, cbCtx
    )
    local expectedTotal = Config.KILL_DROP_MAX_COUNT + Config.SHUTDOWN_EXTRA_DROP_COUNT
    assert.are.equal(expectedTotal, #shutdownDrops)
    assert.are.equal(expectedTotal, cbCtx.groundCalls)
    assert.are.equal(expectedTotal, #cbCtx.spawned)
    assert.are.equal(expectedTotal, arena:get_drop_count())
    for i = 1, expectedTotal do
      local d = shutdownDrops[i]
      assert.are.equal("kill", d.source)
      assert.are.equal("upgrade", d.rewardKind)
      assert.are.equal("v_red", d.victimId)
      assert.is_false(d.fromDummy)
      assert.is_near(SpatialTopology.L1_Y + 0.1, d.y, 1e-9)
      assert.is_near(20.0 + Config.KILL_PICKUP_LOCK_SEC, d.unlockAt, 1e-9)
      assert.is_near(20.0 + Config.DROP_TTL_SEC, d.expireAt, 1e-9)
    end

    -- 3. 假人豁免终结额外掉落并标记 fromDummy = true
    local dummyVictim = {
      userId = "dummy_1",
      runStats = { lv = 1, cnt = 1, spd = 0, len = 0, move = 0, hp = 0 },
    }
    local dummyDrops = arena:spawn_kill_drops(
      dummyVictim, -5.0, SpatialTopology.L0_Y, 5.0, rand, 25.0, { fromDummy = true, shutdown = true }
    )
    assert.are.equal(2, #dummyDrops)
    for i = 1, #dummyDrops do
      assert.is_true(dummyDrops[i].fromDummy)
      assert.are.equal("dummy_1", dummyDrops[i].victimId)
    end
  end)
end)

describe("冰块掉落监管与空闲轮转：分层解耦、洗牌袋、库存配额与距离门控回收", function()
  local function make_forced_held_pool(poolKey, fn)
    local pool = Config.ICE_DROP_POOLS[poolKey]
    local origUp = pool.categoryWeights.upgrade
    local origHeld = pool.categoryWeights.held
    pool.categoryWeights.upgrade = 0
    pool.categoryWeights.held = 1
    local ok, err = pcall(fn)
    pool.categoryWeights.upgrade = origUp
    pool.categoryWeights.held = origHeld
    assert.is_true(ok, err)
  end

  it("两层掉落池与类别解耦：无状态 roll_ice_drop 与 bagState==nil 回退保持兼容且不受升级权重漂移影响", function()
    local function seq_rand(seq)
      local i = 0
      return function()
        i = i + 1
        return seq[i] or 0.0
      end
    end

    local pool = Config.ICE_DROP_POOLS.normal
    local origW = pool.upgrades[1].weight
    local ok, err = pcall(function()
      pool.upgrades[1].weight = 5000
      local heldCount = 0
      for step = 0, 99 do
        local rCat = (step + 0.5) / 100
        local d1 = Spawner.roll_ice_drop(Config.ICE_KIND.NORMAL, seq_rand({ rCat, 0.1 }))
        local d2 = Spawner.roll_ice_drop_stateful(nil, Config.ICE_KIND.NORMAL, seq_rand({ rCat, 0.1 }))
        assert.are.equal(d1.kind, d2.kind)
        assert.are.equal(d1.id, d2.id)
        if d1.kind == "held" then
          heldCount = heldCount + 1
        end
      end
      assert.are.equal(26, heldCount)
    end)
    pool.upgrades[1].weight = origW
    assert.is_true(ok, err)
  end)

  it("加权洗牌袋：单周期内类别与持有道具严格无放回精确配比，跨袋边界防连重且连重率极低", function()
    -- 1. 类别洗牌袋精确配比（normal: 37/13, rare: 17/8, rare_high: 16/9）
    local bagCat = Spawner.new_drop_bag()
    local rngCat = Rng.new(9101)
    local catExpect = {
      { kind = Config.ICE_KIND.NORMAL, anchor = nil, len = 50, up = 37, held = 13 },
      { kind = Config.ICE_KIND.RARE, anchor = nil, len = 25, up = 17, held = 8 },
      { kind = Config.ICE_KIND.RARE, anchor = { layer = 1 }, len = 25, up = 16, held = 9 },
    }
    for _, spec in ipairs(catExpect) do
      local up, held = 0, 0
      for _ = 1, spec.len do
        local d = Spawner.roll_ice_drop_stateful(bagCat, spec.kind, rngCat.nextFloat, spec.anchor, nil)
        if d.kind == "upgrade" then
          up = up + 1
        else
          held = held + 1
        end
      end
      assert.are.equal(spec.up, up)
      assert.are.equal(spec.held, held)
    end

    -- 2. 持有道具洗牌袋在单周期内严格无放回精确分布（1.2 六主动道具，每袋总权 25）
    local heldCycleSpecs = {
      {
        poolKey = "normal", kind = Config.ICE_KIND.NORMAL, anchor = nil, len = 25,
        expected = { Teleport = 6, Potion = 6, SpeedBoost = 5, Snowball = 4, Flashbang = 2, InvulnerableShield = 2 },
      },
      {
        poolKey = "rare", kind = Config.ICE_KIND.RARE, anchor = nil, len = 25,
        expected = { InvulnerableShield = 5, Flashbang = 5, Snowball = 5, SpeedBoost = 4, Teleport = 3, Potion = 3 },
      },
      {
        poolKey = "rare_high", kind = Config.ICE_KIND.RARE, anchor = { layer = 2 }, len = 25,
        expected = { InvulnerableShield = 7, Flashbang = 5, Snowball = 4, SpeedBoost = 4, Teleport = 3, Potion = 2 },
      },
    }
    for _, spec in ipairs(heldCycleSpecs) do
      make_forced_held_pool(spec.poolKey, function()
        local bag = Spawner.new_drop_bag()
        local rng = Rng.new(9102)
        local counts = {}
        for _ = 1, spec.len do
          local d = Spawner.roll_ice_drop_stateful(bag, spec.kind, rng.nextFloat, spec.anchor, nil)
          assert.are.equal("held", d.kind)
          counts[d.id] = (counts[d.id] or 0) + 1
        end
        assert.are.same(spec.expected, counts)
      end)
    end

    -- 3. 跨袋边界防连重 + 1000 次连续抽取极低连重率（远低于纯独立随机约 31.3%）
    make_forced_held_pool("normal", function()
      local bag = Spawner.new_drop_bag()
      local rng = Rng.new(9103)
      local prev = nil
      local repeats = 0
      local crossBoundaryRepeats = 0
      local totalDraws = 1000
      for i = 1, totalDraws do
        local d = Spawner.roll_ice_drop_stateful(bag, Config.ICE_KIND.NORMAL, rng.nextFloat, nil, nil)
        if prev ~= nil and d.id == prev then
          repeats = repeats + 1
          if (i - 1) % 25 == 0 then
            crossBoundaryRepeats = crossBoundaryRepeats + 1
          end
        end
        prev = d.id
      end
      assert.are.equal(0, crossBoundaryRepeats)
      assert.is_true((repeats / (totalDraws - 1)) < 0.05)
    end)
  end)

  it("类别洗牌袋干旱期上限：单袋内连续 upgrade 不超过 5 次且保持精确计数", function()
    local specs = {
      { kind = Config.ICE_KIND.NORMAL, anchor = nil, len = 50, up = 37, held = 13 },
      { kind = Config.ICE_KIND.RARE, anchor = nil, len = 25, up = 17, held = 8 },
      { kind = Config.ICE_KIND.RARE, anchor = { layer = 1 }, len = 25, up = 16, held = 9 },
    }
    local extremeRands = {
      function() return 0.999999 end,
      function() return 0.0 end,
    }
    for _, spec in ipairs(specs) do
      for _, extremeRand in ipairs(extremeRands) do
        local bagWorst = Spawner.new_drop_bag()
        local up, held, upRun, maxRun = 0, 0, 0, 0
        for _ = 1, spec.len do
          local d = Spawner.roll_ice_drop_stateful(bagWorst, spec.kind, extremeRand, spec.anchor, nil)
          if d.kind == "upgrade" then
            up = up + 1
            upRun = upRun + 1
            if upRun > maxRun then
              maxRun = upRun
            end
          else
            held = held + 1
            upRun = 0
          end
        end
        assert.are.equal(spec.up, up)
        assert.are.equal(spec.held, held)
        assert.is_true(maxRun <= 5, "worst-case max upgrade streak=" .. tostring(maxRun))
      end

      for seedOffset = 0, 19 do
        local bag = Spawner.new_drop_bag()
        local rng = Rng.new(9500 + seedOffset)
        local bagUp, bagHeld, run, bagMaxRun = 0, 0, 0, 0
        for _ = 1, spec.len do
          local d = Spawner.roll_ice_drop_stateful(bag, spec.kind, rng.nextFloat, spec.anchor, nil)
          if d.kind == "upgrade" then
            bagUp = bagUp + 1
            run = run + 1
            if run > bagMaxRun then
              bagMaxRun = run
            end
          else
            bagHeld = bagHeld + 1
            run = 0
          end
        end
        assert.are.equal(spec.up, bagUp)
        assert.are.equal(spec.held, bagHeld)
        assert.is_true(bagMaxRun <= 5, "seeded max upgrade streak=" .. tostring(bagMaxRun))
      end
    end
  end)

  it("动态库存配额门控：随 4/32/100 人伸缩，同时统计场上冰块与地面掉落，缺额优先与封顶延后", function()
    local min4, nom4 = Spawner.compute_held_quotas(Spawner.target_ice_count(4))
    local min32, nom32 = Spawner.compute_held_quotas(Spawner.target_ice_count(32))
    local min100, nom100 = Spawner.compute_held_quotas(Spawner.target_ice_count(100))

    assert.are.same({ Teleport = 3, Potion = 3, SpeedBoost = 3, Snowball = 2, InvulnerableShield = 2, Flashbang = 2 }, min4)
    assert.are.same({ Teleport = 4, Potion = 4, SpeedBoost = 4, Snowball = 3, InvulnerableShield = 3, Flashbang = 3 }, nom4)
    assert.are.same({ Teleport = 5, Potion = 4, SpeedBoost = 4, Snowball = 4, InvulnerableShield = 4, Flashbang = 3 }, min32)
    assert.are.same({ Teleport = 6, Potion = 5, SpeedBoost = 5, Snowball = 5, InvulnerableShield = 5, Flashbang = 4 }, nom32)
    assert.are.same({ Teleport = 8, Potion = 8, SpeedBoost = 8, Snowball = 7, InvulnerableShield = 7, Flashbang = 6 }, min100)
    assert.are.same({ Teleport = 11, Potion = 10, SpeedBoost = 10, Snowball = 9, InvulnerableShield = 8, Flashbang = 8 }, nom100)

    for _, itemId in ipairs(Config.HELD_ITEM_ORDER) do
      assert.is_true(min4[itemId] >= 1 and min4[itemId] < nom4[itemId])
      assert.is_true(min32[itemId] > min4[itemId] and nom32[itemId] > nom4[itemId])
      assert.is_true(min100[itemId] > min32[itemId] and nom100[itemId] > nom32[itemId])
    end
    assert.is_true(
      nom100.Teleport >= nom100.Potion
        and nom100.Potion >= nom100.SpeedBoost
        and nom100.SpeedBoost >= nom100.Snowball
        and nom100.Snowball >= nom100.InvulnerableShield
        and nom100.InvulnerableShield >= nom100.Flashbang
    )

    -- 直接测试 stockCtx 优先级：缺额最大优先，避开上一件后再按 HELD_ITEM_ORDER
    make_forced_held_pool("normal", function()
      local bag = Spawner.new_drop_bag()
      local rng = Rng.new(9201)
      -- 预先消耗部分袋后构造 Teleport 缺额最大但等于 lastHeldId、Snowball 同样满缺额的情况
      bag.lastHeldId = Config.HELD_ITEM.TELEPORT
      local stockCtx = {
        counts = { Teleport = 0, Snowball = 0, Potion = 2, Flashbang = 2, SpeedBoost = 2, InvulnerableShield = 2 },
        minQuota = { Teleport = 2, Snowball = 2, Potion = 2, Flashbang = 2, SpeedBoost = 2, InvulnerableShield = 2 },
        nominalQuota = { Teleport = 6, Snowball = 6, Potion = 5, Flashbang = 5, SpeedBoost = 5, InvulnerableShield = 5 },
      }
      local picked = Spawner.roll_ice_drop_stateful(bag, Config.ICE_KIND.NORMAL, rng.nextFloat, nil, stockCtx)
      assert.are.equal(Config.HELD_ITEM.SNOWBALL, picked.id)

      -- 所有在场库存接近/超过 nominal，仅 Flashbang 低于 nominal，验证不会盲目刷出超标 Teleport
      local bag2 = Spawner.new_drop_bag()
      local stockCtxNom = {
        counts = { Teleport = 8, Snowball = 8, Potion = 7, Flashbang = 2, SpeedBoost = 7, InvulnerableShield = 7 },
        minQuota = { Teleport = 2, Snowball = 2, Potion = 2, Flashbang = 2, SpeedBoost = 2, InvulnerableShield = 2 },
        nominalQuota = { Teleport = 6, Snowball = 6, Potion = 5, Flashbang = 5, SpeedBoost = 5, InvulnerableShield = 5 },
      }
      local pickedNom = Spawner.roll_ice_drop_stateful(bag2, Config.ICE_KIND.NORMAL, rng.nextFloat, nil, stockCtxNom)
      assert.are.equal(Config.HELD_ITEM.FLASHBANG, pickedNom.id)
    end)

    -- 结合 Arena:step_ice_refill 与地面 worldDrops 的联动：地上已有超额 Teleport/Snowball 时，新刷冰块优先补足 Potion/Flashbang
    make_forced_held_pool("normal", function()
      make_forced_held_pool("rare", function()
        make_forced_held_pool("rare_high", function()
          local arena = CombatArena.new()
          local rng = Rng.new(9202)
          local target = Spawner.target_ice_count(4) -- 64
          local _, nom = Spawner.compute_held_quotas(target)
          for i = 1, nom.Teleport + 2 do
            arena:spawn_drop({
              source = "ice", rewardKind = "held", rewardId = Config.HELD_ITEM.TELEPORT,
              x = 40.0 + i * 0.5, y = 0.0, z = 40.0,
            }, 0.0)
          end
          for i = 1, nom.Snowball + 2 do
            arena:spawn_drop({
              source = "ice", rewardKind = "held", rewardId = Config.HELD_ITEM.SNOWBALL,
              x = -40.0 - i * 0.5, y = 0.0, z = -40.0,
            }, 0.0)
          end

          local spawnedCounts = { Teleport = 0, Snowball = 0, Potion = 0, Flashbang = 0, SpeedBoost = 0, InvulnerableShield = 0 }
          local firstHeadroom = nom.Potion + nom.Flashbang + nom.SpeedBoost + nom.InvulnerableShield
          local headroomCounts = { Teleport = 0, Snowball = 0, Potion = 0, Flashbang = 0, SpeedBoost = 0, InvulnerableShield = 0 }
          local idx = 0
          run_ice_refill_cycle(arena, 4, {}, rng.nextFloat, 1.0, function(b)
            idx = idx + 1
            spawnedCounts[b.rewardId] = (spawnedCounts[b.rewardId] or 0) + 1
            if idx <= firstHeadroom then
              headroomCounts[b.rewardId] = (headroomCounts[b.rewardId] or 0) + 1
            end
          end)
          assert.is_true((spawnedCounts.Potion + spawnedCounts.Flashbang + spawnedCounts.SpeedBoost + spawnedCounts.InvulnerableShield) > (spawnedCounts.Teleport + spawnedCounts.Snowball))
          assert.are.equal(0, headroomCounts.Teleport)
          assert.are.equal(0, headroomCounts.Snowball)
          assert.are.equal(nom.Potion, headroomCounts.Potion)
          assert.are.equal(nom.Flashbang, headroomCounts.Flashbang)
          assert.are.equal(nom.SpeedBoost, headroomCounts.SpeedBoost)
          assert.are.equal(nom.InvulnerableShield, headroomCounts.InvulnerableShield)
        end)
      end)
    end)
  end)

  it("距离门控空闲轮转：L0 45s / POI 35s 分层 TTL、残血与 GM 豁免、<=14m 冻结、单次上限 6 及静默清理", function()
    local field = IceField.new()
    local function add_test_block(id, kind, x, y, z, hp, maxHp, spawnTime, gmSpawned)
      local b = {
        id = id,
        kind = kind,
        x = x,
        y = y,
        z = z,
        hp = hp,
        maxHp = maxHp,
        rewardKind = "upgrade",
        rewardId = "blade_level",
        rewardType = Config.UPGRADE_TYPE.BLADE_LEVEL,
        spawnTime = spawnTime,
        gmSpawned = gmSpawned,
      }
      field.blocks[id] = b
      field.count = field.count + 1
      SpatialGrid.add(field.grid, b)
      return b
    end

    local bL0 = add_test_block("ice_l0", Config.ICE_KIND.NORMAL, -60.0, SpatialTopology.L0_Y, 0.0, 30, 30, 0.0, false)
    local bL1 = add_test_block("ice_l1", Config.ICE_KIND.RARE, -22.0, SpatialTopology.L1_Y, -22.0, 80, 80, 0.0, false)
    local bL2 = add_test_block("ice_l2", Config.ICE_KIND.RARE, 0.0, SpatialTopology.L2_Y, 0.0, 80, 80, 0.0, false)
    local bDamaged = add_test_block("ice_dmg", Config.ICE_KIND.NORMAL, 60.0, SpatialTopology.L0_Y, 0.0, 20, 30, 0.0, false)
    local bGm = add_test_block("gm_ice_1", Config.ICE_KIND.RARE, 70.0, SpatialTopology.L1_Y, 0.0, 80, 80, 0.0, true)

    -- 34.9s 时全部未超时
    assert.are.equal(0, IceField.recycle_idle(field, 34.9, {}))
    assert.are.equal(5, field.count)

    -- 35.0s：有玩家恰好距 L1 冰块 14.0m 时（<=14m），L1 被保护不回收，仅 L2 被回收
    local removed35 = {}
    local n35 = IceField.recycle_idle(field, 35.0, {
      { x = bL1.x + 14.0, y = SpatialTopology.L1_Y, z = bL1.z },
    }, function(id)
      removed35[#removed35 + 1] = id
    end)
    assert.are.equal(1, n35)
    assert.are.same({ "ice_l2" }, removed35)
    assert.is_nil(field.blocks["ice_l2"])
    local buf = {}
    local nGrid = SpatialGrid.query_box_raw(field.grid, bL2.x, bL2.z, 1.0, buf)
    for i = 1, nGrid do
      assert.are_not.equal("ice_l2", buf[i].id)
    end
    assert.is_nil(bL2._gridKey)

    -- 玩家退至 14.1m（>14m），L1 立即允许回收；此时 44.9s 下 L0 仍未满 45s
    local n44 = IceField.recycle_idle(field, 44.9, {
      { x = bL1.x + 14.1, y = SpatialTopology.L1_Y, z = bL1.z },
    })
    assert.are.equal(1, n44)
    assert.is_nil(field.blocks["ice_l1"])
    assert.is_not_nil(field.blocks["ice_l0"])

    -- 45.0s：L0 到期回收；残血冰块与 GM 冰块直到 100s 仍豁免
    assert.are.equal(1, IceField.recycle_idle(field, 45.0, {}))
    assert.is_nil(field.blocks["ice_l0"])
    assert.are.equal(0, IceField.recycle_idle(field, 100.0, {}))
    assert.is_not_nil(field.blocks["ice_dmg"])
    assert.is_not_nil(field.blocks["gm_ice_1"])
    assert.are.equal(2, field.count)

    -- 单周期上限 6 个与最老优先排序（spawnTime 升序，同时间按 id 字典序升序），并清理 hitCooldowns
    local capField = IceField.new()
    for i = 1, 10 do
      local id = "ice_c_" .. string.format("%02d", i)
      local st = (i <= 3) and 1.0 or (1.0 + i * 0.5)
      local b = {
        id = id, kind = Config.ICE_KIND.NORMAL,
        x = i * 6.0, y = SpatialTopology.L0_Y, z = 0.0,
        hp = 30, maxHp = 30, rewardKind = "upgrade", rewardId = "blade_level", rewardType = 1,
        spawnTime = st,
      }
      capField.blocks[id] = b
      capField.count = capField.count + 1
      SpatialGrid.add(capField.grid, b)
      capField.hitCooldowns[id] = { p1 = 0.5 }
    end
    local capRemoved = {}
    local recycled = IceField.recycle_idle(capField, 100.0, {}, function(id)
      capRemoved[#capRemoved + 1] = id
    end)
    assert.are.equal(Config.ICE_IDLE_RECYCLE_MAX_PER_CYCLE, recycled)
    assert.are.same({ "ice_c_01", "ice_c_02", "ice_c_03", "ice_c_04", "ice_c_05", "ice_c_06" }, capRemoved)
    assert.are.equal(4, capField.count)
    assert.is_nil(capField.hitCooldowns["ice_c_01"])
  end)

  it("层感知空闲轮转：L0 正下方玩家不阻挡 L1 POI 回收，同层 L1 14m 内玩家正常阻挡", function()
    local field = IceField.new()
    local function add_poi(id)
      local b = {
        id = id,
        kind = Config.ICE_KIND.RARE,
        x = -22.0,
        y = SpatialTopology.L1_Y,
        z = -22.0,
        hp = 80,
        maxHp = 80,
        rewardKind = "upgrade",
        rewardId = "blade_level",
        rewardType = Config.UPGRADE_TYPE.BLADE_LEVEL,
        spawnTime = 0.0,
        gmSpawned = false,
      }
      field.blocks[id] = b
      field.count = field.count + 1
      SpatialGrid.add(field.grid, b)
      return b
    end

    -- 1. L0 玩家正处于 L1 POI 冰块正下方（XZ 距离 0m，高度差 3.6 > MAX_HEIGHT_DIFF），不阻挡回收
    add_poi("poi_l1_a")
    local nBelow = IceField.recycle_idle(field, 35.0, {
      { x = -22.0, y = SpatialTopology.L0_Y, z = -22.0 },
    })
    assert.are.equal(1, nBelow)
    assert.is_nil(field.blocks["poi_l1_a"])

    -- 2. 同层 L1 玩家距冰块 13.5m（<= 14m 且同层），正常阻挡回收；退至 14.5m 后允许回收
    add_poi("poi_l1_b")
    local nSameLayerNear = IceField.recycle_idle(field, 35.0, {
      { x = -22.0 + 13.5, y = SpatialTopology.L1_Y, z = -22.0 },
    })
    assert.are.equal(0, nSameLayerNear)
    assert.is_not_nil(field.blocks["poi_l1_b"])

    local nSameLayerFar = IceField.recycle_idle(field, 35.0, {
      { x = -22.0 + 14.5, y = SpatialTopology.L1_Y, z = -22.0 },
    })
    assert.are.equal(1, nSameLayerFar)
    assert.is_nil(field.blocks["poi_l1_b"])
  end)

  it("Runtime 端到端空闲轮转：静默回收过期 POI/L0 冰块并立即补刷，全程零破冰与掉落 FX", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 9301 })
    local rt = Runtime.new(host.ports)
    rt:on_player_join("p1", "Observer")
    -- 将观察者放在东南外环角落，远离中心 L1/L2 POI（>14m）
    host:set_player_position("p1", 86.0, 0.0, 86.0)

    -- t=2.0s 首次补刷生成 POI 冰块
    host:tick_frames(rt, 60, 1 / 30)
    local initialPoiIds = {}
    for id, b in pairs(host:get_ice_blocks()) do
      if SpatialTopology.get_layer_index(b.y) >= 1 then
        initialPoiIds[#initialPoiIds + 1] = id
      end
    end
    assert.is_true(#initialPoiIds > 0)

    -- 先补满若干周期使 L1/L2 与 L0 冰块稳定在场
    for _ = 1, 5 do
      host:tick_frames(rt, 60, 1 / 30)
    end
    local fxBefore = #host:get_fx_batches()

    -- 推进 36s（超过 POI 35s TTL），观察至少有首批 POI 冰块被静默替换，且零破冰/掉落 FX
    host:tick_frames(rt, 36 * 30, 1 / 30)
    local curBlocks = host:get_ice_blocks()
    local survivedCount = 0
    for _, id in ipairs(initialPoiIds) do
      if curBlocks[id] then
        survivedCount = survivedCount + 1
      end
    end
    assert.is_true(survivedCount < #initialPoiIds)

    local batches = host:get_fx_batches()
    for bi = fxBefore + 1, #batches do
      for _, ev in ipairs(batches[bi]) do
        assert.are_not.equal("ice_break", ev.type)
        assert.are_not.equal("loot_drop_spawn", ev.type)
      end
    end
  end)

  it("全图多轮稳态补给与同种子确定性复现：6 种持有道具全图占比贴近目标配比且同种子完全一致", function()
    local function run_sim(seed)
      local arena = CombatArena.new()
      local rng = Rng.new(seed)
      local heldCounts = {}
      for _, itemId in ipairs(Config.HELD_ITEM_ORDER) do
        heldCounts[itemId] = 0
      end
      local totalHeld = 0
      local now = 0.0
      for step = 1, 30 do
        now = step * Config.ICE_REFILL_INTERVAL
        run_ice_refill_cycle(arena, 32, {}, rng.nextFloat, now, function(b)
          if b.rewardKind == "held" and heldCounts[b.rewardId] ~= nil then
            heldCounts[b.rewardId] = heldCounts[b.rewardId] + 1
            totalHeld = totalHeld + 1
          end
        end)
        -- 模拟玩家定期消耗部分全场冰块以持续触发多轮补给
        if step % 3 == 0 then
          local blocks = arena:get_ice_view()
          local ids = {}
          for id in pairs(blocks) do
            ids[#ids + 1] = id
          end
          table.sort(ids)
          for k = 1, math.min(18, #ids) do
            local blk = blocks[ids[k]]
            blocks[ids[k]] = nil
            arena._iceField.count = math.max(0, arena._iceField.count - 1)
            SpatialGrid.remove(arena._iceField.grid, blk)
          end
        end
      end

      local snapshot = {}
      local blocks = arena:get_ice_view()
      for id, b in pairs(blocks) do
        snapshot[#snapshot + 1] = {
          id = id, kind = b.kind, x = b.x, y = b.y, z = b.z,
          rewardKind = b.rewardKind, rewardId = b.rewardId, spawnTime = b.spawnTime,
        }
      end
      table.sort(snapshot, function(a, b) return a.id < b.id end)
      return heldCounts, totalHeld, snapshot
    end

    local countsA, totalA, snapA = run_sim(20261214)
    local countsB, totalB, snapB = run_sim(20261214)
    assert.are.same(countsA, countsB)
    assert.are.equal(totalA, totalB)
    assert.are.same(snapA, snapB)
    assert.is_true(totalA >= 40)

    for _, itemId in ipairs(Config.HELD_ITEM_ORDER) do
      local share = countsA[itemId] / totalA
      assert.is_true(share >= 0.08 and share <= 0.30, itemId .. " 占比失衡: " .. tostring(share))
    end
  end)

  it("IceField.step_refill 透传表形态 opts 至闲置冰块回收配置", function()
    local field = IceField.new()
    local rng = Rng.new(20261217)
    local spawned = 0
    for _ = 1, Config.ICE_REFILL_TICKS do
      local s, triggered = IceField.step_refill(field, 10, {}, rng.nextFloat, { now = 1.0 })
      if triggered then
        spawned = s
      end
    end
    assert.is_true(spawned >= 3)

    local removed = {}
    local recycled = 0
    for _ = 1, Config.ICE_REFILL_TICKS do
      local _, triggered, rec = IceField.step_refill(
        field,
        10,
        {},
        rng.nextFloat,
        { now = 3.0, l0Ttl = 1.0, poiTtl = 1.0, maxRecycle = 2 },
        nil,
        function(id)
          removed[#removed + 1] = id
        end
      )
      if triggered then
        recycled = rec
      end
    end

    assert.are.equal(2, recycled)
    assert.are.equal(2, #removed)
  end)
end)

describe("稀有冰块受击半径对齐（1.50m）与权威破冰行为", function()
  local count_fx_events = CombatTestHelpers.count_fx_events

  it("共享配置提供普通 1.20m、稀有 1.50m 受击半径、最大上界 1.50m 及按类别解析真源", function()
    assert.is_near(1.20, Config.ICE_BLOCK_RADIUS, 1e-9)
    assert.is_near(1.50, Config.ICE_RARE_BLOCK_RADIUS, 1e-9)
    assert.is_near(1.50, Config.ICE_BLOCK_MAX_RADIUS, 1e-9)
    assert.is_function(Config.ice_block_radius)
    assert.is_near(1.20, Config.ice_block_radius(Config.ICE_KIND.NORMAL), 1e-9)
    assert.is_near(1.50, Config.ice_block_radius(Config.ICE_KIND.RARE), 1e-9)
    assert.is_near(1.20, Config.ice_block_radius(nil), 1e-9)
  end)

  it("Runtime 顶层接缝：刀尖扫掠落在 (rOut+1.20m, rOut+1.50m] 环形带内时稀有冰块稳定受击破冰而普通冰块不误命中", function()
    local function run_ring_band_probe(iceKind)
      local host = FakeHost.new({ start_time = 0.0, seed = 13101 })
      local rt = Runtime.new(host.ports, { aiEnabled = false })
      rt:on_player_join("p_ring", "RingTester")
      local p = rt:get_player_snapshot("p_ring")
      assert.is_near(0.60, p.stats.bodyRadius, 1e-9)
      assert.is_near(2.50, p.stats.bladeLength, 1e-9)

      -- 玩家立于 L0 开阔区 (0, 0, -45)，rOut = 3.10m；冰块置于 d = 4.45m ∈ (4.30m, 4.60m]
      host:set_player_position("p_ring", 0.0, Config.SPAWN_DEFAULT_Y, -45.0)
      local ice = rt.arena:spawn_gm_ice(iceKind, 4.45, Config.SPAWN_DEFAULT_Y, -45.0, host.ports.clock.rand, 0.0)
      local iceId = ice.id
      local initialHp = ice.hp

      local dt = Config.FIXED_DT
      for _ = 1, 300 do
        host:advance(dt)
        rt:on_step(dt)
      end

      local blocks = rt.arena:get_ice_view()
      return {
        iceId = iceId,
        initialHp = initialHp,
        remainingBlock = blocks[iceId],
        hitEvents = count_fx_events(host, "ice_hit", iceId),
        breakEvents = count_fx_events(host, "ice_break", iceId),
      }
    end

    local rareRes = run_ring_band_probe(Config.ICE_KIND.RARE)
    assert.is_true(rareRes.hitEvents >= 1, "环形带内稀有冰块应触发 ice_hit 受击事件")
    assert.are.equal(1, rareRes.breakEvents, "环形带内稀有冰块持续挥刀应触发 ice_break 破冰反馈")
    assert.is_nil(rareRes.remainingBlock, "稀有冰块击碎后应从冰块表移除")

    local normalRes = run_ring_band_probe(Config.ICE_KIND.NORMAL)
    assert.are.equal(0, normalRes.hitEvents, "同位置普通冰块超出 rOut+1.20m 不得触发 ice_hit")
    assert.are.equal(0, normalRes.breakEvents, "同位置普通冰块不得破冰")
    assert.is_not_nil(normalRes.remainingBlock)
    assert.are.equal(normalRes.initialHp, normalRes.remainingBlock.hp)
  end)

  it("Runtime 顶层接缝：初始刀长（2.5m）紧贴稀有冰块正平边与四角外缘绕行挥刀稳定受击并破冰", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 13102 })
    local rt = Runtime.new(host.ports, { aiEnabled = false })
    rt:on_player_join("p_orbit_rare", "RareEdgeTester")
    local p = rt:get_player_snapshot("p_orbit_rare")
    assert.is_near(2.50, p.stats.bladeLength, 1e-9)

    local iceX, iceZ = 0.0, -45.0
    local ice = rt.arena:spawn_gm_ice(Config.ICE_KIND.RARE, iceX, Config.SPAWN_DEFAULT_Y, iceZ, host.ports.clock.rand, 0.0)
    local iceId = ice.id

    -- 稀有冰块视觉/物理半宽 1.40m，蛋仔体半径 0.60m：
    -- 正平边外缘圆心距 = 2.00m；四角外缘圆心距 = sqrt(1.4^2 + 1.4^2) + 0.60 ≈ 2.58m
    local cornerOffset = 1.40 + 0.60 / math.sqrt(2.0)
    local waypoints = {
      { name = "east_flat", x = iceX + 2.00, z = iceZ },
      { name = "ne_corner", x = iceX + cornerOffset, z = iceZ - cornerOffset },
      { name = "north_flat", x = iceX, z = iceZ - 2.00 },
      { name = "nw_corner", x = iceX - cornerOffset, z = iceZ - cornerOffset },
      { name = "west_flat", x = iceX - 2.00, z = iceZ },
      { name = "sw_corner", x = iceX - cornerOffset, z = iceZ + cornerOffset },
      { name = "south_flat", x = iceX, z = iceZ + 2.00 },
      { name = "se_corner", x = iceX + cornerOffset, z = iceZ + cornerOffset },
    }

    -- 依次贴着每个正平边与四角外缘挥刀，验证每个方位均可稳定命中（含至少 1 次扣血或破冰）
    local dt = Config.FIXED_DT
    local hitWaypoints = 0
    for wi = 1, #waypoints do
      local wp = waypoints[wi]
      local blocksNow = rt.arena:get_ice_view()
      if not blocksNow[iceId] then
        break
      end
      host:set_player_position("p_orbit_rare", wp.x, Config.SPAWN_DEFAULT_Y, wp.z)
      local hpBefore = blocksNow[iceId].hp
      local hitsBefore = count_fx_events(host, "ice_hit", iceId) + count_fx_events(host, "ice_break", iceId)
      for _ = 1, 45 do
        host:advance(dt)
        rt:on_step(dt)
        local curHits = count_fx_events(host, "ice_hit", iceId) + count_fx_events(host, "ice_break", iceId)
        if curHits > hitsBefore then
          hitWaypoints = hitWaypoints + 1
          break
        end
      end
      local blkAfter = rt.arena:get_ice_view()[iceId]
      assert.is_true(blkAfter == nil or blkAfter.hp < hpBefore, "方位 " .. wp.name .. " 贴边/贴角挥刀必须造成扣血或破冰")
    end

    assert.is_true(hitWaypoints >= 8, "绕行 8 个正平边与四角方位均应触发受击并击碎 80HP 稀有冰块")
    assert.are.equal(1, count_fx_events(host, "ice_break", iceId))
    assert.is_nil(rt.arena:get_ice_view()[iceId])
  end)

  it("Runtime 顶层接缝：空间网格跨格边界（X 轴与 Z 轴）下稀有冰块在大半径边缘不被粗筛漏检", function()
    local cases = {
      {
        name = "x_grid_boundary",
        iceX = 15.55, iceZ = -45.0,
        playerX = 20.05, playerZ = -45.0,
      },
      {
        name = "z_grid_boundary",
        iceX = 0.0, iceZ = -44.45,
        playerX = 0.0, playerZ = -39.95,
      },
    }

    for _, c in ipairs(cases) do
      local icx, icz = SpatialGrid.cell_coords(c.iceX, c.iceZ)
      local pcx, pcz = SpatialGrid.cell_coords(c.playerX, c.playerZ)
      assert.is_true(icx ~= pcx or icz ~= pcz, c.name .. " 测试前置条件：冰块与玩家必须位于不同空间网格")

      local function run_cross_cell(kind)
        local host = FakeHost.new({ start_time = 0.0, seed = 13103 })
        local rt = Runtime.new(host.ports, { aiEnabled = false })
        rt:on_player_join("p_cross", "CrossCellTester")
        host:set_player_position("p_cross", c.playerX, Config.SPAWN_DEFAULT_Y, c.playerZ)
        local ice = rt.arena:spawn_gm_ice(kind, c.iceX, Config.SPAWN_DEFAULT_Y, c.iceZ, host.ports.clock.rand, 0.0)
        local initialHp = ice.hp
        local dt = Config.FIXED_DT
        for _ = 1, 60 do
          host:advance(dt)
          rt:on_step(dt)
        end
        return ice.hp < initialHp, count_fx_events(host, "ice_hit", ice.id)
      end

      local rareDamaged, rareHits = run_cross_cell(Config.ICE_KIND.RARE)
      assert.is_true(rareDamaged, c.name .. " 跨格边界稀有冰块不得被粗筛漏检")
      assert.is_true(rareHits >= 1, c.name .. " 跨格边界稀有冰块应产生 ice_hit 事件")

      local normalDamaged, normalHits = run_cross_cell(Config.ICE_KIND.NORMAL)
      assert.is_false(normalDamaged, c.name .. " 同位置普通冰块超出 1.20m 半径不得误命中")
      assert.are.equal(0, normalHits)
    end
  end)
end)
