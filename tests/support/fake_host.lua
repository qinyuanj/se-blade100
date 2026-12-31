local KernelApi = require("common.kernel.api")
local Config = KernelApi.Config
local SpatialTopology = KernelApi.SpatialTopology
local ArchiveValues = KernelApi.ArchiveValues
local LeaderboardRows = KernelApi.LeaderboardRows

local FakeHost = {}
local CUSTOM_EVENT_FIELD_KEYS = { "CustomField01", "CustomField02", "CustomField03" }
local CUSTOM_EVENT_MAX_NAME_LEN = 50
local CUSTOM_EVENT_MAX_STR_LEN = 200
local atan2 = math.atan2 or math.atan
local PHYS_GRAVITY = 28.0
local PHYS_JUMP_VY = 7.6
local PHYS_ROLL_DURATION = 0.48
local PHYS_ROLL_SPEED = 11.5
local ICE_GRID_SIZE = Config.GRID_SIZE
local ICE_GRID_MAX_IDX = ICE_GRID_SIZE - 1
local ICE_GRID_HALF = Config.ARENA_HALF_EXTENT
local ICE_GRID_INV_CELL = 1.0 / Config.GRID_CELL_SIZE
local floor = math.floor
local function cmp_uid(a, b)
  return tostring(a) < tostring(b)
end
local BOT_CLIMB_JUMP_WINDOW_SEC = 0.50
local BOT_CLIMB_JUMP_BASE_TOL = 0.35

local function can_bot_lift_wall(isBotUnit, char, curY, segBaseY, clockNow)
  if not isBotUnit then
    return true
  end
  if curY > segBaseY + 0.05 then
    return true
  end
  return char._lastJumpAt ~= nil
    and (clockNow - char._lastJumpAt) <= BOT_CLIMB_JUMP_WINDOW_SEC
    and char._lastJumpY ~= nil
    and math.abs(char._lastJumpY - segBaseY) <= BOT_CLIMB_JUMP_BASE_TOL
end

local function make_lcg(seed)
  local state = seed or 123456789
  return function()
    state = (1103515245 * state + 12345) % 2147483648
    return state / 2147483648
  end
end

local function truncate_utf8_safe(str, maxBytes)
  if #str <= maxBytes then
    return str
  end
  local cut = maxBytes
  while cut > 0 do
    local b = string.byte(str, cut)
    if b < 128 or b >= 192 then
      break
    end
    cut = cut - 1
  end
  if cut <= 0 then
    return string.sub(str, 1, maxBytes)
  end
  local lead = string.byte(str, cut)
  local needed = 1
  if lead >= 240 then
    needed = 4
  elseif lead >= 224 then
    needed = 3
  elseif lead >= 192 then
    needed = 2
  end
  if cut + needed - 1 > maxBytes then
    cut = cut - 1
  end
  if cut <= 0 then
    return ""
  end
  return string.sub(str, 1, cut)
end

local function sanitize_custom_event_args(eventName, value, customData)
  if type(eventName) ~= "string" or eventName == "" then
    return nil
  end
  local cleanName = eventName:gsub("[^%w_]", "_")
  if #cleanName > CUSTOM_EVENT_MAX_NAME_LEN then
    cleanName = string.sub(cleanName, 1, CUSTOM_EVENT_MAX_NAME_LEN)
  end
  if cleanName == "" then
    return nil
  end
  local cleanVal = 1.0
  if value ~= nil then
    if type(value) ~= "number" or value ~= value or value == math.huge or value == -math.huge then
      return nil
    end
    cleanVal = value
  end
  local cleanData = {}
  if type(customData) == "table" then
    for i = 1, #CUSTOM_EVENT_FIELD_KEYS do
      local k = CUSTOM_EVENT_FIELD_KEYS[i]
      local v = customData[k]
      local vt = type(v)
      if vt == "string" then
        local cleaned = v:gsub("[,\"\r\n]", "_")
        cleanData[k] = truncate_utf8_safe(cleaned, CUSTOM_EVENT_MAX_STR_LEN)
      elseif vt == "boolean" then
        cleanData[k] = v
      elseif vt == "number" and v == v and v > -math.huge and v < math.huge then
        cleanData[k] = v
      end
    end
  end
  return cleanName, cleanVal, cleanData
end

