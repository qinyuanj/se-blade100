local Config = require("common.kernel.api").Config
local Protocol = require("common.protocol.api").Protocol
local StateMatrix = require("server.core.api").StateMatrix
local Geometry = require("common.kernel.api").Geometry
local Runtime = require("server.app.api").Runtime
local FakeHost = require("tests.support.fake_host")
local CombatTestHelpers = require("tests.support.combat_test_helpers")
local SyncBroadcast = require("server.app.sync_broadcast")
local ClientInit = require("client.app.api").Bootstrap
local UiLayout = require("client.ui_kit.api").UiLayout
local MemoryWorldFxAdapter = require("tests.support.memory_world_fx_adapter")
local RelayoutEnv = require("tests.support.relayout_test_env")
local VisualAssets = require("client.ui_kit.api").VisualAssets

local EXPAND_ID = Config.BLADE_SKILL.EXPAND
local USE_SKILL_KIND = Config.INTENT_KIND.USE_BLADE_SKILL

local function advance(host, rt, seconds, step)
  local dt = step or Config.FIXED_DT
  local frames = math.floor(seconds / dt + 0.5)
  host:tick_frames(rt, frames, dt)
end

local function expand_intent()
  return { kind = USE_SKILL_KIND, skillId = EXPAND_ID }
end

describe("issue-243 刀阵扩张：服务端时长、刀长包络与冷却", function()
  local host
  local rt

  before_each(function()
    host = FakeHost.new({ start_time = 100.0, seed = 243 })
    rt = Runtime.new(host.ports, { targetPopulation = 0, maxBots = 0 })
    rt:on_player_join("p1", "Hero")
    CombatTestHelpers.skip_tutorial(rt, "p1")
    CombatTestHelpers.wait_immunity_end(host, rt, { "p1" })
  end)

  after_each(function()
    if rt then
      rt:on_close()
    end
  end)

  it("单击后 0.15s 展开至 +3m 持续 2s 并按 0.15s 收回，冷却共 10s", function()
    local baseSnap = rt:get_player_snapshot("p1")
    assert.is_near(2.0, baseSnap.stats.bladeLength, 1e-6)

    local res = rt:on_intent("p1", expand_intent())
    assert.is_true(res and res.handled)
    assert.is_true(res.used)
    assert.is_true(res.ok)

    local dt = Config.FIXED_DT
    local t0 = host.ports.clock.now()
    host:tick_frames(rt, 2, dt)
    local expectedTwoFrames = 2.0 + 3.0 * ((2.0 * dt) / 0.15)
    local halfWay = rt:get_player_snapshot("p1").stats.bladeLength
    assert.is_near(expectedTwoFrames, halfWay, 1e-5, "0.15s 线性展开曲线应按比例增长")
    assert.is_near(halfWay, host:get_character("p1").attrs[Config.ATTRS.LENGTH], 1e-6)

    host:tick_frames(rt, 3, dt)
    assert.is_near(5.0, rt:get_player_snapshot("p1").stats.bladeLength, 1e-6)
    assert.is_near(5.0, host:get_character("p1").attrs[Config.ATTRS.LENGTH], 1e-6)
    assert.is_near(t0 + 2.0, host:get_character("p1").attrs[Config.ATTRS.SKILL_EXPAND_END], 1e-6)

    host:tick_frames(rt, 49, dt)
    local endNow = host.ports.clock.now()
    assert.is_near(t0 + 54.0 * dt, endNow, 1e-6)
    assert.is_near(5.0, rt:get_player_snapshot("p1").stats.bladeLength, 1e-4)

    host:tick_frames(rt, 2, dt)
    local nowShrink = host.ports.clock.now()
    local expectedShrink = 2.0 + 3.0 * ((t0 + 2.0 - nowShrink) / 0.15)
    assert.is_near(expectedShrink, rt:get_player_snapshot("p1").stats.bladeLength, 1e-4)

    host:tick_frames(rt, 4, dt)
    assert.is_near(2.0, rt:get_player_snapshot("p1").stats.bladeLength, 1e-6)
    assert.is_near(2.0, host:get_character("p1").attrs[Config.ATTRS.LENGTH], 1e-6)

    local hud = Protocol.build_hud_payload(rt.players["p1"], host.ports.clock.now())
    assert.is_near(10.0, hud.expandCdTotal, 1e-6)
    assert.is_near(8.0, hud.expandCdRemain, 1e-4)
    assert.is_false(hud.canUseExpand)
    assert.are.equal("cooldown", hud.expandDisabledReason)
  end)

  it("12m 上限刀长可临时突破至 15m，结束后回到 12m 且不误报封顶丢失", function()
    CombatTestHelpers.gm_upgrade(rt, "p1", "len", 20)
    assert.is_near(12.0, rt:get_player_snapshot("p1").stats.bladeLength, 1e-6)

    local res = rt:on_intent("p1", expand_intent())
    assert.is_true(res.used)
    advance(host, rt, 0.2)
    assert.is_near(15.0, rt:get_player_snapshot("p1").stats.bladeLength, 1e-6)
    assert.is_near(15.0, host:get_character("p1").attrs[Config.ATTRS.LENGTH], 1e-6)

    local hud = Protocol.build_hud_payload(rt.players["p1"], host.ports.clock.now())
    assert.is_near(15.0, hud.bladeLength, 1e-6)
    assert.is_true(hud.caps.bladeLength, "基础刀长已达 12 时封顶标记仍应保持")

    advance(host, rt, 1.85)
    assert.is_near(12.0, rt:get_player_snapshot("p1").stats.bladeLength, 1e-6)
  end)

  it("扩张期间拾取刀长成长在结束后保留并立即反映实时长度", function()
    assert.is_true(rt:on_intent("p1", expand_intent()).used)
    advance(host, rt, 0.2)
    assert.is_near(5.0, rt:get_player_snapshot("p1").stats.bladeLength, 1e-6)

    CombatTestHelpers.gm_upgrade(rt, "p1", "len", 1)
    local snap = rt:get_player_snapshot("p1")
    assert.is_near(2.5, snap.stats.baseBladeLength or (2.0 + Config.STEP_BLADE_LENGTH), 1e-6)
    assert.is_near(snap.stats.baseBladeLength + 3.0, snap.stats.bladeLength, 1e-6)
    assert.is_near(snap.stats.bladeLength, host:get_character("p1").attrs[Config.ATTRS.LENGTH], 1e-6)

    advance(host, rt, 2.0)
    local after = rt:get_player_snapshot("p1")
    assert.is_near(after.stats.baseBladeLength, after.stats.bladeLength, 1e-6)
    assert.is_true(after.stats.bladeLength > 2.4)
  end)
end)

