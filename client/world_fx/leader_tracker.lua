local Config = require("common.kernel.api").Config
local Protocol = require("common.protocol.api").Protocol
local UiLayout = require("client.ui_kit.api").UiLayout

local LeaderTracker = {}
LeaderTracker.__index = LeaderTracker

local ATTRS = Config.ATTRS
local ATTR_STATE = ATTRS.STATE
local ATTR_IS_LEADER = ATTRS.IS_LEADER
local EMPTY_TABLE = {}

local ARROW_PAD_BASE = 46.0
local DIST_OFFSET_Y_BASE = 28.0
local DIST_HALF_H_BASE = 11.0
local DEFAULT_VIEWPORT_W = 1280
local DEFAULT_VIEWPORT_H = 720

local abs = math.abs
local floor = math.floor
local max = math.max
local min = math.min

local function is_finite_number(v)
  return type(v) == "number" and v == v and v > -math.huge and v < math.huge
end

local function is_finite_pos(v)
  return is_finite_number(v) and v > 0
end

local function to_finite(v, fallback)
  if is_finite_number(v) then
    return v
  end
  return fallback
end

local function to_round_int(v)
  if not is_finite_number(v) then
    return 0
  end
  return floor(v + 0.5)
end

function LeaderTracker.new(worldFx)
  assert(
    type(worldFx) == "table" and type(worldFx.world) == "table",
    "LeaderTracker.new 需要注入包含 world 端口的 WorldFx 适配器"
  )
  local self = setmetatable({}, LeaderTracker)
  self._world = worldFx.world
  self._localPosBuf = { x = 0.0, y = 0.0, z = 0.0 }
  self._leaderInfoBuf = { userId = nil, x = 0.0, y = 0.0, z = 0.0, state = nil }
  self._defaultViewParams = {}
  self._cachedLayout = nil
  return self
end

function LeaderTracker:_get_local_user_id()
  local getUid = self._world.get_local_user_id
  if getUid then
    return getUid()
  end
  return nil
end

function LeaderTracker:_resolve_leader_info(snapshots, fallbackLeader)
  if type(snapshots) == "table" then
    for i = 1, #snapshots do
      local snap = snapshots[i]
      local attrs = snap and snap.attrs or nil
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
  end
  return fallbackLeader
end

function LeaderTracker:_resolve_layout(specW, specH, hintLayout)
  if is_finite_pos(specW) and is_finite_pos(specH) then
    if type(hintLayout) == "table"
      and is_finite_pos(hintLayout.sw)
      and is_finite_pos(hintLayout.sh)
      and abs(specW - hintLayout.sw) < 1
      and abs(specH - hintLayout.sh) < 1
    then
      return hintLayout
    end
    local cached = self._cachedLayout
    if not cached or abs(specW - cached.sw) >= 1 or abs(specH - cached.sh) >= 1 then
      cached = UiLayout.Compute(specW, specH)
      self._cachedLayout = cached
    end
    return cached
  end

  if type(hintLayout) == "table" and is_finite_pos(hintLayout.sw) and is_finite_pos(hintLayout.sh) then
    return hintLayout
  end

  local cached = self._cachedLayout
  if not cached or abs(DEFAULT_VIEWPORT_W - cached.sw) >= 1 or abs(DEFAULT_VIEWPORT_H - cached.sh) >= 1 then
    cached = UiLayout.Compute(DEFAULT_VIEWPORT_W, DEFAULT_VIEWPORT_H)
    self._cachedLayout = cached
  end
  return cached
end

