local Config = require("common.kernel.api").Config
local Stats = require("common.kernel.api").Stats
local Rng = require("server.core.api").Rng
local SpatialGrid = require("server.core.api").SpatialGrid
local AiConfig = require("server.ai_bots.ai_config")
local ArenaBotBrain = require("server.ai_bots.arena_bot_brain")

local INTENT = AiConfig.INTENT

local function make_player(opts)
  opts = opts or {}
  local perm = Stats.copy_stats(opts.permStats, Config.MAX_PERM_STEPS)
  local run = Stats.copy_stats(opts.runStats)
  local isSlowed = (opts.slowEnd or 0.0) > (opts.now or 0.0)
  local st = Stats.compute(perm, run, isSlowed)
  local blades = {}
  if opts.blades then
    for i = 1, #opts.blades do
      blades[i] = opts.blades[i]
    end
  else
    for i = 1, st.bladeCount do
      blades[i] = st.bladeMaxDur
    end
  end
  return {
    userId = opts.userId or "__bot_1",
    displayName = opts.displayName or "测试蛋仔",
    isBot = opts.isBot ~= false,
    state = opts.state or Config.PLAYER_STATE.ALIVE,
    permStats = perm,
    runStats = run,
    stats = st,
    blades = blades,
    health = opts.health ~= nil and opts.health or st.maxHealth,
    heldItem = opts.heldItem or "",
    invulnerableEnd = opts.invulnerableEnd or 0.0,
    stunEnd = opts.stunEnd or 0.0,
    slowEnd = opts.slowEnd or 0.0,
    reforgeEnd = opts.reforgeEnd or 0.0,
  }
end

local function make_snap(player, x, z, y)
  local rOut = Config.BODY_RADIUS + (player.stats and player.stats.bladeLength or Config.BASE_BLADE_LENGTH)
  return {
    userId = player.userId,
    player = player,
    x = x or 0.0,
    y = y or Config.SPAWN_DEFAULT_Y,
    z = z or 0.0,
    rOut = rOut,
  }
end

local function make_world(opts)
  opts = opts or {}
  local playerGrid = SpatialGrid.rebuild_snapshots(SpatialGrid.new(), opts.snaps or {})
  local iceGrid = SpatialGrid.new()
  for _, block in ipairs(opts.iceBlocks or {}) do
    SpatialGrid.add(iceGrid, block)
  end
  local dropGrid = SpatialGrid.new()
  for _, drop in pairs(opts.worldDrops or {}) do
    SpatialGrid.add(dropGrid, drop)
  end
  return {
    playerGrid = playerGrid,
    iceGrid = iceGrid,
    dropGrid = dropGrid,
    worldDrops = opts.worldDrops or {},
    leaderInfo = opts.leaderInfo,
  }
end

