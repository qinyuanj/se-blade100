-- 最小 SE 引擎全局环境替身：用于纯 Lua 单测中零修改加载并验证官方 packages 真实源码。
local FakeSeEnv = {}

local function make_signal()
  local handlers = {}
  local sig = {}
  function sig:Connect(fn)
    local entry = { fn = fn, active = true }
    handlers[#handlers + 1] = entry
    return {
      Disconnect = function()
        entry.active = false
      end,
    }
  end
  function sig:Fire(...)
    for i = 1, #handlers do
      local entry = handlers[i]
      if entry.active then
        entry.fn(...)
      end
    end
  end
  return sig
end

local Vec3MT = {}
Vec3MT.__index = Vec3MT

function Vec3MT:Length()
  return math.sqrt(self.x * self.x + self.y * self.y + self.z * self.z)
end

function Vec3MT.__add(a, b)
  return FakeSeEnv.new_vec3(a.x + b.x, a.y + b.y, a.z + b.z)
end

function Vec3MT.__sub(a, b)
  return FakeSeEnv.new_vec3(a.x - b.x, a.y - b.y, a.z - b.z)
end

function Vec3MT.__mul(a, b)
  if type(a) == "number" then
    return FakeSeEnv.new_vec3(a * b.x, a * b.y, a * b.z)
  end
  return FakeSeEnv.new_vec3(a.x * b, a.y * b, a.z * b)
end

function FakeSeEnv.new_vec3(x, y, z)
  local v = {
    x = x or 0,
    y = y or 0,
    z = z or 0,
  }
  v.X, v.Y, v.Z = v.x, v.y, v.z
  return setmetatable(v, Vec3MT)
end

local nextUnitId = 1

function FakeSeEnv.make_unit(unitType, props)
  local id = nextUnitId
  nextUnitId = nextUnitId + 1

  local attrs = {}
  local children = {}
  local parent = nil
  local pos = FakeSeEnv.new_vec3(0, 0, 0)
  local destroying = make_signal()

  local raw = {
    UnitId = id,
    UnitType = unitType or "Unit",
    Name = (props and props.Name) or (unitType or "Unit") .. "_" .. id,
    Visible = true,
    Destroying = destroying,
    _attrs = attrs,
    _children = children,
    _destroyed = false,
  }

  local mt = {
    __index = function(self, key)
      if key == "Parent" then
        return parent
      end
      return raw[key]
    end,
    __newindex = function(self, key, val)
      if key == "Parent" then
        if parent == val then
          return
        end
        if parent and parent._children then
          for i = #parent._children, 1, -1 do
            if parent._children[i] == self then
              table.remove(parent._children, i)
              break
            end
          end
        end
        parent = val
        if parent and parent._children then
          parent._children[#parent._children + 1] = self
        end
        return
      end
      raw[key] = val
    end,
  }

  local u = setmetatable({}, mt)

  function raw:GetAttribute(k)
    return attrs[k]
  end

  function raw:SetAttribute(k, v)
    attrs[k] = v
  end

  function raw:GetAttributes()
    local copy = {}
    for k, v in pairs(attrs) do
      copy[k] = v
    end
    return copy
  end

  function raw:GetChildren()
    local list = {}
    for i = 1, #children do
      list[i] = children[i]
    end
    return list
  end

  function raw:FindFirstChild(name)
    for i = 1, #children do
      if children[i].Name == name then
        return children[i]
      end
    end
    return nil
  end

  function raw:FindFirstChildOfClass(cls)
    for i = 1, #children do
      if children[i].UnitType == cls then
        return children[i]
      end
    end
    return nil
  end

  function raw:GetPosition()
    return pos
  end

  function raw:SetPosition(v)
    pos = FakeSeEnv.new_vec3(v.x or 0, v.y or 0, v.z or 0)
  end

  function raw:IsA(cls)
    return raw.UnitType == cls
  end

  function raw:Destroy()
    if raw._destroyed then
      return
    end
    raw._destroyed = true
    destroying:Fire()
    u.Parent = nil
  end

  if props then
    for k, v in pairs(props) do
      if k ~= "Parent" then
        u[k] = v
      end
    end
    if props.Parent then
      u.Parent = props.Parent
    end
  end

  return u
end

function FakeSeEnv.make_character(name)
  local char = FakeSeEnv.make_unit("EggyUnit", { Name = name or "Char" })
  local moveCalls = {}
  local jumpCalls = 0
  local disabledStates = {}
  char.Controller = {
    MaxHealth = 100,
    Health = 100,
    WalkSpeed = 6.0,
    JumpPower = 10.0,
    ClimbEnabled = true,
    LiftedEnabled = true,
    InertiaEnabled = true,
    OnCollisionEnter = make_signal(),
    _moveCalls = moveCalls,
    _jumpCalls = function()
      return jumpCalls
    end,
    Move = function(_, vec, rel)
      moveCalls[#moveCalls + 1] = {
        x = vec and vec.x or 0,
        y = vec and vec.y or 0,
        z = vec and vec.z or 0,
        rel = rel,
      }
    end,
    Jump = function()
      jumpCalls = jumpCalls + 1
    end,
    SetStateEnabled = function(_, state, enabled)
      disabledStates[state] = enabled
    end,
    _disabledStates = disabledStates,
  }
  return char
end

function FakeSeEnv.create(opts)
  opts = opts or {}
  local now = 0.0
  local playerAdded = make_signal()
  local playerRemoving = make_signal()
  local heartbeat = make_signal()
  local unitAddedSignals = {}
  local playersById = {}
  local remoteEvents = {}
  local tasks = {}
  local failCreateAsset = opts.failCreateAsset == true
  local createAssetCount = 0

  local World = FakeSeEnv.make_unit("World", { Name = "World" })

  function World:GetServerTime()
    return now
  end

  function World:GetDescendants()
    return {}
  end

  function World:GetUnitAddedSignal(unitType)
    if not unitAddedSignals[unitType] then
      unitAddedSignals[unitType] = make_signal()
    end
    return unitAddedSignals[unitType]
  end

  function World:CreateUnit(unitType, props)
    return FakeSeEnv.make_unit(unitType, props)
  end

  function World:CreateAsset(assetKey)
    createAssetCount = createAssetCount + 1
    if failCreateAsset then
      return nil
    end
    if assetKey == "map://preset/u801ef1a3a924db391741602e6eee295" then
      local attrUnit = FakeSeEnv.make_unit("Script", { Name = "AttrUnit", AssetId = assetKey })
      local link = FakeSeEnv.make_unit("PresetLink", { Name = "PresetLink", Parent = attrUnit })
      link:SetAttribute("PrefabType", "AttrUnit")
      return { attrUnit }
    end
    return { FakeSeEnv.make_unit("Unit", { Name = "Asset", AssetId = assetKey }) }
  end

  local Players = {
    PlayerAdded = playerAdded,
    PlayerRemoving = playerRemoving,
    GetPlayers = function()
      local list = {}
      for _, p in pairs(playersById) do
        list[#list + 1] = p
      end
      return list
    end,
    GetPlayerByUserId = function(_, uid)
      return playersById[uid]
    end,
  }

  local RunService = {
    Heartbeat = heartbeat,
    IsServer = function()
      return true
    end,
    IsClient = function()
      return false
    end,
    IsStudio = function()
      return opts.isStudio == true
    end,
  }

  local Task = {
    Spawn = function(_, fn)
      local handle = { cancelled = false }
      tasks[#tasks + 1] = handle
      fn()
      return handle
    end,
    Delay = function(_, _, fn)
      local handle = { cancelled = false }
      tasks[#tasks + 1] = handle
      if opts.runDelayedImmediately then
        fn()
      end
      return handle
    end,
    Cancel = function(_, handle)
      if handle then
        handle.cancelled = true
      end
    end,
    Wait = function() end,
  }

  local services = {
    World = World,
    Players = Players,
    RunService = RunService,
    Task = Task,
  }

  local gameObj = {
    GetService = function(_, name)
      return services[name]
    end,
    CreateUnit = function(_, unitType, props)
      return FakeSeEnv.make_unit(unitType, props)
    end,
    BindToClose = function() end,
  }

  local RemoteEvent = {
    New = function(name)
      if not remoteEvents[name] then
        local onServer = make_signal()
        local onClient = make_signal()
        remoteEvents[name] = {
          Name = name,
          OnServerEvent = onServer,
          OnClientEvent = onClient,
          FireServer = function(_, ...)
            onServer:Fire(...)
          end,
          FireAllClients = function(_, ...)
            onClient:Fire(...)
          end,
          FireClient = function(_, _, ...)
            onClient:Fire(...)
          end,
        }
      end
      return remoteEvents[name]
    end,
  }

  local Enums = {
    ControllerStateType = {
      EggyLiftStart = "EggyLiftStart",
      Climbing = "Climbing",
      EggyRush = "EggyRush",
      EggyRoll = "EggyRoll",
      Jumping = "Jumping",
      Moving = "Moving",
      Dead = "Dead",
    },
    RaycastFilterType = { Exclude = 0 },
    BodyType = { Static = 1 },
  }

  local env = {
    game = gameObj,
    World = World,
    Players = Players,
    RunService = RunService,
    Task = Task,
    RemoteEvent = RemoteEvent,
    Enums = Enums,
    Vector3 = { New = FakeSeEnv.new_vec3 },
    Color = { New = function(r, g, b, a) return { r = r, g = g, b = b, a = a } end },
    Color3 = { FromRGB = function(r, g, b) return { r = r, g = g, b = b } end },
    _playersById = playersById,
    set_time = function(t) now = t end,
    set_fail_create_asset = function(flag) failCreateAsset = flag == true end,
    get_create_asset_count = function() return createAssetCount end,
    add_player = function(userId, name, char)
      local c = char or FakeSeEnv.make_character(name or ("P" .. tostring(userId)))
      c.Parent = World
      local p = {
        UserId = userId,
        Character = c,
        CharacterAdded = make_signal(),
        LoseClient = make_signal(),
        GetName = function() return name or ("P" .. tostring(userId)) end,
      }
      playersById[userId] = p
      return p, c
    end,
  }

  ---安装到 Lua 全局并清空指定官方包 package.loaded 缓存，返回卸载函数
  function env.install_globals()
    local saved = {
      game = _G.game,
      RemoteEvent = _G.RemoteEvent,
      Enums = _G.Enums,
      Vector3 = _G.Vector3,
      mathVector3 = math.Vector3,
    }
    local savedLoaded = {}
    local prefixes = {
      "^common%.packages%.attr_rule%.",
      "^server%.packages%.attr_rule%.",
      "^client%.packages%.attr_rule%.",
      "^common%.packages%.official_ai_feature%.",
      "^server%.packages%.official_ai_feature%.",
      "^common%.packages%.ability_system%.",
      "^server%.packages%.ability_system%.",
    }
    for modName, modVal in pairs(package.loaded) do
      for i = 1, #prefixes do
        if modName:match(prefixes[i]) then
          savedLoaded[modName] = modVal
          package.loaded[modName] = nil
          break
        end
      end
    end

    _G.game = gameObj
    _G.RemoteEvent = RemoteEvent
    _G.Enums = Enums
    _G.Vector3 = env.Vector3
    math.Vector3 = FakeSeEnv.new_vec3

    return function()
      _G.game = saved.game
      _G.RemoteEvent = saved.RemoteEvent
      _G.Enums = saved.Enums
      _G.Vector3 = saved.Vector3
      math.Vector3 = saved.mathVector3
      for modName in pairs(package.loaded) do
        for i = 1, #prefixes do
          if modName:match(prefixes[i]) then
            package.loaded[modName] = nil
            break
          end
        end
      end
      for modName, modVal in pairs(savedLoaded) do
        package.loaded[modName] = modVal
      end
    end
  end

  return env
end

return FakeSeEnv
