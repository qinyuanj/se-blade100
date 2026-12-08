-- 批量撒点纯逻辑：预设构成、棋盘格与软约束落点（零引擎依赖，便于离线单测）
local Config = require("common.blade100.config")
local Geometry = require("common.blade100.geometry")
local Rng = require("server.blade100.domain.rng")

local BatchSpawn = {}

---按预设（含 mixed）构建本批假人预设序列，混合档用确定性洗牌打散
---混合档按 60% 普通 / 20% 木桩 / 20% 满配，两成桶向下取整，余数归普通
function BatchSpawn.build_presets(preset, count, rng)
  local out = {}
  if preset ~= "mixed" then
    for i = 1, count do
      out[i] = preset
    end
    return out
  end

  local mix = Config.GM_BATCH_MIX
  local nZero = math.floor(count * (mix.zero_blade or 0.0))
  local nMaxed = math.floor(count * (mix.maxed or 0.0))
  local nNormal = math.max(0, count - nZero - nMaxed)
  for _ = 1, nNormal do
    out[#out + 1] = "normal"
  end
  for _ = 1, nZero do
    out[#out + 1] = "zero_blade"
  end
  for _ = 1, nMaxed do
    out[#out + 1] = "maxed"
  end
  return Rng.shuffle(out, rng)
end

---构建覆盖安全区的正方形棋盘格（格中心 + 格边长）
function BatchSpawn.build_grid(count)
  local n = math.max(1, math.ceil(math.sqrt(count)))
  local extent = Config.SAFE_HALF_EXTENT
  local cellSize = (extent * 2.0) / n
  local cells = {}
  for ix = 0, n - 1 do
    for iz = 0, n - 1 do
      cells[#cells + 1] = {
        x = -extent + cellSize * (ix + 0.5),
        z = -extent + cellSize * (iz + 0.5),
        size = cellSize,
      }
    end
  end
  return cells
end

local function is_far_enough(x, z, list, minDist)
  local minSq = minDist * minDist
  for _, pos in ipairs(list) do
    if Geometry.xz_distance_sq(x, z, pos.x, pos.z) < minSq then
      return false
    end
  end
  return true
end

local function inside_exclusion_zone(x, z, zones, scale)
  for _, zone in ipairs(zones) do
    local r = zone.r * scale
    if Geometry.xz_distance_sq(x, z, zone.x, zone.z) < r * r then
      return true
    end
  end
  return false
end

---软约束逐级放宽：间距 6→4→2，再放弃禁区，最后允许同格微偏移；每级整盘扫一遍
local function build_phases()
  local tiers = Config.GM_BATCH_DUMMY_MIN_DIST_TIERS
  return {
    { dist = tiers[1], zoneScale = 1.0 },
    { dist = tiers[2], zoneScale = 1.0 },
    { dist = tiers[3], zoneScale = 0.5 },
    { dist = tiers[3], zoneScale = 0.0 },
    { dist = 0.0, zoneScale = 0.0 },
  }
end

---按棋盘格落点；onCreate(x, z, preset) 负责真正创建假人并返回
---{ zoneRadius = number|nil }（满配假人返回禁区半径），创建失败返回 nil
---@return integer spawned 实际落点数
function BatchSpawn.place(opts)
  local count = opts.count
  local rng = opts.rng
  local presets = opts.presets
  local playerPositions = opts.playerPositions or {}
  local exclusionZones = opts.exclusionZones or {}
  local playerMinDist = opts.playerMinDist or Config.GM_BATCH_PLAYER_MIN_DIST
  local jitterBase = opts.jitter or Config.GM_BATCH_CELL_JITTER

  local cells = opts.cells or BatchSpawn.build_grid(count)
  Rng.shuffle(cells, rng)

  local placed = {}
  local spawned = 0
  local phases = build_phases()

  for phaseIdx, phase in ipairs(phases) do
    if spawned >= count then
      break
    end
    for _, cell in ipairs(cells) do
      if spawned >= count then
        break
      end
      local jitter = cell.size * jitterBase * (1.0 + (phaseIdx - 1) * 0.5)
      local cx = cell.x + (rng.nextFloat() - 0.5) * jitter
      local cz = cell.z + (rng.nextFloat() - 0.5) * jitter
      cx, cz = Geometry.clamp_to_safe_zone(cx, cz)
      local okPlayer = is_far_enough(cx, cz, playerPositions, playerMinDist)
      local okDummy = is_far_enough(cx, cz, placed, phase.dist)
      local okZone = not inside_exclusion_zone(cx, cz, exclusionZones, phase.zoneScale)
      if okPlayer and okDummy and okZone then
        local dummyPreset = presets[spawned + 1] or "normal"
        local created = opts.onCreate(cx, cz, dummyPreset)
        if created ~= nil then
          spawned = spawned + 1
          placed[#placed + 1] = { x = cx, z = cz }
          if created.zoneRadius then
            exclusionZones[#exclusionZones + 1] = {
              x = cx,
              z = cz,
              r = created.zoneRadius,
            }
          end
        end
      end
    end
  end

  return spawned
end

return BatchSpawn
