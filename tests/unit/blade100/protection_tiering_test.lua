local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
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

local function sum_run_stats(snap)
  local r = snap and snap.runStats or {}
  return (r.lv or 0) + (r.cnt or 0) + (r.spd or 0) + (r.len or 0) + (r.move or 0) + (r.hp or 0)
end

local function give_bot_drop_and_pickup(host, rt, botUid, spec)
  local bx, by, bz = host.ports.world.get_player_position(botUid)
  local drop = rt.arena:spawn_drop({
    source = "gm",
    rewardKind = spec.rewardKind,
    rewardId = spec.rewardId,
    rewardType = spec.rewardType,
    originX = bx,
    originZ = bz,
    x = bx,
    y = by,
    z = bz,
    pickupLockSec = 0.0,
    ttlSec = 30.0,
  }, host.ports.clock.now())
  host:set_player_position(botUid, bx, by, bz)
  host:tick_frames(rt, 2, DT)
  return drop
end

local function assert_protected_pickup_and_ice_break(host, rt, actorUid, opts)
  opts = opts or {}
  local label = opts.label or actorUid
  local minRemain = opts.minProtectedRemain or 1.0
  local dropX = opts.dropX or 40.0
  local dropZ = opts.dropZ or -35.0
  local now0 = host.ports.clock.now()
  local drop = rt.arena:spawn_drop({
    source = "kill",
    rewardKind = "upgrade",
    rewardId = "blade_level",
    rewardType = Config.UPGRADE_TYPE.BLADE_LEVEL,
    originX = dropX,
    originZ = dropZ,
    x = dropX,
    y = Config.SPAWN_DEFAULT_Y,
    z = dropZ,
    pickupLockSec = Config.KILL_PICKUP_LOCK_SEC,
    ttlSec = 30.0,
  }, now0)
  assert.is_not_nil(drop)

  local snapBefore = rt:get_player_snapshot(actorUid)
  assert.is_not_nil(snapBefore)
  local lvBeforePickup = sum_run_stats(snapBefore)
  local hpBeforePickup = snapBefore.health
  local heldBeforePickup = snapBefore.heldItem

  if opts.isolateId then
    host:set_player_position(opts.isolateId, -160.0, Config.SPAWN_DEFAULT_Y, 160.0)
  end
  host:set_player_position(actorUid, 100.0, Config.SPAWN_DEFAULT_Y, -35.0)
  host:tick_frames(rt, 12, DT) -- 0.40s > KILL_PICKUP_LOCK_SEC(0.35s)，仍在保护期内
  local charActor = host:get_character(actorUid)
  assert.is_true((charActor.attrs.B_ProtectedEnd or 0.0) > host.ports.clock.now() + minRemain)
  host:set_player_position(actorUid, drop.x, Config.SPAWN_DEFAULT_Y, drop.z)
  host:tick_frames(rt, 2, DT)
  assert.is_nil(rt.arena:get_drop_view()[drop.id], "保护期内" .. label .. "应可正常拾取掉落物")
  if opts.checkGrowth then
    local snapAfter = rt:get_player_snapshot(actorUid)
    assert.is_true(
      sum_run_stats(snapAfter) > lvBeforePickup
        or snapAfter.health ~= hpBeforePickup
        or snapAfter.heldItem ~= heldBeforePickup,
      "保护期内拾取掉落物应产生发育效果"
    )
  end

  -- 保护期内正常挥刀破冰（在开阔 L0 区域生成冰块，避开高台承重结构与宽坡）
  local targetIce = rt.arena:spawn_gm_ice(
    Config.ICE_KIND.NORMAL,
    0.0,
    Config.SPAWN_DEFAULT_Y,
    -45.0,
    host.ports.clock.rand,
    host.ports.clock.now()
  )
  assert.is_not_nil(targetIce)
  local iceId = targetIce.id
  local iceHpBefore = targetIce.hp
  assert.is_true((charActor.attrs.B_ProtectedEnd or 0.0) > host.ports.clock.now() + 0.5)
  local hitObserved = false
  for _ = 1, 45 do
    host:set_player_position(actorUid, targetIce.x - 2.2, targetIce.y, targetIce.z)
    host:tick_frames(rt, 1, DT)
    local cur = rt.arena:get_ice_view()[iceId]
    if cur == nil or cur.hp < iceHpBefore then
      hitObserved = true
      break
    end
  end
  assert.is_true(hitObserved, "保护期内" .. label .. "应可正常挥刀破冰")
