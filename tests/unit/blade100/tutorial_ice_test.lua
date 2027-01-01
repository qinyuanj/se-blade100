local Kernel = require("common.kernel.api")
local Config = Kernel.Config
local SpatialTopology = Kernel.SpatialTopology
local FakeHost = require("tests.support.fake_host")
local Runtime = require("server.app.api").Runtime
local CombatTestHelpers = require("tests.support.combat_test_helpers")
local ClientInit = require("client.app.api").Bootstrap
local RelayoutEnv = require("tests.support.relayout_test_env")

local DT = Config.FIXED_DT

local function find_last_ui_message(host, userId, kind)
  local messages = host:get_ui_messages()
  for i = #messages, 1, -1 do
    local msg = messages[i]
    if (msg.target == userId or msg.userId == userId)
      and type(msg.payload) == "table"
      and msg.payload.kind == kind
    then
      return msg.payload
    end
  end
  return nil
end

local function find_ui_events(host, userId, kind, eventName)
  local found = {}
  for _, msg in ipairs(host:get_ui_messages()) do
    if (msg.target == userId or msg.userId == userId)
      and type(msg.payload) == "table"
      and msg.payload.kind == kind
      and (eventName == nil or msg.payload.event == eventName)
    then
      found[#found + 1] = msg.payload
    end
  end
  return found
end

local function find_tutorial_ice(rt, ownerUserId)
  local iceView = rt.arena:get_ice_view()
  for _, ice in pairs(iceView) do
    if ice.tutorialOwnerId == ownerUserId then
      return ice
    end
  end
  return nil
end

local function find_tutorial_drop(rt, ownerUserId)
  local dropView = rt.arena:get_drop_view()
  for _, drop in pairs(dropView) do
    if drop.tutorialOwnerId == ownerUserId then
      return drop
    end
  end
  return nil
end

local function complete_move_step(host, rt, userId, awayFromX, awayFromZ)
  local px, _, pz = host.ports.world.get_player_position(userId)
  local dx, dz = px - (awayFromX or px), pz - (awayFromZ or pz)
  local len = math.sqrt(dx * dx + dz * dz)
  if len <= 1e-6 then
    dx, dz, len = 1.0, 0.0, 1.0
  end
  host.ports.world.move_player(userId, dx / len, dz / len)
  host:tick_frames(rt, 1, DT)
  host:step_physics(DT, rt)
  host:tick_frames(rt, 1, DT)
end

local function find_fx_events(host, eventType)
  local found = {}
  for _, batch in ipairs(host:get_fx_batches()) do
    for _, ev in ipairs(batch) do
      if ev.type == eventType then
        found[#found + 1] = ev
      end
    end
  end
  return found
end

local function break_tutorial_ice(host, rt, userId)
  local ice = find_tutorial_ice(rt, userId)
  assert.is_not_nil(ice, "缺少专属教学冰块")
  local snap = rt:get_player_snapshot(userId)
  if snap.tutorial.step == "move" then
    complete_move_step(host, rt, userId, ice.x, ice.z)
  end
  local broken = false
  for _ = 1, 90 do
    host:set_player_position(userId, ice.x - 2.2, ice.y, ice.z)
    host:tick_frames(rt, 1, DT)
    if rt.arena:get_ice_view()[ice.id] == nil then
      broken = true
      break
    end
  end
  assert.is_true(broken, "归属玩家应能击碎教学冰块")
  local drop = find_tutorial_drop(rt, userId)
  assert.is_not_nil(drop, "击碎教学冰块应生成必掉强化")
  return drop
end

local function pick_tutorial_drop(host, rt, userId, drop)
  assert.is_not_nil(drop)
  for _ = 1, 30 do
    host:set_player_position(userId, drop.x, drop.y, drop.z)
    host:tick_frames(rt, 1, DT)
    if rt.arena:get_drop_view()[drop.id] == nil then
      break
    end
  end
  assert.is_nil(rt.arena:get_drop_view()[drop.id], "归属玩家应能拾取专属掉落")
end

local function spawn_nearby_upgrade(host, rt, userId, rewardId, rewardType)
  local px, py, pz = host.ports.world.get_player_position(userId)
  local drop = rt.arena:spawn_drop({
    source = "ice",
    rewardKind = "upgrade",
    rewardId = rewardId,
    rewardType = rewardType,
    originX = px,
    originZ = pz,
    x = px,
    y = py,
    z = pz,
    pickupLockSec = 0.0,
    ttlSec = 30.0,
  }, host.ports.clock.now())
  assert.is_not_nil(drop)
  return drop
end

describe("blade100 新手教学专属冰块与一次性刀数强化 (#241 tutorial_ice)", function()
  after_each(function()
    pcall(ClientInit.Destroy)
  end)

  it("新玩家进房在附近可达位置生成专属教学冰块，并在教学进度中携带目标信息", function()
    local host = FakeHost.new({ start_time = 10.0, seed = 24101 })
    local rt = Runtime.new(host.ports)
    assert.is_true(rt:on_player_join("p1", "Newbie"))

    local px, py, pz = host.ports.world.get_player_position("p1")
    local ice = find_tutorial_ice(rt, "p1")
    assert.is_not_nil(ice, "新玩家进房应生成专属教学冰块")
    assert.are.equal("upgrade", ice.rewardKind)
    assert.are.equal("blade_count", ice.rewardId)
    assert.are.equal(Config.UPGRADE_TYPE.BLADE_COUNT, ice.rewardType)

    local dx, dz = ice.x - px, ice.z - pz
    local dist = math.sqrt(dx * dx + dz * dz)
    assert.is_true(dist >= 3.8 and dist <= 6.5, "教学冰块应在玩家附近可达范围，实际距离 " .. tostring(dist))
    assert.is_true(math.abs(ice.y - py) <= Config.MAX_HEIGHT_DIFF, "教学冰块不得与玩家存在高台落差")
    assert.are.equal(
      SpatialTopology.resolve_platform_id(px, py, pz),
      SpatialTopology.resolve_platform_id(ice.x, ice.y, ice.z),
      "教学冰块应与玩家处于同一可达平台"
    )
    local blocked = SpatialTopology.is_point_blocked(ice.x, ice.y, ice.z, 0.5)
    assert.is_false(blocked, "教学冰块不得被地形遮挡")

    local progress = find_last_ui_message(host, "p1", "tutorial_progress")
    assert.is_table(progress)
    assert.is_table(progress.target)
    assert.are.equal("ice", progress.target.kind)
    assert.are.equal(ice.id, progress.target.id)
    assert.are.equal("p1", progress.target.ownerUserId)
    assert.are.equal("blade_count", progress.target.rewardId)
    assert.is_true(progress.guaranteeActive == true)

    local snap = rt:get_player_snapshot("p1")
    assert.is_table(snap.tutorial.target)
    assert.are.equal(ice.id, snap.tutorial.target.id)
  end)

  it("仅归属本人可击碎教学冰块并拾取必掉刀数强化，旁人无法破冰抢拾，一次拾取完成两步并推进交战", function()
    local host = FakeHost.new({ start_time = 20.0, seed = 24102 })
    local rt = Runtime.new(host.ports, { aiEnabled = false, targetPopulation = 0, maxBots = 0 })
    assert.is_true(rt:on_player_join("p1", "Newbie"))
    assert.is_true(rt:on_player_join("p2", "Other"))
    assert.is_true(rt:on_intent("p2", { kind = Config.INTENT_KIND.SKIP_TUTORIAL }).ok)

    local ice = find_tutorial_ice(rt, "p1")
    assert.is_not_nil(ice)
    local hpFull = ice.hp
    complete_move_step(host, rt, "p1", ice.x, ice.z)
    assert.are.equal("break_ice", rt:get_player_snapshot("p1").tutorial.step)

    host:set_player_position("p2", ice.x + 2.2, ice.y, ice.z)
    host:set_player_position("p1", ice.x + 12.0, ice.y, ice.z + 12.0)
    for _ = 1, 60 do
      host:set_player_position("p2", ice.x + 2.2, ice.y, ice.z)
      host:set_player_position("p1", ice.x + 12.0, ice.y, ice.z + 12.0)
      host:tick_frames(rt, 1, DT)
    end
    local stillIce = rt.arena:get_ice_view()[ice.id]
    assert.is_not_nil(stillIce, "非归属玩家不得击碎教学冰块")
    assert.are.equal(hpFull, stillIce.hp, "非归属玩家攻击不得消耗教学冰块耐久")
    assert.are.equal("break_ice", rt:get_player_snapshot("p1").tutorial.step)

    local broken = false
    for _ = 1, 90 do
      host:set_player_position("p1", ice.x - 2.2, ice.y, ice.z)
      host:set_player_position("p2", ice.x + 2.2, ice.y, ice.z)
      host:tick_frames(rt, 1, DT)
      if rt.arena:get_ice_view()[ice.id] == nil then
        broken = true
        break
      end
    end
    assert.is_true(broken, "归属玩家应能击碎专属教学冰块")
    local afterBreak = rt:get_player_snapshot("p1")
    assert.are.equal("pickup", afterBreak.tutorial.step)
    local drop = find_tutorial_drop(rt, "p1")
    assert.is_not_nil(drop, "击碎教学冰块必掉一件专属刀数上限强化")
    assert.are.equal("upgrade", drop.rewardKind)
    assert.are.equal("blade_count", drop.rewardId)
    assert.are.equal(Config.UPGRADE_TYPE.BLADE_COUNT, drop.rewardType)
    local progressAfterBreak = find_last_ui_message(host, "p1", "tutorial_progress")
    assert.are.equal("drop", progressAfterBreak.target.kind)
    assert.are.equal(drop.id, progressAfterBreak.target.id)

    host:set_player_position("p2", drop.x, drop.y, drop.z)
    host:set_player_position("p1", drop.x - 8.0, drop.y, drop.z)
    for _ = 1, 30 do
      host:set_player_position("p2", drop.x, drop.y, drop.z)
      host:set_player_position("p1", drop.x - 8.0, drop.y, drop.z)
      host:tick_frames(rt, 1, DT)
    end
    assert.is_not_nil(rt.arena:get_drop_view()[drop.id], "非归属玩家不得拾取专属掉落")
    local p2Snap = rt:get_player_snapshot("p2")
    assert.are.equal(2, p2Snap.bladeCount)
    assert.are.equal("pickup", rt:get_player_snapshot("p1").tutorial.step)

    host:set_player_position("p2", drop.x + 8.0, drop.y, drop.z)
    host:set_player_position("p1", drop.x, drop.y, drop.z)
    for _ = 1, 20 do
      host:set_player_position("p2", drop.x + 8.0, drop.y, drop.z)
      host:set_player_position("p1", drop.x, drop.y, drop.z)
      host:tick_frames(rt, 1, DT)
    end
    assert.is_nil(rt.arena:get_drop_view()[drop.id], "归属玩家应能拾取专属掉落")
    local picked = rt:get_player_snapshot("p1")
    assert.are.equal("combat", picked.tutorial.step, "一次拾取应同时完成拾取与刀数上限两步并进入交战")
    assert.are.equal(3, picked.bladeCount, "2/2 领取专属刀数强化后应为 3/3")
    assert.are.equal(3, picked.aliveBladeCount)
    assert.is_true(picked.tutorial.rewardClaimed)
    assert.is_true(picked.tutorial.guaranteeEnded)
    assert.is_nil(picked.tutorial.target, "领取后不得残留教学目标")

    local pickupEvents = find_fx_events(host, "loot_drop_pickup")
    local p1Pickup = nil
    for _, ev in ipairs(pickupEvents) do
      if ev.userId == "p1" then
        p1Pickup = ev
      end
    end
    assert.is_not_nil(p1Pickup)
    assert.are.equal("new_blade", p1Pickup.bladeChange, "2/2 -> 3/3 必须上报新刀类型")
    assert.are.equal(2, p1Pickup.bladeCountBefore)
    assert.are.equal(3, p1Pickup.bladeCountAfter)
    assert.is_true(p1Pickup.tutorialReward == true)

    local completed = find_ui_events(host, "p1", "tutorial_progress", "step_completed")
    local finalEvent = completed[#completed]
    assert.is_not_nil(finalEvent)
    assert.are.equal("blade_count", finalEvent.completedStep)
    assert.are.equal("combat", finalEvent.nextStep)
    assert.are.equal("combat", finalEvent.step)
    assert.is_true(type(finalEvent.feedback) == "string" and #finalEvent.feedback > 0)
    assert.is_nil(finalEvent.target)
  end)

  it("破冰后换房续接必掉强化，领取后换房与重连不重复发放且一次性保障保持已结束", function()
    local host = FakeHost.new({ start_time = 30.0, seed = 24103 })
    local rt = Runtime.new(host.ports)
    assert.is_true(rt:on_player_join("p1", "Newbie"))
    local firstDrop = break_tutorial_ice(host, rt, "p1")
    assert.is_not_nil(firstDrop)
    assert.are.equal("pickup", rt:get_player_snapshot("p1").tutorial.step)

    rt:on_player_leave("p1")
    assert.is_nil(find_tutorial_ice(rt, "p1"))
    assert.is_nil(find_tutorial_drop(rt, "p1"))
    local saved = host:get_perm_save_calls()
    local savedTutorial = saved[#saved].data.tutorial
    assert.are.equal("pickup", savedTutorial.step)
    assert.is_false(savedTutorial.rewardClaimed)
    assert.is_false(savedTutorial.guaranteeEnded)

    local rt2 = Runtime.new(host.ports)
    assert.is_true(rt2:on_player_join("p1", "Newbie"))
    local rejoined = rt2:get_player_snapshot("p1")
    assert.are.equal("pickup", rejoined.tutorial.step)
    assert.is_false(rejoined.tutorial.rewardClaimed)
    assert.is_true(rejoined.tutorial.guaranteeActive)
    local px, py, pz = host.ports.world.get_player_position("p1")
    local drop = find_tutorial_drop(rt2, "p1")
    assert.is_not_nil(drop, "破冰后换房应在玩家附近续接专属掉落")
    assert.is_nil(find_tutorial_ice(rt2, "p1"), "续接拾取步骤不应再生成冰块")
    local dist = math.sqrt((drop.x - px) * (drop.x - px) + (drop.z - pz) * (drop.z - pz))
    assert.is_true(dist >= 1.8 and dist <= 4.0, "续接掉落应在玩家附近可达位置")
    assert.is_true(math.abs(drop.y - py) <= Config.MAX_HEIGHT_DIFF)
    assert.is_false(SpatialTopology.is_point_blocked(drop.x, drop.y, drop.z, 0.4))

    pick_tutorial_drop(host, rt2, "p1", drop)
    local claimed = rt2:get_player_snapshot("p1")
    assert.are.equal("combat", claimed.tutorial.step)
    assert.are.equal(3, claimed.bladeCount)
    assert.is_true(claimed.tutorial.rewardClaimed)
    assert.is_true(claimed.tutorial.guaranteeEnded)
    rt2:on_player_leave("p1")

    local rt3 = Runtime.new(host.ports)
    assert.is_true(rt3:on_player_join("p1", "Newbie"))
    local afterClaim = rt3:get_player_snapshot("p1")
    assert.are.equal("combat", afterClaim.tutorial.step)
    assert.are.equal(2, afterClaim.bladeCount, "离开房间后局内成长重置")
    assert.is_true(afterClaim.tutorial.rewardClaimed)
    assert.is_true(afterClaim.tutorial.guaranteeEnded)
    assert.is_false(afterClaim.tutorial.guaranteeActive)
    assert.is_nil(find_tutorial_ice(rt3, "p1"), "已领取后换房不得再生成专属冰块")
    assert.is_nil(find_tutorial_drop(rt3, "p1"), "已领取后换房不得再生成专属掉落")
    host:tick_frames(rt3, 30, DT)
    assert.is_nil(find_tutorial_ice(rt3, "p1"))
    assert.is_nil(find_tutorial_drop(rt3, "p1"))
    rt3:on_player_leave("p1")

    local rt4 = Runtime.new(host.ports)
    assert.is_true(rt4:on_player_join("p1", "Newbie"))
    assert.is_nil(find_tutorial_ice(rt4, "p1"), "重连不得额外发放")
    assert.is_nil(find_tutorial_drop(rt4, "p1"))
    assert.is_true(rt4:get_player_snapshot("p1").tutorial.rewardClaimed)
  end)

  it("离开保存失败时保留待写领取状态，重进不刷出第二件且重试成功后新房间仍保持已领取", function()
    local host = FakeHost.new({ start_time = 40.0, seed = 24104 })
    local rt = Runtime.new(host.ports)
    assert.is_true(rt:on_player_join("p1", "Retry"))
    local drop = break_tutorial_ice(host, rt, "p1")
    host:set_save_perm_handler(function()
      return false, "disk_full"
    end)
    rt:on_player_leave("p1")
    assert.is_true(#host:get_perm_save_calls() >= 1)

    assert.is_true(rt:on_player_join("p1", "Retry"))
    assert.are.equal("pickup", rt:get_player_snapshot("p1").tutorial.step)
    local pendingDrop = find_tutorial_drop(rt, "p1")
    assert.is_not_nil(pendingDrop, "保存失败后重进应按待写状态续接专属掉落")
    assert.is_false(drop.id == pendingDrop.id)
    pick_tutorial_drop(host, rt, "p1", pendingDrop)
    local claimed = rt:get_player_snapshot("p1")
    assert.is_true(claimed.tutorial.rewardClaimed)
    assert.is_true(claimed.tutorial.guaranteeEnded)
    assert.are.equal(3, claimed.bladeCount)

    rt:on_player_leave("p1")
    assert.is_true(rt:on_player_join("p1", "Retry"))
    assert.is_true(rt:get_player_snapshot("p1").tutorial.rewardClaimed)
    assert.is_nil(find_tutorial_drop(rt, "p1"), "写入失败重进也不得刷出第二件")
    assert.is_nil(find_tutorial_ice(rt, "p1"))

    host:set_save_perm_handler(nil)
    rt:on_player_leave("p1")
    local saves = host:get_perm_save_calls()
    local last = saves[#saves]
    assert.are.equal("p1", last.userId)
    assert.is_true(last.data.tutorial.rewardClaimed)
    assert.is_true(last.data.tutorial.guaranteeEnded)

    local rt2 = Runtime.new(host.ports)
    assert.is_true(rt2:on_player_join("p1", "Retry"))
    assert.is_true(rt2:get_player_snapshot("p1").tutorial.rewardClaimed)
    assert.is_nil(find_tutorial_ice(rt2, "p1"))
    assert.is_nil(find_tutorial_drop(rt2, "p1"))
  end)

  it("严格按实际属性变化区分修刀与上限提升：1/2 到 2/2 为修刀且不完成上限步骤，2/2 到 3/3 才推进交战", function()
    local host = FakeHost.new({ start_time = 50.0, seed = 24105 })
    local rt = Runtime.new(host.ports)
    assert.is_true(rt:on_player_join("p1", "Newbie"))
    local tutorialDrop = break_tutorial_ice(host, rt, "p1")
    assert.are.equal("pickup", rt:get_player_snapshot("p1").tutorial.step)

    host:set_player_position("p1", 30.0, 0.0, 30.0)
    assert.is_true(rt:on_gm_command("p1", { action = "break_all_blades" }, true).ok)
    assert.are.equal(0, rt:get_player_snapshot("p1").aliveBladeCount)

    spawn_nearby_upgrade(host, rt, "p1", "blade_speed", Config.UPGRADE_TYPE.BLADE_SPEED)
    host:tick_frames(rt, 2, DT)
    local afterFirst = rt:get_player_snapshot("p1")
    assert.are.equal(2, afterFirst.bladeCount)
    assert.are.equal(1, afterFirst.aliveBladeCount)
    assert.are.equal("blade_count", afterFirst.tutorial.step, "普通拾取只完成拾取步骤，不推进上限步骤")

    spawn_nearby_upgrade(host, rt, "p1", "blade_level", Config.UPGRADE_TYPE.BLADE_LEVEL)
    host:tick_frames(rt, 2, DT)
    local afterSecond = rt:get_player_snapshot("p1")
    assert.are.equal(2, afterSecond.bladeCount)
    assert.are.equal(2, afterSecond.aliveBladeCount, "1/2 -> 2/2 应判定为修刀")
    assert.are.equal("blade_count", afterSecond.tutorial.step, "1/2 -> 2/2 不得冒充提高刀数上限")
    assert.is_false(afterSecond.tutorial.rewardClaimed)
    assert.is_not_nil(rt.arena:get_drop_view()[tutorialDrop.id], "拾取普通掉落不得消耗专属强化")
    local pickupEvents = find_fx_events(host, "loot_drop_pickup")
    local normalPicks = {}
    for _, ev in ipairs(pickupEvents) do
      if ev.userId == "p1" and ev.tutorialReward ~= true then
        normalPicks[#normalPicks + 1] = ev
      end
    end
    assert.is_true(#normalPicks >= 2)
    assert.are.equal("repair", normalPicks[#normalPicks].bladeChange, "1/2 -> 2/2 必须上报修刀类型")
    assert.are.equal(2, normalPicks[#normalPicks].bladeCountBefore)
    assert.are.equal(2, normalPicks[#normalPicks].bladeCountAfter)
    assert.are.equal(1, normalPicks[#normalPicks].aliveBladeBefore)
    assert.are.equal(2, normalPicks[#normalPicks].aliveBladeAfter)

    pick_tutorial_drop(host, rt, "p1", tutorialDrop)
    local afterTutorial = rt:get_player_snapshot("p1")
    assert.are.equal("combat", afterTutorial.tutorial.step)
    assert.are.equal(3, afterTutorial.bladeCount)
    assert.are.equal(3, afterTutorial.aliveBladeCount)
    assert.is_true(afterTutorial.tutorial.rewardClaimed)
    local allPickups = find_fx_events(host, "loot_drop_pickup")
    local tutorialPickup = nil
    for _, ev in ipairs(allPickups) do
      if ev.userId == "p1" and ev.tutorialReward == true then
        tutorialPickup = ev
      end
    end
    assert.is_not_nil(tutorialPickup)
    assert.are.equal("new_blade", tutorialPickup.bladeChange, "2/2 -> 3/3 才是上限提升")
  end)

  it("未拿专属奖励前通过其他方式提前加刀：结束专属保障、移除目标并直接推进交战", function()
    local host = FakeHost.new({ start_time = 60.0, seed = 24106 })
    local rt = Runtime.new(host.ports)
    assert.is_true(rt:on_player_join("p1", "Early"))
    local ice = find_tutorial_ice(rt, "p1")
    assert.is_not_nil(ice)
    complete_move_step(host, rt, "p1", ice.x, ice.z)
    assert.are.equal("break_ice", rt:get_player_snapshot("p1").tutorial.step)

    assert.is_true(rt:on_gm_command("p1", { action = "upgrade_stat", stat = "cnt" }, true).ok)
    local snap = rt:get_player_snapshot("p1")
    assert.are.equal(3, snap.bladeCount)
    assert.are.equal("combat", snap.tutorial.step)
    assert.is_true(snap.tutorial.guaranteeEnded)
    assert.is_false(snap.tutorial.rewardClaimed)
    assert.is_false(snap.tutorial.guaranteeActive)
    assert.is_nil(snap.tutorial.target)
    assert.is_nil(find_tutorial_ice(rt, "p1"), "提前加刀后应移除专属冰块")
    assert.is_nil(find_tutorial_drop(rt, "p1"))
    local progress = find_last_ui_message(host, "p1", "tutorial_progress")
    assert.are.equal("combat", progress.step)
    assert.is_true(progress.feedback:find("提前", 1, true) ~= nil)

    rt:on_player_leave("p1")
    local rt2 = Runtime.new(host.ports)
    assert.is_true(rt2:on_player_join("p1", "Early"))
    local rejoined = rt2:get_player_snapshot("p1")
    assert.are.equal("combat", rejoined.tutorial.step)
    assert.is_true(rejoined.tutorial.guaranteeEnded)
    assert.is_nil(find_tutorial_ice(rt2, "p1"))
    assert.is_nil(find_tutorial_drop(rt2, "p1"))
  end)

  it("刀数上限已封顶：说明已达上限并推进教学，保障结束且重进不补发", function()
    local host = FakeHost.new({ start_time = 70.0, seed = 24107 })
    local rt = Runtime.new(host.ports)
    assert.is_true(rt:on_player_join("p1", "Capped"))
    assert.is_not_nil(find_tutorial_ice(rt, "p1"))
    assert.is_true(rt:on_gm_command("p1", { action = "max_all_stats" }, true).ok)
    local snap = rt:get_player_snapshot("p1")
    assert.are.equal(Config.MAX_BLADE_COUNT, snap.bladeCount)
    assert.are.equal("combat", snap.tutorial.step)
    assert.is_true(snap.tutorial.guaranteeEnded)
    assert.is_false(snap.tutorial.guaranteeActive)
    assert.is_nil(snap.tutorial.target)
    assert.is_nil(find_tutorial_ice(rt, "p1"), "封顶后应移除专属冰块")
    local progress = find_last_ui_message(host, "p1", "tutorial_progress")
    assert.is_true(progress.feedback:find("上限", 1, true) ~= nil)
    rt:on_player_leave("p1")
    local rt2 = Runtime.new(host.ports)
    assert.is_true(rt2:on_player_join("p1", "Capped"))
    assert.is_nil(find_tutorial_ice(rt2, "p1"))
    assert.is_nil(find_tutorial_drop(rt2, "p1"))
    assert.is_true(rt2:get_player_snapshot("p1").tutorial.guaranteeEnded)
  end)

  it("专属冰块意外消失时仅在保障有效且未领取时补回附近目标，并限制补发次数", function()
    local host = FakeHost.new({ start_time = 80.0, seed = 24108 })
    local rt = Runtime.new(host.ports)
    assert.is_true(rt:on_player_join("p1", "Recover"))
    local ice1 = find_tutorial_ice(rt, "p1")
    assert.is_not_nil(ice1)

    local function vanish_ice()
      rt.arena:remove_tutorial_targets("p1", function(id)
        host.ports.world.remove_ice_block(id)
      end)
    end

    vanish_ice()
    host:tick_frames(rt, 1, DT)
    local ice2 = find_tutorial_ice(rt, "p1")
    assert.is_not_nil(ice2, "冰块意外消失后应补回目标")
    assert.is_false(ice1.id == ice2.id)
    local px, py, pz = host.ports.world.get_player_position("p1")
    local dist = math.sqrt((ice2.x - px) * (ice2.x - px) + (ice2.z - pz) * (ice2.z - pz))
    assert.is_true(dist >= 3.8 and dist <= 6.5, "补回应在玩家附近可达位置")
    assert.is_true(math.abs(ice2.y - py) <= Config.MAX_HEIGHT_DIFF)
    assert.is_false(SpatialTopology.is_point_blocked(ice2.x, ice2.y, ice2.z, 0.5))
    local progress = find_last_ui_message(host, "p1", "tutorial_progress")
    assert.are.equal(ice2.id, progress.target.id)

    vanish_ice()
    host:tick_frames(rt, 1, DT)
    local ice3 = find_tutorial_ice(rt, "p1")
    assert.is_not_nil(ice3, "第二次补回应成功")
    assert.is_false(ice2.id == ice3.id)

    vanish_ice()
    host:tick_frames(rt, 3, DT)
    assert.is_nil(find_tutorial_ice(rt, "p1"), "超过补发上限后不得无限重复补发")
    host:tick_frames(rt, 30, DT)
    assert.is_nil(find_tutorial_ice(rt, "p1"))
  end)

  it("专属掉落超时或消失时在保障有效且未领取时补回，领取后绝不补发", function()
    local host = FakeHost.new({ start_time = 90.0, seed = 24109 })
    local rt = Runtime.new(host.ports)
    assert.is_true(rt:on_player_join("p1", "DropRecover"))
    local drop1 = break_tutorial_ice(host, rt, "p1")
    local spawnX, spawnY, spawnZ = host.ports.world.get_player_position("p1")
    local awayX = spawnX + 8.0
    local awayZ = spawnZ
    host:set_player_position("p1", awayX, spawnY, awayZ)

    local guard = 0
    while rt.arena:get_drop_view()[drop1.id] ~= nil and guard < 900 do
      host:set_player_position("p1", awayX, spawnY, awayZ)
      host:tick_frames(rt, 1, DT)
      guard = guard + 1
    end
    assert.is_true(guard < 900, "专属掉落应按时超时消失")
    host:set_player_position("p1", awayX, spawnY, awayZ)
    host:tick_frames(rt, 1, DT)
    local drop2 = find_tutorial_drop(rt, "p1")
    assert.is_not_nil(drop2, "专属掉落超时后应补回当前拾取目标")
    assert.is_false(drop1.id == drop2.id)
    assert.are.equal("blade_count", drop2.rewardId)
    local px, _, pz = host.ports.world.get_player_position("p1")
    local dist = math.sqrt((drop2.x - px) * (drop2.x - px) + (drop2.z - pz) * (drop2.z - pz))
    assert.is_true(dist >= 1.8 and dist <= 4.0, "补回掉落应在玩家附近可达位置")
    assert.is_false(SpatialTopology.is_point_blocked(drop2.x, drop2.y, drop2.z, 0.4))

    rt.arena:remove_drop(drop2.id)
    host.ports.world.remove_world_drop(drop2.id)
    host:set_player_position("p1", awayX, spawnY, awayZ)
    host:tick_frames(rt, 1, DT)
    local drop3 = find_tutorial_drop(rt, "p1")
    assert.is_not_nil(drop3, "掉落意外消失后应补回")
    assert.is_false(drop2.id == drop3.id)

    rt.arena:remove_drop(drop3.id)
    host.ports.world.remove_world_drop(drop3.id)
    host:set_player_position("p1", awayX, spawnY, awayZ)
    host:tick_frames(rt, 2, DT)
    assert.is_nil(find_tutorial_drop(rt, "p1"), "超过补发上限后不得无限重复补发")

    local host2 = FakeHost.new({ start_time = 95.0, seed = 24110 })
    local rt2 = Runtime.new(host2.ports)
    assert.is_true(rt2:on_player_join("p2", "Claimed"))
    local drop = break_tutorial_ice(host2, rt2, "p2")
    pick_tutorial_drop(host2, rt2, "p2", drop)
    assert.are.equal("combat", rt2:get_player_snapshot("p2").tutorial.step)
    host2:tick_frames(rt2, 90, DT)
    assert.is_nil(find_tutorial_ice(rt2, "p2"), "已领取后绝不补发冰块")
    assert.is_nil(find_tutorial_drop(rt2, "p2"), "已领取后绝不补发掉落")
    assert.is_true(rt2:get_player_snapshot("p2").tutorial.rewardClaimed)
  end)

  it("专属刀数强化计入局内成长：免费/立即复活清除、保级复活恢复，三种复活均不重置一次性保障且阵亡暂停保护", function()
    local host = FakeHost.new({ start_time = 100.0, seed = 24111 })
    local rt = Runtime.new(host.ports, { aiEnabled = false, targetPopulation = 0, maxBots = 0 })
    for _, uid in ipairs({ "pfree", "pcoin", "pkeep" }) do
      assert.is_true(rt:on_player_join(uid, uid))
      local drop = break_tutorial_ice(host, rt, uid)
      pick_tutorial_drop(host, rt, uid, drop)
      local claimed = rt:get_player_snapshot(uid)
      assert.are.equal("combat", claimed.tutorial.step)
      assert.are.equal(3, claimed.bladeCount)
      assert.is_true(claimed.tutorial.rewardClaimed)
    end

    local function assert_claim_locked(snap, label)
      assert.is_true(snap.tutorial.rewardClaimed, label .. " 不得重置一次性已领取状态")
      assert.is_true(snap.tutorial.guaranteeEnded, label .. " 不得重启专属保障")
      assert.is_false(snap.tutorial.guaranteeActive)
      assert.are.equal("combat", snap.tutorial.step)
      assert.is_nil(snap.tutorial.target, label .. " 不得重新生成教学目标")
    end

    local freeBefore = rt:get_player_snapshot("pfree")
    local remainAtDeath = freeBefore.tutorial.protectionRemain
    assert.is_true(remainAtDeath > 8.0)
    assert.is_true(rt:on_gm_command("pfree", { action = "kill_self" }, true).ok)
    host:tick_frames(rt, 60, DT)
    local freeDead = rt:get_player_snapshot("pfree")
    assert.are.equal(Config.PLAYER_STATE.DEAD, freeDead.state)
    assert.is_near(remainAtDeath, freeDead.tutorial.protectionRemain, 1e-4)
    local guard = 0
    while rt:get_player_snapshot("pfree").state ~= Config.PLAYER_STATE.ALIVE and guard < 600 do
      guard = guard + 1
      host:tick_frames(rt, 1, DT)
    end
    local freeAlive = rt:get_player_snapshot("pfree")
    local freeRespawnNow = host.ports.clock.now()
    assert.are.equal(Config.PLAYER_STATE.ALIVE, freeAlive.state)
    assert.are.equal(2, freeAlive.bladeCount, "免费复活应清除专属刀数上限强化")
    assert.are.equal(0, freeAlive.runStats.cnt)
    assert_claim_locked(freeAlive, "免费复活")
    assert.is_near(remainAtDeath, freeAlive.tutorial.protectionRemain, 1e-3)
    assert.is_true(freeAlive.isProtected)
    assert.is_near(freeRespawnNow + remainAtDeath, freeAlive.protectedEnd, 1e-3)
    host:tick_frames(rt, 30, DT)
    local freeAfterSec = rt:get_player_snapshot("pfree")
    assert.is_near(remainAtDeath - 1.0, freeAfterSec.tutorial.protectionRemain, 1e-3)
    assert.is_nil(find_tutorial_ice(rt, "pfree"))
    assert.is_nil(find_tutorial_drop(rt, "pfree"))

    assert.is_true(rt:on_gm_command("pcoin", { action = "kill_self" }, true).ok)
    local coinRes = CombatTestHelpers.purchase_respawn(rt, "pcoin", Config.GOODS_ID.COIN_RESPAWN, 1, "tx_coin_241")
    assert.is_true(coinRes.ok)
    local coinAlive = rt:get_player_snapshot("pcoin")
    assert.are.equal(Config.PLAYER_STATE.ALIVE, coinAlive.state)
    assert.are.equal(2, coinAlive.bladeCount, "立即复活应清除专属刀数上限强化")
    assert.are.equal(0, coinAlive.runStats.cnt)
    assert_claim_locked(coinAlive, "立即复活")
    assert.is_nil(find_tutorial_ice(rt, "pcoin"))
    assert.is_nil(find_tutorial_drop(rt, "pcoin"))

    assert.is_true(rt:on_gm_command("pkeep", { action = "kill_self" }, true).ok)
    local keepRes = CombatTestHelpers.purchase_respawn(rt, "pkeep", Config.GOODS_ID.KEEP_RESPAWN, 1, "tx_keep_241")
    assert.is_true(keepRes.ok)
    local keepAlive = rt:get_player_snapshot("pkeep")
    assert.are.equal(Config.PLAYER_STATE.ALIVE, keepAlive.state)
    assert.are.equal(3, keepAlive.bladeCount, "保级复活应恢复阵亡快照中的专属刀数上限强化")
    assert.are.equal(1, keepAlive.runStats.cnt)
    assert.are.equal(3, keepAlive.aliveBladeCount)
    assert_claim_locked(keepAlive, "保级复活")
    assert.is_nil(find_tutorial_ice(rt, "pkeep"))
    assert.is_nil(find_tutorial_drop(rt, "pkeep"))
  end)

  it("跳过与主动重学只给提示、不生成专属奖励保障，普通冰块与普通掉落规则不受影响", function()
    local host = FakeHost.new({ start_time = 110.0, seed = 24112 })
    local rt = Runtime.new(host.ports, { aiEnabled = false, targetPopulation = 0, maxBots = 0 })
    assert.is_true(rt:on_player_join("p1", "Skipper"))
    assert.is_true(rt:on_player_join("p2", "Normal"))
    assert.is_true(rt:on_intent("p2", { kind = Config.INTENT_KIND.SKIP_TUTORIAL }).ok)
    assert.is_not_nil(find_tutorial_ice(rt, "p1"))

    local skip = rt:on_intent("p1", { kind = Config.INTENT_KIND.SKIP_TUTORIAL })
    assert.is_true(skip.ok)
    local skipped = rt:get_player_snapshot("p1")
    assert.are.equal("skipped", skipped.tutorial.status)
    assert.is_true(skipped.tutorial.guaranteeEnded)
    assert.is_false(skipped.tutorial.guaranteeActive)
    assert.is_false(skipped.tutorial.rewardClaimed)
    assert.is_nil(skipped.tutorial.target)
    assert.is_nil(find_tutorial_ice(rt, "p1"), "跳过后应移除专属教学冰块")
    assert.is_nil(find_tutorial_drop(rt, "p1"))

    local savesBefore = #host:get_perm_save_calls()
    host:tick_frames(rt, 1, DT)
    local relearn = rt:on_intent("p1", { kind = Config.INTENT_KIND.RELEARN_TUTORIAL })
    assert.is_true(relearn.ok)
    assert.is_true(relearn.hintOnly)
    host:tick_frames(rt, 30, DT)
    local afterRelearn = rt:get_player_snapshot("p1")
    assert.are.equal("skipped", afterRelearn.tutorial.status)
    assert.is_false(afterRelearn.tutorial.rewardClaimed)
    assert.is_false(afterRelearn.tutorial.guaranteeActive)
    assert.is_nil(find_tutorial_ice(rt, "p1"), "重学只给提示，不得生成专属冰块")
    assert.is_nil(find_tutorial_drop(rt, "p1"))
    local hint = find_last_ui_message(host, "p1", "tutorial_progress")
    assert.are.equal("relearn_hint", hint.event)
    assert.is_true(hint.hintOnly)
    assert.is_nil(hint.target)
    assert.are.equal(savesBefore, #host:get_perm_save_calls(), "重学提示不得触发存档写入")

    local ice = rt.arena:spawn_gm_ice(Config.ICE_KIND.NORMAL, 0.0, 0.0, -45.0, host.ports.clock.rand, host.ports.clock.now())
    assert.is_not_nil(ice)
    local broken = false
    for _ = 1, 80 do
      host:set_player_position("p2", ice.x - 2.2, ice.y, ice.z)
      host:tick_frames(rt, 1, DT)
      if rt.arena:get_ice_view()[ice.id] == nil then
        broken = true
        break
      end
    end
    assert.is_true(broken, "普通冰块规则不受教学改动影响")
    local normalDrop = nil
    for _, drop in pairs(rt.arena:get_drop_view()) do
      if drop.iceId == ice.id then
        normalDrop = drop
        break
      end
    end
    assert.is_not_nil(normalDrop)
    assert.is_nil(normalDrop.tutorialOwnerId, "普通冰块掉落不得带专属归属限制")
    host:set_player_position("p1", normalDrop.x, normalDrop.y, normalDrop.z)
    for _ = 1, 30 do
      host:set_player_position("p1", normalDrop.x, normalDrop.y, normalDrop.z)
      host:tick_frames(rt, 1, DT)
      if rt.arena:get_drop_view()[normalDrop.id] == nil then
        break
      end
    end
    assert.is_nil(rt.arena:get_drop_view()[normalDrop.id], "普通掉落仍可被任意玩家正常拾取")
  end)

  it("客户端 HUD 为教学目标显示刀图标、高亮与方向箭头，位置随目标投影更新，单行指令与完成反馈逐步骤对应", function()
    local host = FakeHost.new({ start_time = 100.0, seed = 24113 })
    local rt = Runtime.new(host.ports, { aiEnabled = false, targetPopulation = 0, maxBots = 0 })
    local fx = RelayoutEnv.make_relayout_env({
      sw = 1600, sh = 900, startTime = 100.0, localUserId = "p1",
    })
    local projected = { x = 1100.0, y = 260.0, calls = 0 }
    local camera = fx.env.game:GetService("CameraService")
    camera.WorldToScreenPoint = function(_, _point)
      projected.calls = projected.calls + 1
      return { x = projected.x, y = projected.y, z = 10.0 }, true
    end
    fx.env.game:GetService("UserInputService").ConvertScreenToUIPosition = function(_, sp)
      return { x = sp.x, y = 900 - sp.y }
    end
    ClientInit.start({ env = fx.env, isStudio = false })
    assert.is_true(rt:on_player_join("p1", "Newbie"))

    local processedUi = 0
    local function pump_tutorial_messages()
      local messages = host:get_ui_messages()
      for i = processedUi + 1, #messages do
        local msg = messages[i]
        if type(msg.payload) == "table"
          and msg.payload.kind == "tutorial_progress"
          and (msg.target == "p1" or msg.userId == "p1")
        then
          fx.set_time(host.ports.clock.now())
          fx.stateSignal:Fire(msg.payload)
        end
      end
      processedUi = #messages
    end
    pump_tutorial_messages()
    fx.frameSignal:Fire(DT)

    local highlight = fx.byName.panel_tutorialTargetHighlight
    local icon = fx.byName.label_tutorialTargetIcon
    local arrow = fx.byName.img_tutorialArrow
    assert.is_not_nil(highlight, "应创建教学高亮节点")
    assert.is_not_nil(icon, "应创建教学目标刀图标")
    assert.is_not_nil(arrow, "应创建教学方向箭头")
    assert.is_true(highlight.Visible)
    assert.is_true(icon.Visible)
    assert.is_true(arrow.Visible)
    assert.are.equal("刀", icon.Text)
    assert.is_true(type(arrow.Rotation) == "number")
    assert.are.equal("拖动摇杆，靠近冰块", fx.byName.label_tutorialHint.Text)
    assert.is_near(1100.0, highlight.Position.x, 1.0)
    assert.is_near(640.0, highlight.Position.y, 1.0)
    assert.is_near(1100.0, icon.Position.x, 1.0)
    assert.is_near(640.0, icon.Position.y, 1.0)

    local rotAtStart = arrow.Rotation
    local target = rt:get_player_snapshot("p1").tutorial.target
    assert.is_not_nil(target)
    local localChar = fx.env.game:GetService("Players").LocalPlayer.Character
    localChar.pos.x = target.x + 4.0
    localChar.pos.z = target.z
    fx.set_time(host.ports.clock.now())
    fx.frameSignal:Fire(DT)
    assert.is_true(math.abs(arrow.Rotation - rotAtStart) > 1.0, "箭头应随本地玩家与目标相对方向转动")
    assert.are.equal("拖动摇杆，靠近冰块", fx.byName.label_tutorialHint.Text)

    local ice = find_tutorial_ice(rt, "p1")
    assert.is_not_nil(ice)
    local broke = false
    for _ = 1, 80 do
      host:set_player_position("p1", ice.x - 2.0, ice.y, ice.z)
      host:tick_frames(rt, 1, DT)
      if rt:get_player_snapshot("p1").tutorial.step == "pickup" then
        broke = true
        break
      end
    end
    assert.is_true(broke)
    pump_tutorial_messages()
    projected.x, projected.y = 1260.0, 320.0
    fx.set_time(host.ports.clock.now())
    fx.frameSignal:Fire(DT)
    assert.is_true(highlight.Visible, "切到拾取步骤后高亮仍跟随当前目标")
    assert.is_near(1260.0, highlight.Position.x, 1.0)
    assert.is_near(580.0, highlight.Position.y, 1.0)
    assert.is_near(1260.0, icon.Position.x, 1.0)
    assert.is_near(580.0, icon.Position.y, 1.0)
    assert.are.equal("碰到掉落物就能拾取", fx.byName.label_tutorialHint.Text)
    assert.is_true(fx.byName.label_tutorialFeedback.Visible)
    assert.are.equal("教学冰块击碎！", fx.byName.label_tutorialFeedback.Text)

    local drop = find_tutorial_drop(rt, "p1")
    assert.is_not_nil(drop)
    for _ = 1, 30 do
      host:set_player_position("p1", drop.x, drop.y, drop.z)
      host:tick_frames(rt, 1, DT)
      if rt.arena:get_drop_view()[drop.id] == nil then
        break
      end
    end
    local picked = rt:get_player_snapshot("p1")
    assert.are.equal("combat", picked.tutorial.step)
    pump_tutorial_messages()
    fx.set_time(host.ports.clock.now())
    fx.frameSignal:Fire(DT)
    assert.are.equal("用旋转的刀击中对手！", fx.byName.label_tutorialHint.Text)
    assert.is_true(fx.byName.label_tutorialFeedback.Visible)
    assert.are.equal("刀数上限提升！", fx.byName.label_tutorialFeedback.Text)
    assert.is_false(highlight.Visible, "完成保障目标后不再显示专属高亮")
    assert.is_false(icon.Visible)
    assert.is_false(arrow.Visible)
  end)
end)
