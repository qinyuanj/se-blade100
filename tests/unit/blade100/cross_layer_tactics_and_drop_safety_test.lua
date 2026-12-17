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

local UPGRADE_INFO = {
  lv = { id = "blade_level", type = Config.UPGRADE_TYPE.BLADE_LEVEL },
  cnt = { id = "blade_count", type = Config.UPGRADE_TYPE.BLADE_COUNT },
  spd = { id = "blade_speed", type = Config.UPGRADE_TYPE.BLADE_SPEED },
  len = { id = "blade_length", type = Config.UPGRADE_TYPE.BLADE_LENGTH },
  move = { id = "walk_speed", type = Config.UPGRADE_TYPE.WALK_SPEED },
  hp = { id = "max_health", type = Config.UPGRADE_TYPE.MAX_HEALTH },
}

local function spawn_drop_3d(rt, host, x, y, z, rewardKind, rewardId, rewardType)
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

local function wait_bots_protection_end(host, rt, botSpecs)
  local guard = 0
  while guard < 180 do
    local anyProt = false
    for i = 1, #botSpecs do
      local snap = rt:get_player_snapshot(botSpecs[i].uid)
      if snap and snap.isProtected then
        anyProt = true
        break
      end
    end
    if not anyProt then
      break
    end
    guard = guard + 1
    for i = 1, #botSpecs do
      host:set_player_position(botSpecs[i].uid, 80.0 + (i - 1) * 6.0, 0.0, 82.0)
    end
    host:advance(Config.FIXED_DT)
    rt:on_step(Config.FIXED_DT)
  end
  for i = 1, #botSpecs do
    local s = botSpecs[i]
    host:set_player_position(s.uid, s.x, s.y, s.z)
  end
end

local function feed_bot_upgrades(rt, host, botUid, counts, restoreX, restoreY, restoreZ)
  local order = { "lv", "cnt", "spd", "len", "move", "hp" }
  for _, statKey in ipairs(order) do
    local n = counts[statKey] or 0
    local info = UPGRADE_INFO[statKey]
    for _ = 1, n do
      host:set_player_position(botUid, 82.0, 0.0, 82.0)
      rt.arena:spawn_drop({
        source = "ice",
        rewardKind = "upgrade",
        rewardId = info.id,
        rewardType = info.type,
        originX = 82.0,
        originZ = 82.0,
        x = 82.0,
        y = 0.0,
        z = 82.0,
        pickupLockSec = 0.0,
        ttlSec = 30.0,
      }, host.ports.clock.now())
      host:advance(Config.FIXED_DT)
      rt:on_step(Config.FIXED_DT)
    end
  end
  if restoreX ~= nil then
    host:set_player_position(botUid, restoreX, restoreY or 0.0, restoreZ)
  end
end

