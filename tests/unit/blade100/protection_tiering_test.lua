local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
local Stats = require("common.kernel.api").Stats
local AiConfig = require("server.ai_bots.ai_config")
local FakeHost = require("tests.support.fake_host")
local CombatTestHelpers = require("tests.support.combat_test_helpers")
local Runtime = require("server.app.api").Runtime

local DT = Config.FIXED_DT

local function tick_frames(host, rt, count)
  for _ = 1, count do
    host:advance(DT)
    rt:on_step(DT)
  end
end

local function force_kill(host, rt, killerId, victimId)
  local killer = rt:get_player(killerId)
  local victim = rt:get_player(victimId)
  assert.is_not_nil(killer)
  assert.is_not_nil(victim)

  killer.protectedEnd = 0.0
  killer.invulnerableEnd = 0.0
  victim.protectedEnd = 0.0
  victim.invulnerableEnd = 0.0
  for i = 1, victim.stats.bladeCount do
    victim.blades[i] = 0
  end
  victim.health = 1

  local guard = 0
  while victim.state == Config.PLAYER_STATE.ALIVE and guard < 20 do
    guard = guard + 1
    local ang = Geometry.base_angle(killer.anchor, host.now() + DT * 0.5)
    host:set_player_position(killerId, 0.0, Config.SPAWN_DEFAULT_Y, -35.0)
    host:set_player_position(victimId, 2.0 * math.cos(ang), Config.SPAWN_DEFAULT_Y, -35.0 + 2.0 * math.sin(ang))
    tick_frames(host, rt, 1)
  end
  assert.are.equal(Config.PLAYER_STATE.DEAD, victim.state)
end

