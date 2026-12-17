local KernelApi = require("common.kernel.api")
local Config = KernelApi.Config
local SpatialTopology = KernelApi.SpatialTopology
local Stats = KernelApi.Stats
local Rng = require("server.core.api").Rng
local ArenaBotBrain = require("server.ai_bots.arena_bot_brain")
local AiConfig = require("server.ai_bots.ai_config")
local FakeHost = require("tests.support.fake_host")
local Runtime = require("server.app.api").Runtime

local INTENT = AiConfig.INTENT

local function step_sim_ticks(host, rt, count, onTick)
  local dt = Config.FIXED_DT
  for i = 1, count do
    host:advance(dt)
    host:step_physics(dt, rt)
    rt:on_step(dt)
    if onTick then
      onTick(i)
    end
  end
end

local function spawn_drop_3d(rt, host, x, y, z, rewardKind, rewardId)
  return rt.arena:spawn_drop({
    source = "gm",
    rewardKind = rewardKind or "upgrade",
    rewardId = rewardId or "blade_level",
    rewardType = rewardId or "blade_level",
    originX = x,
    originZ = z,
    x = x,
    y = y,
    z = z,
    pickupLockSec = 0.0,
    ttlSec = 90.0,
  }, host.ports.clock.now())
end

local function setup_observer(rt, host, x, y, z)
  rt:on_player_join("obs1", "Observer")
  host:set_player_position("obs1", x or 30.0, y or 0.0, z or -35.0)
  return rt:get_player_snapshot("obs1")
end

local function make_red_juggernaut(rt, userId)
  assert.is_true(rt:on_gm_command(userId, { action = "reset_stats" }, true).ok)
  local steps = { lv = 8, cnt = 6, spd = 4, len = 4, move = 2, hp = 3 }
  for stat, count in pairs(steps) do
    for _ = 1, count do
      assert.is_true(rt:on_gm_command(userId, { action = "upgrade_stat", stat = stat }, true).ok)
    end
  end
  assert.is_true(rt:on_gm_command(userId, { action = "apply_shield" }, true).ok)
  assert.is_true(rt:on_gm_command(userId, { action = "apply_shield" }, true).ok)
end

