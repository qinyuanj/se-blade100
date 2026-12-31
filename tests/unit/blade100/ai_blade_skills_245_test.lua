local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
local Protocol = require("common.protocol.api").Protocol
local StateMatrix = require("server.core.api").StateMatrix
local Runtime = require("server.app.api").Runtime
local CombatSettlement = require("server.app.combat_settlement")
local AiConfig = require("server.ai_bots.ai_config")
local AiSkillPolicy = require("server.ai_bots.ai_skill_policy")
local FakeHost = require("tests.support.fake_host")
local CombatTestHelpers = require("tests.support.combat_test_helpers")

local EXPAND_ID = Config.BLADE_SKILL.EXPAND
local DEFENSE_ID = Config.BLADE_SKILL.DEFENSE
local ATTRS = Config.ATTRS
local FX = Protocol.FX_EVENT_TYPE
local DT = Config.FIXED_DT

local function make_runtime(seed, opts)
  opts = opts or {}
  local host = FakeHost.new({ start_time = 100.0, seed = seed })
  local rt = Runtime.new(host.ports, {
    aiEnabled = true,
    targetPopulation = opts.targetPopulation or 3,
    maxBots = opts.maxBots or 4,
    aiSkillsEnabled = opts.aiSkillsEnabled,
  })
  rt:on_player_join("anchor", "Anchor")
  CombatTestHelpers.skip_tutorial(rt, "anchor")
  host:set_player_position("anchor", 0.0, Config.SPAWN_DEFAULT_Y, -20.0)
  StateMatrix.apply_protected(rt.players.anchor, 600.0, host.ports.clock.now())
  return host, rt
end

local function spawn_bot(host, rt, opts)
  local snap = rt:spawn_bot(opts)
  assert.is_not_nil(snap, "AI 蛋仔生成失败")
  host:set_player_position(
    snap.userId,
    opts.x or 0.0,
    opts.y or Config.SPAWN_DEFAULT_Y,
    opts.z or 0.0
  )
  return snap.userId
end

local function tick_seconds(host, rt, seconds)
  local frames = math.ceil((seconds or 0.0) / DT - 1e-9)
  host:tick_frames(rt, frames, DT)
end

