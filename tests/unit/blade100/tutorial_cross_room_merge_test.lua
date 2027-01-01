local Config = require("common.kernel.api").Config
local TutorialState = require("common.kernel.api").TutorialState
local FakeHost = require("tests.support.fake_host")
local Runtime = require("server.app.api").Runtime

local DT = Config.FIXED_DT

local function find_owned_ice(rt, userId)
  for _, ice in pairs(rt.arena:get_ice_view()) do
    if ice.tutorialOwnerId == userId then
      return ice
    end
  end
  return nil
end

local function find_owned_drop(rt, userId)
  for _, drop in pairs(rt.arena:get_drop_view()) do
    if drop.tutorialOwnerId == userId then
      return drop
    end
  end
  return nil
end

local function break_tutorial_ice(host, rt, userId)
  assert.is_true(rt:on_player_join(userId, "Newbie"))
  local ice = assert(find_owned_ice(rt, userId))
  host.ports.world.move_player(userId, 1.0, 0.0)
  host:tick_frames(rt, 1, DT)
  host:step_physics(DT, rt)
  host:tick_frames(rt, 1, DT)
  for _ = 1, 90 do
    host:set_player_position(userId, ice.x - 2.2, ice.y, ice.z)
    host:tick_frames(rt, 1, DT)
    if rt.arena:get_ice_view()[ice.id] == nil then
      break
    end
  end
  assert.are.equal("pickup", rt:get_player_snapshot(userId).tutorial.step)
  return assert(find_owned_drop(rt, userId))
end

local function claim_drop(host, rt, userId, drop)
  for _ = 1, 30 do
    host:set_player_position(userId, drop.x, drop.y, drop.z)
    host:tick_frames(rt, 1, DT)
    if rt.arena:get_drop_view()[drop.id] == nil then
      break
    end
  end
  assert.is_nil(rt.arena:get_drop_view()[drop.id])
end

