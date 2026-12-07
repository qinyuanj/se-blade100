-- AI 战力估值、效用打分、防抖状态机、无敌罩约束（R-066）与道具决策（R-067）离线单测
local Config = require("common.blade100.config")
local Stats = require("common.blade100.stats")
local Rng = require("common.blade100.rng")
local AiConfig = require("common.blade100.ai_config")
local AiPerception = require("common.blade100.ai_perception")
local AiEvaluator = require("common.blade100.ai_evaluator")
local AiBrain = require("common.blade100.ai_brain")

local INTENT = AiConfig.INTENT

---构造符合 Stats / StateMatrix 契约的离线玩家状态表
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
    shieldEnd = opts.shieldEnd or 0.0,
    stunEnd = opts.stunEnd or 0.0,
    slowEnd = opts.slowEnd or 0.0,
    reforgeEnd = opts.reforgeEnd or 0.0,
  }
end

---构造玩家空间快照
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

---将列表构建为与 Runtime 一致的 20x20 空间网格（cells + lens）
local function build_grid(items)
  local cells = {}
  local lens = {}
  local gridSize = Config.GRID_SIZE
  local maxIdx = gridSize - 1
  local half = Config.ARENA_HALF_EXTENT
  local invCell = 1.0 / Config.GRID_CELL_SIZE

  for i = 1, #(items or {}) do
    local item = items[i]
    local cx = math.floor((item.x + half) * invCell)
    local cz = math.floor((item.z + half) * invCell)
    if cx < 0 then cx = 0 elseif cx > maxIdx then cx = maxIdx end
    if cz < 0 then cz = 0 elseif cz > maxIdx then cz = maxIdx end
    local key = cx * gridSize + cz
    local bucket = cells[key]
    if not bucket then
      bucket = {}
      cells[key] = bucket
    end
    local nextLen = (lens[key] or 0) + 1
    lens[key] = nextLen
    bucket[nextLen] = item
  end

  return { cells = cells, lens = lens }
end

---构造离线 worldView（供 AiPerception / AiBrain.think 使用）
local function make_world(opts)
  opts = opts or {}
  return {
    playerGrid = build_grid(opts.snaps or {}),
    iceGrid = build_grid(opts.iceBlocks or {}),
    soulOrbs = opts.soulOrbs or {},
    leaderInfo = opts.leaderInfo,
  }
end

---寻找效用分最高的意图
local function best_intent(scores)
  local bestKey = nil
  local bestVal = -math.huge
  for _, key in ipairs(AiConfig.INTENT_ORDER) do
    local v = scores[key] or 0.0
    if v > bestVal then
      bestVal = v
      bestKey = key
    end
  end
  return bestKey, bestVal
end

