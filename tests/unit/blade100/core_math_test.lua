local stats = require("common.kernel.api").Stats
local geometry = require("common.kernel.api").Geometry
local protocol = require("common.protocol.api").Protocol

describe("blade100 stats (R-001)", function()
  it("无加成时产出规格规定的 1.2 初始属性", function()
    local Config = require("common.kernel.api").Config
    local s = stats.compute(nil, nil, false)
    assert.are.equal(1, s.bladeLevel)
    assert.are.equal(10, s.bladeMaxDur)
    assert.are.equal(2, s.bladeCount)
    assert.are.equal(75, s.bladeSpeedDeg)
    assert.are.equal(2.5, s.bladeLength)
    assert.are.equal(6.0, s.walkSpeed)
    assert.are.equal(500, s.maxHealth)
    assert.are.equal(0.6, s.bodyRadius)

    assert.are.equal(19, Config.MAX_PERM_STEPS)
    assert.are.equal(2.0, Config.REFORGE_DURATION)
    assert.is_nil(Config.STEP_MAX_HEALTH_PCT)
    assert.is_nil(Config.MAX_HEALTH_BONUS)
    assert.is_nil(Config.UPGRADE_TYPE.SHIELD)
    assert.is_nil(Config.UPGRADE_TYPE.HEAL_ALL)
  end)

  it("单刀耐久按每级线性 +10 成长并在 Lv20 封顶 200", function()
    for lv = 1, 20 do
      assert.are.equal(10 + 10 * (lv - 1), stats.blade_max_dur(lv))
    end
    assert.are.equal(10, stats.blade_max_dur(1))
    assert.are.equal(20, stats.blade_max_dur(2))
    assert.are.equal(100, stats.blade_max_dur(10))
    assert.are.equal(200, stats.blade_max_dur(20))
    assert.are.equal(200, stats.blade_max_dur(25))
  end)

  it("所有成长属性均遵守统一 v1.2 硬上限、固定加法生命与 2*rOut < GRID_CELL_SIZE 网格边界", function()
    local Config = require("common.kernel.api").Config
    local s = stats.compute(
      { lv = 19, cnt = 19, spd = 19, len = 19, move = 19, hp = 19 },
      { lv = 20, cnt = 20, spd = 20, len = 20, move = 20, hp = 20 },
      false
    )
    assert.are.equal(20, s.bladeLevel)
    assert.are.equal(200, s.bladeMaxDur)
    assert.are.equal(21, s.bladeCount)
    assert.are.equal(360, s.bladeSpeedDeg)
    assert.are.equal(12.0, s.bladeLength)
    assert.is_near(17.4, s.walkSpeed, 1e-9)
    assert.are.equal(2400, s.maxHealth)

    local prevHp = 0
    for step = 0, Config.MAX_HP_STEPS do
      local st = stats.compute(nil, { hp = step }, false)
      assert.are.equal(500 + step * 100, st.maxHealth)
      assert.is_true(st.maxHealth > prevHp)
      prevHp = st.maxHealth
    end
    assert.are.equal(2300, stats.compute(nil, { hp = 18 }, false).maxHealth)
    assert.are.equal(2400, stats.compute(nil, { hp = 19 }, false).maxHealth)
    assert.are.equal(2400, stats.compute(nil, { hp = 25 }, false).maxHealth)

    -- 加速符 x2 + 减速 x0.5 + 24.0m/s 物理安全上限 + 眩晕 0
    assert.is_near(12.0, stats.compute_walk_speed(nil, nil, false, true), 1e-9)
    assert.is_near(6.0, stats.compute_walk_speed(nil, nil, true, true), 1e-9)
    assert.is_near(24.0, stats.compute_walk_speed(nil, { move = 10 }, false, true), 1e-9)
    assert.is_near(24.0, stats.compute_walk_speed(nil, { move = 19 }, false, true), 1e-9)
    assert.is_near(17.4, stats.compute_walk_speed(nil, { move = 19 }, true, true), 1e-9)
    assert.are.equal(0.0, stats.compute_walk_speed(nil, { move = 19 }, false, true, true))

    local sRed = stats.compute(
      { lv = 19, cnt = 19, spd = 19, len = 19, move = 19, hp = 19 },
      { lv = 20, cnt = 20, spd = 20, len = 20, move = 20, hp = 20 },
      false,
      true
    )
    local rOut = s.bodyRadius + s.bladeLength
    local redROut = sRed.bodyRadius + sRed.bladeLength
    assert.is_near(25.2, 2 * rOut, 1e-9)
    assert.is_near(25.8, 2 * redROut, 1e-9)
    assert.are.equal(7, Config.GRID_SIZE)
    assert.are.equal(30.0, Config.GRID_CELL_SIZE)
    assert.is_true(2 * redROut < Config.GRID_CELL_SIZE)
  end)
end)

