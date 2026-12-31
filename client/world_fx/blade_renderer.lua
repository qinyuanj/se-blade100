local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
local ProtocolApi = require("common.protocol.api")
local Protocol = ProtocolApi.Protocol
local PresentationRules = ProtocolApi.PresentationRules
local UiKit = require("client.ui_kit.api")
local VisualAssets = UiKit.VisualAssets
local CombatJuice2D = UiKit.CombatJuice2D
local ids_match = UiKit.EuiPrimitives.ids_match

local BladeRenderer = {}
BladeRenderer.__index = BladeRenderer

local VIEW_DIST_SQ = VisualAssets.CLIENT_VIEW_DISTANCE * VisualAssets.CLIENT_VIEW_DISTANCE
local ATTRS = Config.ATTRS
local ATTR_STATE = ATTRS.STATE
local ATTR_HELD_ITEM = ATTRS.HELD_ITEM
local ATTR_COUNT = ATTRS.COUNT
local ATTR_MASK = ATTRS.MASK
local ATTR_LENGTH = ATTRS.LENGTH
local ATTR_ANCHOR_TIME = ATTRS.ANCHOR_TIME
local ATTR_ANCHOR_THETA = ATTRS.ANCHOR_THETA
local ATTR_OMEGA = ATTRS.OMEGA
local ATTR_LEVEL = ATTRS.LEVEL
local ATTR_BODY_RADIUS = ATTRS.BODY_RADIUS
local ATTR_DISPLAY_NAME = ATTRS.DISPLAY_NAME
local ATTR_HEALTH = ATTRS.HEALTH
local ATTR_MAX_HEALTH = ATTRS.MAX_HEALTH
local ATTR_LIFE_ID = ATTRS.LIFE_ID
local ATTR_SKILL_EXPAND_END = ATTRS.SKILL_EXPAND_END
local STATE_ALIVE = Config.PLAYER_STATE.ALIVE
local INVULNERABLE_SHIELD_ITEM_ID = Config.HELD_ITEM and Config.HELD_ITEM.INVULNERABLE_SHIELD or nil
local BODY_RADIUS = Config.BODY_RADIUS
local BASE_BLADE_LENGTH = Config.BASE_BLADE_LENGTH
local BLADE_HEIGHT_OFFSET = Config.BLADE_HEIGHT_OFFSET
local BASE_LEVEL = Config.BASE_LEVEL
local HELD_ITEM_VISUALS = VisualAssets.HELD_ITEM_VISUALS
local HELD_ITEM_OFFSET_Y = VisualAssets.HELD_ITEM_OFFSET_Y
local EMPTY_TABLE = {}
local EXPAND_FX_CFG = (VisualAssets.FX_ASSETS and VisualAssets.FX_ASSETS.blade_expand) or EMPTY_TABLE
local EXPAND_BLADE_COLOR = EXPAND_FX_CFG.bladeColor or { r = 255, g = 158, b = 36 }
local DEFENSE_FX_CFG = (VisualAssets.FX_ASSETS and VisualAssets.FX_ASSETS.blade_defense) or EMPTY_TABLE
local DEFENSE_BLADE_COLOR = DEFENSE_FX_CFG.bladeColor or { r = 85, g = 206, b = 255 }
local ATTR_SKILL_DEFENSE_END = ATTRS.SKILL_DEFENSE_END
local ICE_VISUALS = Config.ICE_VISUALS or EMPTY_TABLE
local ICE_KIND_NORMAL = (Config.ICE_KIND and Config.ICE_KIND.NORMAL) or "normal"
local ICE_KIND_RARE = (Config.ICE_KIND and Config.ICE_KIND.RARE) or "rare"
local COMBAT_JUICE = VisualAssets.COMBAT_JUICE or EMPTY_TABLE
local HIT_FLASH_DURATION = COMBAT_JUICE.HIT_FLASH_DURATION or 0.09
local DAMAGED_BAR = VisualAssets.DAMAGED_BAR
local DAMAGED_BAR_NEAR_DIST_SQ = (DAMAGED_BAR.nearDistance or 15.0) * (DAMAGED_BAR.nearDistance or 15.0)
local DAMAGED_BAR_MAX_COUNT = DAMAGED_BAR.maxCount or 6
local DAMAGED_BAR_HOLD_SEC = DAMAGED_BAR.holdDuration or 3.0
local DAMAGED_BAR_FADE_SEC = DAMAGED_BAR.fadeDuration or 0.5
local DAMAGED_BAR_SELF_PRIORITY_SEC = DAMAGED_BAR_HOLD_SEC + DAMAGED_BAR_FADE_SEC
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
local FRESNEL_PROTECTED = Config.FRESNEL_PROTECTED or EMPTY_TABLE
local PROTECTED_BLADE_R = FRESNEL_PROTECTED.r or 210
local PROTECTED_BLADE_G = FRESNEL_PROTECTED.g or 245
local PROTECTED_BLADE_B = FRESNEL_PROTECTED.b or 255
local PROTECTED_BLADE = VisualAssets.PROTECTED_BLADE or EMPTY_TABLE
local PROTECTED_THICK_SCALE = PROTECTED_BLADE.THICKNESS_SCALE or 0.55
local PROTECTED_PULSE_WINDOW_SEC = PROTECTED_BLADE.PULSE_WINDOW_SEC or 0.8
local PROTECTED_PULSE_NORMAL_THICK_SCALE = PROTECTED_BLADE.PULSE_NORMAL_THICKNESS_SCALE or 0.85
local PROTECTED_PULSE_HALF_PERIOD_SEC = PROTECTED_BLADE.PULSE_HALF_PERIOD_SEC or 0.10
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

