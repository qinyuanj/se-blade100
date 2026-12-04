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
    end
  end
  if self.fresnelModes[userId] ~= mode then
    self.fresnelModes[userId] = mode
    self.host.apply_fresnel(userId, mode)
  end
end

function BladeRenderer:_render_players(now, lx, lz)
  local snapshots = self.host.get_player_render_inputs() or {}
  local nextActive = {}
  local seenUsers = {}

  for _, snap in ipairs(snapshots) do
    local uid = snap.userId
    seenUsers[uid] = true
    if self:_in_view(lx, lz, snap.x, snap.z) then
      self:_sync_fresnel(uid, snap.attrs, now)
      local blades = Protocol.build_render_blades(snap.attrs, now, snap.x, snap.y, snap.z)
      for _, spec in ipairs(blades) do
        local key = uid .. "#" .. tostring(spec.slot)
        local unit = self.active[key]
        if unit then
          self.active[key] = nil
        else
          unit = acquire_unit(self.pool, self.host.create_blade_unit)
        end
        self.host.update_blade_unit(unit, spec)
        nextActive[key] = unit
      end
    end
  end

  recycle_unused(self.active, self.pool, self.host.hide_blade_unit)
  self.active = nextActive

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
      local unit = self.activeIce[key]
      if unit then
        self.activeIce[key] = nil
      else
        unit = acquire_unit(self.icePool, self.host.create_ice_unit)
      end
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
