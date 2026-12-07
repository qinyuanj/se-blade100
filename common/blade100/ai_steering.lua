-- 竞技场机器人（ArenaBot）12 方向 Context Steering 运动合成器（零引擎依赖）
local Config = require("common.blade100.config")
local AiConfig = require("common.blade100.ai_config")

local AiSteering = {}

local INTENT = AiConfig.INTENT
local sqrt = math.sqrt
local abs = math.abs
local sin = math.sin
local cos = math.cos
local max = math.max
local pi = math.pi

local SLOT_COUNT = 12
local DIR_X = {}
local DIR_Z = {}
for k = 1, SLOT_COUNT do
  local angle = (k - 1) * (pi / 6.0)
  DIR_X[k] = cos(angle)
  DIR_Z[k] = sin(angle)
end

AiSteering.SLOT_COUNT = SLOT_COUNT
AiSteering.DIR_X = DIR_X
AiSteering.DIR_Z = DIR_Z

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

---创建 Bot 私有的可复用 Steering 缓冲（12 槽零热路径分配）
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

local function ensure_roam_waypoint(aiState, sx, sz, now, rng)
  if not aiState then
    return 0.0, 0.0
  end
  local dx = (aiState.roamX or 0.0) - sx
  local dz = (aiState.roamZ or 0.0) - sz
  local reachSq = AiConfig.ROAM_REACH_DIST * AiConfig.ROAM_REACH_DIST
  local expired = (aiState.roamExpireAt or 0.0) <= now
  if expired or (dx * dx + dz * dz) <= reachSq then
    local half = AiConfig.ROAM_HALF_EXTENT
    if rng then
      aiState.roamX = (rng.nextFloat() * 2.0 - 1.0) * half
      aiState.roamZ = (rng.nextFloat() * 2.0 - 1.0) * half
    else
      aiState.roamX = 0.0
      aiState.roamZ = 0.0
    end
    aiState.roamExpireAt = now + AiConfig.ROAM_TIMEOUT_SEC
  end
  return aiState.roamX, aiState.roamZ
end

-- 按意图计算基础期望运动向量（未归一化）
local function compute_desired_direction(bot, intent, perception, aiState, tier, lod, rng, now)
  local sx = perception.selfX or 0.0
  local sz = perception.selfZ or 0.0
  local stats = bot and bot.stats
  local rBody = (stats and stats.bodyRadius) or Config.BODY_RADIUS
  local bladeLen = (stats and stats.bladeLength) or Config.BASE_BLADE_LENGTH
  local rOut = (perception.selfROut and perception.selfROut > 0.0) and perception.selfROut or (rBody + bladeLen)
  local orbitSign = (aiState and aiState.orbitSign) or 1

  if intent == INTENT.FARM_ICE and perception.bestIce then
    -- 破冰切向轨道（Orbit-to-Break）：保持刀阵中段高速切碎冰块，绝不直冲冰心顶死静刚体
    local dx = perception.bestIceX - sx
    local dz = perception.bestIceZ - sz
    local d = sqrt(dx * dx + dz * dz)
    local dOptMax = max(2.2, rOut - 0.35)
    local dOpt = clamp(rBody + 0.65 * bladeLen, 2.2, dOptMax)
    if d > 1e-4 then
      local rx = dx / d
      local rz = dz / d
      local tx = -rz * orbitSign
      local tz = rx * orbitSign
      if d > dOpt + 0.8 then
        return rx, rz
      elseif d >= dOpt - 0.6 then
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
      local dFight = max(rOut - 0.45, 1.6)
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
      if t and not t.shielded then
        local dx = t.x - sx
        local dz = t.z - sz
        local d = t.dist or sqrt(dx * dx + dz * dz)
        if d > 1e-4 then
          local adv = t.advRatio or 1.0
          local w = (1.0 / (d + 2.0)) * (adv < 1.0 and (1.4 - adv) or 0.5)
          desX = desX - (dx / d) * w
          desZ = desZ - (dz / d) * w
        end
      end
    end
    -- 指向地图中心 (0, 0) 的脱边引力，防止逃入空气墙死角
    local distCenter = sqrt(sx * sx + sz * sz)
    if distCenter > 20.0 then
      local centerW = 0.18 + 0.45 * clamp((distCenter - 120.0) / 70.0, 0.0, 1.0)
      desX = desX - (sx / distCenter) * centerW
      desZ = desZ - (sz / distCenter) * centerW
    end
    return desX, desZ
  end

  if intent == INTENT.LOOT_ORB and perception.bestOrb then
    return perception.bestOrbX - sx, perception.bestOrbZ - sz
  end

  if intent == INTENT.HUNT_LEADER and perception.leaderValid then
    return perception.leaderX - sx, perception.leaderZ - sz
  end

  local rx, rz = ensure_roam_waypoint(aiState, sx, sz, now, rng)
  return rx - sx, rz - sz
end

