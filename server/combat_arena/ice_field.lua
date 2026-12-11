local Kernel = require("common.kernel.api")
local Config = Kernel.Config
local Geometry = Kernel.Geometry
local SpatialGrid = require("server.core.api").SpatialGrid
local Spawner = require("server.combat_arena.spawner")

local IceField = {}

local TIME_EPS = 1e-9
local iceCombatCandBuf = {}

local function find_earliest_ice_hit(snap, ice)
  if not Geometry.height_diff_ok(snap.y, ice.y) then
    return nil
  end
  local reach = snap.rOut + Config.ICE_BLOCK_RADIUS + 1e-6
  if math.abs(snap.x - ice.x) > reach or math.abs(snap.z - ice.z) > reach then
    return nil
  end
  local player = snap.player
  return Geometry.swept_blades_circle_earliest_hit(
    snap.x, snap.z, snap.rIn, snap.rOut,
    snap.thetaPrev, snap.dTheta,
    player.blades, player.stats.bladeCount,
    ice.x, ice.z, Config.ICE_BLOCK_RADIUS
  )
end

local function compare_ice_hits(a, b)
  if a.uKey ~= b.uKey then
    return a.uKey < b.uKey
  end
  return tostring(a.userId) < tostring(b.userId)
end

function IceField.new()
  return {
    blocks = {},
    count = 0,
    grid = SpatialGrid.new(),
    nextId = 0,
    refillTicks = 0,
    hitCooldowns = {},
  }
end

function IceField.clear_player(field, userId)
  if not field or not userId then
    return
  end
  for _, cdMap in pairs(field.hitCooldowns) do
    cdMap[userId] = nil
  end
end

function IceField.spawn_gm_ice(field, kind, sx, sy, sz, rand)
  local maxHp = (kind == Config.ICE_KIND.RARE) and Config.ICE_RARE_HP or Config.ICE_NORMAL_HP
  local reward = Spawner.roll_ice_drop(kind, rand)
  field.nextId = field.nextId + 1
  local id = "gm_ice_" .. tostring(field.nextId)
  local block = {
    id = id,
    kind = kind,
    x = sx,
    y = sy,
    z = sz,
    hp = maxHp,
    maxHp = maxHp,
    rewardKind = reward.kind,
    rewardId = reward.id,
    rewardType = reward.type,
    gmSpawned = true,
  }
  field.blocks[id] = block
  field.count = field.count + 1
  SpatialGrid.add(field.grid, block)
  return block
end

