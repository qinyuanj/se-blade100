-- 客户端 60m 视距池化刀阵渲染器（零物理刚体，按同步参数 PivotTo 驱动）
local Config = require("common.blade100.config")
local Geometry = require("common.blade100.geometry")
local Protocol = require("common.blade100.protocol")

local BladeRenderer = {}
BladeRenderer.__index = BladeRenderer

local VIEW_DIST_SQ = Config.CLIENT_VIEW_DISTANCE * Config.CLIENT_VIEW_DISTANCE

local function acquire_unit(pool, createFn)
  local n = #pool
  if n > 0 then
    local unit = pool[n]
    pool[n] = nil
    return unit
  end
  return createFn()
end

local function acquire_active_unit(activeMap, key, pool, createFn)
  local unit = activeMap[key]
  if unit then
    activeMap[key] = nil
    return unit
  end
  return acquire_unit(pool, createFn)
end

local function recycle_unused(active, pool, hideFn)
  for key, unit in pairs(active) do
    hideFn(unit)
    pool[#pool + 1] = unit
    active[key] = nil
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
  self.heldPool = {}
  self.activeHeld = {}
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
    if Protocol.is_shield_active(attrs, now) then
      mode = "shield"
    elseif attrs[Config.ATTRS.IS_LEADER] then
      mode = "leader"
    elseif Protocol.is_stun_active(attrs, now) then
      mode = "stun"
    elseif Protocol.is_slow_active(attrs, now) then
      mode = "slow"
    end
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

function BladeRenderer:_render_player_held(snap, nextHeld)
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
  local heldUnit = acquire_active_unit(self.activeHeld, uid, self.heldPool, self.host.create_held_unit)
  heldSpec.userId = uid
  self.host.update_held_unit(heldUnit, heldSpec)
  nextHeld[uid] = heldUnit
end

function BladeRenderer:_render_players(now, lx, lz)
  local snapshots = self.host.get_player_render_inputs() or {}
  local nextActive = {}
  local nextHeld = {}
  local seenUsers = {}
  local hasHeldHooks = self.host.create_held_unit and self.host.update_held_unit and self.host.hide_held_unit

  for _, snap in ipairs(snapshots) do
    local uid = snap.userId
    seenUsers[uid] = true
    if self:_in_view(lx, lz, snap.x, snap.z) then
      self:_sync_fresnel(uid, snap.attrs, now)
      self:_render_player_blades(snap, now, nextActive)
      if hasHeldHooks then
        self:_render_player_held(snap, nextHeld)
      end
    end
  end

  recycle_unused(self.active, self.pool, self.host.hide_blade_unit)
  self.active = nextActive
  if hasHeldHooks then
    recycle_unused(self.activeHeld, self.heldPool, self.host.hide_held_unit)
    self.activeHeld = nextHeld
  end

  for uid, _ in pairs(self.fresnelModes) do
    if not seenUsers[uid] then
      self.fresnelModes[uid] = nil
    end
  end
end

function BladeRenderer:_render_ice_blocks(lx, lz)
  if not self.host.get_ice_render_inputs then
    return
  end
  local iceInputs = self.host.get_ice_render_inputs() or {}
  local nextIce = {}

  for _, ice in ipairs(iceInputs) do
    if self:_in_view(lx, lz, ice.x, ice.z) then
      local key = ice.id
      local unit = acquire_active_unit(self.activeIce, key, self.icePool, self.host.create_ice_unit)
      local visual = Protocol.ice_visual_spec(ice.kind, ice.hp, ice.maxHp)
      visual.id = ice.id
      visual.x = ice.x
      visual.y = ice.y
      visual.z = ice.z
      visual.hp = ice.hp
      visual.maxHp = ice.maxHp
      self.host.update_ice_unit(unit, visual)
      nextIce[key] = unit
    end
  end

  recycle_unused(self.activeIce, self.icePool, self.host.hide_ice_unit)
  self.activeIce = nextIce
end

function BladeRenderer:on_frame()
  local now = self.host.get_server_time()
  local lx, _, lz = self.host.get_local_position()
  self:_render_players(now, lx, lz)
  self:_render_ice_blocks(lx, lz)
end

return BladeRenderer
