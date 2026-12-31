local Kernel = require("common.kernel.api")
local Config = Kernel.Config
local Runtime = require("server.app.runtime")
local FakeHost = require("tests.support.fake_host")
local CombatTestHelpers = require("tests.support.combat_test_helpers")

describe("issue 236 评审修复：双招生效热路径同步", function()
  local host
  local rt

  before_each(function()
    host = FakeHost.new({ start_time = 100.0, seed = 2363 })
    rt = Runtime.new(host.ports, { targetPopulation = 0, maxBots = 0 })
    rt:on_player_join("p1", "Hero")
    CombatTestHelpers.skip_tutorial(rt, "p1")
    CombatTestHelpers.wait_immunity_end(host, rt, { "p1" })
  end)

  after_each(function()
    if rt then
      rt:on_close()
    end
  end)

  it("高3 刀长恒值期不再每拍全量同步且冷却秒级刷新与到期恢复保持", function()
    local dt = Config.FIXED_DT
    local expandId = Config.BLADE_SKILL.EXPAND
    local t0 = host.ports.clock.now()
    assert.is_true(rt:on_intent("p1", { kind = Config.INTENT_KIND.USE_BLADE_SKILL, skillId = expandId }).used)

    host:tick_frames(rt, 5, dt)
    assert.is_near(5.0, rt.players.p1.stats.bladeLength, 1e-6)

    local world = rt._world
    local origSyncPlayer = world.sync_player
    local syncCalls = 0
    world.sync_player = function(...)
      syncCalls = syncCalls + 1
      return origSyncPlayer(...)
    end
    for _ = 1, 50 do
      host:tick_frames(rt, 1, dt)
    end
    world.sync_player = origSyncPlayer
    assert.are.equal(0, syncCalls, "第 5 到 55 拍刀长处于平台期时不应重复 sync_player")
    assert.is_near(5.0, host:get_character("p1").attrs[Config.ATTRS.LENGTH], 1e-6)

    local uiMessages = {}
    local origSendUi = rt._net.send_ui
    rt._net.send_ui = function(uid, payload)
      uiMessages[#uiMessages + 1] = { uid = uid, payload = payload }
      if origSendUi then
        return origSendUi(uid, payload)
      end
    end
    host:tick_frames(rt, 6, dt)
    assert.is_nil(rt.players.p1.skillActive[expandId])
    assert.is_near(2.0, rt.players.p1.stats.bladeLength, 1e-6)
    assert.is_near(2.0, host:get_character("p1").attrs[Config.ATTRS.LENGTH], 1e-6)

    local beforeRemain = rt.players.p1.skillCooldowns[expandId] - host.ports.clock.now()
    host:tick_frames(rt, 32, dt)
    rt._net.send_ui = origSendUi
    local sawLowerCd = false
    for _, msg in ipairs(uiMessages) do
      if msg.uid == "p1" and msg.payload.expandCdRemain and msg.payload.expandCdRemain < beforeRemain - 0.5 then
        sawLowerCd = true
        break
      end
    end
    assert.is_true(sawLowerCd, "冷却整秒下降时仍应推送 HUD")
    assert.is_true(host.ports.clock.now() - t0 < 4.0)
  end)
end)
