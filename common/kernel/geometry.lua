local Config = require("common.kernel.config")

local Geometry = {}

local TWO_PI = math.pi * 2.0
local PI = math.pi
local POW2 = {
  [0] = 1, 2, 4, 8, 16, 32, 64, 128, 256, 512, 1024, 2048,
  4096, 8192, 16384, 32768, 65536, 131072, 262144, 524288, 1048576, 2097152,
}
local atan2 = math.atan2 or math.atan
local abs = math.abs
local sqrt = math.sqrt
local cos = math.cos
local sin = math.sin
local min = math.min
local max = math.max
local asin = math.asin
local acos = math.acos
local GEO_EPS = 1e-9

local BLADE_STEP_COS = {}
local BLADE_STEP_SIN = {}
for c = 1, Config.MAX_BLADE_COUNT do
  local step = TWO_PI / c
  BLADE_STEP_COS[c] = cos(step)
  BLADE_STEP_SIN[c] = sin(step)
end

function Geometry.normalize_angle(theta)
  return theta % TWO_PI
end

function Geometry.angle_diff(a, b)
  local diff = (a - b) % TWO_PI
  if diff > math.pi then
    diff = diff - TWO_PI
  end
  return math.abs(diff)
end

function Geometry.create_anchor(anchorTime, anchorTheta, omegaRad)
  return {
    anchorTime = anchorTime or 0.0,
    anchorTheta = Geometry.normalize_angle(anchorTheta or 0.0),
    omegaRad = omegaRad or 0.0,
  }
end

local function anchor_phase(anchorTheta, anchorTime, omegaRad, t)
  return (anchorTheta + omegaRad * (t - anchorTime)) % TWO_PI
end

function Geometry.base_angle(anchor, t)
  return anchor_phase(anchor.anchorTheta, anchor.anchorTime, anchor.omegaRad, t)
end

function Geometry.set_omega_keep_phase(anchor, now, newOmegaRad)
  local currentTheta = Geometry.base_angle(anchor, now)
  anchor.anchorTime = now
  anchor.anchorTheta = currentTheta
  anchor.omegaRad = newOmegaRad
  return anchor
end

function Geometry.slot_angle(baseTheta, slotIdx, bladeCount)
  return Geometry.normalize_angle(baseTheta + TWO_PI * slotIdx / bladeCount)
end

function Geometry.blade_ring_pose(anchorTheta, anchorTime, omegaRad, now, count)
  local baseTheta = anchor_phase(anchorTheta, anchorTime, omegaRad, now)
  local stepCos = BLADE_STEP_COS[count]
  local stepSin = BLADE_STEP_SIN[count]
  if not stepCos then
    local stepAng = TWO_PI / count
    stepCos = cos(stepAng)
    stepSin = sin(stepAng)
  end
  return cos(baseTheta), sin(baseTheta), stepCos, stepSin
end

function Geometry.full_mask(bladeCount)
  return (POW2[bladeCount] or (2 ^ bladeCount)) - 1
end

function Geometry.is_slot_alive(mask, slotIdx)
  local bitVal = POW2[slotIdx] or (2 ^ slotIdx)
  return math.floor((mask or 0) / bitVal) % 2 == 1
end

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

function Geometry.xz_distance_sq(ax, az, bx, bz)
  local dx = ax - bx
  local dz = az - bz
  return dx * dx + dz * dz
end

function Geometry.xz_distance(ax, az, bx, bz)
  return math.sqrt(Geometry.xz_distance_sq(ax, az, bx, bz))
end

function Geometry.seg_seg_closest_2d(ax1, az1, ax2, az2, bx1, bz1, bx2, bz2)
  local d1x = ax2 - ax1
  local d1z = az2 - az1
  local d2x = bx2 - bx1
  local d2z = bz2 - bz1
  local rx = ax1 - bx1
  local rz = az1 - bz1

  local a = d1x * d1x + d1z * d1z
  local e = d2x * d2x + d2z * d2z
  local f = d2x * rx + d2z * rz
  local s, t

  if a <= 1e-12 and e <= 1e-12 then
    s, t = 0.0, 0.0
  elseif a <= 1e-12 then
    s = 0.0
    t = f / e
    if t < 0.0 then t = 0.0 elseif t > 1.0 then t = 1.0 end
  else
    local c = d1x * rx + d1z * rz
    if e <= 1e-12 then
      t = 0.0
      s = -c / a
      if s < 0.0 then s = 0.0 elseif s > 1.0 then s = 1.0 end
    else
      local b = d1x * d2x + d1z * d2z
      local denom = a * e - b * b
      if denom > 1e-12 then
        s = (b * f - c * e) / denom
        if s < 0.0 then s = 0.0 elseif s > 1.0 then s = 1.0 end
        t = (b * s + f) / e
        if t < 0.0 then
          t = 0.0
          s = -c / a
          if s < 0.0 then s = 0.0 elseif s > 1.0 then s = 1.0 end
        elseif t > 1.0 then
          t = 1.0
          s = (b - c) / a
          if s < 0.0 then s = 0.0 elseif s > 1.0 then s = 1.0 end
        end
      else
        local s0 = -c / a
        if s0 < 0.0 then s0 = 0.0 elseif s0 > 1.0 then s0 = 1.0 end
        local s1 = (b - c) / a
        if s1 < 0.0 then s1 = 0.0 elseif s1 > 1.0 then s1 = 1.0 end
        s = (s0 + s1) * 0.5
        t = (b * s + f) / e
        if t < 0.0 then t = 0.0 elseif t > 1.0 then t = 1.0 end
      end
    end
  end

  local cxA = ax1 + d1x * s
  local czA = az1 + d1z * s
  local cxB = bx1 + d2x * t
  local czB = bz1 + d2z * t
  local dx = cxA - cxB
  local dz = czA - czB
  return dx * dx + dz * dz, cxA, czA, cxB, czB
end

function Geometry.height_diff_ok(yA, yB)
  return math.abs((yA or 0) - (yB or 0)) <= Config.MAX_HEIGHT_DIFF
end

function Geometry.is_in_safe_zone(x, z)
  local limit = Config.SAFE_HALF_EXTENT
  return x >= -limit and x <= limit and z >= -limit and z <= limit
end

function Geometry.clamp_to_arena(x, z)
  local limit = Config.ARENA_HALF_EXTENT
  local cx = math.max(-limit, math.min(limit, x))
  local cz = math.max(-limit, math.min(limit, z))
  return cx, cz
end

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
