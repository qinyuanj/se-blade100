local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
local FakeHost = require("tests.support.fake_host")
local Runtime = require("server.app.api").Runtime

local function count_map(tbl)
  local n = 0
  for _ in pairs(tbl) do
    n = n + 1
  end
  return n
end

local function find_first_dummy_uid(rt)
  for uid, p in pairs(rt.players) do
    if p.isDummy then
      return uid, p
    end
  end
  return nil, nil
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
  it("R-001~R-003 升级、生命上限等额加血、满上限溢出 20% MaxHP 补偿、一键满配与重设属性", function()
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
    local rt = Runtime.new(host)
    rt:on_player_join("p1", "Tester")
    local p1 = rt:get_player("p1")

    -- 初始含永久加成：lv=3, cnt=4, spd=110, len=3.5, move=7.2, maxHealth=160
    assert.are.equal(3, p1.stats.bladeLevel)
    assert.are.equal(160, p1.stats.maxHealth)

    -- 1) 局内升级生命上限 +30%（hp=2 -> hp=3: 160 -> 190），等额增加当前血量 (50 -> 80)
    p1.health = 50
    p1.blades[2] = 0
    p1.reforgeEnd = 15.0
    local upHp = rt:on_gm_command("p1", { action = "upgrade_stat", stat = "hp" }, true)
    assert.is_true(upHp.ok)
    assert.are.equal(190, p1.stats.maxHealth)
    assert.are.equal(80, p1.health)
    assert.same({ 30, 30, 30, 30 }, p1.blades)
    assert.are.equal(0.0, p1.reforgeEnd)

    -- 2) R-010 转速升级保持相位连续零跳变 (< 1e-6 rad)
    host:tick_frames(rt, 37, 1 / 30)
    local nowBeforeSpd = host.now()
    local thetaBeforeSpd = Geometry.base_angle(p1.anchor, nowBeforeSpd)
    local upSpd = rt:on_gm_command("p1", { action = "upgrade_stat", stat = "spd" }, true)
    assert.is_true(upSpd.ok)
    assert.are.equal(130, p1.stats.bladeSpeedDeg)
    assert.is_true(Geometry.angle_diff(thetaBeforeSpd, Geometry.base_angle(p1.anchor, nowBeforeSpd)) < 1e-6)

    -- 3) max_all_stats：按总上限精确补足 runStats，不超上限，且转速锚点零跳变
    host:tick_frames(rt, 19, 1 / 30)
    local nowBeforeMax = host.now()
    local thetaBeforeMax = Geometry.base_angle(p1.anchor, nowBeforeMax)
    p1.health = 50
    p1.blades[1] = 0
    local maxRes = rt:on_gm_command("p1", { action = "max_all_stats" }, true)
    assert.is_true(maxRes.ok)
    assert.are.same({ lv = 7, cnt = 6, spd = 8, len = 8, move = 7, hp = 7 }, p1.runStats)
    assert.are.equal(10, p1.stats.bladeLevel)
    assert.are.equal(10, p1.stats.bladeCount)
    assert.are.equal(270, p1.stats.bladeSpeedDeg)
    assert.is_near(7.5, p1.stats.bladeLength, 1e-9)
    assert.is_near(11.4, p1.stats.walkSpeed, 1e-9)
    assert.are.equal(400, p1.stats.maxHealth)
    assert.are.equal(400, p1.health)
    assert.are.equal(10, #p1.blades)
    assert.are.equal(100, p1.blades[1])
    assert.is_true(Geometry.angle_diff(thetaBeforeMax, Geometry.base_angle(p1.anchor, nowBeforeMax)) < 1e-6)

    -- 4) 满上限溢出补偿 20% MaxHP (+80 HP) 并回满刀
    p1.health = 100
    p1.blades[3] = 0
    local ovRes = rt:on_gm_command("p1", { action = "upgrade_stat", stat = "lv" }, true)
    assert.is_true(ovRes.ok)
    assert.are.equal(10, p1.stats.bladeLevel)
    assert.are.equal(180, p1.health)
    assert.are.equal(100, p1.blades[3])

    -- 5) reset_stats：清空 runStats/stun/slow，保留 permStats 与 shieldEnd，保持相位连续
    rt:on_gm_command("p1", { action = "apply_shield" }, true)
    local savedShieldEnd = p1.shieldEnd
    assert.is_true(savedShieldEnd > host.now())
    host:tick_frames(rt, 13, 1 / 30)
    local nowBeforeReset = host.now()
    local thetaBeforeReset = Geometry.base_angle(p1.anchor, nowBeforeReset)

    local resetRes = rt:on_gm_command("p1", { action = "reset_stats" }, true)
    assert.is_true(resetRes.ok)
    assert.same({ lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 }, p1.runStats)
    assert.same({ lv = 2, cnt = 1, spd = 1, len = 1, move = 2, hp = 2 }, p1.permStats)
    assert.is_near(savedShieldEnd, p1.shieldEnd, 1e-9)
    assert.are.equal(3, p1.stats.bladeLevel)
    assert.are.equal(4, p1.stats.bladeCount)
    assert.are.equal(160, p1.stats.maxHealth)
    assert.are.equal(160, p1.health)
    assert.is_true(Geometry.angle_diff(thetaBeforeReset, Geometry.base_angle(p1.anchor, nowBeforeReset)) < 1e-6)
  end)

  it("R-014 碎刀/全碎/回满刀掩码与 3s 重铸，R-030 无敌 15s 封顶净化，R-035 道具替换不回刀，死亡态门禁与 reset_sandbox 清理", function()
    local host = FakeHost.new({ start_time = 20.0, seed = 602 })
    local rt = Runtime.new(host)
    rt:on_player_join("p1", "Tester")
    local p1 = rt:get_player("p1")
    local char1 = host:get_character("p1")

    -- 先解除出生无敌
    assert.is_true(rt:on_gm_command("p1", { action = "clear_shield" }, true).ok)
    assert.are.equal(0.0, p1.shieldEnd)

    -- 1) R-014: break_one_blade 逐把碎裂，归零触发 3.0s 重铸，refill_blades 回满取消重铸
    assert.is_true(rt:on_gm_command("p1", { action = "break_one_blade" }, true).ok)
    assert.same({ 0, 10, 10 }, p1.blades)
    assert.are.equal(6, char1.attrs.B_Mask)
    assert.is_true(last_fx_has_type(host, "blade_break"))

    -- R-035: 碎刀状态下给予并静默替换手持道具，绝不回满刀！
    assert.is_true(rt:on_gm_command("p1", { action = "give_held_item", itemId = "Snowball" }, true).ok)
    assert.are.equal("Snowball", char1.attrs.B_HeldItem)
    assert.are.equal(6, char1.attrs.B_Mask)
    assert.is_true(rt:on_gm_command("p1", { action = "give_held_item", itemId = "Potion" }, true).ok)
    assert.are.equal("Potion", char1.attrs.B_HeldItem)
    assert.are.equal(6, char1.attrs.B_Mask)
    assert.is_true(rt:on_gm_command("p1", { action = "give_held_item", itemId = "" }, true).ok)
    assert.are.equal("", char1.attrs.B_HeldItem)

    assert.is_true(rt:on_gm_command("p1", { action = "break_one_blade" }, true).ok)
    assert.is_true(rt:on_gm_command("p1", { action = "break_one_blade" }, true).ok)
    assert.same({ 0, 0, 0 }, p1.blades)
    assert.are.equal(0, char1.attrs.B_Mask)
    assert.is_near(host.now() + 3.0, char1.attrs.B_ReforgeEnd, 1e-6)

    assert.is_true(rt:on_gm_command("p1", { action = "refill_blades" }, true).ok)
    assert.same({ 10, 10, 10 }, p1.blades)
    assert.are.equal(7, char1.attrs.B_Mask)
    assert.are.equal(0.0, char1.attrs.B_ReforgeEnd)

    assert.is_true(rt:on_gm_command("p1", { action = "break_all_blades" }, true).ok)
    assert.same({ 0, 0, 0 }, p1.blades)
    assert.are.equal(0, char1.attrs.B_Mask)
    assert.is_near(host.now() + 3.0, char1.attrs.B_ReforgeEnd, 1e-6)

    -- 2) R-030: 眩晕与减速并存 -> 无敌 10s 立即净化 -> 叠加无敌封顶 15s
    assert.is_true(rt:on_gm_command("p1", { action = "apply_stun" }, true).ok)
    assert.is_true(rt:on_gm_command("p1", { action = "apply_slow" }, true).ok)
    assert.is_true(p1.stunEnd > host.now())
    assert.is_true(p1.slowEnd > host.now())
    assert.are.equal(0.0, char1.controller.walkSpeed)
    assert.is_false(char1.controller.states.Jumping)

    assert.is_true(rt:on_gm_command("p1", { action = "apply_shield" }, true).ok)
    assert.are.equal(0.0, p1.stunEnd)
    assert.are.equal(0.0, p1.slowEnd)
    assert.is_near(host.now() + 10.0, p1.shieldEnd, 1e-6)
    assert.is_near(6.0, char1.controller.walkSpeed, 1e-9)
    assert.is_true(char1.controller.states.Jumping)

    assert.is_true(rt:on_gm_command("p1", { action = "apply_shield" }, true).ok)
    assert.is_near(host.now() + 15.0, p1.shieldEnd, 1e-6)

    -- 无敌期间免疫扣血/眩晕/减速
    assert.is_true(rt:on_gm_command("p1", { action = "damage_self_half" }, true).ok)
    assert.are.equal(100, p1.health)
    assert.is_true(rt:on_gm_command("p1", { action = "apply_stun" }, true).ok)
    assert.are.equal(0.0, p1.stunEnd)

    -- 解除无敌后扣血 50% 最低钳制 1 HP；clear_controls 清除控制
    assert.is_true(rt:on_gm_command("p1", { action = "clear_shield" }, true).ok)
    assert.is_true(rt:on_gm_command("p1", { action = "damage_self_half" }, true).ok)
    assert.are.equal(50, p1.health)
    p1.health = 1
    assert.is_true(rt:on_gm_command("p1", { action = "damage_self_half" }, true).ok)
    assert.are.equal(1, p1.health)

    assert.is_true(rt:on_gm_command("p1", { action = "apply_slow" }, true).ok)
    assert.is_near(3.0, char1.controller.walkSpeed, 1e-9)
    assert.is_true(rt:on_gm_command("p1", { action = "clear_controls" }, true).ok)
    assert.are.equal(0.0, p1.slowEnd)
    assert.is_near(6.0, char1.controller.walkSpeed, 1e-9)

    -- 3) kill_self + fxEvents + Dead 门禁 + add_kill + reset_sandbox（不调 on_respawn / 不写 OrderedDataStore）
    assert.is_true(rt:on_gm_command("p1", { action = "add_kill" }, true).ok)
    assert.are.equal(1, p1.killCount)
    assert.are.equal("p1", rt:get_leader_user_id())
    assert.are.equal(0, p1.dirtyKillDelta)

    assert.is_true(rt:on_gm_command("p1", { action = "spawn_dummy", preset = "normal" }, true).ok)
    assert.is_true(rt:on_gm_command("p1", { action = "spawn_ice", kind = "normal" }, true).ok)
    assert.is_true(rt:on_gm_command("p1", { action = "spawn_soul_orb" }, true).ok)

    assert.is_true(rt:on_gm_command("p1", { action = "kill_self" }, true).ok)
    assert.are.equal(Config.PLAYER_STATE.DEAD, p1.state)
    assert.is_true(last_fx_has_type(host, "player_kill"))

    -- Dead 态拒绝作用于自身存活态的 GM 指令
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

    -- reset_sandbox 在 Dead 态也可执行：清理死亡残留、假人与生成物，回场满血满刀+5s无敌，且 respawnCount 保持 0
    local resetAll = rt:on_gm_command("p1", { action = "reset_sandbox" }, true)
    assert.is_true(resetAll.ok)
    assert.are.equal(Config.PLAYER_STATE.ALIVE, p1.state)
    assert.are.equal(0, p1.respawnCount)
    assert.are.equal(0, p1.killCount)
    assert.is_nil(p1.deathSnapshot)
    assert.are.equal(0.0, p1.respawnRemain)
    assert.same({ lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 }, p1.runStats)
    assert.are.equal("", p1.heldItem)
    assert.are.equal(100, p1.health)
    assert.same({ 10, 10, 10 }, p1.blades)
    assert.is_near(host.now() + Config.SPAWN_SHIELD_DURATION, p1.shieldEnd, 1e-6)
    assert.is_nil(find_first_dummy_uid(rt))
    assert.are.equal(0, count_map(host:get_soul_orbs()))
    assert.are.equal(0, count_map(host:get_ice_blocks()))
    assert.are.equal(0, #host:get_board_writes())

    -- 验证下发了 visible=false 的 respawn_state 关闭复活弹窗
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
  it("playerCount 仅统计真实玩家，假人在操作者高度 py 出生且 shieldEnd=0，zero_blade/normal/maxed 预设正确", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 603 })
    local rt = Runtime.new(host)

    rt:on_player_join("op", "Operator")
    assert.are.equal(1, rt:get_player_count())
    local baseIceTarget = rt:get_ice_target_count()

    -- 操作者站在高度 y = 5.2，朝向 +X，确保假人复用 py 避免 MAX_HEIGHT_DIFF 漏判
    host:set_player_position("op", 10.0, 5.2, -20.0)
    host:set_player_forward("op", 1.0, 0.0)

    assert.is_true(rt:on_gm_command("op", { action = "spawn_dummy", preset = "zero_blade" }, true).ok)
    local dZeroUid, dZero = find_first_dummy_uid(rt)
    assert.is_not_nil(dZeroUid)
    assert.is_true(Config.is_dummy_user_id(dZeroUid))
    assert.are.equal(0.0, dZero.shieldEnd)
    assert.are.same({ 0, 0, 0 }, dZero.blades)
    assert.are.equal(0.0, dZero.reforgeEnd)
    assert.is_true(dZero.disableReforge)
    local dx, dy, dz = host.get_player_position(dZeroUid)
    assert.is_near(15.0, dx, 1e-6)
    assert.is_near(5.2, dy, 1e-6)
    assert.is_near(-20.0, dz, 1e-6)

    -- playerCount 与冰封目标数不得因假人变化
    assert.are.equal(1, rt:get_player_count())
    assert.are.equal(baseIceTarget, rt:get_ice_target_count())

    -- 推进 3.5s：zero_blade 木桩不得自动重铸出刀
    host:set_player_position("op", -150.0, 5.2, -150.0)
    host:tick_frames(rt, 105, 1 / 30)
    assert.same({ 0, 0, 0 }, dZero.blades)

    assert.is_true(rt:on_gm_command("op", { action = "clear_dummies" }, true).ok)
    assert.is_nil(rt:get_player(dZeroUid))
    assert.is_nil(host:get_character(dZeroUid))
    assert.are.equal(1, rt:get_player_count())

    -- normal 与 maxed 预设校验
    host:set_player_position("op", 0.0, 2.0, 0.0)
    host:set_player_forward("op", 0.0, 1.0)
    assert.is_true(rt:on_gm_command("op", { action = "spawn_dummy", preset = "normal" }, true).ok)
    local dNormUid, dNorm = find_first_dummy_uid(rt)
    assert.are.equal(1, dNorm.stats.bladeLevel)
    assert.are.equal(3, dNorm.stats.bladeCount)
    assert.are.equal(100, dNorm.health)
    assert.same({ 10, 10, 10 }, dNorm.blades)
    assert.is_true(rt:on_gm_command("op", { action = "clear_dummies" }, true).ok)

    assert.is_true(rt:on_gm_command("op", { action = "spawn_dummy", preset = "maxed" }, true).ok)
    local dMaxUid, dMax = find_first_dummy_uid(rt)
    assert.are.equal(10, dMax.stats.bladeLevel)
    assert.are.equal(10, dMax.stats.bladeCount)
    assert.are.equal(270, dMax.stats.bladeSpeedDeg)
    assert.is_near(7.5, dMax.stats.bladeLength, 1e-9)
    assert.are.equal(400, dMax.stats.maxHealth)
    assert.are.equal(400, dMax.health)
    assert.are.equal(10, #dMax.blades)
    assert.are.equal(100, dMax.blades[1])
  end)

  it("真实 30Hz 刀碰刀耐久扣减/碎裂、刀碰人伤害/HitGuard、击杀假人掉灵魂球并立即清理实体", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 604 })
    local rt = Runtime.new(host)

    rt:on_player_join("op", "Operator")
    local op = rt:get_player("op")
    rt:on_gm_command("op", { action = "upgrade_stat", stat = "lv" }, true) -- Lv2 (20 耐)
    rt:on_gm_command("op", { action = "clear_shield" }, true)

    -- 推进到 t = 8.0s，使 op 相位回到 0 rad
    host:set_player_position("op", -150.0, 2.0, 0.0)
    host:tick_frames(rt, 240, 1 / 30)

    -- 1) 在 t = 8.0s 生成 normal 假人（锚点相位亦为 0 rad），放置于交错位置跑 1 帧 30Hz 撞刀
    assert.is_true(rt:on_gm_command("op", { action = "spawn_dummy", preset = "normal" }, true).ok)
    local dNormUid, dNorm = find_first_dummy_uid(rt)
    local dNormChar = host:get_character(dNormUid)

    host:set_player_position("op", 0.0, 2.0, 0.0)
    host:set_player_position(dNormUid, 4.0, 2.0, -2.5)
    host:tick_frames(rt, 1, 1 / 30)

    assert.same({ 10, 20, 20 }, op.blades)
    assert.same({ 10, 0, 10 }, dNorm.blades)
    assert.are.equal(5, dNormChar.attrs.B_Mask)

    -- 对 normal 假人执行 dummy_action break_all 应触发 3.0s 重铸，refill 回满
    assert.is_true(rt:on_gm_command("op", { action = "dummy_action", op = "break_all" }, true).ok)
    assert.same({ 0, 0, 0 }, dNorm.blades)
    assert.is_near(host.now() + 3.0, dNorm.reforgeEnd, 1e-6)
    assert.is_true(rt:on_gm_command("op", { action = "dummy_action", op = "refill" }, true).ok)
    assert.same({ 10, 10, 10 }, dNorm.blades)
    assert.are.equal(0.0, dNorm.reforgeEnd)

    assert.is_true(rt:on_gm_command("op", { action = "clear_dummies" }, true).ok)

    -- 2) 生成 zero_blade 木桩，先用 max_all_stats 将操作者升到单刀 100 攻，把木桩设到 150 HP 测 HitGuard 与死亡掉球
    assert.is_true(rt:on_gm_command("op", { action = "max_all_stats" }, true).ok)
    assert.is_true(rt:on_gm_command("op", { action = "clear_shield" }, true).ok)
    assert.is_true(rt:on_gm_command("op", { action = "spawn_dummy", preset = "zero_blade" }, true).ok)
    local dZeroUid, dZero = find_first_dummy_uid(rt)
    dZero.stats.maxHealth = 150
    dZero.health = 150

    local ang1 = Geometry.base_angle(op.anchor, host.now() + 1 / 60)
    host:set_player_position("op", 0.0, 2.0, 0.0)
    host:set_player_position(dZeroUid, 2.0 * math.cos(ang1), 2.0, 2.0 * math.sin(ang1))
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(50, dZero.health) -- 150 - 100 = 50

    -- 0.25s 受击保护窗内（第 2 帧）不得二次扣血
    local ang2 = Geometry.base_angle(op.anchor, host.now() + 1 / 60)
    host:set_player_position(dZeroUid, 2.0 * math.cos(ang2), 2.0, 2.0 * math.sin(ang2))
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(50, dZero.health)

    -- 推进 8 帧超过 0.25s 保护窗，再次命中击杀假人 -> 掉落灵魂球、killCount+1、假人立即销毁清理
    host:set_player_position(dZeroUid, -150.0, 2.0, -150.0)
    host:tick_frames(rt, 7, 1 / 30)
    local angKill = Geometry.base_angle(op.anchor, host.now() + 1 / 60)
    host:set_player_position(dZeroUid, 2.0 * math.cos(angKill), 2.0, 2.0 * math.sin(angKill))
    host:tick_frames(rt, 1, 1 / 30)

    assert.are.equal(1, op.killCount)
    assert.are.equal(1, count_map(host:get_soul_orbs()))
    assert.is_nil(rt:get_player(dZeroUid))
    assert.is_nil(host:get_character(dZeroUid))
    assert.are.equal(1, rt:get_player_count())
  end)

  it("假人巡逻、pull/控制动作、无假人返回 no_dummy，以及 12 假人 / 24 冰封 / 16 灵魂球资源上限", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 605 })
    local rt = Runtime.new(host)
    rt:on_player_join("op", "Operator")

    -- 无假人时 dummy_action 返回 no_dummy
    local noDummyRes = rt:on_gm_command("op", { action = "dummy_action", op = "pull" }, true)
    assert.is_false(noDummyRes.ok)
    assert.are.equal("no_dummy", noDummyRes.reason)

    -- 1) 巡逻移动 + stun 暂停 + slow 半速 + pull 拉回面前
    host:set_player_position("op", 0.0, 3.5, 0.0)
    host:set_player_forward("op", 1.0, 0.0)
    assert.is_true(rt:on_gm_command("op", { action = "spawn_dummy", preset = "zero_blade" }, true).ok)
    local dUid, dPlayer = find_first_dummy_uid(rt)
    local ox, _, oz = host.get_player_position(dUid)

    assert.is_true(rt:on_gm_command("op", { action = "dummy_action", op = "toggle_patrol" }, true).ok)
    assert.is_true(dPlayer.patrolEnabled)
    host:tick_frames(rt, 15, 1 / 30)
    local px1, py1, pz1 = host.get_player_position(dUid)
    assert.is_true(math.abs(px1 - ox) > 0.1 or math.abs(pz1 - oz) > 0.1)
    assert.is_true(math.abs(px1 - dPlayer.patrolOrigin.x) <= Config.GM_DUMMY_PATROL_RADIUS + 1e-4)
    assert.is_near(3.5, py1, 1e-6)

    -- 眩晕期间停止巡逻位置不变
    assert.is_true(rt:on_gm_command("op", { action = "dummy_action", op = "stun" }, true).ok)
    local pxStun, _, pzStun = host.get_player_position(dUid)
    host:tick_frames(rt, 10, 1 / 30)
    local pxAfterStun, _, pzAfterStun = host.get_player_position(dUid)
    assert.is_near(pxStun, pxAfterStun, 1e-6)
    assert.is_near(pzStun, pzAfterStun, 1e-6)

    -- 减速与护盾、pull 校验
    assert.is_true(rt:on_gm_command("op", { action = "dummy_action", op = "slow" }, true).ok)
    assert.is_true(dPlayer.slowEnd > host.now())
    assert.is_true(rt:on_gm_command("op", { action = "dummy_action", op = "shield" }, true).ok)
    assert.is_true(dPlayer.shieldEnd > host.now())
    assert.are.equal(0.0, dPlayer.stunEnd)
    assert.are.equal(0.0, dPlayer.slowEnd)

    host:set_player_position("op", -30.0, 2.0, 20.0)
    host:set_player_forward("op", 0.0, 1.0)
    assert.is_true(rt:on_gm_command("op", { action = "dummy_action", op = "pull" }, true).ok)
    local pullX, _, pullZ = host.get_player_position(dUid)
    assert.is_near(-30.0, pullX, 1e-6)
    assert.is_near(25.0, pullZ, 1e-6)

    -- 2) 假人上限 GM_MAX_DUMMIES
    for _ = 2, Config.GM_MAX_DUMMIES do
      assert.is_true(rt:on_gm_command("op", { action = "spawn_dummy", preset = "zero_blade" }, true).ok)
    end
    local overDummy = rt:on_gm_command("op", { action = "spawn_dummy", preset = "zero_blade" }, true)
    assert.is_false(overDummy.ok)
    assert.are.equal("dummy_limit_reached", overDummy.reason)

    assert.is_true(rt:on_gm_command("op", { action = "clear_dummies" }, true).ok)
    assert.is_true(rt:on_gm_command("op", { action = "spawn_dummy", preset = "zero_blade" }, true).ok)
    assert.is_true(rt:on_gm_command("op", { action = "clear_dummies" }, true).ok)

    -- 3) GM 冰封上限 GM_MAX_SPAWNED_ICE = 24 与 clear_spawned 保留系统冰封
    -- 先触发一次系统周期刷冰，验证 clear_spawned 不误删系统冰封
    host:tick_frames(rt, Config.ICE_REFILL_TICKS, 1 / 30)
    local naturalIceCount = rt:get_ice_block_count()
    assert.is_true(naturalIceCount > 0)

    for i = 1, Config.GM_MAX_SPAWNED_ICE do
      local kind = (i % 2 == 0) and "rare" or "normal"
      local rIce = rt:on_gm_command("op", { action = "spawn_ice", kind = kind }, true)
      assert.is_true(rIce.ok)
    end
    local overIce = rt:on_gm_command("op", { action = "spawn_ice", kind = "normal" }, true)
    assert.is_false(overIce.ok)
    assert.are.equal("quota_exceeded", overIce.reason)

    -- 4) GM 灵魂球上限 GM_MAX_SPAWNED_ORBS = 16 与 clear_spawned 保留自然战斗灵魂球
    -- 远离玩家位置防止立即拾取
    host:set_player_position("op", 170.0, 2.0, 170.0)
    for _ = 1, Config.GM_MAX_SPAWNED_ORBS do
      assert.is_true(rt:on_gm_command("op", { action = "spawn_soul_orb" }, true).ok)
    end
    local overOrb = rt:on_gm_command("op", { action = "spawn_soul_orb" }, true)
    assert.is_false(overOrb.ok)
    assert.are.equal("quota_exceeded", overOrb.reason)

    -- 注入一个非 gmSpawned 的战斗升级掉落物，验证 clear_spawned 只清理 gmSpawned
    local fxTmp = {}
    rt:_spawn_world_drop({
      source = "kill",
      rewardKind = "upgrade",
      rewardId = "blade_level",
      rewardType = Config.UPGRADE_TYPE.BLADE_LEVEL,
      x = -150.0,
      y = 2.0,
      z = -150.0,
      pickupLockSec = 0.0,
      victimId = "combat_vic",
    }, host.now(), fxTmp)
    assert.are.equal(Config.GM_MAX_SPAWNED_ORBS + 1, rt:get_soul_orb_count())

    assert.is_true(rt:on_gm_command("op", { action = "clear_spawned" }, true).ok)
    assert.are.equal(naturalIceCount, rt:get_ice_block_count())
    assert.are.equal(1, rt:get_soul_orb_count())
    -- 清理后可再次生成
    assert.is_true(rt:on_gm_command("op", { action = "spawn_ice", kind = "rare" }, true).ok)
    assert.is_true(rt:on_gm_command("op", { action = "spawn_soul_orb" }, true).ok)
  end)

  it("假人死亡掉落灵魂球不占用 GM 配额且 reset_sandbox 彻底清除，真实玩家死亡自然灵魂球被 clear_spawned 保留", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 606 })
    local rt = Runtime.new(host)

    rt:on_player_join("op", "Operator")
    rt:on_player_join("real_vic", "RealVictim")
    local op = rt:get_player("op")
    local realVic = rt:get_player("real_vic")

    -- 移开 real_vic 避免干扰，并让 op 满配且无敌失效
    host:set_player_position("real_vic", -170.0, 2.0, -170.0)
    rt:on_gm_command("op", { action = "max_all_stats" }, true)
    rt:on_gm_command("op", { action = "clear_shield" }, true)

    -- 1) 在 _step_tick 中击杀升过 1 次级的 zero_blade 假人，掉落假人世界掉落物
    rt:on_gm_command("op", { action = "spawn_dummy", preset = "zero_blade" }, true)
    local dUid = find_first_dummy_uid(rt)
    assert.is_not_nil(dUid)
    rt:get_player(dUid).runStats.lv = 1

    local ang1 = Geometry.base_angle(op.anchor, host.now() + 1 / 60)
    host:set_player_position("op", 0.0, 2.0, 0.0)
    host:set_player_position(dUid, 2.0 * math.cos(ang1), 2.0, 2.0 * math.sin(ang1))
    host:tick_frames(rt, 1, 1 / 30)

    assert.is_nil(rt:get_player(dUid))
    assert.are.equal(1, rt:get_soul_orb_count())
    assert.are.equal(1, count_map(host:get_soul_orbs()))

    -- 2) 假人掉落灵魂球不得占用 GM spawn_soul_orb 配额（仍可满额生成 16 个）
    host:set_player_position("op", 170.0, 2.0, 170.0)
    for _ = 1, Config.GM_MAX_SPAWNED_ORBS do
      assert.is_true(rt:on_gm_command("op", { action = "spawn_soul_orb" }, true).ok)
    end
    assert.are.equal(Config.GM_MAX_SPAWNED_ORBS + 1, rt:get_soul_orb_count())
    local overRes = rt:on_gm_command("op", { action = "spawn_soul_orb" }, true)
    assert.is_false(overRes.ok)
    assert.are.equal("quota_exceeded", overRes.reason)

    -- 3) 调用 reset_sandbox：假人掉落的灵魂球与 GM 生成灵魂球必须全部清空（0 残留）
    assert.is_true(rt:on_gm_command("op", { action = "reset_sandbox" }, true).ok)
    assert.are.equal(0, rt:get_soul_orb_count())
    assert.are.equal(0, count_map(host:get_soul_orbs()))

    -- 4) 真实玩家击杀升过 1 次级的 real_vic 产生自然掉落物，再生成 1 个 GM 掉落物后调用 clear_spawned：自然掉落物必须保留
    rt:on_gm_command("op", { action = "max_all_stats" }, true)
    rt:on_gm_command("op", { action = "clear_shield" }, true)
    realVic.shieldEnd = 0.0
    realVic.runStats.lv = 1
    realVic.blades = { 0, 0, 0, 0, 0, 0, 0, 0 }
    local ang2 = Geometry.base_angle(op.anchor, host.now() + 1 / 60)
    host:set_player_position("op", 0.0, 2.0, 0.0)
    host:set_player_position("real_vic", 2.0 * math.cos(ang2), 2.0, 2.0 * math.sin(ang2))
    host:tick_frames(rt, 1, 1 / 30)

    assert.are.equal(Config.PLAYER_STATE.DEAD, realVic.state)
    assert.are.equal(1, rt:get_soul_orb_count())

    host:set_player_position("op", 170.0, 2.0, 170.0)
    assert.is_true(rt:on_gm_command("op", { action = "spawn_soul_orb" }, true).ok)
    assert.are.equal(2, rt:get_soul_orb_count())

    assert.is_true(rt:on_gm_command("op", { action = "clear_spawned" }, true).ok)
    assert.are.equal(1, rt:get_soul_orb_count())
    assert.are.equal(1, count_map(host:get_soul_orbs()))
  end)
