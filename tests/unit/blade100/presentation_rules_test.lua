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

    local function resolve_fresnel(state)
      return PresentationRules.resolve_fresnel_from_booleans(
        state.leader,
        state.invulnerable,
        state.stun,
        state.slow,
        state.red_name,
        state.protected,
        state.speed_boost,
        state.hit_flash,
        state.dead
      )
    end

    local matrix = {
      { expected = "none", state = { leader = true, invulnerable = true, stun = true, slow = true, red_name = true, protected = true, speed_boost = true, hit_flash = true, dead = true } },
      { expected = "shield", state = { leader = true, invulnerable = true, stun = true, slow = true, red_name = true, protected = true, speed_boost = true, hit_flash = true } },
      { expected = "protected", state = { leader = true, stun = true, slow = true, red_name = true, protected = true, speed_boost = true, hit_flash = true } },
      { expected = "hit_flash", state = { leader = true, stun = true, slow = true, red_name = true, speed_boost = true, hit_flash = true } },
      { expected = "hit_flash", state = { leader = true, slow = true, red_name = true, speed_boost = true, hit_flash = true } },
      { expected = "hit_flash", state = { leader = true, red_name = true, speed_boost = true, hit_flash = true } },
      { expected = "hit_flash", state = { leader = true, red_name = true, hit_flash = true } },
      { expected = "hit_flash", state = { hit_flash = true } },
      { expected = "stun", state = { leader = true, stun = true, slow = true, red_name = true, speed_boost = true } },
      { expected = "stun", state = { leader = true, stun = true, slow = true, red_name = true } },
      { expected = "slow", state = { leader = true, slow = true, red_name = true, speed_boost = true } },
      { expected = "speed_boost", state = { leader = true, red_name = true, speed_boost = true } },
      { expected = "red_name", state = { leader = true, red_name = true } },
      { expected = "red_name", state = { red_name = true } },
      { expected = "leader", state = { leader = true } },
      { expected = "none", state = {} },
    }
    for _, tc in ipairs(matrix) do
      assert.are.equal(tc.expected, resolve_fresnel(tc.state))
    end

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

  it("开盾事件先于属性快照时建立暂态门控：迟到受击/受控不建粒子音效、不过 hitstop、不触发 hit_flash，快照前直切 shield", function()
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

    local shieldEv = {
      type = "held_item_used",
      casterId = "p1",
      itemId = Config.HELD_ITEM.INVULNERABLE_SHIELD,
      x = 0, y = 2, z = 0,
    }
    adapter:set_time(10.02)
    renderer:on_combat_fx(shieldEv, 10.02)
    fxPlayer:handle_event(shieldEv)
    local effectsAfterShield = #adapter:get_created_effects()
    local soundsAfterShield = #adapter:get_local_sounds()

    -- 属性快照仍未带 B_InvulnerableEnd：门控让下一帧的菲涅尔直切 shield
    adapter:set_time(10.03)
    renderer:on_frame()
    local calls = adapter:get_fresnel_calls()
    assert.are.equal("shield", calls[#calls].mode)

    local lateHit = {
      type = "player_hit", attackerId = "e1", victimId = "p1",
      damage = 80, maxHealth = 100, x = 0, y = 2, z = 0,
    }
    renderer:on_combat_fx(lateHit, 10.03)
    fxPlayer:handle_event(lateHit)
    assert.are.equal(0.0, renderer.hitstopEnd)
    assert.is_nil(renderer.hitFlashes["p1"])
    assert.are.equal(effectsAfterShield, #adapter:get_created_effects())
    assert.are.equal(soundsAfterShield, #adapter:get_local_sounds())
    assert.are.equal(0.0, fxPlayer.trauma)

    local lateCtrl = {
      type = "control_applied", controlKind = "slow", casterId = "e1", targetId = "p1",
      x = 0, y = 2, z = 0, duration = 6.0,
    }
    fxPlayer:handle_event(lateCtrl)
    assert.are.equal(effectsAfterShield, #adapter:get_created_effects())

    -- 快照正式到达后状态与门控一致
    snap.attrs.B_InvulnerableEnd = 20.0
    adapter:set_time(10.05)
    renderer:on_frame()
    calls = adapter:get_fresnel_calls()
    assert.are.equal("shield", calls[#calls].mode)

    -- 门控到期且快照已否定无敌后，受击反馈恢复，证明不是永久阻断
    snap.attrs.B_InvulnerableEnd = 0.0
    adapter:set_time(11.5)
    renderer:on_frame()
    renderer:on_combat_fx(lateHit, 11.5)
    assert.is_not_nil(renderer.hitFlashes["p1"])

    fxPlayer:destroy()
    adapter.destroy()
  end)

  it("player_kill 事件先于 DEAD 快照时以 dead 门控立即卸载 renderer-owned speed_boost_trail 并阻断迟到受击", function()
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
    assert.are.equal(1, #adapter:get_speed_trail_units())
    local trail = adapter:get_speed_trail_units()[1]
    assert.is_false(trail.destroyed)

    local killEv = { type = "player_kill", killerId = "k1", victimId = "v1", x = 5, y = 2, z = 0 }
    adapter:set_time(10.02)
    renderer:on_combat_fx(killEv, 10.02)
    assert.is_true(trail.destroyed, "player_kill 事件当帧即卸载 renderer-owned 加速拖尾")
    fxPlayer:handle_event(killEv)
    local hitstopAfterKill = renderer.hitstopEnd
    local effectsAfterKill = #adapter:get_created_effects()
    adapter:set_time(10.03)
    renderer:on_frame()
    assert.is_true(trail.destroyed)

    local lateHit = {
      type = "player_hit", attackerId = "k1", victimId = "v1",
      damage = 80, maxHealth = 100, x = 5, y = 2, z = 0,
    }
    adapter:set_time(10.3)
    renderer:on_combat_fx(lateHit, 10.3)
    fxPlayer:handle_event(lateHit)
    assert.is_nil(renderer.hitFlashes["v1"])
    assert.are.equal(hitstopAfterKill, renderer.hitstopEnd)
    assert.are.equal(effectsAfterKill, #adapter:get_created_effects())

    fxPlayer:destroy()
    adapter.destroy()
  end)

  it("protected 只压制已有 slow/stun 跟随粒子与 HUD 胶囊，状态不净化且保护到期后恢复显示", function()
    local snap = make_alive_snapshot("p1", 0.0, 0.0, { B_SlowEnd = 25.0, B_StunEnd = 20.0 })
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
    fxPlayer:handle_event({ type = "control_applied", controlKind = "stun", casterId = "e1", targetId = "p1", x = 0, y = 2, z = 0, duration = 2.0 })
    local effects = adapter:get_created_effects()
    assert.are.equal(2, #effects)
    local slowUnit = effects[1]
    local stunUnit = effects[2]
    assert.is_true(slowUnit.visible)
    assert.is_true(stunUnit.visible)

    snap.attrs.B_ProtectedEnd = 22.0
    adapter:set_time(10.2)
    renderer:on_frame()
    fxPlayer:step(10.2)
    assert.is_false(slowUnit.destroyed)
    assert.is_false(stunUnit.destroyed)
    assert.is_false(slowUnit.visible)
    assert.is_false(stunUnit.visible)
    assert.are.equal(25.0, snap.attrs.B_SlowEnd)
    assert.are.equal(20.0, snap.attrs.B_StunEnd)

    local caps = PresentationRules.derive_hud_capsules({
      state = Config.PLAYER_STATE.ALIVE,
      invulnerableRemain = 0.0,
      protectedRemain = 5.0,
      stunRemain = 2.0,
      slowRemain = 3.0,
      speedBoostRemain = 4.0,
    })
    assert.is_false(caps.stunVisible)
    assert.is_false(caps.slowVisible)
    assert.are.equal(2.0, caps.stunRemain)
    assert.are.equal(3.0, caps.slowRemain)
    assert.is_true(caps.speedBoostVisible)

    snap.attrs.B_ProtectedEnd = 10.3
    adapter:set_time(10.4)
    renderer:on_frame()
    fxPlayer:step(10.4)
    assert.is_false(slowUnit.destroyed)
    assert.is_false(stunUnit.destroyed)
    assert.is_true(slowUnit.visible)
    assert.is_true(stunUnit.visible)

    fxPlayer:destroy()
    adapter.destroy()
  end)

  it("无敌施法者的 Flashbang 施法事件使用独立施法标签：自身施法粒子不被净化且音效正常播放，目标控制仍走 stun_control", function()
    assert.are.equal("stun_control_cast", PresentationRules.resolve_followed_fx_tag("held_item_used", Config.HELD_ITEM.FLASHBANG))
    assert.are.equal("stun_control", PresentationRules.resolve_followed_fx_tag("control_applied", "stun"))
    assert.are.equal("slow_control_cast", PresentationRules.resolve_followed_fx_tag("held_item_used", Config.HELD_ITEM.SNOWBALL))

    local snapCaster = make_alive_snapshot("p1", 0.0, 0.0, { B_InvulnerableEnd = 20.0 })
    local snapTarget = make_alive_snapshot("p2", 3.0, 0.0, {})
    local adapter = MemoryWorldFxAdapter.new({
      start_time = 10.0,
      local_user_id = "p1",
      local_position = { x = 0.0, y = 2.0, z = 0.0 },
      snapshots = { snapCaster, snapTarget },
    })
    local fxPlayer = FxPlayer.new(adapter)
    local castEv = { type = "held_item_used", casterId = "p1", itemId = Config.HELD_ITEM.FLASHBANG, x = 0, y = 2, z = 0 }
    fxPlayer:handle_event(castEv)
    local castEffects = adapter:get_created_effects()
    assert.are.equal(1, #castEffects)
    assert.is_false(castEffects[1].destroyed)
    assert.is_true(#adapter:get_created_sounds_3d() >= 1)
    fxPlayer:step(10.05)
    assert.is_false(castEffects[1].destroyed)

    fxPlayer:handle_event({
      type = "control_applied", controlKind = "stun", casterId = "p1", targetId = "p2",
      x = 3, y = 2, z = 0, duration = 2.0,
    })
    assert.are.equal(2, #adapter:get_created_effects())

    fxPlayer:destroy()
    adapter.destroy()
  end)

  it("公开规则嵌套表深度只读，rawset 公开代理不污染私有规则树且无未消费重复字段", function()
    assert.is_nil(PresentationRules.CUE_RULES.player_kill.purgesTarget)
    assert.is_nil(PresentationRules.CUE_RULES.hit_flash.overrides)
    assert.has_error(function() PresentationRules.CUE_RULES.player_hit.blockedBy[1] = "dead" end)
    assert.has_error(function() PresentationRules.CUE_RULES.hit_flash.channels[1] = "nope" end)
    assert.has_error(function() PresentationRules.FRESNEL_CASCADE_LAYERS[1].entries[1].flag = "nope" end)
    local blockedBy = PresentationRules.CUE_RULES.player_hit.blockedBy
    local layer1 = PresentationRules.FRESNEL_CASCADE_LAYERS[1]
    local _, iteratorState = pairs(blockedBy)
    if type(iteratorState) == "table" then
      pcall(function() iteratorState[1] = "unknown" end)
    end
    rawset(blockedBy, 1, "tampered")
    rawset(layer1, "entries", {})
    local okCheck, errCheck = pcall(function()
      assert.is_true(PresentationRules.is_cue_blocked("player_hit", { dead = true }))
      assert.are.equal("none", PresentationRules.resolve_fresnel_mode({ alive = true, dead = true, invulnerable = true }, true))
    end)
    rawset(blockedBy, 1, nil)
    rawset(layer1, "entries", nil)
    assert.is_true(okCheck, errCheck)
    local visited = 0
    for _ in pairs(blockedBy) do
      visited = visited + 1
    end
    assert.are.equal(3, visited)
    assert.are.equal("dead", PresentationRules.CUE_RULES.player_hit.blockedBy[1])
  end)

  it("to_nonneg_finite 拒绝 math.huge：HUD 胶囊与 HUD 状态标志不把无限剩余视作生效", function()
    local caps = PresentationRules.derive_hud_capsules({
      state = Config.PLAYER_STATE.ALIVE,
      invulnerableRemain = math.huge,
      protectedRemain = 0.0,
      stunRemain = 0.0,
      slowRemain = 0.0,
      speedBoostRemain = 0.0,
    })
    assert.are.equal(0.0, caps.invulnerableRemain)
    assert.is_false(caps.shieldBarVisible)
    local flags = PresentationRules.extract_state_flags_from_hud({
      state = Config.PLAYER_STATE.ALIVE,
      invulnerableRemain = math.huge,
      protectedRemain = 0.0,
      stunRemain = 0.0,
      slowRemain = 0.0,
      speedBoostRemain = 0.0,
    })
    assert.is_false(flags.invulnerable)
  end)

  it("UiHudView 独立门控以服务端采样为准，不把较晚的接收时刻当作起点", function()
    local uiEnv = RelayoutEnv.make_relayout_env({ sw = 1920, sh = 1080 })
    local hudView = UiHudView.new()
    hudView:Init({ world = uiEnv.env.game:GetService("World"), rootNode = uiEnv.rootNode, env = uiEnv.env, sw = 1920, sh = 1080 })
    hudView:SetLocalUserId("p1")
    local hudStats = {
      state = Config.PLAYER_STATE.ALIVE,
      health = 100, maxHealth = 100,
      bladeLevel = 1, bladeMaxDur = 10, bladeCount = 2, aliveBladeCount = 2,
      invulnerableRemain = 0.0,
      protectedRemain = 1.0,
      serverTime = 10.0,
    }
    local hitEv = { type = "player_hit", attackerId = "e2", victimId = "p1", damage = 20, maxHealth = 100 }
    hudView:UpdateHud(hudStats, 3, 10.0)
    hudView:PushFxEvent(hitEv, "p1", 10.0)
    assert.is_false(uiEnv.byName.img_hitVignetteRight.Visible)

    hudView:UpdateHud(hudStats, 3, 10.8)
    hudView:PushFxEvent(hitEv, "p1", 11.1)
    assert.is_true(uiEnv.byName.img_hitVignetteRight.Visible)

    hudView:Destroy()
  end)

  it("player_kill 门控在 DEAD 快照确认并复活返回战场后立即释放，不在 1s TTL 内把复活态误遮蔽为阵亡", function()
    local snapVictim = make_alive_snapshot("v1", 5.0, 0.0, {})
    local snapKiller = make_alive_snapshot("k1", 0.0, 0.0, {})
    local adapter = MemoryWorldFxAdapter.new({
      start_time = 10.0,
      local_user_id = "k1",
      local_position = { x = 0.0, y = 2.0, z = 0.0 },
      snapshots = { snapKiller, snapVictim },
    })
    local renderer = BladeRenderer.new(adapter)
    renderer:on_frame()

    renderer:on_combat_fx({ type = "player_kill", killerId = "k1", victimId = "v1", x = 5, y = 2, z = 0 }, 10.02)
    -- 快照同步为 DEAD 确认阵亡
    snapVictim.attrs.B_State = Config.PLAYER_STATE.DEAD
    adapter:set_time(10.05)
    renderer:on_frame()
    -- 0.4s 后复活并进入出生保护（仍在 1.0s TTL 内）
    snapVictim.attrs.B_State = Config.PLAYER_STATE.ALIVE
    snapVictim.attrs.B_ProtectedEnd = 15.0
    adapter:set_time(10.45)
    renderer:on_frame()
    local calls = adapter:get_fresnel_calls()
    assert.are.equal("protected", calls[#calls].mode)

    adapter.destroy()
  end)

  it("FxPlayer 复用先前处于 suppressed 状态的特效槽位时，新建受保护目标的控制粒子仍会正确隐藏", function()
    local snap = make_alive_snapshot("p1", 0.0, 0.0, { B_ProtectedEnd = 20.0 })
    local adapter = MemoryWorldFxAdapter.new({
      start_time = 10.0,
      local_user_id = "p1",
      local_position = { x = 0.0, y = 2.0, z = 0.0 },
      snapshots = { snap },
    })
    local fxPlayer = FxPlayer.new(adapter)
    local pool = {}
    local s1 = fxPlayer:acquire_effect_slot(pool, 1, "fx_a", 5.0, 10.0, 1, 0, 2, 0, { targetUserId = "p1", fxTag = "slow_control" })
    assert.is_not_nil(s1)
    assert.is_false(s1.unit.visible)

    local s2 = fxPlayer:acquire_effect_slot(pool, 1, "fx_b", 5.0, 10.1, 2, 0, 2, 0, { targetUserId = "p1", fxTag = "stun_control" })
    assert.is_not_nil(s2)
    assert.are.equal(s1, s2)
    assert.is_false(s2.unit.visible, "复用 suppressed 槽位的新特效单位必须同步设为隐藏")

    fxPlayer:destroy()
    adapter.destroy()
  end)

  it("独立 BladeRenderer 与 FxPlayer 拒绝过期权威无敌盾净化及旧生命受击/受控", function()
    local snap = make_alive_snapshot("p1", 0.0, 0.0, { B_LifeId = 2, B_StunEnd = 108.0 })
    local adapter = MemoryWorldFxAdapter.new({
      start_time = 105.0,
      local_user_id = "p1",
      local_position = { x = 0.0, y = 2.0, z = 0.0 },
      snapshots = { snap },
    })
    local renderer = BladeRenderer.new(adapter)
    local fxPlayer = FxPlayer.new(adapter)

    local staleHit = { type = "player_hit", victimId = "p1", attackerId = "p2", lifeId = 1, serverTime = 105.0, damage = 80, maxHealth = 100, x = 0, y = 2, z = 0 }
    local staleCtrl = { type = "control_applied", targetId = "p1", casterId = "p2", controlKind = "stun", lifeId = 1, serverTime = 105.0, x = 0, y = 2, z = 0 }
    renderer:on_combat_fx(staleHit, 105.0)
    fxPlayer:handle_event(staleHit, 105.0)
    fxPlayer:handle_event(staleCtrl, 105.0)
    assert.is_nil(renderer.hitFlashes.p1)
    local effects = adapter:get_created_effects()
    assert.are.equal(0, #effects)

    local curCtrl = { type = "control_applied", targetId = "p1", casterId = "p2", controlKind = "stun", lifeId = 2, serverTime = 105.0, x = 0, y = 2, z = 0 }
    local curHit = { type = "player_hit", victimId = "p1", attackerId = "p2", lifeId = 2, serverTime = 105.0, damage = 30, maxHealth = 100, x = 0, y = 2, z = 0 }
    fxPlayer:handle_event(curCtrl, 105.0)
    renderer:on_combat_fx(curHit, 105.0)
    assert.are.equal(1, #effects)
    assert.is_not_nil(renderer.hitFlashes.p1)

    local expiredShield = { type = "held_item_used", casterId = "p1", itemId = Config.HELD_ITEM.INVULNERABLE_SHIELD, lifeId = 2, serverTime = 100.0, invulnerableEnd = 103.0 }
    renderer:on_combat_fx(expiredShield, 105.1)
    fxPlayer:handle_event(expiredShield, 105.1)
    assert.is_false(effects[1].destroyed)
    assert.is_not_nil(renderer.hitFlashes.p1)

    local activeShield = { type = "held_item_used", casterId = "p1", itemId = Config.HELD_ITEM.INVULNERABLE_SHIELD, lifeId = 2, serverTime = 105.2, invulnerableEnd = 108.2 }
    renderer:on_combat_fx(activeShield, 105.2)
    fxPlayer:handle_event(activeShield, 105.2)
    assert.is_true(effects[1].destroyed)
    assert.is_nil(renderer.hitFlashes.p1)

    local deadFlags = PresentationRules.extract_state_flags({ B_State = Config.PLAYER_STATE.DEAD, B_LifeId = 2 }, 105.3)
    assert.is_true(deadFlags.dead)
    assert.are.equal(2, deadFlags.lifeId)
    local nilHudFlags = PresentationRules.extract_state_flags_from_hud(nil, deadFlags)
    assert.is_nil(nilHudFlags.lifeId)

    -- 同生命权威 player_kill 延迟超过 1s 仍绑定到该生命，旧属性 ALIVE 不得抹掉阵亡，直到更高 lifeId 清除
    local delayGate = PresentationRules.new_event_gate()
    local staleAliveAttrs = { B_State = Config.PLAYER_STATE.ALIVE, B_LifeId = 2 }
    assert.is_true(delayGate.record({ type = "player_kill", victimId = "p9", killerId = "p2", lifeId = 2, serverTime = 90.0 }, 105.0, staleAliveAttrs))
    -- 不再需要显式 prune：读取路径按 now 惰性判断 pending 到期
    local deadByLife = delayGate.resolve_state_flags("p9", staleAliveAttrs, 106.0)
    assert.is_true(deadByLife.dead)
    assert.is_true(PresentationRules.is_cue_blocked("player_hit", deadByLife))
    local derivedDead = PresentationRules.derive_player_presentation(staleAliveAttrs, 106.0, { isHitFlashActive = true }, nil, delayGate, "p9")
    assert.is_true(derivedDead.flags.dead)
    assert.are.equal("none", derivedDead.fresnelMode)
    assert.is_true(delayGate.record({ type = "player_respawn", userId = "p9", lifeId = 3, serverTime = 107.0 }, 107.0, staleAliveAttrs))
    local aliveNewLife = delayGate.resolve_state_flags("p9", { B_State = Config.PLAYER_STATE.ALIVE, B_LifeId = 3 }, 107.1)
    assert.is_false(aliveNewLife.dead)
    assert.is_true(aliveNewLife.alive)
    assert.is_false(PresentationRules.is_cue_blocked("player_hit", aliveNewLife))

    fxPlayer:destroy()
    adapter.destroy()
  end)

  it("事件门控有界回收与墓碑边界：离场回收不重建活跃项、重入新 lifeId 放行、超容 LRU 回收且同生命保护/无敌按绝对期限收敛", function()
    local gate = PresentationRules.new_event_gate({ maxEntries = 4, maxTombstones = 3 })
    gate.observe_life("p1", 10)
    assert.are.equal(10, gate.get_life("p1"))
    gate.evict("p1", 100.0)
    assert.is_nil(gate.get_life("p1"))

    -- 已离场玩家迟到旧包（含同代/旧代/无 lifeId）必须被墓碑拦截且不得重建 lives 活跃条目
    assert.is_false(gate.record({ type = "player_hit", victimId = "p1", attackerId = "p2", lifeId = 10, serverTime = 99.5 }, 100.1))
    assert.is_false(gate.record({ type = "player_kill", victimId = "p1", killerId = "p2", lifeId = 10, serverTime = 99.8 }, 100.1))
    assert.is_false(gate.record({ type = "player_respawn", userId = "p1", lifeId = 10, serverTime = 99.0 }, 100.1))
    assert.is_false(gate.record({ type = "player_hit", victimId = "p1", attackerId = "p2", serverTime = 99.9 }, 100.1))
    assert.is_false(gate.observe_hud("p1", { state = Config.PLAYER_STATE.ALIVE, lifeId = 10, serverTime = 99.9 }))
    assert.is_true(gate.is_source_stale({ type = "player_kill", killerId = "p1", killerLifeId = 10, victimId = "p2", lifeId = 5, serverTime = 99.8 }))
    assert.is_nil(gate.get_life("p1"))

    -- 同 UID 重入房间拿到更高单调 lifeId 后恢复追踪，旧代事件仍被拒绝
    assert.is_true(gate.record({ type = "player_respawn", userId = "p1", lifeId = 15, serverTime = 105.0 }, 105.0))
    assert.are.equal(15, gate.get_life("p1"))
    assert.is_false(gate.record({ type = "player_hit", victimId = "p1", attackerId = "p2", lifeId = 10, serverTime = 99.9 }, 105.1))

    -- 容量硬上限兜底：无显式离场时超容淘汰最久未活跃条目，保留近期活跃玩家
    for i = 1, 8 do
      gate.observe_life("hist_" .. tostring(i), i)
    end
    assert.is_nil(gate.get_life("p1"))
    assert.is_nil(gate.get_life("hist_1"))
    assert.are.equal(8, gate.get_life("hist_8"))
    assert.are.equal(5, gate.get_life("hist_5"))

    -- 同生命 HUD-first 保护 + 服务端开无敌取消保护 + 新生命不继承 + 直接 derive_hud_capsules 过期盾裁决
    local defGate = PresentationRules.new_event_gate()
    assert.is_true(defGate.observe_hud("p1", {
      state = Config.PLAYER_STATE.ALIVE,
      lifeId = 2,
      serverTime = 200.0,
      protectedRemain = 0.2,
      invulnerableRemain = 0.0,
      slowRemain = 5.0,
    }))
    local lagAttrs = { B_State = Config.PLAYER_STATE.ALIVE, B_LifeId = 2, B_ProtectedEnd = 0.0, B_SlowEnd = 205.0 }
    local fProt = defGate.resolve_state_flags("p1", lagAttrs, 200.02)
    assert.is_true(fProt.protected)
    assert.is_true(PresentationRules.is_cue_blocked("player_hit", fProt))

    -- 服务端开启无敌会清空 protectedEnd：同生命无敌样本取消保护，且旧时间戳样本不得倒退
    assert.is_true(defGate.observe_hud("p1", {
      state = Config.PLAYER_STATE.ALIVE,
      lifeId = 2,
      serverTime = 200.05,
      invulnerableRemain = 10.0,
      protectedRemain = 0.0,
    }))
    local isDeadInv, shieldRem, protRem = defGate.get_hud_overlay("p1", { state = Config.PLAYER_STATE.ALIVE, lifeId = 2, serverTime = 200.05 }, 200.06)
    assert.is_false(isDeadInv)
    assert.is_true(shieldRem > 9.9)
    assert.are.equal(0.0, protRem)
    assert.is_false(defGate.observe_hud("p1", { state = Config.PLAYER_STATE.ALIVE, lifeId = 2, serverTime = 200.0, protectedRemain = 0.2 }))

    -- 新生命 lifeId=3 不继承 lifeId=2 的无敌/保护
    defGate.observe_life("p1", 3)
    local fNewLife = defGate.resolve_state_flags("p1", { B_State = Config.PLAYER_STATE.ALIVE, B_LifeId = 3 }, 200.1)
    assert.is_false(fNewLife.invulnerable)
    assert.is_false(fNewLife.protected)

    -- 直接调用 derive_hud_capsules 时，迟到已过期盾（serverTime=100, remain=2 在 t=105）也不得显示盾
    local lateGate = PresentationRules.new_event_gate()
    local lateHud = { state = Config.PLAYER_STATE.ALIVE, lifeId = 4, serverTime = 100.0, invulnerableRemain = 2.0, protectedRemain = 0.0 }
    assert.is_true(lateGate.observe_hud("p1", lateHud))
    local lateCaps = PresentationRules.derive_hud_capsules(lateHud, nil, lateGate, "p1", 105.0)
    assert.is_false(lateCaps.shieldBarVisible)
    assert.are.equal(0.0, lateCaps.invulnerableRemain)
    assert.is_nil(lateCaps.primarySlot)
  end)

  it("显式离场墓碑的事件与 HUD 即便更高 lifeId 也须源时间晚于离场，容量淘汰仅按代比较且当前属性可重观察", function()
    local gate = PresentationRules.new_event_gate()
    gate.evict("far", 100.0)
    assert.is_nil(gate.get_life("far"))

    -- 从未观察过 lifeId 的墓碑只有 departedAt：正数 lifeId 的旧 hit/kill（serverTime <= departedAt）必须拒绝
    assert.is_false(gate.record({ type = "player_hit", victimId = "far", attackerId = "p2", lifeId = 7, serverTime = 99.9 }, 500.0))
    assert.is_false(gate.record({ type = "player_kill", victimId = "far", killerId = "p2", lifeId = 7, serverTime = 100.0 }, 500.0))
    -- 缺 serverTime 不得拿接收时刻 now 当事件时间
    assert.is_false(gate.record({ type = "player_hit", victimId = "far", attackerId = "p2", lifeId = 7 }, 500.0))
    assert.is_false(gate.observe_hud("far", { state = Config.PLAYER_STATE.ALIVE, lifeId = 7, serverTime = 99.9 }))
    assert.is_true(gate.is_source_stale({ type = "player_kill", killerId = "far", killerLifeId = 7, victimId = "p2", lifeId = 5, serverTime = 99.9 }))
    assert.is_nil(gate.get_life("far"))

    -- 带可信时间（serverTime 严格大于 departedAt）的后续事件可以重入
    assert.is_true(gate.record({ type = "player_kill", victimId = "far", killerId = "p2", lifeId = 7, serverTime = 100.01 }, 500.0))
    assert.are.equal(7, gate.get_life("far"))

    -- 相邻阻断：最后观察 life10，视距外真实 life11 复活后离场 t100；t99.5 的 respawn/kill/hit/source/HUD 即便 life11>10 也须拒绝
    local known = PresentationRules.new_event_gate()
    known.observe_life("p2", 10)
    known.evict("p2", 100.0)
    assert.is_false(known.record({ type = "player_respawn", userId = "p2", lifeId = 11, serverTime = 99.5 }, 100.1))
    assert.is_false(known.record({ type = "player_kill", victimId = "p2", killerId = "p1", lifeId = 11, serverTime = 99.5 }, 100.1))
    assert.is_false(known.record({ type = "player_hit", victimId = "p2", attackerId = "p1", lifeId = 11, serverTime = 99.5 }, 100.1))
    assert.is_false(known.record({ type = "player_hit", victimId = "p2", attackerId = "p1", lifeId = 11 }, 100.1))
    assert.is_true(known.is_source_stale({ type = "player_kill", killerId = "p2", killerLifeId = 11, victimId = "p1", lifeId = 1, serverTime = 99.5 }))
    assert.is_true(known.is_source_stale({ type = "player_hit", attackerId = "p2", attackerLifeId = 11, victimId = "p1", serverTime = 99.5 }))
    assert.is_false(known.observe_hud("p2", { state = Config.PLAYER_STATE.ALIVE, lifeId = 11, serverTime = 99.5 }))
    assert.is_nil(known.get_life("p2"))
    -- 同代/旧代即便带晚时间也拒绝
    assert.is_false(known.record({ type = "player_hit", victimId = "p2", attackerId = "p1", lifeId = 10, serverTime = 200.0 }, 200.0))
    assert.is_false(known.record({ type = "player_hit", victimId = "p2", attackerId = "p1", lifeId = 4, serverTime = 200.0 }, 200.0))
    -- 新代 + 严格晚于离场时间才可正常重入
    assert.is_true(known.record({ type = "player_hit", victimId = "p2", attackerId = "p1", lifeId = 11, serverTime = 100.01 }, 200.0))
    assert.are.equal(11, known.get_life("p2"))
    local hudReenter = PresentationRules.new_event_gate()
    hudReenter.observe_life("p2", 10)
    hudReenter.evict("p2", 100.0)
    assert.is_true(hudReenter.observe_hud("p2", { state = Config.PLAYER_STATE.ALIVE, lifeId = 11, serverTime = 100.01 }))

    -- 容量淘汰墓碑无 departedAt：保持仅按代比较，同代拒绝、更高代无需时间即可重入
    local cap = PresentationRules.new_event_gate({ maxEntries = 1 })
    cap.observe_life("cap_a", 5)
    cap.observe_life("cap_b", 1)
    assert.is_nil(cap.get_life("cap_a"))
    assert.is_false(cap.record({ type = "player_hit", victimId = "cap_a", attackerId = "p1", lifeId = 5, serverTime = 200.0 }, 200.0))
    assert.is_true(cap.record({ type = "player_hit", victimId = "cap_a", attackerId = "p1", lifeId = 6, serverTime = 90.0 }, 200.0))
    assert.are.equal(6, cap.get_life("cap_a"))

    -- 真实当前实体属性（正数 lifeId）属于当前实体证据，可恢复追踪；无属性的迟到包仍被拒
    local live = PresentationRules.new_event_gate()
    live.evict("ghost", 100.0)
    local gf = live.resolve_state_flags("ghost", { B_LifeId = 12, B_State = Config.PLAYER_STATE.ALIVE }, 100.5)
    assert.is_true(gf.known)
    assert.is_true(gf.alive)
    assert.are.equal(12, live.get_life("ghost"))
    local live2 = PresentationRules.new_event_gate()
    live2.evict("ghost2", 100.0)
    assert.is_true(live2.record({ type = "player_hit", victimId = "ghost2", attackerId = "p2", lifeId = 3 }, 200.0, { B_LifeId = 3, B_State = Config.PLAYER_STATE.ALIVE }))
    assert.are.equal(3, live2.get_life("ghost2"))
  end)

  it("resolve_state_flags 仅在最终 HUD DEAD 回退时携带 hudDeadSampledAt，scratch 复用及属性/事件覆写不泄漏时刻", function()
    local gate = PresentationRules.new_event_gate()
    local scratch = {}
    assert.is_true(gate.observe_hud("local", {
      state = Config.PLAYER_STATE.DEAD,
      lifeId = 0,
      serverTime = 1.00,
    }))
    -- 1. 仅 HUD DEAD 回退生效时携带权威采样时刻 1.00
    local fHud = gate.resolve_state_flags("local", {}, 1.02, scratch)
    assert.is_true(fHud.dead)
    assert.are.equal(1.00, fHud.hudDeadSampledAt)

    -- 2. 复用同一 scratch 读取原始无时刻 DEAD 属性时必须清空 hudDeadSampledAt
    local fRawDead = gate.resolve_state_flags("local", { B_State = Config.PLAYER_STATE.DEAD }, 1.03, scratch)
    assert.is_true(fRawDead.dead)
    assert.is_nil(fRawDead.hudDeadSampledAt)

    -- 3. 复用同一 scratch 再次命中 HUD DEAD 后，被新生命无编号 player_kill(deathUntil) 支撑时不得保留旧 HUD 采样时刻
    assert.is_true(gate.record({ type = "player_respawn", userId = "local", serverTime = 1.01 }, 1.01, {}))
    local fHudAgain = gate.resolve_state_flags("local", {}, 1.04, scratch)
    assert.is_true(fHudAgain.dead)
    assert.are.equal(1.00, fHudAgain.hudDeadSampledAt)
    assert.is_true(gate.record({ type = "player_kill", victimId = "local", killerId = "enemy", serverTime = 1.06 }, 1.06, {}))
    local fNewKill = gate.resolve_state_flags("local", {}, 1.07, scratch)
    assert.is_true(fNewKill.dead)
    assert.is_nil(fNewKill.hudDeadSampledAt, "新生命 pending deathUntil 生效时不得沿用旧 HUD DEAD 采样时刻")

    -- 4. 复用同一 scratch 读取带编号当前阵亡属性或 extract_state_flags_from_hud 时必须清空 hudDeadSampledAt
    local g2 = PresentationRules.new_event_gate()
    assert.is_true(g2.observe_hud("local", { state = Config.PLAYER_STATE.DEAD, serverTime = 1.00 }))
    local fHud2 = g2.resolve_state_flags("local", {}, 1.02, scratch)
    assert.are.equal(1.00, fHud2.hudDeadSampledAt)
    local fNumDead = g2.resolve_state_flags("local", { B_State = Config.PLAYER_STATE.DEAD, B_LifeId = 11 }, 1.05, scratch)
    assert.is_true(fNumDead.dead)
    assert.are.equal(11, fNumDead.lifeId)
    assert.is_nil(fNumDead.hudDeadSampledAt)
    local g3 = PresentationRules.new_event_gate()
    assert.is_true(g3.observe_hud("local", { state = Config.PLAYER_STATE.DEAD, serverTime = 1.00 }))
    local fHud3 = g3.resolve_state_flags("local", {}, 1.02, scratch)
    assert.are.equal(1.00, fHud3.hudDeadSampledAt)
    local fFromHud = PresentationRules.extract_state_flags_from_hud({ state = Config.PLAYER_STATE.DEAD, serverTime = 1.00 }, scratch)
    assert.is_true(fFromHud.dead)
    assert.is_nil(fFromHud.hudDeadSampledAt)
  end)

  it("is_source_stale_readonly 遵循当前生命、来源属性与墓碑规则，且不修改门控生命、墓碑、HUD 缓存或 LRU 顺序", function()
    local gate = PresentationRules.new_event_gate({ maxEntries = 2 })
    assert.is_true(gate.observe_hud("p1", { state = Config.PLAYER_STATE.ALIVE, lifeId = 10, serverTime = 1.00 }))
    gate.observe_life("p2", 1)

    -- 1. 更高来源生命与来源属性均只读校验：不推进 p1 生命，不刷新 p1 LRU（插入 p3 仍淘汰最旧的 p1）
    assert.is_false(gate.is_source_stale_readonly({ type = "player_kill", killerId = "p1", killerLifeId = 11, victimId = "v5", lifeId = 20, serverTime = 1.02 }))
    assert.are.equal(10, gate.get_life("p1"), "只读来源校验不得将门控生命从 10 推进到 11")
    assert.is_true(gate.is_source_stale_readonly({ type = "player_kill", killerId = "p1", killerLifeId = 9, victimId = "v5", lifeId = 20, serverTime = 1.02 }))
    assert.is_true(gate.is_source_stale_readonly({ type = "player_kill", killerId = "p1", killerLifeId = 11, victimId = "v5", lifeId = 20, serverTime = 1.02 }, { B_LifeId = 12 }))
    assert.are.equal(10, gate.get_life("p1"), "只读校验读取更高来源属性 12 时也不得推进门控生命")
    gate.observe_life("p3", 1)
    assert.is_nil(gate.get_life("p1"), "只读校验不得刷新 p1 的 LRU 顺序")
    assert.are.equal(1, gate.get_life("p2"))

    -- 2. 显式离场墓碑：只读校验遵循离场时间与当前属性重入规则，且不移除墓碑或重建活跃条目
    local tombGate = PresentationRules.new_event_gate()
    tombGate.observe_life("p1", 10)
    tombGate.evict("p1", 100.0)
    assert.is_true(tombGate.is_source_stale_readonly({ type = "player_kill", killerId = "p1", killerLifeId = 11, victimId = "v5", lifeId = 20, serverTime = 99.5 }))
    assert.is_false(tombGate.is_source_stale_readonly({ type = "player_kill", killerId = "p1", killerLifeId = 11, victimId = "v5", lifeId = 20, serverTime = 100.5 }))
    assert.is_nil(tombGate.get_life("p1"), "可重入只读校验不得重建活跃条目")
    assert.is_false(tombGate.record({ type = "player_hit", victimId = "p1", attackerId = "p2", lifeId = 11, serverTime = 99.5 }, 101.0),
      "可重入只读校验不得清掉既有显式离场墓碑")
    assert.is_false(tombGate.is_source_stale_readonly({ type = "player_kill", killerId = "p1", killerLifeId = 12, victimId = "v5", lifeId = 20, serverTime = 99.5 }, { B_LifeId = 12 }))
    assert.is_true(tombGate.is_source_stale_readonly({ type = "player_kill", killerId = "p1", killerLifeId = 11, victimId = "v5", lifeId = 20, serverTime = 99.5 }, { B_LifeId = 12 }))
    assert.is_nil(tombGate.get_life("p1"), "带当前属性的墓碑只读校验也不得提前写入门控")
    -- 正常接受路径的 is_source_stale 仍照常推进
    assert.is_false(tombGate.is_source_stale({ type = "player_kill", killerId = "p1", killerLifeId = 11, victimId = "v5", lifeId = 20, serverTime = 100.5 }))
    assert.are.equal(11, tombGate.get_life("p1"))
  end)

  it("头顶名牌显隐按视角分流：他人 0 连杀即显，本地玩家 1 连杀起显，5 连杀红名，阵亡与陈旧属性隐藏", function()
    local function alive_streak(streak, red_name)
      return make_alive_snapshot("p1", 0.0, 0.0, {
        B_KillStreak = streak or 0,
        B_IsRedName = red_name == true,
      })
    end

    local other0 = PresentationRules.derive_player_presentation(alive_streak(0).attrs, 10.0, nil, nil, nil, "p1", false)
    assert.is_true(other0.showNameplate)
    assert.is_false(other0.isRedName)

    local self0 = PresentationRules.derive_player_presentation(alive_streak(0).attrs, 10.0, nil, nil, nil, "p1", true)
    assert.is_false(self0.showNameplate)

    local self1 = PresentationRules.derive_player_presentation(alive_streak(1).attrs, 10.0, nil, nil, nil, "p1", true)
    assert.is_true(self1.showNameplate)
    assert.are.equal(1, self1.flags.killStreak)

    local other1 = PresentationRules.derive_player_presentation(alive_streak(1).attrs, 10.0, nil, nil, nil, "p1", false)
    assert.is_true(other1.showNameplate)

    local red5 = PresentationRules.derive_player_presentation(alive_streak(5, true).attrs, 10.0, nil, nil, nil, "p1", true)
    assert.is_true(red5.showNameplate)
    assert.is_true(red5.isRedName)
    assert.are.equal(5, red5.flags.killStreak)

    local dead = alive_streak(5, true)
    dead.attrs.B_State = Config.PLAYER_STATE.DEAD
    local dead_self = PresentationRules.derive_player_presentation(dead.attrs, 10.0, nil, nil, nil, "p1", true)
    assert.is_false(dead_self.showNameplate)
    local dead_other = PresentationRules.derive_player_presentation(dead.attrs, 10.0, nil, nil, nil, "p1", false)
    assert.is_false(dead_other.showNameplate)

    local gate = PresentationRules.new_event_gate()
    local stale_alive_attrs = { B_State = Config.PLAYER_STATE.ALIVE, B_LifeId = 2, B_KillStreak = 3, B_IsRedName = false }
    assert.is_true(gate.record({ type = "player_kill", victimId = "p1", killerId = "p2", lifeId = 2, serverTime = 90.0 }, 105.0, stale_alive_attrs))
    local stale_other = PresentationRules.derive_player_presentation(stale_alive_attrs, 106.0, nil, nil, gate, "p1", false)
    assert.is_true(stale_other.flags.dead)
    assert.is_false(stale_other.showNameplate)
    assert.is_false(stale_other.isRedName)
  end)
end)
