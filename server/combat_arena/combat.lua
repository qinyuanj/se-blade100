local Config = require("common.kernel.api").Config
local SpatialGrid = require("server.core.api").SpatialGrid
local StateMatrix = require("server.core.api").StateMatrix
local BladeClash = require("server.combat_arena.blade_clash")
local BodyCombat = require("server.combat_arena.body_combat")
local ClashSolver = require("server.combat_arena.clash_solver")

local Combat = {}

local ceil = math.ceil

local GRID_CELL_SIZE = Config.GRID_CELL_SIZE or 20.0
local snap_broad_extent = ClashSolver.snap_broad_extent
local is_invulnerable = StateMatrix.is_invulnerable
local is_protected = StateMatrix.is_protected

local fallbackGrid = SpatialGrid.new()
local neighborCandBuf = {}
local pairExtBuf = {}
local flatPairsBuf = {
  a = {},
  b = {},
  distSq = {},
  count = 0,
}

function Combat.new_state()
  return {
    clash = BladeClash.new_state(),
    body = BodyCombat.new_state(),
  }
end

function Combat.clear_player(combatState, userId)
  if not combatState or not userId then
    return
  end
  BladeClash.clear_player(combatState.clash, userId)
  BodyCombat.clear_player(combatState.body, userId)
end

local function collect_neighbor_pairs(snapshots, prebuiltGrid, now)
  local count = #snapshots
  if count < 2 then
    flatPairsBuf.count = 0
    return flatPairsBuf
  end

  local grid
  if prebuiltGrid and prebuiltGrid.snapCount == count then
    grid = prebuiltGrid
  else
    grid = SpatialGrid.rebuild_snapshots(fallbackGrid, snapshots, count)
  end

  local maxHeightDiff = Config.MAX_HEIGHT_DIFF
  local coordX = grid.coordX
  local coordZ = grid.coordZ
  local outA = flatPairsBuf.a
  local outB = flatPairsBuf.b
  local outDistSq = flatPairsBuf.distSq
  local pairCount = 0

  local maxExt = 0.0
  for i = 1, count do
    local ext = snap_broad_extent(snapshots[i])
    pairExtBuf[i] = ext
    if ext > maxExt then
      maxExt = ext
    end
  end

  for i = 1, count do
    local sA = snapshots[i]
    local pA = sA.player
    local invA = now ~= nil and is_invulnerable(pA, now)
    local skipA = now ~= nil and not invA and is_protected(pA, now)
    if not skipA then
      local ax = sA.x
      local ay = sA.y or 0
      local az = sA.z
      local extAEps = pairExtBuf[i] + 1e-6
      local reachMax = extAEps + maxExt
      local ring = (reachMax > GRID_CELL_SIZE) and ceil(reachMax / GRID_CELL_SIZE) or 1
      local candCount = SpatialGrid.query_ring_raw(grid, coordX[i], coordZ[i], ring, neighborCandBuf)
      for bi = 1, candCount do
        local sB = neighborCandBuf[bi]
        local j = sB._snapIdx
        if j > i then
          local pB = sB.player
          local invB = now ~= nil and is_invulnerable(pB, now)
          local skipPair = (invA and invB) or (now ~= nil and not invB and is_protected(pB, now))
          if not skipPair then
            local dy = ay - (sB.y or 0)
            if dy < 0 then dy = -dy end
            if dy <= maxHeightDiff then
              local reach = extAEps + pairExtBuf[j]
              local dx = ax - sB.x
              local dz = az - sB.z
              local d2 = dx * dx + dz * dz
              if d2 <= reach * reach then
                pairCount = pairCount + 1
                outA[pairCount] = sA
                outB[pairCount] = sB
                outDistSq[pairCount] = d2
              end
            end
          end
        end
      end
    end
  end

  flatPairsBuf.count = pairCount
  return flatPairsBuf
end

---执行单帧 PvP 判定：宽相近邻筛选 → 拼刀结算 → 本体受击与同归于尽判定。
function Combat.step_pvp(combatState, snapshots, playerGrid, tick, now, fxEvents)
  local neighborPairs = collect_neighbor_pairs(snapshots, playerGrid, now)
  if neighborPairs.count == 0 then
    return nil, nil, nil
  end
  local clashChanged = BladeClash.step(combatState.clash, neighborPairs, tick, now, fxEvents)
  local damaged, deaths = BodyCombat.step(combatState.body, neighborPairs, now, fxEvents)
  return clashChanged, damaged, deaths
end

return Combat
