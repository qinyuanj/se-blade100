local SeHost = require("server.app.api").SeHost
local Config = require("common.kernel.api").Config

local function make_signal()
  local handlers = {}
  return {
    Connect = function(_, fn)
      handlers[#handlers + 1] = fn
      return {
        Disconnect = function() end,
      }
    end,
    Fire = function(_, ...)
      for _, fn in ipairs(handlers) do
        fn(...)
      end
    end,
  }
end

local function make_mock_se_env()
  local serverTime = 0.0
  local closeCallbacks = {}
  local playerAdded = make_signal()
  local playerRemoving = make_signal()
  local heartbeat = make_signal()
  local playerById = {}

  local env = {}
  env.Enums = {
    ControllerStateType = {
      EggyLiftStart = "EggyLiftStart",
      Climbing = "Climbing",
      EggyRush = "EggyRush",
      EggyRoll = "EggyRoll",
      Jumping = "Jumping",
    },
    RaycastFilterType = {
      Exclude = 0,
    },
    BodyType = {
      Static = 1,
    },
  }
  env.Vector3 = {
    New = function(x, y, z)
      return { x = x, y = y, z = z }
    end,
  }
  env.Color = {
    New = function(r, g, b, a)
      return { r = r, g = g, b = b, a = a }
    end,
  }
  env.Color3 = {
    FromRGB = function(r, g, b)
      return { r = r, g = g, b = b }
    end,
  }

  local createdUnits = {}
  local remoteEvents = {}
  env.RemoteEvent = {
    New = function(name)
      if not remoteEvents[name] then
        local sentAll = {}
        local sentClient = {}
        remoteEvents[name] = {
          name = name,
          sentAll = sentAll,
          sentClient = sentClient,
          FireAllClients = function(_, args)
            sentAll[#sentAll + 1] = args
          end,
          FireClient = function(_, player, args)
            sentClient[#sentClient + 1] = { userId = player.UserId, args = args }
          end,
        }
      end
      return remoteEvents[name]
    end,
  }

  local world = {
    GetServerTime = function()
      return serverTime
    end,
    CreateUnit = function(_, unitType, values)
      local u = {
        unitType = unitType,
        props = values,
        attrs = {},
        destroyed = false,
        SetAttribute = function(self, k, v)
          self.attrs[k] = v
        end,
        Destroy = function(self)
          self.destroyed = true
        end,
      }
      if unitType == "EggyUnit" then
        u.Controller = {
          ClimbEnabled = true,
          ClimbSpeed = 3.0,
          LiftedEnabled = true,
          InertiaEnabled = true,
          stateEnabled = {},
          stateWriteCounts = {},
          flingCount = 0,
          SetStateEnabled = function(ctrl, st, enabled)
            ctrl.stateEnabled[st] = enabled
            ctrl.stateWriteCounts[st] = (ctrl.stateWriteCounts[st] or 0) + 1
          end,
          Fling = function(ctrl)
            ctrl.flingCount = ctrl.flingCount + 1
          end,
        }
      end
      createdUnits[#createdUnits + 1] = u
      return u
    end,
  }
  local playersService = {
    PlayerAdded = playerAdded,
    PlayerRemoving = playerRemoving,
    GetPlayers = function()
      local list = {}
      for _, p in pairs(playerById) do
        list[#list + 1] = p
      end
      return list
    end,
    GetPlayerByUserId = function(_, uid)
      return playerById[uid]
    end,
  }
  local runService = {
    Heartbeat = heartbeat,
  }
  local physicsService = {
    Raycast = function()
      return nil
    end,
  }
  local goodsPurchaseCompleted = make_signal()
  local commodityService = {
    GoodsPurchaseCompleted = goodsPurchaseCompleted,
    ShowGoodsPurchasePanel = function() end,
  }

  local services = {
    World = world,
    Players = playersService,
    RunService = runService,
    PhysicsService = physicsService,
    CommodityService = commodityService,
  }

  env.game = {
    GetService = function(_, name)
      return services[name]
    end,
    BindToClose = function(_, fn)
      closeCallbacks[#closeCallbacks + 1] = fn
    end,
  }

  local function make_player(userId, name)
    local charAdded = make_signal()
    local loseClient = make_signal()
    local char = {
      pos = { x = 0, y = 0, z = 0 },
      yaw = 0,
      attrs = {},
      Visible = true,
      destroyed = false,
      fresnelHistory = {},
      Controller = {
        ClimbEnabled = true,
        LiftedEnabled = true,
        MaxHealth = 0,
        Health = 0,
        WalkSpeed = 0,
        stateEnabled = {},
        SetStateEnabled = function(ctrl, st, enabled)
          ctrl.stateEnabled[st] = enabled
        end,
      },
      GetPosition = function(self)
        return self.pos
      end,
      GetYaw = function(self)
        return self.yaw
      end,
      SetPosition = function(self, v)
        self.pos = v
      end,
      SetAttribute = function(self, k, v)
        self.attrs[k] = v
      end,
      EnableFresnelEffect = function(self, scale, color, intensity)
        self.fresnelHistory[#self.fresnelHistory + 1] = {
          scale = scale,
          color = color,
          intensity = intensity,
        }
      end,
      Destroy = function(self)
        self.destroyed = true
      end,
    }
    local player = {
      UserId = userId,
      Character = nil,
      CharacterAdded = charAdded,
      LoseClient = loseClient,
      GetName = function()
        return name
      end,
    }
    playerById[userId] = player
    return player, char
  end

  return env, {
    advance = function(dt)
      serverTime = serverTime + dt
    end,
    add_player = function(userId, name)
      local player, char = make_player(userId, name)
      playerAdded:Fire(player)
      player.Character = char
      player.CharacterAdded:Fire(char)
      return player, char
    end,
    remove_player = function(player)
      playerRemoving:Fire(player)
      playerById[player.UserId] = nil
    end,
    tick = function(dt)
      serverTime = serverTime + dt
      heartbeat:Fire(dt)
    end,
    get_close_count = function()
      return #closeCallbacks
    end,
    get_created_units = function()
      return createdUnits
    end,
    get_remote_event = function(name)
      return remoteEvents[name]
    end,
    fire_goods_purchase = function(...)
      goodsPurchaseCompleted:Fire(...)
    end,
    register_external_player = function(uid, playerObj, charObj)
      playerById[uid] = playerObj
      playerAdded:Fire(playerObj)
      if charObj then
        playerObj.Character = charObj
        playerObj.CharacterAdded:Fire(charObj)
      end
    end,
  }
end

describe("se_host SE 引擎适配连线", function()
  it("连接 PlayerAdded/CharacterAdded/Heartbeat/PlayerRemoving/BindToClose 并同步控制器与属性", function()
    local env, driver = make_mock_se_env()
    local started = SeHost.start(env)
    assert.is_not_nil(started.runtime)
    assert.are.equal(1, driver.get_close_count())

    local p1, char1 = driver.add_player("u1", "P1")
    assert.is_true(char1.Controller.ClimbEnabled)
    assert.are.equal(Config.CLIMB_SPEED, char1.Controller.ClimbSpeed)
    assert.is_false(char1.Controller.LiftedEnabled)
    assert.is_false(char1.Controller.stateEnabled.EggyLiftStart)
    assert.is_true(char1.Controller.stateEnabled.Climbing)
    assert.is_false(char1.Controller.stateEnabled.EggyRush)
    assert.is_true(char1.Controller.stateEnabled.EggyRoll)
    assert.is_true(char1.Controller.stateEnabled.Jumping)

    local botUnit = started.host.create_bot_unit("__bot_1", "Bot1", 0, 2, 0)
    started.host.configure_character("__bot_1")
    assert.is_false(botUnit.Controller.ClimbEnabled)
    assert.is_false(botUnit.Controller.stateEnabled.Climbing)
    assert.are.equal(Config.CLIMB_SPEED, botUnit.Controller.ClimbSpeed)
    assert.is_false(botUnit.Controller.InertiaEnabled)

    local dummyUnit = started.host.create_dummy_unit("__gm_dummy_1", "Dummy1", 0, 2, 0)
    started.host.configure_character("__gm_dummy_1")
    assert.is_false(dummyUnit.Controller.ClimbEnabled)
    assert.is_false(dummyUnit.Controller.stateEnabled.Climbing)
    assert.are.equal(Config.CLIMB_SPEED, dummyUnit.Controller.ClimbSpeed)

    local p1State = started.runtime:get_player("u1")
    local t0 = started.host.now()
    p1State.invulnerableEnd = 0
    p1State.protectedEnd = 0
    p1State.stunEnd = t0 + 1.0
    started.runtime:_sync_player(p1State, t0)
    assert.is_false(char1.Controller.stateEnabled.EggyRoll)
    for _ = 1, 35 do
      driver.tick(1 / 30)
    end
    assert.is_true(char1.Controller.stateEnabled.EggyRoll)
    p1State.invulnerableEnd = started.host.now() + 5.0
    started.runtime:_sync_player(p1State, started.host.now())
    assert.are.equal(100, char1.Controller.Health)
    assert.are.equal(2, char1.attrs.B_Count)
    assert.are.equal(3, char1.attrs.B_Mask)
    assert.is_true(char1.pos.x >= -185 and char1.pos.x <= 185)
    assert.is_true(char1.fresnelHistory[#char1.fresnelHistory].intensity > 0)

    for _ = 1, 150 do
      driver.tick(1 / 30)
    end
    assert.are.equal(0, char1.fresnelHistory[#char1.fresnelHistory].intensity)

    driver.remove_player(p1)
    assert.is_true(char1.destroyed)
    assert.are.equal(0, started.runtime:get_player_count())

    local p2, char2 = driver.add_player("u2", "P2")
    assert.are.equal(1, started.runtime:get_player_count())
    p2.LoseClient:Fire()
    assert.is_true(char2.destroyed)
    assert.are.equal(0, started.runtime:get_player_count())
  end)

  it("在 SE 环境中创建/区分普通与稀有冰封 WorldUnit 并下发 HUD 与 FX RemoteEvent", function()
    local env, driver = make_mock_se_env()
    local started = SeHost.start(env)
    driver.add_player("u1", "P1")

    local stateEv = driver.get_remote_event("Blade100_State")
    assert.is_not_nil(stateEv)
    assert.are.equal(1, #stateEv.sentClient)
    assert.are.equal("hud_stats", stateEv.sentClient[1].args.kind)

    for _ = 1, 60 do
      driver.tick(1 / 30)
    end
    local Config = require("common.kernel.api").Config
    local units = driver.get_created_units()
    local renderUnits, effectUnits = {}, {}
    local sawNormal, rareCount = false, 0
    for _, u in ipairs(units) do
      if u.unitType == "WorldUnit" then
        renderUnits[#renderUnits + 1] = u
        assert.is_true(u.props.CanCollide)
        assert.is_true(u.props.CanQuery)
        assert.is_true(u.props.PhysicsActive)
        assert.are.equal(1, u.props.BodyType)
        assert.is_string(u.attrs.B_IceRewardKind)
        assert.is_string(u.attrs.B_IceRewardId)
        if u.attrs.B_IceKind == "normal" then
          sawNormal = true
        elseif u.attrs.B_IceKind == "rare" then
          rareCount = rareCount + 1
        end
      elseif u.unitType == "EffectUnit" then
        effectUnits[#effectUnits + 1] = u
        assert.are.equal(Config.ICE_RARE_EFFECT_ID, u.props.EffectId)
        assert.is_true(u.props.ForceLoop)
        assert.is_true(u.props.IsMute)
        assert.is_not_nil(u.props.Parent)
      else
        error("unexpected unitType: " .. tostring(u.unitType))
      end
    end
    assert.are.equal(23, #renderUnits)
    assert.is_true(sawNormal and rareCount > 0)
    if Config.ICE_RARE_EFFECT_ID and Config.ICE_RARE_EFFECT_ID ~= "" then
      assert.are.equal(rareCount, #effectUnits)
    else
      assert.are.equal(0, #effectUnits)
    end

    local firstId = renderUnits[1].props.Name:gsub("^IceBlock_", "")
    started.host.remove_ice_block(firstId)
    assert.is_true(renderUnits[1].destroyed)

    started.host.broadcast_fx({ { type = "ice_break", killerId = "u1" } })
    local fxEv = driver.get_remote_event("Blade100_FX")
    assert.are.equal(1, #fxEv.sentAll)
    assert.are.equal("ice_break", fxEv.sentAll[1].events[1].type)
  end)

  it("host.rand 使用确定性 LCG：同 rngSeed 产出完全一致序列", function()
    local env1 = make_mock_se_env()
    local env2 = make_mock_se_env()
    env1.rngSeed = 4242
    env2.rngSeed = 4242
    local h1 = SeHost.create(env1)
    local h2 = SeHost.create(env2)
    for _ = 1, 10 do
      local v1, v2 = h1.rand(), h2.rand()
      assert.are.equal(v1, v2)
      assert.is_true(v1 >= 0 and v1 < 1)
    end
  end)

  it("GoodsPurchaseCompleted 兼容 userdata、metatable 代理与直接 uid，并支持透传 txId 幂等拦截", function()
    local Config = require("common.kernel.api").Config
    local env, driver = make_mock_se_env()
    local started = SeHost.start(env)

    local tmpFile = assert(io.tmpfile())
    assert.are.equal("userdata", type(tmpFile))
    local mt = debug.getmetatable(tmpFile)
    local origIndex = mt.__index
    local origNewIndex = mt.__newindex

    local charUd = {
      pos = { x = 0, y = 2, z = 0 },
      yaw = 0,
      Visible = true,
      Controller = { Health = 0, MaxHealth = 0, WalkSpeed = 0, SetStateEnabled = function() end },
      GetPosition = function(self) return self.pos end,
      GetYaw = function(self) return self.yaw end,
      SetPosition = function(self, v) self.pos = v end,
      SetAttribute = function() end,
      EnableFresnelEffect = function() end,
      Destroy = function() end,
    }
    local udFields = {
      UserId = "u_ud",
      Character = nil,
      CharacterAdded = make_signal(),
      LoseClient = make_signal(),
      GetName = function() return "UdPlayer" end,
    }

    local okTest, testErr = pcall(function()
      mt.__index = function(self, key)
        local v = udFields[key]
        if v ~= nil then
          return v
        end
        if type(origIndex) == "table" then
          return origIndex[key]
        elseif type(origIndex) == "function" then
          return origIndex(self, key)
        end
        return nil
      end
      mt.__newindex = function(_, key, val)
        udFields[key] = val
      end

      driver.register_external_player("u_ud", tmpFile, charUd)
      local rUd = started.runtime:get_player("u_ud")
      assert.is_not_nil(rUd)

      driver.fire_goods_purchase(Config.GOODS_ID.PERM_LV, 1, tmpFile)
      assert.are.equal(1, rUd.permStats.lv)
      driver.fire_goods_purchase(Config.GOODS_ID.PERM_LV, 1, tmpFile)
      assert.are.equal(2, rUd.permStats.lv)

      local _, _ = driver.add_player("u_mt", "MtPlayer")
      local mtProxy = setmetatable({}, {
        __index = { UserId = "u_mt" },
      })
      driver.fire_goods_purchase(Config.GOODS_ID.PERM_HP, 1, mtProxy, "tx_se_001")
      driver.fire_goods_purchase(Config.GOODS_ID.PERM_HP, 1, mtProxy, "tx_se_001")
      assert.are.equal(1, started.runtime:get_player("u_mt").permStats.hp)

      driver.add_player(10086, "NumPlayer")
      driver.add_player("u_str", "StrPlayer")
      driver.fire_goods_purchase(Config.GOODS_ID.PERM_CNT, 1, 10086, { txId = "tx_num_1" })
      driver.fire_goods_purchase({ goodsId = Config.GOODS_ID.PERM_CNT, txId = "tx_num_1" }, 1, 10086)
      assert.are.equal(1, started.runtime:get_player(10086).permStats.cnt)

      driver.fire_goods_purchase({ goodsId = Config.GOODS_ID.PERM_CNT, txId = "tx_str_obj_1" }, 1, "u_str")
      driver.fire_goods_purchase({ goodsId = Config.GOODS_ID.PERM_CNT, txId = "tx_str_obj_1" }, 1, "u_str")
      assert.are.equal(1, started.runtime:get_player("u_str").permStats.cnt)

      local badProxy = setmetatable({}, {
        __index = function() error("broken proxy") end,
      })
      driver.fire_goods_purchase(Config.GOODS_ID.PERM_CNT, 1, badProxy)
    end)

    mt.__index = origIndex
    mt.__newindex = origNewIndex
    tmpFile:close()
    assert.is_true(okTest, tostring(testErr))
  end)

  it("按需动态攀爬门控缓存幂等、假人永禁/玩家常开不变式、滚动触发与眩晕/阵亡强制复位 (#109)", function()
    local env, driver = make_mock_se_env()
    local started = SeHost.start(env)
    local host = started.host

    local _, playerChar = driver.add_player("u_real", "RealP")
    local botUnit = host.create_bot_unit("__bot_climb", "ClimbBot", 0, 0, 0)
    host.configure_character("__bot_climb")
    local dummyUnit = host.create_dummy_unit("__gm_dummy_climb", "ClimbDummy", 0, 0, 0)
    host.configure_character("__gm_dummy_climb")

    -- 1. 初始化后 AI 蛋仔攀爬关闭（写 1 次 Climbing=false），重复置 false 零底层写入
    assert.are.equal(1, botUnit.Controller.stateWriteCounts.Climbing)
    assert.is_false(host.set_climb_enabled("__bot_climb", false))
    assert.are.equal(1, botUnit.Controller.stateWriteCounts.Climbing)

    -- 2. AI 蛋仔开启攀爬门控：翻转写入 1 次；连续重复置 true 幂等短路零写入
    assert.is_true(host.set_climb_enabled("__bot_climb", true))
    assert.is_true(botUnit.Controller.ClimbEnabled)
    assert.is_true(botUnit.Controller.stateEnabled.Climbing)
    assert.are.equal(2, botUnit.Controller.stateWriteCounts.Climbing)
    assert.is_true(host.set_climb_enabled("__bot_climb", true))
    assert.are.equal(2, botUnit.Controller.stateWriteCounts.Climbing)

    -- 3. 假人永久拒绝开启攀爬；玩家常开攀爬不被门控接口误关
    local dummyWritesBefore = dummyUnit.Controller.stateWriteCounts.Climbing
    assert.is_false(host.set_climb_enabled("__gm_dummy_climb", true))
    assert.is_false(dummyUnit.Controller.ClimbEnabled)
    assert.is_false(dummyUnit.Controller.stateEnabled.Climbing)
    assert.are.equal(dummyWritesBefore, dummyUnit.Controller.stateWriteCounts.Climbing)

    assert.is_true(host.set_climb_enabled("u_real", false))
    assert.is_true(playerChar.Controller.ClimbEnabled)
    assert.is_true(playerChar.Controller.stateEnabled.Climbing)

    -- 4. 存活且未眩晕的 AI 蛋仔可触发滚动 Fling()
    assert.is_true(host.roll_player("__bot_climb"))
    assert.are.equal(1, botUnit.Controller.flingCount)

    -- 5. 眩晕同步（jumpingEnabled = false）立即强制复位已开启的攀爬门控，且眩晕期禁滚动与禁重新开启攀爬
    host.sync_player("__bot_climb", nil, { jumpingEnabled = false, visible = true })
    assert.is_false(botUnit.Controller.ClimbEnabled)
    assert.is_false(botUnit.Controller.stateEnabled.Climbing)
    assert.is_false(host.roll_player("__bot_climb"))
    assert.are.equal(1, botUnit.Controller.flingCount)
    assert.is_false(host.set_climb_enabled("__bot_climb", true))
    assert.is_false(botUnit.Controller.ClimbEnabled)

    -- 6. 解除眩晕后可重新开启攀爬并滚动；阵亡同步（visible = false）与复活 configure_character 均强制复位为 false
    host.sync_player("__bot_climb", nil, { jumpingEnabled = true, visible = true })
    assert.is_true(host.set_climb_enabled("__bot_climb", true))
    assert.is_true(botUnit.Controller.ClimbEnabled)
    assert.is_true(host.roll_player("__bot_climb"))
    assert.are.equal(2, botUnit.Controller.flingCount)

    host.sync_player("__bot_climb", nil, { jumpingEnabled = false, visible = false })
    assert.is_false(botUnit.Controller.ClimbEnabled)
    assert.is_false(botUnit.Controller.stateEnabled.Climbing)

    host.sync_player("__bot_climb", nil, { jumpingEnabled = true, visible = true })
    assert.is_true(host.set_climb_enabled("__bot_climb", true))
    host.configure_character("__bot_climb")
    assert.is_false(botUnit.Controller.ClimbEnabled)
    assert.is_false(botUnit.Controller.stateEnabled.Climbing)
  end)
end)
