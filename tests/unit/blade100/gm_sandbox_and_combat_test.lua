local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
local FakeHost = require("tests.support.fake_host")
local CombatTestHelpers = require("tests.support.combat_test_helpers")
local Runtime = require("server.app.api").Runtime

local function count_map(tbl)
  local n = 0
  for _ in pairs(tbl) do
    n = n + 1
  end
  return n
end

local function find_first_dummy_uid(rt)
  local snap = rt:get_room_snapshot()
  for uid, p in pairs(snap.players) do
    if p.isDummy then
      return uid, p
    end
  end
  return nil, nil
end

local function read_char_anchor(char)
  return {
    anchorTime = char.attrs.B_AnchorTime or 0.0,
    anchorTheta = char.attrs.B_AnchorTheta or 0.0,
    omegaRad = char.attrs.B_Omega or 0.0,
  }
end

local function make_player_red_name(rt, host, userId)
  assert.is_true(rt:on_gm_command(userId, { action = "reset_stats" }, true).ok)
  assert.is_true(rt:on_gm_command(userId, { action = "max_all_stats" }, true).ok)
  assert.is_true(rt:on_gm_command(userId, { action = "apply_shield" }, true).ok)
  host:set_player_position(userId, 0.0, 2.0, 30.0)
  for _ = 1, Config.RED_NAME_KILL_STREAK_THRESHOLD do
    local dRes = rt:on_gm_command(userId, { action = "spawn_dummy", preset = "zero_blade" }, true)
    assert.is_true(dRes.ok)
    host:set_player_position(dRes.dummyId, 2.0, 2.0, 30.0)
    for _ = 1, 60 do
      host:tick_frames(rt, 1, Config.FIXED_DT)
      if rt:get_player_snapshot(dRes.dummyId) == nil then
        break
      end
    end
    assert.is_nil(rt:get_player_snapshot(dRes.dummyId))
  end
  assert.is_true(rt:on_gm_command(userId, { action = "reset_stats" }, true).ok)
end

local function damage_player_via_dummy(rt, host, userId, preset, minLoss)
  local beforeHp = rt:get_player_snapshot(userId).health
  assert.is_true(rt:on_gm_command(userId, { action = "break_all_blades" }, true).ok)
  local dRes = rt:on_gm_command(userId, { action = "spawn_dummy", preset = preset }, true)
  assert.is_true(dRes.ok)
  host:set_player_position(userId, 0.0, 2.0, 30.0)
  host:set_player_position(dRes.dummyId, 2.0, 2.0, 30.0)
  for _ = 1, 90 do
    host:tick_frames(rt, 1, Config.FIXED_DT)
    local cur = rt:get_player_snapshot(userId)
    if cur and (beforeHp - cur.health) >= (minLoss or 1) then
      break
    end
  end
  assert.is_true(rt:on_gm_command(userId, { action = "clear_dummies" }, true).ok)
  local afterSnap = rt:get_player_snapshot(userId)
  assert.is_true((beforeHp - afterSnap.health) >= (minLoss or 1))
  return afterSnap.health
end

