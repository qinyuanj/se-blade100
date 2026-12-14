local SeHost = require("server.app.api").SeHost

local SeHostTestEnv = {}

local function make_vec3(x, y, z)
  return { x = x or 0, y = y or 0, z = z or 0 }
end

function SeHostTestEnv.make_signal()
  local listeners = {}
  local sig = {}
  function sig:Connect(fn)
    local entry = { fn = fn, active = true }
    listeners[#listeners + 1] = entry
    return {
      Disconnect = function()
        entry.active = false
      end,
    }
  end
  function sig:Fire(...)
    local snap = {}
    for i = 1, #listeners do
      snap[i] = listeners[i]
    end
    for i = 1, #snap do
      if snap[i].active then
        snap[i].fn(...)
      end
    end
  end
  function sig:count()
    local c = 0
    for i = 1, #listeners do
      if listeners[i].active then
        c = c + 1
      end
    end
    return c
  end
  return sig
end

function SeHostTestEnv.make_char(opts)
  opts = opts or {}
  local lookVector = opts.lookVector or { x = 0, y = 0, z = -1 }
  local pos = opts.pos or make_vec3(0, 2, 0)
  return {
    _label = opts.label,
    pos = { x = pos.x or 0, y = pos.y or 0, z = pos.z or 0 },
    yaw = opts.yaw or 0,
    attrs = {},
    Visible = true,
    destroyed = false,
    fresnelIntensity = 0,
    fresnelHistory = {},
    Controller = {
      ClimbEnabled = true,
      ClimbSpeed = 3.0,
      LiftedEnabled = true,
      InertiaEnabled = true,
      MaxHealth = 0,
      Health = 0,
      WalkSpeed = 0,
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
    GetPivot = function()
      return { LookVector = lookVector }
    end,
    SetAttribute = function(self, k, v)
      self.attrs[k] = v
    end,
    EnableFresnelEffect = function(self, scale, color, intensity)
      self.fresnelIntensity = intensity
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
end

function SeHostTestEnv.create(opts)
  opts = opts or {}
  local serverTime = opts.startTime or 0.0
  local closeCallbacks = {}
  local playerAdded = SeHostTestEnv.make_signal()
  local playerRemoving = SeHostTestEnv.make_signal()
  local heartbeat = SeHostTestEnv.make_signal()
  local purchaseCompleted = SeHostTestEnv.make_signal()
  local playerById = {}
  local createdUnits = {}
  local remoteEvents = {}
  local promptCalls = {}

  local world = {
    children = {},
    GetServerTime = function()
      return serverTime
    end,
    FindFirstChild = function(self, name)
      for _, ch in ipairs(self.children) do
        if ch.Name == name then
          return ch
        end
      end
      return nil
    end,
    CreateUnit = function(self, unitType, values)
      local props = values or {}
      local u = {
        unitType = unitType,
        Name = props.Name,
        props = props,
        attrs = {},
        children = {},
        destroyed = false,
        SetAttribute = function(unit, k, v)
          unit.attrs[k] = v
        end,
        Destroy = function(unit)
          unit.destroyed = true
        end,
      }
      if unitType == "Folder" then
        self.children[#self.children + 1] = u
      elseif unitType == "EggyUnit" then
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
  if opts.isStudio ~= nil then
    runService.IsStudio = function()
      return opts.isStudio
    end
  end

  local physicsService = {
    Raycast = function(_, origin, dir, params)
      if opts.raycast then
        return opts.raycast(origin, dir, params)
      end
      return nil
    end,
  }

  local commodityService = {
    GoodsPurchaseCompleted = purchaseCompleted,
    ShowGoodsPurchasePanel = function(_, player, goodsId)
      promptCalls[#promptCalls + 1] = { userId = player and player.UserId, goodsId = goodsId }
    end,
  }

  local services = {
    World = world,
    Players = playersService,
    RunService = runService,
    PhysicsService = physicsService,
    CommodityService = commodityService,
  }

  local permTable = opts.permTable or {}
  local storeSets = {}
  local orderedStores = {}
  local permDataStore = nil
  local dataStoreNames = {}

  if opts.enableDataStore or opts.permTable ~= nil or opts.enableOrderedDataStore then
    permDataStore = {
      GetAsync = function(_, key)
        return permTable[key]
      end,
      SetAsync = function(_, key, val)
        permTable[key] = val
        storeSets[#storeSets + 1] = { key = key, val = val }
      end,
    }
    local function get_mock_ordered(name)
      if not orderedStores[name] then
        local data = {}
        orderedStores[name] = {
          data = data,
          IncrementAsync = function(_, key, delta)
            data[key] = (data[key] or 0) + delta
            return data[key]
          end,
          GetSortedAsync = function(_, ascending, pageSize)
            local list = {}
            for k, v in pairs(data) do
              list[#list + 1] = { Key = k, Value = v }
            end
            table.sort(list, function(a, b)
              if ascending then
                return a.Value < b.Value
              end
              return a.Value > b.Value
            end)
            local page = {}
            for i = 1, math.min(#list, pageSize or 10) do
              page[i] = list[i]
            end
            return {
              GetCurrentPage = function()
                return page
              end,
            }
          end,
        }
      end
      return orderedStores[name]
    end

    services.DataStoreService = {
      GetDataStore = function(_, name)
        dataStoreNames[#dataStoreNames + 1] = name
        return permDataStore
      end,
      GetOrderedDataStore = function(_, name)
        return get_mock_ordered(name)
      end,
    }
  end

  local env = {
    Enums = {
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
      UnitType = {
        WorldUnit = "WorldUnit",
        EffectUnit = "EffectUnit",
      },
    },
    Vector3 = { New = make_vec3 },
    CFrame = { New = function(...) return { ... } end },
    Color = { New = function(r, g, b, a) return { r = r, g = g, b = b, a = a } end },
    Color3 = { FromRGB = function(r, g, b) return { r = r, g = g, b = b } end },
    RaycastParams = {
      New = function()
        return { FilterDescendantsInstances = {} }
      end,
    },
    RemoteEvent = {
      New = function(name)
        if not remoteEvents[name] then
          local sentAll = {}
          local sentClient = {}
          remoteEvents[name] = {
            name = name,
            Name = name,
            OnServerEvent = SeHostTestEnv.make_signal(),
            sentAll = sentAll,
            sentClient = sentClient,
            FireAllClients = function(_, args)
              sentAll[#sentAll + 1] = args
            end,
            FireClient = function(_, player, args)
              sentClient[#sentClient + 1] = { userId = player and player.UserId, args = args }
            end,
          }
        end
        return remoteEvents[name]
      end,
    },
    game = {
      GetService = function(_, name)
        return services[name]
      end,
      BindToClose = function(_, fn)
        closeCallbacks[#closeCallbacks + 1] = fn
      end,
    },
  }

  local function make_player(userId, name, charOrFalse)
    local char = nil
    if charOrFalse == false then
      char = nil
    elseif type(charOrFalse) == "table" then
      char = charOrFalse
    else
      char = SeHostTestEnv.make_char()
    end
    return {
      UserId = userId,
      Character = char,
      CharacterAdded = SeHostTestEnv.make_signal(),
      LoseClient = SeHostTestEnv.make_signal(),
      GetName = function()
        return name or tostring(userId)
      end,
    }, char
  end

  local driver = {
    playerAdded = playerAdded,
    playerRemoving = playerRemoving,
    heartbeat = heartbeat,
    purchaseCompleted = purchaseCompleted,
    remoteEvents = remoteEvents,
    permDataStore = permDataStore,
    permTable = permTable,
    storeSets = storeSets,
    orderedStores = orderedStores,
    dataStoreNames = dataStoreNames,
    make_char = SeHostTestEnv.make_char,
    make_player = make_player,
    now = function()
      return serverTime
    end,
    advance = function(dt)
      serverTime = serverTime + dt
    end,
    tick = function(dt)
      local step = dt or (1 / 30)
      serverTime = serverTime + step
      heartbeat:Fire(step)
    end,
    set_online = function(player)
      playerById[player.UserId] = player
    end,
    get_player = function(uid)
      return playerById[uid]
    end,
    add_player = function(userId, name, addOpts)
      addOpts = addOpts or {}
      local char = addOpts.char or SeHostTestEnv.make_char(addOpts.charOpts)
      local player = {
        UserId = userId,
        Character = addOpts.immediateChar and char or nil,
        CharacterAdded = SeHostTestEnv.make_signal(),
        LoseClient = SeHostTestEnv.make_signal(),
        GetName = function()
          return name or tostring(userId)
        end,
      }
      playerById[userId] = player
      playerAdded:Fire(player)
      if addOpts.fireCharacterAdded ~= false then
        player.Character = char
        player.CharacterAdded:Fire(char)
      end
      return player, char
    end,
    remove_player = function(player)
      playerRemoving:Fire(player)
      playerById[player.UserId] = nil
    end,
    register_external_player = function(uid, playerObj, charObj)
      playerById[uid] = playerObj
      playerAdded:Fire(playerObj)
      if charObj then
        playerObj.Character = charObj
        playerObj.CharacterAdded:Fire(charObj)
      end
    end,
    get_close_count = function()
      return #closeCallbacks
    end,
    run_close_callbacks = function()
      for _, fn in ipairs(closeCallbacks) do
        fn()
      end
    end,
    get_created_units = function()
      return createdUnits
    end,
    get_remote_event = function(name)
      return remoteEvents[name]
    end,
    fire_goods_purchase = function(...)
      purchaseCompleted:Fire(...)
    end,
    get_prompt_calls = function()
      return promptCalls
    end,
    start_host = function(startOpts)
      local merged = { aiEnabled = false }
      if type(startOpts) == "table" then
        for k, v in pairs(startOpts) do
          merged[k] = v
        end
      end
      return SeHost.start(env, merged)
    end,
  }

  return env, driver
end

return SeHostTestEnv