function FakeHost.new(opts)
  opts = opts or {}
  local clockNow = opts.start_time or 0.0
  local lcg = make_lcg(opts.seed or 42)
  local seq = opts.rand_seq
  local seqIdx = 0

  local characters = {}
  local botUnits = {}
  local moveCalls = {}
  local jumpCalls = {}
  local rollCalls = {}
  local setClimbCalls = {}
  local moveIntents = {}
  local destroyedHistory = {}
  local permStorage = opts.perm_storage or {}
  local permLoadCalls = {}
  local permSaveCalls = {}
  local loadPermHandler = opts.load_perm_handler
  local savePermHandler = opts.save_perm_handler
  local promptGoodsCalls = {}
  local customEvents = {}
  local fxBatches = {}
  local uiMessages = {}
  local closeCallbacks = {}
  local iceBlocks = {}
  local worldDrops = {}
  local staticRaycast = opts.raycast_static
  local archiveIds = opts.archive_ids
  if archiveIds == nil then
    archiveIds = {
      [Config.GLOBAL_ARCHIVE_NAMES.KILL] = 101,
      [Config.GLOBAL_ARCHIVE_NAMES.RESPAWN] = 102,
    }
  end
  local archiveServiceAvailable = opts.archive_service_available ~= false
  local archiveData = {}
  local archiveWrites = {}
  local archiveReads = {}
  local archiveReadHandler = opts.load_archive_handler
  local archiveWriteHandler = opts.save_archive_handler
  local invalidArchivePlayers = {}
  local archiveSessions = {}
  local archiveSessionBindings = setmetatable({}, { __mode = "k" })
  local archiveIssuedTokens = setmetatable({}, { __mode = "k" })
  local archiveActiveTokens = {}
  local storage = {}
  local rankServiceAvailable = opts.rank_service_available ~= false
  local embedRanks = opts.embed_ranks or {}
  local embedRankCalls = {}
  local embedRankHandler = opts.embed_rank_handler
  local embedRankAsyncDeferred = opts.defer_embed_rank_async == true
  local embedRankAsyncUnavailable = opts.embed_rank_async_unavailable == true
  local pendingEmbedRankRequests = {}
  local archiveSaveAsyncDeferred = opts.defer_archive_save_async == true
  local archiveSaveAsyncUnavailable = opts.save_archive_async_unavailable == true
  local archiveSaveAsyncCalls = {}
  local pendingArchiveSaveRequests = {}
  local onlineDisplayNames = opts.online_display_names or {}
  local offlineDisplayNames = opts.display_names or {}
  local displayNameHandler = opts.display_name_handler
  local displayNameCache = {}
  local displayNameQueries = {}
  local archiveIdCache = {}

  local function seed_archive_values(seed)
    if type(seed) ~= "table" then
      return
    end
    local killId = archiveIds[Config.GLOBAL_ARCHIVE_NAMES.KILL]
    local respawnId = archiveIds[Config.GLOBAL_ARCHIVE_NAMES.RESPAWN]
    for userId, row in pairs(seed) do
      if type(row) == "table" then
        local rec = archiveData[userId] or {}
        if row.kill ~= nil and killId ~= nil then
          rec[killId] = row.kill
        end
        if row.respawn ~= nil and respawnId ~= nil then
          rec[respawnId] = row.respawn
        end
        archiveData[userId] = rec
      end
    end
  end
  seed_archive_values(opts.archive_values)

  local function extract_uid(player)
    if player == nil then
      return nil
    end
    if type(player) == "number" or type(player) == "string" then
      return player
    end
    if type(player) == "table" then
      return player.userId or player.UserId
    end
    return nil
  end

  local function resolve_fake_archive_player(player)
    if player == nil then
      return nil
    end
    local uid = extract_uid(player)
    if uid == nil then
      return nil
    end
    if type(player) == "table" and (player.valid == false or player.invalid == true) then
      return nil
    end
    if invalidArchivePlayers[uid] then
      return nil
    end
    local isRuntimeDescriptor = type(player) == "table"
      and player.UserId == nil and player.userId ~= nil
    if isRuntimeDescriptor then
      local token = player._hostSession
      if type(token) ~= "table" or token.active ~= true then
        return nil
      end
      if archiveIssuedTokens[token] ~= true then
        return nil
      end
      if archiveActiveTokens[uid] ~= token then
        return nil
      end
      if token.userId == nil or tostring(token.userId) ~= tostring(uid) then
        return nil
      end
      if token.storage ~= nil and token.storage ~= storage then
        return nil
      end
    end
    local session = archiveSessions[uid]
    if session ~= nil then
      if isRuntimeDescriptor then
        local token = player._hostSession
        if session.tracked == nil or session.current == nil or session.tracked ~= session.current then
          return nil
        end
        if session.token ~= nil then
          if token ~= session.token then
            return nil
          end
        elseif token.player ~= nil and token.player ~= session.current then
          return nil
        else
          return nil
        end
        local bound = archiveSessionBindings[player]
        if bound == nil then
          archiveSessionBindings[player] = session
        elseif bound ~= session then
          return nil
        end
        return session.current
      end
      if session.current ~= player then
        return nil
      end
      return session.current
    end
    return player
  end

  local clock = {}
  local world = {}
  local net = {}
  local platform = {}

  local ports = {
    clock = clock,
    world = world,
    net = net,
    storage = storage,
    platform = platform,
  }

  local ctrl = {
    ports = ports,
  }

  function clock.now()
    return clockNow
  end

  function clock.rand()
    if seq then
      seqIdx = seqIdx + 1
      if seq[seqIdx] ~= nil then
        return seq[seqIdx]
      end
    end
    return lcg()
  end

  local function apply_fake_climb_gate(char, enabled)
    char._cachedClimbEnabled = enabled
    char.controller.climbEnabled = enabled
    char.controller.states = char.controller.states or {}
    char.controller.states.Climbing = enabled
    char.controller.climbWriteCount = (char.controller.climbWriteCount or 0) + 1
  end

  function world.configure_character(userId)
    local char = characters[userId]
    if not char then
      char = {
        userId = userId,
        x = 0.0,
        y = 0.0,
        z = 0.0,
        yaw = 0.0,
        attrs = {},
        controller = {},
        visible = true,
        fresnel = { scale = 0, color = nil, intensity = 0 },
      }
      characters[userId] = char
    end
    local isBot = (char.isBot == true) or Config.is_bot_user_id(userId)
    local isDummy = (char.isDummy == true) or Config.is_dummy_user_id(userId)
    local climbEnabled = not (isBot or isDummy)
    char.controller.climbSpeed = Config.CLIMB_SPEED
    char.controller.liftedEnabled = false
    char.controller.states = {
      EggyLiftStart = false,
      Climbing = climbEnabled,
      EggyRush = true,
      EggyRoll = true,
      Jumping = true,
    }
    apply_fake_climb_gate(char, climbEnabled)
    if isBot then
      char.controller.inertiaEnabled = false
    end
    char.vy = 0.0
    char._rollBoostUntil = 0.0
    char._lastJumpAt = nil
    char._lastJumpY = nil
    char.configured = true
  end

  function world.create_dummy_unit(dummyUid, displayName, x, y, z)
    local char = characters[dummyUid]
    if not char then
      char = {
        userId = dummyUid,
        name = displayName or tostring(dummyUid),
        isDummy = true,
        x = x or 0.0,
        y = y or Config.SPAWN_DEFAULT_Y,
        z = z or 0.0,
        yaw = 0.0,
        attrs = {},
        controller = {},
        visible = true,
        fresnel = { scale = 0, color = nil, intensity = 0 },
      }
      characters[dummyUid] = char
    else
      char.name = displayName or char.name
      char.isDummy = true
      char.x = x or char.x or 0.0
      char.y = y or char.y or Config.SPAWN_DEFAULT_Y
      char.z = z or char.z or 0.0
    end
    char.attrs[Config.ATTRS.IS_DUMMY] = true
    char.attrs[Config.ATTRS.DUMMY_ID] = dummyUid
    return char
  end

  function world.create_bot_unit(botUid, displayName, x, y, z, appearanceSpec)
    local char = characters[botUid]
    if not char then
      char = {
        userId = botUid,
        name = displayName or tostring(botUid),
        isBot = true,
        x = x or 0.0,
        y = y or Config.SPAWN_DEFAULT_Y,
        z = z or 0.0,
        yaw = 0.0,
        attrs = {},
        controller = {},
        visible = true,
        fresnel = { scale = 0, color = nil, intensity = 0 },
        appearanceSpec = appearanceSpec,
      }
      characters[botUid] = char
    else
      char.name = displayName or char.name
      char.isBot = true
      char.x = x or char.x or 0.0
      char.y = y or char.y or Config.SPAWN_DEFAULT_Y
      char.z = z or char.z or 0.0
      char.appearanceSpec = appearanceSpec
    end
    char.attrs[Config.ATTRS.IS_BOT] = true
    char.attrs[Config.ATTRS.DUMMY_ID] = botUid
    char.attrs[Config.ATTRS.UNIT_ID] = botUid
    botUnits[botUid] = char
    return char
  end

  function world.move_player(userId, dirX, dirZ)
    local dx = dirX or 0.0
    local dz = dirZ or 0.0
    moveCalls[#moveCalls + 1] = {
      userId = userId,
      dirX = dx,
      dirZ = dz,
      time = clockNow,
    }
    local lenSq = dx * dx + dz * dz
    if lenSq > 1e-12 then
      local len = math.sqrt(lenSq)
      local nx = dx / len
      local nz = dz / len
      moveIntents[userId] = { x = nx, z = nz }
      local char = characters[userId]
      if char then
        char.forwardX = nx
        char.forwardZ = nz
        char.yaw = atan2(nz, nx)
        char._physicsActive = true
      end
    else
      moveIntents[userId] = { x = 0.0, z = 0.0 }
    end
  end

  function world.jump_player(userId)
    jumpCalls[#jumpCalls + 1] = {
      userId = userId,
      time = clockNow,
    }
    local char = characters[userId]
    if char and char.visible ~= false then
      local states = char.controller and char.controller.states
      if not states or states.Jumping ~= false then
        char._wantJump = true
        char._lastJumpAt = clockNow
        char._physicsActive = true
      end
    end
  end

  function world.set_climb_enabled(userId, enabled)
    local char = characters[userId]
    if not char or not char.controller then
      return false
    end
    local isDummy = (char.isDummy == true) or Config.is_dummy_user_id(userId)
    if isDummy then
      if char._cachedClimbEnabled ~= false then
        apply_fake_climb_gate(char, false)
      end
      return false
    end
    local isBot = (char.isBot == true) or Config.is_bot_user_id(userId)
    if not isBot then
      return char._cachedClimbEnabled ~= false
    end
    local wantEnabled = (enabled == true)
    local states = char.controller.states
    if wantEnabled and (
      char.visible == false
      or (states and (states.Jumping == false or states.EggyRoll == false))
    ) then
      wantEnabled = false
    end
    if char._cachedClimbEnabled == wantEnabled then
      return wantEnabled
    end
    apply_fake_climb_gate(char, wantEnabled)
    setClimbCalls[#setClimbCalls + 1] = {
      userId = userId,
      enabled = wantEnabled,
      time = clockNow,
    }
    return wantEnabled
  end

  function world.roll_player(userId)
    local char = characters[userId]
    if not char or char.visible == false then
      return false
    end
    if (char.isDummy == true) or Config.is_dummy_user_id(userId) then
      return false
    end
    local states = char.controller and char.controller.states
    if states and (states.EggyRoll == false or states.Jumping == false) then
      return false
    end
    rollCalls[#rollCalls + 1] = {
      userId = userId,
      time = clockNow,
    }
    char._wantRoll = true
    char._lastRollAt = clockNow
    char._physicsActive = true
    return true
  end

  function world.get_player_xyz(userId)
    local char = characters[userId]
    if not char then
      return nil
    end
    return char.x, char.y, char.z
  end

  function world.get_player_position(userId)
    local char = characters[userId]
    if not char then
      return nil
    end
    return char.x, char.y, char.z, char.yaw
  end

  function world.get_player_forward(userId)
    local char = characters[userId]
    if not char then
      return nil
    end
    if char.forwardX ~= nil and char.forwardZ ~= nil then
      return char.forwardX, char.forwardZ
    end
    local yaw = char.yaw or 0.0
    return math.cos(yaw), math.sin(yaw)
  end

  function world.teleport_player(userId, x, y, z)
    local char = characters[userId]
    if not char then
      char = {
        userId = userId,
        attrs = {},
        controller = {},
        visible = true,
        fresnel = { scale = 0, color = nil, intensity = 0 },
      }
      characters[userId] = char
    end
    char.x = x
    char.y = y
    char.z = z
    char.vy = 0.0
    char._rollRemain = 0.0
    char._wantJump = false
    char._wantRoll = false
    char._lastJumpAt = nil
    char._lastJumpY = nil
  end

  function world.raycast_static(ox, oy, oz, dx, dy, dz)
    if staticRaycast then
      return staticRaycast(ox, oy, oz, dx, dy, dz)
    end
    return nil
  end

  function world.sync_player(userId, attrs, controllerProps)
    local char = characters[userId]
    if not char then
      return
    end
    if attrs then
      for k, v in pairs(attrs) do
        char.attrs[k] = v
      end
    end
    if controllerProps then
      if controllerProps.maxHealth ~= nil then
        char.controller.maxHealth = controllerProps.maxHealth
      end
      if controllerProps.health ~= nil then
        char.controller.health = controllerProps.health
      end
      if controllerProps.walkSpeed ~= nil then
        char.controller.walkSpeed = controllerProps.walkSpeed
      end
      if controllerProps.jumpingEnabled ~= nil then
        char.controller.states = char.controller.states or {}
        char.controller.states.Jumping = controllerProps.jumpingEnabled
        local rollEnabled = controllerProps.rollEnabled
        if rollEnabled == nil then
          rollEnabled = controllerProps.jumpingEnabled
        end
        char.controller.states.EggyRoll = rollEnabled
        char.controller.states.EggyRush = controllerProps.jumpingEnabled
      elseif controllerProps.rollEnabled ~= nil then
        char.controller.states = char.controller.states or {}
        char.controller.states.EggyRoll = controllerProps.rollEnabled
      end
      if controllerProps.visible ~= nil then
        char.visible = controllerProps.visible
      end
      local isVirtual = (char.isBot == true) or (char.isDummy == true) or Config.is_virtual_user_id(userId)
      if isVirtual and char._cachedClimbEnabled == true then
        local st = char.controller.states
        if char.visible == false or (st and (st.Jumping == false or st.EggyRoll == false)) then
          apply_fake_climb_gate(char, false)
        end
      end
      if controllerProps.scale ~= nil and char.scale ~= controllerProps.scale then
        char.scale = controllerProps.scale
        char.scaleWriteCount = (char.scaleWriteCount or 0) + 1
      end
      if controllerProps.fresnel ~= nil then
        char.fresnel = {
          mode = controllerProps.fresnel.mode,
          scale = controllerProps.fresnel.scale,
          color = controllerProps.fresnel.color,
          intensity = controllerProps.fresnel.intensity,
        }
      end
    end
  end

  function world.destroy_character(userId)
    local char = characters[userId]
    local climbBefore = char and char.controller and char.controller.climbEnabled or false
    if char then
      characters[userId] = nil
    end
    botUnits[userId] = nil
    moveIntents[userId] = nil
    destroyedHistory[#destroyedHistory + 1] = {
      userId = userId,
      time = clockNow,
      climbEnabledBeforeDestroy = climbBefore,
    }
  end

  function world.upsert_ice_block(id, kind, x, y, z, hp, maxHp, rewardKind, rewardId)
    iceBlocks[id] = {
      id = id,
      kind = kind,
      x = x,
      y = y,
      z = z,
      hp = hp,
      maxHp = maxHp,
      rewardKind = rewardKind,
      rewardId = rewardId,
    }
  end

  function world.remove_ice_block(id)
    iceBlocks[id] = nil
  end

  function world.upsert_world_drop(drop)
    if not drop then
      return
    end
    worldDrops[drop.id] = {
      id = drop.id,
      source = drop.source,
      rewardKind = drop.rewardKind,
      rewardId = drop.rewardId,
      rewardType = drop.rewardType,
      originX = drop.originX,
      originZ = drop.originZ,
      x = drop.x,
      y = drop.y,
      z = drop.z,
      spawnAt = drop.spawnAt,
      unlockAt = drop.unlockAt,
      expireAt = drop.expireAt,
      blinkAt = drop.blinkAt,
    }
  end

  function world.remove_world_drop(id)
    worldDrops[id] = nil
  end

  function net.broadcast_fx(events)
    fxBatches[#fxBatches + 1] = events
  end

  function net.send_ui(userId, payload)
    if Config.is_virtual_user_id(userId) then
      return
    end
    uiMessages[#uiMessages + 1] = { target = userId, payload = payload }
  end

  function net.broadcast_ui(payload)
    uiMessages[#uiMessages + 1] = { target = "all", payload = payload }
  end

  function storage.load_perm(userId)
    permLoadCalls[#permLoadCalls + 1] = userId
    if loadPermHandler then
      return loadPermHandler(userId)
    end
    return permStorage[userId], true
  end

  function storage.save_perm(userId, data, mergeRecord)
    local toWrite = data
    if type(mergeRecord) == "function" then
      toWrite = mergeRecord(permStorage[userId], data)
      if toWrite == nil then
        return false, "merge_aborted"
      end
    end
    permSaveCalls[#permSaveCalls + 1] = { userId = userId, data = toWrite, time = clockNow }
    if savePermHandler then
      local ok, err = savePermHandler(userId, toWrite)
      if not ok then
        return false, err or "save_failed"
      end
    end
    permStorage[userId] = toWrite
    return true, nil
  end

  function storage.resolve_archive_id(name)
    if type(name) ~= "string" or name == "" then
      return nil, "invalid_archive_name"
    end
    local cached = archiveIdCache[name]
    if cached ~= nil then
      return cached, nil
    end
    if not archiveServiceAvailable then
      local reason = "ArchiveService unavailable"
      return nil, reason
    end
    local id = archiveIds[name]
    if type(id) ~= "number" or id ~= math.floor(id) then
      local reason = "archive_not_configured:" .. name
      return nil, reason
    end
    archiveIdCache[name] = id
    return id, nil
  end

  local function is_fake_archive_not_configured_reason(reason)
    return type(reason) == "string" and reason:find("archive_not_configured:", 1, true) ~= nil
  end

  local function resolve_fake_archive_kinds()
    local killId, killErr = storage.resolve_archive_id(Config.GLOBAL_ARCHIVE_NAMES.KILL)
    local respawnId, respawnErr = storage.resolve_archive_id(Config.GLOBAL_ARCHIVE_NAMES.RESPAWN)
    return {
      kill = { id = killId, err = killErr },
      respawn = { id = respawnId, err = respawnErr },
    }
  end

  function storage.load_player_archives(player)
    local resolvedPlayer = resolve_fake_archive_player(player)
    if resolvedPlayer == nil then
      return false, nil, "invalid_player"
    end
    local targets = resolve_fake_archive_kinds()
    local userId = extract_uid(resolvedPlayer)
    local entries = {}
    local errors = {}
    local anyFailed = false
    for _, kind in ipairs({ "kill", "respawn" }) do
      local target = targets[kind]
      local id = target.id
      local resolveErr = target.err
      if type(id) ~= "number" or id ~= math.floor(id) then
        if is_fake_archive_not_configured_reason(resolveErr) then
          entries[kind] = {
            configured = false,
            ok = true,
            skipped = true,
            reason = resolveErr,
          }
        else
          local reason = resolveErr or "archive_unavailable"
          entries[kind] = {
            configured = true,
            ok = false,
            error = reason,
          }
          anyFailed = true
          errors[#errors + 1] = reason
        end
      else
        archiveReads[#archiveReads + 1] = { userId = userId, key = id }
        local value
        local readOk = true
        local readErr = nil
        if archiveReadHandler then
          local ok, result = pcall(archiveReadHandler, resolvedPlayer, id)
          if not ok then
            readOk = false
            readErr = tostring(result)
          else
            value = result
          end
        else
          local rec = archiveData[userId]
          value = rec and rec[id] or nil
        end
        if not readOk then
          entries[kind] = {
            configured = true,
            ok = false,
            error = readErr,
          }
          anyFailed = true
          errors[#errors + 1] = readErr
        else
          local parsed, parseErr = ArchiveValues.parse_stored_value(value)
          if parsed == nil then
            entries[kind] = {
              configured = true,
              ok = false,
              error = parseErr,
            }
            anyFailed = true
            errors[#errors + 1] = parseErr
          else
            entries[kind] = {
              configured = true,
              ok = true,
              value = parsed,
            }
          end
        end
      end
    end
    if anyFailed then
      local reason = table.concat(errors, "; ")
      return false, entries, reason
    end
    return true, entries, nil
  end

  function storage.save_player_archives(player, values)
    local resolvedPlayer = resolve_fake_archive_player(player)
    if resolvedPlayer == nil then
      return false, nil, "invalid_player"
    end
    if type(values) ~= "table" then
      return false, nil, "invalid_values"
    end
    for _, kind in ipairs({ "kill", "respawn" }) do
      local value = values[kind]
      if value ~= nil and not ArchiveValues.is_valid_count(value) then
        return false, {
          kill = { configured = true, ok = false, error = "invalid_values" },
          respawn = { configured = true, ok = false, error = "invalid_values" },
        }, "invalid_values"
      end
    end
    local targets = resolve_fake_archive_kinds()
    local userId = extract_uid(resolvedPlayer)
    local rec = archiveData[userId] or {}
    archiveData[userId] = rec
    local result = {}
    local errors = {}
    local anyFailed = false
    local wroteAny = false
    local writtenKill = nil
    local writtenRespawn = nil
    for _, kind in ipairs({ "kill", "respawn" }) do
      local target = targets[kind]
      local id = target.id
      local resolveErr = target.err
      local value = values[kind]
      if type(id) ~= "number" or id ~= math.floor(id) then
        if is_fake_archive_not_configured_reason(resolveErr) then
          result[kind] = {
            configured = false,
            ok = true,
            skipped = true,
            reason = resolveErr,
          }
        else
          local reason = resolveErr or "archive_unavailable"
          result[kind] = {
            configured = true,
            ok = false,
            error = reason,
          }
          anyFailed = true
          errors[#errors + 1] = reason
        end
      elseif value == nil then
        result[kind] = {
          configured = true,
          ok = true,
          skipped = true,
          reason = "not_provided",
        }
      elseif not ArchiveValues.is_valid_count(value) then
        result[kind] = {
          configured = true,
          ok = false,
          error = "invalid_values",
        }
        anyFailed = true
        errors[#errors + 1] = "invalid_values"
      else
        local writeOk = true
        local writeErr = nil
        if archiveWriteHandler then
          local ok, err = pcall(archiveWriteHandler, resolvedPlayer, id, value)
          if not ok then
            writeOk = false
            writeErr = tostring(err)
          elseif err == false then
            writeOk = false
            writeErr = "write_failed"
          end
        end
        if not writeOk then
          result[kind] = {
            configured = true,
            ok = false,
            error = writeErr,
          }
          anyFailed = true
          errors[#errors + 1] = writeErr
        else
          rec[id] = value
          wroteAny = true
          if kind == "kill" then
            writtenKill = value
          else
            writtenRespawn = value
          end
          result[kind] = {
            configured = true,
            ok = true,
            value = value,
          }
        end
      end
    end
    if anyFailed then
      local reason = table.concat(errors, "; ")
      return false, result, reason
    end
    if wroteAny then
      archiveWrites[#archiveWrites + 1] = {
        player = resolvedPlayer,
        userId = userId,
        kill = writtenKill,
        respawn = writtenRespawn,
        killArchiveId = targets.kill.id,
        respawnArchiveId = targets.respawn.id,
        time = clockNow,
      }
    end
    return true, result, nil
  end

  local function clamp_fake_embed_limit(limit)
    local maxRows = Config.LEADERBOARD_TOP_LIMIT
    if type(limit) == "number" then
      maxRows = math.floor(limit)
      if maxRows > Config.LEADERBOARD_TOP_LIMIT then
        maxRows = Config.LEADERBOARD_TOP_LIMIT
      end
    end
    return maxRows
  end

  local function query_fake_embed_rank(archiveId, maxRows)
    if maxRows <= 0 then
      return {}
    end
    if not rankServiceAvailable then
      return {}
    end
    local rows
    if embedRankHandler then
      local ok, result = pcall(embedRankHandler, archiveId)
      if not ok then
        return {}
      end
      rows = result
    else
      rows = embedRanks[tostring(archiveId)]
      if rows == nil then
        rows = embedRanks[archiveId]
      end
    end
    if type(rows) ~= "table" then
      return {}
    end
    return LeaderboardRows.normalize_fetched(rows, maxRows)
  end

  function storage.fetch_embed_rank(archiveId, limit)
    embedRankCalls[#embedRankCalls + 1] = {
      archiveId = archiveId,
      key = archiveId ~= nil and tostring(archiveId) or nil,
      limit = limit,
    }
    if archiveId == nil then
      return {}
    end
    local maxRows = clamp_fake_embed_limit(limit)
    if maxRows <= 0 then
      return {}
    end
    return query_fake_embed_rank(archiveId, maxRows)
  end

  function storage.fetch_embed_rank_async(archiveId, limit, onComplete)
    if type(onComplete) ~= "function" then
      return false
    end
    if embedRankAsyncUnavailable then
      return false
    end
    embedRankCalls[#embedRankCalls + 1] = {
      archiveId = archiveId,
      key = archiveId ~= nil and tostring(archiveId) or nil,
      limit = limit,
      async = true,
    }
    if archiveId == nil then
      pcall(onComplete, {})
      return true
    end
    local maxRows = clamp_fake_embed_limit(limit)
    if maxRows <= 0 then
      pcall(onComplete, {})
      return true
    end
    if embedRankAsyncDeferred then
      local request = {
        archiveId = archiveId,
        done = false,
        onComplete = onComplete,
      }
      function request.complete(rowsOverride)
        if request.done then
          return
        end
        request.done = true
        local rows = rowsOverride
        if rows == nil then
          rows = query_fake_embed_rank(archiveId, maxRows)
        end
        pcall(request.onComplete, type(rows) == "table" and rows or {})
      end
      pendingEmbedRankRequests[#pendingEmbedRankRequests + 1] = request
      return true
    end
    local rows = query_fake_embed_rank(archiveId, maxRows)
    pcall(onComplete, rows)
    return true
  end

  function storage.save_player_archives_async(player, killValue, respawnValue, onComplete)
    if type(onComplete) ~= "function" or archiveSaveAsyncUnavailable then
      return false
    end
    if resolve_fake_archive_player(player) == nil then
      return false
    end
    local scheduledState = type(player) == "table" and player.globalArchive or nil
    local scheduledEpoch = type(scheduledState) == "table" and scheduledState.cancelEpoch or nil
    local scheduledToken = type(player) == "table" and player._hostSession or nil
    local request = {
      player = player,
      killValue = killValue,
      respawnValue = respawnValue,
      onComplete = onComplete,
      done = false,
    }
    function request.complete()
      if request.done then
        return
      end
      request.done = true
      local liveState = type(player) == "table" and player.globalArchive or nil
      local staleWrite = type(scheduledState) == "table" and liveState ~= scheduledState
      if resolve_fake_archive_player(player) == nil then
        staleWrite = true
      end
      if type(player) == "table" and player._hostSession ~= scheduledToken then
        staleWrite = true
      end
      if not staleWrite and type(liveState) == "table" then
        if liveState.sessionActive == false then
          staleWrite = true
        elseif scheduledEpoch ~= nil and liveState.cancelEpoch ~= scheduledEpoch then
          staleWrite = true
        end
      end
      if staleWrite then
        pcall(onComplete, player, killValue, respawnValue, false, nil)
        return
      end
      local values = {}
      if killValue ~= nil then
        values.kill = killValue
      end
      if respawnValue ~= nil then
        values.respawn = respawnValue
      end
      local callOk, saveOk, result = pcall(storage.save_player_archives, player, values)
      local succeeded = callOk and saveOk == true
      pcall(onComplete, player, killValue, respawnValue, succeeded, callOk and result or nil)
    end
    archiveSaveAsyncCalls[#archiveSaveAsyncCalls + 1] = request
    if archiveSaveAsyncDeferred then
      pendingArchiveSaveRequests[#pendingArchiveSaveRequests + 1] = request
      return true
    end
    request.complete()
    return true
  end

  local function normalize_fake_display_name(value)
    if type(value) ~= "string" or value == "" then
      return nil
    end
    return value
  end

  function storage.resolve_display_name(rankKey)
    if rankKey == nil then
      return nil
    end
    local key = tostring(rankKey)
    if key == "" then
      return nil
    end
    local online = normalize_fake_display_name(onlineDisplayNames[key])
    if online and online ~= key then
      displayNameCache[key] = online
      return online
    end
    local cached = displayNameCache[key]
    if cached ~= nil then
      if cached == false then
        return nil
      end
      return cached
    end
    displayNameQueries[#displayNameQueries + 1] = key
    local resolved
    if displayNameHandler then
      local ok, result = pcall(displayNameHandler, key)
      if ok then
        resolved = normalize_fake_display_name(result)
      end
    else
      resolved = normalize_fake_display_name(offlineDisplayNames[key])
    end
    if resolved then
      displayNameCache[key] = resolved
      return resolved
    end
    displayNameCache[key] = false
    return nil
  end

  function storage.resolve_display_name_async(rankKey, onComplete)
    if type(onComplete) ~= "function" then
      return false
    end
    local ok, resolved = pcall(storage.resolve_display_name, rankKey)
    pcall(onComplete, ok and resolved or nil)
    return true
  end

  function platform.create_session_token(userId)
    local previous = archiveActiveTokens[userId]
    if previous ~= nil then
      previous.active = false
      archiveIssuedTokens[previous] = nil
    end
    local token = {
      userId = userId,
      active = true,
      storage = storage,
    }
    archiveIssuedTokens[token] = true
    archiveActiveTokens[userId] = token
    return token
  end

  function platform.get_session_token(userId)
    local active = archiveActiveTokens[userId]
    if type(active) == "table"
      and active.active == true
      and archiveIssuedTokens[active] == true
    then
      return active
    end
    return nil
  end

  function platform.finish_session_token(userId, token)
    if type(token) == "table" then
      token.active = false
      archiveIssuedTokens[token] = nil
    end
    if token == nil then
      local active = archiveActiveTokens[userId]
      if type(active) == "table" then
        active.active = false
        archiveIssuedTokens[active] = nil
      end
      archiveActiveTokens[userId] = nil
    elseif archiveActiveTokens[userId] == token then
      archiveActiveTokens[userId] = nil
    end
  end

  function platform.is_session_token_current(userId, token)
    return type(token) == "table"
      and token.active == true
      and archiveIssuedTokens[token] == true
      and archiveActiveTokens[userId] == token
      and token.userId ~= nil
      and tostring(token.userId) == tostring(userId)
      and (token.storage == nil or token.storage == storage)
  end

  function platform.bind_to_close(fn)
    closeCallbacks[#closeCallbacks + 1] = fn
  end

  function platform.prompt_goods(userId, goodsId)
    if Config.is_virtual_user_id(userId) then
      return
    end
    promptGoodsCalls[#promptGoodsCalls + 1] = { userId = userId, goodsId = goodsId, time = clockNow }
  end

  function platform.log_custom_event(playerOrUserId, eventName, value, customData)
    local userId = extract_uid(playerOrUserId)
    if userId == nil or Config.is_virtual_user_id(userId) then
      return false
    end
    if type(playerOrUserId) == "table" and (playerOrUserId.isDummy == true or playerOrUserId.isBot == true) then
      return false
    end
    local char = characters[userId]
    if char and (char.isDummy == true or char.isBot == true) then
      return false
    end
    local resolvedPlayer = nil
    if type(playerOrUserId) == "table" then
      resolvedPlayer = resolve_fake_archive_player(playerOrUserId)
      if resolvedPlayer == nil then
        return false
      end
    else
      if invalidArchivePlayers[userId] then
        return false
      end
      local session = archiveSessions[userId]
      if session ~= nil then
        if session.current == nil then
          return false
        end
        resolvedPlayer = session.current
      elseif char == nil and archiveActiveTokens[userId] == nil then
        return false
      end
    end
    local cleanName, cleanVal, cleanData = sanitize_custom_event_args(eventName, value, customData)
    if cleanName == nil then
      return false
    end
    customEvents[#customEvents + 1] = {
      userId = userId,
      player = resolvedPlayer,
      eventName = cleanName,
      value = cleanVal,
      customData = cleanData,
      time = clockNow,
    }
    return true
  end

  function ctrl:step_physics(stepDt, runtimeOrIce)
    if not stepDt or stepDt <= 0 then
      return
    end

    local blocks = iceBlocks
    local iceGrid = nil
    if type(runtimeOrIce) == "table" then
      if type(runtimeOrIce.arena) == "table" and type(runtimeOrIce.arena.get_ice_view) == "function" then
        blocks, iceGrid = runtimeOrIce.arena:get_ice_view()
      elseif type(runtimeOrIce.get_room_snapshot) == "function" then
        blocks = runtimeOrIce:get_room_snapshot().iceBlocks
      else
        blocks = runtimeOrIce
      end
    end

    local uidSet = {}
    local uids = {}
    for uid, intent in pairs(moveIntents) do
      if intent and (intent.x ~= 0.0 or intent.z ~= 0.0) then
        uidSet[uid] = true
        uids[#uids + 1] = uid
      end
    end
    for uid, char in pairs(characters) do
      if not uidSet[uid] and char and char.visible ~= false then
        local vy = char.vy or 0.0
        local rollRem = char._rollRemain or 0.0
        if char._wantJump or char._wantRoll or vy ~= 0.0 or rollRem > 0.0 then
          uidSet[uid] = true
          uids[#uids + 1] = uid
        elseif char._physicsActive then
          local curY = char.y or 0.0
          local supY = SpatialTopology.resolve_support_y(char.x or 0.0, curY, char.z or 0.0)
          if math.abs(curY - supY) > 1e-4 then
            uidSet[uid] = true
            uids[#uids + 1] = uid
          end
        end
      end
    end
    if #uids == 0 then
      return
    end
    if #uids > 1 then
      table.sort(uids, cmp_uid)
    end

    local minIceDist = Config.BODY_RADIUS + Config.ICE_BLOCK_RADIUS
    local minIceDistSq = minIceDist * minIceDist
    local half = Config.ARENA_HALF_EXTENT
    local climbPortals = SpatialTopology.CLIMB_PORTALS

    for i = 1, #uids do
      local uid = uids[i]
      local char = characters[uid]
      if char and char.visible ~= false then
        local intent = moveIntents[uid]
        local dirX = intent and intent.x or 0.0
        local dirZ = intent and intent.z or 0.0
        local oldX = char.x or 0.0
        local curY = char.y or 0.0
        local oldZ = char.z or 0.0
        local vy = char.vy or 0.0
        local rollRem = char._rollRemain or 0.0

        local states = char.controller and char.controller.states
        local canMove = not (states and states.Jumping == false)
        if not canMove then
          dirX = 0.0
          dirZ = 0.0
          char._wantJump = false
          char._wantRoll = false
          rollRem = 0.0
        end

        local curSupportY = SpatialTopology.resolve_support_y(oldX, curY, oldZ)
        local onGround = (curY <= curSupportY + 0.08) and (vy <= 0.0)

        if char._wantJump then
          char._wantJump = false
          if onGround then
            vy = PHYS_JUMP_VY
            char._lastJumpY = curY
            char._lastJumpAt = clockNow
          end
        end

        if char._wantRoll then
          char._wantRoll = false
          if canMove then
            rollRem = PHYS_ROLL_DURATION
          end
        end

        local walkSpeed = (char.controller and char.controller.walkSpeed)
        if walkSpeed == nil then
          walkSpeed = Config.BASE_WALK_SPEED
        end
        local moveSpeed = walkSpeed
        local moveDirX = dirX
        local moveDirZ = dirZ
        if rollRem > 0.0 and canMove then
          if moveSpeed < PHYS_ROLL_SPEED then
            moveSpeed = PHYS_ROLL_SPEED
          end
          if moveDirX == 0.0 and moveDirZ == 0.0 then
            moveDirX = char.forwardX or math.cos(char.yaw or 0.0)
            moveDirZ = char.forwardZ or math.sin(char.yaw or 0.0)
          end
          rollRem = rollRem - stepDt
          if rollRem < 0.0 then
            rollRem = 0.0
          end
        end

        local nx = oldX
        local nz = oldZ
        if moveSpeed > 0.0 and (moveDirX ~= 0.0 or moveDirZ ~= 0.0) then
          nx = oldX + moveDirX * moveSpeed * stepDt
          nz = oldZ + moveDirZ * moveSpeed * stepDt
        end

        local isClimbingWall = false
        local isBotUnit = (char.isBot == true) or Config.is_bot_user_id(uid)
        local climbEnabled = (char.controller and char.controller.climbEnabled == true) and canMove
        local climbSpeed = (char.controller and char.controller.climbSpeed) or Config.CLIMB_SPEED
        for cIdx = 1, #climbPortals do
          local cp = climbPortals[cIdx]
          local lat = (cp.widthAxis == "x") and nx or nz
          if lat >= cp.minLateral and lat <= cp.maxLateral then
            local usableMin = cp.usableMinLateral or cp.minLateral
            local usableMax = cp.usableMaxLateral or cp.maxLateral
            local inUsableWidth = (lat >= usableMin and lat <= usableMax)
            local inward = (cp.widthAxis == "x") and cp.normalZ or cp.normalX
            local oldAlong = (cp.widthAxis == "x") and oldZ or oldX
            local newAlong = (cp.widthAxis == "x") and nz or nx
            local oldDepth = (oldAlong - cp.outerCoord) * inward
            local newDepth = (newAlong - cp.outerCoord) * inward
            local pushDot = moveDirX * cp.normalX + moveDirZ * cp.normalZ

            if curY >= (cp.baseY - 0.25) and curY < (cp.stepY - 1e-4)
              and oldDepth <= 0.08 and newDepth >= -0.05
            then
              if climbEnabled and inUsableWidth and pushDot > 0.2 then
                isClimbingWall = true
                vy = 0.0
                -- 真实 SE 引擎约束：服务端虚拟 EggyUnit 仅贴墙 Move 进入 Climbing 但零垂直抬升，
                -- 必须由本段 Jump() 触发起跳翻越才能越上 1.8m 墙体；真人玩家保持原生连续攀爬。
                local clampedAlong = cp.outerCoord - 0.01 * inward
                if can_bot_lift_wall(isBotUnit, char, curY, cp.baseY, clockNow) then
                  curY = math.min(cp.stepY, curY + climbSpeed * stepDt)
                  if curY >= cp.stepY - 1e-4 then
                    curY = cp.stepY
                    clampedAlong = cp.outerCoord + 0.08 * inward
                  end
                end
                if cp.widthAxis == "x" then
                  nz = clampedAlong
                else
                  nx = clampedAlong
                end
              elseif newDepth > -0.01 then
                local clampedAlong = cp.outerCoord - 0.01 * inward
                if cp.widthAxis == "x" then
                  nz = clampedAlong
                else
                  nx = clampedAlong
                end
              end
              break
            end

            if curY >= (cp.stepY - 0.25) and curY < (cp.topY - 1e-4)
              and oldDepth >= -0.05 and oldDepth <= (cp.stepDepth + 0.08)
              and newDepth >= (cp.stepDepth - 0.05)
            then
              if climbEnabled and pushDot > 0.2 then
                isClimbingWall = true
                vy = 0.0
                local clampedAlong = cp.wall2Coord - 0.01 * inward
                if can_bot_lift_wall(isBotUnit, char, curY, cp.stepY, clockNow) then
                  curY = math.min(cp.topY, curY + climbSpeed * stepDt)
                  if curY >= cp.topY - 1e-4 then
                    curY = cp.topY
                    clampedAlong = cp.wall2Coord + 0.12 * inward
                  end
                end
                if cp.widthAxis == "x" then
                  nz = clampedAlong
                else
                  nx = clampedAlong
                end
              elseif newDepth > (cp.stepDepth - 0.01) then
                local clampedAlong = cp.wall2Coord - 0.01 * inward
                if cp.widthAxis == "x" then
                  nz = clampedAlong
                else
                  nx = clampedAlong
                end
              end
              break
            end
          end
        end

        if blocks and (nx ~= oldX or nz ~= oldZ) then
          local maxHeightDiff = Config.MAX_HEIGHT_DIFF
          if iceGrid and iceGrid.cells and iceGrid.lens then
            local cells = iceGrid.cells
            local lens = iceGrid.lens
            local queryPad = minIceDist * 2.0
            local xMin = floor((nx - queryPad + ICE_GRID_HALF) * ICE_GRID_INV_CELL)
            local xMax = floor((nx + queryPad + ICE_GRID_HALF) * ICE_GRID_INV_CELL)
            local zMin = floor((nz - queryPad + ICE_GRID_HALF) * ICE_GRID_INV_CELL)
            local zMax = floor((nz + queryPad + ICE_GRID_HALF) * ICE_GRID_INV_CELL)
            if xMin < 0 then xMin = 0 elseif xMin > ICE_GRID_MAX_IDX then xMin = ICE_GRID_MAX_IDX end
            if xMax < 0 then xMax = 0 elseif xMax > ICE_GRID_MAX_IDX then xMax = ICE_GRID_MAX_IDX end
            if zMin < 0 then zMin = 0 elseif zMin > ICE_GRID_MAX_IDX then zMin = ICE_GRID_MAX_IDX end
            if zMax < 0 then zMax = 0 elseif zMax > ICE_GRID_MAX_IDX then zMax = ICE_GRID_MAX_IDX end
            for gx = xMin, xMax do
              local rowOff = gx * ICE_GRID_SIZE + 1
              for gz = zMin, zMax do
                local key = rowOff + gz
                local len = lens[key]
                if len and len > 0 then
                  local bucket = cells[key]
                  for bi = 1, len do
                    local ice = bucket[bi]
                    if ice and (ice.hp == nil or ice.hp > 0) and ice.x ~= nil and ice.z ~= nil then
                      local iceY = ice.y or 0.0
                      if math.abs(curY - iceY) <= maxHeightDiff then
                        local dx = nx - ice.x
                        local dz = nz - ice.z
                        local d2 = dx * dx + dz * dz
                        if d2 < minIceDistSq then
                          if d2 > 1e-12 then
                            local d = math.sqrt(d2)
                            nx = ice.x + (dx / d) * minIceDist
                            nz = ice.z + (dz / d) * minIceDist
                          else
                            nx = ice.x + minIceDist
                          end
                        end
                      end
                    end
                  end
                end
              end
            end
          else
            for _, ice in pairs(blocks) do
              if ice and (ice.hp == nil or ice.hp > 0) and ice.x ~= nil and ice.z ~= nil then
                local iceY = ice.y or 0.0
                if math.abs(curY - iceY) <= maxHeightDiff then
                  local dx = nx - ice.x
                  local dz = nz - ice.z
                  local d2 = dx * dx + dz * dz
                  if d2 < minIceDistSq then
                    if d2 > 1e-12 then
                      local d = math.sqrt(d2)
                      nx = ice.x + (dx / d) * minIceDist
                      nz = ice.z + (dz / d) * minIceDist
                    else
                      nx = ice.x + minIceDist
                    end
                  end
                end
              end
            end
          end
        end

        if nx < -half then
          nx = -half
        elseif nx > half then
          nx = half
        end
        if nz < -half then
          nz = -half
        elseif nz > half then
          nz = half
        end

        if not isClimbingWall then
          local snappedRamp = false
          if vy <= 0.0 then
            local rampY = SpatialTopology.sample_ramp_y(nx, curY, nz, 1.2)
            if rampY ~= nil and math.abs(curY - rampY) <= 0.95 then
              curY = rampY
              vy = 0.0
              snappedRamp = true
            end
          end

          if not snappedRamp then
            local supportY = SpatialTopology.resolve_support_y(nx, curY, nz)
            if vy > 0.0 or curY > supportY + 1e-4 then
              vy = vy - PHYS_GRAVITY * stepDt
              curY = curY + vy * stepDt
              local postSupportY = SpatialTopology.resolve_support_y(nx, curY, nz)
              if vy <= 0.0 and curY <= postSupportY then
                curY = postSupportY
                vy = 0.0
              end
            elseif supportY > curY then
              curY = supportY
              vy = 0.0
            end
          end
        end

        char.x = nx
        char.y = curY
        char.z = nz
        char.vy = vy
        char._rollRemain = rollRem
      end
    end
  end

  function ctrl:advance(dt)
    clockNow = clockNow + dt
    return clockNow
  end

  function ctrl:set_time(t)
    clockNow = t
  end

  function ctrl:step(runtime, dt)
    clockNow = clockNow + dt
    runtime:on_step(dt)
  end

  function ctrl:tick_frames(runtime, count, dt)
    local stepDt = dt or (1 / 30)
    local startT = clockNow
    for i = 1, count do
      clockNow = startT + i * stepDt
      runtime:on_step(stepDt)
    end
  end

  function ctrl:trigger_close()
    for _, fn in ipairs(closeCallbacks) do
      fn()
    end
  end

  function ctrl:get_character(userId)
    return characters[userId]
  end

  function ctrl:get_destroyed_history()
    return destroyedHistory
  end

  function ctrl:get_ice_blocks()
    return iceBlocks
  end

  function ctrl:get_world_drops()
    return worldDrops
  end

  function ctrl:get_fx_batches()
    return fxBatches
  end

  function ctrl:get_ui_messages()
    return uiMessages
  end

  function ctrl:set_player_position(userId, x, y, z)
    world.teleport_player(userId, x, y, z)
  end

  function ctrl:set_player_forward(userId, fx, fz)
    local char = characters[userId]
    if not char then
      return
    end
    local lenSq = (fx or 0) * (fx or 0) + (fz or 0) * (fz or 0)
    if lenSq > 1e-12 then
      local len = math.sqrt(lenSq)
      char.forwardX = fx / len
      char.forwardZ = fz / len
    end
  end

  function ctrl:set_player_yaw(userId, yaw)
    local char = characters[userId]
    if char then
      char.yaw = yaw
      char.forwardX = nil
      char.forwardZ = nil
    end
  end

  function ctrl:set_raycast_static(fn)
    staticRaycast = fn
  end

  function ctrl:set_rand_seq(newSeq)
    seq = newSeq
    seqIdx = 0
  end

  function ctrl:set_load_archive_handler(fn)
    archiveReadHandler = fn
  end

  function ctrl:set_save_archive_handler(fn)
    archiveWriteHandler = fn
  end

  function ctrl:get_archive_reads()
    return archiveReads
  end

  function ctrl:get_archive_writes()
    return archiveWrites
  end

  function ctrl:set_embed_ranks(map)
    embedRanks = map or {}
  end

  function ctrl:get_pending_embed_rank_requests()
    return pendingEmbedRankRequests
  end

  function ctrl:get_embed_rank_calls()
    return embedRankCalls
  end

  function ctrl:get_display_name_queries()
    return displayNameQueries
  end

  function ctrl:get_pending_archive_save_requests()
    return pendingArchiveSaveRequests
  end

  function ctrl:flush_pending_archive_saves()
    local guard = 0
    while #pendingArchiveSaveRequests > 0 do
      guard = guard + 1
      if guard > 1000 then
        error("fake_host flush_pending_archive_saves guard exceeded")
      end
      local request = table.remove(pendingArchiveSaveRequests, 1)
      if not request.done then
        request.complete()
      end
    end
  end

  function ctrl:get_archive_save_async_calls()
    return archiveSaveAsyncCalls
  end

  function ctrl:invalidate_archive_player(userId)
    invalidArchivePlayers[userId] = true
  end

  function ctrl:register_archive_session(userId, playerObj)
    archiveSessions[userId] = {
      tracked = playerObj,
      current = playerObj,
      token = type(playerObj) == "table" and playerObj._hostSession or nil,
    }
  end

  function ctrl:create_archive_session_player(userId, name)
    local player = {
      userId = userId,
      UserId = userId,
      name = name or tostring(userId),
      valid = true,
    }
    local token = platform.create_session_token(userId)
    token.player = player
    player._hostSession = token
    archiveSessions[userId] = {
      tracked = player,
      current = player,
      token = token,
    }
    return player
  end

  function ctrl:get_archive_session_token(userId)
    return archiveActiveTokens[userId]
  end

  function ctrl:replace_archive_session(userId, newPlayerObj)
    local session = archiveSessions[userId]
    if session == nil then
      session = {
        tracked = newPlayerObj,
        current = newPlayerObj,
        token = type(newPlayerObj) == "table" and newPlayerObj._hostSession or nil,
      }
      archiveSessions[userId] = session
      return
    end
    session.current = newPlayerObj
    session.token = type(newPlayerObj) == "table" and newPlayerObj._hostSession or nil
  end

  function ctrl:complete_archive_rejoin(userId, newPlayerObj)
    archiveSessions[userId] = {
      tracked = newPlayerObj,
      current = newPlayerObj,
      token = type(newPlayerObj) == "table" and newPlayerObj._hostSession or nil,
    }
  end

  function ctrl:set_load_perm_handler(fn)
    loadPermHandler = fn
  end

  function ctrl:set_save_perm_handler(fn)
    savePermHandler = fn
  end

  function ctrl:get_perm_load_calls()
    return permLoadCalls
  end

  function ctrl:get_perm_save_calls()
    return permSaveCalls
  end

  function ctrl:get_prompt_goods_calls()
    return promptGoodsCalls
  end

  function ctrl:get_custom_events()
    return customEvents
  end

  function ctrl:get_bot_units()
    return botUnits
  end

  function ctrl:get_move_calls()
    return moveCalls
  end

  function ctrl:get_jump_calls()
    return jumpCalls
  end

  function ctrl:get_roll_calls()
    return rollCalls
  end

  function ctrl:get_set_climb_calls()
    return setClimbCalls
  end

  function ctrl:get_move_intent(userId)
    return moveIntents[userId]
  end

  function ctrl:clear_move_calls()
    moveCalls = {}
  end

  return ctrl
end

return FakeHost
