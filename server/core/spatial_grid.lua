local Config = require("common.kernel.api").Config

local SpatialGrid = {}

local floor = math.floor
local abs = math.abs
local max = math.max

local GRID_SIZE = Config.GRID_SIZE
local MAX_IDX = GRID_SIZE - 1
local HALF_EXTENT = Config.ARENA_HALF_EXTENT
local INV_CELL = 1.0 / Config.GRID_CELL_SIZE

SpatialGrid.GRID_SIZE = GRID_SIZE

function SpatialGrid.cell_coords(x, z)
  local cx = floor((x + HALF_EXTENT) * INV_CELL)
  local cz = floor((z + HALF_EXTENT) * INV_CELL)
  if cx < 0 then cx = 0 elseif cx > MAX_IDX then cx = MAX_IDX end
  if cz < 0 then cz = 0 elseif cz > MAX_IDX then cz = MAX_IDX end
  return cx, cz
end

function SpatialGrid.cell_key(cx, cz)
  return cx * GRID_SIZE + cz
end

function SpatialGrid.cell_bounds(x, z, radius)
  local r = radius or 0.0
  if r < 0.0 then
    r = 0.0
  end
  local xMin = floor((x - r + HALF_EXTENT) * INV_CELL)
  local xMax = floor((x + r + HALF_EXTENT) * INV_CELL)
  local zMin = floor((z - r + HALF_EXTENT) * INV_CELL)
  local zMax = floor((z + r + HALF_EXTENT) * INV_CELL)
  if xMin < 0 then xMin = 0 elseif xMin > MAX_IDX then xMin = MAX_IDX end
  if xMax < 0 then xMax = 0 elseif xMax > MAX_IDX then xMax = MAX_IDX end
  if zMin < 0 then zMin = 0 elseif zMin > MAX_IDX then zMin = MAX_IDX end
  if zMax < 0 then zMax = 0 elseif zMax > MAX_IDX then zMax = MAX_IDX end
  return xMin, xMax, zMin, zMax
end

function SpatialGrid.ring_bounds(cx, cz, ring)
  local r = ring or 1
  local xMin = cx - r
  local xMax = cx + r
  local zMin = cz - r
  local zMax = cz + r
  if xMin < 0 then xMin = 0 end
  if xMax > MAX_IDX then xMax = MAX_IDX end
  if zMin < 0 then zMin = 0 end
  if zMax > MAX_IDX then zMax = MAX_IDX end
  return xMin, xMax, zMin, zMax
end

function SpatialGrid.new()
  return {
    cells = {},
    lens = {},
    usedKeys = {},
    usedCount = 0,
    coordX = {},
    coordZ = {},
    snapCount = 0,
    maxROut = 0.0,
  }
end

---向增量空间网格 O(1) 插入实体（要求实体含 .x / .z，在实体上记录 _gridKey / _gridIdx）
function SpatialGrid.add(grid, item)
  if not grid or not item then
    return
  end
  local cx = floor((item.x + HALF_EXTENT) * INV_CELL)
  local cz = floor((item.z + HALF_EXTENT) * INV_CELL)
  if cx < 0 then cx = 0 elseif cx > MAX_IDX then cx = MAX_IDX end
  if cz < 0 then cz = 0 elseif cz > MAX_IDX then cz = MAX_IDX end
  local key = cx * GRID_SIZE + cz
  local cells = grid.cells
  local bucket = cells[key]
  if not bucket then
    bucket = {}
    cells[key] = bucket
  end
  local lens = grid.lens
  local len = (lens[key] or 0) + 1
  bucket[len] = item
  lens[key] = len
  item._gridKey = key
  item._gridIdx = len
end

