local Config = require("common.kernel.api").Config
local ClientInit = require("client.app.api").Bootstrap
local RelayoutEnv = require("tests.support.relayout_test_env")

local DEAD_STATE = Config.PLAYER_STATE.DEAD
local ALIVE_STATE = Config.PLAYER_STATE.ALIVE

local function make_stats(state, lifeId, health, serverTime)
  return {
    kind = "hud_stats",
    state = state,
    lifeId = lifeId,
    serverTime = serverTime or 10.0,
    health = health,
    maxHealth = 200,
    bladeLevel = 4,
    bladeMaxDur = 20,
    bladeCount = 4,
    aliveBladeCount = (state == DEAD_STATE) and 0 or 4,
    bladeSpeedDeg = 180,
    bladeLength = 4.0,
    walkSpeed = 7.8,
    invulnerableRemain = 0.0,
    protectedRemain = 0.0,
    stunRemain = 0.0,
    slowRemain = 0.0,
    speedBoostRemain = 0.0,
    reforgeRemain = 0.0,
    heldItem = "",
    canUseHeldItem = false,
    killCount = 0,
    isLeader = false,
    caps = {},
  }
end

local function make_env()
  return RelayoutEnv.make_relayout_env({ sw = 1920, sh = 1080, startTime = 10.0 })
end

local function spawn_world_hit(hudView, now, damage)
  hudView:PushFxEvent({
    type = "player_hit", attackerId = "p1", victimId = "e2",
    damage = damage or 24, maxHealth = 500, x = 30.0, y = 4.0, z = -12.0,
  }, "p1", now, true)
end

local function spawn_victim_hit(hudView, now)
  hudView:PushFxEvent({
    type = "player_hit", attackerId = "e9", victimId = "p1",
    damage = 20, maxHealth = 200, hitDirX = -1, hitDirZ = 0,
  }, "p1", now, true)
end

local function assert_all_fct_hidden(fx, tag)
  for i = 1, 10 do
    local node = fx.byName["label_fct_" .. i]
    assert.is_not_nil(node, tag .. " label_fct_" .. i)
    assert.is_false(node.Visible, tag .. " label_fct_" .. i .. " Visible")
    assert.are.equal(0.0, node.Opacity, tag .. " label_fct_" .. i .. " Opacity")
  end
end

