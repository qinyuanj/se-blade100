local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
local Stats = require("common.kernel.api").Stats
local AiConfig = require("server.ai_bots.ai_config")
local Rng = require("server.core.api").Rng
local SpatialGrid = require("server.core.api").SpatialGrid
local BotManager = require("server.ai_bots.api").BotManager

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
    invulnerableEnd = opts.invulnerableEnd or 0.0,
    protectedEnd = opts.protectedEnd or 0.0,
    stunEnd = opts.stunEnd or 0.0,
    slowEnd = 0.0,
    heldItem = opts.heldItem or "",
    respawnCount = opts.respawnCount or 0,
    killCount = 0,
    killAchievedAt = opts.killAchievedAt or 0.0,
    killAchievedSeq = opts.killAchievedSeq or 0,
    patrolEnabled = opts.patrolEnabled == true,
  }
  Stats.refill_blades(p)
  return p
end

local function make_mock_world()
  local world = {
    entities = {},
    positions = {},
    deathOrders = {},
    deathTimes = {},
    realCount = 0,
    moveCalls = {},
    jumpCalls = {},
    castCalls = {},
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
    is_player_dead = function(uid)
      local p = world.entities[uid]
      return p ~= nil and p.state == Config.PLAYER_STATE.DEAD
    end,
    get_death_order = function(uid)
      return world.deathOrders[uid]
    end,
    get_death_time = function(uid)
      return world.deathTimes[uid]
    end,
    get_kill_board_meta = function(uid)
      local p = world.entities[uid]
      if not p then
        return nil
      end
      return p.killCount or 0, p.killAchievedAt or 0.0, p.killAchievedSeq or 0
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

describe("BotManager 直接单元测试（只读端口边界 / 游标 / LOD / 人口）", function()
  it("不持有 runtime 引用，仅经窄端口下发移动/道具指令且禁用时主动停移", function()
    local world = make_mock_world()
    world.add_real("r1", 0.0, 0.0)
    local mgr = BotManager.new(world.ports, Rng.new(101), { aiEnabled = true })
    assert.is_nil(mgr.runtime)
    assert.is_nil(mgr.host)

    local bot, entry = mgr:spawn_bot({ tier = "elite", archetype = "farmer", x = 15.0, z = 0.0 })
    assert.is_not_nil(bot)
    assert.are.equal(1, #world.spawnCalls)

    local _, byUid, grid = world.build_snapshots(1.0)
    local origX, origZ = byUid[bot.userId].x, byUid[bot.userId].z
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

    for i = 1, 5 do
      assert.is_true(mgr:remove_bot(ids[i], "shrink"))
    end
    assert.are.equal(15, mgr:get_bot_count())
    assert.are.equal(AiConfig.MAX_THINKS_PER_TICK + 1 - 5, mgr.roundRobinCursor)

    local snaps2, byUid2, grid2 = world.build_snapshots(1.0 + Config.FIXED_DT)
    local t2 = mgr:step_tick(1.0 + Config.FIXED_DT, 2, snaps2, byUid2, grid2, SpatialGrid.new(), {}, nil, SpatialGrid.new())
    assert.is_true(t2 >= 4 and t2 <= AiConfig.MAX_THINKS_PER_TICK)
    for i = 17, 20 do
      assert.are.equal(2, mgr.bots[ids[i]].lastThinkTick)
    end
  end)

  it("LOD 刷新按最近未阵亡真人距离划分 0/1/2 三档，无真人时按距中心距离定级且 nearestRealDist=9999", function()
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

    world.entities["r1"].state = Config.PLAYER_STATE.DEAD
    world.set_pos(bFar.userId, 5.0, 0.0)
    local _, byUid2 = world.build_snapshots(2.0)
    mgr:_refresh_lod(byUid2)
    assert.are.equal(0, mgr.bots[bFar.userId].lodLevel)
    assert.are.equal(9999.0, mgr.bots[bFar.userId].nearestRealDist)
  end)

  it("不保留假人 AI 大脑路径，禁用 AI 时 step_tick 早退且正式 AI 开关保持可用", function()
    local world = make_mock_world()
    world.add_real("r1", 0.0, 0.0)
    local mgr = BotManager.new(world.ports, Rng.new(404), { aiEnabled = false })

    assert.is_nil(mgr.dummyBrains)
    assert.is_nil(mgr.has_dummy_brains)
    assert.is_nil(mgr.toggle_dummy_brain)
    assert.is_nil(mgr.on_dummy_removed)

    local bot = mgr:spawn_bot({ tier = "elite", x = 12.0, z = 0.0 })
    assert.is_not_nil(bot)
    local snaps, byUid, grid = world.build_snapshots(1.0)
    assert.are.equal(0, mgr:step_tick(1.0, 1, snaps, byUid, grid, SpatialGrid.new(), {}, nil, SpatialGrid.new()))

    mgr:set_enabled(true)
    assert.is_true(mgr:is_enabled())
    local thinks = mgr:step_tick(1.0 + Config.FIXED_DT, 2, snaps, byUid, grid, SpatialGrid.new(), {}, nil, SpatialGrid.new())
    assert.are.equal(1, thinks)
  end)

  it("人口水位补位节流与超额已阵亡退场：经窄端口按阵亡先后清理且不对已阵亡个体下发停移", function()
    local world = make_mock_world()
    world.add_real("r1", 0.0, 0.0)
    local mgr = BotManager.new(world.ports, Rng.new(505), { aiEnabled = true, targetPopulation = 6 })
    assert.is_nil(mgr.ports.get_leader_user_id)
    assert.is_nil(mgr.runtime)
    assert.is_nil(mgr.host)
    assert.is_function(mgr.ports.is_player_dead)
    assert.is_function(mgr.ports.get_death_order)
    assert.is_function(mgr.ports.get_death_time)
    assert.is_function(mgr.ports.get_kill_board_meta)

    mgr:step_population(0.0)
    assert.are.equal(AiConfig.MAX_SPAWN_PER_STEP, mgr:get_bot_count())
    mgr:step_population(2.0)
    assert.are.equal(5, mgr:get_bot_count())

    local b1, b2, b3, b4, b5 = mgr.botList[1], mgr.botList[2], mgr.botList[3], mgr.botList[4], mgr.botList[5]
    world.entities[b3].state = Config.PLAYER_STATE.DEAD
    world.deathOrders[b3] = 2
    world.deathTimes[b3] = 1.0
    world.entities[b4].state = Config.PLAYER_STATE.DEAD
    world.deathOrders[b4] = 1
    world.deathTimes[b4] = 1.0
    world.entities[b5].killCount = 5

    world.add_real("r2", 2.0, 0.0)
    world.add_real("r3", -2.0, 0.0)

    mgr:step_population(10.0)
    assert.is_nil(mgr.bots[b4])
    assert.is_nil(mgr.bots[b3])
    assert.are.equal(3, mgr:get_bot_count())
    assert.is_not_nil(mgr.bots[b1])
    assert.is_not_nil(mgr.bots[b2])
    assert.is_not_nil(mgr.bots[b5])
    assert.are.equal(b4, world.despawnCalls[1].userId)
    assert.are.equal(b3, world.despawnCalls[2].userId)
    for _, call in ipairs(world.moveCalls) do
      assert.are_not.equal(b3, call.userId)
      assert.are_not.equal(b4, call.userId)
    end
    assert.is_nil(AiConfig.RETIRE_MIN_AOI_DIST)

    world.entities[b1].state = Config.PLAYER_STATE.DEAD
    world.deathOrders[b1] = 3
    world.deathTimes[b1] = 12.0
    mgr:set_target_population(2)
    mgr:step_population(12.0)
    assert.is_not_nil(mgr.bots[b1], "与巡检同帧刚进入阵亡的 Bot 不得在击杀当帧被销毁")
    mgr:step_population(14.0)
    assert.is_nil(mgr.bots[b1], "跨帧后下一轮巡检正常按超额清理已阵亡 Bot")
  end)

  it("百人硬上限巡检遇同帧刚阵亡 Bot 时不改删高击杀未阵亡者，顺延至下一帧优先清理该阵亡 Bot", function()
    local world = make_mock_world()
    for i = 1, 99 do
      world.add_real("r" .. i, 0.0, 0.0)
    end
    local mgr = BotManager.new(world.ports, Rng.new(213), { aiEnabled = true, targetPopulation = 99, maxBots = 120 })
    local alive = mgr:spawn_bot({ tier = "novice", archetype = "farmer" }).userId
    local dead = mgr:spawn_bot({ tier = "novice", archetype = "farmer" }).userId
    world.entities[alive].killCount = 12
    world.entities[dead].killCount = 0

    local patrolNow = AiConfig.POPULATION_STEP_TICKS * Config.FIXED_DT
    for tick = 1, AiConfig.POPULATION_STEP_TICKS - 1 do
      mgr:tick_population(tick * Config.FIXED_DT)
    end
    world.entities[dead].state = Config.PLAYER_STATE.DEAD
    world.deathOrders[dead] = 1
    world.deathTimes[dead] = patrolNow
    mgr:tick_population(patrolNow)

    assert.is_not_nil(mgr.bots[alive], "硬上限巡检不得因同帧阵亡不可删而改删未阵亡高击杀 Bot")
    assert.is_not_nil(mgr.bots[dead], "同帧刚阵亡 Bot 当帧不得销毁")
    assert.are.equal(0, #world.despawnCalls)

    local nextNow = patrolNow + Config.FIXED_DT
    mgr:tick_population(nextNow)
    assert.is_nil(mgr.bots[dead], "顺延硬上限应在下一帧立即清理已跨帧的阵亡 Bot 而不等下一轮 2s 巡检")
    assert.is_not_nil(mgr.bots[alive], "阵亡 Bot 清理压回硬上限后不得再删未阵亡 Bot")
    assert.are.equal(1, #world.despawnCalls)
    assert.are.equal(dead, world.despawnCalls[1].userId)
  end)

  it("硬上限延期当轮跳过常规强删，且延期回落水位后清空旧超额计时", function()
    local world = make_mock_world()
    for i = 1, 98 do
      world.add_real("r" .. i, 0.0, 0.0)
    end
    local mgr = BotManager.new(world.ports, Rng.new(214), { aiEnabled = true, targetPopulation = 99, maxBots = 120 })
    local topAlive = mgr:spawn_bot({ tier = "novice", archetype = "farmer" }).userId
    local otherAlive = mgr:spawn_bot({ tier = "novice", archetype = "farmer" }).userId
    world.entities[topAlive].killCount = 15
    assert.are.equal(100, world.realCount + mgr:get_bot_count())

    mgr:step_population(0.0)
    mgr:step_population(8.0)

    local dead = mgr:spawn_bot({ tier = "novice", archetype = "farmer" }).userId
    assert.are.equal(101, world.realCount + mgr:get_bot_count())
    world.entities[dead].state = Config.PLAYER_STATE.DEAD
    world.deathOrders[dead] = 1
    world.deathTimes[dead] = 10.0
    mgr:step_population(10.0)
    assert.is_not_nil(mgr.bots[topAlive], "硬上限延期当轮不得继续走常规强删移除高击杀 Bot")
    assert.is_not_nil(mgr.bots[otherAlive])
    assert.is_not_nil(mgr.bots[dead])
    assert.are.equal(0, #world.despawnCalls)

    mgr:tick_population(10.0 + Config.FIXED_DT)
    assert.is_nil(mgr.bots[dead], "下一安全帧应立即清理同帧阵亡的 Bot")
    assert.is_not_nil(mgr.bots[topAlive], "清理阵亡 Bot 后总人数回到目标水位不得再删未阵亡 Bot")
    assert.is_not_nil(mgr.bots[otherAlive])

    local mgr2World = make_mock_world()
    for i = 1, 99 do
      mgr2World.add_real("r" .. i, 0.0, 0.0)
    end
    local mgr2 = BotManager.new(mgr2World.ports, Rng.new(215), { aiEnabled = true, targetPopulation = 100, maxBots = 120 })
    local keep = mgr2:spawn_bot({ tier = "novice", archetype = "farmer" }).userId
    mgr2World.entities[keep].killCount = 20
    assert.are.equal(100, mgr2World.realCount + mgr2:get_bot_count())

    mgr2:step_population(0.0)
    mgr2:step_population(8.0)
    local dying = mgr2:spawn_bot({ tier = "novice", archetype = "farmer" }).userId
    mgr2World.entities[dying].state = Config.PLAYER_STATE.DEAD
    mgr2World.deathOrders[dying] = 1
    mgr2World.deathTimes[dying] = 10.0
    mgr2:step_population(10.0)
    mgr2:tick_population(10.0 + Config.FIXED_DT)
    assert.is_nil(mgr2.bots[dying], "前置：延期清理已将总人数压回目标 100")
    assert.is_nil(mgr2World.entities[dying])

    mgr2:set_target_population(99)
    mgr2:step_population(12.0)
    mgr2:step_population(20.0)
    assert.is_not_nil(mgr2.bots[keep], "延期清回水位后再次超额应从新一轮重新计满 10s，第 8s 不得强删")
  end)

  it("在爬与跨断隙执行态个体不占 16/tick 常规思考配额，且濒死同层受威胁时在阶段 A 紧急中止逃生 (#108)", function()
    local SpatialTopology = require("common.kernel.api").SpatialTopology
    local world = make_mock_world()
    world.add_real("r1", 0.0, -30.0)
    local mgr = BotManager.new(world.ports, Rng.new(606), { aiEnabled = true })

    local climbPortal = SpatialTopology.CLIMB_PORTALS[1]
    local gapPortal = SpatialTopology.GAP_PORTALS[1]

    local climber = mgr:spawn_bot({ tier = "elite", archetype = "farmer", x = 0.0, z = -29.2 })
    world.set_pos(climber.userId, 0.0, -29.2, 0.8)
    local climberSt = mgr.bots[climber.userId].aiState
    climberSt.climbPhase = AiConfig.CLIMB_PHASE.CLIMB_SEG1
    climberSt.climbSlot = climbPortal.slotIndex
    climberSt.climbPortal = climbPortal
    climberSt.climbGateOpen = true
    climberSt.currentIntent = AiConfig.INTENT.FARM_ICE

    local jumper = mgr:spawn_bot({ tier = "elite", archetype = "farmer", x = -46.2, z = 54.0 })
    world.set_pos(jumper.userId, -46.2, 54.0, 3.6)
    local jumperSt = mgr.bots[jumper.userId].aiState
    jumperSt.gapPhase = AiConfig.GAP_PHASE.APPROACH
    jumperSt.gapPortal = gapPortal
    jumperSt.gapEnterTime = 1.0

    local snaps1, byUid1, grid1 = world.build_snapshots(1.0)
    local thinks1 = mgr:step_tick(1.0, 1, snaps1, byUid1, grid1, SpatialGrid.new(), {}, nil, SpatialGrid.new())
    assert.are.equal(0, thinks1, "active climb/gap continuation bots must not consume regular think budget")

    local idleBots = {}
    for i = 1, 16 do
      local b = mgr:spawn_bot({ tier = "elite", archetype = "farmer", x = 4.0 + i, z = -34.0 })
      idleBots[i] = b
    end
    local snaps2, byUid2, grid2 = world.build_snapshots(1.1)
    local thinks2 = mgr:step_tick(1.1, 10, snaps2, byUid2, grid2, SpatialGrid.new(), {}, nil, SpatialGrid.new())
    assert.are.equal(16, thinks2)
    for i = 1, 16 do
      assert.are.equal(10, mgr.bots[idleBots[i].userId].lastThinkTick, "idle bot #" .. i .. " should receive full think")
    end
    assert.is_nil(mgr.bots[climber.userId].lastThinkTick, "climbing bot must skip regular stage-B decide")

    for i = 1, 16 do
      mgr:remove_bot(idleBots[i].userId)
    end
    climber.health = 15
    climber.blades = { 0, 0 }
    local killer = world.add_real("killer", 0.0, -29.8)
    world.set_pos("killer", 0.0, -29.8, 0.6)
    killer.protectedEnd = 0.0

    local snaps3, byUid3, grid3 = world.build_snapshots(1.5)
    local thinks3 = mgr:step_tick(1.5, 20, snaps3, byUid3, grid3, SpatialGrid.new(), {}, nil, SpatialGrid.new())
    assert.are.equal(AiConfig.CLIMB_PHASE.IDLE, climberSt.climbPhase, "critically wounded climber under same-layer threat must abort climb")
    assert.are.equal(AiConfig.INTENT.FLEE, climberSt.currentIntent, "aborted climber must immediately enter Flee in same tick")
    assert.are.equal(1, thinks3)
  end)
end)
