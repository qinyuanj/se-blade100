local FakeHost = require("tests.support.fake_host")
local CombatTestHelpers = require("tests.support.combat_test_helpers")
local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
local SpatialTopology = require("common.kernel.api").SpatialTopology
local Protocol = require("common.protocol.api").Protocol
local Stats = require("common.kernel.api").Stats
local StateMatrix = require("server.core.api").StateMatrix
local Runtime = require("server.app.api").Runtime
local HostTestEnv = require("tests.support.host_test_env")
local BladeRenderer = require("client.world_fx.api").BladeRenderer
local HudController = require("client.hud.api").HudController

describe("blade100 held items & 5x5 state matrix", function()
  it("道具最多 1 种、覆盖替换不回刀，恢复药回满血与全刀且满状态可消耗释放 (R-035, R-039, R-013)", function()
    local host = FakeHost.new({ start_time = 10.0, seed = 101 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("p1", "Alice")
    CombatTestHelpers.skip_tutorial(rt, "p1")
    local char1 = host:get_character("p1")

    CombatTestHelpers.gm_reset_stats(rt, "p1")
    CombatTestHelpers.damage_player_to(host, rt, "p1", 50)
    CombatTestHelpers.gm_break_all_blades(rt, "p1")
    assert.are.equal(0, char1.attrs.B_Mask)
    assert.is_true(char1.attrs.B_ReforgeEnd > host.ports.clock.now())

    CombatTestHelpers.gm_give_item(rt, "p1", Config.HELD_ITEM.TELEPORT)
    assert.are.equal("Teleport", char1.attrs.B_HeldItem)
    assert.are.equal(0, char1.attrs.B_Mask)

    CombatTestHelpers.gm_give_item(rt, "p1", Config.HELD_ITEM.POTION)
    assert.are.equal("Potion", char1.attrs.B_HeldItem)
    assert.are.equal(0, char1.attrs.B_Mask)
    assert.are.equal(50, char1.controller.health)

    local res = rt:on_intent("p1", { kind = "UseHeldItem" })
    assert.is_true(res.used)
    assert.are.equal("Potion", res.itemId)
    assert.are.equal("", char1.attrs.B_HeldItem)
    assert.are.equal(Config.BASE_MAX_HEALTH, char1.controller.health)
    assert.are.equal(3, char1.attrs.B_Mask)
    assert.same({ 10, 10 }, rt:get_player_snapshot("p1").blades)
    assert.are.equal(0.0, char1.attrs.B_ReforgeEnd)

    CombatTestHelpers.gm_give_item(rt, "p1", Config.HELD_ITEM.POTION)
    local fullRes = rt:on_intent("p1", { kind = "UseHeldItem" })
    assert.is_true(fullRes.used)
    assert.are.equal("", char1.attrs.B_HeldItem)

    local emptyRes = rt:on_intent("p1", { kind = "UseHeldItem" })
    assert.is_false(emptyRes.used)
    assert.are.equal("no_held_item", emptyRes.reason)
  end)

  it("冰雪球对 <=30m 内其他非无敌且未阵亡的玩家施加 10s 独立 0.5x 减速（满速降至 8.7 m/s），不伤己、不叠乘、重复仅刷新 (R-036)", function()
    local host = FakeHost.new({ start_time = 10.0, seed = 202 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("caster", "Caster")
    rt:on_player_join("near", "Near")
    rt:on_player_join("edge", "Edge")
    rt:on_player_join("far", "Far")
    rt:on_player_join("shielded", "Shielded")
    CombatTestHelpers.skip_tutorial(rt, "caster")
    CombatTestHelpers.skip_tutorial(rt, "near")
    CombatTestHelpers.skip_tutorial(rt, "edge")
    CombatTestHelpers.skip_tutorial(rt, "far")
    CombatTestHelpers.skip_tutorial(rt, "shielded")

    host:set_time(15.0)
    rt:on_step(Config.FIXED_DT)
    CombatTestHelpers.gm_apply_shield(rt, "shielded")

    CombatTestHelpers.gm_upgrade(rt, "near", "move", 19)
    assert.is_near(17.4, host:get_character("near").controller.walkSpeed, 1e-9)

    host:set_player_position("caster", 0.0, 2.0, 0.0)
    host:set_player_position("near", 10.0, 2.0, 0.0)
    host:set_player_position("edge", 30.0, 2.0, 0.0)
    host:set_player_position("far", 30.1, 2.0, 0.0)
    host:set_player_position("shielded", 5.0, 2.0, 0.0)

    CombatTestHelpers.gm_give_item(rt, "caster", Config.HELD_ITEM.SNOWBALL)
    local res = rt:on_intent("caster", { kind = "UseHeldItem" })

    assert.is_true(res.used)
    assert.are.equal("Snowball", res.itemId)
    assert.are.equal("", host:get_character("caster").attrs.B_HeldItem)
    assert.are.equal(0.0, host:get_character("caster").attrs.B_SlowEnd)
    assert.is_near(6.0, host:get_character("caster").controller.walkSpeed, 1e-9)
    assert.is_near(25.0, host:get_character("near").attrs.B_SlowEnd, 1e-9)
    assert.is_near(8.7, host:get_character("near").controller.walkSpeed, 1e-9)
    assert.is_near(25.0, host:get_character("edge").attrs.B_SlowEnd, 1e-9)
    assert.is_near(3.0, host:get_character("edge").controller.walkSpeed, 1e-9)
    assert.are.equal(0.0, host:get_character("far").attrs.B_SlowEnd)
    assert.is_near(6.0, host:get_character("far").controller.walkSpeed, 1e-9)
    assert.are.equal(0.0, host:get_character("shielded").attrs.B_SlowEnd)

    host:tick_frames(rt, 60, 1 / 30)
    CombatTestHelpers.gm_give_item(rt, "caster", Config.HELD_ITEM.SNOWBALL)
    rt:on_intent("caster", { kind = "UseHeldItem" })
    assert.is_near(27.0, host:get_character("near").attrs.B_SlowEnd, 1e-6)
    assert.is_near(8.7, host:get_character("near").controller.walkSpeed, 1e-9)

    host:tick_frames(rt, 300, 1 / 30)
    assert.are.equal(0.0, host:get_character("near").attrs.B_SlowEnd)
    assert.is_near(17.4, host:get_character("near").controller.walkSpeed, 1e-9)
  end)

  it("震撼弹对 <=30m 内其他非无敌且未阵亡的玩家施加 3s 眩晕：禁移禁跳禁放道具但刀阵保持自转 (R-031, R-037)", function()
    local host = FakeHost.new({ start_time = 20.0, seed = 303 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("caster", "Caster")
    rt:on_player_join("victim", "Victim")
    rt:on_player_join("shielded", "Shielded")
    rt:on_player_join("far", "Far")
    CombatTestHelpers.skip_tutorial(rt, "caster")
    CombatTestHelpers.skip_tutorial(rt, "victim")
    CombatTestHelpers.skip_tutorial(rt, "shielded")
    CombatTestHelpers.skip_tutorial(rt, "far")

    host:set_time(25.0)
    rt:on_step(Config.FIXED_DT)
    CombatTestHelpers.gm_apply_shield(rt, "shielded")

    host:set_player_position("caster", 0.0, 2.0, 0.0)
    host:set_player_position("victim", 0.0, 2.0, 15.0)
    host:set_player_position("shielded", 5.0, 2.0, 0.0)
    host:set_player_position("far", 35.0, 2.0, 0.0)

    CombatTestHelpers.gm_give_item(rt, "victim", Config.HELD_ITEM.POTION)
    CombatTestHelpers.gm_give_item(rt, "caster", Config.HELD_ITEM.FLASHBANG)

    local omegaBefore = host:get_character("victim").attrs.B_Omega
    local res = rt:on_intent("caster", { kind = "UseHeldItem" })
    assert.is_true(res.used)
    assert.are.equal("Flashbang", res.itemId)

    local vChar = host:get_character("victim")
    assert.is_near(28.0, vChar.attrs.B_StunEnd, 1e-9)
    assert.are.equal(0.0, vChar.controller.walkSpeed)
    assert.is_false(vChar.controller.states.Jumping)
    assert.is_near(omegaBefore, vChar.attrs.B_Omega, 1e-9)
    assert.are.equal(0.0, host:get_character("caster").attrs.B_StunEnd)
    assert.are.equal(0.0, host:get_character("shielded").attrs.B_StunEnd)
    assert.are.equal(0.0, host:get_character("far").attrs.B_StunEnd)

    local blockedRes = rt:on_intent("victim", { kind = "UseHeldItem" })
    assert.is_false(blockedRes.used)
    assert.are.equal("stunned", blockedRes.reason)
    assert.are.equal("Potion", vChar.attrs.B_HeldItem)

    host:tick_frames(rt, 30, 1 / 30)
    CombatTestHelpers.gm_give_item(rt, "caster", Config.HELD_ITEM.FLASHBANG)
    rt:on_intent("caster", { kind = "UseHeldItem" })
    assert.is_near(29.0, vChar.attrs.B_StunEnd, 1e-6)

    host:tick_frames(rt, 90, 1 / 30)
    assert.are.equal(0.0, vChar.attrs.B_StunEnd)
    assert.is_near(6.0, vChar.controller.walkSpeed, 1e-9)
    assert.is_true(vChar.controller.states.Jumping)
    local afterRes = rt:on_intent("victim", { kind = "UseHeldItem" })
    assert.is_true(afterRes.used)
    assert.are.equal("", vChar.attrs.B_HeldItem)
  end)

  it("传送符沿水平朝向瞬移 10m、遇障碍射线截断退回 0.8m 防卡墙出界，附带 0.2s 保护且不覆写更长无敌也不清减速 (R-038)", function()
    local rayHits = {}
    local host = FakeHost.new({
      start_time = 0.0,
      seed = 404,
      raycast_static = function(ox, oy, oz, dx, dy, dz)
        local key = string.format("%.1f,%.1f", ox, oz)
        local fn = rayHits.handler
        if fn then
          return fn(ox, oy, oz, dx, dy, dz, key)
        end
        return nil
      end,
    })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("p1", "Alice")
    rt:on_player_join("caster", "Caster")
    CombatTestHelpers.skip_tutorial(rt, "p1")
    CombatTestHelpers.skip_tutorial(rt, "caster")
    host:set_time(5.0)
    rt:on_step(Config.FIXED_DT)

    local char1 = host:get_character("p1")
    host:set_player_position("p1", 10.0, 2.0, 0.0)
    host:set_player_forward("p1", 0.0, 1.0)

    CombatTestHelpers.gm_give_item(rt, "p1", Config.HELD_ITEM.TELEPORT)
    local res1 = rt:on_intent("p1", { kind = "UseHeldItem", dir = { x = 0, z = 0 } })
    assert.is_true(res1.used)
    assert.are.equal("Teleport", res1.itemId)
    local x1, y1, z1 = host.ports.world.get_player_position("p1")
    assert.is_near(10.0, x1, 1e-9)
    assert.is_near(2.0, y1, 1e-9)
    assert.is_near(10.0, z1, 1e-9)
    assert.is_near(5.2, char1.attrs.B_ProtectedEnd, 1e-9)
    assert.are.equal(0.0, char1.attrs.B_InvulnerableEnd)

    host:set_time(5.1)
    host:set_player_position("caster", 12.0, 2.0, 10.0)
    CombatTestHelpers.gm_give_item(rt, "caster", Config.HELD_ITEM.FLASHBANG)
    rt:on_intent("caster", { kind = "UseHeldItem" })
    assert.are.equal(0.0, char1.attrs.B_StunEnd)

    host:tick_frames(rt, 4, 1 / 30)
    assert.are.equal(0.0, char1.attrs.B_ProtectedEnd)

    local tNow = host.ports.clock.now()
    CombatTestHelpers.gm_give_item(rt, "caster", Config.HELD_ITEM.SNOWBALL)
    rt:on_intent("caster", { kind = "UseHeldItem" })
    assert.is_near(tNow + 10.0, char1.attrs.B_SlowEnd, 1e-6)
    assert.is_near(3.0, char1.controller.walkSpeed, 1e-9)

    rayHits.handler = function(ox, oy, oz)
      return { hit = true, x = ox + 5.0, y = oy, z = oz, distance = 5.0 }
    end
    CombatTestHelpers.gm_give_item(rt, "p1", Config.HELD_ITEM.TELEPORT)
    local res2 = rt:on_intent("p1", { kind = "UseHeldItem", dir = { x = 3.0, z = 0.0 } })
    assert.is_true(res2.used)
    local x2, _, z2 = host.ports.world.get_player_position("p1")
    assert.is_near(14.2, x2, 1e-9)
    assert.is_near(10.0, z2, 1e-9)
    assert.is_near(tNow + Config.TELEPORT_PROTECTED_DURATION, char1.attrs.B_ProtectedEnd, 1e-6)
    assert.is_near(tNow + 10.0, char1.attrs.B_SlowEnd, 1e-6)
    assert.is_near(3.0, char1.controller.walkSpeed, 1e-9)

    host:set_player_position("p1", 96.0, 2.0, 0.0)
    CombatTestHelpers.gm_apply_shield(rt, "p1")
    local expectedInvEnd = host.ports.clock.now() + Config.ITEM_SHIELD_DURATION
    rayHits.handler = function(ox, oy, oz)
      return { hit = true, x = ox + 0.3, y = oy, z = oz, distance = 0.3 }
    end
    CombatTestHelpers.gm_give_item(rt, "p1", Config.HELD_ITEM.TELEPORT)
    local tpInv = rt:on_intent("p1", { kind = "UseHeldItem", dir = { x = 1, z = 0 } })
    assert.is_true(tpInv.used)
    local x3 = host.ports.world.get_player_position("p1")
    assert.is_near(96.0, x3, 1e-9)
    assert.is_near(expectedInvEnd, char1.attrs.B_InvulnerableEnd, 1e-9)
    assert.is_near(host.ports.clock.now() + Config.TELEPORT_PROTECTED_DURATION, char1.attrs.B_ProtectedEnd, 1e-9)
    assert.is_true(StateMatrix.can_attack_others(rt:get_player_snapshot("p1"), host.ports.clock.now()))
    assert.are.equal("shield", char1.fresnel.mode)

    rayHits.handler = nil
    CombatTestHelpers.gm_give_item(rt, "p1", Config.HELD_ITEM.TELEPORT)
    rt:on_intent("p1", { kind = "UseHeldItem", dir = { x = 1, z = 0 } })
    local x4 = host.ports.world.get_player_position("p1")
    assert.is_near(Config.ARENA_HALF_EXTENT - Config.TELEPORT_WALL_BACKOFF, x4, 1e-9)
  end)

  it("完整覆盖状态交互矩阵：无敌(进攻型)/保护独立计时、护盾清保护不吞并时长、眩晕与减速独立计时、阵亡清态 (R-030, R-031)", function()
    local function make_player(uid, state)
      return {
        userId = uid,
        state = state or Config.PLAYER_STATE.ALIVE,
        permStats = { lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 },
        runStats = { lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 },
        stats = Stats.compute(nil, nil, false),
        health = Config.BASE_MAX_HEALTH,
        blades = { 10, 10 },
        invulnerableEnd = 0.0,
        protectedEnd = 0.0,
        stunEnd = 0.0,
        slowEnd = 0.0,
        speedBoostEnd = 0.0,
        heldItem = Config.HELD_ITEM.TELEPORT,
        reforgeEnd = 0.0,
      }
    end

    local pProt = make_player("prot")
    assert.is_false(StateMatrix.can_pickup_loot(nil, 10.0))
    assert.is_true(StateMatrix.can_pickup_loot(pProt, 10.0))
    local protRes = StateMatrix.apply_protected(pProt, 5.0, 10.0)
    assert.is_true(protRes.applied)
    assert.is_near(15.0, protRes.protectedEnd, 1e-9)
    assert.is_true(StateMatrix.is_protected(pProt, 10.0))
    assert.is_false(StateMatrix.is_invulnerable(pProt, 10.0))
    assert.is_false(StateMatrix.can_attack_others(pProt, 10.0))
    assert.is_false(StateMatrix.can_take_damage(pProt, 10.0))
    assert.is_false(StateMatrix.is_blade_durability_immune(pProt, 10.0))
    assert.is_true(StateMatrix.can_move(pProt, 10.0))
    assert.is_true(StateMatrix.can_jump(pProt, 10.0))
    assert.is_true(StateMatrix.can_pickup_loot(pProt, 10.0))
    assert.is_true(StateMatrix.can_use_held_item(pProt, 10.0))
    assert.is_false(StateMatrix.apply_stun(pProt, 3.0, 11.0).applied)
    assert.is_false(StateMatrix.apply_slow(pProt, 10.0, 11.0).applied)
    assert.is_false(StateMatrix.can_take_damage(pProt, 11.0))

    local shieldFromProt = StateMatrix.apply_invulnerable(pProt, 10.0, 11.0)
    assert.is_true(shieldFromProt.applied)
    assert.is_near(21.0, shieldFromProt.invulnerableEnd, 1e-9)
    assert.are.equal(0.0, pProt.protectedEnd)
    assert.is_false(StateMatrix.is_protected(pProt, 11.0))
    assert.is_true(StateMatrix.is_invulnerable(pProt, 11.0))
    assert.is_true(StateMatrix.can_attack_others(pProt, 11.0))
    assert.is_true(StateMatrix.is_blade_durability_immune(pProt, 11.0))
    assert.is_true(StateMatrix.can_pickup_loot(pProt, 11.0))
    assert.is_false(StateMatrix.can_take_damage(pProt, 11.0))

    local sCap = StateMatrix.apply_invulnerable(pProt, 10.0, 11.0)
    assert.is_near(26.0, sCap.invulnerableEnd, 1e-9)
    assert.is_false(StateMatrix.apply_stun(pProt, 3.0, 12.0).applied)
    assert.is_false(StateMatrix.apply_slow(pProt, 10.0, 12.0).applied)
    assert.is_false(StateMatrix.can_take_damage(pProt, 12.0))
    assert.are.equal(Config.BASE_MAX_HEALTH, pProt.health)

    StateMatrix.apply_protected(pProt, 0.2, 12.0)
    assert.is_true(StateMatrix.is_protected(pProt, 12.0))
    assert.is_true(StateMatrix.is_invulnerable(pProt, 12.0))
    assert.is_true(StateMatrix.can_attack_others(pProt, 12.0))
    assert.is_true(StateMatrix.is_blade_durability_immune(pProt, 12.0))

    local pSpawnProt = make_player("spawn_prot")
    pSpawnProt.invulnerableEnd = 22.0
    pSpawnProt.stunEnd = 15.0
    pSpawnProt.slowEnd = 20.0
    pSpawnProt.speedBoostEnd = 25.0
    pSpawnProt.stats = Stats.compute(pSpawnProt.permStats, pSpawnProt.runStats, true, false, true)
    local spawnProtRes = Stats.apply_spawn_protected_state(pSpawnProt, 12.0)
    assert.is_near(17.0, spawnProtRes.protectedEnd, 1e-9)
    assert.are.equal(0.0, pSpawnProt.invulnerableEnd)
    assert.are.equal(0.0, pSpawnProt.stunEnd)
    assert.are.equal(0.0, pSpawnProt.slowEnd)
    assert.are.equal(0.0, pSpawnProt.speedBoostEnd)
    assert.is_near(17.0, pSpawnProt.protectedEnd, 1e-9)
    assert.is_near(Config.BASE_WALK_SPEED, pSpawnProt.stats.walkSpeed, 1e-9)

    local pBoostShield = make_player("boost_shield")
    pBoostShield.protectedEnd = 13.0
    pBoostShield.slowEnd = 20.0
    pBoostShield.stunEnd = 12.0
    Stats.apply_speed_boost_state(pBoostShield, 10.0, 10.0)
    assert.is_near(20.0, pBoostShield.speedBoostEnd, 1e-9)
    assert.is_near(6.0, pBoostShield.stats.walkSpeed, 1e-9)
    Stats.apply_invulnerable_state(pBoostShield, 10.0, 10.0)
    assert.is_near(20.0, pBoostShield.invulnerableEnd, 1e-9)
    assert.are.equal(0.0, pBoostShield.protectedEnd)
    assert.are.equal(0.0, pBoostShield.slowEnd)
    assert.are.equal(0.0, pBoostShield.stunEnd)
    assert.is_near(20.0, pBoostShield.speedBoostEnd, 1e-9)
    assert.is_near(12.0, pBoostShield.stats.walkSpeed, 1e-9)
    Stats.apply_invulnerable_state(pBoostShield, 10.0, 10.0)
    assert.is_near(25.0, pBoostShield.invulnerableEnd, 1e-9)
    pBoostShield.invulnerableEnd = 30.0
    Stats.apply_invulnerable_state(pBoostShield, 10.0, 10.0)
    assert.is_near(30.0, pBoostShield.invulnerableEnd, 1e-9)

    local pRepairCnt = make_player("repair_cnt")
    pRepairCnt.blades = { 0, 0 }
    pRepairCnt.reforgeEnd = 12.0
    local cntRes = Stats.apply_upgrade(pRepairCnt, Config.UPGRADE_TYPE.BLADE_COUNT, 10.0)
    assert.is_true(cntRes.applied)
    assert.are.equal(3, pRepairCnt.stats.bladeCount)
    assert.are.equal(1, cntRes.repairedBladeSlot)
    assert.are.same({ 10, 0, 10 }, pRepairCnt.blades)
    assert.are.equal(0.0, pRepairCnt.reforgeEnd)

    local pRepairHeld = make_player("repair_held")
    pRepairHeld.blades = { 0, 0 }
    pRepairHeld.reforgeEnd = 12.0
    local heldRes = Stats.apply_held_item(pRepairHeld, Config.HELD_ITEM.SPEED_BOOST, { repairOneBlade = true })
    assert.are.equal("SpeedBoost", heldRes.itemId)
    assert.are.equal(1, heldRes.repairedBladeSlot)
    assert.are.same({ 10, 0 }, pRepairHeld.blades)
    assert.are.equal(0.0, pRepairHeld.reforgeEnd)

    local obsoleteRes = Stats.apply_upgrade(pRepairHeld, 7, 10.0)
    assert.is_false(obsoleteRes.applied)

    local pNormal = make_player("norm")
    local pInvA = make_player("invA")
    local pInvB = make_player("invB")
    local pOnlyProt = make_player("onlyProt")
    pInvA.invulnerableEnd = 20.0
    pInvA.protectedEnd = 10.2
    pInvB.invulnerableEnd = 20.0
    pOnlyProt.protectedEnd = 15.0
    assert.is_true(StateMatrix.can_interact_in_pvp(pNormal, pNormal, 10.0))
    assert.is_true(StateMatrix.can_interact_in_pvp(pInvA, pNormal, 10.0))
    assert.is_false(StateMatrix.can_interact_in_pvp(pInvA, pInvB, 10.0))
    assert.is_false(StateMatrix.can_interact_in_pvp(pInvA, pOnlyProt, 10.0))
    assert.is_false(StateMatrix.can_interact_in_pvp(pOnlyProt, pNormal, 10.0))

    assert.is_true(StateMatrix.step_timers(pOnlyProt, 15.0))
    assert.are.equal(0.0, pOnlyProt.protectedEnd)
    assert.is_false(StateMatrix.is_protected(pOnlyProt, 15.0))

    local pCtrl = make_player("ctrl")
    StateMatrix.apply_slow(pCtrl, 10.0, 0.0)
    StateMatrix.apply_stun(pCtrl, 3.0, 0.0)
    assert.is_true(StateMatrix.is_slowed(pCtrl, 1.0))
    assert.is_true(StateMatrix.is_stunned(pCtrl, 1.0))
    assert.are.equal(0.0, StateMatrix.effective_walk_speed(pCtrl, 1.0))
    assert.is_false(StateMatrix.can_jump(pCtrl, 1.0))
    assert.is_false(StateMatrix.can_pickup_loot(pCtrl, 1.0))
    local okUse, whyUse = StateMatrix.can_use_held_item(pCtrl, 1.0)
    assert.is_false(okUse)
    assert.are.equal("stunned", whyUse)

    StateMatrix.step_timers(pCtrl, 3.0)
    assert.is_false(StateMatrix.is_stunned(pCtrl, 3.0))
    assert.is_true(StateMatrix.is_slowed(pCtrl, 3.0))
    assert.is_near(3.0, StateMatrix.effective_walk_speed(pCtrl, 3.0), 1e-9)
    assert.is_true(StateMatrix.can_jump(pCtrl, 3.0))
    assert.is_true(StateMatrix.can_pickup_loot(pCtrl, 3.0))

    StateMatrix.apply_stun(pCtrl, 3.0, 3.5)
    local purifyOut = StateMatrix.apply_invulnerable(pCtrl, 10.0, 4.0)
    assert.is_true(purifyOut.purifiedStun)
    assert.is_true(purifyOut.purifiedSlow)
    assert.is_false(StateMatrix.is_stunned(pCtrl, 4.0))
    assert.is_false(StateMatrix.is_slowed(pCtrl, 4.0))
    assert.is_near(6.0, StateMatrix.effective_walk_speed(pCtrl, 4.0), 1e-9)

    local pVictim = make_player("v")
    pVictim.protectedEnd = 0.0
    StateMatrix.apply_slow(pVictim, 10.0, 0.0)
    StateMatrix.apply_stun(pVictim, 3.0, 0.0)
    assert.is_true(StateMatrix.can_take_damage(pVictim, 1.0))
    assert.is_true(StateMatrix.enter_dead_state(pVictim))
    assert.is_false(StateMatrix.enter_dead_state(pVictim))
    assert.are.equal(Config.PLAYER_STATE.DEAD, pVictim.state)
    assert.are.equal(0, pVictim.health)
    assert.are.equal(0.0, pVictim.stunEnd)
    assert.are.equal(0.0, pVictim.slowEnd)
    assert.are.equal(0.0, pVictim.invulnerableEnd)
    assert.are.equal(0.0, pVictim.protectedEnd)
    assert.is_false(StateMatrix.apply_invulnerable(pVictim, 10.0, 2.0).applied)
    assert.is_false(StateMatrix.apply_protected(pVictim, 5.0, 2.0).applied)
    assert.is_false(StateMatrix.apply_stun(pVictim, 3.0, 2.0).applied)
    assert.is_false(StateMatrix.apply_slow(pVictim, 10.0, 2.0).applied)
    assert.is_false(StateMatrix.can_take_damage(pVictim, 2.0))
    assert.is_false(StateMatrix.can_pickup_loot(pVictim, 2.0))
    local deadUse, deadReason = StateMatrix.can_use_held_item(pVictim, 2.0)
    assert.is_false(deadUse)
    assert.are.equal("dead", deadReason)
  end)

  it("Runtime 端到端：眩晕期间刀阵自转仍可破冰但禁止拾取脚下掉落，眩晕结束后自动拾取且可恢复施法；阵亡后服务端拒收意图 (R-030, R-031)", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 2026 })
    local rt = Runtime.new(host.ports)

    local rareIce = CombatTestHelpers.find_or_spawn_ice(host, rt, {
      kind = "rare",
      rewardKind = "upgrade",
      rewardId = "blade_level",
    })

    rt:on_player_join("prep", "Prep")
    CombatTestHelpers.skip_tutorial(rt, "prep")
    host:set_player_position("prep", rareIce.x - 2.0, rareIce.y, rareIce.z)
    while host:get_ice_blocks()[rareIce.id].hp > 10 do
      host:tick_frames(rt, 1, 1 / 30)
    end
    rt:on_player_leave("prep")
    assert.are.equal(10, host:get_ice_blocks()[rareIce.id].hp)

    rt:on_player_join("caster", "Caster")
    rt:on_player_join("hero", "Hero")
    CombatTestHelpers.skip_tutorial(rt, "caster")
    CombatTestHelpers.skip_tutorial(rt, "hero")
    host:set_time(host.ports.clock.now() + 5.0)
    rt:on_step(Config.FIXED_DT)

    local hChar = host:get_character("hero")
    CombatTestHelpers.damage_player_to(host, rt, "hero", 60)
    CombatTestHelpers.gm_give_item(rt, "hero", Config.HELD_ITEM.POTION)
    local alphaRare = math.asin(Config.ICE_RARE_BLOCK_RADIUS / 2.0)
    local heroBladeAng = Geometry.base_angle(CombatTestHelpers.get_anchor(host, "hero"), host.ports.clock.now()) + alphaRare + 0.30
    host:set_player_position("hero", rareIce.x - 2.0 * math.cos(heroBladeAng), rareIce.y, rareIce.z - 2.0 * math.sin(heroBladeAng))
    host:set_player_position("caster", rareIce.x, rareIce.y, rareIce.z + 5.0)

    CombatTestHelpers.gm_give_item(rt, "caster", Config.HELD_ITEM.SNOWBALL)
    rt:on_intent("caster", { kind = "UseHeldItem" })
    CombatTestHelpers.gm_give_item(rt, "caster", Config.HELD_ITEM.FLASHBANG)
    rt:on_intent("caster", { kind = "UseHeldItem" })
    assert.are.equal(0.0, hChar.controller.walkSpeed)
    assert.is_false(hChar.controller.states.Jumping)
    assert.is_false(hChar.controller.states.EggyRoll)
    assert.is_false(hChar.controller.states.EggyRush)

    local existingDropIds = {}
    for id in pairs(host:get_world_drops()) do
      existingDropIds[id] = true
    end

    local thetaBefore = Geometry.base_angle(CombatTestHelpers.get_anchor(host, "hero"), host.ports.clock.now())
    local steps = 0
    while host:get_ice_blocks()[rareIce.id] and steps < 45 do
      steps = steps + 1
      host:tick_frames(rt, 1, 1 / 30)
    end
    local thetaAfter = Geometry.base_angle(CombatTestHelpers.get_anchor(host, "hero"), host.ports.clock.now())
    assert.is_true(steps > 0 and steps <= 45)
    assert.is_true(Geometry.angle_diff(thetaBefore, thetaAfter) > 0.04)
    assert.is_nil(host:get_ice_blocks()[rareIce.id])

    local lvDrop = nil
    for id, d in pairs(host:get_world_drops()) do
      if not existingDropIds[id] then
        lvDrop = d
        break
      end
    end
    assert.is_not_nil(lvDrop)
    assert.are.equal("blade_level", lvDrop.rewardId)
    host:tick_frames(rt, 15, 1 / 30)
    host:set_player_position("hero", lvDrop.x, lvDrop.y, lvDrop.z)
    host:tick_frames(rt, 5, 1 / 30)

    assert.is_not_nil(host:get_world_drops()[lvDrop.id])
    assert.are.equal(Config.BASE_LEVEL, rt:get_player_snapshot("hero").stats.bladeLevel)
    assert.is_true(hChar.attrs.B_StunEnd > host.ports.clock.now())
    assert.is_true(hChar.attrs.B_SlowEnd > host.ports.clock.now())
    assert.are.equal(0.0, hChar.controller.walkSpeed)
    assert.is_false(hChar.controller.states.Jumping)
    assert.is_false(hChar.controller.states.EggyRoll)
    assert.is_false(hChar.controller.states.EggyRush)
    local blockedUse = rt:on_intent("hero", { kind = "UseHeldItem" })
    assert.is_false(blockedUse.used)
    assert.are.equal("stunned", blockedUse.reason)

    local remainStun = math.max(0.0, hChar.attrs.B_StunEnd - host.ports.clock.now())
    local waitFrames = math.ceil(remainStun * 30) + 2
    host:tick_frames(rt, waitFrames, 1 / 30)

    assert.is_nil(host:get_world_drops()[lvDrop.id])
    assert.are.equal(1, rt:get_player_snapshot("hero").stats.bladeLevel)
    assert.are.equal(0.0, hChar.attrs.B_StunEnd)
    assert.is_true(hChar.controller.states.Jumping)
    assert.is_true(hChar.controller.states.EggyRoll)
    assert.is_true(hChar.controller.states.EggyRush)
    assert.is_true(rt:on_intent("hero", { kind = "UseHeldItem" }).used)

    CombatTestHelpers.gm_give_item(rt, "hero", Config.HELD_ITEM.TELEPORT)
    CombatTestHelpers.gm_kill_self(rt, "hero")
    assert.is_false(hChar.controller.states.EggyRush)
    local deadRes = rt:on_intent("hero", { kind = "UseHeldItem" })
    assert.is_false(deadRes.used)
    assert.are.equal("dead", deadRes.reason)
  end)

  it("客户端渲染头顶道具挂件池化复用、眩晕/减速菲涅尔反馈与 HUD 主动释放拦截 (R-035)", function()
    local MemoryWorldFxAdapter = require("tests.support.memory_world_fx_adapter")
    local cHost = MemoryWorldFxAdapter.new({ start_time = 1.0 })
    local createdHeld = cHost:get_held_units()
    local fresnelCalls = cHost:get_fresnel_calls()

    local renderer = BladeRenderer.new(cHost)
    local snap = {
      userId = "p1",
      x = 5.0,
      y = 2.0,
      z = 0.0,
      attrs = {
        B_State = Config.PLAYER_STATE.ALIVE,
        B_AnchorTime = 0.0,
        B_AnchorTheta = 0.0,
        B_Omega = math.rad(90),
        B_Count = 0,
        B_Len = 3.0,
        B_Level = 1,
        B_Mask = 0,
        B_InvulnerableEnd = 0.0,
        B_StunEnd = 4.0,
        B_SlowEnd = 10.0,
        B_HeldItem = "Snowball",
        B_IsLeader = false,
      },
    }
    cHost:set_snapshots({ snap })

    renderer:on_frame()
    assert.are.equal(1, #createdHeld)
    assert.is_true(createdHeld[1].visible)
    assert.are.equal("Snowball", createdHeld[1].itemId)
    assert.is_true(createdHeld[1].y > snap.y)
    assert.are.equal("stun", fresnelCalls[#fresnelCalls].mode)

    cHost:set_time(5.0)
    snap.attrs.B_HeldItem = "Potion"
    renderer:on_frame()
    assert.are.equal(2, #createdHeld)
    assert.is_false(createdHeld[1].visible)
    assert.is_true(createdHeld[2].visible)
    assert.are.equal("Potion", createdHeld[2].itemId)
    assert.are.equal("slow", fresnelCalls[#fresnelCalls].mode)

    cHost:set_time(6.0)
    snap.attrs.B_HeldItem = "Snowball"
    renderer:on_frame()
    assert.are.equal(2, #createdHeld)
    assert.is_true(createdHeld[1].visible)
    assert.is_false(createdHeld[2].visible)
    assert.are.equal("Snowball", createdHeld[1].itemId)

    cHost:set_time(11.0)
    snap.attrs.B_HeldItem = ""
    renderer:on_frame()
    assert.is_false(createdHeld[1].visible)
    assert.is_false(createdHeld[2].visible)
    assert.are.equal("none", fresnelCalls[#fresnelCalls].mode)

    local HudTestHelpers = require("tests.support.hud_test_helpers")
    local sentIntents = {}
    local tips = {}
    local hud = HudController.new({
      localUserId = "p1",
      on_command = function(cmd)
        if cmd.kind == "send_intent" then
          sentIntents[#sentIntents + 1] = cmd.payload
          return true
        elseif cmd.kind == "show_action_tip" and cmd.msg then
          tips[#tips + 1] = cmd.msg
        end
      end,
      on_fx_batch = HudTestHelpers.make_fx_tip_batch(tips, { asString = true }),
    })

    hud:on_state_message(Protocol.build_hud_payload({
      state = Config.PLAYER_STATE.ALIVE,
      stats = Stats.compute(nil, nil, true),
      blades = { 10, 10, 10 },
      health = 100,
      invulnerableEnd = 0.0,
      stunEnd = 14.0,
      slowEnd = 20.0,
      heldItem = "Teleport",
      killCount = 0,
    }, 11.0))
    local stunStatus = hud.signals.hudStats:now()
    assert.is_true(stunStatus.isStunned)
    assert.is_true(stunStatus.isSlowed)
    assert.is_false(stunStatus.canUseHeldItem)

    local okStun, errStun = hud:request_use_held_item()
    assert.is_false(okStun)
    assert.are.equal("stunned", errStun)
    assert.are.equal(0, #sentIntents)
    assert.is_true(#tips >= 1)

    hud:on_state_message(Protocol.build_hud_payload({
      state = Config.PLAYER_STATE.ALIVE,
      stats = Stats.compute(nil, nil, true),
      blades = { 10, 10, 10 },
      health = 100,
      invulnerableEnd = 0.0,
      stunEnd = 0.0,
      slowEnd = 20.0,
      heldItem = "Teleport",
      killCount = 0,
    }, 15.0))
    local okCast = hud:request_use_held_item({ x = 0, z = -1 })
    assert.is_true(okCast)
    assert.are.equal(1, #sentIntents)
    assert.are.equal("UseHeldItem", sentIntents[1].kind)
    assert.same({ x = 0, z = -1 }, sentIntents[1].dir)

    hud:on_fx_message({
      events = {
        { type = "ice_break", killerId = "p1", rewardKind = "held", rewardId = "Potion", replacedHeldItem = "Snowball" },
        { type = "control_applied", controlKind = "stun", targetId = "p1", casterId = "p2", duration = 3.0 },
        { type = "held_item_used", casterId = "p1", itemId = "Potion", healAmount = 40 },
      },
    })
    assert.is_true(#tips >= 3)
    for i = 1, #tips do
      assert.is_nil(tostring(tips[i]):find("破冰", 1, true))
    end
  end)

  it("Host 绑定 Blade100_Intent.OnServerEvent 并使用 GetPivot.LookVector 与过滤冰块的射线执行传送符位移", function()
    local lastRaycastParams = nil
    local _, driver = HostTestEnv.create({
      startTime = 10.0,
      raycast = function(origin, _, params)
        lastRaycastParams = params
        return {
          Position = { x = origin.x, y = origin.y, z = origin.z - 6.0 },
          Distance = 6.0,
        }
      end,
    })

    local started = driver.start_host()
    local player, char = driver.add_player("u1", "P1")
    started.runtime:on_intent("u1", { kind = Config.INTENT_KIND.SKIP_TUTORIAL })
    started.host.world.upsert_ice_block("ice_1", "normal", 3, 2, -20, 30, 30)
    char.pos = { x = 0, y = 2, z = -20 }
    CombatTestHelpers.gm_give_item(started.runtime, "u1", Config.HELD_ITEM.TELEPORT)

    driver.get_remote_event(Config.EVENTS.INTENT).OnServerEvent:Fire(player, { kind = "UseHeldItem" })

    assert.is_near(0.0, char.pos.x, 1e-9)
    assert.is_near(-25.2, char.pos.z, 1e-9)
    assert.are.equal("", char.attrs.B_HeldItem)
    assert.are.equal(2, #lastRaycastParams.FilterDescendantsInstances)
  end)

  it("冰雪球广播的 control_applied 附带目标世界坐标 (x, y, z)，且施法者 slowEnd==0、walkSpeed 不变", function()
    local host = FakeHost.new({ start_time = 10.0, seed = 505 })
    local rt = Runtime.new(host.ports, { aiEnabled = true, targetPopulation = 3, maxBots = 1 })

    rt:on_player_join("caster", "Caster")
    rt:on_player_join("enemy_1", "Enemy1")
    CombatTestHelpers.skip_tutorial(rt, "caster")
    CombatTestHelpers.skip_tutorial(rt, "enemy_1")
    local botUid = CombatTestHelpers.spawn_ai_bot(host, rt)
    assert.is_not_nil(botUid)

    host:set_time(host.ports.clock.now() + 6.0)
    rt:on_step(Config.FIXED_DT)

    host:set_player_position("caster", 2.0, 2.0, 3.0)
    host:set_player_position("enemy_1", 14.5, 2.5, -6.0)
    host:set_player_position(botUid, -8.0, 3.0, 9.5)

    local casterSpeedBefore = host:get_character("caster").controller.walkSpeed
    CombatTestHelpers.gm_give_item(rt, "caster", Config.HELD_ITEM.SNOWBALL)
    local res = rt:on_intent("caster", { kind = "UseHeldItem" })

    assert.is_true(res.used)
    assert.are.equal(0.0, rt:get_player_snapshot("caster").slowEnd)
    assert.are.equal(0.0, host:get_character("caster").attrs.B_SlowEnd)
    assert.is_near(casterSpeedBefore, host:get_character("caster").controller.walkSpeed, 1e-9)

    local batches = host:get_fx_batches()
    local lastBatch = batches[#batches]
    assert.is_table(lastBatch)

    local controlByTarget = {}
    for _, ev in ipairs(lastBatch) do
      if ev.type == "control_applied" then
        controlByTarget[ev.targetId] = ev
      end
    end

    assert.is_nil(controlByTarget["caster"])
    assert.is_not_nil(controlByTarget["enemy_1"])
    assert.are.equal("slow", controlByTarget["enemy_1"].controlKind)
    assert.is_near(14.5, controlByTarget["enemy_1"].x, 1e-9)
    assert.is_near(2.5, controlByTarget["enemy_1"].y, 1e-9)
    assert.is_near(-6.0, controlByTarget["enemy_1"].z, 1e-9)

    assert.is_not_nil(controlByTarget[botUid])
    assert.are.equal("slow", controlByTarget[botUid].controlKind)
    assert.is_near(-8.0, controlByTarget[botUid].x, 1e-9)
    assert.is_near(3.0, controlByTarget[botUid].y, 1e-9)
    assert.is_near(9.5, controlByTarget[botUid].z, 1e-9)
  end)

  it("AOE 道具垂直截断：L1/L2 释放冰雪球与震撼弹仅命中同层 |ΔY|<=3.0m 敌方，跨层 L0 水平重合不受控 (#69)", function()
    local host = FakeHost.new({ start_time = 30.0, seed = 6901 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("caster", "Caster")
    rt:on_player_join("same_l1", "SameL1")
    rt:on_player_join("edge_y", "EdgeY")
    rt:on_player_join("below_l0", "BelowL0")
    rt:on_player_join("above_l2", "AboveL2")
    CombatTestHelpers.skip_tutorial(rt, "caster")
    CombatTestHelpers.skip_tutorial(rt, "same_l1")
    CombatTestHelpers.skip_tutorial(rt, "edge_y")
    CombatTestHelpers.skip_tutorial(rt, "below_l0")
    CombatTestHelpers.skip_tutorial(rt, "above_l2")

    host:set_time(36.0)
    rt:on_step(Config.FIXED_DT)

    host:set_player_position("caster", 20.0, SpatialTopology.L1_Y, 0.0)
    host:set_player_position("same_l1", 28.0, SpatialTopology.L1_Y, 0.0)
    host:set_player_position("edge_y", 22.0, SpatialTopology.L1_Y - 3.0, 0.0)
    host:set_player_position("below_l0", 20.0, SpatialTopology.L0_Y, 0.0)
    host:set_player_position("above_l2", 20.0, SpatialTopology.L2_Y, 0.0)

    CombatTestHelpers.gm_give_item(rt, "caster", Config.HELD_ITEM.SNOWBALL)
    local snowRes = rt:on_intent("caster", { kind = "UseHeldItem" })
    assert.is_true(snowRes.used)
    assert.are.equal("Snowball", snowRes.itemId)

    assert.is_near(46.0, host:get_character("same_l1").attrs.B_SlowEnd, 1e-9)
    assert.is_near(3.0, host:get_character("same_l1").controller.walkSpeed, 1e-9)
    assert.is_near(46.0, host:get_character("edge_y").attrs.B_SlowEnd, 1e-9)
    assert.are.equal(0.0, host:get_character("below_l0").attrs.B_SlowEnd)
    assert.is_near(6.0, host:get_character("below_l0").controller.walkSpeed, 1e-9)
    assert.are.equal(0.0, host:get_character("above_l2").attrs.B_SlowEnd)

    host:set_player_position("caster", 0.0, SpatialTopology.L2_Y, 0.0)
    host:set_player_position("above_l2", 3.5, SpatialTopology.L2_Y, 3.5)
    host:set_player_position("same_l1", 0.0, SpatialTopology.L1_Y, 0.0)
    host:set_player_position("below_l0", 0.0, SpatialTopology.L0_Y, 0.0)

    CombatTestHelpers.gm_give_item(rt, "caster", Config.HELD_ITEM.FLASHBANG)
    local flashRes = rt:on_intent("caster", { kind = "UseHeldItem" })
    assert.is_true(flashRes.used)
    assert.are.equal("Flashbang", flashRes.itemId)

    assert.is_near(39.0, host:get_character("above_l2").attrs.B_StunEnd, 1e-9)
    assert.are.equal(0.0, host:get_character("above_l2").controller.walkSpeed)
    assert.are.equal(0.0, host:get_character("same_l1").attrs.B_StunEnd)
    assert.are.equal(0.0, host:get_character("below_l0").attrs.B_StunEnd)
  end)

  it("传送符面向 7.5m-8.5m 悬空断隙完整前进 10.0m 越过断隙并获得 0.2s 落地保护 (#69)", function()
    local host = FakeHost.new({ start_time = 10.0, seed = 6902 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("p1", "GapRunner")
    CombatTestHelpers.skip_tutorial(rt, "p1")
    host:set_time(16.0)
    rt:on_step(Config.FIXED_DT)

    local char1 = host:get_character("p1")

    host:set_player_position("p1", -6.0, SpatialTopology.L2_Y, 0.0)
    CombatTestHelpers.gm_give_item(rt, "p1", Config.HELD_ITEM.TELEPORT)
    local res = rt:on_intent("p1", { kind = "UseHeldItem", dir = { x = -1.0, z = 0.0 } })

    assert.is_true(res.used)
    assert.are.equal("Teleport", res.itemId)
    assert.is_false(res.blocked)
    assert.is_near(Config.TELEPORT_DISTANCE, res.travel, 1e-9)

    local x1, y1, z1 = host.ports.world.get_player_position("p1")
    assert.is_near(-16.0, x1, 1e-9)
    assert.is_near(SpatialTopology.L2_Y, y1, 1e-9)
    assert.is_near(0.0, z1, 1e-9)
    assert.is_near(16.0 + Config.TELEPORT_PROTECTED_DURATION, char1.attrs.B_ProtectedEnd, 1e-9)
    assert.are.equal(0.0, char1.attrs.B_InvulnerableEnd)
  end)

  it("传送符静态障碍安全校验：撞向中央核心、SE 粗柱或 200m 边界均提前 0.8m 停在障碍外侧，零穿墙零卡核零出界 (#69)", function()
    local tx1, ty1, tz1, blocked1, travel1 = StateMatrix.compute_teleport_target(
      -10.0, 0.0, 0.0, 1.0, 0.0, nil
    )
    assert.is_true(blocked1)
    assert.is_near(-6.8, tx1, 1e-9)
    assert.is_near(0.0, ty1, 1e-9)
    assert.is_near(0.0, tz1, 1e-9)
    assert.is_near(3.2, travel1, 1e-9)
    assert.is_false(SpatialTopology.is_point_blocked(tx1, ty1, tz1, 0.0))

    local tx2, ty2, tz2, blocked2, travel2 = StateMatrix.compute_teleport_target(
      40.0, 1.0, 46.5, 1.0, 0.0, nil
    )
    assert.is_true(blocked2)
    assert.is_near(43.75 - Config.TELEPORT_WALL_BACKOFF, tx2, 1e-9)
    assert.is_near(46.5, tz2, 1e-9)
    assert.is_near(43.75 - 40.0 - Config.TELEPORT_WALL_BACKOFF, travel2, 1e-9)
    assert.is_false(SpatialTopology.is_point_blocked(tx2, ty2, tz2, 0.0))

    local tx3, _, tz3, blocked3 = StateMatrix.compute_teleport_target(
      -10.0, 0.0, 0.0, 1.0, 0.0,
      function(ox, oy, oz)
        return { hit = true, x = ox + 2.0, y = oy, z = oz, distance = 2.0 }
      end
    )
    assert.is_true(blocked3)
    assert.is_near(-8.8, tx3, 1e-9)
    assert.is_near(0.0, tz3, 1e-9)
    assert.is_false(SpatialTopology.is_point_blocked(tx3, 0.0, tz3, 0.0))

    local tx4, _, tz4, blocked4 = StateMatrix.compute_teleport_target(
      95.0, 0.0, 0.0, 1.0, 0.0, nil
    )
    assert.is_true(blocked4)
    assert.is_near(SpatialTopology.ARENA_HALF_EXTENT - Config.TELEPORT_WALL_BACKOFF, tx4, 1e-9)
    assert.is_near(0.0, tz4, 1e-9)

    local tx5, _, tz5, blocked5 = StateMatrix.compute_teleport_target(
      0.0, 0.0, -96.0, 0.0, -1.0, nil
    )
    assert.is_true(blocked5)
    assert.is_near(0.0, tx5, 1e-9)
    assert.is_near(-(SpatialTopology.ARENA_HALF_EXTENT - Config.TELEPORT_WALL_BACKOFF), tz5, 1e-9)
  end)

  it("Runtime 端到端：眩晕期间刀阵自转可正常拼刀并伤害对手，同时维持禁移禁跳禁滚动禁施法", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 2027 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("caster", "Caster")
    rt:on_player_join("stunned", "Stunned")
    rt:on_player_join("enemy", "Enemy")
    CombatTestHelpers.skip_tutorial(rt, "caster")
    CombatTestHelpers.skip_tutorial(rt, "stunned")
    CombatTestHelpers.skip_tutorial(rt, "enemy")
    host:set_player_position("caster", 160.0, 2.0, 160.0)
    host:set_player_position("stunned", -160.0, 2.0, -160.0)
    host:set_player_position("enemy", 160.0, 2.0, -160.0)
    host:set_time(5.5)
    rt:on_step(Config.FIXED_DT)

    assert.is_true(rt:on_gm_command("stunned", { action = "upgrade_stat", stat = "lv" }, true).ok)
    assert.is_true(rt:on_gm_command("stunned", { action = "upgrade_stat", stat = "cnt" }, true).ok)
    assert.is_true(rt:on_gm_command("stunned", { action = "upgrade_stat", stat = "cnt" }, true).ok)
    assert.is_true(rt:on_gm_command("stunned", { action = "upgrade_stat", stat = "spd" }, true).ok)
    assert.is_true(rt:on_gm_command("enemy", { action = "upgrade_stat", stat = "cnt" }, true).ok)
    assert.is_true(rt:on_gm_command("enemy", { action = "upgrade_stat", stat = "cnt" }, true).ok)
    assert.is_true(rt:on_gm_command("stunned", { action = "give_held_item", itemId = Config.HELD_ITEM.POTION }, true).ok)
    assert.same({ 20, 20, 20, 20 }, rt:get_player_snapshot("stunned").blades)
    assert.same({ 10, 10, 10, 10 }, rt:get_player_snapshot("enemy").blades)

    local cx, cy, cz = 20.0, 2.0, 20.0
    host:set_player_position("stunned", cx, cy, cz)
    host:set_player_position("caster", cx, cy, cz + 8.0)
    CombatTestHelpers.gm_give_item(rt, "caster", Config.HELD_ITEM.FLASHBANG)
    assert.is_true(rt:on_intent("caster", { kind = "UseHeldItem" }).used)
    host:set_player_position("caster", 160.0, 2.0, 160.0)

    local sChar = host:get_character("stunned")
    assert.is_true(sChar.attrs.B_StunEnd > host.ports.clock.now())
    assert.are.equal(0.0, sChar.controller.walkSpeed)
    assert.is_false(sChar.controller.states.Jumping)
    assert.is_false(sChar.controller.states.EggyRoll)
    assert.is_false(sChar.controller.states.EggyRush)
    assert.is_false(rt:on_intent("stunned", { kind = "UseHeldItem" }).used)

    local stunStart = host.ports.clock.now()
    host:set_player_position("enemy", cx + 2.4, cy, cz)
    local clashed = false
    for _ = 1, 60 do
      host:tick_frames(rt, 1, 1 / 30)
      local enemySnap = rt:get_player_snapshot("enemy")
      local stunnedSnap = rt:get_player_snapshot("stunned")
      local enemyTotalDur = 0
      for i = 1, enemySnap.stats.bladeCount do
        enemyTotalDur = enemyTotalDur + (enemySnap.blades[i] or 0)
      end
      local stunnedTotalDur = 0
      for i = 1, stunnedSnap.stats.bladeCount do
        stunnedTotalDur = stunnedTotalDur + (stunnedSnap.blades[i] or 0)
      end
      if enemyTotalDur < 40 and stunnedTotalDur < 80 then
        clashed = true
        break
      end
    end
    assert.is_true(clashed)
    assert.is_true(sChar.attrs.B_StunEnd > host.ports.clock.now())
    assert.is_true(host.ports.clock.now() - stunStart < 2.5)

    local hpBefore = rt:get_player_snapshot("enemy").health
    host:set_player_position("enemy", cx + 2.0, cy, cz)
    local damaged = false
    for _ = 1, 30 do
      host:tick_frames(rt, 1, 1 / 30)
      if rt:get_player_snapshot("enemy").health < hpBefore then
        damaged = true
        break
      end
    end

    assert.is_true(damaged)
    assert.is_true(sChar.attrs.B_StunEnd > host.ports.clock.now())
  end)

  it("Runtime 端到端：减速期间仅移速降为 50%，不降转速、不禁用跳跃/滚动/前扑/道具释放与拾取掉落物，重复命中仅刷新时长不叠乘", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 2028 })
    local rt = Runtime.new(host.ports)

    local ice = CombatTestHelpers.find_or_spawn_ice(host, rt, {
      kind = "normal",
      rewardKind = "upgrade",
      rewardId = "blade_count",
    })

    local existingDrops = {}
    for id in pairs(host:get_world_drops()) do
      existingDrops[id] = true
    end

    rt:on_player_join("breaker", "Breaker")
    CombatTestHelpers.skip_tutorial(rt, "breaker")
    host:set_player_position("breaker", ice.x - 2.0, ice.y, ice.z)
    while host:get_ice_blocks()[ice.id] do
      host:tick_frames(rt, 6, 1 / 30)
    end
    rt:on_player_leave("breaker")
    local dropId, drop = nil, nil
    for id, d in pairs(host:get_world_drops()) do
      if not existingDrops[id] then
        dropId, drop = id, d
        break
      end
    end
    assert.is_not_nil(drop)

    rt:on_player_join("caster", "Caster")
    rt:on_player_join("hero", "Hero")
    CombatTestHelpers.skip_tutorial(rt, "caster")
    CombatTestHelpers.skip_tutorial(rt, "hero")
    host:set_player_position("caster", 160.0, 2.0, 160.0)
    host:set_player_position("hero", -160.0, 2.0, -160.0)
    host:set_time(host.ports.clock.now() + 5.5)
    rt:on_step(Config.FIXED_DT)

    local hChar = host:get_character("hero")
    assert.is_true(rt:on_gm_command("hero", { action = "upgrade_stat", stat = "spd" }, true).ok)
    CombatTestHelpers.damage_player_to(host, rt, "hero", 50)
    assert.is_true(rt:on_gm_command("hero", { action = "give_held_item", itemId = Config.HELD_ITEM.POTION }, true).ok)

    local baseWalkSpeed = hChar.controller.walkSpeed
    local baseOmega = hChar.attrs.B_Omega
    assert.is_near(6.0, baseWalkSpeed, 1e-9)
    assert.is_near(math.rad(Config.BASE_BLADE_SPEED_DEG + Config.STEP_BLADE_SPEED_DEG), baseOmega, 1e-9)

    host:set_player_position("hero", drop.x + 12.0, drop.y, drop.z)
    host:set_player_position("caster", drop.x + 18.0, drop.y, drop.z)
    CombatTestHelpers.gm_give_item(rt, "caster", Config.HELD_ITEM.SNOWBALL)
    local tFirstSlow = host.ports.clock.now()
    assert.is_true(rt:on_intent("caster", { kind = "UseHeldItem" }).used)

    assert.is_near(tFirstSlow + Config.SNOWBALL_DURATION, hChar.attrs.B_SlowEnd, 1e-9)
    assert.is_near(baseWalkSpeed * 0.5, hChar.controller.walkSpeed, 1e-9)
    assert.is_near(baseOmega, hChar.attrs.B_Omega, 1e-9)
    assert.is_true(hChar.controller.states.Jumping)
    assert.is_true(hChar.controller.states.EggyRoll)
    assert.is_true(hChar.controller.states.EggyRush)

    local useRes = rt:on_intent("hero", { kind = "UseHeldItem" })
    assert.is_true(useRes.used)
    assert.are.equal("Potion", useRes.itemId)
    assert.are.equal(Config.BASE_MAX_HEALTH, hChar.controller.health)
    assert.are.equal("", hChar.attrs.B_HeldItem)

    host:set_player_position("hero", drop.x, drop.y, drop.z)
    host:tick_frames(rt, 1, 1 / 30)
    assert.is_nil(host:get_world_drops()[dropId])
    assert.are.equal(3, rt:get_player_snapshot("hero").stats.bladeCount)

    host:tick_frames(rt, 60, 1 / 30)
    local tSecondSlow = host.ports.clock.now()
    CombatTestHelpers.gm_give_item(rt, "caster", Config.HELD_ITEM.SNOWBALL)
    assert.is_true(rt:on_intent("caster", { kind = "UseHeldItem" }).used)
    assert.is_near(tSecondSlow + Config.SNOWBALL_DURATION, hChar.attrs.B_SlowEnd, 1e-6)
    assert.is_near(baseWalkSpeed * 0.5, hChar.controller.walkSpeed, 1e-9)
    assert.is_near(baseOmega, hChar.attrs.B_Omega, 1e-9)
    assert.is_true(hChar.controller.states.Jumping)
    assert.is_true(hChar.controller.states.EggyRoll)
    assert.is_true(hChar.controller.states.EggyRush)

    host:tick_frames(rt, 305, 1 / 30)
    assert.are.equal(0.0, hChar.attrs.B_SlowEnd)
    assert.is_near(baseWalkSpeed, hChar.controller.walkSpeed, 1e-9)
  end)
end)
