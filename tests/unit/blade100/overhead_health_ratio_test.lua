local Config = require("common.kernel.api").Config
local Protocol = require("common.protocol.api").Protocol
local WorldAdapter = require("client.world_fx.api").WorldAdapter
local BladeRenderer = require("client.world_fx.blade_renderer")
local Host = require("server.app.host")
local HostTestEnv = require("tests.support.host_test_env")

local ATTRS = Config.ATTRS
local HEALTH = ATTRS.HEALTH
local MAX_HEALTH = ATTRS.MAX_HEALTH
local HEALTH_RATIO = ATTRS.HEALTH_RATIO or "B_HealthRatio"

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

local function make_health_unit(hp, maxHp, failSignalKey)
  local raw = {
    [HEALTH] = hp,
    [MAX_HEALTH] = maxHp,
    [HEALTH_RATIO] = (maxHp and maxHp > 0) and (hp / maxHp) or 0,
    [ATTRS.STATE] = Config.PLAYER_STATE.ALIVE,
    [ATTRS.LIFE_ID] = 1,
  }
  local signals = {}
  local readKeys = {}
  local unit = {
    Name = "HealthUnit",
    Parent = true,
    Controller = {},
  }
  function unit:GetAttribute(key)
    readKeys[#readKeys + 1] = key
    return raw[key]
  end
  function unit:SetAttribute(key, value)
    local prev = raw[key]
    raw[key] = value
    -- 模拟 SE 仅在值变化时产生属性变更通知。
    if prev ~= value then
      local sig = signals[key]
      if sig then
        sig:Fire(value)
      end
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
  return unit, raw, signals, readKeys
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

local function make_renderer_with_attrs(attrs)
  local nowClock = 100.0
  local snap = { userId = "t1", x = 5.0, y = 2.0, z = 0.0, attrs = attrs }
  local syncCalls = {}
  local removeCount = 0
  local renderer = BladeRenderer.new({
    world = {
      get_local_user_id = function() return "p1" end,
      get_server_time = function() return nowClock end,
      get_local_position = function() return 0.0, 2.0, 0.0 end,
      get_player_render_inputs = function() return { snap } end,
      get_player_attrs = function(uid) return uid == "t1" and attrs or nil end,
    },
    visuals = {
      sync_damaged_bar = function(uid, ratio, opacity)
        syncCalls[#syncCalls + 1] = { uid = uid, ratio = ratio, opacity = opacity }
      end,
      remove_damaged_bar = function()
        removeCount = removeCount + 1
      end,
    },
  })
  return renderer, syncCalls, function() return removeCount end, function(t) nowClock = t end, snap
end

describe("ADR-0005 单一生命比例属性 B_HealthRatio", function()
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

  it("pack_player_attrs 同源计算 B_HealthRatio 且上限无效时为 0，保留 hp/maxHp", function()
    local pState = {
      userId = "p1",
      name = "P1",
      health = 70,
      lifeId = 3,
      anchor = { anchorTime = 0.0, anchorTheta = 0.0 },
      blades = {},
      stats = { bladeCount = 0, maxHealth = 100 },
    }
    local attrs = Protocol.pack_player_attrs(pState, 1.0)
    assert.are.equal(70, attrs[HEALTH])
    assert.are.equal(100, attrs[MAX_HEALTH])
    assert.are.equal(0.7, attrs[HEALTH_RATIO], 1e-9)
    assert.is_nil(attrs["B_HealthVer"], "不再依赖 B_HealthVer 版本配对键")

    pState.stats.maxHealth = 0
    pState.health = 0
    local zeroMaxAttrs = Protocol.pack_player_attrs(pState, 1.0)
    assert.are.equal(0, zeroMaxAttrs[HEALTH_RATIO])
  end)

  it("服务端 sync_player 只写变化的 B_HealthRatio，不重写未变化的 B_MaxHealth", function()
    local env, drv = HostTestEnv.create({ isStudio = false })
    local _, char = drv.add_player("p1", "P1")
    local started = Host.start(env, { aiEnabled = false, targetPopulation = 0, maxBots = 0 })
    local writes = {}
    local writtenValues = {}
    local rawSet = char.SetAttribute
    char.SetAttribute = function(self, key, value)
      writtenValues[key] = value
      if key == HEALTH or key == MAX_HEALTH or key == HEALTH_RATIO then
        writes[#writes + 1] = key
      end
      return rawSet(self, key, value)
    end
    started.host.world.sync_player("p1", {
      [HEALTH] = 80,
      [MAX_HEALTH] = 100,
      [HEALTH_RATIO] = 0.8,
    }, nil)
    assert.are.equal(0.8, writtenValues[HEALTH_RATIO])

    writes = {}
    started.host.world.sync_player("p1", {
      [HEALTH] = 80,
      [MAX_HEALTH] = 100,
      [HEALTH_RATIO] = 0.8,
    }, nil)
    assert.are.same({}, writes, "同值不重复写血条相关属性")

    started.host.world.sync_player("p1", {
      [HEALTH] = 70,
      [MAX_HEALTH] = 100,
      [HEALTH_RATIO] = 0.7,
    }, nil)
    local writeCounts = {}
    for _, key in ipairs(writes) do writeCounts[key] = (writeCounts[key] or 0) + 1 end
    assert.are.equal(1, writeCounts[HEALTH])
    assert.are.equal(1, writeCounts[HEALTH_RATIO])
    assert.is_nil(writeCounts[MAX_HEALTH], "上限未变时不重写 B_MaxHealth")
    assert.are.equal(0.7, writtenValues[HEALTH_RATIO])
    started:stop()
  end)

  it("上限恒定 100 不通知时仅 B_HealthRatio 连续两拍 0.8→0.7→0.6 依次驱动血条", function()
    local unit = make_health_unit(80, 100)
    local adapter = track(make_world_adapter(unit))
    local view = adapter.world.get_player_attrs("p1")
    assert.are.equal(0.8, view[HEALTH_RATIO])
    local renderer, syncCalls = make_renderer_with_attrs(view)
    renderer:on_combat_fx({ type = "player_hit", victimId = "t1", attackerId = "u2", lifeId = 1, damage = 10 }, 100.0, true, false, 0.033)

    for _, step in ipairs({ { 80, 0.8 }, { 70, 0.7 }, { 60, 0.6 } }) do
      unit:SetAttribute(HEALTH, step[1])
      unit:SetAttribute(HEALTH_RATIO, step[2])
      assert.are.equal(step[2], view[HEALTH_RATIO])
      renderer:on_frame()
    end
    assert.are.equal(3, #syncCalls)
    assert.are.equal(0.8, syncCalls[1].ratio, 1e-9)
    assert.are.equal(0.7, syncCalls[2].ratio, 1e-9)
    assert.are.equal(0.6, syncCalls[3].ratio, 1e-9)
  end)

  it("B_HealthRatio 回调 value=nil 只回读该键 GetAttribute，不回读双键", function()
    local unit, raw, signals, readKeys = make_health_unit(80, 100)
    local adapter = track(make_world_adapter(unit))
    local view = adapter.world.get_player_attrs("p1")
    assert.are.equal(0.8, view[HEALTH_RATIO])

    raw[HEALTH_RATIO] = 0.55
    for i = #readKeys, 1, -1 do readKeys[i] = nil end
    signals[HEALTH_RATIO]:Fire(nil)
    assert.are.equal(0.55, view[HEALTH_RATIO])
    assert.are.same({ HEALTH_RATIO }, readKeys, "value=nil 仅回读 B_HealthRatio 自身")
  end)

  it("部分订阅回退路径与渲染层对非法比例隐藏并保留计时恢复", function()
    local partialUnit = make_health_unit(80, 100, MAX_HEALTH)
    local partialAdapter = track(make_world_adapter(partialUnit))
    local partialView = partialAdapter.world.get_player_attrs("p1")
    assert.are.equal(0.8, partialView[HEALTH_RATIO])
    partialUnit:SetAttribute(HEALTH_RATIO, 0.65)
    partialView = partialAdapter.world.get_player_attrs("p1")
    assert.are.equal(0.65, partialView[HEALTH_RATIO], "回退路径每帧直接读取最新 B_HealthRatio")

    local attrs = {
      [ATTRS.STATE] = Config.PLAYER_STATE.ALIVE,
      [ATTRS.LIFE_ID] = 1,
      [HEALTH_RATIO] = 0.65,
    }
    local renderer, syncCalls, getRemoveCount, setNow = make_renderer_with_attrs(attrs)
    renderer:on_combat_fx({ type = "player_hit", victimId = "t1", attackerId = "u2", lifeId = 1, damage = 10 }, 100.0, true, false, 0.033)
    renderer:on_frame()
    assert.are.equal(1, #syncCalls)

    attrs[HEALTH_RATIO] = 1.5
    setNow(100.2)
    renderer:on_frame()
    assert.is_true(getRemoveCount() >= 1, "比例超出 0..1 合法区间时隐藏血条")

    attrs[HEALTH_RATIO] = nil
    setNow(100.4)
    renderer:on_frame()
    assert.are.equal(1, #syncCalls, "比例缺失时不按旧比例或 hp/max 兜底绘制")

    attrs[HEALTH_RATIO] = 0.45
    setNow(100.6)
    renderer:on_frame()
    assert.are.equal(2, #syncCalls)
    assert.are.equal(0.45, syncCalls[2].ratio, 1e-9)
  end)

  it("重放旧命 lifeId 受击事件不改当前命血条比例与计时", function()
    local attrs = {
      [ATTRS.STATE] = Config.PLAYER_STATE.ALIVE,
      [ATTRS.LIFE_ID] = 2,
      [HEALTH_RATIO] = 0.8,
    }
    local renderer, syncCalls, _, setNow = make_renderer_with_attrs(attrs)
    renderer:on_combat_fx({ type = "player_hit", victimId = "t1", attackerId = "u2", lifeId = 2, damage = 10 }, 100.0, true, false, 0.033)
    setNow(101.0)
    renderer:on_combat_fx({ type = "player_hit", victimId = "t1", attackerId = "p1", lifeId = 1, damage = 10 }, 101.0, true, false, 0.033)
    renderer:on_frame()
    assert.are.equal(1, #syncCalls)
    assert.are.equal(0.8, syncCalls[1].ratio, 1e-9)
  end)
end)