---单步完成榜首实时坐标与存活态解析、3D 到 UI 投影与多画幅凹角安全区裁剪，直接产出最终箭头规格
---@param fallbackLeader table|nil 来自本局状态的回退榜首信息
---@param snapshots table|nil 可选：当帧已采集的世界渲染输入快照（传 nil 时自动查询 world.get_player_render_inputs）
---@param layout table|nil 可选：当前 UiLayout.Compute 结果（与视口一致时直接复用）
---@param lx number|nil 可选：本地玩家 X（与 lz 均未传时自动查询 world.get_local_position）
---@param ly number|nil 可选：本地玩家 Y
---@param lz number|nil 可选：本地玩家 Z
---@return table spec 最终箭头规格
function LeaderTracker:compute(fallbackLeader, snapshots, layout, lx, ly, lz)
  local world = self._world
  if lx == nil and lz == nil then
    local getLocalPos = world.get_local_position
    if getLocalPos then
      lx, ly, lz = getLocalPos()
    end
  end

  local localPos = nil
  if lx ~= nil and lz ~= nil then
    localPos = self._localPosBuf
    localPos.x = lx
    localPos.y = ly or 0.0
    localPos.z = lz
  end

  if snapshots == nil then
    local getInputs = world.get_player_render_inputs
    snapshots = (getInputs and getInputs(lx, lz)) or EMPTY_TABLE
  end

  local leaderInfo = self:_resolve_leader_info(snapshots, fallbackLeader)

  local viewParams = nil
  local getLeaderViewParams = world.get_leader_view_params
  if localPos and leaderInfo and getLeaderViewParams then
    viewParams = getLeaderViewParams(leaderInfo)
  end
  if not viewParams then
    viewParams = self._defaultViewParams
    viewParams.localUserId = nil
    viewParams.viewportWidth = nil
    viewParams.viewportHeight = nil
    viewParams.screenPoint = nil
    if type(layout) == "table" and is_finite_pos(layout.sw) and is_finite_pos(layout.sh) then
      viewParams.viewportWidth = layout.sw
      viewParams.viewportHeight = layout.sh
    end
  end
  if not viewParams.localUserId then
    viewParams.localUserId = self:_get_local_user_id()
  end

  local spec = Protocol.compute_leader_arrow(localPos, leaderInfo, viewParams)
  if spec.visible ~= true then
    spec.alpha = 0.0
    spec.clamped = true
    spec.clampedX = 0.0
    spec.clampedY = 0.0
    spec.distY = 0.0
    spec.distMeters = to_round_int(max(0.0, to_finite(spec.distance, 0.0)))
    return spec
  end

  local activeLayout = self:_resolve_layout(spec.viewportWidth, spec.viewportHeight, layout)
  local scale = activeLayout.scale or 1.0

  local rawEdgeX = spec.edgeX
  local rawEdgeY = spec.edgeY
  if not is_finite_number(rawEdgeX) or not is_finite_number(rawEdgeY) then
    local nx = to_finite(spec.normX, 0.0)
    local ny = to_finite(spec.normY, 0.0)
    rawEdgeX = activeLayout.sw * 0.5 + nx * max(1.0, activeLayout.sw * 0.5 - 48.0 * scale)
    rawEdgeY = activeLayout.sh * 0.5 + ny * max(1.0, activeLayout.sh * 0.5 - 48.0 * scale)
  end

  local pad = ARROW_PAD_BASE * scale
  local cx, cy = UiLayout.ClampLeaderArrow(rawEdgeX, rawEdgeY, activeLayout, pad)
  local alpha = spec.alpha ~= nil and max(0.0, min(1.0, to_finite(spec.alpha, 1.0))) or 1.0
  local distMeters = to_round_int(max(0.0, to_finite(spec.distance, 0.0)))
  local minDistY = (activeLayout.safeBottom or 0.0) + DIST_HALF_H_BASE * scale
  local distY = max(minDistY, cy - DIST_OFFSET_Y_BASE * scale)

  spec.alpha = alpha
  spec.rawEdgeX = rawEdgeX
  spec.rawEdgeY = rawEdgeY
  spec.edgeX = cx
  spec.edgeY = cy
  spec.clampedX = cx
  spec.clampedY = cy
  spec.distY = distY
  spec.distMeters = distMeters
  spec.scale = scale
  spec.clamped = true
  return spec
end

return LeaderTracker