describe("跨房教学写档单调合并 (#252)", function()
  it("TutorialState.merge_monotonic 保持一次性领取、终态与步骤不倒退且保护不刷新", function()
    local claimed = TutorialState.merge_monotonic(
      {
        status = "completed",
        step = "done",
        protectionRemain = 0,
        rewardClaimed = true,
        guaranteeEnded = true,
        hintExpandShown = true,
      },
      {
        status = "active",
        step = "pickup",
        protectionRemain = 12,
        rewardClaimed = false,
      }
    )
    assert.are.equal("completed", claimed.status)
    assert.are.equal("done", claimed.step)
    assert.is_true(claimed.rewardClaimed)
    assert.is_true(claimed.guaranteeEnded)
    assert.is_true(claimed.hintExpandShown)
    assert.are.equal(0, claimed.protectionRemain)

    local activeMerge = TutorialState.merge_monotonic(
      { status = "active", step = "combat", protectionRemain = 15.5, hintDefenseShown = true },
      { status = "active", step = "pickup", protectionRemain = 12.25 }
    )
    assert.are.equal("active", activeMerge.status)
    assert.are.equal("combat", activeMerge.step)
    assert.is_near(12.25, activeMerge.protectionRemain, 1e-6)
    assert.is_true(activeMerge.hintDefenseShown)

    local skippedMerge = TutorialState.merge_monotonic(
      { status = "active", step = "break_ice", protectionRemain = 14 },
      { status = "skipped", step = "move", protectionRemain = 0 }
    )
    assert.are.equal("skipped", skippedMerge.status)
    assert.are.equal(0, skippedMerge.protectionRemain)
  end)

  it("两个独立实例标脏延迟写与跨房续接：旧重叠会话晚离房不得把已领取覆盖回未领取", function()
    local shared = {}
    local hostA = FakeHost.new({ start_time = 10.0, seed = 25201, perm_storage = shared })
    local rtA = Runtime.new(hostA.ports, { aiEnabled = false, targetPopulation = 0, maxBots = 0 })
    break_tutorial_ice(hostA, rtA, "p1")
    assert.is_nil(shared.p1)
    assert.are.equal(0, #hostA:get_perm_save_calls())
    assert.is_true(rtA.players.p1.tutorialDirty)

    local remainBeforeLeave = rtA:get_player_snapshot("p1").tutorial.protectionRemain
    rtA:on_player_leave("p1")
    assert.is_not_nil(shared.p1)
    assert.are.equal("pickup", shared.p1.tutorial.step)
    assert.is_false(shared.p1.tutorial.rewardClaimed)
    assert.is_near(remainBeforeLeave, shared.p1.tutorial.protectionRemain, 1e-4)

    local hostB = FakeHost.new({ start_time = 13.0, seed = 25202, perm_storage = shared })
    local rtB = Runtime.new(hostB.ports, { aiEnabled = false, targetPopulation = 0, maxBots = 0 })
    rtB:on_player_join("p1", "Newbie")
    local hostC = FakeHost.new({ start_time = 13.02, seed = 25203, perm_storage = shared })
    local rtC = Runtime.new(hostC.ports, { aiEnabled = false, targetPopulation = 0, maxBots = 0 })
    rtC:on_player_join("p1", "Newbie")

    local snapB = rtB:get_player_snapshot("p1")
    assert.are.equal("pickup", snapB.tutorial.step)
    assert.is_near(remainBeforeLeave, snapB.tutorial.protectionRemain, 1e-6)
    assert.is_not_nil(find_owned_drop(rtB, "p1"))
    assert.is_nil(find_owned_ice(rtB, "p1"))

    local dropB = find_owned_drop(rtB, "p1")
    claim_drop(hostB, rtB, "p1", dropB)
    rtB:on_player_leave("p1")
    assert.is_true(shared.p1.tutorial.rewardClaimed)
    assert.are.equal("combat", shared.p1.tutorial.step)

    hostC:tick_frames(rtC, 40, DT)
    assert.is_true(rtC.players.p1.tutorialDirty)
    rtC:on_player_leave("p1")
    assert.is_true(shared.p1.tutorial.rewardClaimed)
    assert.are.equal("combat", shared.p1.tutorial.step)

    local hostD = FakeHost.new({ start_time = 30.0, seed = 25204, perm_storage = shared })
    local rtD = Runtime.new(hostD.ports, { aiEnabled = false, targetPopulation = 0, maxBots = 0 })
    rtD:on_player_join("p1", "Newbie")
    assert.is_true(rtD:get_player_snapshot("p1").tutorial.rewardClaimed)
    assert.is_nil(find_owned_drop(rtD, "p1"))
    assert.is_nil(find_owned_ice(rtD, "p1"))
  end)

  it("旧重叠房间在领取后写档时合并远端领取状态并清理本地残留专属掉落", function()
    local shared = {}
    local hostA = FakeHost.new({ start_time = 50.0, seed = 25205, perm_storage = shared })
    local rtA = Runtime.new(hostA.ports, { aiEnabled = false, targetPopulation = 0, maxBots = 0 })
    break_tutorial_ice(hostA, rtA, "p1")
    rtA:on_player_leave("p1")

    local hostB = FakeHost.new({ start_time = 60.0, seed = 25206, perm_storage = shared })
    local rtB = Runtime.new(hostB.ports, { aiEnabled = false, targetPopulation = 0, maxBots = 0 })
    rtB:on_player_join("p1", "Newbie")
    local hostC = FakeHost.new({ start_time = 60.02, seed = 25207, perm_storage = shared })
    local rtC = Runtime.new(hostC.ports, { aiEnabled = false, targetPopulation = 0, maxBots = 0 })
    rtC:on_player_join("p1", "Newbie")
    assert.is_not_nil(find_owned_drop(rtC, "p1"))

    claim_drop(hostB, rtB, "p1", find_owned_drop(rtB, "p1"))
    assert.is_true(rtB.economy:flush_player(rtB.players.p1, hostB.ports.storage))
    assert.is_true(shared.p1.tutorial.rewardClaimed)

    rtC.players.p1.tutorialDirty = true
    local flushed = rtC.economy:flush_player(rtC.players.p1, hostC.ports.storage)
    assert.is_true(flushed)
    assert.is_true(rtC:get_player_snapshot("p1").tutorial.rewardClaimed)
    hostC:tick_frames(rtC, 1, DT)
    assert.is_nil(find_owned_drop(rtC, "p1"))
    assert.is_nil(rtC:get_player_snapshot("p1").tutorial.target)
  end)
end)