local BLADE_VISUAL_BY_LEVEL = Protocol.BLADE_VISUAL_BY_LEVEL
local blade_visual_readonly = Protocol.blade_visual_readonly
local is_cue_blocked = PresentationRules.is_cue_blocked
local derive_player_presentation = PresentationRules.derive_player_presentation
local cue_target = PresentationRules.cue_target
local cue_source = PresentationRules.cue_source

local new_event_gate = PresentationRules.new_event_gate

local function ease_out_quad(u)
  local inv = 1.0 - u
  return 1.0 - inv * inv
end

local function smoothstep01(u)
  return u * u * (3.0 - 2.0 * u)
end

local is_heavy_hit = CombatJuice2D.is_heavy_hit

local function compute_damaged_bar_opacity(lastHitAt, now)
  local elapsed = now - (lastHitAt or now)
  if elapsed < 0.0 then
    elapsed = 0.0
  end
  if elapsed <= DAMAGED_BAR_HOLD_SEC then
    return 1.0
  end
  local total = DAMAGED_BAR_HOLD_SEC + DAMAGED_BAR_FADE_SEC
  if elapsed >= total or DAMAGED_BAR_FADE_SEC <= 0.0 then
    return 0.0
  end
  return 1.0 - (elapsed - DAMAGED_BAR_HOLD_SEC) / DAMAGED_BAR_FADE_SEC
end

local function compare_damaged_bar_candidates(a, b)
  local ap = (a.priority == true)
  local bp = (b.priority == true)
  if ap ~= bp then
    return ap
  end
  if a.lastHitAt ~= b.lastHitAt then
    return a.lastHitAt > b.lastHitAt
  end
  return tostring(a.userId) < tostring(b.userId)
end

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

function BladeRenderer.new(worldFx, opts)
  assert(
    type(worldFx) == "table" and type(worldFx.world) == "table" and type(worldFx.visuals) == "table",
    "BladeRenderer.new 需要注入包含 world 与 visuals 的 WorldFx 端口"
  )
  opts = opts or EMPTY_TABLE
  local self = setmetatable({}, BladeRenderer)
  self.worldFx = worldFx
  ---@type table<string, any>
  self._world = worldFx.world
  ---@type table<string, any>
  self._visuals = worldFx.visuals

  self.fresnelModes = {}
  self.hitFlashes = {}
  self.iceSquashes = {}
  self.killCallouts = {}
  self.damagedBars = {}
  self.hitstopEnd = 0.0
  self.hitstopFreezeTime = 0.0
  self.hitstopCooldownEnd = 0.0

  self._hitboxDebugEnabled = (opts.hitboxDebug == true)
  self._debugClashMarkers = {}
  self._debugClashCursor = 0

  self._frameId = 0
  self._seenUserFrame = {}
  self._flagScratch = {}
  self._ownsEventGate = (opts.eventGate == nil)
  self._eventGate = opts.eventGate or new_event_gate()
  self._derivedScratch = {}
  self._transientScratch = {
    isHitFlashActive = false,
    protectedPulseWindowSec = PROTECTED_PULSE_WINDOW_SEC,
    protectedPulseHalfPeriodSec = PROTECTED_PULSE_HALF_PERIOD_SEC,
  }

  return self