local function skill_events_for(host, uid, fromBatch)
  local out = {}
  local batches = host:get_fx_batches()
  for i = (fromBatch or 0) + 1, #batches do
    for _, ev in ipairs(batches[i]) do
      if ev.userId == uid and (ev.type == FX.BLADE_SKILL_STARTED or ev.type == FX.BLADE_SKILL_ENDED) then
        out[#out + 1] = ev
      end
    end
  end
  return out
end

local function first_started_for(host, uid, fromBatch)
  local events = skill_events_for(host, uid, fromBatch)
  for _, ev in ipairs(events) do
    if ev.type == FX.BLADE_SKILL_STARTED then
      return ev
    end
  end
  return nil
end

local function count_started_for(host, uid, fromBatch, skillId)
  local count = 0
  local events = skill_events_for(host, uid, fromBatch)
  for _, ev in ipairs(events) do
    if ev.type == FX.BLADE_SKILL_STARTED and (skillId == nil or ev.skillId == skillId) then
      count = count + 1
    end
  end
  return count
end

local function add_real_foe(host, rt, x, z)
  rt:on_player_join("foe", "Foe")
  CombatTestHelpers.skip_tutorial(rt, "foe")
  host:set_player_position("foe", x or 80.0, Config.SPAWN_DEFAULT_Y, z or 80.0)
end

local function skill_intent(skillId)
  return { kind = Config.INTENT_KIND.USE_BLADE_SKILL, skillId = skillId }
end

describe("issue-245 AI 蛋仔双招：普通档接近扩张与统一结算链路", function()
  local host
  local rt

  after_each(function()
    if rt then
      rt:on_close()
      rt = nil
    end
  end)

  it("普通档靠近合适攻击范围后经双招统一入口发动扩张，按反应延迟生效并下发事件、刀长属性与冷却", function()
    host, rt = make_runtime(2451)
    local botA = spawn_bot(host, rt, { tier = "standard", archetype = "brawler", x = 0.0, z = 0.0 })
    local botB = spawn_bot(host, rt, { tier = "novice", archetype = "farmer", x = 60.0, z = 0.0 })
    tick_seconds(host, rt, 2.2)

    local beforeBatch = #host:get_fx_batches()
    host:set_player_position(botB, 4.2, Config.SPAWN_DEFAULT_Y, 0.0)
    local tPlaced = host.ports.clock.now()
    tick_seconds(host, rt, 1.0)

    local ev = first_started_for(host, botA, beforeBatch)
    assert.is_not_nil(ev, "普通档 AI 蛋仔应在 4.2m 合适攻击范围发动刀阵扩张")
    assert.are.equal(EXPAND_ID, ev.skillId)
    assert.is_near(2.0, ev.duration, 1e-6)
    assert.is_true(
      ev.serverTime >= tPlaced + 0.18 - 1e-6,
      "扩张不得早于普通档反应延迟，实际间隔 " .. tostring(ev.serverTime - tPlaced)
    )
    assert.is_true(ev.serverTime <= tPlaced + 0.8, "普通档应在反应延迟后短时间内发动")
    assert.is_near(10.0, ev.cooldownEnd - ev.serverTime, 1e-6)

    local char = host:get_character(botA)
    assert.is_true(char.attrs[ATTRS.LENGTH] > 4.9, "客户端可见刀长属性应展开到 5m")
    assert.is_true(char.attrs[ATTRS.SKILL_EXPAND_END] > host.ports.clock.now())
    assert.is_near(ev.cooldownEnd, char.attrs[ATTRS.SKILL_EXPAND_CD_END], 1e-5)
    assert.is_near(5.0, rt:get_player_snapshot(botA).stats.bladeLength, 1e-5)
  end)

  it("普通档处于劣势且对手近身时发动收刀防御，刀长属性收缩并进入 15s 独立冷却", function()
    host, rt = make_runtime(2452, { targetPopulation = 3, maxBots = 1 })
    rt:on_player_join("foe", "Foe")
    CombatTestHelpers.skip_tutorial(rt, "foe")
    host:set_player_position("foe", 80.0, Config.SPAWN_DEFAULT_Y, 80.0)
    local botA = spawn_bot(host, rt, { tier = "standard", archetype = "brawler", x = 0.0, z = 0.0 })
    tick_seconds(host, rt, 5.1)
    CombatTestHelpers.gm_upgrade(rt, "foe", "lv", 10)

    local beforeBatch = #host:get_fx_batches()
    host:set_player_position("foe", 2.0, Config.SPAWN_DEFAULT_Y, 0.0)
    local tPlaced = host.ports.clock.now()
    tick_seconds(host, rt, 1.0)

    local ev = first_started_for(host, botA, beforeBatch)
    assert.is_not_nil(ev, "普通档在强敌近身劣势下应收刀防御")
    assert.are.equal(DEFENSE_ID, ev.skillId)
    assert.is_true(ev.serverTime >= tPlaced + 0.18 - 1e-6)
    assert.is_near(2.0, ev.duration, 1e-6)
    assert.is_near(15.0, ev.cooldownEnd - ev.serverTime, 1e-6)

    local char = host:get_character(botA)
    assert.is_near(1.2, char.attrs[ATTRS.LENGTH], 1e-4)
    assert.is_true(char.attrs[ATTRS.SKILL_DEFENSE_END] > host.ports.clock.now())
    assert.is_near(ev.cooldownEnd, char.attrs[ATTRS.SKILL_DEFENSE_CD_END], 1e-5)
    assert.is_near(1.2, rt:get_player_snapshot(botA).stats.bladeLength, 1e-4)
  end)

  it("互斥锁定阻止双开且冷却期间不重复发动，独立冷却结束后可再次发动", function()
    host, rt = make_runtime(2453, { targetPopulation = 3, maxBots = 3 })
    local botA = spawn_bot(host, rt, { tier = "standard", archetype = "brawler", x = 0.0, z = 0.0 })
    local botB = spawn_bot(host, rt, { tier = "novice", archetype = "farmer", x = 60.0, z = 0.0 })
    tick_seconds(host, rt, 2.2)

    local beforeBatch = #host:get_fx_batches()
    host:set_player_position(botB, 4.2, Config.SPAWN_DEFAULT_Y, 0.0)
    tick_seconds(host, rt, 0.8)
    local expand1 = first_started_for(host, botA, beforeBatch)
    assert.is_not_nil(expand1)
    assert.are.equal(EXPAND_ID, expand1.skillId)

    -- 扩张生效期间制造劣势并拉近，仍应被互斥锁定禁止收刀防御
    rt.players[botA].health = 100.0
    host:set_player_position(botB, 2.0, Config.SPAWN_DEFAULT_Y, 0.0)
    tick_seconds(host, rt, 1.4)
    local activeEvents = skill_events_for(host, botA, beforeBatch)
    for _, ev in ipairs(activeEvents) do
      assert.is_true(
        ev.type == FX.BLADE_SKILL_STARTED and ev.skillId == EXPAND_ID,
        "扩张生效期间不得双开另一招"
      )
    end

    -- 扩张结束后仍处劣势，收刀防御应可发动
    tick_seconds(host, rt, 1.0)
    assert.are.equal(1, count_started_for(host, botA, beforeBatch, DEFENSE_ID), "扩张结束后应发动收刀防御")

    -- 恢复均势并把对手拉到扩张边缘，等待冷却结束前不得再次发动扩张
    rt.players[botA].health = Config.BASE_MAX_HEALTH
    host:set_player_position(botB, 4.2, Config.SPAWN_DEFAULT_Y, 0.0)
    tick_seconds(host, rt, 2.0)
    assert.are.equal(1, count_started_for(host, botA, beforeBatch, EXPAND_ID), "扩张冷却期间不得重复发动")
    assert.are.equal(1, count_started_for(host, botA, beforeBatch, DEFENSE_ID), "防御冷却期间不得重复发动")

    tick_seconds(host, rt, 6.6)
    local expands = {}
    for _, ev in ipairs(skill_events_for(host, botA, beforeBatch)) do
      if ev.type == FX.BLADE_SKILL_STARTED and ev.skillId == EXPAND_ID then
        expands[#expands + 1] = ev
      end
    end
    assert.is_true(#expands >= 2, "10s 冷却结束后应再次发动扩张")
    assert.is_true(expands[2].serverTime >= expand1.cooldownEnd - 1e-6)
    assert.is_near(10.0, expands[2].cooldownEnd - expands[2].serverTime, 1e-6)
  end)

  it("保护期间禁止发动，保护结束后恢复发动", function()
    host, rt = make_runtime(2454, { targetPopulation = 3, maxBots = 3 })
    local spawnTime = host.ports.clock.now()
    local botA = spawn_bot(host, rt, { tier = "standard", archetype = "brawler", x = 0.0, z = 0.0 })
    local botB = spawn_bot(host, rt, { tier = "novice", archetype = "farmer", x = 4.2, z = 0.0 })
    assert.is_not_nil(botB)
    local beforeBatch = #host:get_fx_batches()

    tick_seconds(host, rt, 1.7)
    assert.are.equal(0, count_started_for(host, botA, beforeBatch), "出生保护期间不得发动")
    tick_seconds(host, rt, 1.2)
    local ev = first_started_for(host, botA, beforeBatch)
    assert.is_not_nil(ev, "保护结束后应恢复发动")
    assert.is_true(ev.serverTime >= spawnTime + 2.0 - 1e-6)

    host:set_player_position(botB, 60.0, Config.SPAWN_DEFAULT_Y, 0.0)
    tick_seconds(host, rt, 10.2)
    local beforeProtect = #host:get_fx_batches()
    StateMatrix.apply_protected(rt.players[botA], 1.0, host.ports.clock.now())
    host:set_player_position(botB, 4.2, Config.SPAWN_DEFAULT_Y, 0.0)
    tick_seconds(host, rt, 0.8)
    assert.are.equal(0, count_started_for(host, botA, beforeProtect), "再次处于保护期间不得发动")
    tick_seconds(host, rt, 0.6)
    assert.is_true(count_started_for(host, botA, beforeProtect) > 0, "保护解除后应恢复发动")
  end)

  it("反应延迟后目标进入保护则取消发动且不扣冷却", function()
    host, rt = make_runtime(2455, { targetPopulation = 3, maxBots = 3 })
    local botA = spawn_bot(host, rt, { tier = "standard", archetype = "brawler", x = 0.0, z = 0.0 })
    local botB = spawn_bot(host, rt, { tier = "novice", archetype = "farmer", x = 60.0, z = 0.0 })
    tick_seconds(host, rt, 2.2)

    local beforeBatch = #host:get_fx_batches()
    host:set_player_position(botB, 4.2, Config.SPAWN_DEFAULT_Y, 0.0)
    tick_seconds(host, rt, 0.1)
    StateMatrix.apply_protected(rt.players[botB], 1.0, host.ports.clock.now())
    tick_seconds(host, rt, 0.9)

    assert.are.equal(0, count_started_for(host, botA, beforeBatch), "目标进入保护后不得白白发动")
    assert.are.equal(0.0, host:get_character(botA).attrs[ATTRS.SKILL_EXPAND_CD_END] or 0.0)

    tick_seconds(host, rt, 0.6)
    assert.is_not_nil(first_started_for(host, botA, beforeBatch), "目标保护结束后应重新决策并发动")
  end)

  it("反应延迟后自身受眩晕则取消待发动作且不扣冷却", function()
    host, rt = make_runtime(2456, { targetPopulation = 3, maxBots = 3 })
    local botA = spawn_bot(host, rt, { tier = "standard", archetype = "brawler", x = 0.0, z = 0.0 })
    local botB = spawn_bot(host, rt, { tier = "novice", archetype = "farmer", x = 60.0, z = 0.0 })
    tick_seconds(host, rt, 2.2)

    local beforeBatch = #host:get_fx_batches()
    host:set_player_position(botB, 4.2, Config.SPAWN_DEFAULT_Y, 0.0)
    tick_seconds(host, rt, 0.1)
    StateMatrix.apply_stun(rt.players[botA], 1.0, host.ports.clock.now())
    host:set_player_position(botB, 60.0, Config.SPAWN_DEFAULT_Y, 0.0)
    tick_seconds(host, rt, 1.2)

    assert.are.equal(0, count_started_for(host, botA, beforeBatch), "眩晕时待发动作应取消且不发动")
    assert.are.equal(0.0, host:get_character(botA).attrs[ATTRS.SKILL_EXPAND_CD_END] or 0.0)
  end)
end)

describe("issue-245 AI 蛋仔双招：分档决策差异", function()
  local host
  local rt

  after_each(function()
    if rt then
      rt:on_close()
      rt = nil
    end
  end)

  it("困难档识别对手扩张后的刀长，在对手扩张压制距离选择收刀防御", function()
    host, rt = make_runtime(2461, { targetPopulation = 3, maxBots = 1 })
    add_real_foe(host, rt, 80.0, 80.0)
    local botA = spawn_bot(host, rt, { tier = "elite", archetype = "brawler", x = 0.0, z = 0.0 })
    tick_seconds(host, rt, 5.1)
    assert.is_true(rt:on_intent("foe", skill_intent(EXPAND_ID)).used)

    local beforeBatch = #host:get_fx_batches()
    host:set_player_position("foe", 5.0, Config.SPAWN_DEFAULT_Y, 0.0)
    tick_seconds(host, rt, 0.8)
    local ev = first_started_for(host, botA, beforeBatch)
    assert.is_not_nil(ev, "困难档应识别 3m 扩张刀长并选择收刀防御")
    assert.are.equal(DEFENSE_ID, ev.skillId)
    assert.is_true(ev.serverTime >= host.ports.clock.now() - 0.8 + 0.08 - 1e-6)
  end)

  it("困难档面对近身无敌对手尝试收刀防御，面对保护对手不发动", function()
    host, rt = make_runtime(2462, { targetPopulation = 3, maxBots = 1 })
    add_real_foe(host, rt, 80.0, 80.0)
    local botA = spawn_bot(host, rt, { tier = "elite", archetype = "brawler", x = 0.0, z = 0.0 })
    tick_seconds(host, rt, 5.1)

    CombatTestHelpers.gm_apply_shield(rt, "foe")
    local beforeShield = #host:get_fx_batches()
    host:set_player_position("foe", 3.0, Config.SPAWN_DEFAULT_Y, 0.0)
    tick_seconds(host, rt, 0.8)
    local ev = first_started_for(host, botA, beforeShield)
    assert.is_not_nil(ev, "困难档面对近身无敌对手应收刀防御")
    assert.are.equal(DEFENSE_ID, ev.skillId)

    rt.players.foe.invulnerableEnd = 0.0
    StateMatrix.apply_protected(rt.players.foe, 5.0, host.ports.clock.now())
    local beforeProt = #host:get_fx_batches()
    tick_seconds(host, rt, 2.5)
    assert.are.equal(0, count_started_for(host, botA, beforeProt), "保护目标不应触发双招")
  end)

  it("困难档在收刀防御冷却中遇扩张强敌改选扩张，自身冷却参与决策", function()
    host, rt = make_runtime(2463, { targetPopulation = 3, maxBots = 1 })
    add_real_foe(host, rt, 80.0, 80.0)
    local botA = spawn_bot(host, rt, { tier = "elite", archetype = "brawler", x = 0.0, z = 0.0 })
    tick_seconds(host, rt, 5.1)
    CombatTestHelpers.gm_upgrade(rt, "foe", "lv", 10)

    local beforeDefense = #host:get_fx_batches()
    host:set_player_position("foe", 2.0, Config.SPAWN_DEFAULT_Y, 0.0)
    tick_seconds(host, rt, 0.8)
    local defenseEv = first_started_for(host, botA, beforeDefense)
    assert.is_not_nil(defenseEv)
    assert.are.equal(DEFENSE_ID, defenseEv.skillId)

    host:set_player_position("foe", 60.0, Config.SPAWN_DEFAULT_Y, 0.0)
    tick_seconds(host, rt, 2.4)
    assert.is_true(rt:on_intent("foe", skill_intent(EXPAND_ID)).used)
    host:set_player_position("foe", 4.5, Config.SPAWN_DEFAULT_Y, 0.0)
    local beforeExpand = #host:get_fx_batches()
    tick_seconds(host, rt, 0.8)
    local expandEv = first_started_for(host, botA, beforeExpand)
    assert.is_not_nil(expandEv, "防御冷却中遇扩张强敌应改选扩张")
    assert.are.equal(EXPAND_ID, expandEv.skillId)
  end)

  it("简单档低频尝试，前 3 秒不发动，随后在合适距离发动扩张", function()
    host, rt = make_runtime(2464, { targetPopulation = 3, maxBots = 3 })
    local botA = spawn_bot(host, rt, { tier = "novice", archetype = "brawler", x = 0.0, z = 0.0 })
    local botB = spawn_bot(host, rt, { tier = "novice", archetype = "farmer", x = 60.0, z = 0.0 })
    tick_seconds(host, rt, 2.2)

    local beforeBatch = #host:get_fx_batches()
    host:set_player_position(botB, 4.2, Config.SPAWN_DEFAULT_Y, 0.0)
    local tPlaced = host.ports.clock.now()
    tick_seconds(host, rt, 3.0)
    assert.are.equal(0, count_started_for(host, botA, beforeBatch), "简单档低频，前 3 秒不应发动")
    tick_seconds(host, rt, 1.8)
    local ev = first_started_for(host, botA, beforeBatch)
    assert.is_not_nil(ev, "简单档低频窗口后应偶尔发动扩张")
    assert.are.equal(EXPAND_ID, ev.skillId)
    assert.is_true(ev.serverTime >= tPlaced + 3.0)
  end)

  it("简单档对保护目标存在误判发动概率，普通档不在保护目标上浪费双招", function()
    host, rt = make_runtime(2465, { targetPopulation = 3, maxBots = 3 })
    local botNovice = spawn_bot(host, rt, { tier = "novice", archetype = "brawler", x = 0.0, z = 0.0 })
    local botTarget = spawn_bot(host, rt, { tier = "novice", archetype = "farmer", x = 60.0, z = 0.0 })
    tick_seconds(host, rt, 2.2)
    StateMatrix.apply_protected(rt.players[botTarget], 60.0, host.ports.clock.now())
    host:set_player_position(botTarget, 3.0, Config.SPAWN_DEFAULT_Y, 0.0)
    local beforeNovice = #host:get_fx_batches()
    tick_seconds(host, rt, 30.0)
    assert.is_true(
      count_started_for(host, botNovice, beforeNovice) > 0,
      "简单档应在足够长窗口内出现误判发动"
    )

    rt:on_close()
    host, rt = make_runtime(2466, { targetPopulation = 3, maxBots = 1 })
    add_real_foe(host, rt, 80.0, 80.0)
    local botStandard = spawn_bot(host, rt, { tier = "standard", archetype = "brawler", x = 0.0, z = 0.0 })
    tick_seconds(host, rt, 5.1)
    StateMatrix.apply_protected(rt.players.foe, 5.0, host.ports.clock.now())
    host:set_player_position("foe", 3.0, Config.SPAWN_DEFAULT_Y, 0.0)
    local beforeStd = #host:get_fx_batches()
    tick_seconds(host, rt, 1.5)
    assert.are.equal(0, count_started_for(host, botStandard, beforeStd), "普通档不得对保护目标发动")
  end)
end)

describe("issue-245 AI 蛋仔双招：远近 LOD 决策频率", function()
  local function measure_first_cast(anchorX, anchorZ, seed, waitSeconds)
    local host, rt = make_runtime(seed, { targetPopulation = 3, maxBots = 3 })
    host:set_player_position("anchor", anchorX, Config.SPAWN_DEFAULT_Y, anchorZ)
    local botA = spawn_bot(host, rt, { tier = "standard", archetype = "brawler", x = 0.0, z = 0.0 })
    local botB = spawn_bot(host, rt, { tier = "novice", archetype = "farmer", x = 60.0, z = 0.0 })
    tick_seconds(host, rt, 2.2)

    local before = #host:get_fx_batches()
    host:set_player_position(botB, 4.2, Config.SPAWN_DEFAULT_Y, 0.0)
    local tPlaced = host.ports.clock.now()
    tick_seconds(host, rt, waitSeconds)
    local ev = first_started_for(host, botA, before)
    local castDelay = ev and (ev.serverTime - tPlaced) or nil
    rt:on_close()
    return castDelay
  end

  it("远离真人玩家时按 LOD 降低双招决策频率，靠近后恢复正常决策速度", function()
    local nearDelay = measure_first_cast(0.0, -20.0, 2471, 1.5)
    local midDelay = measure_first_cast(100.0, -20.0, 2471, 3.0)
    assert.is_not_nil(nearDelay, "LOD0 应在窗口内发动")
    assert.is_not_nil(midDelay, "LOD1 在窗口内仍应完成一次低频决策")
    assert.is_true(nearDelay <= 0.8, "LOD0 应接近立即决策，实际 " .. tostring(nearDelay))
    assert.is_true(midDelay >= 1.5, "LOD1 应明显降低双招决策频率，实际 " .. tostring(midDelay))
    assert.is_true(midDelay > nearDelay + 0.7, "LOD1 明显慢于 LOD0")
  end)

  it("LOD2 远距不扫敌不发动双招，真人玩家靠近后恢复", function()
    local host, rt = make_runtime(2472, { targetPopulation = 3, maxBots = 3 })
    host:set_player_position("anchor", 140.0, Config.SPAWN_DEFAULT_Y, 0.0)
    local botA = spawn_bot(host, rt, { tier = "standard", archetype = "brawler", x = 0.0, z = 0.0 })
    local botB = spawn_bot(host, rt, { tier = "novice", archetype = "farmer", x = 60.0, z = 0.0 })
    tick_seconds(host, rt, 2.2)

    local before = #host:get_fx_batches()
    host:set_player_position(botB, 4.2, Config.SPAWN_DEFAULT_Y, 0.0)
    tick_seconds(host, rt, 2.0)
    assert.are.equal(0, count_started_for(host, botA, before), "LOD2 远端不应发动双招")

    local beforeNear = #host:get_fx_batches()
    host:set_player_position("anchor", 0.0, Config.SPAWN_DEFAULT_Y, -20.0)
    local tMove = host.ports.clock.now()
    tick_seconds(host, rt, 2.0)
    local ev = first_started_for(host, botA, beforeNear)
    assert.is_not_nil(ev, "真人玩家靠近后应恢复发动")
    assert.is_true(ev.serverTime - tMove <= 1.5)
    rt:on_close()
  end)

  it("进入反应延迟后切到 LOD2 仍按原反应延迟结算，不被 LOD2 思考步长或感知裁剪拖延/取消", function()
    local h, r = make_runtime(2473, { targetPopulation = 3, maxBots = 3 })
    h:set_player_position("anchor", -50.0, Config.SPAWN_DEFAULT_Y, -20.0)
    local botA = spawn_bot(h, r, { tier = "standard", archetype = "brawler", x = -50.0, z = 0.0 })
    local botB = spawn_bot(h, r, { tier = "novice", archetype = "farmer", x = -20.0, z = 0.0 })
    tick_seconds(h, r, 2.2)
    while (r.tick % 15) ~= 11 do
      h:tick_frames(r, 1, DT)
    end

    local before = #h:get_fx_batches()
    local tPlaced = h.ports.clock.now()
    h:set_player_position(botB, -45.8, Config.SPAWN_DEFAULT_Y, 0.0)
    tick_seconds(h, r, 3 * DT)
    h:set_player_position("anchor", 90.0, Config.SPAWN_DEFAULT_Y, 0.0)
    tick_seconds(h, r, 1.2)

    local ev = first_started_for(h, botA, before)
    assert.is_not_nil(ev, "已决策进入反应延迟的扩张不应因切到 LOD2 而被取消")
    local delay = ev.serverTime - tPlaced
    assert.is_true(delay >= 0.18 - 1e-6, "不得早于反应延迟生效，实际 " .. tostring(delay))
    assert.is_true(delay <= 0.45, "应在反应延迟到期当拍生效而非等下一次 LOD2 思考，实际 " .. tostring(delay))
    r:on_close()
  end)
end)

describe("issue-245 AI 蛋仔双招：战斗结算与复活继承", function()
  local host
  local rt

  after_each(function()
    if rt then
      rt:on_close()
      rt = nil
    end
  end)

  local function place_target_on_blade_ray(h, runtime, attackerId, targetId, distance)
    local now = h.ports.clock.now()
    local anchor = CombatTestHelpers.get_anchor(h, attackerId)
    local snap = runtime:get_player_snapshot(attackerId)
    local slot = CombatTestHelpers.find_alive_blade_slot(snap) or 0
    local ang = Geometry.slot_angle(Geometry.base_angle(anchor, now + DT * 0.5), slot, snap.bladeCount)
    local ax, ay, az = h.ports.world.get_player_position(attackerId)
    h:set_player_position(
      targetId,
      ax + distance * math.cos(ang),
      ay or Config.SPAWN_DEFAULT_Y,
      az + distance * math.sin(ang)
    )
  end

  local function tick_keeping_target_on_blade_ray(h, runtime, attackerId, targetId, distance, seconds)
    local frames = math.ceil(seconds / DT - 1e-9)
    for _ = 1, frames do
      place_target_on_blade_ray(h, runtime, attackerId, targetId, distance)
      h:tick_frames(runtime, 1, DT)
    end
  end

  it("AI 之间经统一双招结算造成实际伤害", function()
    host, rt = make_runtime(2481, { targetPopulation = 3, maxBots = 2 })
    local botA = spawn_bot(host, rt, { tier = "standard", archetype = "brawler", x = 15.0, z = 15.0 })
    local botB = spawn_bot(host, rt, { tier = "novice", archetype = "farmer", x = 60.0, z = 60.0 })
    tick_seconds(host, rt, 2.2)
    StateMatrix.apply_stun(rt.players[botB], 5.0, host.ports.clock.now())
    for i = 1, (rt.players[botB].stats.bladeCount or 0) do
      rt.players[botB].blades[i] = 0
    end
    local hpBefore = rt:get_player_snapshot(botB).health
    local beforeBatch = #host:get_fx_batches()
    tick_keeping_target_on_blade_ray(host, rt, botA, botB, 4.3, 2.2)

    local ev = first_started_for(host, botA, beforeBatch)
    assert.is_not_nil(ev, "AI 应对同层 AI 目标发动双招")
    assert.are.equal(EXPAND_ID, ev.skillId)
    local hpAfter = rt:get_player_snapshot(botB).health
    assert.is_true(hpAfter < hpBefore, "AI 之间扩张命中应扣减目标生命")
  end)

  it("AI 对真人经统一双招结算造成实际伤害", function()
    host, rt = make_runtime(2482, { targetPopulation = 3, maxBots = 1 })
    add_real_foe(host, rt, 80.0, 80.0)
    local botA = spawn_bot(host, rt, { tier = "standard", archetype = "brawler", x = 15.0, z = 15.0 })
    tick_seconds(host, rt, 5.1)
    CombatTestHelpers.gm_break_all_blades(rt, "foe")
    StateMatrix.apply_stun(rt.players.foe, 5.0, host.ports.clock.now())
    local hpBefore = rt:get_player_snapshot("foe").health
    local beforeBatch = #host:get_fx_batches()
    tick_keeping_target_on_blade_ray(host, rt, botA, "foe", 4.3, 2.2)

    local ev = first_started_for(host, botA, beforeBatch)
    assert.is_not_nil(ev, "AI 应对真人目标发动双招")
    assert.are.equal(EXPAND_ID, ev.skillId)
    local hpAfter = rt:get_player_snapshot("foe").health
    assert.is_true(hpAfter < hpBefore, "AI 扩张命中真人应扣减真人生命")
  end)

  local function run_until_started(hostRef, rtRef, botUid, maxSeconds, fromBatch)
    local frames = math.ceil(maxSeconds / DT)
    for _ = 1, frames do
      hostRef:tick_frames(rtRef, 1, DT)
      local ev = first_started_for(hostRef, botUid, fromBatch)
      if ev then
        return ev
      end
    end
    return nil
  end

  it("AI 已发动后遭眩晕仍按原 2s 时长生效并自然到期，不提前终止也不延长", function()
    host, rt = make_runtime(2483, { targetPopulation = 3, maxBots = 3 })
    local botA = spawn_bot(host, rt, { tier = "standard", archetype = "brawler", x = 15.0, z = 15.0 })
    local botB = spawn_bot(host, rt, { tier = "novice", archetype = "farmer", x = 50.0, z = 50.0 })
    tick_seconds(host, rt, 2.2)

    local beforeBatch = #host:get_fx_batches()
    host:set_player_position(botB, 19.2, Config.SPAWN_DEFAULT_Y, 15.0)
    local ev = run_until_started(host, rt, botA, 1.0, beforeBatch)
    assert.is_not_nil(ev)
    assert.are.equal(EXPAND_ID, ev.skillId)
    tick_seconds(host, rt, 0.3)
    assert.is_not_nil(rt.players[botA].skillActive[EXPAND_ID])

    StateMatrix.apply_stun(rt.players[botA], 5.0, host.ports.clock.now())
    tick_seconds(host, rt, 0.3)
    assert.is_not_nil(rt.players[botA].skillActive[EXPAND_ID], "眩晕不得提前终止已生效的扩张")

    local remainToEnd = (ev.activeEnd - 0.2) - host.ports.clock.now()
    if remainToEnd > 0 then
      tick_seconds(host, rt, remainToEnd)
    end
    assert.is_not_nil(rt.players[botA].skillActive[EXPAND_ID], "到期前仍处于扩张生效期")
    assert.is_near(5.0, host:get_character(botA).attrs[ATTRS.LENGTH], 1e-4)

    tick_seconds(host, rt, 0.35)
    assert.is_nil(rt.players[botA].skillActive[EXPAND_ID], "眩晕中仍按原 endAt 自然到期")
    local sawExpired = false
    for _, e in ipairs(skill_events_for(host, botA, beforeBatch)) do
      if e.type == FX.BLADE_SKILL_ENDED then
        if e.reason == "expired" then
          sawExpired = true
        end
        assert.is_true(e.serverTime >= ev.serverTime + 1.9 - 1e-4, "不得提前下发结束事件")
      end
    end
    assert.is_true(sawExpired, "应下发 expired 结束反馈事件")
  end)

  it("AI 全碎立即终止已发动效果且不返还冷却，全碎期间禁止再次发动", function()
    host, rt = make_runtime(2484, { targetPopulation = 3, maxBots = 3 })
    local botA = spawn_bot(host, rt, { tier = "standard", archetype = "brawler", x = 15.0, z = 15.0 })
    local botB = spawn_bot(host, rt, { tier = "novice", archetype = "farmer", x = 50.0, z = 50.0 })
    tick_seconds(host, rt, 2.2)

    local beforeBatch = #host:get_fx_batches()
    host:set_player_position(botB, 19.2, Config.SPAWN_DEFAULT_Y, 15.0)
    local ev = run_until_started(host, rt, botA, 1.0, beforeBatch)
    assert.is_not_nil(ev)
    tick_seconds(host, rt, 0.3)

    local pBot = rt.players[botA]
    for i = 1, (pBot.stats.bladeCount or 0) do
      pBot.blades[i] = 0
    end
    tick_seconds(host, rt, 0.2)

    assert.is_nil(pBot.skillActive[EXPAND_ID], "全碎应立即终止扩张")
    assert.are.equal(ev.cooldownEnd, pBot.skillCooldowns[EXPAND_ID], "全碎终止不清除也不重置冷却")
    local sawShattered = false
    for _, e in ipairs(skill_events_for(host, botA, beforeBatch)) do
      if e.type == FX.BLADE_SKILL_ENDED and e.reason == "shattered" then
        sawShattered = true
      end
    end
    assert.is_true(sawShattered, "应下发 shattered 结束反馈事件")

    local afterShatterBatch = #host:get_fx_batches()
    tick_seconds(host, rt, 1.0)
    assert.are.equal(0, count_started_for(host, botA, afterShatterBatch), "全碎与冷却期间均不得再发动")
  end)

  it("AI 阵亡立即终止效果，免费复活继承剩余防御冷却且不重复发动", function()
    host, rt = make_runtime(2485, { targetPopulation = 3, maxBots = 2 })
    add_real_foe(host, rt, 80.0, 80.0)
    local botA = spawn_bot(host, rt, { tier = "standard", archetype = "brawler", x = 15.0, z = 15.0 })
    tick_seconds(host, rt, 5.1)
    CombatTestHelpers.gm_upgrade(rt, "foe", "lv", 10)

    local beforeBatch = #host:get_fx_batches()
    host:set_player_position("foe", 17.0, Config.SPAWN_DEFAULT_Y, 15.0)
    local ev = run_until_started(host, rt, botA, 1.5, beforeBatch)
    assert.is_not_nil(ev, "劣势近身应先发动收刀防御")
    assert.are.equal(DEFENSE_ID, ev.skillId)
    tick_seconds(host, rt, 0.3)
    assert.is_not_nil(rt.players[botA].skillActive[DEFENSE_ID])

    host:set_player_position("foe", 80.0, Config.SPAWN_DEFAULT_Y, 80.0)
    local pBotPre = rt.players[botA]
    local deathFx = {}
    CombatSettlement.enter_dead_state(rt, pBotPre, nil, nil, host.ports.clock.now(), false, deathFx)
    if #deathFx > 0 then
      rt._net.broadcast_fx(Protocol.pack_fx_batch(deathFx))
    end
    local pBot = rt.players[botA]
    assert.are.equal(Config.PLAYER_STATE.DEAD, pBot.state)
    assert.is_nil(pBot.skillActive[DEFENSE_ID], "阵亡立即终止防御效果")
    assert.are.equal(ev.cooldownEnd, pBot.skillCooldowns[DEFENSE_ID], "阵亡保留剩余冷却时间戳")
    local sawDeadEnd = false
    for _, e in ipairs(skill_events_for(host, botA, beforeBatch)) do
      if e.type == FX.BLADE_SKILL_ENDED and e.reason == "dead" then
        sawDeadEnd = true
      end
    end
    assert.is_true(sawDeadEnd, "应下发 dead 结束反馈事件")

    local guard = 0
    while pBot.state == Config.PLAYER_STATE.DEAD and guard < math.ceil(20.0 / DT) do
      host:tick_frames(rt, 1, DT)
      guard = guard + 1
    end
    assert.are.equal(Config.PLAYER_STATE.ALIVE, pBot.state, "AI 应在倒计时后完成免费复活")
    local nowRespawn = host.ports.clock.now()
    assert.is_true(ev.cooldownEnd - nowRespawn > 1.0, "复活后应仍有剩余冷却可验证，实际剩余 " .. tostring(ev.cooldownEnd - nowRespawn))
    assert.are.equal(ev.cooldownEnd, pBot.skillCooldowns[DEFENSE_ID], "免费复活继承未扣完的防御冷却")
    assert.is_nil(pBot.skillActive[DEFENSE_ID])
    assert.is_near(ev.cooldownEnd, host:get_character(botA).attrs[ATTRS.SKILL_DEFENSE_CD_END], 1e-4)
  end)

  it("困难档刀数劣势优先收刀防御，双招发动期间保持移动与追击行为", function()
    host, rt = make_runtime(2486, { targetPopulation = 3, maxBots = 1 })
    add_real_foe(host, rt, 80.0, 80.0)
    local botA = spawn_bot(host, rt, { tier = "elite", archetype = "brawler", x = 15.0, z = 15.0 })
    tick_seconds(host, rt, 5.1)

    local pBot = rt.players[botA]
    if (pBot.stats.bladeCount or 2) >= 2 then
      pBot.blades[2] = 0
    else
      pBot.blades[1] = 0
    end
    local beforeBatch = #host:get_fx_batches()
    host:set_player_position("foe", 17.5, Config.SPAWN_DEFAULT_Y, 15.0)
    local ev = run_until_started(host, rt, botA, 1.0, beforeBatch)
    assert.is_not_nil(ev, "困难档刀数少于对手应收刀防御")
    assert.are.equal(DEFENSE_ID, ev.skillId)

    -- 恢复刀耐久并把对手放到扩张距离外沿，验证 AI 追击移动不被双招系统锁死
    for i = 1, (pBot.stats.bladeCount or 2) do
      pBot.blades[i] = pBot.stats.bladeMaxDur or 100
    end
    host:set_player_position("foe", 80.0, Config.SPAWN_DEFAULT_Y, 80.0)
    local axBefore = select(1, host.ports.world.get_player_position(botA))
    local azBefore = select(3, host.ports.world.get_player_position(botA))
    host:set_player_position("foe", axBefore + 5.5, Config.SPAWN_DEFAULT_Y, azBefore)
    local maxMoveSq = 0.0
    local frames = math.ceil(2.4 / DT)
    for _ = 1, frames do
      host:advance(DT)
      if host.step_physics then
        host:step_physics(DT, rt)
      end
      rt:on_step(DT)
      local bx = select(1, host.ports.world.get_player_position(botA))
      local bz = select(3, host.ports.world.get_player_position(botA))
      local dx, dz = bx - axBefore, bz - azBefore
      local d2 = dx * dx + dz * dz
      if d2 > maxMoveSq then
        maxMoveSq = d2
      end
    end
    assert.is_true(maxMoveSq > 0.25, "双招启用后 AI 原有移动/追击行为应保持，最大位移平方 " .. tostring(maxMoveSq))
  end)
end)

describe("issue-245 百 AI 同场景双招决策开销、消息量与热路径分配", function()
  local hookBackup = nil

  local function run_scene(skillsEnabled)
    local host = FakeHost.new({ start_time = 200.0, seed = 9245 })
    local rt = Runtime.new(host.ports, {
      aiEnabled = true,
      targetPopulation = 100,
      maxBots = 100,
      aiSkillsEnabled = skillsEnabled,
    })
    rt:on_player_join("bench_real", "BenchReal")
    CombatTestHelpers.skip_tutorial(rt, "bench_real")
    host:set_player_position("bench_real", -70.0, Config.SPAWN_DEFAULT_Y, -70.0)

    local botIds = {}
    local tiers = { "novice", "standard", "elite" }
    for i = 1, 99 do
      local bx, bz
      if i <= 40 then
        local ang = i * 2.39996
        local r = 8.0 + (i % 6) * 5.0
        bx = -70.0 + r * math.cos(ang)
        bz = -70.0 + r * math.sin(ang)
      elseif i <= 70 then
        local ang = i * 2.39996
        local r = 4.0 + (i % 7) * 3.5
        bx = r * math.cos(ang)
        bz = r * math.sin(ang)
      else
        local ang = i * 2.39996
        local r = 4.0 + (i % 6) * 4.0
        bx = 55.0 + r * math.cos(ang)
        bz = 55.0 + r * math.sin(ang)
      end
      local snap = rt:spawn_bot({
        tier = tiers[(i % 3) + 1],
        archetype = "brawler",
        x = bx,
        z = bz,
      })
      assert.is_not_nil(snap)
      host:set_player_position(snap.userId, bx, Config.SPAWN_DEFAULT_Y, bz)
      botIds[i] = snap.userId
    end

    local world = host.ports.world
    local origSyncPlayer = world.sync_player
    local syncPlayerCalls = 0
    world.sync_player = function(...)
      syncPlayerCalls = syncPlayerCalls + 1
      return origSyncPlayer(...)
    end

    local origConsider = AiSkillPolicy.consider
    local origStepPending = AiSkillPolicy.step_pending
    hookBackup = {
      consider = origConsider,
      stepPending = origStepPending,
      world = world,
      syncPlayer = origSyncPlayer,
      rt = rt,
    }
    local considerCalls = 0
    local stepPendingCalls = 0
    local policyAllocBytes = 0
    local measureAlloc = false

    AiSkillPolicy.consider = function(...)
      considerCalls = considerCalls + 1
      if not measureAlloc then
        return origConsider(...)
      end
      local m0 = collectgarbage("count")
      origConsider(...)
      local m1 = collectgarbage("count")
      policyAllocBytes = policyAllocBytes + (m1 - m0) * 1024.0
    end
    AiSkillPolicy.step_pending = function(...)
      stepPendingCalls = stepPendingCalls + 1
      if not measureAlloc then
        return origStepPending(...)
      end
      local m0 = collectgarbage("count")
      local res = origStepPending(...)
      local m1 = collectgarbage("count")
      policyAllocBytes = policyAllocBytes + (m1 - m0) * 1024.0
      return res
    end

    local dt = Config.FIXED_DT
    local warmupTicks = 120
    local measureTicks = 300
    local stepTickCpuSec = 0.0
    local maxThinks = 0
    local origStepTick = rt.botManager.step_tick
    rt.botManager.step_tick = function(mgr, ...)
      local t0 = os.clock()
      local ret = origStepTick(mgr, ...)
      stepTickCpuSec = stepTickCpuSec + (os.clock() - t0)
      if (ret or 0) > maxThinks then
        maxThinks = ret
      end
      return ret
    end

    host:tick_frames(rt, warmupTicks, dt)
    considerCalls = 0
    stepPendingCalls = 0
    syncPlayerCalls = 0
    local beforeBatches = #host:get_fx_batches()
    local beforeUi = #host:get_ui_messages()

    collectgarbage("collect")
    for tick = 1, measureTicks do
      if tick == 21 then
        collectgarbage("stop")
      elseif tick == 26 then
        measureAlloc = true
      elseif tick == 56 then
        measureAlloc = false
        collectgarbage("restart")
      end
      host:advance(dt)
      if host.step_physics then
        host:step_physics(dt, rt)
      end
      rt:on_step(dt)
    end
    measureAlloc = false
    collectgarbage("restart")

    local totalTicks = warmupTicks + measureTicks
    local fxBatches = host:get_fx_batches()
    local skillStarted = 0
    local skillEnded = 0
    for bi = beforeBatches + 1, #fxBatches do
      for _, ev in ipairs(fxBatches[bi]) do
        if ev.type == FX.BLADE_SKILL_STARTED then
          skillStarted = skillStarted + 1
        elseif ev.type == FX.BLADE_SKILL_ENDED then
          skillEnded = skillEnded + 1
        end
      end
    end
    local fxBatchCount = #fxBatches - beforeBatches
    local uiMessages = #host:get_ui_messages() - beforeUi

    local policyStats = { considerUs = 0.0, pendingUs = 0.0 }
    if skillsEnabled then
      local microCases = {}
      local now = host.ports.clock.now()
      for i = 1, #botIds do
        local entry = rt.botManager.bots[botIds[i]]
        if entry and rt.players[botIds[i]] then
          local clone = {}
          for k, v in pairs(entry.aiState) do
            clone[k] = v
          end
          local tier = AiConfig.TIERS[entry.tier] or AiConfig.TIERS.standard
          local botPlayer = rt.players[botIds[i]]
          local bx, by, bz = world.get_player_position(botIds[i])
          microCases[#microCases + 1] = {
            aiState = clone,
            bot = botPlayer,
            botSnap = { x = bx, y = by, z = bz, rOut = (botPlayer.stats and botPlayer.stats.bodyRadius or 0.6) + (botPlayer.stats and botPlayer.stats.bladeLength or 2.0) },
            player = botPlayer,
            perception = entry.aiState.perceptionBuf,
            tier = tier,
            lod = entry.lodLevel or 0,
          }
        end
      end
      local nCases = #microCases
      local iterN = 30000
      collectgarbage("collect")
      local t0 = os.clock()
      for k = 1, iterN do
        local c = microCases[(k % nCases) + 1]
        c.aiState.pendingSkillId = false
        origConsider(c.bot, c.perception, c.tier, c.lod, now, c.aiState)
      end
      policyStats.considerUs = (os.clock() - t0) * 1e6 / iterN

      local pendStates = {}
      for i = 1, nCases do
        local c = microCases[i]
        pendStates[i] = {
          botSnap = c.botSnap,
          player = c.player,
          aiState = { skillsEnabled = true, pendingSkillId = EXPAND_ID, pendingSkillAt = now + 10.0, pendingSkillTargetUid = botIds[i] },
        }
      end
      local iterP = 50000
      collectgarbage("collect")
      t0 = os.clock()
      for k = 1, iterP do
        local p = pendStates[(k % nCases) + 1]
        origStepPending(p.botSnap, p.player, nil, now, p.aiState)
      end
      policyStats.pendingUs = (os.clock() - t0) * 1e6 / iterP
    end

    AiSkillPolicy.consider = origConsider
    AiSkillPolicy.step_pending = origStepPending
    world.sync_player = origSyncPlayer
    hookBackup = nil
    rt:on_close()

    return {
      botCount = #botIds,
      maxThinks = maxThinks,
      aiOnlyMsPerTick = stepTickCpuSec * 1000.0 / measureTicks,
      considerCallsPerTick = considerCalls / measureTicks,
      stepPendingCallsPerTick = stepPendingCalls / measureTicks,
      policyAllocBytes = policyAllocBytes,
      skillStarted = skillStarted,
      skillEnded = skillEnded,
      fxBatchesPerTick = fxBatchCount / measureTicks,
      uiMessagesPerTick = uiMessages / measureTicks,
      syncPlayerPerTick = syncPlayerCalls / measureTicks,
      considerUs = policyStats.considerUs,
      pendingUs = policyStats.pendingUs,
      totalTicks = totalTicks,
    }
  end

  it("1 真人 + 99 AI 跨 LOD 同场景：记录每 tick 双招决策开销与消息量，策略热路径零分配", function()
    local onRes
    local offRes
    local ok, err = xpcall(function()
      onRes = run_scene(true)
      offRes = run_scene(false)
    end, debug.traceback)
    collectgarbage("restart")
    if hookBackup then
      AiSkillPolicy.consider = hookBackup.consider
      AiSkillPolicy.step_pending = hookBackup.stepPending
      hookBackup.world.sync_player = hookBackup.syncPlayer
      hookBackup.rt:on_close()
      hookBackup = nil
    end
    assert.is_true(ok, tostring(err))

    local considerMs = (onRes.considerUs * onRes.considerCallsPerTick) / 1000.0
    local pendingMs = (onRes.pendingUs * onRes.stepPendingCallsPerTick) / 1000.0
    local policyMs = considerMs + pendingMs
    print(string.format(
      "[ai_skill_bench] 100同场(1真人+99AI, LOD0/1/2) x %d ticks: policyConsider=%.2f calls/tick x %.3fus=%.4fms/tick, stepPending=%.2f calls/tick x %.3fus=%.4fms/tick, policyTotal=%.4fms/tick, alloc=%.1fB/30ticks | aiStepTick ms/tick on=%.4f off=%.4f (delta=%+.4f) | skillFx started=%d ended=%d, fxBatches/tick on=%.3f off=%.3f, uiMsg/tick on=%.3f off=%.3f, syncPlayer/tick on=%.2f off=%.2f | maxThinks/tick=%d",
      onRes.totalTicks,
      onRes.considerCallsPerTick, onRes.considerUs, considerMs,
      onRes.stepPendingCallsPerTick, onRes.pendingUs, pendingMs,
      policyMs, onRes.policyAllocBytes,
      onRes.aiOnlyMsPerTick, offRes.aiOnlyMsPerTick, onRes.aiOnlyMsPerTick - offRes.aiOnlyMsPerTick,
      onRes.skillStarted, onRes.skillEnded,
      onRes.fxBatchesPerTick, offRes.fxBatchesPerTick,
      onRes.uiMessagesPerTick, offRes.uiMessagesPerTick,
      onRes.syncPlayerPerTick, offRes.syncPlayerPerTick,
      onRes.maxThinks
    ))

    assert.are.equal(99, onRes.botCount)
    assert.is_true(onRes.skillStarted > 0, "开启技能时百 AI 场景应有真实双招发动")
    assert.are.equal(0, offRes.skillStarted, "aiSkillsEnabled=false 时 AI 不应发动双招")
    assert.are.equal(0, offRes.skillEnded, "aiSkillsEnabled=false 时不应有 AI 技能结束事件")
    assert.is_true(onRes.maxThinks <= AiConfig.MAX_THINKS_PER_TICK, "开启技能后思考配额不超限")
    assert.is_true(math.abs(onRes.policyAllocBytes) < 1.0, "策略热路径应零 table/堆内存分配，实际 bytes=" .. tostring(onRes.policyAllocBytes))
    assert.is_true(policyMs < 0.5, "技能策略自身每拍开销应远低于 0.5ms，实际 " .. tostring(policyMs))
  end)
end)
