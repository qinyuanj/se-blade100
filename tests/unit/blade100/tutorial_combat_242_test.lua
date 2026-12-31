local Config = require("common.kernel.api").Config
local FakeHost = require("tests.support.fake_host")
local Runtime = require("server.app.api").Runtime
local ClientInit = require("client.app.api").Bootstrap
local RelayoutEnv = require("tests.support.relayout_test_env")
local Geometry = require("common.kernel.api").Geometry
local CombatTestHelpers = require("tests.support.combat_test_helpers")

local DT = Config.FIXED_DT

local function find_tutorial_ice(rt, userId)
  for _, ice in pairs(rt.arena:get_ice_view()) do
    if ice.tutorialOwnerId == userId then
      return ice
    end
  end
  return nil
end

local function find_tutorial_drop(rt, userId)
  for _, drop in pairs(rt.arena:get_drop_view()) do
    if drop.tutorialOwnerId == userId then
      return drop
    end
  end
  return nil
end

local function reach_combat_via_drop(host, rt, userId)
  assert.is_true(rt:on_player_join(userId, "Newbie"))
  host:tick_frames(rt, 30, DT)
  local ice = find_tutorial_ice(rt, userId)
  assert.is_not_nil(ice)
  for _ = 1, 90 do
    host:set_player_position(userId, ice.x - 2.2, ice.y, ice.z)
    host:tick_frames(rt, 1, DT)
    if rt.arena:get_ice_view()[ice.id] == nil then
      break
    end
  end
  local drop = find_tutorial_drop(rt, userId)
  assert.is_not_nil(drop)
  for _ = 1, 30 do
    host:set_player_position(userId, drop.x, drop.y, drop.z)
    host:tick_frames(rt, 1, DT)
    if rt.arena:get_drop_view()[drop.id] == nil then
      break
    end
  end
  assert.are.equal("combat", rt:get_player_snapshot(userId).tutorial.step)
end

local function make_harness(host, userId, opts)
  local rt = Runtime.new(host.ports, opts)
  local fx = RelayoutEnv.make_relayout_env({
    sw = 1600,
    sh = 900,
    startTime = host.ports.clock.now(),
    localUserId = userId,
  })
  local processedUi = 0
  local function pump()
    local messages = host:get_ui_messages()
    for i = processedUi + 1, #messages do
      local msg = messages[i]
      if type(msg.payload) == "table"
        and msg.payload.kind == "tutorial_progress"
        and (msg.target == userId or msg.userId == userId)
      then
        fx.set_time(host.ports.clock.now())
        fx.stateSignal:Fire(msg.payload)
      end
    end
    processedUi = #messages
  end
  ClientInit.start({ env = fx.env, isStudio = false })
  fx.set_time(host.ports.clock.now())
  fx.frameSignal:Fire(DT)
  return rt, fx, pump
end

local function combat_save(protectionRemain)
  return {
    version = 1,
    permStats = {},
    tutorial = {
      status = "active",
      step = "combat",
      protectionRemain = protectionRemain or 0.0,
      rewardClaimed = true,
      guaranteeEnded = true,
    },
  }
end

local function hit_once(host, rt, attackerId, victimId, fightX, fightZ)
  local attacker = rt:get_player_snapshot(attackerId)
  local victim = rt:get_player_snapshot(victimId)
  local now = host.ports.clock.now()
  local tMid = now + DT * 0.5
  local anchor = CombatTestHelpers.get_anchor(host, attackerId)
  local victimAnchor = CombatTestHelpers.get_anchor(host, victimId)
  local ang = nil
  for slot = 0, attacker.bladeCount - 1 do
    if (attacker.blades[slot + 1] or 0) > 0 then
      local candidate = Geometry.slot_angle(Geometry.base_angle(anchor, tMid), slot, attacker.bladeCount)
      local clear = true
      for vSlot = 0, victim.bladeCount - 1 do
        if (victim.blades[vSlot + 1] or 0) > 0 then
          local vAng = Geometry.slot_angle(Geometry.base_angle(victimAnchor, tMid), vSlot, victim.bladeCount)
          if math.abs(Geometry.angle_diff(candidate + math.pi, vAng)) < 0.75 then
            clear = false
            break
          end
        end
      end
      if clear then
        ang = candidate
        break
      end
    end
  end
  if not ang then
    return false
  end
  local dist = attacker.stats.bodyRadius + attacker.stats.bladeLength + victim.stats.bodyRadius - 0.35
  local y = Config.SPAWN_DEFAULT_Y
  fightX = fightX or -35.0
  fightZ = fightZ or -35.0
  CombatTestHelpers.park_other_players(host, rt, { [attackerId] = true, [victimId] = true })
  host:set_player_position(attackerId, fightX, y, fightZ)
  host:set_player_position(victimId, fightX + dist * math.cos(ang), y, fightZ + dist * math.sin(ang))
  host:tick_frames(rt, 1, DT)
  local after = rt:get_player_snapshot(victimId)
  return after and victim and after.health < victim.health, after and after.health or nil
