local Config = require("common.kernel.api").Config
local Protocol = require("common.protocol.api").Protocol
local VisualAssets = require("client.ui_kit.api").VisualAssets
local CombatJuice2D = require("client.ui_kit.api").CombatJuice2D

local BladeRenderer = {}
BladeRenderer.__index = BladeRenderer

local VIEW_DIST_SQ = VisualAssets.CLIENT_VIEW_DISTANCE * VisualAssets.CLIENT_VIEW_DISTANCE
local ATTRS = Config.ATTRS
local ATTR_STATE = ATTRS.STATE
local ATTR_IS_LEADER = ATTRS.IS_LEADER
local ATTR_INVULNERABLE_END = ATTRS.INVULNERABLE_END
local ATTR_STUN_END = ATTRS.STUN_END
local ATTR_SLOW_END = ATTRS.SLOW_END
local ATTR_HELD_ITEM = ATTRS.HELD_ITEM
local ATTR_COUNT = ATTRS.COUNT
local ATTR_MASK = ATTRS.MASK
local ATTR_LENGTH = ATTRS.LENGTH
local ATTR_ANCHOR_TIME = ATTRS.ANCHOR_TIME
local ATTR_ANCHOR_THETA = ATTRS.ANCHOR_THETA
local ATTR_OMEGA = ATTRS.OMEGA
local ATTR_LEVEL = ATTRS.LEVEL
local ATTR_BODY_RADIUS = ATTRS.BODY_RADIUS
local STATE_ALIVE = Config.PLAYER_STATE.ALIVE
local BODY_RADIUS = Config.BODY_RADIUS
local BASE_BLADE_LENGTH = Config.BASE_BLADE_LENGTH
local BLADE_HEIGHT_OFFSET = Config.BLADE_HEIGHT_OFFSET
local BASE_LEVEL = Config.BASE_LEVEL
local HELD_ITEM_VISUALS = VisualAssets.HELD_ITEM_VISUALS
local HELD_ITEM_OFFSET_Y = VisualAssets.HELD_ITEM_OFFSET_Y
local EMPTY_TABLE = {}
local ICE_VISUALS = Config.ICE_VISUALS or EMPTY_TABLE
local ICE_KIND_NORMAL = (Config.ICE_KIND and Config.ICE_KIND.NORMAL) or "normal"
local ICE_KIND_RARE = (Config.ICE_KIND and Config.ICE_KIND.RARE) or "rare"
local COMBAT_JUICE = VisualAssets.COMBAT_JUICE or EMPTY_TABLE
local HIT_FLASH_DURATION = COMBAT_JUICE.HIT_FLASH_DURATION or 0.09
local HIT_FLASH_COOLDOWN = COMBAT_JUICE.HIT_FLASH_COOLDOWN or 0.18
local ICE_SQUASH_DURATION = COMBAT_JUICE.ICE_SQUASH_DURATION or 0.18
local ICE_SQUASH_COMPRESS_END = COMBAT_JUICE.ICE_SQUASH_COMPRESS_END or 0.05
local ICE_SQUASH_OVERSHOOT_END = COMBAT_JUICE.ICE_SQUASH_OVERSHOOT_END or 0.12
local ICE_SQUASH_MIN_Y = COMBAT_JUICE.ICE_SQUASH_MIN_Y or 0.72
local ICE_SQUASH_MAX_XZ = COMBAT_JUICE.ICE_SQUASH_MAX_XZ or 1.18
local ICE_SQUASH_OVERSHOOT_Y = COMBAT_JUICE.ICE_SQUASH_OVERSHOOT_Y or 1.09
local ICE_SQUASH_OVERSHOOT_XZ = COMBAT_JUICE.ICE_SQUASH_OVERSHOOT_XZ or 0.95
local HITSTOP_DURATION = COMBAT_JUICE.HITSTOP_DURATION or 0.045
local HITSTOP_COOLDOWN = COMBAT_JUICE.HITSTOP_COOLDOWN or 0.25
local HEAVY_HIT_DAMAGE_THRESHOLD = COMBAT_JUICE.HEAVY_HIT_DAMAGE_THRESHOLD or 25
local HEAVY_HIT_HP_RATIO = COMBAT_JUICE.HEAVY_HIT_HP_RATIO or 0.25
local TWO_PI = math.pi * 2.0
local cos = math.cos
local sin = math.sin
local max = math.max
local SPAWN_DEFAULT_Y = Config.SPAWN_DEFAULT_Y or 2.0