describe("blade100 AI D2 power evaluator (AiEvaluator.evaluate_power)", function()
  it("满刀 > 残刀 >> 0 刀（0 刀极度脆弱为 0.15 * hp）", function()
    local now = 10.0
    local tier = AiConfig.get_tier("standard")

    local fullP = make_player({ userId = "__bot_full", health = 100 })
    local damagedP = make_player({ userId = "__bot_dmg", health = 100, blades = { 10, 0, 0 } })
    local zeroP = make_player({ userId = "__bot_zero", health = 100, blades = { 0, 0, 0 } })

    local pFull, aliveFull, dmgRatioFull = AiEvaluator.evaluate_power(fullP, now, true, tier, nil)
    local pDamaged, aliveDamaged, dmgRatioDamaged = AiEvaluator.evaluate_power(damagedP, now, true, tier, nil)
    local pZero, aliveZero, dmgRatioZero = AiEvaluator.evaluate_power(zeroP, now, true, tier, nil)

    assert.are.equal(3, aliveFull)
    assert.is_near(0.0, dmgRatioFull, 1e-6)
    assert.are.equal(1, aliveDamaged)
    assert.is_true(dmgRatioDamaged > 0.5)
    assert.are.equal(0, aliveZero)
    assert.is_near(1.0, dmgRatioZero, 1e-6)

    -- 0 刀极度脆弱：0.15 * hp = 15.0
    assert.is_near(15.0, pZero, 1e-6)
    assert.is_true(pFull > pDamaged)
    assert.is_true(pDamaged > pZero)
    assert.is_true(pFull > pZero * 3.0)
  end)

  it("满配 10 级属性（10刀/100耐/270°/7.5m/400HP）下战力归一化系数恰好为 1.27 且无越界", function()
    local now = 10.0
    local tier = AiConfig.get_tier("standard")
    local maxed = make_player({
      userId = "__bot_maxed",
      runStats = { lv = 9, cnt = 7, spd = 9, len = 9, move = 9, hp = 9 },
    })
    assert.are.equal(10, maxed.stats.bladeCount)
    assert.are.equal(100, maxed.stats.bladeMaxDur)
    assert.are.equal(270, maxed.stats.bladeSpeedDeg)
    assert.is_near(7.5, maxed.stats.bladeLength, 1e-9)
    assert.are.equal(400, maxed.stats.maxHealth)

    local pMax, aliveMax, dmgRatioMax = AiEvaluator.evaluate_power(maxed, now, true, tier, nil)
    assert.are.equal(10, aliveMax)
    assert.is_near(0.0, dmgRatioMax, 1e-6)
    -- bladePool = 10 * 100 = 1000, statMul = 1 + 0.15 + 0.12 = 1.27, hpTerm = 0.55 * 400 = 220 -> 1490
    assert.is_near(1490.0, pMax, 1e-6)
  end)

  it("standard/elite 自身持有 Potion 时战力折算高于无药，novice 不折算恢复药", function()
    local now = 10.0
    local tierStd = AiConfig.get_tier("standard")
    local tierElite = AiConfig.get_tier("elite")
    local tierNovice = AiConfig.get_tier("novice")

    -- 残血残刀状态下，Potion 恢复潜力最明显
    local noPotion = make_player({
      userId = "__bot_np",
      health = 35,
      blades = { 5, 0, 0 },
      heldItem = "",
    })
    local withPotion = make_player({
      userId = "__bot_wp",
      health = 35,
      blades = { 5, 0, 0 },
      heldItem = Config.HELD_ITEM.POTION,
    })

    local pStdNo = AiEvaluator.evaluate_power(noPotion, now, true, tierStd, nil)
    local pStdYes = AiEvaluator.evaluate_power(withPotion, now, true, tierStd, nil)
    assert.is_true(pStdYes > pStdNo)

    local pEliteNo = AiEvaluator.evaluate_power(noPotion, now, true, tierElite, nil)
    local pEliteYes = AiEvaluator.evaluate_power(withPotion, now, true, tierElite, nil)
    assert.is_true(pEliteYes > pEliteNo)

    local pNoviceNo = AiEvaluator.evaluate_power(noPotion, now, true, tierNovice, nil)
    local pNoviceYes = AiEvaluator.evaluate_power(withPotion, now, true, tierNovice, nil)
    assert.is_near(pNoviceNo, pNoviceYes, 1e-6)
  end)

  it("novice 估值误差幅度大于 elite，且相同 biasSeed 确定性一致", function()
    local now = 10.0
    local enemy = make_player({
      userId = "enemy_1",
      runStats = { lv = 3, cnt = 2 },
      health = 100,
    })
    local tierNovice = AiConfig.get_tier("novice")
    local tierElite = AiConfig.get_tier("elite")

    -- 自身真值（isSelf = true 且无药）作为基准真值
    local exactPower = AiEvaluator.evaluate_power(enemy, now, true, tierElite, nil)
    assert.is_true(exactPower > 0)

    -- 相同种子两次评估必须严格一致
    local p1 = AiEvaluator.evaluate_power(enemy, now, false, tierNovice, 12345)
    local p2 = AiEvaluator.evaluate_power(enemy, now, false, tierNovice, 12345)
    assert.is_near(p1, p2, 1e-12)

    -- 多组 biasSeed 采样比较最大相对误差幅度
    local maxNoviceErr = 0.0
    local maxEliteErr = 0.0
    for seed = 1, 64 do
      local pn = AiEvaluator.evaluate_power(enemy, now, false, tierNovice, seed * 997)
      local pe = AiEvaluator.evaluate_power(enemy, now, false, tierElite, seed * 997)
      local errN = math.abs(pn - exactPower) / exactPower
      local errE = math.abs(pe - exactPower) / exactPower
      if errN > maxNoviceErr then maxNoviceErr = errN end
      if errE > maxEliteErr then maxEliteErr = errE end
    end

    assert.is_true(maxNoviceErr > maxEliteErr)
    assert.is_true(maxNoviceErr <= tierNovice.powerErrorRange + 1e-6)
    assert.is_true(maxEliteErr <= tierElite.powerErrorRange + 1e-6)
  end)
end)

