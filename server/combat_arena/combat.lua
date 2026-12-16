local KernelApi = require("common.kernel.api")
local Config = KernelApi.Config
local SpatialTopology = KernelApi.SpatialTopology
local SpatialGrid = require("server.core.api").SpatialGrid
local StateMatrix = require("server.core.api").StateMatrix
local BladeClash = require("server.combat_arena.blade_clash")
local BodyCombat = require("server.combat_arena.body_combat")
local ClashSolver = require("server.combat_arena.clash_solver")

local Combat = {}

local ceil = math.ceil

local GRID_CELL_SIZE = Config.GRID_CELL_SIZE or 20.0
local L1_SLAB_LOW = SpatialTopology.L1_Y - SpatialTopology.SLAB_THICKNESS - 0.05
local L1_SLAB_HIGH = SpatialTopology.L1_Y - 0.25
local L2_SLAB_LOW = SpatialTopology.L2_Y - SpatialTopology.SLAB_THICKNESS - 0.05
local L2_SLAB_HIGH = SpatialTopology.L2_Y - 0.25
local is_combat_interaction_clear = SpatialTopology.is_combat_interaction_clear
local snap_broad_extent = ClashSolver.snap_broad_extent
local can_attack_others = StateMatrix.can_attack_others
local can_interact_in_pvp = StateMatrix.can_interact_in_pvp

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
    local skipA = now ~= nil and not can_attack_others(pA, now)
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
          if now == nil or can_interact_in_pvp(pA, pB, now) then
            local by = sB.y or 0
            local dy = ay - by
            if dy < 0 then dy = -dy end
            if dy <= maxHeightDiff then
              local reach = extAEps + pairExtBuf[j]
              local dx = ax - sB.x
              local dz = az - sB.z
              local d2 = dx * dx + dz * dz
              if d2 <= reach * reach then
                local loY = ay < by and ay or by
                local hiY = ay > by and ay or by
                local crossesSlab = (loY < L1_SLAB_LOW and hiY >= L1_SLAB_HIGH)
                  or (loY < L2_SLAB_LOW and hiY >= L2_SLAB_HIGH)
                if (not crossesSlab) or is_combat_interaction_clear(ax, ay, az, sB.x, by, sB.z, maxHeightDiff) then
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
  end

  flatPairsBuf.count = pairCount
  return flatPairsBuf
end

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