-- 通过标准无敌盾 PvP 助手在隔离区将 bot 先全碎刀再精准压至残血（不触碰 Runtime 内部表，不干扰其他玩家位置）
local function shatter_and_damage_bot(host, rt, botUid, maxTargetHp, restoreX, restoreY, restoreZ)
  local ax, ay, az = 82.0, 0.0, 82.0
  wait_bots_protection_end(host, rt, { { uid = botUid, x = ax, y = ay, z = az } })

  -- 第 1 步：在纯拼刀距离（严格大于 rOut + bodyRadius 绝不伤身）拼碎 bot 全部刀
  local helperId = "shatter_helper"
  rt:on_player_join(helperId, helperId)
  assert.is_true(rt:on_gm_command(helperId, { action = "reset_stats" }, true).ok)
  assert.is_true(rt:on_gm_command(helperId, { action = "upgrade_stat", stat = "lv" }, true).ok)
  for _ = 1, 6 do
    assert.is_true(rt:on_gm_command(helperId, { action = "upgrade_stat", stat = "cnt" }, true).ok)
  end
  for _ = 1, 8 do
    assert.is_true(rt:on_gm_command(helperId, { action = "upgrade_stat", stat = "spd" }, true).ok)
  end
  assert.is_true(rt:on_gm_command(helperId, { action = "apply_shield" }, true).ok)

  local botSnap0 = rt:get_player_snapshot(botUid)
  local hSnap0 = rt:get_player_snapshot(helperId)
  local botOut = botSnap0.stats.bodyRadius + botSnap0.stats.bladeLength
  local helperOut = hSnap0.stats.bodyRadius + hSnap0.stats.bladeLength
  local clashDist = math.max(helperOut + botSnap0.stats.bodyRadius, botOut + hSnap0.stats.bodyRadius) + 0.15

  local guard = 0
  while guard < 90 do
    local snap = rt:get_player_snapshot(botUid)
    assert.is_not_nil(snap)
    assert.are.equal(Config.PLAYER_STATE.ALIVE, snap.state)
    if snap.aliveBladeCount == 0 then
      break
    end
    guard = guard + 1
    host:set_player_position(botUid, ax, ay, az)
    host:set_player_position(helperId, ax + clashDist, ay, az)
    host:advance(Config.FIXED_DT)
    rt:on_step(Config.FIXED_DT)
  end
  assert.are.equal(0, rt:get_player_snapshot(botUid).aliveBladeCount, "failed to shatter bot blades")

  -- 第 2 步：在 2s 重铸窗口内用 200 攻（每次恰好扣 200，500 -> 300 -> 100）两刀压血至残血
  assert.is_true(rt:on_gm_command(helperId, { action = "reset_stats" }, true).ok)
  for _ = 1, 19 do
    assert.is_true(rt:on_gm_command(helperId, { action = "upgrade_stat", stat = "lv" }, true).ok)
  end
  for _ = 1, 4 do
    assert.is_true(rt:on_gm_command(helperId, { action = "upgrade_stat", stat = "spd" }, true).ok)
  end
  assert.is_true(rt:on_gm_command(helperId, { action = "apply_shield" }, true).ok)

  local hitGuard = 0
  while hitGuard < 45 do
    local snap = rt:get_player_snapshot(botUid)
    assert.is_not_nil(snap)
    assert.are.equal(Config.PLAYER_STATE.ALIVE, snap.state)
    if snap.health <= maxTargetHp then
      break
    end
    hitGuard = hitGuard + 1
    host:set_player_position(botUid, ax, ay, az)
    host:set_player_position(helperId, ax + 2.0, ay, az)
    host:advance(Config.FIXED_DT)
    rt:on_step(Config.FIXED_DT)
  end
  rt:on_player_leave(helperId)
  local finalSnap = rt:get_player_snapshot(botUid)
  assert.is_true(
    finalSnap.aliveBladeCount == 0 and finalSnap.health <= maxTargetHp and finalSnap.health > 0,
    string.format("failed to shatter/damage bot: blades=%s health=%s", tostring(finalSnap.aliveBladeCount), tostring(finalSnap.health))
  )
  host:set_player_position(botUid, restoreX, restoreY, restoreZ)
end