describe("blade100 AI 6-intent utility scoring (AiEvaluator.score_intents)", function()
  it("残血或 0 刀遇近敌时优先选择 Flee", function()
    local now = 20.0
    local tier = AiConfig.get_tier("standard")
    local arch = AiConfig.get_archetype("brawler")

    local bot = make_player({ userId = "__bot_1", health = 40, blades = { 0, 0, 0 } })
    local enemy = make_player({ userId = "p1", runStats = { lv = 2, cnt = 1 }, health = 100 })
    local botSnap = make_snap(bot, 0.0, 0.0)
    local enemySnap = make_snap(enemy, 10.0, 0.0)

    local world = make_world({
      snaps = { botSnap, enemySnap },
      iceBlocks = { { id = 1, kind = Config.ICE_KIND.NORMAL, x = -8.0, z = 0.0, hp = 30, maxHp = 30 } },
    })

    local pBuf = AiPerception.new_buffer()
    AiPerception.perceive(botSnap, { tier = "standard", powerBiasSeed = 7 }, world, now, 0, pBuf)
    local scores = AiEvaluator.score_intents(bot, pBuf, arch, tier, now, {})

    local top = best_intent(scores)
    assert.are.equal(INTENT.FLEE, top)
    assert.is_true(scores[INTENT.FLEE] > scores[INTENT.FARM_ICE])
    assert.is_true(scores[INTENT.FLEE] > scores[INTENT.ENGAGE])
  end)

  it("附近存在安全灵魂球且无强敌威胁时优先选择 LootOrb", function()
    local now = 20.0
    local tier = AiConfig.get_tier("standard")
    local arch = AiConfig.get_archetype("scavenger")

    local bot = make_player({ userId = "__bot_2", health = 100, blades = { 10, 0, 0 } })
    local botSnap = make_snap(bot, 0.0, 0.0)

    local world = make_world({
      snaps = { botSnap },
      iceBlocks = { { id = 1, kind = Config.ICE_KIND.NORMAL, x = 22.0, z = 0.0, hp = 30, maxHp = 30 } },
      soulOrbs = {
        orb1 = { id = "orb1", x = 5.0, z = 0.0, expireAt = now + 20.0 },
      },
    })

    local pBuf = AiPerception.new_buffer()
    AiPerception.perceive(botSnap, { tier = "standard", powerBiasSeed = 11 }, world, now, 0, pBuf)
    local scores = AiEvaluator.score_intents(bot, pBuf, arch, tier, now, {})

    assert.are.equal(INTENT.LOOT_ORB, best_intent(scores))
  end)

  it("优势遇近距离弱敌（非无敌）时触发 Engage", function()
    local now = 20.0
    local tier = AiConfig.get_tier("elite")
    local arch = AiConfig.get_archetype("brawler")

    local bot = make_player({
      userId = "__bot_3",
      runStats = { lv = 5, cnt = 3, len = 2 },
      health = 100,
    })
    local weakEnemy = make_player({
      userId = "p_weak",
      health = 25,
      blades = { 0, 0, 0 },
    })
    local botSnap = make_snap(bot, 0.0, 0.0)
    local enemySnap = make_snap(weakEnemy, 8.0, 0.0)

    local world = make_world({
      snaps = { botSnap, enemySnap },
    })

    local pBuf = AiPerception.new_buffer()
    AiPerception.perceive(botSnap, { tier = "elite", powerBiasSeed = 19 }, world, now, 0, pBuf)
    local scores = AiEvaluator.score_intents(bot, pBuf, arch, tier, now, {})

    assert.are.equal(INTENT.ENGAGE, best_intent(scores))
    assert.is_true(scores[INTENT.ENGAGE] > 0.5)
  end)

  it("周围无敌人、无冰封、无灵魂球且无榜首时兜底选择 Roam", function()
    local now = 20.0
    local tier = AiConfig.get_tier("standard")
    local arch = AiConfig.get_archetype("farmer")

    local bot = make_player({ userId = "__bot_4", health = 100 })
    local botSnap = make_snap(bot, 0.0, 0.0)
    local world = make_world({ snaps = { botSnap } })

    local pBuf = AiPerception.new_buffer()
    AiPerception.perceive(botSnap, { tier = "standard", powerBiasSeed = 23 }, world, now, 0, pBuf)
    local scores = AiEvaluator.score_intents(bot, pBuf, arch, tier, now, {})

    assert.are.equal(INTENT.ROAM, best_intent(scores))
    assert.is_true(scores[INTENT.ROAM] > 0.0)
  end)
end)

