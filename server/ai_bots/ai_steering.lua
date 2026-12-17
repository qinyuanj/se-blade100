local KernelApi = require("common.kernel.api")
local Config = KernelApi.Config
local SpatialTopology = KernelApi.SpatialTopology
local AiConfig = require("server.ai_bots.ai_config")

local AiSteering = {}

local STATIC_OBSTACLES = SpatialTopology.OBSTACLES
local STATIC_OBSTACLE_COUNT = #STATIC_OBSTACLES
local INTENT = AiConfig.INTENT
local ICE_BLOCK_RADIUS = Config.ICE_BLOCK_RADIUS
local ice_block_radius = Config.ice_block_radius

local floor = math.floor
local sqrt = math.sqrt
local abs = math.abs
local sin = math.sin
local cos = math.cos
local max = math.max
local pi = math.pi

local SLOT_COUNT = 12
local SLOT_HALF = floor(SLOT_COUNT / 2)
local DIR_X = {}
local DIR_Z = {}
for k = 1, SLOT_HALF do
  local angle = (k - 1) * (pi / SLOT_HALF)
  local cx = cos(angle)
  local cz = sin(angle)
  DIR_X[k] = cx
  DIR_Z[k] = cz
  DIR_X[k + SLOT_HALF] = -cx
  DIR_Z[k + SLOT_HALF] = -cz
end

local function clamp(v, lo, hi)
  if v < lo then
    return lo
  end
  if v > hi then
    return hi
  end
  return v
end

local function normalize_xz(x, z)
  local lenSq = x * x + z * z
  if lenSq <= 1e-8 then
    return 0.0, 0.0, false
  end
  local inv = 1.0 / sqrt(lenSq)
  return x * inv, z * inv, true
end

local function rotate_xz(x, z, rad)
  local c = cos(rad)
  local s = sin(rad)
  return x * c - z * s, x * s + z * c
end

function AiSteering.new_buffer()
  local interest = {}
  local danger = {}
  for k = 1, SLOT_COUNT do
    interest[k] = 0.0
    danger[k] = 0.0
  end
  return {
    interest = interest,
    danger = danger,
  }
end

function AiSteering.new_move_out()
  return {
    moveX = 0.0,
    moveZ = 0.0,
    stop = false,
    wantJump = false,
    wantRoll = false,
  }
end

