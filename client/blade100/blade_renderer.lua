-- 客户端 60m 视距池化刀阵渲染器（零物理刚体，按同步参数 PivotTo 驱动）
local Config = require("common.blade100.config")
local Geometry = require("common.blade100.geometry")
local Protocol = require("common.blade100.protocol")
local VisualAssets = require("client.blade100.visual_assets")

local BladeRenderer = {}
BladeRenderer.__index = BladeRenderer

local VIEW_DIST_SQ = VisualAssets.CLIENT_VIEW_DISTANCE * VisualAssets.CLIENT_VIEW_DISTANCE
local ATTRS = Config.ATTRS
local ATTR_STATE = ATTRS.STATE
local ATTR_IS_LEADER = ATTRS.IS_LEADER
local ATTR_SHIELD_END = ATTRS.SHIELD_END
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

local function is_heavy_hit(ev)
  local dmg = ev.damage
  if type(dmg) ~= "number" or dmg <= 0.0 then
    return false
  end
  if dmg >= HEAVY_HIT_DAMAGE_THRESHOLD then
    return true
  end
  local maxHp = ev.maxHealth
  if type(maxHp) == "number" and maxHp > 0.0 and (dmg / maxHp) >= HEAVY_HIT_HP_RATIO then
    return true
  end
  return false
end

---计算冰块纯视觉 Squash and Stretch 曲线倍率，返回 mulY, mulXZ, finished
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

