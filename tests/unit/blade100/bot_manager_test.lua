-- BotManager 直接单元测试：验证窄端口边界、游标轮询、LOD 刷新、多假人脑切换与人口水位管理
local Config = require("common.blade100.config")
local Geometry = require("common.blade100.geometry")
local Stats = require("common.blade100.stats")
local AiConfig = require("server.blade100.domain.ai_config")
local Rng = require("server.blade100.domain.rng")
local SpatialGrid = require("server.blade100.domain.spatial_grid")
local BotManager = require("server.blade100.bot_manager")

local function make_unit(userId, opts)
  opts = opts or {}
  local perm = Stats.copy_stats(nil)
  local run = Stats.copy_stats(nil)
  local stats = Stats.compute(perm, run, false)
  local p = {
    userId = userId,
    name = opts.name or userId,
    isBot = opts.isBot == true,
    isDummy = opts.isDummy == true,
    state = opts.state or Config.PLAYER_STATE.ALIVE,
    permStats = perm,
    runStats = run,
    stats = stats,
    health = stats.maxHealth,
    blades = {},
    anchor = Geometry.create_anchor(0.0, 0.0, stats.bladeSpeedRad),
    shieldEnd = 0.0,
    stunEnd = opts.stunEnd or 0.0,
    slowEnd = 0.0,
    heldItem = opts.heldItem or "",
    respawnCount = opts.respawnCount or 0,
    patrolEnabled = opts.patrolEnabled == true,
  }
  Stats.refill_blades(p)
  return p
end

