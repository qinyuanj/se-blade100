local Config = require("common.kernel.api").Config
local ProtocolApi = require("common.protocol.api")
local Protocol = ProtocolApi.Protocol
local PresentationRules = ProtocolApi.PresentationRules
local WorldFxApi = require("client.world_fx.api")
local BladeRenderer = WorldFxApi.BladeRenderer
local FxPlayer = WorldFxApi.FxPlayer
local UiHudView = require("client.hud.api").UiHudView
local MemoryWorldFxAdapter = require("tests.support.memory_world_fx_adapter")
local RelayoutEnv = require("tests.support.relayout_test_env")

local function make_alive_snapshot(uid, x, z, overrides)
  local attrs = {
    B_State = Config.PLAYER_STATE.ALIVE,
    B_Count = 2,
    B_Mask = 3,
    B_Length = 4.0,
    B_AnchorTime = 0.0,
    B_AnchorTheta = 0.0,
    B_Omega = 1.5,
    B_Level = 1,
    B_BodyRadius = Config.BODY_RADIUS,
    B_InvulnerableEnd = 0.0,
    B_ProtectedEnd = 0.0,
    B_StunEnd = 0.0,
    B_SlowEnd = 0.0,
    B_SpeedBoostEnd = 0.0,
    B_IsLeader = false,
    B_IsRedName = false,
    B_KillStreak = 0,
    B_HeldItem = "",
  }
  if overrides then
    for k, v in pairs(overrides) do
      attrs[k] = v
    end
  end
  return {
    userId = uid,
    x = x or 0.0,
    y = 2.0,
    z = z or 0.0,
    attrs = attrs,
  }
end