describe("issue-243 刀阵扩张：碰撞、破冰、近邻与可见刀长一致", function()
  local host
  local rt

  before_each(function()
    host = FakeHost.new({ start_time = 100.0, seed = 245 })
    rt = Runtime.new(host.ports, { targetPopulation = 0, maxBots = 0 })
    rt:on_player_join("p1", "Hero")
    CombatTestHelpers.wait_immunity_end(host, rt, { "p1" })
    CombatTestHelpers.park_other_players(host, rt, nil)
  end)

  after_each(function()
    if rt then
      rt:on_close()
    end
  end)

  it("2m 刀长打不到的 4.8m 冰块在扩张至 5m 后可破冰，高度隔离保持", function()
    local player = rt.players.p1
    local px, py, pz = host.ports.world.get_player_position("p1")
    local now = host.ports.clock.now()
    local dTheta = player.anchor.omegaRad * Config.FIXED_DT
    local dirAngle = Geometry.base_angle(player.anchor, now) + dTheta * 0.5
    local iceX = px + 4.8 * math.cos(dirAngle)
    local iceZ = pz + 4.8 * math.sin(dirAngle)
    local ice = rt.arena:spawn_gm_ice("normal", iceX, py, iceZ, host.ports.clock.rand, now)
    if host.ports.world.upsert_ice_block then
      host.ports.world.upsert_ice_block(
        ice.id, ice.kind, ice.x, ice.y, ice.z, ice.hp, ice.maxHp, ice.rewardKind, ice.rewardId
      )
    end
    local iceId = ice.id

    host:tick_frames(rt, 4, Config.FIXED_DT)
    local beforeView = rt.arena:get_ice_view()[iceId]
    assert.is_not_nil(beforeView, "未扩张 2m 刀长不应碰到 4.8m 处冰块")
    assert.are.equal(ice.maxHp, beforeView.hp)

    -- 远处高空冰块在扩张中也不受高度隔离之外的误伤
    local highIce = rt.arena:spawn_gm_ice("normal", iceX, py + 20.0, iceZ, host.ports.clock.rand, now)
    local highIceId = highIce.id

    assert.is_true(rt:on_intent("p1", expand_intent()).used)
    host:tick_frames(rt, 8, Config.FIXED_DT)

    assert.is_near(5.0, player.stats.bladeLength, 1e-6)
    local lenAttr = host:get_character("p1").attrs[Config.ATTRS.LENGTH]
    assert.is_near(player.stats.bladeLength, lenAttr, 1e-9)
    assert.is_near(player.stats.bodyRadius + lenAttr, player._snap.rOut, 1e-6)

    local afterView = rt.arena:get_ice_view()[iceId]
    local hitFxFound = false
    for _, batch in ipairs(host:get_fx_batches()) do
      for _, ev in ipairs(batch) do
        if (ev.type == Protocol.FX_EVENT_TYPE.ICE_HIT or ev.type == Protocol.FX_EVENT_TYPE.ICE_BREAK)
          and (ev.iceId == iceId or ev.id == iceId) then
          hitFxFound = true
        end
      end
    end
    assert.is_true(afterView == nil or afterView.hp < ice.maxHp or hitFxFound,
      "扩张到 5m 后 4.8m 冰块应被刀阵扫中破冰")
    local highView = rt.arena:get_ice_view()[highIceId]
    assert.is_not_nil(highView, "高空冰块不应被地面刀阵命中")
    assert.are.equal(highIce.maxHp, highView.hp)
  end)

  it("2m 打不到的目标在 5m 边缘命中，碰撞半径、近邻查询与属性刀长一致且高度隔离", function()
    local player = rt.players.p1
    local px, py, pz = host.ports.world.get_player_position("p1")
    local spawnRes = rt:on_gm_command("p1", { action = "spawn_dummy", preset = "zero_blade" }, true)
    assert.is_true(spawnRes.ok)
    local dummyId = spawnRes.dummyId
    local dummy = rt.players[dummyId]
    assert.is_not_nil(dummy)

    -- 朝向场地中心方向放置，避免地形障碍遮挡
    local atan2 = math.atan2 or math.atan
    local inward = atan2(-pz, -px)
    local dx, dz = px + 4.8 * math.cos(inward), pz + 4.8 * math.sin(inward)
    host:set_player_position("p1", px, py, pz)
    host:set_player_position(dummyId, dx, py, dz)
    dummy.patrolEnabled = false
    local hpMax = dummy.health

    host:tick_frames(rt, 5, Config.FIXED_DT)
    assert.are.equal(hpMax, dummy.health, "未扩张时 4.8m 零刀假人不应被 2m 刀阵伤到")

    assert.is_true(rt:on_intent("p1", expand_intent()).used)
    host:tick_frames(rt, 5, Config.FIXED_DT)
    -- 将刀 0 相位对齐目标方位，下一拍扫掠区间直接覆盖目标方向（精确验证 4.8m 边缘半径）
    local nowAlign = host.ports.clock.now()
    player.anchor.anchorTime = nowAlign
    player.anchor.anchorTheta = inward - player.anchor.omegaRad * Config.FIXED_DT
    host:tick_frames(rt, 2, Config.FIXED_DT)
    assert.is_true(dummy.health < hpMax, "扩张到 5m 后刀尖边缘应命中 4.8m 处目标")
    assert.is_near(5.0, player.stats.bladeLength, 1e-5)
    assert.is_near(player.stats.bladeLength, host:get_character("p1").attrs[Config.ATTRS.LENGTH], 1e-9)

    -- 高度隔离：把同一目标放到 12m 高空，扩张中的刀阵不应继续伤它
    local hpBeforeHigh = dummy.health
    local nowHigh = host.ports.clock.now()
    player.anchor.anchorTime = nowHigh
    player.anchor.anchorTheta = inward - player.anchor.omegaRad * Config.FIXED_DT
    host:set_player_position(dummyId, dx, py + 12.0, dz)
    host:tick_frames(rt, 5, Config.FIXED_DT)
    assert.are.equal(hpBeforeHigh, dummy.health, "高度隔离在扩张状态下仍应生效")
  end)
end)

