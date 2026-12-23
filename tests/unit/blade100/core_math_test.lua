local stats = require("common.kernel.api").Stats
local geometry = require("common.kernel.api").Geometry
local protocol = require("common.protocol.api").Protocol
local PresentationRules = require("common.protocol.api").PresentationRules
local BladeRenderer = require("client.world_fx.api").BladeRenderer
local MemoryWorldFxAdapter = require("tests.support.memory_world_fx_adapter")

describe("blade100 stats (R-001)", function()
  it("无加成时产出 Lv.0 六项初始基础属性", function()
    local Config = require("common.kernel.api").Config
    local s = stats.compute(nil, nil, false)
    assert.are.equal(0, s.bladeLevel)
    assert.are.equal(10, s.bladeMaxDur)
    assert.are.equal(2, s.bladeCount)
    assert.are.equal(60, s.bladeSpeedDeg)
    assert.are.equal(2.0, s.bladeLength)
    assert.are.equal(6.0, s.walkSpeed)
    assert.are.equal(500, s.maxHealth)
    assert.are.equal(0.6, s.bodyRadius)

    assert.are.equal(20, Config.MAX_PERM_STEPS)
    assert.are.equal(2.0, Config.REFORGE_DURATION)
    assert.is_nil(Config.STEP_MAX_HEALTH_PCT)
    assert.is_nil(Config.MAX_HEALTH_BONUS)
    assert.is_nil(Config.UPGRADE_TYPE.SHIELD)
    assert.is_nil(Config.UPGRADE_TYPE.HEAL_ALL)
  end)

  it("单刀耐久初始 10 并按每步 +10 成长至 Lv.20 的 210", function()
    for lv = 0, 20 do
      assert.are.equal(10 + 10 * lv, stats.blade_max_dur(lv))
    end
    assert.are.equal(10, stats.blade_max_dur(0))
    assert.are.equal(20, stats.blade_max_dur(1))
    assert.are.equal(110, stats.blade_max_dur(10))
    assert.are.equal(210, stats.blade_max_dur(20))
    assert.are.equal(210, stats.blade_max_dur(25))
  end)

  it("六项属性均遵守 20 步 Lv.20 硬上限、固定加法生命与 2*rOut < GRID_CELL_SIZE 网格边界", function()
    local Config = require("common.kernel.api").Config
    local s = stats.compute(
      { lv = 20, cnt = 20, spd = 20, len = 20, move = 20, hp = 20 },
      { lv = 20, cnt = 20, spd = 20, len = 20, move = 20, hp = 20 },
      false
    )
    assert.are.equal(20, s.bladeLevel)
    assert.are.equal(210, s.bladeMaxDur)
    assert.are.equal(22, s.bladeCount)
    assert.are.equal(360, s.bladeSpeedDeg)
    assert.are.equal(12.0, s.bladeLength)
    assert.is_near(18.0, s.walkSpeed, 1e-9)
    assert.are.equal(2500, s.maxHealth)

    local prevHp = 0
    for step = 0, Config.MAX_HP_STEPS do
      local st = stats.compute(nil, { hp = step }, false)
      assert.are.equal(500 + step * 100, st.maxHealth)
      assert.is_true(st.maxHealth > prevHp)
      prevHp = st.maxHealth
    end
    assert.are.equal(2300, stats.compute(nil, { hp = 18 }, false).maxHealth)
    assert.are.equal(2400, stats.compute(nil, { hp = 19 }, false).maxHealth)
    assert.are.equal(2500, stats.compute(nil, { hp = 20 }, false).maxHealth)
    assert.are.equal(2500, stats.compute(nil, { hp = 25 }, false).maxHealth)

    assert.is_near(12.0, stats.compute_walk_speed(nil, nil, false, true), 1e-9)
    assert.is_near(6.0, stats.compute_walk_speed(nil, nil, true, true), 1e-9)
    assert.is_near(24.0, stats.compute_walk_speed(nil, { move = 10 }, false, true), 1e-9)
    assert.is_near(24.0, stats.compute_walk_speed(nil, { move = 19 }, false, true), 1e-9)
    assert.is_near(18.0, stats.compute_walk_speed(nil, { move = 20 }, true, true), 1e-9)

    local sRed = stats.compute(
      { lv = 20, cnt = 20, spd = 20, len = 20, move = 20, hp = 20 },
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
    local Config = require("common.kernel.api").Config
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

    local function render_blade_units(snapshots, now)
      local adapter = MemoryWorldFxAdapter.new({
        start_time = now or 0.0,
        snapshots = snapshots,
      })
      local renderer = BladeRenderer.new(adapter)
      renderer:on_frame()
      local byUser = {}
      for _, unit in ipairs(adapter:get_visible_blades()) do
        local list = byUser[unit.userId]
        if not list then
          list = {}
          byUser[unit.userId] = list
        end
        list[#list + 1] = {
          slot = unit.slot,
          rootX = unit.rootX,
          rootY = unit.rootY,
          rootZ = unit.rootZ,
          midX = unit.midX,
          midY = unit.midY,
          midZ = unit.midZ,
          outX = unit.outX,
          outZ = unit.outZ,
          theta = unit.theta,
          length = unit.length,
          thicknessScale = unit.thicknessScale,
          r = unit.color.r,
          g = unit.color.g,
          b = unit.color.b,
        }
      end
      adapter.destroy()
      for _, list in pairs(byUser) do
        table.sort(list, function(a, b) return a.slot < b.slot end)
      end
      return byUser
    end

    local function blade_snapshot(uid, x, z, overrides)
      local attrs = {
        B_State = Config.PLAYER_STATE.ALIVE,
        B_AnchorTime = 0.0,
        B_AnchorTheta = 0.0,
        B_Omega = 0.0,
        B_Count = 1,
        B_Len = Config.BASE_BLADE_LENGTH,
        B_Level = 1,
        B_Mask = 1,
      }
      if overrides then
        for k, v in pairs(overrides) do
          attrs[k] = v
        end
      end
      return { userId = uid, x = x, y = Config.SPAWN_DEFAULT_Y, z = z, attrs = attrs }
    end

    local BODY_RADIUS = Config.BODY_RADIUS
    local EXPECTED_BLADE_Y = Config.SPAWN_DEFAULT_Y + Config.BLADE_HEIGHT_OFFSET
    local FULL21_COUNT = 21
    local FULL21_MASK = (1 << FULL21_COUNT) - 1
    local FULL21_LENGTH = 12.0
    local FULL21_ANCHOR_TIME = 1.0
    local FULL21_RENDER_NOW = 1.25
    local FULL21_EXPECTED_BASE_THETA = math.pi * 0.5
    local FULL21_TIP_RADIUS = BODY_RADIUS + FULL21_LENGTH

    local full21 = render_blade_units({
      blade_snapshot("full21", 0.0, 0.0, {
        B_AnchorTime = FULL21_ANCHOR_TIME,
        B_AnchorTheta = 0.0,
        B_Omega = math.rad(360),
        B_Count = FULL21_COUNT,
        B_Len = FULL21_LENGTH,
        B_Level = 20,
        B_Mask = FULL21_MASK,
      }),
    }, FULL21_RENDER_NOW).full21
    assert.are.equal(FULL21_COUNT, #full21)
    assert.are.equal(0, full21[1].slot)
    assert.are.equal(FULL21_COUNT - 1, full21[FULL21_COUNT].slot)
    for i = 1, FULL21_COUNT do
      local unit = full21[i]
      local theta = (FULL21_EXPECTED_BASE_THETA + 2 * math.pi * (i - 1) / FULL21_COUNT) % (2 * math.pi)
      assert.are.equal(i - 1, unit.slot)
      assert.is_near(theta, unit.theta, 1e-6)
      assert.is_near(math.cos(theta) * BODY_RADIUS, unit.rootX, 1e-6)
      assert.is_near(math.sin(theta) * BODY_RADIUS, unit.rootZ, 1e-6)
      assert.is_near(math.cos(theta) * FULL21_TIP_RADIUS, unit.outX, 1e-6)
      assert.is_near(math.sin(theta) * FULL21_TIP_RADIUS, unit.outZ, 1e-6)
      assert.is_near(EXPECTED_BLADE_Y, unit.rootY, 1e-6)
      assert.is_near(EXPECTED_BLADE_Y, unit.midY, 1e-6)
      assert.are.equal(FULL21_LENGTH, unit.length)
      assert.are.equal(255, unit.r)
      assert.are.equal(80, unit.g)
      assert.are.equal(80, unit.b)
      assert.are.equal(1.50, unit.thicknessScale)
    end

    local tierUnits = render_blade_units({
      blade_snapshot("lv5", 0.0, 0.0, { B_Level = 5 }),
      blade_snapshot("lv6", 0.0, 0.0, { B_Level = 6 }),
      blade_snapshot("lv11", 0.0, 0.0, { B_Level = 11 }),
      blade_snapshot("lv16", 0.0, 0.0, { B_Level = 16 }),
    }, 0.0)
    local expectedTiers = {
      lv5 = { 220, 235, 255, 1.00 },
      lv6 = { 70, 180, 255, 1.15 },
      lv11 = { 190, 90, 255, 1.30 },
      lv16 = { 255, 80, 80, 1.50 },
    }
    for uid, exp in pairs(expectedTiers) do
      local unit = tierUnits[uid][1]
      assert.are.equal(exp[1], unit.r)
      assert.are.equal(exp[2], unit.g)
      assert.are.equal(exp[3], unit.b)
      assert.are.equal(exp[4], unit.thicknessScale)
    end

    local BROKEN_POS_X = 10.0
    local BROKEN_POS_Z = -5.0
    local BROKEN_COUNT = 3
    local BROKEN_LENGTH = 3.0
    local BROKEN_MASK_SLOTS_0_AND_2 = 5
    local BROKEN_ANCHOR_TIME = 1.0
    local BROKEN_RENDER_NOW = 2.0
    local BROKEN_MID_RADIUS = BODY_RADIUS + BROKEN_LENGTH * 0.5
    local BROKEN_TIP_RADIUS = BODY_RADIUS + BROKEN_LENGTH

    local blades = render_blade_units({
      blade_snapshot("broken", BROKEN_POS_X, BROKEN_POS_Z, {
        B_AnchorTime = BROKEN_ANCHOR_TIME,
        B_AnchorTheta = 0.0,
        B_Omega = math.rad(90),
        B_Count = BROKEN_COUNT,
        B_Len = BROKEN_LENGTH,
        B_Level = 1,
        B_Mask = BROKEN_MASK_SLOTS_0_AND_2,
      }),
    }, BROKEN_RENDER_NOW).broken

    assert.are.equal(2, #blades)
    assert.are.equal(0, blades[1].slot)
    assert.are.equal(2, blades[2].slot)
    assert.is_near(math.pi * 0.5, blades[1].theta, 1e-6)
    assert.is_near(BROKEN_POS_X, blades[1].rootX, 1e-6)
    assert.is_near(BROKEN_POS_Z + BODY_RADIUS, blades[1].rootZ, 1e-6)
    assert.is_near(BROKEN_POS_X, blades[1].midX, 1e-6)
    assert.is_near(EXPECTED_BLADE_Y, blades[1].midY, 1e-6)
    assert.is_near(BROKEN_POS_Z + BROKEN_MID_RADIUS, blades[1].midZ, 1e-6)
    assert.is_near(BROKEN_POS_X, blades[1].outX, 1e-6)
    assert.is_near(BROKEN_POS_Z + BROKEN_TIP_RADIUS, blades[1].outZ, 1e-6)

    local expectedTheta2 = (math.pi * 0.5 + 4 * math.pi / BROKEN_COUNT) % (2 * math.pi)
    local dirX2 = math.cos(expectedTheta2)
    local dirZ2 = math.sin(expectedTheta2)
    assert.is_near(expectedTheta2, blades[2].theta, 1e-6)
    assert.is_near(BROKEN_POS_X + dirX2 * BODY_RADIUS, blades[2].rootX, 1e-6)
    assert.is_near(BROKEN_POS_Z + dirZ2 * BODY_RADIUS, blades[2].rootZ, 1e-6)
    assert.is_near(BROKEN_POS_X + dirX2 * BROKEN_MID_RADIUS, blades[2].midX, 1e-6)
    assert.is_near(BROKEN_POS_Z + dirZ2 * BROKEN_MID_RADIUS, blades[2].midZ, 1e-6)
    assert.is_near(BROKEN_POS_X + dirX2 * BROKEN_TIP_RADIUS, blades[2].outX, 1e-6)
    assert.is_near(BROKEN_POS_Z + dirZ2 * BROKEN_TIP_RADIUS, blades[2].outZ, 1e-6)
    assert.is_true(blades[2].outX ~= blades[2].rootX or blades[2].outZ ~= blades[2].rootZ)
  end)

  it("Geometry.blade_ring_pose 按相位锚点计算初始方向与步进旋转并覆盖任意数量回退", function()
    local now = 3.0
    local anchorTime = 1.0
    local anchorTheta = 0.5
    local omega = math.rad(90)
    local baseTheta = (anchorTheta + omega * (now - anchorTime)) % (2 * math.pi)
    local dirX, dirZ, stepCos, stepSin = geometry.blade_ring_pose(anchorTheta, anchorTime, omega, now, 21)
    assert.is_near(math.cos(baseTheta), dirX, 1e-9)
    assert.is_near(math.sin(baseTheta), dirZ, 1e-9)
    assert.is_near(math.cos(2 * math.pi / 21), stepCos, 1e-9)
    assert.is_near(math.sin(2 * math.pi / 21), stepSin, 1e-9)

    local fx, fz, fallbackCos, fallbackSin = geometry.blade_ring_pose(0.0, 0.0, 0.0, 0.0, 30)
    assert.is_near(1.0, fx, 1e-9)
    assert.is_near(0.0, fz, 1e-9)
    assert.is_near(math.cos(2 * math.pi / 30), fallbackCos, 1e-9)
    assert.is_near(math.sin(2 * math.pi / 30), fallbackSin, 1e-9)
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

  it("保护/减速/加速菲涅尔规格具备独立配色且对应属性契约键与时长完整", function()
    local Config = require("common.kernel.api").Config
    local VisualAssets = require("client.ui_kit.api").VisualAssets
    assert.are.equal(5.0, Config.SPAWN_PROTECTED_DURATION)
    assert.are.equal(0.2, Config.TELEPORT_PROTECTED_DURATION)
    assert.are.equal("B_ProtectedEnd", Config.ATTRS.PROTECTED_END)
    assert.are.equal("B_SpeedBoostEnd", Config.ATTRS.SPEED_BOOST_END)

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

  it("跨端协议 Seam：pack_player_attrs/extract_state_flags、normalize_pre_death_stats 排除加速干扰、6 种道具 GM 校验与 FX/排行榜统一构造", function()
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
    local flagsAt10 = PresentationRules.extract_state_flags(attrs, 10.0)
    assert.is_true(flagsAt10.protected)
    assert.is_true(flagsAt10.speed_boost)
    assert.is_false(flagsAt10.invulnerable)
    local flagsAt135 = PresentationRules.extract_state_flags(attrs, 13.5)
    assert.is_false(flagsAt135.protected)
    local flagsAt18 = PresentationRules.extract_state_flags(attrs, 18.0)
    assert.is_false(flagsAt18.speed_boost)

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
      assert.are.equal(20, GmProtocol.MAX_TOTAL_STEPS[k])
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
