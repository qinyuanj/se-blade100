local KernelApi = require("common.kernel.api")
local Config = KernelApi.Config
local Geometry = KernelApi.Geometry
local SpatialTopology = KernelApi.SpatialTopology
local Stats = KernelApi.Stats
local Protocol = require("common.protocol.api").Protocol

local CoreApi = require("server.core.api")
local Rng = CoreApi.Rng
local SpatialGrid = CoreApi.SpatialGrid
local StateMatrix = CoreApi.StateMatrix

local Arena = require("server.combat_arena.arena")
local Combat = require("server.combat_arena.combat")
local IceField = require("server.combat_arena.ice_field")
local LootDrop = require("server.combat_arena.loot_drop")
local Spawner = require("server.combat_arena.spawner")

local Economy = require("server.shop_rank.economy")
local Runtime = require("server.app.api").Runtime
local FakeHost = require("tests.support.fake_host")
local CombatTestHelpers = require("tests.support.combat_test_helpers")

local AiConfig = require("server.ai_bots.ai_config")
local AiItemPolicy = require("server.ai_bots.ai_item_policy")
local AiPerception = require("server.ai_bots.ai_perception")

local function make_combat_player(userId, x, y, z, theta, opts)
  opts = opts or {}
  local runStats = opts.runStats or { lv = 19, cnt = 19, spd = 19, len = 19, move = 0, hp = 0 }
  local stats = Stats.compute(opts.permStats, runStats, false, opts.isRedName == true, false)
  if opts.bladeCount then stats.bladeCount = opts.bladeCount end
  if opts.bladeLength then stats.bladeLength = opts.bladeLength end
  if opts.bladeMaxDur then stats.bladeMaxDur = opts.bladeMaxDur end
  local player = {
    userId = userId,
    name = userId,
    state = Config.PLAYER_STATE.ALIVE,
    permStats = Stats.copy_stats(opts.permStats),
    runStats = Stats.copy_stats(runStats),
    stats = stats,
    health = opts.health or stats.maxHealth,
    blades = {},
    invulnerableEnd = 0.0,
    protectedEnd = 0.0,
    stunEnd = 0.0,
    slowEnd = 0.0,
    speedBoostEnd = 0.0,
    reforgeEnd = 0.0,
    heldItem = opts.heldItem or "",
    x = x,
    y = y or 0.0,
    z = z,
    theta = theta or 0.0,
  }
  for i = 1, stats.bladeCount do
    player.blades[i] = opts.zeroBlades and 0 or stats.bladeMaxDur
  end
  return player
end

local function make_snap(player, dTheta)
  local rIn = player.stats.bodyRadius
  local rOut = rIn + player.stats.bladeLength
  return {
    userId = player.userId,
    player = player,
    x = player.x,
    y = player.y,
    z = player.z,
    prevX = player.x,
    prevZ = player.z,
    rIn = rIn,
    rOut = rOut,
    bodyRadius = rIn,
    thetaPrev = player.theta,
    dTheta = dTheta or (player.stats.bladeSpeedRad * Config.FIXED_DT),
  }
end

describe("QA #4 复活点零底座落点回归（10,000 次采样）", function()
  it("空场、30 人、80 人下各 10,000 次随机复活采样落入底座/柱体/斜坡/台阶严格为 0", function()
    local scenarios = {
      { name = "empty_0", count = 0, seed = 4001 },
      { name = "mid_30", count = 30, seed = 4002 },
      { name = "crowded_80", count = 80, seed = 4003 },
    }
    for _, sc in ipairs(scenarios) do
      local rng = Rng.new(sc.seed)
      local aliveOthers = {}
      for i = 1, sc.count do
        local ang = (i / math.max(1, sc.count)) * math.pi * 2.0
        local r = 38.0 + (i % 5) * 11.0
        aliveOthers[i] = { x = math.cos(ang) * r, y = 0.0, z = math.sin(ang) * r }
      end
      local blockedCenter = 0
      local blockedCapsule = 0
      for _ = 1, 10000 do
        local sx, sy, sz = Spawner.pick_spawn_position(aliveOthers, rng.nextFloat)
        assert.is_near(SpatialTopology.L0_Y, sy, 1e-6)
        assert.is_true(math.abs(sx) <= SpatialTopology.SAFE_HALF_EXTENT + 1e-6)
        assert.is_true(math.abs(sz) <= SpatialTopology.SAFE_HALF_EXTENT + 1e-6)
        if SpatialTopology.is_spawn_point_blocked(sx, sz, 0.0) then
          blockedCenter = blockedCenter + 1
        end
        if SpatialTopology.is_spawn_point_blocked(sx, sz, Config.BODY_RADIUS) then
          blockedCapsule = blockedCapsule + 1
        end
      end
      assert.are.equal(0, blockedCenter, sc.name .. " center blocked > 0")
      assert.are.equal(0, blockedCapsule, sc.name .. " capsule blocked > 0")
    end
  end)
end)

