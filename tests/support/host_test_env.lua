local Host = require("server.app.api").Host
local Config = require("common.kernel.api").Config

local HostTestEnv = {}

local function make_vec3(x, y, z)
  return { x = x or 0, y = y or 0, z = z or 0 }
end

local function make_controller()
  return {
    DisplayDistanceType = 1,
    HPBarShowMode = 2,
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
  }
end

function HostTestEnv.make_signal()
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

local function make_collision_groups()
  return {
    Default = true,
    Character = true,
    Creature = true,
    StaticBody = true,
  }
end

local function attach_collision_methods(unit)
  unit.collisionGroups = make_collision_groups()
  unit.AddCollisionWithGroup = function(self, groupName)
    self.collisionGroups[groupName] = true
  end
  unit.RemoveCollisionWithGroup = function(self, groupName)
    self.collisionGroups[groupName] = false
  end
  unit.GetCollisionWithGroups = function(self)
    local out = {}
    for k, enabled in pairs(self.collisionGroups) do
      if enabled then
        out[#out + 1] = k
      end
    end
    table.sort(out)
    return out
  end
end

function HostTestEnv.make_char(opts)
  opts = opts or {}
  local lookVector = opts.lookVector or { x = 0, y = 0, z = -1 }
  local pos = opts.pos or make_vec3(0, 2, 0)
  local char = {
    _label = opts.label,
    pos = { x = pos.x or 0, y = pos.y or 0, z = pos.z or 0 },
    yaw = opts.yaw or 0,
    scale = make_vec3(1, 1, 1),
    scaleHistory = {},
    attrs = {},
    Visible = true,
    destroyed = false,
    fresnelIntensity = 0,
    fresnelHistory = {},
    Controller = make_controller(),
    GetPosition = function(self)
      return self.pos
    end,
    GetYaw = function(self)
      return self.yaw
    end,
    SetPosition = function(self, v)
      self.pos = v
    end,
    GetScale = function(self)
      return self.scale
    end,
    SetScale = function(self, v)
      if type(v) ~= "table" or v.x == nil or v.y == nil or v.z == nil then
        error("attempt to index a " .. type(v) .. " value (local 'scale')")
      end
      self.scale = make_vec3(v.x, v.y, v.z)
      self.scaleHistory[#self.scaleHistory + 1] = self.scale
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
  attach_collision_methods(char)
  return char
end

function HostTestEnv.create(opts)
  opts = opts or {}
  local serverTime = opts.startTime or 0.0
  local closeCallbacks = {}
  local playerAdded = HostTestEnv.make_signal()
  local playerRemoving = HostTestEnv.make_signal()
  local heartbeat = HostTestEnv.make_signal()
  local purchaseCompleted = HostTestEnv.make_signal()
  local playerById = {}
  local createdUnits = {}
  local remoteEvents = {}
  local promptCalls = {}
  local raycastCalls = 0
  local deferredTaskSpawns = {}
  local yieldedTasks = {}
  local deferTaskSpawn = opts.deferTaskSpawn == true
  local archiveIds = opts.archiveIds
  if archiveIds == nil then
    archiveIds = {
      [Config.GLOBAL_ARCHIVE_NAMES.KILL] = 101,
      [Config.GLOBAL_ARCHIVE_NAMES.RESPAWN] = 102,
    }
  end
  local archiveTable = opts.archiveTable or {}
  local archiveReadCalls = {}
  local archiveSetCalls = {}
  local archiveByNameReadCalls = {}
  local archiveByNameSetCalls = {}
  local archiveIdLookups = {}
  local archiveReadHandler = opts.archiveReadHandler
  local archiveWriteHandler = opts.archiveWriteHandler
  local archiveByNameReadHandler = opts.archiveByNameReadHandler
  local archiveByNameWriteHandler = opts.archiveByNameWriteHandler
  local archiveIdHandler = opts.archiveIdHandler
  local embedRanks = opts.embedRanks or {}
  local embedRankCalls = {}
  local embedRankHandler = opts.embedRankHandler
  local playerNames = opts.playerNames or {}
  local displayNameCalls = {}
  local displayNameHandler = opts.displayNameHandler
  local analyticsEvents = {}
  local analyticsHandler = opts.analyticsHandler

  local function archive_field_for(key)
    if key == archiveIds[Config.GLOBAL_ARCHIVE_NAMES.KILL] then
      return "kill"
    end
    if key == archiveIds[Config.GLOBAL_ARCHIVE_NAMES.RESPAWN] then
      return "respawn"
    end
    return nil
  end

  local function archive_field_for_name(name)
    if name == Config.GLOBAL_ARCHIVE_NAMES.KILL then
      return "kill"
    end
    if name == Config.GLOBAL_ARCHIVE_NAMES.RESPAWN then
      return "respawn"
    end
    return nil
  end

  local function extract_uid(player)
    if player == nil then
      return nil
    end
    local ok, uid = pcall(function()
      return player.UserId
    end)
    if ok and uid ~= nil then
      return uid
    end
    local okLower, uidLower = pcall(function()
      return player.userId
    end)
    if okLower then
      return uidLower
    end
    return nil
  end

  local archiveService = {
    GetCustomArchiveIdByName = function(_, name)
      archiveIdLookups[#archiveIdLookups + 1] = { name = name }
      if archiveIdHandler then
        return archiveIdHandler(name)
      end
      return archiveIds[name]
    end,
    GetCustomArchive = function(_, player, key)
      local uid = extract_uid(player)
      archiveReadCalls[#archiveReadCalls + 1] = { userId = uid, key = key }
      if archiveReadHandler then
        return archiveReadHandler(player, key)
      end
      local row = uid ~= nil and archiveTable[uid] or nil
      if not row then
        return nil
      end
      local field = archive_field_for(key)
      if field then
        return row[field]
      end
      return row[key]
    end,
    SetCustomArchive = function(_, player, key, value)
      local uid = extract_uid(player)
      archiveSetCalls[#archiveSetCalls + 1] = { userId = uid, key = key, value = value }
      if archiveWriteHandler then
        archiveWriteHandler(player, key, value)
      end
      if uid == nil then
        return
      end
      local row = archiveTable[uid]
      if not row then
        row = {}
        archiveTable[uid] = row
      end
      local field = archive_field_for(key)
      row[field or key] = value
    end,
    GetCustomArchiveByName = function(_, player, name)
      local uid = extract_uid(player)
      archiveByNameReadCalls[#archiveByNameReadCalls + 1] = { userId = uid, name = name }
      if archiveByNameReadHandler then
        return archiveByNameReadHandler(player, name)
      end
      if archiveReadHandler then
        return archiveReadHandler(player, name)
      end
      local row = uid ~= nil and archiveTable[uid] or nil
      if not row then
        return nil
      end
      local field = archive_field_for_name(name)
      if field then
        return row[field]
      end
      return row[name]
    end,
    SetCustomArchiveByName = function(_, player, name, value)
      local uid = extract_uid(player)
      archiveByNameSetCalls[#archiveByNameSetCalls + 1] = { userId = uid, name = name, value = value }
      if archiveByNameWriteHandler then
        archiveByNameWriteHandler(player, name, value)
      elseif archiveWriteHandler then
        archiveWriteHandler(player, name, value)
      end
      if uid == nil then
        return
      end
      local row = archiveTable[uid]
      if not row then
        row = {}
        archiveTable[uid] = row
      end
      local field = archive_field_for_name(name)
      row[field or name] = value
    end,
  }

  local analyticsService = {
    LogCustomEvent = function(_, player, eventName, value, customData)
      local uid = extract_uid(player)
      if analyticsHandler then
        analyticsHandler(player, eventName, value, customData)
      end
      analyticsEvents[#analyticsEvents + 1] = {
        player = player,
        userId = uid,
        eventName = eventName,
        value = value,
        customData = customData,
        time = serverTime,
      }
    end,
  }

  local rankService = {
    GetEmbedRankListAsync = function(_, rankType, key, reverse)
      embedRankCalls[#embedRankCalls + 1] = {
        rankType = rankType,
        key = key,
        reverse = reverse,
        yieldable = coroutine.isyieldable(),
      }
      if not coroutine.isyieldable() then
        error("RankService:GetEmbedRankListAsync must be called in coroutine")
      end
      if embedRankHandler then
        return embedRankHandler(rankType, key, reverse)
      end
      if key == nil then
        return {}
      end
      local bucket = embedRanks[tostring(key)]
      if bucket == nil then
        bucket = embedRanks[key]
      end
      return bucket or {}
    end,
  }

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
        Position = props.Position,
        props = props,
        attrs = {},
        attrWrites = 0,
        children = {},
        destroyed = false,
        SetAttribute = function(unit, k, v)
          unit.attrs[k] = v
          unit.attrWrites = unit.attrWrites + 1
        end,
        Destroy = function(unit)
          unit.destroyed = true
        end,
      }
      if unitType == "Folder" then
        self.children[#self.children + 1] = u
      elseif unitType == "EggyUnit" then
        u.Controller = make_controller()
        u.Visible = true
        attach_collision_methods(u)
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
    GetNameFromUserIdAsync = function(_, uid)
      displayNameCalls[#displayNameCalls + 1] = {
        userId = uid,
        yieldable = coroutine.isyieldable(),
      }
      if displayNameHandler then
        return displayNameHandler(uid)
      end
      local resolved = playerNames[uid]
      if resolved == nil then
        resolved = playerNames[tostring(uid)]
      end
      if resolved ~= nil then
        return resolved
      end
      error("display name lookup failed for " .. tostring(uid))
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
      raycastCalls = raycastCalls + 1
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

  local taskService = {
    Spawn = function(_, fn)
      if deferTaskSpawn then
        deferredTaskSpawns[#deferredTaskSpawns + 1] = fn
        return { queued = true }
      end
      if opts.failTaskSpawn then
        error("Task.Spawn failed")
      end
      local co = coroutine.create(fn)
      local ok, err = coroutine.resume(co)
      if not ok then
        error(err)
      end
      if coroutine.status(co) == "suspended" then
        yieldedTasks[#yieldedTasks + 1] = co
      end
      return co
    end,
  }
  local services = {
    World = world,
    Players = playersService,
    RunService = runService,
    PhysicsService = physicsService,
    CommodityService = commodityService,
    Task = taskService,
  }
  if opts.taskServiceUnavailable then
    services.Task = nil
  end
  if opts.enableArchiveService ~= false then
    services.ArchiveService = archiveService
  end
  if opts.enableRankService ~= false then
    services.RankService = rankService
  end
  if opts.enableAnalyticsService ~= false then
    services.AnalyticsService = analyticsService
  end

  local permTable = opts.permTable or {}
  local storeSets = {}
  local permDataStore = nil
  local dataStoreNames = {}

  if opts.permTable ~= nil then
    permDataStore = {
      GetAsync = function(_, key)
        return permTable[key]
      end,
      SetAsync = function(_, key, val)
        permTable[key] = val
        storeSets[#storeSets + 1] = { key = key, val = val }
      end,
      UpdateAsync = function(_, key, transform)
        local val = transform(permTable[key])
        if val ~= nil then
          permTable[key] = val
          storeSets[#storeSets + 1] = { key = key, val = val }
        end
        return val
      end,
    }

    services.DataStoreService = {
      GetDataStore = function(_, name)
        dataStoreNames[#dataStoreNames + 1] = name
        return permDataStore
      end,
    }
  end

  local env = {
    Enums = {
      DisplayDistanceType = {
        None = 0,
        Viewer = 1,
        Subject = 2,
      },
      HpBarShowMode = {
        None = 0,
        Persistent = 1,
        NotFull = 2,
      },
      ControllerStateType = {
        EggyLiftStart = "EggyLiftStart",
        Climbing = "Climbing",
        EggyRush = "EggyRush",
        EggyRoll = "EggyRoll",
        Jumping = "Jumping",
        Dead = "Dead",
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
            OnServerEvent = HostTestEnv.make_signal(),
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
    local char
    if charOrFalse == false then
      char = nil
    elseif type(charOrFalse) == "table" then
      char = charOrFalse
    else
      char = HostTestEnv.make_char()
    end
    return {
      UserId = userId,
      Character = char,
      CharacterAdded = HostTestEnv.make_signal(),
      LoseClient = HostTestEnv.make_signal(),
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
    dataStoreNames = dataStoreNames,
    archiveTable = archiveTable,
    archiveReadCalls = archiveReadCalls,
    archiveSetCalls = archiveSetCalls,
    archiveByNameReadCalls = archiveByNameReadCalls,
    archiveByNameSetCalls = archiveByNameSetCalls,
    archiveIdLookups = archiveIdLookups,
    embedRankCalls = embedRankCalls,
    displayNameCalls = displayNameCalls,
    analyticsEvents = analyticsEvents,
    set_archive_read_handler = function(fn)
      archiveReadHandler = fn
    end,
    set_archive_write_handler = function(fn)
      archiveWriteHandler = fn
    end,
    set_archive_by_name_read_handler = function(fn)
      archiveByNameReadHandler = fn
    end,
    set_archive_by_name_write_handler = function(fn)
      archiveByNameWriteHandler = fn
    end,
    make_player = make_player,
    now = function()
      return serverTime
    end,
    tick = function(dt)
      local step = dt or (1 / 30)
      serverTime = serverTime + step
      heartbeat:Fire(step)
    end,
    set_online = function(player)
      playerById[player.UserId] = player
    end,
    set_offline = function(userId)
      playerById[userId] = nil
    end,
    current_player = function(userId)
      return playerById[userId]
    end,
    add_player = function(userId, name, addOpts)
      addOpts = addOpts or {}
      local char = addOpts.char or HostTestEnv.make_char()
      local player = make_player(userId, name, false)
      playerById[userId] = player
      playerAdded:Fire(player)
      player.Character = char
      player.CharacterAdded:Fire(char)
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
    get_raycast_calls = function()
      return raycastCalls
    end,
    set_raycast = function(fn)
      physicsService.Raycast = fn
    end,
    get_remote_event = function(name)
      return remoteEvents[name]
    end,
    flush_tasks = function()
      local guard = 0
      while #deferredTaskSpawns > 0 do
        guard = guard + 1
        if guard > 1000 then
          error("HostTestEnv.flush_tasks 超过最大迭代次数")
        end
        local fn = table.remove(deferredTaskSpawns, 1)
        local co = coroutine.create(fn)
        local ok, err = coroutine.resume(co)
        if not ok then
          error(err)
        end
        if coroutine.status(co) == "suspended" then
          yieldedTasks[#yieldedTasks + 1] = co
        end
      end
    end,
    get_pending_task_count = function()
      return #deferredTaskSpawns
    end,
    resume_yielded_tasks = function()
      local pending = yieldedTasks
      yieldedTasks = {}
      for index = 1, #pending do
        local co = pending[index]
        if coroutine.status(co) == "suspended" then
          local ok, err = coroutine.resume(co)
          if not ok then
            error(err)
          end
          if coroutine.status(co) == "suspended" then
            yieldedTasks[#yieldedTasks + 1] = co
          end
        end
      end
    end,
    get_yielded_task_count = function()
      return #yieldedTasks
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
      return Host.start(env, merged)
    end,
  }

  return env, driver
end

return HostTestEnv
