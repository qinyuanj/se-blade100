local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
local FakeHost = require("tests.support.fake_host")
local CombatTestHelpers = require("tests.support.combat_test_helpers")
local Runtime = require("server.app.api").Runtime

describe("blade100 runtime lifecycle & spawn (R-040, R-041)", function()
  it("玩家入房空降落点始终位于 [-185, 185]^2 安全区内", function()
    local host = FakeHost.new({
      rand_seq = { 0.0, 0.999999 },
    })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("p1", "Alice")
    local x, y, z = host.ports.world.get_player_position("p1")

    assert.is_true(x >= -185.0 and x <= 185.0)
    assert.is_true(z >= -185.0 and z <= 185.0)
    assert.is_true(y >= 0)
  end)

  it("防贴脸空降在已有未阵亡玩家时始终与最近敌方保持 >= SPAWN_SAFE_MIN_DIST", function()
    local host = FakeHost.new({ seed = 4101 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("p1", "Alice")
    local x1, _, z1 = host.ports.world.get_player_position("p1")
    rt:on_player_join("p2", "Bob")

    local x2, _, z2 = host.ports.world.get_player_position("p2")
    assert.is_true(Geometry.xz_distance(x1, z1, x2, z2) >= Config.SPAWN_SAFE_MIN_DIST - 1e-6)
  end)

  it("出生保留跳跃、攀爬、默认滚动与前扑（仅禁抓举），眩晕与复活等待期动态禁用 EggyRoll/EggyRush 且恢复后重新启用", function()
    local host = FakeHost.new({ start_time = 10.0, seed = 7 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("p1", "Alice")
    CombatTestHelpers.skip_tutorial(rt, "p1")
    local char = host:get_character("p1")

    assert.is_true(char.controller.climbEnabled)
    assert.is_false(char.controller.liftedEnabled)
    assert.is_false(char.controller.states.EggyLiftStart)
    assert.is_true(char.controller.states.Climbing)
    assert.is_true(char.controller.states.EggyRush)
    assert.is_true(char.controller.states.EggyRoll)
    assert.is_true(char.controller.states.Jumping)

    assert.are.equal(Config.BASE_MAX_HEALTH, char.controller.health)
    assert.are.equal(Config.BASE_MAX_HEALTH, char.controller.maxHealth)
    assert.is_near(6.0, char.controller.walkSpeed, 1e-9)
    assert.are.equal("protected", char.fresnel.mode)
    assert.is_true(char.fresnel.intensity > 0)

    assert.are.equal("Alive", char.attrs.B_State)
    assert.are.equal(Config.BASE_BLADE_COUNT, char.attrs.B_Count)
    assert.are.equal(Config.BASE_LEVEL, char.attrs.B_Level)
    assert.is_near(Config.BASE_BLADE_LENGTH, char.attrs.B_Len, 1e-9)
    assert.is_near(math.rad(Config.BASE_BLADE_SPEED_DEG), char.attrs.B_Omega, 1e-9)
    assert.are.equal(3, char.attrs.B_Mask)
    assert.is_near(15.0, char.attrs.B_ProtectedEnd, 1e-9)
    assert.are.equal(0.0, char.attrs.B_InvulnerableEnd)

    assert.is_true(rt:on_gm_command("p1", { action = "reset_stats" }, true).ok)
    rt:on_player_join("p2", "Caster")
    CombatTestHelpers.skip_tutorial(rt, "p2")
    host:set_player_position("p1", 0.0, 2.0, 30.0)
    host:set_player_position("p2", 6.0, 2.0, 30.0)
    assert.is_true(rt:on_gm_command("p2", { action = "give_held_item", itemId = Config.HELD_ITEM.FLASHBANG }, true).ok)
    local stunRes = rt:on_intent("p2", { kind = Config.INTENT_KIND.USE_HELD_ITEM })
    assert.is_true(stunRes.used)
    assert.is_true(rt:get_player_snapshot("p1").isStunned)
    assert.is_false(char.controller.states.Jumping)
    assert.is_false(char.controller.states.EggyRoll)
    assert.is_false(char.controller.states.EggyRush)

    host:tick_frames(rt, 95, 1 / 30)
    assert.is_false(rt:get_player_snapshot("p1").isStunned)
    assert.is_true(char.controller.states.Jumping)
    assert.is_true(char.controller.states.EggyRoll)
    assert.is_true(char.controller.states.EggyRush)

    assert.is_true(rt:on_gm_command("p1", { action = "kill_self" }, true).ok)
    assert.are.equal(Config.PLAYER_STATE.DEAD, rt:get_player_snapshot("p1").state)
    assert.is_false(char.controller.states.Jumping)
    assert.is_false(char.controller.states.EggyRoll)
    assert.is_false(char.controller.states.EggyRush)

    local respawnWaitFrames = math.ceil(Config.RESPAWN_BASE_SECONDS / Config.FIXED_DT) + 5
    host:tick_frames(rt, respawnWaitFrames, Config.FIXED_DT)
    assert.are.equal(Config.PLAYER_STATE.ALIVE, rt:get_player_snapshot("p1").state)
    assert.is_true(char.controller.states.Jumping)
    assert.is_true(char.controller.states.EggyRoll)
    assert.is_true(char.controller.states.EggyRush)
    assert.is_false(char.controller.states.EggyLiftStart)
    assert.is_false(char.controller.liftedEnabled)
  end)

  it("AI 蛋仔与假人出生同样启用前扑且保持抓举禁用", function()
    local host = FakeHost.new({ start_time = 10.0, seed = 171 })
    local rt = Runtime.new(host.ports, { aiEnabled = true, targetPopulation = 3, maxBots = 8 })

    rt:on_player_join("p1", "Alice")
    rt:on_intent("p1", { kind = Config.INTENT_KIND.SKIP_TUTORIAL })
    local dummyRes = rt:on_gm_command("p1", { action = "spawn_dummy", preset = "normal" }, true)
    assert.is_true(dummyRes.ok)
    host:tick_frames(rt, 90, Config.FIXED_DT)

    local dummyChar = host:get_character(dummyRes.dummyId)
    assert.is_true(dummyChar.controller.states.EggyRush)
    assert.is_false(dummyChar.controller.states.EggyLiftStart)
    assert.is_false(dummyChar.controller.liftedEnabled)

    local snap = rt:get_room_snapshot()
    assert.is_true(#snap.ai.botIds >= 1)
    for _, botUid in ipairs(snap.ai.botIds) do
      local botChar = host:get_character(botUid)
      assert.is_true(botChar.controller.states.EggyRush)
      assert.is_false(botChar.controller.states.EggyLiftStart)
      assert.is_false(botChar.controller.liftedEnabled)
    end
  end)

  it("30Hz 步进 5s 后出生保护自动过期并关闭保护菲涅尔", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 9 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("p1", "Alice")
    CombatTestHelpers.skip_tutorial(rt, "p1")
    host:tick_frames(rt, 149, 1 / 30)
    local char = host:get_character("p1")
    assert.are.equal("protected", char.fresnel.mode)
    assert.is_true(char.fresnel.intensity > 0)

    host:advance(1 / 30)
    rt:on_step(1 / 30)
    assert.are.equal("none", char.fresnel.mode)
    assert.are.equal(0, char.fresnel.intensity)
    assert.are.equal(0.0, char.attrs.B_ProtectedEnd)
    assert.are.equal(0.0, char.attrs.B_InvulnerableEnd)
  end)

  it("30Hz 主循环单帧最多追 2 步且不重放溢出债务", function()
    local host = FakeHost.new({ start_time = 0.0 })
    local rt = Runtime.new(host.ports)

    host:step(rt, 1.0)
    assert.are.equal(2, rt:get_room_snapshot().tick)

    host:step(rt, 0.001)
    assert.are.equal(2, rt:get_room_snapshot().tick)
  end)

  it("Alive 离房或掉线立即销毁 Character并清理会话且不计入任何人的击杀数 (R-053)", function()
    local host = FakeHost.new({ start_time = 2.0, seed = 11 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("p1", "Alice")
    rt:on_player_join("p2", "Bob")
    assert.are.equal(2, rt:get_room_snapshot().counts.players)

    rt:on_player_leave("p1")
    assert.is_nil(host:get_character("p1"))
    assert.is_nil(rt:get_player_snapshot("p1"))
    assert.are.equal(1, rt:get_room_snapshot().counts.players)
    assert.are.equal(0, rt:get_player_snapshot("p2").killCount)

    local destroyed = host:get_destroyed_history()
    assert.are.equal(1, #destroyed)
    assert.are.equal("p1", destroyed[1].userId)

    rt:on_player_leave("p1")
    assert.are.equal(1, #host:get_destroyed_history())
  end)

  it("Runtime 与全部服务端协作层严格仅经五领域分组子端口访问宿主，且 FakeHost 控制句柄与纯端口表彻底分离 (#140/#142)", function()
    local fake = FakeHost.new({ start_time = 5.0, seed = 140 })
    assert.is_nil(getmetatable(fake.ports))
    assert.is_nil(getmetatable(fake))
    assert.is_nil(fake.now)
    assert.is_nil(fake.ports.now)
    assert.has_error(function()
      Runtime.new(fake)
    end)

    local strictGroupedHost = setmetatable({
      clock = fake.ports.clock,
      world = fake.ports.world,
      net = fake.ports.net,
      storage = fake.ports.storage,
      platform = fake.ports.platform,
    }, {
      __index = function(_, key)
        error("Runtime/协作层禁止访问顶层扁平宿主键: " .. tostring(key))
      end,
    })

    local rt = Runtime.new(strictGroupedHost, { aiEnabled = true, targetPopulation = 4 })
    rt:on_player_join("u1", "Alice")
    rt:on_player_join("u2", "Bob")

    local gmIce = rt:on_gm_command("u1", { action = "spawn_ice", kind = "rare" }, true)
    assert.is_true(gmIce.ok)
    local gmDummy = rt:on_gm_command("u1", { action = "spawn_dummy", preset = "normal" }, true)
    assert.is_true(gmDummy.ok)
    local gmItem = rt:on_gm_command("u1", { action = "give_held_item", itemId = Config.HELD_ITEM.TELEPORT }, true)
    assert.is_true(gmItem.ok)

    local useRes = rt:on_intent("u1", { kind = Config.INTENT_KIND.USE_HELD_ITEM, dir = { x = 1, z = 0 } })
    assert.is_true(useRes.used)

    local buyRes = rt:on_purchase_completed("u1", Config.GOODS_ID.PERM_LV, 1, "tx_strict_1")
    assert.is_true(buyRes.ok)

    fake:tick_frames(rt, 95, 1 / 30)
    assert.is_true(rt:get_room_snapshot().tick >= 95)

    local resetRes = rt:on_gm_command("u1", { action = "reset_sandbox" }, true)
    assert.is_true(resetRes.ok)
    rt:on_player_leave("u2")
    local closeRes = rt:on_close()
    assert.is_not_nil(closeRes.economy)
    assert.are.equal(1, closeRes.economy.savedCount)
  end)
end)

describe("blade100 runtime room snapshot (read-only)", function()
  it("统一房间快照覆盖 tick、时间、真人/AI 蛋仔/假人/未阵亡计数、冰块、掉落物与榜首标识", function()
    local host = FakeHost.new({ start_time = 12.5, seed = 14301 })
    local rt = Runtime.new(host.ports, { aiEnabled = true, targetPopulation = 3, maxBots = 8 })

    local emptySnap = rt:get_room_snapshot()
    assert.are.equal(0, emptySnap.tick)
    assert.is_near(12.5, emptySnap.now, 1e-9)
    assert.is_nil(emptySnap.leaderUserId)
    assert.are.equal(0, emptySnap.counts.players)
    assert.are.equal(0, emptySnap.counts.bots)
    assert.are.equal(0, emptySnap.counts.dummies)
    assert.are.equal(0, emptySnap.counts.totalEntities)
    assert.are.equal(0, emptySnap.counts.alive)
    assert.are.equal(0, emptySnap.counts.alivePlayers)
    assert.are.equal(0, emptySnap.counts.aliveBots)
    assert.are.equal(0, emptySnap.counts.aliveDummies)
    assert.are.equal(0, emptySnap.counts.iceBlocks)
    assert.are.equal(0, emptySnap.counts.worldDrops)
    assert.is_true(emptySnap.ai.enabled)
    assert.are.equal(3, emptySnap.ai.targetPopulation)
    assert.are.equal(8, emptySnap.ai.maxBots)
    assert.are.equal(0, emptySnap.ai.botCount)
    assert.are.same({}, emptySnap.ai.botIds)
    assert.is_nil(rt:get_player_snapshot("missing_user"))

    rt:on_player_join("p1", "Alice")
    rt:on_intent("p1", { kind = Config.INTENT_KIND.SKIP_TUTORIAL })
    local dummyRes = rt:on_gm_command("p1", { action = "spawn_dummy", preset = "normal" }, true)
    assert.is_true(dummyRes.ok)
    local iceRes = rt:on_gm_command("p1", { action = "spawn_ice", kind = "rare" }, true)
    assert.is_true(iceRes.ok)
    local afterIceSnap = rt:get_room_snapshot()
    assert.is_not_nil(afterIceSnap.iceBlocks[iceRes.iceId])
    assert.are.equal(Config.ICE_KIND.RARE, afterIceSnap.iceBlocks[iceRes.iceId].kind)
    assert.is_true(afterIceSnap.iceBlocks[iceRes.iceId].gmSpawned)
    assert.are.equal(1, afterIceSnap.counts.iceBlocks)

    assert.is_true(rt:on_gm_command("p1", { action = "add_kill" }, true).ok)
    assert.is_true(rt:on_gm_command("p1", { action = "add_kill" }, true).ok)

    host:tick_frames(rt, 90, 1 / 30)

    local snap = rt:get_room_snapshot()
    assert.are.equal(90, snap.tick)
    assert.is_near(host.ports.clock.now(), snap.now, 1e-9)
    assert.are.equal("p1", snap.leaderUserId)
    assert.are.equal(1, snap.counts.players)
    assert.are.equal(2, snap.counts.bots)
    assert.are.equal(1, snap.counts.dummies)
    assert.are.equal(4, snap.counts.totalEntities)
    assert.are.equal(4, snap.counts.alive)
    assert.are.equal(1, snap.counts.alivePlayers)
    assert.are.equal(2, snap.counts.aliveBots)
    assert.are.equal(1, snap.counts.aliveDummies)
    assert.is_true(snap.counts.iceBlocks >= 1)

    local p1Snap = snap.players["p1"]
    assert.is_not_nil(p1Snap)
    assert.are.equal("player", p1Snap.kind)
    assert.is_false(p1Snap.isBot)
    assert.is_false(p1Snap.isDummy)
    assert.is_nil(p1Snap.patrolEnabled)
    assert.are.equal("Alice", p1Snap.name)
    assert.are.equal(Config.PLAYER_STATE.ALIVE, p1Snap.state)
    assert.is_true(p1Snap.isAlive)
    assert.is_true(p1Snap.isLeader)
    assert.are.equal(2, p1Snap.killCount)
    assert.are.equal(Config.BASE_BLADE_COUNT, p1Snap.bladeCount)
    assert.are.equal(Config.BASE_BLADE_COUNT, p1Snap.aliveBladeCount)
    assert.are.equal(Config.BASE_MAX_HEALTH, p1Snap.maxHealth)

    local singleP1 = rt:get_player_snapshot("p1")
    assert.are.same(p1Snap, singleP1)

    local dummySnap = snap.players[dummyRes.dummyId]
    assert.is_not_nil(dummySnap)
    assert.are.equal("dummy", dummySnap.kind)
    assert.is_true(dummySnap.isDummy)
    assert.is_false(dummySnap.isBot)
    assert.is_false(dummySnap.patrolEnabled)

    assert.are.equal(2, snap.ai.botCount)
    assert.are.equal(2, #snap.ai.botIds)
    for _, botUid in ipairs(snap.ai.botIds) do
      local botPlayerSnap = snap.players[botUid]
      local botAiSnap = snap.ai.bots[botUid]
      assert.is_not_nil(botPlayerSnap)
      assert.are.equal("bot", botPlayerSnap.kind)
      assert.is_true(botPlayerSnap.isBot)
      assert.is_not_nil(botAiSnap)
      assert.are.equal(botUid, botAiSnap.userId)
      assert.is_string(botAiSnap.tier)
      assert.is_string(botAiSnap.archetype)
      assert.is_string(botAiSnap.currentIntent)
      assert.is_number(botAiSnap.climbPhase)
      assert.is_boolean(botAiSnap.lastClimbEnabled)
      assert.is_boolean(botAiSnap.climbGateOpen)
      assert.is_number(botAiSnap.gapPhase)
    end
  end)

  it("快照完整保真 ADR-0002 五类独立战斗状态、掉落物、阵亡快照与支付暂停状态", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 14302 })
    local rt = Runtime.new(host.ports, { aiEnabled = false })

    rt:on_player_join("p1", "Alice")
    rt:on_player_join("p2", "Bob")
    CombatTestHelpers.skip_tutorial(rt, "p1")
    CombatTestHelpers.skip_tutorial(rt, "p2")

    local spawnSnap = rt:get_player_snapshot("p1")
    assert.is_true(spawnSnap.isProtected)
    assert.is_false(spawnSnap.isInvulnerable)
    assert.is_false(spawnSnap.isStunned)
    assert.is_false(spawnSnap.isSlowed)
    assert.is_false(spawnSnap.isSpeedBoosted)

    host:tick_frames(rt, 155, 1 / 30)
    host:set_player_position("p1", 0.0, 0.0, 30.0)
    host:set_player_position("p2", 4.0, 0.0, 30.0)

    assert.is_true(rt:on_gm_command("p1", { action = "give_held_item", itemId = Config.HELD_ITEM.SPEED_BOOST }, true).ok)
    assert.is_true(rt:on_intent("p1", { kind = Config.INTENT_KIND.USE_HELD_ITEM }).used)
    assert.is_true(rt:on_gm_command("p1", { action = "give_held_item", itemId = Config.HELD_ITEM.INVULNERABLE_SHIELD }, true).ok)
    assert.is_true(rt:on_intent("p1", { kind = Config.INTENT_KIND.USE_HELD_ITEM }).used)

    local invSnap = rt:get_player_snapshot("p1")
    assert.is_true(invSnap.isInvulnerable)
    assert.is_true(invSnap.isSpeedBoosted)
    assert.is_false(invSnap.isProtected)
    assert.is_false(invSnap.isStunned)
    assert.is_false(invSnap.isSlowed)

    assert.is_true(rt:on_gm_command("p1", { action = "give_held_item", itemId = Config.HELD_ITEM.SNOWBALL }, true).ok)
    assert.is_true(rt:on_intent("p1", { kind = Config.INTENT_KIND.USE_HELD_ITEM }).used)
    assert.is_true(rt:on_gm_command("p1", { action = "give_held_item", itemId = Config.HELD_ITEM.FLASHBANG }, true).ok)
    assert.is_true(rt:on_intent("p1", { kind = Config.INTENT_KIND.USE_HELD_ITEM }).used)

    local ctrlSnap = rt:get_player_snapshot("p2")
    assert.is_true(ctrlSnap.isSlowed)
    assert.is_true(ctrlSnap.isStunned)
    assert.is_false(ctrlSnap.isInvulnerable)
    assert.is_false(ctrlSnap.isProtected)

    assert.is_true(rt:on_gm_command("p2", { action = "upgrade_stat", stat = "lv" }, true).ok)
    assert.is_true(rt:on_gm_command("p2", { action = "upgrade_stat", stat = "lv" }, true).ok)
    assert.is_true(rt:on_gm_command("p2", { action = "give_held_item", itemId = Config.HELD_ITEM.TELEPORT }, true).ok)
    assert.is_true(rt:on_gm_command("p2", { action = "kill_self" }, true).ok)
    local pauseRes = rt:on_intent("p2", { kind = Config.INTENT_KIND.PAUSE_RESPAWN_TIMER, goodsId = Config.GOODS_ID.KEEP_RESPAWN })
    assert.is_true(pauseRes.ok)

    local roomSnap = rt:get_room_snapshot()
    assert.are.equal(2, roomSnap.counts.players)
    assert.are.equal(1, roomSnap.counts.alivePlayers)
    local deadP2 = roomSnap.players["p2"]
    assert.are.equal(Config.PLAYER_STATE.DEAD, deadP2.state)
    assert.is_false(deadP2.isAlive)
    assert.is_true(deadP2.respawnPaused)
    assert.is_true(deadP2.respawnRemain > 0)
    assert.is_not_nil(deadP2.deathSnapshot)
    assert.are.equal(2, deadP2.deathSnapshot.runStats.lv)
    assert.are.equal(Config.HELD_ITEM.TELEPORT, deadP2.deathSnapshot.heldItem)
    assert.is_nil(deadP2.deathSnapshot.killStreak)
    assert.is_nil(deadP2.deathSnapshot.isRedName)

    assert.is_true(rt:on_gm_command("p1", { action = "max_all_stats" }, true).ok)
    local iceRes = rt:on_gm_command("p1", { action = "spawn_ice", kind = "rare" }, true)
    assert.is_true(iceRes.ok)
    local iceSnap = rt:get_room_snapshot().iceBlocks[iceRes.iceId]
    assert.is_not_nil(iceSnap)
    host:set_player_position("p1", iceSnap.x - 2.0, iceSnap.y, iceSnap.z)
    local sawDrop = false
    for _ = 1, 180 do
      host:tick_frames(rt, 1, 1 / 30)
      local s = rt:get_room_snapshot()
      if s.counts.worldDrops > 0 then
        local dropId, drop = next(s.worldDrops)
        assert.is_not_nil(drop)
        assert.are.equal("ice", drop.source)
        assert.is_string(drop.rewardKind)
        assert.is_string(drop.rewardId)
        assert.is_number(drop.unlockAt)
        assert.is_number(drop.expireAt)
        local origRewardId = drop.rewardId
        drop.rewardId = "corrupted_reward"
        assert.are.equal(origRewardId, rt:get_room_snapshot().worldDrops[dropId].rewardId)
        sawDrop = true
        break
      end
    end
    assert.is_true(sawDrop)
  end)

  it("篡改房间快照与单玩家快照中的任何嵌套字段均不会污染 Runtime 内部状态", function()
    local host = FakeHost.new({ start_time = 5.0, seed = 14303 })
    local rt = Runtime.new(host.ports, { aiEnabled = true, targetPopulation = 2 })

    rt:on_player_join("p1", "Alice")
    assert.is_true(rt:on_gm_command("p1", { action = "upgrade_stat", stat = "lv" }, true).ok)
    assert.is_true(rt:on_gm_command("p1", { action = "spawn_ice", kind = "rare" }, true).ok)
    host:tick_frames(rt, 65, 1 / 30)
    assert.is_true(rt:on_gm_command("p1", { action = "kill_self" }, true).ok)

    local snap1 = rt:get_room_snapshot()
    local origTick = snap1.tick
    local origPlayerCount = snap1.counts.players
    local origBotCount = snap1.counts.bots
    local origIceCount = snap1.counts.iceBlocks
    local origBotId = snap1.ai.botIds[1]
    assert.is_not_nil(origBotId)
    local origBotTier = snap1.ai.bots[origBotId].tier
    local firstIceId = next(snap1.iceBlocks)
    assert.is_not_nil(firstIceId)
    local origIceHp = snap1.iceBlocks[firstIceId].hp

    snap1.tick = 99999
    snap1.counts.players = 999
    snap1.counts.bots = 999
    snap1.players["p1"].health = -999
    snap1.players["p1"].killCount = 777
    snap1.players["p1"].blades[1] = -123
    snap1.players["p1"].stats.maxHealth = 1
    snap1.players["p1"].runStats.lv = 99
    snap1.players["p1"].permStats.lv = 99
    snap1.players["p1"].deathSnapshot.runStats.lv = 88
    snap1.players["p1"].deathSnapshot.pos.x = 9999
    snap1.players["injected"] = { userId = "injected" }
    snap1.iceBlocks[firstIceId].hp = 0
    snap1.ai.botIds[1] = "corrupted_bot"
    snap1.ai.bots[origBotId].tier = "corrupted_tier"

    local snap2 = rt:get_room_snapshot()
    assert.are.equal(origTick, snap2.tick)
    assert.are.equal(origPlayerCount, snap2.counts.players)
    assert.are.equal(origBotCount, snap2.counts.bots)
    assert.are.equal(origIceCount, snap2.counts.iceBlocks)
    assert.is_nil(snap2.players["injected"])
    assert.are.equal(0, snap2.players["p1"].killCount)
    assert.are.equal(1, snap2.players["p1"].deathSnapshot.runStats.lv)
    assert.are_not.equal(9999, snap2.players["p1"].deathSnapshot.pos.x)
    assert.are.equal(0, snap2.players["p1"].permStats.lv)
    assert.are.equal(origIceHp, snap2.iceBlocks[firstIceId].hp)
    assert.are.equal(origBotId, snap2.ai.botIds[1])
    assert.are.equal(origBotTier, snap2.ai.bots[origBotId].tier)
  end)

  it("30Hz 常规步进热路径不调用快照构造，仅在显式查询时按需生成", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 14304 })
    local rt = Runtime.new(host.ports, { aiEnabled = true, targetPopulation = 4 })
    rt:on_player_join("p1", "Alice")

    local snapCalls = 0
    local origRoomSnap = rt.get_room_snapshot
    local origPlayerSnap = rt.get_player_snapshot
    rt.get_room_snapshot = function(self)
      snapCalls = snapCalls + 1
      return origRoomSnap(self)
    end
    rt.get_player_snapshot = function(self, uid)
      snapCalls = snapCalls + 1
      return origPlayerSnap(self, uid)
    end

    host:tick_frames(rt, 120, 1 / 30)
    assert.are.equal(0, snapCalls)

    local snap = rt:get_room_snapshot()
    assert.are.equal(1, snapCalls)
    assert.are.equal(120, snap.tick)
    assert.are.equal(3, snap.counts.bots)
  end)

  it("Runtime:spawn_bot 返回只读快照副本，篡改返回表字段不会影响 Runtime 内部状态", function()
    local host = FakeHost.new({ start_time = 10.0, seed = 14305 })
    local rt = Runtime.new(host.ports, { aiEnabled = true, targetPopulation = 0, maxBots = 1 })

    local botSnap = rt:spawn_bot({ tier = "elite", archetype = "hunter" })
    assert.is_not_nil(botSnap)
    assert.is_true(botSnap.isBot)
    assert.are.equal("bot", botSnap.kind)
    assert.are.equal("elite", botSnap.botTier)
    assert.are.equal("hunter", botSnap.botArchetype)

    local origHealth = botSnap.health
    local origLv = botSnap.runStats.lv
    local origBlade1 = botSnap.blades[1]
    local origProtectedEnd = botSnap.protectedEnd

    botSnap.health = 1
    botSnap.heldItem = Config.HELD_ITEM.TELEPORT
    botSnap.protectedEnd = 0.0
    botSnap.slowEnd = 999.0
    botSnap.stunEnd = 999.0
    botSnap.killStreak = 12
    botSnap.isRedName = true
    botSnap.runStats.lv = 20
    botSnap.stats.maxHealth = 9999
    botSnap.blades[1] = 0

    local liveSnap = rt:get_player_snapshot(botSnap.userId)
    assert.is_not_nil(liveSnap)
    assert.are.equal(origHealth, liveSnap.health)
    assert.are.equal("", liveSnap.heldItem)
    assert.is_near(origProtectedEnd, liveSnap.protectedEnd, 1e-9)
    assert.are.equal(0.0, liveSnap.slowEnd)
    assert.are.equal(0.0, liveSnap.stunEnd)
    assert.are.equal(0, liveSnap.killStreak)
    assert.is_false(liveSnap.isRedName)
    assert.are.equal(origLv, liveSnap.runStats.lv)
    assert.are.equal(origBlade1, liveSnap.blades[1])

    local blocked, reason = rt:spawn_bot({ tier = "standard" })
    assert.is_nil(blocked)
    assert.is_string(reason)
  end)
end)