function SpatialGrid.remove(grid, item)
  if not grid or not item or item._gridKey == nil then
    return
  end
  local key = item._gridKey
  local idx = item._gridIdx
  local bucket = grid.cells[key]
  local lens = grid.lens
  local len = lens[key] or 0
  if bucket and idx and idx >= 1 and idx <= len then
    local last = bucket[len]
    if idx ~= len then
      bucket[idx] = last
      if last then
        last._gridIdx = idx
      end
    end
    bucket[len] = nil
    lens[key] = len - 1
  end
  item._gridKey = nil
  item._gridIdx = nil
end

function SpatialGrid.relocate(grid, item)
  if not grid or not item then
    return false
  end
  local cx, cz = SpatialGrid.cell_coords(item.x, item.z)
  local newKey = cx * GRID_SIZE + cz
  if item._gridKey == newKey then
    return false
  end
  if item._gridKey ~= nil then
    SpatialGrid.remove(grid, item)
  end
  SpatialGrid.add(grid, item)
  return true
end

---每帧零分配重建快照空间网格（复用上帧桶表，写入 snap._snapIdx / coordX / coordZ / maxROut / snapCount）
function SpatialGrid.rebuild_snapshots(grid, snapshots, snapCount)
  local usedKeys = grid.usedKeys
  local lens = grid.lens
  local cells = grid.cells
  for i = 1, grid.usedCount do
    lens[usedKeys[i]] = 0
  end

  local usedCount = 0
  local maxROut = 0.0
  local count = snapCount or #snapshots
  local coordX = grid.coordX
  local coordZ = grid.coordZ

  for i = 1, count do
    local snap = snapshots[i]
    snap._snapIdx = i
    local rOut = snap.rOut or 0.0
    if rOut > maxROut then
      maxROut = rOut
    end
    local cx = floor((snap.x + HALF_EXTENT) * INV_CELL)
    local cz = floor((snap.z + HALF_EXTENT) * INV_CELL)
    if cx < 0 then cx = 0 elseif cx > MAX_IDX then cx = MAX_IDX end
    if cz < 0 then cz = 0 elseif cz > MAX_IDX then cz = MAX_IDX end
    coordX[i] = cx
    coordZ[i] = cz
    local key = cx * GRID_SIZE + cz
    local len = lens[key] or 0
    if len == 0 then
      usedCount = usedCount + 1
      usedKeys[usedCount] = key
    end
    local bucket = cells[key]
    if not bucket then
      bucket = {}
      cells[key] = bucket
    end
    len = len + 1
    bucket[len] = snap
    lens[key] = len
  end

  grid.usedCount = usedCount
  grid.maxROut = maxROut
  grid.snapCount = count
  return grid
end

function SpatialGrid.relocate_snapshot(grid, snap)
  if not grid or not snap or not snap._snapIdx then
    return false
  end
  local idx = snap._snapIdx
  local coordX = grid.coordX
  local coordZ = grid.coordZ
  local oldCx = coordX and coordX[idx]
  local oldCz = coordZ and coordZ[idx]
  local newCx, newCz = SpatialGrid.cell_coords(snap.x, snap.z)
  if oldCx == newCx and oldCz == newCz then
    return false
  end

  local cells = grid.cells
  local lens = grid.lens
  if oldCx ~= nil and oldCz ~= nil then
    local oldKey = oldCx * GRID_SIZE + oldCz
    local oldBucket = cells[oldKey]
    local oldLen = lens[oldKey] or 0
    if oldBucket and oldLen > 0 then
      for i = 1, oldLen do
        if oldBucket[i] == snap then
          oldBucket[i] = oldBucket[oldLen]
          oldBucket[oldLen] = nil
          lens[oldKey] = oldLen - 1
          break
        end
      end
    end
  end

  local newKey = newCx * GRID_SIZE + newCz
  local newLen = lens[newKey] or 0
  if newLen == 0 then
    local uc = (grid.usedCount or 0) + 1
    grid.usedCount = uc
    grid.usedKeys[uc] = newKey
  end
  local newBucket = cells[newKey]
  if not newBucket then
    newBucket = {}
    cells[newKey] = newBucket
  end
  newLen = newLen + 1
  newBucket[newLen] = snap
  lens[newKey] = newLen
  coordX[idx] = newCx
  coordZ[idx] = newCz
  return true