end

local function hit_until_hp_drop(host, rt, attackerId, victimId, maxFrames)
  local victimSnap = rt:get_player_snapshot(victimId)
  if victimSnap and not victimSnap.isBot and not victimSnap.isDummy then
    CombatTestHelpers.gm_break_all_blades(rt, victimId)
  else
    CombatTestHelpers.gm_upgrade(rt, attackerId, "spd", 1)
  end
  for _ = 1, maxFrames or 60 do
    local victim = rt:get_player_snapshot(victimId)
    if not victim or victim.state ~= Config.PLAYER_STATE.ALIVE then
      return false
    end
    local hpBefore = victim.health
    local ok, hpAfter = hit_once(host, rt, attackerId, victimId)
    if ok or (hpAfter and hpAfter < hpBefore) then
      return true, hpBefore, hpAfter
    end
    host:set_player_position(victimId, 150.0, Config.SPAWN_DEFAULT_Y, 150.0)
    host:tick_frames(rt, 2, DT)
  end
  return false
end

local function find_last_ui_message(host, userId, kind)
  local messages = host:get_ui_messages()
  for i = #messages, 1, -1 do
    local msg = messages[i]
    if (msg.target == userId or msg.userId == userId)
      and type(msg.payload) == "table"
      and msg.payload.kind == kind
    then
      return msg.payload
    end
  end
  return nil
end