local function sample_roam_point_3d(rng, tier)
  local safe = SpatialTopology.SAFE_HALF_EXTENT
  local l2Prob = (tier and tier.roamL2Prob) or 0.0
  local l1Prob = (tier and tier.roamL1Prob) or 0.0
  local layerRoll = rng.nextFloat()
  if l2Prob > 0.0 and layerRoll < l2Prob then
    local pool = AiConfig.ROAM_HIGH_ANCHORS.L2
    local a = pool[rng.nextInt(1, #pool)]
    local jit = a.jitter or 1.5
    local rx = a.x + (rng.nextFloat() * 2.0 - 1.0) * jit
    local rz = a.z + (rng.nextFloat() * 2.0 - 1.0) * jit
    local cx, cz = SpatialTopology.clamp_to_floor_support(rx, SpatialTopology.L2_Y, rz, 1.4)
    return cx, SpatialTopology.L2_Y, cz
  elseif (l2Prob + l1Prob) > 0.0 and layerRoll < (l2Prob + l1Prob) then
    local pool = AiConfig.ROAM_HIGH_ANCHORS.L1
    local a = pool[rng.nextInt(1, #pool)]
    local jit = a.jitter or 2.0
    local rx = a.x + (rng.nextFloat() * 2.0 - 1.0) * jit
    local rz = a.z + (rng.nextFloat() * 2.0 - 1.0) * jit
    local cx, cz = SpatialTopology.clamp_to_floor_support(rx, SpatialTopology.L1_Y, rz, 1.6)
    return cx, SpatialTopology.L1_Y, cz
  end

  local roll = rng.nextFloat()
  if roll < 0.52 then
    local rx, rz = SpatialTopology.sample_outer_ring_xz(rng.nextFloat(), rng.nextFloat())
    return clamp(rx, -safe, safe), SpatialTopology.L0_Y, clamp(rz, -safe, safe)
  elseif roll < 0.90 then
    local cx, cz = SpatialTopology.sample_cross_corridor_xz(
      rng.nextFloat(),
      rng.nextFloat(),
      rng.nextFloat(),
      rng.nextFloat()
    )
    return clamp(cx, -safe, safe), SpatialTopology.L0_Y, clamp(cz, -safe, safe)
  else
    local entries = AiConfig.RAMP_ENTRIES
    local idx = rng.nextInt(1, #entries)
    local anchor = entries[idx]
    local jx = (rng.nextFloat() * 2.0 - 1.0) * 4.0
    local jz = (rng.nextFloat() * 2.0 - 1.0) * 4.0
    return clamp(anchor.x + jx, -safe, safe), SpatialTopology.L0_Y, clamp(anchor.z + jz, -safe, safe)
  end
end

local function ensure_roam_waypoint(aiState, sx, sy, sz, tier, now, rng)
  if not aiState then
    return 0.0, 0.0, -35.0
  end
  local dx = (aiState.roamX or 0.0) - sx
  local dz = (aiState.roamZ or 0.0) - sz
  local dy = abs((aiState.roamY or 0.0) - (sy or 0.0))
  local reachSq = AiConfig.ROAM_REACH_DIST * AiConfig.ROAM_REACH_DIST
  local expired = (aiState.roamExpireAt or 0.0) <= now
  local reached = (dy <= Config.MAX_HEIGHT_DIFF) and ((dx * dx + dz * dz) <= reachSq)
  if expired or reached then
    if rng then
      local pickedX, pickedY, pickedZ = 0.0, 0.0, -35.0
      for _ = 1, 6 do
        local cx, cy, cz = sample_roam_point_3d(rng, tier)
        if not SpatialTopology.is_point_blocked(cx, cy, cz, 1.5) then
          pickedX, pickedY, pickedZ = cx, cy, cz
          break
        end
      end
      aiState.roamX = pickedX
      aiState.roamY = pickedY
      aiState.roamZ = pickedZ
    else
      aiState.roamX = 0.0
      aiState.roamY = 0.0
      aiState.roamZ = -35.0
    end
    aiState.roamExpireAt = now + AiConfig.ROAM_TIMEOUT_SEC
  end
  return aiState.roamX, aiState.roamY or 0.0, aiState.roamZ
end

AiSteering.ensure_roam_waypoint = ensure_roam_waypoint

local function find_nearest_ramp_entry(sx, sz)
  local entries = AiConfig.RAMP_ENTRIES
  local first = entries[1]
  local bestX, bestZ = first and first.x or 35.5, first and first.z or 0.0
  local bestD2 = 1e18
  for i = 1, #entries do
    local e = entries[i]
    local dx = e.x - sx
    local dz = e.z - sz
    local d2 = dx * dx + dz * dz
    if d2 < bestD2 then
      bestD2 = d2
      bestX = e.x
      bestZ = e.z
    end
  end
  return bestX, bestZ
end

local function compute_desired_direction(bot, intent, perception, aiState, tier, lod, rng, now)
  local sx = perception.selfX or 0.0
  local sz = perception.selfZ or 0.0
  if aiState and aiState.navOverrideActive == true then
    return (aiState.navTargetX or sx) - sx, (aiState.navTargetZ or sz) - sz
  end
  local stats = bot and bot.stats
  local rBody = (stats and stats.bodyRadius) or Config.BODY_RADIUS
  local bladeLen = (stats and stats.bladeLength) or Config.BASE_BLADE_LENGTH
  local rOut = (perception.selfROut and perception.selfROut > 0.0) and perception.selfROut or (rBody + bladeLen)
  local orbitSign = (aiState and aiState.orbitSign) or 1

  if intent == INTENT.FARM_ICE and perception.bestIce then
    local sy = perception.selfY or 0.0
    local iceY = perception.bestIceY or 0.0
    local dx = perception.bestIceX - sx
    local dz = perception.bestIceZ - sz
    local d = sqrt(dx * dx + dz * dz)
    if abs(iceY - sy) > AiConfig.ICE_HEIGHT_PENALTY_THRESHOLD and d < 14.0 then
      local rampX, rampZ = find_nearest_ramp_entry(sx, sz)
      return rampX - sx, rampZ - sz
    end
    local iceRadius = perception.bestIceRadius
      or perception.bestIce.radius
      or ice_block_radius(perception.bestIce.kind)
    local iceDelta = iceRadius - ICE_BLOCK_RADIUS
    -- 基准 1.20m 普通冰块保持既定环绕身位；大半径冰块（如 1.50m 稀有冰）按半径差外扩并抬高防挤压下界
    local dOptMin = max(2.2 + iceDelta, rBody + iceRadius + 0.40)
    local dOptMax = max(dOptMin, rOut + iceDelta - 0.35)
    local dOpt = clamp(rBody + iceDelta + 0.65 * bladeLen, dOptMin, dOptMax)
    local dNear = (iceDelta > 0.0) and max(dOpt - 0.6, rBody + iceRadius + 0.15) or (dOpt - 0.6)
    if d > 1e-4 then
      local rx = dx / d
      local rz = dz / d
      local tx = -rz * orbitSign
      local tz = rx * orbitSign
      if d > dOpt + 0.8 then
        return rx, rz
      elseif d >= dNear then
        return 0.30 * rx + 0.70 * tx, 0.30 * rz + 0.70 * tz
      else
        return -0.45 * rx + 0.85 * tx, -0.45 * rz + 0.85 * tz
      end
    end
    return orbitSign, 0.0
  end

  if intent == INTENT.ENGAGE and perception.bestTarget then
    local target = perception.bestTarget
    local txPos = target.x
    local tzPos = target.z
    if lod == 0 and tier and tier.canPredictVelocity then
      local leadT = clamp((target.dist or 0.0) / 16.0, 0.0, 0.35)
      txPos = txPos + (target.vx or 0.0) * leadT
      tzPos = tzPos + (target.vz or 0.0) * leadT
    end
    local dx = txPos - sx
    local dz = tzPos - sz
    local d = sqrt(dx * dx + dz * dz)
    if d > 1e-4 then
      local rx = dx / d
      local rz = dz / d
      local tx = -rz * orbitSign
      local tz = rx * orbitSign
      local bladeMaxDur = (stats and stats.bladeMaxDur) or Config.BASE_BLADE_DUR
      local targetMaxHp = target.maxHp or Config.BASE_MAX_HEALTH
      local isFinisher = (target.aliveBlades == 0)
        or ((target.hp or 0.0) <= max(bladeMaxDur * 1.2, targetMaxHp * 0.30))
      if isFinisher then
        return rx, rz
      end
      local dFight = max(rOut + (target.bodyRadius or Config.BODY_RADIUS) - 0.45, 1.6)
      if d > dFight + 0.7 then
        return 0.85 * rx + 0.25 * tx, 0.85 * rz + 0.25 * tz
      elseif d >= dFight - 0.5 then
        return 0.25 * rx + 0.75 * tx, 0.25 * rz + 0.75 * tz
      else
        return -0.40 * rx + 0.80 * tx, -0.40 * rz + 0.80 * tz
      end
    end
    return orbitSign, 0.0
  end

  if intent == INTENT.FLEE then
    local desX, desZ = 0.0, 0.0
    local threats = perception.threats
    local count = perception.threatCount or 0
    for i = 1, count do
      local t = threats[i]
      if t and not t.protected then
        local dx = t.x - sx
        local dz = t.z - sz
        local d = t.dist or sqrt(dx * dx + dz * dz)
        if d > 1e-4 then
          local adv = t.advRatio or 1.0
          local w = (1.0 / (d + 2.0)) * (adv < 1.0 and (1.4 - adv) or 0.5)
          if t.invulnerable then
            w = w * 1.5
          end
          desX = desX - (dx / d) * w
          desZ = desZ - (dz / d) * w
        end
      end
    end
    local distCenter = sqrt(sx * sx + sz * sz)
    if distCenter > 20.0 then
      local centerW = 0.18 + 0.45 * clamp((distCenter - 120.0) / 70.0, 0.0, 1.0)
      desX = desX - (sx / distCenter) * centerW
      desZ = desZ - (sz / distCenter) * centerW
    end
    return desX, desZ
  end

  if intent == INTENT.LOOT_DROP and perception.bestDrop then
    return perception.bestDropX - sx, perception.bestDropZ - sz
  end

  if intent == INTENT.HUNT_LEADER and perception.leaderValid then
    return perception.leaderX - sx, perception.leaderZ - sz
  end

  local rx, _, rz = ensure_roam_waypoint(aiState, sx, perception.selfY or 0.0, sz, tier, now, rng)
  return rx - sx, rz - sz
end

local FLOOR_SURFACE_TOL = SpatialTopology.FLOOR_SURFACE_TOL
local L1_Y_THRESHOLD = SpatialTopology.L1_Y - 1e-6
local OBS_OUTER_LIMIT = 0.0
local OBS_MIN_X = {}
local OBS_MAX_X = {}
local OBS_MIN_Y = {}
local OBS_MAX_Y = {}
local OBS_MIN_Z = {}
local OBS_MAX_Z = {}
local UPPER_OBS_INDICES = {}
local UPPER_OBS_COUNT = 0
local UPPER_OBS_OUTER_LIMIT = 0.0
for i = 1, STATIC_OBSTACLE_COUNT do
  local ob = STATIC_OBSTACLES[i]
  OBS_MIN_X[i] = ob.minX
  OBS_MAX_X[i] = ob.maxX
  OBS_MIN_Y[i] = ob.minY
  OBS_MAX_Y[i] = ob.maxY
  OBS_MIN_Z[i] = ob.minZ
  OBS_MAX_Z[i] = ob.maxZ
  local ax = max(abs(ob.minX), abs(ob.maxX))
  local az = max(abs(ob.minZ), abs(ob.maxZ))
  if ax > OBS_OUTER_LIMIT then OBS_OUTER_LIMIT = ax end
  if az > OBS_OUTER_LIMIT then OBS_OUTER_LIMIT = az end
  if ob.maxY > (SpatialTopology.L1_Y + 1e-6) then
    UPPER_OBS_COUNT = UPPER_OBS_COUNT + 1
    UPPER_OBS_INDICES[UPPER_OBS_COUNT] = i
    if ax > UPPER_OBS_OUTER_LIMIT then UPPER_OBS_OUTER_LIMIT = ax end
    if az > UPPER_OBS_OUTER_LIMIT then UPPER_OBS_OUTER_LIMIT = az end
  end
end

local OBS_GRID_N = 16
local OBS_GRID_MAX_MARGIN = 10.0
local OBS_GRID_HALF = OBS_OUTER_LIMIT + OBS_GRID_MAX_MARGIN
local OBS_GRID_INV_CELL = OBS_GRID_N / (2.0 * OBS_GRID_HALF)
local OBS_GRID_CELL_SIZE = (2.0 * OBS_GRID_HALF) / OBS_GRID_N
local OBS_GRID_CELLS = {}
do
  for gx = 0, OBS_GRID_N - 1 do
    local cMinX = -OBS_GRID_HALF + gx * OBS_GRID_CELL_SIZE
    local cMaxX = cMinX + OBS_GRID_CELL_SIZE
    for gz = 0, OBS_GRID_N - 1 do
      local cMinZ = -OBS_GRID_HALF + gz * OBS_GRID_CELL_SIZE
      local cMaxZ = cMinZ + OBS_GRID_CELL_SIZE
      local list = nil
      for i = 1, STATIC_OBSTACLE_COUNT do
        if cMaxX >= (OBS_MIN_X[i] - OBS_GRID_MAX_MARGIN)
          and cMinX <= (OBS_MAX_X[i] + OBS_GRID_MAX_MARGIN)
          and cMaxZ >= (OBS_MIN_Z[i] - OBS_GRID_MAX_MARGIN)
          and cMinZ <= (OBS_MAX_Z[i] + OBS_GRID_MAX_MARGIN)
        then
          if not list then list = {} end
          list[#list + 1] = i
        end
      end
      OBS_GRID_CELLS[gx * OBS_GRID_N + gz + 1] = list or false
    end
  end
end

local function find_nearby_static_obstacle_count(sx, sy, sz, margin)
  local yProbe = (sy or 0.0) + FLOOR_SURFACE_TOL
  if yProbe >= L1_Y_THRESHOLD then
    local uLim = UPPER_OBS_OUTER_LIMIT + margin
    if UPPER_OBS_COUNT == 0 or abs(sx) > uLim or abs(sz) > uLim then
      return 0, nil
    end
    local cnt = 0
    local singleOb = nil
    for j = 1, UPPER_OBS_COUNT do
      local i = UPPER_OBS_INDICES[j]
      if yProbe >= (OBS_MIN_Y[i] - 1e-6) and yProbe < (OBS_MAX_Y[i] - 1e-6)
        and sx >= (OBS_MIN_X[i] - margin) and sx <= (OBS_MAX_X[i] + margin)
        and sz >= (OBS_MIN_Z[i] - margin) and sz <= (OBS_MAX_Z[i] + margin)
      then
        cnt = cnt + 1
        singleOb = STATIC_OBSTACLES[i]
        if cnt > 1 then
          return cnt, nil
        end
      end
    end
    return cnt, singleOb
  end
  local lim = OBS_OUTER_LIMIT + margin
  if abs(sx) > lim or abs(sz) > lim then
    return 0, nil
  end
  if margin <= OBS_GRID_MAX_MARGIN then
    local gx = floor((sx + OBS_GRID_HALF) * OBS_GRID_INV_CELL)
    local gz = floor((sz + OBS_GRID_HALF) * OBS_GRID_INV_CELL)
    if gx >= 0 and gx < OBS_GRID_N and gz >= 0 and gz < OBS_GRID_N then
      local list = OBS_GRID_CELLS[gx * OBS_GRID_N + gz + 1]
      if not list then
        return 0, nil
      end
      local cnt = 0
      local singleOb = nil
      for j = 1, #list do
        local i = list[j]
        if yProbe >= (OBS_MIN_Y[i] - 1e-6) and yProbe < (OBS_MAX_Y[i] - 1e-6)
          and sx >= (OBS_MIN_X[i] - margin) and sx <= (OBS_MAX_X[i] + margin)
          and sz >= (OBS_MIN_Z[i] - margin) and sz <= (OBS_MAX_Z[i] + margin)
        then
          cnt = cnt + 1
          singleOb = STATIC_OBSTACLES[i]
          if cnt > 1 then
            return cnt, nil
          end
        end
      end
      return cnt, singleOb
    end
  end
  local cnt = 0
  local singleOb = nil
  for i = 1, STATIC_OBSTACLE_COUNT do
    if yProbe >= (OBS_MIN_Y[i] - 1e-6) and yProbe < (OBS_MAX_Y[i] - 1e-6)
      and sx >= (OBS_MIN_X[i] - margin) and sx <= (OBS_MAX_X[i] + margin)
      and sz >= (OBS_MIN_Z[i] - margin) and sz <= (OBS_MAX_Z[i] + margin)
    then
      cnt = cnt + 1
      singleOb = STATIC_OBSTACLES[i]
      if cnt > 1 then
        return cnt, nil
      end
    end
  end
  return cnt, singleOb
end

local function has_nearby_static_obstacle(sx, sy, sz, margin)
  local cnt = find_nearby_static_obstacle_count(sx, sy, sz, margin)
  return cnt > 0
end

local function apply_danger_fields(
  danger, interest, step, intent, perception, aiState,
  sx, sy, sz, rBody, desX, desZ,
  edgeDist, inNx, inNz, edgeMargin
)
  local threats = perception.threats
  local tCount = perception.threatCount or 0
  local isFlee = (intent == INTENT.FLEE)
  if perception.selfInvulnerable ~= true then
    for i = 1, tCount do
      local t = threats[i]
      if t and not t.protected and (t.invulnerable or isFlee or (t.advRatio or 1.0) < 0.92) then
        local dSafe = (t.rOut or ((t.bodyRadius or Config.BODY_RADIUS) + Config.BASE_BLADE_LENGTH)) + rBody + 1.8
        local outer = dSafe + (t.invulnerable and 7.5 or 6.0)
        local dist = t.dist or 0.0
        if dist < outer and dist > 1e-4 then
          local ux = (t.x - sx) / dist
          local uz = (t.z - sz) / dist
          local strength = clamp((outer - dist) / 6.0, 0.0, 1.0)
          local halfEnd = (step == 1) and SLOT_HALF or (SLOT_HALF - 1)
          for k = 1, halfEnd, step do
            local align = DIR_X[k] * ux + DIR_Z[k] * uz
            if align > 0.0 then
              local val = align * strength
              if val > danger[k] then
                danger[k] = val
              end
            elseif align < 0.0 then
              local val = (-align) * strength
              local ko = k + SLOT_HALF
              if val > danger[ko] then
                danger[ko] = val
              end
            end
          end
        end
      end
    end
  end

  local targetIceId = nil
  if intent == INTENT.FARM_ICE and perception.bestIce then
    targetIceId = perception.bestIce.id
  end
  local obsCount = perception.nearObstacleCount or 0
  local obstacles = perception.nearObstacles
  local avoidDist = AiConfig.OBSTACLE_AVOID_DIST
  local breakSign = (aiState and aiState.orbitSign == -1) and -1.0 or 1.0
  for i = 1, obsCount do
    local ob = obstacles[i]
    if ob and ob.id ~= targetIceId then
      local od = sqrt(ob.distSq or 0.0)
      if od < avoidDist and od > 1e-4 then
        local ux = (ob.x - sx) / od
        local uz = (ob.z - sz) / od
        local span = max(0.5, avoidDist - (ob.radius or ICE_BLOCK_RADIUS))
        local strength = clamp((avoidDist - od) / span, 0.25, 1.0)
        for k = 1, SLOT_COUNT, step do
          local align = DIR_X[k] * ux + DIR_Z[k] * uz
          if align >= 0.65 then
            local side = ux * DIR_Z[k] - uz * DIR_X[k]
            local asym = (side * breakSign < 0.0) and 0.08 or 0.0
            local val = clamp(strength * ((align - 0.55) / 0.45) + asym, 0.0, 1.0)
            if val > danger[k] then
              danger[k] = val
            end
          end
        end
      end
    end
  end

  local lookahead = AiConfig.STATIC_OBSTACLE_LOOKAHEAD
  local pad = rBody + AiConfig.STATIC_OBSTACLE_PAD
  if has_nearby_static_obstacle(sx, sy, sz, lookahead + pad) then
    local tangentBonus = AiConfig.STATIC_OBSTACLE_TANGENT_BONUS
    local bestTx, bestTz = 0.0, 0.0
    local hasTangent = false
    for k = 1, SLOT_COUNT, step do
      local ex = sx + DIR_X[k] * lookahead
      local ez = sz + DIR_Z[k] * lookahead
      local hit, t, nx, nz = SpatialTopology.raycast_obstacles_2d(sx, sz, ex, ez, sy, pad, false)
      if hit and (nx ~= 0.0 or nz ~= 0.0) then
        local val = clamp(1.0 - (t or 0.0) * 0.68, 0.40, 1.0)
        if val > danger[k] then
          danger[k] = val
        end
        if not hasTangent and (interest[k] or 0.0) >= 0.55 then
          local tx1, tz1 = -nz, nx
          local dot1 = tx1 * desX + tz1 * desZ
          if abs(dot1) < 0.08 then
            bestTx = tx1 * breakSign
            bestTz = tz1 * breakSign
          elseif dot1 > 0.0 then
            bestTx, bestTz = tx1, tz1
          else
            bestTx, bestTz = -tx1, -tz1
          end
          hasTangent = true
        end
      end
    end
    if hasTangent then
      for k = 1, SLOT_COUNT, step do
        local tAlign = DIR_X[k] * bestTx + DIR_Z[k] * bestTz
        if tAlign > 0.35 and danger[k] < 0.5 then
          interest[k] = interest[k] + tAlign * tangentBonus
        end
      end
    end
  end

  local wallStart = AiConfig.WALL_AVOID_START
  local wallSpan = max(1.0, AiConfig.WALL_AVOID_HARD - wallStart)
  if sx > wallStart then
    local w = clamp((sx - wallStart) / wallSpan, 0.0, 1.0)
    for k = 1, SLOT_COUNT, step do
      if DIR_X[k] > 0.0 then
        local val = DIR_X[k] * w
        if val > danger[k] then
          danger[k] = val
        end
      end
    end
  elseif sx < -wallStart then
    local w = clamp((-sx - wallStart) / wallSpan, 0.0, 1.0)
    for k = 1, SLOT_COUNT, step do
      if DIR_X[k] < 0.0 then
        local val = (-DIR_X[k]) * w
        if val > danger[k] then
          danger[k] = val
        end
      end
    end
  end

  if sz > wallStart then
    local w = clamp((sz - wallStart) / wallSpan, 0.0, 1.0)
    for k = 1, SLOT_COUNT, step do
      if DIR_Z[k] > 0.0 then
        local val = DIR_Z[k] * w
        if val > danger[k] then
          danger[k] = val
        end
      end
    end
  elseif sz < -wallStart then
    local w = clamp((-sz - wallStart) / wallSpan, 0.0, 1.0)
    for k = 1, SLOT_COUNT, step do
      if DIR_Z[k] < 0.0 then
        local val = (-DIR_Z[k]) * w
        if val > danger[k] then
          danger[k] = val
        end
      end
    end
  end

  if edgeDist ~= nil and inNx ~= nil and inNz ~= nil then
    local hardBand = rBody + 0.75
    local span = max(0.45, edgeMargin - hardBand)
    local strength = clamp((edgeMargin - edgeDist) / span, 0.0, 1.0)
    local outNx, outNz = -inNx, -inNz
    for k = 1, SLOT_COUNT, step do
      local outAlign = DIR_X[k] * outNx + DIR_Z[k] * outNz
      if outAlign > -0.05 then
        local effAlign = (edgeDist <= hardBand) and max(0.45, outAlign + 0.35) or max(0.0, outAlign)
        local val = clamp(effAlign * strength * 1.15, 0.0, 1.0)
        if val > danger[k] then
          danger[k] = val
        end
      else
        local inAlign = -outAlign
        if edgeDist <= hardBand + 0.35 then
          interest[k] = interest[k] + inAlign * strength * 0.55
        end
      end
    end
  end
end

local function apply_anti_stuck(aiState, sx, sy, sz, mx, mz, now, rng, outMove)
  if not aiState then
    return mx, mz
  end
  if (aiState.stuckEscapeUntil or 0.0) > now then
    return aiState.stuckDirX or mx, aiState.stuckDirZ or mz
  end

  local lastT = aiState.stuckCheckTime or 0.0
  if lastT <= 0.0 then
    aiState.stuckCheckTime = now
    aiState.stuckCheckX = sx
    aiState.stuckCheckZ = sz
    return mx, mz
  end

  if (now - lastT) >= AiConfig.STUCK_CHECK_INTERVAL then
    local ddx = sx - (aiState.stuckCheckX or sx)
    local ddz = sz - (aiState.stuckCheckZ or sz)
    local movedSq = ddx * ddx + ddz * ddz
    aiState.stuckCheckTime = now
    aiState.stuckCheckX = sx
    aiState.stuckCheckZ = sz

    local minDistSq = AiConfig.STUCK_MIN_DIST * AiConfig.STUCK_MIN_DIST
    if movedSq < minDistSq then
      local count = (aiState.stuckCount or 0) + 1
      aiState.stuckCount = count
      local ex, ez
      local checkDist = AiConfig.STUCK_OBSTACLE_CHECK_DIST
      local hitObs, _, nx, nz = SpatialTopology.raycast_obstacles_2d(
        sx, sz, sx + mx * checkDist, sz + mz * checkDist, sy or 0.0, 0.9, false
      )
      if hitObs and (nx ~= 0.0 or nz ~= 0.0) then
        local sign = ((aiState.orbitSign or 1) * ((count % 2 == 1) and 1 or -1))
        local tx = -nz * sign
        local tz = nx * sign
        ex = tx * 0.85 + nx * 0.52
        ez = tz * 0.85 + nz * 0.52
      else
        local sign = (rng and rng.nextInt(0, 1) == 0) and 1.0 or -1.0
        ex, ez = rotate_xz(mx, mz, sign * AiConfig.STUCK_ESCAPE_ANGLE_RAD)
      end
      local enx, enz, ok = normalize_xz(ex, ez)
      if not ok then
        enx, enz = 1.0, 0.0
      end
      aiState.stuckDirX = enx
      aiState.stuckDirZ = enz
      aiState.stuckEscapeUntil = now + AiConfig.STUCK_ESCAPE_DURATION
      if count >= 2 then
        outMove.wantJump = true
      end
      return enx, enz
    else
      aiState.stuckCount = 0
    end
  end

  return mx, mz
end

function AiSteering.compute(bot, intent, perception, aiState, tier, lodLevel, rng, now, steerBuf, outMove)
  local move = outMove
  move.stop = false
  move.wantJump = false
  move.wantRoll = false

  local lod = lodLevel or 0
  local sx = perception.selfX or 0.0
  local sy = perception.selfY or 0.0
  local sz = perception.selfZ or 0.0
  local rBody = (bot and bot.stats and bot.stats.bodyRadius) or Config.BODY_RADIUS

  local dropExempt = (aiState ~= nil and (aiState.dropWindowActive == true or aiState.gapWindowActive == true))
  local edgeMargin = rBody + (AiConfig.EDGE_SAFETY_MARGIN or 1.95)
  local edgeDist, inNx, inNz = nil, nil, nil
  if (not dropExempt) and sy >= (SpatialTopology.L1_Y - 0.5) then
    edgeDist, inNx, inNz = SpatialTopology.query_unguarded_edge(
      sx, sy, sz, edgeMargin, perception.selfPlatformId
    )
    if edgeDist ~= nil and edgeDist <= (rBody + 1.15) and aiState ~= nil then
      if (intent == INTENT.FARM_ICE and perception.bestIce ~= nil)
        or (intent == INTENT.ENGAGE and perception.bestTarget ~= nil)
      then
        local refX = (intent == INTENT.FARM_ICE) and perception.bestIceX or perception.bestTarget.x
        local refZ = (intent == INTENT.FARM_ICE) and perception.bestIceZ or perception.bestTarget.z
        local rdx = refX - sx
        local rdz = refZ - sz
        local curSign = aiState.orbitSign or 1
        local tangX = -rdz * curSign
        local tangZ = rdx * curSign
        if (tangX * inNx + tangZ * inNz) < -0.05 then
          aiState.orbitSign = -curSign
        end
      end
    end
  end

  local rawX, rawZ = compute_desired_direction(bot, intent, perception, aiState, tier, lod, rng, now)
  local desX, desZ, ok = normalize_xz(rawX, rawZ)
  if not ok then
    desX, desZ, ok = normalize_xz(-sx, -sz)
    if not ok then
      desX, desZ = 1.0, 0.0
    end
  end

  if lod >= 2 then
    local wallStart = AiConfig.WALL_AVOID_START
    if sx > wallStart and desX > 0.0 then
      desX = -abs(desX)
    elseif sx < -wallStart and desX < 0.0 then
      desX = abs(desX)
    end
    if sz > wallStart and desZ > 0.0 then
      desZ = -abs(desZ)
    elseif sz < -wallStart and desZ < 0.0 then
      desZ = abs(desZ)
    end
    local lookahead = AiConfig.STATIC_OBSTACLE_LOOKAHEAD
    local pad = rBody + AiConfig.STATIC_OBSTACLE_PAD
    if has_nearby_static_obstacle(sx, sy, sz, lookahead + pad) then
      local hit, _, nx, nz = SpatialTopology.raycast_obstacles_2d(
        sx, sz, sx + desX * lookahead, sz + desZ * lookahead, sy, pad, false
      )
      if hit and (nx ~= 0.0 or nz ~= 0.0) then
        local sign = (aiState and aiState.orbitSign == -1) and -1.0 or 1.0
        desX = (-nz * sign) * 0.85 + nx * 0.35
        desZ = (nx * sign) * 0.85 + nz * 0.35
      end
    end
    if edgeDist ~= nil and inNx ~= nil and inNz ~= nil and edgeDist <= (rBody + 1.35) then
      local inDot = desX * inNx + desZ * inNz
      if inDot < 0.25 then
        desX = desX + (0.35 - inDot) * inNx
        desZ = desZ + (0.35 - inDot) * inNz
      end
    end
    local nx, nz, normOk = normalize_xz(desX, desZ)
    if normOk then
      if (not dropExempt) and sy >= (SpatialTopology.L1_Y - 0.5) then
        local probeDist = 6.2
        local px = sx + nx * probeDist
        local pz = sz + nz * probeDist
        if not SpatialTopology.is_point_supported(px, sy, pz, rBody + 0.45)
          and SpatialTopology.sample_ramp_y(px, sy, pz, 0.45) == nil
        then
          local cx, cz = SpatialTopology.clamp_to_floor_support(sx, sy, sz, rBody + 1.1)
          local cdx, cdz = cx - sx, cz - sz
          if (cdx * cdx + cdz * cdz) > 0.25 then
            local cnx, cnz, cok = normalize_xz(cdx, cdz)
            if cok then
              move.moveX, move.moveZ = cnx, cnz
              return move
            end
          end
          move.moveX, move.moveZ, move.stop = 0.0, 0.0, true
          return move
        end
      end
      move.moveX, move.moveZ = nx, nz
    else
      move.moveX, move.moveZ = 1.0, 0.0
    end
    return move
  end

  local step = (lod == 1) and 2 or 1
  local interest = steerBuf.interest
  local danger = steerBuf.danger
  local halfEnd = (step == 1) and SLOT_HALF or (SLOT_HALF - 1)
  for k = 1, halfEnd, step do
    local dot = DIR_X[k] * desX + DIR_Z[k] * desZ
    local ko = k + SLOT_HALF
    if dot > 0.0 then
      interest[k] = dot
      interest[ko] = 0.0
    else
      interest[k] = 0.0
      interest[ko] = -dot
    end
    danger[k] = 0.0
    danger[ko] = 0.0
  end

  apply_danger_fields(
    danger, interest, step, intent, perception, aiState,
    sx, sy, sz, rBody, desX, desZ,
    edgeDist, inNx, inNz, edgeMargin
  )

  local sumX, sumZ = 0.0, 0.0
  for k = 1, SLOT_COUNT, step do
    local net = interest[k] - danger[k]
    if net > 0.0 then
      sumX = sumX + net * DIR_X[k]
      sumZ = sumZ + net * DIR_Z[k]
    end
  end

  local mx, mz, sumOk = normalize_xz(sumX, sumZ)
  if not sumOk then
    local fallbackK = 1
    local fallbackDanger = 1e9
    local fallbackInterest = -1.0
    for k = 1, SLOT_COUNT, step do
      local dVal = danger[k]
      local iVal = interest[k]
      if dVal < fallbackDanger - 1e-6 or (abs(dVal - fallbackDanger) <= 1e-6 and iVal > fallbackInterest) then
        fallbackDanger = dVal
        fallbackInterest = iVal
        fallbackK = k
      end
    end
    mx = DIR_X[fallbackK]
    mz = DIR_Z[fallbackK]
  end

  local suppressNavNoise = aiState and aiState.navSuppressNoise == true
  if not suppressNavNoise and lod == 0 and tier and (tier.steerNoiseRad or 0.0) > 0.0 then
    local seedMod = ((aiState and aiState.powerBiasSeed) or 1) % 997
    local phase = (now or 0.0) * 1.7 + seedMod * 0.013
    local noiseAngle = sin(phase) * tier.steerNoiseRad
    mx, mz = rotate_xz(mx, mz, noiseAngle)
    local rnx, rnz, rok = normalize_xz(mx, mz)
    if rok then
      mx, mz = rnx, rnz
    end
  end

  if not suppressNavNoise and lod <= 1 and not perception.selfStunned then
    mx, mz = apply_anti_stuck(aiState, sx, sy, sz, mx, mz, now or 0.0, rng, move)
  end

  if edgeDist ~= nil and inNx ~= nil and inNz ~= nil then
    local inDot = mx * inNx + mz * inNz
    if edgeDist <= (rBody + 0.85) then
      if inDot < 0.38 then
        local adjX = mx + (0.45 - inDot) * inNx
        local adjZ = mz + (0.45 - inDot) * inNz
        local cnx, cnz, cok = normalize_xz(adjX, adjZ)
        if cok then
          mx, mz = cnx, cnz
        else
          mx, mz = inNx, inNz
        end
      end
      move.wantJump = false
    elseif edgeDist <= (rBody + 1.45) and inDot < 0.05 then
      local adjX = mx + (0.14 - inDot) * inNx
      local adjZ = mz + (0.14 - inDot) * inNz
      local cnx, cnz, cok = normalize_xz(adjX, adjZ)
      if cok then
        mx, mz = cnx, cnz
      end
    end
  end

  move.moveX = mx
  move.moveZ = mz
  return move
end

return AiSteering
