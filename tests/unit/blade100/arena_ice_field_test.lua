local Kernel = require("common.kernel.api")
local Config = Kernel.Config
local Geometry = Kernel.Geometry
local Stats = Kernel.Stats
local ServerCore = require("server.core.api")
local Rng = ServerCore.Rng
local SpatialGrid = ServerCore.SpatialGrid
local CombatArena = require("server.combat_arena.api")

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

describe("Arena 门面：冰块子域（补刷、空间网格、破冰扫掠、冷却与离场清理）", function()
  it("定时补冰按配额刷新，严格遵守与玩家和已有冰块的安全间距，并同步维护空间网格", function()
    local arena = CombatArena.new()
    local rng = Rng.new(2026076)
    local rand = rng.nextFloat
    local alivePlayers = {
      { x = 0.0, y = Config.SPAWN_DEFAULT_Y, z = 0.0 },
      { x = 35.0, y = Config.SPAWN_DEFAULT_Y, z = -25.0 },
    }
    local spawnedBlocks = {}
    local target = arena:target_ice_count(2)

    for i = 1, Config.ICE_REFILL_TICKS - 1 do
      local count, triggered = arena:step_ice_refill(target, function()
        error("未到补冰周期不得计算存活玩家列表")
      end, rand)
      assert.are.equal(0, count)
      assert.is_false(triggered)
    end
    assert.are.equal(0, arena:get_ice_count())
    assert.is_false(arena:has_ice_blocks())

    local spawned, triggered = arena:step_ice_refill(target, function()
      return alivePlayers
    end, rand, function(block)
      spawnedBlocks[#spawnedBlocks + 1] = block
    end)
    assert.is_true(triggered)
    assert.is_true(spawned > 0)
    assert.are.equal(spawned, arena:get_ice_count())
    assert.is_true(arena:has_ice_blocks())

    local blocks, iceGrid = arena:get_ice_view()
    assert.is_table(blocks)
    assert.is_table(iceGrid)
    assert.are.equal(spawned, #spawnedBlocks)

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
  end)

  it("破冰扫掠命中按最早 uHit 与 UserId 字典序确定性归属，破冰后同步清理冰块表与空间网格", function()
    local arena = CombatArena.new()
    local rng = Rng.new(7602)
    local rand = rng.nextFloat

    -- 1. 更早 uHit 胜出（尽管 userId 字典序更靠后）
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

    -- 2. 同帧 uHit 相等时按 userId 字典序唯一归属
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

    local ice = arena:spawn_gm_ice(Config.ICE_KIND.RARE, 0.0, Config.SPAWN_DEFAULT_Y, 0.0, rand)
    assert.are.equal(Config.ICE_RARE_HP, ice.hp)

    local snap = make_snap_hitting_at_u("p1", ice, 3.0, 0.30, 1)
    local snaps = { snap }
    local playerGrid = SpatialGrid.rebuild_snapshots(SpatialGrid.new(), snaps)

    local hitCount = 0
    local function onHit()
      hitCount = hitCount + 1
    end

    -- 首次命中 t = 1.0
    arena:step_ice_combat(snaps, playerGrid, 1.0, onHit)
    assert.are.equal(1, hitCount)
    assert.are.equal(Config.ICE_RARE_HP - 10, ice.hp)

    -- 冷却内 t = 1.0 + ICE_HIT_COOLDOWN * 0.5 不得重复扣血
    arena:step_ice_combat(snaps, playerGrid, 1.0 + Config.ICE_HIT_COOLDOWN * 0.5, onHit)
    assert.are.equal(1, hitCount)
    assert.are.equal(Config.ICE_RARE_HP - 10, ice.hp)

    -- 冷却到期 t = 1.0 + ICE_HIT_COOLDOWN 再次扣血
    local tSecond = 1.0 + Config.ICE_HIT_COOLDOWN
    arena:step_ice_combat(snaps, playerGrid, tSecond, onHit)
    assert.are.equal(2, hitCount)
    assert.are.equal(Config.ICE_RARE_HP - 20, ice.hp)

    -- 玩家离场清理冷却后，即便仍在冷却窗口内也可立即再次命中
    arena:clear_player("p1")
    arena:step_ice_combat(snaps, playerGrid, tSecond + 0.01, onHit)
    assert.are.equal(3, hitCount)
    assert.are.equal(Config.ICE_RARE_HP - 30, ice.hp)
  end)

  it("GM 冰块清空仅移除 gmSpawned 冰块并同步清理空间网格，保留自然刷新的冰块", function()
    local arena = CombatArena.new()
    local rng = Rng.new(7604)
    local rand = rng.nextFloat

    local naturalSpawned = arena:refill_ice(5, {}, rand)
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
end)
