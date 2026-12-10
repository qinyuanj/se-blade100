local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
local FakeHost = require("tests.support.fake_host")
local Runtime = require("server.app.api").Runtime

local function new_runtime(userIds)
  local host = FakeHost.new({ start_time = 10.0, seed = 4401 })
  local runtime = Runtime.new(host)
  for _, userId in ipairs(userIds) do
    runtime:on_player_join(userId, userId)
    runtime:get_player(userId).invulnerableEnd = 0.0
  end
  return host, runtime
end

local function kill_with_stationary_blade(host, runtime, killerId, victimIds)
  local otherIndex = 0
  for userId, player in pairs(runtime.players) do
    if userId ~= killerId and player.state == Config.PLAYER_STATE.ALIVE then
      local isVictim = false
      for _, victimId in ipairs(victimIds) do
        if userId == victimId then
          isVictim = true
          break
        end
      end
      if not isVictim then
        host:set_player_position(userId, -180.0, 2.0, -180.0 + otherIndex * 5.0)
        otherIndex = otherIndex + 1
      end
    end
  end

  local killer = runtime:get_player(killerId)
  killer.invulnerableEnd = 0.0
  killer.blades = { 10, 0, 0 }
  killer.anchor = Geometry.create_anchor(host.now(), 0.0, 0.0)
  host:set_player_position(killerId, 0.0, 2.0, 0.0)

  for _, victimId in ipairs(victimIds) do
    local victim = runtime:get_player(victimId)
    assert.are.equal(Config.PLAYER_STATE.ALIVE, victim.state)
    victim.invulnerableEnd = 0.0
    victim.health = 10
    victim.blades = { 0, 0, 0 }
    host:set_player_position(victimId, 2.0, 2.0, 0.0)
  end

  host:tick_frames(runtime, 1, Config.FIXED_DT)
  for _, victimId in ipairs(victimIds) do
    assert.are.equal(Config.PLAYER_STATE.DEAD, runtime:get_player(victimId).state)
  end
  return host.now()
end

local function kill_events(batch, killerId)
  local events = {}
  for _, event in ipairs(batch or {}) do
    if event.type == "player_kill" and event.killerId == killerId then
      events[#events + 1] = event
    end
  end
  return events
end

describe("Multi-Kill server runtime", function()
  it("refreshes an 8-second sliding window, expires it, and presents only the final same-tick kill", function()
    local host, runtime = new_runtime({ "attacker", "victim1", "victim2", "victim3", "victim4" })
    local attacker = runtime:get_player("attacker")
    assert.are.equal(8.0, Config.MULTI_KILL_WINDOW_SECONDS)
    assert.are.equal(0, attacker.multiKillCount)
    assert.are.equal(0.0, attacker.multiKillExpireAt)

    local firstKillAt = kill_with_stationary_blade(host, runtime, "attacker", { "victim1", "victim2" })
    assert.are.equal(2, attacker.multiKillCount)
    assert.are.equal(firstKillAt + 8.0, attacker.multiKillExpireAt)

    local firstBatch = host:get_fx_batches()[#host:get_fx_batches()]
    local firstKills = kill_events(firstBatch, "attacker")
    assert.are.equal(2, #firstKills)
    assert.are.equal(1, firstKills[1].multiKillCount)
    assert.is_true(firstKills[1].suppressMultiKillPresentation)
    assert.are.equal(2, firstKills[2].multiKillCount)
    assert.is_false(firstKills[2].suppressMultiKillPresentation)

    host:set_time(firstKillAt + 7.0)
    local refreshedKillAt = kill_with_stationary_blade(host, runtime, "attacker", { "victim3" })
    assert.are.equal(3, attacker.multiKillCount)
    assert.are.equal(refreshedKillAt + 8.0, attacker.multiKillExpireAt)

    host:set_time(refreshedKillAt + 8.01)
    host:set_player_position("attacker", -100.0, 2.0, -100.0)
    host:tick_frames(runtime, 1, Config.FIXED_DT)
    assert.are.equal(0, attacker.multiKillCount)
    assert.are.equal(0.0, attacker.multiKillExpireAt)

    local expiredKillAt = kill_with_stationary_blade(host, runtime, "attacker", { "victim4" })
    assert.are.equal(1, attacker.multiKillCount)
    assert.are.equal(expiredKillAt + 8.0, attacker.multiKillExpireAt)
    local expiredKills = kill_events(host:get_fx_batches()[#host:get_fx_batches()], "attacker")
    assert.are.equal(1, #expiredKills)
    assert.are.equal(1, expiredKills[1].multiKillCount)
    assert.is_false(expiredKills[1].suppressMultiKillPresentation)
  end)

  it("keeps same-tick Mutual Kill accounting but clears and suppresses the dead killer's celebration", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 4402 })
    local runtime = Runtime.new(host)
    runtime:on_player_join("p1", "Alice")
    host:set_player_position("p1", -100.0, 2.0, 0.0)
    host:tick_frames(runtime, 60, Config.FIXED_DT)
    runtime:on_player_join("p2", "Bob")
    host:set_player_position("p2", 100.0, 2.0, 0.0)
    host:tick_frames(runtime, 180, Config.FIXED_DT)

    local p1 = runtime:get_player("p1")
    local p2 = runtime:get_player("p2")
    p1.multiKillCount = 1
    p1.multiKillExpireAt = host.now() + 8.0
    p1.health = 10
    p2.health = 10
    p1.blades = { 10, 0, 0 }
    p2.blades = { 10, 0, 0 }
    host:set_player_position("p1", 0.0, 2.0, 0.25)
    host:set_player_position("p2", 2.5, 2.0, -0.25)
    host:tick_frames(runtime, 1, Config.FIXED_DT)

    assert.are.equal(Config.PLAYER_STATE.DEAD, p1.state)
    assert.are.equal(Config.PLAYER_STATE.DEAD, p2.state)
    assert.are.equal(1, p1.killCount)
    assert.are.equal(1, p2.killCount)
    assert.are.equal(0, p1.multiKillCount)
    assert.are.equal(0.0, p1.multiKillExpireAt)
    assert.are.equal(0, p2.multiKillCount)
    assert.are.equal(0.0, p2.multiKillExpireAt)

    local batch = host:get_fx_batches()[#host:get_fx_batches()]
    local p1Kills = kill_events(batch, "p1")
    local p2Kills = kill_events(batch, "p2")
    assert.are.equal(1, #p1Kills)
    assert.are.equal(1, #p2Kills)
    assert.is_true(p1Kills[1].isMutualKill)
    assert.are.equal(2, p1Kills[1].multiKillCount)
    assert.is_true(p1Kills[1].suppressMultiKillPresentation)
    assert.is_true(p2Kills[1].isMutualKill)
    assert.are.equal(1, p2Kills[1].multiKillCount)
    assert.is_true(p2Kills[1].suppressMultiKillPresentation)

    p1.multiKillCount = 4
    p1.multiKillExpireAt = host.now() + 8.0
    local respawned = runtime:respawn_player("p1", Config.RESPAWN_MODE.KEEP, host.now(), { restoreSnapshot = true })
    assert.is_true(respawned.respawned)
    assert.are.equal(0, p1.multiKillCount)
    assert.are.equal(0.0, p1.multiKillExpireAt)
  end)
end)
