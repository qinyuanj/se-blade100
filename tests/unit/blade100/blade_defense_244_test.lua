local Config = require("common.kernel.api").Config
local Protocol = require("common.protocol.api").Protocol
local StateMatrix = require("server.core.api").StateMatrix
local Geometry = require("common.kernel.api").Geometry
local Runtime = require("server.app.api").Runtime
local FakeHost = require("tests.support.fake_host")
local CombatTestHelpers = require("tests.support.combat_test_helpers")
local ClientInit = require("client.app.api").Bootstrap
local UiLayout = require("client.ui_kit.api").UiLayout
local RelayoutEnv = require("tests.support.relayout_test_env")
local MemoryWorldFxAdapter = require("tests.support.memory_world_fx_adapter")
local SyncBroadcast = require("server.app.sync_broadcast")
local VisualAssets = require("client.ui_kit.api").VisualAssets
local PresentationRules = require("common.protocol.api").PresentationRules

local DEFENSE_ID = Config.BLADE_SKILL.DEFENSE
local EXPAND_ID = Config.BLADE_SKILL.EXPAND
local USE_SKILL_KIND = Config.INTENT_KIND.USE_BLADE_SKILL

local function defense_intent()
  return { kind = USE_SKILL_KIND, skillId = DEFENSE_ID }
end

local function expand_intent()
  return { kind = USE_SKILL_KIND, skillId = EXPAND_ID }
end

local function advance(host, rt, seconds, step)
  local dt = step or Config.FIXED_DT
  host:tick_frames(rt, math.floor(seconds / dt + 0.5), dt)
end