describe("ArenaBotBrain deep module surface & observable intent decisions", function()
  it("深模块窄接口：仅暴露 create_state 与 decide，内部缓冲与阶段函数不泄露", function()
    local exported = {}
    for k in pairs(ArenaBotBrain) do
      exported[#exported + 1] = k
    end
    table.sort(exported)
    assert.are.same({ "create_state", "decide" }, exported)
  end)

  it("0 刀/残血遇近敌时决策 Flee；优势满刀遇残血弱敌时决策 Engage；同种子确定性一致", function()
    local now = 20.0
    local rng1 = Rng.new(1001)
    local rng2 = Rng.new(1001)

    local botWeak = make_player({ userId = "__bot_flee", health = 40, blades = { 0, 0, 0 } })
    local enemyStrong = make_player({ userId = "p1", runStats = { lv = 2, cnt = 1 }, health = 100 })
    local botWeakSnap = make_snap(botWeak, 0.0, 0.0)
    local worldDanger = make_world({
      snaps = { botWeakSnap, make_snap(enemyStrong, 10.0, 0.0) },
      iceBlocks = { { id = 1, kind = Config.ICE_KIND.NORMAL, x = -8.0, z = 0.0, hp = 30, maxHp = 30 } },
    })

    local st1 = ArenaBotBrain.create_state("__bot_flee", "standard", "brawler", rng1)
    local st2 = ArenaBotBrain.create_state("__bot_flee", "standard", "brawler", rng2)
    local d1 = ArenaBotBrain.decide(botWeakSnap, st1, worldDanger, now, 0, rng1)
    local d2 = ArenaBotBrain.decide(botWeakSnap, st2, worldDanger, now, 0, rng2)
    assert.are.equal(INTENT.FLEE, d1.intent)
    assert.are.equal(d1.intent, d2.intent)
    assert.is_near(d1.moveX, d2.moveX, 1e-12)
    assert.is_near(d1.moveZ, d2.moveZ, 1e-12)

    local botStrong = make_player({
      userId = "__bot_eng",
      runStats = { lv = 5, cnt = 3, len = 2 },
      health = 100,
    })
    local weakEnemy = make_player({ userId = "p_weak", health = 25, blades = { 0, 0, 0 } })
    local botStrongSnap = make_snap(botStrong, 0.0, 0.0)
    local worldKill = make_world({
      snaps = { botStrongSnap, make_snap(weakEnemy, 8.0, 0.0) },
    })
    local stEng = ArenaBotBrain.create_state("__bot_eng", "elite", "brawler", Rng.new(1002))
    local outEng = ArenaBotBrain.decide(botStrongSnap, stEng, worldKill, now, 0, Rng.new(1002))
    assert.are.equal(INTENT.ENGAGE, outEng.intent)
  end)

  it("附近存在安全世界掉落物时优先 LootOrb；空旷无目标时兜底 Roam", function()
    local now = 20.0
    local rng = Rng.new(1003)

    local bot = make_player({ userId = "__bot_scav", health = 100, blades = { 10, 0, 0 } })
    local botSnap = make_snap(bot, 0.0, 0.0)
    local worldDrop = make_world({
      snaps = { botSnap },
      iceBlocks = { { id = 1, kind = Config.ICE_KIND.NORMAL, x = 22.0, z = 0.0, hp = 30, maxHp = 30 } },
      worldDrops = {
        drop1 = { id = "drop1", x = 5.0, z = 0.0, expireAt = now + 20.0 },
      },
    })
    local stLoot = ArenaBotBrain.create_state("__bot_scav", "standard", "scavenger", rng)
    local outLoot = ArenaBotBrain.decide(botSnap, stLoot, worldDrop, now, 0, rng)
    assert.are.equal(INTENT.LOOT_DROP, outLoot.intent)

    local worldEmpty = make_world({ snaps = { botSnap } })
    local stRoam = ArenaBotBrain.create_state("__bot_roam", "standard", "farmer", rng)
    local outRoam = ArenaBotBrain.decide(botSnap, stRoam, worldEmpty, now, 0, rng)
    assert.are.equal(INTENT.ROAM, outRoam.intent)
  end)

  it("standard 残刀持 Potion 比无药更敢保留战意，novice 不折算恢复药战力", function()
    local now = 20.0
    local enemy = make_player({ userId = "p_mid", health = 80, blades = { 15, 15, 0 } })
    local enemySnap = make_snap(enemy, 10.0, 0.0)

    local botNoPot = make_player({
      userId = "__bot_np",
      runStats = { lv = 4, cnt = 2 },
      health = 50,
      blades = { 10, 0, 0, 0, 0 },
      heldItem = "",
    })
    local botWithPot = make_player({
      userId = "__bot_wp",
      runStats = { lv = 4, cnt = 2 },
      health = 50,
      blades = { 10, 0, 0, 0, 0 },
      heldItem = Config.HELD_ITEM.POTION,
    })

    local snapNoPot = make_snap(botNoPot, 0.0, 0.0)
    local snapWithPot = make_snap(botWithPot, 0.0, 0.0)

    local worldNoPot = make_world({ snaps = { snapNoPot, enemySnap } })
    local worldWithPot = make_world({ snaps = { snapWithPot, enemySnap } })

    local stStdNo = ArenaBotBrain.create_state("__bot_np", "standard", "brawler", Rng.new(111))
    local stStdYes = ArenaBotBrain.create_state("__bot_wp", "standard", "brawler", Rng.new(111))
    local outStdNo = ArenaBotBrain.decide(snapNoPot, stStdNo, worldNoPot, now, 0, Rng.new(111))
    local outStdYes = ArenaBotBrain.decide(snapWithPot, stStdYes, worldWithPot, now, 0, Rng.new(111))

    assert.are.equal(INTENT.FLEE, outStdNo.intent)
    assert.are.equal(INTENT.ENGAGE, outStdYes.intent)

    local stNovNo = ArenaBotBrain.create_state("__bot_np", "novice", "brawler", Rng.new(111))
    local stNovYes = ArenaBotBrain.create_state("__bot_wp", "novice", "brawler", Rng.new(111))
    local outNovNo = ArenaBotBrain.decide(snapNoPot, stNovNo, worldNoPot, now, 0, Rng.new(111))
    local outNovYes = ArenaBotBrain.decide(snapWithPot, stNovYes, worldWithPot, now, 0, Rng.new(111))
    assert.are.equal(INTENT.FLEE, outNovNo.intent)
    assert.are.equal(INTENT.FLEE, outNovYes.intent)
  end)
end)

describe("ArenaBotBrain hysteresis, shield rule (R-066) & held items (R-067)", function()
  it("Hysteresis 防抖：微小分差变化不来回切意图，但 0 刀/Flee 紧急情况可立即打破最小保持期", function()
    local rng = Rng.new(101)
    local aiState = ArenaBotBrain.create_state("__bot_hyst", "standard", "farmer", rng)

    local bot = make_player({ userId = "__bot_hyst", health = 100 })
    local botSnap = make_snap(bot, 0.0, 0.0)

    local worldIce = make_world({
      snaps = { botSnap },
      iceBlocks = { { id = 1, kind = Config.ICE_KIND.NORMAL, x = 8.0, z = 0.0, hp = 30, maxHp = 30 } },
    })
    local out1 = ArenaBotBrain.decide(botSnap, aiState, worldIce, 10.0, 0, rng)
    assert.are.equal(INTENT.FARM_ICE, out1.intent)

    local worldIceAndFarDrop = make_world({
      snaps = { botSnap },
      iceBlocks = { { id = 1, kind = Config.ICE_KIND.NORMAL, x = 8.0, z = 0.0, hp = 30, maxHp = 30 } },
      worldDrops = { drop1 = { id = "drop1", x = 22.0, z = 0.0, expireAt = 30.0 } },
    })
    local out2 = ArenaBotBrain.decide(botSnap, aiState, worldIceAndFarDrop, 10.2, 0, rng)
    assert.are.equal(INTENT.FARM_ICE, out2.intent)

    bot.blades = { 0, 0, 0 }
    local strongEnemy = make_player({ userId = "p_boss", runStats = { lv = 4, cnt = 2 }, health = 100 })
    local enemySnap = make_snap(strongEnemy, 8.0, 0.0)
    local worldDanger = make_world({
      snaps = { botSnap, enemySnap },
      iceBlocks = { { id = 1, kind = Config.ICE_KIND.NORMAL, x = -8.0, z = 0.0, hp = 30, maxHp = 30 } },
    })
    local out3 = ArenaBotBrain.decide(botSnap, aiState, worldDanger, 10.3, 0, rng)
    assert.are.equal(INTENT.FLEE, out3.intent)
  end)

  it("R-066：自身无敌罩剩余 > 0.8s 时禁战并转向发育；<= 0.8s 时恢复评估战斗意图", function()
    local now = 30.0
    local rng = Rng.new(202)

    local bot = make_player({
      userId = "__bot_shield",
      runStats = { lv = 6, cnt = 3, len = 2 },
      health = 100,
      invulnerableEnd = now + 3.0,
    })
    local weakEnemy = make_player({
      userId = "p_leader",
      health = 20,
      blades = { 0, 0, 0 },
    })
    local botSnap = make_snap(bot, 0.0, 0.0)
    local enemySnap = make_snap(weakEnemy, 9.0, 0.0)

    local worldWithIce = make_world({
      snaps = { botSnap, enemySnap },
      iceBlocks = { { id = 1, kind = Config.ICE_KIND.NORMAL, x = -10.0, z = 0.0, hp = 30, maxHp = 30 } },
      leaderInfo = { userId = "p_leader", player = weakEnemy, x = 9.0, z = 0.0 },
    })

    local aiState = ArenaBotBrain.create_state("__bot_shield", "elite", "hunter", rng)
    local outShielded = ArenaBotBrain.decide(botSnap, aiState, worldWithIce, now, 0, rng)
    assert.is_true(outShielded.intent == INTENT.FARM_ICE or outShielded.intent == INTENT.LOOT_DROP)

    bot.invulnerableEnd = now + 0.5
    local worldFightOnly = make_world({
      snaps = { botSnap, enemySnap },
      leaderInfo = { userId = "p_leader", player = weakEnemy, x = 9.0, z = 0.0 },
    })
    local outPreEnd = ArenaBotBrain.decide(botSnap, aiState, worldFightOnly, now + 1.0, 0, rng)
    assert.are.equal(INTENT.ENGAGE, outPreEnd.intent)
  end)

  it("R-067：Potion 在残血/残刀遇敌触发，满血满刀不空喝", function()
    local now = 40.0
    local rng = Rng.new(301)

    local bot = make_player({
      userId = "__bot_pot",
      runStats = { cnt = 2 },
      health = 100,
      heldItem = Config.HELD_ITEM.POTION,
    })
    local enemy = make_player({ userId = "p_e1", health = 100 })
    local botSnap = make_snap(bot, 0.0, 0.0)
    local enemySnap = make_snap(enemy, 10.0, 0.0)
    local world = make_world({ snaps = { botSnap, enemySnap } })

    local aiState = ArenaBotBrain.create_state("__bot_pot", "elite", "brawler", rng)

    local outFull = ArenaBotBrain.decide(botSnap, aiState, world, now, 0, rng)
    assert.is_false(outFull.castItem)

    bot.health = 20
    local outLowHp = ArenaBotBrain.decide(botSnap, aiState, world, now + 1.0, 0, rng)
    assert.is_true(outLowHp.castItem)

    bot.health = 100
    bot.blades = { 10, 0, 0, 0, 0 }
    local outLowBlade = ArenaBotBrain.decide(botSnap, aiState, world, now + 2.0, 0, rng)
    assert.is_true(outLowBlade.castItem)
  end)

  it("R-067：Flashbang 不对无敌敌空放，范围内有非无敌敌时正常触发", function()
    local now = 50.0
    local rng = Rng.new(302)

    local bot = make_player({
      userId = "__bot_fb",
      health = 100,
      heldItem = Config.HELD_ITEM.FLASHBANG,
    })
    local shieldedEnemy = make_player({
      userId = "p_sh",
      health = 100,
      invulnerableEnd = now + 5.0,
    })
    local botSnap = make_snap(bot, 0.0, 0.0)
    local enemySnap = make_snap(shieldedEnemy, 10.0, 0.0)
    local world = make_world({ snaps = { botSnap, enemySnap } })

    local aiState = ArenaBotBrain.create_state("__bot_fb", "standard", "brawler", rng)

    local outShielded = ArenaBotBrain.decide(botSnap, aiState, world, now, 0, rng)
    assert.is_false(outShielded.castItem)

    shieldedEnemy.invulnerableEnd = 0.0
    local outVuln = ArenaBotBrain.decide(botSnap, aiState, world, now + 1.0, 0, rng)
    assert.is_true(outVuln.castItem)
  end)

  it("R-067：Snowball 用于留人/风筝非无敌未减速敌人，且不对无敌敌空放", function()
    local now = 60.0
    local rng = Rng.new(303)

    local bot = make_player({
      userId = "__bot_sb",
      health = 100,
      heldItem = Config.HELD_ITEM.SNOWBALL,
    })
    local enemy = make_player({
      userId = "p_run",
      health = 100,
      invulnerableEnd = now + 5.0,
    })
    local botSnap = make_snap(bot, 0.0, 0.0)
    local enemySnap = make_snap(enemy, 14.0, 0.0)
    local world = make_world({ snaps = { botSnap, enemySnap } })

    local aiState = ArenaBotBrain.create_state("__bot_sb", "standard", "brawler", rng)

    local outShielded = ArenaBotBrain.decide(botSnap, aiState, world, now, 0, rng)
    assert.is_false(outShielded.castItem)

    enemy.invulnerableEnd = 0.0
    local outSnow = ArenaBotBrain.decide(botSnap, aiState, world, now + 1.0, 0, rng)
    assert.is_true(outSnow.castItem)
  end)

  it("R-067：Teleport 在 Flee 危急时触发，且逃生方向远离边界不撞墙", function()
    local now = 70.0
    local rng = Rng.new(304)

    local bot = make_player({
      userId = "__bot_tp",
      health = 45,
      blades = { 0, 0, 0 },
      heldItem = Config.HELD_ITEM.TELEPORT,
    })
    local strongEnemy = make_player({
      userId = "p_strong",
      runStats = { lv = 5, cnt = 2 },
      health = 100,
    })
    local botSnap = make_snap(bot, 194.0, 0.0)
    local enemySnap = make_snap(strongEnemy, 189.0, 0.0)
    local world = make_world({ snaps = { botSnap, enemySnap } })

    local aiState = ArenaBotBrain.create_state("__bot_tp", "standard", "farmer", rng)
    local out = ArenaBotBrain.decide(botSnap, aiState, world, now, 0, rng)

    assert.are.equal(INTENT.FLEE, out.intent)
    assert.is_true(out.castItem)
    local len = math.sqrt(out.castDirX * out.castDirX + out.castDirZ * out.castDirZ)
    assert.is_near(1.0, len, 1e-4)
    local landingX = botSnap.x + out.castDirX * Config.TELEPORT_DISTANCE
    local landingZ = botSnap.z + out.castDirZ * Config.TELEPORT_DISTANCE
    assert.is_true(landingX <= Config.ARENA_HALF_EXTENT + 1e-3)
    assert.is_true(math.abs(landingZ) <= Config.ARENA_HALF_EXTENT + 1e-3)
  end)

  it("R-061/R-067：眩晕期间禁放任何道具且思考输出 stop == true", function()
    local now = 80.0
    local rng = Rng.new(305)
    local aiState = ArenaBotBrain.create_state("__bot_stun", "elite", "brawler", rng)

    local bot = make_player({
      userId = "__bot_stun",
      health = 20,
      blades = { 0, 0, 0 },
      heldItem = Config.HELD_ITEM.POTION,
      stunEnd = now + 2.5,
    })
    local enemy = make_player({ userId = "p_e", health = 100 })
    local botSnap = make_snap(bot, 0.0, 0.0)
    local enemySnap = make_snap(enemy, 8.0, 0.0)
    local world = make_world({ snaps = { botSnap, enemySnap } })

    local out = ArenaBotBrain.decide(botSnap, aiState, world, now, 0, rng)
    assert.is_true(out.stop)
    assert.is_false(out.castItem)
    assert.is_near(0.0, out.moveX, 1e-9)
    assert.is_near(0.0, out.moveZ, 1e-9)
  end)
end)