describe("blade100 加刀后交战教学 (#242 tutorial_combat)", function()
  after_each(function()
    pcall(ClientInit.Destroy)
  end)

  it("加刀后按剩余额度显示保护倒计时，耗尽时提示保护结束开始交战但仍停在 COMBAT", function()
    local host = FakeHost.new({ start_time = 100.0, seed = 24201 })
    local rt, fx, pump = make_harness(host, "p1")
    reach_combat_via_drop(host, rt, "p1")

    local snap = rt:get_player_snapshot("p1")
    assert.is_true(snap.tutorial.protectionRemain > 0.0)
    assert.is_true(snap.tutorial.protectionRemain < 18.0)
    assert.is_true(snap.isProtected)
    pump()
    fx.set_time(host.ports.clock.now())
    fx.frameSignal:Fire(DT)

    assert.are.equal("用旋转的刀击中对手！", fx.byName.label_tutorialHint.Text)
    assert.is_true(fx.byName.panel_tutorialProtection.Visible)
    assert.is_true(fx.byName.label_tutorialProtection.Text:find("保护", 1, true) ~= nil)
    assert.is_false(fx.byName.panel_tutorialTargetHighlight.Visible)
    assert.is_false(fx.byName.img_tutorialArrow.Visible)

    local frames = math.ceil(snap.tutorial.protectionRemain / DT) + 5
    for _ = 1, frames do
      host:set_player_position("p1", -35.0, Config.SPAWN_DEFAULT_Y, -35.0)
      host:tick_frames(rt, 1, DT)
    end
    pump()
    fx.set_time(host.ports.clock.now())
    fx.frameSignal:Fire(DT)

    local ended = rt:get_player_snapshot("p1")
    assert.are.equal("active", ended.tutorial.status)
    assert.are.equal("combat", ended.tutorial.step)
    assert.are.equal(0.0, ended.tutorial.protectionRemain)
    assert.is_false(ended.isProtected)
    assert.is_true(fx.byName.label_tutorialHint.Text:find("保护结束", 1, true) ~= nil)
    assert.is_true(fx.byName.label_tutorialHint.Text:find("开始交战", 1, true) ~= nil)
    assert.is_false(fx.byName.panel_tutorialProtection.Visible)
  end)

  it("COMBAT 中对真人刀阵命中造成实际生命扣减时完成教学、清理引导且不刷新保护并跨房保留", function()
    local host = FakeHost.new({
      start_time = 200.0,
      seed = 24202,
      perm_storage = { p1 = combat_save(0.0), p2 = combat_save(0.0) },
    })
    local rt, fx, pump = make_harness(host, "p1", { aiEnabled = false, targetPopulation = 0, maxBots = 0 })
    assert.is_true(rt:on_player_join("p1", "Fighter"))
    assert.is_true(rt:on_player_join("p2", "Target"))
    local joined = rt:get_player_snapshot("p1")
    assert.are.equal("combat", joined.tutorial.step)
    assert.is_false(joined.isProtected)
    pump()

    local ok = hit_until_hp_drop(host, rt, "p1", "p2")
    assert.is_true(ok, "刀阵应能对非保护真人造成实际生命扣减")

    local completed = rt:get_player_snapshot("p1")
    assert.are.equal("completed", completed.tutorial.status)
    assert.are.equal("done", completed.tutorial.step)
    assert.is_true(completed.tutorial.completed)
    assert.is_false(completed.tutorial.active)
    assert.is_true(completed.tutorial.rewardClaimed)
    assert.are.equal(0.0, completed.tutorial.protectionRemain)
    assert.is_false(completed.isProtected)

    local progress = find_last_ui_message(host, "p1", "tutorial_progress")
    assert.are.equal("tutorial_completed", progress.event)
    assert.is_false(progress.active)
    assert.are.equal("completed", progress.status)
    assert.is_nil(progress.target)
    assert.is_string(progress.feedback)

    pump()
    fx.set_time(host.ports.clock.now())
    fx.frameSignal:Fire(DT)
    assert.is_false(fx.byName.panel_tutorialBanner.Visible)
    assert.is_false(fx.byName.panel_tutorialProtection.Visible)
    assert.is_false(fx.byName.panel_tutorialTargetHighlight.Visible)
    assert.is_false(fx.byName.img_tutorialArrow.Visible)
    assert.is_true(fx.byName.label_tutorialFeedback.Visible)
    assert.are.equal(progress.feedback, fx.byName.label_tutorialFeedback.Text)
    assert.is_true(fx.byName.btn_relearnTutorial.Visible)

    rt:on_player_leave("p1")
    local rt2 = Runtime.new(host.ports)
    assert.is_true(rt2:on_player_join("p1", "Fighter"))
    local reloaded = rt2:get_player_snapshot("p1")
    assert.are.equal("completed", reloaded.tutorial.status)
    assert.are.equal("done", reloaded.tutorial.step)
    assert.is_true(reloaded.tutorial.rewardClaimed)
  end)

  it("命中 AI 蛋仔实际扣血同样完成；他人造成的刀阵伤害不算本人完成", function()
    local host = FakeHost.new({
      start_time = 300.0,
      seed = 24203,
      perm_storage = { p1 = combat_save(0.0), p2 = combat_save(0.0) },
    })
    local rt = Runtime.new(host.ports, { aiEnabled = false, targetPopulation = 0, maxBots = 4 })
    assert.is_true(rt:on_player_join("p1", "Learner"))
    assert.is_true(rt:on_player_join("p2", "Other"))
    local bot = rt:spawn_bot({ tier = "standard", archetype = "farmer" })
    assert.is_not_nil(bot)
    local botId = bot.userId
    host:tick_frames(rt, 2, DT)

    assert.is_true(hit_until_hp_drop(host, rt, "p2", botId, 200), "其他玩家应能砍伤 AI 蛋仔")
    assert.are.equal("combat", rt:get_player_snapshot("p1").tutorial.step)
    assert.are.equal("active", rt:get_player_snapshot("p1").tutorial.status)

    assert.is_true(hit_until_hp_drop(host, rt, "p1", botId, 200), "本人刀阵应能砍伤 AI 蛋仔")
    local snap = rt:get_player_snapshot("p1")
    assert.are.equal("completed", snap.tutorial.status)
    assert.are.equal("done", snap.tutorial.step)
  end)

  it("新手保护未结束时双向免伤不误完成；超时解除保护后实际伤人可完成", function()
    local host = FakeHost.new({
      start_time = 400.0,
      seed = 24204,
      perm_storage = { p1 = combat_save(2.0), p2 = combat_save(0.0) },
    })
    local rt = Runtime.new(host.ports, { aiEnabled = false, targetPopulation = 0, maxBots = 0 })
    assert.is_true(rt:on_player_join("p1", "ProtectedLearner"))
    assert.is_true(rt:on_player_join("p2", "Target"))
    local before = rt:get_player_snapshot("p2")
    CombatTestHelpers.gm_break_all_blades(rt, "p2")

    for _ = 1, 20 do
      host:set_player_position("p1", -35.0, Config.SPAWN_DEFAULT_Y, -35.0)
      host:set_player_position("p2", -33.0, Config.SPAWN_DEFAULT_Y, -35.0)
      host:tick_frames(rt, 1, DT)
    end
    local protectedSnap = rt:get_player_snapshot("p1")
    assert.is_true(protectedSnap.isProtected)
    assert.is_true(protectedSnap.tutorial.protectionRemain > 0.0)
    assert.are.equal(before.health, rt:get_player_snapshot("p2").health)
    assert.are.equal("combat", protectedSnap.tutorial.step)
    assert.are.equal("active", protectedSnap.tutorial.status)

    host:set_player_position("p1", -150.0, Config.SPAWN_DEFAULT_Y, 150.0)
    host:set_player_position("p2", 150.0, Config.SPAWN_DEFAULT_Y, -150.0)
    host:tick_frames(rt, 40, DT)
    assert.is_false(rt:get_player_snapshot("p1").isProtected)
    assert.are.equal(0.0, rt:get_player_snapshot("p1").tutorial.protectionRemain)

    assert.is_true(hit_until_hp_drop(host, rt, "p1", "p2"))
    assert.are.equal("completed", rt:get_player_snapshot("p1").tutorial.status)
  end)

  it("命中新手保护或无敌目标、纯拼刀和破冰均不完成教学", function()
    local host = FakeHost.new({
      start_time = 500.0,
      seed = 24205,
      perm_storage = { p1 = combat_save(0.0) },
    })
    local rt = Runtime.new(host.ports, { aiEnabled = false, targetPopulation = 0, maxBots = 0 })
    assert.is_true(rt:on_player_join("p1", "Learner"))
    assert.is_true(rt:on_player_join("protectedTarget", "ProtectedTarget"))
    local protectedHp = rt:get_player_snapshot("protectedTarget").health
    CombatTestHelpers.gm_break_all_blades(rt, "protectedTarget")
    for _ = 1, 20 do
      hit_once(host, rt, "p1", "protectedTarget")
      host:set_player_position("protectedTarget", 150.0, Config.SPAWN_DEFAULT_Y, 150.0)
      host:tick_frames(rt, 1, DT)
    end
    assert.are.equal(protectedHp, rt:get_player_snapshot("protectedTarget").health)
    assert.are.equal("active", rt:get_player_snapshot("p1").tutorial.status)

    rt:on_player_leave("protectedTarget")
    assert.is_true(rt:on_player_join("shieldTarget", "ShieldTarget"))
    CombatTestHelpers.gm_apply_shield(rt, "shieldTarget")
    local shieldHp = rt:get_player_snapshot("shieldTarget").health
    CombatTestHelpers.gm_break_all_blades(rt, "shieldTarget")
    for _ = 1, 20 do
      hit_once(host, rt, "p1", "shieldTarget")
      host:set_player_position("shieldTarget", 150.0, Config.SPAWN_DEFAULT_Y, 150.0)
      host:tick_frames(rt, 1, DT)
    end
    assert.are.equal(shieldHp, rt:get_player_snapshot("shieldTarget").health)
    assert.is_true(rt:get_player_snapshot("shieldTarget").isInvulnerable)
    assert.are.equal("active", rt:get_player_snapshot("p1").tutorial.status)

    assert.is_true(rt:on_player_join("clashTarget", "ClashTarget"))
    assert.is_true(rt:on_intent("clashTarget", { kind = Config.INTENT_KIND.SKIP_TUTORIAL }).ok)
    host:set_player_position("clashTarget", 100.0, Config.SPAWN_DEFAULT_Y, 100.0)
    host:tick_frames(rt, 160, DT)
    local target = rt:get_player_snapshot("clashTarget")
    CombatTestHelpers.gm_upgrade(rt, "p1", "spd", 1)
    local learner = rt:get_player_snapshot("p1")
    local clashDist = learner.stats.bodyRadius + learner.stats.bladeLength + 0.9
    local hpA, hpB = learner.health, target.health
    local bladesBefore = target.blades[1] + target.blades[2]
    local seenBatches = #host:get_fx_batches()
    local sawClash = false
    for _ = 1, 180 do
      host:set_player_position("p1", 0.0, Config.SPAWN_DEFAULT_Y, -35.0)
      host:set_player_position("clashTarget", clashDist, Config.SPAWN_DEFAULT_Y, -35.0)
      host:tick_frames(rt, 1, DT)
      local batches = host:get_fx_batches()
      for bIdx = seenBatches + 1, #batches do
        for _, ev in ipairs(batches[bIdx]) do
          if ev.type == "blade_clash" then
            sawClash = true
          end
        end
      end
      seenBatches = #batches
      if sawClash then
        break
      end
      assert.are.equal(hpA, rt:get_player_snapshot("p1").health)
      assert.are.equal(hpB, rt:get_player_snapshot("clashTarget").health)
    end
    assert.is_true(sawClash, "刀尖交叠应产生拼刀事件")
    assert.is_true(bladesBefore > 0)
    assert.are.equal("active", rt:get_player_snapshot("p1").tutorial.status)
    assert.are.equal("combat", rt:get_player_snapshot("p1").tutorial.step)

    local ice = rt.arena:spawn_gm_ice(Config.ICE_KIND.NORMAL, 20.0, Config.SPAWN_DEFAULT_Y, 20.0, host.ports.clock.rand, host.ports.clock.now())
    assert.is_not_nil(ice)
    local broke = false
    for _ = 1, 90 do
      host:set_player_position("p1", ice.x - 2.0, ice.y, ice.z)
      host:set_player_position("clashTarget", 120.0, Config.SPAWN_DEFAULT_Y, 120.0)
      host:tick_frames(rt, 1, DT)
      if rt.arena:get_ice_view()[ice.id] == nil then
        broke = true
        break
      end
    end
    assert.is_true(broke)
    assert.are.equal("active", rt:get_player_snapshot("p1").tutorial.status)
    assert.are.equal("combat", rt:get_player_snapshot("p1").tutorial.step)
  end)

  it("提前加刀与刀数封顶进入 COMBAT：保护已耗尽时直接进入交战提示且不显示保护倒计时", function()
    local host = FakeHost.new({
      start_time = 600.0,
      seed = 24206,
      perm_storage = {
        early = { version = 1, tutorial = { status = "active", step = "move", protectionRemain = 0.0, rewardClaimed = false } },
        capped = { version = 1, tutorial = { status = "active", step = "break_ice", protectionRemain = 0.0, rewardClaimed = false } },
      },
    })
    local rt, fx, pump = make_harness(host, "early", { aiEnabled = false, targetPopulation = 0, maxBots = 0 })
    assert.is_true(rt:on_player_join("early", "Early"))
    assert.is_false(rt:get_player_snapshot("early").isProtected)
    local px, py, pz = host.ports.world.get_player_position("early")
    local drop = rt.arena:spawn_drop({
      source = "ice",
      rewardKind = "upgrade",
      rewardId = "blade_count",
      rewardType = Config.UPGRADE_TYPE.BLADE_COUNT,
      originX = px,
      originZ = pz,
      x = px,
      y = py,
      z = pz,
      pickupLockSec = 0.0,
      ttlSec = 30.0,
    }, host.ports.clock.now())
    assert.is_not_nil(drop)
    host:set_player_position("early", drop.x, drop.y, drop.z)
    host:tick_frames(rt, 3, DT)
    assert.are.equal("combat", rt:get_player_snapshot("early").tutorial.step)
    assert.are.equal("active", rt:get_player_snapshot("early").tutorial.status)
    pump()
    fx.set_time(host.ports.clock.now())
    fx.frameSignal:Fire(DT)
    assert.is_true(fx.byName.label_tutorialHint.Text:find("保护结束", 1, true) ~= nil)
    assert.is_true(fx.byName.label_tutorialHint.Text:find("开始交战", 1, true) ~= nil)
    assert.is_false(fx.byName.panel_tutorialProtection.Visible)
    assert.is_false(fx.byName.panel_tutorialTargetHighlight.Visible)

    assert.is_true(rt:on_player_join("capped", "Capped"))
    assert.is_true(rt:on_gm_command("capped", { action = "max_all_stats" }, true).ok)
    assert.are.equal("combat", rt:get_player_snapshot("capped").tutorial.step)
    assert.is_true(rt:get_player_snapshot("capped").tutorial.guaranteeEnded)
    local cappedMsg = find_last_ui_message(host, "capped", "tutorial_progress")
    assert.are.equal("combat", cappedMsg.step)
    assert.is_true(cappedMsg.hint:find("保护结束", 1, true) ~= nil)
    assert.is_near(0.0, cappedMsg.protectionRemain, 1e-6)
  end)

  it("COMBAT 未完成时阵亡暂停剩余保护并在复活、离场换房后续接同一保护与奖励状态", function()
    local host = FakeHost.new({
      start_time = 700.0,
      seed = 24207,
      perm_storage = { p1 = combat_save(6.0) },
    })
    local rt = Runtime.new(host.ports, { aiEnabled = false, targetPopulation = 0, maxBots = 0 })
    assert.is_true(rt:on_player_join("p1", "Resume"))
    host:tick_frames(rt, 30, DT)
    local beforeDeath = rt:get_player_snapshot("p1")
    assert.are.equal("combat", beforeDeath.tutorial.step)
    assert.is_near(5.0, beforeDeath.tutorial.protectionRemain, 1e-3)

    assert.is_true(rt:on_gm_command("p1", { action = "kill_self" }, true).ok)
    host:tick_frames(rt, 45, DT)
    local dead = rt:get_player_snapshot("p1")
    assert.are.equal(Config.PLAYER_STATE.DEAD, dead.state)
    assert.are.equal("combat", dead.tutorial.step)
    assert.is_near(beforeDeath.tutorial.protectionRemain, dead.tutorial.protectionRemain, 1e-3)
    assert.is_true(dead.tutorial.rewardClaimed)

    local guard = 0
    while rt:get_player_snapshot("p1").state ~= Config.PLAYER_STATE.ALIVE and guard < 600 do
      guard = guard + 1
      host:tick_frames(rt, 1, DT)
    end
    local alive = rt:get_player_snapshot("p1")
    assert.are.equal("combat", alive.tutorial.step)
    assert.is_near(beforeDeath.tutorial.protectionRemain, alive.tutorial.protectionRemain, 1e-3)
    assert.is_true(alive.isProtected)

    rt:on_player_leave("p1")
    local rt2 = Runtime.new(host.ports)
    assert.is_true(rt2:on_player_join("p1", "Resume"))
    local rejoined = rt2:get_player_snapshot("p1")
    assert.are.equal("combat", rejoined.tutorial.step)
    assert.are.equal("active", rejoined.tutorial.status)
    assert.is_true(rejoined.tutorial.rewardClaimed)
    assert.is_near(beforeDeath.tutorial.protectionRemain, rejoined.tutorial.protectionRemain, 1e-3)
    assert.is_nil(rejoined.tutorial.target)
  end)

  it("COMBAT 阶段主动跳过立即清理保护倒计时并回到正常出生保护规则", function()
    local host = FakeHost.new({
      start_time = 800.0,
      seed = 24208,
      perm_storage = { p1 = combat_save(9.0) },
    })
    local rt, fx, pump = make_harness(host, "p1", { aiEnabled = false, targetPopulation = 0, maxBots = 0 })
    assert.is_true(rt:on_player_join("p1", "SkipCombat"))
    pump()
    fx.frameSignal:Fire(DT)
    assert.is_true(fx.byName.panel_tutorialProtection.Visible)

    local res = rt:on_intent("p1", { kind = Config.INTENT_KIND.SKIP_TUTORIAL })
    assert.is_true(res.ok)
    local snap = rt:get_player_snapshot("p1")
    assert.are.equal("skipped", snap.tutorial.status)
    assert.are.equal(0.0, snap.tutorial.protectionRemain)
    assert.is_near(host.ports.clock.now() + Config.SPAWN_PROTECTED_DURATION, snap.protectedEnd, 1e-6)
    pump()
    fx.frameSignal:Fire(DT)
    assert.is_false(fx.byName.panel_tutorialBanner.Visible)
    assert.is_false(fx.byName.panel_tutorialProtection.Visible)
    assert.is_false(fx.byName.img_tutorialArrow.Visible)
  end)

  it("已完成玩家主动重学只显示战斗提示并使用正常出生保护，再次伤人完成本次重学提示且不改历史记录与奖励", function()
    local host = FakeHost.new({
      start_time = 900.0,
      seed = 24209,
      perm_storage = {
        p1 = {
          version = 1,
          permStats = {},
          tutorial = { status = "completed", step = "done", protectionRemain = 0.0, rewardClaimed = true },
        },
        p2 = combat_save(0.0),
      },
    })
    local rt, fx, pump = make_harness(host, "p1", { aiEnabled = false, targetPopulation = 0, maxBots = 0 })
    assert.is_true(rt:on_player_join("p1", "Graduate"))
    assert.is_true(rt:on_player_join("p2", "DummyTarget"))
    local joined = rt:get_player_snapshot("p1")
    local normalProtectedEnd = joined.protectedEnd
    assert.is_near(host.ports.clock.now() + Config.SPAWN_PROTECTED_DURATION, normalProtectedEnd, 1e-6)

    local savesBefore = #host:get_perm_save_calls()
    local relearn = rt:on_intent("p1", { kind = Config.INTENT_KIND.RELEARN_TUTORIAL })
    assert.is_true(relearn.ok and relearn.hintOnly)
    local hintMsg = find_last_ui_message(host, "p1", "tutorial_progress")
    assert.are.equal("relearn_hint", hintMsg.event)
    assert.is_true(hintMsg.hintOnly)
    assert.is_true(hintMsg.canSkip)
    assert.is_true(hintMsg.active)
    assert.is_nil(hintMsg.target)

    pump()
    fx.set_time(host.ports.clock.now())
    fx.frameSignal:Fire(DT)
    assert.is_true(fx.byName.panel_tutorialBanner.Visible, "重学应展示教学提示横幅")
    assert.is_true(fx.byName.label_tutorialHint.Text:find("击中对手", 1, true) ~= nil)
    assert.is_false(fx.byName.panel_tutorialProtection.Visible)
    assert.is_false(fx.byName.img_tutorialArrow.Visible)
    assert.is_false(fx.byName.panel_tutorialTargetHighlight.Visible)
    assert.is_true(fx.byName.btn_skipTutorial.Visible)

    local persistent = rt:get_player_snapshot("p1")
    assert.are.equal("completed", persistent.tutorial.status)
    assert.are.equal("done", persistent.tutorial.step)
    assert.is_true(persistent.tutorial.rewardClaimed)
    assert.is_near(normalProtectedEnd, persistent.protectedEnd, 1e-6)

    host:set_player_position("p1", -120.0, Config.SPAWN_DEFAULT_Y, 120.0)
    host:set_player_position("p2", 120.0, Config.SPAWN_DEFAULT_Y, -120.0)
    host:tick_frames(rt, 160, DT)
    assert.is_false(rt:get_player_snapshot("p1").isProtected, "重学不额外叠加新手保护，仅用正常出生保护")

    local protectedEndBeforeHit = rt:get_player_snapshot("p1").protectedEnd
    assert.is_true(hit_until_hp_drop(host, rt, "p1", "p2"))
    local afterHit = rt:get_player_snapshot("p1")
    assert.are.equal("completed", afterHit.tutorial.status)
    assert.are.equal("done", afterHit.tutorial.step)
    assert.is_true(afterHit.tutorial.rewardClaimed)
    assert.is_near(protectedEndBeforeHit, afterHit.protectedEnd, 1e-6)
    local completeMsg = find_last_ui_message(host, "p1", "tutorial_progress")
    assert.are.equal("relearn_completed", completeMsg.event)
    assert.is_false(completeMsg.active)
    assert.are.equal("completed", completeMsg.status)
    assert.is_true(completeMsg.hintOnly)
    assert.is_string(completeMsg.feedback)

    pump()
    fx.set_time(host.ports.clock.now())
    fx.frameSignal:Fire(DT)
    assert.is_false(fx.byName.panel_tutorialBanner.Visible)
    assert.is_false(fx.byName.panel_tutorialProtection.Visible)
    assert.is_false(fx.byName.img_tutorialArrow.Visible)
    assert.is_true(fx.byName.label_tutorialFeedback.Visible)
    assert.are.equal(completeMsg.feedback, fx.byName.label_tutorialFeedback.Text)
    assert.is_true(fx.byName.btn_relearnTutorial.Visible)
    assert.is_nil(find_tutorial_ice(rt, "p1"))
    assert.is_nil(find_tutorial_drop(rt, "p1"))

    local savesAfter = #host:get_perm_save_calls()
    assert.are.equal(savesBefore, savesAfter, "重学与重学提示完成不得写入或重置永久存档")
  end)

  it("已跳过玩家重学后伤人同样只完成本次提示，保留 skipped 与未领取标记并跨房保留", function()
    local host = FakeHost.new({
      start_time = 1000.0,
      seed = 24210,
      perm_storage = { p2 = combat_save(0.0) },
    })
    local rt = Runtime.new(host.ports, { aiEnabled = false, targetPopulation = 0, maxBots = 0 })
    assert.is_true(rt:on_player_join("p1", "SkipRelearn"))
    assert.is_true(rt:on_player_join("p2", "Target"))
    assert.is_true(rt:on_intent("p1", { kind = Config.INTENT_KIND.SKIP_TUTORIAL }).ok)
    host:tick_frames(rt, 160, DT)
    assert.is_true(rt:on_intent("p1", { kind = Config.INTENT_KIND.RELEARN_TUTORIAL }).ok)

    local px, _, pz = host.ports.world.get_player_position("p1")
    for step = 1, 5 do
      host:set_player_position("p1", px + step * 0.1, Config.SPAWN_DEFAULT_Y, pz)
      host:tick_frames(rt, 1, DT)
    end
    local iceTarget
    for _, ice in pairs(rt.arena:get_ice_view()) do
      if not ice.tutorialOwnerId and (ice.hp or 0) > 0 then
        iceTarget = ice
        break
      end
    end
    assert.is_not_nil(iceTarget)
    for _ = 1, 90 do
      host:set_player_position("p1", iceTarget.x - 1.8, iceTarget.y, iceTarget.z)
      host:set_player_position("p2", 120.0, Config.SPAWN_DEFAULT_Y, 120.0)
      host:tick_frames(rt, 1, DT)
      if rt.arena:get_ice_view()[iceTarget.id] == nil then
        break
      end
    end
    local dropX, dropY, dropZ = host.ports.world.get_player_position("p1")
    local ordinaryDrop = rt.arena:spawn_drop({
      source = "ice",
      rewardKind = "upgrade",
      rewardId = "blade_count",
      rewardType = Config.UPGRADE_TYPE.BLADE_COUNT,
      originX = dropX,
      originZ = dropZ,
      x = dropX,
      y = dropY or Config.SPAWN_DEFAULT_Y,
      z = dropZ,
      pickupLockSec = 0,
      ttlSec = 30,
    }, host.ports.clock.now())
    assert.is_not_nil(ordinaryDrop)
    for _ = 1, 40 do
      host:set_player_position("p1", ordinaryDrop.x, ordinaryDrop.y, ordinaryDrop.z)
      host:tick_frames(rt, 1, DT)
      if rt.arena:get_drop_view()[ordinaryDrop.id] == nil then
        break
      end
    end
    assert.is_true(hit_until_hp_drop(host, rt, "p1", "p2"))

    local snap = rt:get_player_snapshot("p1")
    assert.are.equal("skipped", snap.tutorial.status)
    assert.is_true(snap.tutorial.skipped)
    assert.is_false(snap.tutorial.rewardClaimed)
    assert.are.equal(0.0, snap.tutorial.protectionRemain)
    local progress = find_last_ui_message(host, "p1", "tutorial_progress")
    assert.are.equal("relearn_completed", progress.event)
    assert.are.equal("skipped", progress.status)

    rt:on_player_leave("p1")
    local rt2 = Runtime.new(host.ports)
    assert.is_true(rt2:on_player_join("p1", "SkipRelearn"))
    local reloaded = rt2:get_player_snapshot("p1")
    assert.are.equal("skipped", reloaded.tutorial.status)
    assert.is_false(reloaded.tutorial.rewardClaimed)
  end)
end)