function IceField.clear_gm_ice(field, onRemoved)
  local iceIds = {}
  for id, ice in pairs(field.blocks) do
    if ice.gmSpawned then
      iceIds[#iceIds + 1] = id
    end
  end
  for _, id in ipairs(iceIds) do
    local ice = field.blocks[id]
    field.blocks[id] = nil
    field.count = math.max(0, field.count - 1)
    SpatialGrid.remove(field.grid, ice)
    field.hitCooldowns[id] = nil
    if onRemoved then
      onRemoved(id, ice)
    end
  end
  return #iceIds
end

function IceField.refill(field, target, alivePositions, rand, onSpawn)
  local quota = Spawner.refill_quota(field.count, target)
  if quota <= 0 then
    return 0
  end
  local spawned = 0
  local poiBudget = math.max(1, math.ceil(quota * 0.45))
  local poiSpawned = 0
  for _ = 1, quota do
    local ix, iy, iz, anchor = nil, nil, nil, nil
    if poiSpawned < poiBudget then
      ix, iy, iz, anchor = Spawner.pick_poi_ice_anchor(field.blocks, alivePositions, rand)
      if ix ~= nil then
        poiSpawned = poiSpawned + 1
      end
    end
    if ix == nil then
      ix, iy, iz = Spawner.pick_ice_position(field.blocks, alivePositions, rand)
    end
    if ix == nil then
      ix, iy, iz, anchor = Spawner.pick_poi_ice_anchor(field.blocks, alivePositions, rand)
    end
    if ix ~= nil then
      local kind = Spawner.roll_ice_kind(rand, anchor)
      local reward = Spawner.roll_ice_drop(kind, rand, anchor)
      local maxHp = (kind == Config.ICE_KIND.RARE) and Config.ICE_RARE_HP or Config.ICE_NORMAL_HP
      field.nextId = field.nextId + 1
      local id = "ice_" .. tostring(field.nextId)
      local block = {
        id = id,
        kind = kind,
        x = ix,
        y = iy,
        z = iz,
        hp = maxHp,
        maxHp = maxHp,
        rewardKind = reward.kind,
        rewardId = reward.id,
        rewardType = reward.type,
      }
      field.blocks[id] = block
      field.count = field.count + 1
      SpatialGrid.add(field.grid, block)
      if onSpawn then
        onSpawn(block)
      end
      spawned = spawned + 1
    end
  end
  return spawned
end

function IceField.tick_refill(field)
  field.refillTicks = field.refillTicks + 1
  if field.refillTicks < Config.ICE_REFILL_TICKS then
    return false
  end
  field.refillTicks = 0
  return true
end

function IceField.step_refill(field, target, alivePositionsOrFn, rand, onSpawn)
  if not IceField.tick_refill(field) then
    return 0, false
  end
  local alivePositions = type(alivePositionsOrFn) == "function" and alivePositionsOrFn() or alivePositionsOrFn
  return IceField.refill(field, target, alivePositions, rand, onSpawn), true
end

function IceField.step_combat(field, snapshots, playerGrid, now, onHit, userCtx)
  if (field.count or 0) <= 0 then
    return
  end
  if not snapshots or #snapshots == 0 then
    return
  end

  local grid = playerGrid
  if not grid then
    grid = SpatialGrid.rebuild_snapshots(SpatialGrid.new(), snapshots)
  end

  local iceReachMax = grid.maxROut + Config.ICE_BLOCK_RADIUS + 1e-6
  local cooldowns = field.hitCooldowns
  local iceCd = Config.ICE_HIT_COOLDOWN

  local candidateIds = nil
  for id, ice in pairs(field.blocks) do
    if ice and ice.hp > 0 and SpatialGrid.has_any_in_radius(grid, ice.x, ice.z, iceReachMax) then
      if not candidateIds then
        candidateIds = { id }
      else
        candidateIds[#candidateIds + 1] = id
      end
    end
  end

  if not candidateIds then
    return
  end
  if #candidateIds > 1 then
    table.sort(candidateIds)
  end

  for ci = 1, #candidateIds do
    local iceId = candidateIds[ci]
    local ice = field.blocks[iceId]
    if ice and ice.hp > 0 then
      local curReachMax = grid.maxROut + Config.ICE_BLOCK_RADIUS + 1e-6
      local candCount = SpatialGrid.query_box_raw(grid, ice.x, ice.z, curReachMax, iceCombatCandBuf)
      local cdMap = cooldowns[iceId]
      local hits = nil
      for bi = 1, candCount do
        local snap = iceCombatCandBuf[bi]
        local lastHit = cdMap and cdMap[snap.userId]
        if not lastHit or (now + TIME_EPS) >= (lastHit + iceCd) then
          local uHit = find_earliest_ice_hit(snap, ice)
          if uHit ~= nil then
            if not hits then
              hits = {}
            end
            hits[#hits + 1] = {
              player = snap.player,
              userId = snap.userId,
              uHit = uHit,
              uKey = math.floor(uHit * 1e9 + 0.5),
            }
          end
        end
      end

      if hits then
        if #hits > 1 then
          table.sort(hits, compare_ice_hits)
        end
        for hi = 1, #hits do
          local hit = hits[hi]
          local hitCdMap = cooldowns[iceId]
          if not hitCdMap then
            hitCdMap = {}
            cooldowns[iceId] = hitCdMap
          end
          hitCdMap[hit.userId] = now

          local dmg = hit.player.stats.bladeMaxDur
          ice.hp = ice.hp - dmg
          local broken = ice.hp <= 0
          if broken then
            field.blocks[iceId] = nil
            field.count = math.max(0, field.count - 1)
            SpatialGrid.remove(field.grid, ice)
            cooldowns[iceId] = nil
          end

          if onHit then
            onHit(iceId, ice, hit, dmg, broken, userCtx)
          end
          if broken then
            break
          end
        end
      end
    end
  end
end

return IceField