describe("blade100 AI brain hysteresis, shield rule (R-066) & held items (R-067)", function()
  it("Hysteresis 防抖：微小分差变化不来回切意图，但 0 刀/Flee 紧急情况可立即打破最小保持期", function()
    local rng = Rng.new(101)
    local aiState = AiBrain.create_state("__bot_hyst", "standard", "farmer", rng)

    local bot = make_player({ userId = "__bot_hyst", health = 100 })
    local botSnap = make_snap(bot, 0.0, 0.0)

    -- t = 10.0s：先锁定 FarmIce
    local worldIce = make_world({
      snaps = { botSnap },
      iceBlocks = { { id = 1, kind = Config.ICE_KIND.NORMAL, x = 8.0, z = 0.0, hp = 30, maxHp = 30 } },
    })
    local out1 = AiBrain.think(botSnap, aiState, worldIce, 10.0, 0, rng)
    assert.are.equal(INTENT.FARM_ICE, out1.intent)

    -- t = 10.2s（小于 INTENT_MIN_HOLD_SEC = 0.75s）：较远处出现一个灵魂球，分差不大时保持 FarmIce 不抽搐
    local worldIceAndFarOrb = make_world({
      snaps = { botSnap },
      iceBlocks = { { id = 1, kind = Config.ICE_KIND.NORMAL, x = 8.0, z = 0.0, hp = 30, maxHp = 30 } },
      soulOrbs = { orb1 = { id = "orb1", x = 22.0, z = 0.0, expireAt = 30.0 } },
    })
    local out2 = AiBrain.think(botSnap, aiState, worldIceAndFarOrb, 10.2, 0, rng)
    assert.are.equal(INTENT.FARM_ICE, out2.intent)

    -- t = 10.3s（仍在最小保持期内）：突然 0 刀且强敌贴近至 8m，必须立即打破保持期切为 Flee
    bot.blades = { 0, 0, 0 }
    local strongEnemy = make_player({ userId = "p_boss", runStats = { lv = 4, cnt = 2 }, health = 100 })
    local enemySnap = make_snap(strongEnemy, 8.0, 0.0)
    local worldDanger = make_world({
      snaps = { botSnap, enemySnap },
      iceBlocks = { { id = 1, kind = Config.ICE_KIND.NORMAL, x = -8.0, z = 0.0, hp = 30, maxHp = 30 } },
    })
    local out3 = AiBrain.think(botSnap, aiState, worldDanger, 10.3, 0, rng)
    assert.are.equal(INTENT.FLEE, out3.intent)
  end)

  it("R-066：自身无敌罩剩余 > 0.8s 时 Engage 与 HuntLeader 必须为 0 并转向发育；<= 0.8s 时恢复评估战斗意图", function()
    local now = 30.0
    local rng = Rng.new(202)
    local tier = AiConfig.get_tier("elite")
    local arch = AiConfig.get_archetype("hunter")

    local bot = make_player({
      userId = "__bot_shield",
      runStats = { lv = 6, cnt = 3, len = 2 },
      health = 100,
      shieldEnd = now + 3.0, -- 剩余 3.0s > 0.8s
    })
    local weakEnemy = make_player({
      userId = "p_leader",
      health = 20,
      blades = { 0, 0, 0 },
    })
    local botSnap = make_snap(bot, 0.0, 0.0)
    local enemySnap = make_snap(weakEnemy, 9.0, 0.0)

    local world = make_world({
      snaps = { botSnap, enemySnap },
      iceBlocks = { { id = 1, kind = Config.ICE_KIND.NORMAL, x = -10.0, z = 0.0, hp = 30, maxHp = 30 } },
      leaderInfo = { userId = "p_leader", player = weakEnemy, x = 9.0, z = 0.0 },
    })

    local pBuf = AiPerception.new_buffer()
    AiPerception.perceive(botSnap, { tier = "elite", powerBiasSeed = 31 }, world, now, 0, pBuf)
    local scoresShielded = AiEvaluator.score_intents(bot, pBuf, arch, tier, now, {})

    assert.is_near(0.0, scoresShielded[INTENT.ENGAGE], 1e-9)
    assert.is_near(0.0, scoresShielded[INTENT.HUNT_LEADER], 1e-9)
    assert.is_true(scoresShielded[INTENT.FARM_ICE] > 0.0)

    local aiState = AiBrain.create_state("__bot_shield", "elite", "hunter", rng)
    local thinkShielded = AiBrain.think(botSnap, aiState, world, now, 0, rng)
    assert.is_true(thinkShielded.intent == INTENT.FARM_ICE or thinkShielded.intent == INTENT.LOOT_ORB)

    -- 当 shieldRemain <= 0.8s（剩余 0.5s）时，允许提前恢复战斗意图评估
    bot.shieldEnd = now + 0.5
    AiPerception.perceive(botSnap, { tier = "elite", powerBiasSeed = 31 }, world, now, 0, pBuf)
    local scoresPreEnd = AiEvaluator.score_intents(bot, pBuf, arch, tier, now, {})
    assert.is_true(scoresPreEnd[INTENT.ENGAGE] > 0.0)
  end)

  it("R-067：Potion 在残血/残刀遇敌触发，满血满刀不空喝", function()
    local now = 40.0
    local rng = Rng.new(301)
    local tier = AiConfig.get_tier("elite")

    local bot = make_player({
      userId = "__bot_pot",
      runStats = { cnt = 2 }, -- 共 5 把刀
      health = 100,
      heldItem = Config.HELD_ITEM.POTION,
    })
    local enemy = make_player({ userId = "p_e1", health = 100 })
    local botSnap = make_snap(bot, 0.0, 0.0)
    local enemySnap = make_snap(enemy, 10.0, 0.0)
    local world = make_world({ snaps = { botSnap, enemySnap } })

    local aiState = AiBrain.create_state("__bot_pot", "elite", "brawler", rng)
    local pBuf = AiPerception.new_buffer()

    -- 满血满刀不应空喝
    AiPerception.perceive(botSnap, aiState, world, now, 0, pBuf)
    local itemFull = AiBrain.decide_held_item(bot, pBuf, aiState, tier, 0, now, rng)
    assert.is_false(itemFull)

    -- 残血遇敌应立即喝药
    bot.health = 20
    AiPerception.perceive(botSnap, aiState, world, now + 1.0, 0, pBuf)
    local itemLowHp = AiBrain.decide_held_item(bot, pBuf, aiState, tier, 0, now + 1.0, rng)
    assert.is_true(itemLowHp)

    -- 满血但 elite 残刀（存活 <= 35%，5 把刀只剩 1 把）遇敌也应触发喝药
    bot.health = 100
    bot.blades = { 10, 0, 0, 0, 0 }
    AiPerception.perceive(botSnap, aiState, world, now + 2.0, 0, pBuf)
    local itemLowBlade = AiBrain.decide_held_item(bot, pBuf, aiState, tier, 0, now + 2.0, rng)
    assert.is_true(itemLowBlade)
  end)

  it("R-067：Flashbang 不对无敌敌空放，范围内有非无敌敌时正常触发", function()
    local now = 50.0
    local rng = Rng.new(302)
    local tier = AiConfig.get_tier("standard")

    local bot = make_player({
      userId = "__bot_fb",
      health = 100,
      heldItem = Config.HELD_ITEM.FLASHBANG,
    })
    local shieldedEnemy = make_player({
      userId = "p_sh",
      health = 100,
      shieldEnd = now + 5.0,
    })
    local botSnap = make_snap(bot, 0.0, 0.0)
    local enemySnap = make_snap(shieldedEnemy, 10.0, 0.0)

    local aiState = AiBrain.create_state("__bot_fb", "standard", "brawler", rng)
    local pBuf = AiPerception.new_buffer()

    -- 敌人无敌：严禁空放震撼弹
    local worldShielded = make_world({ snaps = { botSnap, enemySnap } })
    AiPerception.perceive(botSnap, aiState, worldShielded, now, 0, pBuf)
    local castOnShield = AiBrain.decide_held_item(bot, pBuf, aiState, tier, 0, now, rng)
    assert.is_false(castOnShield)

    -- 敌人解除无敌且进入射程：触发震撼弹
    shieldedEnemy.shieldEnd = 0.0
    AiPerception.perceive(botSnap, aiState, worldShielded, now + 1.0, 0, pBuf)
    local castOnVuln = AiBrain.decide_held_item(bot, pBuf, aiState, tier, 0, now + 1.0, rng)
    assert.is_true(castOnVuln)
  end)

  it("R-067：Snowball 用于留人/风筝非无敌未减速敌人，且不对无敌敌空放", function()
    local now = 60.0
    local rng = Rng.new(303)
    local tier = AiConfig.get_tier("standard")

    local bot = make_player({
      userId = "__bot_sb",
      health = 100,
      heldItem = Config.HELD_ITEM.SNOWBALL,
    })
    local enemy = make_player({
      userId = "p_run",
      health = 100,
      shieldEnd = now + 5.0,
    })
    local botSnap = make_snap(bot, 0.0, 0.0)
    local enemySnap = make_snap(enemy, 14.0, 0.0)

    local aiState = AiBrain.create_state("__bot_sb", "standard", "brawler", rng)
    aiState.currentIntent = INTENT.ENGAGE
    local pBuf = AiPerception.new_buffer()

    local world = make_world({ snaps = { botSnap, enemySnap } })
    AiPerception.perceive(botSnap, aiState, world, now, 0, pBuf)
    assert.is_false(AiBrain.decide_held_item(bot, pBuf, aiState, tier, 0, now, rng))

    -- 解除无敌，触发冰雪球
    enemy.shieldEnd = 0.0
    AiPerception.perceive(botSnap, aiState, world, now + 1.0, 0, pBuf)
    local castSnow = AiBrain.decide_held_item(bot, pBuf, aiState, tier, 0, now + 1.0, rng)
    assert.is_true(castSnow)
  end)

  it("R-067：Teleport 在 Flee 危急时触发，且逃生方向远离边界不撞墙", function()
    local now = 70.0
    local rng = Rng.new(304)
    local tier = AiConfig.get_tier("standard")

    -- Bot 处于靠近 +X 边界的 (194, 0)，强敌在 (188, 0) 逼近，但往 +X 会撞 +200 空气墙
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

    local aiState = AiBrain.create_state("__bot_tp", "standard", "farmer", rng)
    aiState.currentIntent = INTENT.FLEE
    local pBuf = AiPerception.new_buffer()

    local world = make_world({ snaps = { botSnap, enemySnap } })
    AiPerception.perceive(botSnap, aiState, world, now, 0, pBuf)
    local castTp, dirX, dirZ = AiBrain.decide_held_item(bot, pBuf, aiState, tier, 0, now, rng)

    assert.is_true(castTp)
    assert.is_not_nil(dirX)
    assert.is_not_nil(dirZ)
    local len = math.sqrt(dirX * dirX + dirZ * dirZ)
    assert.is_near(1.0, len, 1e-4)
    -- 逃生传送方向不得直撞 +200 边界（落点应在安全边界内）
    local landingX = botSnap.x + dirX * Config.TELEPORT_DISTANCE
    local landingZ = botSnap.z + dirZ * Config.TELEPORT_DISTANCE
    assert.is_true(landingX <= Config.ARENA_HALF_EXTENT + 1e-3)
    assert.is_true(math.abs(landingZ) <= Config.ARENA_HALF_EXTENT + 1e-3)
  end)

  it("R-061/R-067：眩晕期间禁放任何道具且思考输出 stop == true", function()
    local now = 80.0
    local rng = Rng.new(305)
    local aiState = AiBrain.create_state("__bot_stun", "elite", "brawler", rng)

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

    local out = AiBrain.think(botSnap, aiState, world, now, 0, rng)
    assert.is_true(out.stop)
    assert.is_false(out.castItem)
    assert.is_near(0.0, out.moveX, 1e-9)
    assert.is_near(0.0, out.moveZ, 1e-9)
  end)
end)