describe("QA #3A 跨楼板隔板拦截回归（拆冰/拾取/PvP）", function()
  it("楼板正下方起跳与 Step1 无法隔板拆上方冰块，同层与斜坡口正常拆冰 100%", function()
    -- 1. 楼板正下方起跳 (y=1.5) 攻 L1 角落冰块 (22, 3.6, -22) -> 0 命中
    local field1 = IceField.new()
    local iceCorner = IceField.spawn_gm_ice(field1, Config.ICE_KIND.RARE, 22.0, 3.6, -22.0, function() return 0.1 end, 0.0)
    local pJump = make_combat_player("jump_under", 22.0, 1.5, -22.0, 0.0)
    local hits1 = 0
    IceField.step_combat(field1, { make_snap(pJump, math.pi * 0.5) }, nil, 1.0, function() hits1 = hits1 + 1 end)
    assert.are.equal(0, hits1)
    assert.are.equal(iceCorner.maxHp, iceCorner.hp)

    -- 2. 站 Step1 (0, 1.8, -27.5) 用满级长刀扫 L1 纵深冰块 (6, 3.6, -19.5) -> 0 命中
    local field2 = IceField.new()
    local iceDeep = IceField.spawn_gm_ice(field2, Config.ICE_KIND.RARE, 6.0, 3.6, -19.5, function() return 0.1 end, 0.0)
    local pStep1 = make_combat_player("step1_sweeper", 0.0, 1.8, -27.5, 0.0)
    local hits2 = 0
    IceField.step_combat(field2, { make_snap(pStep1, math.pi * 0.5) }, nil, 1.0, function() hits2 = hits2 + 1 end)
    assert.are.equal(0, hits2)
    assert.are.equal(iceDeep.maxHp, iceDeep.hp)

    -- 3. 同层 L1 正常拆冰 -> 100% 命中
    local field3 = IceField.new()
    IceField.spawn_gm_ice(field3, Config.ICE_KIND.RARE, 22.0, 3.6, -22.0, function() return 0.1 end, 0.0)
    local pSameL1 = make_combat_player("same_l1", 19.0, 3.6, -22.0, 0.0)
    local hits3 = 0
    IceField.step_combat(field3, { make_snap(pSameL1, math.pi * 0.5) }, nil, 1.0, function() hits3 = hits3 + 1 end)
    assert.are.equal(1, hits3)

    -- 4. 东斜坡口 (28.0, 2.84, 0.0) 拆 L1 坡顶冰块 (24.8, 3.6, 0.0) -> 100% 命中
    local field4 = IceField.new()
    IceField.spawn_gm_ice(field4, Config.ICE_KIND.NORMAL, 24.8, 3.6, 0.0, function() return 0.1 end, 0.0)
    local pRamp = make_combat_player("on_ramp", 28.0, 2.84, 0.0, 0.0)
    local hits4 = 0
    IceField.step_combat(field4, { make_snap(pRamp, math.pi * 0.5) }, nil, 1.0, function() hits4 = hits4 + 1 end)
    assert.are.equal(1, hits4)
  end)

  it("楼板正下方起跳无法隔板吸取上方掉落物，同层与斜坡正常拾取 100%", function()
    local world = LootDrop.new_world()
    local dropL1 = LootDrop.spawn(world, {
      x = 22.0, y = 3.6, z = -22.0,
      rewardKind = "upgrade", rewardId = "blade_level",
      pickupLockSec = 0.0,
    }, 0.0)

    local pJump = make_combat_player("jump_picker", 22.0, 1.5, -22.0, 0.0)
    local gJump = SpatialGrid.rebuild_snapshots(SpatialGrid.new(), { make_snap(pJump) })
    assert.is_nil(LootDrop.find_body_picker(gJump, dropL1, 1.0))

    local pSame = make_combat_player("same_picker", 22.5, 3.6, -22.0, 0.0)
    local gSame = SpatialGrid.rebuild_snapshots(SpatialGrid.new(), { make_snap(pSame) })
    local pickedSame = LootDrop.find_body_picker(gSame, dropL1, 1.0)
    assert.is_not_nil(pickedSame)
    assert.are.equal("same_picker", pickedSame.userId)

    local dropRampTop = LootDrop.spawn(world, {
      x = 25.4, y = 3.6, z = 0.0,
      rewardKind = "upgrade", rewardId = "blade_level",
      pickupLockSec = 0.0,
    }, 0.0)
    local pRamp = make_combat_player("ramp_picker", 26.8, 3.30, 0.0, 0.0)
    local gRamp = SpatialGrid.rebuild_snapshots(SpatialGrid.new(), { make_snap(pRamp) })
    local pickedRamp = LootDrop.find_body_picker(gRamp, dropRampTop, 1.0)
    assert.is_not_nil(pickedRamp)
    assert.are.equal("ramp_picker", pickedRamp.userId)
  end)

  it("楼板正下方起跳与上方玩家 PvP 拼刀和砍身全部被拦截，斜坡口正常交互", function()
    local cs1 = Combat.new_state()
    local pUnder = make_combat_player("under", 22.0, 1.5, -22.0, 0.0)
    local pAbove = make_combat_player("above", 20.0, 3.6, -22.0, math.pi)
    local clashChanged, damaged = Combat.step_pvp(cs1, { make_snap(pUnder, 0.5), make_snap(pAbove, 0.5) }, nil, 1, 1.0, {})
    assert.is_true(clashChanged == nil or (not clashChanged.under and not clashChanged.above))
    assert.is_true(damaged == nil or (not damaged.under and not damaged.above))
    assert.are.equal(pAbove.stats.maxHealth, pAbove.health)
    assert.are.equal(pAbove.stats.bladeCount, Stats.count_alive_blades(pAbove))

    local cs2 = Combat.new_state()
    local pRampA = make_combat_player("rampA", 28.0, 2.84, 0.0, 0.0)
    local pRampB = make_combat_player("rampB", 24.8, 3.6, 0.0, math.pi, { zeroBlades = true })
    local _, dmgRamp = Combat.step_pvp(cs2, { make_snap(pRampA, 0.5), make_snap(pRampB, 0.5) }, nil, 1, 1.0, {})
    assert.is_not_nil(dmgRamp)
    assert.is_true(dmgRamp.rampB == true)
    assert.is_true(pRampB.health < pRampB.stats.maxHealth)
  end)
end)