describe("issue-243 刀阵扩张：眩晕延续、全碎/阵亡终止与冷却继承", function()
  local host
  local rt

  before_each(function()
    host = FakeHost.new({ start_time = 100.0, seed = 246 })
    rt = Runtime.new(host.ports, { targetPopulation = 0, maxBots = 0 })
    rt:on_player_join("p1", "Hero")
    CombatTestHelpers.skip_tutorial(rt, "p1")
    CombatTestHelpers.wait_immunity_end(host, rt, { "p1" })
  end)

  after_each(function()
    if rt then
      rt:on_close()
    end
  end)

  it("生效后被眩晕仍按时结束，眩晕中禁止再次发动", function()
    local p = rt.players.p1
    assert.is_true(rt:on_intent("p1", expand_intent()).used)
    host:tick_frames(rt, 15, Config.FIXED_DT)
    assert.is_near(5.0, p.stats.bladeLength, 1e-6)

    local now = host.ports.clock.now()
    StateMatrix.apply_stun(p, 3.0, now)
    local denied = rt:on_intent("p1", expand_intent())
    assert.is_false(denied.used)
    assert.are.equal("stunned", denied.reason)

    host:tick_frames(rt, 30, Config.FIXED_DT)
    assert.is_true(p.stunEnd > host.ports.clock.now(), "此时仍处于眩晕中")
    assert.is_near(5.0, p.stats.bladeLength, 1e-6, "眩晕中已发动的刀阵扩张应继续生效")

    -- 推至发动后约 2s（此前已过 0.5s + 1.0s = 1.5s，再推进 0.55s）
    host:tick_frames(rt, 17, Config.FIXED_DT)
    assert.is_near(2.0, p.stats.bladeLength, 1e-6, "到 2s 时应按时收回，不受眩晕影响")
    local hud = Protocol.build_hud_payload(p, host.ports.clock.now())
    assert.are.equal(0.0, hud.expandRemain)
  end)

  it("全碎立即终止效果且冷却继续，重铸完成后仍继承剩余冷却", function()
    local p = rt.players.p1
    assert.is_true(rt:on_intent("p1", expand_intent()).used)
    host:tick_frames(rt, 6, Config.FIXED_DT)
    assert.is_near(5.0, p.stats.bladeLength, 1e-6)
    local cdEnd = p.skillCooldowns[EXPAND_ID]

    CombatTestHelpers.gm_break_all_blades(rt, "p1")
    -- 全碎当刻立即终止效果并回到基础刀长
    assert.is_near(2.0, p.stats.bladeLength, 1e-6)
    assert.is_near(2.0, host:get_character("p1").attrs[Config.ATTRS.LENGTH], 1e-6)
    assert.are.equal(0.0, host:get_character("p1").attrs[Config.ATTRS.SKILL_EXPAND_END])

    host:tick_frames(rt, 1, Config.FIXED_DT)
    assert.is_nil(p.skillActive[EXPAND_ID], "全碎后下一拍必须清理生效记录")
    local nowShatter = host.ports.clock.now()
    assert.is_near(cdEnd - nowShatter, Protocol.build_hud_payload(p, nowShatter).expandCdRemain, 1e-6)

    advance(host, rt, Config.REFORGE_DURATION + 0.1)
    assert.is_true(p.blades[1] > 0, "重铸应完成恢复刀耐久")
    local hud = Protocol.build_hud_payload(p, host.ports.clock.now())
    assert.is_true(hud.expandCdRemain > 7.0 and hud.expandCdRemain < 8.5)
    assert.is_false(hud.canUseExpand)
    assert.are.equal("cooldown", hud.expandDisabledReason)
  end)

  it("阵亡立即终止效果且阵亡期间冷却继续计时，免费复活继承剩余冷却", function()
    local p = rt.players.p1
    assert.is_true(rt:on_intent("p1", expand_intent()).used)
    host:tick_frames(rt, 6, Config.FIXED_DT)
    local cdEnd = p.skillCooldowns[EXPAND_ID]

    CombatTestHelpers.gm_kill_self(rt, "p1")
    assert.are.equal(Config.PLAYER_STATE.DEAD, p.state)
    assert.is_near(2.0, p.stats.bladeLength, 1e-6)
    assert.are.equal(0.0, host:get_character("p1").attrs[Config.ATTRS.SKILL_EXPAND_END])

    local nowDead = host.ports.clock.now()
    assert.is_near(cdEnd - nowDead, Protocol.build_hud_payload(p, nowDead).expandCdRemain, 1e-6)
    local denied = rt:on_intent("p1", expand_intent())
    assert.is_false(denied.used)
    assert.are.equal("dead", denied.reason)

    local remainSec = (p.respawnRemain or 0.0) + 0.5
    assert.is_true(remainSec > 0.5)
    local remainFrames = math.max(1, math.ceil(remainSec / Config.FIXED_DT))
    host:tick_frames(rt, remainFrames, Config.FIXED_DT)
    assert.are.equal(Config.PLAYER_STATE.ALIVE, p.state, "免费复活应完成")
    local nowRevive = host.ports.clock.now()
    assert.are.equal(cdEnd, p.skillCooldowns[EXPAND_ID])
    assert.is_near(math.max(0.0, cdEnd - nowRevive),
      Protocol.build_hud_payload(p, nowRevive).expandCdRemain, 1e-4)
  end)

  it("立即复活与保级复活均继承剩余冷却", function()
    local p = rt.players.p1
    assert.is_true(rt:on_intent("p1", expand_intent()).used)
    host:tick_frames(rt, 6, Config.FIXED_DT)
    local cdEnd = p.skillCooldowns[EXPAND_ID]
    CombatTestHelpers.gm_kill_self(rt, "p1")

    local coinRes = CombatTestHelpers.purchase_respawn(rt, "p1", Config.GOODS_ID.COIN_RESPAWN, 1, "tx_243_coin")
    assert.is_true(coinRes.ok, "金币立即复活应成功: " .. tostring(coinRes and coinRes.reason))
    assert.are.equal(Config.PLAYER_STATE.ALIVE, p.state)
    local now1 = host.ports.clock.now()
    assert.are.equal(cdEnd, p.skillCooldowns[EXPAND_ID])
    assert.is_near(cdEnd - now1, Protocol.build_hud_payload(p, now1).expandCdRemain, 1e-6)
    assert.is_true(p.protectedEnd > now1, "复活后有出生保护")
    local hudProt = Protocol.build_hud_payload(p, now1)
    assert.is_false(hudProt.canUseExpand)
    assert.are.equal("protected", hudProt.expandDisabledReason)

    -- 出生保护结束后仍处于冷却，冷却满前不可发动
    CombatTestHelpers.wait_immunity_end(host, rt, { "p1" })
    local hudAfterProt = Protocol.build_hud_payload(p, host.ports.clock.now())
    assert.is_true(hudAfterProt.expandCdRemain > 0.0)
    assert.is_false(hudAfterProt.canUseExpand)
    assert.are.equal("cooldown", hudAfterProt.expandDisabledReason)

    CombatTestHelpers.gm_kill_self(rt, "p1")
    local keepRes = CombatTestHelpers.purchase_respawn(rt, "p1", Config.GOODS_ID.KEEP_RESPAWN, 1, "tx_243_keep")
    assert.is_true(keepRes.ok, "保级复活应成功: " .. tostring(keepRes and keepRes.reason))
    assert.are.equal(Config.PLAYER_STATE.ALIVE, p.state)
    local now2 = host.ports.clock.now()
    assert.are.equal(cdEnd, p.skillCooldowns[EXPAND_ID])
    assert.is_near(math.max(0.0, cdEnd - now2), Protocol.build_hud_payload(p, now2).expandCdRemain, 1e-6)
  end)
end)

