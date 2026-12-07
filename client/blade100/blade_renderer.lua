-- 客户端 60m 视距池化刀阵渲染器（零物理刚体，按同步参数 PivotTo 驱动）
local Config = require("common.blade100.config")
local Geometry = require("common.blade100.geometry")
local Protocol = require("common.blade100.protocol")

local BladeRenderer = {}
BladeRenderer.__index = BladeRenderer

local VIEW_DIST_SQ = Config.CLIENT_VIEW_DISTANCE * Config.CLIENT_VIEW_DISTANCE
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
local HELD_ITEM_VISUALS = Config.HELD_ITEM_VISUALS
local HELD_ITEM_OFFSET_Y = Config.HELD_ITEM_OFFSET_Y
local TWO_PI = math.pi * 2.0
local cos = math.cos
local sin = math.sin
local EMPTY_TABLE = {}

local STEP_COS = Protocol.STEP_COS
local STEP_SIN = Protocol.STEP_SIN
local BLADE_VISUAL_BY_LEVEL = Protocol.BLADE_VISUAL_BY_LEVEL
local blade_visual_readonly = Protocol.blade_visual_readonly
local for_each_render_blade = Protocol.for_each_render_blade
local held_item_visual_spec_into = Protocol.held_item_visual_spec_into
local resolve_fresnel_mode = Protocol.resolve_fresnel_mode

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
  self.soulOrbPool = {}
  self.activeSoulOrbs = {}
  self.heldPools = {}
  self.activeHeld = {}
  self.activeHeldKind = {}
  self.fresnelModes = {}

  self._frameId = 0
  self._slotMapPool = {}
  self._seenUserFrame = {}
  self._activeHeldFrame = {}
  self._unitSpecs = setmetatable({}, { __mode = "k" })
  self._heldSpecs = setmetatable({}, { __mode = "k" })
  self._localPosBuf = { x = 0.0, y = 0.0, z = 0.0 }
  self._leaderInfoBuf = { userId = nil, x = 0.0, y = 0.0, z = 0.0, state = nil }
  self._defaultViewParams = {}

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

function BladeRenderer:_sync_fresnel(userId, attrs, now)
  local applyFresnel = self.host.apply_fresnel
  if not applyFresnel then
    return
  end
  local mode = "none"
  if attrs and attrs[ATTR_STATE] == STATE_ALIVE then
    local shieldEnd = attrs[ATTR_SHIELD_END]
    local stunEnd = attrs[ATTR_STUN_END]
    local slowEnd = attrs[ATTR_SLOW_END]
    mode = resolve_fresnel_mode(
      attrs[ATTR_IS_LEADER] == true,
      shieldEnd ~= nil and shieldEnd > now,
      stunEnd ~= nil and stunEnd > now,
      slowEnd ~= nil and slowEnd > now
    )
  end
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

function BladeRenderer:_render_players(now, lx, lz)
  local fid = self._frameId + 1
  self._frameId = fid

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
      self:_render_player_blades(snap, now, fid)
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

function BladeRenderer:_render_pooled_items(lx, lz, inputs, activeMap, pool, createFn, updateFn, hideFn, specBuilder)
  local nextMap = {}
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

function BladeRenderer:_render_ice_blocks(lx, lz)
  if not self.host.get_ice_render_inputs then
    return
  end
  local iceInputs = self.host.get_ice_render_inputs() or EMPTY_TABLE
  self.activeIce = self:_render_pooled_items(
    lx, lz, iceInputs, self.activeIce, self.icePool,
    self.host.create_ice_unit, self.host.update_ice_unit, self.host.hide_ice_unit,
    function(ice)
      local visual = Protocol.ice_visual_spec(ice.kind, ice.hp, ice.maxHp)
      visual.hp = ice.hp
      visual.maxHp = ice.maxHp
      return visual
    end
  )
end

function BladeRenderer:_render_soul_orbs(lx, lz)
  if not self.host.get_soul_orb_render_inputs then
    return
  end
  local orbInputs = self.host.get_soul_orb_render_inputs() or EMPTY_TABLE
  self.activeSoulOrbs = self:_render_pooled_items(
    lx, lz, orbInputs, self.activeSoulOrbs, self.soulOrbPool,
    self.host.create_soul_orb_unit, self.host.update_soul_orb_unit, self.host.hide_soul_orb_unit,
    function()
      return Protocol.soul_orb_visual_spec()
    end
  )
end

function BladeRenderer:on_frame()
  local now = self.host.get_server_time()
  local lx, ly, lz = self.host.get_local_position()
  local snapshots = self:_render_players(now, lx, lz)
  self:_render_ice_blocks(lx, lz)
  self:_render_soul_orbs(lx, lz)
  self:_update_leader_arrow(lx, ly, lz, snapshots)
end

return BladeRenderer
