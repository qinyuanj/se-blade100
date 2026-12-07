-- 刀阵相位锚点、槽位掩码与 XZ 平面几何工具（R-010 ~ R-012, R-040）
local Config = require("common.blade100.config")

local Geometry = {}

local TWO_PI = math.pi * 2.0
local PI = math.pi
local POW2 = { [0] = 1, 2, 4, 8, 16, 32, 64, 128, 256, 512, 1024 }
local atan2 = math.atan2 or math.atan
local abs = math.abs
local sqrt = math.sqrt
local min = math.min
local max = math.max
local asin = math.asin
local acos = math.acos
local floor = math.floor
local cos = math.cos
local sin = math.sin
local GEO_EPS = 1e-9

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

---生成全部刀存活的位掩码（支持最多 10 把刀）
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

---将坐标钳制到竞技场安全区 [-185, 185]^2 内
function Geometry.clamp_to_safe_zone(x, z)
  local limit = Config.SAFE_HALF_EXTENT
  local cx = math.max(-limit, math.min(limit, x))
  local cz = math.max(-limit, math.min(limit, z))
  return cx, cz
end

local function compute_hit_half_cone(distSq, dist, rIn, rOut, radius)
  local diffSq = distSq - radius * radius
  if dist > radius and diffSq >= rIn * rIn and diffSq <= rOut * rOut then
    return asin(min(1.0, radius / dist))
  end

  local tOpt = rIn
  if dist > radius and diffSq > rOut * rOut then
    tOpt = rOut
  end
  local cosMax = (tOpt * tOpt + distSq - radius * radius) / (2.0 * tOpt * dist)
  if cosMax > 1.0 + GEO_EPS then
    return nil
  end
  if cosMax <= -1.0 then
    return PI
  end
  return acos(max(-1.0, min(1.0, cosMax)))
end

---判定单个玩家全部存活刀段从 thetaPrev 扫掠 dTheta 与平面圆 (cx, cz, radius) 的最早命中比例 uHit ∈ [0, 1]（同目标仅计算 1 次极坐标与半锥角）
function Geometry.swept_blades_circle_earliest_hit(px, pz, rIn, rOut, thetaPrev, dTheta, blades, count, cx, cz, radius)
  if not count or count <= 0 then
    return nil
  end
  local rx = cx - px
  local rz = cz - pz
  local distSq = rx * rx + rz * rz
  local maxReach = rOut + radius + GEO_EPS
  if distSq > maxReach * maxReach then
    return nil
  end

  if distSq <= 1e-18 then
    if rIn <= radius + GEO_EPS then
      for i = 1, count do
        local dur = blades[i]
        if dur and dur > 0 then
          return 0.0
        end
      end
    end
    return nil
  end

  local dist = sqrt(distSq)
  if dist + radius + GEO_EPS < rIn then
    return nil
  end

  local alphaMax = compute_hit_half_cone(distSq, dist, rIn, rOut, radius)
  if not alphaMax then
    return nil
  end

  local phi = atan2(rz, rx)
  local alphaTol = alphaMax + 1e-12
  local stepAng = TWO_PI / count
  local hasStep = dTheta ~= nil and dTheta ~= 0
  local bestU = nil

  if not hasStep then
    for slot = 0, count - 1 do
      local dur = blades[slot + 1]
      if dur and dur > 0 then
        local theta0 = (thetaPrev + stepAng * slot) % TWO_PI
        local diff = (theta0 - phi) % TWO_PI
        if diff > PI then
          diff = diff - TWO_PI
        end
        if abs(diff) <= alphaTol then
          return 0.0
        end
      end
    end
    return nil
  end

  if dTheta > 0 then
    local targetEdge = phi - alphaMax
    local dThetaTol = dTheta + 1e-12
    local invDTheta = 1.0 / dTheta
    for slot = 0, count - 1 do
      local dur = blades[slot + 1]
      if dur and dur > 0 then
        local theta0 = (thetaPrev + stepAng * slot) % TWO_PI
        local diff = (theta0 - phi) % TWO_PI
        if diff > PI then
          diff = diff - TWO_PI
        end
        if abs(diff) <= alphaTol then
          return 0.0
        end
        local forwardDist = (targetEdge - theta0) % TWO_PI
        if forwardDist <= dThetaTol then
          local uHit = forwardDist * invDTheta
          if uHit < 0.0 then
            uHit = 0.0
          elseif uHit > 1.0 then
            uHit = 1.0
          end
          if bestU == nil or uHit < bestU then
            bestU = uHit
          end
        end
      end
    end
    return bestU
  end

  local absStep = -dTheta
  local targetEdge = phi + alphaMax
  local absStepTol = absStep + 1e-12
  local invAbsStep = 1.0 / absStep
  for slot = 0, count - 1 do
    local dur = blades[slot + 1]
    if dur and dur > 0 then
      local theta0 = (thetaPrev + stepAng * slot) % TWO_PI
      local diff = (theta0 - phi) % TWO_PI
      if diff > PI then
        diff = diff - TWO_PI
      end
      if abs(diff) <= alphaTol then
        return 0.0
      end
      local backwardDist = (theta0 - targetEdge) % TWO_PI
      if backwardDist <= absStepTol then
        local uHit = backwardDist * invAbsStep
        if uHit < 0.0 then
          uHit = 0.0
        elseif uHit > 1.0 then
          uHit = 1.0
        end
        if bestU == nil or uHit < bestU then
          bestU = uHit
        end
      end
    end
  end
  return bestU
