local KernelApi = require("common.kernel.api")
local Config = KernelApi.Config
local SpatialTopology = KernelApi.SpatialTopology
local Stats = KernelApi.Stats
local FakeHost = require("tests.support.fake_host")
local Runtime = require("server.app.api").Runtime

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

local function spawn_high_value_drop(rt, host, x, y, z, rewardKind, rewardId, rewardType)
  return rt.arena:spawn_drop({
    source = "gm",
    rewardKind = rewardKind or "upgrade",
    rewardId = rewardId or "blade_level",
    rewardType = rewardType,
    originX = x,
    originZ = z,
    x = x,
    y = y,
    z = z,
    pickupLockSec = 0.0,
    ttlSec = 90.0,
  }, host.ports.clock.now())
end

local function wait_bot_protection_end(host, rt, botUid, targetX, targetY, targetZ)
  local guard = 0
  while guard < 180 do
    local snap = rt:get_player_snapshot(botUid)
    if not snap or not snap.isProtected then
      break
    end
    guard = guard + 1
    host:set_player_position(botUid, 82.0, 0.0, 82.0)
    host:advance(Config.FIXED_DT)
    rt:on_step(Config.FIXED_DT)
  end
  host:set_player_position(botUid, targetX, targetY, targetZ)
end

local function feed_bot_drop(rt, host, botUid, rewardKind, rewardId, rewardType)
  local bx, by, bz = host.ports.world.get_player_position(botUid)
  rt.arena:spawn_drop({
    source = "ice",
    rewardKind = rewardKind,
    rewardId = rewardId,
    rewardType = rewardType,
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

local function grant_bot_red_name(host, rt, botUid, restoreX, restoreY, restoreZ)
  local arenaX, arenaY, arenaZ = 82.0, 0.0, 82.0
  wait_bot_protection_end(host, rt, botUid, arenaX, arenaY, arenaZ)
  for _ = 1, 10 do
    host:set_player_position(botUid, arenaX, arenaY, arenaZ)
    feed_bot_drop(rt, host, botUid, "upgrade", "blade_level", Config.UPGRADE_TYPE.BLADE_LEVEL)
  end
  for _ = 1, 4 do
    host:set_player_position(botUid, arenaX, arenaY, arenaZ)
    feed_bot_drop(rt, host, botUid, "upgrade", "blade_count", Config.UPGRADE_TYPE.BLADE_COUNT)
  end
  for i = 1, Config.RED_NAME_KILL_STREAK_THRESHOLD do
    local fodderId = "__red_fodder_" .. tostring(i)
    rt:on_player_join(fodderId, fodderId)
    assert.is_true(rt:on_gm_command(fodderId, { action = "reset_stats" }, true).ok)
    assert.is_true(rt:on_gm_command(fodderId, { action = "break_all_blades" }, true).ok)
    local guard = 0
    while guard < 120 do
      local fSnap = rt:get_player_snapshot(fodderId)
      if not fSnap or fSnap.state == Config.PLAYER_STATE.DEAD then
        break
      end
      guard = guard + 1
      host:set_player_position(botUid, arenaX, arenaY, arenaZ)
      host:set_player_position(fodderId, arenaX + 2.0, arenaY, arenaZ)
      host:advance(Config.FIXED_DT)
      rt:on_step(Config.FIXED_DT)
    end
    rt:on_player_leave(fodderId)
  end
  -- 清除靶子阵亡留在隔离区的掉落物
  for _, dropId in ipairs(rt.arena:collect_drop_ids(function(d)
    return math.abs((d.x or 0.0) - arenaX) < 15.0 and math.abs((d.z or 0.0) - arenaZ) < 15.0
  end)) do
    rt.arena:remove_drop(dropId)
  end
  host:set_player_position(botUid, restoreX, restoreY, restoreZ)
end

describe("AI 蛋仔两段式攀爬墙四拍登台、分道防堵与同权战斗贯通 (#110)", function()
  it("完成 L0 -> L1 两段式四拍攀爬（一段爬升、3.0m 踏台补跳续爬、登顶入台 >= 1.0m）且门控严格按需开闭", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 11001 })
    local rt = Runtime.new(host.ports, { aiEnabled = true, targetPopulation = 0 })

    rt:on_player_join("obs1", "Observer")
    host:set_player_position("obs1", 28.0, 0.0, -35.0)

    spawn_high_value_drop(rt, host, 0.0, SpatialTopology.L1_Y, -21.5, "upgrade", "blade_level")
    local l1Ice = rt.arena:spawn_gm_ice(Config.ICE_KIND.RARE, 0.0, SpatialTopology.L1_Y, -21.0, host.ports.clock.rand)

    local bot = rt:spawn_bot({
      tier = "elite",
      archetype = "scavenger",
      x = 0.0,
      y = 0.0,
      z = -35.5,
    })
    local bChar = host:get_character(bot.userId)

    local sawFarGateClosed = false
    local sawNearGateOpened = false
    local sawSeg1Rise = false
    local sawMidStepCrossing = false
    local sawSeg2Rise = false
    local gateClosedUponTopOut = false
    local maxInwardOnTop = -999.0

    step_sim_ticks(host, rt, 150, function()
      local _, y, z = host.ports.world.get_player_position(bot.userId)
      local gate = bChar.controller.climbEnabled == true
      local distToOuter = -29.0 - z
      if distToOuter > 2.0 and y < 0.1 then
        if not gate then
          sawFarGateClosed = true
        end
        assert.is_false(gate)
      end
      if gate and distToOuter <= 1.5 then
        sawNearGateOpened = true
      end
      if y > 0.4 and y < 1.5 then
        sawSeg1Rise = true
      end
      if math.abs(y - 1.8) <= 0.25 and z > -28.9 and z < -26.2 then
        sawMidStepCrossing = true
      end
      if y > 2.1 and y < 3.4 then
        sawSeg2Rise = true
      end
      if math.abs(y - SpatialTopology.L1_Y) <= 0.05 and z >= -25.9 then
        local inward = z - (-26.0)
        if inward > maxInwardOnTop then
          maxInwardOnTop = inward
        end
        if inward >= 0.30 and not gate then
          gateClosedUponTopOut = true
        end
      end
    end)

    local bx, by, bz = host.ports.world.get_player_position(bot.userId)
    assert.is_true(sawFarGateClosed)
    assert.is_true(sawNearGateOpened)
    assert.is_true(sawSeg1Rise)
    assert.is_true(sawMidStepCrossing)
    assert.is_true(sawSeg2Rise)
    assert.is_true(gateClosedUponTopOut)
    assert.is_near(SpatialTopology.L1_Y, by, 1e-2)
    assert.is_true(maxInwardOnTop >= 1.0, "expected topOut inward >= 1.0m, got " .. tostring(maxInwardOnTop))
    assert.is_true(SpatialTopology.is_point_supported(bx, by, bz, 0.5))
    assert.is_false(bChar.controller.climbEnabled)
    assert.is_true(l1Ice.hp < l1Ice.maxHp or rt:get_room_snapshot().counts.worldDrops == 0)
  end)

  it("支持连续两跳登上 L2 中央王座 (7.2m) 及经 climb_l2_west 实心承重区登上二层西跳板 (7.2m)", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 11002 })
    local rt = Runtime.new(host.ports, { aiEnabled = true, targetPopulation = 0 })

    rt:on_player_join("obs2", "Observer")
    host:set_player_position("obs2", 28.0, 0.0, -30.0)

    local throneDrop = spawn_high_value_drop(rt, host, 0.0, SpatialTopology.L2_Y, -2.5, "upgrade", "blade_level")
    assert.is_not_nil(throneDrop)
    local botThrone = rt:spawn_bot({
      tier = "elite",
      archetype = "scavenger",
      x = 1.0,
      y = 0.0,
      z = -34.0,
    })
    local throneChar = host:get_character(botThrone.userId)

    step_sim_ticks(host, rt, 240)
    local tx, ty, tz = host.ports.world.get_player_position(botThrone.userId)
    assert.is_near(SpatialTopology.L2_Y, ty, 1e-2)
    assert.is_true(tz - (-7.0) >= 1.0, "expected L2 throne inward >= 1.0m, got z=" .. tostring(tz))
    assert.is_true(SpatialTopology.is_point_supported(tx, ty, tz, 0.5))
    assert.is_false(throneChar.controller.climbEnabled)

    rt:on_player_leave(botThrone.userId)
    for _, id in ipairs(rt.arena:collect_drop_ids()) do
      rt.arena:remove_drop(id)
    end
    spawn_high_value_drop(rt, host, -19.0, SpatialTopology.L2_Y, -1.5, "upgrade", "blade_count")
    rt.arena:spawn_gm_ice(Config.ICE_KIND.RARE, -19.0, SpatialTopology.L2_Y, -0.5, host.ports.clock.rand)

    local botWest = rt:spawn_bot({
      tier = "standard",
      archetype = "scavenger",
      x = -22.0,
      y = SpatialTopology.L1_Y,
      z = -13.0,
    })
    local westChar = host:get_character(botWest.userId)
    local minWestY = 999.0

    step_sim_ticks(host, rt, 150, function()
      local _, wy = host.ports.world.get_player_position(botWest.userId)
      if wy < minWestY then
        minWestY = wy
      end
    end)

    local wx, wy, wz = host.ports.world.get_player_position(botWest.userId)
    assert.is_true(minWestY >= SpatialTopology.L1_Y - 0.05, "must never fall off L1_Deck_West void, minY=" .. tostring(minWestY))
    assert.is_near(SpatialTopology.L2_Y, wy, 1e-2)
    assert.is_true(wz - (-5.0) >= 1.0, "expected L2 west pad inward >= 1.0m, got z=" .. tostring(wz))
    assert.is_true(SpatialTopology.is_point_supported(wx, wy, wz, 0.5))
    assert.is_false(westChar.controller.climbEnabled)
  end)

  it("全图 10 组两段式攀爬墙逐一完成四拍登顶、入台推进 >= 1.0m 且门控在登顶后立即恢复关闭", function()
    for idx, cp in ipairs(SpatialTopology.CLIMB_PORTALS) do
      local host = FakeHost.new({ start_time = 0.0, seed = 11010 + idx })
      local rt = Runtime.new(host.ports, { aiEnabled = true, targetPopulation = 0 })

      local centerLat = (cp.usableMinLateral + cp.usableMaxLateral) * 0.5
      local startX, startZ, goalX, goalZ
      if cp.widthAxis == "x" then
        startX = centerLat
        startZ = cp.outerCoord - cp.normalZ * 3.8
        goalX = centerLat
        goalZ = cp.wall2Coord + cp.normalZ * 2.2
      else
        startX = cp.outerCoord - cp.normalX * 3.8
        startZ = centerLat
        goalX = cp.wall2Coord + cp.normalX * 2.2
        goalZ = centerLat
      end

      rt:on_player_join("obs", "Observer")
      host:set_player_position("obs", startX + 15.0, 0.0, startZ)

      spawn_high_value_drop(rt, host, goalX, cp.topY, goalZ, "upgrade", "blade_level")
      rt.arena:spawn_gm_ice(Config.ICE_KIND.RARE, goalX, cp.topY, goalZ, host.ports.clock.rand)

      local bot = rt:spawn_bot({
        tier = "elite",
        archetype = "scavenger",
        x = startX,
        y = cp.baseY,
        z = startZ,
      })
      local bChar = host:get_character(bot.userId)
      local sawGateOpen = false
      local reachedInward = -999.0
      local completedTopOut = false
      local endX, endY, endZ = startX, cp.baseY, startZ
      local inwardSign = (cp.widthAxis == "x") and cp.normalZ or cp.normalX

      for _ = 1, 140 do
        step_sim_ticks(host, rt, 1)
        local x, y, z = host.ports.world.get_player_position(bot.userId)
        if bChar.controller.climbEnabled then
          sawGateOpen = true
        end
        if math.abs(y - cp.topY) <= 0.05 then
          local along = (cp.widthAxis == "x") and z or x
          local depth = (along - cp.wall2Coord) * inwardSign
          if depth > reachedInward then
            reachedInward = depth
          end
          if depth >= 1.0 and not bChar.controller.climbEnabled then
            completedTopOut = true
            endX, endY, endZ = x, y, z
            break
          end
        end
      end

      assert.is_true(sawGateOpen, "portal never opened gate: " .. cp.id)
      assert.is_true(completedTopOut, "portal failed topOut >= 1.0m with gate reset: " .. cp.id)
      assert.is_near(cp.topY, endY, 2e-2, "portal failed to reach topY: " .. cp.id)
      assert.is_true(reachedInward >= 1.0, "portal inward < 1.0m: " .. cp.id .. " got " .. tostring(reachedInward))
      assert.is_true(SpatialTopology.is_point_supported(endX, endY, endZ, 0.45), "unsupported end pos: " .. cp.id)
      assert.is_false(bChar.controller.climbEnabled, "gate must reset to false after topOut: " .. cp.id)
    end
  end)

  it("多只 AI 蛋仔同赴攀爬墙时横向分道不挤中线，同墙在爬 >= 2 人时后续个体自动分流改走备选宽坡", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 11030 })
    local rt = Runtime.new(host.ports, { aiEnabled = true, targetPopulation = 0 })

    rt:on_player_join("obs", "Observer")
    host:set_player_position("obs", 22.0, 0.0, -45.0)

    spawn_high_value_drop(rt, host, -1.5, SpatialTopology.L1_Y, -22.0, "upgrade", "blade_level")
    spawn_high_value_drop(rt, host, 1.5, SpatialTopology.L1_Y, -22.0, "upgrade", "blade_count")
    spawn_high_value_drop(rt, host, 20.0, SpatialTopology.L1_Y, -21.0, "upgrade", "shield")
    spawn_high_value_drop(rt, host, 22.0, SpatialTopology.L1_Y, 0.0, "upgrade", "blade_level")
    rt.arena:spawn_gm_ice(Config.ICE_KIND.RARE, 3.0, SpatialTopology.L1_Y, -21.5, host.ports.clock.rand)

    local bot1 = rt:spawn_bot({ tier = "elite", archetype = "scavenger", x = -0.2, y = 0.0, z = -35.0 })
    local bot2 = rt:spawn_bot({ tier = "elite", archetype = "scavenger", x = 0.2, y = 0.0, z = -35.2 })
    local bot3 = rt:spawn_bot({ tier = "elite", archetype = "scavenger", x = 8.0, y = 0.0, z = -34.0 })

    local c3 = host:get_character(bot3.userId)
    local maxLateralSepOnWall = 0.0
    local bot3UsedClimbGate = false
    local bot3VisitedSideRamp = false
    local b1ReachedL1, b2ReachedL1, b3ReachedL1 = false, false, false

    for _ = 1, 420 do
      step_sim_ticks(host, rt, 1)
      local x1, y1, z1 = host.ports.world.get_player_position(bot1.userId)
      local x2, y2, z2 = host.ports.world.get_player_position(bot2.userId)
      local x3, y3 = host.ports.world.get_player_position(bot3.userId)
      if z1 > -30.5 and z1 < -26.2 and z2 > -30.5 and z2 < -26.2 then
        local sep = math.abs(x1 - x2)
        if sep > maxLateralSepOnWall then
          maxLateralSepOnWall = sep
        end
      end
      if c3.controller.climbEnabled then
        bot3UsedClimbGate = true
      end
      if math.abs(x3) >= 26.0 and y3 > 0.4 and y3 < 3.4 then
        bot3VisitedSideRamp = true
      end
      if math.abs(y1 - SpatialTopology.L1_Y) <= 2e-2 then b1ReachedL1 = true end
      if math.abs(y2 - SpatialTopology.L1_Y) <= 2e-2 then b2ReachedL1 = true end
      if math.abs(y3 - SpatialTopology.L1_Y) <= 2e-2 then b3ReachedL1 = true end
      if b1ReachedL1 and b2ReachedL1 and b3ReachedL1 then
        break
      end
    end

    assert.is_true(maxLateralSepOnWall >= 1.8, "expected lateral lane separation >= 1.8m, got " .. tostring(maxLateralSepOnWall))
    assert.is_true(b1ReachedL1)
    assert.is_true(b2ReachedL1)
    assert.is_false(bot3UsedClimbGate, "3rd bot should divert to ramp instead of queuing on congested climb wall")
    assert.is_true(bot3VisitedSideRamp, "3rd bot should ascend via main side ramp")
    assert.is_true(b3ReachedL1)
  end)

  it("单段 > 1.8s 抬升不足 0.35m 及总耗时 > 4.2s 时立即熔断：关门控、外法线退开 0.6s、拉黑 5.0s 并改道宽坡登台", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 11040 })
    local rt = Runtime.new(host.ports, { aiEnabled = true, targetPopulation = 0 })

    rt:on_player_join("obs", "Observer")
    host:set_player_position("obs", 22.0, 0.0, -45.0)

    for _, bx in ipairs({ -2.0, 0.0, 2.0 }) do
      local blocker = rt.arena:spawn_gm_ice(Config.ICE_KIND.NORMAL, bx, 1.8, -26.2, host.ports.clock.rand)
      blocker.hp = 999999
      blocker.maxHp = 999999
    end
    spawn_high_value_drop(rt, host, 18.0, SpatialTopology.L1_Y, -21.0, "upgrade", "blade_level")
    rt.arena:spawn_gm_ice(Config.ICE_KIND.RARE, 20.0, SpatialTopology.L1_Y, -21.0, host.ports.clock.rand)

    local bot = rt:spawn_bot({ tier = "elite", archetype = "scavenger", x = 0.0, y = 0.0, z = -31.0 })
    wait_bot_protection_end(host, rt, bot.userId, 0.0, 0.0, -31.0)
    local bChar = host:get_character(bot.userId)

    local reachedStepTime = nil
    local meltdownTime = nil
    local minZAfterMeltdown = 0.0
    local reopenedClimbDuringBlacklist = false

    step_sim_ticks(host, rt, 430, function()
      local now = host.ports.clock.now()
      local _, y, z = host.ports.world.get_player_position(bot.userId)
      local gate = bChar.controller.climbEnabled == true
      if reachedStepTime == nil and y >= 1.75 then
        reachedStepTime = now
      end
      if reachedStepTime ~= nil and meltdownTime == nil and (not gate) and y <= 1.85 then
        meltdownTime = now
        minZAfterMeltdown = z
      end
      if meltdownTime ~= nil then
        if z < minZAfterMeltdown then
          minZAfterMeltdown = z
        end
        if (now - meltdownTime) < 4.8 and z < -28.0 and math.abs(host.ports.world.get_player_position(bot.userId)) < 4.0 and gate then
          reopenedClimbDuringBlacklist = true
        end
      end
    end)

    local _, finalY = host.ports.world.get_player_position(bot.userId)
    assert.is_not_nil(reachedStepTime)
    assert.is_not_nil(meltdownTime)
    local segStallDuration = meltdownTime - reachedStepTime
    assert.is_true(segStallDuration >= 1.75 and segStallDuration <= 2.15, "expected ~1.8s segment timeout, got " .. tostring(segStallDuration))
    assert.is_true(minZAfterMeltdown <= -29.8, "expected 0.6s outward normal backoff past outer wall, minZ=" .. tostring(minZAfterMeltdown))
    assert.is_false(reopenedClimbDuringBlacklist)
    assert.is_near(SpatialTopology.L1_Y, finalY, 2e-2)

    local host2 = FakeHost.new({ start_time = 0.0, seed = 11041 })
    local rt2 = Runtime.new(host2.ports, { aiEnabled = true, targetPopulation = 0 })
    rt2:on_player_join("obs", "Observer")
    host2:set_player_position("obs", 22.0, 0.0, -45.0)

    spawn_high_value_drop(rt2, host2, 18.0, SpatialTopology.L1_Y, -21.0, "upgrade", "blade_level")
    rt2.arena:spawn_gm_ice(Config.ICE_KIND.RARE, 20.0, SpatialTopology.L1_Y, -21.0, host2.ports.clock.rand)

    local botTotal = rt2:spawn_bot({ tier = "elite", archetype = "scavenger", x = 0.0, y = 0.0, z = -30.2 })
    local totalChar = host2:get_character(botTotal.userId)
    local engageStart = nil
    local totalMeltTime = nil
    local minZAfterTotalMelt = 0.0
    local lastSlipPush = 0.0

    step_sim_ticks(host2, rt2, 540, function()
      local now = host2.ports.clock.now()
      local x, y, z = host2.ports.world.get_player_position(botTotal.userId)
      local gate = totalChar.controller.climbEnabled == true
      if engageStart == nil and gate then
        engageStart = now
      end
      if engageStart ~= nil and totalMeltTime == nil and y >= 2.2 and (now - lastSlipPush) >= 1.1 and (now - engageStart) < 3.9 then
        lastSlipPush = now
        host2:set_player_position(botTotal.userId, x, 0.0, -29.3)
      end
      if engageStart ~= nil and totalMeltTime == nil and (not gate) and (now - engageStart) >= 4.0 then
        totalMeltTime = now
        minZAfterTotalMelt = z
      end
      if totalMeltTime ~= nil and z < minZAfterTotalMelt then
        minZAfterTotalMelt = z
      end
    end)

    local _, finalY2 = host2.ports.world.get_player_position(botTotal.userId)
    assert.is_not_nil(engageStart)
    assert.is_not_nil(totalMeltTime)
    local totalElapsed = totalMeltTime - engageStart
    assert.is_true(totalElapsed >= 4.18 and totalElapsed <= 4.35, "expected ~4.2s total timeout, got " .. tostring(totalElapsed))
    assert.is_true(minZAfterTotalMelt <= -29.5, "expected 0.6s outward backoff after 4.2s meltdown, minZ=" .. tostring(minZAfterTotalMelt))
    assert.is_false(totalChar.controller.climbEnabled)
    assert.is_near(SpatialTopology.L1_Y, finalY2, 2e-2)
  end)

  it("挂墙爬升期（ClimbSeg1 / ClimbSeg2）严格禁止主动施放传送符（Teleport）", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 11050 })
    local rt = Runtime.new(host.ports, { aiEnabled = true, targetPopulation = 0 })

    rt:on_player_join("prey", "VulnerablePrey")
    host:set_player_position("prey", 0.0, SpatialTopology.L1_Y, -20.0)
    assert.is_true(rt:on_gm_command("prey", { action = "reset_stats" }, true).ok)
    assert.is_true(rt:on_gm_command("prey", { action = "break_all_blades" }, true).ok)

    local bot = rt:spawn_bot({ tier = "elite", archetype = "brawler", x = 0.0, y = 0.0, z = -30.2 })
    wait_bot_protection_end(host, rt, bot.userId, 82.0, 0.0, 82.0)
    feed_bot_drop(rt, host, bot.userId, "held", Config.HELD_ITEM.TELEPORT, nil)
    assert.are.equal(Config.HELD_ITEM.TELEPORT, rt:get_player_snapshot(bot.userId).heldItem)
    -- 等待保护期后重新令 prey 全碎刀，避免 2s 重铸干扰追猎目标优先级
    assert.is_true(rt:on_gm_command("prey", { action = "break_all_blades" }, true).ok)
    host:set_player_position(bot.userId, 0.0, 0.0, -30.2)
    local bChar = host:get_character(bot.userId)

    local sawSeg1WithTeleport = false
    local sawSeg2WithTeleport = false

    for _ = 1, 140 do
      step_sim_ticks(host, rt, 1)
      local _, y, z = host.ports.world.get_player_position(bot.userId)
      local curHeld = rt:get_player_snapshot(bot.userId).heldItem
      if y > 0.3 and y < 1.6 then
        sawSeg1WithTeleport = true
        assert.are.equal(Config.HELD_ITEM.TELEPORT, curHeld, "must not cast Teleport during ClimbSeg1")
      elseif y >= 1.65 and y < 3.35 and z < -25.9 then
        sawSeg2WithTeleport = true
        assert.are.equal(Config.HELD_ITEM.TELEPORT, curHeld, "must not cast Teleport during ClimbSeg2")
      elseif y >= SpatialTopology.L1_Y - 0.05 and not bChar.controller.climbEnabled then
        break
      end
    end

    assert.is_true(sawSeg1WithTeleport)
    assert.is_true(sawSeg2WithTeleport)
  end)

  it("攀爬升降途中同权战斗：|ΔY| > 2.5m 严格隔离，进入 |ΔY| <= 2.5m 实时结算拼刀与砍身，遭震撼弹眩晕立即关门控滑落", function()
    local host = FakeHost.new({ start_time = 10.0, seed = 11060 })
    local rt = Runtime.new(host.ports, { aiEnabled = true, targetPopulation = 0 })

    rt:on_player_join("topDefender", "TopDefender")
    host:set_player_position("topDefender", -1.65, SpatialTopology.L1_Y, -25.6)
    assert.is_true(rt:on_gm_command("topDefender", { action = "reset_stats" }, true).ok)
    local initDefSnap = rt:get_player_snapshot("topDefender")
    local initDefHp = initDefSnap.health
    local initDefBlades = initDefSnap.aliveBladeCount

    spawn_high_value_drop(rt, host, -1.65, SpatialTopology.L1_Y, -22.0, "upgrade", "blade_level")
    local climber = rt:spawn_bot({ tier = "elite", archetype = "brawler", x = -1.65, y = 0.0, z = -30.5 })
    wait_bot_protection_end(host, rt, climber.userId, 82.0, 0.0, 82.0)
    for _ = 1, 2 do
      host:set_player_position(climber.userId, 82.0, 0.0, 82.0)
      feed_bot_drop(rt, host, climber.userId, "upgrade", "blade_level", Config.UPGRADE_TYPE.BLADE_LEVEL)
    end
    for _ = 1, 6 do
      host:set_player_position(climber.userId, 82.0, 0.0, 82.0)
      feed_bot_drop(rt, host, climber.userId, "upgrade", "blade_count", Config.UPGRADE_TYPE.BLADE_COUNT)
    end
    for _ = 1, 8 do
      host:set_player_position(climber.userId, 82.0, 0.0, 82.0)
      feed_bot_drop(rt, host, climber.userId, "upgrade", "blade_speed", Config.UPGRADE_TYPE.BLADE_SPEED)
    end
    for _ = 1, 2 do
      host:set_player_position(climber.userId, 82.0, 0.0, 82.0)
      feed_bot_drop(rt, host, climber.userId, "upgrade", "blade_length", Config.UPGRADE_TYPE.BLADE_LENGTH)
    end
    host:set_player_position(climber.userId, -1.65, 0.0, -30.5)

    local midClimbClashObserved = false
    local midClimbBodyHitObserved = false

    for _ = 1, 95 do
      host:set_player_position("topDefender", -1.65, SpatialTopology.L1_Y, -25.6)
      step_sim_ticks(host, rt, 1)
      local _, cy = host.ports.world.get_player_position(climber.userId)
      local dy = math.abs(SpatialTopology.L1_Y - cy)
      local defSnap = rt:get_player_snapshot("topDefender")
      if dy > Config.MAX_HEIGHT_DIFF + 0.05 then
        assert.are.equal(initDefBlades, defSnap.aliveBladeCount)
        assert.are.equal(initDefHp, defSnap.health)
      elseif cy < SpatialTopology.L1_Y - 0.15 then
        if defSnap.aliveBladeCount < initDefBlades then
          midClimbClashObserved = true
        end
        if defSnap.health < initDefHp then
          midClimbBodyHitObserved = true
        end
      end
    end

    assert.is_true(midClimbClashObserved, "expected blade clash while ascending within |ΔY| <= 2.5m")
    assert.is_true(midClimbBodyHitObserved, "expected body damage while ascending within |ΔY| <= 2.5m")

    local host2 = FakeHost.new({ start_time = 10.0, seed = 11061 })
    local rt2 = Runtime.new(host2.ports, { aiEnabled = true, targetPopulation = 0 })

    spawn_high_value_drop(rt2, host2, 0.0, SpatialTopology.L1_Y, -22.0, "upgrade", "blade_level")
    local botStun = rt2:spawn_bot({ tier = "elite", archetype = "scavenger", x = 0.0, y = 0.0, z = -30.2 })
    wait_bot_protection_end(host2, rt2, botStun.userId, 0.0, 0.0, -30.2)
    rt2:on_player_join("stunner", "Stunner")
    host2:set_player_position("stunner", 3.5, 0.0, -30.0)
    assert.is_true(rt2:on_gm_command("stunner", { action = "give_held_item", itemId = Config.HELD_ITEM.FLASHBANG }, true).ok)
    local stunChar = host2:get_character(botStun.userId)

    local stunnedMidWall = false
    for _ = 1, 120 do
      step_sim_ticks(host2, rt2, 1)
      local _, y = host2.ports.world.get_player_position(botStun.userId)
      if y >= 0.75 and y <= 1.45 and stunChar.controller.climbEnabled then
        local castRes = rt2:on_intent("stunner", { kind = Config.INTENT_KIND.USE_HELD_ITEM })
        assert.is_true(castRes.used)
        assert.is_false(stunChar.controller.climbEnabled, "climb gate must close immediately upon flashbang stun")
        stunnedMidWall = true
        break
      end
    end
    assert.is_true(stunnedMidWall)

    step_sim_ticks(host2, rt2, 20, function()
      assert.is_false(stunChar.controller.climbEnabled)
    end)
    local _, yAfterSlide = host2.ports.world.get_player_position(botStun.userId)
    assert.is_near(SpatialTopology.L0_Y, yAfterSlide, 1e-2)
  end)

  it("冰雪球减速（50% 移速）、护盾无敌、保护态及红名 1.5x 体型（半径 0.9m，含 climb_l2_west）均可正常完成攀爬并入台 >= 1.0m", function()
    local hostSlow = FakeHost.new({ start_time = 10.0, seed = 11070 })
    local rtSlow = Runtime.new(hostSlow.ports, { aiEnabled = true, targetPopulation = 2 })

    rtSlow:on_player_join("slower", "Slower")
    hostSlow:set_player_position("slower", 4.0, 0.0, -31.0)
    assert.is_true(rtSlow:on_gm_command("slower", { action = "reset_stats" }, true).ok)
    assert.is_true(rtSlow:on_gm_command("slower", { action = "give_held_item", itemId = Config.HELD_ITEM.SNOWBALL }, true).ok)

    spawn_high_value_drop(rtSlow, hostSlow, 0.0, SpatialTopology.L1_Y, -21.5, "upgrade", "blade_level")
    rtSlow.arena:spawn_gm_ice(Config.ICE_KIND.RARE, 0.0, SpatialTopology.L1_Y, -21.0, hostSlow.ports.clock.rand)
    local botSlow = rtSlow:spawn_bot({ tier = "elite", archetype = "scavenger", x = 0.0, y = 0.0, z = -31.0 })
    wait_bot_protection_end(hostSlow, rtSlow, botSlow.userId, 0.0, 0.0, -31.0)
    local slowRes = rtSlow:on_intent("slower", { kind = Config.INTENT_KIND.USE_HELD_ITEM })
    assert.is_true(slowRes.used)
    hostSlow:set_player_position("slower", 25.0, 0.0, -35.0)
    local slowChar = hostSlow:get_character(botSlow.userId)
    assert.is_near(Config.BASE_WALK_SPEED * Config.SLOW_SPEED_MULTIPLIER, slowChar.controller.walkSpeed, 1e-5)

    local slowTopInward = -999.0
    for _ = 1, 160 do
      step_sim_ticks(hostSlow, rtSlow, 1)
      local _, y, z = hostSlow.ports.world.get_player_position(botSlow.userId)
      if math.abs(y - SpatialTopology.L1_Y) <= 0.05 then
        local depth = z - (-26.0)
        if depth > slowTopInward then slowTopInward = depth end
        if depth >= 1.0 and not slowChar.controller.climbEnabled then
          break
        end
      end
    end
    local _, syEnd = hostSlow.ports.world.get_player_position(botSlow.userId)
    assert.is_near(SpatialTopology.L1_Y, syEnd, 2e-2)
    assert.is_true(slowTopInward >= 1.0)
    assert.is_false(slowChar.controller.climbEnabled)

    for _, mode in ipairs({ "invulnerable", "protected" }) do
      local h = FakeHost.new({ start_time = 10.0, seed = mode == "invulnerable" and 11071 or 11072 })
      local r = Runtime.new(h.ports, { aiEnabled = true, targetPopulation = 2 })
      r:on_player_join("obs", "Observer")
      h:set_player_position("obs", 20.0, 0.0, -32.0)

      r.arena:spawn_gm_ice(Config.ICE_KIND.RARE, 0.0, SpatialTopology.L1_Y, -21.5, h.ports.clock.rand)
      local b = r:spawn_bot({ tier = "elite", archetype = "farmer", x = 0.0, y = 0.0, z = -31.5 })
      if mode == "invulnerable" then
        feed_bot_drop(r, h, b.userId, "held", Config.HELD_ITEM.INVULNERABLE_SHIELD, nil)
        local shieldRes = r:on_intent(b.userId, { kind = Config.INTENT_KIND.USE_HELD_ITEM })
        assert.is_true(shieldRes and shieldRes.used)
        assert.is_true(r:get_player_snapshot(b.userId).isInvulnerable)
        h:set_player_position(b.userId, 0.0, 0.0, -31.5)
      else
        assert.is_true(r:get_player_snapshot(b.userId).isProtected)
      end
      local c = h:get_character(b.userId)
      local maxDepth = -999.0
      for _ = 1, 140 do
        step_sim_ticks(h, r, 1)
        local _, y, z = h.ports.world.get_player_position(b.userId)
        if math.abs(y - SpatialTopology.L1_Y) <= 0.05 then
          local d = z - (-26.0)
          if d > maxDepth then maxDepth = d end
          if d >= 1.0 and not c.controller.climbEnabled then break end
        end
      end
      local _, fy = h.ports.world.get_player_position(b.userId)
      assert.is_near(SpatialTopology.L1_Y, fy, 2e-2, "failed climb in mode: " .. mode)
      assert.is_true(maxDepth >= 1.0, "failed inward >= 1.0m in mode: " .. mode)
      assert.is_false(c.controller.climbEnabled)
    end

    local hostRed = FakeHost.new({ start_time = 10.0, seed = 11073 })
    local rtRed = Runtime.new(hostRed.ports, { aiEnabled = true, targetPopulation = 2 })
    rtRed:on_player_join("obs", "Observer")
    hostRed:set_player_position("obs", -30.0, 0.0, -10.0)

    spawn_high_value_drop(rtRed, hostRed, -19.0, SpatialTopology.L2_Y, -1.5, "upgrade", "blade_level")
    rtRed.arena:spawn_gm_ice(Config.ICE_KIND.RARE, -19.0, SpatialTopology.L2_Y, -0.5, hostRed.ports.clock.rand)

    local botRed = rtRed:spawn_bot({
      tier = "elite",
      archetype = "scavenger",
      x = -21.5,
      y = SpatialTopology.L1_Y,
      z = -12.5,
    })
    grant_bot_red_name(hostRed, rtRed, botRed.userId, -21.5, SpatialTopology.L1_Y, -12.5)
    local botRedSnap = rtRed:get_player_snapshot(botRed.userId)
    assert.is_true(botRedSnap.isRedName)
    assert.is_near(Config.BODY_RADIUS * Config.RED_NAME_SCALE, botRedSnap.stats.bodyRadius, 1e-6)

    local redChar = hostRed:get_character(botRed.userId)
    local minRedY = 999.0
    local redInward = -999.0
    for _ = 1, 140 do
      step_sim_ticks(hostRed, rtRed, 1)
      local _, ry, rz = hostRed.ports.world.get_player_position(botRed.userId)
      if ry < minRedY then minRedY = ry end
      if math.abs(ry - SpatialTopology.L2_Y) <= 0.05 then
        local d = rz - (-5.0)
        if d > redInward then redInward = d end
        if d >= 1.0 and not redChar.controller.climbEnabled then break end
      end
    end
    local rxEnd, ryEnd, rzEnd = hostRed.ports.world.get_player_position(botRed.userId)
    assert.is_true(minRedY >= SpatialTopology.L1_Y - 0.05, "red-name bot must stay on solid L1_Deck_West")
    assert.is_near(SpatialTopology.L2_Y, ryEnd, 2e-2)
    assert.is_true(redInward >= 1.0)
    assert.is_true(SpatialTopology.is_point_supported(rxEnd, ryEnd, rzEnd, botRedSnap.stats.bodyRadius))
    assert.is_false(redChar.controller.climbEnabled)
  end)

  it("LOD2 (> 130m) 远距个体不发起新攀爬；在途攀爬进入 LOD2 且 16/tick 思考配额满载时仍每帧轻量续推完成登顶收口", function()
    local host = FakeHost.new({ start_time = 10.0, seed = 11080 })
    local rt = Runtime.new(host.ports, { aiEnabled = true, targetPopulation = 2 })

    rt:on_player_join("farPlayer", "FarPlayer")
    host:set_player_position("farPlayer", 85.0, 0.0, -85.0)

    spawn_high_value_drop(rt, host, -50.0, SpatialTopology.L1_Y, 43.5, "upgrade", "blade_level")
    rt.arena:spawn_gm_ice(Config.ICE_KIND.RARE, -50.0, SpatialTopology.L1_Y, 43.0, host.ports.clock.rand)
    local farBot = rt:spawn_bot({
      tier = "elite",
      archetype = "scavenger",
      x = -50.0,
      y = 0.0,
      z = 35.0,
    })
    wait_bot_protection_end(host, rt, farBot.userId, -50.0, 0.0, 35.0)
    local farChar = host:get_character(farBot.userId)

    step_sim_ticks(host, rt, 60, function()
      assert.are.equal(2, rt:get_room_snapshot().ai.bots[farBot.userId].lodLevel)
      assert.is_false(farChar.controller.climbEnabled, "LOD2 bot must never initiate new climb")
    end)
    local _, yWhileLod2 = host.ports.world.get_player_position(farBot.userId)
    assert.is_near(SpatialTopology.L0_Y, yWhileLod2, 1e-2)

    host:set_player_position("farPlayer", -36.0, 0.0, 35.0)
    local reachedSwIsland = false
    for _ = 1, 180 do
      step_sim_ticks(host, rt, 1)
      local _, y, z = host.ports.world.get_player_position(farBot.userId)
      if math.abs(y - SpatialTopology.L1_Y) <= 0.05 and (z - 40.5) >= 1.0 and not farChar.controller.climbEnabled then
        reachedSwIsland = true
        break
      end
    end
    assert.is_true(reachedSwIsland, "once player enters LOD0 range, bot should initiate and complete climb")

    local host2 = FakeHost.new({ start_time = 10.0, seed = 11081 })
    local rt2 = Runtime.new(host2.ports, { aiEnabled = true, targetPopulation = 25 })

    rt2:on_player_join("teleObserver", "TeleObserver")
    host2:set_player_position("teleObserver", 0.0, 0.0, -35.0)

    spawn_high_value_drop(rt2, host2, 0.0, SpatialTopology.L1_Y, -21.5, "upgrade", "blade_level")
    rt2.arena:spawn_gm_ice(Config.ICE_KIND.RARE, 0.0, SpatialTopology.L1_Y, -21.0, host2.ports.clock.rand)

    local inFlightBot = rt2:spawn_bot({
      tier = "elite",
      archetype = "scavenger",
      x = 0.0,
      y = 0.0,
      z = -30.2,
    })
    local inFlightChar = host2:get_character(inFlightBot.userId)

    local enteredMidWall = false
    for _ = 1, 30 do
      step_sim_ticks(host2, rt2, 1)
      local _, y = host2.ports.world.get_player_position(inFlightBot.userId)
      if y >= 0.65 and y <= 1.50 and inFlightChar.controller.climbEnabled then
        enteredMidWall = true
        break
      end
    end
    assert.is_true(enteredMidWall)

    host2:set_player_position("teleObserver", 88.0, 0.0, 88.0)
    for i = 1, 22 do
      rt2:spawn_bot({
        tier = "elite",
        archetype = "farmer",
        x = 68.0 + (i % 6) * 3.0,
        y = 0.0,
        z = 68.0 + math.floor(i / 6) * 3.0,
      })
    end
    step_sim_ticks(host2, rt2, 1)
    assert.are.equal(2, rt2:get_room_snapshot().ai.bots[inFlightBot.userId].lodLevel)

    local origStepTick = rt2.botManager.step_tick
    local lastTickThinks = 0
    rt2.botManager.step_tick = function(mgr, ...)
      lastTickThinks = origStepTick(mgr, ...)
      return lastTickThinks
    end

    local finishedInFlightTopOut = false
    for _ = 1, 110 do
      step_sim_ticks(host2, rt2, 1)
      assert.is_true(lastTickThinks <= 16, "continuation must not exceed 16/tick think budget")
      local _, y, z = host2.ports.world.get_player_position(inFlightBot.userId)
      if math.abs(y - SpatialTopology.L1_Y) <= 0.05 and (z - (-26.0)) >= 1.0 and not inFlightChar.controller.climbEnabled then
        finishedInFlightTopOut = true
        break
      end
    end

    assert.is_true(finishedInFlightTopOut, "in-flight LOD2 climber must smoothly finish topOut and reset climb gate without stalling")
    assert.is_false(inFlightChar.controller.climbEnabled)
  end)

  it("攀爬门控开启前须校验当前朝向对准墙面内法线；远距赴墙走 AiSteering 避障且不触发未上墙误熔断 (#108)", function()
    local ArenaBotBrain = require("server.ai_bots.arena_bot_brain")
    local AiConfig = require("server.ai_bots.ai_config")
    local Rng = require("server.core.api").Rng

    local rng = Rng.new(11091)
    local st = ArenaBotBrain.create_state("__bot_align_climb", "elite", "farmer", rng)
    local portal = SpatialTopology.CLIMB_PORTALS[1]
    st.climbPhase = AiConfig.CLIMB_PHASE.APPROACH
    st.climbSlot = portal.slotIndex
    st.climbPortal = portal
    st.climbGateOpen = false
    st.laneBias = 0.0

    local dummyBot = {
      userId = "__bot_align_climb",
      state = Config.PLAYER_STATE.ALIVE,
      stats = Stats.compute(Stats.copy_stats(nil), Stats.copy_stats(nil), false),
      health = 100,
      blades = { 10, 10 },
      lastMoveX = 1.0,
      lastMoveZ = 0.0,
    }
    local snap = { userId = dummyBot.userId, player = dummyBot, x = 0.0, y = 0.0, z = -29.8, bodyRadius = 0.6 }

    local dMisaligned = ArenaBotBrain.decide(snap, st, nil, 10.0)
    assert.is_false(dMisaligned.climbEnabled, "must keep climb gate closed while facing perpendicular to wall normal")
    assert.is_true(dMisaligned.moveZ > 0.85, "must steer toward wall inward normal (+Z) to align facing")

    local dAligned = ArenaBotBrain.decide(snap, st, nil, 10.0 + Config.FIXED_DT)
    assert.is_true(dAligned.climbEnabled, "must open climb gate once facing aligns with wall inward normal")

    local host = FakeHost.new({ start_time = 0.0, seed = 11092 })
    local rt = Runtime.new(host.ports, { aiEnabled = true, targetPopulation = 0 })
    rt:on_player_join("obs", "Observer")
    host:set_player_position("obs", 20.0, 0.0, -35.0)

    spawn_high_value_drop(rt, host, 0.0, SpatialTopology.L1_Y, -21.5, "upgrade", "blade_level")
    local farClimber = rt:spawn_bot({ tier = "elite", archetype = "scavenger", x = 0.0, y = 0.0, z = -45.5 })
    local roadIce = rt.arena:spawn_gm_ice(Config.ICE_KIND.NORMAL, 0.0, 0.0, -38.5, host.ports.clock.rand)
    roadIce.hp = 999999
    roadIce.maxHp = 999999

    local fcState = rt.botManager.bots[farClimber.userId].aiState
    local maxAbsXDuringFarApproach = 0.0
    local reachedL1 = false
    for _ = 1, 220 do
      step_sim_ticks(host, rt, 1)
      local fx, fy, fz = host.ports.world.get_player_position(farClimber.userId)
      local distToOuter = -29.0 - fz
      if distToOuter > 3.5 and fy < 0.1 then
        assert.are.equal(AiConfig.CLIMB_PHASE.IDLE, fcState.climbPhase, "far approach (> 3.5m) must use AiSteering instead of raw APPROACH takeover")
        if math.abs(fx) > maxAbsXDuringFarApproach then
          maxAbsXDuringFarApproach = math.abs(fx)
        end
      end
      assert.are.equal(0.0, fcState.climbBlacklistUntil[1] or 0.0, "far flat-ground travel must never trigger climb meltdown blacklist")
      if math.abs(fy - SpatialTopology.L1_Y) <= 2e-2 and fz >= -25.0 and not host:get_character(farClimber.userId).controller.climbEnabled then
        reachedL1 = true
        break
      end
    end
    local _, endY = host.ports.world.get_player_position(farClimber.userId)
    assert.is_true(maxAbsXDuringFarApproach >= 1.2, "expected AiSteering to steer around ice obstacle during far approach")
    assert.is_true(reachedL1, "expected farClimber to complete L1 topOut")
    assert.is_near(SpatialTopology.L1_Y, endY, 2e-2)
  end)

  it("FakeHost 复现服务端虚拟单位不跳零抬升约束，且 AI 两段攀爬分别触发原生起跳并刷新移动指令", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 11095 })
    local rt = Runtime.new(host.ports, { aiEnabled = true, targetPopulation = 0 })

    -- 1. 真人玩家仅开启 ClimbEnabled + 贴墙 Move（不跳）可直接爬上段 1
    rt:on_player_join("human_climber", "Human")
    host:set_player_position("human_climber", 0.0, 0.0, -29.3)
    host.ports.world.move_player("human_climber", 0.0, 1.0)
    for _ = 1, 25 do
      host:advance(Config.FIXED_DT)
      host:step_physics(Config.FIXED_DT, rt)
    end
    local _, humanY = host.ports.world.get_player_position("human_climber")
    assert.is_true(humanY >= 1.75, "human player should climb seg1 via wall push alone, got y=" .. tostring(humanY))

    -- 2. 服务端虚拟单位仅开启 ClimbEnabled + 贴墙 Move（不跳）在段 1 与段 2 均零抬升（复现真机 Sim-to-Real 缺陷）
    host.ports.world.create_bot_unit("__bot_nojump_probe", "Probe", 0.0, 0.0, -29.3)
    host.ports.world.configure_character("__bot_nojump_probe")
    assert.is_true(host.ports.world.set_climb_enabled("__bot_nojump_probe", true))
    host.ports.world.move_player("__bot_nojump_probe", 0.0, 1.0)
    for _ = 1, 30 do
      host:advance(Config.FIXED_DT)
      host:step_physics(Config.FIXED_DT, rt)
    end
    local _, probeSeg1Y = host.ports.world.get_player_position("__bot_nojump_probe")
    assert.is_near(0.0, probeSeg1Y, 1e-2, "virtual bot must NOT gain height on seg1 without Jump()")

    host:set_player_position("__bot_nojump_probe", 0.0, 1.8, -26.3)
    host.ports.world.move_player("__bot_nojump_probe", 0.0, 1.0)
    for _ = 1, 30 do
      host:advance(Config.FIXED_DT)
      host:step_physics(Config.FIXED_DT, rt)
    end
    local _, probeSeg2Y = host.ports.world.get_player_position("__bot_nojump_probe")
    assert.is_near(1.8, probeSeg2Y, 1e-2, "virtual bot must NOT gain height on seg2 without Jump()")

    -- 3. 修复后的 AI 蛋仔在段 1 与段 2 均主动发出原生 Jump()，并周期性刷新 move_player 顺利登顶
    host:set_player_position("human_climber", 28.0, 0.0, -35.0)
    spawn_high_value_drop(rt, host, 0.0, SpatialTopology.L1_Y, -21.5, "upgrade", "blade_level")

    local bot = rt:spawn_bot({
      tier = "elite",
      archetype = "scavenger",
      x = 0.0,
      y = 0.0,
      z = -33.0,
    })

    local portal = SpatialTopology.CLIMB_PORTALS[1]
    local seg1Jumps = 0
    local seg2Jumps = 0
    local lastJumpCount = #host:get_jump_calls()
    local bChar = host:get_character(bot.userId)
    local bState = rt.botManager.bots[bot.userId].aiState
    local toppedOut = false

    for _ = 1, 140 do
      step_sim_ticks(host, rt, 1)
      local _, by, bz = host.ports.world.get_player_position(bot.userId)
      local jumps = host:get_jump_calls()
      for j = lastJumpCount + 1, #jumps do
        if jumps[j].userId == bot.userId then
          if by >= (portal.baseY - 0.10) and by < (portal.stepY - 0.35) then
            seg1Jumps = seg1Jumps + 1
          elseif by >= (portal.stepY - 0.35) and by < (portal.topY - 0.35) then
            seg2Jumps = seg2Jumps + 1
          end
        end
      end
      lastJumpCount = #jumps

      if math.abs(by - SpatialTopology.L1_Y) <= 2e-2 and bz >= -25.0 and not bChar.controller.climbEnabled then
        toppedOut = true
        break
      end
    end

    assert.is_true(toppedOut, "AI bot must complete two-segment climb under real virtual-unit jump constraint")
    assert.is_true(seg1Jumps >= 1, "AI bot must trigger native Jump() on seg1 base, got " .. tostring(seg1Jumps))
    assert.is_true(seg2Jumps >= 1, "AI bot must trigger native Jump() on seg2 step, got " .. tostring(seg2Jumps))
    assert.are.equal(0.0, bState.climbBlacklistUntil[1] or 0.0, "clean two-segment climb must incur zero meltdown")
  end)

  it("锁定攀爬起跳距离/冷却阈值与攀爬续推期按 CLIMB_MOVE_REFRESH_TICKS 绕过点积节流刷新 move_player", function()
    local ArenaBotBrain = require("server.ai_bots.arena_bot_brain")
    local AiConfig = require("server.ai_bots.ai_config")
    local Rng = require("server.core.api").Rng

    -- 1. 锁定 CLIMB_JUMP_TRIGGER_DIST (0.95m) 与 CLIMB_JUMP_COOLDOWN_SEC (0.55s)
    local rng = Rng.new(11099)
    local st = ArenaBotBrain.create_state("__bot_jump_contract", "elite", "farmer", rng)
    local portal = SpatialTopology.CLIMB_PORTALS[1] -- outerCoord=-29.0, normalZ=+1
    st.climbPhase = AiConfig.CLIMB_PHASE.APPROACH
    st.climbSlot = portal.slotIndex
    st.climbPortal = portal
    st.climbGateOpen = true
    st.climbEngageStartTime = 10.0
    st.climbSegEnterTime = 10.0
    st.climbSegBaseY = 0.0
    st.laneBias = 0.0

    local botStub = {
      userId = "__bot_jump_contract",
      state = Config.PLAYER_STATE.ALIVE,
      stats = Stats.compute(Stats.copy_stats(nil), Stats.copy_stats(nil), false),
      health = 100,
      blades = { 10, 10 },
      lastMoveX = 0.0,
      lastMoveZ = 1.0,
    }
    -- 距外墙 1.00m (> 0.95m)：不触发起跳（同时锁住上界变异 0.95 -> 1.05）
    local dFar = ArenaBotBrain.decide({ userId = botStub.userId, player = botStub, x = 0.0, y = 0.0, z = -30.00, bodyRadius = 0.6 }, st, nil, 10.0)
    assert.is_false(dFar.wantJump, "must not trigger climb jump beyond CLIMB_JUMP_TRIGGER_DIST")

    -- 距外墙 0.90m (<= 0.95m)：立即触发起跳（锁住下界变异 0.95 -> 0.50）
    local dNear = ArenaBotBrain.decide({ userId = botStub.userId, player = botStub, x = 0.0, y = 0.0, z = -29.90, bodyRadius = 0.6 }, st, nil, 10.10)
    assert.is_true(dNear.wantJump, "must trigger climb jump within CLIMB_JUMP_TRIGGER_DIST")

    -- +0.20s (< 0.55s) 冷却期内禁止连跳
    local dCooldown = ArenaBotBrain.decide({ userId = botStub.userId, player = botStub, x = 0.0, y = 0.0, z = -29.85, bodyRadius = 0.6 }, st, nil, 10.30)
    assert.is_false(dCooldown.wantJump, "must respect CLIMB_JUMP_COOLDOWN_SEC")

    -- +0.60s (>= 0.55s) 冷却就绪后允许再次起跳
    local dReady = ArenaBotBrain.decide({ userId = botStub.userId, player = botStub, x = 0.0, y = 0.0, z = -29.85, bodyRadius = 0.6 }, st, nil, 10.70)
    assert.is_true(dReady.wantJump, "must allow climb jump once CLIMB_JUMP_COOLDOWN_SEC elapsed")

    -- 2. 锁定攀爬续推期在完全同向 (dot=1.0)、无门控变化、无跳跃时每 CLIMB_MOVE_REFRESH_TICKS 刷新 move_player
    local host = FakeHost.new({ start_time = 0.0, seed = 11100 })
    local rt = Runtime.new(host.ports, { aiEnabled = true, targetPopulation = 0 })
    local bot = rt:spawn_bot({ tier = "elite", archetype = "scavenger", x = 0.0, y = 0.0, z = -30.0 })
    local entry = rt.botManager.bots[bot.userId]
    entry.aiState.climbPhase = AiConfig.CLIMB_PHASE.CLIMB_SEG1
    entry.aiState.climbPortal = portal
    entry.lastClimbEnabled = true
    entry.lastMoving = true
    entry.lastDirX = 0.0
    entry.lastDirZ = 1.0
    entry.climbMoveRefreshCount = 0

    local movesBefore = #host:get_move_calls()
    local sameDirDecision = { moveX = 0.0, moveZ = 1.0, climbEnabled = true, wantJump = false, wantRoll = false }
    local refreshTicks = {}
    for i = 1, 12 do
      local prev = #host:get_move_calls()
      rt.botManager:_apply_decision(bot.userId, bot, { x = 0.0, y = 0.0, z = -30.0 }, entry, sameDirDecision, i * Config.FIXED_DT, nil)
      if #host:get_move_calls() > prev then
        refreshTicks[#refreshTicks + 1] = i
      end
    end
    assert.are.same({ 4, 8, 12 }, refreshTicks, "must refresh move_player on ticks 4, 8, 12 during same-dir climb continuation")
    assert.are.equal(3, #host:get_move_calls() - movesBefore)
  end)
end)
