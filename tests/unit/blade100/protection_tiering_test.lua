local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
local Stats = require("common.kernel.api").Stats
local FakeHost = require("tests.support.fake_host")
local CombatTestHelpers = require("tests.support.combat_test_helpers")
local Runtime = require("server.app.api").Runtime

local DT = Config.FIXED_DT

local function step_with_physics(host, rt, count)
  for _ = 1, count do
    host:tick_frames(rt, 1, DT)
    host:step_physics(DT, rt)
  end
end

local function sum_run_stats(player)
  local r = player.runStats
  return (r.lv or 0) + (r.cnt or 0) + (r.spd or 0) + (r.len or 0) + (r.move or 0) + (r.hp or 0)
end

local function assert_protected_pickup_and_ice_break(host, rt, actor, opts)
  opts = opts or {}
  local label = opts.label or actor.userId
  local minRemain = opts.minProtectedRemain or 1.0
  local dropId, drop = CombatTestHelpers.spawn_kill_drop(host, rt, {
    killerId = opts.setupKillerId or "setup_k",
    victimId = opts.setupVictimId or "setup_v",
    x = opts.dropX or 40.0,
    y = Config.SPAWN_DEFAULT_Y,
    z = opts.dropZ or -35.0,
    leaveKiller = true,
    leaveVictim = true,
  })
  assert.is_not_nil(dropId)
  assert.is_not_nil(drop)

  -- 刷新保护期，先等待掉落物防瞬吸解开，再移动到掉落物上完成拾取
  local protStart = host.now()
  Stats.apply_spawn_protected_state(actor, protStart)
  local expectedProt = Config.spawn_protected_duration(actor)
  assert.is_near(protStart + expectedProt, actor.protectedEnd, 1e-6)

  local lvBeforePickup = sum_run_stats(actor)
  local hpBeforePickup = actor.health
  local heldBeforePickup = actor.heldItem

  if opts.isolateId then
    host:set_player_position(opts.isolateId, -160.0, Config.SPAWN_DEFAULT_Y, 160.0)
  end
  host:set_player_position(actor.userId, 100.0, Config.SPAWN_DEFAULT_Y, -35.0)
  host:tick_frames(rt, 12, DT) -- 0.40s > KILL_PICKUP_LOCK_SEC(0.35s)，仍在保护期内
  assert.is_true(actor.protectedEnd > host.now() + minRemain)
  host:set_player_position(actor.userId, drop.x, Config.SPAWN_DEFAULT_Y, drop.z)
  host:tick_frames(rt, 2, DT)
  assert.is_nil(host:get_world_drops()[dropId], "保护期内" .. label .. "应可正常拾取掉落物")
  if opts.checkGrowth then
    assert.is_true(
      sum_run_stats(actor) > lvBeforePickup
        or actor.health ~= hpBeforePickup
        or actor.heldItem ~= heldBeforePickup,
      "保护期内拾取掉落物应产生发育效果"
    )
  end

  -- 保护期内正常挥刀破冰（取场上自然生成的同层冰块）
  if rt:get_ice_block_count() == 0 then
    host:tick_frames(rt, 60, DT)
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
  local iceId = targetIce.id
  local iceHpBefore = targetIce.hp
  Stats.apply_spawn_protected_state(actor, host.now())
  assert.is_true(actor.protectedEnd > host.now() + minRemain)
  local hitObserved = false
  for _ = 1, 20 do
    host:set_player_position(actor.userId, targetIce.x - 2.2, targetIce.y, targetIce.z)
    host:tick_frames(rt, 1, DT)
    local cur = rt:get_ice_blocks()[iceId]
    if cur == nil or cur.hp < iceHpBefore then
      hitObserved = true
      break
    end
  end
  assert.is_true(hitObserved, "保护期内" .. label .. "应可正常挥刀破冰")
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
    host:tick_frames(rt, 1, DT)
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
    host:tick_frames(rt, 240, DT)
    local autoRespawnNow = host.now()
    assert.are.equal(Config.PLAYER_STATE.ALIVE, hero.state)
    assert.is_near(autoRespawnNow + 5.0, charHero.attrs.B_ProtectedEnd, 1e-6)
    assert.are.equal(0.0, charHero.attrs.B_InvulnerableEnd)

    -- 2. 免费复活后宽限期内购买保级复活：恢复快照并刷新完整 5.0s 保护
    host:tick_frames(rt, 30, DT)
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
      host:tick_frames(rt, 1, DT)
    end
    assert.are.equal(duelistHpBefore, duelist.health)
    assert.are.equal(botHpBefore, bot.health)
    assert.same(duelistBladesBefore, duelist.blades)
    assert.same(botBladesBefore, bot.blades)

    -- 推进至 2.0s 保护刚结束，立即恢复常规可拼刀与相互伤人
    host:set_player_position("duelist", -120.0, Config.SPAWN_DEFAULT_Y, -35.0)
    host:set_player_position(bot.userId, 120.0, Config.SPAWN_DEFAULT_Y, -35.0)
    host:tick_frames(rt, 51, DT) -- 共推进 61 ticks (> 2.0s)
    assert.is_true(host.now() > spawnNow + 2.0)

    -- 1) 恢复可拼刀：双方完好刀阵贴脸相交立即扣减刀耐久
    local sawClash = false
    for _ = 1, 15 do
      host:set_player_position(bot.userId, 0.0, Config.SPAWN_DEFAULT_Y, -35.0)
      host:set_player_position("duelist", 2.0, Config.SPAWN_DEFAULT_Y, -35.0)
      host:tick_frames(rt, 1, DT)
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
    host:tick_frames(rt, 1, DT)
    assert.is_true(duelist.health < duelistHpBefore, "2.0s 保护到期后 AI 蛋仔应立即恢复可伤人")

    -- 3) 恢复可受击：玩家完好刀扫中 AI 蛋仔本体造成扣血
    Stats.refill_blades(duelist)
    bot.blades = { 0, 0 }
    local angDuelist = Geometry.base_angle(duelist.anchor, host.now() + DT * 0.5)
    host:set_player_position("duelist", 0.0, Config.SPAWN_DEFAULT_Y, -35.0)
    host:set_player_position(bot.userId, 2.0 * math.cos(angDuelist), Config.SPAWN_DEFAULT_Y, -35.0 + 2.0 * math.sin(angDuelist))
    host:tick_frames(rt, 1, DT)
    assert.is_true(bot.health < botHpBefore, "2.0s 保护到期后 AI 蛋仔应立即恢复可受击")

    -- 击杀 AI 蛋仔并等待其自动复活重返战场：再次获得完整 2.0s 保护
    local botRec = rt.botManager.bots[bot.userId]
    assert.is_not_nil(botRec)
    botRec.pendingRetire = false
    botRec.liquidityMaxRespawns = 99
    force_kill(host, rt, "duelist", bot.userId)
    host:set_player_position("duelist", -160.0, Config.SPAWN_DEFAULT_Y, 160.0)
    host:tick_frames(rt, 240, DT)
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

    -- 西侧放置可发育冰块、东侧近距放置残血无刀玩家，通过 host:step_physics 观测实际移动轨迹
    rt.arena:spawn_gm_ice(Config.ICE_KIND.NORMAL, -14.0, 0.0, -35.0, host.rand, host.now())
    host:set_player_position(bot.userId, 0.0, 0.0, -35.0)
    host:set_player_position("prey", 8.0, 0.0, -35.0)

    -- 阶段 1：推进至保护剩余约 0.80s -> 0.43s（全程 > 0.25s 但 < 旧阈值 0.80s），经物理驱动验证不向玩家逼近贴脸
    host:tick_frames(rt, 36, DT) -- 1.20s 过去，剩余 0.80s
    host:set_player_position(bot.userId, 0.0, 0.0, -35.0)
    host:set_player_position("prey", 8.0, 0.0, -35.0)
    local distBeforeMid = 8.0
    step_with_physics(host, rt, 11) -- 再过 ~0.37s，剩余 ~0.43s（仍 > 0.25s）
    local remainMid = (bot.protectedEnd or 0.0) - host.now()
    assert.is_true(remainMid > 0.25 and remainMid < 0.80, "expected remain in (0.25, 0.80), got " .. tostring(remainMid))
    local bxMid, _, bzMid = host.get_player_position(bot.userId)
    local distAfterMid = Geometry.xz_distance(bxMid, bzMid, 8.0, -35.0)
    assert.is_true(
      distAfterMid >= distBeforeMid - 0.5,
      string.format("保护剩余 %.2fs (>0.25s) 不得向玩家逼近贴脸，实际位移后距玩家 %.2fm (x=%.2f)", remainMid, distAfterMid, bxMid)
    )
    assert.are.equal(20, prey.health)

    -- 阶段 2：自然推进进入保护剩余 <= 0.25s 提前接战窗口，经物理驱动观测 AI 蛋仔主动转向追击残血玩家
    host:tick_frames(rt, 7, DT) -- 再过 ~0.23s，剩余 ~0.20s (<= 0.25s)
    local remainWindowStart = (bot.protectedEnd or 0.0) - host.now()
    assert.is_true(
      remainWindowStart > 0.0 and remainWindowStart <= 0.25,
      "expected remain in (0, 0.25], got " .. tostring(remainWindowStart)
    )
    host:set_player_position(bot.userId, 0.0, 0.0, -35.0)
    host:set_player_position("prey", 8.0, 0.0, -35.0)
    step_with_physics(host, rt, 6) -- 在剩余 ~0.20s 内驱动物理位移，应明显朝 +X 逼近玩家
    local bxLate, _, bzLate = host.get_player_position(bot.userId)
    local distAfterLate = Geometry.xz_distance(bxLate, bzLate, 8.0, -35.0)
    assert.is_true(
      bxLate > 0.5 and distAfterLate < distBeforeMid - 0.5,
      string.format("保护剩余 <= 0.25s 应切入追击玩家，实际 x=%.2f, 距玩家 %.2fm", bxLate, distAfterLate)
    )

    -- 保护期内破冰与拾取掉落物发育（复用共享保护期发育断言）
    assert_protected_pickup_and_ice_break(host, rt, bot, {
      label = "AI 蛋仔",
      minProtectedRemain = 1.0,
      isolateId = "prey",
      setupKillerId = "setup_k",
      setupVictimId = "setup_v",
      dropX = 40.0,
      dropZ = -35.0,
      checkGrowth = true,
    })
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

    assert_protected_pickup_and_ice_break(host, rt, hero, {
      label = "玩家",
      minProtectedRemain = 4.0,
      isolateId = "target",
      setupKillerId = "drop_k",
      setupVictimId = "drop_v",
      dropX = 35.0,
      dropZ = -35.0,
      checkGrowth = false,
    })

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
      host:tick_frames(rt, 1, DT)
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
    host:tick_frames(rt, 1, DT)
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
      host:tick_frames(rt, 1, DT)
      if target.health < targetHpBeforeBot then
        sawBotHit = true
        break
      end
    end
    assert.is_true(sawBotHit, "AI 蛋仔保护期开无敌盾清除保护后应立即单向伤人")
    assert.are.equal(botHpBefore, bot.health)
  end)
end)