describe("PresentationRules 单一事实源（全通道、菲涅尔级联层、阻断与冲突矩阵、乱序与出入视野）", function()
  it("声明全部 8 个表现通道、生命周期与 Spoke followed_fx 归属，并取消 compose_fresnel_mode", function()
    assert.is_nil(Protocol.compose_fresnel_mode)

    local expectedChannels = {
      fresnel = { composition = "exclusive", cueLifecycle = "hybrid" },
      blade_visual = { composition = "exclusive", cueLifecycle = "while_active" },
      followed_particles = { composition = "overlay", cueLifecycle = "hybrid", spokeDock = "followed_fx" },
      burst_particles = { composition = "overlay", cueLifecycle = "executed", spokeDock = "world_fx" },
      overhead_badges = { composition = "overlay", cueLifecycle = "hybrid" },
      hud_capsules = { composition = "composite", cueLifecycle = "while_active" },
      audio = { composition = "overlay", cueLifecycle = "executed" },
      trauma_hitstop = { composition = "composite", cueLifecycle = "executed" },
    }
    for name, exp in pairs(expectedChannels) do
      local ch = PresentationRules.CHANNELS[name]
      assert.is_table(ch, "missing channel: " .. name)
      assert.are.equal(exp.composition, ch.composition, "composition mismatch: " .. name)
      assert.are.equal(exp.cueLifecycle, ch.cueLifecycle, "cueLifecycle mismatch: " .. name)
      if exp.spokeDock ~= nil then
        assert.are.equal(exp.spokeDock, ch.spokeDock, "spokeDock mismatch: " .. name)
      end
    end

    for fxTag, rule in pairs(PresentationRules.FOLLOWED_FX_RULES) do
      assert.are.equal("followed_fx", rule.spokeDock, "followed fx must use followed_fx dock: " .. fxTag)
    end
    assert.are.equal("speed_boost", PresentationRules.FOLLOWED_FX_RULES.speed_boost_trail.requiresFlag)
  end)

  it("菲涅尔显式 7 级级联层：dead > invulnerable > protected > hit_flash > stun > slow > speed_boost > red_name > leader > none", function()
    local layers = PresentationRules.FRESNEL_CASCADE_LAYERS
    assert.are.equal(7, #layers)
    assert.are.equal("life_gate", layers[1].layer)
    assert.are.equal("immunity", layers[2].layer)
    assert.are.equal("impact_flash", layers[3].layer)
    assert.are.equal("crowd_control", layers[4].layer)
    assert.are.equal("mobility_buff", layers[5].layer)
    assert.are.equal("identity", layers[6].layer)
    assert.are.equal("base", layers[7].layer)

    -- Layer 1: dead 压制所有状态与受击闪白
    assert.are.equal("none", Protocol.resolve_fresnel_mode(true, true, true, true, true, true, true, true, true))
    -- Layer 2: invulnerable / protected 严格高于 Layer 3 hit_flash
    assert.are.equal("shield", Protocol.resolve_fresnel_mode(true, true, true, true, true, true, true, true, false))
    assert.are.equal("protected", Protocol.resolve_fresnel_mode(true, false, true, true, true, true, true, true, false))
    -- Layer 3: hit_flash 覆写 stun / slow / speed_boost / red_name / leader
    assert.are.equal("hit_flash", Protocol.resolve_fresnel_mode(true, false, true, true, true, false, true, true, false))
    assert.are.equal("hit_flash", Protocol.resolve_fresnel_mode(true, false, false, true, true, false, true, true, false))
    assert.are.equal("hit_flash", Protocol.resolve_fresnel_mode(true, false, false, false, true, false, true, true, false))
    assert.are.equal("hit_flash", Protocol.resolve_fresnel_mode(true, false, false, false, true, false, false, true, false))
    assert.are.equal("hit_flash", Protocol.resolve_fresnel_mode(true, false, false, false, false, false, false, true, false))
    -- Layer 4-7: 无闪白时按级联裁决
    assert.are.equal("stun", Protocol.resolve_fresnel_mode(true, false, true, true, true, false, true, false, false))
    assert.are.equal("slow", Protocol.resolve_fresnel_mode(true, false, false, true, true, false, true, false, false))
    assert.are.equal("speed_boost", Protocol.resolve_fresnel_mode(true, false, false, false, true, false, true, false, false))
    assert.are.equal("red_name", Protocol.resolve_fresnel_mode(true, false, false, false, true, false, false, false, false))
    assert.are.equal("leader", Protocol.resolve_fresnel_mode(true, false, false, false, false, false, false, false, false))
    assert.are.equal("none", Protocol.resolve_fresnel_mode(false, false, false, false, false, false, false, false, false))

    assert.is_true(PresentationRules.does_cue_override("hit_flash", "stun"))
    assert.is_true(PresentationRules.does_cue_override("hit_flash", "slow"))
    assert.is_false(PresentationRules.does_cue_override("hit_flash", "invulnerable"))
    assert.is_false(PresentationRules.does_cue_override("hit_flash", "protected"))
  end)

  it("状态冲突矩阵明确区分 purge / suppress / coexist，且 HUD 胶囊按单一事实源派生", function()
    assert.are.equal("purge", PresentationRules.get_conflict_policy("dead", "invulnerable"))
    assert.are.equal("purge", PresentationRules.get_conflict_policy("dead", "speed_boost"))
    assert.are.equal("suppress", PresentationRules.get_conflict_policy("dead", "red_name"))
    assert.are.equal("purge", PresentationRules.get_conflict_policy("invulnerable", "protected"))
    assert.are.equal("purge", PresentationRules.get_conflict_policy("invulnerable", "stun"))
    assert.are.equal("purge", PresentationRules.get_conflict_policy("invulnerable", "slow"))
    assert.are.equal("purge", PresentationRules.get_conflict_policy("invulnerable", "hit_flash"))
    assert.are.equal("coexist", PresentationRules.get_conflict_policy("invulnerable", "speed_boost"))
    assert.are.equal("suppress", PresentationRules.get_conflict_policy("protected", "stun"))
    assert.are.equal("suppress", PresentationRules.get_conflict_policy("protected", "slow"))
    assert.are.equal("suppress", PresentationRules.get_conflict_policy("protected", "hit_flash"))
    assert.are.equal("coexist", PresentationRules.get_conflict_policy("protected", "speed_boost"))

    local capDead = PresentationRules.derive_hud_capsules({
      state = Config.PLAYER_STATE.DEAD,
      invulnerableRemain = 5.0,
      protectedRemain = 2.0,
      stunRemain = 1.0,
      slowRemain = 3.0,
      speedBoostRemain = 4.0,
    })
    assert.is_true(capDead.isDead)
    assert.is_false(capDead.shieldBarVisible)
    assert.is_nil(capDead.primarySlot)
    assert.is_false(capDead.stunVisible)
    assert.is_false(capDead.slowVisible)
    assert.is_false(capDead.speedBoostVisible)

    local capMutex = PresentationRules.derive_hud_capsules({
      state = Config.PLAYER_STATE.ALIVE,
      invulnerableRemain = 6.0,
      protectedRemain = 2.0,
      stunRemain = 0.0,
      slowRemain = 0.0,
      speedBoostRemain = 4.0,
    })
    assert.are.equal("shield", capMutex.primarySlot)
    assert.is_true(capMutex.shieldBarVisible)
    assert.is_true(capMutex.speedBoostVisible)
  end)

  it("invulnerable / protected / dead 生效时全通道压制受击闪白、受击粒子、受击音效、trauma、hitstop 与受控反馈", function()
    local immuneCases = {
      { label = "invulnerable", attrs = { B_InvulnerableEnd = 20.0 }, hud = { invulnerableRemain = 10.0 }, expectedMode = "shield" },
      { label = "protected", attrs = { B_ProtectedEnd = 20.0 }, hud = { protectedRemain = 5.0 }, expectedMode = "protected" },
      { label = "dead", attrs = { B_State = Config.PLAYER_STATE.DEAD }, hud = { state = Config.PLAYER_STATE.DEAD }, expectedMode = "none" },
    }

    for _, tc in ipairs(immuneCases) do
      local snapSelf = make_alive_snapshot("p1", 0.0, 0.0, tc.attrs)
      local snapEnemy = make_alive_snapshot("e1", 3.0, 0.0, {})
      local adapter = MemoryWorldFxAdapter.new({
        start_time = 10.0,
        local_user_id = "p1",
        local_position = { x = 0.0, y = 2.0, z = 0.0 },
        snapshots = { snapSelf, snapEnemy },
      })
      local renderer = BladeRenderer.new(adapter)
      local fxPlayer = FxPlayer.new(adapter)

      renderer:on_frame()
      local callsBefore = #adapter:get_fresnel_calls()
      assert.are.equal(tc.expectedMode, adapter:get_fresnel_calls()[1].mode, tc.label)

      local heavyHitEv = {
        type = "player_hit",
        attackerId = "e1",
        victimId = "p1",
        damage = 80,
        maxHealth = 100,
        x = 0.0, y = 2.0, z = 0.0,
        hitDirX = -1.0, hitDirZ = 0.0,
      }
      renderer:on_combat_fx(heavyHitEv, 10.0)
      fxPlayer:handle_event(heavyHitEv)
      renderer:on_frame()

      assert.are.equal(callsBefore, #adapter:get_fresnel_calls(), tc.label .. " 不得触发 hit_flash")
      assert.are.equal(0.0, renderer.hitstopEnd, tc.label .. " 不得触发 hitstop")
      assert.are.equal(0, #adapter:get_created_effects(), tc.label .. " 不得生成受击粒子")
      assert.are.equal(0, #adapter:get_local_sounds(), tc.label .. " 不得播放 2D 受击音效")
      assert.are.equal(0, #adapter:get_created_sounds_3d(), tc.label .. " 不得播放 3D 受击音效")
      assert.are.equal(0, #adapter:get_camera_shakes(), tc.label .. " 不得触发震屏")
      assert.are.equal(0.0, fxPlayer.trauma, tc.label .. " 不得叠加 trauma")

      local ctrlEv = {
        type = "control_applied",
        controlKind = "stun",
        casterId = "e1",
        targetId = "p1",
        x = 0.0, y = 2.0, z = 0.0,
        duration = 2.0,
      }
      fxPlayer:handle_event(ctrlEv)
      assert.are.equal(0, #adapter:get_created_effects(), tc.label .. " 不得生成受控跟随粒子")
      assert.are.equal(0, #adapter:get_local_sounds(), tc.label .. " 不得播放受控音效")

      -- HUD 2D 受击红晕、FCT 与受控横幅同样被压制
      local uiEnv = RelayoutEnv.make_relayout_env({ sw = 1920, sh = 1080 })
      local hudView = UiHudView.new()
      hudView:Init({ world = uiEnv.env.game:GetService("World"), rootNode = uiEnv.rootNode, env = uiEnv.env, sw = 1920, sh = 1080 })
      hudView:SetLocalUserId("p1")
      local hudStats = {
        state = tc.hud.state or Config.PLAYER_STATE.ALIVE,
        health = 100,
        maxHealth = 100,
        bladeLevel = 1,
        bladeMaxDur = 10,
        bladeCount = 2,
        aliveBladeCount = 2,
        invulnerableRemain = tc.hud.invulnerableRemain or 0.0,
        protectedRemain = tc.hud.protectedRemain or 0.0,
      }
      hudView:UpdateHud(hudStats, 3, 10.0)
      hudView:PushFxEvent(heavyHitEv, "p1", 10.0)
      hudView:PushFxEvent(ctrlEv, "p1", 10.0)
      assert.is_false(uiEnv.byName.img_hitVignetteRight.Visible, tc.label .. " 不得触发红晕")
      assert.is_false(uiEnv.byName.label_fct_1.Visible, tc.label .. " 不得弹出受击 FCT")
      assert.is_false(uiEnv.byName.panel_fxBanner.Visible, tc.label .. " 不得弹出受控横幅")

      hudView:Destroy()
      fxPlayer:destroy()
      adapter.destroy()
    end
  end)

  it("本地玩家攻击无敌/保护目标时同样压制攻击者侧受击反馈与 hitstop", function()
    local snapSelf = make_alive_snapshot("p1", 0.0, 0.0, {})
    local snapEnemy = make_alive_snapshot("e1", 3.0, 0.0, { B_InvulnerableEnd = 20.0 })
    local adapter = MemoryWorldFxAdapter.new({
      start_time = 10.0,
      local_user_id = "p1",
      local_position = { x = 0.0, y = 2.0, z = 0.0 },
      snapshots = { snapSelf, snapEnemy },
    })
    local renderer = BladeRenderer.new(adapter)
    local fxPlayer = FxPlayer.new(adapter)
    local ev = { type = "player_hit", attackerId = "p1", victimId = "e1", damage = 90, maxHealth = 100, x = 3.0, y = 2.0, z = 0.0 }

    renderer:on_combat_fx(ev, 10.0)
    fxPlayer:handle_event(ev)
    assert.are.equal(0.0, renderer.hitstopEnd)
    assert.are.equal(0, #adapter:get_created_effects())
    assert.are.equal(0, #adapter:get_local_sounds())
    assert.are.equal(0.0, fxPlayer.trauma)

    fxPlayer:destroy()
    adapter.destroy()
  end)

  it("事件先于属性快照到达（乱序窗口 A）：开盾事件立刻净化受控特效与白闪，后到快照保持级联一致", function()
    local snap = make_alive_snapshot("p1", 0.0, 0.0, { B_SpeedBoostEnd = 25.0 })
    local adapter = MemoryWorldFxAdapter.new({
      start_time = 10.0,
      local_user_id = "p1",
      local_position = { x = 0.0, y = 2.0, z = 0.0 },
      snapshots = { snap },
    })
    local renderer = BladeRenderer.new(adapter)
    local fxPlayer = FxPlayer.new(adapter)

    renderer:on_frame()
    fxPlayer:handle_event({ type = "control_applied", controlKind = "slow", casterId = "e1", targetId = "p1", x = 0, y = 2, z = 0, duration = 6.0 })
    renderer:on_combat_fx({ type = "player_hit", attackerId = "e1", victimId = "p1", damage = 10, maxHealth = 100 }, 10.0)
    local slowUnit = adapter:get_created_effects()[1]
    assert.is_false(slowUnit.destroyed)
    assert.is_not_nil(renderer.hitFlashes["p1"])

    -- 开盾事件先于 B_InvulnerableEnd 快照到达：立即净化 slow 跟随特效与受击闪白
    local shieldEv = { type = "held_item_used", casterId = "p1", itemId = Config.HELD_ITEM.INVULNERABLE_SHIELD, x = 0, y = 2, z = 0 }
    renderer:on_combat_fx(shieldEv, 10.02)
    fxPlayer:handle_event(shieldEv)
    assert.is_true(slowUnit.destroyed)
    assert.is_nil(renderer.hitFlashes["p1"])

    -- 随后 B_InvulnerableEnd 快照到达：菲涅尔直切 shield，加速拖尾与无敌盾共存
    snap.attrs.B_InvulnerableEnd = 20.0
    adapter:set_time(10.04)
    renderer:on_frame()
    fxPlayer:step(10.04)
    local calls = adapter:get_fresnel_calls()
    assert.are.equal("shield", calls[#calls].mode)
    assert.are.equal(1, #adapter:get_speed_trail_units())
    assert.is_false(adapter:get_speed_trail_units()[1].destroyed)

    fxPlayer:destroy()
    adapter.destroy()
  end)

  it("远端玩家出入 60m 视野时清理菲涅尔/闪白/跟随特效，重入视野后按当前属性快照完整重同步", function()
    local snapRemote = make_alive_snapshot("r1", 20.0, 0.0, {
      B_SpeedBoostEnd = 30.0,
      B_SlowEnd = 25.0,
    })
    local adapter = MemoryWorldFxAdapter.new({
      start_time = 10.0,
      local_user_id = "p1",
      local_position = { x = 0.0, y = 2.0, z = 0.0 },
      snapshots = { snapRemote },
    })
    local renderer = BladeRenderer.new(adapter)
    local fxPlayer = FxPlayer.new(adapter)

    renderer:on_frame()
    fxPlayer:handle_event({ type = "control_applied", controlKind = "slow", casterId = "p1", targetId = "r1", x = 20, y = 2, z = 0, duration = 6.0 })
    renderer:on_combat_fx({ type = "player_hit", attackerId = "p1", victimId = "r1", damage = 15, maxHealth = 100 }, 10.0)
    renderer:on_frame()
    assert.are.equal("hit_flash", adapter:get_fresnel_calls()[#adapter:get_fresnel_calls()].mode)
    local trail1 = adapter:get_speed_trail_units()[1]
    local slow1 = adapter:get_created_effects()[1]
    assert.is_false(trail1.destroyed)
    assert.is_false(slow1.destroyed)

    -- 移出 60m 视野：菲涅尔熄灭为 none、闪白清空、跟随特效销毁
    snapRemote.x = 85.0
    adapter:set_time(10.05)
    renderer:on_frame()
    fxPlayer:step(10.05)
    assert.are.equal("none", adapter:get_fresnel_calls()[#adapter:get_fresnel_calls()].mode)
    assert.is_nil(renderer.hitFlashes["r1"])
    assert.is_true(trail1.destroyed)
    assert.is_true(slow1.destroyed)

    -- 重入 60m 视野：按快照重同步 slow 菲涅尔并重建持续加速拖尾（不会残留旧闪白）
    snapRemote.x = 25.0
    adapter:set_time(10.07)
    renderer:on_frame()
    fxPlayer:step(10.07)
    assert.are.equal("slow", adapter:get_fresnel_calls()[#adapter:get_fresnel_calls()].mode)
    assert.are.equal(2, #adapter:get_speed_trail_units())
    assert.is_false(adapter:get_speed_trail_units()[2].destroyed)

    -- 阵亡时立即清零全部持续表现
    snapRemote.attrs.B_State = Config.PLAYER_STATE.DEAD
    adapter:set_time(10.10)
    renderer:on_frame()
    fxPlayer:step(10.10)
    assert.are.equal("none", adapter:get_fresnel_calls()[#adapter:get_fresnel_calls()].mode)
    assert.is_true(adapter:get_speed_trail_units()[2].destroyed)

    fxPlayer:destroy()
    adapter.destroy()
  end)

  it("player_kill 事件先于 B_State=Dead 快照到达时立即净化受害者跟随特效、受击白闪与头顶击杀播报", function()
    local snapVictim = make_alive_snapshot("v1", 5.0, 0.0, { B_SpeedBoostEnd = 30.0 })
    local snapKiller = make_alive_snapshot("k1", 0.0, 0.0, {})
    local adapter = MemoryWorldFxAdapter.new({
      start_time = 10.0,
      local_user_id = "k1",
      local_position = { x = 0.0, y = 2.0, z = 0.0 },
      snapshots = { snapKiller, snapVictim },
    })
    local renderer = BladeRenderer.new(adapter)
    local fxPlayer = FxPlayer.new(adapter)

    renderer:on_frame()
    fxPlayer:handle_event({ type = "control_applied", controlKind = "slow", casterId = "k1", targetId = "v1", x = 5, y = 2, z = 0, duration = 6.0 })
    renderer:on_combat_fx({ type = "player_hit", attackerId = "k1", victimId = "v1", damage = 20, maxHealth = 100 }, 10.0)
    renderer:on_combat_fx({ type = "player_kill", killerId = "v1", victimId = "x1", multiKillCount = 2 }, 10.0)
    local slowUnit = adapter:get_created_effects()[1]
    assert.is_false(slowUnit.destroyed)
    assert.is_not_nil(renderer.hitFlashes["v1"])
    assert.is_not_nil(renderer.killCallouts["v1"])

    -- 击杀事件先于 v1 的 B_State=Dead 快照到达
    local killEv = { type = "player_kill", killerId = "k1", victimId = "v1", x = 5, y = 2, z = 0 }
    renderer:on_combat_fx(killEv, 10.02)
    fxPlayer:handle_event(killEv)
    assert.is_true(slowUnit.destroyed)
    assert.is_nil(renderer.hitFlashes["v1"])
    assert.is_nil(renderer.killCallouts["v1"])

    -- 随后 B_State=Dead 快照到达，持续加速拖尾卸载且后续受击/受控均被阻断
    snapVictim.attrs.B_State = Config.PLAYER_STATE.DEAD
    adapter:set_time(10.05)
    renderer:on_frame()
    fxPlayer:step(10.05)
    assert.is_true(adapter:get_speed_trail_units()[1].destroyed)
    local fxCountBefore = #adapter:get_created_effects()
    fxPlayer:handle_event({ type = "player_hit", attackerId = "k1", victimId = "v1", damage = 20, maxHealth = 100, x = 5, y = 2, z = 0 })
    assert.are.equal(fxCountBefore, #adapter:get_created_effects())

    fxPlayer:destroy()
    adapter.destroy()
  end)
end)
