local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
local TutorialState = require("common.kernel.api").TutorialState
local FakeHost = require("tests.support.fake_host")
local Runtime = require("server.app.api").Runtime
local CombatTestHelpers = require("tests.support.combat_test_helpers")
local Tutorial = require("server.app.tutorial")
local ClientInit = require("client.app.api").Bootstrap
local RelayoutEnv = require("tests.support.relayout_test_env")

local DT = Config.FIXED_DT
local SPAWN_Y = Config.SPAWN_DEFAULT_Y

local function combat_save(protectionRemain)
  return {
    version = 1,
    permStats = {},
    tutorial = {
      status = "active",
      step = TutorialState.STEP.COMBAT,
      protectionRemain = protectionRemain or 0,
      rewardClaimed = true,
      guaranteeEnded = true,
    },
  }
end

local function new_runtime(host, opts)
  return Runtime.new(host.ports, opts or { aiEnabled = false, targetPopulation = 0, maxBots = 0 })
end

local function park_all_except(host, rt, keep)
  CombatTestHelpers.park_other_players(host, rt, keep)
end

local function try_blade_hit(host, rt, attackerId, victimId, attempts)
  local victim0 = rt:get_player_snapshot(victimId)
  for i = 1, attempts or 40 do
    local attacker = rt:get_player_snapshot(attackerId)
    local victim = rt:get_player_snapshot(victimId)
    if not victim or victim.state ~= Config.PLAYER_STATE.ALIVE then
      return false, victim0 and victim0.health or nil
    end
    local now = host.ports.clock.now() + DT * 0.5
    local anchor = CombatTestHelpers.get_anchor(host, attackerId)
    local slot = (i - 1) % math.max(1, attacker.bladeCount or 1)
    local ang = Geometry.slot_angle(Geometry.base_angle(anchor, now), slot, attacker.bladeCount or 1)
    local px, pz = -35 + ((i % 5) * 12), -35 + math.floor(i / 5) * 12
    park_all_except(host, rt, { [attackerId] = true, [victimId] = true })
    host:set_player_position(attackerId, px, SPAWN_Y, pz)
    local dist = attacker.stats.bodyRadius + attacker.stats.bladeLength + victim.stats.bodyRadius - 0.35
    host:set_player_position(victimId, px + dist * math.cos(ang), SPAWN_Y, pz + dist * math.sin(ang))
    host:tick_frames(rt, 1, DT)
    local after = rt:get_player_snapshot(victimId)
    if after and after.health < victim.health then
      return true, victim.health, after.health
    end
    victim0 = after
  end
  return false, victim0 and victim0.health or nil
end

local function spawn_drop_on(host, rt, userId, rewardId, rewardType)
  local x, y, z = host.ports.world.get_player_position(userId)
  rt.arena:spawn_drop({
    source = "ice",
    rewardKind = "upgrade",
    rewardId = rewardId,
    rewardType = rewardType,
    originX = x,
    originZ = z,
    x = x,
    y = y or SPAWN_Y,
    z = z,
    pickupLockSec = 0,
    ttlSec = 30,
  }, host.ports.clock.now())
  host:advance(DT)
  rt:on_step(DT)
end

local function last_tutorial_payload(host, userId)
  local messages = host:get_ui_messages()
  for i = #messages, 1, -1 do
    local msg = messages[i]
    if (msg.target == userId or msg.userId == userId)
      and type(msg.payload) == "table"
      and msg.payload.kind == "tutorial_progress"
    then
      return msg.payload
    end
  end
  return nil
end

