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
    host.step_physics(dt, rt)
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
  }, host.now())
end

local function setup_observer(rt, host, x, y, z)
  rt:on_player_join("obs1", "Observer")
  host:set_player_position("obs1", x or 30.0, y or 0.0, z or -35.0)
  local obs = rt:get_player("obs1")
  obs.protectedEnd = 999.0
  return obs
end

local function make_red_juggernaut(player, now)
  player.protectedEnd = 0.0
  player.invulnerableEnd = (now or 0.0) + 30.0
  player.isRedName = true
  player.killStreak = 6
  player.runStats = { lv = 8, cnt = 6, spd = 4, len = 4, move = 2, hp = 3 }
  player.stats = Stats.compute(player.permStats, player.runStats, false, true)
  player.health = player.stats.maxHealth
  Stats.refill_blades(player)
end

describe("跨层战术感知、实时移速择优、跳落口下台与高台防失足 (#111)", function()
  it("同层威胁严格隔离：高台 AI 不因台下 L0 或头顶 L2 红名强敌盲逃；同层强敌逼近时能经跳落口或攀爬墙跨层脱战", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 11101 })
    local rt = Runtime.new(host, { aiEnabled = true })
    rt:set_ai_target_population(0)
    setup_observer(rt, host, 35.0, 0.0, -35.0)

    -- 1. 高台 L1 破冰：正下方 L0 与上方 L2 均站着无敌红名强敌 -> 高台 AI 不触发 Flee、不弃冰
    local l1Ice = rt.arena:spawn_gm_ice(Config.ICE_KIND.RARE, 0.0, SpatialTopology.L1_Y, -22.0, host.rand)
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
    make_red_juggernaut(rt:get_player("red_below"), host.now())

    rt:on_player_join("red_above", "RedAbove")
    host:set_player_position("red_above", 0.0, SpatialTopology.L2_Y, -5.5)
    make_red_juggernaut(rt:get_player("red_above"), host.now())

    step_sim_ticks(host, rt, 45, function()
      local x, y, z = host.get_player_position(highBot.userId)
      assert.is_true(y >= 3.4, "highBot unexpectedly left L1: y=" .. tostring(y))
      -- 始终留在高台稀有冰块 (0, -22) 周围绕圈破冰，绝不被台下/头顶异层强敌吓跑
      local distToIce = math.sqrt(x * x + (z + 22.0) * (z + 22.0))
      assert.is_true(distToIce <= 6.5, "highBot fled away from L1 ice due to cross-layer enemy: dist=" .. tostring(distToIce))
    end)
    assert.is_true((l1Ice.hp or l1Ice.maxHp) < l1Ice.maxHp, "expected highBot to keep farming L1 ice")

    -- 2. 同层强敌登上 L1 逼近且 AI 全碎残血 -> 立即触发 Flee 并择近经北跳落口跃下 L0 脱战
    host:set_player_position("red_below", -3.0, SpatialTopology.L1_Y, -22.0)
    highBot.health = 22
    highBot.blades = { 0, 0 }
    highBot.reforgeEnd = host.now() + 3.0
    host:set_player_position(highBot.userId, 8.0, SpatialTopology.L1_Y, -22.5)

    local droppedToL0 = false
    step_sim_ticks(host, rt, 95, function()
      local _, y, z = host.get_player_position(highBot.userId)
      if y <= 0.15 and z < -26.0 then
        droppedToL0 = true
      end
    end)
    assert.is_true(droppedToL0, "expected shattered L1 bot to escape via north drop portal to L0")

    -- 3. 地面 L0 残血全碎 AI 靠近攀爬墙遇身后同层强敌 -> 翻越 climb_main_n 上台脱战且不被低血量误中断
    local host2 = FakeHost.new({ start_time = 0.0, seed = 11102 })
    local rt2 = Runtime.new(host2, { aiEnabled = true })
    rt2:set_ai_target_population(0)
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
    groundBot.reforgeEnd = host2.now() + 3.0

    rt2:on_player_join("chaser_l0", "ChaserL0")
    host2:set_player_position("chaser_l0", 0.0, 0.0, -47.5)
    make_red_juggernaut(rt2:get_player("chaser_l0"), host2.now())

    local escapedToL1 = false
    step_sim_ticks(host2, rt2, 135, function()
      local _, y, _ = host2.get_player_position(groundBot.userId)
      if y and y >= 3.45 then
        escapedToL1 = true
      end
    end)
    assert.is_true(escapedToL1, "expected low-hp shattered L0 bot to climb onto L1 to escape")
  end)

  it("跨层争抢二层王座稀有冰块、登台追猎头顶榜首、居高跳落收割台下残血猎物并剔除无传送符 8m 孤岛目标", function()
    -- 1. 无传送符时不盲追西南西北 8.0m 宽断隙孤岛上的稀有冰块与掉落物
    local hostIso = FakeHost.new({ start_time = 0.0, seed = 11103 })
    local rtIso = Runtime.new(hostIso, { aiEnabled = true })
    rtIso:set_ai_target_population(0)
    setup_observer(rtIso, hostIso, -40.0, 0.0, 35.0)

    rtIso.arena:spawn_gm_ice(Config.ICE_KIND.RARE, -64.0, SpatialTopology.L1_Y, 44.0, hostIso.rand)
    spawn_drop_3d(rtIso, hostIso, -63.5, SpatialTopology.L1_Y, 44.0, "upgrade", "blade_level")
    local reachableIce = rtIso.arena:spawn_gm_ice(Config.ICE_KIND.NORMAL, -54.0, 0.0, 34.0, hostIso.rand)

    local isoBot = rtIso:spawn_bot({
      tier = "elite",
      archetype = "farmer",
      x = -50.0,
      y = 0.0,
      z = 38.0,
    })
    isoBot.protectedEnd = 0.0
    step_sim_ticks(hostIso, rtIso, 55)
    local _, isoY, _ = hostIso.get_player_position(isoBot.userId)
    assert.is_true(isoY < 0.2, "bot without teleport should not climb toward unreachable 8m island")
    assert.is_true((reachableIce.hp or reachableIce.maxHp) < reachableIce.maxHp, "expected bot to farm reachable L0 ice instead")

    -- 2. L0 -> L1 -> L2 跨两层登顶中央王座争抢稀有冰块
    local hostThrone = FakeHost.new({ start_time = 0.0, seed = 11104 })
    local rtThrone = Runtime.new(hostThrone, { aiEnabled = true })
    rtThrone:set_ai_target_population(0)
    setup_observer(rtThrone, hostThrone, 30.0, 0.0, -30.0)

    local throneIce = rtThrone.arena:spawn_gm_ice(Config.ICE_KIND.RARE, 0.0, SpatialTopology.L2_Y, 0.0, hostThrone.rand)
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
      local _, y, _ = hostThrone.get_player_position(climber.userId)
      if y >= 7.05 and (throneIce.hp or throneIce.maxHp) < throneIce.maxHp then
        reachedL2Ice = true
      end
    end)
    assert.is_true(reachedL2Ice, "expected elite farmer to climb L0 -> L1 -> L2 and damage throne rare ice")

    -- 3. 消除头顶榜首索敌盲区：L0 猎手登台追猎盘踞在正上方 L2 王座的榜首（水平距离 < 25m）
    local hostHunt = FakeHost.new({ start_time = 0.0, seed = 11105 })
    local rtHunt = Runtime.new(hostHunt, { aiEnabled = true })
    rtHunt:set_ai_target_population(0)
    setup_observer(rtHunt, hostHunt, 32.0, 0.0, -28.0)

    rtHunt:on_player_join("king_l2", "KingL2")
    hostHunt:set_player_position("king_l2", 0.0, SpatialTopology.L2_Y, -7.5)
    local king = rtHunt:get_player("king_l2")
    king.protectedEnd = 0.0
    rtHunt.leaderboardStore:set_sandbox_kills(king, 9, hostHunt.now())
    rtHunt.leaderboardStore:recompute_leader(rtHunt.players)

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
      local _, y, _ = hostHunt.get_player_position(hunter.userId)
      if y >= 7.05 then
        hunterReachedThrone = true
      end
    end)
    assert.is_true(hunterReachedThrone, "expected hunter to ascend onto L2 throne to hunt overhead leader")

    -- 4. 居高临下跳落收割：L1 狂战士发现台下近处全碎残血猎物，经最近北跳落口 drop_c_n1 跃下收割
    local hostDropKill = FakeHost.new({ start_time = 0.0, seed = 11106 })
    local rtDropKill = Runtime.new(hostDropKill, { aiEnabled = true })
    rtDropKill:set_ai_target_population(0)
    setup_observer(rtDropKill, hostDropKill, -32.0, 0.0, -32.0)

    rtDropKill:on_player_join("prey_l0", "PreyL0")
    hostDropKill:set_player_position("prey_l0", -14.0, 0.0, -29.5)
    local prey = rtDropKill:get_player("prey_l0")
    prey.protectedEnd = 0.0
    prey.health = 15
    prey.blades = { 0, 0 }
    prey.reforgeEnd = hostDropKill.now() + 10.0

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
      local _, y, _ = hostDropKill.get_player_position(brawler.userId)
      if y <= 0.15 and ((prey.health or 0) < 15 or prey.state == "dead") then
        droppedAndHit = true
      end
    end)
    assert.is_true(droppedAndHit, "expected L1 brawler to drop via drop_c_n1 and harvest low-hp L0 prey")
  end)

  it("实时移速（含减速 50%）动态切换宽坡/攀爬墙、下行绝不反向倒爬，以及 3 档难度×4 原型立体分化与三层漫游", function()
    -- 1. 同一上行起点与目标：高移速选东宽坡，被减速 50% 后自动切换北攀爬墙
    local hostSpeed = FakeHost.new({ start_time = 0.0, seed = 11107 })
    local rtSpeed = Runtime.new(hostSpeed, { aiEnabled = true })
    rtSpeed:set_ai_target_population(0)
    setup_observer(rtSpeed, hostSpeed, 35.0, 0.0, -35.0)
    spawn_drop_3d(rtSpeed, hostSpeed, 14.0, SpatialTopology.L1_Y, -22.0, "upgrade", "blade_level")

    local fastBot = rtSpeed:spawn_bot({
      tier = "standard",
      archetype = "scavenger",
      x = 25.0,
      y = 0.0,
      z = -24.0,
    })
    fastBot.protectedEnd = 0.0
    fastBot.runStats = { move = 5 }
    fastBot.stats = Stats.compute(fastBot.permStats, fastBot.runStats, false, false)

    step_sim_ticks(hostSpeed, rtSpeed, 12)
    -- 高移速 12.0 m/s 时优选东宽坡 ramp_main_east（朝东侧坡脚 36.5, 0.0 行进：moveX > 0.3, moveZ > 0.5）
    local fastMove = hostSpeed:get_move_intent(fastBot.userId)
    assert.is_not_nil(fastMove)
    assert.is_true(fastMove.x > 0.25 and fastMove.z > 0.5, "expected fast bot to head toward east ramp (+X,+Z), got x=" .. tostring(fastMove.x) .. " z=" .. tostring(fastMove.z))

    -- 同一起点与目标，被冰雪球减速 50% 的个体（3.0 m/s）动态切换为近处北攀爬墙 climb_main_n（朝 0.0, -29.9 行进：moveX < -0.5）
    local hostSlow = FakeHost.new({ start_time = 0.0, seed = 11107 })
    local rtSlow = Runtime.new(hostSlow, { aiEnabled = true })
    rtSlow:set_ai_target_population(0)
    setup_observer(rtSlow, hostSlow, 35.0, 0.0, -35.0)
    spawn_drop_3d(rtSlow, hostSlow, 14.0, SpatialTopology.L1_Y, -22.0, "upgrade", "blade_level")

    local slowBot = rtSlow:spawn_bot({
      tier = "standard",
      archetype = "scavenger",
      x = 25.0,
      y = 0.0,
      z = -24.0,
    })
    slowBot.protectedEnd = 0.0
    slowBot.slowEnd = hostSlow.now() + 12.0
    slowBot.stats = Stats.compute(slowBot.permStats, slowBot.runStats, true, false)

    step_sim_ticks(hostSlow, rtSlow, 12)
    local slowMove = hostSlow:get_move_intent(slowBot.userId)
    assert.is_not_nil(slowMove)
    assert.is_true(slowMove.x < -0.5, "expected slowed bot to head toward climb_main_n (-X), got " .. tostring(slowMove.x))

    -- 2. 下行站在攀爬墙顶口正后方前往台下北侧目标：走跳落口跃下，绝不开启攀爬门控反向倒爬
    local hostDown = FakeHost.new({ start_time = 0.0, seed = 11108 })
    local rtDown = Runtime.new(hostDown, { aiEnabled = true })
    rtDown:set_ai_target_population(0)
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
      local _, y, _ = hostDown.get_player_position(downBot.userId)
      if y <= 0.15 then
        reachedGround = true
      end
    end)
    assert.is_true(reachedGround, "expected descending bot to reach L0 via drop portal")

    -- 3. 难度×原型分化与三层漫游抽样：elite 对王座稀有冰块倾向显著高于 novice，且漫游覆盖 L0 / L1 / L2 三层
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
    -- 1. 二层王座无护栏拐角与一层北跳落口缺口旁：长刀 AI 绕圈破冰 180 ticks 全程不坠台
    local hostEdgeIce = FakeHost.new({ start_time = 0.0, seed = 11110 })
    local rtEdgeIce = Runtime.new(hostEdgeIce, { aiEnabled = true })
    rtEdgeIce:set_ai_target_population(0)
    setup_observer(rtEdgeIce, hostEdgeIce, 28.0, 0.0, -28.0)

    local cornerIce = rtEdgeIce.arena:spawn_gm_ice(Config.ICE_KIND.RARE, -4.8, SpatialTopology.L2_Y, -4.8, hostEdgeIce.rand)
    cornerIce.hp = 900
    cornerIce.maxHp = 900
    local gapIce = rtEdgeIce.arena:spawn_gm_ice(Config.ICE_KIND.RARE, -14.0, SpatialTopology.L1_Y, -23.6, hostEdgeIce.rand)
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
      local _, y2, _ = hostEdgeIce.get_player_position(throneFarmer.userId)
      local _, y1, _ = hostEdgeIce.get_player_position(gapFarmer.userId)
      assert.is_true(y2 >= 7.0, "throneFarmer fell off L2 unguarded corner while orbiting ice: y=" .. tostring(y2))
      assert.is_true(y1 >= 3.4, "gapFarmer fell through L1 drop gap while orbiting ice: y=" .. tostring(y1))
    end)
    assert.is_true(cornerIce.hp < 900, "throneFarmer should damage corner ice while staying on L2")
    assert.is_true(gapIce.hp < 900, "gapFarmer should damage gap-side ice while staying on L1")

    -- 2. NW 8m 宽无护栏十字窄桥近身绕圈拼刀 150 ticks：双方均不失足坠桥；战后在台下刷出掉落物可顺畅经 drop_nw_s 跳落
    local hostBridge = FakeHost.new({ start_time = 0.0, seed = 11111 })
    local rtBridge = Runtime.new(hostBridge, { aiEnabled = true })
    rtBridge:set_ai_target_population(0)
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
      local xa, ya, _ = hostBridge.get_player_position(duelistA.userId)
      local xb, yb, _ = hostBridge.get_player_position(duelistB.userId)
      if duelistA.state ~= "dead" and xa <= -40.2 then
        assert.is_true(ya >= 3.45, "duelistA fell off NW unguarded bridge during blade clash: y=" .. tostring(ya))
      end
      if duelistB.state ~= "dead" and xb <= -40.2 then
        assert.is_true(yb >= 3.45, "duelistB fell off NW unguarded bridge during blade clash: y=" .. tostring(yb))
      end
    end)
    local afterTotalDur = (duelistA.blades[1] or 0) + (duelistB.blades[1] or 0)
    assert.is_true(afterTotalDur < initialTotalDur or duelistB.health < duelistB.stats.maxHealth, "expected real blade clash on bridge")

    -- 3. 主动经跳落口下台豁免防失足回推：NW 窄桥 AI 面对台下 L0 高价值掉落物经 drop_nw_s 顺畅跃下 L0
    local hostDrop = FakeHost.new({ start_time = 0.0, seed = 11112 })
    local rtDrop = Runtime.new(hostDrop, { aiEnabled = true })
    rtDrop:set_ai_target_population(0)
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
      local _, yl, _ = hostDrop.get_player_position(looter.userId)
      if yl and yl <= 0.15 then
        droppedCleanly = true
      end
    end)
    assert.is_true(droppedCleanly, "active drop portal window must exempt edge repulsion so bot drops cleanly")
  end)

  it("plat_main_l1 一层高台濒死残血个体面对外缘强敌追击时择近翻上二层攀爬墙跨层脱战", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 11119 })
    local rt = Runtime.new(host, { aiEnabled = true })
    rt:set_ai_target_population(0)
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

    -- 强敌位于一层北甲板外侧 (0, 3.6, -21)，阻断北跳落口，距二层北攀爬墙 climb_l2_n 仅约 1.6m
    rt:on_player_join("l1_chaser", "Chaser")
    host:set_player_position("l1_chaser", 0.0, SpatialTopology.L1_Y, -21.0)
    local chaser = rt:get_player("l1_chaser")
    make_red_juggernaut(chaser, host.now())

    local escapedToL2 = false
    step_sim_ticks(host, rt, 180, function()
      local _, ry, _ = host.get_player_position(runner.userId)
      if ry and ry >= SpatialTopology.L2_Y - 0.12 then
        escapedToL2 = true
        return true
      end
    end)
    assert.is_true(escapedToL2, "expected low-HP runner on plat_main_l1 to escape upward onto L2 via climb_l2_n")
  end)
end)
