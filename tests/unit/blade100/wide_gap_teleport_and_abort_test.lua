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
  local obs = rt.players["obs1"]
  obs.protectedEnd = 9999.0
  obs.bladeCount = 0
  return obs
end

describe("8.0m 宽断隙定向传送符跃迁与失符安全中止改道 (#112)", function()
  it("持有传送符的 elite 精准跃过全部 3 组 8.0m 宽断隙（含 L0->北岛->4.5m跳滚->中心岛->8.0m传送南孤岛串联）", function()
    -- 1) 二层西跳板 -> 中央主王座 (8.0m 宽断隙, Y = 7.2)
    local host1 = FakeHost.new({ start_time = 0.0, seed = 11211 })
    local rt1 = Runtime.new(host1, { aiEnabled = true })
    rt1:set_ai_target_population(0)
    setup_observer(rt1, host1, -12.0, 0.0, 22.0)

    local throneDrop = spawn_drop_3d(rt1, host1, -3.5, SpatialTopology.L2_Y, 0.0, "upgrade", "blade_level")
    local eliteThrone = rt1:spawn_bot({
      tier = "elite",
      archetype = "scavenger",
      x = -20.0,
      y = SpatialTopology.L2_Y,
      z = 2.5,
    })
    eliteThrone.protectedEnd = 0.0
    eliteThrone.heldItem = HELD_ITEM.TELEPORT

    local reachedThrone = false
    step_sim_ticks(host1, rt1, 140, function()
      local bx, by, bz = host1.get_player_position(eliteThrone.userId)
      assert.is_true(by >= 7.05, string.format("eliteThrone fell off L2 wide gap: (%.2f, %.2f, %.2f)", bx, by, bz))
      assert.is_false(bx > -14.95 and bx < -7.05, string.format("eliteThrone entered L2 chasm mid-air without teleport: x=%.2f", bx))
      if bx >= -7.0 and by >= 7.10 and rt1:get_world_drops()[throneDrop.id] == nil then
        reachedThrone = true
        return true
      end
    end)
    assert.is_true(reachedThrone, "expected elite with TELEPORT to leap L2 West Pad -> Throne and pick drop")
    assert.are.equal("", eliteThrone.heldItem)

    -- 2) 西南北岛 -> 西北孤岛 (8.0m 宽断隙, 西北孤岛宽仅 6.0m: X in [-67, -61])
    local host2 = FakeHost.new({ start_time = 0.0, seed = 11212 })
    local rt2 = Runtime.new(host2, { aiEnabled = true })
    rt2:set_ai_target_population(0)
    setup_observer(rt2, host2, -55.0, 0.0, 32.0)

    local nwDrop = spawn_drop_3d(rt2, host2, -64.0, SpatialTopology.L1_Y, 43.0, "upgrade", "blade_count")
    local eliteNw = rt2:spawn_bot({
      tier = "elite",
      archetype = "scavenger",
      x = -48.0,
      y = SpatialTopology.L1_Y,
      z = 45.2,
    })
    eliteNw.protectedEnd = 0.0
    eliteNw.heldItem = HELD_ITEM.TELEPORT

    local reachedNw = false
    step_sim_ticks(host2, rt2, 140, function()
      local bx, by, bz = host2.get_player_position(eliteNw.userId)
      assert.is_true(by >= 3.45, string.format("eliteNw fell off NW wide gap: (%.2f, %.2f, %.2f)", bx, by, bz))
      assert.is_false(bx < -53.05 and bx > -60.95, string.format("eliteNw walked into NW chasm: x=%.2f", bx))
      if bx <= -61.0 and bx >= -67.0 and by >= 3.50 and rt2:get_world_drops()[nwDrop.id] == nil then
        reachedNw = true
        return true
      end
    end)
    assert.is_true(reachedNw, "expected elite with TELEPORT to land inside 6.0m-wide sw_island_nw and loot drop")
    assert.are.equal("", eliteNw.heldItem)

    -- 3) 多跳串联：L0 -> 北宽坡 -> 北岛 -> 4.5m 跳滚至中心岛 -> 8.0m 定向传送符至深仅 5.0m 的南侧孤岛 (Z in [65, 70])
    local host3 = FakeHost.new({ start_time = 0.0, seed = 11213 })
    local rt3 = Runtime.new(host3, { aiEnabled = true })
    rt3:set_ai_target_population(0)
    setup_observer(rt3, host3, -45.0, 0.0, 48.0)

    local southIce = rt3.arena:spawn_gm_ice(Config.ICE_KIND.RARE, -54.0, SpatialTopology.L1_Y, 67.5, host3.rand)
    local eliteCombo = rt3:spawn_bot({
      tier = "elite",
      archetype = "farmer",
      x = -49.5,
      y = 0.0,
      z = 27.5,
    })
    eliteCombo.protectedEnd = 0.0
    eliteCombo.heldItem = HELD_ITEM.TELEPORT

    local climbedNorth = false
    local crossedNarrowToCenter = false
    local teleportedToSouth = false
    step_sim_ticks(host3, rt3, 300, function()
      local bx, by, bz = host3.get_player_position(eliteCombo.userId)
      if bz >= 40.5 and bz <= 46.5 and by >= 3.45 then
        climbedNorth = true
      end
      if climbedNorth then
        assert.is_true(by >= 3.35, string.format("eliteCombo fell during multi-hop island chain: (%.2f, %.2f, %.2f)", bx, by, bz))
      end
      if bz >= 51.2 and bz <= 57.0 and by >= 3.50 then
        crossedNarrowToCenter = true
      end
      if bz >= 65.0 and bz <= 70.0 and by >= 3.50 and (southIce.hp or 0) < southIce.maxHp then
        teleportedToSouth = true
        return true
      end
    end)
    assert.is_true(climbedNorth, "expected eliteCombo to climb ramp_sw_north onto sw_island_north")
    assert.is_true(crossedNarrowToCenter, "expected eliteCombo to jump+roll 4.5m onto sw_island_center while saving TELEPORT")
    assert.is_true(teleportedToSouth, "expected eliteCombo to cast 10.0m TELEPORT from [0.4m,1.5m] window onto 5.0m-deep sw_island_south")
    assert.are.equal("", eliteCombo.heldItem)
  end)

  it("抵达 8.0m 起跳边缘前失去传送符时立即中止跨隙承诺并重新选路，绝不坠崖", function()
    -- 场景 A：二层西跳板朝主王座推进途中失去传送符 -> 立即中止，不掉入 [-15, -7] 断隙，改道西侧跳落 L1 再登 L2 主王座
    local hostA = FakeHost.new({ start_time = 0.0, seed = 11214 })
    local rtA = Runtime.new(hostA, { aiEnabled = true })
    rtA:set_ai_target_population(0)
    setup_observer(rtA, hostA, -10.0, 0.0, 24.0)

    local throneIce = rtA.arena:spawn_gm_ice(Config.ICE_KIND.RARE, 0.0, SpatialTopology.L2_Y, 0.0, hostA.rand)
    local eliteAbortL2 = rtA:spawn_bot({
      tier = "elite",
      archetype = "farmer",
      x = -21.2,
      y = SpatialTopology.L2_Y,
      z = 0.0,
    })
    eliteAbortL2.protectedEnd = 0.0
    eliteAbortL2.heldItem = HELD_ITEM.TELEPORT

    local hadCommittedWideGap = false
    local strippedTeleport = false
    local reroutedAndHitThrone = false
    step_sim_ticks(hostA, rtA, 640, function()
      local bx, by, bz = hostA.get_player_position(eliteAbortL2.userId)
      local st = rtA.botManager.bots[eliteAbortL2.userId].aiState
      if st.gapPortal and st.gapPortal.id == "gap_l2_pad_to_throne" then
        hadCommittedWideGap = true
      end
      if (not strippedTeleport) and bx > -18.5 then
        strippedTeleport = true
        eliteAbortL2.heldItem = ""
      end
      -- 绝不允许在 Y > 3.8 高空越过西跳板东缘 X = -15.0 坠入二层断隙！
      if by > 3.85 and bx < -7.05 then
        assert.is_true(bx <= -14.95, string.format("eliteAbortL2 walked off L2 pad cliff after losing TELEPORT: (%.2f, %.2f, %.2f)", bx, by, bz))
      end
      if strippedTeleport and bx >= -7.0 and by >= 7.10 and (throneIce.hp or 0) < throneIce.maxHp then
        reroutedAndHitThrone = true
        return true
      end
    end)
    assert.is_true(hadCommittedWideGap, "expected eliteAbortL2 to initially commit to gap_l2_pad_to_throne")
    assert.is_true(strippedTeleport, "expected eliteAbortL2 to advance toward takeoff edge before losing TELEPORT")
    assert.is_true(reroutedAndHitThrone, "expected eliteAbortL2 to abort wide gap and reroute via L1 onto L2 Throne")

    -- 场景 B：西南中心岛朝南孤岛推进途中失去传送符 -> 立即中止不掉入 [57, 65] 南断隙，改道 4.5m 跳滚去东岛破冰
    local hostB = FakeHost.new({ start_time = 0.0, seed = 11215 })
    local rtB = Runtime.new(hostB, { aiEnabled = true })
    rtB:set_ai_target_population(0)
    setup_observer(rtB, hostB, -45.0, 0.0, 48.0)

    rtB.arena:spawn_gm_ice(Config.ICE_KIND.RARE, -54.0, SpatialTopology.L1_Y, 67.5, hostB.rand)
    local eastFallbackIce = rtB.arena:spawn_gm_ice(Config.ICE_KIND.NORMAL, -43.5, SpatialTopology.L1_Y, 54.0, hostB.rand)
    local eliteAbortSw = rtB:spawn_bot({
      tier = "elite",
      archetype = "farmer",
      x = -54.0,
      y = SpatialTopology.L1_Y,
      z = 51.8,
    })
    eliteAbortSw.protectedEnd = 0.0
    eliteAbortSw.heldItem = HELD_ITEM.TELEPORT

    local strippedSw = false
    local hitEastFallback = false
    step_sim_ticks(hostB, rtB, 220, function()
      local bx, by, bz = hostB.get_player_position(eliteAbortSw.userId)
      if (not strippedSw) and bz > 54.2 then
        strippedSw = true
        eliteAbortSw.heldItem = ""
      end
      assert.is_true(by >= 3.35, string.format("eliteAbortSw fell off island after losing TELEPORT: (%.2f, %.2f, %.2f)", bx, by, bz))
      assert.is_true(bz <= 57.05, string.format("eliteAbortSw crossed south cliff Z=57.0 without TELEPORT: z=%.2f", bz))
      if strippedSw and bx >= -46.5 and by >= 3.50 and (eastFallbackIce.hp or 0) < eastFallbackIce.maxHp then
        hitEastFallback = true
        return true
      end
    end)
    assert.is_true(strippedSw, "expected eliteAbortSw to approach south edge before losing TELEPORT")
    assert.is_true(hitEastFallback, "expected eliteAbortSw to safely abort south wide gap and reroute to east island ice")
  end)
end)