end

---判定单个玩家全部存活刀段在当前扫掠内是否触碰平面圆 (cx, cz, radius)（遇首个命中立即早退）
function Geometry.swept_blades_circle_any_hit(px, pz, rIn, rOut, thetaPrev, dTheta, blades, count, cx, cz, radius)
  if not count or count <= 0 then
    return false
  end
  local rx = cx - px
  local rz = cz - pz
  local distSq = rx * rx + rz * rz
  local maxReach = rOut + radius + GEO_EPS
  if distSq > maxReach * maxReach then
    return false
  end

  if distSq <= 1e-18 then
    if rIn <= radius + GEO_EPS then
      for i = 1, count do
        local dur = blades[i]
        if dur and dur > 0 then
          return true
        end
      end
    end
    return false
  end

  local dist = sqrt(distSq)
  if dist + radius + GEO_EPS < rIn then
    return false
  end

  local alphaMax = compute_hit_half_cone(distSq, dist, rIn, rOut, radius)
  if not alphaMax then
    return false
  end

  local phi = atan2(rz, rx)
  local alphaTol = alphaMax + 1e-12
  local stepAng = TWO_PI / count
  local hasStep = dTheta ~= nil and dTheta ~= 0

  if not hasStep then
    for slot = 0, count - 1 do
      local dur = blades[slot + 1]
      if dur and dur > 0 then
        local theta0 = (thetaPrev + stepAng * slot) % TWO_PI
        local diff = (theta0 - phi) % TWO_PI
        if diff > PI then
          diff = diff - TWO_PI
        end
        if abs(diff) <= alphaTol then
          return true
        end
      end
    end
    return false
  end

  if dTheta > 0 then
    local targetEdge = phi - alphaMax
    local dThetaTol = dTheta + 1e-12
    for slot = 0, count - 1 do
      local dur = blades[slot + 1]
      if dur and dur > 0 then
        local theta0 = (thetaPrev + stepAng * slot) % TWO_PI
        local diff = (theta0 - phi) % TWO_PI
        if diff > PI then
          diff = diff - TWO_PI
        end
        if abs(diff) <= alphaTol or ((targetEdge - theta0) % TWO_PI) <= dThetaTol then
          return true
        end
      end
    end
    return false
  end

  local targetEdge = phi + alphaMax
  local absStepTol = -dTheta + 1e-12
  for slot = 0, count - 1 do
    local dur = blades[slot + 1]
    if dur and dur > 0 then
      local theta0 = (thetaPrev + stepAng * slot) % TWO_PI
      local diff = (theta0 - phi) % TWO_PI
      if diff > PI then
        diff = diff - TWO_PI
      end
      if abs(diff) <= alphaTol or ((theta0 - targetEdge) % TWO_PI) <= absStepTol then
        return true
      end
    end
  end
  return false
end

---判定旋转刀段从 theta0 扫掠 dTheta 与平面圆 (cx, cz, radius) 是否相交，并返回最早命中比例 uHit ∈ [0, 1]
function Geometry.swept_blade_circle_hit(px, pz, rIn, rOut, theta0, dTheta, cx, cz, radius)
  local rx = cx - px
  local rz = cz - pz
  local distSq = rx * rx + rz * rz
  local maxReach = rOut + radius + GEO_EPS
  if distSq > maxReach * maxReach then
    return false, nil
  end

  if distSq <= 1e-18 then
    if rIn <= radius + GEO_EPS then
      return true, 0.0
    end
    return false, nil
  end

  local dist = math.sqrt(distSq)
  if dist + radius + GEO_EPS < rIn then
    return false, nil
  end

  local alphaMax = compute_hit_half_cone(distSq, dist, rIn, rOut, radius)
  if not alphaMax then
    return false, nil
  end

  local phi = atan2(rz, rx)
  if Geometry.angle_diff(theta0, phi) <= alphaMax + 1e-12 then
    return true, 0.0
  end
  if not dTheta or dTheta == 0 then
    return false, nil
  end

  if dTheta > 0 then
    local forwardDist = ((phi - alphaMax) - theta0) % TWO_PI
    if forwardDist <= dTheta + 1e-12 then
      return true, math.min(1.0, math.max(0.0, forwardDist / dTheta))
    end
    return false, nil
  end

  local absStep = -dTheta
  local backwardDist = (theta0 - (phi + alphaMax)) % TWO_PI
  if backwardDist <= absStep + 1e-12 then
    return true, math.min(1.0, math.max(0.0, backwardDist / absStep))
  end
  return false, nil
end

return Geometry
