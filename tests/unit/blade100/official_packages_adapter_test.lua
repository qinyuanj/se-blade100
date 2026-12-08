-- 官方包适配层集成测试：基于 FakeSeEnv 零修改加载真实 attr_rule 与 official_ai_feature 源码
local Config = require("common.kernel.api").Config
local Stats = require("common.kernel.api").Stats
local SeHost = require("server.app.api").SeHost
local FakeSeEnv = require("tests.support.fake_se_env")

describe("se_host official packages adapter (real attr_rule & official_ai_feature)", function()
  local env
  local restoreGlobals
  local attrRuleApi
  local officialAiApi

  before_each(function()
    env = FakeSeEnv.create()
    restoreGlobals = env.install_globals()
    attrRuleApi = require("server.packages.attr_rule.api")
    officialAiApi = require("server.packages.official_ai_feature.api")
  end)

  after_each(function()
    if restoreGlobals then
      restoreGlobals()
      restoreGlobals = nil
    end
  end)

  it("真人玩家经 attr_rule 投影 MaxHealth/Health/WalkSpeed 并自动回写 Controller，Bot/Dummy 不挂载 AttrUnit", function()
    local _, realChar = env.add_player(1001, "RealPlayer")
    local botUid = Config.BOT_USER_PREFIX .. "1"
    local _, botChar = env.add_player(botUid, "ArenaBot1")
    local dummyUid = Config.GM_DUMMY_PREFIX .. "1"
    local _, dummyChar = env.add_player(dummyUid, "Dummy1")

    local host = SeHost.create({
      game = env.game,
      Vector3 = env.Vector3,
      Color = env.Color,
      Color3 = env.Color3,
      Enums = env.Enums,
      RemoteEvent = env.RemoteEvent,
      attrRuleApi = attrRuleApi,
      officialAiApi = officialAiApi,
    })

    -- 遍历全档位 HP 与 Move（含第 9 档 400 跳变、减速 0.5x、眩晕 0）验证零误差
    for hpLv = 0, Config.SKILL_MAX_LEVEL do
      for moveLv = 0, Config.SKILL_MAX_LEVEL do
        local computed = Stats.compute(nil, { lv = 0, cnt = 0, spd = 0, len = 0, move = moveLv, hp = hpLv }, false)
        host.sync_player(1001, nil, {
          maxHealth = computed.maxHealth,
          health = computed.maxHealth,
          walkSpeed = computed.walkSpeed,
        })
        assert.are.equal(computed.maxHealth, realChar.Controller.MaxHealth)
        assert.are.equal(computed.maxHealth, realChar.Controller.Health)
        assert.is_true(math.abs(computed.walkSpeed - realChar.Controller.WalkSpeed) < 1e-6)
        assert.are.equal(computed.maxHealth, attrRuleApi.Funcs.GetAttr(realChar, "MaxHealth"))
        assert.is_true(math.abs(computed.walkSpeed - attrRuleApi.Funcs.GetAttr(realChar, "WalkSpeed")) < 1e-6)
      end
    end

    -- 减速与眩晕边界
    local slowed = Stats.compute(nil, { lv = 0, cnt = 0, spd = 0, len = 0, move = 5, hp = 9 }, true)
    host.sync_player(1001, nil, { maxHealth = slowed.maxHealth, health = 250, walkSpeed = slowed.walkSpeed })
    assert.are.equal(400, realChar.Controller.MaxHealth)
    assert.are.equal(250, realChar.Controller.Health)
    assert.is_true(math.abs(slowed.walkSpeed - realChar.Controller.WalkSpeed) < 1e-6)

    host.sync_player(1001, nil, { walkSpeed = 0 })
    assert.are.equal(0, realChar.Controller.WalkSpeed)
    assert.are.equal(0, attrRuleApi.Funcs.GetAttr(realChar, "WalkSpeed"))

    -- 仅真人挂载了 1 个 AttrUnit
    assert.is_not_nil(attrRuleApi.Funcs.GetAttrUnit(realChar))
    assert.are.equal(1, env.get_create_asset_count())

    -- Bot 与 Dummy 直接写 Controller，绝不创建 AttrUnit
    host.sync_player(botUid, nil, { maxHealth = 220, health = 180, walkSpeed = 7.5 })
    host.sync_player(dummyUid, nil, { maxHealth = 300, health = 300, walkSpeed = 6.0 })
    assert.are.equal(220, botChar.Controller.MaxHealth)
    assert.are.equal(180, botChar.Controller.Health)
    assert.are.equal(7.5, botChar.Controller.WalkSpeed)
    assert.is_nil(attrRuleApi.Funcs.GetAttrUnit(botChar))
    assert.is_nil(attrRuleApi.Funcs.GetAttrUnit(dummyChar))
    assert.are.equal(1, env.get_create_asset_count())
  end)

  it("attr_rule 投影失败时不缓存脏值、按错误变化去重记录诊断，恢复后自动重试成功并清诊断", function()
    local _, realChar = env.add_player(1002, "RetryPlayer")
    local logs = {}
    env.set_fail_create_asset(true)

    local host = SeHost.create({
      game = env.game,
      Vector3 = env.Vector3,
      Color = env.Color,
      Color3 = env.Color3,
      Enums = env.Enums,
      RemoteEvent = env.RemoteEvent,
      attrRuleApi = attrRuleApi,
      officialAiApi = officialAiApi,
      logger = function(msg) logs[#logs + 1] = msg end,
    })

    -- 连续两次失败：日志仅记一次（按错误变化去重）
    host.sync_player(1002, nil, { maxHealth = 190 })
    host.sync_player(1002, nil, { maxHealth = 190 })
    assert.are.equal(1, #logs)
    assert.is_not_nil(logs[1]:find("SetAttrComponent failed", 1, true))
    assert.are.equal(100, realChar.Controller.MaxHealth)

    -- 恢复后再次同步同一数值：因失败时未写缓存，自动重试并成功
    env.set_fail_create_asset(false)
    host.sync_player(1002, nil, { maxHealth = 190 })
    assert.are.equal(190, realChar.Controller.MaxHealth)
    assert.are.equal(190, attrRuleApi.Funcs.GetAttr(realChar, "MaxHealth"))
  end)

  it("official_ai_feature 无协程原语接管 Jump/StopMove，且假死复活校准清除残留阻塞态", function()
    local botUid = Config.BOT_USER_PREFIX .. "2"
    local _, botChar = env.add_player(botUid, "ArenaBot2")
    local BehaviorRuntime = require("server.packages.official_ai_feature.behavior_runtime")

    local host = SeHost.create({
      game = env.game,
      Vector3 = env.Vector3,
      Color = env.Color,
      Color3 = env.Color3,
      Enums = env.Enums,
      RemoteEvent = env.RemoteEvent,
      attrRuleApi = attrRuleApi,
      officialAiApi = officialAiApi,
    })

    -- Jump 经 official_ai_feature.Funcs.Jump 执行
    host.jump_player(botUid)
    assert.are.equal(1, botChar.Controller._jumpCalls())

    -- 非零移动走 ctrl:Move 直调，零向量停步走 Funcs.StopMove(char, 0)
    host.move_player(botUid, 1, 0)
    assert.are.equal(1, #botChar.Controller._moveCalls)
    assert.are.equal(1, botChar.Controller._moveCalls[1].x)

    host.move_player(botUid, 0, 0)
    assert.are.equal(2, #botChar.Controller._moveCalls)
    assert.are.equal(0, botChar.Controller._moveCalls[2].x)
    assert.are.equal(0, botChar.Controller._moveCalls[2].z)

    -- 模拟 Bot 处于 StopMove(5s) 阻塞态后假死（Visible=false）再复活（Visible=true）
    env.set_time(10.0)
    officialAiApi.Funcs.StopMove(botChar, 5.0)
    assert.is_true(BehaviorRuntime.isMoveBlocked(botChar))

    host.sync_player(botUid, nil, { visible = false })
    env.set_time(11.0)
    assert.is_true(BehaviorRuntime.isMoveBlocked(botChar))

    host.sync_player(botUid, nil, { visible = true })
    assert.is_false(BehaviorRuntime.isMoveBlocked(botChar))
  end)

  it("固定输入下接入官方包门面与纯直接写入行为完全等价", function()
    local _, charWithPkg = env.add_player(2001, "WithPkg")
    local _, charDirect = env.add_player(2002, "Direct")

    local hostWithPkg = SeHost.create({
      game = env.game,
      Vector3 = env.Vector3,
      Color = env.Color,
      Color3 = env.Color3,
      Enums = env.Enums,
      RemoteEvent = env.RemoteEvent,
      attrRuleApi = attrRuleApi,
      officialAiApi = officialAiApi,
    })
    local hostDirect = SeHost.create({
      game = env.game,
      Vector3 = env.Vector3,
      Color = env.Color,
      Color3 = env.Color3,
      Enums = env.Enums,
      RemoteEvent = env.RemoteEvent,
      attrRuleApi = false,
      officialAiApi = false,
    })

    local steps = {
      { maxHealth = 130, health = 130, walkSpeed = 6.6 },
      { maxHealth = 220, health = 180, walkSpeed = 3.9 },
      { maxHealth = 400, health = 400, walkSpeed = 0.0 },
      { maxHealth = 400, health = 350, walkSpeed = 9.0 },
    }
    for i = 1, #steps do
      hostWithPkg.sync_player(2001, nil, steps[i])
      hostDirect.sync_player(2002, nil, steps[i])
      assert.are.equal(charDirect.Controller.MaxHealth, charWithPkg.Controller.MaxHealth)
      assert.are.equal(charDirect.Controller.Health, charWithPkg.Controller.Health)
      assert.are.equal(charDirect.Controller.WalkSpeed, charWithPkg.Controller.WalkSpeed)
    end

    hostWithPkg.jump_player(2001)
    hostDirect.jump_player(2002)
    assert.are.equal(charDirect.Controller._jumpCalls(), charWithPkg.Controller._jumpCalls())
  end)
end)
