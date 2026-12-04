-- 安全区随机采样与防贴脸空降选点（R-040, R-041）
local Config = require("common.blade100.config")
local Geometry = require("common.blade100.geometry")

local Spawner = {}

local function sample_safe_xz(randFn)
  local extent = Config.SAFE_HALF_EXTENT
  local span = extent * 2.0
  local rx = math.max(0.0, math.min(1.0, randFn()))
  local rz = math.max(0.0, math.min(1.0, randFn()))
  local x = -extent + rx * span
  local z = -extent + rz * span
  return x, z
end

local function nearest_enemy_dist_sq(x, z, alivePositions)
  local minD2 = nil
  for _, pos in ipairs(alivePositions) do
    local d2 = Geometry.xz_distance_sq(x, z, pos.x, pos.z)
    if minD2 == nil or d2 < minD2 then
      minD2 = d2
    end
  end
  return minD2
end

---从安全区 [-185, 185]^2 选取防贴脸出生坐标
function Spawner.pick_spawn_position(alivePositions, randFn)
  local y = Config.SPAWN_DEFAULT_Y
  if not alivePositions or #alivePositions == 0 then
    local x, z = sample_safe_xz(randFn)
    return x, y, z
  end

  local safeThresholdSq = Config.SPAWN_SAFE_MIN_DIST * Config.SPAWN_SAFE_MIN_DIST
  local bestX, bestZ = nil, nil
  local bestDistSq = -1

  for i = 1, Config.SPAWN_SAMPLE_COUNT do
    local cx, cz = sample_safe_xz(randFn)
    local d2 = nearest_enemy_dist_sq(cx, cz, alivePositions) or 0
    if i == 1 and d2 >= safeThresholdSq then
      return cx, y, cz
    end
    if d2 > bestDistSq then
      bestDistSq = d2
      bestX = cx
      bestZ = cz
    end
  end

  return bestX, y, bestZ
end

return Spawner
