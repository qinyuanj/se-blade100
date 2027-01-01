local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
local FakeHost = require("tests.support.fake_host")
local CombatTestHelpers = require("tests.support.combat_test_helpers")
local Runtime = require("server.app.api").Runtime
local HudController = require("client.hud.api").HudController

describe("同拍互杀 HUD 最终击杀数与单调序号", function()
  it("真实互杀结算后阵亡玩家收到含本次击杀的最终 respawn_state 与 hud_stats", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 42 })
    local rt = Runtime.new(host.ports, { aiEnabled = false, targetPopulation = 0, maxBots = 0 })

    rt:on_player_join("p1", "Alice")
    CombatTestHelpers.skip_tutorial(rt, "p1")
    host:set_player_position("p1", -100.0, 4.0, 0.0)
    host:tick_frames(rt, math.floor(math.pi / (math.rad(Config.BASE_BLADE_SPEED_DEG) * Config.FIXED_DT) + 0.5), 1 / 30)

    rt:on_player_join("p2", "Bob")
    CombatTestHelpers.skip_tutorial(rt, "p2")
    host:set_player_position("p2", 100.0, 4.0, 0.0)
    host:tick_frames(rt, 180, 1 / 30)

    CombatTestHelpers.damage_player_to(host, rt, "p1", 10, { allowClash = true })
    CombatTestHelpers.damage_player_to(host, rt, "p2", 10, { allowClash = true })
    CombatTestHelpers.reforge_to_single_blade(host, rt, "p1")
    CombatTestHelpers.reforge_to_single_blade(host, rt, "p2")

    local tNow = host.ports.clock.now()
    local ang = Geometry.base_angle(CombatTestHelpers.get_anchor(host, "p1"), tNow)
    local dx, dz = math.cos(ang), math.sin(ang)
    local nx, nz = -dz, dx
    host:set_player_position("p1", 0.28 * nx, 4.0, 40.0 + 0.28 * nz)
    host:set_player_position("p2", 2.0 * dx - 0.28 * nx, 4.0, 40.0 + 2.0 * dz - 0.28 * nz)

    local hud1 = HudController.new({ localUserId = "p1", on_command = function() end })
    local hud2 = HudController.new({ localUserId = "p2", on_command = function() end })
    local msgBefore = #host:get_ui_messages()
    host:tick_frames(rt, 1, 1 / 30)
    local messages = host:get_ui_messages()
    for i = msgBefore + 1, #messages do
      local msg = messages[i]
      if msg.target == "p1" or msg.target == "all" then
        hud1:on_state_message(msg.payload)
      end
      if msg.target == "p2" or msg.target == "all" then
        hud2:on_state_message(msg.payload)
      end
    end

    assert.are.equal(1, rt.players.p1.killCount)
    assert.are.equal(1, rt.players.p2.killCount)
    assert.are.equal(Config.PLAYER_STATE.DEAD, rt.players.p1.state)
    assert.are.equal(Config.PLAYER_STATE.DEAD, rt.players.p2.state)
    assert.are.equal(1, hud1.signals.respawnState:now().killCount, "p1 respawn_state 含互杀击杀")
    assert.are.equal(1, hud1.signals.hudStats:now().killCount, "p1 hud_stats 含互杀击杀")
    assert.are.equal(1, hud2.signals.respawnState:now().killCount, "p2 respawn_state 含互杀击杀")
    assert.is_true(type(hud1.signals.respawnState:now().stateSeq) == "number", "respawn_state 带序号")
    assert.is_true(type(hud1.signals.hudStats:now().stateSeq) == "number", "hud_stats 带序号")

    local base = hud1.signals.hudStats:now()
    hud1:on_state_message({
      kind = "hud_stats",
      serverTime = base.serverTime,
      stateSeq = base.stateSeq - 10,
      lifeId = base.lifeId,
      state = Config.PLAYER_STATE.DEAD,
      killCount = 0,
    })
    assert.are.equal(1, hud1.signals.hudStats:now().killCount, "同 serverTime 旧序号 hud_stats 被拒绝")
    hud1:on_state_message({
      kind = "hud_stats",
      serverTime = base.serverTime,
      stateSeq = base.stateSeq + 1,
      lifeId = base.lifeId,
      state = Config.PLAYER_STATE.DEAD,
      killCount = 1,
    })
    assert.are.equal(1, hud1.signals.hudStats:now().killCount, "同 serverTime 新序号允许更新")
    hud1:destroy()
    hud2:destroy()
  end)
end)
