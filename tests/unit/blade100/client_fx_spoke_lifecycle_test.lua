local Config = require("common.kernel.api").Config
local Spoke = require("common.packages.spoke.api")
local WorldFxApi = require("client.world_fx.api")
local WorldAdapter = WorldFxApi.WorldAdapter
local BladeRenderer = WorldFxApi.BladeRenderer
local FxPlayer = WorldFxApi.FxPlayer

local function make_vec3(x, y, z)
  return { x = x, y = y, z = z }
end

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
    Fire = function(_, ...)
      for i = 1, #conns do
        if conns[i].active then
          conns[i].fn(...)
        end
      end
    end,
  }
end

local function make_char(name, x, y, z, initialAttrs, parentObj)
  local pos = make_vec3(x or 0, y or 2, z or 0)
  local attrs = {}
  local controllerRaw = {
    DisplayDistanceType = 1,
    HPBarShowMode = 2,
    failHpBarWriteCount = 0,
  }
  local controller = setmetatable({}, {
    __index = controllerRaw,
    __newindex = function(_, key, value)
      if key == "HPBarShowMode" and controllerRaw.failHpBarWriteCount > 0 then
        controllerRaw.failHpBarWriteCount = controllerRaw.failHpBarWriteCount - 1
        return
      end
      controllerRaw[key] = value
    end,
  })
  for k, v in pairs(initialAttrs or {}) do
    attrs[k] = v
  end
  local attrSignals = {}
  local char = {
    Name = name or "Char",
    Parent = parentObj,
    destroyed = false,
    Controller = controller,
    GetPosition = function()
      return pos
    end,
    SetPos = function(nx, ny, nz)
      pos = make_vec3(nx, ny, nz)
    end,
    GetAttribute = function(_, key)
      return attrs[key]
    end,
    SetAttribute = function(_, key, val)
      attrs[key] = val
      local sig = attrSignals[key]
      if sig then
        sig:Fire(val)
      end
    end,
    GetAttributeChangedSignal = function(_, key)
      local sig = attrSignals[key]
      if not sig then
        sig = make_signal()
        attrSignals[key] = sig
      end
      return sig
    end,
    EnableFresnelEffect = function() end,
    _controller = controllerRaw,
  }
  return char
end