local function recycle_unused(active, pool, hideFn)
  for key, unit in pairs(active) do
    hideFn(unit)
    pool[#pool + 1] = unit
    active[key] = nil
  end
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

function BladeRenderer.new(clientHost)
  assert(clientHost, "BladeRenderer.new 需要注入 clientHost")
  local self = setmetatable({}, BladeRenderer)
  self.host = clientHost
  self.pool = {}
  self.active = {}
  self.icePool = {}
  self.activeIce = {}
  self.icePreviewPool = {}
  self.activeIcePreviews = {}
  self.soulOrbPool = {}
  self.activeSoulOrbs = {}
  self.worldDropPool = {}
  self.activeWorldDrops = {}
  self.heldPools = {}
  self.activeHeld = {}
  self.activeHeldKind = {}
  self.fresnelModes = {}
  self.hitFlashes = {}
  self.iceSquashes = {}
  self.hitstopEnd = 0.0
  self.hitstopFreezeTime = 0.0
  self.hitstopCooldownEnd = 0.0

  self._frameId = 0
  self._slotMapPool = {}
  self._seenUserFrame = {}
  self._activeHeldFrame = {}
  self._iceBackMap = {}
  self._icePreviewBackMap = {}
  self._soulOrbBackMap = {}
  self._worldDropBackMap = {}
  self._curRenderNow = 0.0
  self._unitSpecs = setmetatable({}, { __mode = "k" })
  self._heldSpecs = setmetatable({}, { __mode = "k" })
  self._localPosBuf = { x = 0.0, y = 0.0, z = 0.0 }
  self._leaderInfoBuf = { userId = nil, x = 0.0, y = 0.0, z = 0.0, state = nil }
  self._defaultViewParams = {}

  -- 预绑定冰块/掉落物/灵魂球规格构造回调，消除每帧闭包分配
  local iceSquashes = self.iceSquashes
  self._buildIceVisual = function(ice)
    local visual = Protocol.ice_visual_spec(ice.kind, ice.hp, ice.maxHp, ice.rewardKind, ice.rewardId)
    visual.hp = ice.hp
    visual.maxHp = ice.maxHp
    local base = visual.scale
    local mulY, mulXZ = 1.0, 1.0
    local rec = iceSquashes[ice.id]
    if rec ~= nil then
      local curNow = self._curRenderNow
      if rec.endTime == nil or curNow < rec.endTime then
        local mY, mXZ, done = compute_ice_squash_multipliers(curNow - rec.startTime)
        if not done then
          mulY, mulXZ = mY, mXZ
        end
      end
    end
    visual.scaleX = base * mulXZ
    visual.scaleY = base * mulY
    visual.scaleZ = base * mulXZ
    return visual
  end
  self._buildIcePreviewVisual = function(ice)
    local visual = Protocol.ice_visual_spec(ice.kind, ice.hp, ice.maxHp, ice.rewardKind, ice.rewardId)
    return {
      rewardKind = ice.rewardKind,
      rewardId = ice.rewardId,
      label = visual.previewLabel or "",
      color = visual.previewColor or visual.accentColor,
      meshId = visual.previewMeshId,
      skinId = visual.previewSkinId,
      scale = visual.previewScale or 0.6,
      offsetY = 1.85,
    }
  end
  self._buildWorldDropVisual = function(drop)
    return Protocol.loot_drop_visual_spec(drop.rewardKind, drop.rewardId, self._curRenderNow, drop)
  end
  self._buildSoulOrbVisual = function()
    return Protocol.soul_orb_visual_spec()
  end

  -- 预绑定单刀回调，消除每帧闭包分配与字符串键拼接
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

function BladeRenderer:_in_view(lx, lz, px, pz)
  if lx == nil or lz == nil then
    return true
  end
  local dx = lx - px
  local dz = lz - pz
  return dx * dx + dz * dz <= VIEW_DIST_SQ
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
  local hud = self.hud
  if hud then
    if hud.localUserId ~= nil then
      return hud.localUserId
    end
    if hud.host and hud.host.localUserId ~= nil then
      return hud.host.localUserId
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

---处理战斗 FX 瞬态反馈事件（白闪、冰块压扁回弹、本地 Hitstop）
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
  end
end

function BladeRenderer:_sync_fresnel(userId, attrs, now)
  local applyFresnel = self.host.apply_fresnel
  if not applyFresnel then
    return
  end
  local baseMode = "none"
  local isAlive = (attrs ~= nil and attrs[ATTR_STATE] == STATE_ALIVE)
  if isAlive then
    local shieldEnd = attrs[ATTR_SHIELD_END]
    local stunEnd = attrs[ATTR_STUN_END]
    local slowEnd = attrs[ATTR_SLOW_END]
    baseMode = resolve_fresnel_mode(
      attrs[ATTR_IS_LEADER] == true,
      shieldEnd ~= nil and shieldEnd > now,
      stunEnd ~= nil and stunEnd > now,
      slowEnd ~= nil and slowEnd > now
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
          px + dirX * BODY_RADIUS, rootY, pz + dirZ * BODY_RADIUS,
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

    -- 清理本帧未存活的旧槽位（碎刀/降刀数）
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

  -- 清理本帧未存活的旧槽位（碎刀/降刀数/死亡）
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
    end
  end

  -- 回收离场/超视距玩家的全部刀单元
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

  -- 回收不再持有道具或超视距玩家的头顶挂件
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
  for uid in pairs(fresnelModes) do
    if seenUserFrame[uid] ~= fid then
      fresnelModes[uid] = nil
      seenUserFrame[uid] = nil
    end
  end
  return snapshots
end

function BladeRenderer:_resolve_leader_info(snapshots)
  local hudLeader = self.hud and self.hud.get_leader_state and self.hud:get_leader_state() or nil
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
  local needArrow = self.host.update_leader_arrow or (self.hud and self.hud.set_leader_arrow)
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
    viewParams.localUserId = self.host.localUserId or (self.hud and self.hud.host and self.hud.host.localUserId)
  end
  local spec = Protocol.compute_leader_arrow(localPos, leaderInfo, viewParams)
  if self.host.update_leader_arrow then
    self.host.update_leader_arrow(spec)
  end
  if self.hud and self.hud.set_leader_arrow then
    self.hud:set_leader_arrow(spec)
  end
end

function BladeRenderer:_render_pooled_items(lx, lz, inputs, activeMap, pool, createFn, updateFn, hideFn, specBuilder, reusableNextMap)
  local nextMap = reusableNextMap or {}
  for i = 1, #inputs do
    local item = inputs[i]
    if self:_in_view(lx, lz, item.x, item.z) then
      local key = item.id
      local unit = activeMap[key]
      if unit then
        activeMap[key] = nil
      else
        unit = acquire_unit(pool, createFn)
      end
      local spec = specBuilder(item)
      spec.id = item.id
      spec.x = item.x
      spec.y = item.y
      spec.z = item.z
      updateFn(unit, spec)
      nextMap[key] = unit
    end
  end
  recycle_unused(activeMap, pool, hideFn)
  return nextMap
end

function BladeRenderer:_render_ice_blocks(lx, lz, now)
  if not self.host.get_ice_render_inputs then
    return
  end
  local iceInputs = self.host.get_ice_render_inputs() or EMPTY_TABLE
  if #iceInputs == 0 and next(self.activeIce) == nil and next(self.activeIcePreviews) == nil then
    return
  end
  if now == nil then
    local getTime = self.host.get_server_time
    now = getTime and getTime() or 0.0
  end
  self._curRenderNow = now
  local prevActive = self.activeIce
  self.activeIce = self:_render_pooled_items(
    lx, lz, iceInputs, prevActive, self.icePool,
    self.host.create_ice_unit, self.host.update_ice_unit, self.host.hide_ice_unit,
    self._buildIceVisual, self._iceBackMap
  )
  self._iceBackMap = prevActive

  -- 60m 视距内客户端对象池渲染冰箱内置预览/Billboard（不增加服务端 Unit）
  if self.host.create_ice_preview_unit and self.host.update_ice_preview_unit and self.host.hide_ice_preview_unit then
    local prevPreview = self.activeIcePreviews
    self.activeIcePreviews = self:_render_pooled_items(
      lx, lz, iceInputs, prevPreview, self.icePreviewPool,
      self.host.create_ice_preview_unit, self.host.update_ice_preview_unit, self.host.hide_ice_preview_unit,
      self._buildIcePreviewVisual, self._icePreviewBackMap
    )
    self._icePreviewBackMap = prevPreview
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

function BladeRenderer:_render_world_drops(lx, lz, now)
  if not self.host.get_world_drop_render_inputs then
    return
  end
  local dropInputs = self.host.get_world_drop_render_inputs() or EMPTY_TABLE
  if #dropInputs == 0 and next(self.activeWorldDrops) == nil then
    return
  end
  if now == nil then
    local getTime = self.host.get_server_time
    now = getTime and getTime() or 0.0
  end
  self._curRenderNow = now
  local prevActive = self.activeWorldDrops
  local nextMap = self._worldDropBackMap or {}
  local pool = self.worldDropPool
  local createFn = self.host.create_world_drop_unit
  local updateFn = self.host.update_world_drop_unit
  local hideFn = self.host.hide_world_drop_unit
  for i = 1, #dropInputs do
    local drop = dropInputs[i]
    if self:_in_view(lx, lz, drop.x, drop.z) then
      local key = drop.id
      local unit = prevActive[key]
      if unit then
        prevActive[key] = nil
      else
        unit = acquire_unit(pool, createFn, drop.rewardKind, drop.rewardId)
      end
      local spec = self._buildWorldDropVisual(drop)
      spec.id = drop.id
      spec.x = spec.renderX ~= nil and spec.renderX or drop.x
      spec.y = (drop.y or 0.0) + (spec.offsetY or 0.0)
      spec.z = spec.renderZ ~= nil and spec.renderZ or drop.z
      updateFn(unit, spec)
      nextMap[key] = unit
    end
  end
  recycle_unused(prevActive, pool, hideFn)
  self.activeWorldDrops = nextMap
  self._worldDropBackMap = prevActive
end

function BladeRenderer:_render_soul_orbs(lx, lz)
  if not self.host.get_soul_orb_render_inputs then
    return
  end
  local orbInputs = self.host.get_soul_orb_render_inputs() or EMPTY_TABLE
  if #orbInputs == 0 and next(self.activeSoulOrbs) == nil then
    return
  end
  local prevActive = self.activeSoulOrbs
  self.activeSoulOrbs = self:_render_pooled_items(
    lx, lz, orbInputs, prevActive, self.soulOrbPool,
    self.host.create_soul_orb_unit, self.host.update_soul_orb_unit, self.host.hide_soul_orb_unit,
    self._buildSoulOrbVisual, self._soulOrbBackMap
  )
  self._soulOrbBackMap = prevActive
end

function BladeRenderer:on_frame()
  local now = self.host.get_server_time() or 0.0
  local renderNow = (now < self.hitstopEnd) and self.hitstopFreezeTime or now
  local lx, ly, lz = self.host.get_local_position()
  local snapshots = self:_render_players(now, lx, lz, renderNow)
  self:_render_ice_blocks(lx, lz, now)
  self:_step_ice_squashes(now)
  self:_render_world_drops(lx, lz, now)
  self:_render_soul_orbs(lx, lz)
  self:_update_leader_arrow(lx, ly, lz, snapshots)
end

return BladeRenderer