end

function BladeRenderer:_get_local_user_id()
  local getUid = self._world.get_local_user_id
  if getUid then
    return getUid()
  end
  return nil
end

function BladeRenderer:_get_player_attrs(userId)
  if userId == nil then
    return nil
  end
  ---@type table<string, any>
  local world = self._world
  local getPlayerAttrs = world.get_player_attrs
  if getPlayerAttrs then
    local attrs = getPlayerAttrs(userId)
    if attrs ~= nil then
      return attrs
    end
  end
  local localId = self:_get_local_user_id()
  if localId ~= nil and userId == localId and world.get_local_char_attrs then
    local localAttrs = world.get_local_char_attrs()
    if type(localAttrs) == "table" and next(localAttrs) ~= nil then
      return localAttrs
    end
  end
  return nil
end

function BladeRenderer:_trigger_hitstop(now, frameDt)
  if frameDt ~= nil and frameDt > (Config.HITSTOP_SKIP_FRAME_DT or 0.033) then
    self.hitstopEnd = 0.0
    return
  end
  if now >= self.hitstopCooldownEnd then
    self.hitstopFreezeTime = now
    self.hitstopEnd = now + HITSTOP_DURATION
    self.hitstopCooldownEnd = now + HITSTOP_COOLDOWN
  end
end

function BladeRenderer:on_combat_fx(ev, now, allowed, sourceSuppressed, frameDt)
  if type(ev) ~= "table" or not ev.type then
    return
  end
  if now == nil then
    local getTime = self._world.get_server_time
    now = getTime and getTime() or 0.0
  end

  if allowed == false then
    return
  end
  local kind = ev.type
  local targetAttrs = nil
  if allowed == nil then
    local targetId = cue_target(ev)
    if targetId ~= nil then
      targetAttrs = self:_get_player_attrs(targetId)
    end
    if self._ownsEventGate and not self._eventGate.record(ev, now, targetAttrs) then
      return
    end
  end
  if sourceSuppressed == nil then
    local srcId = cue_source(ev)
    local srcAttrs = srcId ~= nil and self:_get_player_attrs(srcId) or nil
    sourceSuppressed = self._eventGate.is_source_stale(ev, srcAttrs)
  end
  if kind == "player_hit" then
    local victimId = ev.victimId
    if victimId ~= nil then
      if allowed == nil then
        local flags = self._eventGate.resolve_state_flags(victimId, targetAttrs, now, self._flagScratch)
        if is_cue_blocked(kind, flags) then
          return
        end
      end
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
      local localIdForBar = self:_get_local_user_id()
      local barTargetAttrs = targetAttrs or self:_get_player_attrs(victimId)
      local attrLife = type(barTargetAttrs) == "table" and tonumber(barTargetAttrs[ATTR_LIFE_ID]) or nil
      local evLife = tonumber(ev.lifeId)
      local isLocalVictim = localIdForBar ~= nil and ids_match(victimId, localIdForBar)
      local isFreshLife = (evLife == nil) or (attrLife == nil) or (evLife >= attrLife)
      local barAlive = (type(barTargetAttrs) ~= "table") or (barTargetAttrs[ATTR_STATE] == STATE_ALIVE)
      if not isLocalVictim and not sourceSuppressed and barAlive and isFreshLife then
        local dRec = self.damagedBars[victimId]
        local nextLife = evLife or attrLife
        if dRec == nil or (nextLife ~= nil and dRec.lifeId ~= nil and dRec.lifeId ~= nextLife) then
          dRec = { userId = victimId }
          self.damagedBars[victimId] = dRec
        end
        dRec.lastHitAt = now
        dRec.lifeId = evLife or attrLife
        if localIdForBar ~= nil and ids_match(ev.attackerId, localIdForBar) then
          dRec.lastSelfHitAt = now
        end
      end
    end
    local localId = self:_get_local_user_id()
    local isLocalVictim = localId ~= nil and ev.victimId == localId
    local isLocalAttacker = localId ~= nil and ev.attackerId == localId and not sourceSuppressed
    if (isLocalVictim or isLocalAttacker) and is_heavy_hit(ev) then
      self:_trigger_hitstop(now, frameDt)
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
  elseif kind == "held_item_used" then
    if allowed == nil and ev.casterId ~= nil then
      local flags = self._eventGate.resolve_state_flags(ev.casterId, targetAttrs, now, self._flagScratch)
      if is_cue_blocked(kind, flags) then
        return
      end
    end
    if INVULNERABLE_SHIELD_ITEM_ID ~= nil and ev.itemId == INVULNERABLE_SHIELD_ITEM_ID and ev.casterId ~= nil then
      self.hitFlashes[ev.casterId] = nil
    end
  elseif kind == "player_kill" then
    if ev.victimId ~= nil then
      self.killCallouts[ev.victimId] = nil
      self.hitFlashes[ev.victimId] = nil
      self.damagedBars[ev.victimId] = nil
      local removeDamagedBar = self._visuals.remove_damaged_bar
      if removeDamagedBar then
        removeDamagedBar(ev.victimId)
      end
      local dropTrail = self._visuals.drop_speed_boost_trail
      if dropTrail then
        dropTrail(ev.victimId)
      end
    end
    if ev.killerId ~= nil and not sourceSuppressed and not ev.isMutualKill and not ev.suppressMultiKillPresentation then
      local killerAttrs = self:_get_player_attrs(ev.killerId)
      local killerFlags = self._eventGate.resolve_state_flags(ev.killerId, killerAttrs, now, self._flagScratch)
      if not is_cue_blocked("kill_callout", killerFlags) then
        local callout = VisualAssets.resolve_kill_callout(ev.multiKillCount)
        self.killCallouts[ev.killerId] = {
          text = callout.text,
          fontSize = callout.fontSize,
          startTime = now,
          expireAt = now + (callout.duration or 3.0),
        }
      end
    end
    local localId = self:_get_local_user_id()
    if localId ~= nil and (ev.victimId == localId or (ev.killerId == localId and not sourceSuppressed)) then
      self:_trigger_hitstop(now, frameDt)
    end
  elseif kind == "player_respawn" then
    if ev.userId ~= nil then
      self.damagedBars[ev.userId] = nil
      local removeDamagedBar = self._visuals.remove_damaged_bar
      if removeDamagedBar then
        removeDamagedBar(ev.userId)
      end
    end
  elseif kind == "blade_break" then
    local localId = self:_get_local_user_id()
    if localId ~= nil and (ev.ownerId == localId or ev.attackerId == localId) then
      self:_trigger_hitstop(now, frameDt)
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