local function make_harness(eventGate)
  local now = 10.0
  local createdUnits = {}
  local players = {}
  local botUnits = {}
  local dummyUnits = {}
  local playerRemoving = make_signal()
  local worldChildAdded = make_signal()
  local worldChildRemoved = make_signal()
  local botChildAdded = make_signal()
  local botChildRemoved = make_signal()
  local dummyChildAdded = make_signal()
  local dummyChildRemoved = make_signal()
  local harness = {}

  local World
  local botContainer = {
    Name = Config.BOT_CONTAINER_NAME,
    Parent = nil,
    ChildAdded = botChildAdded,
    ChildRemoved = botChildRemoved,
    GetChildren = function()
      return botUnits
    end,
  }
  local gmDummyContainer = {
    Name = Config.GM_DUMMY_CONTAINER_NAME,
    Parent = nil,
    ChildAdded = dummyChildAdded,
    ChildRemoved = dummyChildRemoved,
    GetChildren = function()
      return dummyUnits
    end,
  }

  World = {
    Name = "World",
    ChildAdded = worldChildAdded,
    ChildRemoved = worldChildRemoved,
    GetServerTime = function()
      return now
    end,
    FindFirstChild = function(_, name)
      if name == Config.BOT_CONTAINER_NAME then
        return botContainer
      end
      if name == Config.GM_DUMMY_CONTAINER_NAME then
        return gmDummyContainer
      end
      return nil
    end,
    GetChildren = function()
      return { botContainer, gmDummyContainer }
    end,
    CreateUnit = function(_, unitType, props)
      local raw = {
        unitType = unitType,
        props = props,
        Parent = (props and props.Parent ~= nil) and props.Parent or World,
        Visible = props and props.Visible or false,
        Duration = props and props.Duration or nil,
        ForceLoop = props and props.ForceLoop or false,
        Scale = props and props.Scale or nil,
        EffectBindData = nil,
        bindCalls = {},
        positions = {},
        restarts = 0,
        destroyCount = 0,
        destroyed = false,
      }
      local unit = setmetatable({
        PivotTo = function() end,
        SetPosition = function(_, pos)
          raw.positions[#raw.positions + 1] = pos
          raw.Position = pos
        end,
        SetBindData = function(_, target, socket, offset, bindType)
          local bd = { target = target, socket = socket, offset = offset, bindType = bindType }
          raw.bindCalls[#raw.bindCalls + 1] = bd
          raw.EffectBindData = bd
        end,
        Restart = function()
          raw.restarts = raw.restarts + 1
        end,
        Play = function() end,
        Stop = function() end,
        SetVolume = function(_, v)
          raw.Volume = v
        end,
        Destroy = function()
          raw.destroyCount = raw.destroyCount + 1
          raw.destroyed = true
          raw.Parent = nil
        end,
        _raw = raw,
      }, {
        __index = raw,
        __newindex = function(_, k, v)
          raw[k] = v
        end,
      })
      createdUnits[#createdUnits + 1] = unit
      return unit
    end,
  }
  botContainer.Parent = World
  gmDummyContainer.Parent = World

  local Players = {
    LocalPlayer = nil,
    PlayerRemoving = playerRemoving,
    GetPlayers = function()
      return players
    end,
    GetPlayerByUserId = function(_, uid)
      for i = 1, #players do
        if players[i].UserId == uid then
          return players[i]
        end
      end
      return nil
    end,
  }

  local env = {
    game = {
      GetService = function(_, name)
        if name == "World" then return World end
        if name == "Players" then return Players end
        return nil
      end,
    },
    Vector3 = { New = make_vec3 },
    CFrame = {
      New = function(v) return { pos = v } end,
      LookAlong = function(p, d) return { pos = p, dir = d } end,
      FromEulerAnglesXYZ = function(rx, ry, rz) return { rot = { x = rx, y = ry, z = rz } } end,
    },
    Color3 = { FromRGB = function(r, g, b) return { r = r, g = g, b = b } end },
    Enums = {
      EffectBindType = { POS = 1, POS_ROT = 3, POS_SCALE = 5, ALL = 7 },
      DisplayDistanceType = { None = 0 },
      HpBarShowMode = { None = 0 },
    },
  }

  local capturedTree = nil
  local injectedSpoke = setmetatable({
    SpokeTree = {
      spawn = function(name, root, services)
        local tree = Spoke.SpokeTree.spawn_manual(name, root, services)
        capturedTree = tree
        return tree
      end,
    },
  }, { __index = Spoke })

  local adapter = WorldAdapter.new({ env = env, isStudio = true, spoke = injectedSpoke, eventGate = eventGate })
  local renderer = BladeRenderer.new(adapter, eventGate and { eventGate = eventGate } or nil)
  local fxPlayer = FxPlayer.new(adapter, eventGate)

  local function get_fx_dock(dockName)
    if not capturedTree or not capturedTree.main then
      return nil
    end
    local children = capturedTree.main:_get_children()
    for i = 1, #children do
      if children[i].name == dockName then
        return children[i]
      end
    end
    return nil
  end

  local function active_fx_epoch_counts()
    local followedDock = get_fx_dock("FollowedFx")
    local worldDock = get_fx_dock("WorldFx")
    assert.is_not_nil(followedDock, "ClientHostTree 须包含 FollowedFx Dock")
    assert.is_not_nil(worldDock, "ClientHostTree 须包含 WorldFx Dock")
    local fCount = followedDock and #followedDock:_get_children() or 0
    local wCount = worldDock and #worldDock:_get_children() or 0
    if followedDock then
      assert.are.equal(followedDock._live_count, fCount)
    end
    if worldDock then
      assert.are.equal(worldDock._live_count, wCount)
    end
    return fCount, wCount, fCount + wCount
  end

  local function get_effect_units(effectIdFilter)
    local out = {}
    for i = 1, #createdUnits do
      local u = createdUnits[i]
      if u._raw.unitType == "EffectUnit" then
        if effectIdFilter == nil or u._raw.props.EffectId == effectIdFilter then
          out[#out + 1] = u
        end
      end
    end
    return out
  end

  local function count_alive_effect_units()
    local alive = 0
    for i = 1, #createdUnits do
      local u = createdUnits[i]
      if u._raw.unitType == "EffectUnit" then
        if not u._raw.destroyed then
          alive = alive + 1
        else
          assert.is_false(u._raw.Visible, "已销毁 EffectUnit 须先置 Visible=false")
          assert.is_nil(u._raw.EffectBindData, "已销毁 EffectUnit 须先解绑 EffectBindData=nil")
        end
      end
    end
    return alive
  end

  local function assert_zero_leak(label)
    local fCount, wCount, totalEpochs = active_fx_epoch_counts()
    local aliveFx = count_alive_effect_units()
    assert.are.equal(0, totalEpochs, (label or "terminal") .. ": spoke 活跃特效 Epoch 须为 0 (followed=" .. fCount .. ", world=" .. wCount .. ")")
    assert.are.equal(0, aliveFx, (label or "terminal") .. ": 未 Destroy 的 EffectUnit 须为 0")
    for _, u in ipairs(get_effect_units()) do
      assert.is_true(u._raw.destroyed, (label or "terminal") .. ": 每个 EffectUnit 都已被销毁")
      assert.are.equal(1, u._raw.destroyCount, (label or "terminal") .. ": 每个 EffectUnit 须严格只 Destroy 一次")
    end
  end

  local function step_frame(t)
    if t ~= nil then
      now = t
    end
    fxPlayer:begin_frame(now)
    renderer:on_frame()
  end

  local function add_player(uid, x, y, z, extraAttrs, isLocal)
    local attrs = {
      B_State = Config.PLAYER_STATE.ALIVE,
      B_AnchorTime = 0.0,
      B_AnchorTheta = 0.0,
      B_Omega = math.rad(75),
      B_Count = 0,
      B_Len = 2.5,
      B_Level = 1,
      B_Mask = 0,
    }
    for k, v in pairs(extraAttrs or {}) do
      attrs[k] = v
    end
    local char = make_char("Char_" .. tostring(uid), x, y, z, attrs, World)
    local player = { UserId = uid, Character = char }
    players[#players + 1] = player
    if isLocal then
      Players.LocalPlayer = player
    end
    return player, char
  end

  local function remove_player(player)
    for i = #players, 1, -1 do
      if players[i] == player then
        table.remove(players, i)
      end
    end
    playerRemoving:Fire(player)
  end

  local function add_bot(botId, x, y, z, extraAttrs)
    local attrs = {
      B_State = Config.PLAYER_STATE.ALIVE,
      B_IsBot = true,
      B_UnitId = botId,
      B_Count = 0,
      B_Mask = 0,
    }
    for k, v in pairs(extraAttrs or {}) do
      attrs[k] = v
    end
    local unit = make_char("Bot_" .. tostring(botId), x, y, z, attrs, botContainer)
    botUnits[#botUnits + 1] = unit
    harness.botSignals = harness.botSignals or {}
    harness.botSignals[botId] = botChildAdded
    return unit
  end

  local function remove_bot(unit)
    for i = #botUnits, 1, -1 do
      if botUnits[i] == unit then
        table.remove(botUnits, i)
      end
    end
    unit.Parent = nil
    botChildRemoved:Fire(unit)
  end

  local function add_gm_dummy(dummyId, x, y, z, extraAttrs)
    local attrs = {
      B_State = Config.PLAYER_STATE.ALIVE,
      B_IsDummy = true,
      B_DummyId = dummyId,
      B_Count = 0,
      B_Mask = 0,
    }
    for k, v in pairs(extraAttrs or {}) do
      attrs[k] = v
    end
    local unit = make_char(Config.GM_DUMMY_PREFIX .. tostring(dummyId), x, y, z, attrs, gmDummyContainer)
    dummyUnits[#dummyUnits + 1] = unit
    dummyChildAdded:Fire(unit)
    return unit
  end

  local function remove_gm_dummy(unit)
    for i = #dummyUnits, 1, -1 do
      if dummyUnits[i] == unit then
        table.remove(dummyUnits, i)
      end
    end
    unit.Parent = nil
    dummyChildRemoved:Fire(unit)
  end

  return {
    World = World,
    adapter = adapter,
    renderer = renderer,
    fxPlayer = fxPlayer,
    step_frame = step_frame,
    add_player = add_player,
    remove_player = remove_player,
    add_bot = add_bot,
    remove_bot = remove_bot,
    rediscover_bot = function(unit)
      botChildAdded:Fire(unit)
    end,
    add_gm_dummy = add_gm_dummy,
    remove_gm_dummy = remove_gm_dummy,
    get_effect_units = get_effect_units,
    active_fx_epoch_counts = active_fx_epoch_counts,
    count_alive_effect_units = count_alive_effect_units,
    assert_zero_leak = assert_zero_leak,
    set_time = function(t) now = t end,
    make_char = make_char,
  }
end

describe("客户端特效 spoke 生命周期（跟人特效与世界静态特效）", function()
  it("AI 蛋仔与假人被发现时关闭引擎原生头顶名称与血条", function()
    local h = make_harness()
    local botUnit = h.add_bot("__bot_1", 10, 2, 0, {})
    local dummyUnit = h.add_gm_dummy("__gm_dummy_1", 12, 2, 0, {})
    h.step_frame(10.0)

    assert.are.equal(0, botUnit.Controller.DisplayDistanceType)
    assert.are.equal(0, botUnit.Controller.HPBarShowMode)
    assert.are.equal(0, dummyUnit.Controller.DisplayDistanceType)
    assert.are.equal(0, dummyUnit.Controller.HPBarShowMode)

    h.adapter.destroy()
  end)

  it("原生头顶属性首轮写入失败后再次发现继续重试", function()
    local h = make_harness()
    local botUnit = h.add_bot("__bot_1", 10, 2, 0, {})
    local controller = botUnit._controller
    controller.failHpBarWriteCount = 1

    h.step_frame(10.0)
    assert.are.equal(0, controller.DisplayDistanceType)
    assert.are.equal(0, controller.HPBarShowMode, "再次发现同一单位须重试关闭血条")

    h.adapter.destroy()
  end)

  it("加速拖尾（1986）支持 >10s 续杯不断裂，采用 Parent+SetBindData(POS)+Duration=-1，到期后双指标归零", function()
    local h = make_harness()
    local _, char = h.add_player("p1", 0, 2, 0, { B_SpeedBoostEnd = 20.0 }, true)

    h.step_frame(10.0)
    local trails = h.get_effect_units("official://effect/1986")
    assert.are.equal(1, #trails)
    local u = trails[1]
    assert.are.equal(char, u._raw.Parent)
    assert.are.equal(-1.0, u._raw.props.Duration)
    assert.is_true(u._raw.props.ForceLoop)
    assert.are.equal(1, #u._raw.bindCalls)
    assert.are.equal(char, u._raw.bindCalls[1].target)
    assert.are.equal("", u._raw.bindCalls[1].socket)
    assert.is_near(0.5, u._raw.bindCalls[1].offset.y, 1e-6)
    assert.are.equal(1, u._raw.bindCalls[1].bindType)
    assert.is_near(1.0, u._raw.Scale.x, 1e-6)
    local f1, w1 = h.active_fx_epoch_counts()
    assert.are.equal(1, f1)
    assert.are.equal(0, w1)

    -- 续杯至 t=35.0，跨过 10s 门槛不提前消失、不重建
    char:SetAttribute(Config.ATTRS.SPEED_BOOST_END, 35.0)
    h.step_frame(24.0)
    assert.are.equal(1, #h.get_effect_units("official://effect/1986"))
    assert.is_false(u._raw.destroyed)

    -- 加速到期后立即卸载 spoke Epoch 并销毁 EffectUnit
    h.step_frame(35.1)
    assert.is_true(u._raw.destroyed)
    assert.are.equal(1, u._raw.destroyCount)
    h.assert_zero_leak("speed_boost_expired")
    h.adapter.destroy()
  end)

  it("无敌盾（3290）开盾与 1.2s 内续杯按配置偏移缩放跟人脉冲，续杯幂等替换旧单位，到期归零", function()
    local h = make_harness()
    local _, char = h.add_player("p1", 0, 2, 0, { B_InvulnerableEnd = 15.0 }, true)
    h.step_frame(10.0)

    h.fxPlayer:handle_event({
      type = "held_item_used",
      casterId = "p1",
      itemId = Config.HELD_ITEM.INVULNERABLE_SHIELD,
    })
    local shields = h.get_effect_units("official://effect/3290")
    assert.are.equal(1, #shields)
    local s1 = shields[1]
    assert.are.equal(char, s1._raw.Parent)
    assert.are.equal(-1.0, s1._raw.props.Duration)
    assert.is_false(s1._raw.props.ForceLoop)
    assert.are.equal(1, #s1._raw.bindCalls)
    assert.are.equal(char, s1._raw.bindCalls[1].target)
    assert.is_near(0.55, s1._raw.bindCalls[1].offset.y, 1e-6)
    assert.are.equal(1, s1._raw.bindCalls[1].bindType)
    assert.is_near(1.15, s1._raw.Scale.x, 1e-6)
    local f1 = h.active_fx_epoch_counts()
    assert.are.equal(1, f1)

    -- 0.5s 后续杯：旧护盾脉冲须立即解绑销毁，新脉冲接管同一 Dock 键
    h.step_frame(10.5)
    h.fxPlayer:handle_event({
      type = "held_item_used",
      casterId = "p1",
      itemId = Config.HELD_ITEM.INVULNERABLE_SHIELD,
    })
    shields = h.get_effect_units("official://effect/3290")
    assert.are.equal(2, #shields)
    local s2 = shields[2]
    assert.is_true(s1._raw.destroyed)
    assert.is_nil(s1._raw.EffectBindData)
    assert.is_false(s2._raw.destroyed)
    assert.are.equal(char, s2._raw.bindCalls[1].target)
    local f2 = h.active_fx_epoch_counts()
    assert.are.equal(1, f2)

    -- 1.2s 到期后彻底销毁归零
    h.step_frame(11.75)
    assert.is_true(s2._raw.destroyed)
    h.assert_zero_leak("shield_pulse_expired")
    h.adapter.destroy()
  end)

  it("全 6 类短时跟人特效均绑定目标，Teleport 出发（2421 自循环）与战斗世界特效留在世界坐标并确定性到期销毁", function()
    local h = make_harness()
    local _, localChar = h.add_player("p1", 0, 2, 0, {}, true)
    local botUnit = h.add_bot("__bot_1", 10, 2, 0, {})
    h.step_frame(20.0)

    h.fxPlayer:handle_event({ type = "held_item_used", casterId = "p1", itemId = "SpeedBoost" })
    h.fxPlayer:handle_event({ type = "held_item_used", casterId = "p1", itemId = "Potion" })
    h.fxPlayer:handle_event({
      type = "held_item_used", casterId = "p1", itemId = "Teleport",
      fromX = 0, fromZ = 0, toX = 12, toY = 2, toZ = 4,
    })
    h.fxPlayer:handle_event({
      type = "control_applied", controlKind = "slow", casterId = "p1", targetId = "__bot_1",
      x = 10, y = 2, z = 0, duration = 6.0,
    })
    h.fxPlayer:handle_event({
      type = "control_applied", controlKind = "stun", casterId = "p1", targetId = "__bot_1",
      x = 10, y = 2, z = 0, duration = 2.0,
    })

    -- 验证短时跟人特效绑定目标
    local followedChecks = {
      { id = "official://effect/2423", target = localChar },
      { id = "official://effect/3292", target = localChar },
      { id = "official://effect/4191", target = localChar },
      { id = "official://effect/1228", target = botUnit },
      { id = "official://effect/2264", target = botUnit },
    }
    for _, chk in ipairs(followedChecks) do
      local units = h.get_effect_units(chk.id)
      assert.are.equal(1, #units, "每个跟人特效须恰好创建 1 个单位: " .. chk.id)
      assert.are.equal(chk.target, units[1]._raw.Parent)
      assert.are.equal(1, #units[1]._raw.bindCalls)
      assert.are.equal(chk.target, units[1]._raw.bindCalls[1].target)
      assert.are.equal(-1.0, units[1]._raw.props.Duration)
    end

    -- Teleport 出发（2421 自循环）留在世界坐标，不跟人
    local departUnits = h.get_effect_units("official://effect/2421")
    assert.are.equal(1, #departUnits)
    assert.are.equal(h.World, departUnits[1]._raw.Parent)
    assert.are.equal(0, #departUnits[1]._raw.bindCalls)
    assert.are.equal(-1.0, departUnits[1]._raw.props.Duration)

    -- 推进时间越过道具特效 duration：全部到期销毁（含自带循环的 2421），双指标归零
    h.step_frame(21.5)
    h.assert_zero_leak("item_followed_and_teleport_depart_expired")

    -- 世界静态战斗特效（不跟人）
    h.fxPlayer:handle_event({ type = "player_hit", attackerId = "p1", victimId = "__bot_1", damage = 15, maxHealth = 100, x = 10, y = 2, z = 0 })
    h.fxPlayer:handle_event({ type = "player_hit", attackerId = "__bot_1", victimId = "p1", damage = 15, maxHealth = 100, x = 0, y = 2, z = 0 })
    h.fxPlayer:handle_event({ type = "blade_break", ownerId = "__bot_1", attackerId = "__bot_2", slot = 1, x = 10, y = 2, z = 0 })
    h.fxPlayer:handle_event({ type = "blade_clash", playerA = "p1", playerB = "__bot_1", x = 5, y = 2, z = 0 })
    h.fxPlayer:handle_event({ type = "ice_break", x = 8, y = 2, z = 0 })
    h.fxPlayer:handle_event({ type = "player_kill", killerId = "p1", victimId = "__bot_1", x = 10, y = 2, z = 0 })
    h.fxPlayer:handle_event({ type = "player_kill", killerId = "p1", victimId = "__bot_1", isMutualKill = true, x = 10, y = 2, z = 0 })

    -- 验证 Teleport 出发（2421）与世界静态特效停留在世界坐标、未绑定任何蛋仔、Duration=-1
    local worldStaticIds = {
      "official://effect/3966",
      "official://effect/5879",
      "official://effect/3000",
      "official://effect/320",
      "official://effect/2032",
      "official://effect/2073",
    }
    for _, id in ipairs(worldStaticIds) do
      local units = h.get_effect_units(id)
      assert.is_true(#units >= 1, "缺少世界静态特效单位: " .. id)
      for _, u in ipairs(units) do
        assert.are.equal(h.World, u._raw.Parent)
        assert.are.equal(0, #u._raw.bindCalls)
        assert.are.equal(-1.0, u._raw.props.Duration)
      end
    end

    -- 推进时间越过全部战斗特效 duration：全部到期销毁，双指标归零
    h.step_frame(23.0)
    h.assert_zero_leak("all_world_static_combat_fx_expired")
    h.adapter.destroy()
  end)

  it("目标蛋仔阵亡（B_State=Dead）与复活更换 Character 时旧特效立即解绑销毁，新身体正确绑定", function()
    local h = make_harness()
    local player, char1 = h.add_player("p1", 0, 2, 0, { B_SpeedBoostEnd = 50.0 }, true)
    h.step_frame(10.0)
    h.fxPlayer:handle_event({ type = "held_item_used", casterId = "p1", itemId = "InvulnerableShield" })
    local trail1 = h.get_effect_units("official://effect/1986")[1]
    local shield1 = h.get_effect_units("official://effect/3290")[1]
    assert.is_false(trail1._raw.destroyed)
    assert.is_false(shield1._raw.destroyed)

    -- 阵亡（B_State = Dead）：持续拖尾与短时护盾均立刻回收
    char1:SetAttribute(Config.ATTRS.STATE, Config.PLAYER_STATE.DEAD)
    h.step_frame(10.2)
    assert.is_true(trail1._raw.destroyed)
    assert.is_true(shield1._raw.destroyed)
    h.assert_zero_leak("after_player_dead")

    -- 复活并更换为新 Character（char2），且处于加速状态
    local char2 = h.make_char("Char_p1_respawn", 5, 2, 5, {
      B_State = Config.PLAYER_STATE.ALIVE,
      B_SpeedBoostEnd = 50.0,
      B_Count = 0,
      B_Mask = 0,
    }, h.World)
    player.Character = char2
    h.step_frame(11.0)
    local trails = h.get_effect_units("official://effect/1986")
    assert.are.equal(2, #trails)
    local trail2 = trails[2]
    assert.is_false(trail2._raw.destroyed)
    assert.are.equal(char2, trail2._raw.Parent)
    assert.are.equal(char2, trail2._raw.bindCalls[1].target)

    -- 再直接换身（不经过 Dead）：char2 -> char3，旧 trail2 立即销毁，新 trail3 绑定 char3
    h.fxPlayer:handle_event({ type = "held_item_used", casterId = "p1", itemId = "Potion" })
    local potion1 = h.get_effect_units("official://effect/3292")[1]
    assert.is_false(potion1._raw.destroyed)
    local char3 = h.make_char("Char_p1_swap", 8, 2, 8, {
      B_State = Config.PLAYER_STATE.ALIVE,
      B_SpeedBoostEnd = 0.0,
      B_Count = 0,
      B_Mask = 0,
    }, h.World)
    player.Character = char3
    h.step_frame(11.1)
    assert.is_true(trail2._raw.destroyed)
    assert.is_true(potion1._raw.destroyed)
    h.assert_zero_leak("after_character_swap_to_normal")
    h.adapter.destroy()
  end)

  it("进出 60m 视距：出视距立即卸载销毁持续拖尾与短时跟人特效，重入视距自动重建拖尾", function()
    local h = make_harness()
    h.add_player("p1", 0, 2, 0, {}, true)
    local _, remoteChar = h.add_player("p2", 20, 2, 0, { B_SpeedBoostEnd = 60.0 }, false)

    h.step_frame(10.0)
    h.fxPlayer:handle_event({
      type = "control_applied", controlKind = "slow", casterId = "p1", targetId = "p2",
      x = 20, y = 2, z = 0, duration = 6.0,
    })
    local trail1 = h.get_effect_units("official://effect/1986")[1]
    local slow1 = h.get_effect_units("official://effect/1228")[1]
    assert.is_false(trail1._raw.destroyed)
    assert.is_false(slow1._raw.destroyed)
    local fIn = h.active_fx_epoch_counts()
    assert.are.equal(2, fIn)

    -- 移出 60m 视距（x = 80）
    remoteChar.SetPos(80, 2, 0)
    h.step_frame(10.2)
    assert.is_true(trail1._raw.destroyed)
    assert.is_true(slow1._raw.destroyed)
    h.assert_zero_leak("remote_exited_60m_view")

    -- 重入 60m 视距（x = 25）：持续拖尾重建并重新绑定到 remoteChar
    remoteChar.SetPos(25, 2, 0)
    h.step_frame(10.4)
    local trails = h.get_effect_units("official://effect/1986")
    assert.are.equal(2, #trails)
    assert.is_false(trails[2]._raw.destroyed)
    assert.are.equal(remoteChar, trails[2]._raw.bindCalls[1].target)

    -- 再次移出视距 -> 双指标归零
    remoteChar.SetPos(90, 2, 0)
    h.step_frame(10.6)
    h.assert_zero_leak("remote_exited_60m_view_again")
    h.adapter.destroy()
  end)

  it("玩家离场（PlayerRemoving）与 AI 蛋仔离场（BotContainer.ChildRemoved）立即清零全部跟人特效", function()
    local h = make_harness()
    h.add_player("p1", 0, 2, 0, {}, true)
    local remotePlayer = h.add_player("p2", 12, 2, 0, { B_SpeedBoostEnd = 60.0 }, false)
    local botUnit = h.add_bot("__bot_7", 15, 2, 0, { B_SpeedBoostEnd = 60.0 })

    h.step_frame(10.0)
    h.fxPlayer:handle_event({ type = "held_item_used", casterId = "p2", itemId = "InvulnerableShield" })
    h.fxPlayer:handle_event({ type = "control_applied", controlKind = "stun", casterId = "p1", targetId = "__bot_7", x = 15, y = 2, z = 0 })

    local fActive = h.active_fx_epoch_counts()
    assert.are.equal(4, fActive)
    assert.are.equal(4, h.count_alive_effect_units())

    -- 仅触发移除事件（尚未步进下一帧），spoke Epoch 与 EffectUnit 已立即清零
    h.remove_player(remotePlayer)
    h.remove_bot(botUnit)
    h.assert_zero_leak("after_player_and_bot_removed")

    -- 下一帧步进保持归零且不报错
    h.step_frame(10.1)
    h.assert_zero_leak("after_removal_next_frame")
    h.adapter.destroy()
  end)

  it("本局 destroy() 级联回收全部活跃持续拖尾、短时跟人特效与世界静态特效且幂等", function()
    local h = make_harness()
    h.add_player("p1", 0, 2, 0, { B_SpeedBoostEnd = 60.0 }, true)
    h.step_frame(10.0)
    h.fxPlayer:handle_event({ type = "held_item_used", casterId = "p1", itemId = "InvulnerableShield" })
    h.fxPlayer:handle_event({ type = "held_item_used", casterId = "p1", itemId = "Teleport", fromX = 0, fromZ = 0, toX = 8, toY = 2, toZ = 0 })
    h.fxPlayer:handle_event({ type = "ice_break", x = 5, y = 2, z = 0 })

    local fCount, wCount = h.active_fx_epoch_counts()
    assert.are.equal(3, fCount)
    assert.are.equal(2, wCount)
    assert.are.equal(5, h.count_alive_effect_units())

    -- 直接销毁宿主适配器（即使尚未调用 fxPlayer:destroy）也能一次清零全部 EffectUnit
    h.adapter.destroy()
    assert.are.equal(0, h.count_alive_effect_units())
    -- 重复销毁与后续 fxPlayer:destroy 均幂等安全
    h.fxPlayer:destroy()
    h.adapter.destroy()
    for _, u in ipairs(h.get_effect_units()) do
      assert.are.equal(1, u._raw.destroyCount, "每个 EffectUnit 须严格只 Destroy 一次")
    end
  end)

  it("AI 蛋仔释放无坐标道具早于首帧追踪预热时仍解析目标并跟人绑定", function()
    local h = make_harness()
    h.add_player("p1", 0, 2, 0, {}, true)
    local botUnit = h.add_bot("__bot_3", 6, 2, 0, {})
    h.fxPlayer:handle_event({ type = "held_item_used", casterId = "__bot_3", itemId = "Potion" })
    local potions = h.get_effect_units("official://effect/3292")
    assert.are.equal(1, #potions)
    assert.are.equal(botUnit, potions[1]._raw.bindCalls[1].target)
    h.step_frame(11.5)
    h.assert_zero_leak("bot_potion_expired")
    h.adapter.destroy()
  end)

  it("目标蛋仔晚于跟人特效就绪时下一帧补绑挂点，不残留在世界原地", function()
    local h = make_harness()
    h.add_player("p1", 0, 2, 0, {}, true)
    local remote, remoteChar = h.add_player("p2", 10, 2, 0, {}, false)
    remote.Character = nil
    h.fxPlayer:handle_event({
      type = "control_applied", controlKind = "stun", casterId = "p1", targetId = "p2",
      x = 10, y = 2, z = 0, duration = 2.0,
    })
    local stun = h.get_effect_units("official://effect/2264")[1]
    assert.are.equal(h.World, stun._raw.Parent)
    assert.are.equal(0, #stun._raw.bindCalls)

    remote.Character = remoteChar
    h.step_frame(10.1)
    assert.is_false(stun._raw.destroyed)
    assert.are.equal(1, #stun._raw.bindCalls)
    assert.are.equal(remoteChar, stun._raw.bindCalls[1].target)

    h.step_frame(11.5)
    h.assert_zero_leak("late_target_rebound_expired")
    h.adapter.destroy()
  end)

  it("属性轮询模式下目标阵亡当帧即回收跟人特效，不读上一帧过期缓存", function()
    local h = make_harness()
    local _, char = h.add_player("p1", 0, 2, 0, {}, true)
    char.GetAttributeChangedSignal = nil
    h.step_frame(10.0)
    h.fxPlayer:handle_event({ type = "held_item_used", casterId = "p1", itemId = "InvulnerableShield" })
    local shield = h.get_effect_units("official://effect/3290")[1]
    assert.is_false(shield._raw.destroyed)

    char:SetAttribute(Config.ATTRS.STATE, Config.PLAYER_STATE.DEAD)
    h.fxPlayer:begin_frame(10.2)
    assert.is_true(shield._raw.destroyed)
    h.step_frame(10.3)
    h.assert_zero_leak("polling_target_dead")
    h.adapter.destroy()
  end)

  it("假人改 ID 与离场时立即回收旧 ID 的全部跟人特效，新 ID 重新绑定", function()
    local h = make_harness()
    h.add_player("p1", 0, 2, 0, {}, true)
    local dummy = h.add_gm_dummy("d1", 8, 2, 0, { B_SpeedBoostEnd = 60.0 })
    h.step_frame(10.0)
    h.fxPlayer:handle_event({
      type = "control_applied", controlKind = "slow", casterId = "p1", targetId = "d1",
      x = 8, y = 2, z = 0, duration = 6.0,
    })
    local trail1 = h.get_effect_units("official://effect/1986")[1]
    local slow1 = h.get_effect_units("official://effect/1228")[1]
    assert.are.equal(dummy, trail1._raw.bindCalls[1].target)
    assert.are.equal(dummy, slow1._raw.bindCalls[1].target)

    dummy:SetAttribute("B_DummyId", "d2")
    assert.is_true(trail1._raw.destroyed)
    assert.is_true(slow1._raw.destroyed)

    h.step_frame(10.1)
    local trails = h.get_effect_units("official://effect/1986")
    assert.are.equal(2, #trails)
    assert.are.equal(dummy, trails[2]._raw.bindCalls[1].target)

    h.remove_gm_dummy(dummy)
    h.step_frame(10.2)
    h.assert_zero_leak("gm_dummy_removed")
    h.adapter.destroy()
  end)

  it("无敌态属性快照净化已有减速/眩晕跟人特效并卸载 Spoke followed_fx，加速拖尾与无敌盾并存且乱序迟到受控事件被阻断", function()
    local h = make_harness()
    local _, char = h.add_player("p1", 0, 2, 0, { B_SpeedBoostEnd = 30.0 }, true)
    h.step_frame(10.0)

    h.fxPlayer:handle_event({
      type = "control_applied", controlKind = "slow", casterId = "e1", targetId = "p1",
      x = 0, y = 2, z = 0, duration = 6.0,
    })
    h.fxPlayer:handle_event({
      type = "control_applied", controlKind = "stun", casterId = "e1", targetId = "p1",
      x = 0, y = 2, z = 0, duration = 2.0,
    })
    local trail1 = h.get_effect_units("official://effect/1986")[1]
    local slow1 = h.get_effect_units("official://effect/1228")[1]
    local stun1 = h.get_effect_units("official://effect/2264")[1]
    assert.is_false(trail1._raw.destroyed)
    assert.is_false(slow1._raw.destroyed)
    assert.is_false(stun1._raw.destroyed)
    assert.are.equal(3, (h.active_fx_epoch_counts()))

    -- 属性快照同步 B_InvulnerableEnd（即便无 held_item_used 事件）：立即净化控制跟人特效，保留加速拖尾
    char:SetAttribute(Config.ATTRS.INVULNERABLE_END, 20.0)
    h.step_frame(10.2)
    assert.is_true(slow1._raw.destroyed)
    assert.is_true(stun1._raw.destroyed)
    assert.is_false(trail1._raw.destroyed)
    assert.are.equal(1, (h.active_fx_epoch_counts()))

    -- 乱序迟到的 control_applied 在无敌期间被阻断，不得新建 EffectUnit
    h.fxPlayer:handle_event({
      type = "control_applied", controlKind = "slow", casterId = "e1", targetId = "p1",
      x = 0, y = 2, z = 0, duration = 6.0,
    })
    assert.are.equal(1, #h.get_effect_units("official://effect/1228"))

    -- 加速到期后拖尾卸载，双指标归零
    h.step_frame(30.5)
    assert.is_true(trail1._raw.destroyed)
    h.assert_zero_leak("after_invul_purge_and_speed_expire")
    h.adapter.destroy()
  end)

  it("WorldPort get_player_attrs 返回只读视图隔离写且实时反映属性变更，且共享门控避免 FxPort 旧 DEAD 二次否决与误清", function()
    local PresentationRules = require("common.protocol.api").PresentationRules
    local gate = PresentationRules.new_event_gate()
    local h = make_harness(gate)
    local _, char = h.add_player("p1", 0, 2, 0, { B_LifeId = 1, B_State = Config.PLAYER_STATE.ALIVE }, true)
    h.set_time(100.0)

    local view = h.adapter.world.get_player_attrs("p1")
    assert.are.equal(Config.PLAYER_STATE.ALIVE, view[Config.ATTRS.STATE])
    assert.has_error(function()
      view[Config.ATTRS.STATE] = Config.PLAYER_STATE.DEAD
    end)
    local _, iterState = pairs(view)
    assert.is_nil(iterState)
    rawset(view, Config.ATTRS.STATE, Config.PLAYER_STATE.DEAD)
    assert.are.equal(Config.PLAYER_STATE.ALIVE, h.adapter.world.get_local_char_attrs()[Config.ATTRS.STATE])
    rawset(view, Config.ATTRS.STATE, nil)

    char:SetAttribute(Config.ATTRS.STATE, Config.PLAYER_STATE.DEAD)
    assert.are.equal(Config.PLAYER_STATE.DEAD, view[Config.ATTRS.STATE])
    assert.are.equal(1, view[Config.ATTRS.LIFE_ID])

    -- 复活到 lifeId=2 但 Character 属性仍滞留 lifeId=1/DEAD：FxPort 不得用旧 DEAD 二次否决或下一帧误清
    assert.is_true(gate.record({ type = "player_respawn", userId = "p1", lifeId = 2, serverTime = 100.0 }, 100.0, view))
    h.fxPlayer:handle_event({
      type = "held_item_used",
      casterId = "p1",
      itemId = Config.HELD_ITEM.INVULNERABLE_SHIELD,
      lifeId = 2,
      serverTime = 100.1,
      invulnerableEnd = 105.1,
      x = 0, y = 2, z = 0,
    }, 100.1)
    local shieldUnits = h.get_effect_units("official://effect/3290")
    assert.are.equal(1, #shieldUnits)
    assert.is_false(shieldUnits[1]._raw.destroyed)

    h.step_frame(100.2)
    assert.is_false(shieldUnits[1]._raw.destroyed)

    h.fxPlayer:destroy()
    h.adapter.destroy()
  end)

  it("WorldPort 仅在玩家/AI 蛋仔/假人真实离场时回收事件门控条目，换模型、出视距与同 ID 模型替换不误当离场", function()
    local PresentationRules = require("common.protocol.api").PresentationRules
    local gate = PresentationRules.new_event_gate()
    local h = make_harness(gate)
    local pLocal, charLocal = h.add_player("p1", 0, 2, 0, { B_LifeId = 1, B_State = Config.PLAYER_STATE.ALIVE }, true)
    local pRemote, charRemote = h.add_player("p2", 5, 2, 0, { B_LifeId = 2, B_State = Config.PLAYER_STATE.ALIVE }, false)
    local botUnit = h.add_bot("ai_bot_1", 6, 2, 0, { B_LifeId = 3, B_State = Config.PLAYER_STATE.ALIVE })
    local dummyUnit = h.add_gm_dummy("d1", 8, 2, 0, { B_LifeId = 4, B_State = Config.PLAYER_STATE.ALIVE })
    h.step_frame(100.0)

    assert.are.equal(1, gate.get_life("p1"))
    assert.are.equal(2, gate.get_life("p2"))
    assert.are.equal(3, gate.get_life("ai_bot_1"))
    assert.are.equal(4, gate.get_life("d1"))

    -- 1. 换模型与临时 Character=nil 不得误当离场
    pLocal.Character = nil
    h.step_frame(100.1)
    assert.are.equal(1, gate.get_life("p1"))
    local charLocal2 = h.make_char("Char_p1_2", 0, 2, 0, { B_LifeId = 1, B_State = Config.PLAYER_STATE.ALIVE }, h.World)
    pLocal.Character = charLocal2
    assert.is_not_nil(charLocal)
    h.step_frame(100.2)
    assert.are.equal(1, gate.get_life("p1"))

    -- 2. 远端玩家走出视距不得误当离场
    charRemote.SetPos(999.0, 2.0, 999.0)
    h.step_frame(100.3)
    assert.are.equal(2, gate.get_life("p2"))

    -- 3. 同 ID 假人模型替换（新模型先接管 d1、再移除旧模型）不得误当离场
    local dummyUnit2 = h.add_gm_dummy("d1", 8, 2, 0, { B_LifeId = 4, B_State = Config.PLAYER_STATE.ALIVE })
    h.remove_gm_dummy(dummyUnit)
    assert.are.equal(4, gate.get_life("d1"))

    -- 4. 真实离场（PlayerRemoving / BotContainer.ChildRemoved / DummyContainer.ChildRemoved）立即回收并拒绝迟到旧包重建
    h.remove_player(pRemote)
    assert.is_nil(gate.get_life("p2"))
    assert.is_false(gate.record({ type = "player_hit", victimId = "p2", attackerId = "p1", lifeId = 2, serverTime = 100.2 }, 100.4))
    assert.is_nil(gate.get_life("p2"))

    h.remove_bot(botUnit)
    assert.is_nil(gate.get_life("ai_bot_1"))
    assert.is_false(gate.record({ type = "player_kill", victimId = "ai_bot_1", killerId = "p1", lifeId = 3, serverTime = 100.2 }, 100.4))
    assert.is_nil(gate.get_life("ai_bot_1"))

    h.remove_gm_dummy(dummyUnit2)
    assert.is_nil(gate.get_life("d1"))
    assert.is_false(gate.record({ type = "player_hit", victimId = "d1", attackerId = "p1", lifeId = 4, serverTime = 100.2 }, 100.4))
    assert.is_nil(gate.get_life("d1"))

    -- 5. 离场玩家以更高 lifeId 重入房间后正常接管
    h.add_player("p2", 5, 2, 0, { B_LifeId = 9, B_State = Config.PLAYER_STATE.ALIVE }, false)
    h.step_frame(101.0)
    assert.are.equal(9, gate.get_life("p2"))

    h.fxPlayer:destroy()
    h.adapter.destroy()
  end)

  it("WorldPort 离场标记按实际对象弱键持有：释放旧 Character 引用后可被回收，不因门控重建活跃条目而重新读取旧对象", function()
    local PresentationRules = require("common.protocol.api").PresentationRules
    local gate = PresentationRules.new_event_gate()
    local h = make_harness(gate)
    local weakChar = setmetatable({}, { __mode = "k" })
    do
      local player, char = h.add_player("weakp", 0, 2, 0, { B_LifeId = 10, B_State = Config.PLAYER_STATE.ALIVE }, false)
      h.step_frame(100.0)
      assert.are.equal(10, gate.get_life("weakp"))
      weakChar[char] = true
      h.set_time(100.0)
      h.remove_player(player)
      assert.is_nil(gate.get_life("weakp"))

      -- 旧 Character 仍被局部变量强引用、门控也已由可信新代事件重建活跃条目，但旧对象属性不可重新读取
      assert.is_true(gate.record({ type = "player_respawn", userId = "weakp", lifeId = 11, serverTime = 101.0 }, 101.0))
      assert.are.equal(11, gate.get_life("weakp"))
      assert.is_nil(h.adapter.world.get_player_attrs("weakp"))
      assert.is_true(next(weakChar) ~= nil)
    end

    -- 离开作用域释放旧 Character 的所有强引用后，WorldPort 不得再持有它（旧强映射会令此处失败）
    collectgarbage("collect")
    collectgarbage("collect")
    assert.is_nil(next(weakChar))

    h.fxPlayer:destroy()
    h.adapter.destroy()
  end)
end)