describe("Issue #189 飘字生命周期清理：阵亡、复活、压制与会话销毁", function()
  after_each(function()
    pcall(ClientInit.Destroy)
  end)

  it("本地玩家阵亡（hud_stats DEAD）立即隐藏全部在播飘字，复活后再次命中槽位可干净复用", function()
    local fx = make_env()
    local rt = ClientInit.Init({ env = fx.env })
    local hudView = rt.views.hud

    fx.stateSignal:Fire(make_stats(ALIVE_STATE, 1, 200, 10.0))
    spawn_world_hit(hudView, 10.1)
    spawn_victim_hit(hudView, 10.2)
    assert.is_true(fx.byName.label_fct_1.Visible)
    assert.is_true(fx.byName.label_fct_2.Visible)

    fx.set_time(10.3)
    fx.stateSignal:Fire(make_stats(DEAD_STATE, 1, 0, 10.3))
    assert_all_fct_hidden(fx, "阵亡")

    fx.set_time(10.4)
    fx.frameSignal:Fire(0.1)
    assert_all_fct_hidden(fx, "阵亡后帧步进")

    fx.set_time(10.5)
    fx.stateSignal:Fire(make_stats(ALIVE_STATE, 2, 200, 10.5))
    spawn_world_hit(hudView, 10.6)
    local reused = fx.byName.label_fct_1
    assert.is_true(reused.Visible)
    assert.are.equal(1.0, reused.Opacity)
    assert.are.equal("-24", reused.Text)
    assert.is_near(960.0, reused.Position.x, 1e-3)
    assert.is_near(540.0, reused.Position.y, 1e-3)
  end)

  it("复活路径：hud_stats lifeId 变化与本地 player_respawn 事件均立即清空在播飘字", function()
    local fx = make_env()
    local rt = ClientInit.Init({ env = fx.env })
    local hudView = rt.views.hud

    fx.stateSignal:Fire(make_stats(ALIVE_STATE, 1, 200, 10.0))
    spawn_world_hit(hudView, 10.1)
    assert.is_true(fx.byName.label_fct_1.Visible)

    fx.set_time(10.2)
    fx.stateSignal:Fire(make_stats(ALIVE_STATE, 2, 200, 10.2))
    assert_all_fct_hidden(fx, "lifeId 变化")

    spawn_world_hit(hudView, 10.3)
    assert.is_true(fx.byName.label_fct_1.Visible)

    hudView:PushFxEvent({ type = "player_respawn", userId = "p1", lifeId = 3 }, "p1", 10.4, true)
    assert_all_fct_hidden(fx, "player_respawn")
  end)

  for _, eventFirst in ipairs({ true, false }) do
    it(eventFirst and "先收到复活 FX 后到 HUD 同命样本，不清新一命飘字"
      or "先收到 HUD 新命后到同命复活 FX，不清新一命飘字", function()
      local fx = make_env()
      ClientInit.Init({ env = fx.env })
      fx.stateSignal:Fire(make_stats(ALIVE_STATE, 1, 200, 10.0))
      fx.stateSignal:Fire(make_stats(DEAD_STATE, 1, 0, 10.05))
      local function fire_respawn()
        fx.fxSignal:Fire({ events = { {
          type = "player_respawn", userId = "p1", lifeId = 2, serverTime = 10.1,
        } } })
      end
      local function fire_stats()
        fx.stateSignal:Fire(make_stats(ALIVE_STATE, 2, 200, 10.1))
      end
      fx.set_time(10.1)
      local first = eventFirst and fire_respawn or fire_stats
      local second = eventFirst and fire_stats or fire_respawn
      first()
      fx.set_time(10.2)
      fx.fxSignal:Fire({ events = { {
        type = "player_hit", attackerId = "p1", attackerLifeId = 2, victimId = "e2",
        serverTime = 10.2, damage = 24, maxHealth = 500, x = 30.0, y = 4.0, z = -12.0,
      } } })
      local node = fx.byName.label_fct_1
      assert.is_true(node.Visible)
      second()
      assert.is_true(node.Visible, "同一次复活不能再清一次池")
      assert.are.equal("-24", node.Text)
    end)
  end

  it("战斗 HUD 压制态（复活界面 respawn_state）立即隐藏全部在播飘字，解除压制后不恢复旧飘字且再次命中正常", function()
    local fx = make_env()
    local rt = ClientInit.Init({ env = fx.env })
    local hudView = rt.views.hud

    spawn_world_hit(hudView, 10.1)
    spawn_victim_hit(hudView, 10.2)
    assert.is_true(fx.byName.label_fct_1.Visible)
    assert.is_true(fx.byName.label_fct_2.Visible)

    fx.set_time(10.3)
    fx.stateSignal:Fire({
      kind = "respawn_state", serverTime = 10.3, visible = true, state = DEAD_STATE,
      respawnRemain = 8.0, respawnTotal = 8.0, displaySeconds = 8,
      permStats = { lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 }, permRespawnCharmCount = 0,
    })
    assert.is_true(hudView:IsCombatHudSuppressed())
    assert_all_fct_hidden(fx, "复活界面压制")

    fx.set_time(10.4)
    fx.stateSignal:Fire(make_stats(ALIVE_STATE, 2, 200, 10.4))
    assert.is_false(hudView:IsCombatHudSuppressed())
    assert_all_fct_hidden(fx, "解除压制后")

    spawn_world_hit(hudView, 10.5)
    assert.is_true(fx.byName.label_fct_1.Visible)
    assert.are.equal(1.0, fx.byName.label_fct_1.Opacity)
  end)

  it("SetCombatHudSuppressed(true) 与排行榜弹窗压制立即隐藏并清空，解除压制后旧飘字不复现", function()
    local fx = make_env()
    local rt = ClientInit.Init({ env = fx.env })
    local hudView = rt.views.hud

    spawn_world_hit(hudView, 10.1)
    hudView:SetCombatHudSuppressed(true)
    assert_all_fct_hidden(fx, "直接压制")
    hudView:SetCombatHudSuppressed(false)
    assert_all_fct_hidden(fx, "直接解除压制")

    fx.set_time(10.2)
    fx.frameSignal:Fire(0.1)
    assert_all_fct_hidden(fx, "解除压制帧步进")

    spawn_world_hit(hudView, 10.3)
    assert.is_true(fx.byName.label_fct_1.Visible)

    rt.hud:set_leaderboard_open(true)
    assert.is_true(hudView:IsCombatHudSuppressed())
    assert_all_fct_hidden(fx, "排行榜弹窗压制")
    local camera = fx.env.game:GetService("CameraService")
    local original = camera.WorldToScreenPoint
    local calls = 0
    camera.WorldToScreenPoint = function(...)
      calls = calls + 1
      return original(...)
    end
    fx.set_time(10.4)
    fx.fxSignal:Fire({ events = { {
      type = "player_hit", attackerId = "p1", victimId = "e2", serverTime = 10.4,
      damage = 24, maxHealth = 500, x = 30.0, y = 4.0, z = -12.0,
    } } })
    fx.frameSignal:Fire()
    assert.are.equal(0, calls, "压制期间不入池、不投影")
    rt.hud:set_leaderboard_open(false)
    assert.is_false(hudView:IsCombatHudSuppressed())
    assert_all_fct_hidden(fx, "排行榜弹窗解除")
  end)

  it("会话销毁 ClientInit.Destroy 与 UiHudView:Destroy 均隐藏全部在播飘字节点，重新初始化后池可正常复用", function()
    local fx = make_env()
    local rt = ClientInit.Init({ env = fx.env })
    local hudView = rt.views.hud
    spawn_world_hit(hudView, 10.1)
    spawn_victim_hit(hudView, 10.2)
    local old1 = fx.byName.label_fct_1
    local old2 = fx.byName.label_fct_2
    assert.is_true(old1.Visible)
    assert.is_true(old2.Visible)

    ClientInit.Destroy()
    assert.is_false(old1.Visible)
    assert.are.equal(0.0, old1.Opacity)
    assert.is_false(old2.Visible)
    assert.are.equal(0.0, old2.Opacity)

    fx.set_time(10.5)
    local rt2 = ClientInit.Init({ env = fx.env })
    spawn_world_hit(rt2.views.hud, 10.6)
    local fresh = fx.byName.label_fct_1
    assert.is_true(fresh.Visible)
    assert.are.equal(1.0, fresh.Opacity)

    rt2.views.hud:Destroy()
    assert.is_false(fresh.Visible)
    assert.are.equal(0.0, fresh.Opacity)
  end)
end)