describe("issue-243 刀阵扩张：状态白名单、重复点击、E 独立与双招锁定接口", function()
  local host
  local rt

  before_each(function()
    host = FakeHost.new({ start_time = 100.0, seed = 244 })
    rt = Runtime.new(host.ports, { targetPopulation = 0, maxBots = 0 })
  end)

  after_each(function()
    if rt then
      rt:on_close()
    end
  end)

  local function join_clean(uid)
    rt:on_player_join(uid, uid)
    CombatTestHelpers.wait_immunity_end(host, rt, { uid })
    return rt.players[uid]
  end

  it("出生保护、保护状态、眩晕、全碎与阵亡禁止发动且不消耗冷却", function()
    rt:on_player_join("p1", "Hero")
    local fresh = rt.players.p1
    assert.is_true(Protocol.build_hud_payload(fresh, host.ports.clock.now()).isProtected)
    local rProt = rt:on_intent("p1", expand_intent())
    assert.is_false(rProt.used)
    assert.are.equal("protected", rProt.reason)
    assert.are.equal(0.0, Protocol.build_hud_payload(fresh, host.ports.clock.now()).expandCdRemain)

    join_clean("p1")
    local now = host.ports.clock.now()
    StateMatrix.apply_protected(rt.players.p1, 5.0, now)
    local resProt2 = rt:on_intent("p1", expand_intent())
    assert.is_false(resProt2.used)
    assert.are.equal("protected", resProt2.reason)
    rt.players.p1.protectedEnd = 0.0

    StateMatrix.apply_stun(rt.players.p1, 5.0, now)
    local resStun = rt:on_intent("p1", expand_intent())
    assert.is_false(resStun.used)
    assert.are.equal("stunned", resStun.reason)
    rt.players.p1.stunEnd = 0.0

    CombatTestHelpers.gm_break_all_blades(rt, "p1")
    local resShatter = rt:on_intent("p1", expand_intent())
    assert.is_false(resShatter.used)
    assert.are.equal("shattered", resShatter.reason)
    assert.are.equal(0.0, Protocol.build_hud_payload(rt.players.p1, now).expandCdRemain)
    -- 全碎重铸完成后冷却仍为 0，可直接发动
    advance(host, rt, Config.REFORGE_DURATION + 0.1)
    assert.is_true(rt:on_intent("p1", expand_intent()).used)

    rt:on_player_join("pDead", "Dead")
    CombatTestHelpers.wait_immunity_end(host, rt, { "pDead" })
    CombatTestHelpers.gm_kill_self(rt, "pDead")
    local resDead = rt:on_intent("pDead", expand_intent())
    assert.is_false(resDead.used)
    assert.are.equal("dead", resDead.reason)
    assert.are.equal(0.0, Protocol.build_hud_payload(rt.players.pDead, host.ports.clock.now()).expandCdRemain)
  end)

  it("正常、减速、加速与无敌状态均可发动", function()
    local uids = { "pNorm", "pSlow", "pSpeed", "pInv" }
    for _, uid in ipairs(uids) do
      rt:on_player_join(uid, uid)
    end
    CombatTestHelpers.wait_immunity_end(host, rt, uids)
    local now = host.ports.clock.now()
    StateMatrix.apply_slow(rt.players.pSlow, 5.0, now)
    StateMatrix.apply_speed_boost(rt.players.pSpeed, 5.0, now)
    CombatTestHelpers.gm_apply_shield(rt, "pInv")

    for _, uid in ipairs(uids) do
      local res = rt:on_intent(uid, expand_intent())
      assert.is_true(res.used, uid .. " 应可发动，实际原因 " .. tostring(res.reason))
      assert.is_near(10.0, Protocol.build_hud_payload(rt.players[uid], now).expandCdRemain, 1e-6)
    end
  end)

  it("生效中与冷却中重复点击不叠加、不刷新冷却起点，10s 冷却结束后可再次发动", function()
    join_clean("p1")
    local first = rt:on_intent("p1", expand_intent())
    assert.is_true(first.used)
    local cdEnd = first.cooldownEnd
    local activeEnd = first.activeEnd

    local repeatActive = rt:on_intent("p1", expand_intent())
    assert.is_false(repeatActive.used)
    assert.are.equal("active", repeatActive.reason)
    assert.are.equal(cdEnd, rt.players.p1.skillCooldowns[EXPAND_ID])
    assert.are.equal(activeEnd, rt.players.p1.skillActive[EXPAND_ID].endAt)

    advance(host, rt, 2.3)
    local repeatCd = rt:on_intent("p1", expand_intent())
    assert.is_false(repeatCd.used)
    assert.are.equal("cooldown", repeatCd.reason)
    assert.are.equal(cdEnd, rt.players.p1.skillCooldowns[EXPAND_ID])

    advance(host, rt, 7.75)
    local afterCd = rt:on_intent("p1", expand_intent())
    assert.is_true(afterCd.used, "10s 冷却结束后应能再次发动")
    assert.is_near(host.ports.clock.now() + 10.0, afterCd.cooldownEnd, 1e-6)
  end)

  it("E 道具独立于刀阵扩张：道具使用不影响刀阵扩张状态与冷却", function()
    join_clean("p1")
    CombatTestHelpers.gm_give_item(rt, "p1", Config.HELD_ITEM.SPEED_BOOST)
    assert.is_true(rt:on_intent("p1", expand_intent()).used)
    local cdEnd = rt.players.p1.skillCooldowns[EXPAND_ID]

    local itemRes = rt:on_intent("p1", { kind = Config.INTENT_KIND.USE_HELD_ITEM, dir = { x = 1, z = 0 } })
    assert.is_true(itemRes.used)
    assert.are.equal("", rt.players.p1.heldItem)
    assert.is_true(rt.players.p1.speedBoostEnd > host.ports.clock.now())
    assert.are.equal(cdEnd, rt.players.p1.skillCooldowns[EXPAND_ID])
    assert.is_not_nil(rt.players.p1.skillActive[EXPAND_ID])
    assert.is_true(rt:on_intent("p1", { kind = USE_SKILL_KIND, skillId = "unknown_x" }).used == false)
  end)

  it("双招互斥/锁定：另一刀阵招式生效时返回 locked 且不耗冷却", function()
    local p = join_clean("p1")
    local now = host.ports.clock.now()
    p.skillActive = { [Config.BLADE_SKILL.DEFENSE] = { startAt = now - 0.1, endAt = now + 1.0 } }

    local ok, reason = require("common.kernel.api").BladeSkillMath.can_cast(p, EXPAND_ID, now)
    assert.is_false(ok)
    assert.are.equal("locked", reason)
    local res = rt:on_intent("p1", expand_intent())
    assert.is_false(res.used)
    assert.are.equal("locked", res.reason)
    assert.are.equal(0.0, Protocol.build_hud_payload(p, now).expandCdRemain)
    assert.is_nil(p.skillCooldowns and p.skillCooldowns[EXPAND_ID])
  end)
end)