describe("QA #3B 防同点速刷冰块回归（Plan B_opt）", function()
  it("L0 随机与 POI 补刷均不会落在常态或红名满配刀阵原地可及范围内", function()
    local rng = Rng.new(12345)
    local camper = make_combat_player("l0_camper", 0.0, 0.0, -45.0, 0.0)
    local camperPos = { { x = camper.x, y = camper.y, z = camper.z } }
    local x, y, z
    for _ = 1, 10 do
      x, y, z = Spawner.pick_ice_position({}, camperPos, rng.nextFloat)
    end

    local field = IceField.new()
    local ice = IceField.spawn_gm_ice(field, Config.ICE_KIND.NORMAL, x, y, z, function() return 0.1 end, 0.0)
    local hitsWithoutMoving = 0
    IceField.step_combat(field, { make_snap(camper, 0.5) }, nil, 1.0, function()
      hitsWithoutMoving = hitsWithoutMoving + 1
    end)

    assert.are.equal(0, hitsWithoutMoving, "L0 随机补刷不得被站桩满配刀阵立即命中")
    assert.is_not_nil(field.blocks[ice.id])

    local redRng = Rng.new(12345)
    local redCamper = make_combat_player("l0_red_camper", 0.0, 0.0, -45.0, 0.0, { isRedName = true })
    local redReach = redCamper.stats.bodyRadius + redCamper.stats.bladeLength + Config.ICE_BLOCK_RADIUS
    local nearestX, nearestY, nearestZ = nil, nil, nil
    local nearestDist = math.huge
    for _ = 1, 1500 do
      local rx, ry, rz = Spawner.pick_ice_position({}, camperPos, redRng.nextFloat)
      local d = Geometry.xz_distance(rx, rz, redCamper.x, redCamper.z)
      if d < nearestDist then
        nearestDist = d
        nearestX, nearestY, nearestZ = rx, ry, rz
      end
    end
    assert.is_true(nearestDist > redReach, "L0 随机补刷距人下界必须大于红名满配触及半径 14.1m")

    local redField = IceField.new()
    local redIce = IceField.spawn_gm_ice(
      redField, Config.ICE_KIND.NORMAL, nearestX, nearestY, nearestZ, function() return 0.1 end, 0.0
    )
    local redHits = 0
    IceField.step_combat(redField, { make_snap(redCamper, 0.5) }, nil, 1.0, function()
      redHits = redHits + 1
    end)
    assert.are.equal(0, redHits, "红名满配站桩不得原地命中最近一次 L0 随机补刷冰块")
    assert.is_not_nil(redField.blocks[redIce.id])

    local l1Anchor = SpatialTopology.POI_ANCHORS.L1[1]
    assert.is_not_nil(l1Anchor)
    local poiRedPos = { { x = l1Anchor.x + 14.05, y = l1Anchor.y, z = l1Anchor.z } }
    local poiRng = Rng.new(24680)
    for _ = 1, 80 do
      local px, py, pz, picked = Spawner.pick_poi_ice_anchor({}, poiRedPos, poiRng.nextFloat)
      if picked ~= nil then
        local d = Geometry.xz_distance(px, pz, poiRedPos[1].x, poiRedPos[1].z)
        if math.abs((py or 0.0) - poiRedPos[1].y) <= Config.MAX_HEIGHT_DIFF then
          assert.is_true(d > redReach, "POI 补刷距人下界必须大于红名满配触及半径 14.1m")
        end
      end
    end
  end)

  it("8.5m 站桩连拆 60s 原地复刷严格为 0，20s 冷却内远退不复刷且到期后恢复", function()
    local field = IceField.new()
    local rng = Rng.new(3001)
    local target = Spawner.target_ice_count(30)

    -- 初始填满冰块
    for _ = 1, 12 do
      IceField.refill(field, target, {}, rng.nextFloat, nil, 0.0)
    end

    -- 按 id 确定性选取一个 L1 POI 冰块作为测试点
    local poiBlock = nil
    for _, blk in pairs(field.blocks) do
      if blk.poiAnchorIdx ~= nil and SpatialTopology.get_layer_index(blk.y) == 1 then
        if (poiBlock == nil) or (tostring(blk.id) < tostring(poiBlock.id)) then
          poiBlock = blk
        end
      end
    end
    assert.is_not_nil(poiBlock, "expected spawned POI block with poiAnchorIdx")
    local anchorX, anchorY, anchorZ = poiBlock.x, poiBlock.y, poiBlock.z
    local anchorIdx = poiBlock.poiAnchorIdx
    local targetIceId = poiBlock.id

    -- 用满级长刀在 8.5m 处击碎它
    local camper = make_combat_player("camper", anchorX - 8.5, anchorY, anchorZ, 0.0)
    local camperPos = { { x = camper.x, y = camper.y, z = camper.z } }
    local poiBroken = false
    for tick = 1, 30 do
      local tNow = tick * Config.FIXED_DT
      IceField.step_combat(field, { make_snap(camper, 0.5) }, nil, tNow, function(iceId, _, _, _, broken)
        if iceId == targetIceId and broken then poiBroken = true end
      end)
      if poiBroken then break end
    end
    assert.is_true(poiBroken)

    -- 连续 60s（每 2.0s 补刷一次），站桩 8.5m 原地复刷次数必须严格为 0
    local respawnAtSameSpot = 0
    for step = 1, 30 do
      local tNow = 1.0 + step * Config.ICE_REFILL_INTERVAL
      IceField.refill(field, target, camperPos, rng.nextFloat, function(b)
        if b.poiAnchorIdx == anchorIdx then
          respawnAtSameSpot = respawnAtSameSpot + 1
        end
      end, tNow)
    end
    assert.are.equal(0, respawnAtSameSpot)

    -- 验证单点 20s 冷却：远离 40m 后，在冷却内不复刷，超过 20s 冷却后可复刷
    local field2 = IceField.new()
    local rng2 = Rng.new(3002)
    for _ = 1, 12 do
      IceField.refill(field2, target, {}, rng2.nextFloat, nil, 0.0)
    end
    local targetBlk = nil
    for _, blk in pairs(field2.blocks) do
      if blk.poiAnchorIdx ~= nil then
        targetBlk = blk
        break
      end
    end
    assert.is_not_nil(targetBlk)
    local tidx = targetBlk.poiAnchorIdx
    local breaker = make_combat_player("breaker", targetBlk.x - 2.0, targetBlk.y, targetBlk.z, 0.0)
    IceField.step_combat(field2, { make_snap(breaker, 1.0) }, nil, 10.0)
    assert.is_nil(field2.blocks[targetBlk.id])

    -- 撤到远处，在 t=12..28（< 30.0s 冷却期）绝不能刷到 tidx
    local spawnedDuringCd = 0
    for t = 12.0, 28.0, 2.0 do
      IceField.refill(field2, target, {}, rng2.nextFloat, function(b)
        if b.poiAnchorIdx == tidx then
          spawnedDuringCd = spawnedDuringCd + 1
        end
      end, t)
    end
    assert.are.equal(0, spawnedDuringCd)

    -- 超过 t=30.0s 冷却期后，清理其他冰块留出空位，应允许重新刷回 tidx
    local spawnedAfterCd = 0
    for step = 1, 10 do
      IceField.refill(field2, target + 20, {}, rng2.nextFloat, function(b)
        if b.poiAnchorIdx == tidx then
          spawnedAfterCd = spawnedAfterCd + 1
        end
      end, 32.0 + step * 2.0)
    end
    assert.is_true(spawnedAfterCd >= 1)
  end)
end)

