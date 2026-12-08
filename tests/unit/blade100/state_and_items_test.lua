local FakeHost = require("tests.support.fake_host")
local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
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

    -- 先制造残血与碎刀、重铸倒计时
    p1.health = 45
    p1.blades[2] = 0
    p1.blades[3] = 4
    p1.reforgeEnd = 20.0
    rt:_sync_player(p1, host.now())
    assert.are.equal(5, char1.attrs.B_Mask) -- 1 + 4 = 5

    -- 拾取 Teleport，再被 Potion 静默替换：均不触发回满刀
    Stats.apply_held_item(p1, Config.HELD_ITEM.TELEPORT)
    rt:_sync_player(p1, host.now())
    assert.are.equal("Teleport", char1.attrs.B_HeldItem)
    assert.are.equal(5, char1.attrs.B_Mask)

    local replaceOut = Stats.apply_held_item(p1, Config.HELD_ITEM.POTION)
    rt:_sync_player(p1, host.now())
    assert.are.equal("Teleport", replaceOut.replaced)
    assert.are.equal("Potion", char1.attrs.B_HeldItem)
    assert.are.equal(5, char1.attrs.B_Mask)
    assert.are.equal(45, char1.controller.health)

    -- 主动释放恢复药：回满血与全部刀槽，清重铸，并消耗道具
    local res = rt:on_intent("p1", { kind = "UseHeldItem" })
    assert.is_true(res.used)
    assert.are.equal("Potion", res.itemId)
    assert.are.equal("", char1.attrs.B_HeldItem)
    assert.are.equal(100, char1.controller.health)
    assert.are.equal(7, char1.attrs.B_Mask)
    assert.same({ 10, 10, 10 }, p1.blades)
    assert.are.equal(0.0, char1.attrs.B_ReforgeEnd)

    -- 满血满刀再次拾取恢复药并释放：仍允许消耗释放
    Stats.apply_held_item(p1, Config.HELD_ITEM.POTION)
    rt:_sync_player(p1, host.now())
    local fullRes = rt:on_intent("p1", { kind = "UseHeldItem" })
    assert.is_true(fullRes.used)
    assert.are.equal("", char1.attrs.B_HeldItem)

    -- 无持有道具时再次释放：安全拒收
    local emptyRes = rt:on_intent("p1", { kind = "UseHeldItem" })
    assert.is_false(emptyRes.used)
    assert.are.equal("no_held_item", emptyRes.reason)
  end)

  it("冰雪球对 <=30m 内其他非无敌存活玩家施加 10s 独立 0.5x 减速（满速降至 5.7 m/s），不伤己、不叠乘、重复仅刷新 (R-036)", function()
    local host = FakeHost.new({ start_time = 10.0, seed = 202 })
    local rt = Runtime.new(host)

    rt:on_player_join("caster", "Caster")
    rt:on_player_join("near", "Near")
    rt:on_player_join("edge", "Edge")
    rt:on_player_join("far", "Far")
    rt:on_player_join("shielded", "Shielded")

    -- 让 caster/near/edge/far 无敌失效；shielded 保留无敌
    host:set_time(15.0)
    rt:_step_status_timers(15.0)
    local pShielded = rt:get_player("shielded")
    pShielded.shieldEnd = 25.0
    rt:_sync_player(pShielded, 15.0)

    -- 将 near 升满移速 (+90% -> 11.4 m/s)
    local pNear = rt:get_player("near")
    for _ = 1, 9 do
      Stats.apply_upgrade(pNear, Config.UPGRADE_TYPE.WALK_SPEED, 15.0)
    end
    rt:_sync_player(pNear, 15.0)
    assert.is_near(11.4, host:get_character("near").controller.walkSpeed, 1e-9)

    host:set_player_position("caster", 0.0, 2.0, 0.0)
    host:set_player_position("near", 10.0, 2.0, 0.0)
    host:set_player_position("edge", 30.0, 2.0, 0.0) -- 精确 30.0m 边界应命中
    host:set_player_position("far", 30.1, 2.0, 0.0) -- 超过 30m 应不受影响
    host:set_player_position("shielded", 5.0, 2.0, 0.0)

    local pCaster = rt:get_player("caster")
    Stats.apply_held_item(pCaster, Config.HELD_ITEM.SNOWBALL)
    local res = rt:on_intent("caster", { kind = "UseHeldItem" })

    assert.is_true(res.used)
    assert.are.equal("Snowball", res.itemId)
    assert.are.equal("", host:get_character("caster").attrs.B_HeldItem)
    -- 释放者自身不受影响
    assert.are.equal(0.0, host:get_character("caster").attrs.B_SlowEnd)
    assert.is_near(6.0, host:get_character("caster").controller.walkSpeed, 1e-9)
    -- near 满移速独立乘区 0.5x -> 5.7 m/s，持续 10s
    assert.is_near(25.0, host:get_character("near").attrs.B_SlowEnd, 1e-9)
    assert.is_near(5.7, host:get_character("near").controller.walkSpeed, 1e-9)
    -- edge 30m 边界命中
    assert.is_near(25.0, host:get_character("edge").attrs.B_SlowEnd, 1e-9)
    assert.is_near(3.0, host:get_character("edge").controller.walkSpeed, 1e-9)
    -- far 与 shielded 均不受影响
    assert.are.equal(0.0, host:get_character("far").attrs.B_SlowEnd)
    assert.is_near(6.0, host:get_character("far").controller.walkSpeed, 1e-9)
    assert.are.equal(0.0, host:get_character("shielded").attrs.B_SlowEnd)

    -- 推进 2.0s 后再次对 near 释放冰雪球：仅刷新剩余时间为 10.0s (17+10=27)，不叠加时长也不叠乘为 2.85 m/s
    host:tick_frames(rt, 60, 1 / 30)
    Stats.apply_held_item(pCaster, Config.HELD_ITEM.SNOWBALL)
    rt:on_intent("caster", { kind = "UseHeldItem" })
    assert.is_near(27.0, host:get_character("near").attrs.B_SlowEnd, 1e-6)
    assert.is_near(5.7, host:get_character("near").controller.walkSpeed, 1e-9)

    -- 推进 10.0s 到期后恢复 11.4 m/s
    host:tick_frames(rt, 300, 1 / 30)
    assert.are.equal(0.0, host:get_character("near").attrs.B_SlowEnd)
    assert.is_near(11.4, host:get_character("near").controller.walkSpeed, 1e-9)
  end)

  it("震撼弹对 <=30m 内其他非无敌存活玩家施加 3s 眩晕：禁移禁跳禁放道具但刀阵保持自转 (R-031, R-037)", function()
    local host = FakeHost.new({ start_time = 20.0, seed = 303 })
    local rt = Runtime.new(host)

    rt:on_player_join("caster", "Caster")
    rt:on_player_join("victim", "Victim")
    rt:on_player_join("shielded", "Shielded")
    rt:on_player_join("far", "Far")

    host:set_time(25.0)
    rt:_step_status_timers(25.0)
    rt:get_player("shielded").shieldEnd = 35.0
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
    -- 刀阵转速保持自转不归零
    assert.is_near(omegaBefore, vChar.attrs.B_Omega, 1e-9)
    -- 释放者、无敌者、超距者未受影响
    assert.are.equal(0.0, host:get_character("caster").attrs.B_StunEnd)
    assert.are.equal(0.0, host:get_character("shielded").attrs.B_StunEnd)
    assert.are.equal(0.0, host:get_character("far").attrs.B_StunEnd)

    -- 眩晕期间禁止释放主动道具且不消耗持有道具
    local blockedRes = rt:on_intent("victim", { kind = "UseHeldItem" })
    assert.is_false(blockedRes.used)
    assert.are.equal("stunned", blockedRes.reason)
    assert.are.equal("Potion", vChar.attrs.B_HeldItem)

    -- 推进 1.0s 再补一发震撼弹：刷新到 now + 3.0 = 29.0s，不叠加成 5.0s
    host:tick_frames(rt, 30, 1 / 30)
    Stats.apply_held_item(pCaster, Config.HELD_ITEM.FLASHBANG)
    rt:on_intent("caster", { kind = "UseHeldItem" })
    assert.is_near(29.0, vChar.attrs.B_StunEnd, 1e-6)

    -- 到期后恢复移速、跳跃与主动道具释放能力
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
    rt:_step_status_timers(5.0)

    local p1 = rt:get_player("p1")
    local char1 = host:get_character("p1")
    host:set_player_position("p1", 10.0, 2.0, 0.0)
    host:set_player_forward("p1", 0.0, 1.0) -- 默认面向 +Z

    -- 1) 无阻挡 + 客户端零向量回退服务端前向 (+Z) -> 瞬移至 (10, 2, 10) 并附带 0.2s 落点保护
    Stats.apply_held_item(p1, Config.HELD_ITEM.TELEPORT)
    local res1 = rt:on_intent("p1", { kind = "UseHeldItem", dir = { x = 0, z = 0 } })
    assert.is_true(res1.used)
    assert.are.equal("Teleport", res1.itemId)
    local x1, y1, z1 = host.get_player_position("p1")
    assert.is_near(10.0, x1, 1e-9)
    assert.is_near(2.0, y1, 1e-9)
    assert.is_near(10.0, z1, 1e-9)
    assert.is_near(5.2, char1.attrs.B_ShieldEnd, 1e-9)

    -- 0.2s 保护期内免疫震撼弹（t=5.1），0.2s 过期后（t=5.2）可正常受影响
    host:set_time(5.1)
    host:set_player_position("caster", 12.0, 2.0, 10.0)
    Stats.apply_held_item(rt:get_player("caster"), Config.HELD_ITEM.FLASHBANG)
    rt:on_intent("caster", { kind = "UseHeldItem" })
    assert.are.equal(0.0, char1.attrs.B_StunEnd)

    host:tick_frames(rt, 4, 1 / 30) -- 推进到 ~5.233s 保护期过期
    assert.are.equal(0.0, char1.attrs.B_ShieldEnd)

    -- 2) 遇前方 5m 静态障碍物射线截断退回 0.8m -> 仅前移 4.2m；且已有减速不被传送清除
    local tNow = host.now()
    Stats.apply_held_item(rt:get_player("caster"), Config.HELD_ITEM.SNOWBALL)
    rt:on_intent("caster", { kind = "UseHeldItem" })
    assert.is_near(tNow + 10.0, char1.attrs.B_SlowEnd, 1e-6)
    assert.is_near(3.0, char1.controller.walkSpeed, 1e-9)

    rayHits.handler = function(ox, oy, oz, dx, dy, dz)
      return { hit = true, x = ox + 5.0, y = oy, z = oz, distance = 5.0 }
    end
    Stats.apply_held_item(p1, Config.HELD_ITEM.TELEPORT)
    local res2 = rt:on_intent("p1", { kind = "UseHeldItem", dir = { x = 3.0, z = 0.0 } }) -- 归一化 (+1, 0)
    assert.is_true(res2.used)
    local x2, _, z2 = host.get_player_position("p1")
    assert.is_near(14.2, x2, 1e-9)
    assert.is_near(10.0, z2, 1e-9)
    -- 传送后减速保持！
    assert.is_near(tNow + 10.0, char1.attrs.B_SlowEnd, 1e-6)
    assert.is_near(3.0, char1.controller.walkSpeed, 1e-9)

    -- 3) 贴近障碍物 (< 0.8m) 不倒穿墙；无命中时钳制在 [-200, 200]^2 边界内；不覆写更长无敌罩
    host:set_player_position("p1", 196.0, 2.0, 0.0)
    p1.shieldEnd = host.now() + 8.0
    p1.slowEnd = 0.0
    p1.stats = Stats.compute(p1.permStats, p1.runStats, false)
    rayHits.handler = function(ox, oy, oz)
      return { hit = true, x = ox + 0.3, y = oy, z = oz, distance = 0.3 }
    end
    Stats.apply_held_item(p1, Config.HELD_ITEM.TELEPORT)
    rt:on_intent("p1", { kind = "UseHeldItem", dir = { x = 1, z = 0 } })
    local x3 = host.get_player_position("p1")
    assert.is_near(196.0, x3, 1e-9)
    assert.is_near(host.now() + 8.0, char1.attrs.B_ShieldEnd, 1e-9)

    rayHits.handler = nil
    Stats.apply_held_item(p1, Config.HELD_ITEM.TELEPORT)
    rt:on_intent("p1", { kind = "UseHeldItem", dir = { x = 1, z = 0 } })
    local x4 = host.get_player_position("p1")
    assert.is_near(200.0, x4, 1e-9)
  end)

  it("完整覆盖 5x5 状态交互矩阵：无敌免疫/净化/15s封顶、眩晕与减速并存独立计时、死亡清态禁道具 (R-030, R-031)", function()
    local function make_player(uid, state)
      return {
        userId = uid,
        state = state or Config.PLAYER_STATE.ALIVE,
        permStats = { lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 },
        runStats = { lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 },
        stats = Stats.compute(nil, nil, false),
        health = 100,
        blades = { 10, 10, 10 },
        shieldEnd = 0.0,
        stunEnd = 0.0,
        slowEnd = 0.0,
        heldItem = Config.HELD_ITEM.TELEPORT,
        reforgeEnd = 0.0,
      }
    end

    -- 1) 无敌罩行：叠加封顶 15s、免疫眩晕/减速/伤害、不可伤人或撞刀、允许破冰与传送
    local pS = make_player("s")
    StateMatrix.apply_shield(pS, 5.0, 10.0)
    assert.is_true(StateMatrix.is_shielded(pS, 10.0))
    assert.is_false(StateMatrix.can_clash_or_hurt_others(pS, 10.0))
    assert.is_true(StateMatrix.can_break_ice(pS))
    assert.is_true(StateMatrix.can_use_held_item(pS, 10.0))
    local s2 = StateMatrix.apply_shield(pS, 10.0, 10.0)
    assert.is_near(25.0, s2.shieldEnd, 1e-9)
    local s3 = StateMatrix.apply_shield(pS, 10.0, 10.0)
    assert.is_near(25.0, s3.shieldEnd, 1e-9) -- 封顶 15s
    assert.is_false(StateMatrix.apply_stun(pS, 3.0, 11.0).applied)
    assert.is_false(StateMatrix.apply_slow(pS, 10.0, 11.0).applied)
    local dmgShield = StateMatrix.apply_damage(pS, 999, 11.0)
    assert.is_false(dmgShield.applied)
    assert.are.equal(100, pS.health)

    -- 2) 眩晕行 + 减速行并存与无敌净化
    local pCtrl = make_player("ctrl")
    StateMatrix.apply_slow(pCtrl, 10.0, 0.0)
    StateMatrix.apply_stun(pCtrl, 3.0, 0.0)
    assert.is_true(StateMatrix.is_slowed(pCtrl, 1.0))
    assert.is_true(StateMatrix.is_stunned(pCtrl, 1.0))
    assert.are.equal(0.0, StateMatrix.effective_walk_speed(pCtrl, 1.0))
    assert.is_false(StateMatrix.can_jump(pCtrl, 1.0))
    assert.is_true(StateMatrix.can_blade_spin(pCtrl))
    local okUse, whyUse = StateMatrix.can_use_held_item(pCtrl, 1.0)
    assert.is_false(okUse)
    assert.are.equal("stunned", whyUse)

    -- 3.0s 后眩晕过期，减速 (剩余 7s) 依然有效
    StateMatrix.step_timers(pCtrl, 3.0)
    assert.is_false(StateMatrix.is_stunned(pCtrl, 3.0))
    assert.is_true(StateMatrix.is_slowed(pCtrl, 3.0))
    assert.is_near(3.0, StateMatrix.effective_walk_speed(pCtrl, 3.0), 1e-9)
    assert.is_true(StateMatrix.can_jump(pCtrl, 3.0))

    -- 重新加眩晕与减速后，获得无敌罩立即同时净化两者
    StateMatrix.apply_stun(pCtrl, 3.0, 3.5)
    local purifyOut = StateMatrix.apply_shield(pCtrl, 10.0, 4.0)
    assert.is_true(purifyOut.purifiedStun)
    assert.is_true(purifyOut.purifiedSlow)
    assert.is_false(StateMatrix.is_stunned(pCtrl, 4.0))
    assert.is_false(StateMatrix.is_slowed(pCtrl, 4.0))
    assert.is_near(6.0, StateMatrix.effective_walk_speed(pCtrl, 4.0), 1e-9)

    -- 3) 死亡清态与 Dead 行：正常扣血致死清除眩晕/减速/无敌并拒收道具，Dead 忽略所有增益与控制
    local pVictim = make_player("v")
    StateMatrix.apply_slow(pVictim, 10.0, 0.0)
    StateMatrix.apply_stun(pVictim, 3.0, 0.0)
    local lethal = StateMatrix.apply_damage(pVictim, 100, 1.0)
    assert.is_true(lethal.applied)
    assert.is_true(lethal.died)
    assert.are.equal(Config.PLAYER_STATE.DEAD, pVictim.state)
    assert.are.equal(0.0, pVictim.stunEnd)
    assert.are.equal(0.0, pVictim.slowEnd)
    assert.are.equal(0.0, pVictim.shieldEnd)
    assert.is_false(StateMatrix.apply_shield(pVictim, 10.0, 2.0).applied)
    assert.is_false(StateMatrix.apply_stun(pVictim, 3.0, 2.0).applied)
    assert.is_false(StateMatrix.apply_slow(pVictim, 10.0, 2.0).applied)
    assert.is_false(StateMatrix.apply_damage(pVictim, 50, 2.0).applied)
    local deadUse, deadReason = StateMatrix.can_use_held_item(pVictim, 2.0)
    assert.is_false(deadUse)
    assert.are.equal("dead", deadReason)
  end)

  it("Runtime 端到端：眩晕期间自转刀阵仍可破冰，吃到道具7立即净化并恢复跳跃/移速/施法；死亡后服务端拒收意图 (R-030, R-031)", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 2026 })
    local rt = Runtime.new(host)

    -- 刷出一批冰封，找一个稀有冰封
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

    -- 先用临时玩家将稀有冰封削减至 10 HP（剩 1 刀击破）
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
    rt:_step_status_timers(host.now())

    local pHero = rt:get_player("hero")
    local hChar = host:get_character("hero")
    host:set_player_position("hero", rareIce.x - 2.0, rareIce.y, rareIce.z)
    host:set_player_position("caster", rareIce.x, rareIce.y, rareIce.z + 5.0)

    -- 先给 hero 挂持有道具并施加眩晕 + 减速
    Stats.apply_held_item(pHero, Config.HELD_ITEM.POTION)
    pHero.health = 60
    Stats.apply_held_item(rt:get_player("caster"), Config.HELD_ITEM.SNOWBALL)
    rt:on_intent("caster", { kind = "UseHeldItem" })
    Stats.apply_held_item(rt:get_player("caster"), Config.HELD_ITEM.FLASHBANG)
    rt:on_intent("caster", { kind = "UseHeldItem" })
    assert.are.equal(0.0, hChar.controller.walkSpeed)
    assert.is_false(hChar.controller.states.Jumping)

    -- 预设稀有冰块前置 roll 为道具 7（shield）
    local rtIce = rt.iceBlocks[rareIce.id]
    rtIce.rewardKind = "upgrade"
    rtIce.rewardId = "shield"
    rtIce.rewardType = Config.UPGRADE_TYPE.SHIELD

    -- 眩晕期间刀阵继续自转并击破稀有冰封，生成护盾世界掉落物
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

    -- 度过 0.45s 防瞬吸锁定期后本体触碰护盾掉落物，立即净化眩晕与减速，恢复跳跃、满速与施法
    local _, shieldDrop = next(rt:get_world_drops())
    assert.is_not_nil(shieldDrop)
    assert.are.equal("shield", shieldDrop.rewardId)
    host:tick_frames(rt, 15, 1 / 30) -- 0.50s > 0.45s 防瞬吸
    host:set_player_position("hero", shieldDrop.x, shieldDrop.y, shieldDrop.z)
    host:tick_frames(rt, 1, 1 / 30)

    assert.are.equal(0.0, hChar.attrs.B_StunEnd)
    assert.are.equal(0.0, hChar.attrs.B_SlowEnd)
    assert.is_true(hChar.controller.states.Jumping)
    assert.is_near(6.0, hChar.controller.walkSpeed, 1e-9)
    assert.is_true(rt:on_intent("hero", { kind = "UseHeldItem" }).used)

    -- 进入 Dead 后持有道具不可再释放
    Stats.apply_held_item(pHero, Config.HELD_ITEM.TELEPORT)
    StateMatrix.enter_dead_state(pHero)
    rt:_sync_player(pHero, host.now())
    local deadRes = rt:on_intent("hero", { kind = "UseHeldItem" })
    assert.is_false(deadRes.used)
    assert.are.equal("dead", deadRes.reason)
  end)

  it("客户端渲染头顶持有道具挂件池化复用、眩晕/减速菲涅尔反馈与 HUD 主动释放拦截 (R-035)", function()
    local now = 1.0
    local snapshots = {}
    local createdHeld = {}
    local fresnelCalls = {}

    local cHost = {
      get_server_time = function() return now end,
      get_local_position = function() return 0.0, 2.0, 0.0 end,
      get_player_render_inputs = function() return snapshots end,
      create_blade_unit = function() return { visible = false } end,
      update_blade_unit = function(u) u.visible = true end,
      hide_blade_unit = function(u) u.visible = false end,
      create_held_unit = function(itemId)
        local u = { id = #createdHeld + 1, itemId = itemId, visible = false, spec = nil }
        createdHeld[#createdHeld + 1] = u
        return u
      end,
      update_held_unit = function(u, spec)
        u.visible = true
        u.spec = spec
      end,
      hide_held_unit = function(u)
        u.visible = false
      end,
      apply_fresnel = function(uid, mode)
        fresnelCalls[#fresnelCalls + 1] = { userId = uid, mode = mode }
      end,
    }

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
        B_ShieldEnd = 0.0,
        B_StunEnd = 4.0,
        B_SlowEnd = 10.0,
        B_HeldItem = "Snowball",
        B_IsLeader = false,
      },
    }
    snapshots = { snap }

    -- 帧1：眩晕优先于减速显示 stun 菲涅尔；头顶创建 1 个冰雪球挂件
    renderer:on_frame()
    assert.are.equal(1, #createdHeld)
    assert.is_true(createdHeld[1].visible)
    assert.are.equal("Snowball", createdHeld[1].spec.itemId)
    assert.is_true(createdHeld[1].spec.y > snap.y)
    assert.are.equal("stun", fresnelCalls[#fresnelCalls].mode)

    -- 替换道具为 Potion -> 四池隔离：隐藏 Snowball 挂件并从 Potion 池新建；眩晕过期后切换 slow 菲涅尔
    now = 5.0
    snap.attrs.B_HeldItem = "Potion"
    renderer:on_frame()
    assert.are.equal(2, #createdHeld)
    assert.is_false(createdHeld[1].visible)
    assert.is_true(createdHeld[2].visible)
    assert.are.equal("Potion", createdHeld[2].spec.itemId)
    assert.are.equal("slow", fresnelCalls[#fresnelCalls].mode)

    -- 再次切回 Snowball -> 复用 Snowball 池已有实例，不新建第 3 个对象
    now = 6.0
    snap.attrs.B_HeldItem = "Snowball"
    renderer:on_frame()
    assert.are.equal(2, #createdHeld)
    assert.is_true(createdHeld[1].visible)
    assert.is_false(createdHeld[2].visible)
    assert.are.equal("Snowball", createdHeld[1].spec.itemId)

    -- 消耗道具且减速过期 -> 隐藏挂件且熄灭菲涅尔
    now = 11.0
    snap.attrs.B_HeldItem = ""
    renderer:on_frame()
    assert.is_false(createdHeld[1].visible)
    assert.is_false(createdHeld[2].visible)
    assert.are.equal("none", fresnelCalls[#fresnelCalls].mode)

    -- HUD 主动释放入口与眩晕/死亡拦截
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

    -- 同步眩晕态 HUD：本地拦截释放并给飘字提示
    hud:on_state_message(Protocol.build_hud_payload({
      state = Config.PLAYER_STATE.ALIVE,
      stats = Stats.compute(nil, nil, true),
      blades = { 10, 10, 10 },
      health = 100,
      shieldEnd = 0.0,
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

    -- 解除眩晕后允许发送 UseHeldItem 意图
    hud:on_state_message(Protocol.build_hud_payload({
      state = Config.PLAYER_STATE.ALIVE,
      stats = Stats.compute(nil, nil, true),
      blades = { 10, 10, 10 },
      health = 100,
      shieldEnd = 0.0,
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

    -- 收到替换道具与受控 FX 时弹出可读飘字
    hud:on_fx_message({
      events = {
        { type = "ice_break", killerId = "p1", rewardKind = "held", rewardId = "Potion", replacedHeldItem = "Snowball" },
        { type = "control_applied", controlKind = "stun", targetId = "p1", casterId = "p2", duration = 3.0 },
        { type = "held_item_used", casterId = "p1", itemId = "Potion", healAmount = 40 },
      },
    })
    assert.is_true(#tips >= 4)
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
    started.host.upsert_ice_block("ice_1", "normal", 3, 2, 0, 30, 30)
    local p1 = started.runtime:get_player("u1")
    char.pos = { x = 0, y = 2, z = 0 }
    Stats.apply_held_item(p1, Config.HELD_ITEM.TELEPORT)

    -- 模拟客户端触发 Blade100_Intent RemoteEvent
    intentSignal:Fire(player, { kind = "UseHeldItem" })

    -- 沿 GetPivot.LookVector (0, 0, -1) 命中 6m 障碍并退回 0.8m -> z = -5.2
    assert.is_near(0.0, char.pos.x, 1e-9)
    assert.is_near(-5.2, char.pos.z, 1e-9)
    assert.are.equal("", char.attrs.B_HeldItem)
    -- 射线过滤列表包含玩家角色与冰封单位
    assert.are.equal(2, #lastRaycastParams.FilterDescendantsInstances)
  end)

  it("冰雪球广播的 control_applied 附带目标世界坐标 (x, y, z)，且施法者 slowEnd==0、walkSpeed 不变", function()
    local host = FakeHost.new({ start_time = 10.0, seed = 505 })
    local rt = Runtime.new(host)

    rt:on_player_join("caster", "Caster")
    rt:on_player_join("enemy_1", "Enemy1")
    rt:spawn_bot_entity("__bot_7", "Bot7", "mid", "chaser", { x = -8.0, y = 3.0, z = 9.5 })

    host:set_time(16.0)
    rt:_step_status_timers(16.0)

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
end)
