local Config = require("common.kernel.api").Config
local SpatialTopology = require("common.kernel.api").SpatialTopology
local Combat = require("server.combat_arena.combat")
local LootDrop = require("server.combat_arena.loot_drop")
local Spawner = require("server.combat_arena.spawner")

local Arena = {}
Arena.__index = Arena

function Arena.new()
  local self = setmetatable({}, Arena)
  self._combatState = Combat.new_state()
  self._lootWorld = LootDrop.new_world()
  return self
end

function Arena:has_drops()
  return (self._lootWorld.count or 0) > 0
end

function Arena:get_drop_count()
  return self._lootWorld.count or 0
end

function Arena:get_drop_view()
  return self._lootWorld.drops, self._lootWorld.grid
end

function Arena:clear_player(userId)
  Combat.clear_player(self._combatState, userId)
end

function Arena:step_pvp(snapshots, playerGrid, tick, now, fxEvents)
  return Combat.step_pvp(self._combatState, snapshots, playerGrid, tick, now, fxEvents)
end

function Arena:spawn_drop(spec, now)
  return LootDrop.spawn(self._lootWorld, spec, now)
end

function Arena:remove_drop(dropId)
  return LootDrop.remove(self._lootWorld, dropId)
end

function Arena:collect_drop_ids(predicate)
  local ids = {}
  for id, drop in pairs(self._lootWorld.drops) do
    if not predicate or predicate(drop) then
      ids[#ids + 1] = id
    end
  end
  return ids
end

function Arena:expire_drops(now, onRemoved)
  if (self._lootWorld.count or 0) <= 0 then
    return
  end
  LootDrop.step_expire(self._lootWorld, now, onRemoved)
end

function Arena:step_pickups(grid, now, onPickup)
  if (self._lootWorld.count or 0) <= 0 then
    return
  end
  local candidateIds = nil
  for id, drop in pairs(self._lootWorld.drops) do
    if LootDrop.is_pickable(drop, now) then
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
  for i = 1, #candidateIds do
    local dropId = candidateIds[i]
    local drop = self._lootWorld.drops[dropId]
    if drop then
      local pickerSnap = LootDrop.find_body_picker(grid, drop, now)
      if pickerSnap then
        onPickup(dropId, drop, pickerSnap)
      end
    end
  end
end

function Arena:build_kill_drop_specs(victim, x, y, z, rand, opts)
  if not victim or not victim.runStats then
    return nil
  end
  local rolled = LootDrop.roll_kill_drops(victim.runStats, rand, Config.KILL_DROP_MAX_COUNT)
  local n = #rolled
  local fromDummy = opts and opts.fromDummy == true or false
  local isShutdown = opts and opts.shutdown == true and not fromDummy
  if isShutdown then
    for _ = 1, Config.SHUTDOWN_EXTRA_DROP_COUNT do
      local upgradeType, rewardId = LootDrop.roll_random_upgrade(rand)
      n = n + 1
      rolled[n] = { kind = "upgrade", id = rewardId, type = upgradeType }
    end
  end
  if n == 0 then
    return nil
  end
  local oy = (y ~= nil) and y or SpatialTopology.L0_Y
  local spots = LootDrop.compute_kill_scatter(x, z, n, rand, oy)
  local specs = {}
  for i = 1, n do
    local item = rolled[i]
    local spot = spots[i]
    specs[i] = {
      source = "kill",
      rewardKind = item.kind,
      rewardId = item.id,
      rewardType = item.type,
      originX = x,
      originZ = z,
      x = spot.x,
      y = oy,
      z = spot.z,
      pickupLockSec = Config.KILL_PICKUP_LOCK_SEC,
      ttlSec = Config.DROP_TTL_SEC,
      fromDummy = fromDummy,
      victimId = victim.userId,
    }
  end
  return specs
end

function Arena:build_ice_drop_spec(iceId, ice, rand)
  local rewardKind = ice.rewardKind
  local rewardId = ice.rewardId
  local rewardType = ice.rewardType
  if not rewardKind or not rewardId then
    local fallback = Spawner.roll_ice_drop(ice.kind, rand)
    rewardKind = fallback.kind
    rewardId = fallback.id
    rewardType = fallback.type
  end
  local oy = (ice.y ~= nil) and ice.y or SpatialTopology.L0_Y
  local dx, dz = LootDrop.compute_ice_scatter(ice.x, ice.z, rand, oy)
  return {
    source = "ice",
    rewardKind = rewardKind,
    rewardId = rewardId,
    rewardType = rewardType,
    originX = ice.x,
    originZ = ice.z,
    x = dx,
    y = oy,
    z = dz,
    pickupLockSec = Config.ICE_PICKUP_LOCK_SEC,
    ttlSec = Config.DROP_TTL_SEC,
    iceId = iceId,
  }
end

function Arena:build_gm_drop_spec(sx, sy, sz, rand)
  local upgradeType, rewardId = LootDrop.roll_random_upgrade(rand)
  return {
    source = "gm",
    rewardKind = "upgrade",
    rewardId = rewardId,
    rewardType = upgradeType,
    originX = sx,
    originZ = sz,
    x = sx,
    y = sy or Config.SPAWN_DEFAULT_Y,
    z = sz,
    pickupLockSec = 0.0,
    ttlSec = Config.DROP_TTL_SEC,
    gmSpawned = true,
  }
end

function Arena:target_ice_count(playerCount)
  return Spawner.target_ice_count(playerCount)
end

function Arena:pick_spawn_position(aliveOthers, rand)
  return Spawner.pick_spawn_position(aliveOthers, rand)
end

function Arena:roll_ice_drop(kind, rand)
  return Spawner.roll_ice_drop(kind, rand)
end

function Arena:refill_ice(iceBlocks, iceBlockCount, target, alivePositions, rand, onSpawn)
  local quota = Spawner.refill_quota(iceBlockCount, target)
  if quota <= 0 then
    return 0
  end
  local spawned = 0
  local poiBudget = math.max(1, math.ceil(quota * 0.45))
  local poiSpawned = 0
  for _ = 1, quota do
    local ix, iy, iz, anchor = nil, nil, nil, nil
    if poiSpawned < poiBudget then
      ix, iy, iz, anchor = Spawner.pick_poi_ice_anchor(iceBlocks, alivePositions, rand)
      if ix ~= nil then
        poiSpawned = poiSpawned + 1
      end
    end
    if ix == nil then
      ix, iy, iz = Spawner.pick_ice_position(iceBlocks, alivePositions, rand)
    end
    if ix == nil then
      ix, iy, iz, anchor = Spawner.pick_poi_ice_anchor(iceBlocks, alivePositions, rand)
    end
    if ix ~= nil then
      local kind = Spawner.roll_ice_kind(rand, anchor)
      local reward = Spawner.roll_ice_drop(kind, rand, anchor)
      local maxHp = (kind == Config.ICE_KIND.RARE) and Config.ICE_RARE_HP or Config.ICE_NORMAL_HP
      onSpawn(ix, iy, iz, kind, maxHp, reward)
      spawned = spawned + 1
    end
  end
  return spawned
end

return Arena
