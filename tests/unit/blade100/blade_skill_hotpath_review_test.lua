local Kernel = require("common.kernel.api")
local Config = Kernel.Config
local Stats = Kernel.Stats
local BladeSkill = require("server.app.blade_skill")
local SyncBroadcast = require("server.app.sync_broadcast")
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

  it("纯 AI 发动双招后进入冷却不再做冷却秒数跟踪、刀长重算或属性同步", function()
    local botHost = FakeHost.new({ start_time = 200.0, seed = 23631 })
    local botRt = Runtime.new(botHost.ports, { targetPopulation = 0, maxBots = 5, aiEnabled = false })
    local spawned = botRt:spawn_bot({ tier = "standard", archetype = "brawler", x = 40, z = 40 })
    assert.is_not_nil(spawned)
    local botId = spawned.userId
    local player = botRt.players[botId]
    assert.is_true(player.isBot == true)
    local ctx = {
      players = { [botId] = player },
      _world = botRt._world,
      _net = botRt._net,
      _clock = botHost.ports.clock,
    }
    local expandId = Config.BLADE_SKILL.EXPAND
    local now = 300.0
    local castRes = BladeSkill.cast(ctx, player, expandId, now)
    assert.is_true(castRes.used, "AI 测试环境须满足双招发动条件")

    local origSyncLen = Stats.sync_effective_blade_length
    local origSyncPlayer = SyncBroadcast.sync_player
    local syncLenCalls, syncPlayerCalls = 0, 0
    local activeNow = now
    Stats.sync_effective_blade_length = function(...)
      syncLenCalls = syncLenCalls + 1
      return origSyncLen(...)
    end
    SyncBroadcast.sync_player = function(...)
      syncPlayerCalls = syncPlayerCalls + 1
      return origSyncPlayer(...)
    end
    local ok, err = pcall(function()
      -- 越过整个生效时长并留出收尾 5 拍
      for _ = 1, math.ceil((castRes.duration + 0.5) / Config.FIXED_DT) do
        activeNow = activeNow + Config.FIXED_DT
        BladeSkill.step_all(ctx, activeNow)
      end
      assert.is_nil(player.skillActive[expandId], "AI 双招应已自然到期清理")
      syncLenCalls = 0
      syncPlayerCalls = 0
      -- 纯冷却等待 90 拍（3 秒）
      for _ = 1, 90 do
        activeNow = activeNow + Config.FIXED_DT
        BladeSkill.step_all(ctx, activeNow)
      end
    end)
    Stats.sync_effective_blade_length = origSyncLen
    SyncBroadcast.sync_player = origSyncPlayer
    botRt:on_close()
    assert.is_true(ok, tostring(err))
    assert.is_nil(player._skillLastHudCdSecMap, "AI 不需要冷却 HUD 整秒表，cast/step 均不应为 AI 分配")
    assert.are.equal(0, syncLenCalls, "AI 纯冷却期无生效包络不应每拍重算刀长")
    assert.are.equal(0, syncPlayerCalls, "AI 纯冷却期 BladeSkill 不应发起属性同步")
  end)

  it("真人纯冷却拍不重算刀长包络且冷却整秒变化仍推送 HUD", function()
    local dt = Config.FIXED_DT
    local expandId = Config.BLADE_SKILL.EXPAND
    local now = 500.0
    local ctx = {
      players = { p1 = rt.players.p1 },
      _world = rt._world,
      _net = rt._net,
      _clock = host.ports.clock,
    }
    assert.is_true(BladeSkill.cast(ctx, rt.players.p1, expandId, now).used)
    local cur = now
    for _ = 1, math.ceil((Config.BLADE_EXPAND_DURATION + 0.5) / dt) do
      cur = cur + dt
      BladeSkill.step_all(ctx, cur)
    end
    assert.is_nil(rt.players.p1.skillActive[expandId])
    local cdEnd = rt.players.p1.skillCooldowns[expandId]
    if cur < cdEnd - 5.0 then
      cur = cdEnd - 5.0
    end

    local origSyncLen = Stats.sync_effective_blade_length
    local origSendHud = SyncBroadcast.send_hud
    local origSyncPlayer = rt._world.sync_player
    local lenCalls, hudCalls, playerSyncCalls = 0, 0, 0
    Stats.sync_effective_blade_length = function(...)
      lenCalls = lenCalls + 1
      return origSyncLen(...)
    end
    rt._world.sync_player = function(...)
      playerSyncCalls = playerSyncCalls + 1
      return origSyncPlayer(...)
    end
    SyncBroadcast.send_hud = function(...)
      hudCalls = hudCalls + 1
      return origSendHud(...)
    end
    local ok, err = pcall(function()
      for _ = 1, 31 do
        cur = cur + dt
        BladeSkill.step_all(ctx, cur)
      end
    end)
    Stats.sync_effective_blade_length = origSyncLen
    SyncBroadcast.send_hud = origSendHud
    rt._world.sync_player = origSyncPlayer
    assert.is_true(ok, tostring(err))
    assert.are.equal(0, playerSyncCalls, "真人纯冷却非终点拍 BladeSkill 不应发起属性同步")
    assert.is_true(lenCalls <= 2, "刀长重算只随整秒 HUD 刷新发生而非每拍重算，实际 " .. tostring(lenCalls))
    assert.is_true(hudCalls >= 1 and hudCalls <= 2, "1 秒左右窗口内整秒变化应推送 1 次 HUD，实际 " .. tostring(hudCalls))
  end)
end)
