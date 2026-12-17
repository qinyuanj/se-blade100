local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
local Stats = require("common.kernel.api").Stats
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
    local p1 = rt:get_player("p1")

    assert.are.equal(3, p1.stats.bladeLevel)
    assert.are.equal(700, p1.stats.maxHealth)

    p1.health = 50
    p1.blades[2] = 0
    p1.reforgeEnd = 15.0
    local upHp = rt:on_gm_command("p1", { action = "upgrade_stat", stat = "hp" }, true)
    assert.is_true(upHp.ok)
    assert.are.equal(800, p1.stats.maxHealth)
    assert.are.equal(150, p1.health)
    assert.same({ 30, 30, 30 }, p1.blades)
    assert.are.equal(0.0, p1.reforgeEnd)

    host:tick_frames(rt, 37, 1 / 30)
    local nowBeforeSpd = host.ports.clock.now()
    local thetaBeforeSpd = Geometry.base_angle(p1.anchor, nowBeforeSpd)
    local upSpd = rt:on_gm_command("p1", { action = "upgrade_stat", stat = "spd" }, true)
    assert.is_true(upSpd.ok)
    assert.are.equal(105, p1.stats.bladeSpeedDeg)
    assert.is_true(Geometry.angle_diff(thetaBeforeSpd, Geometry.base_angle(p1.anchor, nowBeforeSpd)) < 1e-6)

    host:tick_frames(rt, 19, 1 / 30)
    local nowBeforeMax = host.ports.clock.now()
    local thetaBeforeMax = Geometry.base_angle(p1.anchor, nowBeforeMax)
    p1.health = 50
    p1.blades[1] = 0
    local maxRes = rt:on_gm_command("p1", { action = "max_all_stats" }, true)
    assert.is_true(maxRes.ok)
    assert.are.same({ lv = 17, cnt = 18, spd = 18, len = 18, move = 17, hp = 17 }, p1.runStats)
    assert.are.equal(Config.MAX_LEVEL, p1.stats.bladeLevel)
    assert.are.equal(Config.MAX_BLADE_COUNT, p1.stats.bladeCount)
    assert.are.equal(Config.MAX_BLADE_SPEED_DEG, p1.stats.bladeSpeedDeg)
    assert.is_near(Config.MAX_BLADE_LENGTH, p1.stats.bladeLength, 1e-9)
    assert.is_near(17.4, p1.stats.walkSpeed, 1e-9)
    assert.are.equal(Config.MAX_HEALTH_CAP, p1.stats.maxHealth)
    assert.are.equal(Config.MAX_HEALTH_CAP, p1.health)
    assert.are.equal(Config.MAX_BLADE_COUNT, #p1.blades)
    assert.are.equal(200, p1.blades[1])
    assert.is_true(Geometry.angle_diff(thetaBeforeMax, Geometry.base_angle(p1.anchor, nowBeforeMax)) < 1e-6)

    p1.health = 100
    p1.blades[3] = 0
    local ovRes = rt:on_gm_command("p1", { action = "upgrade_stat", stat = "lv" }, true)
    assert.is_true(ovRes.ok)
    assert.are.equal(Config.MAX_LEVEL, p1.stats.bladeLevel)
    assert.are.equal(580, p1.health)
    assert.are.equal(200, p1.blades[3])

    rt:on_gm_command("p1", { action = "apply_shield" }, true)
    assert.is_true(p1.invulnerableEnd > host.ports.clock.now())
    host:tick_frames(rt, 13, 1 / 30)
    local nowBeforeReset = host.ports.clock.now()
    p1.protectedEnd = nowBeforeReset + 5.0
    p1.stunEnd = nowBeforeReset + 3.0
    p1.slowEnd = nowBeforeReset + 5.0
    p1.speedBoostEnd = nowBeforeReset + 5.0
    p1.health = 50
    p1.blades[1] = 0
    local thetaBeforeReset = Geometry.base_angle(p1.anchor, nowBeforeReset)

    local resetRes = rt:on_gm_command("p1", { action = "reset_stats" }, true)
    assert.is_true(resetRes.ok)
    assert.same({ lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 }, p1.runStats)
    assert.same({ lv = 2, cnt = 1, spd = 1, len = 1, move = 2, hp = 2 }, p1.permStats)
    assert.are.equal(0.0, p1.invulnerableEnd)
    assert.are.equal(0.0, p1.protectedEnd)
    assert.are.equal(0.0, p1.stunEnd)
    assert.are.equal(0.0, p1.slowEnd)
    assert.are.equal(0.0, p1.speedBoostEnd)
    assert.are.equal(3, p1.stats.bladeLevel)
    assert.are.equal(3, p1.stats.bladeCount)
    assert.are.equal(700, p1.stats.maxHealth)
    assert.are.equal(700, p1.health)
    assert.same({ 30, 30, 30 }, p1.blades)
    assert.is_true(Geometry.angle_diff(thetaBeforeReset, Geometry.base_angle(p1.anchor, nowBeforeReset)) < 1e-6)
  end)

  it("R-014 全碎掩码与 3s 重铸，R-030 无敌 15s 封顶净化，R-035 道具替换不回刀，未知指令拒收，阵亡态门禁与 reset_sandbox 清理", function()
    local host = FakeHost.new({ start_time = 20.0, seed = 602 })
    local rt = Runtime.new(host.ports)
    rt:on_player_join("p1", "Tester")
    local p1 = rt:get_player("p1")
    local char1 = host:get_character("p1")

    assert.is_true(p1.protectedEnd > host.ports.clock.now())
    assert.are.equal(0.0, p1.invulnerableEnd)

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
    assert.same({ 0, 0 }, p1.blades)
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

    p1.invulnerableEnd = 0.0
    p1.stunEnd = host.ports.clock.now() + Config.FLASHBANG_DURATION
    p1.slowEnd = host.ports.clock.now() + Config.SNOWBALL_DURATION

    assert.is_true(rt:on_gm_command("p1", { action = "apply_shield" }, true).ok)
    assert.are.equal(0.0, p1.stunEnd)
    assert.are.equal(0.0, p1.slowEnd)
    assert.are.equal(0.0, p1.protectedEnd)
    assert.is_near(host.ports.clock.now() + 10.0, p1.invulnerableEnd, 1e-6)
    assert.is_near(6.0, char1.controller.walkSpeed, 1e-9)
    assert.is_true(char1.controller.states.Jumping)

    assert.is_true(rt:on_gm_command("p1", { action = "apply_shield" }, true).ok)
    assert.is_near(host.ports.clock.now() + 15.0, p1.invulnerableEnd, 1e-6)

    assert.is_true(rt:on_gm_command("p1", { action = "add_kill" }, true).ok)
    assert.are.equal(1, p1.killCount)
    assert.are.equal("p1", rt:get_leader_user_id())
    assert.are.equal(0, p1.dirtyKillDelta)

    assert.is_true(rt:on_gm_command("p1", { action = "spawn_dummy", preset = "normal" }, true).ok)
    assert.is_true(rt:on_gm_command("p1", { action = "spawn_ice", kind = "rare" }, true).ok)

    assert.is_true(rt:on_gm_command("p1", { action = "kill_self" }, true).ok)
    assert.are.equal(Config.PLAYER_STATE.DEAD, p1.state)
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
    assert.are.equal(Config.PLAYER_STATE.ALIVE, p1.state)
    assert.are.equal(0, p1.respawnCount)
    assert.are.equal(0, p1.killCount)
    assert.is_nil(p1.deathSnapshot)
    assert.are.equal(0.0, p1.respawnRemain)
    assert.same({ lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 }, p1.runStats)
    assert.are.equal("", p1.heldItem)
    assert.are.equal(Config.BASE_MAX_HEALTH, p1.health)
    assert.same({ 10, 10 }, p1.blades)
    assert.is_near(host.ports.clock.now() + Config.SPAWN_PROTECTED_DURATION, p1.protectedEnd, 1e-6)
    assert.are.equal(0.0, p1.invulnerableEnd)
    assert.is_true(rt:on_gm_command("p1", { action = "kill_self" }, true).ok)
    assert.are.equal(Config.PLAYER_STATE.DEAD, p1.state)
    assert.are.equal(0.0, p1.protectedEnd)
    assert.are.equal(0.0, p1.invulnerableEnd)
    assert.is_true(rt:on_gm_command("p1", { action = "reset_sandbox" }, true).ok)
    assert.is_near(host.ports.clock.now() + Config.SPAWN_PROTECTED_DURATION, p1.protectedEnd, 1e-6)
    assert.are.equal(0.0, p1.invulnerableEnd)
    assert.is_nil(find_first_dummy_uid(rt))
    assert.are.equal(0, count_map(host:get_world_drops()))
    assert.are.equal(0, count_map(host:get_ice_blocks()))
    assert.are.equal(0, #host:get_board_writes())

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
    assert.are.equal(1, rt:get_player_count())
    for _ = 1, 10 do
      host:tick_frames(rt, 60, 1 / 30)
    end
    local baseIceCount = rt:get_ice_block_count()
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
    assert.is_true(dZero.disableReforge)
    local dx, dy, dz = host.ports.world.get_player_position(dZeroUid)
    assert.is_near(15.0, dx, 1e-6)
    assert.is_near(5.2, dy, 1e-6)
    assert.is_near(-20.0, dz, 1e-6)

    assert.are.equal(1, rt:get_player_count())

    host:set_player_position("op", -150.0, 5.2, -150.0)
    host:tick_frames(rt, 120, 1 / 30)
    assert.same({ 0, 0 }, dZero.blades)
    assert.are.equal(baseIceCount, rt:get_ice_block_count())

    assert.is_true(rt:on_gm_command("op", { action = "clear_dummies" }, true).ok)
    assert.is_nil(rt:get_player(dZeroUid))
    assert.is_nil(host:get_character(dZeroUid))
    assert.are.equal(1, rt:get_player_count())

    host:set_player_position("op", 0.0, 2.0, 0.0)
    host:set_player_forward("op", 0.0, 1.0)
    assert.is_true(rt:on_gm_command("op", { action = "spawn_dummy", preset = "normal" }, true).ok)
    local dNormUid, dNorm = find_first_dummy_uid(rt)
    assert.are.equal(1, dNorm.stats.bladeLevel)
    assert.are.equal(2, dNorm.stats.bladeCount)
    assert.are.equal(Config.BASE_MAX_HEALTH, dNorm.health)
    assert.same({ 10, 10 }, dNorm.blades)
    assert.is_true(rt:on_gm_command("op", { action = "clear_dummies" }, true).ok)

    assert.is_true(rt:on_gm_command("op", { action = "spawn_dummy", preset = "maxed" }, true).ok)
    local dMaxUid, dMax = find_first_dummy_uid(rt)
    assert.are.equal(Config.MAX_LEVEL, dMax.stats.bladeLevel)
    assert.are.equal(Config.MAX_BLADE_COUNT, dMax.stats.bladeCount)
    assert.are.equal(Config.MAX_BLADE_SPEED_DEG, dMax.stats.bladeSpeedDeg)
    assert.is_near(Config.MAX_BLADE_LENGTH, dMax.stats.bladeLength, 1e-9)
    assert.are.equal(Config.MAX_HEALTH_CAP, dMax.stats.maxHealth)
    assert.are.equal(Config.MAX_HEALTH_CAP, dMax.health)
    assert.are.equal(Config.MAX_BLADE_COUNT, #dMax.blades)
    assert.are.equal(200, dMax.blades[1])
  end)

  it("单刷假人按动态安全距离公式落点（普通与红名操作者），刷稀有冰块保持 5.0m 不受影响", function()
    assert.is_near(2.5, Config.GM_DUMMY_SPAWN_SAFE_BUFFER, 1e-9)

    local host = FakeHost.new({ start_time = 0.0, seed = 6961 })
    local rt = Runtime.new(host.ports)
    rt:on_player_join("op", "Operator")
    local op = rt:get_player("op")

    host:set_player_position("op", 0.0, 2.0, 0.0)
    host:set_player_forward("op", 1.0, 0.0)

    local normalCases = {
      { preset = "zero_blade", expectedDist = 5.0 },
      { preset = "normal", expectedDist = 6.2 },
      { preset = "maxed", expectedDist = 15.7 },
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

    op.isRedName = true
    op.stats = Stats.compute(op.permStats, op.runStats, false, true)
    assert.is_true(op.isRedName)
    assert.is_near(0.9, op.stats.bodyRadius, 1e-9)

    host:set_player_position("op", 0.0, 2.0, 0.0)
    host:set_player_forward("op", 0.0, 1.0)
    local redNameCases = {
      { preset = "zero_blade", expectedDist = 5.0 },
      { preset = "normal", expectedDist = 6.5 },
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
    local op = rt:get_player("op")

    host:tick_frames(rt, 160, Config.FIXED_DT)
    assert.is_true(op.invulnerableEnd <= host.ports.clock.now())
    assert.is_true(op.protectedEnd <= host.ports.clock.now())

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
      assert.are.equal(Config.PLAYER_STATE.ALIVE, op.state, tc.name)
      assert.are.equal(op.stats.maxHealth, op.health, tc.name)

      assert.is_true(rt:on_gm_command("op", { action = "clear_dummies" }, true).ok)

      local res2 = rt:on_gm_command("op", { action = "spawn_dummy", preset = "maxed" }, true)
      assert.is_true(res2.ok, tc.name)
      local dx2, _, dz2 = host.ports.world.get_player_position(res2.dummyId)
      assert.is_near(dx1, dx2, 1e-6, tc.name)
      assert.is_near(dz1, dz2, 1e-6, tc.name)
      assert.is_true(rt:on_gm_command("op", { action = "clear_dummies" }, true).ok)
    end

    op.isRedName = true
    op.stats = Stats.compute(op.permStats, op.runStats, false, true)
    host:set_player_position("op", -94.0, 2.0, -94.0)
    host:set_player_forward("op", -1.0, -1.0)
    local redRes = rt:on_gm_command("op", { action = "spawn_dummy", preset = "maxed" }, true)
    assert.is_true(redRes.ok)
    local rdx, _, rdz = host.ports.world.get_player_position(redRes.dummyId)
    assert.is_true(Geometry.is_in_safe_zone(rdx, rdz))
    assert.is_true(Geometry.xz_distance(-94.0, -94.0, rdx, rdz) >= 15.0 - 1e-6)
    host:tick_frames(rt, 30, Config.FIXED_DT)
    assert.are.equal(Config.PLAYER_STATE.ALIVE, op.state)
    assert.are.equal(op.stats.maxHealth, op.health)
    assert.is_true(rt:on_gm_command("op", { action = "clear_dummies" }, true).ok)

    op.isRedName = false
    op.stats = Stats.compute(op.permStats, op.runStats, false, false)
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
      assert.are.equal(Config.PLAYER_STATE.ALIVE, op.state)
      assert.are.equal(op.stats.maxHealth, op.health)
    end)
    Config.SAFE_HALF_EXTENT = origSafeHalf
    assert.is_true(okExt, errExt)
  end)

  it("真实 30Hz 刀碰刀耐久扣减/碎裂、刀碰人伤害/HitGuard、击杀假人掉灵魂球并立即清理实体", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 604 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("op", "Operator")
    local op = rt:get_player("op")
    rt:on_gm_command("op", { action = "upgrade_stat", stat = "lv" }, true)
    op.invulnerableEnd = 0.0
    op.protectedEnd = 0.0

    host:set_player_position("op", -90.0, 2.0, 0.0)
    host:tick_frames(rt, 240, 1 / 30)

    assert.is_true(rt:on_gm_command("op", { action = "spawn_dummy", preset = "normal" }, true).ok)
    local dNormUid, dNorm = find_first_dummy_uid(rt)
    local dNormChar = host:get_character(dNormUid)

    host:set_player_position("op", 0.0, 2.0, 30.0)
    host:set_player_position(dNormUid, 3.5, 2.0, 30.0)
    op.anchor = Geometry.create_anchor(host.ports.clock.now(), 0.0, op.stats.bladeSpeedRad)
    dNorm.anchor = Geometry.create_anchor(host.ports.clock.now(), 0.0, dNorm.stats.bladeSpeedRad)
    host:tick_frames(rt, 1, 1 / 30)

    assert.same({ 10, 20 }, op.blades)
    assert.same({ 10, 0 }, dNorm.blades)
    assert.are.equal(1, dNormChar.attrs.B_Mask)

    assert.is_true(rt:on_gm_command("op", { action = "clear_dummies" }, true).ok)

    assert.is_true(rt:on_gm_command("op", { action = "max_all_stats" }, true).ok)
    op.invulnerableEnd = 0.0
    op.protectedEnd = 0.0
    assert.is_true(rt:on_gm_command("op", { action = "spawn_dummy", preset = "zero_blade" }, true).ok)
    local dZeroUid, dZero = find_first_dummy_uid(rt)
    dZero.stats.maxHealth = 250
    dZero.health = 250
    dZero.runStats.lv = 1

    local ang1 = Geometry.base_angle(op.anchor, host.ports.clock.now() + 1 / 60)
    host:set_player_position("op", 3.5, 7.2, -3.5)
    host:set_player_position(dZeroUid, 3.5 + 2.0 * math.cos(ang1), 7.2, -3.5 + 2.0 * math.sin(ang1))
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(50, dZero.health)

    local ang2 = Geometry.base_angle(op.anchor, host.ports.clock.now() + 1 / 60)
    host:set_player_position(dZeroUid, 3.5 + 2.0 * math.cos(ang2), 7.2, -3.5 + 2.0 * math.sin(ang2))
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(50, dZero.health)

    host:set_player_position(dZeroUid, -90.0, 7.2, -90.0)
    host:tick_frames(rt, 7, 1 / 30)
    local angKill = Geometry.base_angle(op.anchor, host.ports.clock.now() + 1 / 60)
    host:set_player_position(dZeroUid, 3.5 + 2.0 * math.cos(angKill), 7.2, -3.5 + 2.0 * math.sin(angKill))
    host:tick_frames(rt, 1, 1 / 30)

    assert.are.equal(1, op.killCount)
    local killDropCount = 0
    for _, d in pairs(host:get_world_drops()) do
      if d.source == "kill" then
        killDropCount = killDropCount + 1
      end
    end
    assert.are.equal(1, killDropCount)
    assert.is_nil(rt:get_player(dZeroUid))
    assert.is_nil(host:get_character(dZeroUid))
    assert.are.equal(1, rt:get_player_count())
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
    local dUid, dPlayer = find_first_dummy_uid(rt)
    local ox, _, oz = host.ports.world.get_player_position(dUid)

    assert.is_true(rt:on_gm_command("op", { action = "dummy_action", op = "toggle_patrol" }, true).ok)
    assert.is_true(dPlayer.patrolEnabled)
    host:tick_frames(rt, 15, 1 / 30)
    local px1, py1, pz1 = host.ports.world.get_player_position(dUid)
    assert.is_true(math.abs(px1 - ox) > 0.1 or math.abs(pz1 - oz) > 0.1)
    assert.is_true(math.abs(px1 - dPlayer.patrolOrigin.x) <= Config.GM_DUMMY_PATROL_RADIUS + 1e-4)
    assert.is_near(3.5, py1, 1e-6)

    assert.is_true(rt:on_gm_command("op", { action = "dummy_action", op = "toggle_patrol" }, true).ok)
    assert.is_false(dPlayer.patrolEnabled)
    local stopX, _, stopZ = host.ports.world.get_player_position(dUid)
    host:tick_frames(rt, 10, 1 / 30)
    local afterStopX, _, afterStopZ = host.ports.world.get_player_position(dUid)
    assert.is_near(stopX, afterStopX, 1e-6)
    assert.is_near(stopZ, afterStopZ, 1e-6)

    assert.is_true(rt:on_gm_command("op", { action = "dummy_action", op = "make_leader" }, true).ok)
    assert.is_true((dPlayer.killCount or 0) >= Config.LEADER_MIN_KILLS)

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
    local naturalIceCount = rt:get_ice_block_count()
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
    local op = rt:get_player("op")
    local combatVic = rt:get_player("combat_vic")
    op.invulnerableEnd = 0.0
    op.protectedEnd = 0.0
    combatVic.invulnerableEnd = 0.0
    combatVic.protectedEnd = 0.0
    combatVic.runStats.lv = 1
    combatVic.blades = {}
    for b = 1, combatVic.stats.bladeCount do
      combatVic.blades[b] = 0
    end
    combatVic.health = 1
    local duelX, duelZ = -180.0, -180.0
    for tryIdx = 0, 20 do
      local cx = -180.0 + tryIdx * 12.0
      local cz = -180.0
      local clear = true
      for _, ice in pairs(rt:get_ice_blocks()) do
        if Geometry.xz_distance_sq(cx, cz, ice.x, ice.z) < 100.0 then
          clear = false
          break
        end
      end
      if clear then
        duelX, duelZ = cx, cz
        break
      end
    end
    local ang = Geometry.base_angle(op.anchor, host.ports.clock.now() + Config.FIXED_DT * 0.5)
    host:set_player_position("op", duelX, 2.0, duelZ)
    host:set_player_position("combat_vic", duelX + 2.0 * math.cos(ang), 2.0, duelZ + 2.0 * math.sin(ang))
    host:tick_frames(rt, 1, Config.FIXED_DT)
    assert.are.equal(Config.PLAYER_STATE.DEAD, combatVic.state)
    assert.are.equal(1, rt:get_world_drop_count())

    assert.is_true(rt:on_gm_command("op", { action = "reset_sandbox" }, true).ok)
    assert.are.equal(naturalIceCount, rt:get_ice_block_count())
    assert.are.equal(1, rt:get_world_drop_count())
    assert.is_true(rt:on_gm_command("op", { action = "spawn_ice", kind = "rare" }, true).ok)
  end)

  it("假人死亡掉落物由 reset_sandbox 彻底清除，真实玩家死亡自然掉落物在 reset_sandbox 中保留", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 606 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("op", "Operator")
    rt:on_player_join("real_vic", "RealVictim")
    local op = rt:get_player("op")
    local realVic = rt:get_player("real_vic")

    host:set_player_position("real_vic", -170.0, 2.0, -170.0)
    rt:on_gm_command("op", { action = "max_all_stats" }, true)
    op.invulnerableEnd = 0.0
    op.protectedEnd = 0.0

    rt:on_gm_command("op", { action = "spawn_dummy", preset = "zero_blade" }, true)
    local dUid = find_first_dummy_uid(rt)
    assert.is_not_nil(dUid)
    rt:get_player(dUid).runStats.lv = 1
    rt:get_player(dUid).health = 150

    local ang1 = Geometry.base_angle(op.anchor, host.ports.clock.now() + 1 / 60)
    host:set_player_position("op", 0.0, 2.0, 30.0)
    host:set_player_position(dUid, 2.0 * math.cos(ang1), 2.0, 30.0 + 2.0 * math.sin(ang1))
    host:tick_frames(rt, 1, 1 / 30)

    assert.is_nil(rt:get_player(dUid))
    assert.are.equal(1, rt:get_world_drop_count())
    assert.are.equal(1, count_map(host:get_world_drops()))

    assert.is_true(rt:on_gm_command("op", { action = "spawn_ice", kind = "rare" }, true).ok)
    assert.are.equal(1, rt:get_ice_block_count())

    assert.is_true(rt:on_gm_command("op", { action = "reset_sandbox" }, true).ok)
    assert.are.equal(0, rt:get_world_drop_count())
    assert.are.equal(0, count_map(host:get_world_drops()))
    assert.are.equal(0, rt:get_ice_block_count())

    rt:on_gm_command("op", { action = "max_all_stats" }, true)
    op.invulnerableEnd = 0.0
    op.protectedEnd = 0.0
    realVic.invulnerableEnd = 0.0
    realVic.protectedEnd = 0.0
    realVic.runStats.lv = 1
    realVic.health = 150
    realVic.blades = { 0, 0, 0, 0, 0, 0, 0, 0 }
    local ang2 = Geometry.base_angle(op.anchor, host.ports.clock.now() + 1 / 60)
    host:set_player_position("op", 0.0, 2.0, 30.0)
    host:set_player_position("real_vic", 2.0 * math.cos(ang2), 2.0, 30.0 + 2.0 * math.sin(ang2))
    host:tick_frames(rt, 1, 1 / 30)

    assert.are.equal(Config.PLAYER_STATE.DEAD, realVic.state)
    assert.are.equal(1, rt:get_world_drop_count())

    assert.is_true(rt:on_gm_command("op", { action = "reset_sandbox" }, true).ok)
    assert.are.equal(1, rt:get_world_drop_count())
    assert.are.equal(1, count_map(host:get_world_drops()))
  end)
end)

describe("blade100 GM 靶场刷冰贴地", function()
  it("GM 刷冰通过静态射线吸附楼面并在无射线时回退 L0 标高，避免空中刷冰浮空", function()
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
