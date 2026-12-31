local KernelApi = require("common.kernel.api")
local Config = KernelApi.Config
local SpatialTopology = KernelApi.SpatialTopology
local SpatialGrid = require("server.core.api").SpatialGrid
local StateMatrix = require("server.core.api").StateMatrix
local BladeClash = require("server.combat_arena.blade_clash")
local BodyCombat = require("server.combat_arena.body_combat")
local ClashSolver = require("server.combat_arena.clash_solver")

local Combat = {}

local crosses_combat_slab = SpatialTopology.crosses_combat_slab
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

function Combat.clear_players(combatState, userIds)
  BladeClash.clear_players(combatState.clash, userIds)
  BodyCombat.clear_players(combatState.body, userIds)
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
      local candCount = SpatialGrid.query_box_raw(grid, ax, az, reachMax, neighborCandBuf)
      for bi = 1, candCount do
        local sB = neighborCandBuf[bi]
        local j = sB._snapIdx
        if j > i then
          local by = sB.y or 0
          local dy = ay - by
          if dy < 0 then dy = -dy end
          if dy <= maxHeightDiff then
            local reach = extAEps + pairExtBuf[j]
            local dx = ax - sB.x
            local dz = az - sB.z
            local distSqXZ = dx * dx + dz * dz
            if distSqXZ <= reach * reach then
              local pB = sB.player
              if now == nil or can_interact_in_pvp(pA, pB, now) then
                local crossesSlab = crosses_combat_slab(ay, by)
                if (not crossesSlab) or is_combat_interaction_clear(ax, ay, az, sB.x, by, sB.z, maxHeightDiff) then
                  pairCount = pairCount + 1
                  outA[pairCount] = sA
                  outB[pairCount] = sB
                  outDistSq[pairCount] = distSqXZ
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

function Combat.step_pvp(combatState, snapshots, playerGrid, tick, now, fxEvents, outDamageHits)
  local neighborPairs = collect_neighbor_pairs(snapshots, playerGrid, now)
  if neighborPairs.count == 0 then
    if outDamageHits then
      for i = #outDamageHits, 1, -1 do
        outDamageHits[i] = nil
      end
    end
    return nil, nil, nil
  end
  local clashChanged = BladeClash.step(combatState.clash, neighborPairs, tick, now, fxEvents)
  local damaged, deaths, damageHits = BodyCombat.step(combatState.body, neighborPairs, now, fxEvents, outDamageHits)
  return clashChanged, damaged, deaths, damageHits
end

return Combat