local DEBUG_RING_SEGMENTS = 16
local DEBUG_RING_COS = {}
local DEBUG_RING_SIN = {}
for i = 1, DEBUG_RING_SEGMENTS do
  local ang = TWO_PI * (i - 1) / DEBUG_RING_SEGMENTS
  DEBUG_RING_COS[i] = cos(ang)
  DEBUG_RING_SIN[i] = sin(ang)
end
local DEBUG_CLASH_MARKER_TTL = 0.45
local DEBUG_CLASH_MARKER_MAX = 24
local DEBUG_CONTACT_OFFSET = Config.BLADE_CLASH_CONTACT_OFFSET or 0.12

local STEP_COS = Protocol.STEP_COS
local STEP_SIN = Protocol.STEP_SIN
local BLADE_VISUAL_BY_LEVEL = Protocol.BLADE_VISUAL_BY_LEVEL
local blade_visual_readonly = Protocol.blade_visual_readonly
local for_each_render_blade = Protocol.for_each_render_blade
local held_item_visual_spec_into = VisualAssets.held_item_visual_spec_into
local resolve_fresnel_mode = Protocol.resolve_fresnel_mode
local compose_fresnel_mode = Protocol.compose_fresnel_mode

local function ease_out_quad(u)
  local inv = 1.0 - u
  return 1.0 - inv * inv
end

local function smoothstep01(u)
  return u * u * (3.0 - 2.0 * u)
end

local is_heavy_hit = CombatJuice2D.is_heavy_hit

function BladeRenderer.compute_ice_squash_multipliers(elapsed)
  if type(elapsed) ~= "number" or elapsed ~= elapsed then
    return 1.0, 1.0, true
  end
  if elapsed < 0.0 then
    elapsed = 0.0
  end
  if elapsed >= ICE_SQUASH_DURATION then
    return 1.0, 1.0, true
  end
  if elapsed < ICE_SQUASH_COMPRESS_END then
    local u = (ICE_SQUASH_COMPRESS_END > 0.0) and (elapsed / ICE_SQUASH_COMPRESS_END) or 1.0
    local t = ease_out_quad(u)
    local mulY = 1.0 + (ICE_SQUASH_MIN_Y - 1.0) * t
    local mulXZ = 1.0 + (ICE_SQUASH_MAX_XZ - 1.0) * t
    return mulY, mulXZ, false
  elseif elapsed < ICE_SQUASH_OVERSHOOT_END then
    local span = ICE_SQUASH_OVERSHOOT_END - ICE_SQUASH_COMPRESS_END
    local u = (span > 0.0) and ((elapsed - ICE_SQUASH_COMPRESS_END) / span) or 1.0
    local t = smoothstep01(u)
    local mulY = ICE_SQUASH_MIN_Y + (ICE_SQUASH_OVERSHOOT_Y - ICE_SQUASH_MIN_Y) * t
    local mulXZ = ICE_SQUASH_MAX_XZ + (ICE_SQUASH_OVERSHOOT_XZ - ICE_SQUASH_MAX_XZ) * t
    return mulY, mulXZ, false
  else
    local span = ICE_SQUASH_DURATION - ICE_SQUASH_OVERSHOOT_END
    local u = (span > 0.0) and ((elapsed - ICE_SQUASH_OVERSHOOT_END) / span) or 1.0
    local t = smoothstep01(u)
    local mulY = ICE_SQUASH_OVERSHOOT_Y + (1.0 - ICE_SQUASH_OVERSHOOT_Y) * t
    local mulXZ = ICE_SQUASH_OVERSHOOT_XZ + (1.0 - ICE_SQUASH_OVERSHOOT_XZ) * t
    return mulY, mulXZ, false
  end
end

local compute_ice_squash_multipliers = BladeRenderer.compute_ice_squash_multipliers

local function acquire_unit(pool, createFn, ...)
  local n = #pool
  if n > 0 then
    local unit = pool[n]
    pool[n] = nil
    return unit
  end
  return createFn(...)
end

local function get_kind_pool(pools, kind)
  local pool = pools[kind]
  if not pool then
    pool = {}
    pools[kind] = pool
  end
  return pool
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