describe("issue-244 收刀防御：发动、刀长包络与冷却", function()
  local host
  local rt

  before_each(function()
    host = FakeHost.new({ start_time = 100.0, seed = 2441 })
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

  it("收刀后 0.15s 内从 2m 缩至 1.2m、持续 2s 并收回，独立冷却 15s", function()
    local p = rt:get_player_snapshot("p1")
    assert.is_near(2.0, p.stats.bladeLength, 1e-6)

    local res = rt:on_intent("p1", defense_intent())
    assert.is_true(res and res.handled)
    assert.is_true(res.ok and res.used)
    assert.is_near(2.0, res.duration, 1e-6)
    assert.is_near(15.0, res.cooldown, 1e-6)

    local dt = Config.FIXED_DT
    local t0 = host.ports.clock.now()
    host:tick_frames(rt, 2, dt)
    local midLen = 2.0 - 2.0 * 0.4 * ((2.0 * dt) / 0.15)
    local halfWay = rt:get_player_snapshot("p1").stats.bladeLength
    assert.is_near(midLen, halfWay, 1e-5)
    assert.is_near(halfWay, host:get_character("p1").attrs[Config.ATTRS.LENGTH], 1e-6)

    host:tick_frames(rt, 3, dt)
    local fullLen = rt:get_player_snapshot("p1").stats.bladeLength
    assert.is_near(1.2, fullLen, 1e-6)
    assert.is_near(1.2, host:get_character("p1").attrs[Config.ATTRS.LENGTH], 1e-6)
    assert.is_near(t0 + 2.0, host:get_character("p1").attrs[Config.ATTRS.SKILL_DEFENSE_END], 1e-6)

    local hudMid = Protocol.build_hud_payload(rt.players.p1, host.ports.clock.now())
    assert.is_near(1.2, hudMid.bladeLength, 1e-6)
    assert.is_true(hudMid.defenseRemain > 1.7)
    assert.is_false(hudMid.canUseDefense)
    assert.are.equal("active", hudMid.defenseDisabledReason)

    host:tick_frames(rt, 58, dt)
    assert.is_near(2.0, rt:get_player_snapshot("p1").stats.bladeLength, 1e-6)
    assert.is_near(2.0, host:get_character("p1").attrs[Config.ATTRS.LENGTH], 1e-6)
    assert.are.equal(0.0, host:get_character("p1").attrs[Config.ATTRS.SKILL_DEFENSE_END])

    local now = host.ports.clock.now()
    local hud = Protocol.build_hud_payload(rt.players.p1, now)
    assert.is_near(15.0, hud.defenseCdTotal, 1e-6)
    assert.is_near(15.0 - (now - t0), hud.defenseCdRemain, 1e-4)
    assert.is_false(hud.canUseDefense)
    assert.are.equal("cooldown", hud.defenseDisabledReason)
    assert.is_near(0.0, host:get_character("p1").attrs[Config.ATTRS.SKILL_EXPAND_END], 1e-6)
  end)

  it("12m 刀长收至 7.2m，期间刀长成长按实时基础值结算并在结束后保留", function()
    CombatTestHelpers.gm_upgrade(rt, "p1", "len", 20)
    assert.is_near(12.0, rt:get_player_snapshot("p1").stats.bladeLength, 1e-6)
    assert.is_true(rt:on_intent("p1", defense_intent()).used)
    advance(host, rt, 0.2)
    assert.is_near(7.2, rt:get_player_snapshot("p1").stats.bladeLength, 1e-6)
    assert.is_near(7.2, host:get_character("p1").attrs[Config.ATTRS.LENGTH], 1e-6)
    local hud = Protocol.build_hud_payload(rt.players.p1, host.ports.clock.now())
    assert.is_true(hud.caps.bladeLength, "12m 基础刀长封顶标记在收刀时不丢失")

    advance(host, rt, 15.0)
    assert.is_near(12.0, rt:get_player_snapshot("p1").stats.bladeLength, 1e-6)

    CombatTestHelpers.gm_reset_stats(rt, "p1")
    CombatTestHelpers.wait_immunity_end(host, rt, { "p1" })
    assert.is_true(rt:on_intent("p1", defense_intent()).used)
    advance(host, rt, 0.2)
    CombatTestHelpers.gm_upgrade(rt, "p1", "len", 1)
    local snap = rt:get_player_snapshot("p1")
    assert.is_near(2.5, snap.stats.baseBladeLength, 1e-6)
    assert.is_near(2.5 * 0.6, snap.stats.bladeLength, 1e-6)

    advance(host, rt, 2.0)
    local after = rt:get_player_snapshot("p1")
    assert.is_near(after.stats.baseBladeLength, after.stats.bladeLength, 1e-6)
    assert.is_near(2.5, after.stats.bladeLength, 1e-6)
  end)
end)

describe("issue-244 收刀防御：发动条件、终止规则、复活继承与双招互斥", function()
  local host
  local rt
  local txSeq = 0

  before_each(function()
    host = FakeHost.new({ start_time = 200.0, seed = 2442 })
    rt = Runtime.new(host.ports, { targetPopulation = 0, maxBots = 0 })
  end)

  after_each(function()
    if rt then
      rt:on_close()
    end
  end)

  local function join_clean(uid)
    rt:on_player_join(uid, uid)
    CombatTestHelpers.skip_tutorial(rt, uid)
    CombatTestHelpers.wait_immunity_end(host, rt, { uid })
    return rt.players[uid]
  end

  local function hud_of(uid)
    return Protocol.build_hud_payload(rt.players[uid], host.ports.clock.now())
  end

  it("保护、眩晕、全碎、阵亡禁发且不耗冷却；正常、加速、减速、无敌可发", function()
    rt:on_player_join("pProt", "Prot")
    CombatTestHelpers.skip_tutorial(rt, "pProt")
    local rProt = rt:on_intent("pProt", defense_intent())
    assert.is_false(rProt.used)
    assert.are.equal("protected", rProt.reason)
    assert.is_near(0.0, hud_of("pProt").defenseCdRemain, 1e-6)
    CombatTestHelpers.wait_immunity_end(host, rt, { "pProt" })

    local uids = { "pNorm", "pSlow", "pSpeed", "pInv", "pStun", "pShatter", "pDead" }
    for _, uid in ipairs(uids) do
      join_clean(uid)
    end
    local now = host.ports.clock.now()
    StateMatrix.apply_slow(rt.players.pSlow, 5.0, now)
    StateMatrix.apply_speed_boost(rt.players.pSpeed, 5.0, now)
    CombatTestHelpers.gm_apply_shield(rt, "pInv")
    StateMatrix.apply_stun(rt.players.pStun, 5.0, now)
    CombatTestHelpers.gm_break_all_blades(rt, "pShatter")
    CombatTestHelpers.gm_kill_self(rt, "pDead")

    for _, uid in ipairs({ "pNorm", "pSlow", "pSpeed", "pInv" }) do
      local res = rt:on_intent(uid, defense_intent())
      assert.is_true(res.used, uid .. " 应可发动: " .. tostring(res.reason))
      assert.is_near(15.0, hud_of(uid).defenseCdRemain, 1e-6)
    end
    for uid, reason in pairs({ pStun = "stunned", pShatter = "shattered", pDead = "dead" }) do
      local res = rt:on_intent(uid, defense_intent())
      assert.is_false(res.used)
      assert.are.equal(reason, res.reason)
      assert.is_near(0.0, hud_of(uid).defenseCdRemain, 1e-6)
    end
  end)

  it("已发动后眩晕继续计时；全碎立即终止且冷却继续、重铸后仍继承剩余冷却", function()
    local p = join_clean("p1")
    assert.is_true(rt:on_intent("p1", defense_intent()).used)
    advance(host, rt, 0.2)
    assert.is_near(1.2, rt:get_player_snapshot("p1").stats.bladeLength, 1e-6)

    StateMatrix.apply_stun(p, 3.0, host.ports.clock.now())
    local denied = rt:on_intent("p1", defense_intent())
    assert.is_false(denied.used)
    assert.are.equal("stunned", denied.reason)
    advance(host, rt, 1.3)
    assert.is_true(p.stunEnd > host.ports.clock.now())
    assert.is_near(1.2, rt:get_player_snapshot("p1").stats.bladeLength, 1e-6, "眩晕中已发动的收刀仍生效")
    advance(host, rt, 0.6)
    assert.is_near(2.0, rt:get_player_snapshot("p1").stats.bladeLength, 1e-6, "到期按时收回不受眩晕影响")

    join_clean("p2")
    assert.is_true(rt:on_intent("p2", defense_intent()).used)
    advance(host, rt, 0.2)
    CombatTestHelpers.gm_break_all_blades(rt, "p2")
    assert.is_near(2.0, rt:get_player_snapshot("p2").stats.bladeLength, 1e-6)
    assert.are.equal(0.0, host:get_character("p2").attrs[Config.ATTRS.SKILL_DEFENSE_END])
    host:tick_frames(rt, 1, Config.FIXED_DT)
    assert.is_nil(rt.players.p2.skillActive[DEFENSE_ID], "全碎当刻立即清除防御生效记录")

    local hudShatter = hud_of("p2")
    assert.is_true(hudShatter.reforgeRemain > 1.0)
    assert.is_true(hudShatter.defenseCdRemain > 10.0, "重铸期间 HUD 仍携带剩余冷却")
    assert.is_false(hudShatter.canUseDefense)

    advance(host, rt, Config.REFORGE_DURATION + 0.1)
    local hudAfterReforge = hud_of("p2")
    assert.is_true(rt:get_player_snapshot("p2").blades[1] > 0)
    assert.is_true(hudAfterReforge.defenseCdRemain > 11.5 and hudAfterReforge.defenseCdRemain < 13.0)
    assert.is_false(hudAfterReforge.canUseDefense)
    assert.are.equal("cooldown", hudAfterReforge.defenseDisabledReason)
  end)

  it("阵亡立即终止防御，免费、立即、保级三种复活均继承扣除阵亡时间后的剩余冷却", function()
    join_clean("pFree")
    join_clean("pCoin")
    join_clean("pKeep")
    local cdEnds = {}
    for _, uid in ipairs({ "pFree", "pCoin", "pKeep" }) do
      local res = rt:on_intent(uid, defense_intent())
      assert.is_true(res.used)
      cdEnds[uid] = res.cooldownEnd
      advance(host, rt, 0.2)
      CombatTestHelpers.gm_kill_self(rt, uid)
      assert.are.equal(Config.PLAYER_STATE.DEAD, rt.players[uid].state)
      assert.is_near(2.0, rt:get_player_snapshot(uid).stats.bladeLength, 1e-6)
      assert.are.equal(0.0, host:get_character(uid).attrs[Config.ATTRS.SKILL_DEFENSE_END])
      assert.is_near(0.0, hud_of(uid).defenseRemain, 1e-6)
      assert.is_true(hud_of(uid).defenseCdRemain > 14.0)
    end

    advance(host, rt, 1.5)
    txSeq = txSeq + 1
    local coinRes = CombatTestHelpers.purchase_respawn(rt, "pCoin", Config.GOODS_ID.COIN_RESPAWN, 1, "tx_244_coin_" .. txSeq)
    assert.is_true(coinRes.ok, "立即复活失败: " .. tostring(coinRes and coinRes.reason))
    local keepRes = CombatTestHelpers.purchase_respawn(rt, "pKeep", Config.GOODS_ID.KEEP_RESPAWN, 1, "tx_244_keep_" .. txSeq)
    assert.is_true(keepRes.ok, "保级复活失败: " .. tostring(keepRes and keepRes.reason))

    for _, uid in ipairs({ "pCoin", "pKeep" }) do
      local p = rt.players[uid]
      assert.are.equal(Config.PLAYER_STATE.ALIVE, p.state)
      local now = host.ports.clock.now()
      assert.is_near(math.max(0.0, cdEnds[uid] - now), hud_of(uid).defenseCdRemain, 1e-6)
      assert.is_false(hud_of(uid).canUseDefense)
    end

    CombatTestHelpers.wait_immunity_end(host, rt, { "pCoin", "pKeep" })
    for _, uid in ipairs({ "pCoin", "pKeep" }) do
      local h = hud_of(uid)
      assert.is_true(h.defenseCdRemain > 7.0 and h.defenseCdRemain < 9.5)
      assert.is_false(h.canUseDefense)
      assert.are.equal("cooldown", h.defenseDisabledReason)
    end

    local pFree = rt.players.pFree
    local guard = 0
    while pFree.state == Config.PLAYER_STATE.DEAD and guard < 600 do
      host:tick_frames(rt, 1, Config.FIXED_DT)
      guard = guard + 1
    end
    assert.are.equal(Config.PLAYER_STATE.ALIVE, pFree.state, "免费复活应完成")
    local nowFree = host.ports.clock.now()
    assert.is_near(math.max(0.0, cdEnds.pFree - nowFree), hud_of("pFree").defenseCdRemain, 1e-4)
  end)

  it("生效期间忽略重复点击并锁定另一招，两招冷却独立；E 道具独立使用", function()
    local p = join_clean("p1")
    CombatTestHelpers.gm_give_item(rt, "p1", Config.HELD_ITEM.SPEED_BOOST)

    local first = rt:on_intent("p1", defense_intent())
    assert.is_true(first.used)
    advance(host, rt, 0.2)
    local repeatActive = rt:on_intent("p1", defense_intent())
    assert.is_false(repeatActive.used)
    assert.are.equal("active", repeatActive.reason)

    local lockedExpand = rt:on_intent("p1", expand_intent())
    assert.is_false(lockedExpand.used)
    assert.are.equal("locked", lockedExpand.reason)
    assert.is_near(0.0, hud_of("p1").expandCdRemain, 1e-6)

    local itemRes = rt:on_intent("p1", { kind = Config.INTENT_KIND.USE_HELD_ITEM, dir = { x = 1, z = 0 } })
    assert.is_true(itemRes.used)
    assert.is_true(p.speedBoostEnd > host.ports.clock.now())
    assert.is_near(first.cooldownEnd, p.skillCooldowns[DEFENSE_ID], 1e-6)
    assert.is_near(1.2, rt:get_player_snapshot("p1").stats.bladeLength, 1e-6)

    advance(host, rt, 2.2)
    assert.is_nil(p.skillActive[DEFENSE_ID])
    local castExpand = rt:on_intent("p1", expand_intent())
    assert.is_true(castExpand.used, "防御结束后即使防御冷却未完也可独立发动扩张")
    local lockedDefense = rt:on_intent("p1", defense_intent())
    assert.is_false(lockedDefense.used)
    assert.are.equal("locked", lockedDefense.reason)
    assert.is_near(first.cooldownEnd, p.skillCooldowns[DEFENSE_ID], 1e-6, "防御冷却不被扩张重置")
    assert.is_true(hud_of("p1").expandCdRemain > 7.0)

    advance(host, rt, 13.0)
    local secondDefense = rt:on_intent("p1", defense_intent())
    assert.is_true(secondDefense.used, "15s 冷却满后可再次发动防御")
    assert.is_true(secondDefense.cooldownEnd > first.cooldownEnd + 10.0)
  end)
end)

local function count_clash_fx_since(host, fromBatch)
  local out = {}
  local batches = host:get_fx_batches()
  for i = fromBatch + 1, #batches do
    for _, ev in ipairs(batches[i]) do
      if ev.type == Protocol.FX_EVENT_TYPE.BLADE_CLASH then
        out[#out + 1] = ev
      end
    end
  end
  return out
end

-- 通过公开摆位与真实 Runtime 拍推进构造恰好一次刀 0 与刀 0 的拼刀；刀段相交且远离双方身体
local function run_single_clash(host, rt, uidA, uidB, durA, durB)
  local dt = Config.FIXED_DT
  local baseY = 4.0
  local baseX, baseZ = 0.0, 40.0
  host:set_player_position(uidA, baseX, baseY, baseZ)
  host:set_player_position(uidB, baseX + 60.0, baseY, baseZ)
  host:tick_frames(rt, 1, dt)

  for _ = 1, 240 do
    local now = host.ports.clock.now()
    local ancA = CombatTestHelpers.get_anchor(host, uidA)
    local angA = Geometry.base_angle(ancA, now) + 0.5 * ancA.omegaRad * dt
    -- 固定刀 0 相位差约 60°（sin=0.866），使 1.2m 短刀也能在刀段中点稳定交叉且避开双方身体
    local omega = ancA.omegaRad
    local angB = angA + 1.05
    local attrsB = host:get_character(uidB).attrs
    attrsB[Config.ATTRS.ANCHOR_TIME] = now
    attrsB[Config.ATTRS.ANCHOR_THETA] = angB - 0.5 * omega * dt
    attrsB[Config.ATTRS.OMEGA] = omega
    local internalAnchor = rt.players[uidB].anchor
    if internalAnchor then
      internalAnchor.anchorTime = now
      internalAnchor.anchorTheta = angB - 0.5 * omega * dt
      internalAnchor.omegaRad = omega
    end

    local s, t = 1.32, 1.32
    rt.players[uidA].blades = { durA, 0 }
    rt.players[uidB].blades = { durB, 0 }
    local bx = baseX + s * math.cos(angA) - t * math.cos(angB)
    local bz = baseZ + s * math.sin(angA) - t * math.sin(angB)
    host:set_player_position(uidB, bx, baseY, bz)
    local before = #host:get_fx_batches()
    host:tick_frames(rt, 1, dt)
    local allClashes = count_clash_fx_since(host, before)
    local pairClashes = {}
    for _, ev in ipairs(allClashes) do
      if (ev.playerA == uidA and ev.playerB == uidB) or (ev.playerA == uidB and ev.playerB == uidA) then
        pairClashes[#pairClashes + 1] = ev
      end
    end
    local snapA = rt:get_player_snapshot(uidA)
    local snapB = rt:get_player_snapshot(uidB)
    local lostByClash = ((snapA.blades[1] or 0) < durA) or ((snapB.blades[1] or 0) < durB)
    if lostByClash and #pairClashes == 0 then
      error("拼刀已造成耐久损耗但未广播真实 BLADE_CLASH FX，禁止用快照补齐缺失 FX")
    end
    if #pairClashes > 0 then
      local ev = pairClashes[1]
      assert.is_not_nil(ev.remainA, "BLADE_CLASH FX 负载必须包含 remainA")
      assert.is_not_nil(ev.remainB, "BLADE_CLASH FX 负载必须包含 remainB")
      local evDurA, evDurB = ev.remainA, ev.remainB
      if ev.playerB == uidA then
        evDurA, evDurB = ev.remainB, ev.remainA
      end
      assert.are.equal(snapA.blades[1], evDurA, "FX 负载 A 方剩余耐久须与实际一致")
      assert.are.equal(snapB.blades[1], evDurB, "FX 负载 B 方剩余耐久须与实际一致")
      return {
        durA = snapA.blades[1],
        durB = snapB.blades[1],
        evDurA = evDurA,
        evDurB = evDurB,
        ev = ev,
      }
    end
    host:set_player_position(uidB, baseX + 60.0, baseY, baseZ)
    host:tick_frames(rt, 1, dt)
  end
  error("未能在限定拍数内构造目标拼刀")
end

describe("issue-244 拼刀损耗：基准、防御减耗、无敌免耗与先后结算", function()
  local host
  local rt
  local seq = 0

  before_each(function()
    host = FakeHost.new({ start_time = 300.0, seed = 2443 })
    rt = Runtime.new(host.ports, { targetPopulation = 0, maxBots = 0 })
  end)

  after_each(function()
    if rt then
      rt:on_close()
    end
  end)

  local function make_pair(tag)
    seq = seq + 1
    local a = tag .. seq .. "A"
    local b = tag .. seq .. "B"
    rt:on_player_join(a, a)
    CombatTestHelpers.skip_tutorial(rt, a)
    rt:on_player_join(b, b)
    CombatTestHelpers.skip_tutorial(rt, b)
    CombatTestHelpers.wait_immunity_end(host, rt, { a, b })
    CombatTestHelpers.park_other_players(host, rt, { [a] = true, [b] = true })
    CombatTestHelpers.gm_upgrade(rt, b, "spd", 4)
    return a, b
  end

  it("双方各 100 耐久：单方防御剩 80/0（防御方剩 80），严格按基准 100 各自独立扣", function()
    local a, b = make_pair("single")
    assert.is_true(rt:on_intent(a, defense_intent()).used)
    advance(host, rt, 0.2)
    assert.is_near(1.2, rt:get_player_snapshot(a).stats.bladeLength, 1e-6)

    local r = run_single_clash(host, rt, a, b, 100, 100)
    assert.are.equal(80, r.durA, "防御方 100 耐久扣基准 100 的 20% 后应剩 80")
    assert.are.equal(0, r.durB, "非防御对手扣完整基准 100 后应剩 0")
    assert.are.equal(80, r.evDurA)
    assert.are.equal(0, r.evDurB)
  end)

  it("双方各 100 耐久且双方防御：各自扣 20 后剩 80/80", function()
    local a, b = make_pair("dual")
    assert.is_true(rt:on_intent(a, defense_intent()).used)
    assert.is_true(rt:on_intent(b, defense_intent()).used)
    advance(host, rt, 0.2)

    local r = run_single_clash(host, rt, a, b, 100, 100)
    assert.are.equal(80, r.durA)
    assert.are.equal(80, r.durB)
  end)

  it("低耐久按剩余较小值为基准且防御方每次有效拼刀至少扣 1", function()
    local a, b = make_pair("low")
    assert.is_true(rt:on_intent(a, defense_intent()).used)
    advance(host, rt, 0.2)

    -- 基准 min(4, 50) = 4，20% = 0.8 < 1，触发保底至少扣 1：防御方 4->3，对手 50->46
    local r1 = run_single_clash(host, rt, a, b, 4, 50)
    assert.are.equal(3, r1.durA)
    assert.are.equal(46, r1.durB)
  end)

  it("无敌方免耗与防御减耗叠加组合各自独立生效", function()
    local a1, b1 = make_pair("invAtk")
    CombatTestHelpers.gm_apply_shield(rt, b1)
    assert.is_true(rt:on_intent(a1, defense_intent()).used)
    advance(host, rt, 0.2)
    -- 非无敌防御方 vs 无敌非防御方：防御方扣 20%，无敌方免耗
    local r1 = run_single_clash(host, rt, a1, b1, 100, 100)
    assert.are.equal(80, r1.durA)
    assert.are.equal(100, r1.durB)

    local a2, b2 = make_pair("invDef")
    CombatTestHelpers.gm_apply_shield(rt, a2)
    assert.is_true(rt:on_intent(a2, defense_intent()).used)
    advance(host, rt, 0.2)
    -- 无敌且防御方免耗；非防御对手扣基准 100 归零
    local r2 = run_single_clash(host, rt, a2, b2, 100, 100)
    assert.are.equal(100, r2.durA)
    assert.are.equal(0, r2.durB)
  end)

  it("无防御时仍按原规则扣基准：100 对 40 剩 60 与 0", function()
    local a, b = make_pair("normal")
    local r = run_single_clash(host, rt, a, b, 100, 40)
    assert.are.equal(60, r.durA)
    assert.are.equal(0, r.durB)
  end)
end)

describe("issue-244 收刀防御：伤人、身体受击、命中节奏、高度与破冰同步", function()
  local host
  local rt
  local seq = 0

  before_each(function()
    host = FakeHost.new({ start_time = 400.0, seed = 2444 })
    rt = Runtime.new(host.ports, { targetPopulation = 0, maxBots = 0 })
  end)

  after_each(function()
    if rt then
      rt:on_close()
    end
  end)

  local function make_pair(tag)
    seq = seq + 1
    local a = tag .. seq .. "A"
    local b = tag .. seq .. "B"
    rt:on_player_join(a, a)
    CombatTestHelpers.skip_tutorial(rt, a)
    rt:on_player_join(b, b)
    CombatTestHelpers.skip_tutorial(rt, b)
    CombatTestHelpers.wait_immunity_end(host, rt, { a, b })
    CombatTestHelpers.park_other_players(host, rt, { [a] = true, [b] = true })
    CombatTestHelpers.gm_upgrade(rt, b, "spd", 4)
    return a, b
  end

  it("收刀防御方仍能用自己的刀伤敌身体", function()
    local defId, vicId = make_pair("defHurt")
    local pDef, pVic = rt.players[defId], rt.players[vicId]
    assert.is_true(rt:on_intent(defId, defense_intent()).used)
    advance(host, rt, 0.2)
    assert.is_near(1.2, pDef.stats.bladeLength, 1e-6)

    local px, py, pz = host.ports.world.get_player_position(defId)
    local now = host.ports.clock.now()
    local anc = CombatTestHelpers.get_anchor(host, defId)
    local ang = Geometry.base_angle(anc, now) + 0.5 * anc.omegaRad * Config.FIXED_DT
    pVic.blades = { 0, 0 }
    pDef.blades = { 100, 0 }
    host:set_player_position(vicId, px + 1.4 * math.cos(ang), py, pz + 1.4 * math.sin(ang))

    local hpBefore = pVic.health
    host:tick_frames(rt, 1, Config.FIXED_DT)
    assert.is_near(hpBefore - pDef.stats.bladeMaxDur, pVic.health, 1e-6, "防御中刀阵仍应按刀攻伤害对手身体")
  end)

  it("对手可绕过 1.2m 收刀范围命中防御方身体扣血，且命中节奏与非防御一致", function()
    local function run_body_exposure(defenseOn, yOffset)
      local atkId, vicId = make_pair("bypass")
      local pAtk, pVic = rt.players[atkId], rt.players[vicId]
      -- 预先让双方刀 0 方向接近平行同向，再决定摆位（防御冷却未消耗时等待）
      for _ = 1, 220 do
        local now = host.ports.clock.now()
        local aA = Geometry.base_angle(CombatTestHelpers.get_anchor(host, atkId), now)
        local aB = Geometry.base_angle(CombatTestHelpers.get_anchor(host, vicId), now)
        if math.abs(Geometry.angle_diff(aA, aB)) < 0.12 then
          break
        end
        host:set_player_position(vicId, 120.0, 4.0, -120.0)
        host:tick_frames(rt, 1, Config.FIXED_DT)
      end

      if defenseOn then
        assert.is_true(rt:on_intent(vicId, defense_intent()).used)
        advance(host, rt, 0.2)
        assert.is_near(1.2, pVic.stats.bladeLength, 1e-6)
      end

      local px, py, pz = host.ports.world.get_player_position(atkId)
      local now = host.ports.clock.now()
      local ancA = CombatTestHelpers.get_anchor(host, atkId)
      local angA = Geometry.base_angle(ancA, now) + 0.5 * ancA.omegaRad * Config.FIXED_DT
      pAtk.blades = { 100, 0 }
      pVic.blades = { 100, 0 }
      -- 距离 2.5m：攻击方 2m 刀可达，防御方 1.2m 刀（外沿 1.8m）够不到对手身体近沿 1.9m
      host:set_player_position(vicId, px + 2.5 * math.cos(angA), py + (yOffset or 0), pz + 2.5 * math.sin(angA))
      local hpBefore = pVic.health
      local beforeBatches = #host:get_fx_batches()
      host:tick_frames(rt, 1, Config.FIXED_DT)
      local hitCount = 0
      local batches = host:get_fx_batches()
      for bi = beforeBatches + 1, #batches do
        for _, ev in ipairs(batches[bi]) do
          if ev.type == Protocol.FX_EVENT_TYPE.PLAYER_HIT and ev.victimId == vicId and ev.attackerId == atkId then
            hitCount = hitCount + 1
            assert.are.equal(pAtk.stats.bladeMaxDur, ev.damage)
          end
        end
      end
      return hpBefore - pVic.health, hitCount
    end

    local normalDmg, normalHits = run_body_exposure(false, 0)
    local defDmg, defHits = run_body_exposure(true, 0)
    assert.are.equal(normalHits, defHits, "收刀不改变原有命中判定与受击保护节奏")
    assert.is_true(defHits >= 1, "2m 刀应能绕过 1.2m 收刀外沿命中防御方身体")
    assert.are.equal(normalDmg, defDmg)

    local highDmg, highHits = run_body_exposure(true, Config.MAX_HEIGHT_DIFF + 4.0)
    assert.are.equal(0, highHits, "高度差超过上限时即使收刀也不可命中身体")
    assert.are.equal(0, highDmg)
  end)

  it("收刀后 3.4m 处冰块不被缩短刀阵扫中，恢复 2m 后破冰且高度隔离不变", function()
    local defId = "iceDef"
    rt:on_player_join(defId, defId)
    CombatTestHelpers.skip_tutorial(rt, defId)
    CombatTestHelpers.wait_immunity_end(host, rt, { defId })
    CombatTestHelpers.park_other_players(host, rt, { [defId] = true })
    local p = rt.players[defId]
    local px, py, pz = host.ports.world.get_player_position(defId)

    local function spawn_ice_on_blade0(dist, yAdd)
      local now = host.ports.clock.now()
      local anc = CombatTestHelpers.get_anchor(host, defId)
      local ang = Geometry.base_angle(anc, now) + 0.5 * anc.omegaRad * Config.FIXED_DT
      return rt.arena:spawn_gm_ice(
        "normal", px + dist * math.cos(ang), py + (yAdd or 0), pz + dist * math.sin(ang),
        host.ports.clock.rand, now
      )
    end

    local iceNormal = spawn_ice_on_blade0(3.4, 0)
    local iceNormalId = iceNormal.id
    host:tick_frames(rt, 4, Config.FIXED_DT)
    local normalHit = false
    for _, batch in ipairs(host:get_fx_batches()) do
      for _, ev in ipairs(batch) do
        if (ev.type == Protocol.FX_EVENT_TYPE.ICE_HIT or ev.type == Protocol.FX_EVENT_TYPE.ICE_BREAK)
          and ev.iceId == iceNormalId then
          normalHit = true
        end
      end
    end
    assert.is_true(normalHit, "正常 2m 刀长应能扫到 3.4m 冰块")

    assert.is_true(rt:on_intent(defId, defense_intent()).used)
    advance(host, rt, 0.2)
    assert.is_near(1.2, p.stats.bladeLength, 1e-6)
    assert.is_near(p.stats.bladeLength, host:get_character(defId).attrs[Config.ATTRS.LENGTH], 1e-6)

    local iceDef = spawn_ice_on_blade0(3.4, 0)
    local iceHigh = spawn_ice_on_blade0(1.5, 20.0)
    local iceDefId, iceHighId = iceDef.id, iceHigh.id
    host:tick_frames(rt, 20, Config.FIXED_DT)
    assert.is_near(1.2, p.stats.bladeLength, 1e-6, "0.87s 内防御仍生效")
    local viewDef = rt.arena:get_ice_view()[iceDefId]
    assert.is_not_nil(viewDef)
    assert.are.equal(iceDef.maxHp, viewDef.hp, "收刀至 1.2m 后刀外沿无法触及 3.4m 冰块")
    local viewHigh = rt.arena:get_ice_view()[iceHighId]
    assert.is_not_nil(viewHigh)
    assert.are.equal(iceHigh.maxHp, viewHigh.hp, "高空冰块在收刀期间仍受高度隔离保护")

    advance(host, rt, 1.4)
    assert.is_near(2.0, p.stats.bladeLength, 1e-6)
    local recoveredHit = false
    for _ = 1, 200 do
      host:tick_frames(rt, 1, Config.FIXED_DT)
      for _, batch in ipairs(host:get_fx_batches()) do
        for _, ev in ipairs(batch) do
          if (ev.type == Protocol.FX_EVENT_TYPE.ICE_HIT or ev.type == Protocol.FX_EVENT_TYPE.ICE_BREAK)
            and ev.iceId == iceDefId then
            recoveredHit = true
          end
        end
      end
      if recoveredHit then
        break
      end
    end
    assert.is_true(recoveredHit, "防御结束恢复 2m 后同一冰块应重新被刀阵扫中")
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
  local host = FakeHost.new({ start_time = 500.0, seed = 2445 })
  local serverRt = Runtime.new(host.ports, { targetPopulation = 0, maxBots = 0 })
  serverRt:on_player_join("p1", "Hero")
  CombatTestHelpers.skip_tutorial(serverRt, "p1")
  serverRt:on_player_join("p2", "Foe")
  CombatTestHelpers.skip_tutorial(serverRt, "p2")
  host:set_player_position("p1", 120, 2, 120)
  host:set_player_position("p2", -120, 2, -120)
  CombatTestHelpers.wait_immunity_end(host, serverRt, { "p1", "p2" })
  CombatTestHelpers.park_other_players(host, serverRt, { p1 = true, p2 = true })
  host:set_player_position("p1", 120, 2, 120)
  host:set_player_position("p2", 126, 2, 120)
  CombatTestHelpers.gm_give_item(serverRt, "p1", Config.HELD_ITEM.SPEED_BOOST)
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

describe("issue-244 收刀防御：右下圆钮、触屏与 R、双招互斥、E 与重铸冷却展示", function()
  local session

  after_each(function()
    ClientInit.Destroy()
    if session and session.serverRt then
      session.serverRt:on_close()
    end
    session = nil
  end)

  it("btn_skillDefense 位于 hud.skills.defense，圆钮显示扇形遮罩、秒数与禁用原因并原地重排", function()
    session = make_client_session(1922, 1080)
    local fx = session.fx
    local byName = fx.byName
    local btn = byName.btn_skillDefense
    assert.is_not_nil(btn, "必须创建收刀防御圆钮 btn_skillDefense")
    local mask = byName.mask_skillDefenseCd
    assert.is_not_nil(mask)
    assert.is_not_nil(byName.label_skillDefenseCd)
    assert.is_not_nil(byName.label_skillDefenseReason)
    assert.are.equal("R", byName.label_skillDefenseKey.Text)

    local l = UiLayout.Compute(1922, 1080)
    local r = center_rect_of(btn, fx.rootNode)
    assert.is_near(l.hud.skills.defense.center.x, r.cx, 1.0)
    assert.is_near(l.hud.skills.defense.center.y, r.cy, 1.0)
    assert.is_near(l.hud.skills.defense.size.w, r.w, 1.0)
    assert.is_false(btn.Disabled)
    assert.is_false(mask.Visible)
    assert.are.equal(0.0, overlap_area(r, center_rect_of(byName.btn_skillExpand, fx.rootNode)))
    assert.are.equal(0.0, overlap_area(r, center_rect_of(byName.btn_useHeldItem, fx.rootNode)))

    btn.OnClicked:Fire("p1")
    session.stepAndPump(6)
    assert.is_near(1.2, session.serverRt.players.p1.stats.bladeLength, 1e-5)
    assert.is_true(btn.Disabled)
    assert.is_true(mask.Visible)
    assert.is_true(mask.Percent > 80 and mask.Percent <= 100.01)
    local cdNum = tonumber(byName.label_skillDefenseCd.Text)
    assert.is_not_nil(cdNum)
    assert.is_true(cdNum >= 13 and cdNum <= 15)
    assert.is_true(byName.label_skillDefenseReason.Visible and byName.label_skillDefenseReason.Text ~= "")

    assert.is_true(byName.btn_skillExpand.Disabled)
    assert.matches("锁定", byName.label_skillExpandReason.Text)

    local cdEndBefore = session.serverRt.players.p1.skillCooldowns[DEFENSE_ID]
    for _, size in ipairs({ { 1024, 768 }, { 2402, 1080 }, { 1922, 1080 } }) do
      local createdBefore = #fx.created
      fx.set_device_resolution(size[1], size[2])
      session.pump()
      assert.are.equal(createdBefore, #fx.created, "切分辨率只能原地重排")
      local nl = UiLayout.Compute(size[1], size[2])
      local nr = center_rect_of(btn, fx.rootNode)
      assert.is_near(nl.hud.skills.defense.center.x, nr.cx, 1.0)
      assert.is_near(nl.hud.skills.defense.center.y, nr.cy, 1.0)
      assert.are.equal(0.0, overlap_area(nr, center_rect_of(byName.btn_useHeldItem, fx.rootNode)))
      assert.are.equal(cdEndBefore, session.serverRt.players.p1.skillCooldowns[DEFENSE_ID])
    end
  end)

  it("触屏单击与 R 均生效且重复忽略；E 道具独立；重铸期间仍显示剩余冷却", function()
    session = make_client_session(1920, 1080)
    local fx = session.fx
    local uis = fx.env.game:GetService("UserInputService")
    local p = session.serverRt.players.p1

    uis.InputBegan:Fire({ KeyCode = fx.env.Enums.KeyCode.R }, false)
    session.stepAndPump(6)
    assert.is_near(1.2, p.stats.bladeLength, 1e-5, "R 键应发动收刀防御")
    local cdEnd = p.skillCooldowns[DEFENSE_ID]

    uis.InputBegan:Fire({ KeyCode = fx.env.Enums.KeyCode.R }, false)
    session.stepAndPump(2)
    assert.are.equal(cdEnd, p.skillCooldowns[DEFENSE_ID], "重复按 R 不刷新冷却")

    uis.InputBegan:Fire({ KeyCode = fx.env.Enums.KeyCode.E }, false)
    session.stepAndPump(1)
    assert.are.equal("", p.heldItem, "E 仍正常释放道具")
    assert.is_true(p.speedBoostEnd > session.host.ports.clock.now())
    assert.are.equal(cdEnd, p.skillCooldowns[DEFENSE_ID])

    CombatTestHelpers.gm_break_all_blades(session.serverRt, "p1")
    session.stepAndPump(2)
    assert.is_true(fx.byName.panel_reforge.Visible, "全碎重铸面板应显示")
    assert.is_true(fx.byName.label_skillDefenseCd.Visible, "重铸期间防御按钮仍显示冷却秒数")
    local reforgeCdText = tonumber(fx.byName.label_skillDefenseCd.Text)
    assert.is_not_nil(reforgeCdText)
    assert.is_true(reforgeCdText >= 12 and reforgeCdText <= 15)
    assert.are.equal(cdEnd, p.skillCooldowns[DEFENSE_ID])

    session.host:tick_frames(session.serverRt, math.ceil(15.5 / Config.FIXED_DT), Config.FIXED_DT)
    session.stepAndPump(3)
    assert.is_false(fx.byName.btn_skillDefense.Disabled)
    uis.InputBegan:Fire({ KeyCode = fx.env.Enums.KeyCode.R }, true)
    session.stepAndPump(2)
    assert.is_nil(p.skillActive[DEFENSE_ID])
  end)

  it("同一帧 Q+R 或 R+Q 只生效先处理的一招，另一招锁定且不耗冷却", function()
    for _, order in ipairs({ { "Q", "R" }, { "R", "Q" } }) do
      if session then
        ClientInit.Destroy()
        session.serverRt:on_close()
        session = nil
      end
      session = make_client_session(1920, 1080)
      local fx = session.fx
      local uis = fx.env.game:GetService("UserInputService")
      for _, key in ipairs(order) do
        uis.InputBegan:Fire({ KeyCode = fx.env.Enums.KeyCode[key] }, false)
      end
      session.stepAndPump(6)
      local p = session.serverRt.players.p1
      if order[1] == "Q" then
        assert.is_near(5.0, p.stats.bladeLength, 1e-4)
        assert.is_nil(p.skillActive[DEFENSE_ID])
        assert.is_near(0.0, Protocol.build_hud_payload(p, session.host.ports.clock.now()).defenseCdRemain, 1e-6)
        assert.matches("锁定", fx.byName.label_skillDefenseReason.Text)
        assert.is_true(fx.byName.btn_skillDefense.Disabled)
      else
        assert.is_near(1.2, p.stats.bladeLength, 1e-4)
        assert.is_nil(p.skillActive[EXPAND_ID])
        assert.is_near(0.0, Protocol.build_hud_payload(p, session.host.ports.clock.now()).expandCdRemain, 1e-6)
        assert.matches("锁定", fx.byName.label_skillExpandReason.Text)
        assert.is_true(fx.byName.btn_skillExpand.Disabled)
      end
    end
  end)

  it("保护、眩晕、全碎与锁定原因准确展示在防御按钮上，服务端拒绝不产生假冷却", function()
    session = make_client_session(1920, 1080)
    local byName = session.fx.byName
    local btn = byName.btn_skillDefense
    local p = session.serverRt.players.p1

    local now = session.host.ports.clock.now()
    StateMatrix.apply_stun(p, 5.0, now)
    SyncBroadcast.sync_player(session.serverRt, p, now)
    btn.OnClicked:Fire("p1")
    session.pump()
    assert.is_true(btn.Disabled)
    assert.matches("眩晕", byName.label_skillDefenseReason.Text)
    assert.are.equal(0.0, Protocol.build_hud_payload(p, session.host.ports.clock.now()).defenseCdRemain)

    p.stunEnd = 0.0
    StateMatrix.apply_protected(p, 5.0, session.host.ports.clock.now())
    SyncBroadcast.sync_player(session.serverRt, p, session.host.ports.clock.now())
    session.stepAndPump(1)
    assert.is_true(btn.Disabled)
    assert.matches("保护", byName.label_skillDefenseReason.Text)

    p.protectedEnd = 0.0
    CombatTestHelpers.gm_break_all_blades(session.serverRt, "p1")
    session.stepAndPump(1)
    assert.is_true(btn.Disabled)
    assert.matches("全碎", byName.label_skillDefenseReason.Text)
  end)
end)

local function visible_blade_of(memHost, userId)
  for _, u in ipairs(memHost:get_blade_units()) do
    if u.userId == userId and u.visible and not u.destroyed then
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

describe("issue-244 收刀防御：青蓝表现、近远分层、终止清理与扩张切换", function()
  local session

  after_each(function()
    ClientInit.Destroy()
    if session and session.serverRt then
      session.serverRt:on_close()
    end
    session = nil
  end)

  it("本人显示青蓝内收环、刀身晶簇、晶屑、音效与青蓝刀色，全碎终止立即清理并恢复颜色", function()
    local cfg = VisualAssets.FX_ASSETS.blade_defense
    assert.is_not_nil(cfg, "VisualAssets.FX_ASSETS 必须配置 blade_defense")
    session = make_client_session(1920, 1080)
    local memHost = session.memHost
    session.stepAndPump(3)

    local blade = visible_blade_of(memHost, "p1")
    assert.is_not_nil(blade)
    local baseLen, baseR, baseG = blade.length, blade.color.r, blade.color.g

    session.fx.env.game:GetService("UserInputService").InputBegan:Fire(
      { KeyCode = session.fx.env.Enums.KeyCode.R }, false
    )
    session.stepAndPump(6)

    assert.is_near(1.2, blade.length, 0.08, "可见刀长应随逻辑同步收缩至 1.2m")
    assert.is_near(baseLen * 0.6, blade.length, 0.08)
    assert.are.equal(cfg.bladeColor.r, blade.color.r)
    assert.are.equal(cfg.bladeColor.g, blade.color.g)
    assert.are.equal(cfg.bladeColor.b, blade.color.b)
    assert.are_not.equal(baseR, blade.color.r)
    assert.is_true(baseG > 0)

    local effects = memHost:get_created_effects()
    assert.is_not_nil(find_effect(effects, cfg.ringEffectId), "本人应有冰蓝内收环")
    local crystal = find_effect(effects, cfg.crystalEffectId, "p1")
    assert.is_not_nil(crystal, "本人应有跟随刀身的冰晶特效")
    assert.is_false(crystal.destroyed)
    assert.is_not_nil(find_effect(effects, cfg.shardEffectId), "本人发动应有碎冰特效")
    assert.is_true(has_sound(memHost, cfg.audioId), "本人应有冰晶发动音效")

    local flags = PresentationRules.extract_state_flags(
      session.host:get_character("p1").attrs, session.host.ports.clock.now()
    )
    assert.is_true(flags.blade_defense)

    CombatTestHelpers.gm_break_all_blades(session.serverRt, "p1")
    session.stepAndPump(3)
    for _, e in ipairs(effects) do
      if e.effectId == cfg.crystalEffectId and e.targetUserId == "p1" then
        assert.is_true(e.destroyed, "全碎终止后跟随冰晶必须销毁")
      end
    end
    assert.is_nil(visible_blade_of(memHost, "p1"), "全碎后刀体不可见")
    local flagsAfter = PresentationRules.extract_state_flags(
      session.host:get_character("p1").attrs, session.host.ports.clock.now()
    )
    assert.is_false(flagsAfter.blade_defense)
  end)

  it("自然到期后晶簇销毁、刀色恢复；刀长成长与包络结束同步", function()
    local cfg = VisualAssets.FX_ASSETS.blade_defense
    session = make_client_session(1920, 1080)
    local memHost = session.memHost
    session.stepAndPump(3)
    local blade = visible_blade_of(memHost, "p1")
    local baseR, baseG = blade.color.r, blade.color.g

    session.serverRt:on_intent("p1", defense_intent())
    session.stepAndPump(6)
    assert.is_not_nil(find_effect(memHost:get_created_effects(), cfg.crystalEffectId, "p1"))

    session.host:tick_frames(session.serverRt, math.ceil(2.2 / Config.FIXED_DT), Config.FIXED_DT)
    session.stepAndPump(3)
    local effects = memHost:get_created_effects()
    for _, e in ipairs(effects) do
      if e.effectId == cfg.crystalEffectId and e.targetUserId == "p1" then
        assert.is_true(e.destroyed, "自然到期后跟随冰晶必须销毁")
      end
    end
    assert.are.equal(baseR, blade.color.r)
    assert.are.equal(baseG, blade.color.g)
    assert.is_near(2.0, blade.length, 0.05)
  end)

  it("近处对手保留青蓝核心表现，远处对手只保留青蓝刀色与状态而无数值特效音效", function()
    local cfg = VisualAssets.FX_ASSETS.blade_defense
    session = make_client_session(1920, 1080)
    local memHost = session.memHost
    session.stepAndPump(3)

    session.serverRt:on_intent("p2", defense_intent())
    session.stepAndPump(6)
    local p2Blade = visible_blade_of(memHost, "p2")
    assert.is_not_nil(p2Blade)
    assert.are.equal(cfg.bladeColor.r, p2Blade.color.r)
    assert.are.equal(cfg.bladeColor.g, p2Blade.color.g)
    local effects = memHost:get_created_effects()
    assert.is_not_nil(find_effect(effects, cfg.ringEffectId), "近处对手应有内收环核心效果")
    assert.is_not_nil(find_effect(effects, cfg.crystalEffectId, "p2"), "近处对手应有冰晶核心效果")

    ClientInit.Destroy()
    session.serverRt:on_close()
    session = make_client_session(1920, 1080)
    local farHost = session.memHost
    session.host:set_player_position("p2", 162, 2, 120)
    session.stepAndPump(3)
    session.serverRt:on_intent("p2", { kind = USE_SKILL_KIND, skillId = DEFENSE_ID })
    session.stepAndPump(6)

    local farBlade = visible_blade_of(farHost, "p2")
    assert.is_not_nil(farBlade)
    assert.are.equal(cfg.bladeColor.r, farBlade.color.r, "远处对手仍呈冰蓝刀色")
    assert.are.equal(cfg.bladeColor.b, farBlade.color.b)
    local farEffects = farHost:get_created_effects()
    assert.is_nil(find_effect(farEffects, cfg.ringEffectId), "远处对手不播放内收环")
    assert.is_nil(find_effect(farEffects, cfg.crystalEffectId, "p2"), "远处对手不生成跟随冰晶")
    assert.is_false(has_sound(farHost, cfg.audioId), "远处对手不播放发动音效")
    local farFlags = PresentationRules.extract_state_flags(
      session.host:get_character("p2").attrs, session.host.ports.clock.now()
    )
    assert.is_true(farFlags.blade_defense, "远处对手保留防御状态标志")
  end)

  it("扩张结束后可切换为防御：橙金刀色与刀尾清理，替换为青蓝表现", function()
    local defCfg = VisualAssets.FX_ASSETS.blade_defense
    local expCfg = VisualAssets.FX_ASSETS.blade_expand
    session = make_client_session(1920, 1080)
    local memHost = session.memHost
    session.stepAndPump(3)

    session.serverRt:on_intent("p2", expand_intent())
    session.stepAndPump(6)
    local p2Blade = visible_blade_of(memHost, "p2")
    assert.are.equal(expCfg.bladeColor.r, p2Blade.color.r)
    assert.is_not_nil(find_effect(memHost:get_created_effects(), expCfg.trailEffectId, "p2"))

    session.host:tick_frames(session.serverRt, math.ceil(2.2 / Config.FIXED_DT), Config.FIXED_DT)
    session.stepAndPump(3)
    for _, e in ipairs(memHost:get_created_effects()) do
      if e.effectId == expCfg.trailEffectId and e.targetUserId == "p2" then
        assert.is_true(e.destroyed, "扩张结束刀尾已清理")
      end
    end

    assert.is_true(session.serverRt:on_intent("p2", defense_intent()).used)
    session.stepAndPump(6)
    p2Blade = visible_blade_of(memHost, "p2")
    assert.is_not_nil(p2Blade)
    assert.are.equal(defCfg.bladeColor.r, p2Blade.color.r)
    assert.are.equal(defCfg.bladeColor.g, p2Blade.color.g)
    assert.are.equal(defCfg.bladeColor.b, p2Blade.color.b)
    assert.is_not_nil(find_effect(memHost:get_created_effects(), defCfg.crystalEffectId, "p2"))
  end)

  it("实际客户端消息链路验证耐久、生命、刀长、冷却状态与金属碰撞声", function()
    local cfg = VisualAssets.FX_ASSETS.blade_defense
    session = make_client_session(1920, 1080)
    local memHost = session.memHost
    local serverRt = session.serverRt
    local host = session.host
    local fx = session.fx
    CombatTestHelpers.wait_immunity_end(host, serverRt, { "p1", "p2" })

    session.fx.byName.btn_skillDefense.OnClicked:Fire("p1")
    session.serverRt:on_intent("p2", defense_intent())
    session.stepAndPump(6)
    assert.is_near(1.2, serverRt:get_player_snapshot("p1").stats.bladeLength, 1e-5)
    assert.is_near(1.2, serverRt:get_player_snapshot("p2").stats.bladeLength, 1e-5)
    assert.is_true(host:get_character("p1").attrs[Config.ATTRS.SKILL_DEFENSE_END] > host.ports.clock.now())
    assert.is_true(fx.byName.btn_skillDefense.Disabled)
    assert.are.equal("生效中", fx.byName.label_skillDefenseReason.Text)

    local r = run_single_clash(host, serverRt, "p1", "p2", 100, 100)
    assert.are.equal(80, r.durA)
    assert.are.equal(80, r.durB)
    session.stepAndPump(3)

    assert.is_near(1.2, visible_blade_of(memHost, "p1").length, 0.08)
    assert.is_near(1.2, visible_blade_of(memHost, "p2").length, 0.08)
    assert.are.equal(cfg.bladeColor.r, visible_blade_of(memHost, "p1").color.r)
    assert.is_true(has_sound(memHost, cfg.clashAudioId), "防御拼刀应有冰晶金属碰撞声")

    local p2HpBefore = serverRt:get_player_snapshot("p2").health
    assert.is_true(p2HpBefore > 0)
    -- 让收刀防御方主动贴近命中对手身体，验证生命经真实消息同步到客户端属性
    for _ = 1, 40 do
      local px, py, pz = host.ports.world.get_player_position("p1")
      local ancA = CombatTestHelpers.get_anchor(host, "p1")
      local angA = Geometry.base_angle(ancA, host.ports.clock.now()) + 0.5 * ancA.omegaRad * Config.FIXED_DT
      host:set_player_position("p2", px + 1.55 * math.cos(angA), py, pz + 1.55 * math.sin(angA))
      session.stepAndPump(1)
      if serverRt:get_player_snapshot("p2").health < p2HpBefore then
        break
      end
    end
    assert.is_true(serverRt:get_player_snapshot("p2").health < p2HpBefore, "防御方仍能命中对手身体扣血")
    assert.are.equal(serverRt:get_player_snapshot("p1").health, host:get_character("p1").attrs[Config.ATTRS.HEALTH])
  end)
end)
