local Config = require("common.kernel.api").Config
local SpatialTopology = require("common.kernel.api").SpatialTopology
local Combat = require("server.combat_arena.combat")
local IceField = require("server.combat_arena.ice_field")
local LootDrop = require("server.combat_arena.loot_drop")
local Spawner = require("server.combat_arena.spawner")

local Arena = {}
Arena.__index = Arena

function Arena.new()
  local self = setmetatable({}, Arena)
  self._combatState = Combat.new_state()
  self._iceField = IceField.new()
  self._lootWorld = LootDrop.new_world()
  -- 预分配复用缓冲，避免 30Hz 步进与掉落生成在热路径上反复建表
  self._refillOpts = {
    now = 0.0,
    worldDrops = self._lootWorld.drops,
  }
  self._dropSpecBuf = {}
  return self
end

function Arena:has_ice_blocks()
  return (self._iceField.count or 0) > 0
end

function Arena:get_ice_count()
  return self._iceField.count or 0
end

function Arena:get_ice_view()
  return self._iceField.blocks, self._iceField.grid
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
  IceField.clear_player(self._iceField, userId)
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

function Arena:expire_drops(now, onRemoved, userCtx)
  if (self._lootWorld.count or 0) <= 0 then
    return
  end
  LootDrop.step_expire(self._lootWorld, now, onRemoved, userCtx)
end

function Arena:step_pickups(grid, now, onPickup, userCtx)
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
        onPickup(dropId, drop, pickerSnap, userCtx)
      end
    end
  end
end

function Arena:spawn_kill_drops(victim, x, y, z, rand, now, opts, resolveGroundY, onSpawn, userCtx)
  if not victim or not victim.runStats then
    return {}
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
    return {}
  end
  local oy = (y ~= nil) and y or SpatialTopology.L0_Y
  local spots = LootDrop.compute_kill_scatter(x, z, n, rand, oy)
  local drops = {}
  local spec = self._dropSpecBuf
  for i = 1, n do
    local item = rolled[i]
    local spot = spots[i]
    local ty = resolveGroundY and resolveGroundY(spot.x, oy, spot.z, userCtx) or oy
    spec.id = nil
    spec.source = "kill"
    spec.rewardKind = item.kind
    spec.rewardId = item.id
    spec.rewardType = item.type
    spec.originX = x
    spec.originZ = z
    spec.x = spot.x
    spec.y = ty
    spec.z = spot.z
    spec.pickupLockSec = Config.KILL_PICKUP_LOCK_SEC
    spec.ttlSec = Config.DROP_TTL_SEC
    spec.fromDummy = fromDummy
    spec.victimId = victim.userId
    spec.iceId = nil
    local drop, evicted = LootDrop.spawn(self._lootWorld, spec, now)
    drops[i] = drop
    if onSpawn then
      onSpawn(drop, evicted, userCtx)
    end
  end
  return drops
end

function Arena:spawn_ice_drop(iceId, ice, rand, now, resolveGroundY, userCtx)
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
  local dy = resolveGroundY and resolveGroundY(dx, oy, dz, userCtx) or oy
  local spec = self._dropSpecBuf
  spec.id = nil
  spec.source = "ice"
  spec.rewardKind = rewardKind
  spec.rewardId = rewardId
  spec.rewardType = rewardType
  spec.originX = ice.x
  spec.originZ = ice.z
  spec.x = dx
  spec.y = dy
  spec.z = dz
  spec.pickupLockSec = Config.ICE_PICKUP_LOCK_SEC
  spec.ttlSec = Config.DROP_TTL_SEC
  spec.fromDummy = false
  spec.victimId = nil
  spec.iceId = iceId
  return LootDrop.spawn(self._lootWorld, spec, now)
end

function Arena:pick_spawn_position(aliveOthers, rand)
  return Spawner.pick_spawn_position(aliveOthers, rand)
end

function Arena:step_ice_refill(playerCount, alivePositionsOrFn, rand, now, onSpawn, onRemoved, userCtx)
  local opts = self._refillOpts
  opts.now = now or 0.0
  opts.worldDrops = self._lootWorld.drops
  return IceField.step_refill(
    self._iceField,
    playerCount,
    alivePositionsOrFn,
    rand,
    opts,
    onSpawn,
    onRemoved,
    userCtx
  )
end

function Arena:step_ice_combat(snapshots, playerGrid, now, onHit, userCtx)
  return IceField.step_combat(self._iceField, snapshots, playerGrid, now, onHit, userCtx)
end

function Arena:spawn_gm_ice(kind, sx, sy, sz, rand, now)
  return IceField.spawn_gm_ice(self._iceField, kind, sx, sy, sz, rand, now)
end

function Arena:clear_gm_ice(onRemoved)
  return IceField.clear_gm_ice(self._iceField, onRemoved)
end

return Arena