describe("跨层战术感知、实时移速择优、跳落口下台与高台防失足 (#111)", function()
  it("同层威胁严格隔离：高台 AI 不因台下 L0 或头顶 L2 红名强敌盲逃；同层强敌逼近时能经跳落口或攀爬墙跨层脱战", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 11101 })
    local rt = Runtime.new(host.ports, { aiEnabled = true, targetPopulation = 0 })
    setup_observer(rt, host, 35.0, 0.0, -35.0)

    local l1Ice = rt.arena:spawn_gm_ice(Config.ICE_KIND.RARE, 0.0, SpatialTopology.L1_Y, -22.0, host.ports.clock.rand)
    local highBot = rt:spawn_bot({
      tier = "standard",
      archetype = "farmer",
      x = 2.6,
      y = SpatialTopology.L1_Y,
      z = -22.0,
    })
    highBot.protectedEnd = 0.0

    rt:on_player_join("red_below", "RedBelow")
    host:set_player_position("red_below", 2.0, SpatialTopology.L0_Y, -22.0)
    make_red_juggernaut(rt, "red_below")

    rt:on_player_join("red_above", "RedAbove")
    host:set_player_position("red_above", 0.0, SpatialTopology.L2_Y, -5.5)
    make_red_juggernaut(rt, "red_above")

    step_sim_ticks(host, rt, 45, function()
      local x, y, z = host.ports.world.get_player_position(highBot.userId)
      assert.is_true(y >= 3.4, "highBot unexpectedly left L1: y=" .. tostring(y))
      local distToIce = math.sqrt(x * x + (z + 22.0) * (z + 22.0))
      assert.is_true(distToIce <= 6.5, "highBot fled away from L1 ice due to cross-layer enemy: dist=" .. tostring(distToIce))
    end)
    assert.is_true((l1Ice.hp or l1Ice.maxHp) < l1Ice.maxHp, "expected highBot to keep farming L1 ice")

    host:set_player_position("red_below", -3.0, SpatialTopology.L1_Y, -22.0)
    highBot.health = 22
    highBot.blades = { 0, 0 }
    highBot.reforgeEnd = host.ports.clock.now() + 3.0
    host:set_player_position(highBot.userId, 8.0, SpatialTopology.L1_Y, -22.5)

    local droppedToL0 = false
    step_sim_ticks(host, rt, 95, function()
      local _, y, z = host.ports.world.get_player_position(highBot.userId)
      if y <= 0.15 and z < -26.0 then
        droppedToL0 = true
      end
    end)
    assert.is_true(droppedToL0, "expected shattered L1 bot to escape via north drop portal to L0")

    local host2 = FakeHost.new({ start_time = 0.0, seed = 11102 })
    local rt2 = Runtime.new(host2.ports, { aiEnabled = true, targetPopulation = 0 })
    setup_observer(rt2, host2, 35.0, 0.0, -35.0)

    local groundBot = rt2:spawn_bot({
      tier = "standard",
      archetype = "scavenger",
      x = 0.0,
      y = 0.0,
      z = -34.0,
    })
    groundBot.protectedEnd = 0.0
    groundBot.health = 24
    groundBot.blades = { 0, 0 }
    groundBot.reforgeEnd = host2.ports.clock.now() + 3.0

    rt2:on_player_join("chaser_l0", "ChaserL0")
    host2:set_player_position("chaser_l0", 0.0, 0.0, -47.5)
    make_red_juggernaut(rt2, "chaser_l0")

    local escapedToL1 = false
    step_sim_ticks(host2, rt2, 135, function()
      local _, y, _ = host2.ports.world.get_player_position(groundBot.userId)
      if y and y >= 3.45 then
        escapedToL1 = true
      end
    end)
    assert.is_true(escapedToL1, "expected low-hp shattered L0 bot to climb onto L1 to escape")
  end)

  it("跨层争抢二层王座稀有冰块、登台追猎头顶榜首、居高跳落收割台下残血猎物并剔除无传送符 8m 孤岛目标", function()
    local hostIso = FakeHost.new({ start_time = 0.0, seed = 11103 })
    local rtIso = Runtime.new(hostIso.ports, { aiEnabled = true, targetPopulation = 0 })
    setup_observer(rtIso, hostIso, -40.0, 0.0, 35.0)

    rtIso.arena:spawn_gm_ice(Config.ICE_KIND.RARE, -64.0, SpatialTopology.L1_Y, 44.0, hostIso.ports.clock.rand)
    spawn_drop_3d(rtIso, hostIso, -63.5, SpatialTopology.L1_Y, 44.0, "upgrade", "blade_level")
    local reachableIce = rtIso.arena:spawn_gm_ice(Config.ICE_KIND.NORMAL, -54.0, 0.0, 34.0, hostIso.ports.clock.rand)

    local isoBot = rtIso:spawn_bot({
      tier = "elite",
      archetype = "farmer",
      x = -50.0,
      y = 0.0,
      z = 38.0,
    })
    isoBot.protectedEnd = 0.0
    step_sim_ticks(hostIso, rtIso, 55)
    local _, isoY, _ = hostIso.ports.world.get_player_position(isoBot.userId)
    assert.is_true(isoY < 0.2, "bot without teleport should not climb toward unreachable 8m island")
    assert.is_true((reachableIce.hp or reachableIce.maxHp) < reachableIce.maxHp, "expected bot to farm reachable L0 ice instead")

    local hostThrone = FakeHost.new({ start_time = 0.0, seed = 11104 })
    local rtThrone = Runtime.new(hostThrone.ports, { aiEnabled = true, targetPopulation = 0 })
    setup_observer(rtThrone, hostThrone, 30.0, 0.0, -30.0)

    local throneIce = rtThrone.arena:spawn_gm_ice(Config.ICE_KIND.RARE, 3.5, SpatialTopology.L2_Y, -3.5, hostThrone.ports.clock.rand)
    local climber = rtThrone:spawn_bot({
      tier = "elite",
      archetype = "farmer",
      x = 0.0,
      y = 0.0,
      z = -34.5,
    })
    climber.protectedEnd = 0.0
    local reachedL2Ice = false
    step_sim_ticks(hostThrone, rtThrone, 300, function()
      local _, y, _ = hostThrone.ports.world.get_player_position(climber.userId)
      if y >= 7.05 and (throneIce.hp or throneIce.maxHp) < throneIce.maxHp then
        reachedL2Ice = true
      end
    end)
    assert.is_true(reachedL2Ice, "expected elite farmer to climb L0 -> L1 -> L2 and damage throne rare ice")

    local hostHunt = FakeHost.new({ start_time = 0.0, seed = 11105 })
    local rtHunt = Runtime.new(hostHunt.ports, { aiEnabled = true, targetPopulation = 0 })
    setup_observer(rtHunt, hostHunt, 32.0, 0.0, -28.0)

    rtHunt:on_player_join("king_l2", "KingL2")
    hostHunt:set_player_position("king_l2", 0.0, SpatialTopology.L2_Y, -7.5)
    assert.is_true(rtHunt:on_gm_command("king_l2", { action = "reset_stats" }, true).ok)
    for _ = 1, 9 do
      assert.is_true(rtHunt:on_gm_command("king_l2", { action = "add_kill" }, true).ok)
    end

    local hunter = rtHunt:spawn_bot({
      tier = "elite",
      archetype = "hunter",
      x = 2.0,
      y = 0.0,
      z = -31.0,
    })
    hunter.protectedEnd = 0.0
    hunter.runStats = { lv = 3, cnt = 2 }
    hunter.stats = Stats.compute(hunter.permStats, hunter.runStats, false, false)
    Stats.refill_blades(hunter)

    local hunterReachedThrone = false
    step_sim_ticks(hostHunt, rtHunt, 320, function()
      local _, y, _ = hostHunt.ports.world.get_player_position(hunter.userId)
      if y >= 7.05 then
        hunterReachedThrone = true
      end
    end)
    assert.is_true(hunterReachedThrone, "expected hunter to ascend onto L2 throne to hunt overhead leader")

    local hostDropKill = FakeHost.new({ start_time = 0.0, seed = 11106 })
    local rtDropKill = Runtime.new(hostDropKill.ports, { aiEnabled = true, targetPopulation = 0 })
    setup_observer(rtDropKill, hostDropKill, -32.0, 0.0, -32.0)

    rtDropKill:on_player_join("prey_l0", "PreyL0")
    assert.is_true(rtDropKill:on_gm_command("prey_l0", { action = "reset_stats" }, true).ok)
    assert.is_true(rtDropKill:on_gm_command("prey_l0", { action = "break_all_blades" }, true).ok)
    -- 让满配假人先削血至残血（100 HP）后清空假人，构造无刀残血猎物
    local dHurt = rtDropKill:on_gm_command("prey_l0", { action = "spawn_dummy", preset = "maxed" }, true)
    assert.is_true(dHurt.ok)
    hostDropKill:set_player_position("prey_l0", -14.0, 0.0, -29.5)
    hostDropKill:set_player_position(dHurt.dummyId, -12.0, 0.0, -29.5)
    for _ = 1, 45 do
      step_sim_ticks(hostDropKill, rtDropKill, 1)
      local ps = rtDropKill:get_player_snapshot("prey_l0")
      if ps and ps.health <= 150 then
        break
      end
    end
    assert.is_true(rtDropKill:on_gm_command("prey_l0", { action = "clear_dummies" }, true).ok)
    assert.is_true(rtDropKill:on_gm_command("prey_l0", { action = "break_all_blades" }, true).ok)
    local preyHpStart = rtDropKill:get_player_snapshot("prey_l0").health
    assert.is_true(preyHpStart <= 150 and preyHpStart > 0)

    local brawler = rtDropKill:spawn_bot({
      tier = "standard",
      archetype = "brawler",
      x = -14.0,
      y = SpatialTopology.L1_Y,
      z = -21.5,
    })
    brawler.protectedEnd = 0.0
    brawler.runStats = { lv = 3, cnt = 2 }
    brawler.stats = Stats.compute(brawler.permStats, brawler.runStats, false, false)
    Stats.refill_blades(brawler)

    local droppedAndHit = false
    step_sim_ticks(hostDropKill, rtDropKill, 90, function()
      local _, y, _ = hostDropKill.ports.world.get_player_position(brawler.userId)
      local preySnap = rtDropKill:get_player_snapshot("prey_l0")
      if y <= 0.15 and preySnap and ((preySnap.health or 0) < preyHpStart or preySnap.state == Config.PLAYER_STATE.DEAD) then
        droppedAndHit = true
      end
    end)
    assert.is_true(droppedAndHit, "expected L1 brawler to drop via drop_c_n1 and harvest low-hp L0 prey")
  end)

  it("实时移速（含减速 50%）动态切换宽坡/攀爬墙、下行绝不反向倒爬，以及 3 档难度×4 原型立体分化与三层漫游", function()
    local hostSpeed = FakeHost.new({ start_time = 0.0, seed = 11107 })
    local rtSpeed = Runtime.new(hostSpeed.ports, { aiEnabled = true, targetPopulation = 0 })
    setup_observer(rtSpeed, hostSpeed, 35.0, 0.0, -35.0)
    spawn_drop_3d(rtSpeed, hostSpeed, 14.0, SpatialTopology.L1_Y, -22.0, "upgrade", "blade_level")

    local fastBot = rtSpeed:spawn_bot({
      tier = "standard",
      archetype = "scavenger",
      x = 29.0,
      y = 0.0,
      z = -26.0,
    })
    fastBot.protectedEnd = 0.0
    fastBot.runStats = { move = 5 }
    fastBot.stats = Stats.compute(fastBot.permStats, fastBot.runStats, false, false)

    step_sim_ticks(hostSpeed, rtSpeed, 12)
    local fastMove = hostSpeed:get_move_intent(fastBot.userId)
    assert.is_not_nil(fastMove)
    assert.is_true(fastMove.x > 0.25 and fastMove.z > 0.5, "expected fast bot to head toward east ramp (+X,+Z), got x=" .. tostring(fastMove.x) .. " z=" .. tostring(fastMove.z))

    local hostSlow = FakeHost.new({ start_time = 0.0, seed = 11107 })
    local rtSlow = Runtime.new(hostSlow.ports, { aiEnabled = true, targetPopulation = 0 })
    setup_observer(rtSlow, hostSlow, 35.0, 0.0, -35.0)
    spawn_drop_3d(rtSlow, hostSlow, 14.0, SpatialTopology.L1_Y, -22.0, "upgrade", "blade_level")

    local slowBot = rtSlow:spawn_bot({
      tier = "standard",
      archetype = "scavenger",
      x = 29.0,
      y = 0.0,
      z = -26.0,
    })
    slowBot.protectedEnd = 0.0
    slowBot.slowEnd = hostSlow.ports.clock.now() + 12.0
    slowBot.stats = Stats.compute(slowBot.permStats, slowBot.runStats, true, false)

    step_sim_ticks(hostSlow, rtSlow, 12)
    local slowMove = hostSlow:get_move_intent(slowBot.userId)
    assert.is_not_nil(slowMove)
    assert.is_true(slowMove.x < -0.5, "expected slowed bot to head toward climb_main_n (-X), got " .. tostring(slowMove.x))

    local hostDown = FakeHost.new({ start_time = 0.0, seed = 11108 })
    local rtDown = Runtime.new(hostDown.ports, { aiEnabled = true, targetPopulation = 0 })
    setup_observer(rtDown, hostDown, 25.0, 0.0, -35.0)
    spawn_drop_3d(rtDown, hostDown, 0.0, 0.0, -35.0, "upgrade", "blade_level")

    local downBot = rtDown:spawn_bot({
      tier = "standard",
      archetype = "scavenger",
      x = 0.0,
      y = SpatialTopology.L1_Y,
      z = -24.5,
    })
    downBot.protectedEnd = 0.0
    local downChar = hostDown:get_character(downBot.userId)
    local reachedGround = false
    step_sim_ticks(hostDown, rtDown, 95, function()
      assert.is_false(downChar.controller.climbEnabled == true, "descending bot must never open climb gate")
      local _, y, _ = hostDown.ports.world.get_player_position(downBot.userId)
      if y <= 0.15 then
        reachedGround = true
      end
    end)
    assert.is_true(reachedGround, "expected descending bot to reach L0 via drop portal")

    local sampleRng = Rng.new(11109)
    local eliteRoamer = ArenaBotBrain.create_state("__bot_elite_roam", "elite", "hunter", sampleRng)
    local noviceRoamer = ArenaBotBrain.create_state("__bot_novice_roam", "novice", "farmer", sampleRng)
    local dummyPlayer = {
      userId = "__bot_roam_p",
      health = 100,
      blades = { 10, 10 },
      permStats = {},
      runStats = {},
      stats = Stats.compute({}, {}, false, false),
    }
    local snap = { userId = "__bot_roam_p", player = dummyPlayer, x = 0.0, y = 0.0, z = -35.0, bodyRadius = 0.6, rOut = 2.6 }
    local emptyWorld = {}
    local layerSeen = { [0] = 0, [1] = 0, [2] = 0 }
    local noviceHighCount = 0
    for i = 1, 60 do
      eliteRoamer.roamExpireAt = 0.0
      ArenaBotBrain.decide(snap, eliteRoamer, emptyWorld, 10.0 + i * 10.0, 0, sampleRng)
      local ly = SpatialTopology.get_layer_index(eliteRoamer.roamY or 0.0)
      layerSeen[ly] = (layerSeen[ly] or 0) + 1

      noviceRoamer.roamExpireAt = 0.0
      ArenaBotBrain.decide(snap, noviceRoamer, emptyWorld, 10.0 + i * 10.0, 0, sampleRng)
      if SpatialTopology.get_layer_index(noviceRoamer.roamY or 0.0) >= 1 then
        noviceHighCount = noviceHighCount + 1
      end
    end
    assert.is_true(layerSeen[0] >= 10, "expected L0 roam samples, got " .. tostring(layerSeen[0]))
    assert.is_true(layerSeen[1] >= 8, "expected L1 roam samples, got " .. tostring(layerSeen[1]))
    assert.is_true(layerSeen[2] >= 6, "expected L2 throne roam samples, got " .. tostring(layerSeen[2]))
    assert.is_true((layerSeen[1] + layerSeen[2]) > noviceHighCount, "elite should roam upper layers more actively than novice")
  end)

  it("高台无护栏外缘防失足危险场：贴边绕圈破冰与窄桥近身拼刀不意外坠台，且主动经跳落口下台豁免顺畅跳落", function()
    local hostEdgeIce = FakeHost.new({ start_time = 0.0, seed = 11110 })
    local rtEdgeIce = Runtime.new(hostEdgeIce.ports, { aiEnabled = true, targetPopulation = 0 })
    setup_observer(rtEdgeIce, hostEdgeIce, 28.0, 0.0, -28.0)

    local cornerIce = rtEdgeIce.arena:spawn_gm_ice(Config.ICE_KIND.RARE, -4.8, SpatialTopology.L2_Y, -4.8, hostEdgeIce.ports.clock.rand)
    cornerIce.hp = 900
    cornerIce.maxHp = 900
    local gapIce = rtEdgeIce.arena:spawn_gm_ice(Config.ICE_KIND.RARE, -14.0, SpatialTopology.L1_Y, -23.6, hostEdgeIce.ports.clock.rand)
    gapIce.hp = 900
    gapIce.maxHp = 900

    local throneFarmer = rtEdgeIce:spawn_bot({
      tier = "novice",
      archetype = "farmer",
      x = -3.2,
      y = SpatialTopology.L2_Y,
      z = -3.2,
    })
    throneFarmer.protectedEnd = 0.0
    throneFarmer.runStats = { len = 2 }
    throneFarmer.stats = Stats.compute(throneFarmer.permStats, throneFarmer.runStats, false, false)

    local gapFarmer = rtEdgeIce:spawn_bot({
      tier = "standard",
      archetype = "farmer",
      x = -14.0,
      y = SpatialTopology.L1_Y,
      z = -21.5,
    })
    gapFarmer.protectedEnd = 0.0
    gapFarmer.runStats = { len = 2 }
    gapFarmer.stats = Stats.compute(gapFarmer.permStats, gapFarmer.runStats, false, false)

    step_sim_ticks(hostEdgeIce, rtEdgeIce, 180, function()
      local _, y2, _ = hostEdgeIce.ports.world.get_player_position(throneFarmer.userId)
      local _, y1, _ = hostEdgeIce.ports.world.get_player_position(gapFarmer.userId)
      assert.is_true(y2 >= 7.0, "throneFarmer fell off L2 unguarded corner while orbiting ice: y=" .. tostring(y2))
      assert.is_true(y1 >= 3.4, "gapFarmer fell through L1 drop gap while orbiting ice: y=" .. tostring(y1))
    end)
    assert.is_true(cornerIce.hp < 900, "throneFarmer should damage corner ice while staying on L2")
    assert.is_true(gapIce.hp < 900, "gapFarmer should damage gap-side ice while staying on L1")

    local hostBridge = FakeHost.new({ start_time = 0.0, seed = 11111 })
    local rtBridge = Runtime.new(hostBridge.ports, { aiEnabled = true, targetPopulation = 0 })
    setup_observer(rtBridge, hostBridge, -35.0, 0.0, -35.0)

    local duelistA = rtBridge:spawn_bot({
      tier = "standard",
      archetype = "brawler",
      x = -62.5,
      y = SpatialTopology.L1_Y,
      z = -51.4,
    })
    local duelistB = rtBridge:spawn_bot({
      tier = "standard",
      archetype = "brawler",
      x = -62.5,
      y = SpatialTopology.L1_Y,
      z = -56.2,
    })
    duelistA.protectedEnd = 0.0
    duelistA.runStats = { lv = 4, hp = 20, len = 2, cnt = 5 }
    duelistA.stats = Stats.compute(duelistA.permStats, duelistA.runStats, false, false)
    duelistA.health = duelistA.stats.maxHealth
    Stats.refill_blades(duelistA)

    duelistB.protectedEnd = 0.0
    duelistB.runStats = { lv = 3, hp = 20, len = 2, cnt = 4 }
    duelistB.stats = Stats.compute(duelistB.permStats, duelistB.runStats, false, false)
    duelistB.health = duelistB.stats.maxHealth
    Stats.refill_blades(duelistB)

    local initialTotalDur = (duelistA.blades[1] or 0) + (duelistB.blades[1] or 0)
    step_sim_ticks(hostBridge, rtBridge, 135, function()
      local xa, ya, _ = hostBridge.ports.world.get_player_position(duelistA.userId)
      local xb, yb, _ = hostBridge.ports.world.get_player_position(duelistB.userId)
      if duelistA.state ~= "dead" and xa <= -40.2 then
        assert.is_true(ya >= 3.45, "duelistA fell off NW unguarded bridge during blade clash: y=" .. tostring(ya))
      end
      if duelistB.state ~= "dead" and xb <= -40.2 then
        assert.is_true(yb >= 3.45, "duelistB fell off NW unguarded bridge during blade clash: y=" .. tostring(yb))
      end
    end)
    local afterTotalDur = (duelistA.blades[1] or 0) + (duelistB.blades[1] or 0)
    assert.is_true(afterTotalDur < initialTotalDur or duelistB.health < duelistB.stats.maxHealth, "expected real blade clash on bridge")

    local hostDrop = FakeHost.new({ start_time = 0.0, seed = 11112 })
    local rtDrop = Runtime.new(hostDrop.ports, { aiEnabled = true, targetPopulation = 0 })
    setup_observer(rtDrop, hostDrop, -35.0, 0.0, -35.0)

    local looter = rtDrop:spawn_bot({
      tier = "standard",
      archetype = "brawler",
      x = -54.0,
      y = SpatialTopology.L1_Y,
      z = -44.5,
    })
    looter.protectedEnd = 0.0
    spawn_drop_3d(rtDrop, hostDrop, -54.0, 0.0, -34.0, "upgrade", "blade_level")

    local droppedCleanly = false
    step_sim_ticks(hostDrop, rtDrop, 80, function()
      local _, yl, _ = hostDrop.ports.world.get_player_position(looter.userId)
      if yl and yl <= 0.15 then
        droppedCleanly = true
      end
    end)
    assert.is_true(droppedCleanly, "active drop portal window must exempt edge repulsion so bot drops cleanly")
  end)

  it("plat_main_l1 一层高台濒死残血个体面对外缘强敌追击时择近翻上二层攀爬墙跨层脱战", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 11119 })
    local rt = Runtime.new(host.ports, { aiEnabled = true, targetPopulation = 0 })
    setup_observer(rt, host, 15.0, 0.0, -35.0)

    local runner = rt:spawn_bot({
      tier = "elite",
      archetype = "farmer",
      x = 0.0,
      y = SpatialTopology.L1_Y,
      z = -11.4,
    })
    runner.protectedEnd = 0.0
    runner.health = math.max(1, math.floor(runner.stats.maxHealth * 0.22))
    for i = 1, #runner.blades do
      runner.blades[i] = 0
    end

    rt:on_player_join("l1_chaser", "Chaser")
    host:set_player_position("l1_chaser", 0.0, SpatialTopology.L1_Y, -21.0)
    make_red_juggernaut(rt, "l1_chaser")

    local escapedToL2 = false
    step_sim_ticks(host, rt, 180, function()
      local _, ry, _ = host.ports.world.get_player_position(runner.userId)
      if ry and ry >= SpatialTopology.L2_Y - 0.12 then
        escapedToL2 = true
        return true
      end
    end)
    assert.is_true(escapedToL2, "expected low-HP runner on plat_main_l1 to escape upward onto L2 via climb_l2_n")
  end)
end)
