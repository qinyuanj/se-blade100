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
    protectedEnd = opts.protectedEnd or 0.0,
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

  it("R-066：自身保护剩余 > 0.8s 时禁战并强制打断接战转向发育；<= 0.8s 时恢复评估战斗意图", function()
    local now = 30.0
    local rng = Rng.new(202)

    local bot = make_player({
      userId = "__bot_protected",
      runStats = { lv = 6, cnt = 3, len = 2 },
      health = 100,
      protectedEnd = 0.0,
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

    local aiState = ArenaBotBrain.create_state("__bot_protected", "elite", "hunter", rng)
    -- 先在非保护期进入 Engage，再施加 > 0.8s 保护验证立即强制打断接战转向发育
    local outBeforeProt = ArenaBotBrain.decide(botSnap, aiState, worldWithIce, now - 0.1, 0, rng)
    assert.are.equal(INTENT.ENGAGE, outBeforeProt.intent)

    bot.protectedEnd = now + 3.0
    local outProtected = ArenaBotBrain.decide(botSnap, aiState, worldWithIce, now, 0, rng)
    assert.is_true(outProtected.intent == INTENT.FARM_ICE or outProtected.intent == INTENT.LOOT_DROP)

    -- 剩余 <= 0.8s 时解除禁战锁恢复接战
    bot.protectedEnd = now + 1.5
    local worldFightOnly = make_world({
      snaps = { botSnap, enemySnap },
      leaderInfo = { userId = "p_leader", player = weakEnemy, x = 9.0, z = 0.0 },
    })
    local outPreEnd = ArenaBotBrain.decide(botSnap, aiState, worldFightOnly, now + 1.0, 0, rng)
    assert.are.equal(INTENT.ENGAGE, outPreEnd.intent)
  end)

  it("自身无敌期：解除禁战且压低逃跑分，面对更强普通对手立即积极接战（叠加传送符 0.2s 保护亦不打断）", function()
    local now = 35.0
    local rng = Rng.new(203)

    local weakBot = make_player({
      userId = "__bot_invul_aggro",
      health = 45,
      invulnerableEnd = 0.0,
    })
    local strongEnemy = make_player({
      userId = "p_titan",
      runStats = { lv = 6, cnt = 4, len = 2 },
      health = 150,
    })
    local botSnap = make_snap(weakBot, 0.0, 0.0)
    local enemySnap = make_snap(strongEnemy, 10.0, 0.0)
    local world = make_world({
      snaps = { botSnap, enemySnap },
      iceBlocks = { { id = 1, kind = Config.ICE_KIND.NORMAL, x = -10.0, z = 0.0, hp = 30, maxHp = 30 } },
    })

    local aiState = ArenaBotBrain.create_state("__bot_invul_aggro", "standard", "farmer", rng)
    local outNormal = ArenaBotBrain.decide(botSnap, aiState, world, now, 0, rng)
    assert.are.equal(INTENT.FLEE, outNormal.intent)

    -- 获得护盾无敌后立即从 Flee 转为 Engage，不退缩也不转向刷冰
    weakBot.invulnerableEnd = now + 10.0
    local outInvul = ArenaBotBrain.decide(botSnap, aiState, world, now + 0.1, 0, rng)
    assert.are.equal(INTENT.ENGAGE, outInvul.intent)

    -- 即使无敌期刚用传送符叠加 0.2s 保护，仍保持无敌进攻
    weakBot.protectedEnd = now + 0.3
    local outInvulWithTpProt = ArenaBotBrain.decide(botSnap, aiState, world, now + 0.2, 0, rng)
    assert.are.equal(INTENT.ENGAGE, outInvulWithTpProt.intent)
  end)

  it("自身无敌期允许猎杀普通榜首，但排除处于无敌或保护状态的榜首", function()
    local now = 38.0
    local rng = Rng.new(204)

    local bot = make_player({
      userId = "__bot_hunt_invul",
      health = 100,
      invulnerableEnd = now + 8.0,
    })
    local leader = make_player({
      userId = "p_boss_leader",
      runStats = { lv = 5, cnt = 3 },
      health = 140,
    })
    local botSnap = make_snap(bot, 0.0, 0.0)
    local worldNormalLeader = make_world({
      snaps = { botSnap },
      leaderInfo = { userId = "p_boss_leader", player = leader, x = 45.0, z = 0.0 },
    })

    local st1 = ArenaBotBrain.create_state("__bot_hunt_invul", "standard", "brawler", rng)
    local outHunt = ArenaBotBrain.decide(botSnap, st1, worldNormalLeader, now, 0, rng)
    assert.are.equal(INTENT.HUNT_LEADER, outHunt.intent)

    leader.protectedEnd = now + 4.0
    local st2 = ArenaBotBrain.create_state("__bot_hunt_invul", "standard", "brawler", Rng.new(204))
    local outProtLeader = ArenaBotBrain.decide(botSnap, st2, worldNormalLeader, now, 0, Rng.new(204))
    assert.are_not.equal(INTENT.HUNT_LEADER, outProtLeader.intent)

    leader.protectedEnd = 0.0
    leader.invulnerableEnd = now + 6.0
    local st3 = ArenaBotBrain.create_state("__bot_hunt_invul", "standard", "brawler", Rng.new(204))
    local outInvulLeader = ArenaBotBrain.decide(botSnap, st3, worldNormalLeader, now, 0, Rng.new(204))
    assert.are_not.equal(INTENT.HUNT_LEADER, outInvulLeader.intent)
  end)

  it("面对敌方无敌高威胁主动避让逃跑，面对敌方保护忽略，双方均无敌互不交战亦不逃跑", function()
    local now = 39.0
    -- 满配强力 Bot 面对低级但开盾无敌的敌人：不能打且会白损刀耐久，必须果断 Flee 并远离
    local strongBot = make_player({
      userId = "__bot_vs_invul",
      runStats = { lv = 6, cnt = 4, len = 2 },
      health = 150,
    })
    local invulEnemy = make_player({
      userId = "p_invul_low",
      health = 100,
      invulnerableEnd = now + 8.0,
    })
    local botSnap = make_snap(strongBot, 0.0, 0.0)
    local enemySnap = make_snap(invulEnemy, 8.0, 0.0)
    local worldInvul = make_world({
      snaps = { botSnap, enemySnap },
      iceBlocks = { { id = 1, kind = Config.ICE_KIND.NORMAL, x = -12.0, z = 0.0, hp = 30, maxHp = 30 } },
    })

    local st1 = ArenaBotBrain.create_state("__bot_vs_invul", "elite", "brawler", Rng.new(205))
    local outVsInvul = ArenaBotBrain.decide(botSnap, st1, worldInvul, now, 0, Rng.new(205))
    assert.are.equal(INTENT.FLEE, outVsInvul.intent)
    assert.is_true(outVsInvul.moveX < -0.5, "expected flee away from +X invul enemy, got moveX=" .. tostring(outVsInvul.moveX))

    -- 敌方无敌同时叠加 0.2s 传送符保护时，依然按高危无敌敌逃跑
    invulEnemy.protectedEnd = now + 0.2
    local st1b = ArenaBotBrain.create_state("__bot_vs_invul", "elite", "brawler", Rng.new(205))
    local outVsInvulTp = ArenaBotBrain.decide(botSnap, st1b, worldInvul, now, 0, Rng.new(205))
    assert.are.equal(INTENT.FLEE, outVsInvulTp.intent)

    -- 双方均无敌时互不生效：既不 Engage 也不 Flee，转向刷冰发育
    strongBot.invulnerableEnd = now + 8.0
    local stDualInvul = ArenaBotBrain.create_state("__bot_vs_invul", "elite", "brawler", Rng.new(206))
    local outDualInvul = ArenaBotBrain.decide(botSnap, stDualInvul, worldInvul, now, 0, Rng.new(206))
    assert.are_not.equal(INTENT.ENGAGE, outDualInvul.intent)
    assert.are_not.equal(INTENT.FLEE, outDualInvul.intent)

    -- 弱势 Bot 面对强力但处于保护状态的敌人：忽略威胁不 Flee、不 Engage，安心发育
    local weakBot = make_player({
      userId = "__bot_vs_prot",
      health = 40,
      blades = { 0, 0, 0 },
    })
    local protStrongEnemy = make_player({
      userId = "p_prot_strong",
      runStats = { lv = 6, cnt = 4 },
      health = 150,
      protectedEnd = now + 4.0,
    })
    local weakSnap = make_snap(weakBot, 0.0, 0.0)
    local worldProt = make_world({
      snaps = { weakSnap, make_snap(protStrongEnemy, 7.0, 0.0) },
      iceBlocks = { { id = 1, kind = Config.ICE_KIND.NORMAL, x = -10.0, z = 0.0, hp = 30, maxHp = 30 } },
    })
    local stProt = ArenaBotBrain.create_state("__bot_vs_prot", "standard", "farmer", Rng.new(207))
    local outVsProt = ArenaBotBrain.decide(weakSnap, stProt, worldProt, now, 0, Rng.new(207))
    assert.are_not.equal(INTENT.FLEE, outVsProt.intent)
    assert.are_not.equal(INTENT.ENGAGE, outVsProt.intent)
    assert.are.equal(INTENT.FARM_ICE, outVsProt.intent)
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

  it("R-067：Flashbang 不对无敌或保护敌空放，范围内有非免疫敌时正常触发", function()
    local now = 50.0
    local rng = Rng.new(302)

    local bot = make_player({
      userId = "__bot_fb",
      health = 100,
      heldItem = Config.HELD_ITEM.FLASHBANG,
    })
    local enemy = make_player({
      userId = "p_sh",
      health = 100,
      invulnerableEnd = now + 5.0,
    })
    local botSnap = make_snap(bot, 0.0, 0.0)
    local enemySnap = make_snap(enemy, 10.0, 0.0)
    local world = make_world({ snaps = { botSnap, enemySnap } })

    local aiState = ArenaBotBrain.create_state("__bot_fb", "standard", "brawler", rng)

    local outInvul = ArenaBotBrain.decide(botSnap, aiState, world, now, 0, rng)
    assert.is_false(outInvul.castItem)

    enemy.invulnerableEnd = 0.0
    enemy.protectedEnd = now + 5.0
    local outProtected = ArenaBotBrain.decide(botSnap, aiState, world, now + 0.5, 0, rng)
    assert.is_false(outProtected.castItem)

    enemy.protectedEnd = 0.0
    local outVuln = ArenaBotBrain.decide(botSnap, aiState, world, now + 1.0, 0, rng)
    assert.is_true(outVuln.castItem)
  end)

  it("R-067：Snowball 用于留人/风筝非免疫未减速敌人，且不对无敌或保护敌空放", function()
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

    local outInvul = ArenaBotBrain.decide(botSnap, aiState, world, now, 0, rng)
    assert.is_false(outInvul.castItem)

    enemy.invulnerableEnd = 0.0
    enemy.protectedEnd = now + 5.0
    local outProtected = ArenaBotBrain.decide(botSnap, aiState, world, now + 0.5, 0, rng)
    assert.is_false(outProtected.castItem)

    enemy.protectedEnd = 0.0
    local outSnow = ArenaBotBrain.decide(botSnap, aiState, world, now + 1.0, 0, rng)
    assert.is_true(outSnow.castItem)
  end)

  it("R-067：Potion 近身测距将敌方无敌视为真实威胁触发喝药，敌方保护继续忽略", function()
    local now = 65.0
    local bot = make_player({
      userId = "__bot_pot_dual",
      health = 25,
      heldItem = Config.HELD_ITEM.POTION,
    })
    local enemy = make_player({
      userId = "p_near_status",
      health = 100,
      protectedEnd = now + 4.0,
    })
    local botSnap = make_snap(bot, 0.0, 0.0)
    local enemySnap = make_snap(enemy, 10.0, 0.0)
    local world = make_world({ snaps = { botSnap, enemySnap } })

    local stProt = ArenaBotBrain.create_state("__bot_pot_dual", "standard", "brawler", Rng.new(306))
    local outVsProt = ArenaBotBrain.decide(botSnap, stProt, world, now, 0, Rng.new(306))
    assert.is_false(outVsProt.castItem)

    enemy.protectedEnd = 0.0
    enemy.invulnerableEnd = now + 8.0
    local stInvul = ArenaBotBrain.create_state("__bot_pot_dual", "standard", "brawler", Rng.new(307))
    local outVsInvul = ArenaBotBrain.decide(botSnap, stInvul, world, now + 1.0, 0, Rng.new(307))
    assert.is_true(outVsInvul.castItem)

    -- 自身无敌期仍沿用既有恢复药近身威胁测距判定（面对保护敌不误触发，面对无敌敌按常规触发）
    bot.invulnerableEnd = now + 9.0
    enemy.invulnerableEnd = 0.0
    enemy.protectedEnd = now + 4.0
    local stSelfInvulVsProt = ArenaBotBrain.create_state("__bot_pot_dual", "standard", "brawler", Rng.new(314))
    local outSelfInvulVsProt = ArenaBotBrain.decide(botSnap, stSelfInvulVsProt, world, now + 2.0, 0, Rng.new(314))
    assert.is_false(outSelfInvulVsProt.castItem)

    enemy.protectedEnd = 0.0
    enemy.invulnerableEnd = now + 8.0
    local stSelfInvulVsInvul = ArenaBotBrain.create_state("__bot_pot_dual", "standard", "brawler", Rng.new(315))
    local outSelfInvulVsInvul = ArenaBotBrain.decide(botSnap, stSelfInvulVsInvul, world, now + 3.0, 0, Rng.new(315))
    assert.is_true(outSelfInvulVsInvul.castItem)
  end)

  it("R-067：Teleport 面对近身无敌敌触发逃生传送，面对保护敌不触发逃生传送", function()
    local now = 72.0
    local bot = make_player({
      userId = "__bot_tp_threat",
      health = 55,
      heldItem = Config.HELD_ITEM.TELEPORT,
    })
    local enemy = make_player({
      userId = "p_chaser",
      runStats = { lv = 4, cnt = 2 },
      health = 100,
      protectedEnd = now + 4.0,
    })
    local botSnap = make_snap(bot, 0.0, 0.0)
    local enemySnap = make_snap(enemy, 5.0, 0.0)
    local world = make_world({ snaps = { botSnap, enemySnap } })

    local stProt = ArenaBotBrain.create_state("__bot_tp_threat", "standard", "farmer", Rng.new(308))
    local outProt = ArenaBotBrain.decide(botSnap, stProt, world, now, 0, Rng.new(308))
    assert.is_false(outProt.castItem)

    enemy.protectedEnd = 0.0
    enemy.invulnerableEnd = now + 8.0
    local stInvul = ArenaBotBrain.create_state("__bot_tp_threat", "standard", "farmer", Rng.new(309))
    local outInvul = ArenaBotBrain.decide(botSnap, stInvul, world, now + 1.0, 0, Rng.new(309))
    assert.are.equal(INTENT.FLEE, outInvul.intent)
    assert.is_true(outInvul.castItem)
    assert.is_true(outInvul.castDirX < -0.5, "escape teleport should move away from +X invul enemy, got castDirX=" .. tostring(outInvul.castDirX))
  end)

  it("R-067：自身无敌期允许发动进攻性 Teleport 追击非免疫目标，对无敌/保护目标或自身保护期不发动", function()
    local now = 75.0
    local bot = make_player({
      userId = "__bot_tp_offense",
      health = 100,
      heldItem = Config.HELD_ITEM.TELEPORT,
      invulnerableEnd = now + 9.0,
    })
    local target = make_player({
      userId = "p_prey",
      runStats = { lv = 3, cnt = 2 },
      health = 100,
    })
    local botSnap = make_snap(bot, 0.0, 0.0)
    local targetSnap = make_snap(target, 10.5, 0.0)
    local world = make_world({ snaps = { botSnap, targetSnap } })

    -- 自身无敌追击 10.5m 外普通目标：允许进攻性传送符（方向朝向 +X 目标）
    local stInvul = ArenaBotBrain.create_state("__bot_tp_offense", "elite", "brawler", Rng.new(310))
    local outOffense = ArenaBotBrain.decide(botSnap, stInvul, world, now, 0, Rng.new(310))
    assert.are.equal(INTENT.ENGAGE, outOffense.intent)
    assert.is_true(outOffense.castItem)
    assert.is_true(outOffense.castDirX > 0.85, "offensive teleport should aim toward +X target, got castDirX=" .. tostring(outOffense.castDirX))

    -- 目标为保护态时不发动进攻传送
    target.protectedEnd = now + 4.0
    local stTargetProt = ArenaBotBrain.create_state("__bot_tp_offense", "elite", "brawler", Rng.new(311))
    local outTargetProt = ArenaBotBrain.decide(botSnap, stTargetProt, world, now, 0, Rng.new(311))
    assert.is_false(outTargetProt.castItem)

    -- 目标为无敌态时不发动进攻传送
    target.protectedEnd = 0.0
    target.invulnerableEnd = now + 6.0
    local stTargetInvul = ArenaBotBrain.create_state("__bot_tp_offense", "elite", "brawler", Rng.new(312))
    local outTargetInvul = ArenaBotBrain.decide(botSnap, stTargetInvul, world, now, 0, Rng.new(312))
    assert.is_false(outTargetInvul.castItem)

    -- 自身处于保护期（> 0.8s）面对残血普通目标也不发动进攻传送
    target.invulnerableEnd = 0.0
    target.health = 10
    target.blades = { 0, 0, 0 }
    bot.invulnerableEnd = 0.0
    bot.protectedEnd = now + 3.0
    local stSelfProt = ArenaBotBrain.create_state("__bot_tp_offense", "elite", "brawler", Rng.new(313))
    local outSelfProt = ArenaBotBrain.decide(botSnap, stSelfProt, world, now, 0, Rng.new(313))
    assert.is_false(outSelfProt.castItem)
  end)

  it("R-067：novice 档 AI 在自身无敌期也允许发动进攻性 Teleport 追击非免疫合法目标，非无敌期保持不发动", function()
    local now = 78.0
    local bot = make_player({
      userId = "__bot_tp_novice",
      health = 100,
      heldItem = Config.HELD_ITEM.TELEPORT,
      invulnerableEnd = now + 9.0,
    })
    local target = make_player({
      userId = "p_novice_prey",
      runStats = { lv = 2, cnt = 1 },
      health = 100,
    })
    local botSnap = make_snap(bot, 0.0, 0.0)
    local targetSnap = make_snap(target, 10.5, 0.0)
    local world = make_world({ snaps = { botSnap, targetSnap } })

    local stNoviceInvul = ArenaBotBrain.create_state("__bot_tp_novice", "novice", "brawler", Rng.new(316))
    local outInvul = ArenaBotBrain.decide(botSnap, stNoviceInvul, world, now, 0, Rng.new(316))
    assert.are.equal(INTENT.ENGAGE, outInvul.intent)
    assert.is_true(outInvul.castItem)
    assert.is_true(outInvul.castDirX > 0.85, "novice invul offensive teleport should aim toward +X target")

    -- 非无敌期即使目标残血，novice 档仍不触发进攻传送
    bot.invulnerableEnd = 0.0
    target.health = 10
    target.blades = { 0, 0, 0 }
    local stNoviceNormal = ArenaBotBrain.create_state("__bot_tp_novice", "novice", "brawler", Rng.new(317))
    local outNormal = ArenaBotBrain.decide(botSnap, stNoviceNormal, world, now + 1.0, 0, Rng.new(317))
    assert.is_false(outNormal.castItem)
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
    local botSnap = make_snap(bot, 94.0, 0.0)
    local enemySnap = make_snap(strongEnemy, 89.0, 0.0)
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

  it("LOD1 个体支持跨层高台与跨断隙浮岛上的冰块及残血猎物感知 (#108)", function()
    local now = 90.0
    -- 1) LOD1 跨断隙浮岛冰块感知：位于西南中心岛 (-54, 3.6, 54) 的持传送符 elite，感知南侧孤岛 (-54, 3.6, 67.5) 稀有冰块
    local eliteBot = make_player({
      userId = "__bot_lod1_ice",
      heldItem = Config.HELD_ITEM.TELEPORT,
    })
    local eliteSnap = make_snap(eliteBot, -54.0, 54.0, 3.6)
    local worldIce = make_world({
      snaps = { eliteSnap },
      iceBlocks = {
        { id = 91, kind = Config.ICE_KIND.RARE, x = -54.0, y = 3.6, z = 67.5, hp = 90, maxHp = 90 },
      },
    })
    local stIce = ArenaBotBrain.create_state("__bot_lod1_ice", "elite", "farmer", Rng.new(401))
    local outIce = ArenaBotBrain.decide(eliteSnap, stIce, worldIce, now, 1, Rng.new(401))
    assert.are.equal(INTENT.FARM_ICE, outIce.intent)
    assert.are.equal("gap_wide", stIce.perceptionBuf.bestIceHopKind)

    -- 2) LOD1 跨层高台残血猎物感知：位于 L0 (0, 0, -32) 的优势 brawler，感知 L1 北甲板 (0, 3.6, -23) 0 刀残血猎物
    local hunterBot = make_player({
      userId = "__bot_lod1_hunt",
      runStats = { lv = 6, cnt = 3 },
      health = 100,
    })
    local prey = make_player({
      userId = "p_lod1_prey",
      health = 18,
      blades = { 0, 0, 0 },
    })
    local hunterSnap = make_snap(hunterBot, 0.0, -32.0, 0.0)
    local preySnap = make_snap(prey, 0.0, -23.0, 3.6)
    local worldHunt = make_world({
      snaps = { hunterSnap, preySnap },
    })
    local stHunt = ArenaBotBrain.create_state("__bot_lod1_hunt", "elite", "brawler", Rng.new(402))
    local outHunt = ArenaBotBrain.decide(hunterSnap, stHunt, worldHunt, now, 1, Rng.new(402))
    assert.are.equal(INTENT.ENGAGE, outHunt.intent)
    assert.is_not_nil(stHunt.perceptionBuf.bestTarget)
    assert.are.equal("climb", stHunt.perceptionBuf.bestTarget.hopKind)
  end)

  it("ADR-0002：同层跨 platformId 接缝近敌在保护期威胁降权 0.12，在无敌期威胁升权并封顶 advRatio (#108)", function()
    local now = 100.0
    -- 自身位于 plat_main_l1 东坡口内侧 (25.2, 3.6, 0.0)，近敌位于东宽坡顶端 (26.4, 3.45, 0.0) 属不同 platformId 但同层刀阵可触及
    local selfBot = make_player({
      userId = "__bot_seam",
      runStats = { lv = 3, cnt = 1 },
      health = 85,
    })
    local selfSnap = make_snap(selfBot, 25.5, 0.0, 3.6)
    local seamEnemy = make_player({
      userId = "p_seam_enemy",
      runStats = { lv = 4, cnt = 2 },
      health = 100,
      protectedEnd = now + 4.0,
    })
    local seamSnap = make_snap(seamEnemy, 27.5, 0.0, 2.6)
    local world = make_world({
      snaps = { selfSnap, seamSnap },
      iceBlocks = {
        { id = 92, kind = Config.ICE_KIND.NORMAL, x = 22.0, y = 3.6, z = 0.0, hp = 30, maxHp = 30 },
      },
    })

    -- 1) 接缝近敌处于保护期：threatScore 乘 0.12 降权，AI 不误触发 Flee，安心破冰
    local stProt = ArenaBotBrain.create_state("__bot_seam", "standard", "farmer", Rng.new(403))
    local outProt = ArenaBotBrain.decide(selfSnap, stProt, world, now, 0, Rng.new(403))
    local protScore = stProt.perceptionBuf.primaryThreat and stProt.perceptionBuf.primaryThreat.threatScore or 0.0
    assert.are.equal(INTENT.FARM_ICE, outProt.intent)

    -- 2) 同一接缝近敌切换为常态（非保护、非无敌）：校验保护期 threatScore 精确为常态的 0.12 倍
    seamEnemy.protectedEnd = 0.0
    seamEnemy.invulnerableEnd = 0.0
    local stNorm = ArenaBotBrain.create_state("__bot_seam", "standard", "farmer", Rng.new(403))
    ArenaBotBrain.decide(selfSnap, stNorm, make_world({ snaps = { selfSnap, seamSnap } }), now, 0, Rng.new(403))
    local normScore = stNorm.perceptionBuf.primaryThreat.threatScore
    assert.is_near(normScore * 0.12, protScore, 1e-4)

    -- 3) 同一接缝近敌切换为无敌（有刀）：threatScore 乘 2.0 升权，advRatio 封顶 <= 0.25，立即触发 Flee
    seamEnemy.invulnerableEnd = now + 5.0
    local stInv = ArenaBotBrain.create_state("__bot_seam", "standard", "farmer", Rng.new(403))
    local outInv = ArenaBotBrain.decide(selfSnap, stInv, make_world({ snaps = { selfSnap, seamSnap } }), now, 0, Rng.new(403))
    local invThreat = stInv.perceptionBuf.primaryThreat
    assert.is_near(normScore * 2.0, invThreat.threatScore, 1e-4)
    assert.is_true(invThreat.advRatio <= 0.25 + 1e-6)
    assert.are.equal(INTENT.FLEE, outInv.intent)
  end)
end)