end

function SpatialGrid.has_any_in_radius(grid, x, z, radius)
  if not grid or not grid.lens then
    return false
  end
  local xMin, xMax, zMin, zMax = SpatialGrid.cell_bounds(x, z, radius)
  local lens = grid.lens
  for gx = xMin, xMax do
    local rowBase = gx * GRID_SIZE
    for gz = zMin, zMax do
      local len = lens[rowBase + gz]
      if len and len > 0 then
        return true
      end
    end
  end
  return false
end

---热路径零分配：收集半径包围盒所覆盖桶内的全部候选元素写入 outList[1..count]（不清尾，由返回值 count 界定）
function SpatialGrid.query_box_raw(grid, x, z, radius, outList)
  if not grid or not grid.cells or not grid.lens then
    return 0
  end
  local xMin, xMax, zMin, zMax = SpatialGrid.cell_bounds(x, z, radius)
  local cells = grid.cells
  local lens = grid.lens
  local n = 0
  for gx = xMin, xMax do
    local rowBase = gx * GRID_SIZE
    for gz = zMin, zMax do
      local key = rowBase + gz
      local len = lens[key]
      if len and len > 0 then
        local bucket = cells[key]
        for i = 1, len do
          local item = bucket[i]
          if item ~= nil then
            n = n + 1
            outList[n] = item
          end
        end
      end
    end
  end
  return n
end

---热路径零分配：收集 (cx, cz) 周围 ring 圈桶内的全部元素写入 outList[1..count]；outerOnly 为 true 时仅扫外环（ring > 1）
function SpatialGrid.query_ring_raw(grid, cx, cz, ring, outList, outerOnly)
  if not grid or not grid.cells or not grid.lens then
    return 0
  end
  local r = ring or 1
  local xMin, xMax, zMin, zMax = SpatialGrid.ring_bounds(cx, cz, r)
  local cells = grid.cells
  local lens = grid.lens
  local skipInner = outerOnly == true and r > 1
  local n = 0
  for gx = xMin, xMax do
    local rowBase = gx * GRID_SIZE
    local gxOuter = skipInner and (abs(gx - cx) == r)
    for gz = zMin, zMax do
      if (not skipInner) or gxOuter or abs(gz - cz) == r then
        local key = rowBase + gz
        local len = lens[key]
        if len and len > 0 then
          local bucket = cells[key]
          for i = 1, len do
            local item = bucket[i]
            if item ~= nil then
              n = n + 1
              outList[n] = item
            end
          end
        end
      end
    end
  end
  return n
end

function SpatialGrid.query_radius(grid, x, z, radius, outList)
  local out = outList or {}
  local n = 0
  if not grid or not grid.cells or not grid.lens then
    for i = 1, #out do
      out[i] = nil
    end
    return out, 0
  end
  local r = max(0.0, radius or 0.0)
  local rSq = r * r + 1e-9
  local xMin, xMax, zMin, zMax = SpatialGrid.cell_bounds(x, z, r)
  local cells = grid.cells
  local lens = grid.lens
  for gx = xMin, xMax do
    local rowBase = gx * GRID_SIZE
    for gz = zMin, zMax do
      local key = rowBase + gz
      local len = lens[key]
      if len and len > 0 then
        local bucket = cells[key]
        for i = 1, len do
          local item = bucket[i]
          if item ~= nil then
            local dx = item.x - x
            local dz = item.z - z
            if dx * dx + dz * dz <= rSq then
              n = n + 1
              out[n] = item
            end
          end
        end
      end
    end
  end
  for i = n + 1, #out do
    out[i] = nil
  end
  return out, n
end

return SpatialGrid