describe("blade100 geometry & protocol (R-010, R-011, R-012)", function()
  it("相位锚点在多次变转速时角度连续无跳变 (< 1e-6 rad)", function()
    local anchor = geometry.create_anchor(0.0, 0.0, math.rad(90))
    assert.is_near(math.rad(135), geometry.base_angle(anchor, 1.5), 1e-9)

    local before1 = geometry.base_angle(anchor, 1.5)
    geometry.set_omega_keep_phase(anchor, 1.5, math.rad(150))
    local after1 = geometry.base_angle(anchor, 1.5)
    assert.is_true(geometry.angle_diff(before1, after1) < 1e-6)
    assert.is_near((before1 + math.rad(150) * 1.7) % (2 * math.pi), geometry.base_angle(anchor, 3.2), 1e-9)

    local before2 = geometry.base_angle(anchor, 100.0)
    geometry.set_omega_keep_phase(anchor, 100.0, math.rad(270))
    local after2 = geometry.base_angle(anchor, 100.0)
    assert.is_true(geometry.angle_diff(before2, after2) < 1e-6)
  end)

  it("均匀槽位与 21 位掩码在碎刀时保留缺口不重排且无越界", function()
    assert.are.equal(3, geometry.full_mask(2))
    assert.are.equal(7, geometry.full_mask(3))
    assert.are.equal(255, geometry.full_mask(8))
    assert.are.equal(1023, geometry.full_mask(10))
    assert.are.equal(2047, geometry.full_mask(11))
    assert.are.equal(2097151, geometry.full_mask(21))
    assert.is_true(geometry.is_slot_alive(2097151, 20))
    assert.is_false(geometry.is_slot_alive(2097151 - 1048576, 20))

    local durs21 = {}
    for i = 1, 21 do durs21[i] = 200 end
    assert.are.equal(2097151, geometry.mask_from_durabilities(durs21, 21))

    local base = 0.5
    assert.is_near(0.5, geometry.slot_angle(base, 0, 3), 1e-9)
    assert.is_near(0.5 + 2 * math.pi / 3, geometry.slot_angle(base, 1, 3), 1e-9)
    assert.is_near(0.5 + 4 * math.pi / 3, geometry.slot_angle(base, 2, 3), 1e-9)

    local full21 = protocol.build_render_blades({
      B_State = "Alive",
      B_AnchorTime = 0.0,
      B_AnchorTheta = 0.0,
      B_Omega = math.rad(360),
      B_Count = 21,
      B_Len = 12.0,
      B_Level = 20,
      B_Mask = 2097151,
    }, 0.0, 0.0, 2.0, 0.0)
    assert.are.equal(21, #full21)
    assert.are.equal(0, full21[1].slot)
    assert.are.equal(20, full21[21].slot)
    assert.are.equal(4, full21[21].tier)
    assert.are.equal(1, protocol.blade_visual_spec(5).tier)
    assert.are.equal(2, protocol.blade_visual_spec(6).tier)
    assert.are.equal(3, protocol.blade_visual_spec(11).tier)
    assert.are.equal(4, protocol.blade_visual_spec(16).tier)

    local blades = protocol.build_render_blades({
      B_State = "Alive",
      B_AnchorTime = 0.0,
      B_AnchorTheta = 0.0,
      B_Omega = math.rad(90),
      B_Count = 3,
      B_Len = 3.0,
      B_Level = 1,
      B_Mask = 5,
    }, 0.0, 10.0, 2.0, -5.0)

    assert.are.equal(2, #blades)
    assert.are.equal(0, blades[1].slot)
    assert.are.equal(2, blades[2].slot)
    assert.is_near(10.0 + 2.1, blades[1].midX, 1e-6)
    assert.is_near(3.0, blades[1].midY, 1e-6)
    assert.is_near(-5.0, blades[1].midZ, 1e-6)
  end)

  it("刀段几何精确从 bodyRadius 到 bodyRadius + bladeLength", function()
    local seg = geometry.blade_segment(10.0, 2.0, -5.0, 0.0, 0.6, 3.0)
    assert.is_near(10.6, seg.inX, 1e-9)
    assert.is_near(-5.0, seg.inZ, 1e-9)
    assert.is_near(13.6, seg.outX, 1e-9)
    assert.is_near(-5.0, seg.outZ, 1e-9)
    assert.is_near(12.1, seg.midX, 1e-9)
    assert.is_near(-5.0, seg.midZ, 1e-9)
  end)

  it("Geometry.seg_seg_closest_2d 覆盖相交、端点最近、平行居中、共线重叠与退化点线段", function()
    local d2, ax, az, bx, bz = geometry.seg_seg_closest_2d(0, 0, 4, 0, 2, -2, 2, 2)
    assert.is_near(0.0, d2, 1e-9)
    assert.is_near(2.0, ax, 1e-9)
    assert.is_near(0.0, az, 1e-9)
    assert.is_near(2.0, bx, 1e-9)
    assert.is_near(0.0, bz, 1e-9)

    local d2Sep, sax, saz, sbx, sbz = geometry.seg_seg_closest_2d(0, 0, 3, 0, 4, 1, 6, 3)
    assert.is_near(2.0, d2Sep, 1e-9)
    assert.is_near(3.0, sax, 1e-9)
    assert.is_near(0.0, saz, 1e-9)
    assert.is_near(4.0, sbx, 1e-9)
    assert.is_near(1.0, sbz, 1e-9)

    local d2Par, pax, paz, pbx, pbz = geometry.seg_seg_closest_2d(0, 0, 4, 0, 2, 1, 6, 1)
    assert.is_near(1.0, d2Par, 1e-9)
    assert.is_near(3.0, pax, 1e-9)
    assert.is_near(0.0, paz, 1e-9)
    assert.is_near(3.0, pbx, 1e-9)
    assert.is_near(1.0, pbz, 1e-9)

    local d2Col, cax, caz, cbx, cbz = geometry.seg_seg_closest_2d(0, 0, 4, 0, 2, 0, 6, 0)
    assert.is_near(0.0, d2Col, 1e-9)
    assert.is_near(3.0, cax, 1e-9)
    assert.is_near(0.0, caz, 1e-9)
    assert.is_near(3.0, cbx, 1e-9)
    assert.is_near(0.0, cbz, 1e-9)

    local d2Deg, dax, daz, dbx, dbz = geometry.seg_seg_closest_2d(1, 1, 1, 1, 1, 3, 1, 3)
    assert.is_near(4.0, d2Deg, 1e-9)
    assert.is_near(1.0, dax, 1e-9)
    assert.is_near(1.0, daz, 1e-9)
    assert.is_near(1.0, dbx, 1e-9)
    assert.is_near(3.0, dbz, 1e-9)
  end)

  it("Protocol.resolve_fresnel_mode 按 shield > protected > stun > slow > speed_boost > red_name > leader > none 裁决，且保护/减速/加速菲涅尔具备独立配色", function()
    local Config = require("common.kernel.api").Config
    local VisualAssets = require("client.ui_kit.api").VisualAssets
    assert.are.equal(5.0, Config.SPAWN_PROTECTED_DURATION)
    assert.are.equal(0.2, Config.TELEPORT_PROTECTED_DURATION)
    assert.are.equal("B_ProtectedEnd", Config.ATTRS.PROTECTED_END)
    assert.are.equal("B_SpeedBoostEnd", Config.ATTRS.SPEED_BOOST_END)

    assert.are.equal("shield", protocol.resolve_fresnel_mode(true, true, true, true, true, true, true))
    assert.are.equal("protected", protocol.resolve_fresnel_mode(true, false, true, true, true, true, true))
    assert.are.equal("stun", protocol.resolve_fresnel_mode(true, false, true, true, true, false, true))
    assert.are.equal("stun", protocol.resolve_fresnel_mode(true, false, true, true, true))
    assert.are.equal("slow", protocol.resolve_fresnel_mode(true, false, false, true, true, false, true))
    assert.are.equal("speed_boost", protocol.resolve_fresnel_mode(true, false, false, false, true, false, true))
    assert.are.equal("red_name", protocol.resolve_fresnel_mode(true, false, false, false, true, false, false))
    assert.are.equal("leader", protocol.resolve_fresnel_mode(true, false, false, false, false, false, false))
    assert.are.equal("red_name", protocol.resolve_fresnel_mode(false, false, false, false, true))
    assert.are.equal("none", protocol.resolve_fresnel_mode(false, false, false, false, false, false, false))

    local shieldSpec = protocol.fresnel_spec("shield")
    local protectedSpec = protocol.fresnel_spec("protected")
    assert.are.equal("protected", protectedSpec.mode)
    assert.is_true(protectedSpec.intensity > 0)
    assert.is_true(protectedSpec.color.b >= 220 and protectedSpec.color.g >= 220)
    assert.are_not.same(shieldSpec.color, protectedSpec.color)

    local slowSpec = protocol.fresnel_spec("slow")
    assert.are.equal("slow", slowSpec.mode)
    assert.is_true(slowSpec.scale >= 0.72)
    assert.is_true(slowSpec.intensity >= 40)

    local boostSpec = protocol.fresnel_spec("speed_boost")
    assert.are.equal("speed_boost", boostSpec.mode)
    assert.are.equal(64, boostSpec.color.r)
    assert.are.equal(255, boostSpec.color.g)
    assert.are.equal(176, boostSpec.color.b)
    assert.are.equal(30, boostSpec.intensity)

    assert.is_not_nil(VisualAssets.BLADE_RENDER_MESH_ID)
    assert.is_not_nil(Config.ICE_RARE_EFFECT_ID)
  end)

  it("跨端协议 Seam：pack_player_attrs/is_speed_boost_active、normalize_pre_death_stats 排除加速干扰、6 主动道具 GM 校验与 FX/排行榜统一构造", function()
    local Config = require("common.kernel.api").Config
    local GmProtocol = require("common.protocol.api").GmProtocol
    local Stats = require("common.kernel.api").Stats

    local perm = { lv = 2, cnt = 1, spd = 0, len = 0, move = 1, hp = 0 }
    local run = { lv = 5, cnt = 3, spd = 4, len = 2, move = 3, hp = 4 }
    local computed = Stats.compute(perm, run, false, false, true)
    local pState = {
      userId = "u1",
      name = "Hero",
      state = "Alive",
      stats = computed,
      blades = { 80, 80, 80, 80, 80, 80 },
      anchor = geometry.create_anchor(10.0, 0.0, computed.bladeSpeedRad),
      health = 620,
      invulnerableEnd = 0.0,
      protectedEnd = 13.5,
      speedBoostEnd = 18.0,
      permStats = perm,
      runStats = run,
    }
    local attrs = protocol.pack_player_attrs(pState)
    assert.is_near(13.5, attrs[Config.ATTRS.PROTECTED_END], 1e-6)
    assert.is_near(18.0, attrs[Config.ATTRS.SPEED_BOOST_END], 1e-6)
    assert.is_true(protocol.is_protected_active(attrs, 10.0))
    assert.is_false(protocol.is_protected_active(attrs, 13.5))
    assert.is_true(protocol.is_speed_boost_active(attrs, 10.0))
    assert.is_false(protocol.is_speed_boost_active(attrs, 18.0))
    assert.is_false(protocol.is_invulnerable_active(attrs, 10.0))

    local hudPayload = protocol.build_hud_payload(pState, 10.0)
    assert.are.same(run, hudPayload.runStats)
    assert.are_not.equal(run, hudPayload.runStats)
    assert.is_near(3.5, hudPayload.protectedRemain, 1e-6)
    assert.is_true(hudPayload.isProtected)
    assert.is_near(8.0, hudPayload.speedBoostRemain, 1e-6)
    assert.is_true(hudPayload.isSpeedBoosted)
    assert.is_near(0.0, hudPayload.invulnerableRemain, 1e-6)
    assert.is_false(hudPayload.isInvulnerable)

    local expiredHud = protocol.build_hud_payload(pState, 18.5)
    assert.is_near(0.0, expiredHud.protectedRemain, 1e-6)
    assert.is_false(expiredHud.isProtected)
    assert.is_near(0.0, expiredHud.speedBoostRemain, 1e-6)
    assert.is_false(expiredHud.isSpeedBoosted)

    -- 加速期间阵亡快照不得把 2x 移速反推出错误 moveSteps，且生命采用 500 + hpSteps*100
    local preDeath = protocol.normalize_pre_death_stats({
      walkSpeed = computed.walkSpeed,
      maxHealth = computed.maxHealth,
      isSpeedBoosted = true,
    }, perm, run)
    assert.are.equal(4, preDeath.moveSteps)
    assert.is_near(6.0 * 1.4, preDeath.walkSpeed, 1e-9)
    assert.are.equal(900, preDeath.maxHealth)
    assert.are.equal(4, preDeath.hpSteps)

    local okSpeedBoost = GmProtocol.validate_command({ action = "give_held_item", itemId = Config.HELD_ITEM.SPEED_BOOST })
    local okInvShield = GmProtocol.validate_command({ action = "give_held_item", itemId = Config.HELD_ITEM.INVULNERABLE_SHIELD })
    assert.is_true(okSpeedBoost)
    assert.is_true(okInvShield)
    for _, k in ipairs(Stats.PERM_KEYS) do
      assert.are.equal(19, GmProtocol.MAX_TOTAL_STEPS[k])
    end

    local ev = protocol.build_fx_event(protocol.FX_EVENT_TYPE.LEADER_BOUNTY, {
      killerId = "u1",
      dropType = 1,
    })
    assert.are.equal("leader_bounty", ev.type)
    assert.are.equal("upgrade", ev.rewardKind)
    assert.are.equal("blade_level", ev.rewardId)
    local env = protocol.build_fx_envelope({ ev, { type = "bogus_event" } })
    local parsed = protocol.parse_fx_envelope(env)
    assert.are.equal(1, #parsed)
    assert.are.equal("leader_bounty", parsed[1].type)
    assert.is_nil(protocol.parse_fx_envelope({ ev }))

    local boardPayload = protocol.build_room_leaderboards_payload({
      serverTime = 12.0,
      leaderUserId = "u1",
      leader = { userId = "u1", name = "King", killCount = 5 },
      killBoard = { { rank = 1, userId = "u1", name = "King", score = 5, isLeader = true } },
    })
    assert.are.equal(boardPayload, protocol.parse_room_leaderboards_payload(boardPayload))
    assert.is_nil(protocol.parse_room_leaderboards_payload({ kind = "room_leaderboards", killBoard = {} }))

    local ack = GmProtocol.build_ack(true, "ai_set_target", nil, { target = 60 })
    assert.is_true(GmProtocol.is_ack(ack))
    assert.are.equal(60, ack.target)
    local errAck = GmProtocol.build_ack(false, "dummy_action", "no_dummy")
    assert.is_true(GmProtocol.is_ack(errAck))
    assert.are.equal(GmProtocol.ACK_REASON_LABELS.no_dummy, GmProtocol.format_ack_error(errAck.reason))
    assert.is_false(GmProtocol.is_ack({ kind = "gm_ack" }))
  end)
end)