local function copy_attrs(attrs)
  local out = {}
  for k, v in pairs(attrs or {}) do
    out[k] = v
  end
  return out
end

local function center_rect_of(node, rootNode)
  return RelayoutEnv.compute_screen_rect(node, rootNode)
end

local function overlap_area(a, b)
  local ox = math.min(a.x2, b.x2) - math.max(a.x1, b.x1)
  local oy = math.min(a.y2, b.y2) - math.max(a.y1, b.y1)
  if ox <= 1e-3 or oy <= 1e-3 then
    return 0
  end
  return ox * oy
end

local function make_client_session(sw, sh)
  local host = FakeHost.new({ start_time = 100.0, seed = 247 })
  local serverRt = Runtime.new(host.ports, { targetPopulation = 0, maxBots = 0 })
  serverRt:on_player_join("p1", "Hero")
  serverRt:on_player_join("p2", "Foe")
  host:set_player_position("p1", 120, 2, 120)
  host:set_player_position("p2", -120, 2, -120)
  CombatTestHelpers.wait_immunity_end(host, serverRt, { "p1", "p2" })
  CombatTestHelpers.park_other_players(host, serverRt, { p1 = true })
  host:set_player_position("p1", 120, 2, 120)
  CombatTestHelpers.gm_give_item(serverRt, "p1", Config.HELD_ITEM.SNOWBALL)
  host:tick_frames(serverRt, 2, Config.FIXED_DT)

  local fx = RelayoutEnv.make_relayout_env({
    sw = sw or 1920, sh = sh or 1080, localUserId = "p1", syncCameraOnResize = true,
  })
  local memHost = MemoryWorldFxAdapter.new({ start_time = host.ports.clock.now(), local_user_id = "p1" })
  local clientRt = ClientInit.start({
    env = fx.env,
    isStudio = false,
    clientHost = memHost,
    disableCoreGui = function() end,
  })

  local msgCursor, fxCursor, intentCursor = 1, 1, 1
  local function mirror_world()
    local t = host.ports.clock.now()
    memHost:set_time(t)
    local snaps = {}
    for uid in pairs(serverRt.players) do
      local char = host:get_character(uid)
      local x, y, z = host.ports.world.get_player_position(uid)
      local attrs = copy_attrs(char and char.attrs)
      local py = y or 2.0
      memHost:set_player_position(uid, x or 0, py, z or 0)
      if uid == "p1" then
        memHost:set_local_position(x or 0, py, z or 0)
        memHost:set_local_char_attrs(attrs)
      end
      snaps[#snaps + 1] = { userId = uid, x = x or 0, y = py, z = z or 0, attrs = attrs }
    end
    memHost:set_snapshots(snaps)
  end

  local function pump()
    local intents = fx.sentIntents
    for i = intentCursor, #intents do
      serverRt:on_intent("p1", intents[i])
    end
    intentCursor = #intents + 1

    fx.set_time(host.ports.clock.now())
    mirror_world()

    local msgs = host:get_ui_messages()
    for i = msgCursor, #msgs do
      local m = msgs[i]
      if type(m.payload) == "table" and (m.target == "all" or m.target == "p1") then
        fx.stateSignal:Fire(m.payload)
      end
    end
    msgCursor = #msgs + 1

    local batches = host:get_fx_batches()
    for i = fxCursor, #batches do
      fx.fxSignal:Fire({ events = batches[i] })
    end
    fxCursor = #batches + 1

    fx.frameSignal:Fire(Config.FIXED_DT)
  end

  local function stepAndPump(frames)
    for _ = 1, (frames or 1) do
      host:tick_frames(serverRt, 1, Config.FIXED_DT)
      pump()
    end
  end

  pump()
  return {
    host = host, serverRt = serverRt, clientRt = clientRt, fx = fx,
    memHost = memHost, pump = pump, stepAndPump = stepAndPump,
  }
end

describe("issue-243 刀阵扩张：右下圆钮、触屏、Q、E 与权威状态展示", function()
  local session

  after_each(function()
    ClientInit.Destroy()
    if session and session.serverRt then
      session.serverRt:on_close()
    end
    session = nil
  end)

  it("圆钮位于 hud.skills.attack 几何处，冷却时显示扇形遮罩、剩余秒数与禁用原因，跨画幅零新建重排", function()
    session = make_client_session(1922, 1080)
    local fx = session.fx
    local byName = fx.byName
    local btn = byName.btn_skillExpand
    assert.is_not_nil(btn, "必须创建刀阵扩张圆钮 btn_skillExpand")
    local mask = byName.mask_skillExpandCd
    assert.is_not_nil(mask)
    assert.is_not_nil(byName.label_skillExpandCd)
    assert.is_not_nil(byName.label_skillExpandReason)

    local l = UiLayout.Compute(1922, 1080)
    local r = center_rect_of(btn, fx.rootNode)
    assert.is_near(l.hud.skills.attack.center.x, r.cx, 1.0)
    assert.is_near(l.hud.skills.attack.center.y, r.cy, 1.0)
    assert.is_near(l.hud.skills.attack.size.w, r.w, 1.0)
    assert.is_false(btn.Disabled)
    assert.is_false(mask.Visible)

    local useRect = center_rect_of(byName.btn_useHeldItem, fx.rootNode)
    assert.are.equal(0.0, overlap_area(r, useRect), "扩张圆钮与道具槽不重叠")

    btn.OnClicked:Fire("p1")
    session.stepAndPump(6)
    assert.is_near(5.0, session.serverRt.players.p1.stats.bladeLength, 1e-5)
    assert.is_true(btn.Disabled)
    assert.is_true(mask.Visible)
    assert.is_true(mask.Percent > 50 and mask.Percent <= 100.01, "扇形遮罩百分比应对应冷却比例")
    local cdNum = tonumber(byName.label_skillExpandCd.Text)
    assert.is_not_nil(cdNum, "剩余秒数应为数字文本")
    assert.is_true(cdNum >= 8 and cdNum <= 10)
    assert.is_true(byName.label_skillExpandReason.Visible and byName.label_skillExpandReason.Text ~= "")

    local cdEndBefore = session.serverRt.players.p1.skillCooldowns[EXPAND_ID]
    for _, size in ipairs({ { 1024, 768 }, { 2402, 1080 }, { 1922, 1080 } }) do
      local createdBefore = #fx.created
      fx.set_device_resolution(size[1], size[2])
      session.pump()
      assert.are.equal(createdBefore, #fx.created, "切分辨率只能原地重排，不能新建节点")
      local nl = UiLayout.Compute(size[1], size[2])
      local nr = center_rect_of(btn, fx.rootNode)
      assert.is_near(nl.hud.skills.attack.center.x, nr.cx, 1.0)
      assert.is_near(nl.hud.skills.attack.center.y, nr.cy, 1.0)
      assert.are.equal(0.0, overlap_area(nr, center_rect_of(byName.btn_useHeldItem, fx.rootNode)))
      assert.are.equal(cdEndBefore, session.serverRt.players.p1.skillCooldowns[EXPAND_ID])
    end
  end)

  it("触屏与 Q 均可发动，重复 Q 不叠加；E 只释放手持道具且不影响刀阵扩张", function()
    session = make_client_session(1920, 1080)
    local fx = session.fx
    local uis = fx.env.game:GetService("UserInputService")

    uis.InputBegan:Fire({ KeyCode = fx.env.Enums.KeyCode.Q }, false)
    session.stepAndPump(6)
    local p = session.serverRt.players.p1
    assert.is_near(5.0, p.stats.bladeLength, 1e-5, "Q 键应能发动刀阵扩张")
    local cdEnd = p.skillCooldowns[EXPAND_ID]

    uis.InputBegan:Fire({ KeyCode = fx.env.Enums.KeyCode.Q }, false)
    session.stepAndPump(2)
    assert.are.equal(cdEnd, p.skillCooldowns[EXPAND_ID], "冷却中按 Q 不得刷新冷却")
    assert.is_near(5.0, p.stats.bladeLength, 1e-5)

    uis.InputBegan:Fire({ KeyCode = fx.env.Enums.KeyCode.E }, false)
    session.stepAndPump(1)
    assert.are.equal("", p.heldItem, "按 E 应正常释放手持道具")
    assert.is_near(cdEnd, p.skillCooldowns[EXPAND_ID], 1e-9, "E 道具释放不得影响扩张冷却")
    assert.is_not_nil(p.skillActive[EXPAND_ID], "E 道具释放不得终止扩张效果")

    -- 冷却结束且处于可发动状态时，processed=true 的 Q 输入不触发发动
    session.host:tick_frames(session.serverRt, 10 * 30, Config.FIXED_DT)
    session.stepAndPump(3)
    assert.is_false(fx.byName.btn_skillExpand.Disabled)
    uis.InputBegan:Fire({ KeyCode = fx.env.Enums.KeyCode.Q }, true)
    session.stepAndPump(2)
    assert.is_nil(p.skillActive[EXPAND_ID], "processed=true 的按键输入不应触发发动")
  end)

  it("双招、道具与弹窗关闭钮创建后 TouchEnabled 保持为 true 且可点击", function()
    local UiStyle = require("client.ui_kit.api").UiStyle
    local origMake = RelayoutEnv.make_relayout_env
    local origCreate = nil
    local capturedWorld = nil
    RelayoutEnv.make_relayout_env = function(opts)
      local fx = origMake(opts)
      local w = fx.env.game:GetService("World")
      capturedWorld = w
      origCreate = w.CreateUnit
      w.CreateUnit = function(self, className, desc)
        if className == "EUIButton" and type(desc) == "table" then
          local copy = {}
          for k, v in pairs(desc) do copy[k] = v end
          copy.TouchEnabled = false
          return origCreate(self, className, copy)
        end
        return origCreate(self, className, desc)
      end
      return fx
    end
    local shell = nil
    local ok, s = pcall(function()
      local sess = make_client_session(1920, 1080)
      shell = UiStyle.CreateModalShell(capturedWorld, {
        parent = sess.fx.rootNode, sw = 1920, sh = 1080, title = "触摸测试",
      })
      return sess
    end)
    RelayoutEnv.make_relayout_env = origMake
    if capturedWorld and origCreate then
      capturedWorld.CreateUnit = origCreate
    end
    assert.is_true(ok, tostring(s))
    session = s

    assert.is_true(s.fx.byName.btn_skillExpand.TouchEnabled == true, "btn_skillExpand 显式 TouchEnabled")
    assert.is_true(s.fx.byName.btn_skillDefense.TouchEnabled == true, "btn_skillDefense 显式 TouchEnabled")
    assert.is_true(s.fx.byName.btn_useHeldItem.TouchEnabled == true, "btn_useHeldItem 显式 TouchEnabled")
    assert.is_true(shell ~= nil and shell.btnClose.TouchEnabled == true, "弹窗 btnClose 显式 TouchEnabled")

    s.fx.byName.btn_skillExpand.OnClicked:Fire("p1")
    s.stepAndPump(6)
    assert.is_near(5.0, s.serverRt.players.p1.stats.bladeLength, 1e-5, "修复后触屏仍可发动扩张")

    for _, c in ipairs((shell and shell.conns) or {}) do
      pcall(function() c:Disconnect() end)
    end
  end)

  it("set_disabled 在 SE Disabled 清空 TouchEnabled 行为下保持原触摸开关且不强行开启原关闭项", function()
    local EuiPrimitives = require("client.ui_kit.eui_primitives")
    local function make_se_node(touchEnabled)
      local backing = { TouchEnabled = touchEnabled, Disabled = false }
      return setmetatable({}, {
        __index = function(_, k) return backing[k] end,
        __newindex = function(_, k, v)
          backing[k] = v
          if k == "Disabled" then
            backing.TouchEnabled = false
          end
        end,
      })
    end

    local node = make_se_node(true)
    local cache = {}
    EuiPrimitives.set_disabled(cache, "dis", node, true)
    assert.is_true(node.Disabled == true)
    assert.is_true(node.TouchEnabled == true, "Disabled=true 后 TouchEnabled 应恢复为 true")
    EuiPrimitives.set_disabled(cache, "dis", node, false)
    assert.is_true(node.Disabled == false)
    assert.is_true(node.TouchEnabled == true, "Disabled 恢复 false 后 TouchEnabled 应仍为 true")

    local offNode = make_se_node(false)
    local offCache = {}
    EuiPrimitives.set_disabled(offCache, "dis", offNode, true)
    EuiPrimitives.set_disabled(offCache, "dis", offNode, false)
    assert.is_true(offNode.TouchEnabled == false, "原本关闭触摸的节点不应被强行开启")
  end)

  it("保护、眩晕、全碎时按钮禁用并展示对应原因；服务端拒绝时不产生假冷却", function()
    session = make_client_session(1920, 1080)
    local byName = session.fx.byName
    local btn = byName.btn_skillExpand
    local p = session.serverRt.players.p1

    -- 客户端仍以为可用时，服务端已进入眩晕 -> 服务端拒绝并下发权威 HUD
    local now = session.host.ports.clock.now()
    StateMatrix.apply_stun(p, 5.0, now)
    SyncBroadcast.sync_player(session.serverRt, p, now)
    byName.btn_skillExpand.OnClicked:Fire("p1")
    session.pump()
    assert.are.equal(0.0, Protocol.build_hud_payload(p, session.host.ports.clock.now()).expandCdRemain)
    assert.are.equal(0.0, byName.label_skillExpandCd.Text ~= "" and tonumber(byName.label_skillExpandCd.Text) or 0)
    assert.is_false(byName.mask_skillExpandCd.Visible and byName.mask_skillExpandCd.Percent > 0)
    assert.is_true(btn.Disabled)
    assert.matches("眩晕", byName.label_skillExpandReason.Text)

    p.stunEnd = 0.0
    StateMatrix.apply_protected(p, 5.0, session.host.ports.clock.now())
    SyncBroadcast.sync_player(session.serverRt, p, session.host.ports.clock.now())
    session.stepAndPump(1)
    assert.is_true(btn.Disabled)
    assert.matches("保护", byName.label_skillExpandReason.Text)

    p.protectedEnd = 0.0
    CombatTestHelpers.gm_break_all_blades(session.serverRt, "p1")
    session.stepAndPump(1)
    assert.is_true(btn.Disabled)
    assert.matches("全碎", byName.label_skillExpandReason.Text)
    assert.are.equal(0.0, byName.mask_skillExpandCd.Visible and byName.mask_skillExpandCd.Percent or 0)
  end)
end)

local function visible_blade_of(memHost, userId)
  for _, u in ipairs(memHost:get_blade_units()) do
    if u.userId == userId and u.visible then
      return u
    end
  end
  return nil
end

local function find_effect(effects, effectId, userId)
  for i = #effects, 1, -1 do
    local e = effects[i]
    if e.effectId == effectId and (userId == nil or e.targetUserId == userId) then
      return e
    end
  end
  return nil
end

local function count_effects(effects, effectId)
  local n = 0
  for i = 1, #effects do
    if effects[i].effectId == effectId then
      n = n + 1
    end
  end
  return n
end

local function has_sound(memHost, audioId)
  for _, s in ipairs(memHost:get_local_sounds()) do
    if s.audioId == audioId then return true end
  end
  for _, s in ipairs(memHost:get_created_sounds_3d()) do
    if s.audioId == audioId then return true end
  end
  for _, s in ipairs(memHost:get_created_sounds_2d()) do
    if s.audioId == audioId then return true end
  end
  return false
end

describe("issue-243 刀阵扩张：刀色、表现分层与终止清理", function()
  local session

  after_each(function()
    ClientInit.Destroy()
    if session and session.serverRt then
      session.serverRt:on_close()
    end
    session = nil
  end)

  it("本人呈完整橙金刀色、外扩波、跟随刀尾与音效，命中附带火花并在到期后清理恢复", function()
    local cfg = VisualAssets.FX_ASSETS.blade_expand
    assert.is_not_nil(cfg, "必须在 VisualAssets.FX_ASSETS 配置 blade_expand")
    session = make_client_session(1920, 1080)
    local memHost = session.memHost
    session.stepAndPump(3)

    local blade = visible_blade_of(memHost, "p1")
    assert.is_not_nil(blade)
    local baseLen = blade.length
    local baseR, baseG = blade.color.r, blade.color.g

    session.fx.env.game:GetService("UserInputService").InputBegan:Fire({ KeyCode = session.fx.env.Enums.KeyCode.Q }, false)
    session.stepAndPump(6)

    assert.is_near(baseLen + 3.0, blade.length, 0.15, "展开包络完成后可见刀长应增加 3 米")
    assert.are_not.equal(baseR, blade.color.r)
    assert.are.equal(cfg.bladeColor.r, blade.color.r)
    assert.are.equal(cfg.bladeColor.g, blade.color.g)
    assert.are.equal(cfg.bladeColor.b, blade.color.b)

    local effects = memHost:get_created_effects()
    assert.is_not_nil(find_effect(effects, cfg.waveEffectId), "本人应有外扩波特效")
    local trail = find_effect(effects, cfg.trailEffectId, "p1")
    assert.is_not_nil(trail, "本人应有跟随刀尾特效")
    assert.are.equal(cfg.trailFollow, trail.follow, "刀尾特效必须携带配置的跟随方式而非只靠归属标记")
    assert.is_false(trail.destroyed)
    assert.is_true(has_sound(memHost, cfg.audioId), "本人应有扩张音效")

    local sparkBefore = count_effects(effects, cfg.sparkEffectId)
    local p1 = session.serverRt.players.p1
    local p2 = session.serverRt.players.p2
    session.fx.fxSignal:Fire({
      events = {
        Protocol.build_fx_event("player_hit", {
          attackerId = "p1",
          victimId = "p2",
          lifeId = p2.lifeId,
          attackerLifeId = p1.lifeId,
          serverTime = session.host.ports.clock.now(),
          x = 121.0,
          y = 2.5,
          z = 120.0,
        }),
      },
    })
    session.stepAndPump(1)
    assert.is_true(count_effects(effects, cfg.sparkEffectId) > sparkBefore, "扩张期间命中应附加火花特效")

    session.host:tick_frames(session.serverRt, math.ceil(2.3 / Config.FIXED_DT), Config.FIXED_DT)
    session.stepAndPump(3)
    for _, e in ipairs(effects) do
      if e.effectId == cfg.trailEffectId then
        assert.is_true(e.destroyed, "自然到期后跟随刀尾必须销毁")
      end
    end
    assert.is_near(baseLen, blade.length, 0.05, "到期后可见刀长恢复原值")
    assert.are.equal(baseR, blade.color.r)
    assert.are.equal(baseG, blade.color.g)
  end)

  it("近处对手播放核心刀阵表现，远处对手仅呈现橙金刀色而不放外扩波与音效", function()
    local cfg = VisualAssets.FX_ASSETS.blade_expand
    session = make_client_session(1920, 1080)
    local memHost = session.memHost
    session.host:set_player_position("p2", 136, 2, 120)
    session.stepAndPump(3)

    session.serverRt:on_intent("p2", { kind = USE_SKILL_KIND, skillId = EXPAND_ID })
    session.stepAndPump(6)

    local p2Blade = visible_blade_of(memHost, "p2")
    assert.is_not_nil(p2Blade)
    assert.are.equal(cfg.bladeColor.r, p2Blade.color.r)
    assert.are.equal(cfg.bladeColor.g, p2Blade.color.g)
    local effects = memHost:get_created_effects()
    assert.is_not_nil(find_effect(effects, cfg.waveEffectId), "近处对手应有核心外扩表现")
    assert.is_not_nil(find_effect(effects, cfg.trailEffectId, "p2"), "近处对手应有跟随刀尾")

    ClientInit.Destroy()
    session.serverRt:on_close()
    session = make_client_session(1920, 1080)
    local farHost = session.memHost
    session.host:set_player_position("p2", 162, 2, 120)
    session.stepAndPump(3)
    session.serverRt:on_intent("p2", { kind = USE_SKILL_KIND, skillId = EXPAND_ID })
    session.stepAndPump(6)

    local farBlade = visible_blade_of(farHost, "p2")
    assert.is_not_nil(farBlade, "42 米外的对手仍在视野内渲染刀阵")
    assert.are.equal(cfg.bladeColor.r, farBlade.color.r, "远处对手同样显示橙金刀色")
    assert.are.equal(cfg.bladeColor.g, farBlade.color.g)
    local farEffects = farHost:get_created_effects()
    assert.is_nil(find_effect(farEffects, cfg.waveEffectId), "远处对手不播放外扩波")
    assert.is_nil(find_effect(farEffects, cfg.trailEffectId, "p2"), "远处对手不播放跟随刀尾")
    assert.is_false(has_sound(farHost, cfg.audioId), "远处对手扩张不播放音效")
  end)

  it("全碎立即终止表现并销毁跟随刀尾，冷却继续计时", function()
    local cfg = VisualAssets.FX_ASSETS.blade_expand
    session = make_client_session(1920, 1080)
    local memHost = session.memHost
    local p = session.serverRt.players.p1

    session.fx.env.game:GetService("UserInputService").InputBegan:Fire({ KeyCode = session.fx.env.Enums.KeyCode.Q }, false)
    session.stepAndPump(6)
    local trail = find_effect(memHost:get_created_effects(), cfg.trailEffectId, "p1")
    assert.is_not_nil(trail)
    assert.is_false(trail.destroyed)
    local cdEnd = p.skillCooldowns[EXPAND_ID]

    CombatTestHelpers.gm_break_all_blades(session.serverRt, "p1")
    session.stepAndPump(2)
    assert.is_nil(p.skillActive and p.skillActive[EXPAND_ID], "全碎后刀阵扩张效果应立即终止")
    assert.is_true(trail.destroyed, "全碎后跟随刀尾必须立即清理")
    assert.are.equal(cdEnd, p.skillCooldowns[EXPAND_ID], "全碎终止效果不得清掉冷却")
  end)
end)
