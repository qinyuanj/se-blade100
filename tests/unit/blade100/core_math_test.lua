local stats = require("common.kernel.api").Stats
local geometry = require("common.kernel.api").Geometry
local protocol = require("common.protocol.api").Protocol

describe("blade100 stats (R-001)", function()
  it("无加成时产出规格规定的初始属性", function()
    local s = stats.compute(nil, nil, false)
    assert.are.equal(1, s.bladeLevel)
    assert.are.equal(10, s.bladeMaxDur)
    assert.are.equal(2, s.bladeCount)
    assert.are.equal(60, s.bladeSpeedDeg)
    assert.are.equal(2.0, s.bladeLength)
    assert.are.equal(6.0, s.walkSpeed)
    assert.are.equal(100, s.maxHealth)
    assert.are.equal(0.6, s.bodyRadius)
  end)

  it("单刀耐久按每级线性 +10 成长并在 Lv11 封顶 110", function()
    for lv = 1, 11 do
      assert.are.equal(10 + 10 * (lv - 1), stats.blade_max_dur(lv))
    end
    assert.are.equal(10, stats.blade_max_dur(1))
    assert.are.equal(20, stats.blade_max_dur(2))
    assert.are.equal(50, stats.blade_max_dur(5))
    assert.are.equal(110, stats.blade_max_dur(11))
    assert.are.equal(110, stats.blade_max_dur(15))
  end)

  it("所有成长属性均遵守统一 v1.1 硬上限与 2*rOut < GRID_CELL_SIZE 网格边界", function()
    local Config = require("common.kernel.api").Config
    local s = stats.compute(
      { lv = 2, cnt = 2, spd = 2, len = 2, move = 2, hp = 2 },
      { lv = 20, cnt = 20, spd = 20, len = 20, move = 20, hp = 20 },
      false
    )
    assert.are.equal(11, s.bladeLevel)
    assert.are.equal(110, s.bladeMaxDur)
    assert.are.equal(11, s.bladeCount)
    assert.are.equal(330, s.bladeSpeedDeg)
    assert.are.equal(11.0, s.bladeLength)
    assert.is_near(16.8, s.walkSpeed, 1e-9)
    assert.are.equal(1000, s.maxHealth)

    local prevHp = 0
    for step = 0, Config.MAX_HP_STEPS do
      local st = stats.compute(nil, { hp = step }, false)
      assert.is_true(st.maxHealth > prevHp)
      prevHp = st.maxHealth
    end
    assert.are.equal(900, stats.compute(nil, { hp = 8 }, false).maxHealth)
    assert.are.equal(1000, stats.compute(nil, { hp = 9 }, false).maxHealth)
    assert.are.equal(1000, stats.compute(nil, { hp = 12 }, false).maxHealth)

    local sRed = stats.compute(
      { lv = 2, cnt = 2, spd = 2, len = 2, move = 2, hp = 2 },
      { lv = 20, cnt = 20, spd = 20, len = 20, move = 20, hp = 20 },
      false,
      true
    )
    local rOut = s.bodyRadius + s.bladeLength
    local redROut = sRed.bodyRadius + sRed.bladeLength
    assert.is_near(23.2, 2 * rOut, 1e-9)
    assert.is_near(23.8, 2 * redROut, 1e-9)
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

  it("均匀槽位与 11 位掩码在碎刀时保留缺口不重排且无越界", function()
    assert.are.equal(3, geometry.full_mask(2))
    assert.are.equal(7, geometry.full_mask(3))
    assert.are.equal(255, geometry.full_mask(8))
    assert.are.equal(1023, geometry.full_mask(10))
    assert.are.equal(2047, geometry.full_mask(11))
    assert.is_true(geometry.is_slot_alive(2047, 10))
    assert.is_false(geometry.is_slot_alive(2047 - 1024, 10))
    assert.are.equal(2047, geometry.mask_from_durabilities({ 110, 110, 110, 110, 110, 110, 110, 110, 110, 110, 110 }, 11))

    local base = 0.5
    assert.is_near(0.5, geometry.slot_angle(base, 0, 3), 1e-9)
    assert.is_near(0.5 + 2 * math.pi / 3, geometry.slot_angle(base, 1, 3), 1e-9)
    assert.is_near(0.5 + 4 * math.pi / 3, geometry.slot_angle(base, 2, 3), 1e-9)

    local full11 = protocol.build_render_blades({
      B_State = "Alive",
      B_AnchorTime = 0.0,
      B_AnchorTheta = 0.0,
      B_Omega = math.rad(330),
      B_Count = 11,
      B_Len = 11.0,
      B_Level = 11,
      B_Mask = 2047,
    }, 0.0, 0.0, 2.0, 0.0)
    assert.are.equal(11, #full11)
    assert.are.equal(0, full11[1].slot)
    assert.are.equal(10, full11[11].slot)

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

  it("Protocol.resolve_fresnel_mode 按 shield > protected > stun > slow > red_name > leader > none 裁决，且保护与减速菲涅尔具备独立配色", function()
    local Config = require("common.kernel.api").Config
    local VisualAssets = require("client.ui_kit.api").VisualAssets
    assert.are.equal(5.0, Config.SPAWN_PROTECTED_DURATION)
    assert.are.equal(0.2, Config.TELEPORT_PROTECTED_DURATION)
    assert.are.equal("B_ProtectedEnd", Config.ATTRS.PROTECTED_END)

    assert.are.equal("shield", protocol.resolve_fresnel_mode(true, true, true, true, true, true))
    assert.are.equal("protected", protocol.resolve_fresnel_mode(true, false, true, true, true, true))
    assert.are.equal("stun", protocol.resolve_fresnel_mode(true, false, true, true, true, false))
    assert.are.equal("stun", protocol.resolve_fresnel_mode(true, false, true, true, true))
    assert.are.equal("slow", protocol.resolve_fresnel_mode(true, false, false, true, true, false))
    assert.are.equal("red_name", protocol.resolve_fresnel_mode(true, false, false, false, true, false))
    assert.are.equal("leader", protocol.resolve_fresnel_mode(true, false, false, false, false, false))
    assert.are.equal("red_name", protocol.resolve_fresnel_mode(false, false, false, false, true))
    assert.are.equal("none", protocol.resolve_fresnel_mode(false, false, false, false, false, false))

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

    assert.is_not_nil(VisualAssets.BLADE_RENDER_MESH_ID)
    assert.is_not_nil(Config.ICE_RARE_EFFECT_ID)
  end)

  it("跨端协议 Seam：pack_player_attrs/is_protected_active 与 build_hud_payload 独立承载保护计时，FX/排行榜/gm_ack 统一构造与校验", function()
    local Config = require("common.kernel.api").Config
    local GmProtocol = require("common.protocol.api").GmProtocol
    local Stats = require("common.kernel.api").Stats

    local perm = { lv = 2, cnt = 1, spd = 0, len = 0, move = 1, hp = 0 }
    local run = { lv = 5, cnt = 3, spd = 4, len = 2, move = 3, hp = 4 }
    local computed = Stats.compute(perm, run, false)
    local pState = {
      userId = "u1",
      name = "Hero",
      state = "Alive",
      stats = computed,
      blades = { 80, 80, 80, 80, 80, 80, 80 },
      anchor = geometry.create_anchor(10.0, 0.0, computed.bladeSpeedRad),
      health = 220,
      invulnerableEnd = 0.0,
      protectedEnd = 13.5,
      permStats = perm,
      runStats = run,
    }
    local attrs = protocol.pack_player_attrs(pState)
    assert.is_near(13.5, attrs[Config.ATTRS.PROTECTED_END], 1e-6)
    assert.is_true(protocol.is_protected_active(attrs, 10.0))
    assert.is_false(protocol.is_protected_active(attrs, 13.5))
    assert.is_false(protocol.is_invulnerable_active(attrs, 10.0))

    local hudPayload = protocol.build_hud_payload(pState, 10.0)
    assert.are.same(run, hudPayload.runStats)
    assert.are_not.equal(run, hudPayload.runStats)
    assert.is_near(3.5, hudPayload.protectedRemain, 1e-6)
    assert.is_true(hudPayload.isProtected)
    assert.is_near(0.0, hudPayload.invulnerableRemain, 1e-6)
    assert.is_false(hudPayload.isInvulnerable)

    local expiredHud = protocol.build_hud_payload(pState, 14.0)
    assert.is_near(0.0, expiredHud.protectedRemain, 1e-6)
    assert.is_false(expiredHud.isProtected)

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