local function last_fx_has_type(host, evType)
  local batches = host:get_fx_batches()
  local last = batches[#batches]
  if not last then
    return false
  end
  for _, ev in ipairs(last) do
    if ev.type == evType then
      return true, ev
    end
  end
  return false
end

describe("blade100 GM 权威状态修改与不变量保持", function()
  it("R-001~R-003 升级、生命上限等额加血、满上限溢出 20% MaxHP 补偿、一键满配与重置局内成长", function()
    local host = FakeHost.new({
      start_time = 10.0,
      seed = 601,
      perm_storage = {
        p1 = {
          version = 1,
          permStats = { lv = 2, cnt = 1, spd = 1, len = 1, move = 2, hp = 2 },
          permRespawnCharmCount = 0,
        },
      },
    })
    local rt = Runtime.new(host.ports)
    rt:on_player_join("p1", "Tester")
    CombatTestHelpers.skip_tutorial(rt, "p1")
    local char1 = host:get_character("p1")
    local p1Init = rt:get_player_snapshot("p1")

    assert.are.equal(2, p1Init.stats.bladeLevel)
    assert.are.equal(700, p1Init.stats.maxHealth)

    -- #168: 借 reset_stats 清除出生保护以便紧接着造成真实伤害
    assert.is_true(rt:on_gm_command("p1", { action = "reset_stats" }, true).ok)
    local hpBeforeUp = damage_player_via_dummy(rt, host, "p1", "normal", 10)
    local beforeUpSnap = rt:get_player_snapshot("p1")
    assert.are.equal(0, beforeUpSnap.aliveBladeCount)
    assert.is_true(beforeUpSnap.reforgeEnd > host.ports.clock.now())

    local upHp = rt:on_gm_command("p1", { action = "upgrade_stat", stat = "hp" }, true)
    assert.is_true(upHp.ok)
    local afterUpHp = rt:get_player_snapshot("p1")
    assert.are.equal(800, afterUpHp.stats.maxHealth)
    assert.are.equal(hpBeforeUp + 100, afterUpHp.health)
    assert.are.equal(1, afterUpHp.aliveBladeCount)
    assert.are.equal(30, afterUpHp.blades[1])
    assert.are.equal(0.0, afterUpHp.reforgeEnd)

    host:tick_frames(rt, 37, 1 / 30)
    local nowBeforeSpd = host.ports.clock.now()
    local thetaBeforeSpd = Geometry.base_angle(read_char_anchor(char1), nowBeforeSpd)
    local upSpd = rt:on_gm_command("p1", { action = "upgrade_stat", stat = "spd" }, true)
    assert.is_true(upSpd.ok)
    assert.are.equal(90, rt:get_player_snapshot("p1").stats.bladeSpeedDeg)
    assert.is_true(Geometry.angle_diff(thetaBeforeSpd, Geometry.base_angle(read_char_anchor(char1), nowBeforeSpd)) < 1e-6)

    host:tick_frames(rt, 19, 1 / 30)
    local nowBeforeMax = host.ports.clock.now()
    local thetaBeforeMax = Geometry.base_angle(read_char_anchor(char1), nowBeforeMax)
    local maxRes = rt:on_gm_command("p1", { action = "max_all_stats" }, true)
    assert.is_true(maxRes.ok)
    local p1Max = rt:get_player_snapshot("p1")
    assert.are.same({ lv = 18, cnt = 19, spd = 19, len = 19, move = 18, hp = 18 }, p1Max.runStats)
    assert.are.equal(Config.MAX_LEVEL, p1Max.stats.bladeLevel)
    assert.are.equal(Config.MAX_BLADE_COUNT, p1Max.stats.bladeCount)
    assert.are.equal(Config.MAX_BLADE_SPEED_DEG, p1Max.stats.bladeSpeedDeg)
    assert.is_near(Config.MAX_BLADE_LENGTH, p1Max.stats.bladeLength, 1e-9)
    assert.is_near(18.0, p1Max.stats.walkSpeed, 1e-9)
    assert.are.equal(Config.MAX_HEALTH_CAP, p1Max.stats.maxHealth)
    assert.are.equal(Config.MAX_HEALTH_CAP, p1Max.health)
    assert.are.equal(Config.MAX_BLADE_COUNT, #p1Max.blades)
    assert.are.equal(210, p1Max.blades[1])
    assert.is_true(Geometry.angle_diff(thetaBeforeMax, Geometry.base_angle(read_char_anchor(char1), nowBeforeMax)) < 1e-6)

    local hpBeforeOverflow = damage_player_via_dummy(rt, host, "p1", "maxed", 600)
    local ovRes = rt:on_gm_command("p1", { action = "upgrade_stat", stat = "lv" }, true)
    assert.is_true(ovRes.ok)
    local p1Ov = rt:get_player_snapshot("p1")
    assert.are.equal(Config.MAX_LEVEL, p1Ov.stats.bladeLevel)
    assert.are.equal(hpBeforeOverflow + 500, p1Ov.health)
    assert.are.equal(1, p1Ov.aliveBladeCount)
    assert.are.equal(210, p1Ov.blades[1])

    rt:on_player_join("caster_reset", "CasterReset")
    host:set_player_position("p1", 0.0, 2.0, 30.0)
    host:set_player_position("caster_reset", 6.0, 2.0, 30.0)
    assert.is_true(rt:on_gm_command("p1", { action = "give_held_item", itemId = Config.HELD_ITEM.SPEED_BOOST }, true).ok)
    assert.is_true(rt:on_intent("p1", { kind = Config.INTENT_KIND.USE_HELD_ITEM }).used)
    assert.is_true(rt:on_gm_command("caster_reset", { action = "give_held_item", itemId = Config.HELD_ITEM.SNOWBALL }, true).ok)
    assert.is_true(rt:on_intent("caster_reset", { kind = Config.INTENT_KIND.USE_HELD_ITEM }).used)
    assert.is_true(rt:on_gm_command("caster_reset", { action = "give_held_item", itemId = Config.HELD_ITEM.FLASHBANG }, true).ok)
    assert.is_true(rt:on_intent("caster_reset", { kind = Config.INTENT_KIND.USE_HELD_ITEM }).used)
    rt:on_player_leave("caster_reset")
    local preResetSnap = rt:get_player_snapshot("p1")
    assert.is_true(preResetSnap.isSpeedBoosted and preResetSnap.isSlowed and preResetSnap.isStunned)

    host:tick_frames(rt, 13, 1 / 30)
    local nowBeforeReset = host.ports.clock.now()
    local thetaBeforeReset = Geometry.base_angle(read_char_anchor(char1), nowBeforeReset)

    local resetRes = rt:on_gm_command("p1", { action = "reset_stats" }, true)
    assert.is_true(resetRes.ok)
    local p1Reset = rt:get_player_snapshot("p1")
    assert.same({ lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 }, p1Reset.runStats)
    assert.same({ lv = 2, cnt = 1, spd = 1, len = 1, move = 2, hp = 2 }, p1Reset.permStats)
    assert.are.equal(0.0, p1Reset.invulnerableEnd)
    assert.are.equal(0.0, p1Reset.protectedEnd)
    assert.are.equal(0.0, p1Reset.stunEnd)
    assert.are.equal(0.0, p1Reset.slowEnd)
    assert.are.equal(0.0, p1Reset.speedBoostEnd)
    assert.are.equal(2, p1Reset.stats.bladeLevel)
    assert.are.equal(3, p1Reset.stats.bladeCount)
    assert.are.equal(700, p1Reset.stats.maxHealth)
    assert.are.equal(700, p1Reset.health)
    assert.same({ 30, 30, 30 }, p1Reset.blades)
    assert.is_true(Geometry.angle_diff(thetaBeforeReset, Geometry.base_angle(read_char_anchor(char1), nowBeforeReset)) < 1e-6)

    assert.is_true(rt:on_gm_command("p1", { action = "apply_shield" }, true).ok)
    assert.is_true(rt:get_player_snapshot("p1").invulnerableEnd > host.ports.clock.now())
    assert.is_true(rt:on_gm_command("p1", { action = "reset_stats" }, true).ok)
    assert.are.equal(0.0, rt:get_player_snapshot("p1").invulnerableEnd)
  end)

  it("R-014 全碎掩码与 3s 重铸，R-030 无敌 15s 封顶净化，R-035 道具替换不回刀，未知指令拒收，阵亡态门禁与 reset_sandbox 清理", function()
    local host = FakeHost.new({ start_time = 20.0, seed = 602 })
    local rt = Runtime.new(host.ports)
    rt:on_player_join("p1", "Tester")
    CombatTestHelpers.skip_tutorial(rt, "p1")
    local char1 = host:get_character("p1")
    local p1Init = rt:get_player_snapshot("p1")

    assert.is_true(p1Init.protectedEnd > host.ports.clock.now())
    assert.are.equal(0.0, p1Init.invulnerableEnd)

    local rej = rt:on_gm_command("p1", { action = "unknown_gm_action" }, true)
    assert.is_false(rej.ok)
    assert.are.equal("unknown_action", rej.reason)
    local rejMsgs = host:get_ui_messages()
    local rejAck = rejMsgs[#rejMsgs] and rejMsgs[#rejMsgs].payload or nil
    assert.is_not_nil(rejAck)
    assert.are.equal("gm_ack", rejAck.kind)
    assert.is_false(rejAck.ok)
    assert.are.equal("unknown_gm_action", rejAck.action)
    assert.are.equal("unknown_action", rejAck.reason)

    assert.is_true(rt:on_gm_command("p1", { action = "break_all_blades" }, true).ok)
    assert.same({ 0, 0 }, rt:get_player_snapshot("p1").blades)
    assert.are.equal(0, char1.attrs.B_Mask)
    assert.is_near(host.ports.clock.now() + Config.REFORGE_DURATION, char1.attrs.B_ReforgeEnd, 1e-6)

    assert.is_true(rt:on_gm_command("p1", { action = "give_held_item", itemId = "Snowball" }, true).ok)
    assert.are.equal("Snowball", char1.attrs.B_HeldItem)
    assert.are.equal(0, char1.attrs.B_Mask)
    assert.is_true(rt:on_gm_command("p1", { action = "give_held_item", itemId = "Potion" }, true).ok)
    assert.are.equal("Potion", char1.attrs.B_HeldItem)
    assert.are.equal(0, char1.attrs.B_Mask)
    local rClearHeld = rt:on_gm_command("p1", { action = "give_held_item", itemId = "" }, true)
    assert.is_false(rClearHeld.ok)
    assert.are.equal("invalid_arg", rClearHeld.reason)
    assert.are.equal("Potion", char1.attrs.B_HeldItem)

    -- #168: 借 reset_stats 清除出生保护以便施加减速与眩晕控制
    assert.is_true(rt:on_gm_command("p1", { action = "reset_stats" }, true).ok)
    rt:on_player_join("caster_ctrl", "CasterCtrl")
    host:set_player_position("p1", 0.0, 2.0, 30.0)
    host:set_player_position("caster_ctrl", 6.0, 2.0, 30.0)
    assert.is_true(rt:on_gm_command("caster_ctrl", { action = "give_held_item", itemId = Config.HELD_ITEM.SNOWBALL }, true).ok)
    assert.is_true(rt:on_intent("caster_ctrl", { kind = Config.INTENT_KIND.USE_HELD_ITEM }).used)
    assert.is_true(rt:on_gm_command("caster_ctrl", { action = "give_held_item", itemId = Config.HELD_ITEM.FLASHBANG }, true).ok)
    assert.is_true(rt:on_intent("caster_ctrl", { kind = Config.INTENT_KIND.USE_HELD_ITEM }).used)
    rt:on_player_leave("caster_ctrl")
    local p1Controlled = rt:get_player_snapshot("p1")
    assert.is_true(p1Controlled.isStunned and p1Controlled.isSlowed)

    assert.is_true(rt:on_gm_command("p1", { action = "apply_shield" }, true).ok)
    local p1Shield1 = rt:get_player_snapshot("p1")
    assert.are.equal(0.0, p1Shield1.stunEnd)
    assert.are.equal(0.0, p1Shield1.slowEnd)
    assert.are.equal(0.0, p1Shield1.protectedEnd)
    assert.is_near(host.ports.clock.now() + 10.0, p1Shield1.invulnerableEnd, 1e-6)
    assert.is_near(6.0, char1.controller.walkSpeed, 1e-9)
    assert.is_true(char1.controller.states.Jumping)

    assert.is_true(rt:on_gm_command("p1", { action = "apply_shield" }, true).ok)
    assert.is_near(host.ports.clock.now() + 15.0, rt:get_player_snapshot("p1").invulnerableEnd, 1e-6)

    assert.is_true(rt:on_gm_command("p1", { action = "add_kill" }, true).ok)
    local p1Killed = rt:get_player_snapshot("p1")
    assert.are.equal(1, p1Killed.killCount)
    assert.are.equal("p1", rt:get_room_snapshot().leaderUserId)
    assert.are.equal(0, p1Killed.dirtyKillDelta)

    assert.is_true(rt:on_gm_command("p1", { action = "spawn_dummy", preset = "normal" }, true).ok)
    assert.is_true(rt:on_gm_command("p1", { action = "spawn_ice", kind = "rare" }, true).ok)

    assert.is_true(rt:on_gm_command("p1", { action = "kill_self" }, true).ok)
    assert.are.equal(Config.PLAYER_STATE.DEAD, rt:get_player_snapshot("p1").state)
    assert.is_true(last_fx_has_type(host, "player_kill"))

    for _, act in ipairs({
      { action = "upgrade_stat", stat = "lv" },
      { action = "apply_shield" },
      { action = "give_held_item", itemId = "Potion" },
      { action = "break_all_blades" },
    }) do
      local rDead = rt:on_gm_command("p1", act, true)
      assert.is_false(rDead.ok)
      assert.are.equal("player_dead", rDead.reason)
    end

    local resetAll = rt:on_gm_command("p1", { action = "reset_sandbox" }, true)
    assert.is_true(resetAll.ok)
    local p1AfterReset = rt:get_player_snapshot("p1")
    assert.are.equal(Config.PLAYER_STATE.ALIVE, p1AfterReset.state)
    assert.are.equal(0, p1AfterReset.respawnCount)
    assert.are.equal(0, p1AfterReset.killCount)
    assert.is_nil(p1AfterReset.deathSnapshot)
    assert.are.equal(0.0, p1AfterReset.respawnRemain)
    assert.same({ lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 }, p1AfterReset.runStats)
    assert.are.equal("", p1AfterReset.heldItem)
    assert.are.equal(Config.BASE_MAX_HEALTH, p1AfterReset.health)
    assert.same({ 10, 10 }, p1AfterReset.blades)
    assert.is_near(host.ports.clock.now() + Config.SPAWN_PROTECTED_DURATION, p1AfterReset.protectedEnd, 1e-6)
    assert.are.equal(0.0, p1AfterReset.invulnerableEnd)
    assert.is_true(rt:on_gm_command("p1", { action = "kill_self" }, true).ok)
    local p1Dead2 = rt:get_player_snapshot("p1")
    assert.are.equal(Config.PLAYER_STATE.DEAD, p1Dead2.state)
    assert.are.equal(0.0, p1Dead2.protectedEnd)
    assert.are.equal(0.0, p1Dead2.invulnerableEnd)
    assert.is_true(rt:on_gm_command("p1", { action = "reset_sandbox" }, true).ok)
    local p1Reset2 = rt:get_player_snapshot("p1")
    assert.is_near(host.ports.clock.now() + Config.SPAWN_PROTECTED_DURATION, p1Reset2.protectedEnd, 1e-6)
    assert.are.equal(0.0, p1Reset2.invulnerableEnd)
    assert.is_nil(find_first_dummy_uid(rt))
    assert.are.equal(0, count_map(host:get_world_drops()))
    assert.are.equal(0, count_map(host:get_ice_blocks()))
    assert.are.equal(0, #host:get_archive_writes())

    local msgs = host:get_ui_messages()
    local lastRespawnHide = nil
    for i = #msgs, 1, -1 do
      if msgs[i].target == "p1" and msgs[i].payload.kind == "respawn_state" then
        lastRespawnHide = msgs[i].payload
        break
      end
    end
    assert.is_not_nil(lastRespawnHide)
    assert.is_false(lastRespawnHide.visible)
  end)
end)

describe("blade100 GM 沙盒假人 30Hz 战斗、巡逻与资源配额上限", function()
  it("playerCount 仅统计真实玩家，假人在操作者高度 py 出生且 invulnerableEnd=0，zero_blade/normal/maxed 预设正确", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 603 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("op", "Operator")
    assert.are.equal(1, rt:get_room_snapshot().counts.players)
    for _ = 1, 10 do
      host:tick_frames(rt, 60, 1 / 30)
    end
    local baseIceCount = rt:get_room_snapshot().counts.iceBlocks
    assert.is_true(baseIceCount > 0)

    host:set_player_position("op", 10.0, 5.2, -20.0)
    host:set_player_forward("op", 1.0, 0.0)

    assert.is_true(rt:on_gm_command("op", { action = "spawn_dummy", preset = "zero_blade" }, true).ok)
    local dZeroUid, dZero = find_first_dummy_uid(rt)
    assert.is_not_nil(dZeroUid)
    assert.is_true(Config.is_dummy_user_id(dZeroUid))
    assert.are.equal(0.0, dZero.invulnerableEnd)
    assert.are.equal(0.0, dZero.protectedEnd)
    assert.are.same({ 0, 0 }, dZero.blades)
    assert.are.equal(0.0, dZero.reforgeEnd)
    local dx, dy, dz = host.ports.world.get_player_position(dZeroUid)
    assert.is_near(15.0, dx, 1e-6)
    assert.is_near(5.2, dy, 1e-6)
    assert.is_near(-20.0, dz, 1e-6)

    assert.are.equal(1, rt:get_room_snapshot().counts.players)

    host:set_player_position("op", -150.0, 5.2, -150.0)
    host:tick_frames(rt, 120, 1 / 30)
    local dZeroAfter = rt:get_player_snapshot(dZeroUid)
    assert.same({ 0, 0 }, dZeroAfter.blades)
    assert.are.equal(0.0, dZeroAfter.reforgeEnd)
    assert.are.equal(baseIceCount, rt:get_room_snapshot().counts.iceBlocks)

    assert.is_true(rt:on_gm_command("op", { action = "clear_dummies" }, true).ok)
    assert.is_nil(rt:get_player_snapshot(dZeroUid))
    assert.is_nil(host:get_character(dZeroUid))
    assert.are.equal(1, rt:get_room_snapshot().counts.players)

    host:set_player_position("op", 0.0, 2.0, 0.0)
    host:set_player_forward("op", 0.0, 1.0)
    assert.is_true(rt:on_gm_command("op", { action = "spawn_dummy", preset = "normal" }, true).ok)
    local _, dNorm = find_first_dummy_uid(rt)
    assert.are.equal(Config.BASE_LEVEL, dNorm.stats.bladeLevel)
    assert.are.equal(2, dNorm.stats.bladeCount)
    assert.are.equal(Config.BASE_MAX_HEALTH, dNorm.health)
    assert.same({ 10, 10 }, dNorm.blades)
    assert.is_true(rt:on_gm_command("op", { action = "clear_dummies" }, true).ok)

    assert.is_true(rt:on_gm_command("op", { action = "spawn_dummy", preset = "maxed" }, true).ok)
    local _, dMax = find_first_dummy_uid(rt)
    assert.are.equal(Config.MAX_LEVEL, dMax.stats.bladeLevel)
    assert.are.equal(Config.MAX_BLADE_COUNT, dMax.stats.bladeCount)
    assert.are.equal(Config.MAX_BLADE_SPEED_DEG, dMax.stats.bladeSpeedDeg)
    assert.is_near(Config.MAX_BLADE_LENGTH, dMax.stats.bladeLength, 1e-9)
    assert.are.equal(Config.MAX_HEALTH_CAP, dMax.stats.maxHealth)
    assert.are.equal(Config.MAX_HEALTH_CAP, dMax.health)
    assert.are.equal(Config.MAX_BLADE_COUNT, #dMax.blades)
    assert.are.equal(210, dMax.blades[1])
  end)

  it("单刷假人按动态安全距离公式落点（普通与红名操作者），刷稀有冰块保持 5.0m 不受影响", function()
    assert.is_near(2.5, Config.GM_DUMMY_SPAWN_SAFE_BUFFER, 1e-9)

    local host = FakeHost.new({ start_time = 0.0, seed = 6961 })
    local rt = Runtime.new(host.ports)
    rt:on_player_join("op", "Operator")

    host:set_player_position("op", 0.0, 2.0, 0.0)
    host:set_player_forward("op", 1.0, 0.0)

    local baseReach = Config.BODY_RADIUS + Config.BASE_BLADE_LENGTH
    local maxReach = Config.BODY_RADIUS + Config.MAX_BLADE_LENGTH
    local normalCases = {
      { preset = "zero_blade", expectedDist = 5.0 },
      { preset = "normal", expectedDist = math.max(5.0, baseReach + Config.BODY_RADIUS + Config.GM_DUMMY_SPAWN_SAFE_BUFFER) },
      { preset = "maxed", expectedDist = math.max(5.0, maxReach + Config.BODY_RADIUS + Config.GM_DUMMY_SPAWN_SAFE_BUFFER) },
    }
    for _, tc in ipairs(normalCases) do
      local res = rt:on_gm_command("op", { action = "spawn_dummy", preset = tc.preset }, true)
      assert.is_true(res.ok)
      local dx, dy, dz = host.ports.world.get_player_position(res.dummyId)
      assert.is_near(tc.expectedDist, dx, 1e-6)
      assert.is_near(2.0, dy, 1e-6)
      assert.is_near(0.0, dz, 1e-6)
      assert.is_true(rt:on_gm_command("op", { action = "clear_dummies" }, true).ok)
    end

    make_player_red_name(rt, host, "op")
    local opRed = rt:get_player_snapshot("op")
    assert.is_true(opRed.isRedName)
    assert.is_near(0.9, opRed.stats.bodyRadius, 1e-9)

    host:set_player_position("op", 0.0, 2.0, 0.0)
    host:set_player_forward("op", 0.0, 1.0)
    local redNameCases = {
      { preset = "zero_blade", expectedDist = 5.0 },
      { preset = "normal", expectedDist = baseReach + 0.9 + Config.GM_DUMMY_SPAWN_SAFE_BUFFER },
      { preset = "maxed", expectedDist = 16.0 },
    }
    for _, tc in ipairs(redNameCases) do
      local res = rt:on_gm_command("op", { action = "spawn_dummy", preset = tc.preset }, true)
      assert.is_true(res.ok)
      local dx, dy, dz = host.ports.world.get_player_position(res.dummyId)
      assert.is_near(0.0, dx, 1e-6)
      assert.is_near(2.0, dy, 1e-6)
      assert.is_near(tc.expectedDist, dz, 1e-6)
      assert.is_true(rt:on_gm_command("op", { action = "clear_dummies" }, true).ok)
    end

    local iceRes = rt:on_gm_command("op", { action = "spawn_ice", kind = "rare" }, true)
    assert.is_true(iceRes.ok)
    local iceBlock = host:get_ice_blocks()[iceRes.iceId]
    assert.is_not_nil(iceBlock)
    assert.is_near(0.0, iceBlock.x, 1e-6)
    assert.is_near(5.0, iceBlock.z, 1e-6)
  end)

  it("贴墙与贴角面朝墙外刷满配假人自动多方向确定性回退，连续推进战斗帧零掉血零阵亡", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 6962 })
    local rt = Runtime.new(host.ports)
    rt:on_player_join("op", "Operator")
    CombatTestHelpers.skip_tutorial(rt, "op")

    host:tick_frames(rt, 160, Config.FIXED_DT)
    local opSnap0 = rt:get_player_snapshot("op")
    assert.is_true(opSnap0.invulnerableEnd <= host.ports.clock.now())
    assert.is_true(opSnap0.protectedEnd <= host.ports.clock.now())

    local edgeCases = {
      { name = "空旷区域", px = 0.0, pz = 0.0, fx = 1.0, fz = 0.0, minDist = 14.7 },
      { name = "贴右墙面朝墙外", px = 94.0, pz = 0.0, fx = 1.0, fz = 0.0, minDist = 14.7 },
      { name = "近墙 3m 面朝墙外", px = 91.0, pz = 0.0, fx = 1.0, fz = 0.0, minDist = 14.7 },
      { name = "贴东北角面朝角外", px = 94.0, pz = 94.0, fx = 1.0, fz = 1.0, minDist = 14.7 },
    }

    for _, tc in ipairs(edgeCases) do
      host:set_player_position("op", tc.px, 2.0, tc.pz)
      host:set_player_forward("op", tc.fx, tc.fz)

      local res1 = rt:on_gm_command("op", { action = "spawn_dummy", preset = "maxed" }, true)
      assert.is_true(res1.ok, tc.name)
      local dx1, dy1, dz1 = host.ports.world.get_player_position(res1.dummyId)
      assert.is_true(Geometry.is_in_safe_zone(dx1, dz1), tc.name)
      assert.is_near(2.0, dy1, 1e-6, tc.name)
      local dist1 = Geometry.xz_distance(tc.px, tc.pz, dx1, dz1)
      assert.is_true(dist1 >= tc.minDist - 1e-6, tc.name .. " dist=" .. tostring(dist1))

      host:tick_frames(rt, 30, Config.FIXED_DT)
      local opAfter = rt:get_player_snapshot("op")
      assert.are.equal(Config.PLAYER_STATE.ALIVE, opAfter.state, tc.name)
      assert.are.equal(opAfter.stats.maxHealth, opAfter.health, tc.name)

      assert.is_true(rt:on_gm_command("op", { action = "clear_dummies" }, true).ok)

      local res2 = rt:on_gm_command("op", { action = "spawn_dummy", preset = "maxed" }, true)
      assert.is_true(res2.ok, tc.name)
      local dx2, _, dz2 = host.ports.world.get_player_position(res2.dummyId)
      assert.is_near(dx1, dx2, 1e-6, tc.name)
      assert.is_near(dz1, dz2, 1e-6, tc.name)
      assert.is_true(rt:on_gm_command("op", { action = "clear_dummies" }, true).ok)
    end

    make_player_red_name(rt, host, "op")
    host:set_player_position("op", -94.0, 2.0, -94.0)
    host:set_player_forward("op", -1.0, -1.0)
    local redRes = rt:on_gm_command("op", { action = "spawn_dummy", preset = "maxed" }, true)
    assert.is_true(redRes.ok)
    local rdx, _, rdz = host.ports.world.get_player_position(redRes.dummyId)
    assert.is_true(Geometry.is_in_safe_zone(rdx, rdz))
    assert.is_true(Geometry.xz_distance(-94.0, -94.0, rdx, rdz) >= 15.0 - 1e-6)
    host:tick_frames(rt, 30, Config.FIXED_DT)
    local opAfterRed = rt:get_player_snapshot("op")
    assert.are.equal(Config.PLAYER_STATE.ALIVE, opAfterRed.state)
    assert.are.equal(opAfterRed.stats.maxHealth, opAfterRed.health)
    assert.is_true(rt:on_gm_command("op", { action = "clear_dummies" }, true).ok)

    assert.is_true(rt:on_gm_command("op", { action = "kill_self" }, true).ok)
    assert.is_true(rt:on_gm_command("op", { action = "reset_sandbox" }, true).ok)
    assert.is_true(rt:on_gm_command("op", { action = "reset_stats" }, true).ok)
    assert.is_false(rt:get_player_snapshot("op").isRedName)
    local origSafeHalf = Config.SAFE_HALF_EXTENT
    local okExt, errExt = pcall(function()
      Config.SAFE_HALF_EXTENT = 10.0
      host:set_player_position("op", 0.0, 2.0, 0.0)
      host:set_player_forward("op", 1.0, 0.0)
      local extRes = rt:on_gm_command("op", { action = "spawn_dummy", preset = "maxed" }, true)
      assert.is_true(extRes.ok)
      local edx, _, edz = host.ports.world.get_player_position(extRes.dummyId)
      assert.is_true(Geometry.is_in_safe_zone(edx, edz))
      assert.is_near(math.sqrt(200.0), Geometry.xz_distance(0.0, 0.0, edx, edz), 1e-6)
      host:tick_frames(rt, 30, Config.FIXED_DT)
      local opAfterExt = rt:get_player_snapshot("op")
      assert.are.equal(Config.PLAYER_STATE.ALIVE, opAfterExt.state)
      assert.are.equal(opAfterExt.stats.maxHealth, opAfterExt.health)
    end)
    Config.SAFE_HALF_EXTENT = origSafeHalf
    assert.is_true(okExt, errExt)
  end)

  it("真实 30Hz 刀碰刀耐久扣减/碎裂、刀碰人伤害/HitGuard、击杀假人产生掉落物并立即清理实体", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 604 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("op", "Operator")
    local opChar = host:get_character("op")
    assert.is_true(rt:on_gm_command("op", { action = "reset_stats" }, true).ok)
    assert.is_true(rt:on_gm_command("op", { action = "upgrade_stat", stat = "lv" }, true).ok)

    host:set_player_position("op", -90.0, 2.0, 0.0)
    host:tick_frames(rt, 240, 1 / 30)

    local dNormRes = rt:on_gm_command("op", { action = "spawn_dummy", preset = "normal" }, true)
    assert.is_true(dNormRes.ok)
    local dNormUid = dNormRes.dummyId
    local dNormChar = host:get_character(dNormUid)

    host:set_player_position("op", 0.0, 2.0, 30.0)
    host:set_player_position(dNormUid, 3.5, 2.0, 30.0)
    local clashed = false
    for _ = 1, 90 do
      host:tick_frames(rt, 1, 1 / 30)
      local dSnap = rt:get_player_snapshot(dNormUid)
      if dSnap and dSnap.aliveBladeCount < 2 then
        clashed = true
        break
      end
    end
    assert.is_true(clashed)
    local opAfterClash = rt:get_player_snapshot("op")
    local dNormAfterClash = rt:get_player_snapshot(dNormUid)
    assert.are.equal(1, dNormAfterClash.aliveBladeCount)
    assert.are.equal(10, dNormAfterClash.blades[1] + dNormAfterClash.blades[2])
    assert.are.equal(30, opAfterClash.blades[1] + opAfterClash.blades[2])
    assert.is_true(dNormChar.attrs.B_Mask == 1 or dNormChar.attrs.B_Mask == 2)

    assert.is_true(rt:on_gm_command("op", { action = "clear_dummies" }, true).ok)

    assert.is_true(rt:on_gm_command("op", { action = "max_all_stats" }, true).ok)
    local dZeroRes = rt:on_gm_command("op", { action = "spawn_dummy", preset = "zero_blade" }, true)
    assert.is_true(dZeroRes.ok)
    local dZeroUid = dZeroRes.dummyId
    assert.are.equal(Config.BASE_MAX_HEALTH, rt:get_player_snapshot(dZeroUid).health)

    local ang1 = Geometry.base_angle(read_char_anchor(opChar), host.ports.clock.now() + 1 / 60)
    host:set_player_position("op", 3.5, 7.2, -3.5)
    host:set_player_position(dZeroUid, 3.5 + 2.0 * math.cos(ang1), 7.2, -3.5 + 2.0 * math.sin(ang1))
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(290, rt:get_player_snapshot(dZeroUid).health)

    local ang2 = Geometry.base_angle(read_char_anchor(opChar), host.ports.clock.now() + 1 / 60)
    host:set_player_position(dZeroUid, 3.5 + 2.0 * math.cos(ang2), 7.2, -3.5 + 2.0 * math.sin(ang2))
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(290, rt:get_player_snapshot(dZeroUid).health)

    host:set_player_position(dZeroUid, -90.0, 7.2, -90.0)
    host:tick_frames(rt, 7, 1 / 30)
    local ang3 = Geometry.base_angle(read_char_anchor(opChar), host.ports.clock.now() + 1 / 60)
    host:set_player_position(dZeroUid, 3.5 + 2.0 * math.cos(ang3), 7.2, -3.5 + 2.0 * math.sin(ang3))
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(80, rt:get_player_snapshot(dZeroUid).health)

    host:set_player_position(dZeroUid, -90.0, 7.2, -90.0)
    host:tick_frames(rt, 7, 1 / 30)
    local angKill = Geometry.base_angle(read_char_anchor(opChar), host.ports.clock.now() + 1 / 60)
    host:set_player_position(dZeroUid, 3.5 + 2.0 * math.cos(angKill), 7.2, -3.5 + 2.0 * math.sin(angKill))
    host:tick_frames(rt, 1, 1 / 30)

    assert.are.equal(1, rt:get_player_snapshot("op").killCount)
    assert.is_nil(rt:get_player_snapshot(dZeroUid))
    assert.is_nil(host:get_character(dZeroUid))
    assert.are.equal(1, rt:get_room_snapshot().counts.players)

    assert.is_true(rt:on_gm_command("op", { action = "apply_shield" }, true).ok)
    local dMaxRes = rt:on_gm_command("op", { action = "spawn_dummy", preset = "maxed" }, true)
    assert.is_true(dMaxRes.ok)
    host:set_player_position("op", 3.5, 7.2, -3.5)
    host:set_player_position(dMaxRes.dummyId, 5.5, 7.2, -3.5)
    for _ = 1, 180 do
      host:tick_frames(rt, 1, 1 / 30)
      if rt:get_player_snapshot(dMaxRes.dummyId) == nil then
        break
      end
    end
    assert.is_nil(rt:get_player_snapshot(dMaxRes.dummyId))
    assert.is_nil(host:get_character(dMaxRes.dummyId))
    local killDropCount = 0
    for _, d in pairs(host:get_world_drops()) do
      if d.source == "kill" then
        killDropCount = killDropCount + 1
      end
    end
    assert.is_true(killDropCount >= 1)
    assert.are.equal(2, rt:get_player_snapshot("op").killCount)
    assert.are.equal(1, rt:get_room_snapshot().counts.players)
  end)

  it("假人巡逻、设榜首、无假人返回 no_dummy，以及假人与 GM 稀有冰块配额上限", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 605 })
    local rt = Runtime.new(host.ports)
    rt:on_player_join("op", "Operator")

    local noDummyRes = rt:on_gm_command("op", { action = "dummy_action", op = "toggle_patrol" }, true)
    assert.is_false(noDummyRes.ok)
    assert.are.equal("no_dummy", noDummyRes.reason)

    host:set_player_position("op", 0.0, 3.5, 0.0)
    host:set_player_forward("op", 1.0, 0.0)
    assert.is_true(rt:on_gm_command("op", { action = "spawn_dummy", preset = "zero_blade" }, true).ok)
    local dUid = find_first_dummy_uid(rt)
    local ox, _, oz = host.ports.world.get_player_position(dUid)

    assert.is_true(rt:on_gm_command("op", { action = "dummy_action", op = "toggle_patrol" }, true).ok)
    assert.is_true(rt:get_player_snapshot(dUid).patrolEnabled)
    host:tick_frames(rt, 15, 1 / 30)
    local px1, py1, pz1 = host.ports.world.get_player_position(dUid)
    assert.is_true(math.abs(px1 - ox) > 0.1 or math.abs(pz1 - oz) > 0.1)
    assert.is_true(math.abs(px1 - ox) <= Config.GM_DUMMY_PATROL_RADIUS + 1e-4)
    assert.is_near(3.5, py1, 1e-6)

    local stopPatrolRes = rt:on_gm_command("op", { action = "dummy_action", op = "toggle_patrol" }, true)
    assert.is_true(stopPatrolRes.ok)
    assert.is_false(stopPatrolRes.patrolEnabled)
    assert.is_false(rt:get_player_snapshot(dUid).patrolEnabled)
    local stopX, _, stopZ = host.ports.world.get_player_position(dUid)
    host:tick_frames(rt, 10, 1 / 30)
    local afterStopX, _, afterStopZ = host.ports.world.get_player_position(dUid)
    assert.is_near(stopX, afterStopX, 1e-6)
    assert.is_near(stopZ, afterStopZ, 1e-6)

    assert.is_true(rt:on_gm_command("op", { action = "dummy_action", op = "make_leader" }, true).ok)
    assert.is_true((rt:get_player_snapshot(dUid).killCount or 0) >= Config.LEADER_MIN_KILLS)

    for _ = 2, Config.GM_MAX_DUMMIES do
      assert.is_true(rt:on_gm_command("op", { action = "spawn_dummy", preset = "zero_blade" }, true).ok)
    end
    local overDummy = rt:on_gm_command("op", { action = "spawn_dummy", preset = "zero_blade" }, true)
    assert.is_false(overDummy.ok)
    assert.are.equal("dummy_limit_reached", overDummy.reason)

    assert.is_true(rt:on_gm_command("op", { action = "clear_dummies" }, true).ok)
    assert.is_true(rt:on_gm_command("op", { action = "spawn_dummy", preset = "zero_blade" }, true).ok)
    assert.is_true(rt:on_gm_command("op", { action = "clear_dummies" }, true).ok)

    host:tick_frames(rt, Config.ICE_REFILL_TICKS, 1 / 30)
    local naturalIceCount = rt:get_room_snapshot().counts.iceBlocks
    assert.is_true(naturalIceCount > 0)

    for _ = 1, Config.GM_MAX_SPAWNED_ICE do
      local rIce = rt:on_gm_command("op", { action = "spawn_ice", kind = "rare" }, true)
      assert.is_true(rIce.ok)
    end
    local overIce = rt:on_gm_command("op", { action = "spawn_ice", kind = "rare" }, true)
    assert.is_false(overIce.ok)
    assert.are.equal("quota_exceeded", overIce.reason)

    local rEmptyItem = rt:on_gm_command("op", { action = "give_held_item", itemId = "" }, true)
    assert.is_false(rEmptyItem.ok)
    assert.are.equal("invalid_arg", rEmptyItem.reason)
    local rNormalIce = rt:on_gm_command("op", { action = "spawn_ice", kind = "normal" }, true)
    assert.is_false(rNormalIce.ok)
    assert.are.equal("invalid_arg", rNormalIce.reason)

    rt:on_player_join("combat_vic", "CombatVic")
    assert.is_true(rt:on_gm_command("op", { action = "reset_stats" }, true).ok)
    assert.is_true(rt:on_gm_command("op", { action = "max_all_stats" }, true).ok)
    assert.is_true(rt:on_gm_command("combat_vic", { action = "reset_stats" }, true).ok)
    assert.is_true(rt:on_gm_command("combat_vic", { action = "upgrade_stat", stat = "lv" }, true).ok)
    assert.is_true(rt:on_gm_command("combat_vic", { action = "break_all_blades" }, true).ok)
    local duelX, duelZ = -180.0, -180.0
    local iceSnap = rt:get_room_snapshot().iceBlocks
    for tryIdx = 0, 20 do
      local cx = -180.0 + tryIdx * 12.0
      local cz = -180.0
      local clear = true
      for _, ice in pairs(iceSnap) do
        if Geometry.xz_distance_sq(cx, cz, ice.x, ice.z) < 256.0 then
          clear = false
          break
        end
      end
      if clear then
        duelX, duelZ = cx, cz
        break
      end
    end
    host:set_player_position("op", duelX, 2.0, duelZ)
    host:set_player_position("combat_vic", duelX + 2.0, 2.0, duelZ)
    for _ = 1, 60 do
      host:tick_frames(rt, 1, Config.FIXED_DT)
      if rt:get_player_snapshot("combat_vic").state == Config.PLAYER_STATE.DEAD then
        break
      end
    end
    assert.are.equal(Config.PLAYER_STATE.DEAD, rt:get_player_snapshot("combat_vic").state)
    assert.are.equal(1, rt:get_room_snapshot().counts.worldDrops)

    assert.is_true(rt:on_gm_command("op", { action = "reset_sandbox" }, true).ok)
    assert.are.equal(naturalIceCount, rt:get_room_snapshot().counts.iceBlocks)
    assert.are.equal(1, rt:get_room_snapshot().counts.worldDrops)
    assert.is_true(rt:on_gm_command("op", { action = "spawn_ice", kind = "rare" }, true).ok)
  end)

  it("假人阵亡掉落物由 reset_sandbox 彻底清除，真实玩家阵亡自然掉落物在 reset_sandbox 中保留", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 606 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("op", "Operator")
    rt:on_player_join("real_vic", "RealVictim")

    host:set_player_position("real_vic", -170.0, 2.0, -170.0)
    assert.is_true(rt:on_gm_command("op", { action = "reset_stats" }, true).ok)
    assert.is_true(rt:on_gm_command("op", { action = "max_all_stats" }, true).ok)
    assert.is_true(rt:on_gm_command("op", { action = "apply_shield" }, true).ok)

    local dRes = rt:on_gm_command("op", { action = "spawn_dummy", preset = "maxed" }, true)
    assert.is_true(dRes.ok)
    local dUid = dRes.dummyId
    host:set_player_position("op", 0.0, 2.0, 30.0)
    host:set_player_position(dUid, 2.0, 2.0, 30.0)
    for _ = 1, 180 do
      host:tick_frames(rt, 1, 1 / 30)
      if rt:get_player_snapshot(dUid) == nil then
        break
      end
    end

    assert.is_nil(rt:get_player_snapshot(dUid))
    assert.is_true(rt:get_room_snapshot().counts.worldDrops >= 1)
    assert.are.equal(rt:get_room_snapshot().counts.worldDrops, count_map(host:get_world_drops()))

    assert.is_true(rt:on_gm_command("op", { action = "spawn_ice", kind = "rare" }, true).ok)
    assert.is_true(rt:get_room_snapshot().counts.iceBlocks >= 1)
    local iceCountBeforeReset = rt:get_room_snapshot().counts.iceBlocks

    assert.is_true(rt:on_gm_command("op", { action = "reset_sandbox" }, true).ok)
    assert.are.equal(0, rt:get_room_snapshot().counts.worldDrops)
    assert.are.equal(0, count_map(host:get_world_drops()))
    assert.are.equal(iceCountBeforeReset - 1, rt:get_room_snapshot().counts.iceBlocks)

    assert.is_true(rt:on_gm_command("op", { action = "reset_stats" }, true).ok)
    assert.is_true(rt:on_gm_command("op", { action = "max_all_stats" }, true).ok)
    assert.is_true(rt:on_gm_command("real_vic", { action = "reset_stats" }, true).ok)
    assert.is_true(rt:on_gm_command("real_vic", { action = "upgrade_stat", stat = "lv" }, true).ok)
    assert.is_true(rt:on_gm_command("real_vic", { action = "break_all_blades" }, true).ok)
    host:set_player_position("op", -150.0, 2.0, -150.0)
    host:set_player_position("real_vic", -148.0, 2.0, -150.0)
    for _ = 1, 60 do
      host:tick_frames(rt, 1, 1 / 30)
      if rt:get_player_snapshot("real_vic").state == Config.PLAYER_STATE.DEAD then
        break
      end
    end

    assert.are.equal(Config.PLAYER_STATE.DEAD, rt:get_player_snapshot("real_vic").state)
    local dropsAfterRealKill = rt:get_room_snapshot().counts.worldDrops
    assert.is_true(dropsAfterRealKill >= 1)

    assert.is_true(rt:on_gm_command("op", { action = "reset_sandbox" }, true).ok)
    assert.are.equal(dropsAfterRealKill, rt:get_room_snapshot().counts.worldDrops)
    assert.are.equal(dropsAfterRealKill, count_map(host:get_world_drops()))
  end)
end)

describe("blade100 GM 靶场刷冰块贴地", function()
  it("GM 刷冰块通过静态射线吸附楼面并在无射线时回退 L0 标高，避免空中刷冰块浮空", function()
    local host = FakeHost.new({ start_time = 50.0, seed = 704 })
    local rt = Runtime.new(host.ports)
    rt:on_player_join("op", "Operator")

    host:set_player_position("op", 20.0, 5.1, 20.0)
    host:set_raycast_static(function(ox, oy, oz)
      return { hit = true, x = ox, y = 3.6, z = oz, distance = oy - 3.6 }
    end)
    local resL1 = rt:on_gm_command("op", { action = "spawn_ice", kind = "rare" }, true)
    assert.is_true(resL1.ok)
    local b1 = host:get_ice_blocks()[resL1.iceId]
    assert.is_not_nil(b1)
    assert.is_near(3.6, b1.y, 1e-6)

    host:set_raycast_static(nil)
    host:set_player_position("op", 0.0, 2.0, 0.0)
    local resL0 = rt:on_gm_command("op", { action = "spawn_ice", kind = "rare" }, true)
    assert.is_true(resL0.ok)
    local b0 = host:get_ice_blocks()[resL0.iceId]
    assert.is_not_nil(b0)
    assert.is_near(0.0, b0.y, 1e-6)
  end)
end)
