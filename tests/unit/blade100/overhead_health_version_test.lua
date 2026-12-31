local Config = require("common.kernel.api").Config
local WorldAdapter = require("client.world_fx.api").WorldAdapter
local Host = require("server.app.host")
local HostTestEnv = require("tests.support.host_test_env")

local ATTRS = Config.ATTRS
local HEALTH = ATTRS.HEALTH
local MAX_HEALTH = ATTRS.MAX_HEALTH
local HEALTH_VER = ATTRS.HEALTH_VER

local function make_signal()
  local conns = {}
  return {
    Connect = function(_, fn)
      local rec = { fn = fn, active = true }
      conns[#conns + 1] = rec
      return {
        Disconnect = function()
          rec.active = false
        end,
      }
    end,
    Fire = function(_, value)
      local snapshot = {}
      for i = 1, #conns do
        snapshot[i] = conns[i]
      end
      for i = 1, #snapshot do
        if snapshot[i].active then
          snapshot[i].fn(value)
        end
      end
    end,
  }
end

local function make_health_unit(hp, maxHp, ver, failSignalKey)
  local raw = {
    [HEALTH] = hp,
    [MAX_HEALTH] = maxHp,
    [HEALTH_VER] = ver,
    [ATTRS.STATE] = Config.PLAYER_STATE.ALIVE,
    [ATTRS.LIFE_ID] = 1,
  }
  local signals = {}
  local unit = {
    Name = "HealthUnit",
    Parent = true,
    Controller = {},
  }
  function unit:GetAttribute(key)
    return raw[key]
  end
  function unit:SetAttribute(key, value)
    raw[key] = value
    local sig = signals[key]
    if sig then
      sig:Fire(value)
    end
  end
  function unit:GetAttributeChangedSignal(key)
    if key == failSignalKey then
      return nil
    end
    if not signals[key] then
      signals[key] = make_signal()
    end
    return signals[key]
  end
  function unit:GetAttributes()
    return {}
  end
  return unit, raw, signals
end

local function make_world_adapter(unit)
  local char = unit
  local player = { UserId = "p1", Character = char }
  local players = {
    LocalPlayer = player,
    GetPlayers = function()
      return { player }
    end,
    GetPlayerByUserId = function(_, uid)
      return uid == "p1" and player or nil
    end,
  }
  local worldService = {
    GetChildren = function()
      return {}
    end,
    FindFirstChild = function()
      return nil
    end,
  }
  local adapter = WorldAdapter.new({
    env = {
      game = {
        GetService = function(_, name)
          if name == "Players" then
            return players
          elseif name == "World" then
            return worldService
          end
          return nil
        end,
      },
      Enums = { DisplayDistanceType = { None = 0 }, HpBarShowMode = { None = 0 } },
    },
    isStudio = false,
  })
  return adapter
end

describe("ADR-0005 生命三元组版本配对提交", function()
  local adapters = {}

  after_each(function()
    for i = #adapters, 1, -1 do
      adapters[i]:destroy()
      adapters[i] = nil
    end
  end)

  local function track(adapter)
    adapters[#adapters + 1] = adapter
    return adapter
  end

  it("服务端每次版本变化同拍全量写入 B_Health、B_MaxHealth 最后写版本", function()
    local env, drv = HostTestEnv.create({ isStudio = false })
    local _, char = drv.add_player("p1", "P1")
    local started = Host.start(env, { aiEnabled = false, targetPopulation = 0, maxBots = 0 })
    local writes = {}
    local rawSet = char.SetAttribute
    char.SetAttribute = function(self, key, value)
      if key == HEALTH or key == MAX_HEALTH or key == HEALTH_VER then
        writes[#writes + 1] = key
      end
      return rawSet(self, key, value)
    end
    started.host.world.sync_player("p1", {
      [HEALTH] = 80,
      [MAX_HEALTH] = 100,
      [HEALTH_VER] = 10,
    }, nil)
    assert.are.same({ HEALTH, MAX_HEALTH, HEALTH_VER }, writes)
    writes = {}
    started.host.world.sync_player("p1", {
      [HEALTH] = 85,
      [MAX_HEALTH] = 100,
      [HEALTH_VER] = 11,
    }, nil)
    assert.are.same({ HEALTH, MAX_HEALTH, HEALTH_VER }, writes, "上限未变化也必须随版本重写")
    started:stop()
  end)

  it("迟到旧命 max=200 先到后当前命治疗 85/100 只提交同批三元组并可持续更新", function()
    local unit, _, signals = make_health_unit(80, 100, 10)
    local adapter = track(make_world_adapter(unit))
    local view = adapter.world.get_player_attrs("p1")
    assert.are.equal(80, view[HEALTH])
    assert.are.equal(100, view[MAX_HEALTH])

    unit:SetAttribute(MAX_HEALTH, 200)
    assert.are.equal(100, view[MAX_HEALTH], "无新版本时迟到旧上限不得改写已提交比例")

    unit:SetAttribute(HEALTH, 85)
    assert.are.equal(80, view[HEALTH], "单个 hp 回调不得绕过版本直接推给渲染")
    unit:SetAttribute(MAX_HEALTH, 100)
    unit:SetAttribute(HEALTH_VER, 11)
    assert.are.equal(85, view[HEALTH])
    assert.are.equal(100, view[MAX_HEALTH])

    unit:SetAttribute(HEALTH, 90)
    unit:SetAttribute(MAX_HEALTH, 100)
    unit:SetAttribute(HEALTH_VER, 12)
    assert.are.equal(90, view[HEALTH])
    assert.are.equal(100, view[MAX_HEALTH])
    assert.is_not_nil(signals)
  end)

  it("版本信号先到或 value=nil 时按缺失键回读并等待同批双键齐整", function()
    local unit, raw, signals = make_health_unit(80, 100, 10)
    local adapter = track(make_world_adapter(unit))
    local view = adapter.world.get_player_attrs("p1")
    assert.are.equal(80, view[HEALTH])

    signals[HEALTH_VER]:Fire(11)
    assert.are.equal(80, view[HEALTH], "版本先到但本批双键未齐前不得提交旧读回值")
    signals[HEALTH]:Fire(70)
    assert.are.equal(80, view[HEALTH])
    signals[MAX_HEALTH]:Fire(140)
    assert.are.equal(70, view[HEALTH])
    assert.are.equal(140, view[MAX_HEALTH])

    raw[HEALTH] = 66
    raw[MAX_HEALTH] = 110
    raw[HEALTH_VER] = 12
    signals[HEALTH]:Fire(nil)
    signals[MAX_HEALTH]:Fire(nil)
    signals[HEALTH_VER]:Fire(nil)
    assert.are.equal(66, view[HEALTH], "value=nil 回调须回读自身 GetAttribute 不得冻结")
    assert.are.equal(110, view[MAX_HEALTH])
  end)

  it("部分订阅回退路径与初始无版本快照都经过版本门控", function()
    local partialUnit = make_health_unit(80, 100, 5, MAX_HEALTH)
    local partialAdapter = track(make_world_adapter(partialUnit))
    local partialView = partialAdapter.world.get_player_attrs("p1")
    assert.are.equal(80, partialView[HEALTH])

    partialUnit:SetAttribute(HEALTH, 50)
    partialUnit:SetAttribute(MAX_HEALTH, 200)
    partialView = partialAdapter.world.get_player_attrs("p1")
    assert.are.equal(80, partialView[HEALTH], "回退读取不得在无新版本时直接覆盖生命")
    assert.are.equal(100, partialView[MAX_HEALTH])

    partialUnit:SetAttribute(HEALTH, 85)
    partialUnit:SetAttribute(MAX_HEALTH, 100)
    partialUnit:SetAttribute(HEALTH_VER, 6)
    partialView = partialAdapter.world.get_player_attrs("p1")
    assert.are.equal(85, partialView[HEALTH])
    assert.are.equal(100, partialView[MAX_HEALTH])

    local unversioned = make_health_unit(20, 100, nil)
    local freshAdapter = track(make_world_adapter(unversioned))
    local freshView = freshAdapter.world.get_player_attrs("p1")
    assert.is_nil(freshView[HEALTH], "初始版本未就绪前不得直接展示原始生命比例")
    unversioned:SetAttribute(HEALTH, 80)
    unversioned:SetAttribute(MAX_HEALTH, 100)
    unversioned:SetAttribute(HEALTH_VER, 1)
    freshView = freshAdapter.world.get_player_attrs("p1")
    assert.are.equal(80, freshView[HEALTH])
    assert.are.equal(100, freshView[MAX_HEALTH])
  end)
end)