end

describe("blade100 protection tiering & ADR-0002 semantics (#132)", function()
  it("玩家出生与免费/乐园币/阵亡期保级/宽限期保级复活均获得 5.0s 保护；传送符落地获得 0.2s 保护", function()
    local host = FakeHost.new({ start_time = 10.0, seed = 13201 })
    local rt = Runtime.new(host.ports, { aiEnabled = true, targetPopulation = 0, maxBots = 4 })

    rt:on_player_join("killer", "Killer")
    rt:on_player_join("hero", "Hero")
    CombatTestHelpers.gm_upgrade(rt, "killer", "lv", 19)
    local charHero = host:get_character("hero")
    assert.is_near(10.0 + 5.0, charHero.attrs.B_ProtectedEnd, 1e-6)
    assert.are.equal(0.0, charHero.attrs.B_InvulnerableEnd)

    -- 1. 玩家免费自动复活：8s 倒计时后重返战场，同步属性 B_ProtectedEnd = now + 5.0s
    CombatTestHelpers.kill_by_pvp(host, rt, "killer", "hero", { breakVictimBlades = true })
    host:set_player_position("killer", -160.0, Config.SPAWN_DEFAULT_Y, 160.0)
    host:tick_frames(rt, 240, DT)
    local autoRespawnNow = host.ports.clock.now()
    assert.are.equal(Config.PLAYER_STATE.ALIVE, rt:get_player_snapshot("hero").state)
    assert.is_near(autoRespawnNow + 5.0, charHero.attrs.B_ProtectedEnd, 1e-6)
    assert.are.equal(0.0, charHero.attrs.B_InvulnerableEnd)

    -- 2. 免费复活后宽限期内购买保级复活：恢复快照并刷新完整 5.0s 保护
    host:tick_frames(rt, 30, DT)
    local keepGraceRes = rt:on_purchase_completed("hero", Config.GOODS_ID.KEEP_RESPAWN, 1, "tx_132_grace")
    local graceNow = host.ports.clock.now()
    assert.is_true(keepGraceRes.ok)
    assert.is_true(keepGraceRes.recovered)
    assert.is_near(graceNow + 5.0, charHero.attrs.B_ProtectedEnd, 1e-6)
    assert.are.equal(0.0, charHero.attrs.B_InvulnerableEnd)

    -- 3. 阵亡期购买乐园币复活：立即复活并获得完整 5.0s 保护
    CombatTestHelpers.kill_by_pvp(host, rt, "killer", "hero", { breakVictimBlades = true })
    local coinRes = rt:on_purchase_completed("hero", Config.GOODS_ID.COIN_RESPAWN, 1, "tx_132_coin")
    local coinNow = host.ports.clock.now()
    assert.is_true(coinRes.ok)
    assert.are.equal(Config.PLAYER_STATE.ALIVE, rt:get_player_snapshot("hero").state)
    assert.is_near(coinNow + 5.0, charHero.attrs.B_ProtectedEnd, 1e-6)
    assert.are.equal(0.0, charHero.attrs.B_InvulnerableEnd)

    -- 4. 阵亡期购买保级复活：立即复活并获得完整 5.0s 保护
    CombatTestHelpers.kill_by_pvp(host, rt, "killer", "hero", { breakVictimBlades = true })
    local keepDeadRes = rt:on_purchase_completed("hero", Config.GOODS_ID.KEEP_RESPAWN, 1, "tx_132_keep_dead")
    local keepDeadNow = host.ports.clock.now()
    assert.is_true(keepDeadRes.ok)
    assert.are.equal(Config.PLAYER_STATE.ALIVE, rt:get_player_snapshot("hero").state)
    assert.is_near(keepDeadNow + 5.0, charHero.attrs.B_ProtectedEnd, 1e-6)
    assert.are.equal(0.0, charHero.attrs.B_InvulnerableEnd)

    -- 5. 玩家与 AI 蛋仔释放传送符落地均对应 0.2s 保护
    CombatTestHelpers.wait_immunity_end(host, rt, { "hero" })
    CombatTestHelpers.gm_give_item(rt, "hero", Config.HELD_ITEM.TELEPORT)
    host:set_player_position("hero", 0.0, Config.SPAWN_DEFAULT_Y, -35.0)
    local tpNow = host.ports.clock.now()
    local tpRes = rt:on_intent("hero", { kind = Config.INTENT_KIND.USE_HELD_ITEM, dir = { x = 1.0, z = 0.0 } })
    assert.is_true(tpRes.used)
    assert.is_near(tpNow + 0.2, charHero.attrs.B_ProtectedEnd, 1e-6)

    local bot = rt:spawn_bot({ tier = "standard", archetype = "farmer" })
    local botUid = bot.userId
    local charBot = host:get_character(botUid)
    CombatTestHelpers.wait_immunity_end(host, rt, { botUid })
    host:set_player_position(botUid, -20.0, Config.SPAWN_DEFAULT_Y, -35.0)
    give_bot_drop_and_pickup(host, rt, botUid, {
      rewardKind = "held",
      rewardId = Config.HELD_ITEM.TELEPORT,
    })
    assert.are.equal(Config.HELD_ITEM.TELEPORT, rt:get_player_snapshot(botUid).heldItem)
    host:set_player_position(botUid, -20.0, Config.SPAWN_DEFAULT_Y, -35.0)
    local botTpNow = host.ports.clock.now()
    local botTpRes = rt:on_intent(botUid, { kind = Config.INTENT_KIND.USE_HELD_ITEM, dir = { x = 1.0, z = 0.0 } })
    assert.is_true(botTpRes.used)
    assert.is_near(botTpNow + 0.2, charBot.attrs.B_ProtectedEnd, 1e-6)
  end)

  it("AI 蛋仔出生入场与复活重返战场均获得 2.0s 保护；保护期内互不拼刀伤人，2.0s 到期后立即恢复常规拼刀与伤人", function()
    local host = FakeHost.new({ start_time = 20.0, seed = 13202 })
    local rt = Runtime.new(host.ports, { aiEnabled = true, targetPopulation = 0, maxBots = 4 })

    rt:on_player_join("duelist", "Duelist")
    CombatTestHelpers.wait_immunity_end(host, rt, { "duelist" })

    -- AI 蛋仔出生入场：同步属性 B_ProtectedEnd = now + 2.0s
    local spawnNow = host.ports.clock.now()
    local bot = rt:spawn_bot({ tier = "standard", archetype = "brawler" })
    local botUid = bot.userId
    local charBot = host:get_character(botUid)
    assert.is_near(spawnNow + 2.0, charBot.attrs.B_ProtectedEnd, 1e-6)
    assert.are.equal(0.0, charBot.attrs.B_InvulnerableEnd)

    -- 保护期内贴脸不拼刀、不伤人、不受伤
    local duelistSnap0 = rt:get_player_snapshot("duelist")
    local botSnap0 = rt:get_player_snapshot(botUid)
    local duelistHpBefore = duelistSnap0.health
    local botHpBefore = botSnap0.health
    local duelistBladesBefore = { duelistSnap0.blades[1], duelistSnap0.blades[2] }
    local botBladesBefore = { botSnap0.blades[1], botSnap0.blades[2] }
    for _ = 1, 10 do
      host:set_player_position("duelist", 0.0, Config.SPAWN_DEFAULT_Y, -35.0)
      host:set_player_position(botUid, 2.0, Config.SPAWN_DEFAULT_Y, -35.0)
      host:tick_frames(rt, 1, DT)
    end
    local duelistSnap1 = rt:get_player_snapshot("duelist")
    local botSnap1 = rt:get_player_snapshot(botUid)
    assert.are.equal(duelistHpBefore, duelistSnap1.health)
    assert.are.equal(botHpBefore, botSnap1.health)
    assert.same(duelistBladesBefore, duelistSnap1.blades)
    assert.same(botBladesBefore, botSnap1.blades)

    -- 推进至 2.0s 保护刚结束，立即恢复常规可拼刀与相互伤人
    host:set_player_position("duelist", -120.0, Config.SPAWN_DEFAULT_Y, -35.0)
    host:set_player_position(botUid, 120.0, Config.SPAWN_DEFAULT_Y, -35.0)
    host:tick_frames(rt, 51, DT) -- 共推进 61 ticks (> 2.0s)
    assert.is_true(host.ports.clock.now() > spawnNow + 2.0)

    -- 1) 恢复可拼刀：双方完好刀阵贴脸相交立即扣减刀耐久
    local sawClash = false
    for _ = 1, 15 do
      host:set_player_position(botUid, 0.0, Config.SPAWN_DEFAULT_Y, -35.0)
      host:set_player_position("duelist", 2.0, Config.SPAWN_DEFAULT_Y, -35.0)
      host:tick_frames(rt, 1, DT)
      local ds = rt:get_player_snapshot("duelist")
      local bs = rt:get_player_snapshot(botUid)
      if ds.blades[1] < duelistBladesBefore[1] or bs.blades[1] < botBladesBefore[1] then
        sawClash = true
        break
      end
    end
    assert.is_true(sawClash, "2.0s 保护到期后 AI 蛋仔应立即恢复拼刀")

    -- 2) 恢复可伤人：AI 蛋仔完好刀扫中对手本体造成扣血
    CombatTestHelpers.gm_break_all_blades(rt, "duelist")
    local bsNow = rt:get_player_snapshot(botUid)
    local aliveSlot = CombatTestHelpers.find_alive_blade_slot(bsNow)
    if aliveSlot == nil then
      host:set_player_position("duelist", -120.0, Config.SPAWN_DEFAULT_Y, -35.0)
      host:set_player_position(botUid, 120.0, Config.SPAWN_DEFAULT_Y, -35.0)
      host:tick_frames(rt, math.ceil(Config.REFORGE_DURATION / DT) + 1, DT)
      CombatTestHelpers.gm_break_all_blades(rt, "duelist")
      bsNow = rt:get_player_snapshot(botUid)
      aliveSlot = CombatTestHelpers.find_alive_blade_slot(bsNow)
    end
    assert.is_not_nil(aliveSlot)
    local duelistHpPreBotHit = rt:get_player_snapshot("duelist").health
    local botAnchor = CombatTestHelpers.get_anchor(host, botUid)
    local angBot = Geometry.slot_angle(Geometry.base_angle(botAnchor, host.ports.clock.now() + DT * 0.5), aliveSlot, bsNow.bladeCount)
    host:set_player_position(botUid, 0.0, Config.SPAWN_DEFAULT_Y, -35.0)
    host:set_player_position("duelist", 2.0 * math.cos(angBot), Config.SPAWN_DEFAULT_Y, -35.0 + 2.0 * math.sin(angBot))
    host:tick_frames(rt, 1, DT)
    assert.is_true(rt:get_player_snapshot("duelist").health < duelistHpPreBotHit, "2.0s 保护到期后 AI 蛋仔应立即恢复可伤人")

    -- 3) 恢复可受击：玩家完好刀扫中 AI 蛋仔本体造成扣血
    CombatTestHelpers.gm_reset_stats(rt, "duelist")
    CombatTestHelpers.gm_upgrade(rt, "duelist", "lv", 19)
    local botHpPreHit = rt:get_player_snapshot(botUid).health
    CombatTestHelpers.damage_player_to(host, rt, botUid, botHpPreHit - 100, { x = 0.0, y = Config.SPAWN_DEFAULT_Y, z = -35.0, allowClash = true })
    assert.is_true(rt:get_player_snapshot(botUid).health < botHpPreHit, "2.0s 保护到期后 AI 蛋仔应立即恢复可受击")

    -- 击杀 AI 蛋仔并等待其自动复活重返战场：提升目标人口使该 AI 蛋仔走正常复活而非超员退役，再次获得完整 2.0s 保护
    assert.is_true(rt:on_gm_command("duelist", { action = "ai_set_target", count = 4 }, true).ok)
    CombatTestHelpers.kill_by_pvp(host, rt, "duelist", botUid)
    host:set_player_position("duelist", -160.0, Config.SPAWN_DEFAULT_Y, 160.0)
    host:tick_frames(rt, 240, DT)
    local botRespawnNow = host.ports.clock.now()
    local botRespawnSnap = rt:get_player_snapshot(botUid)
    assert.is_not_nil(botRespawnSnap)
    assert.are.equal(Config.PLAYER_STATE.ALIVE, botRespawnSnap.state)
    assert.is_near(botRespawnNow + 2.0, charBot.attrs.B_ProtectedEnd, 1e-6)
    assert.are.equal(0.0, charBot.attrs.B_InvulnerableEnd)
  end)

  it("AI 蛋仔保护剩余 > 0.25s 时不提前切入追击玩家，<= 0.25s 时解锁接战；保护期内可正常挥刀破冰并拾取掉落物发育", function()
    local host = FakeHost.new({ start_time = 30.0, seed = 13203 })
    local rt = Runtime.new(host.ports, { aiEnabled = true, targetPopulation = 0, maxBots = 4 })

    rt:on_player_join("prey", "Prey")
    CombatTestHelpers.wait_immunity_end(host, rt, { "prey" })
    CombatTestHelpers.damage_player_to(host, rt, "prey", 20, { x = 8.0, y = 0.0, z = -35.0, allowClash = true })
    CombatTestHelpers.gm_break_all_blades(rt, "prey")

    local bot = rt:spawn_bot({ tier = "elite", archetype = "hunter", x = 0.0, y = 0.0, z = -35.0 })
    local botUid = bot.userId
    local charBot = host:get_character(botUid)
    for _ = 1, 3 do
      give_bot_drop_and_pickup(host, rt, botUid, {
        rewardKind = "upgrade",
        rewardId = "blade_level",
        rewardType = Config.UPGRADE_TYPE.BLADE_LEVEL,
      })
    end
    for _ = 1, 2 do
      give_bot_drop_and_pickup(host, rt, botUid, {
        rewardKind = "upgrade",
        rewardId = "blade_count",
        rewardType = Config.UPGRADE_TYPE.BLADE_COUNT,
      })
    end

    -- 西侧放置可发育冰块、东侧近距放置残血无刀玩家，通过 host:step_physics 观测实际移动轨迹
    rt.arena:spawn_gm_ice(Config.ICE_KIND.NORMAL, -14.0, 0.0, -35.0, host.ports.clock.rand, host.ports.clock.now())
    host:set_player_position(botUid, 0.0, 0.0, -35.0)
    host:set_player_position("prey", 8.0, 0.0, -35.0)
    CombatTestHelpers.gm_break_all_blades(rt, "prey")

    -- 阶段 1：推进至保护剩余约 0.80s -> 0.43s（全程 > 0.25s 但 < 旧阈值 0.80s），经物理驱动验证不向玩家逼近贴脸
    local remainNow = (charBot.attrs.B_ProtectedEnd or 0.0) - host.ports.clock.now()
    local ticksTo080 = math.max(0, math.floor((remainNow - 0.78) / DT))
    host:tick_frames(rt, ticksTo080, DT)
    host:set_player_position(botUid, 0.0, 0.0, -35.0)
    host:set_player_position("prey", 8.0, 0.0, -35.0)
    CombatTestHelpers.gm_break_all_blades(rt, "prey")
    local distBeforeMid = 8.0
    step_with_physics(host, rt, 11) -- 再过 ~0.37s，剩余 ~0.41s（仍 > 0.25s）
    local remainMid = (charBot.attrs.B_ProtectedEnd or 0.0) - host.ports.clock.now()
    assert.is_true(remainMid > 0.25 and remainMid < 0.80, "expected remain in (0.25, 0.80), got " .. tostring(remainMid))
    local bxMid, _, bzMid = host.ports.world.get_player_position(botUid)
    local distAfterMid = Geometry.xz_distance(bxMid, bzMid, 8.0, -35.0)
    assert.is_true(
      distAfterMid >= distBeforeMid - 0.5,
      string.format("保护剩余 %.2fs (>0.25s) 不得向玩家逼近贴脸，实际位移后距玩家 %.2fm (x=%.2f)", remainMid, distAfterMid, bxMid)
    )
    assert.are.equal(20, rt:get_player_snapshot("prey").health)

    -- 阶段 2：自然推进进入保护剩余 <= 0.25s 提前接战窗口，经物理驱动观测 AI 蛋仔主动转向追击残血玩家
    local ticksTo020 = math.max(1, math.ceil((remainMid - 0.20) / DT))
    host:tick_frames(rt, ticksTo020, DT)
    local remainWindowStart = (charBot.attrs.B_ProtectedEnd or 0.0) - host.ports.clock.now()
    assert.is_true(
      remainWindowStart > 0.0 and remainWindowStart <= 0.25,
      "expected remain in (0, 0.25], got " .. tostring(remainWindowStart)
    )
    host:set_player_position(botUid, 0.0, 0.0, -35.0)
    host:set_player_position("prey", 8.0, 0.0, -35.0)
    CombatTestHelpers.gm_break_all_blades(rt, "prey")
    step_with_physics(host, rt, 6) -- 在剩余 ~0.20s 内驱动物理位移，应明显朝 +X 逼近玩家
    local bxLate, _, bzLate = host.ports.world.get_player_position(botUid)
    local distAfterLate = Geometry.xz_distance(bxLate, bzLate, 8.0, -35.0)
    assert.is_true(
      bxLate > 0.5 and distAfterLate < distBeforeMid - 0.5,
      string.format("保护剩余 <= 0.25s 应切入追击玩家，实际 x=%.2f, 距玩家 %.2fm", bxLate, distAfterLate)
    )

    -- 保护期内破冰与拾取掉落物发育（新生成保护态 AI 蛋仔走真实 2.0s 保护窗口）
    local freshBot = rt:spawn_bot({ tier = "standard", archetype = "farmer", x = 100.0, y = 0.0, z = -35.0 })
    assert_protected_pickup_and_ice_break(host, rt, freshBot.userId, {
      label = "AI 蛋仔",
      minProtectedRemain = 1.0,
      isolateId = "prey",
      dropX = 40.0,
      dropZ = -35.0,
      checkGrowth = true,
    })
  end)

  it("保护期内玩家可正常破冰与拾取掉落物；玩家与 AI 蛋仔保护期主动释放无敌盾立即清除剩余保护并单向进攻 (ADR-0002)", function()
    local host = FakeHost.new({ start_time = 40.0, seed = 13204 })
    local rt = Runtime.new(host.ports, { aiEnabled = true, targetPopulation = 0, maxBots = 4 })

    -- 先让 target 渡过出生保护，再让 hero 入场以拥有完整 5.0s 保护期
    rt:on_player_join("target", "Target")
    CombatTestHelpers.wait_immunity_end(host, rt, { "target" })

    rt:on_player_join("hero", "Hero")
    local charHero = host:get_character("hero")

    -- 1. 玩家在 5.0s 保护期内仍可正常破冰与拾取掉落物
    assert_protected_pickup_and_ice_break(host, rt, "hero", {
      label = "玩家",
      minProtectedRemain = 3.5,
      isolateId = "target",
      dropX = 35.0,
      dropZ = -35.0,
      checkGrowth = false,
    })

    -- 2. 玩家在 5.0s 保护期间主动释放无敌盾：立即清除剩余保护并单向进攻（己刀免损耐久、对手碎刀、对手扣血、己方免伤）
    assert.is_true((charHero.attrs.B_ProtectedEnd or 0.0) > host.ports.clock.now() + 2.0)
    CombatTestHelpers.gm_give_item(rt, "hero", Config.HELD_ITEM.INVULNERABLE_SHIELD)
    local shieldNow = host.ports.clock.now()
    local shieldRes = rt:on_intent("hero", { kind = Config.INTENT_KIND.USE_HELD_ITEM })
    assert.is_true(shieldRes.used)
    assert.is_false(rt:get_player_snapshot("hero").isProtected)
    assert.are.equal(0.0, charHero.attrs.B_ProtectedEnd)
    assert.is_near(shieldNow + Config.INVULNERABLE_SHIELD_DURATION, charHero.attrs.B_InvulnerableEnd, 1e-6)

    local heroSnap0 = rt:get_player_snapshot("hero")
    local targetSnap0 = rt:get_player_snapshot("target")
    local heroHpBefore = heroSnap0.health
    local heroBladesBefore = {}
    for i = 1, #heroSnap0.blades do
      heroBladesBefore[i] = heroSnap0.blades[i]
    end
    local targetHpBefore = targetSnap0.health
    local targetBladesBefore = {}
    for i = 1, #targetSnap0.blades do
      targetBladesBefore[i] = targetSnap0.blades[i]
    end
    local sawTargetBladeLoss = false
    for _ = 1, 95 do
      host:set_player_position("hero", 0.0, Config.SPAWN_DEFAULT_Y, -35.0)
      host:set_player_position("target", 2.8, Config.SPAWN_DEFAULT_Y, -35.0)
      host:tick_frames(rt, 1, DT)
      local ts = rt:get_player_snapshot("target")
      for i = 1, #ts.blades do
        if ts.blades[i] < targetBladesBefore[i] then
          sawTargetBladeLoss = true
          break
        end
      end
      if sawTargetBladeLoss then
        break
      end
    end
    local heroSnapAfterClash = rt:get_player_snapshot("hero")
    assert.is_true(sawTargetBladeLoss, "无敌盾清除保护后应立即恢复对普通对手的拼刀")
    assert.same(heroBladesBefore, heroSnapAfterClash.blades, "无敌状态下拼刀己方刀耐久不应扣减 (ADR-0002)")
    assert.are.equal(heroHpBefore, heroSnapAfterClash.health, "无敌状态下己方不应受伤")

    CombatTestHelpers.gm_break_all_blades(rt, "target")
    local heroAnchor = CombatTestHelpers.get_anchor(host, "hero")
    local angHero = Geometry.base_angle(heroAnchor, host.ports.clock.now() + DT * 0.5)
    host:set_player_position("hero", 0.0, Config.SPAWN_DEFAULT_Y, -35.0)
    host:set_player_position("target", 2.0 * math.cos(angHero), Config.SPAWN_DEFAULT_Y, -35.0 + 2.0 * math.sin(angHero))
    host:tick_frames(rt, 1, DT)
    assert.is_true(rt:get_player_snapshot("target").health < targetHpBefore, "无敌状态下应可正常砍伤普通对手")

    -- 3. AI 蛋仔在 2.0s 保护期间主动释放无敌盾：立即清除剩余保护并单向进攻
    host:set_player_position("hero", -160.0, Config.SPAWN_DEFAULT_Y, 160.0)
    host:set_player_position("target", 160.0, Config.SPAWN_DEFAULT_Y, -160.0)
    local bot = rt:spawn_bot({ tier = "elite", archetype = "brawler", x = 20.0, y = Config.SPAWN_DEFAULT_Y, z = -35.0 })
    local botUid = bot.userId
    local charBot = host:get_character(botUid)
    assert.is_near(host.ports.clock.now() + Config.BOT_SPAWN_PROTECTED_DURATION, charBot.attrs.B_ProtectedEnd, 1e-6)

    give_bot_drop_and_pickup(host, rt, botUid, {
      rewardKind = "held",
      rewardId = Config.HELD_ITEM.INVULNERABLE_SHIELD,
    })
    assert.are.equal(Config.HELD_ITEM.INVULNERABLE_SHIELD, rt:get_player_snapshot(botUid).heldItem)
    local botShieldNow = host.ports.clock.now()
    local botShieldRes = rt:on_intent(botUid, { kind = Config.INTENT_KIND.USE_HELD_ITEM })
    assert.is_true(botShieldRes.used)
    assert.is_false(rt:get_player_snapshot(botUid).isProtected)
    assert.are.equal(0.0, charBot.attrs.B_ProtectedEnd)
    assert.is_near(botShieldNow + Config.INVULNERABLE_SHIELD_DURATION, charBot.attrs.B_InvulnerableEnd, 1e-6)

    -- 隔离 hero，让无敌 AI 蛋仔单向砍伤普通 target
    CombatTestHelpers.gm_break_all_blades(rt, "target")
    local targetHpBeforeBot = rt:get_player_snapshot("target").health
    local botHpBefore = rt:get_player_snapshot(botUid).health
    local sawBotHit = false
    for _ = 1, 15 do
      local botAnchor = CombatTestHelpers.get_anchor(host, botUid)
      local angBot = Geometry.base_angle(botAnchor, host.ports.clock.now() + DT * 0.5)
      host:set_player_position(botUid, 0.0, Config.SPAWN_DEFAULT_Y, -35.0)
      host:set_player_position("target", 2.0 * math.cos(angBot), Config.SPAWN_DEFAULT_Y, -35.0 + 2.0 * math.sin(angBot))
      host:tick_frames(rt, 1, DT)
      if rt:get_player_snapshot("target").health < targetHpBeforeBot then
        sawBotHit = true
        break
      end
    end
    assert.is_true(sawBotHit, "AI 蛋仔保护期开无敌盾清除保护后应立即单向伤人")
    assert.are.equal(botHpBefore, rt:get_player_snapshot(botUid).health)
  end)
end)