local function recycle_slot_map(slots, bladePool, hideFn, slotMapPool)
  local maxSlot = slots.maxSlot
  for s = 0, maxSlot do
    local unit = slots[s]
    if unit ~= nil then
      hideFn(unit)
      bladePool[#bladePool + 1] = unit
      slots[s] = nil
    end
  end
  slots.maxSlot = -1
  slots.frame = 0
  slotMapPool[#slotMapPool + 1] = slots
end

function BladeRenderer.new(clientHost, opts)
  assert(clientHost, "BladeRenderer.new 需要注入 clientHost")
  opts = opts or EMPTY_TABLE
  local self = setmetatable({}, BladeRenderer)
  self.host = clientHost
  self._getLeaderState = opts.getLeaderState
  self._onLeaderArrow = opts.onLeaderArrow
  self.pool = {}
  self.active = {}
  self.heldPools = {}
  self.activeHeld = {}
  self.activeHeldKind = {}
  self.fresnelModes = {}
  self.hitFlashes = {}
  self.iceSquashes = {}
  self.hitstopEnd = 0.0
  self.hitstopFreezeTime = 0.0
  self.hitstopCooldownEnd = 0.0

  self._hitboxDebugEnabled = (opts.hitboxDebug == true)
  self._debugMarkerPool = {}
  self._debugMarkerActive = {}
  self._debugMarkerActiveCount = 0
  self._debugClashMarkers = {}
  self._debugClashCursor = 0

  self._frameId = 0
  self._slotMapPool = {}
  self._seenUserFrame = {}
  self._activeHeldFrame = {}
  self._activeRedNameFrame = {}
  self._unitSpecs = setmetatable({}, { __mode = "k" })
  self._heldSpecs = setmetatable({}, { __mode = "k" })
  self._localPosBuf = { x = 0.0, y = 0.0, z = 0.0 }
  self._leaderInfoBuf = { userId = nil, x = 0.0, y = 0.0, z = 0.0, state = nil }
  self._defaultViewParams = {}

  local pool = self.pool
  local unitSpecs = self._unitSpecs
  local createBladeFn = clientHost.create_blade_unit
  local updateBladeFn = clientHost.update_blade_unit
  self._curSlots = nil
  self._curFrameId = 0

  self._onBladeSlot = function(
    slot, inX, inY, inZ, midX, midY, midZ, outX, outZ,
    dirX, dirZ, theta, length, level, visual
  )
    local slots = self._curSlots
    local unit = slots[slot]
    if unit == nil then
      local n = #pool
      if n > 0 then
        unit = pool[n]
        pool[n] = nil
      else
        unit = createBladeFn()
      end
      slots[slot] = unit
      if slot > slots.maxSlot then
        slots.maxSlot = slot
      end
    end
    slots.f[slot] = self._curFrameId

    local spec = unitSpecs[unit]
    if spec == nil then
      spec = {}
      unitSpecs[unit] = spec
    end
    spec.slot = slot
    spec.inX = inX
    spec.inY = inY
    spec.inZ = inZ
    spec.outX = outX
    spec.outY = inY
    spec.outZ = outZ
    spec.midX = midX
    spec.midY = midY
    spec.midZ = midZ
    spec.dirX = dirX
    spec.dirZ = dirZ
    spec.theta = theta
    spec.length = length
    spec.level = level
    spec.tier = visual.tier
    spec.color = visual.color
    spec.thicknessScale = visual.thicknessScale
    spec.glowIntensity = visual.glowIntensity

    updateBladeFn(unit, spec)
  end

  return self
end

function BladeRenderer:_get_local_user_id()
  local host = self.host
  if host then
    if host.get_local_user_id then
      local uid = host.get_local_user_id()
      if uid ~= nil then
        return uid
      end
    end
    if host.localUserId ~= nil then
      return host.localUserId
    end
  end
  return nil
end

function BladeRenderer:is_hitstop_active(now)
  if now == nil then
    local getTime = self.host and self.host.get_server_time
    now = getTime and getTime() or 0.0
  end
  return now < self.hitstopEnd
end

function BladeRenderer:_trigger_hitstop(now)
  if now >= self.hitstopCooldownEnd then
    self.hitstopFreezeTime = now
    self.hitstopEnd = now + HITSTOP_DURATION
    self.hitstopCooldownEnd = now + HITSTOP_COOLDOWN
  end
end

function BladeRenderer:on_combat_fx(ev, now)
  if type(ev) ~= "table" or not ev.type then
    return
  end
  if now == nil then
    local getTime = self.host and self.host.get_server_time
    now = getTime and getTime() or 0.0
  end

  local kind = ev.type
  if kind == "player_hit" then
    local victimId = ev.victimId
    if victimId ~= nil then
      local rec = self.hitFlashes[victimId]
      if rec == nil then
        self.hitFlashes[victimId] = {
          flashEnd = now + HIT_FLASH_DURATION,
          cooldownEnd = now + HIT_FLASH_COOLDOWN,
        }
      elseif now >= rec.cooldownEnd then
        rec.flashEnd = now + HIT_FLASH_DURATION
        rec.cooldownEnd = now + HIT_FLASH_COOLDOWN
      end
    end
    local localId = self:_get_local_user_id()
    if localId ~= nil and (ev.attackerId == localId or ev.victimId == localId) and is_heavy_hit(ev) then
      self:_trigger_hitstop(now)
    end
  elseif kind == "ice_hit" then
    local iceId = ev.iceId
    if iceId ~= nil then
      local rawKind = ev.iceKind
      local rec = self.iceSquashes[iceId]
      local iceKind
      if rawKind ~= nil then
        iceKind = (rawKind == ICE_KIND_RARE) and ICE_KIND_RARE or ICE_KIND_NORMAL
      elseif rec ~= nil then
        iceKind = rec.kind
      else
        iceKind = ICE_KIND_NORMAL
      end
      local cfg = ICE_VISUALS[iceKind] or ICE_VISUALS[ICE_KIND_NORMAL]
      local baseScale = (cfg and cfg.scale) or 1.0
      if rec == nil then
        self.iceSquashes[iceId] = {
          startTime = now,
          endTime = now + ICE_SQUASH_DURATION,
          baseScale = baseScale,
          kind = iceKind,
        }
      else
        rec.startTime = now
        rec.endTime = now + ICE_SQUASH_DURATION
        rec.baseScale = baseScale
        rec.kind = iceKind
      end
    end
  elseif kind == "ice_break" then
    if ev.iceId ~= nil then
      self.iceSquashes[ev.iceId] = nil
    end
  elseif kind == "player_kill" then
    local localId = self:_get_local_user_id()
    if localId ~= nil and (ev.killerId == localId or ev.victimId == localId) then
      self:_trigger_hitstop(now)
    end
  elseif kind == "blade_break" then
    local localId = self:_get_local_user_id()
    if localId ~= nil and (ev.ownerId == localId or ev.attackerId == localId) then
      self:_trigger_hitstop(now)
    end
  elseif kind == "blade_clash" then
    if self._hitboxDebugEnabled and type(ev.x) == "number" and type(ev.z) == "number" then
      local cursor = (self._debugClashCursor % DEBUG_CLASH_MARKER_MAX) + 1
      self._debugClashCursor = cursor
      local rec = self._debugClashMarkers[cursor]
      if rec == nil then
        rec = {}
        self._debugClashMarkers[cursor] = rec
      end
      rec.x = ev.x
      rec.y = type(ev.y) == "number" and ev.y or (SPAWN_DEFAULT_Y + BLADE_HEIGHT_OFFSET)
      rec.z = ev.z
      rec.expireAt = now + DEBUG_CLASH_MARKER_TTL
    end
  end
end

function BladeRenderer:is_hitbox_debug_enabled()
  return self._hitboxDebugEnabled == true
end

function BladeRenderer:_release_all_debug_markers()
  local hideFn = self.host and self.host.hide_debug_marker_unit
  local active = self._debugMarkerActive
  local pool = self._debugMarkerPool
  local n = self._debugMarkerActiveCount or 0
  for i = 1, n do
    local unit = active[i]
    if unit ~= nil then
      if hideFn then
        hideFn(unit)
      end
      pool[#pool + 1] = unit
      active[i] = nil
    end
  end
  self._debugMarkerActiveCount = 0
end

function BladeRenderer:set_hitbox_debug_enabled(enabled)
  local nextState = (enabled == true)
  if self._hitboxDebugEnabled == nextState then
    return nextState
  end
  self._hitboxDebugEnabled = nextState
  if not nextState then
    self:_release_all_debug_markers()
    local clashes = self._debugClashMarkers
    for i = 1, #clashes do
      clashes[i].expireAt = -1.0
    end
  end
  return nextState
end

function BladeRenderer:_render_hitbox_debug(snapshots, now, lx, lz, renderNow)
  local host = self.host
  local createFn = host.create_debug_marker_unit
  local updateFn = host.update_debug_marker_unit
  local hideFn = host.hide_debug_marker_unit
  if not createFn or not updateFn or not hideFn then
    return
  end

  local active = self._debugMarkerActive
  local pool = self._debugMarkerPool
  local prevCount = self._debugMarkerActiveCount or 0
  local used = 0

  local function emit_marker(x, y, z, sx, sy, sz, r, g, b)
    used = used + 1
    local unit = active[used]
    if unit == nil then
      local pn = #pool
      if pn > 0 then
        unit = pool[pn]
        pool[pn] = nil
      else
        unit = createFn()
      end
      if unit == nil then
        used = used - 1
        return
      end
      active[used] = unit
    end
    updateFn(unit, x, y, z, sx, sy, sz, r, g, b)
  end

  local hasLocalPos = (lx ~= nil and lz ~= nil)
  local tipDia = max(0.18, (Config.BLADE_CLASH_CONTACT_OFFSET or DEBUG_CONTACT_OFFSET) * 2.0)

  for i = 1, #snapshots do
    local snap = snapshots[i]
    local attrs = snap.attrs
    if attrs and attrs[ATTR_STATE] == STATE_ALIVE then
      local inView = true
      if hasLocalPos then
        local dx = lx - snap.x
        local dz = lz - snap.z
        inView = (dx * dx + dz * dz) <= VIEW_DIST_SQ
      end
      if inView then
        local px = snap.x
        local rootY = (snap.y or 0.0) + BLADE_HEIGHT_OFFSET
        local pz = snap.z
        local bodyRadius = attrs[ATTR_BODY_RADIUS] or BODY_RADIUS
        local length = attrs[ATTR_LENGTH] or BASE_BLADE_LENGTH
        local rOut = bodyRadius + length

        emit_marker(px, rootY, pz, bodyRadius * 2.0, 0.06, bodyRadius * 2.0, 60, 170, 255)

        for seg = 1, DEBUG_RING_SEGMENTS do
          emit_marker(
            px + DEBUG_RING_COS[seg] * rOut,
            rootY,
            pz + DEBUG_RING_SIN[seg] * rOut,
            0.16, 0.08, 0.16,
            40, 240, 160
          )
        end

        local count = attrs[ATTR_COUNT] or 0
        local mask = attrs[ATTR_MASK] or 0
        if count > 0 and mask > 0 then
          local anchorTime = attrs[ATTR_ANCHOR_TIME] or renderNow
          local anchorTheta = attrs[ATTR_ANCHOR_THETA] or 0.0
          local omega = attrs[ATTR_OMEGA] or 0.0
          local baseTheta = (anchorTheta + omega * (renderNow - anchorTime)) % TWO_PI
          local stepCos = STEP_COS[count]
          local stepSin = STEP_SIN[count]
          if not stepCos then
            local stepAng = TWO_PI / count
            stepCos = cos(stepAng)
            stepSin = sin(stepAng)
          end
          local dirX = cos(baseTheta)
          local dirZ = sin(baseTheta)
          local m = mask
          for slot = 0, count - 1 do
            local bit = m % 2
            m = (m - bit) * 0.5
            if bit == 1 then
              emit_marker(
                px + dirX * rOut,
                rootY,
                pz + dirZ * rOut,
                tipDia, tipDia, tipDia,
                255, 225, 45
              )
            end
            if slot < count - 1 then
              local nx = dirX * stepCos - dirZ * stepSin
              local nz = dirX * stepSin + dirZ * stepCos
              dirX, dirZ = nx, nz
            end
          end
        end
      end
    end
  end

  local clashes = self._debugClashMarkers
  for i = 1, #clashes do
    local rec = clashes[i]
    if rec and rec.expireAt and now < rec.expireAt then
      emit_marker(rec.x, rec.y, rec.z, 0.26, 0.26, 0.26, 255, 60, 220)
    end
  end

  for i = used + 1, prevCount do
    local unit = active[i]
    if unit ~= nil then
      hideFn(unit)
      pool[#pool + 1] = unit
      active[i] = nil
    end
  end
  self._debugMarkerActiveCount = used
end

function BladeRenderer:_sync_fresnel(userId, attrs, now)
  local applyFresnel = self.host.apply_fresnel
  if not applyFresnel then
    return
  end
  local baseMode = "none"
  local isAlive = (attrs ~= nil and attrs[ATTR_STATE] == STATE_ALIVE)
  if isAlive then
    local invulnerableEnd = attrs[ATTR_INVULNERABLE_END]
    local stunEnd = attrs[ATTR_STUN_END]
    local slowEnd = attrs[ATTR_SLOW_END]
    baseMode = resolve_fresnel_mode(
      attrs[ATTR_IS_LEADER] == true,
      invulnerableEnd ~= nil and invulnerableEnd > now,
      stunEnd ~= nil and stunEnd > now,
      slowEnd ~= nil and slowEnd > now,
      attrs[ATTRS.IS_RED_NAME] == true
    )
  end

  local isFlashActive = false
  local rec = self.hitFlashes[userId]
  if rec ~= nil then
    if now >= rec.cooldownEnd then
      self.hitFlashes[userId] = nil
    elseif isAlive and now < rec.flashEnd then
      isFlashActive = true
    end
  end

  local mode = compose_fresnel_mode(baseMode, isFlashActive)
  if self.fresnelModes[userId] ~= mode then
    self.fresnelModes[userId] = mode
    applyFresnel(userId, mode)
  end
end

function BladeRenderer:_render_player_blades(snap, now, fid)
  local uid = snap.userId
  local updateFast = self.host.update_blade_unit_fast
  if updateFast then
    local attrs = snap.attrs
    if not attrs or attrs[ATTR_STATE] ~= STATE_ALIVE then
      return
    end
    local count = attrs[ATTR_COUNT] or 0
    local mask = attrs[ATTR_MASK] or 0
    if count <= 0 or mask <= 0 then
      return
    end

    local slots = self.active[uid]
    if slots == nil then
      slots = acquire_slot_map(self._slotMapPool)
      self.active[uid] = slots
    end
    slots.frame = fid

    local anchorTime = attrs[ATTR_ANCHOR_TIME] or now
    local anchorTheta = attrs[ATTR_ANCHOR_THETA] or 0.0
    local omega = attrs[ATTR_OMEGA] or 0.0
    local baseTheta = (anchorTheta + omega * (now - anchorTime)) % TWO_PI

    local length = attrs[ATTR_LENGTH] or BASE_BLADE_LENGTH
    local level = attrs[ATTR_LEVEL] or BASE_LEVEL
    local visual = BLADE_VISUAL_BY_LEVEL[level] or blade_visual_readonly(level)
    local color = visual.color
    local r, g, b = color.r, color.g, color.b
    local thickScale = visual.thicknessScale

    local stepCos = STEP_COS[count]
    local stepSin = STEP_SIN[count]
    if not stepCos then
      local stepAng = TWO_PI / count
      stepCos = cos(stepAng)
      stepSin = sin(stepAng)
    end

    local dirX = cos(baseTheta)
    local dirZ = sin(baseTheta)
    local px = snap.x
    local rootY = (snap.y or 0.0) + BLADE_HEIGHT_OFFSET
    local pz = snap.z
    local bodyRadius = attrs[ATTR_BODY_RADIUS] or BODY_RADIUS
    local bladePool = self.pool
    local createBladeFn = self.host.create_blade_unit
    local slotFrames = slots.f
    local maxSlot = slots.maxSlot
    local m = mask

    for slot = 0, count - 1 do
      local bit = m % 2
      m = (m - bit) * 0.5
      if bit == 1 then
        local unit = slots[slot]
        if unit == nil then
          local pn = #bladePool
          if pn > 0 then
            unit = bladePool[pn]
            bladePool[pn] = nil
          else
            unit = createBladeFn()
          end
          slots[slot] = unit
          if slot > maxSlot then
            maxSlot = slot
          end
        end
        slotFrames[slot] = fid
        updateFast(
          unit,
          px + dirX * bodyRadius, rootY, pz + dirZ * bodyRadius,
          dirX, dirZ,
          length, thickScale, r, g, b
        )
      end
      if slot < count - 1 then
        local nx = dirX * stepCos - dirZ * stepSin
        local nz = dirX * stepSin + dirZ * stepCos
        dirX, dirZ = nx, nz
      end
    end

    if maxSlot >= 0 then
      local hideFn = self.host.hide_blade_unit
      local newMax = -1
      for s = 0, maxSlot do
        local unit = slots[s]
        if unit ~= nil then
          if slotFrames[s] ~= fid then
            hideFn(unit)
            bladePool[#bladePool + 1] = unit
            slots[s] = nil
          else
            newMax = s
          end
        end
      end
      slots.maxSlot = newMax
    end
    return
  end

  local slots = self.active[uid]
  if slots == nil then
    slots = acquire_slot_map(self._slotMapPool)
    self.active[uid] = slots
  end
  slots.frame = fid
  self._curSlots = slots
  self._curFrameId = fid

  local rendered = for_each_render_blade(
    snap.attrs, now, snap.x, snap.y, snap.z, self._onBladeSlot
  )

  local maxSlot = slots.maxSlot
  if maxSlot >= 0 then
    local hideFn = self.host.hide_blade_unit
    local bladePool = self.pool
    local slotFrames = slots.f
    local newMax = -1
    for s = 0, maxSlot do
      local unit = slots[s]
      if unit ~= nil then
        if slotFrames[s] ~= fid then
          hideFn(unit)
          bladePool[#bladePool + 1] = unit
          slots[s] = nil
        else
          newMax = s
        end
      end
    end
    slots.maxSlot = newMax
    if rendered == 0 and newMax < 0 then
      self.active[uid] = nil
      slots.frame = 0
      self._slotMapPool[#self._slotMapPool + 1] = slots
    end
  elseif rendered == 0 then
    self.active[uid] = nil
    slots.frame = 0
    self._slotMapPool[#self._slotMapPool + 1] = slots
  end
end

function BladeRenderer:_render_player_held(snap, fid)
  local attrs = snap.attrs
  if not attrs or attrs[ATTR_STATE] ~= STATE_ALIVE then
    return
  end
  local itemId = attrs[ATTR_HELD_ITEM]
  if not itemId or itemId == "" then
    return
  end
  local cfg = HELD_ITEM_VISUALS[itemId]
  if not cfg then
    return
  end
  local uid = snap.userId
  local activeHeld = self.activeHeld
  local activeHeldKind = self.activeHeldKind
  local heldUnit = activeHeld[uid]
  if heldUnit ~= nil and activeHeldKind[uid] ~= itemId then
    self.host.hide_held_unit(heldUnit)
    local oldPool = get_kind_pool(self.heldPools, activeHeldKind[uid] or "_default")
    oldPool[#oldPool + 1] = heldUnit
    heldUnit = nil
  end
  if heldUnit == nil then
    local kindPool = get_kind_pool(self.heldPools, itemId)
    heldUnit = acquire_unit(kindPool, self.host.create_held_unit, itemId)
    activeHeld[uid] = heldUnit
    activeHeldKind[uid] = itemId
  end

  local updateHeldFast = self.host.update_held_unit_fast
  if updateHeldFast then
    updateHeldFast(
      heldUnit,
      (snap.x or 0.0) + (cfg.offsetX or 0.0),
      (snap.y or 0.0) + (cfg.offsetY or HELD_ITEM_OFFSET_Y),
      (snap.z or 0.0) + (cfg.offsetZ or 0.0)
    )
    self._activeHeldFrame[uid] = fid
    return
  end

  local heldSpec = self._heldSpecs[heldUnit]
  if heldSpec == nil then
    heldSpec = {}
    self._heldSpecs[heldUnit] = heldSpec
  end
  if not held_item_visual_spec_into(heldSpec, itemId, snap.x, snap.y, snap.z) then
    return
  end
  heldSpec.userId = uid
  self.host.update_held_unit(heldUnit, heldSpec)
  self._activeHeldFrame[uid] = fid
end

function BladeRenderer:_render_players(now, lx, lz, renderNow)
  local fid = self._frameId + 1
  self._frameId = fid
  if renderNow == nil then
    renderNow = now
  end

  local host = self.host
  local snapshots = host.get_player_render_inputs(lx, lz) or EMPTY_TABLE
  local hasHeldHooks = host.create_held_unit ~= nil
    and host.update_held_unit ~= nil
    and host.hide_held_unit ~= nil
  local hasRedNameHooks = host.update_red_name_badge ~= nil and host.remove_red_name_badge ~= nil
  local seenUserFrame = self._seenUserFrame
  local hasLocalPos = (lx ~= nil and lz ~= nil)

  for i = 1, #snapshots do
    local snap = snapshots[i]
    local uid = snap.userId
    seenUserFrame[uid] = fid
    local inView = true
    if hasLocalPos then
      local dx = lx - snap.x
      local dz = lz - snap.z
      inView = (dx * dx + dz * dz) <= VIEW_DIST_SQ
    end
    if inView then
      self:_sync_fresnel(uid, snap.attrs, now)
      self:_render_player_blades(snap, renderNow, fid)
      if hasHeldHooks then
        self:_render_player_held(snap, fid)
      end
      if hasRedNameHooks then
        local attrs = snap.attrs
        if attrs and attrs[ATTR_STATE] == STATE_ALIVE and attrs[ATTRS.IS_RED_NAME] == true then
          host.update_red_name_badge(uid, attrs[ATTRS.DISPLAY_NAME] or tostring(uid), attrs[ATTRS.KILL_STREAK] or 0)
          self._activeRedNameFrame[uid] = fid
        end
      end
    end
  end

  if hasRedNameHooks then
    for uid in pairs(self._activeRedNameFrame) do
      if self._activeRedNameFrame[uid] ~= fid then
        host.remove_red_name_badge(uid)
        self._activeRedNameFrame[uid] = nil
      end
    end
  end

  local active = self.active
  local bladePool = self.pool
  local hideBladeFn = host.hide_blade_unit
  local slotMapPool = self._slotMapPool
  for uid, slots in pairs(active) do
    if slots.frame ~= fid then
      recycle_slot_map(slots, bladePool, hideBladeFn, slotMapPool)
      active[uid] = nil
    end
  end

  if hasHeldHooks then
    local activeHeld = self.activeHeld
    local activeHeldKind = self.activeHeldKind
    local activeHeldFrame = self._activeHeldFrame
    local heldPools = self.heldPools
    local hideHeldFn = host.hide_held_unit
    for uid, unit in pairs(activeHeld) do
      if activeHeldFrame[uid] ~= fid then
        hideHeldFn(unit)
        local kind = activeHeldKind[uid] or "_default"
        local kindPool = get_kind_pool(heldPools, kind)
        kindPool[#kindPool + 1] = unit
        activeHeld[uid] = nil
        activeHeldKind[uid] = nil
        activeHeldFrame[uid] = nil
      end
    end
  end

  local hitFlashes = self.hitFlashes
  if next(hitFlashes) ~= nil then
    for uid, rec in pairs(hitFlashes) do
      if seenUserFrame[uid] ~= fid or now >= rec.cooldownEnd then
        hitFlashes[uid] = nil
      end
    end
  end

  local fresnelModes = self.fresnelModes
  for uid, mode in pairs(fresnelModes) do
    if seenUserFrame[uid] ~= fid then
      if mode ~= "none" and host.apply_fresnel then
        host.apply_fresnel(uid, "none")
      end
      fresnelModes[uid] = nil
      seenUserFrame[uid] = nil
    end
  end
  return snapshots
end

function BladeRenderer:_resolve_leader_info(snapshots)
  local hudLeader = self._getLeaderState and self._getLeaderState() or nil
  for i = 1, #snapshots do
    local snap = snapshots[i]
    local attrs = snap.attrs
    if attrs and attrs[ATTR_IS_LEADER] then
      local buf = self._leaderInfoBuf
      buf.userId = snap.userId
      buf.x = snap.x
      buf.y = snap.y
      buf.z = snap.z
      buf.state = attrs[ATTR_STATE]
      return buf
    end
  end
  return hudLeader
end

function BladeRenderer:_update_leader_arrow(lx, ly, lz, snapshots)
  local onLeaderArrow = self._onLeaderArrow
  local needArrow = self.host.update_leader_arrow or onLeaderArrow
  if not needArrow then
    return
  end
  local localPos = nil
  if lx ~= nil then
    localPos = self._localPosBuf
    localPos.x = lx
    localPos.y = ly or 0.0
    localPos.z = lz
  end
  local leaderInfo = self:_resolve_leader_info(snapshots)
  local viewParams = nil
  if localPos and leaderInfo and self.host.get_leader_view_params then
    viewParams = self.host.get_leader_view_params(leaderInfo)
  end
  if not viewParams then
    viewParams = self._defaultViewParams
    viewParams.localUserId = nil
  end
  if not viewParams.localUserId then
    viewParams.localUserId = self:_get_local_user_id()
  end
  local spec = Protocol.compute_leader_arrow(localPos, leaderInfo, viewParams)
  if self.host.update_leader_arrow then
    self.host.update_leader_arrow(spec)
  end
  if onLeaderArrow then
    onLeaderArrow(spec)
  end
end

function BladeRenderer:_step_ice_squashes(now)
  local iceSquashes = self.iceSquashes
  if next(iceSquashes) == nil then
    return
  end
  local applyFn = self.host.apply_ice_visual_scale
  for iceId, rec in pairs(iceSquashes) do
    local mulY, mulXZ, done
    if rec.endTime ~= nil and now >= rec.endTime then
      mulY, mulXZ, done = 1.0, 1.0, true
    else
      mulY, mulXZ, done = compute_ice_squash_multipliers(now - rec.startTime)
    end
    if done then
      if applyFn then
        local base = rec.baseScale
        applyFn(iceId, base, base, base, rec.kind)
      end
      iceSquashes[iceId] = nil
    elseif applyFn then
      local base = rec.baseScale
      applyFn(iceId, base * mulXZ, base * mulY, base * mulXZ, rec.kind)
    end
  end
end

function BladeRenderer:on_frame()
  local now = self.host.get_server_time() or 0.0
  local renderNow = (now < self.hitstopEnd) and self.hitstopFreezeTime or now
  local lx, ly, lz = self.host.get_local_position()
  local snapshots = self:_render_players(now, lx, lz, renderNow)
  if self._hitboxDebugEnabled then
    self:_render_hitbox_debug(snapshots, now, lx, lz, renderNow)
  end
  self:_step_ice_squashes(now)
  local stepDropHover = self.host.step_loot_drop_hover
  if stepDropHover then
    stepDropHover(now, lx, lz)
  end
  self:_update_leader_arrow(lx, ly, lz, snapshots)
end

return BladeRenderer
