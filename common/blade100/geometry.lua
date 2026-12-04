-- 刀阵相位锚点、槽位掩码与 XZ 平面几何工具（R-010 ~ R-012, R-040）
local Config = require("common.blade100.config")

local Geometry = {}

local TWO_PI = math.pi * 2.0
local POW2 = { [0] = 1, 2, 4, 8, 16, 32, 64, 128, 256 }

---将角度规范化到 [0, 2*pi)
function Geometry.normalize_angle(theta)
  return theta % TWO_PI
end

---计算两角度之间的最小圆周差（弧度）
function Geometry.angle_diff(a, b)
  local diff = (a - b) % TWO_PI
  if diff > math.pi then
    diff = diff - TWO_PI
  end
  return math.abs(diff)
end

---创建相位锚点
function Geometry.create_anchor(anchorTime, anchorTheta, omegaRad)
  return {
    anchorTime = anchorTime or 0.0,
    anchorTheta = Geometry.normalize_angle(anchorTheta or 0.0),
    omegaRad = omegaRad or 0.0,
  }
end

---根据锚点计算时刻 t 的实时基准角（R-010）
function Geometry.base_angle(anchor, t)
  local dt = t - anchor.anchorTime
  return Geometry.normalize_angle(anchor.anchorTheta + anchor.omegaRad * dt)
end

---变更转速时保持当前角度零跳变（R-010）
function Geometry.set_omega_keep_phase(anchor, now, newOmegaRad)
  local currentTheta = Geometry.base_angle(anchor, now)
  anchor.anchorTime = now
  anchor.anchorTheta = currentTheta
  anchor.omegaRad = newOmegaRad
  return anchor
end

---计算第 slotIdx（0..count-1）把刀在基准角 baseTheta 下的实时角度（R-011）
function Geometry.slot_angle(baseTheta, slotIdx, bladeCount)
  return Geometry.normalize_angle(baseTheta + TWO_PI * slotIdx / bladeCount)
end

---生成全部刀存活的 8 位位掩码
function Geometry.full_mask(bladeCount)
  return (POW2[bladeCount] or (2 ^ bladeCount)) - 1
end

---判断掩码中指定槽位（0-based）是否存活
function Geometry.is_slot_alive(mask, slotIdx)
  local bitVal = POW2[slotIdx] or (2 ^ slotIdx)
  return math.floor((mask or 0) / bitVal) % 2 == 1
end

---从刀耐久数组计算存活位掩码
function Geometry.mask_from_durabilities(durabilities, bladeCount)
  local mask = 0
  for i = 0, bladeCount - 1 do
    local dur = durabilities[i + 1]
    if dur and dur > 0 then
      mask = mask + (POW2[i] or (2 ^ i))
    end
  end
  return mask
end

---计算单把刀在 XZ 平面上的几何线段（R-012）
function Geometry.blade_segment(px, py, pz, theta, bodyRadius, bladeLength)
  local rIn = bodyRadius or Config.BODY_RADIUS
  local len = bladeLength or Config.BASE_BLADE_LENGTH
  local rOut = rIn + len
  local rMid = rIn + len * 0.5
  local dirX = math.cos(theta)
  local dirZ = math.sin(theta)
  local y = py or 0.0

  return {
    inX = px + dirX * rIn,
    inY = y,
    inZ = pz + dirZ * rIn,
    outX = px + dirX * rOut,
    outY = y,
    outZ = pz + dirZ * rOut,
    midX = px + dirX * rMid,
    midY = y + Config.BLADE_HEIGHT_OFFSET,
    midZ = pz + dirZ * rMid,
    dirX = dirX,
    dirZ = dirZ,
    theta = theta,
    length = len,
  }
end

---计算两点在 XZ 平面上的平方距离
function Geometry.xz_distance_sq(ax, az, bx, bz)
  local dx = ax - bx
  local dz = az - bz
  return dx * dx + dz * dz
end

---计算两点在 XZ 平面上的距离
function Geometry.xz_distance(ax, az, bx, bz)
  return math.sqrt(Geometry.xz_distance_sq(ax, az, bx, bz))
end

---判断水平高度差是否满足碰撞允许范围（|yA - yB| <= 2.5m）
function Geometry.height_diff_ok(yA, yB)
  return math.abs((yA or 0) - (yB or 0)) <= Config.MAX_HEIGHT_DIFF
end

---判断坐标是否在竞技场安全区 [-185, 185]^2 内（R-040）
function Geometry.is_in_safe_zone(x, z)
  local limit = Config.SAFE_HALF_EXTENT
  return x >= -limit and x <= limit and z >= -limit and z <= limit
end

---将坐标钳制到竞技场有效范围 [-200, 200]^2 内
function Geometry.clamp_to_arena(x, z)
  local limit = Config.ARENA_HALF_EXTENT
  local cx = math.max(-limit, math.min(limit, x))
  local cz = math.max(-limit, math.min(limit, z))
  return cx, cz
end

return Geometry