end)

describe("blade100 GM 批量撒点（BatchSpawn）", function()
  local function collect_dummy_positions(rt)
    local list = {}
    for uid, p in pairs(rt.players) do
      if p.isDummy then
        local x, _, z = rt.host.get_player_position(uid)
        list[#list + 1] = { x = x, z = z, player = p }
      end
    end
    table.sort(list, function(a, b)
      if a.x == b.x then
        return a.z < b.z
      end
      return a.x < b.x
    end)
    return list
  end

  local function min_pairwise_dist(list)
    local minD = math.huge
    for i = 1, #list do
      for j = i + 1, #list do
        local d = math.sqrt(Geometry.xz_distance_sq(list[i].x, list[i].z, list[j].x, list[j].z))
        if d < minD then
          minD = d
        end
      end
    end
    return minD
  end

  it("数量/安全区/间距/幂等/上限与同 tick 确定性", function()
    local host = FakeHost.new({ start_time = 20.0, seed = 701 })
    local rt = Runtime.new(host)
    rt:on_player_join("p1", "Tester")
    host:set_player_position("p1", 0.0, 2.0, 0.0)

    local res = rt:on_gm_command("p1", { action = "spawn_dummy_batch", preset = "normal", count = 10 }, true)
    assert.is_true(res.ok)
    assert.are.equal(10, res.spawned)
    assert.are.equal(10, res.requested)
    assert.are.equal(10, rt:get_dummy_count())

    local positions = collect_dummy_positions(rt)
    assert.are.equal(10, #positions)
    for _, pos in ipairs(positions) do
      assert.is_true(math.abs(pos.x) <= Config.SAFE_HALF_EXTENT + 1e-6)
      assert.is_true(math.abs(pos.z) <= Config.SAFE_HALF_EXTENT + 1e-6)
      local d = math.sqrt(Geometry.xz_distance_sq(pos.x, pos.z, 0.0, 0.0))
      assert.is_true(d >= Config.GM_BATCH_PLAYER_MIN_DIST - 1e-6)
    end
    assert.is_true(min_pairwise_dist(positions) >= Config.GM_BATCH_DUMMY_MIN_DIST_TIERS[1] - 1e-6)

    -- 同一 tick 内重复执行：位置完全一致（确定性 RNG）
    local again = rt:on_gm_command("p1", { action = "spawn_dummy_batch", preset = "normal", count = 10 }, true)
    assert.is_true(again.ok)
    local positionsAgain = collect_dummy_positions(rt)
    assert.are.equal(#positions, #positionsAgain)
    for i = 1, #positions do
      assert.is_near(positions[i].x, positionsAgain[i].x, 1e-9)
      assert.is_near(positions[i].z, positionsAgain[i].z, 1e-9)
    end

    -- 幂等：再次批量先清空旧假人
    local res2 = rt:on_gm_command("p1", { action = "spawn_dummy_batch", preset = "normal", count = 5 }, true)
    assert.is_true(res2.ok)
    assert.are.equal(5, res2.spawned)
    assert.are.equal(5, rt:get_dummy_count())

    -- 上限：批量铺满 GM_MAX_DUMMIES，单点追加被拒
    local resMax = rt:on_gm_command("p1", {
      action = "spawn_dummy_batch",
      preset = "zero_blade",
      count = Config.GM_BATCH_MAX,
    }, true)
    assert.is_true(resMax.ok)
    assert.are.equal(Config.GM_BATCH_MAX, resMax.spawned)
    assert.are.equal(Config.GM_MAX_DUMMIES, rt:get_dummy_count())

    local over = rt:on_gm_command("p1", { action = "spawn_dummy", preset = "normal" }, true)
    assert.is_false(over.ok)
    assert.are.equal("dummy_limit_reached", over.reason)
  end)

  it("混合档构成：普通 60% / 木桩 20% / 满配 20%", function()
    local host = FakeHost.new({ start_time = 30.0, seed = 702 })
    local rt = Runtime.new(host)
    rt:on_player_join("p1", "Tester")

    local res = rt:on_gm_command("p1", { action = "spawn_dummy_batch", preset = "mixed", count = 10 }, true)
    assert.is_true(res.ok)
    assert.are.equal(10, res.spawned)

    local counts = { zero_blade = 0, normal = 0, maxed = 0 }
    for _, p in pairs(rt.players) do
      if p.isDummy then
        if p.disableReforge then
          counts.zero_blade = counts.zero_blade + 1
        elseif p.stats.bladeLevel == Config.MAX_LEVEL then
          counts.maxed = counts.maxed + 1
        else
          counts.normal = counts.normal + 1
        end
      end
    end
    assert.are.equal(6, counts.normal)
    assert.are.equal(2, counts.zero_blade)
    assert.are.equal(2, counts.maxed)
  end)

  it("满配批量：后铺假人必须避开已铺满配刀阵覆盖圈（刀长 + 1m）", function()
    local host = FakeHost.new({ start_time = 40.0, seed = 703 })
    local rt = Runtime.new(host)
    rt:on_player_join("p1", "Tester")

    local res = rt:on_gm_command("p1", { action = "spawn_dummy_batch", preset = "maxed", count = 10 }, true)
    assert.is_true(res.ok)
    assert.are.equal(10, res.spawned)

    local positions = collect_dummy_positions(rt)
    local minZoneDist = math.huge
    for _, p in pairs(rt.players) do
      if p.isDummy then
        minZoneDist = math.min(minZoneDist, (p.stats.bladeLength or 0.0) + Config.GM_BATCH_EXCLUDE_PAD)
      end
    end
    assert.is_true(minZoneDist < math.huge)
    -- 满配假人自身刀阵半径 8m 大于基础假人间距 6m，禁区生效时两两间距不小于该半径
    assert.is_true(min_pairwise_dist(positions) >= minZoneDist - 1e-6)
  end)
end)
