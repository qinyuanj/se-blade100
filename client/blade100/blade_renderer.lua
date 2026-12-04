-- 客户端 60m 视距池化刀阵渲染器（零物理刚体，按同步参数 PivotTo 驱动）
local Config = require("common.blade100.config")
local Geometry = require("common.blade100.geometry")
local Protocol = require("common.blade100.protocol")

local BladeRenderer = {}
BladeRenderer.__index = BladeRenderer

local VIEW_DIST_SQ = Config.CLIENT_VIEW_DISTANCE * Config.CLIENT_VIEW_DISTANCE

function BladeRenderer.new(clientHost)
  assert(clientHost, "BladeRenderer.new 需要注入 clientHost")
  local self = setmetatable({}, BladeRenderer)
  self.host = clientHost
  self.pool = {}
  self.active = {}
  self.fresnelModes = {}
  return self
end

function BladeRenderer:_acquire_unit()
  local n = #self.pool
  if n > 0 then
    local unit = self.pool[n]
    self.pool[n] = nil
    return unit
  end
  return self.host.create_blade_unit()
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

function BladeRenderer:on_frame()
  local now = self.host.get_server_time()
  local lx, _, lz = self.host.get_local_position()
  local snapshots = self.host.get_player_render_inputs() or {}

  local nextActive = {}
  local seenUsers = {}

  for _, snap in ipairs(snapshots) do
    local uid = snap.userId
    seenUsers[uid] = true
    local inView = self:_in_view(lx, lz, snap.x, snap.z)

    if inView then
      self:_sync_fresnel(uid, snap.attrs, now)
      local blades = Protocol.build_render_blades(snap.attrs, now, snap.x, snap.y, snap.z)
      for _, spec in ipairs(blades) do
        local key = uid .. "#" .. tostring(spec.slot)
        local unit = self.active[key]
        if unit then
          self.active[key] = nil
        else
          unit = self:_acquire_unit()
        end
        self.host.update_blade_unit(unit, spec)
        nextActive[key] = unit
      end
    end
  end

  -- 回收本帧不再显示或超距的单元到池中
  for key, unit in pairs(self.active) do
    self.host.hide_blade_unit(unit)
    self.pool[#self.pool + 1] = unit
    self.active[key] = nil
  end
  self.active = nextActive

  -- 清理已离场玩家的菲涅尔缓存
  for uid, _ in pairs(self.fresnelModes) do
    if not seenUsers[uid] then
      self.fresnelModes[uid] = nil
    end
  end
end

return BladeRenderer