function BladeRenderer:set_hitbox_debug_enabled(enabled)
  local nextState = (enabled == true)
  if self._hitboxDebugEnabled == nextState then
    return nextState
  end
  self._hitboxDebugEnabled = nextState
  if not nextState then
    local clearFn = self._visuals.clear_debug_markers
    if clearFn then
      clearFn()
    end
    local clashes = self._debugClashMarkers
    for i = 1, #clashes do
      clashes[i].expireAt = -1.0
    end
  end
  return nextState
end

function BladeRenderer:_render_hitbox_debug(snapshots, now, lx, lz, renderNow)
  local emitMarker = self._visuals.sync_debug_marker
  if not emitMarker then
    return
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

        emitMarker(px, rootY, pz, bodyRadius * 2.0, 0.06, bodyRadius * 2.0, 60, 170, 255)

        for seg = 1, DEBUG_RING_SEGMENTS do
          emitMarker(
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
          local dirX, dirZ, stepCos, stepSin = Geometry.blade_ring_pose(anchorTheta, anchorTime, omega, renderNow, count)
          local m = mask
          for slot = 0, count - 1 do
            local bit = m % 2
            m = (m - bit) * 0.5
            if bit == 1 then
              emitMarker(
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
      emitMarker(rec.x, rec.y, rec.z, 0.26, 0.26, 0.26, 255, 60, 220)
    end
  end
end

function BladeRenderer:_apply_fresnel_mode(userId, mode)
  local applyFresnel = self._visuals.apply_fresnel
  if not applyFresnel then
    return
  end
  if self.fresnelModes[userId] ~= mode then
    self.fresnelModes[userId] = mode
    applyFresnel(userId, mode)
  end
end

function BladeRenderer:_render_player_blades(snap, renderNow, bladeMode, now)
  local syncBlade = self._visuals.sync_blade
  if not syncBlade or bladeMode == "hidden" then
    return
  end
  local attrs = snap.attrs
  if not attrs then
    return
  end
  local count = attrs[ATTR_COUNT] or 0
  local mask = attrs[ATTR_MASK] or 0
  if count <= 0 or mask <= 0 then
    return
  end

  local anchorTime = attrs[ATTR_ANCHOR_TIME] or renderNow
  local anchorTheta = attrs[ATTR_ANCHOR_THETA] or 0.0
  local omega = attrs[ATTR_OMEGA] or 0.0
  local dirX, dirZ, stepCos, stepSin = Geometry.blade_ring_pose(anchorTheta, anchorTime, omega, renderNow, count)

  local length = attrs[ATTR_LENGTH] or BASE_BLADE_LENGTH
  local level = attrs[ATTR_LEVEL] or BASE_LEVEL
  local visual = BLADE_VISUAL_BY_LEVEL[level] or blade_visual_readonly(level)
  local color = visual.color
  local r, g, b = color.r, color.g, color.b
  local thickScale = visual.thicknessScale

  if bladeMode == "protected_pulse" then
    thickScale = thickScale * PROTECTED_PULSE_NORMAL_THICK_SCALE
  elseif bladeMode == "protected_solid" then
    r = PROTECTED_BLADE_R
    g = PROTECTED_BLADE_G
    b = PROTECTED_BLADE_B
    thickScale = thickScale * PROTECTED_THICK_SCALE
  end

  local expandEnd = attrs[ATTR_SKILL_EXPAND_END]
  if type(expandEnd) == "number" and expandEnd > (now or renderNow or 0.0) then
    r = EXPAND_BLADE_COLOR.r
    g = EXPAND_BLADE_COLOR.g
    b = EXPAND_BLADE_COLOR.b
  end
  local defenseEnd = attrs[ATTR_SKILL_DEFENSE_END]
  if type(defenseEnd) == "number" and defenseEnd > (now or renderNow or 0.0) then
    r = DEFENSE_BLADE_COLOR.r
    g = DEFENSE_BLADE_COLOR.g
    b = DEFENSE_BLADE_COLOR.b
  end

  local uid = snap.userId
  local px = snap.x
  local rootY = (snap.y or 0.0) + BLADE_HEIGHT_OFFSET
  local pz = snap.z
  local bodyRadius = attrs[ATTR_BODY_RADIUS] or BODY_RADIUS
  local m = mask

  for slot = 0, count - 1 do
    local bit = m % 2
    m = (m - bit) * 0.5
    if bit == 1 then
      syncBlade(
        uid,
        slot,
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
end

function BladeRenderer:_render_player_held(snap)
  local syncHeld = self._visuals.sync_held_item
  if not syncHeld then
    return
  end
  local attrs = snap.attrs
  if not attrs then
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
  syncHeld(
    snap.userId,
    itemId,
    (snap.x or 0.0) + (cfg.offsetX or 0.0),
    (snap.y or 0.0) + (cfg.offsetY or HELD_ITEM_OFFSET_Y),
    (snap.z or 0.0) + (cfg.offsetZ or 0.0)
  )
end

function BladeRenderer:_render_players(now, lx, lz, renderNow)
  local fid = self._frameId + 1
  self._frameId = fid
  if renderNow == nil then
    renderNow = now
  end

  ---@type table<string, any>
  local world = self._world
  ---@type table<string, any>
  local visuals = self._visuals
  local getInputs = world.get_player_render_inputs
  local snapshots = (getInputs and getInputs(lx, lz)) or EMPTY_TABLE
  local syncRedName = visuals.sync_red_name_badge
  local syncKillCallout = visuals.sync_kill_callout
  local syncSpeedTrail = visuals.sync_speed_boost_trail
  local killCallouts = self.killCallouts
  local seenUserFrame = self._seenUserFrame
  local hasLocalPos = (lx ~= nil and lz ~= nil)
  local localId = self:_get_local_user_id()
  local damagedBars = self.damagedBars
  local syncDamagedBar = visuals.sync_damaged_bar
  local removeDamagedBar = visuals.remove_damaged_bar
  local selectedDamaged = self._selectedDamaged
  if not selectedDamaged then
    selectedDamaged = {}
    self._selectedDamaged = selectedDamaged
  else
    for uid in pairs(selectedDamaged) do
      selectedDamaged[uid] = nil
    end
  end
  local cand = self._damagedCandList
  if not cand then
    cand = {}
    self._damagedCandList = cand
  end

  -- 先按优先级、15m 距离与六条上限选出本帧可见集合，再随主循环原地同步血条。
  for i = 1, #snapshots do
    local snap = snapshots[i]
    local uid = snap.userId
    local dRec = damagedBars[uid]
    if dRec ~= nil then
      local attrs = snap.attrs
      local attrLife = attrs and tonumber(attrs[ATTR_LIFE_ID]) or nil
      local dx, dz = (hasLocalPos and (lx - snap.x) or nil), (hasLocalPos and (lz - snap.z) or nil)
      local distSq = dx and (dx * dx + dz * dz) or nil
      local inView = (not hasLocalPos) or (distSq <= VIEW_DIST_SQ)
      local lifeOk = (dRec.lifeId == nil) or (attrLife == nil) or (dRec.lifeId == attrLife)
      local alive = (not attrs) or (attrs[ATTR_STATE] ~= Config.PLAYER_STATE.DEAD)
      local opacity = compute_damaged_bar_opacity(dRec.lastHitAt, now)
      local notSelf = localId == nil or not ids_match(uid, localId)
      local selfPriority = dRec.lastSelfHitAt ~= nil
        and (now - dRec.lastSelfHitAt) <= DAMAGED_BAR_SELF_PRIORITY_SEC
      dRec.priority = selfPriority
      local nearOk = selfPriority or (distSq ~= nil and distSq <= DAMAGED_BAR_NEAR_DIST_SQ)
      if lifeOk and alive and opacity > 0.0 and notSelf and inView and nearOk then
        cand[#cand + 1] = dRec
      elseif not lifeOk or not alive or opacity <= 0.0 then
        damagedBars[uid] = nil
        if removeDamagedBar then
          removeDamagedBar(uid)
        end
      end
    end
  end
  if #cand > 1 then
    table.sort(cand, compare_damaged_bar_candidates)
  end
  local selectedCount = math.min(#cand, DAMAGED_BAR_MAX_COUNT)
  for i = 1, selectedCount do
    local rec = cand[i]
    selectedDamaged[rec.userId] = rec
  end
  for i = 1, #cand do
    cand[i] = nil
  end

  local hitFlashes = self.hitFlashes
  local transient = self._transientScratch
  local derivedScratch = self._derivedScratch
  for i = 1, #snapshots do
    local snap = snapshots[i]
    local uid = snap.userId
    local attrs = snap.attrs
    local inView = true
    if hasLocalPos then
      local dx = lx - snap.x
      local dz = lz - snap.z
      inView = (dx * dx + dz * dz) <= VIEW_DIST_SQ
    end
    if inView then
      seenUserFrame[uid] = fid
      local isFlashActive = false
      local flashRec = hitFlashes[uid]
      if flashRec ~= nil then
        if now >= flashRec.cooldownEnd then
          hitFlashes[uid] = nil
        elseif now < flashRec.flashEnd then
          isFlashActive = true
        end
      end
      transient.isHitFlashActive = isFlashActive
      local derived = derive_player_presentation(
        attrs,
        now,
        transient,
        derivedScratch,
        self._eventGate,
        uid,
        ids_match(uid, localId)
      )
      if derived.flags.dead then
        hitFlashes[uid] = nil
        killCallouts[uid] = nil
        damagedBars[uid] = nil
        if removeDamagedBar then
          removeDamagedBar(uid)
        end
      elseif derived.flags.invulnerable then
        hitFlashes[uid] = nil
      end
      self:_apply_fresnel_mode(uid, derived.fresnelMode)
      self:_render_player_blades(snap, renderNow, derived.bladeMode, now)
      if derived.showHeldItem then
        self:_render_player_held(snap)
      end
      if syncSpeedTrail and derived.speedBoostTrail then
        syncSpeedTrail(uid, snap.x, (snap.y or 0.0) + 0.5, snap.z)
      end
      if syncRedName and derived.showNameplate then
        local displayName = attrs and attrs[ATTR_DISPLAY_NAME]
        if displayName and displayName ~= "" then
          syncRedName(uid, displayName, derived.flags.killStreak, derived.isRedName)
        end
      end
      local dRec = selectedDamaged[uid]
      if syncDamagedBar and dRec ~= nil and derived.flags.alive and not derived.flags.dead then
        local hp = attrs and tonumber(attrs[ATTR_HEALTH]) or nil
        local maxHp = attrs and tonumber(attrs[ATTR_MAX_HEALTH]) or nil
        local opacity = compute_damaged_bar_opacity(dRec.lastHitAt, now)
        if hp == nil or maxHp == nil or maxHp <= 0 then
          if removeDamagedBar then
            removeDamagedBar(uid)
          end
        elseif hp <= 0 or opacity <= 0.0 then
          damagedBars[uid] = nil
          if removeDamagedBar then
            removeDamagedBar(uid)
          end
        else
          local ratio = hp / maxHp
          if ratio < 0 then ratio = 0 elseif ratio > 1 then ratio = 1 end
          syncDamagedBar(uid, ratio, opacity)
        end
      end
      local calloutRec = killCallouts[uid]
      if calloutRec ~= nil then
        if now >= calloutRec.expireAt then
          killCallouts[uid] = nil
        elseif derived.allowKillCallout and syncKillCallout then
          local cfg = VisualAssets.KILL_CALLOUT
          local popDur = (cfg and cfg.popInDuration) or 0.0
          local displayFontSize = calloutRec.fontSize
          if popDur > 0.0 and calloutRec.startTime ~= nil then
            local elapsed = now - calloutRec.startTime
            if elapsed >= 0.0 and elapsed < popDur then
              local t = elapsed / popDur
              local startS = (cfg and cfg.popInStartScale) or 0.72
              local peakS = (cfg and cfg.popInPeakScale) or 1.18
              local scale
              if t < 0.5 then
                scale = startS + (peakS - startS) * (t * 2.0)
              else
                scale = peakS + (1.0 - peakS) * ((t - 0.5) * 2.0)
              end
              displayFontSize = math.max(12, math.floor(calloutRec.fontSize * scale + 0.5))
            end
          end
          syncKillCallout(uid, calloutRec.text, displayFontSize, derived.isRedName)
        end
      end
    elseif killCallouts[uid] ~= nil or hitFlashes[uid] ~= nil then
      local outFlags = self._eventGate.resolve_state_flags(uid, attrs, now, self._flagScratch)
      if outFlags.dead then
        killCallouts[uid] = nil
        hitFlashes[uid] = nil
      end
    end
  end

  if next(killCallouts) ~= nil then
    for uid, rec in pairs(killCallouts) do
      if now >= rec.expireAt then
        killCallouts[uid] = nil
      end
    end
  end

  if next(hitFlashes) ~= nil then
    for uid, rec in pairs(hitFlashes) do
      if seenUserFrame[uid] ~= fid or now >= rec.cooldownEnd then
        hitFlashes[uid] = nil
      end
    end
  end

  if next(damagedBars) ~= nil then
    for uid, _ in pairs(damagedBars) do
      if seenUserFrame[uid] ~= fid then
        damagedBars[uid] = nil
        if removeDamagedBar then
          removeDamagedBar(uid)
        end
      end
    end
  end

  local applyFresnel = visuals.apply_fresnel
  local fresnelModes = self.fresnelModes
  for uid, mode in pairs(fresnelModes) do
    if seenUserFrame[uid] ~= fid then
      if mode ~= "none" and applyFresnel then
        applyFresnel(uid, "none")
      end
      fresnelModes[uid] = nil
      seenUserFrame[uid] = nil
    end
  end
  return snapshots
end

function BladeRenderer:_step_ice_squashes(now)
  local iceSquashes = self.iceSquashes
  if next(iceSquashes) == nil then
    return
  end
  local applyFn = self._visuals.apply_ice_scale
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
  ---@type table<string, any>
  local world = self._world
  ---@type table<string, any>
  local visuals = self._visuals
  local getTime = world.get_server_time
  local now = (getTime and getTime()) or 0.0
  local renderNow = (now < self.hitstopEnd) and self.hitstopFreezeTime or now
  local getLocalPos = world.get_local_position
  local lx, ly, lz
  if getLocalPos then
    lx, ly, lz = getLocalPos()
  end
  if visuals.begin_frame then
    visuals.begin_frame()
  end
  local snapshots = self:_render_players(now, lx, lz, renderNow)
  if self._hitboxDebugEnabled then
    self:_render_hitbox_debug(snapshots, now, lx, lz, renderNow)
  end
  if visuals.end_frame then
    visuals.end_frame()
  end
  self:_step_ice_squashes(now)
  local stepDropHover = visuals.step_loot_drop_hover
  if stepDropHover then
    stepDropHover(now, lx, lz)
  end
  return snapshots, lx, ly, lz
end

return BladeRenderer
