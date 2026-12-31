local Config = require("common.kernel.api").Config
local SpatialTopology = require("common.kernel.api").SpatialTopology
local Combat = require("server.combat_arena.combat")
local IceField = require("server.combat_arena.ice_field")
local LootDrop = require("server.combat_arena.loot_drop")
local Spawner = require("server.combat_arena.spawner")

local floor = math.floor
local max = math.max

local Arena = {}
Arena.__index = Arena

function Arena.new()
  local self = setmetatable({}, Arena)
  self._combatState = Combat.new_state()
  self._iceField = IceField.new()
  self._lootWorld = LootDrop.new_world()
  self._refillOpts = {
    now = 0.0,
    worldDrops = self._lootWorld.drops,
  }
  self._dropSpecBuf = {}
  self._pendingDropSpecs = {}
  self._pendingDropHead = 1
  self._pendingDropTail = 0
  return self
end

local function tick_materialize_budget(self, tick)
  local budget = max(1, floor(Config.KILL_DROP_MATERIALIZE_PER_TICK))
  assert(tick ~= nil, "击杀掉落物化需要 tick")
  if self._materializeTick ~= tick then
    self._materializeTick = tick
    self._materializeCount = 0
  end
  local remain = budget - self._materializeCount
  if remain < 0 then
    remain = 0
  end
  return remain
end

local function consume_materialize_budget(self, count)
  self._materializeCount = self._materializeCount + count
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

function Arena:clear_players(userIds)
  Combat.clear_players(self._combatState, userIds)
  IceField.clear_players(self._iceField, userIds)
end

function Arena:step_pvp(snapshots, playerGrid, tick, now, fxEvents, outDamageHits)
  return Combat.step_pvp(self._combatState, snapshots, playerGrid, tick, now, fxEvents, outDamageHits)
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

function Arena:spawn_kill_drops(victim, x, y, z, rand, now, opts, resolveGroundY, onSpawn, userCtx, tick)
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
  local pending = self._pendingDropSpecs
  local materializeBudget = tick_materialize_budget(self, tick)
  local materialized = 0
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
    spec.tutorialOwnerId = nil
    if materialized < materializeBudget then
      local drop, evicted = LootDrop.spawn(self._lootWorld, spec, now)
      drops[#drops + 1] = drop
      materialized = materialized + 1
      consume_materialize_budget(self, 1)
      if onSpawn then
        onSpawn(drop, evicted, userCtx)
      end
    else
      local queued = {}
      for key, value in pairs(spec) do
        queued[key] = value
      end
      self._pendingDropTail = self._pendingDropTail + 1
      pending[self._pendingDropTail] = queued
    end
  end
  return drops
end

function Arena:step_pending_kill_drops(now, onSpawn, userCtx, tick)
  if self._pendingDropTail == 0 then
    return 0
  end
  local pending = self._pendingDropSpecs
  local head = self._pendingDropHead
  local materializeBudget = tick_materialize_budget(self, tick)
  local spawned = 0
  while spawned < materializeBudget and head <= self._pendingDropTail do
    local queued = pending[head]
    pending[head] = nil
    head = head + 1
    local drop, evicted = LootDrop.spawn(self._lootWorld, queued, now)
    spawned = spawned + 1
    consume_materialize_budget(self, 1)
    if onSpawn then
      onSpawn(drop, evicted, userCtx)
    end
  end
  if head > self._pendingDropTail then
    self:clear_pending_kill_drops()
  else
    self._pendingDropHead = head
  end
  return spawned
end

function Arena:clear_pending_kill_drops()
  self._pendingDropSpecs = {}
  self._pendingDropHead = 1
  self._pendingDropTail = 0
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
  local dx, dz
  if ice.tutorialOwnerId ~= nil then
    dx, dz = ice.x, ice.z
  else
    dx, dz = LootDrop.compute_ice_scatter(ice.x, ice.z, rand, oy)
  end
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
  spec.tutorialOwnerId = ice.tutorialOwnerId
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

function Arena:spawn_tutorial_ice(ownerUserId, sx, sy, sz, now)
  return IceField.spawn_tutorial_ice(self._iceField, ownerUserId, sx, sy, sz, now)
end

function Arena:spawn_tutorial_drop(ownerUserId, sx, sy, sz, now, resolveGroundY, userCtx)
  local ty = resolveGroundY and resolveGroundY(sx, sy, sz, userCtx) or sy
  local spec = self._dropSpecBuf
  spec.id = nil
  spec.source = "ice"
  spec.rewardKind = "upgrade"
  spec.rewardId = "blade_count"
  spec.rewardType = Config.UPGRADE_TYPE.BLADE_COUNT
  spec.originX = sx
  spec.originZ = sz
  spec.x = sx
  spec.y = ty
  spec.z = sz
  spec.pickupLockSec = Config.ICE_PICKUP_LOCK_SEC
  spec.ttlSec = Config.DROP_TTL_SEC
  spec.fromDummy = false
  spec.victimId = nil
  spec.iceId = nil
  spec.tutorialOwnerId = ownerUserId
  return LootDrop.spawn(self._lootWorld, spec, now)
end

function Arena:remove_tutorial_targets(ownerUserId, onIceRemoved, onDropRemoved)
  local nIce = IceField.remove_tutorial_ice(self._iceField, ownerUserId, onIceRemoved)
  local dropIds = {}
  for id, drop in pairs(self._lootWorld.drops) do
    if drop.tutorialOwnerId ~= nil and tostring(drop.tutorialOwnerId) == tostring(ownerUserId) then
      dropIds[#dropIds + 1] = id
    end
  end
  table.sort(dropIds)
  for i = 1, #dropIds do
    local removed = LootDrop.remove(self._lootWorld, dropIds[i])
    if removed and onDropRemoved then
      onDropRemoved(removed)
    end
  end
  return nIce, #dropIds
end

function Arena:clear_gm_ice(onRemoved)
  return IceField.clear_gm_ice(self._iceField, onRemoved)
end

return Arena
