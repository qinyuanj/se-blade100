-- 客户端 60m 视距池化刀阵渲染器（零物理刚体，按同步参数 PivotTo 驱动）
local Config = require("common.blade100.config")
local Geometry = require("common.blade100.geometry")
local Protocol = require("common.blade100.protocol")

local BladeRenderer = {}
BladeRenderer.__index = BladeRenderer

local VIEW_DIST_SQ = Config.CLIENT_VIEW_DISTANCE * Config.CLIENT_VIEW_DISTANCE

local function acquire_unit(pool, createFn, ...)
  local n = #pool
  if n > 0 then
    local unit = pool[n]
    pool[n] = nil
    return unit
  end
  return createFn(...)
end

local function acquire_active_unit(activeMap, key, pool, createFn, ...)
  local unit = activeMap[key]
  if unit then
    activeMap[key] = nil
    return unit
  end
  return acquire_unit(pool, createFn, ...)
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

local function recycle_unused_by_kind(active, activeKinds, pools, hideFn)
  for key, unit in pairs(active) do
    hideFn(unit)
    local kind = activeKinds[key] or "_default"
    local pool = get_kind_pool(pools, kind)
    pool[#pool + 1] = unit
    active[key] = nil
    activeKinds[key] = nil
  end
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
  return self
end

function BladeRenderer:_in_view(lx, lz, px, pz)
  if lx == nil or lz == nil then
    return true
  end
  return Geometry.xz_distance_sq(lx, lz, px, pz) <= VIEW_DIST_SQ
end

function BladeRenderer:_sync_fresnel(userId, attrs, now)
  if not self.host.apply_fresnel then
    return
  end
  local mode = "none"
  if attrs and attrs[Config.ATTRS.STATE] == Config.PLAYER_STATE.ALIVE then
    mode = Protocol.resolve_fresnel_mode(
      attrs[Config.ATTRS.IS_LEADER] == true,
      Protocol.is_shield_active(attrs, now),
      Protocol.is_stun_active(attrs, now),
      Protocol.is_slow_active(attrs, now)
    )
  end
  if self.fresnelModes[userId] ~= mode then
    self.fresnelModes[userId] = mode
    self.host.apply_fresnel(userId, mode)
  end
end

function BladeRenderer:_render_player_blades(snap, now, nextActive)
  local uid = snap.userId
  local blades = Protocol.build_render_blades(snap.attrs, now, snap.x, snap.y, snap.z)
  for _, spec in ipairs(blades) do
    local key = uid .. "#" .. tostring(spec.slot)
    local unit = acquire_active_unit(self.active, key, self.pool, self.host.create_blade_unit)
    self.host.update_blade_unit(unit, spec)
    nextActive[key] = unit
  end
end

function BladeRenderer:_render_player_held(snap, nextHeld, nextHeldKind)
  local attrs = snap.attrs
  if not attrs or attrs[Config.ATTRS.STATE] ~= Config.PLAYER_STATE.ALIVE then
    return
  end
  local heldSpec = Protocol.held_item_visual_spec(
    attrs[Config.ATTRS.HELD_ITEM], snap.x, snap.y, snap.z
  )
  if not heldSpec then
    return
  end
  local uid = snap.userId
  local itemId = heldSpec.itemId
  local heldUnit = nil
  if self.activeHeld[uid] and self.activeHeldKind[uid] == itemId then
    heldUnit = self.activeHeld[uid]
    self.activeHeld[uid] = nil
    self.activeHeldKind[uid] = nil
  else
    local kindPool = get_kind_pool(self.heldPools, itemId)
    heldUnit = acquire_unit(kindPool, self.host.create_held_unit, itemId)
  end
  heldSpec.userId = uid
  self.host.update_held_unit(heldUnit, heldSpec)
  nextHeld[uid] = heldUnit
  nextHeldKind[uid] = itemId
end

function BladeRenderer:_render_players(now, lx, lz)
  local snapshots = self.host.get_player_render_inputs() or {}
  local nextActive = {}
  local nextHeld = {}
  local nextHeldKind = {}
  local seenUsers = {}
  local hasHeldHooks = self.host.create_held_unit and self.host.update_held_unit and self.host.hide_held_unit

  for _, snap in ipairs(snapshots) do
    local uid = snap.userId
    seenUsers[uid] = true
    if self:_in_view(lx, lz, snap.x, snap.z) then
      self:_sync_fresnel(uid, snap.attrs, now)
      self:_render_player_blades(snap, now, nextActive)
      if hasHeldHooks then
        self:_render_player_held(snap, nextHeld, nextHeldKind)
      end
    end
  end

  recycle_unused(self.active, self.pool, self.host.hide_blade_unit)
  self.active = nextActive
  if hasHeldHooks then
    recycle_unused_by_kind(self.activeHeld, self.activeHeldKind, self.heldPools, self.host.hide_held_unit)
    self.activeHeld = nextHeld
    self.activeHeldKind = nextHeldKind
  end

  for uid, _ in pairs(self.fresnelModes) do
    if not seenUsers[uid] then
      self.fresnelModes[uid] = nil
    end
  end
  return snapshots
end

function BladeRenderer:_resolve_leader_info(snapshots)
  local hudLeader = self.hud and self.hud.get_leader_state and self.hud:get_leader_state() or nil
  for _, snap in ipairs(snapshots) do
    local attrs = snap.attrs
    if attrs and attrs[Config.ATTRS.IS_LEADER] then
      return {
        userId = snap.userId,
        x = snap.x,
        y = snap.y,
        z = snap.z,
        state = attrs[Config.ATTRS.STATE],
      }
    end
  end
  return hudLeader
end

function BladeRenderer:_update_leader_arrow(lx, ly, lz, snapshots)
  local needArrow = self.host.update_leader_arrow or (self.hud and self.hud.set_leader_arrow)
  if not needArrow then
    return
  end
  local localPos = (lx ~= nil) and { x = lx, y = ly or 0.0, z = lz } or nil
  local leaderInfo = self:_resolve_leader_info(snapshots)
  local viewParams = nil
  if localPos and leaderInfo and self.host.get_leader_view_params then
    viewParams = self.host.get_leader_view_params(leaderInfo)
  end
  viewParams = viewParams or {}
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
  for _, item in ipairs(inputs) do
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
  local iceInputs = self.host.get_ice_render_inputs() or {}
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
  local orbInputs = self.host.get_soul_orb_render_inputs() or {}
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
