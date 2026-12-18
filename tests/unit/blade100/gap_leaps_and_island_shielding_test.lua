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
    host:step_physics(dt, rt)
    rt:on_step(dt)
    if onTick and onTick(i) == true then
      break
    end
  end
end

local function set_as_leader(rt, userId)
  for _ = 1, 9 do
    assert.is_true(rt:on_gm_command(userId, { action = "add_kill" }, true).ok)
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

local function feed_bot_item(rt, host, botUid, itemId)
  local bx, by, bz = host.ports.world.get_player_position(botUid)
  rt.arena:spawn_drop({
    source = "gm",
    rewardKind = "held",
    rewardId = itemId,
    originX = bx,
    originZ = bz,
    x = bx,
    y = by or 0.0,
    z = bz,
    pickupLockSec = 0.0,
    ttlSec = 30.0,
  }, host.ports.clock.now())
  host:advance(Config.FIXED_DT)
  rt:on_step(Config.FIXED_DT)
end

local function setup_observer(rt, host, x, y, z)
  rt:on_player_join("obs1", "Observer")
  host:set_player_position("obs1", x or -40.0, y or 0.0, z or 35.0)
  return rt:get_player_snapshot("obs1")
end

describe("窄/宽断隙分级飞跃、不可达孤岛感知期屏蔽与失符安全中止 (#112)", function()
  it("novice 彻底屏蔽 4.5m/8.0m 断隙孤岛目标，standard（含持传送符）与无传送符 elite 彻底屏蔽 8.0m 宽断隙孤岛目标", function()
    local host1 = FakeHost.new({ start_time = 0.0, seed = 11201 })
    local rt1 = Runtime.new(host1.ports, { aiEnabled = true, targetPopulation = 0 })
    setup_observer(rt1, host1, -38.0, 0.0, 48.0)

    local centerIce = rt1.arena:spawn_gm_ice(Config.ICE_KIND.RARE, -55.5, SpatialTopology.L1_Y, 55.5, host1.ports.clock.rand)
    spawn_drop_3d(rt1, host1, -53.0, SpatialTopology.L1_Y, 54.0, "upgrade", "blade_level")

    rt1:on_player_join("prey_center", "PreyCenter")
    host1:set_player_position("prey_center", -52.0, SpatialTopology.L1_Y, 52.0)
    assert.is_true(rt1:on_gm_command("prey_center", { action = "reset_stats" }, true).ok)
    assert.is_true(rt1:on_gm_command("prey_center", { action = "break_all_blades" }, true).ok)
    set_as_leader(rt1, "prey_center")

    local noviceBot = rt1:spawn_bot({
      tier = "novice",
      archetype = "hunter",
      x = -43.5,
      y = SpatialTopology.L1_Y,
      z = 54.0,
    })

    step_sim_ticks(host1, rt1, 90, function()
      local bx, by, bz = host1.ports.world.get_player_position(noviceBot.userId)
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

    local host2 = FakeHost.new({ start_time = 0.0, seed = 11202 })
    local rt2 = Runtime.new(host2.ports, { aiEnabled = true, targetPopulation = 0 })
    setup_observer(rt2, host2, -45.0, 0.0, 50.0)

    local southIce = rt2.arena:spawn_gm_ice(Config.ICE_KIND.RARE, -55.8, SpatialTopology.L1_Y, 68.8, host2.ports.clock.rand)
    spawn_drop_3d(rt2, host2, -54.0, SpatialTopology.L1_Y, 66.8, "upgrade", "blade_level")
    rt2:on_player_join("prey_south", "PreySouth")
    host2:set_player_position("prey_south", -52.0, SpatialTopology.L1_Y, 66.0)
    assert.is_true(rt2:on_gm_command("prey_south", { action = "reset_stats" }, true).ok)
    assert.is_true(rt2:on_gm_command("prey_south", { action = "break_all_blades" }, true).ok)
    set_as_leader(rt2, "prey_south")

    local nwIce = rt2.arena:spawn_gm_ice(Config.ICE_KIND.RARE, -65.8, SpatialTopology.L1_Y, 45.8, host2.ports.clock.rand)
    spawn_drop_3d(rt2, host2, -63.2, SpatialTopology.L1_Y, 44.0, "upgrade", "blade_count")
    rt2:on_player_join("prey_nw", "PreyNW")
    host2:set_player_position("prey_nw", -62.0, SpatialTopology.L1_Y, 42.0)
    assert.is_true(rt2:on_gm_command("prey_nw", { action = "reset_stats" }, true).ok)
    assert.is_true(rt2:on_gm_command("prey_nw", { action = "break_all_blades" }, true).ok)

    local stdWithTp = rt2:spawn_bot({
      tier = "standard",
      archetype = "hunter",
      x = -54.0,
      y = SpatialTopology.L1_Y,
      z = 54.0,
    })
    feed_bot_item(rt2, host2, stdWithTp.userId, HELD_ITEM.TELEPORT)
    -- #168: 空转 25 帧消耗 feed_bot_item 残留的瞬时 LootDrop 意图保持期
    assert.are.equal(HELD_ITEM.TELEPORT, rt2:get_player_snapshot(stdWithTp.userId).heldItem)
    for _ = 1, 25 do
      host2:set_player_position(stdWithTp.userId, -54.0, SpatialTopology.L1_Y, 54.0)
      host2:advance(Config.FIXED_DT)
      rt2:on_step(Config.FIXED_DT)
    end
    host2:set_player_position(stdWithTp.userId, -54.0, SpatialTopology.L1_Y, 54.0)

    local eliteNoTp = rt2:spawn_bot({
      tier = "elite",
      archetype = "hunter",
      x = -50.0,
      y = SpatialTopology.L1_Y,
      z = 43.5,
    })

    step_sim_ticks(host2, rt2, 90, function()
      local sx, sy, sz = host2.ports.world.get_player_position(stdWithTp.userId)
      local ex, ey, ez = host2.ports.world.get_player_position(eliteNoTp.userId)
      assert.are.equal(HELD_ITEM.TELEPORT, rt2:get_player_snapshot(stdWithTp.userId).heldItem)
      assert.is_false(sz > 57.05 and sz < 64.95 and sy < 3.45, string.format("stdWithTp fell into south chasm: (%.2f, %.2f, %.2f)", sx, sy, sz))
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
    local hostA = FakeHost.new({ start_time = 0.0, seed = 11203 })
    local rtA = Runtime.new(hostA.ports, { aiEnabled = true, targetPopulation = 0 })
    setup_observer(rtA, hostA, -42.0, 0.0, 48.0)

    local centerIce = rtA.arena:spawn_gm_ice(Config.ICE_KIND.RARE, -54.0, SpatialTopology.L1_Y, 54.0, hostA.ports.clock.rand)
    local stdFarmer = rtA:spawn_bot({
      tier = "standard",
      archetype = "farmer",
      x = -29.0,
      y = 0.0,
      z = 54.0,
    })

    local reachedEastL1 = false
    local landedCenterL1 = false
    step_sim_ticks(hostA, rtA, 240, function()
      local bx, by, _ = hostA.ports.world.get_player_position(stdFarmer.userId)
      if bx <= -41.0 and bx >= -46.5 and by >= 3.45 then
        reachedEastL1 = true
      end
      if bx <= -51.4 and by >= 3.50 and (centerIce.hp or 0) < centerIce.maxHp then
        landedCenterL1 = true
      end
      if reachedEastL1 and (not landedCenterL1 or bx < -40.6) then
        assert.is_true(by >= 3.35, string.format("stdFarmer fell off during 4.5m leap: x=%.2f, y=%.2f", bx, by))
      end
    end)
    assert.is_true(reachedEastL1, "expected stdFarmer to reach sw_island_east first")
    assert.is_true(landedCenterL1, "expected stdFarmer to jump+roll onto sw_island_center and hit rare ice")

    local hostB = FakeHost.new({ start_time = 0.0, seed = 11204 })
    local rtB = Runtime.new(hostB.ports, { aiEnabled = true, targetPopulation = 0 })
    setup_observer(rtB, hostB, -45.0, 0.0, 46.0)

    local dropCenter = spawn_drop_3d(rtB, hostB, -53.5, SpatialTopology.L1_Y, 54.0, "upgrade", "blade_level")
    local eliteScav = rtB:spawn_bot({
      tier = "elite",
      archetype = "scavenger",
      x = -49.2,
      y = SpatialTopology.L1_Y,
      z = 42.5,
    })

    local pickedCenter = false
    step_sim_ticks(hostB, rtB, 140, function()
      local bx, by, bz = hostB.ports.world.get_player_position(eliteScav.userId)
      assert.is_true(by >= 3.35, string.format("eliteScav fell on north->center leap: (%.2f, %.2f, %.2f)", bx, by, bz))
      if rtB:get_room_snapshot().worldDrops[dropCenter.id] == nil and bz >= 51.4 and by >= 3.50 then
        pickedCenter = true
        return true
      end
    end)
    assert.is_true(pickedCenter, "expected eliteScav to align X=-52 and leap north->center to loot drop")

    local dropNorth = spawn_drop_3d(rtB, hostB, -50.0, SpatialTopology.L1_Y, 43.0, "upgrade", "blade_count")
    local pickedNorth = false
    step_sim_ticks(hostB, rtB, 140, function()
      local bx, by, bz = hostB.ports.world.get_player_position(eliteScav.userId)
      assert.is_true(by >= 3.35, string.format("eliteScav fell on center->north return leap: (%.2f, %.2f, %.2f)", bx, by, bz))
      if rtB:get_room_snapshot().worldDrops[dropNorth.id] == nil and bz <= 46.1 and by >= 3.50 then
        pickedNorth = true
        return true
      end
    end)
    assert.is_true(pickedNorth, "expected eliteScav to leap back center->north via X=-52 corridor")

    local hostC = FakeHost.new({ start_time = 0.0, seed = 11205 })
    local rtC = Runtime.new(hostC.ports, { aiEnabled = true, targetPopulation = 0 })
    setup_observer(rtC, hostC, 85.0, 0.0, -85.0)

    rtC.arena:spawn_gm_ice(Config.ICE_KIND.RARE, -54.0, SpatialTopology.L1_Y, 54.0, hostC.ports.clock.rand)
    local lodBot = rtC:spawn_bot({
      tier = "standard",
      archetype = "farmer",
      x = -43.0,
      y = SpatialTopology.L1_Y,
      z = 54.0,
    })

    step_sim_ticks(hostC, rtC, 60, function()
      local bx, by, _ = hostC.ports.world.get_player_position(lodBot.userId)
      assert.is_false(bx < -46.55 and bx > -50.95, "LOD2 bot must not initiate new gap leap")
      assert.is_true(by >= 0.0)
    end)

    local hostD = FakeHost.new({ start_time = 0.0, seed = 11206 })
    local rtD = Runtime.new(hostD.ports, { aiEnabled = true, targetPopulation = 0 })
    setup_observer(rtD, hostD, -44.0, 0.0, 48.0)

    rtD.arena:spawn_gm_ice(Config.ICE_KIND.RARE, -54.0, SpatialTopology.L1_Y, 54.0, hostD.ports.clock.rand)
    local midAirBot = rtD:spawn_bot({
      tier = "standard",
      archetype = "farmer",
      x = -43.5,
      y = SpatialTopology.L1_Y,
      z = 54.0,
    })

    local switchedToLod2MidAir = false
    local safelyLandedAfterLod2 = false
    step_sim_ticks(hostD, rtD, 120, function()
      local bx, by, _ = hostD.ports.world.get_player_position(midAirBot.userId)
      if (not switchedToLod2MidAir) and bx < -46.65 and bx > -50.5 then
        switchedToLod2MidAir = true
        hostD:set_player_position("obs1", 85.0, 0.0, -85.0)
        rtD.botManager._lodDirty = true
      end
      if switchedToLod2MidAir then
        assert.is_true(by >= 3.35, string.format("mid-leap LOD2 bot fell into chasm: x=%.2f, y=%.2f", bx, by))
        local botAiSnap = rtD:get_room_snapshot().ai.bots[midAirBot.userId]
        if botAiSnap and botAiSnap.lodLevel == 2 and bx <= -51.4 and by >= 3.50 and (botAiSnap.gapPhase or 0) == AiConfig.GAP_PHASE.IDLE then
          safelyLandedAfterLod2 = true
          return true
        end
      end
    end)
    assert.is_true(switchedToLod2MidAir, "expected bot to enter mid-air gap leap under LOD0")
    assert.is_true(safelyLandedAfterLod2, "expected mid-leap LOD2 bot to finish landing and reset gapPhase to IDLE")
  end)
end)