local function make_mock_world()
  local world = {
    entities = {},
    positions = {},
    leaderUid = nil,
    realCount = 0,
    moveCalls = {},
    jumpCalls = {},
    castCalls = {},
    patrolCalls = {},
    spawnCalls = {},
    despawnCalls = {},
  }

  function world.set_pos(uid, x, z, y)
    world.positions[uid] = { x = x, y = y or Config.SPAWN_DEFAULT_Y, z = z }
  end

  function world.add_real(uid, x, z)
    world.entities[uid] = make_unit(uid, {})
    world.set_pos(uid, x or 0.0, z or 0.0)
    world.realCount = world.realCount + 1
    return world.entities[uid]
  end

  function world.add_dummy(uid, x, z, patrolEnabled)
    local d = make_unit(uid, { isDummy = true, patrolEnabled = patrolEnabled })
    world.entities[uid] = d
    world.set_pos(uid, x or 10.0, z or 0.0)
    return d
  end

  function world.build_snapshots(now)
    local snaps = {}
    local byUid = {}
    for uid, p in pairs(world.entities) do
      if p.state == Config.PLAYER_STATE.ALIVE then
        local pos = world.positions[uid] or { x = 0.0, y = Config.SPAWN_DEFAULT_Y, z = 0.0 }
        local snap = {
          userId = uid,
          player = p,
          x = pos.x,
          y = pos.y,
          z = pos.z,
          thetaPrev = Geometry.base_angle(p.anchor, (now or 0.0) - Config.FIXED_DT),
          dTheta = p.anchor.omegaRad * Config.FIXED_DT,
          rIn = p.stats.bodyRadius,
          rOut = p.stats.bodyRadius + p.stats.bladeLength,
        }
        snaps[#snaps + 1] = snap
        byUid[uid] = snap
      end
    end
    table.sort(snaps, function(a, b) return tostring(a.userId) < tostring(b.userId) end)
    local grid = SpatialGrid.rebuild_snapshots(SpatialGrid.new(), snaps, #snaps)
    return snaps, byUid, grid
  end

  world.ports = {
    spawn_bot_entity = function(botUid, displayName, tierId, archetypeId, opts)
      world.spawnCalls[#world.spawnCalls + 1] = {
        userId = botUid,
        displayName = displayName,
        tier = tierId,
        archetype = archetypeId,
      }
      local b = make_unit(botUid, { name = displayName, isBot = true })
      world.entities[botUid] = b
      local sx = opts and opts.x or 20.0
      local sz = opts and opts.z or 20.0
      world.set_pos(botUid, sx, sz)
      return b
    end,
    despawn_bot_entity = function(botUid, reason)
      world.despawnCalls[#world.despawnCalls + 1] = { userId = botUid, reason = reason }
      world.entities[botUid] = nil
      world.positions[botUid] = nil
      return true
    end,
    move_player = function(uid, dx, dz)
      world.moveCalls[#world.moveCalls + 1] = { userId = uid, x = dx, z = dz }
    end,
    jump_player = function(uid)
      world.jumpCalls[#world.jumpCalls + 1] = uid
    end,
    cast_held_item = function(uid, dirX, dirZ, botSnap, playerGrid)
      world.castCalls[#world.castCalls + 1] = {
        userId = uid,
        dirX = dirX,
        dirZ = dirZ,
        hasSnap = botSnap ~= nil,
        hasGrid = playerGrid ~= nil,
      }
      return { used = true }
    end,
    set_dummy_patrol = function(uid, enabled)
      world.patrolCalls[#world.patrolCalls + 1] = { userId = uid, enabled = enabled }
      local d = world.entities[uid]
      if d then
        d.patrolEnabled = enabled == true
      end
    end,
    get_player_position = function(uid)
      local pos = world.positions[uid]
      if not pos then
        return nil
      end
      return pos.x, pos.y, pos.z
    end,
    get_real_player_count = function()
      return world.realCount
    end,
    get_leader_user_id = function()
      return world.leaderUid
    end,
    is_player_dead = function(uid)
      local p = world.entities[uid]
      return p ~= nil and p.state == Config.PLAYER_STATE.DEAD
    end,
    get_dummy = function(uid)
      local p = world.entities[uid]
      return (p and p.isDummy) and p or nil
    end,
    list_dummy_ids = function()
      local ids = {}
      for uid, p in pairs(world.entities) do
        if p.isDummy then
          ids[#ids + 1] = uid
        end
      end
      return ids
    end,
    collect_alive_real_positions = function(snapByUid, outX, outZ)
      local count = 0
      for uid, p in pairs(world.entities) do
        if (not p.isBot) and (not p.isDummy) and p.state == Config.PLAYER_STATE.ALIVE then
          local snap = snapByUid and snapByUid[uid]
          local pos = snap or world.positions[uid]
          if pos and pos.x ~= nil then
            count = count + 1
            outX[count] = pos.x
            outZ[count] = pos.z
          end
        end
      end
      return count
    end,
  }

  return world
end

describe("BotManager 直接单元测试（只读端口边界 / 游标 / LOD / 多假人脑 / 人口）", function()
  it("不持有 runtime 引用，仅经窄端口下发移动/道具指令且禁用时主动停移", function()
    local world = make_mock_world()
    world.add_real("r1", 0.0, 0.0)
    local mgr = BotManager.new(world.ports, Rng.new(101), { aiEnabled = true })
    assert.is_nil(mgr.runtime)
    assert.is_nil(mgr.host)

    local bot, entry = mgr:spawn_bot({ tier = "elite", archetype = "farmer", x = 15.0, z = 0.0 })
    assert.is_not_nil(bot)
    assert.are.equal(1, #world.spawnCalls)

    local snaps, byUid, grid = world.build_snapshots(1.0)
    local origX, origZ = byUid[bot.userId].x, byUid[bot.userId].z
    -- 直接检验 _apply_decision 经 cast_held_item / move_player / jump_player 端口发出指令且不直接改写 botSnap
    mgr:_apply_decision(bot.userId, bot, byUid[bot.userId], entry, {
      castItem = true,
      castDirX = 1.0,
      castDirZ = 0.0,
      moveX = 3.0,
      moveZ = 4.0,
      wantJump = true,
    }, 1.0, grid)

    assert.are.equal(1, #world.castCalls)
    assert.are.equal(bot.userId, world.castCalls[1].userId)
    assert.is_true(world.castCalls[1].hasSnap)
    assert.is_true(world.castCalls[1].hasGrid)
    assert.are.equal(origX, byUid[bot.userId].x)
    assert.are.equal(origZ, byUid[bot.userId].z)
    assert.are.equal(1, #world.moveCalls)
    assert.is_near(0.6, world.moveCalls[1].x, 1e-6)
    assert.is_near(0.8, world.moveCalls[1].z, 1e-6)
    assert.are.equal(1, #world.jumpCalls)

    -- 关闭 AI 必须下发 (0, 0) 停移指令
    mgr:set_enabled(false)
    assert.are.equal(2, #world.moveCalls)
    assert.are.equal(0.0, world.moveCalls[2].x)
    assert.are.equal(0.0, world.moveCalls[2].z)
  end)

  it("游标轮询严格受 MAX_THINKS_PER_TICK 限制，动态移除游标前后 Bot 后游标不越界且全员被覆盖", function()
    local world = make_mock_world()
    world.add_real("r1", 0.0, 0.0)
    local mgr = BotManager.new(world.ports, Rng.new(202), { aiEnabled = true })
    local ids = {}
    for i = 1, 20 do
      local b = mgr:spawn_bot({ tier = "elite", x = 10.0 + i, z = 0.0 })
      ids[i] = b.userId
    end

    local snaps, byUid, grid = world.build_snapshots(1.0)
    local t1 = mgr:step_tick(1.0, 1, snaps, byUid, grid, SpatialGrid.new(), {}, nil, SpatialGrid.new())
    assert.are.equal(AiConfig.MAX_THINKS_PER_TICK, t1)
    assert.are.equal(AiConfig.MAX_THINKS_PER_TICK + 1, mgr.roundRobinCursor)

    -- 移除游标前方的 5 个 Bot：游标同步前移 5 位保持指向原下一个 Bot
    for i = 1, 5 do
      assert.is_true(mgr:remove_bot(ids[i], "shrink"))
    end
    assert.are.equal(15, mgr:get_bot_count())
    assert.are.equal(AiConfig.MAX_THINKS_PER_TICK + 1 - 5, mgr.roundRobinCursor)

    -- 再步进一帧，剩余 4 个未思考过的 Bot 全部获得思考机会
    local snaps2, byUid2, grid2 = world.build_snapshots(1.0 + Config.FIXED_DT)
    local t2 = mgr:step_tick(1.0 + Config.FIXED_DT, 2, snaps2, byUid2, grid2, SpatialGrid.new(), {}, nil, SpatialGrid.new())
    assert.is_true(t2 >= 4 and t2 <= AiConfig.MAX_THINKS_PER_TICK)
    for i = 17, 20 do
      assert.are.equal(2, mgr.bots[ids[i]].lastThinkTick)
    end
  end)

  it("LOD 刷新按最近存活真人距离划分 0/1/2 三档，无真人时按距中心距离定级且 nearestRealDist=9999", function()
    local world = make_mock_world()
    world.add_real("r1", 0.0, 0.0)
    local mgr = BotManager.new(world.ports, Rng.new(303), { aiEnabled = true })

    local bNear = mgr:spawn_bot({ x = AiConfig.LOD.NEAR_DIST - 5.0, z = 0.0 })
    local bMid = mgr:spawn_bot({ x = AiConfig.LOD.NEAR_DIST + 10.0, z = 0.0 })
    local bFar = mgr:spawn_bot({ x = AiConfig.LOD.MID_DIST + 20.0, z = 0.0 })

    local _, byUid = world.build_snapshots(1.0)
    mgr:_refresh_lod(byUid)
    assert.are.equal(0, mgr.bots[bNear.userId].lodLevel)
    assert.are.equal(1, mgr.bots[bMid.userId].lodLevel)
    assert.are.equal(2, mgr.bots[bFar.userId].lodLevel)

    -- 真人全部死亡后按距场地中心距离判定 LOD，且 nearestRealDist 置为 9999
    world.entities["r1"].state = Config.PLAYER_STATE.DEAD
    world.set_pos(bFar.userId, 5.0, 0.0)
    local _, byUid2 = world.build_snapshots(2.0)
    mgr:_refresh_lod(byUid2)
    assert.are.equal(0, mgr.bots[bFar.userId].lodLevel)
    assert.are.equal(9999.0, mgr.bots[bFar.userId].nearestRealDist)
  end)

  it("多假人脑切换经端口关闭巡逻、纳入思考配额，假人移除后同步清理", function()
    local world = make_mock_world()
    local mgr = BotManager.new(world.ports, Rng.new(404), { aiEnabled = false })

    -- 无假人返回 no_dummy
    local emptyRes = mgr:toggle_dummy_brain(nil, true, "elite")
    assert.is_false(emptyRes.ok)
    assert.are.equal("no_dummy", emptyRes.reason)

    local d1 = world.add_dummy("dummy_1", 10.0, 0.0, true)
    local d2 = world.add_dummy("dummy_2", -10.0, 0.0, true)

    -- 全量开启：必须通过 set_dummy_patrol 端口关闭巡逻而非直接写实体字段
    local onRes = mgr:toggle_dummy_brain(nil, true, "elite")
    assert.is_true(onRes.ok)
    assert.are.equal(2, onRes.toggled)
    assert.is_true(mgr:has_dummy_brains())
    assert.are.equal(2, #world.patrolCalls)
    assert.is_false(d1.patrolEnabled)
    assert.is_false(d2.patrolEnabled)

    -- 仅开启假人脑且全局 aiEnabled=false 时，step_tick 仍驱动假人思考
    local snaps, byUid, grid = world.build_snapshots(1.0)
    local thinks = mgr:step_tick(1.0, 1, snaps, byUid, grid, SpatialGrid.new(), {}, nil, SpatialGrid.new())
    assert.are.equal(2, thinks)

    -- 单假人关闭 + 移除清理
    local offOne = mgr:toggle_dummy_brain("dummy_1", false)
    assert.is_true(offOne.ok)
    assert.are.equal(1, offOne.toggled)
    assert.is_nil(mgr.dummyBrains["dummy_1"])
    assert.is_not_nil(mgr.dummyBrains["dummy_2"])

    mgr:on_dummy_removed("dummy_2")
    assert.is_false(mgr:has_dummy_brains())
  end)

  it("人口水位补位节流与超额优雅退场：先清 Dead 非榜首，宽限期后再淘汰 AOI 外非榜首", function()
    local world = make_mock_world()
    world.add_real("r1", 0.0, 0.0)
    local mgr = BotManager.new(world.ports, Rng.new(505), { aiEnabled = true, targetPopulation = 6 })

    -- 第 1 步最多补 MAX_SPAWN_PER_STEP(4) 个
    mgr:step_population(0.0)
    assert.are.equal(AiConfig.MAX_SPAWN_PER_STEP, mgr:get_bot_count())
    -- 第 2 步补齐至 5 Bot（+ 1 真人 = 6）
    mgr:step_population(2.0)
    assert.are.equal(5, mgr:get_bot_count())

    local b1, b2, b3, b4, b5 = mgr.botList[1], mgr.botList[2], mgr.botList[3], mgr.botList[4], mgr.botList[5]
    world.set_pos(b1, 10.0, 0.0)  -- AOI 内
    world.set_pos(b2, 12.0, 0.0)  -- AOI 内，设成榜首
    world.set_pos(b3, 15.0, 0.0)  -- AOI 内，设成 Dead
    world.set_pos(b4, 160.0, 0.0) -- AOI 外
    world.set_pos(b5, 180.0, 0.0) -- AOI 外
    world.leaderUid = b2
    world.entities[b3].state = Config.PLAYER_STATE.DEAD

    -- 新增 2 真人制造 excess=2（3 真人 + 5 Bot = 8 > 6）
    world.add_real("r2", 2.0, 0.0)
    world.add_real("r3", -2.0, 0.0)

    -- 立即步进：优先退场 Dead 非榜首 b3；剩余 excess=1 未满宽限期不删存活 Bot
    mgr:step_population(10.0)
    assert.is_nil(mgr.bots[b3])
    assert.are.equal(4, mgr:get_bot_count())
    assert.is_true(mgr.bots[b5].pendingRetire)

    -- 宽限期满后优先淘汰最远的 AOI 外非榜首 b5，保留近处与榜首
    mgr:step_population(10.0 + AiConfig.EXCESS_GRACE_SECONDS)
    assert.is_nil(mgr.bots[b5])
    assert.is_not_nil(mgr.bots[b1])
    assert.is_not_nil(mgr.bots[b2])
    assert.are.equal(3, mgr:get_bot_count())
  end)
end)
