local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
local Stats = require("common.kernel.api").Stats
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
    local victim = runtime:get_player(victimId)
    if victim then
      assert.are.equal(Config.PLAYER_STATE.DEAD, victim.state)
    else
      assert.is_true(Config.is_dummy_user_id(victimId))
    end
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

  it("keeps an independent Kill Streak across quiet periods and announces only the first Red Name promotion", function()
    local host, runtime = new_runtime({ "attacker", "victim1", "victim2", "victim3", "victim4", "victim5", "victim6" })
    local attacker = runtime:get_player("attacker")
    assert.are.equal(0, attacker.killStreak)
    assert.is_false(attacker.isRedName)

    kill_with_stationary_blade(host, runtime, "attacker", { "victim1", "victim2" })
    assert.are.equal(2, attacker.killStreak)
    assert.are.equal(2, attacker.multiKillCount)
    local firstKills = kill_events(host:get_fx_batches()[#host:get_fx_batches()], "attacker")
    assert.are.equal(1, firstKills[1].killStreak)
    assert.are.equal(2, firstKills[2].killStreak)
    assert.are.equal(1, firstKills[1].multiKillCount)
    assert.are.equal(2, firstKills[2].multiKillCount)

    host:set_time(host.now() + 9.0)
    kill_with_stationary_blade(host, runtime, "attacker", { "victim3" })
    assert.are.equal(3, attacker.killStreak)
    assert.are.equal(1, attacker.multiKillCount)
    kill_with_stationary_blade(host, runtime, "attacker", { "victim4" })
    kill_with_stationary_blade(host, runtime, "attacker", { "victim5" })

    assert.are.equal(5, attacker.killStreak)
    assert.is_true(attacker.isRedName)
    local attrs = host:get_character("attacker").attrs
    assert.are.equal(5, attrs[Config.ATTRS.KILL_STREAK])
    assert.is_true(attrs[Config.ATTRS.IS_RED_NAME])
    assert.are.equal("attacker", attrs[Config.ATTRS.DISPLAY_NAME])

    local promotionCount = 0
    for _, batch in ipairs(host:get_fx_batches()) do
      for _, event in ipairs(batch) do
        if event.type == "red_name_enter" and event.userId == "attacker" then
          promotionCount = promotionCount + 1
          assert.are.equal(5, event.killStreak)
          assert.are.equal("红名降临：attacker 达成5连杀！", event.msg)
        end
      end
    end
    assert.are.equal(1, promotionCount)

    kill_with_stationary_blade(host, runtime, "attacker", { "victim6" })
    assert.are.equal(6, attacker.killStreak)
    assert.is_true(attacker.isRedName)
    assert.are.equal(6, host:get_character("attacker").attrs[Config.ATTRS.KILL_STREAK])
    local finalKills = kill_events(host:get_fx_batches()[#host:get_fx_batches()], "attacker")
    assert.are.equal(6, finalKills[1].killStreak)
    assert.is_false(finalKills[1].becameRedName)
    for _, event in ipairs(host:get_fx_batches()[#host:get_fx_batches()]) do
      assert.are_not.equal("red_name_enter", event.type)
    end
  end)

  it("derives and synchronizes enlarged Red Name geometry without changing other combat stats", function()
    local host, runtime = new_runtime({ "attacker", "victim1", "victim2", "victim3", "victim4", "victim5" })
    local attacker = runtime:get_player("attacker")
    local originalBladeLength = attacker.stats.bladeLength
    local originalWalkSpeed = attacker.stats.walkSpeed
    local originalMaxHealth = attacker.stats.maxHealth

    kill_with_stationary_blade(host, runtime, "attacker", { "victim1", "victim2", "victim3", "victim4", "victim5" })

    assert.are.equal(1.5, Config.RED_NAME_SCALE)
    assert.is_near(0.9, attacker.stats.bodyRadius, 1e-9)
    assert.are.equal(originalBladeLength, attacker.stats.bladeLength)
    assert.are.equal(originalWalkSpeed, attacker.stats.walkSpeed)
    assert.are.equal(originalMaxHealth, attacker.stats.maxHealth)
    assert.is_near(0.9, host:get_character("attacker").attrs[Config.ATTRS.BODY_RADIUS], 1e-9)

    Stats.apply_upgrade(attacker, Config.UPGRADE_TYPE.BLADE_LENGTH, host.now())
    runtime:_sync_player(attacker, host.now())
    assert.are.equal(originalBladeLength + Config.STEP_BLADE_LENGTH, attacker.stats.bladeLength)
    assert.is_near(0.9, attacker.stats.bodyRadius, 1e-9)
    assert.is_near(0.9, host:get_character("attacker").attrs[Config.ATTRS.BODY_RADIUS], 1e-9)
  end)

  it("applies cached Red Name scale and yields its outline to combat states before restoring on death", function()
    local host, runtime = new_runtime({ "attacker", "victim1", "victim2", "victim3", "victim4", "victim5", "victim6", "killer" })
    local attacker = runtime:get_player("attacker")
    local char = host:get_character("attacker")
    assert.are.equal(1.0, char.scale)
    assert.are.equal(1, char.scaleWriteCount)

    kill_with_stationary_blade(host, runtime, "attacker", { "victim1", "victim2", "victim3", "victim4", "victim5" })
    assert.are.equal(1.5, char.scale)
    assert.are.equal(2, char.scaleWriteCount)
    assert.are.equal("leader", char.fresnel.mode)

    runtime:_sync_player(attacker, host.now())
    kill_with_stationary_blade(host, runtime, "attacker", { "victim6" })
    assert.are.equal(2, char.scaleWriteCount)

    attacker.isLeader = false
    runtime:_sync_player(attacker, host.now())
    assert.are.equal("red_name", char.fresnel.mode)
    attacker.invulnerableEnd = host.now() + 5.0
    attacker.stunEnd = host.now() + 5.0
    attacker.slowEnd = host.now() + 5.0
    runtime:_sync_player(attacker, host.now())
    assert.are.equal("shield", char.fresnel.mode)
    attacker.invulnerableEnd = 0.0
    runtime:_sync_player(attacker, host.now())
    assert.are.equal("stun", char.fresnel.mode)
    attacker.stunEnd = 0.0
    runtime:_sync_player(attacker, host.now())
    assert.are.equal("slow", char.fresnel.mode)
    attacker.slowEnd = 0.0
    runtime:_sync_player(attacker, host.now())
    assert.are.equal("red_name", char.fresnel.mode)
    attacker.isLeader = true
    runtime:_sync_player(attacker, host.now())
    assert.are.equal("leader", char.fresnel.mode)

    kill_with_stationary_blade(host, runtime, "killer", { "attacker" })
    assert.are.equal(1.0, char.scale)
    assert.are.equal(3, char.scaleWriteCount)
    assert.is_near(0.6, attacker.stats.bodyRadius, 1e-9)
    assert.is_near(0.6, char.attrs[Config.ATTRS.BODY_RADIUS], 1e-9)
    assert.are.equal("none", char.fresnel.mode)

    local respawned = runtime:respawn_player("attacker", Config.RESPAWN_MODE.KEEP, host.now(), { restoreSnapshot = true })
    assert.is_true(respawned.respawned)
    assert.are.equal(1.0, char.scale)
    assert.are.equal(3, char.scaleWriteCount)
    assert.is_near(0.6, attacker.stats.bodyRadius, 1e-9)

    attacker.isRedName = true
    attacker.stats = Stats.compute(attacker.permStats, attacker.runStats, false, true)
    runtime:_sync_player(attacker, host.now())
    assert.are.equal(1.5, char.scale)
    assert.are.equal(4, char.scaleWriteCount)
    runtime:on_player_leave("attacker")
    assert.are.equal(1.0, char.scale)
    assert.are.equal(5, char.scaleWriteCount)
    assert.is_nil(runtime:get_player("attacker"))
  end)

  it("clears Red Name on death and every respawn mode while preserving pre-death Shutdown data", function()
    local host, runtime = new_runtime({ "killer", "hero" })
    local killer = runtime:get_player("killer")
    local hero = runtime:get_player("hero")
    hero.name = "HeroName"
    hero.killStreak = 7
    hero.isRedName = true
    hero.runStats.lv = 2
    hero.heldItem = Config.HELD_ITEM.POTION

    kill_with_stationary_blade(host, runtime, "killer", { "hero" })
    assert.are.equal(0, hero.killStreak)
    assert.is_false(hero.isRedName)
    assert.are.equal(0, host:get_character("hero").attrs[Config.ATTRS.KILL_STREAK])
    assert.is_false(host:get_character("hero").attrs[Config.ATTRS.IS_RED_NAME])
    assert.is_nil(hero.deathSnapshot.killStreak)
    assert.is_nil(hero.deathSnapshot.isRedName)

    local deathEvent = kill_events(host:get_fx_batches()[#host:get_fx_batches()], "killer")[1]
    assert.is_true(deathEvent.endedRedName)
    assert.are.equal(7, deathEvent.endedRedNameStreak)
    assert.are.equal("killer", deathEvent.killerName)
    assert.are.equal("HeroName", deathEvent.victimName)

    local kept = runtime:respawn_player("hero", Config.RESPAWN_MODE.KEEP, host.now(), { restoreSnapshot = true })
    assert.is_true(kept.respawned)
    assert.are.equal(2, hero.runStats.lv)
    assert.are.equal(Config.HELD_ITEM.POTION, hero.heldItem)
    assert.are.equal(0, hero.killStreak)
    assert.is_false(hero.isRedName)

    for _, mode in ipairs({ Config.RESPAWN_MODE.AUTO, Config.RESPAWN_MODE.COIN }) do
      hero.killStreak = 6
      hero.isRedName = true
      kill_with_stationary_blade(host, runtime, "killer", { "hero" })
      local result = runtime:respawn_player("hero", mode, host.now(), { restoreSnapshot = true })
      assert.is_true(result.respawned)
      assert.are.equal(0, hero.runStats.lv)
      assert.are.equal("", hero.heldItem)
      assert.are.equal(0, hero.killStreak)
      assert.is_false(hero.isRedName)
    end

    hero.killStreak = 4
    assert.is_true(runtime:on_gm_command("hero", { action = "reset_sandbox" }, true).ok)
    assert.are.equal(0, hero.killStreak)
    assert.is_false(hero.isRedName)
    assert.are.equal(3, killer.killStreak)
  end)

  it("promotes an AI Eggy once after five same-tick kills with synchronized display data", function()
    local host, runtime = new_runtime({ "victim1", "victim2", "victim3", "victim4", "victim5" })
    local bot = runtime:spawn_bot_entity("__bot_red", "Bot Red", "standard", "farmer", { x = -100.0, z = -100.0 })
    bot.invulnerableEnd = 0.0

    kill_with_stationary_blade(host, runtime, bot.userId, { "victim1", "victim2", "victim3", "victim4", "victim5" })
    assert.are.equal(5, bot.killStreak)
    assert.is_true(bot.isRedName)
    assert.are.equal(5, host:get_character(bot.userId).attrs[Config.ATTRS.KILL_STREAK])
    assert.are.equal("Bot Red", host:get_character(bot.userId).attrs[Config.ATTRS.DISPLAY_NAME])
    assert.are.equal(1.5, host:get_character(bot.userId).scale)
    assert.are.equal(2, host:get_character(bot.userId).scaleWriteCount)

    local kills = kill_events(host:get_fx_batches()[#host:get_fx_batches()], bot.userId)
    assert.are.equal(5, #kills)
    for index, event in ipairs(kills) do
      assert.are.equal(index, event.killStreak)
      assert.are.equal(index, event.multiKillCount)
    end
    local promotions = 0
    for _, event in ipairs(host:get_fx_batches()[#host:get_fx_batches()]) do
      if event.type == "red_name_enter" then
        promotions = promotions + 1
        assert.are.equal("红名降临：Bot Red 达成5连杀！", event.msg)
      end
    end
    assert.are.equal(1, promotions)

    local botChar = host:get_character(bot.userId)
    assert.is_true(runtime:despawn_bot_entity(bot.userId))
    assert.are.equal(1.0, botChar.scale)
    assert.are.equal(3, botChar.scaleWriteCount)
    assert.are.equal(0, bot.killStreak)
    assert.is_false(bot.isRedName)
    assert.is_nil(host:get_character(bot.userId))
  end)

  it("counts Dummy victims but never promotes a Dummy killer", function()
    local host, runtime = new_runtime({ "attacker", "victim1", "victim2", "victim3", "victim4", "victim5" })
    local spawned = runtime:on_gm_command("attacker", { action = "spawn_dummy", preset = "normal" }, true)
    assert.is_true(spawned.ok)
    local dummy = runtime:get_player(spawned.dummyId)
    dummy.invulnerableEnd = 0.0

    kill_with_stationary_blade(host, runtime, dummy.userId, { "victim1", "victim2", "victim3", "victim4", "victim5" })
    assert.are.equal(5, dummy.killStreak)
    assert.is_false(dummy.isRedName)
    assert.are.equal(5, host:get_character(dummy.userId).attrs[Config.ATTRS.KILL_STREAK])
    assert.is_false(host:get_character(dummy.userId).attrs[Config.ATTRS.IS_RED_NAME])
    for _, batch in ipairs(host:get_fx_batches()) do
      for _, event in ipairs(batch) do
        assert.are_not.equal("red_name_enter", event.type)
      end
    end

    kill_with_stationary_blade(host, runtime, "attacker", { dummy.userId })
    local attacker = runtime:get_player("attacker")
    assert.are.equal(1, attacker.killStreak)
    assert.is_false(attacker.isRedName)
    local kill = kill_events(host:get_fx_batches()[#host:get_fx_batches()], "attacker")[1]
    assert.are.equal(1, kill.killStreak)
    assert.is_false(kill.endedRedName)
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
