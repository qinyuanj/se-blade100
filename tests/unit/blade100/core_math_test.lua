local stats = require("common.blade100.stats")
local geometry = require("common.blade100.geometry")
local protocol = require("common.blade100.protocol")

describe("blade100 stats (R-001)", function()
  it("无加成时产出规格规定的初始属性", function()
    local s = stats.compute(nil, nil, false)
    assert.are.equal(1, s.bladeLevel)
    assert.are.equal(10, s.bladeMaxDur)
    assert.are.equal(3, s.bladeCount)
    assert.are.equal(90, s.bladeSpeedDeg)
    assert.are.equal(3.0, s.bladeLength)
    assert.are.equal(6.0, s.walkSpeed)
    assert.are.equal(100, s.maxHealth)
    assert.are.equal(0.6, s.bodyRadius)
  end)

  it("单刀耐久按 1.4 缓指数成长并在 Lv10 封顶 207", function()
    assert.are.equal(10, stats.blade_max_dur(1))
    assert.are.equal(14, stats.blade_max_dur(2))
    assert.are.equal(20, stats.blade_max_dur(3))
    assert.are.equal(38, stats.blade_max_dur(5))
    assert.are.equal(105, stats.blade_max_dur(8))
    assert.are.equal(207, stats.blade_max_dur(10))
    assert.are.equal(207, stats.blade_max_dur(15))
  end)

  it("所有成长属性均遵守规格硬上限", function()
    local s = stats.compute(
      { lv = 2, cnt = 2, spd = 2, len = 2, move = 2, hp = 2 },
      { lv = 20, cnt = 20, spd = 20, len = 20, move = 20, hp = 20 },
      false
    )
    assert.are.equal(10, s.bladeLevel)
    assert.are.equal(207, s.bladeMaxDur)
    assert.are.equal(8, s.bladeCount)
    assert.are.equal(270, s.bladeSpeedDeg)
    assert.are.equal(7.0, s.bladeLength)
    assert.is_near(13.2, s.walkSpeed, 1e-9)
    assert.are.equal(400, s.maxHealth)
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

  it("均匀槽位与 8 位掩码在碎刀时保留缺口不重排", function()
    assert.are.equal(7, geometry.full_mask(3))
    assert.are.equal(255, geometry.full_mask(8))

    local base = 0.5
    assert.is_near(0.5, geometry.slot_angle(base, 0, 3), 1e-9)
    assert.is_near(0.5 + 2 * math.pi / 3, geometry.slot_angle(base, 1, 3), 1e-9)
    assert.is_near(0.5 + 4 * math.pi / 3, geometry.slot_angle(base, 2, 3), 1e-9)

    -- 仅槽位 0 与 2 存活 (mask = 1 + 4 = 5)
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

  it("Protocol.resolve_fresnel_mode 按 shield > stun > slow > leader > none 裁决，且减速菲涅尔具备高辨识度", function()
    local Config = require("common.blade100.config")
    assert.are.equal("shield", protocol.resolve_fresnel_mode(true, true, true, true))
    assert.are.equal("stun", protocol.resolve_fresnel_mode(true, false, true, true))
    assert.are.equal("slow", protocol.resolve_fresnel_mode(true, false, false, true))
    assert.are.equal("leader", protocol.resolve_fresnel_mode(true, false, false, false))
    assert.are.equal("none", protocol.resolve_fresnel_mode(false, false, false, false))

    local slowSpec = protocol.fresnel_spec("slow")
    assert.are.equal("slow", slowSpec.mode)
    assert.is_true(slowSpec.scale >= 0.72)
    assert.is_true(slowSpec.intensity >= 40)

    assert.is_not_nil(Config.BLADE_RENDER_MESH_ID)
    assert.is_not_nil(Config.ICE_RARE_EFFECT_ID)
  end)
end)