-- 填充危险排斥场：敌方刀阵危险圈、近邻非目标冰块静刚体避障、竞技场空气墙
local function apply_danger_fields(danger, step, intent, perception, aiState, sx, sz, rBody)
  -- 1. 敌方刀阵危险圈
  local threats = perception.threats
  local tCount = perception.threatCount or 0
  local isFlee = (intent == INTENT.FLEE)
  for i = 1, tCount do
    local t = threats[i]
    if t and not t.shielded and (isFlee or (t.advRatio or 1.0) < 0.92) then
      local dSafe = (t.rOut or (Config.BODY_RADIUS + Config.BASE_BLADE_LENGTH)) + rBody + 1.8
      local outer = dSafe + 6.0
      local dist = t.dist or 0.0
      if dist < outer and dist > 1e-4 then
        local ux = (t.x - sx) / dist
        local uz = (t.z - sz) / dist
        local strength = clamp((outer - dist) / 6.0, 0.0, 1.0)
        for k = 1, SLOT_COUNT, step do
          local align = DIR_X[k] * ux + DIR_Z[k] * uz
          if align > 0.0 then
            local val = align * strength
            if val > danger[k] then
              danger[k] = val
            end
          end
        end
      end
    end
  end

  -- 2. 非目标冰封静态刚体避障（< 3.5m，覆盖 ±45° 方向槽，并按 orbitSign 打破 0° 严格对称抵消）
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
        local span = max(0.5, avoidDist - (ob.radius or Config.ICE_BLOCK_RADIUS))
        local strength = clamp((avoidDist - od) / span, 0.25, 1.0)
        for k = 1, SLOT_COUNT, step do
          local align = DIR_X[k] * ux + DIR_Z[k] * uz
          if align >= 0.65 then
            -- 对与偏好绕行侧相反的方向略微提高危险值，防止障碍正对目标轴线时左右净分抵消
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

  -- 3. 竞技场空气墙防贴边（|x/z| > 175m 起平滑排斥，192m 达 1.0）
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
end

-- 防卡死监测（Anti-Stuck）：非眩晕移动下每 1.0s 位移 < 0.45m 触发 0.8s ±105° 偏转，第 2 次附加跳跃
local function apply_anti_stuck(aiState, sx, sz, mx, mz, now, rng, outMove)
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
      local sign = (rng and rng.nextInt(0, 1) == 0) and 1.0 or -1.0
      local ex, ez = rotate_xz(mx, mz, sign * AiConfig.STUCK_ESCAPE_ANGLE_RAD)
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

---根据当前意图与局部感知合成归一化移动方向，原地写入 outMove 并返回
function AiSteering.compute_move_vector(bot, intent, perception, aiState, tier, lodLevel, rng, now, steerBuf, outMove)
  local move = outMove or { moveX = 0.0, moveZ = 0.0, stop = false, wantJump = false }
  move.stop = false
  move.wantJump = false

  local lod = lodLevel or 0
  local sx = perception.selfX or 0.0
  local sz = perception.selfZ or 0.0
  local rBody = (bot and bot.stats and bot.stats.bodyRadius) or Config.BODY_RADIUS

  local rawX, rawZ = compute_desired_direction(bot, intent, perception, aiState, tier, lod, rng, now)
  local desX, desZ, ok = normalize_xz(rawX, rawZ)
  if not ok then
    desX, desZ, ok = normalize_xz(-sx, -sz)
    if not ok then
      desX, desZ = 1.0, 0.0
    end
  end

  -- LOD 2 快速路径：直向目标 + 边界折返，极致节省远景算力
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
    local nx, nz, normOk = normalize_xz(desX, desZ)
    if normOk then
      move.moveX, move.moveZ = nx, nz
    else
      move.moveX, move.moveZ = 1.0, 0.0
    end
    return move
  end

  -- LOD 0 遍历 12 方向（step=1）；LOD 1 仅遍历奇数槽 6 方向（step=2）
  local step = (lod == 1) and 2 or 1
  local interest = steerBuf.interest
  local danger = steerBuf.danger
  for k = 1, SLOT_COUNT, step do
    local dot = DIR_X[k] * desX + DIR_Z[k] * desZ
    interest[k] = dot > 0.0 and dot or 0.0
    danger[k] = 0.0
  end

  apply_danger_fields(danger, step, intent, perception, aiState, sx, sz, rBody)

  local sumX, sumZ = 0.0, 0.0
  local fallbackK = 1
  local fallbackDanger = 1e9
  local fallbackInterest = -1.0
  for k = 1, SLOT_COUNT, step do
    local dVal = danger[k]
    local iVal = interest[k]
    local net = iVal - dVal
    if net > 0.0 then
      sumX = sumX + net * DIR_X[k]
      sumZ = sumZ + net * DIR_Z[k]
    end
    if dVal < fallbackDanger - 1e-6 or (abs(dVal - fallbackDanger) <= 1e-6 and iVal > fallbackInterest) then
      fallbackDanger = dVal
      fallbackInterest = iVal
      fallbackK = k
    end
  end

  local mx, mz, sumOk = normalize_xz(sumX, sumZ)
  if not sumOk then
    mx = DIR_X[fallbackK]
    mz = DIR_Z[fallbackK]
  end

  -- LOD 0 拟人低频相位微操噪声（确定性相位，无 math.random）
  if lod == 0 and tier and (tier.steerNoiseRad or 0.0) > 0.0 then
    local seedMod = ((aiState and aiState.powerBiasSeed) or 1) % 997
    local phase = (now or 0.0) * 1.7 + seedMod * 0.013
    local noiseAngle = sin(phase) * tier.steerNoiseRad
    mx, mz = rotate_xz(mx, mz, noiseAngle)
    local rnx, rnz, rok = normalize_xz(mx, mz)
    if rok then
      mx, mz = rnx, rnz
    end
  end

  -- LOD 0 防卡死监测与脱困偏转
  if lod == 0 and not perception.selfStunned then
    mx, mz = apply_anti_stuck(aiState, sx, sz, mx, mz, now or 0.0, rng, move)
  end

  move.moveX = mx
  move.moveZ = mz
  return move
end

return AiSteering