describe("blade100 protection tiering & ADR-0002 semantics (#132)", function()
  it("玩家出生与免费/乐园币/阵亡期保级/宽限期保级复活均获得 5.0s 保护；传送符落地获得 0.2s 保护", function()
    local host = FakeHost.new({ start_time = 10.0, seed = 13201 })
    local rt = Runtime.new(host, { aiEnabled = true })
    rt:set_ai_target_population(2)

    rt:on_player_join("killer", "Killer")
    rt:on_player_join("hero", "Hero")
    local hero = rt:get_player("hero")
    local charHero = host:get_character("hero")
    assert.is_near(10.0 + 5.0, charHero.attrs.B_ProtectedEnd, 1e-6)
    assert.are.equal(0.0, charHero.attrs.B_InvulnerableEnd)

    -- 1. 玩家免费自动复活：8s 倒计时后重返战场，同步属性 B_ProtectedEnd = now + 5.0s
    force_kill(host, rt, "killer", "hero")
    host:set_player_position("killer", -160.0, Config.SPAWN_DEFAULT_Y, 160.0)
    tick_frames(host, rt, 240)
    local autoRespawnNow = host.now()
    assert.are.equal(Config.PLAYER_STATE.ALIVE, hero.state)
    assert.is_near(autoRespawnNow + 5.0, charHero.attrs.B_ProtectedEnd, 1e-6)
    assert.are.equal(0.0, charHero.attrs.B_InvulnerableEnd)

    -- 2. 免费复活后宽限期内购买保级复活：恢复快照并刷新完整 5.0s 保护
    tick_frames(host, rt, 30)
    local keepGraceRes = rt:on_purchase_completed("hero", Config.GOODS_ID.KEEP_RESPAWN, 1, "tx_132_grace")
    local graceNow = host.now()
    assert.is_true(keepGraceRes.ok)
    assert.is_true(keepGraceRes.recovered)
    assert.is_near(graceNow + 5.0, charHero.attrs.B_ProtectedEnd, 1e-6)
    assert.are.equal(0.0, charHero.attrs.B_InvulnerableEnd)

    -- 3. 阵亡期购买乐园币复活：立即复活并获得完整 5.0s 保护
    force_kill(host, rt, "killer", "hero")
    local coinRes = rt:on_purchase_completed("hero", Config.GOODS_ID.COIN_RESPAWN, 1, "tx_132_coin")
    local coinNow = host.now()
    assert.is_true(coinRes.ok)
    assert.are.equal(Config.PLAYER_STATE.ALIVE, hero.state)
    assert.is_near(coinNow + 5.0, charHero.attrs.B_ProtectedEnd, 1e-6)
    assert.are.equal(0.0, charHero.attrs.B_InvulnerableEnd)

    -- 4. 阵亡期购买保级复活：立即复活并获得完整 5.0s 保护
    force_kill(host, rt, "killer", "hero")
    local keepDeadRes = rt:on_purchase_completed("hero", Config.GOODS_ID.KEEP_RESPAWN, 1, "tx_132_keep_dead")
    local keepDeadNow = host.now()
    assert.is_true(keepDeadRes.ok)
    assert.are.equal(Config.PLAYER_STATE.ALIVE, hero.state)
    assert.is_near(keepDeadNow + 5.0, charHero.attrs.B_ProtectedEnd, 1e-6)
    assert.are.equal(0.0, charHero.attrs.B_InvulnerableEnd)

    -- 5. 玩家与 AI 蛋仔释放传送符落地均对应 0.2s 保护
    hero.protectedEnd = 0.0
    hero.heldItem = Config.HELD_ITEM.TELEPORT
    host:set_player_position("hero", 0.0, Config.SPAWN_DEFAULT_Y, -35.0)
    local tpNow = host.now()
    local tpRes = rt:on_intent("hero", { kind = Config.INTENT_KIND.USE_HELD_ITEM, dir = { x = 1.0, z = 0.0 } })
    assert.is_true(tpRes.used)
    assert.is_near(tpNow + 0.2, charHero.attrs.B_ProtectedEnd, 1e-6)

    local bot = rt:spawn_bot({ tier = "standard", archetype = "farmer" })
    local charBot = host:get_character(bot.userId)
    bot.protectedEnd = 0.0
    bot.heldItem = Config.HELD_ITEM.TELEPORT
    host:set_player_position(bot.userId, -20.0, Config.SPAWN_DEFAULT_Y, -35.0)
    local botTpNow = host.now()
    local botTpRes = rt:on_intent(bot.userId, { kind = Config.INTENT_KIND.USE_HELD_ITEM, dir = { x = 1.0, z = 0.0 } })
    assert.is_true(botTpRes.used)
    assert.is_near(botTpNow + 0.2, charBot.attrs.B_ProtectedEnd, 1e-6)
  end)

  it("AI 蛋仔出生入场与复活重返战场均获得 2.0s 保护；保护期内互不拼刀伤人，2.0s 到期后立即恢复常规拼刀与伤人", function()
    local host = FakeHost.new({ start_time = 20.0, seed = 13202 })
    local rt = Runtime.new(host, { aiEnabled = true })
    rt:set_ai_target_population(2)

    rt:on_player_join("duelist", "Duelist")
    local duelist = rt:get_player("duelist")
    duelist.protectedEnd = 0.0
    duelist.invulnerableEnd = 0.0

    -- AI 蛋仔出生入场：同步属性 B_ProtectedEnd = now + 2.0s
    local spawnNow = host.now()
    local bot = rt:spawn_bot({ tier = "standard", archetype = "brawler" })
    local charBot = host:get_character(bot.userId)
    assert.is_near(spawnNow + 2.0, charBot.attrs.B_ProtectedEnd, 1e-6)
    assert.are.equal(0.0, charBot.attrs.B_InvulnerableEnd)

    -- 保护期内贴脸不拼刀、不伤人、不受伤
    local duelistHpBefore = duelist.health
    local botHpBefore = bot.health
    local duelistBladesBefore = { duelist.blades[1], duelist.blades[2] }
    local botBladesBefore = { bot.blades[1], bot.blades[2] }
    for _ = 1, 10 do
      host:set_player_position("duelist", 0.0, Config.SPAWN_DEFAULT_Y, -35.0)
      host:set_player_position(bot.userId, 2.0, Config.SPAWN_DEFAULT_Y, -35.0)
      tick_frames(host, rt, 1)
    end
    assert.are.equal(duelistHpBefore, duelist.health)
    assert.are.equal(botHpBefore, bot.health)
    assert.same(duelistBladesBefore, duelist.blades)
    assert.same(botBladesBefore, bot.blades)

    -- 推进至 2.0s 保护刚结束，立即恢复常规可拼刀与相互伤人
    host:set_player_position("duelist", -120.0, Config.SPAWN_DEFAULT_Y, -35.0)
    host:set_player_position(bot.userId, 120.0, Config.SPAWN_DEFAULT_Y, -35.0)
    tick_frames(host, rt, 51) -- 共推进 61 ticks (> 2.0s)
    assert.is_true(host.now() > spawnNow + 2.0)

    -- 1) 恢复可拼刀：双方完好刀阵贴脸相交立即扣减刀耐久
    local sawClash = false
    for _ = 1, 15 do
      host:set_player_position(bot.userId, 0.0, Config.SPAWN_DEFAULT_Y, -35.0)
      host:set_player_position("duelist", 2.0, Config.SPAWN_DEFAULT_Y, -35.0)
      tick_frames(host, rt, 1)
      if duelist.blades[1] < duelistBladesBefore[1] or bot.blades[1] < botBladesBefore[1] then
        sawClash = true
        break
      end
    end
    assert.is_true(sawClash, "2.0s 保护到期后 AI 蛋仔应立即恢复拼刀")

    -- 2) 恢复可伤人：AI 蛋仔完好刀扫中对手本体造成扣血
    Stats.refill_blades(bot)
    duelist.blades = { 0, 0 }
    local angBot = Geometry.base_angle(bot.anchor, host.now() + DT * 0.5)
    host:set_player_position(bot.userId, 0.0, Config.SPAWN_DEFAULT_Y, -35.0)
    host:set_player_position("duelist", 2.0 * math.cos(angBot), Config.SPAWN_DEFAULT_Y, -35.0 + 2.0 * math.sin(angBot))
    tick_frames(host, rt, 1)
    assert.is_true(duelist.health < duelistHpBefore, "2.0s 保护到期后 AI 蛋仔应立即恢复可伤人")

    -- 3) 恢复可受击：玩家完好刀扫中 AI 蛋仔本体造成扣血
    Stats.refill_blades(duelist)
    bot.blades = { 0, 0 }
    local angDuelist = Geometry.base_angle(duelist.anchor, host.now() + DT * 0.5)
    host:set_player_position("duelist", 0.0, Config.SPAWN_DEFAULT_Y, -35.0)
    host:set_player_position(bot.userId, 2.0 * math.cos(angDuelist), Config.SPAWN_DEFAULT_Y, -35.0 + 2.0 * math.sin(angDuelist))
    tick_frames(host, rt, 1)
    assert.is_true(bot.health < botHpBefore, "2.0s 保护到期后 AI 蛋仔应立即恢复可受击")

    -- 击杀 AI 蛋仔并等待其自动复活重返战场：再次获得完整 2.0s 保护
    local botRec = rt.botManager.bots[bot.userId]
    assert.is_not_nil(botRec)
    botRec.pendingRetire = false
    botRec.liquidityMaxRespawns = 99
    force_kill(host, rt, "duelist", bot.userId)
    host:set_player_position("duelist", -160.0, Config.SPAWN_DEFAULT_Y, 160.0)
    tick_frames(host, rt, 240)
    local botRespawnNow = host.now()
    assert.are.equal(Config.PLAYER_STATE.ALIVE, bot.state)
    assert.is_near(botRespawnNow + 2.0, charBot.attrs.B_ProtectedEnd, 1e-6)
    assert.are.equal(0.0, charBot.attrs.B_InvulnerableEnd)
  end)

  it("AI 蛋仔保护剩余 > 0.25s 时不提前切入追击玩家，<= 0.25s 时解锁接战；保护期内可正常挥刀破冰并拾取掉落物发育", function()
    local host = FakeHost.new({ start_time = 30.0, seed = 13203 })
    local rt = Runtime.new(host, { aiEnabled = true })
    rt:set_ai_target_population(2)

    rt:on_player_join("prey", "Prey")
    local prey = rt:get_player("prey")
    prey.protectedEnd = 0.0
    prey.invulnerableEnd = 0.0
    prey.health = 20
    prey.blades = { 0, 0 }

    local bot = rt:spawn_bot({ tier = "elite", archetype = "hunter" })
    for _ = 1, 5 do
      Stats.apply_upgrade(bot, Config.UPGRADE_TYPE.BLADE_LEVEL, host.now())
    end
    for _ = 1, 2 do
      Stats.apply_upgrade(bot, Config.UPGRADE_TYPE.BLADE_COUNT, host.now())
    end
    Stats.refill_blades(bot)

    -- 推进至保护剩余约 0.50s（> 0.25s 但 < 旧阈值 0.80s），即使近身面对残血无刀玩家也不得切入接战
    host:set_player_position(bot.userId, 0.0, Config.SPAWN_DEFAULT_Y, -35.0)
    host:set_player_position("prey", 8.0, Config.SPAWN_DEFAULT_Y, -35.0)
    tick_frames(host, rt, 45) -- 1.50s 过去，剩余 0.50s
    local remainMid = (bot.protectedEnd or 0.0) - host.now()
    assert.is_true(remainMid > 0.25 and remainMid < 0.80, "expected remain in (0.25, 0.80), got " .. tostring(remainMid))

    local botRec = rt.botManager.bots[bot.userId]
    assert.is_not_nil(botRec)
    assert.are_not.equal(AiConfig.INTENT.ENGAGE, botRec.aiState.currentIntent)
    assert.are_not.equal(AiConfig.INTENT.HUNT_LEADER, botRec.aiState.currentIntent)

    -- 推进至保护剩余约 0.20s（<= 0.25s）：允许提前切入接战
    botRec.aiState.intentStartTime = 0.0
    host:set_player_position(bot.userId, 0.0, Config.SPAWN_DEFAULT_Y, -35.0)
    host:set_player_position("prey", 8.0, Config.SPAWN_DEFAULT_Y, -35.0)
    tick_frames(host, rt, 9) -- 再过 0.30s，剩余 0.20s
    local remainLate = (bot.protectedEnd or 0.0) - host.now()
    assert.is_true(remainLate > 0.0 and remainLate <= 0.25, "expected remain in (0, 0.25], got " .. tostring(remainLate))
    assert.are.equal(AiConfig.INTENT.ENGAGE, botRec.aiState.currentIntent)

    -- 保护期内破冰与拾取掉落物发育（AI 蛋仔与玩家均可正常破冰与拾取）
    local dropId, drop = CombatTestHelpers.spawn_kill_drop(host, rt, {
      killerId = "setup_k",
      victimId = "setup_v",
      x = 40.0,
      y = Config.SPAWN_DEFAULT_Y,
      z = -35.0,
      leaveKiller = true,
      leaveVictim = true,
    })
    assert.is_not_nil(dropId)
    assert.is_not_nil(drop)

    -- 刷新 AI 蛋仔 2.0s 保护，先等待掉落物拾取锁解开，再移动到掉落物上完成拾取
    local protStart = host.now()
    Stats.apply_spawn_protected_state(bot, protStart)
    assert.is_near(protStart + 2.0, bot.protectedEnd, 1e-6)
    local lvBeforePickup = bot.runStats.lv + bot.runStats.cnt + bot.runStats.spd + bot.runStats.len + bot.runStats.move + bot.runStats.hp
    local hpBeforePickup = bot.health
    local heldBeforePickup = bot.heldItem

    host:set_player_position("prey", -160.0, Config.SPAWN_DEFAULT_Y, 160.0)
    host:set_player_position(bot.userId, 100.0, Config.SPAWN_DEFAULT_Y, -35.0)
    tick_frames(host, rt, 12) -- 0.40s > KILL_PICKUP_LOCK_SEC(0.35s)，AI 仍在保护期内（剩余 ~1.6s）
    assert.is_true(bot.protectedEnd > host.now() + 1.0)
    host:set_player_position(bot.userId, drop.x, Config.SPAWN_DEFAULT_Y, drop.z)
    tick_frames(host, rt, 2)
    assert.is_nil(host:get_world_drops()[dropId], "保护期内 AI 蛋仔应可正常拾取掉落物")
    local lvAfterPickup = bot.runStats.lv + bot.runStats.cnt + bot.runStats.spd + bot.runStats.len + bot.runStats.move + bot.runStats.hp
    assert.is_true(
      lvAfterPickup > lvBeforePickup or bot.health ~= hpBeforePickup or bot.heldItem ~= heldBeforePickup,
      "保护期内拾取掉落物应产生发育效果"
    )

    -- 在保护期内验证 AI 蛋仔可正常挥刀破冰（取场上自然生成的同层冰块）
    if rt:get_ice_block_count() == 0 then
      tick_frames(host, rt, 60)
    end
    local targetIce = nil
    for _, b in pairs(rt:get_ice_blocks()) do
      if math.abs((b.y or 0.0) - 0.0) < 0.5 then
        targetIce = b
        break
      end
    end
    if not targetIce then
      for _, b in pairs(rt:get_ice_blocks()) do
        targetIce = b
        break
      end
    end
    assert.is_not_nil(targetIce)
    local iceHpBefore = targetIce.hp
    local iceId = targetIce.id
    Stats.apply_spawn_protected_state(bot, host.now())
    assert.is_true(bot.protectedEnd > host.now() + 1.5)
    local hitObserved = false
    for _ = 1, 20 do
      host:set_player_position(bot.userId, targetIce.x - 2.2, targetIce.y, targetIce.z)
      tick_frames(host, rt, 1)
      local cur = rt:get_ice_blocks()[iceId]
      if cur == nil or cur.hp < iceHpBefore then
        hitObserved = true
        break
      end
    end
    assert.is_true(hitObserved, "保护期内 AI 蛋仔应可正常挥刀破冰")
  end)

  it("保护期内玩家可正常破冰与拾取掉落物；玩家与 AI 蛋仔保护期主动释放无敌盾立即清除剩余保护并单向进攻 (ADR-0002)", function()
    local host = FakeHost.new({ start_time = 40.0, seed = 13204 })
    local rt = Runtime.new(host, { aiEnabled = true })
    rt:set_ai_target_population(2)

    -- 1. 玩家在 5.0s 保护期内仍可正常破冰与拾取掉落物
    rt:on_player_join("hero", "Hero")
    rt:on_player_join("target", "Target")
    local hero = rt:get_player("hero")
    local target = rt:get_player("target")
    local charHero = host:get_character("hero")
    target.protectedEnd = 0.0
    target.invulnerableEnd = 0.0

    -- 生成掉落物并推进等待解锁，确认 hero 仍在保护期内完成拾取
    local dropId, drop = CombatTestHelpers.spawn_kill_drop(host, rt, {
      killerId = "drop_k",
      victimId = "drop_v",
      x = 35.0,
      y = Config.SPAWN_DEFAULT_Y,
      z = -35.0,
      leaveKiller = true,
      leaveVictim = true,
    })
    assert.is_not_nil(dropId)
    assert.is_not_nil(drop)
    Stats.apply_spawn_protected_state(hero, host.now())
    host:set_player_position("hero", 100.0, Config.SPAWN_DEFAULT_Y, -35.0)
    host:set_player_position("target", -160.0, Config.SPAWN_DEFAULT_Y, 160.0)
    tick_frames(host, rt, 12) -- 0.40s > KILL_PICKUP_LOCK_SEC(0.35s)
    assert.is_true(hero.protectedEnd > host.now() + 4.0)
    host:set_player_position("hero", drop.x, Config.SPAWN_DEFAULT_Y, drop.z)
    tick_frames(host, rt, 2)
    assert.is_nil(host:get_world_drops()[dropId], "保护期内玩家应可正常拾取掉落物")

    -- 玩家在保护期内正常破冰
    if rt:get_ice_block_count() == 0 then
      tick_frames(host, rt, 60)
    end
    local ice = nil
    for _, b in pairs(rt:get_ice_blocks()) do
      if math.abs((b.y or 0.0) - 0.0) < 0.5 then
        ice = b
        break
      end
    end
    if not ice then
      for _, b in pairs(rt:get_ice_blocks()) do
        ice = b
        break
      end
    end
    assert.is_not_nil(ice)
    local iceId = ice.id
    local iceHpBefore = ice.hp
    Stats.apply_spawn_protected_state(hero, host.now())
    local heroHitIce = false
    for _ = 1, 20 do
      host:set_player_position("hero", ice.x - 2.2, ice.y, ice.z)
      tick_frames(host, rt, 1)
      local cur = rt:get_ice_blocks()[iceId]
      if cur == nil or cur.hp < iceHpBefore then
        heroHitIce = true
        break
      end
    end
    assert.is_true(heroHitIce, "保护期内玩家应可正常挥刀破冰")

    -- 2. 玩家在 5.0s 保护期间主动释放无敌盾：立即清除剩余保护并单向进攻（己刀免损耐久、对手碎刀、对手扣血、己方免伤）
    Stats.apply_spawn_protected_state(hero, host.now())
    Stats.refill_blades(hero)
    Stats.refill_blades(target)
    assert.is_true(hero.protectedEnd > host.now() + 4.0)

    hero.heldItem = Config.HELD_ITEM.INVULNERABLE_SHIELD
    local shieldNow = host.now()
    local shieldRes = rt:on_intent("hero", { kind = Config.INTENT_KIND.USE_HELD_ITEM })
    assert.is_true(shieldRes.used)
    assert.are.equal(0.0, hero.protectedEnd)
    assert.are.equal(0.0, charHero.attrs.B_ProtectedEnd)
    assert.is_near(shieldNow + Config.INVULNERABLE_SHIELD_DURATION, charHero.attrs.B_InvulnerableEnd, 1e-6)

    local heroHpBefore = hero.health
    local heroBladesBefore = {}
    for i = 1, #hero.blades do
      heroBladesBefore[i] = hero.blades[i]
    end
    local targetHpBefore = target.health
    local targetBladesBefore = {}
    for i = 1, #target.blades do
      targetBladesBefore[i] = target.blades[i]
    end
    local sawTargetBladeLoss = false
    for _ = 1, 95 do
      host:set_player_position("hero", 0.0, Config.SPAWN_DEFAULT_Y, -35.0)
      host:set_player_position("target", 2.8, Config.SPAWN_DEFAULT_Y, -35.0)
      tick_frames(host, rt, 1)
      for i = 1, #target.blades do
        if target.blades[i] < targetBladesBefore[i] then
          sawTargetBladeLoss = true
          break
        end
      end
      if sawTargetBladeLoss then
        break
      end
    end
    assert.is_true(sawTargetBladeLoss, "无敌盾清除保护后应立即恢复对普通对手的拼刀")
    assert.same(heroBladesBefore, hero.blades, "无敌状态下拼刀己方刀耐久不应扣减 (ADR-0002)")
    assert.are.equal(heroHpBefore, hero.health, "无敌状态下己方不应受伤")

    target.blades = { 0, 0 }
    local angHero = Geometry.base_angle(hero.anchor, host.now() + DT * 0.5)
    host:set_player_position("hero", 0.0, Config.SPAWN_DEFAULT_Y, -35.0)
    host:set_player_position("target", 2.0 * math.cos(angHero), Config.SPAWN_DEFAULT_Y, -35.0 + 2.0 * math.sin(angHero))
    tick_frames(host, rt, 1)
    assert.is_true(target.health < targetHpBefore, "无敌状态下应可正常砍伤普通对手")

    -- 3. AI 蛋仔在 2.0s 保护期间主动释放无敌盾：立即清除剩余保护并单向进攻
    local bot = rt:spawn_bot({ tier = "elite", archetype = "brawler" })
    local charBot = host:get_character(bot.userId)
    assert.is_near(host.now() + Config.BOT_SPAWN_PROTECTED_DURATION, charBot.attrs.B_ProtectedEnd, 1e-6)

    bot.heldItem = Config.HELD_ITEM.INVULNERABLE_SHIELD
    local botShieldNow = host.now()
    local botShieldRes = rt:on_intent(bot.userId, { kind = Config.INTENT_KIND.USE_HELD_ITEM })
    assert.is_true(botShieldRes.used)
    assert.are.equal(0.0, bot.protectedEnd)
    assert.are.equal(0.0, charBot.attrs.B_ProtectedEnd)
    assert.is_near(botShieldNow + Config.INVULNERABLE_SHIELD_DURATION, charBot.attrs.B_InvulnerableEnd, 1e-6)

    -- 隔离 hero，让无敌 AI 蛋仔单向砍伤普通 target
    host:set_player_position("hero", -160.0, Config.SPAWN_DEFAULT_Y, 160.0)
    target.blades = { 0, 0 }
    target.health = target.stats.maxHealth
    local targetHpBeforeBot = target.health
    local botHpBefore = bot.health
    local sawBotHit = false
    for _ = 1, 15 do
      local angBot = Geometry.base_angle(bot.anchor, host.now() + DT * 0.5)
      host:set_player_position(bot.userId, 0.0, Config.SPAWN_DEFAULT_Y, -35.0)
      host:set_player_position("target", 2.0 * math.cos(angBot), Config.SPAWN_DEFAULT_Y, -35.0 + 2.0 * math.sin(angBot))
      tick_frames(host, rt, 1)
      if target.health < targetHpBeforeBot then
        sawBotHit = true
        break
      end
    end
    assert.is_true(sawBotHit, "AI 蛋仔保护期开无敌盾清除保护后应立即单向伤人")
    assert.are.equal(botHpBefore, bot.health)
  end)
end)
