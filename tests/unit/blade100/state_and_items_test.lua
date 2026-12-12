local FakeHost = require("tests.support.fake_host")
local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
local SpatialTopology = require("common.kernel.api").SpatialTopology
local Protocol = require("common.protocol.api").Protocol
local Stats = require("common.kernel.api").Stats
local StateMatrix = require("server.core.api").StateMatrix
local Runtime = require("server.app.api").Runtime
local SeHost = require("server.app.api").SeHost
local BladeRenderer = require("client.world_fx.api").BladeRenderer
local HudController = require("client.hud.api").HudController
local ClientInit = require("client.app.api").Bootstrap

describe("blade100 held items & 5x5 state matrix", function()
  it("持有道具最多 1 种、覆盖替换不回刀，恢复药回满血与全刀且满状态可消耗释放 (R-035, R-039, R-013)", function()
    local host = FakeHost.new({ start_time = 10.0, seed = 101 })
    local rt = Runtime.new(host)

    rt:on_player_join("p1", "Alice")
    local p1 = rt:get_player("p1")
    local char1 = host:get_character("p1")

    p1.health = 45
    p1.blades[2] = 0
    p1.reforgeEnd = 20.0
    rt:_sync_player(p1, host.now())
    assert.are.equal(1, char1.attrs.B_Mask)

    Stats.apply_held_item(p1, Config.HELD_ITEM.TELEPORT)
    rt:_sync_player(p1, host.now())
    assert.are.equal("Teleport", char1.attrs.B_HeldItem)
    assert.are.equal(1, char1.attrs.B_Mask)

    local replaceOut = Stats.apply_held_item(p1, Config.HELD_ITEM.POTION)
    rt:_sync_player(p1, host.now())
    assert.are.equal("Teleport", replaceOut.replaced)
    assert.are.equal("Potion", char1.attrs.B_HeldItem)
    assert.are.equal(1, char1.attrs.B_Mask)
    assert.are.equal(45, char1.controller.health)

    local res = rt:on_intent("p1", { kind = "UseHeldItem" })
    assert.is_true(res.used)
    assert.are.equal("Potion", res.itemId)
    assert.are.equal("", char1.attrs.B_HeldItem)
    assert.are.equal(100, char1.controller.health)
    assert.are.equal(3, char1.attrs.B_Mask)
    assert.same({ 10, 10 }, p1.blades)
    assert.are.equal(0.0, char1.attrs.B_ReforgeEnd)

    Stats.apply_held_item(p1, Config.HELD_ITEM.POTION)
    rt:_sync_player(p1, host.now())
    local fullRes = rt:on_intent("p1", { kind = "UseHeldItem" })
    assert.is_true(fullRes.used)
    assert.are.equal("", char1.attrs.B_HeldItem)

    local emptyRes = rt:on_intent("p1", { kind = "UseHeldItem" })
    assert.is_false(emptyRes.used)
    assert.are.equal("no_held_item", emptyRes.reason)
  end)

  it("冰雪球对 <=30m 内其他非无敌存活玩家施加 10s 独立 0.5x 减速（满速降至 8.4 m/s），不伤己、不叠乘、重复仅刷新 (R-036)", function()
    local host = FakeHost.new({ start_time = 10.0, seed = 202 })
    local rt = Runtime.new(host)

    rt:on_player_join("caster", "Caster")
    rt:on_player_join("near", "Near")
    rt:on_player_join("edge", "Edge")
    rt:on_player_join("far", "Far")
    rt:on_player_join("shielded", "Shielded")

    host:set_time(15.0)
    rt:on_step(Config.FIXED_DT)
    local pShielded = rt:get_player("shielded")
    pShielded.invulnerableEnd = 25.0
    rt:_sync_player(pShielded, 15.0)

    local pNear = rt:get_player("near")
    for _ = 1, 9 do
      Stats.apply_upgrade(pNear, Config.UPGRADE_TYPE.WALK_SPEED, 15.0)
    end
    rt:_sync_player(pNear, 15.0)
    assert.is_near(16.8, host:get_character("near").controller.walkSpeed, 1e-9)

    host:set_player_position("caster", 0.0, 2.0, 0.0)
    host:set_player_position("near", 10.0, 2.0, 0.0)
    host:set_player_position("edge", 30.0, 2.0, 0.0)
    host:set_player_position("far", 30.1, 2.0, 0.0)
    host:set_player_position("shielded", 5.0, 2.0, 0.0)

    local pCaster = rt:get_player("caster")
    Stats.apply_held_item(pCaster, Config.HELD_ITEM.SNOWBALL)
    local res = rt:on_intent("caster", { kind = "UseHeldItem" })

    assert.is_true(res.used)
    assert.are.equal("Snowball", res.itemId)
    assert.are.equal("", host:get_character("caster").attrs.B_HeldItem)
    assert.are.equal(0.0, host:get_character("caster").attrs.B_SlowEnd)
    assert.is_near(6.0, host:get_character("caster").controller.walkSpeed, 1e-9)
    assert.is_near(25.0, host:get_character("near").attrs.B_SlowEnd, 1e-9)
    assert.is_near(8.4, host:get_character("near").controller.walkSpeed, 1e-9)
    assert.is_near(25.0, host:get_character("edge").attrs.B_SlowEnd, 1e-9)
    assert.is_near(3.0, host:get_character("edge").controller.walkSpeed, 1e-9)
    assert.are.equal(0.0, host:get_character("far").attrs.B_SlowEnd)
    assert.is_near(6.0, host:get_character("far").controller.walkSpeed, 1e-9)
    assert.are.equal(0.0, host:get_character("shielded").attrs.B_SlowEnd)

    host:tick_frames(rt, 60, 1 / 30)
    Stats.apply_held_item(pCaster, Config.HELD_ITEM.SNOWBALL)
    rt:on_intent("caster", { kind = "UseHeldItem" })
    assert.is_near(27.0, host:get_character("near").attrs.B_SlowEnd, 1e-6)
    assert.is_near(8.4, host:get_character("near").controller.walkSpeed, 1e-9)

    host:tick_frames(rt, 300, 1 / 30)
    assert.are.equal(0.0, host:get_character("near").attrs.B_SlowEnd)
    assert.is_near(16.8, host:get_character("near").controller.walkSpeed, 1e-9)
  end)

  it("震撼弹对 <=30m 内其他非无敌存活玩家施加 3s 眩晕：禁移禁跳禁放道具但刀阵保持自转 (R-031, R-037)", function()
    local host = FakeHost.new({ start_time = 20.0, seed = 303 })
    local rt = Runtime.new(host)

    rt:on_player_join("caster", "Caster")
    rt:on_player_join("victim", "Victim")
    rt:on_player_join("shielded", "Shielded")
    rt:on_player_join("far", "Far")

    host:set_time(25.0)
    rt:on_step(Config.FIXED_DT)
    rt:get_player("shielded").invulnerableEnd = 35.0
    rt:_sync_player(rt:get_player("shielded"), 25.0)

    host:set_player_position("caster", 0.0, 2.0, 0.0)
    host:set_player_position("victim", 0.0, 2.0, 15.0)
    host:set_player_position("shielded", 5.0, 2.0, 0.0)
    host:set_player_position("far", 35.0, 2.0, 0.0)

    local pCaster = rt:get_player("caster")
    local pVictim = rt:get_player("victim")
    Stats.apply_held_item(pVictim, Config.HELD_ITEM.POTION)
    rt:_sync_player(pVictim, 25.0)
    Stats.apply_held_item(pCaster, Config.HELD_ITEM.FLASHBANG)

    local omegaBefore = pVictim.anchor.omegaRad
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
    Stats.apply_held_item(pCaster, Config.HELD_ITEM.FLASHBANG)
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
    local rt = Runtime.new(host)

    rt:on_player_join("p1", "Alice")
    rt:on_player_join("caster", "Caster")
    host:set_time(5.0)
    rt:on_step(Config.FIXED_DT)

    local p1 = rt:get_player("p1")
    local char1 = host:get_character("p1")
    host:set_player_position("p1", 10.0, 2.0, 0.0)
    host:set_player_forward("p1", 0.0, 1.0)

    Stats.apply_held_item(p1, Config.HELD_ITEM.TELEPORT)
    local res1 = rt:on_intent("p1", { kind = "UseHeldItem", dir = { x = 0, z = 0 } })
    assert.is_true(res1.used)
    assert.are.equal("Teleport", res1.itemId)
    local x1, y1, z1 = host.get_player_position("p1")
    assert.is_near(10.0, x1, 1e-9)
    assert.is_near(2.0, y1, 1e-9)
    assert.is_near(10.0, z1, 1e-9)
    assert.is_near(5.2, char1.attrs.B_ProtectedEnd, 1e-9)
    assert.are.equal(0.0, char1.attrs.B_InvulnerableEnd)

    host:set_time(5.1)
    host:set_player_position("caster", 12.0, 2.0, 10.0)
    Stats.apply_held_item(rt:get_player("caster"), Config.HELD_ITEM.FLASHBANG)
    rt:on_intent("caster", { kind = "UseHeldItem" })
    assert.are.equal(0.0, char1.attrs.B_StunEnd)

    host:tick_frames(rt, 4, 1 / 30)
    assert.are.equal(0.0, char1.attrs.B_ProtectedEnd)

    local tNow = host.now()
    Stats.apply_held_item(rt:get_player("caster"), Config.HELD_ITEM.SNOWBALL)
    rt:on_intent("caster", { kind = "UseHeldItem" })
    assert.is_near(tNow + 10.0, char1.attrs.B_SlowEnd, 1e-6)
    assert.is_near(3.0, char1.controller.walkSpeed, 1e-9)

    rayHits.handler = function(ox, oy, oz, dx, dy, dz)
      return { hit = true, x = ox + 5.0, y = oy, z = oz, distance = 5.0 }
    end
    Stats.apply_held_item(p1, Config.HELD_ITEM.TELEPORT)
    local res2 = rt:on_intent("p1", { kind = "UseHeldItem", dir = { x = 3.0, z = 0.0 } })
    assert.is_true(res2.used)
    local x2, _, z2 = host.get_player_position("p1")
    assert.is_near(14.2, x2, 1e-9)
    assert.is_near(10.0, z2, 1e-9)
    assert.is_near(tNow + Config.TELEPORT_PROTECTED_DURATION, char1.attrs.B_ProtectedEnd, 1e-6)
    assert.is_near(tNow + 10.0, char1.attrs.B_SlowEnd, 1e-6)
    assert.is_near(3.0, char1.controller.walkSpeed, 1e-9)

    host:set_player_position("p1", 96.0, 2.0, 0.0)
    p1.invulnerableEnd = host.now() + 8.0
    p1.protectedEnd = 0.0
    p1.slowEnd = 0.0
    p1.stats = Stats.compute(p1.permStats, p1.runStats, false)
    rayHits.handler = function(ox, oy, oz)
      return { hit = true, x = ox + 0.3, y = oy, z = oz, distance = 0.3 }
    end
    Stats.apply_held_item(p1, Config.HELD_ITEM.TELEPORT)
    local tpInv = rt:on_intent("p1", { kind = "UseHeldItem", dir = { x = 1, z = 0 } })
    assert.is_true(tpInv.used)
    local x3 = host.get_player_position("p1")
    assert.is_near(96.0, x3, 1e-9)
    assert.is_near(host.now() + 8.0, char1.attrs.B_InvulnerableEnd, 1e-9)
    assert.is_near(host.now() + Config.TELEPORT_PROTECTED_DURATION, char1.attrs.B_ProtectedEnd, 1e-9)
    assert.is_true(StateMatrix.can_attack_others(p1, host.now()))
    assert.are.equal("shield", char1.fresnel.mode)

    rayHits.handler = nil
    Stats.apply_held_item(p1, Config.HELD_ITEM.TELEPORT)
    rt:on_intent("p1", { kind = "UseHeldItem", dir = { x = 1, z = 0 } })
    local x4 = host.get_player_position("p1")
    assert.is_near(Config.ARENA_HALF_EXTENT - Config.TELEPORT_WALL_BACKOFF, x4, 1e-9)
  end)

  it("完整覆盖状态交互矩阵：无敌(进攻型)/保护独立计时、护盾清保护不吞并时长、眩晕与减速独立计时、死亡清态 (R-030, R-031)", function()
    local function make_player(uid, state)
      return {
        userId = uid,
        state = state or Config.PLAYER_STATE.ALIVE,
        permStats = { lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 },
        runStats = { lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 },
        stats = Stats.compute(nil, nil, false),
        health = 100,
        blades = { 10, 10, 10 },
        invulnerableEnd = 0.0,
        protectedEnd = 0.0,
        stunEnd = 0.0,
        slowEnd = 0.0,
        heldItem = Config.HELD_ITEM.TELEPORT,
        reforgeEnd = 0.0,
      }
    end

    -- 1. 保护态：禁止对战（禁对外进攻、免伤、免控、允许破冰/移动/跳跃/拾取掉落物/用道具），不与护盾累加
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
    assert.is_true(StateMatrix.can_break_ice(pProt))
    assert.is_true(StateMatrix.can_pickup_loot(pProt, 10.0))
    assert.is_true(StateMatrix.can_use_held_item(pProt, 10.0))
    assert.is_false(StateMatrix.apply_stun(pProt, 3.0, 11.0).applied)
    assert.is_false(StateMatrix.apply_slow(pProt, 10.0, 11.0).applied)
    assert.is_false(StateMatrix.apply_damage(pProt, 999, 11.0).applied)

    -- 在保护剩余 4s 时施加护盾：清除保护、绝不把 4s 保护吞并进无敌（精准为 +10s）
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

    -- 再叠加 10s 护盾封顶 15s（11 + 15 = 26）
    local sCap = StateMatrix.apply_invulnerable(pProt, 10.0, 11.0)
    assert.is_near(26.0, sCap.invulnerableEnd, 1e-9)
    assert.is_false(StateMatrix.apply_stun(pProt, 3.0, 12.0).applied)
    assert.is_false(StateMatrix.apply_slow(pProt, 10.0, 12.0).applied)
    local dmgShield = StateMatrix.apply_damage(pProt, 999, 12.0)
    assert.is_false(dmgShield.applied)
    assert.are.equal(100, pProt.health)

    -- 无敌叠加 0.2s 传送保护：无敌优先，仍可进攻且拼刀免损
    StateMatrix.apply_protected(pProt, 0.2, 12.0)
    assert.is_true(StateMatrix.is_protected(pProt, 12.0))
    assert.is_true(StateMatrix.is_invulnerable(pProt, 12.0))
    assert.is_true(StateMatrix.can_attack_others(pProt, 12.0))
    assert.is_true(StateMatrix.is_blade_durability_immune(pProt, 12.0))

    -- 统一出生/复活保护入口：清零无敌与控制、授予 5s 保护并恢复移速
    local pSpawnProt = make_player("spawn_prot")
    pSpawnProt.invulnerableEnd = 22.0
    pSpawnProt.stunEnd = 15.0
    pSpawnProt.slowEnd = 20.0
    pSpawnProt.stats = Stats.compute(pSpawnProt.permStats, pSpawnProt.runStats, true)
    local spawnProtRes = StateMatrix.apply_spawn_protected(pSpawnProt, 12.0)
    assert.is_true(spawnProtRes.applied)
    assert.are.equal(0.0, pSpawnProt.invulnerableEnd)
    assert.are.equal(0.0, pSpawnProt.stunEnd)
    assert.are.equal(0.0, pSpawnProt.slowEnd)
    assert.is_near(17.0, pSpawnProt.protectedEnd, 1e-9)
    assert.is_near(Config.BASE_WALK_SPEED, pSpawnProt.stats.walkSpeed, 1e-9)

    -- Stats.apply_upgrade(SHIELD) 在保护剩余 3s 时拾取护盾：同样清保护且精准 10s
    local pUpShield = make_player("up_shield")
    pUpShield.protectedEnd = 13.0
    pUpShield.slowEnd = 20.0
    Stats.apply_upgrade(pUpShield, Config.UPGRADE_TYPE.SHIELD, 10.0)
    assert.is_near(20.0, pUpShield.invulnerableEnd, 1e-9)
    assert.are.equal(0.0, pUpShield.protectedEnd)
    assert.are.equal(0.0, pUpShield.slowEnd)

    -- PvP 交互资格矩阵：普通-普通/无敌-普通 可交火；无敌-无敌/无敌-保护/保护-普通 互不生效
    local pNormal = make_player("norm")
    local pInvA = make_player("invA")
    local pInvB = make_player("invB")
    local pOnlyProt = make_player("onlyProt")
    pInvA.invulnerableEnd = 20.0
    pInvA.protectedEnd = 10.2 -- 无敌叠加 0.2s 传送保护仍按无敌优先
    pInvB.invulnerableEnd = 20.0
    pOnlyProt.protectedEnd = 15.0
    assert.is_true(StateMatrix.can_interact_in_pvp(pNormal, pNormal, 10.0))
    assert.is_true(StateMatrix.can_interact_in_pvp(pInvA, pNormal, 10.0))
    assert.is_false(StateMatrix.can_interact_in_pvp(pInvA, pInvB, 10.0))
    assert.is_false(StateMatrix.can_interact_in_pvp(pInvA, pOnlyProt, 10.0))
    assert.is_false(StateMatrix.can_interact_in_pvp(pOnlyProt, pNormal, 10.0))

    -- 保护定时过期清理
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
    assert.is_true(StateMatrix.can_blade_spin(pCtrl))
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
    local lethal = StateMatrix.apply_damage(pVictim, 100, 1.0)
    assert.is_true(lethal.applied)
    assert.is_true(lethal.died)
    assert.are.equal(Config.PLAYER_STATE.DEAD, pVictim.state)
    assert.are.equal(0.0, pVictim.stunEnd)
    assert.are.equal(0.0, pVictim.slowEnd)
    assert.are.equal(0.0, pVictim.invulnerableEnd)
    assert.are.equal(0.0, pVictim.protectedEnd)
    assert.is_false(StateMatrix.apply_invulnerable(pVictim, 10.0, 2.0).applied)
    assert.is_false(StateMatrix.apply_protected(pVictim, 5.0, 2.0).applied)
    assert.is_false(StateMatrix.apply_stun(pVictim, 3.0, 2.0).applied)
    assert.is_false(StateMatrix.apply_slow(pVictim, 10.0, 2.0).applied)
    assert.is_false(StateMatrix.apply_damage(pVictim, 50, 2.0).applied)
    assert.is_false(StateMatrix.can_pickup_loot(pVictim, 2.0))
    local deadUse, deadReason = StateMatrix.can_use_held_item(pVictim, 2.0)
    assert.is_false(deadUse)
    assert.are.equal("dead", deadReason)
  end)

  it("Runtime 端到端：眩晕期间自转刀阵仍可破冰但禁止拾取脚下护盾，眩晕结束后拾取护盾净化减速并恢复行动；死亡后服务端拒收意图 (R-030, R-031)", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 2026 })
    local rt = Runtime.new(host)

    rt:on_player_join("seed", "Seed")
    local rareIce = nil
    while not rareIce do
      host:tick_frames(rt, 60, 1 / 30)
      for _, b in pairs(host:get_ice_blocks()) do
        if b.kind == "rare" then
          rareIce = b
          break
        end
      end
    end
    rt:on_player_leave("seed")

    rt:on_player_join("prep", "Prep")
    host:set_player_position("prep", rareIce.x - 2.0, rareIce.y, rareIce.z)
    while host:get_ice_blocks()[rareIce.id].hp > 10 do
      host:tick_frames(rt, 1, 1 / 30)
    end
    rt:on_player_leave("prep")
    assert.are.equal(10, host:get_ice_blocks()[rareIce.id].hp)

    rt:on_player_join("caster", "Caster")
    rt:on_player_join("hero", "Hero")
    host:set_time(host.now() + 5.0)
    rt:on_step(Config.FIXED_DT)

    local pHero = rt:get_player("hero")
    local hChar = host:get_character("hero")
    host:set_player_position("hero", rareIce.x - 2.0, rareIce.y, rareIce.z)
    host:set_player_position("caster", rareIce.x, rareIce.y, rareIce.z + 5.0)

    Stats.apply_held_item(pHero, Config.HELD_ITEM.POTION)
    pHero.health = 60
    Stats.apply_held_item(rt:get_player("caster"), Config.HELD_ITEM.SNOWBALL)
    rt:on_intent("caster", { kind = "UseHeldItem" })
    Stats.apply_held_item(rt:get_player("caster"), Config.HELD_ITEM.FLASHBANG)
    rt:on_intent("caster", { kind = "UseHeldItem" })
    assert.are.equal(0.0, hChar.controller.walkSpeed)
    assert.is_false(hChar.controller.states.Jumping)
    assert.is_false(hChar.controller.states.EggyRoll)

    local rtIce = rt:get_ice_blocks()[rareIce.id]
    rtIce.rewardKind = "upgrade"
    rtIce.rewardId = "shield"
    rtIce.rewardType = Config.UPGRADE_TYPE.SHIELD

    local thetaBefore = Geometry.base_angle(pHero.anchor, host.now())
    local steps = 0
    while host:get_ice_blocks()[rareIce.id] and steps < 45 do
      steps = steps + 1
      host:tick_frames(rt, 1, 1 / 30)
    end
    local thetaAfter = Geometry.base_angle(pHero.anchor, host.now())
    assert.is_true(steps > 0 and steps < 45)
    assert.is_true(Geometry.angle_diff(thetaBefore, thetaAfter) > 0.04)
    assert.is_nil(host:get_ice_blocks()[rareIce.id])

    local _, shieldDrop = next(rt:get_world_drops())
    assert.is_not_nil(shieldDrop)
    assert.are.equal("shield", shieldDrop.rewardId)
    -- 解除防瞬吸锁后，hero 仍处于 3s 眩晕内，站在护盾上不得拾取也不得解晕
    host:tick_frames(rt, 15, 1 / 30)
    host:set_player_position("hero", shieldDrop.x, shieldDrop.y, shieldDrop.z)
    host:tick_frames(rt, 5, 1 / 30)

    assert.is_not_nil(host:get_world_drops()[shieldDrop.id])
    assert.are.equal(0.0, hChar.attrs.B_InvulnerableEnd)
    assert.is_true(hChar.attrs.B_StunEnd > host.now())
    assert.is_true(hChar.attrs.B_SlowEnd > host.now())
    assert.are.equal(0.0, hChar.controller.walkSpeed)
    assert.is_false(hChar.controller.states.Jumping)
    assert.is_false(hChar.controller.states.EggyRoll)
    local blockedUse = rt:on_intent("hero", { kind = "UseHeldItem" })
    assert.is_false(blockedUse.used)
    assert.are.equal("stunned", blockedUse.reason)

    -- 等 3s 眩晕自然结束后（仍处于 10s 减速期间），下一帧即拾取脚下护盾并净化剩余减速
    local remainStun = math.max(0.0, hChar.attrs.B_StunEnd - host.now())
    local waitFrames = math.ceil(remainStun * 30) + 2
    host:tick_frames(rt, waitFrames, 1 / 30)

    assert.is_nil(host:get_world_drops()[shieldDrop.id])
    assert.is_true(hChar.attrs.B_InvulnerableEnd > host.now())
    assert.are.equal(0.0, hChar.attrs.B_StunEnd)
    assert.are.equal(0.0, hChar.attrs.B_SlowEnd)
    assert.is_true(hChar.controller.states.Jumping)
    assert.is_true(hChar.controller.states.EggyRoll)
    assert.is_near(6.0, hChar.controller.walkSpeed, 1e-9)
    assert.is_true(rt:on_intent("hero", { kind = "UseHeldItem" }).used)

    Stats.apply_held_item(pHero, Config.HELD_ITEM.TELEPORT)
    StateMatrix.enter_dead_state(pHero)
    rt:_sync_player(pHero, host.now())
    local deadRes = rt:on_intent("hero", { kind = "UseHeldItem" })
    assert.is_false(deadRes.used)
    assert.are.equal("dead", deadRes.reason)
  end)

  it("客户端渲染头顶持有道具挂件池化复用、眩晕/减速菲涅尔反馈与 HUD 主动释放拦截 (R-035)", function()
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

    local sentIntents = {}
    local tips = {}
    local useTrigger = nil
    local handles = ClientInit.start({
      clientHost = cHost,
      uiHost = {
        localUserId = "p1",
        send_intent = function(p) sentIntents[#sentIntents + 1] = p end,
        show_tips = function(msg) tips[#tips + 1] = msg end,
      },
      disableCoreGui = function() end,
      bindFrameUpdate = function() end,
      bindRemoteEvents = function() end,
      bindUseItem = function(fn) useTrigger = fn end,
    })

    local hud = handles.hud
    assert.is_not_nil(useTrigger)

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
    local stunStatus = hud:get_control_status()
    assert.is_true(stunStatus.isStunned)
    assert.is_true(stunStatus.isSlowed)
    assert.is_false(stunStatus.canUseHeldItem)

    local okStun, errStun = useTrigger()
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
    local okCast = useTrigger({ x = 0, z = -1 })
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

  it("SeHost 绑定 Blade100_Intent.OnServerEvent 并使用 GetPivot.LookVector 与过滤冰封的射线传送", function()
    local function make_signal()
      local cbs = {}
      return {
        Connect = function(_, fn) cbs[#cbs + 1] = fn end,
        Fire = function(_, ...)
          for _, fn in ipairs(cbs) do fn(...) end
        end,
      }
    end

    local serverTime = 10.0
    local intentSignal = make_signal()
    local playerAdded = make_signal()
    local lastRaycastParams = nil
    local char = {
      pos = { x = 0, y = 2, z = 0 },
      attrs = {},
      Visible = true,
      Controller = { SetStateEnabled = function() end },
      GetPosition = function(self) return self.pos end,
      SetPosition = function(self, v) self.pos = v end,
      GetPivot = function() return { LookVector = { x = 0, y = 0, z = -1 } } end,
      GetYaw = function() return 0 end,
      SetAttribute = function(self, k, v) self.attrs[k] = v end,
      EnableFresnelEffect = function() end,
      Destroy = function() end,
    }
    local player = {
      UserId = "u1",
      Character = char,
      CharacterAdded = make_signal(),
      LoseClient = make_signal(),
      GetName = function() return "P1" end,
    }
    local services = {
      World = {
        GetServerTime = function() return serverTime end,
        CreateUnit = function(_, t, p) return { unitType = t, props = p, SetAttribute = function() end, Destroy = function() end } end,
      },
      Players = {
        PlayerAdded = playerAdded,
        PlayerRemoving = make_signal(),
        GetPlayers = function() return { player } end,
        GetPlayerByUserId = function(_, id) return id == "u1" and player or nil end,
      },
      RunService = { Heartbeat = make_signal() },
      PhysicsService = {
        Raycast = function(_, origin, dir, params)
          lastRaycastParams = params
          return {
            Position = { x = origin.x, y = origin.y, z = origin.z - 6.0 },
            Distance = 6.0,
          }
        end,
      },
    }
    local env = {
      game = {
        GetService = function(_, name) return services[name] end,
        BindToClose = function() end,
      },
      Vector3 = { New = function(x, y, z) return { x = x, y = y, z = z } end },
      Color = { New = function(r, g, b, a) return { r = r, g = g, b = b, a = a } end },
      Color3 = { FromRGB = function(r, g, b) return { r = r, g = g, b = b } end },
      Enums = {
        ControllerStateType = { EggyLiftStart = 1, Climbing = 2, EggyRush = 3, EggyRoll = 4, Jumping = 5 },
        RaycastFilterType = { Exclude = 0 },
        BodyType = { Static = 1 },
      },
      RaycastParams = { New = function() return { FilterDescendantsInstances = {} } end },
      RemoteEvent = {
        New = function(name)
          return {
            name = name,
            OnServerEvent = (name == Config.EVENTS.INTENT) and intentSignal or make_signal(),
            FireAllClients = function() end,
            FireClient = function() end,
          }
        end,
      },
    }

    local started = SeHost.start(env)
    started.host.upsert_ice_block("ice_1", "normal", 3, 2, -20, 30, 30)
    local p1 = started.runtime:get_player("u1")
    char.pos = { x = 0, y = 2, z = -20 }
    Stats.apply_held_item(p1, Config.HELD_ITEM.TELEPORT)

    intentSignal:Fire(player, { kind = "UseHeldItem" })

    assert.is_near(0.0, char.pos.x, 1e-9)
    assert.is_near(-25.2, char.pos.z, 1e-9)
    assert.are.equal("", char.attrs.B_HeldItem)
    assert.are.equal(2, #lastRaycastParams.FilterDescendantsInstances)
  end)

  it("冰雪球广播的 control_applied 附带目标世界坐标 (x, y, z)，且施法者 slowEnd==0、walkSpeed 不变", function()
    local host = FakeHost.new({ start_time = 10.0, seed = 505 })
    local rt = Runtime.new(host)

    rt:on_player_join("caster", "Caster")
    rt:on_player_join("enemy_1", "Enemy1")
    rt:spawn_bot_entity("__bot_7", "Bot7", "mid", "chaser", { x = -8.0, y = 3.0, z = 9.5 })

    host:set_time(16.0)
    rt:on_step(Config.FIXED_DT)

    host:set_player_position("caster", 2.0, 2.0, 3.0)
    host:set_player_position("enemy_1", 14.5, 2.5, -6.0)
    host:set_player_position("__bot_7", -8.0, 3.0, 9.5)

    local pCaster = rt:get_player("caster")
    local casterSpeedBefore = host:get_character("caster").controller.walkSpeed
    Stats.apply_held_item(pCaster, Config.HELD_ITEM.SNOWBALL)
    local res = rt:on_intent("caster", { kind = "UseHeldItem" })

    assert.is_true(res.used)
    assert.are.equal(0.0, pCaster.slowEnd)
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

    assert.is_not_nil(controlByTarget["__bot_7"])
    assert.are.equal("slow", controlByTarget["__bot_7"].controlKind)
    assert.is_near(-8.0, controlByTarget["__bot_7"].x, 1e-9)
    assert.is_near(3.0, controlByTarget["__bot_7"].y, 1e-9)
    assert.is_near(9.5, controlByTarget["__bot_7"].z, 1e-9)
  end)

  it("AOE 道具垂直截断：L1/L2 释放冰雪球与震撼弹仅命中同层 |ΔY|<=3.0m 敌方，跨层 L0 水平重合不受控 (#69)", function()
    local host = FakeHost.new({ start_time = 30.0, seed = 6901 })
    local rt = Runtime.new(host)

    rt:on_player_join("caster", "Caster")
    rt:on_player_join("same_l1", "SameL1")
    rt:on_player_join("edge_y", "EdgeY")
    rt:on_player_join("below_l0", "BelowL0")
    rt:on_player_join("above_l2", "AboveL2")

    host:set_time(36.0)
    rt:on_step(Config.FIXED_DT)

    -- 1. 在 L1 (y=3.6) 释放冰雪球：同层 L1 与 |ΔY|=3.0 命中，L0 (y=0.0, ΔY=3.6) 与 L2 (y=7.2, ΔY=3.6) 不受控
    host:set_player_position("caster", 20.0, SpatialTopology.L1_Y, 0.0)
    host:set_player_position("same_l1", 28.0, SpatialTopology.L1_Y, 0.0)
    host:set_player_position("edge_y", 22.0, SpatialTopology.L1_Y - 3.0, 0.0)
    host:set_player_position("below_l0", 20.0, SpatialTopology.L0_Y, 0.0)
    host:set_player_position("above_l2", 20.0, SpatialTopology.L2_Y, 0.0)

    local pCaster = rt:get_player("caster")
    Stats.apply_held_item(pCaster, Config.HELD_ITEM.SNOWBALL)
    local snowRes = rt:on_intent("caster", { kind = "UseHeldItem" })
    assert.is_true(snowRes.used)
    assert.are.equal("Snowball", snowRes.itemId)

    assert.is_near(46.0, host:get_character("same_l1").attrs.B_SlowEnd, 1e-9)
    assert.is_near(3.0, host:get_character("same_l1").controller.walkSpeed, 1e-9)
    assert.is_near(46.0, host:get_character("edge_y").attrs.B_SlowEnd, 1e-9)
    assert.are.equal(0.0, host:get_character("below_l0").attrs.B_SlowEnd)
    assert.is_near(6.0, host:get_character("below_l0").controller.walkSpeed, 1e-9)
    assert.are.equal(0.0, host:get_character("above_l2").attrs.B_SlowEnd)

    -- 2. 在 L2 (y=7.2) 释放震撼弹：同层 L2 命中，下方 L1 (ΔY=3.6) 与 L0 (ΔY=7.2) 水平重合不受眩晕
    host:set_player_position("caster", 0.0, SpatialTopology.L2_Y, 0.0)
    host:set_player_position("above_l2", 3.5, SpatialTopology.L2_Y, 3.5)
    host:set_player_position("same_l1", 0.0, SpatialTopology.L1_Y, 0.0)
    host:set_player_position("below_l0", 0.0, SpatialTopology.L0_Y, 0.0)

    Stats.apply_held_item(pCaster, Config.HELD_ITEM.FLASHBANG)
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
    local rt = Runtime.new(host)

    rt:on_player_join("p1", "GapRunner")
    host:set_time(16.0)
    rt:on_step(Config.FIXED_DT)

    local p1 = rt:get_player("p1")
    local char1 = host:get_character("p1")

    -- L2 平台西侧边缘 (x=-6.0, y=7.2, z=0.0) 面向西侧 8.0m 断隙 (-x 方向)，同层无障碍阻挡
    host:set_player_position("p1", -6.0, SpatialTopology.L2_Y, 0.0)
    Stats.apply_held_item(p1, Config.HELD_ITEM.TELEPORT)
    local res = rt:on_intent("p1", { kind = "UseHeldItem", dir = { x = -1.0, z = 0.0 } })

    assert.is_true(res.used)
    assert.are.equal("Teleport", res.itemId)
    assert.is_false(res.blocked)
    assert.is_near(Config.TELEPORT_DISTANCE, res.travel, 1e-9)

    local x1, y1, z1 = host.get_player_position("p1")
    assert.is_near(-16.0, x1, 1e-9)
    assert.is_near(SpatialTopology.L2_Y, y1, 1e-9)
    assert.is_near(0.0, z1, 1e-9)
    assert.is_near(16.0 + Config.TELEPORT_PROTECTED_DURATION, char1.attrs.B_ProtectedEnd, 1e-9)
    assert.are.equal(0.0, char1.attrs.B_InvulnerableEnd)
  end)

  it("传送符静态障碍安全校验：撞向中央核心、SE 粗柱或 200m 边界均提前 0.8m 停在障碍外侧，零穿墙零卡核零出界 (#69)", function()
    -- 1. 离线纯静态拓扑路径（无引擎射线）：面向中央 12m x 12m 核心 (minX=-6, maxX=6, minZ=-6, maxZ=6)
    local tx1, ty1, tz1, blocked1, travel1 = StateMatrix.compute_teleport_target(
      -10.0, 0.0, 0.0, 1.0, 0.0, nil
    )
    assert.is_true(blocked1)
    assert.is_near(-6.8, tx1, 1e-9)
    assert.is_near(0.0, ty1, 1e-9)
    assert.is_near(0.0, tz1, 1e-9)
    assert.is_near(3.2, travel1, 1e-9)
    assert.is_false(SpatialTopology.is_point_blocked(tx1, ty1, tz1, 0.0))

    -- 2. 面向 SE 5.5m x 5.5m 粗柱 se_pillar_nw (minX=43.75, maxX=49.25, minZ=43.75, maxZ=49.25)
    local tx2, ty2, tz2, blocked2, travel2 = StateMatrix.compute_teleport_target(
      40.0, 1.0, 46.5, 1.0, 0.0, nil
    )
    assert.is_true(blocked2)
    assert.is_near(43.75 - Config.TELEPORT_WALL_BACKOFF, tx2, 1e-9)
    assert.is_near(46.5, tz2, 1e-9)
    assert.is_near(43.75 - 40.0 - Config.TELEPORT_WALL_BACKOFF, travel2, 1e-9)
    assert.is_false(SpatialTopology.is_point_blocked(tx2, ty2, tz2, 0.0))

    -- 3. 实机路径（引擎射线命中更近墙体时取更近值，引擎射线未命中时由静态 AABB 兜底）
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

    -- 4. 面向 200m 战场边界 (±100m)：提前 0.8m 停在 ±99.2m 内不越界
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

  it("Runtime 端到端：眩晕期间自转刀阵可正常拼刀并伤害对手，同时维持禁移禁跳禁滚动禁施法", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 2027 })
    local rt = Runtime.new(host)

    rt:on_player_join("caster", "Caster")
    rt:on_player_join("stunned", "Stunned")
    rt:on_player_join("enemy", "Enemy")
    host:set_player_position("caster", 160.0, 2.0, 160.0)
    host:set_player_position("stunned", -160.0, 2.0, -160.0)
    host:set_player_position("enemy", 160.0, 2.0, -160.0)
    host:set_time(5.5)
    rt:on_step(Config.FIXED_DT)

    local pStunned = rt:get_player("stunned")
    local pEnemy = rt:get_player("enemy")
    assert.is_true(rt:on_gm_command("stunned", { action = "upgrade_stat", stat = "lv" }, true).ok)
    assert.is_true(rt:on_gm_command("stunned", { action = "upgrade_stat", stat = "cnt" }, true).ok)
    assert.is_true(rt:on_gm_command("stunned", { action = "upgrade_stat", stat = "cnt" }, true).ok)
    assert.is_true(rt:on_gm_command("stunned", { action = "upgrade_stat", stat = "spd" }, true).ok)
    assert.is_true(rt:on_gm_command("enemy", { action = "upgrade_stat", stat = "cnt" }, true).ok)
    assert.is_true(rt:on_gm_command("enemy", { action = "upgrade_stat", stat = "cnt" }, true).ok)
    assert.is_true(rt:on_gm_command("stunned", { action = "give_held_item", itemId = Config.HELD_ITEM.POTION }, true).ok)
    assert.same({ 20, 20, 20, 20 }, pStunned.blades)
    assert.same({ 10, 10, 10, 10 }, pEnemy.blades)

    -- 对 stunned 施加震撼弹 3s 眩晕（选择无障碍开阔区 (20, 2, 20)，enemy 在 30m 之外）
    local cx, cy, cz = 20.0, 2.0, 20.0
    host:set_player_position("stunned", cx, cy, cz)
    host:set_player_position("caster", cx, cy, cz + 8.0)
    Stats.apply_held_item(rt:get_player("caster"), Config.HELD_ITEM.FLASHBANG)
    assert.is_true(rt:on_intent("caster", { kind = "UseHeldItem" }).used)
    host:set_player_position("caster", 160.0, 2.0, 160.0)

    local sChar = host:get_character("stunned")
    assert.is_true(sChar.attrs.B_StunEnd > host.now())
    assert.are.equal(0.0, sChar.controller.walkSpeed)
    assert.is_false(sChar.controller.states.Jumping)
    assert.is_false(sChar.controller.states.EggyRoll)
    assert.is_false(rt:on_intent("stunned", { kind = "UseHeldItem" }).used)

    -- 1. 拼刀：将 enemy 放到双方刀阵可重叠但不砍身的距离（3.4m > rOut 2.6m + bodyRadius 0.6m = 3.2m）
    local stunStart = host.now()
    host:set_player_position("enemy", cx + 3.4, cy, cz)
    local clashed = false
    for _ = 1, 60 do
      host:tick_frames(rt, 1, 1 / 30)
      local enemyTotalDur = 0
      for i = 1, pEnemy.stats.bladeCount do
        enemyTotalDur = enemyTotalDur + (pEnemy.blades[i] or 0)
      end
      local stunnedTotalDur = 0
      for i = 1, pStunned.stats.bladeCount do
        stunnedTotalDur = stunnedTotalDur + (pStunned.blades[i] or 0)
      end
      if enemyTotalDur < 40 and stunnedTotalDur < 80 then
        clashed = true
        break
      end
    end
    assert.is_true(clashed)
    assert.is_true(sChar.attrs.B_StunEnd > host.now())
    assert.is_true(host.now() - stunStart < 2.5)

    -- 2. 伤害对手：将 enemy 移入 stunned 的刀阵砍身半径内（2.0m），验证眩晕期间刀阵正常造成伤害
    local hpBefore = pEnemy.health
    host:set_player_position("enemy", cx + 2.0, cy, cz)
    local damaged = false
    for _ = 1, 30 do
      host:tick_frames(rt, 1, 1 / 30)
      if pEnemy.health < hpBefore then
        damaged = true
        break
      end
    end

    assert.is_true(damaged)
    assert.is_true(sChar.attrs.B_StunEnd > host.now())
  end)

  it("Runtime 端到端：减速期间仅移速降为 50%，不降转速、不禁用跳跃/滚动/道具释放与拾取掉落物，重复命中仅刷新时长不叠乘", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 2028 })
    local rt = Runtime.new(host)

    -- 先通过破冰生成一件已解锁属性强化掉落物
    rt:on_player_join("seed", "Seed")
    host:tick_frames(rt, 60, 1 / 30)
    rt:on_player_leave("seed")

    local ice = nil
    for _, b in pairs(host:get_ice_blocks()) do
      if b.kind == "normal" then
        ice = b
        break
      end
    end
    assert.is_not_nil(ice)
    local rtIce = rt:get_ice_blocks()[ice.id]
    rtIce.rewardKind = "upgrade"
    rtIce.rewardId = "blade_count"
    rtIce.rewardType = Config.UPGRADE_TYPE.BLADE_COUNT

    rt:on_player_join("breaker", "Breaker")
    host:set_player_position("breaker", ice.x - 2.0, ice.y, ice.z)
    while host:get_ice_blocks()[ice.id] do
      host:tick_frames(rt, 6, 1 / 30)
    end
    rt:on_player_leave("breaker")
    local dropId, drop = next(host:get_world_drops())
    assert.is_not_nil(drop)

    rt:on_player_join("caster", "Caster")
    rt:on_player_join("hero", "Hero")
    host:set_player_position("caster", 160.0, 2.0, 160.0)
    host:set_player_position("hero", -160.0, 2.0, -160.0)
    host:set_time(host.now() + 5.5)
    rt:on_step(Config.FIXED_DT)

    local pHero = rt:get_player("hero")
    local hChar = host:get_character("hero")
    assert.is_true(rt:on_gm_command("hero", { action = "upgrade_stat", stat = "spd" }, true).ok)
    pHero.health = 50
    assert.is_true(rt:on_gm_command("hero", { action = "give_held_item", itemId = Config.HELD_ITEM.POTION }, true).ok)

    local baseWalkSpeed = hChar.controller.walkSpeed
    local baseOmega = hChar.attrs.B_Omega
    assert.is_near(6.0, baseWalkSpeed, 1e-9)
    assert.is_near(math.rad(90), baseOmega, 1e-9)

    -- 命中冰雪球施加 10s 减速
    host:set_player_position("hero", drop.x + 12.0, drop.y, drop.z)
    host:set_player_position("caster", drop.x + 18.0, drop.y, drop.z)
    Stats.apply_held_item(rt:get_player("caster"), Config.HELD_ITEM.SNOWBALL)
    local tFirstSlow = host.now()
    assert.is_true(rt:on_intent("caster", { kind = "UseHeldItem" }).used)

    assert.is_near(tFirstSlow + Config.SNOWBALL_DURATION, hChar.attrs.B_SlowEnd, 1e-9)
    assert.is_near(baseWalkSpeed * 0.5, hChar.controller.walkSpeed, 1e-9)
    assert.is_near(baseOmega, hChar.attrs.B_Omega, 1e-9)
    assert.is_true(hChar.controller.states.Jumping)
    assert.is_true(hChar.controller.states.EggyRoll)

    -- 减速期间可正常释放道具
    local useRes = rt:on_intent("hero", { kind = "UseHeldItem" })
    assert.is_true(useRes.used)
    assert.are.equal("Potion", useRes.itemId)
    assert.are.equal(100, hChar.controller.health)
    assert.are.equal("", hChar.attrs.B_HeldItem)

    -- 减速期间可正常拾取世界掉落物
    host:set_player_position("hero", drop.x, drop.y, drop.z)
    host:tick_frames(rt, 1, 1 / 30)
    assert.is_nil(host:get_world_drops()[dropId])
    assert.are.equal(3, pHero.stats.bladeCount)

    -- 重复命中冰雪球：仅刷新时长，移速保持 50% 不叠乘，转速不变
    host:tick_frames(rt, 60, 1 / 30)
    local tSecondSlow = host.now()
    Stats.apply_held_item(rt:get_player("caster"), Config.HELD_ITEM.SNOWBALL)
    assert.is_true(rt:on_intent("caster", { kind = "UseHeldItem" }).used)
    assert.is_near(tSecondSlow + Config.SNOWBALL_DURATION, hChar.attrs.B_SlowEnd, 1e-6)
    assert.is_near(baseWalkSpeed * 0.5, hChar.controller.walkSpeed, 1e-9)
    assert.is_near(baseOmega, hChar.attrs.B_Omega, 1e-9)
    assert.is_true(hChar.controller.states.Jumping)
    assert.is_true(hChar.controller.states.EggyRoll)

    -- 减速到期后恢复原移速
    host:tick_frames(rt, 305, 1 / 30)
    assert.are.equal(0.0, hChar.attrs.B_SlowEnd)
    assert.is_near(baseWalkSpeed, hChar.controller.walkSpeed, 1e-9)
  end)
end)