local function slow_bot_with_snowball(host, rt, botUid, restoreX, restoreY, restoreZ)
  -- 停放于观察者 (35,0,-35) 的 LOD0 有效视野内且远离刀阵（20m），避免降级为 LOD1 漏扫掉落物
  local ax, ay, az = 55.0, 0.0, -35.0
  local guard = 0
  while guard < 180 do
    local snap = rt:get_player_snapshot(botUid)
    if not snap or not snap.isProtected then
      break
    end
    guard = guard + 1
    host:set_player_position(botUid, ax, ay, az)
    host:advance(Config.FIXED_DT)
    rt:on_step(Config.FIXED_DT)
  end
  local casterId = "snow_caster"
  rt:on_player_join(casterId, casterId)
  assert.is_true(rt:on_gm_command(casterId, { action = "reset_stats" }, true).ok)
  assert.is_true(rt:on_gm_command(casterId, { action = "give_held_item", itemId = Config.HELD_ITEM.SNOWBALL }, true).ok)
  host:set_player_position(botUid, ax, ay, az)
  host:set_player_position(casterId, ax + 4.0, ay, az)
  local res = rt:on_intent(casterId, { kind = Config.INTENT_KIND.USE_HELD_ITEM })
  assert.is_true(res and res.used)
  rt:on_player_leave(casterId)
  assert.is_true(rt:get_player_snapshot(botUid).isSlowed)
  host:set_player_position(botUid, restoreX, restoreY, restoreZ)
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

    shatter_and_damage_bot(host, rt, highBot.userId, 110, 8.0, SpatialTopology.L1_Y, -22.5)
    host:set_player_position("red_below", -3.0, SpatialTopology.L1_Y, -22.0)
    make_red_juggernaut(rt, "red_below")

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
    shatter_and_damage_bot(host2, rt2, groundBot.userId, 110, 0.0, 0.0, -34.0)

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
    local reachedL2Ice = false
    -- 王座 L2 同步存在自动补刷稀有冰块；稀有冰按 1.50m 受击半径外扩环绕身位后，预留连破两块王座冰的步进预算
    step_sim_ticks(hostThrone, rtThrone, 360, function()
      local _, y, _ = hostThrone.ports.world.get_player_position(climber.userId)
      if y >= 7.05 and (throneIce.hp or throneIce.maxHp) < throneIce.maxHp then
        reachedL2Ice = true
      end
    end)
    assert.is_true(reachedL2Ice, "expected elite farmer to climb L0 -> L1 -> L2 and damage throne rare ice")

    local hostHunt = FakeHost.new({ start_time = 0.0, seed = 11105 })
    local rtHunt = Runtime.new(hostHunt.ports, { aiEnabled = true, targetPopulation = 0 })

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
    wait_bots_protection_end(hostHunt, rtHunt, { { uid = hunter.userId, x = 82.0, y = 0.0, z = 82.0 } })
    feed_bot_upgrades(rtHunt, hostHunt, hunter.userId, { lv = 3, cnt = 2 }, 2.0, 0.0, -31.0)
    -- 观察者在追猎开始前入场，处于出生保护期不干扰同层追猎目标选择
    setup_observer(rtHunt, hostHunt, 32.0, 0.0, -28.0)
    hostHunt:set_player_position("king_l2", 0.0, SpatialTopology.L2_Y, -7.5)

    local hunterReachedThrone = false
    step_sim_ticks(hostHunt, rtHunt, 420, function()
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
    wait_bots_protection_end(hostDropKill, rtDropKill, { { uid = brawler.userId, x = 82.0, y = 0.0, z = 82.0 } })
    feed_bot_upgrades(rtDropKill, hostDropKill, brawler.userId, { lv = 3, cnt = 2 }, -14.0, SpatialTopology.L1_Y, -21.5)
    assert.is_true(rtDropKill:on_gm_command("prey_l0", { action = "break_all_blades" }, true).ok)
    hostDropKill:set_player_position("prey_l0", -14.0, 0.0, -29.5)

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

    local fastBot = rtSpeed:spawn_bot({
      tier = "standard",
      archetype = "scavenger",
      x = 29.0,
      y = 0.0,
      z = -26.0,
    })
    feed_bot_upgrades(rtSpeed, hostSpeed, fastBot.userId, { move = 5 }, 29.0, 0.0, -26.0)
    spawn_drop_3d(rtSpeed, hostSpeed, 14.0, SpatialTopology.L1_Y, -22.0, "upgrade", "blade_level")

    local fastMove = nil
    for _ = 1, 36 do
      hostSpeed:set_player_position(fastBot.userId, 29.0, 0.0, -26.0)
      step_sim_ticks(hostSpeed, rtSpeed, 1)
      local mv = hostSpeed:get_move_intent(fastBot.userId)
      if mv and mv.x > 0.25 and mv.z > 0.5 then
        fastMove = mv
        break
      end
    end
    fastMove = fastMove or hostSpeed:get_move_intent(fastBot.userId)
    assert.is_not_nil(fastMove)
    assert.is_true(fastMove.x > 0.25 and fastMove.z > 0.5, "expected fast bot to head toward east ramp (+X,+Z), got x=" .. tostring(fastMove.x) .. " z=" .. tostring(fastMove.z))

    local hostSlow = FakeHost.new({ start_time = 0.0, seed = 11107 })
    local rtSlow = Runtime.new(hostSlow.ports, { aiEnabled = true, targetPopulation = 0 })
    setup_observer(rtSlow, hostSlow, 35.0, 0.0, -35.0)

    local slowBot = rtSlow:spawn_bot({
      tier = "standard",
      archetype = "scavenger",
      x = 29.0,
      y = 0.0,
      z = -26.0,
    })
    slow_bot_with_snowball(hostSlow, rtSlow, slowBot.userId, 29.0, 0.0, -26.0)
    spawn_drop_3d(rtSlow, hostSlow, 14.0, SpatialTopology.L1_Y, -22.0, "upgrade", "blade_level")

    local slowMove = nil
    for _ = 1, 36 do
      hostSlow:set_player_position(slowBot.userId, 29.0, 0.0, -26.0)
      step_sim_ticks(hostSlow, rtSlow, 1)
      local mv = hostSlow:get_move_intent(slowBot.userId)
      if mv and mv.x < -0.5 then
        slowMove = mv
        break
      end
    end
    slowMove = slowMove or hostSlow:get_move_intent(slowBot.userId)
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
    feed_bot_upgrades(rtEdgeIce, hostEdgeIce, throneFarmer.userId, { len = 2 }, -3.2, SpatialTopology.L2_Y, -3.2)

    local gapFarmer = rtEdgeIce:spawn_bot({
      tier = "standard",
      archetype = "farmer",
      x = -14.0,
      y = SpatialTopology.L1_Y,
      z = -21.5,
    })
    feed_bot_upgrades(rtEdgeIce, hostEdgeIce, gapFarmer.userId, { len = 2 }, -14.0, SpatialTopology.L1_Y, -21.5)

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
    wait_bots_protection_end(hostBridge, rtBridge, {
      { uid = duelistA.userId, x = 80.0, y = 0.0, z = 82.0 },
      { uid = duelistB.userId, x = 86.0, y = 0.0, z = 82.0 },
    })
    feed_bot_upgrades(rtBridge, hostBridge, duelistA.userId, { lv = 4, hp = 12, len = 2, cnt = 5 }, -62.5, SpatialTopology.L1_Y, -51.4)
    feed_bot_upgrades(rtBridge, hostBridge, duelistB.userId, { lv = 3, hp = 12, len = 2, cnt = 4 }, -62.5, SpatialTopology.L1_Y, -56.2)
    hostBridge:set_player_position(duelistA.userId, -62.5, SpatialTopology.L1_Y, -51.4)
    hostBridge:set_player_position(duelistB.userId, -62.5, SpatialTopology.L1_Y, -56.2)

    local snapA0 = rtBridge:get_player_snapshot(duelistA.userId)
    local snapB0 = rtBridge:get_player_snapshot(duelistB.userId)
    local initialTotalDur = (snapA0.blades[1] or 0) + (snapB0.blades[1] or 0)
    local clashObserved = false
    step_sim_ticks(hostBridge, rtBridge, 135, function()
      local xa, ya, _ = hostBridge.ports.world.get_player_position(duelistA.userId)
      local xb, yb, _ = hostBridge.ports.world.get_player_position(duelistB.userId)
      local curA = rtBridge:get_player_snapshot(duelistA.userId)
      local curB = rtBridge:get_player_snapshot(duelistB.userId)
      if curA and curA.state ~= Config.PLAYER_STATE.DEAD and xa <= -40.2 then
        assert.is_true(ya >= 3.45, "duelistA fell off NW unguarded bridge during blade clash: y=" .. tostring(ya))
      end
      if curB and curB.state ~= Config.PLAYER_STATE.DEAD and xb <= -40.2 then
        assert.is_true(yb >= 3.45, "duelistB fell off NW unguarded bridge during blade clash: y=" .. tostring(yb))
      end
      local curDur = (curA and curA.blades[1] or 0) + (curB and curB.blades[1] or 0)
      if curDur < initialTotalDur or (curB and curB.health < snapB0.maxHealth) or (curA and curA.health < snapA0.maxHealth) then
        clashObserved = true
      end
    end)
    assert.is_true(clashObserved, "expected real blade clash on bridge")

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
    shatter_and_damage_bot(host, rt, runner.userId, 110, 0.0, SpatialTopology.L1_Y, -11.4)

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