describe("QA #2 & #5 服务端 1.2 全链路改版回归", function()
  it("永久强化 6 项均支持连买 19 次达 Lv.20，第 20 次才报 perm_stat_capped；减时卡上限保持 12", function()
    local eco = Economy.new()
    local player = {
      userId = "shopper_1_2",
      state = Config.PLAYER_STATE.ALIVE,
      permStats = Stats.copy_stats(nil),
      runStats = Stats.copy_stats(nil),
      permRespawnCharmCount = 0,
      stats = Stats.compute(nil, nil, false, false, false),
      health = Config.BASE_MAX_HEALTH,
      blades = {},
      anchor = Geometry.create_anchor(0.0, 0.0, math.rad(Config.BASE_BLADE_SPEED_DEG)),
      slowEnd = 0.0,
      speedBoostEnd = 0.0,
    }
    Stats.refill_blades(player)

    local permGoods = {
      { id = Config.GOODS_ID.PERM_LV, key = "lv" },
      { id = Config.GOODS_ID.PERM_CNT, key = "cnt" },
      { id = Config.GOODS_ID.PERM_SPD, key = "spd" },
      { id = Config.GOODS_ID.PERM_LEN, key = "len" },
      { id = Config.GOODS_ID.PERM_MOVE, key = "move" },
      { id = Config.GOODS_ID.PERM_HP, key = "hp" },
    }
    for _, g in ipairs(permGoods) do
      for step = 1, 19 do
        local res = eco:process_purchase(player, player.userId, g.id, 1, g.key .. "_" .. step, step)
        assert.is_true(res.ok, g.key .. " step " .. step .. " should succeed")
        assert.are.equal(step, res.newValue)
      end
      local over = eco:process_purchase(player, player.userId, g.id, 1, g.key .. "_20", 20)
      assert.is_false(over.ok)
      assert.are.equal("perm_stat_capped", over.reason)
    end
    assert.are.equal(20, player.stats.bladeLevel)
    assert.are.equal(21, player.stats.bladeCount)
    assert.are.equal(360, player.stats.bladeSpeedDeg)
    assert.are.equal(12.0, player.stats.bladeLength)
    assert.are.equal(2400, player.stats.maxHealth)

    for step = 1, 12 do
      local res = eco:process_purchase(player, player.userId, Config.GOODS_ID.RESPAWN_CHARM, 1, "charm_" .. step, 30 + step)
      assert.is_true(res.ok)
    end
    local overCharm = eco:process_purchase(player, player.userId, Config.GOODS_ID.RESPAWN_CHARM, 1, "charm_13", 43)
    assert.is_false(overCharm.ok)
    assert.are.equal("respawn_charm_capped", overCharm.reason)
  end)

  it("加速符与无敌盾施法、状态叠加、定时器自动过期、2.0s 单刀重铸及拾取道具/强化修 1 把刀全链路", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 5001 })
    local rt = Runtime.new(host.ports)
    rt:on_player_join("u1", "测试蛋")
    host:set_player_position("u1", 0.0, 2.0, 0.0)
    local p0 = rt:get_player_snapshot("u1")
    assert.are.equal(Config.BASE_MAX_HEALTH, p0.health)
    assert.are.equal(2, p0.stats.bladeCount)

    -- 1. 减速与加速符叠加 + 定时自动过期（先中 10s 冰雪球推进 5s 后开 10s 加速符，验证减速先过期回 12.0、再加速过期回 6.0）
    assert.is_true(rt:on_gm_command("u1", { action = "reset_stats" }, true).ok)
    rt:on_player_join("u_slower", "减速助手")
    host:set_player_position("u_slower", 4.0, 2.0, 0.0)
    assert.is_true(rt:on_gm_command("u_slower", { action = "give_held_item", itemId = Config.HELD_ITEM.SNOWBALL }, true).ok)
    assert.is_true(rt:on_intent("u_slower", { kind = Config.INTENT_KIND.USE_HELD_ITEM }).used)
    rt:on_player_leave("u_slower")
    assert.is_true(rt:get_player_snapshot("u1").isSlowed)
    assert.is_near(3.0, rt:get_player_snapshot("u1").stats.walkSpeed, 1e-6)

    -- 推进 5.0s（减速还剩 ~5.0s）后施放加速符（10.0s）-> 加速叠减速 = 6.0 m/s
    host:tick_frames(rt, 150, Config.FIXED_DT)
    assert.is_true(rt:on_gm_command("u1", { action = "give_held_item", itemId = Config.HELD_ITEM.SPEED_BOOST }, true).ok)
    local resSpd = rt:on_intent("u1", { kind = Config.INTENT_KIND.USE_HELD_ITEM })
    assert.is_true(resSpd.used)
    assert.are.equal(Config.HELD_ITEM.SPEED_BOOST, resSpd.itemId)
    local pSlowSpd = rt:get_player_snapshot("u1")
    assert.is_true(pSlowSpd.isSlowed)
    assert.is_true(pSlowSpd.isSpeedBoosted)
    assert.is_near(6.0, pSlowSpd.stats.walkSpeed, 1e-6)

    -- 推进 5.1s 减速先到期 -> 自动恢复加速 12.0 m/s
    host:tick_frames(rt, 155, Config.FIXED_DT)
    local pAfterSlow = rt:get_player_snapshot("u1")
    assert.is_false(pAfterSlow.isSlowed)
    assert.is_true(pAfterSlow.isSpeedBoosted)
    assert.is_near(12.0, pAfterSlow.stats.walkSpeed, 1e-6)

    -- 再推进 5.2s 加速符到期 -> 必须自动过期回 6.0 m/s（不能永不过期！）
    host:tick_frames(rt, 160, Config.FIXED_DT)
    local pAfterBoost = rt:get_player_snapshot("u1")
    assert.is_false(pAfterBoost.isSpeedBoosted)
    assert.are.equal(0.0, pAfterBoost.speedBoostEnd)
    assert.is_near(6.0, pAfterBoost.stats.walkSpeed, 1e-6)

    -- 2. 无敌盾施法：清 protected/stun/slow 但保留 speedBoostEnd
    assert.is_true(rt:on_gm_command("u1", { action = "give_held_item", itemId = Config.HELD_ITEM.SPEED_BOOST }, true).ok)
    assert.is_true(rt:on_intent("u1", { kind = Config.INTENT_KIND.USE_HELD_ITEM }).used)
    rt:on_player_join("u_slower2", "减速助手2")
    local ux, uy, uz = host.ports.world.get_player_position("u1")
    host:set_player_position("u_slower2", ux + 4.0, uy, uz)
    assert.is_true(rt:on_gm_command("u_slower2", { action = "give_held_item", itemId = Config.HELD_ITEM.SNOWBALL }, true).ok)
    assert.is_true(rt:on_intent("u_slower2", { kind = Config.INTENT_KIND.USE_HELD_ITEM }).used)
    rt:on_player_leave("u_slower2")
    -- 用传送符叠加保护态（0.2s 落地保护），再立刻施放无敌盾验证清除 protected/slow 且保留 speedBoost
    assert.is_true(rt:on_gm_command("u1", { action = "give_held_item", itemId = Config.HELD_ITEM.TELEPORT }, true).ok)
    assert.is_true(rt:on_intent("u1", { kind = Config.INTENT_KIND.USE_HELD_ITEM, dir = { x = 1, z = 0 } }).used)
    local pBeforeShield = rt:get_player_snapshot("u1")
    assert.is_true(pBeforeShield.isProtected)
    assert.is_true(pBeforeShield.isSlowed)
    assert.is_true(pBeforeShield.isSpeedBoosted)

    assert.is_true(rt:on_gm_command("u1", { action = "give_held_item", itemId = Config.HELD_ITEM.INVULNERABLE_SHIELD }, true).ok)
    local resInv = rt:on_intent("u1", { kind = Config.INTENT_KIND.USE_HELD_ITEM })
    assert.is_true(resInv.used)
    assert.are.equal(Config.HELD_ITEM.INVULNERABLE_SHIELD, resInv.itemId)
    local pInv = rt:get_player_snapshot("u1")
    assert.is_true(pInv.isInvulnerable)
    assert.are.equal(0.0, pInv.protectedEnd)
    assert.are.equal(0.0, pInv.slowEnd)
    assert.is_true(pInv.isSpeedBoosted)
    assert.is_near(12.0, pInv.stats.walkSpeed, 1e-6)

    -- 3. 刀全碎 2.0s 自动恢复 1 把刀，绝不继续自动恢复第 2 把
    assert.is_true(rt:on_gm_command("u1", { action = "break_all_blades" }, true).ok)
    host:tick_frames(rt, 55, Config.FIXED_DT)
    assert.are.equal(0, rt:get_player_snapshot("u1").aliveBladeCount)
    host:tick_frames(rt, 10, Config.FIXED_DT)
    local pReforged = rt:get_player_snapshot("u1")
    assert.are.equal(1, pReforged.aliveBladeCount)
    assert.are.equal(0.0, pReforged.reforgeEnd)
    host:tick_frames(rt, 120, Config.FIXED_DT)
    assert.are.equal(1, rt:get_player_snapshot("u1").aliveBladeCount)

    -- 4. 破冰产生真实世界掉落主动道具，全碎后拾取恢复 1 把碎刀并清重铸计时
    local heldIce = CombatTestHelpers.find_or_spawn_ice(host, rt, {
      rewardKind = "held",
      gmUserId = "u1",
    })
    assert.is_not_nil(heldIce)
    local expectedItem = heldIce.rewardId
    local beforeDrops = {}
    for id in pairs(rt:get_room_snapshot().worldDrops) do
      beforeDrops[id] = true
    end
    -- 由临时辅助玩家破冰产生主动道具掉落物，再退场不抢拾
    rt:on_player_join("u_breaker", "破冰助手")
    assert.is_true(rt:on_gm_command("u_breaker", { action = "reset_stats" }, true).ok)
    for _ = 1, 10 do
      assert.is_true(rt:on_gm_command("u_breaker", { action = "upgrade_stat", stat = "lv" }, true).ok)
    end
    host:set_player_position("u1", -80.0, 2.0, -80.0)
    host:set_player_position("u_breaker", heldIce.x - 2.0, heldIce.y, heldIce.z)
    local newDrop = nil
    for _ = 1, 60 do
      host:tick_frames(rt, 2, Config.FIXED_DT)
      local drops = rt:get_room_snapshot().worldDrops
      for id, d in pairs(drops) do
        if not beforeDrops[id] and d.rewardKind == "held" and d.rewardId == expectedItem then
          newDrop = d
          break
        end
      end
      if newDrop then
        break
      end
    end
    rt:on_player_leave("u_breaker")
    assert.is_not_nil(newDrop, "expected breaking held ice to spawn a held item drop")

    -- 等待防瞬吸锁过期后全碎刀并走近拾取
    local lockTicks = math.ceil((Config.ICE_PICKUP_LOCK_SEC or 0.5) / Config.FIXED_DT) + 2
    host:tick_frames(rt, lockTicks, Config.FIXED_DT)
    assert.is_true(rt:on_gm_command("u1", { action = "break_all_blades" }, true).ok)
    assert.are.equal(0, rt:get_player_snapshot("u1").aliveBladeCount)
    assert.is_true(rt:get_player_snapshot("u1").reforgeEnd > 0.0)
    host:set_player_position("u1", newDrop.x, newDrop.y, newDrop.z)
    host:tick_frames(rt, 1, Config.FIXED_DT)
    local pPicked = rt:get_player_snapshot("u1")
    assert.are.equal(expectedItem, pPicked.heldItem)
    assert.are.equal(1, pPicked.aliveBladeCount)
    assert.are.equal(0.0, pPicked.reforgeEnd)
  end)

  it("AI 道具策略正确施放加速符与无敌盾且避免在已有长效态时浪费", function()
    local tier = AiConfig.get_tier("elite")
    local bot = make_combat_player("bot_ai", 0.0, 0.0, 0.0, 0.0, { heldItem = Config.HELD_ITEM.SPEED_BOOST })
    local perc = AiPerception.new_buffer()
    perc.selfX, perc.selfY, perc.selfZ = 0.0, 0.0, 0.0
    perc.selfHpRatio = 0.40
    perc.selfAliveBlades = 2
    perc.selfSlowed = true
    perc.selfSpeedBoosted = false
    perc.selfSpeedBoostRemain = 0.0
    perc.threatCount = 1
    perc.threats[1].dist = 12.0
    perc.threats[1].protected = false
    perc.threats[1].advRatio = 0.8
    perc.primaryThreat = perc.threats[1]

    -- 被减速且敌在附近 -> 开加速符
    local useSpd = AiItemPolicy.decide(bot, perc, AiConfig.INTENT.FLEE, -10.0, tier, 0, 10.0)
    assert.is_true(useSpd)

    -- 已有加速 > 2.0s -> 不浪费
    perc.selfSpeedBoosted = true
    perc.selfSpeedBoostRemain = 6.0
    local wasteSpd = AiItemPolicy.decide(bot, perc, AiConfig.INTENT.FLEE, -10.0, tier, 0, 10.0)
    assert.is_false(wasteSpd)

    -- 持无敌盾且残血遇敌 -> 开盾
    bot.heldItem = Config.HELD_ITEM.INVULNERABLE_SHIELD
    perc.selfInvulnerable = false
    perc.selfInvulnerableRemain = 0.0
    local useShield = AiItemPolicy.decide(bot, perc, AiConfig.INTENT.FLEE, -10.0, tier, 0, 10.0)
    assert.is_true(useShield)

    -- 已有长无敌 -> 不浪费
    perc.selfInvulnerable = true
    perc.selfInvulnerableRemain = 6.0
    local wasteShield = AiItemPolicy.decide(bot, perc, AiConfig.INTENT.FLEE, -10.0, tier, 0, 10.0)
    assert.is_false(wasteShield)
  end)