describe("issue 236 评审修复：刀长成长与教学保护闭环", function()
  after_each(function()
    pcall(ClientInit.Destroy)
  end)

  it("S-1 扩张期间拾取刀长强化按基础刀长判封顶并保留成长", function()
    local saved = combat_save(0)
    saved.permStats = { len = 14 }
    local host = FakeHost.new({ start_time = 100, seed = 23601, perm_storage = { p1 = saved } })
    local rt = new_runtime(host)
    assert.is_true(rt:on_player_join("p1", "Blade"))
    CombatTestHelpers.skip_tutorial(rt, "p1")
    local before = rt:get_player_snapshot("p1")
    assert.is_near(9.0, before.stats.bladeLength, 1e-6)
    CombatTestHelpers.wait_immunity_end(host, rt, { "p1" })
    park_all_except(host, rt, { p1 = true })
    assert.is_true(rt:on_intent("p1", { kind = Config.INTENT_KIND.USE_BLADE_SKILL, skillId = Config.BLADE_SKILL.EXPAND }).used)
    host:set_player_position("p1", 40, SPAWN_Y, 40)
    host:tick_frames(rt, 6, DT)
    local expandedLen = rt:get_player_snapshot("p1").stats.bladeLength
    assert.is_true(expandedLen >= Config.MAX_BLADE_LENGTH)

    spawn_drop_on(host, rt, "p1", "blade_length", Config.UPGRADE_TYPE.BLADE_LENGTH)
    local after = rt:get_player_snapshot("p1")
    assert.are.equal(1, after.runStats.len)
    assert.is_near(after.stats.baseBladeLength + Config.BLADE_EXPAND_BONUS_LENGTH, after.stats.bladeLength, 1e-5)
  end)

  it("S-1 满基础刀长在防御期间拾取刀长强化仍走满级补偿回血", function()
    local saved = combat_save(0)
    saved.permStats = { len = Config.MAX_PERM_STEPS }
    local host = FakeHost.new({ start_time = 200, seed = 23602, perm_storage = { p1 = saved } })
    local rt = new_runtime(host)
    assert.is_true(rt:on_player_join("p1", "Defender"))
    CombatTestHelpers.skip_tutorial(rt, "p1")
    CombatTestHelpers.damage_player_to(host, rt, "p1", 350)
    CombatTestHelpers.wait_immunity_end(host, rt, { "p1" })
    park_all_except(host, rt, { p1 = true })
    assert.is_true(rt:on_intent("p1", { kind = Config.INTENT_KIND.USE_BLADE_SKILL, skillId = Config.BLADE_SKILL.DEFENSE }).used)
    host:set_player_position("p1", 40, SPAWN_Y, 40)
    host:tick_frames(rt, 6, DT)
    assert.is_true(rt:get_player_snapshot("p1").stats.bladeLength < Config.MAX_BLADE_LENGTH)
    local hpBefore = rt:get_player_snapshot("p1").health

    spawn_drop_on(host, rt, "p1", "blade_length", Config.UPGRADE_TYPE.BLADE_LENGTH)
    local after = rt:get_player_snapshot("p1")
    assert.are.equal(0, after.runStats.len)
    assert.is_true(after.health > hpBefore)
    assert.is_near(7.2, after.stats.bladeLength, 1e-5)
  end)

  it("硬1 COMBAT 命中 GM zero_blade 假人即使实际扣血也不完成教学或重学", function()
    local host = FakeHost.new({
      start_time = 300,
      seed = 23603,
      perm_storage = { p1 = combat_save(0) },
    })
    local rt = new_runtime(host)
    assert.is_true(rt:on_player_join("p1", "Hero"))
    local spawned = rt:on_gm_command("p1", { action = "spawn_dummy", preset = "zero_blade" }, true)
    assert.is_true(spawned.ok)
    local dummyId = spawned.dummyId
    CombatTestHelpers.wait_immunity_end(host, rt, { dummyId })

    local damaged = try_blade_hit(host, rt, "p1", dummyId, 40)
    assert.is_true(damaged, "假人应已受到刀阵实际扣血")
    assert.are.equal("active", rt:get_player_snapshot("p1").tutorial.status)
    assert.are.equal("combat", rt:get_player_snapshot("p1").tutorial.step)

    assert.is_true(rt:on_intent("p1", { kind = Config.INTENT_KIND.SKIP_TUTORIAL }).ok)
    assert.is_true(rt:on_intent("p1", { kind = Config.INTENT_KIND.RELEARN_TUTORIAL }).ok)
    -- 已完成玩家合理起点为 COMBAT，假人同样不能完成重学
    local relearnHit = try_blade_hit(host, rt, "p1", dummyId, 40)
    assert.is_true(relearnHit)
    local relearnMsg = last_tutorial_payload(host, "p1")
    assert.are_not.equal("relearn_completed", relearnMsg.event)
    assert.is_true(relearnMsg.active and relearnMsg.hintOnly)
  end)

  it("高1 保护额度恰好剩一拍且已发生真实扣血时完成交战教学", function()
    local host = FakeHost.new({
      start_time = 400,
      seed = 23604,
      perm_storage = { p1 = combat_save(DT), p2 = combat_save(0) },
    })
    local rt = new_runtime(host)
    assert.is_true(rt:on_player_join("p1", "Hero"))
    assert.is_true(rt:on_player_join("p2", "Foe"))
    CombatTestHelpers.gm_break_all_blades(rt, "p2")
    local damaged = try_blade_hit(host, rt, "p1", "p2", 5)
    assert.is_true(damaged)
    assert.are.equal("completed", rt:get_player_snapshot("p1").tutorial.status)
  end)

  it("M-2/高1 无敌盾清保护时同步清零教学额度且主动伤人立即完成", function()
    local host = FakeHost.new({
      start_time = 500,
      seed = 23605,
      perm_storage = { p1 = combat_save(15), p2 = combat_save(0) },
    })
    local rt = new_runtime(host)
    assert.is_true(rt:on_player_join("p1", "Hero"))
    assert.is_true(rt:on_player_join("p2", "Foe"))
    CombatTestHelpers.gm_break_all_blades(rt, "p2")
    CombatTestHelpers.gm_apply_shield(rt, "p1")
    assert.are.equal(0, rt:get_player_snapshot("p1").tutorial.protectionRemain)
    assert.is_false(rt:get_player_snapshot("p1").isProtected)
    local damaged = try_blade_hit(host, rt, "p1", "p2", 20)
    assert.is_true(damaged)
    assert.are.equal("completed", rt:get_player_snapshot("p1").tutorial.status)
  end)

  it("M-2 道具意图使用无敌盾且未伤人时立即下发零保护并隐藏客户端保护横幅", function()
    local host = FakeHost.new({
      start_time = 510,
      seed = 23615,
      perm_storage = { p1 = combat_save(15) },
    })
    local rt = new_runtime(host)
    assert.is_true(rt:on_player_join("p1", "ShieldUser"))
    local fx = RelayoutEnv.make_relayout_env({
      sw = 1920, sh = 1080, localUserId = "p1", startTime = host.ports.clock.now(),
    })
    ClientInit.start({ env = fx.env, isStudio = false })
    local before = last_tutorial_payload(host, "p1")
    assert.is_table(before)
    assert.is_true(before.protectionRemain > 0.0)
    fx.stateSignal:Fire(before)
    fx.frameSignal:Fire(DT)
    assert.is_true(fx.byName.panel_tutorialProtection.Visible)

    CombatTestHelpers.gm_give_item(rt, "p1", Config.HELD_ITEM.INVULNERABLE_SHIELD)
    local used = rt:on_intent("p1", { kind = Config.INTENT_KIND.USE_HELD_ITEM })
    assert.is_true(used and used.used)
    local afterMsg = last_tutorial_payload(host, "p1")
    assert.is_table(afterMsg, "清盾后应立即下发教学状态")
    assert.are.equal(0.0, afterMsg.protectionRemain)
    fx.stateSignal:Fire(afterMsg)
    fx.frameSignal:Fire(DT)
    assert.is_false(fx.byName.panel_tutorialProtection.Visible)
    assert.are.equal("active", rt:get_player_snapshot("p1").tutorial.status)
  end)

  it("S-2/L-4 保护耗尽后完成交战不刷新保护，超时后跳过也不凭空获得免伤", function()
    local host = FakeHost.new({
      start_time = 600,
      seed = 23606,
      perm_storage = { p1 = combat_save(0), p2 = combat_save(0) },
    })
    local rt = new_runtime(host)
    assert.is_true(rt:on_player_join("p1", "Hero"))
    assert.is_true(rt:on_player_join("p2", "Foe"))
    CombatTestHelpers.gm_break_all_blades(rt, "p2")
    assert.is_false(rt:get_player_snapshot("p1").isProtected)
    assert.is_true(try_blade_hit(host, rt, "p1", "p2", 40))
    assert.is_false(rt:get_player_snapshot("p1").isProtected)

    local host2 = FakeHost.new({ start_time = 700, seed = 23607 })
    local rt2 = new_runtime(host2)
    assert.is_true(rt2:on_player_join("q1", "Skipper"))
    host2:tick_frames(rt2, 650, DT)
    assert.is_false(rt2:get_player_snapshot("q1").isProtected)
    assert.is_true(rt2:on_intent("q1", { kind = Config.INTENT_KIND.SKIP_TUTORIAL }).ok)
    assert.is_false(rt2:get_player_snapshot("q1").isProtected)
  end)

  it("S-2 新手保护未超普通出生终点时跳过只截断不延长", function()
    local host = FakeHost.new({ start_time = 800, seed = 23608 })
    local rt = new_runtime(host)
    assert.is_true(rt:on_player_join("p1", "EarlySkip"))
    local normalProtectedEnd = 800 + Config.SPAWN_PROTECTED_DURATION
    host:tick_frames(rt, 60, DT)
    assert.is_true(rt:on_intent("p1", { kind = Config.INTENT_KIND.SKIP_TUTORIAL }).ok)
    local after = rt:get_player_snapshot("p1")
    assert.is_true(after.protectedEnd <= normalProtectedEnd + 1e-6)
    assert.is_near(normalProtectedEnd, after.protectedEnd, 1e-6)
  end)

  it("S-2 同一命内传送符落地保护不被跳过教学裁掉", function()
    local host = FakeHost.new({ start_time = 820, seed = 23616 })
    local rt = new_runtime(host)
    assert.is_true(rt:on_player_join("p1", "TeleportSkip"))
    host:tick_frames(rt, 650, DT)
    local beforeTeleport = rt:get_player_snapshot("p1")
    assert.is_false(beforeTeleport.isProtected)
    assert.is_true(beforeTeleport.tutorial.active)

    CombatTestHelpers.gm_give_item(rt, "p1", Config.HELD_ITEM.TELEPORT)
    local used = rt:on_intent("p1", { kind = Config.INTENT_KIND.USE_HELD_ITEM })
    assert.is_true(used and used.used)
    local now = host.ports.clock.now()
    local duringTeleport = rt:get_player_snapshot("p1")
    assert.is_true(duringTeleport.isProtected)
    assert.is_near(now + Config.TELEPORT_PROTECTED_DURATION, duringTeleport.protectedEnd, 1e-4)

    assert.is_true(rt:on_intent("p1", { kind = Config.INTENT_KIND.SKIP_TUTORIAL }).ok)
    local afterSkip = rt:get_player_snapshot("p1")
    assert.is_true(afterSkip.isProtected, "跳过教学不得截断传送符自身落地保护")
    assert.is_near(duringTeleport.protectedEnd, afterSkip.protectedEnd, 1e-4)
  end)

  it("S-2 GM 重置清保护后传送符保护来源同步清零且跳过教学不回写终点", function()
    local host = FakeHost.new({ start_time = 830, seed = 23632 })
    local rt = new_runtime(host)
    assert.is_true(rt:on_player_join("p1", "GmResetProtect"))
    CombatTestHelpers.gm_give_item(rt, "p1", Config.HELD_ITEM.TELEPORT)
    local used = rt:on_intent("p1", { kind = Config.INTENT_KIND.USE_HELD_ITEM })
    assert.is_true(used and used.used)
    assert.is_true((rt.players.p1.teleportProtectedEnd or 0) > host.ports.clock.now())

    CombatTestHelpers.gm_reset_stats(rt, "p1")
    assert.are.equal(0.0, rt.players.p1.protectedEnd)
    assert.are.equal(0.0, rt.players.p1.teleportProtectedEnd)

    assert.is_true(rt:on_intent("p1", { kind = Config.INTENT_KIND.SKIP_TUTORIAL }).ok)
    assert.are.equal(0.0, rt.players.p1.protectedEnd, "跳过教学不得把已清保护写回 protectedEnd")
    local now = host.ports.clock.now()
    assert.is_false(require("server.core.api").StateMatrix.is_protected(rt.players.p1, now))
  end)

  it("高2 两条招式提示均已展示且无当前提示时本拍不读取全房坐标", function()
    local storage = {}
    for i = 1, 20 do
      local uid = "done" .. tostring(i)
      storage[uid] = {
        version = 1,
        permStats = { cnt = 1 },
        tutorial = {
          status = "completed",
          step = "done",
          protectionRemain = 0,
          hintExpandShown = true,
          hintDefenseShown = true,
        },
      }
    end
    local host = FakeHost.new({ start_time = 900, seed = 23609, perm_storage = storage })
    local rt = new_runtime(host)
    for i = 1, 20 do
      local uid = "done" .. tostring(i)
      assert.is_true(rt:on_player_join(uid, "Done" .. i))
      CombatTestHelpers.gm_upgrade(rt, uid, "cnt", 1)
    end
    local world = host.ports.world
    local rawGetXyz = world.get_player_xyz
    local reads = 0
    world.get_player_xyz = function(uid)
      reads = reads + 1
      return rawGetXyz(uid)
    end
    Tutorial.step_tick(rt, host.ports.clock.now() + DT)
    world.get_player_xyz = rawGetXyz
    assert.are.equal(0, reads)
  end)

  it("高2 当前扩张提示仍有效且收刀未展示时单拍不做第二次全房坐标扫描", function()
    local host = FakeHost.new({
      start_time = 910,
      seed = 23617,
      perm_storage = {
        p1 = {
          version = 1, permStats = { cnt = 1 },
          tutorial = { status = "skipped", step = "move", protectionRemain = 0 },
        },
      },
    })
    local rt = new_runtime(host)
    assert.is_true(rt:on_player_join("p1", "HintOwner"))
    CombatTestHelpers.gm_upgrade(rt, "p1", "cnt", 1)
    assert.is_true(rt:on_player_join("p2", "NearFoe"))
    CombatTestHelpers.skip_tutorial(rt, "p2")
    CombatTestHelpers.wait_immunity_end(host, rt, { "p1", "p2" })
    host:set_player_position("p1", 0.0, SPAWN_Y, 0.0)
    local reach = rt.players.p1.stats.bodyRadius + rt.players.p1.stats.baseBladeLength
      + rt.players.p2.stats.bodyRadius
    local targetDist = reach + Config.BLADE_EXPAND_BONUS_LENGTH * 0.5
    host:set_player_position("p2", targetDist, SPAWN_Y, 0.0)

    Tutorial.step_tick(rt, host.ports.clock.now())
    assert.is_true(rt.players.p1.tutorial.hintExpandShown)
    assert.is_false(rt.players.p1.tutorial.hintDefenseShown)

    local world = host.ports.world
    local rawGetXyz = world.get_player_xyz
    local reads = 0
    world.get_player_xyz = function(uid)
      reads = reads + 1
      return rawGetXyz(uid)
    end
    Tutorial.step_tick(rt, host.ports.clock.now() + DT)
    world.get_player_xyz = rawGetXyz
    assert.is_true(reads <= 2, "当前提示有效即应直接返回，实际坐标读取次数=" .. tostring(reads))
  end)

  it("高2 旧提示失效当拍切换另一未展示提示只做一轮全房坐标读取", function()
    local storage = {
      p1 = {
        version = 1, permStats = { cnt = 1 },
        tutorial = { status = "skipped", step = "move", protectionRemain = 0 },
      },
    }
    local uids = { "p1", "p2" }
    for i = 1, 14 do
      local uid = "filler" .. tostring(i)
      uids[#uids + 1] = uid
      storage[uid] = {
        version = 1,
        tutorial = {
          status = "completed", step = "done", protectionRemain = 0,
          hintExpandShown = true, hintDefenseShown = true,
        },
      }
    end
    local host = FakeHost.new({ start_time = 920, seed = 23618, perm_storage = storage })
    local rt = new_runtime(host)
    for _, uid in ipairs(uids) do
      assert.is_true(rt:on_player_join(uid, "P_" .. uid))
    end
    CombatTestHelpers.gm_upgrade(rt, "p1", "cnt", 1)
    CombatTestHelpers.skip_tutorial(rt, "p2")
    CombatTestHelpers.wait_immunity_end(host, rt, uids)
    for _, uid in ipairs(uids) do
      local player = rt.players[uid]
      player.invulnerableEnd = 0.0
      player.protectedEnd = 0.0
    end
    rt.players.p2.tutorial.hintExpandShown = true
    rt.players.p2.tutorial.hintDefenseShown = true
    local farIndex = 0
    for uid in pairs(rt.players) do
      if uid ~= "p1" then
        farIndex = farIndex + 1
        host:set_player_position(uid, 500.0 + farIndex * 10.0, SPAWN_Y, 500.0)
      end
    end

    host:set_player_position("p1", 0.0, SPAWN_Y, 0.0)
    local reach = rt.players.p1.stats.bodyRadius + rt.players.p1.stats.baseBladeLength
      + rt.players.p2.stats.bodyRadius
    local expandDist = reach + Config.BLADE_EXPAND_BONUS_LENGTH * 0.5
    host:set_player_position("p2", expandDist, SPAWN_Y, 0.0)
    local firstNow = host.ports.clock.now()
    Tutorial.step_tick(rt, firstNow)
    assert.are.equal(TutorialState.SKILL_HINT.EXPAND, rt.players.p1._skillHint.kind)
    assert.is_true(rt.players.p1.tutorial.hintExpandShown)
    assert.is_false(rt.players.p1.tutorial.hintDefenseShown)

    host:set_player_position("p2", reach * 0.5, SPAWN_Y, 0.0)
    local world = host.ports.world
    local rawGetXyz = world.get_player_xyz
    local readsByUid = {}
    world.get_player_xyz = function(uid)
      readsByUid[uid] = (readsByUid[uid] or 0) + 1
      return rawGetXyz(uid)
    end
    Tutorial.step_tick(rt, firstNow + DT)
    world.get_player_xyz = rawGetXyz

    local maxReads = 0
    for _, count in pairs(readsByUid) do
      if count > maxReads then
        maxReads = count
      end
    end
    assert.are.equal(1, maxReads, "旧提示失效当拍不得对同一玩家做第二轮全房坐标读取")
    assert.are.equal(TutorialState.SKILL_HINT.DEFENSE, rt.players.p1._skillHint.kind)
    assert.is_true(rt.players.p1.tutorial.hintDefenseShown)
  end)

  it("高4 教学标脏只记标记，离房或写档时才生成包含最新额度的快照", function()
    local host = FakeHost.new({ start_time = 1000, seed = 23610 })
    local rt = new_runtime(host)
    assert.is_true(rt:on_player_join("p1", "Saver"))
    rt.economy.pendingDirty.p1 = nil
    Tutorial.step_tick(rt, host.ports.clock.now() + 1)
    assert.is_true(rt.players.p1.tutorialDirty)
    assert.is_nil(rt.economy.pendingDirty.p1)
    rt:on_player_leave("p1")
    local saves = host:get_perm_save_calls()
    local saved = saves[#saves].data
    assert.are.equal("active", saved.tutorial.status)
    assert.is_true(saved.tutorial.protectionRemain < TutorialState.MAX_PROTECTION_SECONDS)
  end)
end)

describe("issue 236 评审修复：主动重学 hintOnly 闭环", function()
  after_each(function()
    pcall(ClientInit.Destroy)
  end)

  it("S-3 前序步骤跳过的旧档从适用步骤给指引、可跳过且不锁面板，通知不被招式提示冲掉", function()
    local host = FakeHost.new({
      start_time = 1100,
      seed = 23611,
      perm_storage = {
        p1 = {
          version = 1,
          permStats = { cnt = 1 },
          tutorial = {
            status = "skipped",
            step = "move",
            protectionRemain = 0,
            rewardClaimed = false,
            guaranteeEnded = true,
          },
        },
      },
    })
    local rt = new_runtime(host)
    assert.is_true(rt:on_player_join("p1", "OldSkip"))
    assert.is_true(rt:on_intent("p1", { kind = Config.INTENT_KIND.RELEARN_TUTORIAL }).ok)
    local first = last_tutorial_payload(host, "p1")
    assert.are.equal("move", first.step)
    assert.is_true(first.hintOnly and first.active and first.canSkip)

    local fx = RelayoutEnv.make_relayout_env({
      sw = 1600, sh = 900, localUserId = "p1", startTime = host.ports.clock.now(),
    })
    ClientInit.start({ env = fx.env, isStudio = false })
    fx.set_time(host.ports.clock.now())
    fx.frameSignal:Fire(DT)
    fx.stateSignal:Fire(first)
    fx.frameSignal:Fire(DT)
    assert.is_true(fx.byName.panel_tutorialBanner.Visible)
    assert.is_true(fx.byName.btn_skipTutorial.Visible)

    host:tick_frames(rt, 1, DT)
    local p1x, _, p1z = host.ports.world.get_player_position("p1")
    host:set_player_position("p1", p1x + 1, SPAWN_Y, p1z)
    host:tick_frames(rt, 2, DT)
    local moved = last_tutorial_payload(host, "p1")
    assert.is_true(moved.hintOnly and moved.active)
    assert.are_not.equal("move", moved.step)

    -- 模拟靠近目标触发 skillHint notify 时仍保留重学横幅字段
    Tutorial.notify(rt, rt.players.p1, host.ports.clock.now(), {
      event = "skill_hint_cleared", skillHint = nil,
    })
    local merged = last_tutorial_payload(host, "p1")
    assert.is_true(merged.hintOnly and merged.active and merged.canSkip)
    assert.are.equal(moved.step, merged.step)

    local skipped = rt:on_intent("p1", { kind = Config.INTENT_KIND.SKIP_TUTORIAL })
    assert.is_true(skipped.ok)
    local closed = last_tutorial_payload(host, "p1")
    assert.is_false(closed.active)
    assert.is_true(closed.hintOnly)
    fx.stateSignal:Fire(closed)
    fx.frameSignal:Fire(DT)
    assert.is_false(fx.byName.panel_tutorialBanner.Visible)
  end)

  it("S-3 旧跳过档实际刀数增长后放行双招情境提示", function()
    local host = FakeHost.new({
      start_time = 1200,
      seed = 23612,
      perm_storage = {
        p1 = {
          version = 1,
          permStats = {},
          tutorial = {
            status = "skipped", step = "move", protectionRemain = 0,
            rewardClaimed = false, guaranteeEnded = true,
          },
        },
      },
    })
    local rt = new_runtime(host)
    assert.is_true(rt:on_player_join("p1", "SkipHint"))
    CombatTestHelpers.gm_upgrade(rt, "p1", "cnt", 1)
    local p2 = "foeHint"
    assert.is_true(rt:on_player_join(p2, "FoeHint"))
    CombatTestHelpers.skip_tutorial(rt, p2)
    CombatTestHelpers.wait_immunity_end(host, rt, { "p1", p2 })
    host:set_player_position("p1", 0, SPAWN_Y, 0)
    host:set_player_position(p2, 3.0, SPAWN_Y, 0)
    local baseLen = rt.players.p1.stats.baseBladeLength
    local normalReach = rt.players.p1.stats.bodyRadius + baseLen + rt.players[p2].stats.bodyRadius
    host:set_player_position(p2, normalReach + Config.BLADE_EXPAND_BONUS_LENGTH * 0.5, SPAWN_Y, 0)
    Tutorial.step_tick(rt, host.ports.clock.now() + 0.01)
    assert.is_true(rt.players.p1.tutorial.hintExpandShown or rt.players.p1.tutorial.hintDefenseShown)
  end)

  it("S-3 永久刀数已封顶的旧档从 MOVE 重学到封顶推进 COMBAT 并完成及跳过", function()
    local host = FakeHost.new({
      start_time = 1300,
      seed = 23618,
      perm_storage = {
        p1 = {
          version = 1,
          permStats = { cnt = Config.MAX_PERM_STEPS },
          tutorial = {
            status = "skipped", step = "move", protectionRemain = 0,
            rewardClaimed = false, guaranteeEnded = true,
          },
        },
      },
    })
    local rt = new_runtime(host)
    assert.is_true(rt:on_player_join("p1", "MaxCount"))
    assert.is_true(rt:on_player_join("p2", "RelearnFoe"))
    assert.are.equal(Config.MAX_BLADE_COUNT, rt:get_player_snapshot("p1").bladeCount)
    assert.is_true(rt:on_intent("p1", { kind = Config.INTENT_KIND.RELEARN_TUTORIAL }).ok)
    local first = last_tutorial_payload(host, "p1")
    assert.are.equal(TutorialState.STEP.MOVE, first.step)

    local fx = RelayoutEnv.make_relayout_env({
      sw = 1920, sh = 1080, localUserId = "p1", startTime = host.ports.clock.now(),
    })
    ClientInit.start({ env = fx.env, isStudio = false })
    local function pump_tutorial()
      fx.stateSignal:Fire(last_tutorial_payload(host, "p1"))
      fx.frameSignal:Fire(DT)
      assert.is_true(fx.byName.panel_miniBoard.Visible, "重学期间迷你榜应可用")
    end
    pump_tutorial()
    fx.byName.btn_statsToggle.OnClicked:Fire("p1")
    fx.frameSignal:Fire(DT)
    assert.is_true(fx.byName.panel_statsGrid.Visible, "重学期间属性面板应可展开")

    host:set_player_position("p1", 40.0, SPAWN_Y, 40.0)
    host:set_player_position("p2", 120.0, SPAWN_Y, 120.0)
    for i = 1, 12 do
      host:set_player_position("p1", 40.0 + i * 0.5, SPAWN_Y, 40.0)
      host:tick_frames(rt, 1, DT)
    end
    local afterMove = last_tutorial_payload(host, "p1")
    assert.are.equal(TutorialState.STEP.BREAK_ICE, afterMove.step)
    pump_tutorial()

    local beforeIceIds = {}
    for id in pairs(host:get_ice_blocks()) do
      beforeIceIds[id] = true
    end
    local iceSpawn = rt:on_gm_command("p1", { action = "spawn_ice", kind = Config.ICE_KIND.RARE }, true)
    assert.is_true(iceSpawn and iceSpawn.ok, "spawn_ice failed: " .. tostring(iceSpawn and iceSpawn.reason))
    local targetIce = nil
    for id, block in pairs(host:get_ice_blocks()) do
      if not beforeIceIds[id] then
        targetIce = block
        break
      end
    end
    assert.is_table(targetIce)
    for _ = 1, 120 do
      host:set_player_position("p1", targetIce.x - 2.0, targetIce.y or SPAWN_Y, targetIce.z)
      host:tick_frames(rt, 1, DT)
      if host:get_ice_blocks()[targetIce.id] == nil then
        break
      end
    end
    assert.is_nil(host:get_ice_blocks()[targetIce.id])
    host:set_player_position("p1", 40.0, SPAWN_Y, 40.0)
    host:tick_frames(rt, 3, DT)
    local afterIce = last_tutorial_payload(host, "p1")
    assert.are.equal(TutorialState.STEP.PICKUP, afterIce.step)
    pump_tutorial()

    spawn_drop_on(host, rt, "p1", "blade_count", Config.UPGRADE_TYPE.BLADE_COUNT)
    host:set_player_position("p1", 40.0, SPAWN_Y, 40.0)
    host:tick_frames(rt, 5, DT)
    local afterCappedPick = last_tutorial_payload(host, "p1")
    assert.are.equal(TutorialState.STEP.COMBAT, afterCappedPick.step)
    assert.is_true(afterCappedPick.hintOnly and afterCappedPick.active)
    assert.is_true(tostring(afterCappedPick.feedback or afterCappedPick.hint):find("上限", 1, true) ~= nil)
    pump_tutorial()

    CombatTestHelpers.wait_immunity_end(host, rt, { "p1", "p2" })
    assert.is_true(try_blade_hit(host, rt, "p1", "p2", 40))
    local completedRelearn = last_tutorial_payload(host, "p1")
    assert.are.equal("relearn_completed", completedRelearn.event)
    fx.stateSignal:Fire(completedRelearn)
    fx.frameSignal:Fire(DT)
    assert.is_true(fx.byName.panel_miniBoard.Visible)

    assert.is_true(rt:on_intent("p1", { kind = Config.INTENT_KIND.RELEARN_TUTORIAL }).ok)
    pump_tutorial()
    assert.is_true(rt:on_intent("p1", { kind = Config.INTENT_KIND.SKIP_TUTORIAL }).ok)
    pump_tutorial()
    assert.is_false(fx.byName.panel_tutorialBanner.Visible)
    assert.is_true(fx.byName.panel_miniBoard.Visible)
  end)
end)
