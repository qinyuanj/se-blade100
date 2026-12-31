local Stats = require("common.kernel.api").Stats
local BladeSkillMath = require("common.kernel.api").BladeSkillMath
local ClientInit = require("client.app.api").Bootstrap
local RelayoutEnv = require("tests.support.relayout_test_env")
local MemoryWorldFxAdapter = require("tests.support.memory_world_fx_adapter")

describe("评审修复 教学信号隔离与单一计数源", function()
  it("教学信号深拷贝隔离输入负载、订阅回调与外部读取对跳过决策的影响", function()
    local fx = RelayoutEnv.make_relayout_env({ sw = 1920, sh = 1080, localUserId = "p1" })
    local renderer = ClientInit.start({ env = fx.env, isStudio = false })
    local sig = renderer.hud.signals.tutorial

    local received = nil
    sig:subscribe(function(v)
      if type(v) == "table" then
        received = v
      end
    end)
    local payload = {
      kind = "tutorial_progress",
      active = true,
      canSkip = true,
      step = "combat",
      protectionRemain = 5.0,
      target = { id = "t1", x = 10.0, z = 10.0 },
      skillHint = { kind = "expand", text = "接近目标提示扩张" },
    }
    fx.stateSignal:Fire(payload)

    assert.is_not_nil(sig:now(), "教学进度消息应写入教学信号")
    if received then
      received.active = false
      received.target.id = "mutated_in_subscribe"
    end
    local externalNow = sig:now()
    externalNow.active = false
    externalNow.target.id = "mutated_via_now"
    payload.active = false
    payload.target.id = "mutated_input"
    assert.is_true(sig:now().active == true, "外部改写不得污染信号当前状态")
    assert.are.equal("t1", sig:now().target.id, "嵌套目标表必须深拷贝隔离")
    assert.are.equal("接近目标提示扩张", sig:now().skillHint.text)
    local ok, reason = renderer.hud:request_skip_tutorial()
    assert.is_true(ok, "订阅者与读取者改写信号后不应拒绝有效跳过请求：" .. tostring(reason))
    if renderer.destroy then
      renderer:destroy()
    end
  end)

  it("刀阵计数函数与纯刀阵算法共用同一实现且缺刀数上限时不报错", function()
    local partial = { blades = { 20, 0 }, stats = {} }
    assert.are.equal(0, Stats.count_alive_blades(partial))
    local full = { blades = { 20, 0, 5 }, stats = { bladeCount = 3 } }
    assert.are.equal(BladeSkillMath.count_alive_blades(full), Stats.count_alive_blades(full))
    assert.are.equal(2, Stats.count_alive_blades(full))
  end)

  it("测试适配器不保留无消费者的受击血条读取方法", function()
    local adapter = MemoryWorldFxAdapter.new({})
    assert.is_nil(adapter.get_damaged_bars)
  end)
end)