end)

describe("高台物理接地标高、宽坡跨高差 3D 遮挡与刷冰锚点校准顶层接缝回归 (#130)", function()
  local count_fx_events = CombatTestHelpers.count_fx_events

  local UPGRADE_STAT_KEY = {
    [Config.UPGRADE_TYPE.BLADE_LEVEL] = "lv",
    [Config.UPGRADE_TYPE.BLADE_COUNT] = "cnt",
    [Config.UPGRADE_TYPE.BLADE_SPEED] = "spd",
    [Config.UPGRADE_TYPE.BLADE_LENGTH] = "len",
    [Config.UPGRADE_TYPE.WALK_SPEED] = "move",
    [Config.UPGRADE_TYPE.MAX_HEALTH] = "hp",
  }

  local function apply_run_upgrades(rt, userId, counts)
    for upgradeType, n in pairs(counts) do
      local statKey = UPGRADE_STAT_KEY[upgradeType]
      if statKey and n and n > 0 then
        CombatTestHelpers.gm_upgrade(rt, userId, statKey, n)
      end
    end
  end

  it("Runtime 顶层接缝：真实物理接地 sy≈3.59 下 4 处高台承重结构上方普通/稀有冰块均可破冰，且贴身 PvP 正常拼刀、扣血与击杀", function()
    -- 采集自试玩态的真实物理接地浮点坐标：站在 L1 (3.6m) 台面时脚底存在 ~0.01m 下沉（3.589~3.593m）
    local livePoiCases = {
      {
        name = "ne_core_poi10_ice1269",
        ix = 54.0, iy = 3.6, iz = -54.0, kind = Config.ICE_KIND.RARE,
        sx = 54.02424240112305, sy = 3.5899999141693115, sz = -56.02117919921875,
        lenSteps = 1,
      },
      {
        name = "se_pillar_ne_poi15_ice280",
        ix = 61.5, iy = 3.6, iz = 46.5, kind = Config.ICE_KIND.RARE,
        sx = 59.564048767089844, sy = 3.5929112434387207, sz = 45.47428894042969,
        lenSteps = 0,
      },
      {
        name = "se_pillar_se_poi14_normal",
        ix = 61.5, iy = 3.6, iz = 61.5, kind = Config.ICE_KIND.NORMAL,
        sx = 59.5, sy = 3.5900001525878906, sz = 61.5,
        lenSteps = 0,
      },
      {
        name = "sw_pier_c_poi16_rare",
        ix = -54.0, iy = 3.6, iz = 54.0, kind = Config.ICE_KIND.RARE,
        sx = -52.0, sy = 3.5900001525878906, sz = 54.0,
        lenSteps = 0,
      },
    }

    for idx, tc in ipairs(livePoiCases) do
      local host = FakeHost.new({ start_time = 10.0, seed = 6100 + idx })
      local rt = Runtime.new(host.ports)
      rt:on_player_join("u_ice", "破冰蛋")
      apply_run_upgrades(rt, "u_ice", {
        [Config.UPGRADE_TYPE.BLADE_LEVEL] = (tc.kind == Config.ICE_KIND.RARE) and 2 or 0,
        [Config.UPGRADE_TYPE.BLADE_LENGTH] = tc.lenSteps,
      })
      host:set_player_position("u_ice", tc.sx, tc.sy, tc.sz)

      local ice = rt.arena:spawn_gm_ice(tc.kind, tc.ix, tc.iy, tc.iz, host.ports.clock.rand, host.ports.clock.now())
      host:tick_frames(rt, 120, Config.FIXED_DT)

      local blocks = rt.arena:get_ice_view()
      assert.is_nil(blocks[ice.id], tc.name .. " 在 L1 真实接地 sy≈3.59 下必须成功击碎冰块")
      assert.is_true(count_fx_events(host, "ice_hit") > 0, tc.name .. " 必须产生 ice_hit 事件")
      assert.is_true(count_fx_events(host, "ice_break") > 0, tc.name .. " 必须产生 ice_break 事件")
    end

    -- 活体样本 __bot_26 vs __bot_31：SE 真实物理接地 sy≈3.59 下 L1 承重墩上方贴身 PvP 正常拼刀、扣血并完成击杀
    local pvpHost = FakeHost.new({ start_time = 10.0, seed = 6199 })
    local pvpRt = Runtime.new(pvpHost.ports)
    pvpRt:on_player_join("p26", "斗士甲")
    pvpRt:on_player_join("p31", "斗士乙")
    CombatTestHelpers.wait_immunity_end(pvpHost, pvpRt, { "p26", "p31" })
    apply_run_upgrades(pvpRt, "p26", {
      [Config.UPGRADE_TYPE.BLADE_LEVEL] = 3,
      [Config.UPGRADE_TYPE.BLADE_COUNT] = 2,
    })
    apply_run_upgrades(pvpRt, "p31", {
      [Config.UPGRADE_TYPE.BLADE_LEVEL] = 2,
      [Config.UPGRADE_TYPE.BLADE_COUNT] = 2,
    })
    CombatTestHelpers.damage_player_to(pvpHost, pvpRt, "p31", 30, { x = 140.0, y = 2.0, z = 140.0 })
    pvpHost:set_player_position("p26", 59.564048767089844, 3.5929112434387207, 45.47428894042969)
    pvpHost:set_player_position("p31", 59.9664306640625, 3.592738628387451, 44.680442810058594)

    pvpHost:tick_frames(pvpRt, 120, Config.FIXED_DT)

    local p26Snap = pvpRt:get_player_snapshot("p26")
    local p31Snap = pvpRt:get_player_snapshot("p31")
    assert.is_true(count_fx_events(pvpHost, "blade_clash") > 0, "L1 承重墩上方贴身对决必须触发拼刀")
    assert.is_true(count_fx_events(pvpHost, "player_hit") > 0, "L1 承重墩上方贴身对决必须触发本体受击")
    assert.is_true(
      p31Snap.state == Config.PLAYER_STATE.DEAD or p26Snap.state == Config.PLAYER_STATE.DEAD,
      "L1 承重墩上方贴身对决必须能够完成击杀"
    )
    assert.is_true(count_fx_events(pvpHost, "player_kill") >= 1, "L1 承重墩上方贴身对决必须广播 player_kill 事件")
    assert.is_true((p26Snap.killStreak or 0) >= 1 or (p31Snap.killStreak or 0) >= 1)
  end)

  it("Runtime 顶层接缝：高台承重墩上方释放传送符不被底层柱自锁，而面对本层真实立柱（L1/L2）严格碰撞退让", function()
    local host = FakeHost.new({ start_time = 20.0, seed = 6201 })
    local rt = Runtime.new(host.ports)
    rt:on_player_join("u_tp", "瞬移蛋")

    -- 1. 站在 L1 ne_core 承重墩正上方（sy=3.59）朝 -X 释放传送符：完整前进 10m，不被底层 ne_core 自锁
    host:set_player_position("u_tp", 56.4, 3.59, -54.0)
    CombatTestHelpers.gm_give_item(rt, "u_tp", Config.HELD_ITEM.TELEPORT)
    local resOverPier = rt:on_intent("u_tp", { kind = Config.INTENT_KIND.USE_HELD_ITEM, dir = { x = -1.0, z = 0.0 } })
    assert.is_true(resOverPier.used)
    local x1, y1, z1 = host.ports.world.get_player_position("u_tp")
    assert.is_near(56.4 - Config.TELEPORT_DISTANCE, x1, 1e-5)
    assert.is_near(3.59, y1, 1e-6)
    assert.is_near(-54.0, z1, 1e-6)

    -- 2. 站在 L1 真实接地 sy=3.59 朝本层中心立柱 l2_center_support (x∈[-2,2], y∈[3.6,6.8]) 释放传送符：必须截断退让
    host:set_player_position("u_tp", -5.5, 3.59, 0.0)
    CombatTestHelpers.gm_give_item(rt, "u_tp", Config.HELD_ITEM.TELEPORT)
    local resL1Pillar = rt:on_intent("u_tp", { kind = Config.INTENT_KIND.USE_HELD_ITEM, dir = { x = 1.0, z = 0.0 } })
    assert.is_true(resL1Pillar.used)
    local x2 = host.ports.world.get_player_position("u_tp")
    assert.is_true(x2 > -5.5 and x2 <= -2.0, "L1 传送符不得穿透 l2_center_support，实际 x=" .. tostring(x2))

    -- 3. 站在 L2 王座真实接地 sy=7.19 朝本层中心立柱 l2_throne_shaft (x∈[-1.38,1.38], y∈[7.2,11.76]) 释放传送符：必须截断退让
    host:set_player_position("u_tp", -4.5, 7.19, 0.0)
    CombatTestHelpers.gm_give_item(rt, "u_tp", Config.HELD_ITEM.TELEPORT)
    local resL2Pillar = rt:on_intent("u_tp", { kind = Config.INTENT_KIND.USE_HELD_ITEM, dir = { x = 1.0, z = 0.0 } })
    assert.is_true(resL2Pillar.used)
    local x3 = host.ports.world.get_player_position("u_tp")
    assert.is_true(x3 > -4.5 and x3 <= -1.38, "L2 传送符不得穿透 l2_throne_shaft，实际 x=" .. tostring(x3))
  end)

  it("Runtime 顶层接缝：高台真实接地 sy≈3.59 可正常拾取同层掉落物，同时 L0 正下方起跳隔板无法偷破冰或偷吸掉落物", function()
    local host = FakeHost.new({ start_time = 25.0, seed = 6202 })
    local rt = Runtime.new(host.ports)
    rt:on_player_join("u_under", "楼下蛋")
    rt:on_player_join("u_top", "楼上蛋")
    apply_run_upgrades(rt, "u_under", {
      [Config.UPGRADE_TYPE.BLADE_LEVEL] = 10,
      [Config.UPGRADE_TYPE.BLADE_LENGTH] = 10,
    })

    -- 在 L1 东北高台无柱区上方放冰块，在 ne_core 承重墩上方放无锁掉落物
    local topIce = rt.arena:spawn_gm_ice(Config.ICE_KIND.NORMAL, 46.0, 3.6, -54.0, host.ports.clock.rand, host.ports.clock.now())
    local topDrop = rt.arena:spawn_drop({
      x = 54.0, y = 3.6, z = -54.0,
      rewardKind = "upgrade",
      rewardId = "blade_level",
      rewardType = Config.UPGRADE_TYPE.BLADE_LEVEL,
      pickupLockSec = 0.0,
    }, host.ports.clock.now())

    -- L0 正下方起跳（y=1.5）尝试隔板破冰与吸取掉落物：全部拦截
    host:set_player_position("u_under", 46.0, 1.5, -54.0)
    host:set_player_position("u_top", -80.0, 0.0, -80.0)
    host:tick_frames(rt, 45, Config.FIXED_DT)
    assert.are.equal(topIce.maxHp, topIce.hp, "楼板正下方起跳不得隔板消耗上方冰块耐久")

    host:set_player_position("u_under", 54.0, 1.5, -54.0)
    host:tick_frames(rt, 15, Config.FIXED_DT)
    local dropsAfterUnder = rt.arena:get_drop_view()
    assert.is_not_nil(dropsAfterUnder[topDrop.id], "楼板正下方起跳不得隔板吸取高台掉落物")

    -- L1 真实物理接地 sy=3.59 站在 ne_core 正上方拾取同层掉落物：立即生效
    local beforeLv = rt:get_player_snapshot("u_top").runStats.lv
    host:set_player_position("u_top", 54.0, 3.59, -54.0)
    host:tick_frames(rt, 2, Config.FIXED_DT)
    local dropsAfterTop = rt.arena:get_drop_view()
    assert.is_nil(dropsAfterTop[topDrop.id], "L1 真实接地 sy=3.59 必须正常拾取承重墩上方掉落物")
    assert.are.equal(beforeLv + 1, rt:get_player_snapshot("u_top").runStats.lv)
  end)

  it("Runtime 顶层接缝：宽坡跨高差拼刀与纵深破冰正常生效，而跨悬崖大高差偷袭与同层真立柱隔墙攻击 100% 拦截", function()
    -- 1. 东北宽坡 (54, 2.16, -39.2) 与 L1 ne_core 上方 (54, 3.59, -50.0) 跨高差拼刀与本体受击
    local clashHost = FakeHost.new({ start_time = 30.0, seed = 6203 })
    local clashRt = Runtime.new(clashHost.ports)
    clashRt:on_player_join("u_ramp", "坡上蛋")
    clashRt:on_player_join("u_l1", "台上蛋")
    CombatTestHelpers.wait_immunity_end(clashHost, clashRt, { "u_ramp", "u_l1" })
    apply_run_upgrades(clashRt, "u_ramp", {
      [Config.UPGRADE_TYPE.BLADE_LENGTH] = 19,
      [Config.UPGRADE_TYPE.BLADE_COUNT] = 2,
    })
    apply_run_upgrades(clashRt, "u_l1", {
      [Config.UPGRADE_TYPE.BLADE_LENGTH] = 19,
      [Config.UPGRADE_TYPE.BLADE_COUNT] = 2,
    })
    clashHost:set_player_position("u_ramp", 54.0, 2.16, -39.2)
    clashHost:set_player_position("u_l1", 54.0, 3.59, -50.0)

    clashHost:tick_frames(clashRt, 90, Config.FIXED_DT)
    assert.is_true(count_fx_events(clashHost, "blade_clash") > 0, "宽坡向承重墩上方高台跨高差对决必须正常拼刀")
    assert.is_true(count_fx_events(clashHost, "player_hit") > 0, "宽坡向承重墩上方高台跨高差对决必须正常造成本体伤害")

    -- 1b. 不等长刀跨高差拼刀：东北宽坡满级长刀蛋仔 (54, 2.16, -39.2) vs ne_core 正上方初始短刀蛋仔 (54, 3.59, -52.5)
    -- 短刀蛋仔 rOut=3.1m，其整个刀阵（z ∈ [-55.6, -49.4]）完全位于 ne_core 水平投影（z ∈ [-59, -49]）内，
    -- 拼刀接触点必落入 ne_core 投影内；按水平投影比例线性插值接触点高度后，不得被底层 ne_core 误判遮挡。
    local asymHost = FakeHost.new({ start_time = 30.0, seed = 6205 })
    local asymRt = Runtime.new(asymHost.ports)
    asymRt:on_player_join("u_ramp_long", "坡上长刀蛋")
    asymRt:on_player_join("u_pier_short", "墩上短刀蛋")
    CombatTestHelpers.wait_immunity_end(asymHost, asymRt, { "u_ramp_long", "u_pier_short" })
    apply_run_upgrades(asymRt, "u_ramp_long", {
      [Config.UPGRADE_TYPE.BLADE_LENGTH] = 19,
      [Config.UPGRADE_TYPE.BLADE_COUNT] = 4,
    })
    apply_run_upgrades(asymRt, "u_pier_short", {
      [Config.UPGRADE_TYPE.BLADE_COUNT] = 4,
    })
    asymHost:set_player_position("u_ramp_long", 54.0, 2.16, -39.2)
    asymHost:set_player_position("u_pier_short", 54.0, 3.59, -52.5)

    asymHost:tick_frames(asymRt, 120, Config.FIXED_DT)
    assert.is_true(
      count_fx_events(asymHost, "blade_clash") > 0,
      "东北宽坡长刀蛋仔 vs ne_core 上方短刀蛋仔跨高差拼刀（接触点在 ne_core 投影内）不得被底层承重墩误遮挡"
    )

    -- 1c. 双端同处一条宽坡坡顶交界带（ramp_main_east：28.0,y=2.84 vs 26.5,y=3.41，横跨 L1 楼板带）实战拼刀与本体伤害
    local sameRampHost = FakeHost.new({ start_time = 30.0, seed = 6206 })
    local sameRampRt = Runtime.new(sameRampHost.ports)
    sameRampRt:on_player_join("u_ramp_lo", "坡中蛋")
    sameRampRt:on_player_join("u_ramp_hi", "坡顶蛋")
    CombatTestHelpers.wait_immunity_end(sameRampHost, sameRampRt, { "u_ramp_lo", "u_ramp_hi" })
    apply_run_upgrades(sameRampRt, "u_ramp_lo", {
      [Config.UPGRADE_TYPE.BLADE_LEVEL] = 3,
      [Config.UPGRADE_TYPE.BLADE_COUNT] = 2,
    })
    apply_run_upgrades(sameRampRt, "u_ramp_hi", {
      [Config.UPGRADE_TYPE.BLADE_LEVEL] = 1,
      [Config.UPGRADE_TYPE.BLADE_COUNT] = 2,
    })
    sameRampHost:set_player_position("u_ramp_lo", 28.0, 2.84, 0.0)
    sameRampHost:set_player_position("u_ramp_hi", 26.5, 3.41, 0.0)

    sameRampHost:tick_frames(sameRampRt, 120, Config.FIXED_DT)
    local pRampLoSnap = sameRampRt:get_player_snapshot("u_ramp_lo")
    local pRampHiSnap = sameRampRt:get_player_snapshot("u_ramp_hi")
    assert.is_true(
      count_fx_events(sameRampHost, "blade_clash") > 0,
      "双端同处一条宽坡坡顶交界带必须正常触发拼刀"
    )
    assert.is_true(
      count_fx_events(sameRampHost, "player_hit") > 0,
      "双端同处一条宽坡坡顶交界带必须正常造成本体伤害"
    )
    assert.is_true(
      pRampHiSnap.health < pRampHiSnap.stats.maxHealth or pRampLoSnap.health < pRampLoSnap.stats.maxHealth,
      "双端同处一条宽坡坡顶交界带实战对决后至少一方应产生真实扣血"
    )

    -- 2. 东宽坡 (29.8, 2.159, 0.0) 正对坡口扫向高台纵深开阔区冰块 (20.5, 3.6, 0.0)（距离 9.3m，超出 4m 锚点圆）
    local rampIceHost = FakeHost.new({ start_time = 30.0, seed = 6204 })
    local rampIceRt = Runtime.new(rampIceHost.ports)
    rampIceRt:on_player_join("u_ramp_ice", "破坡冰蛋")
    apply_run_upgrades(rampIceRt, "u_ramp_ice", {
      [Config.UPGRADE_TYPE.BLADE_LENGTH] = 19,
      [Config.UPGRADE_TYPE.BLADE_LEVEL] = 5,
    })
    rampIceHost:set_player_position("u_ramp_ice", 29.8, 2.159, 0.0)
    local deepIce = rampIceRt.arena:spawn_gm_ice(Config.ICE_KIND.NORMAL, 20.5, 3.6, 0.0, rampIceHost.ports.clock.rand, rampIceHost.ports.clock.now())
    rampIceHost:tick_frames(rampIceRt, 90, Config.FIXED_DT)
    local deepBlocks = rampIceRt.arena:get_ice_view()
    assert.is_true(deepBlocks[deepIce.id] == nil or deepIce.hp < deepIce.maxHp, "宽坡沿坡口纵深扫击高台冰块必须正常命中")

    -- 3. 反例守卫：跨悬崖大高差偷袭（|dy|=2.19 > 1.6）与 L1/L2 真实接地隔本层真立柱攻击必须 100% 拦截
    local guardCases = {
      {
        name = "cliff_dy_gt_1_6",
        ax = 15.0, ay = 1.4, az = -29.0,
        bx = 15.0, by = 3.59, bz = -23.0,
        lenSteps = 19,
        checkZeroClash = true,
      },
      {
        name = "l1_real_pillar_l2_center_support_clash",
        ax = -3.5, ay = 3.59, az = 0.0,
        bx = 3.5, by = 3.59, bz = 0.0,
        lenSteps = 1,
        checkZeroClash = true,
      },
      {
        name = "l1_real_pillar_l2_center_support_body",
        ax = -3.5, ay = 3.59, az = 0.0,
        bx = 3.5, by = 3.59, bz = 0.0,
        lenSteps = 19,
        checkZeroClash = false,
      },
      {
        name = "l2_real_pillar_throne_shaft_clash",
        ax = -3.5, ay = 7.19, az = 0.0,
        bx = 3.5, by = 7.19, bz = 0.0,
        lenSteps = 1,
        checkZeroClash = true,
      },
      {
        name = "l2_real_pillar_throne_shaft_body",
        ax = -3.5, ay = 7.19, az = 0.0,
        bx = 3.5, by = 7.19, bz = 0.0,
        lenSteps = 19,
        checkZeroClash = false,
      },
    }

    for idx, gc in ipairs(guardCases) do
      local gHost = FakeHost.new({ start_time = 40.0, seed = 6210 + idx })
      local gRt = Runtime.new(gHost.ports)
      gRt:on_player_join("ga", "攻方")
      gRt:on_player_join("gb", "守方")
      CombatTestHelpers.wait_immunity_end(gHost, gRt, { "ga", "gb" })
      apply_run_upgrades(gRt, "ga", {
        [Config.UPGRADE_TYPE.BLADE_LENGTH] = gc.lenSteps,
        [Config.UPGRADE_TYPE.BLADE_COUNT] = 4,
      })
      apply_run_upgrades(gRt, "gb", {
        [Config.UPGRADE_TYPE.BLADE_LENGTH] = gc.lenSteps,
        [Config.UPGRADE_TYPE.BLADE_COUNT] = 4,
      })
      gHost:set_player_position("ga", gc.ax, gc.ay, gc.az)
      gHost:set_player_position("gb", gc.bx, gc.by, gc.bz)

      gHost:tick_frames(gRt, 60, Config.FIXED_DT)
      local pASnap = gRt:get_player_snapshot("ga")
      local pBSnap = gRt:get_player_snapshot("gb")
      if gc.checkZeroClash then
        assert.are.equal(0, count_fx_events(gHost, "blade_clash"), gc.name .. " 必须严格拦截拼刀")
      end
      assert.are.equal(0, count_fx_events(gHost, "player_hit"), gc.name .. " 必须严格拦截本体伤害")
      assert.are.equal(pASnap.stats.maxHealth, pASnap.health, gc.name)
      assert.are.equal(pBSnap.stats.maxHealth, pBSnap.health, gc.name)
    end
  end)
end)
