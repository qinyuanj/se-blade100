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
  assert.is_true(rt:on_gm_command("obs1", { action = "break_all_blades" }, true).ok)
  return rt:get_player_snapshot("obs1")
end

describe("8.0m 宽断隙定向传送符跃迁与失符安全中止改道 (#112)", function()
  it("持有传送符的 elite 精准跃过全部 3 组 8.0m 宽断隙（含 L0->北岛->4.5m跳滚->中心岛->8.0m传送南孤岛串联）", function()
    local host1 = FakeHost.new({ start_time = 0.0, seed = 11211 })
    local rt1 = Runtime.new(host1.ports, { aiEnabled = true, targetPopulation = 0 })
    setup_observer(rt1, host1, -12.0, 0.0, 22.0)

    local throneDrop = spawn_drop_3d(rt1, host1, -3.5, SpatialTopology.L2_Y, 0.0, "upgrade", "blade_level")
    local eliteThrone = rt1:spawn_bot({
      tier = "elite",
      archetype = "scavenger",
      x = -20.0,
      y = SpatialTopology.L2_Y,
      z = 2.5,
    })
    feed_bot_item(rt1, host1, eliteThrone.userId, HELD_ITEM.TELEPORT)
    assert.are.equal(HELD_ITEM.TELEPORT, rt1:get_player_snapshot(eliteThrone.userId).heldItem)

    local reachedThrone = false
    step_sim_ticks(host1, rt1, 140, function()
      local bx, by, bz = host1.ports.world.get_player_position(eliteThrone.userId)
      assert.is_true(by >= 7.05, string.format("eliteThrone fell off L2 wide gap: (%.2f, %.2f, %.2f)", bx, by, bz))
      assert.is_false(bx > -14.95 and bx < -7.05, string.format("eliteThrone entered L2 chasm mid-air without teleport: x=%.2f", bx))
      if bx >= -7.0 and by >= 7.10 and rt1:get_room_snapshot().worldDrops[throneDrop.id] == nil then
        reachedThrone = true
        return true
      end
    end)
    assert.is_true(reachedThrone, "expected elite with TELEPORT to leap L2 West Pad -> Throne and pick drop")
    assert.are.equal("", rt1:get_player_snapshot(eliteThrone.userId).heldItem)

    local host2 = FakeHost.new({ start_time = 0.0, seed = 11212 })
    local rt2 = Runtime.new(host2.ports, { aiEnabled = true, targetPopulation = 0 })
    setup_observer(rt2, host2, -55.0, 0.0, 32.0)

    local nwDrop = spawn_drop_3d(rt2, host2, -64.0, SpatialTopology.L1_Y, 43.0, "upgrade", "blade_count")
    local eliteNw = rt2:spawn_bot({
      tier = "elite",
      archetype = "scavenger",
      x = -48.0,
      y = SpatialTopology.L1_Y,
      z = 45.2,
    })
    feed_bot_item(rt2, host2, eliteNw.userId, HELD_ITEM.TELEPORT)
    assert.are.equal(HELD_ITEM.TELEPORT, rt2:get_player_snapshot(eliteNw.userId).heldItem)

    local reachedNw = false
    step_sim_ticks(host2, rt2, 140, function()
      local bx, by, bz = host2.ports.world.get_player_position(eliteNw.userId)
      assert.is_true(by >= 3.45, string.format("eliteNw fell off NW wide gap: (%.2f, %.2f, %.2f)", bx, by, bz))
      assert.is_false(bx < -53.05 and bx > -60.95, string.format("eliteNw walked into NW chasm: x=%.2f", bx))
      if bx <= -61.0 and bx >= -67.0 and by >= 3.50 and rt2:get_room_snapshot().worldDrops[nwDrop.id] == nil then
        reachedNw = true
        return true
      end
    end)
    assert.is_true(reachedNw, "expected elite with TELEPORT to land inside 6.0m-wide sw_island_nw and loot drop")
    assert.are.equal("", rt2:get_player_snapshot(eliteNw.userId).heldItem)

    local host3 = FakeHost.new({ start_time = 0.0, seed = 11213 })
    local rt3 = Runtime.new(host3.ports, { aiEnabled = true, targetPopulation = 0 })
    -- 隔离随机自然补冰，避免 sw_island_nw 恰好刷出稀有冰吸引 bot 偏离本用例要测的多跳串联链路
    rt3.arena.step_ice_refill = function() return 0, false, 0 end
    setup_observer(rt3, host3, -45.0, 0.0, 48.0)

    local southIce = rt3.arena:spawn_gm_ice(Config.ICE_KIND.RARE, -54.0, SpatialTopology.L1_Y, 67.5, host3.ports.clock.rand)
    local eliteCombo = rt3:spawn_bot({
      tier = "elite",
      archetype = "farmer",
      x = -49.5,
      y = 0.0,
      z = 27.5,
    })
    feed_bot_item(rt3, host3, eliteCombo.userId, HELD_ITEM.TELEPORT)
    assert.are.equal(HELD_ITEM.TELEPORT, rt3:get_player_snapshot(eliteCombo.userId).heldItem)

    local climbedNorth = false
    local crossedNarrowToCenter = false
    local teleportedToSouth = false
    step_sim_ticks(host3, rt3, 300, function()
      local bx, by, bz = host3.ports.world.get_player_position(eliteCombo.userId)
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
    assert.are.equal("", rt3:get_player_snapshot(eliteCombo.userId).heldItem)
  end)

  it("抵达 8.0m 起跳边缘前失去传送符时立即中止跨隙承诺并留在安全区或重新选路，绝不坠崖", function()
    local hostA = FakeHost.new({ start_time = 0.0, seed = 11214 })
    local rtA = Runtime.new(hostA.ports, { aiEnabled = true, targetPopulation = 0 })
    setup_observer(rtA, hostA, -10.0, 0.0, 24.0)

    rtA.arena:spawn_gm_ice(Config.ICE_KIND.RARE, 0.0, SpatialTopology.L2_Y, 0.0, hostA.ports.clock.rand)
    local eliteAbortL2 = rtA:spawn_bot({
      tier = "elite",
      archetype = "farmer",
      x = -21.2,
      y = SpatialTopology.L2_Y,
      z = 0.0,
    })
    feed_bot_item(rtA, hostA, eliteAbortL2.userId, HELD_ITEM.TELEPORT)
    assert.are.equal(HELD_ITEM.TELEPORT, rtA:get_player_snapshot(eliteAbortL2.userId).heldItem)

    local hadCommittedWideGap = false
    local strippedTeleport = false
    local abortedCleanly = false
    step_sim_ticks(hostA, rtA, 180, function()
      local bx, by, bz = hostA.ports.world.get_player_position(eliteAbortL2.userId)
      local aiSnap = rtA:get_room_snapshot().ai.bots[eliteAbortL2.userId]
      if aiSnap and (aiSnap.gapPhase or 0) ~= 0 then
        hadCommittedWideGap = true
      end
      if (not strippedTeleport) and bx > -18.5 then
        strippedTeleport = true
        -- 拾取新道具替换传送符（标准玩法规则），模拟起跳前失去传送符
        feed_bot_item(rtA, hostA, eliteAbortL2.userId, HELD_ITEM.POTION)
        assert.are.equal(HELD_ITEM.POTION, rtA:get_player_snapshot(eliteAbortL2.userId).heldItem)
      end
      if strippedTeleport and aiSnap and (aiSnap.gapPhase or 0) == 0 then
        abortedCleanly = true
      end
      assert.is_true(by >= 7.05, string.format("eliteAbortL2 fell off L2 west pad: (%.2f, %.2f, %.2f)", bx, by, bz))
      assert.is_true(
        bx >= -22.05 and bx <= -14.95 and math.abs(bz) <= 5.05,
        string.format("eliteAbortL2 left L2 west pad safe slab after losing TELEPORT: (%.2f, %.2f, %.2f)", bx, by, bz)
      )
    end)
    assert.is_true(hadCommittedWideGap, "expected eliteAbortL2 to initially commit to gap_l2_pad_to_throne")
    assert.is_true(strippedTeleport, "expected eliteAbortL2 to advance toward takeoff edge before losing TELEPORT")
    assert.is_true(abortedCleanly, "expected eliteAbortL2 to clear wide gap commitment immediately after losing TELEPORT")

    local hostB = FakeHost.new({ start_time = 0.0, seed = 11215 })
    local rtB = Runtime.new(hostB.ports, { aiEnabled = true, targetPopulation = 0 })
    setup_observer(rtB, hostB, -45.0, 0.0, 48.0)

    rtB.arena:spawn_gm_ice(Config.ICE_KIND.RARE, -54.0, SpatialTopology.L1_Y, 67.5, hostB.ports.clock.rand)
    local eastFallbackIce = rtB.arena:spawn_gm_ice(Config.ICE_KIND.NORMAL, -43.5, SpatialTopology.L1_Y, 54.0, hostB.ports.clock.rand)
    local eliteAbortSw = rtB:spawn_bot({
      tier = "elite",
      archetype = "farmer",
      x = -54.0,
      y = SpatialTopology.L1_Y,
      z = 51.8,
    })
    feed_bot_item(rtB, hostB, eliteAbortSw.userId, HELD_ITEM.TELEPORT)
    assert.are.equal(HELD_ITEM.TELEPORT, rtB:get_player_snapshot(eliteAbortSw.userId).heldItem)

    local strippedSw = false
    local hitEastFallback = false
    step_sim_ticks(hostB, rtB, 220, function()
      local bx, by, bz = hostB.ports.world.get_player_position(eliteAbortSw.userId)
      if (not strippedSw) and bz > 54.2 then
        strippedSw = true
        feed_bot_item(rtB, hostB, eliteAbortSw.userId, HELD_ITEM.POTION)
        assert.are.equal(HELD_ITEM.POTION, rtB:get_player_snapshot(eliteAbortSw.userId).heldItem)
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

  it("宽断隙起跳窗口须先满足 WIDE_GAP_ALIGN_COS 朝向对准再施放传送符；LOD2 在途宽断隙轻量续推完成传送收口或失符中止 (#108)", function()
    local ArenaBotBrain = require("server.ai_bots.arena_bot_brain")
    local AiConfig = require("server.ai_bots.ai_config")
    local Rng = require("server.core.api").Rng
    local Stats = require("common.kernel.api").Stats

    local gp = nil
    for _, g in ipairs(SpatialTopology.GAP_PORTALS) do
      if g.id == "gap_l2_pad_to_throne" then gp = g; break end
    end
    assert.is_not_nil(gp)
    local st = ArenaBotBrain.create_state("__bot_wide_align", "elite", "farmer", Rng.new(11221))
    st.gapPhase = AiConfig.GAP_PHASE.APPROACH
    st.gapPortal = gp
    st.gapEnterTime = 10.0

    local bot = {
      userId = "__bot_wide_align",
      state = Config.PLAYER_STATE.ALIVE,
      stats = Stats.compute(Stats.copy_stats(nil), Stats.copy_stats(nil), false),
      health = 100,
      blades = { 10, 10 },
      heldItem = HELD_ITEM.TELEPORT,
      lastMoveX = 0.5,
      lastMoveZ = 0.866,
    }
    local snap = { userId = bot.userId, player = bot, x = -15.8, y = SpatialTopology.L2_Y, z = 0.0, bodyRadius = 0.6 }

    local d1 = ArenaBotBrain.decide(snap, st, nil, 10.1)
    assert.is_false(d1.castItem, "must not cast TELEPORT while facing cosine < WIDE_GAP_ALIGN_COS")
    assert.is_true(d1.moveX > 0.96, "must output target normal (+X) to align facing first")

    local d2 = ArenaBotBrain.decide(snap, st, nil, 10.1 + Config.FIXED_DT)
    assert.is_true(d2.castItem, "must cast TELEPORT once facing cosine >= WIDE_GAP_ALIGN_COS")
    assert.is_near(1.0, d2.castDirX, 1e-4)
    assert.is_near(0.0, d2.castDirZ, 1e-4)

    local host = FakeHost.new({ start_time = 0.0, seed = 11222 })
    local rt = Runtime.new(host.ports, { aiEnabled = true, targetPopulation = 0 })
    local obs = setup_observer(rt, host, -12.0, 0.0, 20.0)

    rt.arena:spawn_gm_ice(Config.ICE_KIND.RARE, 0.0, SpatialTopology.L2_Y, 0.0, host.ports.clock.rand)
    local lod2Caster = rt:spawn_bot({ tier = "elite", archetype = "farmer", x = -20.5, y = SpatialTopology.L2_Y, z = -1.2 })
    feed_bot_item(rt, host, lod2Caster.userId, HELD_ITEM.TELEPORT)

    local lod2Loser = rt:spawn_bot({ tier = "elite", archetype = "farmer", x = -20.5, y = SpatialTopology.L2_Y, z = 1.2 })
    feed_bot_item(rt, host, lod2Loser.userId, HELD_ITEM.TELEPORT)

    local bothCommitted = false
    for _ = 1, 30 do
      step_sim_ticks(host, rt, 1)
      local aiBots = rt:get_room_snapshot().ai.bots
      local sc = aiBots[lod2Caster.userId]
      local sl = aiBots[lod2Loser.userId]
      if sc and sl and (sc.gapPhase or 0) ~= 0 and (sl.gapPhase or 0) ~= 0 then
        bothCommitted = true
        break
      end
    end
    assert.is_true(bothCommitted, "expected both elite bots to commit to gap_l2_pad_to_throne in LOD0")

    host:set_player_position(obs.userId, 90.0, 0.0, 90.0)
    -- 令 lod2Loser 拾取新道具替换传送符，等待自然 LOD 周期刷新至 LOD2
    feed_bot_item(rt, host, lod2Loser.userId, HELD_ITEM.POTION)
    assert.are.equal(HELD_ITEM.POTION, rt:get_player_snapshot(lod2Loser.userId).heldItem)
    local lod2Ready = false
    for _ = 1, AiConfig.LOD.REFRESH_TICKS do
      step_sim_ticks(host, rt, 1)
      local aiBots = rt:get_room_snapshot().ai.bots
      if aiBots[lod2Caster.userId].lodLevel == 2 and aiBots[lod2Loser.userId].lodLevel == 2 then
        lod2Ready = true
        break
      end
    end
    assert.is_true(lod2Ready, "expected both bots to transition to LOD2")
    local lodSnap = rt:get_room_snapshot().ai.bots
    assert.are.equal(2, lodSnap[lod2Caster.userId].lodLevel)
    assert.are.equal(2, lodSnap[lod2Loser.userId].lodLevel)

    local casterLandedOnThrone = false
    local loserAborted = false
    for _ = 1, 90 do
      step_sim_ticks(host, rt, 1)
      local cx, cy, _ = host.ports.world.get_player_position(lod2Caster.userId)
      local lx, ly, _ = host.ports.world.get_player_position(lod2Loser.userId)
      local aiBots = rt:get_room_snapshot().ai.bots
      if (aiBots[lod2Loser.userId].gapPhase or 0) == 0 then
        loserAborted = true
      end
      assert.is_true(ly >= 7.05 and lx <= -14.95, "LOD2 loser must abort cleanly on west pad without falling")
      if cx >= -7.0 and cx <= 7.0 and cy >= 7.10 and (aiBots[lod2Caster.userId].gapPhase or 0) == 0 then
        casterLandedOnThrone = true
        break
      end
    end
    assert.is_true(loserAborted, "LOD2 in-flight bot without TELEPORT must abort wide gap commitment immediately")
    assert.is_true(casterLandedOnThrone, "LOD2 in-flight bot with TELEPORT must cast TELEPORT and finish landing via lightweight continuation")
    assert.are.equal("", rt:get_player_snapshot(lod2Caster.userId).heldItem)
  end)
end)
