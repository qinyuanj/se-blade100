local MemoryWorldFxAdapter = {}

local TWO_PI = math.pi * 2.0
local atan2 = math.atan2 or math.atan

local function make_countable_signal()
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

local function acquire_slot_map(slotMapPool)
  local n = #slotMapPool
  if n > 0 then
    local sm = slotMapPool[n]
    slotMapPool[n] = nil
    sm.maxSlot = -1
    sm.frame = 0
    return sm
  end
  return {
    f = {},
    maxSlot = -1,
    frame = 0,
  }
end

local function recycle_slot_map(slots, bladePool, slotMapPool)
  local maxSlot = slots.maxSlot
  for s = 0, maxSlot do
    local unit = slots[s]
    if unit ~= nil then
      unit.visible = false
      bladePool[#bladePool + 1] = unit
      slots[s] = nil
    end
  end
  slots.maxSlot = -1
  slots.frame = 0
  slotMapPool[#slotMapPool + 1] = slots
end

local function get_kind_pool(pools, kind)
  local pool = pools[kind]
  if not pool then
    pool = {}
    pools[kind] = pool
  end
  return pool
end

function MemoryWorldFxAdapter.new(opts)
  opts = opts or {}
  local now = opts.start_time or 0.0
  local localUserId = opts.local_user_id
  local localPos = opts.local_pos
  if localPos == nil and opts.allow_nil_local_pos ~= true then
    localPos = { x = 0.0, y = 2.0, z = 0.0 }
  end
  local localCharAttrs = opts.local_char_attrs or {}
  local snapshots = opts.snapshots or {}
  local playerPositions = opts.player_positions or {}

  local getServerTimeFn = opts.get_server_time
  local getLocalUserIdFn = opts.get_local_user_id
  local getLocalPositionFn = opts.get_local_position
  local getPlayerPositionFn = opts.get_player_position
  local getLocalCharAttrsFn = opts.get_local_char_attrs
  local getPlayerAttrsFn = opts.get_player_attrs
  local getPlayerRenderInputsFn = opts.get_player_render_inputs
  local getLeaderViewParamsFn = opts.get_leader_view_params
  local projectWorldToUiFn = opts.project_world_to_ui

  local visualFrameId = 0
  local bladeUnits = {}
  local bladePool = {}
  local activeBlades = {}
  local slotMapPool = {}

  local heldUnits = {}
  local heldPools = {}
  local activeHeld = {}
  local activeHeldKind = {}
  local activeHeldFrame = {}

  local speedTrailUnits = {}
  local activeSpeedTrails = {}
  local activeSpeedTrailFrame = {}

  local debugMarkers = {}
  local debugMarkerPool = {}
  local debugMarkerActive = {}
  local debugMarkerActiveCount = 0
  local debugMarkerUsed = 0

  local redNameBadges = {}
  local redNameFrame = {}
  local redNameHistory = {}
  local killCallouts = {}
  local killCalloutFrame = {}
  local damagedBars = {}
  local damagedBarFrame = {}

  local fresnelCalls = {}
  local iceScaleCalls = {}
  local lootHoverCalls = {}

  local createdEffects = {}
  local createdSounds3d = {}
  local replayedSounds3d = {}
  local createdSounds2d = {}
  local localSounds = {}
  local stoppedSounds = {}
  local destroyedUnits = {}
  local cameraShakes = {}
  local managedSounds = {}
  local disposed = false

  local world = {}
  local visuals = {}
  local fx = {}

  local function disconnect_managed_sound(rec)
    local conns = rec.conns
    if conns == nil then
      return
    end
    rec.conns = nil
    for i = 1, #conns do
      local conn = conns[i]
      if conn ~= nil and conn.Disconnect ~= nil then
        conn.Disconnect()
      end
    end
  end

  local function settle_managed_sound(rec)
    if rec.settled then
      return
    end
    rec.settled = true
    disconnect_managed_sound(rec)
    local onComplete = rec.onComplete
    local hasArg = rec.hasOnCompleteArg
    local arg = rec.onCompleteArg
    rec.onComplete = nil
    rec.hasOnCompleteArg = false
    rec.onCompleteArg = nil
    if onComplete ~= nil then
      if hasArg then
        onComplete(arg)
      else
        onComplete()
      end
    end
  end

  local function detach_managed_sound(rec)
    if rec.settled then
      rec.hasOnCompleteArg = false
      rec.onCompleteArg = nil
      disconnect_managed_sound(rec)
      return
    end
    rec.settled = true
    rec.onComplete = nil
    rec.hasOnCompleteArg = false
    rec.onCompleteArg = nil
    disconnect_managed_sound(rec)
  end

  local function attach_managed_sound(created, volume, soundOpts)
    local ended = make_countable_signal()
    local stopped = make_countable_signal()
    created.stopped = false
    created.destroyed = false
    created.Ended = ended
    created.Stopped = stopped
    created.volumeHistory = { volume }
    created.SetVolume = function(selfUnit, nextVolume)
      selfUnit.volume = nextVolume
      selfUnit.volumeHistory[#selfUnit.volumeHistory + 1] = nextVolume
      return true
    end
    created.Stop = function(selfUnit)
      selfUnit.stopped = true
    end
    created.Destroy = function(selfUnit)
      selfUnit.alive = false
      selfUnit.destroyed = true
    end
    local onComplete = type(soundOpts) == "table" and soundOpts.onComplete or nil
    local onCompleteFn = (type(onComplete) == "function") and onComplete or nil
    local hasOnCompleteArg = (onCompleteFn ~= nil and type(soundOpts) == "table" and soundOpts.onCompleteArg ~= nil)
    local onCompleteArg = nil
    if hasOnCompleteArg then
      onCompleteArg = soundOpts.onCompleteArg
    end
    local rec = {
      conns = {},
      settled = false,
      onComplete = onCompleteFn,
      hasOnCompleteArg = hasOnCompleteArg,
      onCompleteArg = onCompleteArg,
    }
    managedSounds[created] = rec
    if rec.onComplete ~= nil then
      rec.conns[#rec.conns + 1] = ended:Connect(function()
        settle_managed_sound(rec)
      end)
      rec.conns[#rec.conns + 1] = stopped:Connect(function()
        settle_managed_sound(rec)
      end)
    end
  end

  function world.get_server_time()
    if getServerTimeFn then
      return getServerTimeFn()
    end
    return now
  end

  function world.get_local_user_id()
    if getLocalUserIdFn then
      return getLocalUserIdFn()
    end
    return localUserId
  end

  function world.get_local_position()
    if getLocalPositionFn then
      return getLocalPositionFn()
    end
    if not localPos then
      return nil
    end
    return localPos.x, localPos.y, localPos.z
  end

  function world.get_player_position(userId)
    if getPlayerPositionFn then
      return getPlayerPositionFn(userId)
    end
    local pos = userId ~= nil and playerPositions[userId] or nil
    if pos then
      return pos.x, pos.y, pos.z
    end
    for i = 1, #snapshots do
      local snap = snapshots[i]
      if snap and snap.userId == userId then
        return snap.x, snap.y, snap.z
      end
    end
    return nil
  end

  function world.get_local_char_attrs()
    if getLocalCharAttrsFn then
      return getLocalCharAttrsFn()
    end
    return localCharAttrs
  end

  function world.get_player_attrs(userId)
    if getPlayerAttrsFn then
      return getPlayerAttrsFn(userId)
    end
    if userId == nil then
      return nil
    end
    for i = 1, #snapshots do
      local snap = snapshots[i]
      if snap and snap.userId == userId then
        return snap.attrs
      end
    end
    if localUserId ~= nil and userId == localUserId and next(localCharAttrs) ~= nil then
      return localCharAttrs
    end
    return nil
  end

  function world.get_player_render_inputs(lx, lz)
    if getPlayerRenderInputsFn then
      return getPlayerRenderInputsFn(lx, lz)
    end
    return snapshots
  end

  function world.get_leader_view_params(leaderInfo)
    if getLeaderViewParamsFn then
      return getLeaderViewParamsFn(leaderInfo)
    end
    return nil
  end

  function world.begin_ui_projection_frame()
  end

  function world.end_ui_projection_frame()
  end

  function world.project_world_to_ui(x, y, z)
    if not projectWorldToUiFn then
      return nil, nil, nil, false, false
    end
    return projectWorldToUiFn(x, y, z)
  end

  function visuals.begin_frame()
    visualFrameId = visualFrameId + 1
    debugMarkerUsed = 0
  end

  function visuals.sync_blade(userId, slot, rootX, rootY, rootZ, dirX, dirZ, length, thickScale, r, g, b)
    local slots = activeBlades[userId]
    if slots == nil then
      slots = acquire_slot_map(slotMapPool)
      activeBlades[userId] = slots
    end
    slots.frame = visualFrameId
    local unit = slots[slot]
    if unit == nil then
      local pn = #bladePool
      if pn > 0 then
        unit = bladePool[pn]
        bladePool[pn] = nil
      else
        unit = {
          id = #bladeUnits + 1,
          visible = false,
          pivotCount = 0,
          color = { r = 0, g = 0, b = 0 },
        }
        bladeUnits[#bladeUnits + 1] = unit
      end
      slots[slot] = unit
      if slot > slots.maxSlot then
        slots.maxSlot = slot
      end
    end
    slots.f[slot] = visualFrameId

    local theta = atan2(dirZ, dirX) % TWO_PI
    local halfLen = length * 0.5
    unit.visible = true
    unit.userId = userId
    unit.slot = slot
    unit.rootX = rootX
    unit.rootY = rootY
    unit.rootZ = rootZ
    unit.midX = rootX + dirX * halfLen
    unit.midY = rootY
    unit.midZ = rootZ + dirZ * halfLen
    unit.outX = rootX + dirX * length
    unit.outZ = rootZ + dirZ * length
    unit.dirX = dirX
    unit.dirZ = dirZ
    unit.theta = theta
    unit.length = length
    unit.thicknessScale = thickScale
    unit.color.r = r
    unit.color.g = g
    unit.color.b = b
    unit.pivotCount = unit.pivotCount + 1
  end

  function visuals.sync_held_item(userId, itemId, x, y, z)
    local unit = activeHeld[userId]
    if unit ~= nil and activeHeldKind[userId] ~= itemId then
      unit.visible = false
      local oldPool = get_kind_pool(heldPools, activeHeldKind[userId] or "_default")
      oldPool[#oldPool + 1] = unit
      unit = nil
    end
    if unit == nil then
      local kindPool = get_kind_pool(heldPools, itemId)
      local pn = #kindPool
      if pn > 0 then
        unit = kindPool[pn]
        kindPool[pn] = nil
      else
        unit = {
          id = #heldUnits + 1,
          itemId = itemId,
          visible = false,
        }
        heldUnits[#heldUnits + 1] = unit
      end
      activeHeld[userId] = unit
      activeHeldKind[userId] = itemId
    end
    activeHeldFrame[userId] = visualFrameId
    unit.visible = true
    unit.userId = userId
    unit.itemId = itemId
    unit.x = x
    unit.y = y
    unit.z = z
  end

  function visuals.drop_speed_boost_trail(userId)
    local unit = activeSpeedTrails[userId]
    if unit ~= nil then
      activeSpeedTrails[userId] = nil
      activeSpeedTrailFrame[userId] = nil
      unit.destroyed = true
    end
  end

  function visuals.sync_speed_boost_trail(userId, x, y, z)
    local unit = activeSpeedTrails[userId]
    if unit == nil then
      unit = {
        id = #speedTrailUnits + 1,
        visible = false,
        alive = true,
        destroyed = false,
      }
      speedTrailUnits[#speedTrailUnits + 1] = unit
      activeSpeedTrails[userId] = unit
    end
    activeSpeedTrailFrame[userId] = visualFrameId
    unit.visible = true
    unit.userId = userId
    unit.x = x
    unit.y = y
    unit.z = z
  end

  function visuals.sync_red_name_badge(userId, displayName, killStreak, isRedName)
    redNameFrame[userId] = visualFrameId
    local rec = redNameBadges[userId]
    if rec == nil then
      rec = { userId = userId }
      redNameBadges[userId] = rec
    end
    local redMode = (isRedName ~= false)
    rec.displayName = displayName
    rec.killStreak = killStreak
    rec.isRedName = redMode
    rec.visible = true
    redNameHistory[#redNameHistory + 1] = {
      action = "sync",
      userId = userId,
      displayName = displayName,
      killStreak = killStreak,
      isRedName = redMode,
      time = world.get_server_time(),
    }
    return true
  end

  function visuals.sync_kill_callout(userId, text, fontSize, isRedName)
    killCalloutFrame[userId] = visualFrameId
    local rec = killCallouts[userId]
    if rec == nil then
      rec = { userId = userId }
      killCallouts[userId] = rec
    end
    rec.text = text
    rec.fontSize = fontSize
    rec.isRedName = (isRedName == true)
    rec.visible = true
    return true
  end

  function visuals.sync_damaged_bar(userId, ratio, opacity)
    damagedBarFrame[userId] = visualFrameId
    local rec = damagedBars[userId]
    if rec == nil then
      rec = { userId = userId }
      damagedBars[userId] = rec
    end
    rec.ratio = ratio
    rec.opacity = opacity
    rec.visible = (opacity or 0) > 0
    return true
  end

  function visuals.remove_damaged_bar(userId)
    damagedBars[userId] = nil
    damagedBarFrame[userId] = nil
  end

  function visuals.sync_debug_marker(x, y, z, sx, sy, sz, r, g, b)
    debugMarkerUsed = debugMarkerUsed + 1
    local unit = debugMarkerActive[debugMarkerUsed]
    if unit == nil then
      local pn = #debugMarkerPool
      if pn > 0 then
        unit = debugMarkerPool[pn]
        debugMarkerPool[pn] = nil
      else
        unit = { id = #debugMarkers + 1, visible = false }
        debugMarkers[#debugMarkers + 1] = unit
      end
      debugMarkerActive[debugMarkerUsed] = unit
    end
    unit.visible = true
    unit.x = x
    unit.y = y
    unit.z = z
    unit.sx = sx
    unit.sy = sy
    unit.sz = sz
    unit.r = r
    unit.g = g
    unit.b = b
  end

  function visuals.clear_debug_markers()
    for i = 1, debugMarkerActiveCount do
      local unit = debugMarkerActive[i]
      if unit ~= nil then
        unit.visible = false
        debugMarkerPool[#debugMarkerPool + 1] = unit
        debugMarkerActive[i] = nil
      end
    end
    debugMarkerActiveCount = 0
    debugMarkerUsed = 0
  end

  function visuals.apply_fresnel(userId, mode)
    fresnelCalls[#fresnelCalls + 1] = {
      userId = userId,
      mode = mode,
      time = world.get_server_time(),
    }
  end

  function visuals.apply_ice_scale(iceId, sx, sy, sz, kind)
    iceScaleCalls[#iceScaleCalls + 1] = {
      iceId = iceId,
      sx = sx,
      sy = sy,
      sz = sz,
      kind = kind,
      time = world.get_server_time(),
    }
  end

  function visuals.step_loot_drop_hover(t, lx, lz)
    lootHoverCalls[#lootHoverCalls + 1] = { time = t, lx = lx, lz = lz }
  end

  function visuals.end_frame()
    for uid, slots in pairs(activeBlades) do
      if slots.frame ~= visualFrameId then
        recycle_slot_map(slots, bladePool, slotMapPool)
        activeBlades[uid] = nil
      else
        local maxSlot = slots.maxSlot
        local slotFrames = slots.f
        local newMax = -1
        for s = 0, maxSlot do
          local unit = slots[s]
          if unit ~= nil then
            if slotFrames[s] ~= visualFrameId then
              unit.visible = false
              bladePool[#bladePool + 1] = unit
              slots[s] = nil
            else
              newMax = s
            end
          end
        end
        slots.maxSlot = newMax
        if newMax < 0 then
          slots.frame = 0
          slotMapPool[#slotMapPool + 1] = slots
          activeBlades[uid] = nil
        end
      end
    end

    for uid, unit in pairs(activeHeld) do
      if activeHeldFrame[uid] ~= visualFrameId then
        unit.visible = false
        local kindPool = get_kind_pool(heldPools, activeHeldKind[uid] or "_default")
        kindPool[#kindPool + 1] = unit
        activeHeld[uid] = nil
        activeHeldKind[uid] = nil
        activeHeldFrame[uid] = nil
      end
    end

    for uid, unit in pairs(activeSpeedTrails) do
      if activeSpeedTrailFrame[uid] ~= visualFrameId then
        unit.visible = false
        unit.alive = false
        unit.destroyed = true
        activeSpeedTrails[uid] = nil
        activeSpeedTrailFrame[uid] = nil
      end
    end

    for uid in pairs(redNameBadges) do
      if redNameFrame[uid] ~= visualFrameId then
        redNameBadges[uid] = nil
        redNameFrame[uid] = nil
        redNameHistory[#redNameHistory + 1] = {
          action = "remove",
          userId = uid,
          time = world.get_server_time(),
        }
      end
    end

    for uid in pairs(killCallouts) do
      if killCalloutFrame[uid] ~= visualFrameId then
        killCallouts[uid] = nil
        killCalloutFrame[uid] = nil
      end
    end

    for uid in pairs(damagedBars) do
      if damagedBarFrame[uid] ~= visualFrameId then
        damagedBars[uid] = nil
        damagedBarFrame[uid] = nil
      end
    end

    for i = debugMarkerUsed + 1, debugMarkerActiveCount do
      local unit = debugMarkerActive[i]
      if unit ~= nil then
        unit.visible = false
        debugMarkerPool[#debugMarkerPool + 1] = unit
        debugMarkerActive[i] = nil
      end
    end
    debugMarkerActiveCount = debugMarkerUsed
  end

  function fx.play_effect(effectId, x, y, z, effectOpts)
    if disposed then
      return nil
    end
    local created = {
      id = #createdEffects + 1,
      kind = "effect",
      effectId = effectId,
      x = x,
      y = y,
      z = z,
      duration = -1.0,
      targetUserId = effectOpts and effectOpts.targetUserId or nil,
      follow = effectOpts and effectOpts.follow or nil,
      alive = true,
      destroyed = false,
      visible = true,
      time = world.get_server_time(),
    }
    createdEffects[#createdEffects + 1] = created
    return created
  end

  function fx.play_sound_3d(unit, audioId, x, y, z, volume, speed, soundOpts)
    if disposed then
      return nil
    end
    if unit ~= nil then
      unit.x = x
      unit.y = y
      unit.z = z
      unit.volume = volume
      unit.speed = speed
      unit.replays = (unit.replays or 0) + 1
      replayedSounds3d[#replayedSounds3d + 1] = {
        unit = unit,
        audioId = audioId,
        x = x,
        y = y,
        z = z,
        volume = volume,
        speed = speed,
        time = world.get_server_time(),
      }
      return unit
    end
    if not audioId or audioId == "" then
      return nil
    end
    local created = {
      id = #createdSounds3d + 1,
      kind = "sound_3d",
      audioId = audioId,
      x = x,
      y = y,
      z = z,
      volume = volume,
      speed = speed,
      alive = true,
      replays = 0,
      time = world.get_server_time(),
    }
    if type(soundOpts) == "table" then
      attach_managed_sound(created, volume, soundOpts)
    end
    createdSounds3d[#createdSounds3d + 1] = created
    return created
  end

  function fx.spawn_sound_2d(audioId, volume, speed, soundOpts)
    if disposed or not audioId or audioId == "" then
      return nil
    end
    local created = {
      id = #createdSounds2d + 1,
      kind = "sound_2d",
      audioId = audioId,
      volume = volume,
      speed = speed,
      alive = true,
      time = world.get_server_time(),
    }
    attach_managed_sound(created, volume, soundOpts)
    createdSounds2d[#createdSounds2d + 1] = created
    return created
  end

  function fx.play_local_sound(audioId, volume, speed)
    localSounds[#localSounds + 1] = {
      audioId = audioId,
      volume = volume,
      speed = speed,
      time = world.get_server_time(),
    }
    return true
  end

  function fx.stop_sound(unit)
    if unit ~= nil then
      local rec = managedSounds[unit]
      if rec ~= nil then
        detach_managed_sound(rec)
      end
      unit.stopped = true
      stoppedSounds[#stoppedSounds + 1] = unit
      if unit.Stopped ~= nil then
        unit.Stopped:Fire()
      end
    end
  end

  function fx.set_sound_volume(unit, volume)
    if unit == nil then
      return false
    end
    local okGet, setVolumeFn = pcall(function()
      return unit.SetVolume
    end)
    if okGet and type(setVolumeFn) == "function" then
      local ok, res = pcall(setVolumeFn, unit, volume)
      if ok and res ~= false then
        return true
      end
    end
    if not pcall(function() unit.volume = volume end) then
      return false
    end
    pcall(function()
      local history = unit.volumeHistory
      if history == nil then
        history = {}
        unit.volumeHistory = history
      end
      history[#history + 1] = volume
    end)
    return true
  end

  function fx.set_effect_visible(unit, visible)
    if unit ~= nil then
      unit.visible = (visible == true)
      return true
    end
    return false
  end

  function fx.is_unit_alive(unit)
    return unit ~= nil and unit.alive ~= false and unit.destroyed ~= true
  end

  function fx.destroy_unit(unit)
    if unit == nil then
      return
    end
    local rec = managedSounds[unit]
    if rec ~= nil then
      managedSounds[unit] = nil
      detach_managed_sound(rec)
    end
    if not unit.destroyed then
      unit.alive = false
      unit.destroyed = true
      destroyedUnits[#destroyedUnits + 1] = unit
    end
  end

  function fx.shake_camera(shakeType, amplitude, duration, curve)
    cameraShakes[#cameraShakes + 1] = {
      shakeType = shakeType,
      amplitude = amplitude,
      duration = duration,
      curve = curve,
      time = world.get_server_time(),
    }
    return true
  end

  local adapter = {
    world = world,
    visuals = visuals,
    fx = fx,
  }

  function adapter.destroy()
    disposed = true
    local sounds = managedSounds
    managedSounds = {}
    for unit, rec in pairs(sounds) do
      detach_managed_sound(rec)
      if not unit.stopped then
        fx.stop_sound(unit)
      end
      fx.destroy_unit(unit)
    end
    for i = 1, #createdEffects do
      fx.destroy_unit(createdEffects[i])
    end
    visuals.clear_debug_markers()
    for uid, slots in pairs(activeBlades) do
      recycle_slot_map(slots, bladePool, slotMapPool)
      activeBlades[uid] = nil
    end
    for uid, unit in pairs(activeHeld) do
      unit.visible = false
      activeHeld[uid] = nil
      activeHeldKind[uid] = nil
      activeHeldFrame[uid] = nil
    end
    for uid, unit in pairs(activeSpeedTrails) do
      unit.visible = false
      unit.alive = false
      unit.destroyed = true
      activeSpeedTrails[uid] = nil
      activeSpeedTrailFrame[uid] = nil
    end
    redNameBadges = {}
    redNameFrame = {}
    killCallouts = {}
    killCalloutFrame = {}
    damagedBars = {}
    damagedBarFrame = {}
  end

  function adapter:is_disposed() return disposed end
  function adapter:set_time(t) now = t end
  function adapter:set_local_user_id(uid) localUserId = uid end
  function adapter:set_local_position(x, y, z)
    if x == nil then
      localPos = nil
    else
      localPos = { x = x, y = y, z = z }
    end
  end
  function adapter:set_player_position(uid, x, y, z)
    if x == nil then
      playerPositions[uid] = nil
    else
      playerPositions[uid] = { x = x, y = y, z = z }
    end
  end
  function adapter:set_local_char_attrs(attrs) localCharAttrs = attrs or {} end
  function adapter:set_snapshots(list) snapshots = list or {} end
  function adapter:set_leader_view_params_fn(fn) getLeaderViewParamsFn = fn end
  function adapter:set_project_world_to_ui_fn(fn) projectWorldToUiFn = fn end

  function adapter:get_blade_units() return bladeUnits end
  function adapter:get_visible_blades()
    local list = {}
    for i = 1, #bladeUnits do
      if bladeUnits[i].visible then
        list[#list + 1] = bladeUnits[i]
      end
    end
    return list
  end
  function adapter:get_held_units() return heldUnits end
  function adapter:get_speed_trail_units() return speedTrailUnits end
  function adapter:get_debug_markers() return debugMarkers end
  function adapter:get_visible_debug_markers()
    local list = {}
    for i = 1, #debugMarkers do
      if debugMarkers[i].visible then
        list[#list + 1] = debugMarkers[i]
      end
    end
    return list
  end
  function adapter:get_red_name_badges() return redNameBadges end
  function adapter:get_red_name_history() return redNameHistory end
  function adapter:get_kill_callouts() return killCallouts end
  function adapter:get_damaged_bars() return damagedBars end
  function adapter:get_fresnel_calls() return fresnelCalls end
  function adapter:get_ice_scale_calls() return iceScaleCalls end
  function adapter:get_loot_hover_calls() return lootHoverCalls end

  function adapter:get_created_effects() return createdEffects end
  function adapter:get_created_sounds_3d() return createdSounds3d end
  function adapter:get_replayed_sounds_3d() return replayedSounds3d end
  function adapter:get_created_sounds_2d() return createdSounds2d end
  function adapter:get_local_sounds() return localSounds end
  function adapter:get_stopped_sounds() return stoppedSounds end
  function adapter:get_destroyed_units() return destroyedUnits end
  function adapter:get_camera_shakes() return cameraShakes end

  return adapter
end

return MemoryWorldFxAdapter
