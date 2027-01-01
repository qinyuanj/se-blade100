local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
local FakeHost = require("tests.support.fake_host")
local CombatTestHelpers = require("tests.support.combat_test_helpers")
local Runtime = require("server.app.api").Runtime

local function new_runtime(userSpecs, opts)
  local host = FakeHost.new({ start_time = 10.0, seed = 4401 })
  local runtime = Runtime.new(host.ports, opts)
  for _, spec in ipairs(userSpecs) do
    local userId = type(spec) == "table" and spec.id or spec
    local name = type(spec) == "table" and (spec.name or spec.id) or spec
    runtime:on_player_join(userId, name)
    CombatTestHelpers.gm_reset_stats(runtime, userId)
  end
  return host, runtime
end

local function grant_gm_kills(runtime, userId, count)
  for _ = 1, count do
    assert.is_true(runtime:on_gm_command(userId, { action = "add_kill" }, true).ok)
  end
end

local function kill_same_tick(host, runtime, killerId, victimIds, opts)
  opts = opts or {}
  local victimX = opts.victimX or 2.0
  local victimY = opts.victimY or 2.0
  local victimZ = opts.victimZ or 30.0

  local killerSnap = runtime:get_player_snapshot(killerId)
  assert.is_not_nil(killerSnap)
  if killerSnap.isProtected then
    CombatTestHelpers.wait_immunity_end(host, runtime, { killerId })
    killerSnap = runtime:get_player_snapshot(killerId)
  end

  local needWait = {}
  for _, vid in ipairs(victimIds) do
    local vs = runtime:get_player_snapshot(vid)
    assert.is_not_nil(vs)
    assert.are.equal(Config.PLAYER_STATE.ALIVE, vs.state)
    if vs.isProtected or vs.isInvulnerable then
      needWait[#needWait + 1] = vid
    end
  end
  if #needWait > 0 then
    CombatTestHelpers.wait_immunity_end(host, runtime, needWait)
  end

  if not opts.skipWeaken then
    local hitDmg = killerSnap.stats.bladeMaxDur
    for _, vid in ipairs(victimIds) do
      local vs = runtime:get_player_snapshot(vid)
      if vs.health > hitDmg then
        CombatTestHelpers.damage_player_to(host, runtime, vid, math.min(10, hitDmg), {
          x = 140.0,
          y = victimY,
          z = 140.0,
          allowClash = true,
        })
      end
    end
    for _, vid in ipairs(victimIds) do
      local vs = runtime:get_player_snapshot(vid)
      if vs and not vs.isBot and not vs.isDummy then
        CombatTestHelpers.gm_break_all_blades(runtime, vid)
      end
    end
  end

  if opts.beforeStrike then
    opts.beforeStrike()
  end

  local exclude = { [killerId] = true }
  for _, vid in ipairs(victimIds) do
    exclude[vid] = true
  end
  CombatTestHelpers.park_other_players(host, runtime, exclude)

  killerSnap = runtime:get_player_snapshot(killerId)
  local aliveSlot = CombatTestHelpers.find_alive_blade_slot(killerSnap)
  if aliveSlot == nil then
    host:tick_frames(runtime, math.ceil(Config.REFORGE_DURATION / Config.FIXED_DT) + 1, Config.FIXED_DT)
    killerSnap = runtime:get_player_snapshot(killerId)
    aliveSlot = CombatTestHelpers.find_alive_blade_slot(killerSnap)
  end
  assert.is_not_nil(aliveSlot)

  local now = host.ports.clock.now()
  local anchor = CombatTestHelpers.get_anchor(host, killerId)
  local ang = Geometry.slot_angle(Geometry.base_angle(anchor, now + Config.FIXED_DT * 0.5), aliveSlot, killerSnap.bladeCount)

  local dist = opts.hitDist or 2.0
  if #victimIds == 1 then
    local vs = runtime:get_player_snapshot(victimIds[1])
    if vs and (vs.aliveBladeCount or 0) > 0 then
      -- #168: 刀尖内缩 0.35m 边缘切入，避免阶段 2 与带刀目标互相拼碎
      dist = killerSnap.stats.bodyRadius + killerSnap.stats.bladeLength + vs.stats.bodyRadius - 0.35
      -- #168: 最多步进 60 帧等待目标刀位转离切入方向以避开拼刀
      for _ = 1, 60 do
        local tMid = host.ports.clock.now() + Config.FIXED_DT * 0.5
        anchor = CombatTestHelpers.get_anchor(host, killerId)
        ang = Geometry.slot_angle(Geometry.base_angle(anchor, tMid), aliveSlot, killerSnap.bladeCount)
        local vAnchor = CombatTestHelpers.get_anchor(host, victimIds[1])
        local vBase = Geometry.base_angle(vAnchor, tMid)
        local dirFromV = ang + math.pi
        local clear = true
        for s = 0, vs.bladeCount - 1 do
          if (vs.blades[s + 1] or 0) > 0 then
            local bAng = Geometry.slot_angle(vBase, s, vs.bladeCount)
            if Geometry.angle_diff(bAng, dirFromV) < 0.75 then
              clear = false
              break
            end
          end
        end
        if clear then
          break
        end
        CombatTestHelpers.park_other_players(host, runtime, nil)
        host:tick_frames(runtime, 1, Config.FIXED_DT)
      end
    end
  end

  for _ = 1, 40 do
    host:set_player_position(killerId, victimX - dist * math.cos(ang), victimY, victimZ - dist * math.sin(ang))
    for _, vid in ipairs(victimIds) do
      host:set_player_position(vid, victimX, victimY, victimZ)
    end
    host:tick_frames(runtime, 1, Config.FIXED_DT)
    local allDead = true
    for _, vid in ipairs(victimIds) do
      local vs = runtime:get_player_snapshot(vid)
      if vs and vs.state ~= Config.PLAYER_STATE.DEAD then
        allDead = false
        break
      end
    end
    if allDead then
      break
    end
    CombatTestHelpers.park_other_players(host, runtime, exclude)
    host:tick_frames(runtime, 3, Config.FIXED_DT)
    local tNext = host.ports.clock.now() + Config.FIXED_DT * 0.5
    local nextAnchor = CombatTestHelpers.get_anchor(host, killerId)
    local nextKiller = runtime:get_player_snapshot(killerId)
    local slotNow = CombatTestHelpers.find_alive_blade_slot(nextKiller) or 0
    ang = Geometry.slot_angle(Geometry.base_angle(nextAnchor, tNext), slotNow, nextKiller.bladeCount)
  end
  for _, vid in ipairs(victimIds) do
    local vs = runtime:get_player_snapshot(vid)
    if vs then
      assert.are.equal(Config.PLAYER_STATE.DEAD, vs.state)
    else
      assert.is_true(Config.is_virtual_user_id(vid))
    end
  end
  return host.ports.clock.now()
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

local function count_kill_drops(host)
  local count = 0
  for _, drop in pairs(host:get_world_drops()) do
    if drop.source == "kill" then
      count = count + 1
    end
  end
  return count
end

describe("Multi-Kill server runtime", function()
  it("refreshes an 8-second sliding window, expires it, and presents only the final same-tick kill", function()
    local host, runtime = new_runtime({ "attacker", "victim1", "victim2", "victim3", "victim4" })
    local attackerInit = runtime:get_player_snapshot("attacker")
    assert.are.equal(8.0, Config.MULTI_KILL_WINDOW_SECONDS)
    assert.are.equal(0, attackerInit.multiKillCount)
    assert.are.equal(0.0, attackerInit.multiKillExpireAt)

    for _, vid in ipairs({ "victim1", "victim2", "victim3", "victim4" }) do
      CombatTestHelpers.damage_player_to(host, runtime, vid, 10, { allowClash = true })
    end
    CombatTestHelpers.gm_break_all_blades(runtime, "victim1")
    CombatTestHelpers.gm_break_all_blades(runtime, "victim2")

    local firstKillAt = kill_same_tick(host, runtime, "attacker", { "victim1", "victim2" }, { skipWeaken = true })
    local attacker1 = runtime:get_player_snapshot("attacker")
    assert.are.equal(2, attacker1.multiKillCount)
    assert.are.equal(firstKillAt + 8.0, attacker1.multiKillExpireAt)

    local firstBatch = host:get_fx_batches()[#host:get_fx_batches()]
    local firstKills = kill_events(firstBatch, "attacker")
    assert.are.equal(2, #firstKills)
    assert.are.equal(1, firstKills[1].multiKillCount)
    assert.is_true(firstKills[1].suppressMultiKillPresentation)
    assert.are.equal(2, firstKills[2].multiKillCount)
    assert.is_false(firstKills[2].suppressMultiKillPresentation)

    host:set_time(firstKillAt + 7.0)
    CombatTestHelpers.gm_break_all_blades(runtime, "victim3")
    local refreshedKillAt = kill_same_tick(host, runtime, "attacker", { "victim3" }, { skipWeaken = true })
    local attacker2 = runtime:get_player_snapshot("attacker")
    assert.are.equal(3, attacker2.multiKillCount)
    assert.are.equal(refreshedKillAt + 8.0, attacker2.multiKillExpireAt)

    host:set_time(refreshedKillAt + 8.01)
    CombatTestHelpers.park_other_players(host, runtime, nil)
    host:tick_frames(runtime, 1, Config.FIXED_DT)
    local attackerExpired = runtime:get_player_snapshot("attacker")
    assert.are.equal(0, attackerExpired.multiKillCount)
    assert.are.equal(0.0, attackerExpired.multiKillExpireAt)

    CombatTestHelpers.gm_break_all_blades(runtime, "victim4")
    local expiredKillAt = kill_same_tick(host, runtime, "attacker", { "victim4" }, { skipWeaken = true })
    local attacker3 = runtime:get_player_snapshot("attacker")
    assert.are.equal(1, attacker3.multiKillCount)
    assert.are.equal(expiredKillAt + 8.0, attacker3.multiKillExpireAt)
    local expiredKills = kill_events(host:get_fx_batches()[#host:get_fx_batches()], "attacker")
    assert.are.equal(1, #expiredKills)
    assert.are.equal(1, expiredKills[1].multiKillCount)
    assert.is_false(expiredKills[1].suppressMultiKillPresentation)
  end)

  it("emits same-tick Shutdown after the final coalesced Multi-Kill presentation event", function()
    local host, runtime = new_runtime({ "attacker", "red", "other" })
    CombatTestHelpers.grant_kill_streak(host, runtime, "other", 5, { expireMultiKill = true })
    CombatTestHelpers.damage_player_to(host, runtime, "red", 10, { allowClash = true })
    CombatTestHelpers.damage_player_to(host, runtime, "other", 10, { allowClash = true })
    CombatTestHelpers.grant_kill_streak(host, runtime, "attacker", 1)
    CombatTestHelpers.gm_break_all_blades(runtime, "red")
    CombatTestHelpers.gm_break_all_blades(runtime, "other")

    kill_same_tick(host, runtime, "attacker", { "red", "other" }, { skipWeaken = true })

    local batch = host:get_fx_batches()[#host:get_fx_batches()]
    local lastKillIndex = 0
    local shutdownIndex = nil
    local kills = {}
    for index, event in ipairs(batch) do
      if event.type == "player_kill" and event.killerId == "attacker" then
        lastKillIndex = index
        kills[#kills + 1] = event
      elseif event.type == "red_name_shutdown" then
        shutdownIndex = index
      end
    end
    assert.are.equal(2, #kills)
    assert.are.equal("other", kills[1].victimId)
    assert.is_true(kills[1].suppressMultiKillPresentation)
    assert.are.equal(3, kills[2].multiKillCount)
    assert.is_false(kills[2].suppressMultiKillPresentation)
    assert.is_not_nil(shutdownIndex)
    assert.is_true(shutdownIndex > lastKillIndex)
  end)

  it("keeps an independent Kill Streak across quiet periods and announces only the first Red Name promotion", function()
    local host, runtime = new_runtime({ "attacker", "victim1", "victim2", "victim3", "victim4", "victim5", "victim6" })
    local attackerInit = runtime:get_player_snapshot("attacker")
    assert.are.equal(0, attackerInit.killStreak)
    assert.is_false(attackerInit.isRedName)

    for _, vid in ipairs({ "victim1", "victim2", "victim3", "victim4", "victim5", "victim6" }) do
      CombatTestHelpers.damage_player_to(host, runtime, vid, 10, { allowClash = true })
    end
    CombatTestHelpers.gm_break_all_blades(runtime, "victim1")
    CombatTestHelpers.gm_break_all_blades(runtime, "victim2")

    kill_same_tick(host, runtime, "attacker", { "victim1", "victim2" }, { skipWeaken = true })
    local a2 = runtime:get_player_snapshot("attacker")
    assert.are.equal(2, a2.killStreak)
    assert.are.equal(2, a2.multiKillCount)
    local firstKills = kill_events(host:get_fx_batches()[#host:get_fx_batches()], "attacker")
    assert.are.equal(1, firstKills[1].killStreak)
    assert.are.equal(2, firstKills[2].killStreak)
    assert.are.equal(1, firstKills[1].multiKillCount)
    assert.are.equal(2, firstKills[2].multiKillCount)

    host:set_time(host.ports.clock.now() + 9.0)
    CombatTestHelpers.gm_break_all_blades(runtime, "victim3")
    kill_same_tick(host, runtime, "attacker", { "victim3" }, { skipWeaken = true })
    local a3 = runtime:get_player_snapshot("attacker")
    assert.are.equal(3, a3.killStreak)
    assert.are.equal(1, a3.multiKillCount)

    CombatTestHelpers.gm_break_all_blades(runtime, "victim4")
    kill_same_tick(host, runtime, "attacker", { "victim4" }, { skipWeaken = true })
    CombatTestHelpers.gm_break_all_blades(runtime, "victim5")
    kill_same_tick(host, runtime, "attacker", { "victim5" }, { skipWeaken = true })

    local a5 = runtime:get_player_snapshot("attacker")
    assert.are.equal(5, a5.killStreak)
    assert.is_true(a5.isRedName)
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

    CombatTestHelpers.gm_break_all_blades(runtime, "victim6")
    kill_same_tick(host, runtime, "attacker", { "victim6" }, { skipWeaken = true })
    local a6 = runtime:get_player_snapshot("attacker")
    assert.are.equal(6, a6.killStreak)
    assert.is_true(a6.isRedName)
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
    local attackerInit = runtime:get_player_snapshot("attacker")
    local originalBladeLength = attackerInit.stats.bladeLength
    local originalWalkSpeed = attackerInit.stats.walkSpeed
    local originalMaxHealth = attackerInit.stats.maxHealth

    kill_same_tick(host, runtime, "attacker", { "victim1", "victim2", "victim3", "victim4", "victim5" })

    local attackerRed = runtime:get_player_snapshot("attacker")
    assert.are.equal(1.5, Config.RED_NAME_SCALE)
    assert.is_near(0.9, attackerRed.stats.bodyRadius, 1e-9)
    assert.are.equal(originalBladeLength, attackerRed.stats.bladeLength)
    assert.are.equal(originalWalkSpeed, attackerRed.stats.walkSpeed)
    assert.are.equal(originalMaxHealth, attackerRed.stats.maxHealth)
    assert.is_near(0.9, host:get_character("attacker").attrs[Config.ATTRS.BODY_RADIUS], 1e-9)

    CombatTestHelpers.gm_upgrade(runtime, "attacker", "len", 1)
    local attackerLen = runtime:get_player_snapshot("attacker")
    assert.are.equal(originalBladeLength + Config.STEP_BLADE_LENGTH, attackerLen.stats.bladeLength)
    assert.is_near(0.9, attackerLen.stats.bodyRadius, 1e-9)
    assert.is_near(0.9, host:get_character("attacker").attrs[Config.ATTRS.BODY_RADIUS], 1e-9)
  end)

  it("applies cached Red Name scale and yields its outline to combat states before restoring on death", function()
    local host, runtime = new_runtime({ "attacker", "victim1", "victim2", "victim3", "victim4", "victim5", "victim6", "killer" })
    local char = host:get_character("attacker")
    assert.are.equal(1.0, char.scale)
    assert.are.equal(1, char.scaleWriteCount)

    kill_same_tick(host, runtime, "attacker", { "victim1", "victim2", "victim3", "victim4", "victim5" })
    assert.are.equal(1.5, char.scale)
    assert.are.equal(2, char.scaleWriteCount)
    assert.are.equal("red_name", char.fresnel.mode)

    kill_same_tick(host, runtime, "attacker", { "victim6" })
    assert.are.equal(2, char.scaleWriteCount)

    assert.is_true(runtime:get_player_snapshot("attacker").isLeader)
    assert.are.equal("red_name", char.fresnel.mode)

    host:set_player_position("attacker", 40.0, 2.0, 40.0)
    host:set_player_position("killer", 46.0, 2.0, 40.0)
    CombatTestHelpers.gm_give_item(runtime, "killer", Config.HELD_ITEM.SNOWBALL)
    assert.is_true(runtime:on_intent("killer", { kind = Config.INTENT_KIND.USE_HELD_ITEM }).used)
    assert.are.equal("slow", char.fresnel.mode)

    CombatTestHelpers.gm_give_item(runtime, "killer", Config.HELD_ITEM.FLASHBANG)
    assert.is_true(runtime:on_intent("killer", { kind = Config.INTENT_KIND.USE_HELD_ITEM }).used)
    assert.are.equal("stun", char.fresnel.mode)

    CombatTestHelpers.park_other_players(host, runtime, nil)
    host:set_time(host.ports.clock.now() + Config.FLASHBANG_DURATION + 0.1)
    host:tick_frames(runtime, 1, Config.FIXED_DT)
    assert.are.equal("slow", char.fresnel.mode)

    CombatTestHelpers.gm_apply_shield(runtime, "attacker")
    assert.are.equal("shield", char.fresnel.mode)

    host:set_time(host.ports.clock.now() + Config.ITEM_SHIELD_DURATION + 0.1)
    host:tick_frames(runtime, 1, Config.FIXED_DT)
    assert.are.equal("red_name", char.fresnel.mode)

    kill_same_tick(host, runtime, "killer", { "attacker" })
    local attackerDead = runtime:get_player_snapshot("attacker")
    assert.are.equal(1.0, char.scale)
    assert.are.equal(3, char.scaleWriteCount)
    assert.is_near(0.6, attackerDead.stats.bodyRadius, 1e-9)
    assert.is_near(0.6, char.attrs[Config.ATTRS.BODY_RADIUS], 1e-9)
    assert.are.equal("none", char.fresnel.mode)

    local respawned = CombatTestHelpers.purchase_respawn(runtime, "attacker", Config.GOODS_ID.KEEP_RESPAWN, 1, "tx_mk_scale_keep")
    assert.is_true(respawned.ok)
    assert.are.equal(1.0, char.scale)
    assert.are.equal(3, char.scaleWriteCount)
    assert.is_near(0.6, runtime:get_player_snapshot("attacker").stats.bodyRadius, 1e-9)

    CombatTestHelpers.gm_reset_stats(runtime, "attacker")
    CombatTestHelpers.grant_kill_streak(host, runtime, "attacker", 5)
    assert.are.equal(1.5, char.scale)
    assert.are.equal(4, char.scaleWriteCount)
    runtime:on_player_leave("attacker")
    assert.are.equal(1.0, char.scale)
    assert.are.equal(5, char.scaleWriteCount)
    assert.is_nil(runtime:get_player_snapshot("attacker"))
  end)

  it("clears Red Name on death and every respawn mode while preserving pre-death Shutdown data", function()
    local host, runtime = new_runtime({
      { id = "killer", name = "killer" },
      { id = "hero", name = "HeroName" },
    })
    CombatTestHelpers.grant_kill_streak(host, runtime, "hero", 7, { expireMultiKill = true })
    CombatTestHelpers.gm_upgrade(runtime, "hero", "lv", 2)
    CombatTestHelpers.gm_give_item(runtime, "hero", Config.HELD_ITEM.POTION)

    kill_same_tick(host, runtime, "killer", { "hero" })
    local heroDead = runtime:get_player_snapshot("hero")
    assert.are.equal(0, heroDead.killStreak)
    assert.is_false(heroDead.isRedName)
    assert.are.equal(0, host:get_character("hero").attrs[Config.ATTRS.KILL_STREAK])
    assert.is_false(host:get_character("hero").attrs[Config.ATTRS.IS_RED_NAME])
    assert.are.equal(7, heroDead.deathSnapshot.killStreak)
    assert.is_nil(heroDead.deathSnapshot.isRedName)

    local deathEvent = kill_events(host:get_fx_batches()[#host:get_fx_batches()], "killer")[1]
    assert.is_true(deathEvent.endedRedName)
    assert.are.equal(7, deathEvent.endedRedNameStreak)
    assert.are.equal("killer", deathEvent.killerName)
    assert.are.equal("HeroName", deathEvent.victimName)

    local kept = CombatTestHelpers.purchase_respawn(runtime, "hero", Config.GOODS_ID.KEEP_RESPAWN, 1, "tx_mk_hero_keep")
    assert.is_true(kept.ok)
    local heroKept = runtime:get_player_snapshot("hero")
    assert.are.equal(2, heroKept.runStats.lv)
    assert.are.equal(Config.HELD_ITEM.POTION, heroKept.heldItem)
    assert.are.equal(0, heroKept.killStreak)
    assert.is_false(heroKept.isRedName)

    CombatTestHelpers.grant_kill_streak(host, runtime, "hero", 6, { expireMultiKill = true })
    kill_same_tick(host, runtime, "killer", { "hero" })
    local waitRemain = runtime:get_player_snapshot("hero").respawnRemain
    CombatTestHelpers.park_other_players(host, runtime, nil)
    host:tick_frames(runtime, math.ceil(waitRemain / Config.FIXED_DT) + 1, Config.FIXED_DT)
    local heroAuto = runtime:get_player_snapshot("hero")
    assert.are.equal(Config.PLAYER_STATE.ALIVE, heroAuto.state)
    assert.are.equal(0, heroAuto.runStats.lv)
    assert.are.equal("", heroAuto.heldItem)
    assert.are.equal(0, heroAuto.killStreak)
    assert.is_false(heroAuto.isRedName)

    CombatTestHelpers.gm_upgrade(runtime, "hero", "lv", 1)
    CombatTestHelpers.gm_give_item(runtime, "hero", Config.HELD_ITEM.SNOWBALL)
    CombatTestHelpers.grant_kill_streak(host, runtime, "hero", 6, { expireMultiKill = true })
    kill_same_tick(host, runtime, "killer", { "hero" })
    local coinRes = CombatTestHelpers.purchase_respawn(runtime, "hero", Config.GOODS_ID.COIN_RESPAWN, 1, "tx_mk_hero_coin")
    assert.is_true(coinRes.ok)
    local heroCoin = runtime:get_player_snapshot("hero")
    assert.are.equal(0, heroCoin.runStats.lv)
    assert.are.equal("", heroCoin.heldItem)
    assert.are.equal(0, heroCoin.killStreak)
    assert.is_false(heroCoin.isRedName)

    CombatTestHelpers.grant_kill_streak(host, runtime, "hero", 4, { expireMultiKill = true })
    assert.is_true(runtime:on_gm_command("hero", { action = "reset_sandbox" }, true).ok)
    local heroSandbox = runtime:get_player_snapshot("hero")
    assert.are.equal(0, heroSandbox.killStreak)
    assert.is_false(heroSandbox.isRedName)
    assert.are.equal(3, runtime:get_player_snapshot("killer").killStreak)
  end)

  it("records a Shutdown and creates three locked random upgrades even without ordinary drops", function()
    local host, runtime = new_runtime({
      { id = "hunter", name = "hunter" },
      { id = "red", name = "Red Nick" },
    })
    grant_gm_kills(runtime, "hunter", 10)
    CombatTestHelpers.grant_kill_streak(host, runtime, "red", 7, { expireMultiKill = true })

    local deathAt = kill_same_tick(host, runtime, "hunter", { "red" }, {
      victimX = 2.0,
      victimZ = 30.0,
      beforeStrike = function()
        host:set_rand_seq({ 0.0, 0.2, 0.4, 0.25, 0.0, 0.5, 1.0 })
      end,
    })
    assert.are.equal(3, Config.SHUTDOWN_EXTRA_DROP_COUNT)

    local batch = host:get_fx_batches()[#host:get_fx_batches()]
    local shutdown = nil
    for _, event in ipairs(batch) do
      if event.type == "red_name_shutdown" then
        shutdown = event
      end
    end
    assert.is_not_nil(shutdown)
    assert.are.equal("hunter", shutdown.killerId)
    assert.are.equal("red", shutdown.victimId)
    assert.are.equal("hunter", shutdown.killerName)
    assert.are.equal("Red Nick", shutdown.victimName)
    assert.are.equal(7, shutdown.endedRedNameStreak)
    assert.are.equal("hunter终结了红名玩家：Red Nick，特此嘉奖", shutdown.msg)

    local spawnEvents = {}
    local orderedIds = {}
    for _, event in ipairs(batch) do
      if event.type == "loot_drop_spawn" then
        spawnEvents[event.dropId] = event
        orderedIds[#orderedIds + 1] = event.dropId
      end
    end
    assert.are.equal(3, #orderedIds)
    local expectedRewards = { "blade_level", "blade_count", "blade_speed" }
    local baseAngle = 0.25 * math.pi * 2.0
    for index = 1, 3 do
      local dropId = orderedIds[index]
      local drop = host:get_world_drops()[dropId]
      assert.is_not_nil(drop)
      assert.are.equal("kill", drop.source)
      assert.are.equal("red", spawnEvents[dropId].victimId)
      assert.are.equal(expectedRewards[index], drop.rewardId)
      assert.is_near(2.0, drop.originX, 1e-9)
      assert.is_near(30.0, drop.originZ, 1e-9)
      assert.is_near(deathAt + Config.KILL_PICKUP_LOCK_SEC, drop.unlockAt, 1e-9)
      assert.is_near(deathAt + Config.DROP_TTL_SEC, drop.expireAt, 1e-9)
      local distanceScale = ({ 0.0, 0.5, 1.0 })[index]
      local distance = Config.KILL_DROP_SCATTER_MIN
        + distanceScale * (Config.KILL_DROP_SCATTER_MAX - Config.KILL_DROP_SCATTER_MIN)
      local angle = baseAngle + (index - 1) * math.pi * 2.0 / 3.0
      assert.is_near(2.0 + math.cos(angle) * distance, drop.x, 1e-9)
      assert.is_near(30.0 + math.sin(angle) * distance, drop.z, 1e-9)
    end
  end)

  it("merges ordinary Kill Drops and Shutdown rewards into one evenly spaced six-item ring", function()
    local host, runtime = new_runtime({ "hunter", "red" })
    grant_gm_kills(runtime, "hunter", 10)
    CombatTestHelpers.grant_kill_streak(host, runtime, "red", 5, { expireMultiKill = true })
    CombatTestHelpers.gm_upgrade(runtime, "red", "lv", 1)
    CombatTestHelpers.gm_upgrade(runtime, "red", "cnt", 1)
    CombatTestHelpers.gm_upgrade(runtime, "red", "spd", 1)
    local zeroRolls = {}
    for index = 1, 13 do
      zeroRolls[index] = 0.0
    end

    kill_same_tick(host, runtime, "hunter", { "red" }, {
      victimX = 2.0,
      victimZ = 30.0,
      beforeStrike = function()
        host:set_rand_seq(zeroRolls)
      end,
    })

    local batch = host:get_fx_batches()[#host:get_fx_batches()]
    local orderedIds = {}
    for _, event in ipairs(batch) do
      if event.type == "loot_drop_spawn" then
        orderedIds[#orderedIds + 1] = event.dropId
      end
    end
    host:tick_frames(runtime, 3, Config.FIXED_DT)
    for _, event in ipairs(host:get_fx_batches()[#host:get_fx_batches()]) do
      if event.type == "loot_drop_spawn" then
        orderedIds[#orderedIds + 1] = event.dropId
      end
    end
    assert.are.equal(6, #orderedIds)
    local expectedRewards = {
      "blade_level", "blade_count", "blade_speed",
      "blade_level", "blade_level", "blade_level",
    }
    for index = 1, 6 do
      local drop = host:get_world_drops()[orderedIds[index]]
      assert.is_not_nil(drop)
      assert.are.equal(expectedRewards[index], drop.rewardId)
      local angle = (index - 1) * math.pi * 2.0 / 6.0
      assert.is_near(2.0 + math.cos(angle) * Config.KILL_DROP_SCATTER_MIN, drop.x, 1e-9)
      assert.is_near(30.0 + math.sin(angle) * Config.KILL_DROP_SCATTER_MIN, drop.z, 1e-9)
    end
  end)

  it("applies Shutdown to an AI Eggy victim but never adds Shutdown rewards for a Dummy", function()
    local host, runtime = new_runtime({ "hunter" }, { aiEnabled = true, targetPopulation = 10, maxBots = 1 })
    grant_gm_kills(runtime, "hunter", 10)
    local botUid = CombatTestHelpers.spawn_ai_bot(host, runtime)
    CombatTestHelpers.grant_kill_streak(host, runtime, botUid, 6, { expireMultiKill = true })
    assert.is_true(runtime:get_player_snapshot(botUid).isRedName)

    kill_same_tick(host, runtime, "hunter", { botUid }, {
      beforeStrike = function()
        host:set_rand_seq({ 0.0 })
      end,
    })

    local batch = host:get_fx_batches()[#host:get_fx_batches()]
    local sawBotShutdown = false
    for _, event in ipairs(batch) do
      if event.type == "red_name_shutdown" and event.victimId == botUid then
        sawBotShutdown = true
        assert.are.equal(6, event.endedRedNameStreak)
      end
    end
    assert.is_true(sawBotShutdown)
    assert.are.equal(3, count_kill_drops(host))

    local spawned = runtime:on_gm_command("hunter", { action = "spawn_dummy", preset = "maxed" }, true)
    assert.is_true(spawned.ok)
    local dummyUid = spawned.dummyId
    CombatTestHelpers.grant_kill_streak(host, runtime, dummyUid, 6, { expireMultiKill = true })
    assert.is_false(runtime:get_player_snapshot(dummyUid).isRedName)

    CombatTestHelpers.gm_upgrade(runtime, "hunter", "lv", Config.MAX_PERM_STEPS)
    local existingDropIds = {}
    for id in pairs(host:get_world_drops()) do
      existingDropIds[id] = true
    end
    kill_same_tick(host, runtime, "hunter", { dummyUid })
    local newKillDrops = 0
    for id, drop in pairs(host:get_world_drops()) do
      if not existingDropIds[id] and drop.source == "kill" then
        newKillDrops = newKillDrops + 1
      end
    end
    assert.are.equal(Config.KILL_DROP_MAX_COUNT, newKillDrops)
    batch = host:get_fx_batches()[#host:get_fx_batches()]
    for _, event in ipairs(batch) do
      assert.are_not.equal("red_name_shutdown", event.type)
      if event.type == "player_kill" and event.victimId == dummyUid then
        assert.is_false(event.endedRedName)
      end
    end
  end)

  it("promotes an AI Eggy once after five same-tick kills with synchronized display data", function()
    local host, runtime = new_runtime(
      { "victim1", "victim2", "victim3", "victim4", "victim5" },
      { aiEnabled = true, targetPopulation = 6, maxBots = 1 }
    )
    local botUid = CombatTestHelpers.spawn_ai_bot(host, runtime)
    local botName = runtime:get_player_snapshot(botUid).name

    kill_same_tick(host, runtime, botUid, { "victim1", "victim2", "victim3", "victim4", "victim5" })
    local botSnap = runtime:get_player_snapshot(botUid)
    assert.are.equal(5, botSnap.killStreak)
    assert.is_true(botSnap.isRedName)
    assert.are.equal(5, host:get_character(botUid).attrs[Config.ATTRS.KILL_STREAK])
    assert.are.equal(botName, host:get_character(botUid).attrs[Config.ATTRS.DISPLAY_NAME])
    assert.are.equal(1.5, host:get_character(botUid).scale)
    assert.are.equal(2, host:get_character(botUid).scaleWriteCount)

    local kills = kill_events(host:get_fx_batches()[#host:get_fx_batches()], botUid)
    assert.are.equal(5, #kills)
    for index, event in ipairs(kills) do
      assert.are.equal(index, event.killStreak)
      assert.are.equal(index, event.multiKillCount)
    end
    local promotions = 0
    for _, event in ipairs(host:get_fx_batches()[#host:get_fx_batches()]) do
      if event.type == "red_name_enter" then
        promotions = promotions + 1
        assert.are.equal("红名降临：" .. botName .. " 达成5连杀！", event.msg)
      end
    end
    assert.are.equal(1, promotions)

    local botChar = host:get_character(botUid)
    runtime:on_player_leave(botUid)
    assert.is_nil(runtime:get_player_snapshot(botUid))
    assert.are.equal(1.0, botChar.scale)
    assert.are.equal(3, botChar.scaleWriteCount)
    assert.is_nil(host:get_character(botUid))
  end)

  it("counts Dummy victims but never promotes a Dummy killer", function()
    local host, runtime = new_runtime({ "attacker", "victim1", "victim2", "victim3", "victim4", "victim5" })
    local spawned = runtime:on_gm_command("attacker", { action = "spawn_dummy", preset = "normal" }, true)
    assert.is_true(spawned.ok)
    local dummyUid = spawned.dummyId

    kill_same_tick(host, runtime, dummyUid, { "victim1", "victim2", "victim3", "victim4", "victim5" })
    local dummySnap = runtime:get_player_snapshot(dummyUid)
    assert.are.equal(5, dummySnap.killStreak)
    assert.is_false(dummySnap.isRedName)
    assert.are.equal(5, host:get_character(dummyUid).attrs[Config.ATTRS.KILL_STREAK])
    assert.is_false(host:get_character(dummyUid).attrs[Config.ATTRS.IS_RED_NAME])
    for _, batch in ipairs(host:get_fx_batches()) do
      for _, event in ipairs(batch) do
        assert.are_not.equal("red_name_enter", event.type)
      end
    end

    kill_same_tick(host, runtime, "attacker", { dummyUid })
    local attackerSnap = runtime:get_player_snapshot("attacker")
    assert.are.equal(1, attackerSnap.killStreak)
    assert.is_false(attackerSnap.isRedName)
    local kill = kill_events(host:get_fx_batches()[#host:get_fx_batches()], "attacker")[1]
    assert.are.equal(1, kill.killStreak)
    assert.is_false(kill.endedRedName)
  end)

  it("keeps same-tick Mutual Kill accounting but clears and suppresses the dead killer's celebration", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 4402 })
    local runtime = Runtime.new(host.ports)
    runtime:on_player_join("p1", "Alice")
    host:set_player_position("p1", -100.0, 2.0, 0.0)
    host:tick_frames(runtime, math.floor(math.pi / (math.rad(Config.BASE_BLADE_SPEED_DEG) * Config.FIXED_DT) + 0.5), Config.FIXED_DT)
    runtime:on_player_join("p2", "Bob")
    host:set_player_position("p2", 100.0, 2.0, 0.0)
    host:tick_frames(runtime, 180, Config.FIXED_DT)

    CombatTestHelpers.grant_kill_streak(host, runtime, "p2", 6, { expireMultiKill = true })
    CombatTestHelpers.damage_player_to(host, runtime, "p1", 10, { allowClash = true })
    CombatTestHelpers.damage_player_to(host, runtime, "p2", 10, { allowClash = true })
    CombatTestHelpers.reforge_to_single_blade(host, runtime, "p1")
    CombatTestHelpers.reforge_to_single_blade(host, runtime, "p2")
    CombatTestHelpers.grant_kill_streak(host, runtime, "p1", 1)
    -- #168: 拉远并步进 1 帧清空上帧位置缓存，避免瞬移触发移动态连续扫掠误拼刀
    CombatTestHelpers.park_other_players(host, runtime, nil)
    host:tick_frames(runtime, 1, Config.FIXED_DT)

    local p1KillsBefore = runtime:get_player_snapshot("p1").killCount
    local p2KillsBefore = runtime:get_player_snapshot("p2").killCount

    local tNow = host.ports.clock.now()
    local ang = Geometry.base_angle(CombatTestHelpers.get_anchor(host, "p1"), tNow)
    local dx, dz = math.cos(ang), math.sin(ang)
    local nx, nz = -dz, dx
    local p2x, p2z = 2.0, 29.75

    host:set_rand_seq({ 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0 })
    host:set_player_position("p2", p2x, 2.0, p2z)
    host:set_player_position("p1", p2x - 2.0 * dx + 0.56 * nx, 2.0, p2z - 2.0 * dz + 0.56 * nz)
    host:tick_frames(runtime, 1, Config.FIXED_DT)

    local p1After = runtime:get_player_snapshot("p1")
    local p2After = runtime:get_player_snapshot("p2")
    assert.are.equal(Config.PLAYER_STATE.DEAD, p1After.state)
    assert.are.equal(Config.PLAYER_STATE.DEAD, p2After.state)
    assert.are.equal(p1KillsBefore + 1, p1After.killCount)
    assert.are.equal(p2KillsBefore + 1, p2After.killCount)
    assert.are.equal(0, p1After.multiKillCount)
    assert.are.equal(0.0, p1After.multiKillExpireAt)
    assert.are.equal(0, p2After.multiKillCount)
    assert.are.equal(0.0, p2After.multiKillExpireAt)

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

    local shutdown = nil
    for _, event in ipairs(batch) do
      if event.type == "red_name_shutdown" then
        shutdown = event
      end
    end
    assert.is_not_nil(shutdown)
    assert.are.equal("p1", shutdown.killerId)
    assert.are.equal("p2", shutdown.victimId)
    assert.are.equal(6, shutdown.endedRedNameStreak)
    assert.are.equal("Alice终结了红名玩家：Bob，特此嘉奖", shutdown.msg)
    assert.are.equal(3, count_kill_drops(host))
    for _, drop in pairs(host:get_world_drops()) do
      if drop.source == "kill" then
        assert.is_near(p2x, drop.originX, 1e-9)
        assert.is_near(p2z, drop.originZ, 1e-9)
      end
    end

    local respawned = CombatTestHelpers.purchase_respawn(runtime, "p1", Config.GOODS_ID.KEEP_RESPAWN, 1, "tx_mutual_keep")
    assert.is_true(respawned.ok)
    local p1Respawned = runtime:get_player_snapshot("p1")
    assert.are.equal(0, p1Respawned.multiKillCount)
    assert.are.equal(0.0, p1Respawned.multiKillExpireAt)
  end)
end)
