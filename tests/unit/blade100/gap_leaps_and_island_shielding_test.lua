local KernelApi = require("common.kernel.api")
local Config = KernelApi.Config
local SpatialTopology = KernelApi.SpatialTopology
local AiConfig = require("server.ai_bots.ai_config")
local FakeHost = require("tests.support.fake_host")
local Runtime = require("server.app.api").Runtime

local HELD_ITEM = Config.HELD_ITEM

local function step_sim_ticks(host, rt, count, onTick)
  local dt = Config.FIXED_DT
  for i = 1, count do
    host:advance(dt)
    host.step_physics(dt, rt)
    rt:on_step(dt)
    if onTick and onTick(i) == true then
      break
    end
  end
end

local function set_as_leader(rt, host, player)
  rt.leaderboardStore:set_sandbox_kills(player, 9, host.now())
  rt.leaderboardStore:recompute_leader(rt.players)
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
  host:set_player_position("obs1", x or -40.0, y or 0.0, z or 35.0)
  local obs = rt:get_player("obs1")
  obs.protectedEnd = 999.0
  return obs
end

describe("窄/宽断隙分级飞跃、不可达孤岛感知期屏蔽与失符安全中止 (#112)", function()
  it("novice 彻底屏蔽 4.5m/8.0m 断隙孤岛目标，standard（含持传送符）与无传送符 elite 彻底屏蔽 8.0m 宽断隙孤岛目标", function()
    -- 1) novice 站在西南东岛 (Y=3.6)，隔 4.5m 窄断隙的中心岛上存在稀有冰块、掉落物与残血无刀榜首敌人
    local host1 = FakeHost.new({ start_time = 0.0, seed = 11201 })
    local rt1 = Runtime.new(host1, { aiEnabled = true })
    rt1:set_ai_target_population(0)
    setup_observer(rt1, host1, -38.0, 0.0, 48.0)

    local centerIce = rt1.arena:spawn_gm_ice(Config.ICE_KIND.RARE, -55.5, SpatialTopology.L1_Y, 55.5, host1.rand)
    spawn_drop_3d(rt1, host1, -53.0, SpatialTopology.L1_Y, 54.0, "upgrade", "blade_level")

    rt1:on_player_join("prey_center", "PreyCenter")
    host1:set_player_position("prey_center", -52.0, SpatialTopology.L1_Y, 52.0)
    local preyCenter = rt1:get_player("prey_center")
    preyCenter.protectedEnd = 0.0
    preyCenter.invulnerableEnd = 0.0
    preyCenter.health = 18
    preyCenter.blades = { 0, 0, 0 }
    preyCenter.reforgeEnd = 999.0
    set_as_leader(rt1, host1, preyCenter)

    local noviceBot = rt1:spawn_bot({
      tier = "novice",
      archetype = "hunter",
      x = -43.5,
      y = SpatialTopology.L1_Y,
      z = 54.0,
    })
    noviceBot.protectedEnd = 0.0

    step_sim_ticks(host1, rt1, 90, function()
      local bx, by, bz = host1.get_player_position(noviceBot.userId)
      -- 绝不掉进 [-51.0, -46.5] 4.5m 窄断隙，亦不锁死在东岛西悬崖边
      local inChasm = (bx < -46.55 and bx > -50.95 and by < 3.45)
      assert.is_false(inChasm, string.format("novice fell into 4.5m narrow chasm: (%.2f, %.2f, %.2f)", bx, by, bz))
      local entry = rt1.botManager.bots[noviceBot.userId]
      local pBuf = entry.aiState.perceptionBuf
      assert.are_not.equal(centerIce, pBuf.bestIce)
      assert.are_not.equal(AiConfig.INTENT.LOOT_DROP, entry.aiState.currentIntent)
      assert.are_not.equal(AiConfig.INTENT.ENGAGE, entry.aiState.currentIntent)
      assert.are_not.equal(AiConfig.INTENT.HUNT_LEADER, entry.aiState.currentIntent)
    end)
    assert.are.equal(centerIce.maxHp, centerIce.hp)

    -- 2) 持有传送符的 standard 站在中心岛，无传送符的 elite 站在北岛，面对 8.0m 宽断隙对岸的南孤岛与西北孤岛目标必须完全屏蔽
    local host2 = FakeHost.new({ start_time = 0.0, seed = 11202 })
    local rt2 = Runtime.new(host2, { aiEnabled = true })
    rt2:set_ai_target_population(0)
    setup_observer(rt2, host2, -45.0, 0.0, 50.0)

    -- 仅在南孤岛与西北孤岛放置高价值稀有冰块、掉落物与残血无刀敌人
    local southIce = rt2.arena:spawn_gm_ice(Config.ICE_KIND.RARE, -55.8, SpatialTopology.L1_Y, 68.8, host2.rand)
    spawn_drop_3d(rt2, host2, -54.0, SpatialTopology.L1_Y, 66.8, "upgrade", "blade_level")
    rt2:on_player_join("prey_south", "PreySouth")
    host2:set_player_position("prey_south", -52.0, SpatialTopology.L1_Y, 66.0)
    local preySouth = rt2:get_player("prey_south")
    preySouth.protectedEnd = 0.0
    preySouth.invulnerableEnd = 0.0
    preySouth.health = 15
    preySouth.blades = { 0, 0, 0 }
    preySouth.reforgeEnd = 999.0
    set_as_leader(rt2, host2, preySouth)

    local nwIce = rt2.arena:spawn_gm_ice(Config.ICE_KIND.RARE, -65.8, SpatialTopology.L1_Y, 45.8, host2.rand)
    spawn_drop_3d(rt2, host2, -63.2, SpatialTopology.L1_Y, 44.0, "upgrade", "blade_count")
    rt2:on_player_join("prey_nw", "PreyNW")
    host2:set_player_position("prey_nw", -62.0, SpatialTopology.L1_Y, 42.0)
    local preyNw = rt2:get_player("prey_nw")
    preyNw.protectedEnd = 0.0
    preyNw.invulnerableEnd = 0.0
    preyNw.health = 15
    preyNw.blades = { 0, 0, 0 }
    preyNw.reforgeEnd = 999.0

    local stdWithTp = rt2:spawn_bot({
      tier = "standard",
      archetype = "hunter",
      x = -54.0,
      y = SpatialTopology.L1_Y,
      z = 54.0,
    })
    stdWithTp.protectedEnd = 0.0
    stdWithTp.heldItem = HELD_ITEM.TELEPORT

    local eliteNoTp = rt2:spawn_bot({
      tier = "elite",
      archetype = "hunter",
      x = -50.0,
      y = SpatialTopology.L1_Y,
      z = 43.5,
    })
    eliteNoTp.protectedEnd = 0.0
    eliteNoTp.heldItem = nil

    step_sim_ticks(host2, rt2, 90, function()
      local sx, sy, sz = host2.get_player_position(stdWithTp.userId)
      local ex, ey, ez = host2.get_player_position(eliteNoTp.userId)
      -- standard 绝不误用传送符跨宽断隙或坠入 [57.0, 65.0] 宽断隙
      assert.are.equal(HELD_ITEM.TELEPORT, stdWithTp.heldItem)
      assert.is_false(sz > 57.05 and sz < 64.95 and sy < 3.45, string.format("stdWithTp fell into south chasm: (%.2f, %.2f, %.2f)", sx, sy, sz))
      -- 无传送符 elite 绝不坠入 [-61.0, -53.0] 西北宽断隙
      assert.is_false(ex < -53.05 and ex > -60.95 and ey < 3.45, string.format("eliteNoTp fell into nw chasm: (%.2f, %.2f, %.2f)", ex, ey, ez))

      local stdState = rt2.botManager.bots[stdWithTp.userId].aiState
      local eliteState = rt2.botManager.bots[eliteNoTp.userId].aiState
      assert.are_not.equal(southIce, stdState.perceptionBuf.bestIce)
      assert.are_not.equal(nwIce, stdState.perceptionBuf.bestIce)
      assert.are_not.equal(southIce, eliteState.perceptionBuf.bestIce)
      assert.are_not.equal(nwIce, eliteState.perceptionBuf.bestIce)
      assert.are_not.equal(AiConfig.INTENT.LOOT_DROP, stdState.currentIntent)
      assert.are_not.equal(AiConfig.INTENT.ENGAGE, stdState.currentIntent)
      assert.are_not.equal(AiConfig.INTENT.HUNT_LEADER, stdState.currentIntent)
      assert.are_not.equal(AiConfig.INTENT.LOOT_DROP, eliteState.currentIntent)
      assert.are_not.equal(AiConfig.INTENT.ENGAGE, eliteState.currentIntent)
      assert.are_not.equal(AiConfig.INTENT.HUNT_LEADER, eliteState.currentIntent)
    end)
    assert.are.equal(southIce.maxHp, southIce.hp)
    assert.are.equal(nwIce.maxHp, nwIce.hp)
  end)

  it("standard 与 elite 通过跳跃+滚动飞跃两处 4.5m 窄断隙（含 X=-52 对齐往返），且 LOD2 不新发起、在途 LOD2 平稳续推落地", function()
    -- 1) standard 从地面经东宽坡上东岛，再以 Jump+Fling 跃过 4.5m 窄断隙登上中心岛破冰
    local hostA = FakeHost.new({ start_time = 0.0, seed = 11203 })
    local rtA = Runtime.new(hostA, { aiEnabled = true })
    rtA:set_ai_target_population(0)
    setup_observer(rtA, hostA, -42.0, 0.0, 48.0)

    local centerIce = rtA.arena:spawn_gm_ice(Config.ICE_KIND.RARE, -54.0, SpatialTopology.L1_Y, 54.0, hostA.rand)
    local stdFarmer = rtA:spawn_bot({
      tier = "standard",
      archetype = "farmer",
      x = -29.0,
      y = 0.0,
      z = 54.0,
    })
    stdFarmer.protectedEnd = 0.0

    local reachedEastL1 = false
    local landedCenterL1 = false
    step_sim_ticks(hostA, rtA, 240, function()
      local bx, by, _ = hostA.get_player_position(stdFarmer.userId)
      if bx <= -41.0 and bx >= -46.5 and by >= 3.45 then
        reachedEastL1 = true
      end
      if bx <= -51.4 and by >= 3.50 and (centerIce.hp or 0) < centerIce.maxHp then
        landedCenterL1 = true
      end
      if reachedEastL1 and (not landedCenterL1 or bx < -40.6) then
        -- 登上东岛后在飞跃断隙与岛面活动期间（不含破冰完成后沿东宽坡 x > -40.5 正常下坡）绝不坠落
        assert.is_true(by >= 3.35, string.format("stdFarmer fell off during 4.5m leap: x=%.2f, y=%.2f", bx, by))
      end
    end)
    assert.is_true(reachedEastL1, "expected stdFarmer to reach sw_island_east first")
    assert.is_true(landedCenterL1, "expected stdFarmer to jump+roll onto sw_island_center and hit rare ice")

    -- 2) elite 在北岛 <-> 中心岛之间沿 X = -52.0 重叠走廊双向往返跳滚拾取掉落物，全程零坠落
    local hostB = FakeHost.new({ start_time = 0.0, seed = 11204 })
    local rtB = Runtime.new(hostB, { aiEnabled = true })
    rtB:set_ai_target_population(0)
    setup_observer(rtB, hostB, -45.0, 0.0, 46.0)

    local dropCenter = spawn_drop_3d(rtB, hostB, -53.5, SpatialTopology.L1_Y, 54.0, "upgrade", "blade_level")
    local eliteScav = rtB:spawn_bot({
      tier = "elite",
      archetype = "scavenger",
      x = -49.2,
      y = SpatialTopology.L1_Y,
      z = 42.5,
    })
    eliteScav.protectedEnd = 0.0

    local pickedCenter = false
    step_sim_ticks(hostB, rtB, 140, function()
      local bx, by, bz = hostB.get_player_position(eliteScav.userId)
      assert.is_true(by >= 3.35, string.format("eliteScav fell on north->center leap: (%.2f, %.2f, %.2f)", bx, by, bz))
      if rtB:get_world_drops()[dropCenter.id] == nil and bz >= 51.4 and by >= 3.50 then
        pickedCenter = true
        return true
      end
    end)
    assert.is_true(pickedCenter, "expected eliteScav to align X=-52 and leap north->center to loot drop")

    local dropNorth = spawn_drop_3d(rtB, hostB, -50.0, SpatialTopology.L1_Y, 43.0, "upgrade", "blade_count")
    local pickedNorth = false
    step_sim_ticks(hostB, rtB, 140, function()
      local bx, by, bz = hostB.get_player_position(eliteScav.userId)
      assert.is_true(by >= 3.35, string.format("eliteScav fell on center->north return leap: (%.2f, %.2f, %.2f)", bx, by, bz))
      if rtB:get_world_drops()[dropNorth.id] == nil and bz <= 46.1 and by >= 3.50 then
        pickedNorth = true
        return true
      end
    end)
    assert.is_true(pickedNorth, "expected eliteScav to leap back center->north via X=-52 corridor")

    -- 3) LOD2 (> 130m) 不发起新跨隙承诺；但已在途跃入断隙的个体切入 LOD2 后由每帧续推平稳落地收口
    local hostC = FakeHost.new({ start_time = 0.0, seed = 11205 })
    local rtC = Runtime.new(hostC, { aiEnabled = true })
    rtC:set_ai_target_population(0)
    -- 观察者先放在 > 180m 远端，使东岛 bot 处于 LOD2
    setup_observer(rtC, hostC, 85.0, 0.0, -85.0)

    rtC.arena:spawn_gm_ice(Config.ICE_KIND.RARE, -54.0, SpatialTopology.L1_Y, 54.0, hostC.rand)
    local lodBot = rtC:spawn_bot({
      tier = "standard",
      archetype = "farmer",
      x = -43.0,
      y = SpatialTopology.L1_Y,
      z = 54.0,
    })
    lodBot.protectedEnd = 0.0

    step_sim_ticks(hostC, rtC, 60, function()
      local bx, by, _ = hostC.get_player_position(lodBot.userId)
      -- LOD2 期间绝不发起跨隙跳滚，留在东岛 X >= -46.5 或走东宽坡，绝不跃入 [-51.0, -46.5] 断隙
      assert.is_false(bx < -46.55 and bx > -50.95, "LOD2 bot must not initiate new gap leap")
      assert.is_true(by >= 0.0)
    end)

    -- 新建场景测试真实过渡：LOD0 发起跨隙起跳，一旦跃出东岛台缘飞在断隙半空，观察者远离使其切入 LOD2，验证续推平稳落地收口
    local hostD = FakeHost.new({ start_time = 0.0, seed = 11206 })
    local rtD = Runtime.new(hostD, { aiEnabled = true })
    rtD:set_ai_target_population(0)
    setup_observer(rtD, hostD, -44.0, 0.0, 48.0)

    rtD.arena:spawn_gm_ice(Config.ICE_KIND.RARE, -54.0, SpatialTopology.L1_Y, 54.0, hostD.rand)
    local midAirBot = rtD:spawn_bot({
      tier = "standard",
      archetype = "farmer",
      x = -43.5,
      y = SpatialTopology.L1_Y,
      z = 54.0,
    })
    midAirBot.protectedEnd = 0.0

    local switchedToLod2MidAir = false
    local safelyLandedAfterLod2 = false
    step_sim_ticks(hostD, rtD, 120, function()
      local bx, by, _ = hostD.get_player_position(midAirBot.userId)
      local botEntry = rtD.botManager.bots[midAirBot.userId]
      if (not switchedToLod2MidAir) and bx < -46.65 and bx > -50.5 then
        switchedToLod2MidAir = true
        hostD:set_player_position("obs1", 85.0, 0.0, -85.0)
        rtD.botManager._lodDirty = true
      end
      if switchedToLod2MidAir then
        assert.is_true(by >= 3.35, string.format("mid-leap LOD2 bot fell into chasm: x=%.2f, y=%.2f", bx, by))
        if botEntry.lodLevel == 2 and bx <= -51.4 and by >= 3.50 and (botEntry.aiState.gapPhase or 0) == AiConfig.GAP_PHASE.IDLE then
          safelyLandedAfterLod2 = true
          return true
        end
      end
    end)
    assert.is_true(switchedToLod2MidAir, "expected bot to enter mid-air gap leap under LOD0")
    assert.is_true(safelyLandedAfterLod2, "expected mid-leap LOD2 bot to finish landing and reset gapPhase to IDLE")
  end)
end)
