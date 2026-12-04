local SeHost = require("server.blade100.se_host")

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

  local services = {
    World = world,
    Players = playersService,
    RunService = runService,
    PhysicsService = physicsService,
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
  }
end

describe("se_host SE 引擎适配连线", function()
  it("连接 PlayerAdded/CharacterAdded/Heartbeat/PlayerRemoving/BindToClose 并同步控制器与属性", function()
    local env, driver = make_mock_se_env()
    local started = SeHost.start(env)
    assert.is_not_nil(started.runtime)
    assert.are.equal(1, driver.get_close_count())

    local p1, char1 = driver.add_player("u1", "P1")
    assert.is_false(char1.Controller.ClimbEnabled)
    assert.is_false(char1.Controller.LiftedEnabled)
    assert.is_false(char1.Controller.stateEnabled.EggyLiftStart)
    assert.is_false(char1.Controller.stateEnabled.Climbing)
    assert.is_false(char1.Controller.stateEnabled.EggyRush)
    assert.is_false(char1.Controller.stateEnabled.EggyRoll)
    assert.is_true(char1.Controller.stateEnabled.Jumping)
    assert.are.equal(100, char1.Controller.Health)
    assert.are.equal(3, char1.attrs.B_Count)
    assert.are.equal(7, char1.attrs.B_Mask)
    assert.is_true(char1.pos.x >= -185 and char1.pos.x <= 185)
    assert.is_true(char1.fresnelHistory[#char1.fresnelHistory].intensity > 0)

    -- 推进 5.0s 后菲涅尔关闭
    for _ = 1, 150 do
      driver.tick(1 / 30)
    end
    assert.are.equal(0, char1.fresnelHistory[#char1.fresnelHistory].intensity)

    -- 离房立即销毁角色
    driver.remove_player(p1)
    assert.is_true(char1.destroyed)
    assert.are.equal(0, started.runtime:get_player_count())

    -- 掉线 LoseClient 同样立即销毁角色且不报错
    local p2, char2 = driver.add_player("u2", "P2")
    assert.are.equal(1, started.runtime:get_player_count())
    p2.LoseClient:Fire()
    assert.is_true(char2.destroyed)
    assert.are.equal(0, started.runtime:get_player_count())
  end)

  it("在 SE 环境中创建/区分普通与稀有冰封 RenderUnit 并下发 HUD 与 FX RemoteEvent", function()
    local env, driver = make_mock_se_env()
    local started = SeHost.start(env)
    driver.add_player("u1", "P1")

    -- 加入时已收到初始 Blade100_State HUD 消息
    local stateEv = driver.get_remote_event("Blade100_State")
    assert.is_not_nil(stateEv)
    assert.are.equal(1, #stateEv.sentClient)
    assert.are.equal("hud_stats", stateEv.sentClient[1].args.kind)

    -- 2.0s 后刷新冰封，创建普通与稀有 RenderUnit 并区分外观与属性
    for _ = 1, 60 do
      driver.tick(1 / 30)
    end
    local units = driver.get_created_units()
    assert.are.equal(25, #units)
    local sawNormal, sawRare = false, false
    for _, u in ipairs(units) do
      assert.are.equal("RenderUnit", u.unitType)
      if u.attrs.B_IceKind == "normal" then
        sawNormal = true
      elseif u.attrs.B_IceKind == "rare" then
        sawRare = true
      end
    end
    assert.is_true(sawNormal and sawRare)

    -- 通过 Host 接口移除冰封触发 Destroy，并广播 FX
    local firstId = units[1].props.Name:gsub("^IceBlock_", "")
    started.host.remove_ice_block(firstId)
    assert.is_true(units[1].destroyed)

    started.host.broadcast_fx({ { type = "ice_break", killerId = "u1" } })
    local fxEv = driver.get_remote_event("Blade100_FX")
    assert.are.equal(1, #fxEv.sentAll)
    assert.are.equal("ice_break", fxEv.sentAll[1].events[1].type)
  end)
end)
