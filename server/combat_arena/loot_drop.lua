local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
local SpatialTopology = require("common.kernel.api").SpatialTopology
local Protocol = require("common.protocol.api").Protocol
local Stats = require("common.kernel.api").Stats
local SpatialGrid = require("server.core.api").SpatialGrid
local StateMatrix = require("server.core.api").StateMatrix

local LootDrop = {}

local floor = math.floor
local cos = math.cos
local sin = math.sin
local min = math.min
local max = math.max
local TWO_PI = math.pi * 2.0
local TIME_EPS = 1e-9
local DROP_OBSTACLE_PAD = Config.DROP_OBSTACLE_PAD or 1.0
local DROP_SUPPORT_MARGIN = 0.4
local SCATTER_RETRY_STEPS = 12
local SCATTER_RETRY_STEP_ANG = TWO_PI / SCATTER_RETRY_STEPS

local STAT_TO_REWARD = {
  lv = { id = "blade_level", type = Config.UPGRADE_TYPE.BLADE_LEVEL },
  cnt = { id = "blade_count", type = Config.UPGRADE_TYPE.BLADE_COUNT },
  spd = { id = "blade_speed", type = Config.UPGRADE_TYPE.BLADE_SPEED },
  len = { id = "blade_length", type = Config.UPGRADE_TYPE.BLADE_LENGTH },
  move = { id = "walk_speed", type = Config.UPGRADE_TYPE.WALK_SPEED },
  hp = { id = "max_health", type = Config.UPGRADE_TYPE.MAX_HEALTH },
}

local UPGRADE_ID_TO_TYPE = {
  blade_level = Config.UPGRADE_TYPE.BLADE_LEVEL,
  blade_count = Config.UPGRADE_TYPE.BLADE_COUNT,
  blade_speed = Config.UPGRADE_TYPE.BLADE_SPEED,
  blade_length = Config.UPGRADE_TYPE.BLADE_LENGTH,
  walk_speed = Config.UPGRADE_TYPE.WALK_SPEED,
  max_health = Config.UPGRADE_TYPE.MAX_HEALTH,
}

local pickerQueryBuf = {}

local function clamp01(r)
  if r == nil or r < 0.0 then
    return 0.0
  end
  if r >= 1.0 then
    return 1.0 - 1e-12
  end
  return r
end

function LootDrop.roll_random_upgrade(randFn)
  local minT = Config.LOOT_DROP_UPGRADE_MIN
  local maxT = Config.LOOT_DROP_UPGRADE_MAX
  local span = maxT - minT + 1
  local upgradeType = minT + floor(clamp01(randFn()) * span)
  local rewardId = Protocol.UPGRADE_ID_BY_TYPE[upgradeType] or "blade_level"
  return upgradeType, rewardId
end

local function resolve_unblocked_scatter(ox, oz, baseAng, dist, oy)
  local y = oy ~= nil and oy or SpatialTopology.L0_Y
  for step = 0, SCATTER_RETRY_STEPS - 1 do
    local ang = baseAng + step * SCATTER_RETRY_STEP_ANG
    local tx, tz = Geometry.clamp_to_safe_zone(ox + cos(ang) * dist, oz + sin(ang) * dist)
    if not SpatialTopology.is_point_blocked(tx, y, tz, DROP_OBSTACLE_PAD)
      and SpatialTopology.is_point_supported(tx, y, tz, DROP_SUPPORT_MARGIN)
    then
      return tx, tz
    end
  end
  local fx, fz = Geometry.clamp_to_safe_zone(ox, oz)
  if not SpatialTopology.is_point_supported(fx, y, fz, DROP_SUPPORT_MARGIN) then
    return SpatialTopology.clamp_to_floor_support(fx, y, fz, DROP_SUPPORT_MARGIN)
  end
  return fx, fz
end

function LootDrop.compute_ice_scatter(originX, originZ, randFn, originY)
  local ang = clamp01(randFn()) * TWO_PI
  local distMin = Config.ICE_DROP_SCATTER_MIN
  local distMax = Config.ICE_DROP_SCATTER_MAX
  local dist = distMin + clamp01(randFn()) * (distMax - distMin)
  return resolve_unblocked_scatter(originX or 0.0, originZ or 0.0, ang, dist, originY)
end

function LootDrop.compute_kill_scatter(originX, originZ, count, randFn, originY)
  local out = {}
  local n = floor(count or 0)
  if n <= 0 then
    return out
  end
  local baseAng = clamp01(randFn()) * TWO_PI
  local stepAng = TWO_PI / n
  local distMin = Config.KILL_DROP_SCATTER_MIN
  local distMax = Config.KILL_DROP_SCATTER_MAX
  local ox = originX or 0.0
  local oz = originZ or 0.0
  for i = 1, n do
    local ang = baseAng + (i - 1) * stepAng
    local dist = distMin + clamp01(randFn()) * (distMax - distMin)
    local tx, tz = resolve_unblocked_scatter(ox, oz, ang, dist, originY)
    out[i] = { x = tx, z = tz }
  end
  return out
end

function LootDrop.roll_kill_drops(runStats, randFn, maxCount)
  if type(runStats) ~= "table" then
    return {}
  end
  local pool = {}
  local poolLen = 0
  for _, key in ipairs(Stats.PERM_KEYS) do
    local cnt = floor(tonumber(runStats[key]) or 0)
    if cnt > 0 then
      local meta = STAT_TO_REWARD[key]
      if meta then
        for _ = 1, cnt do
          poolLen = poolLen + 1
          pool[poolLen] = key
        end
      end
    end
  end
  if poolLen == 0 then
    return {}
  end

  local limit = maxCount or Config.KILL_DROP_MAX_COUNT
  local take = min(limit, poolLen)
  local out = {}
  for i = 1, take do
    local remain = poolLen - i + 1
    local offset = floor(clamp01(randFn()) * remain)
    local j = i + offset
    if j > poolLen then
      j = poolLen
    end
    pool[i], pool[j] = pool[j], pool[i]
    local statKey = pool[i]
    local meta = STAT_TO_REWARD[statKey]
    out[i] = {
      kind = "upgrade",
      id = meta.id,
      type = meta.type,
      statKey = statKey,
    }
  end
  return out
end

function LootDrop.new_world()
  return {
    drops = {},
    count = 0,
    nextId = 0,
    seq = 0,
    grid = SpatialGrid.new(),
    upgradeEviction = {},
    heldEviction = {},
  }
end

local function eviction_queue(world, drop)
  return drop.rewardKind == "held" and world.heldEviction or world.upgradeEviction
end

local function queue_eviction(world, drop)
  local queue = eviction_queue(world, drop)
  drop.evictPrev = queue.tail
  if queue.tail then
    world.drops[queue.tail].evictNext = drop.id
  else
    queue.head = drop.id
  end
  queue.tail = drop.id
end

local function unlink_eviction(world, drop)
  local queue = eviction_queue(world, drop)
  local previous, following = drop.evictPrev, drop.evictNext
  if previous then
    world.drops[previous].evictNext = following
  else
    queue.head = following
  end
  if following then
    world.drops[following].evictPrev = previous
  else
    queue.tail = previous
  end
  drop.evictPrev = nil
  drop.evictNext = nil
end

function LootDrop.is_pickable(drop, now)
  if not drop then
    return false
  end
  local tNow = now or 0.0
  if (tNow + TIME_EPS) < (drop.unlockAt or 0.0) then
    return false
  end
  if drop.expireAt ~= nil and (tNow + TIME_EPS) >= drop.expireAt then
    return false
  end
  return true
end

function LootDrop.is_blinking(drop, now)
  if not drop or drop.expireAt == nil then
    return false
  end
  local remain = drop.expireAt - (now or 0.0)
  return remain <= (Config.DROP_BLINK_SEC + TIME_EPS)
end

local function find_queue_eviction_victim(world, queue)
  local id = queue and queue.head or nil
  while id do
    local drop = world.drops[id]
    if drop and drop.tutorialOwnerId == nil then
      return drop
    end
    id = drop and drop.evictNext or nil
  end
  return nil
end

local function pick_eviction_victim(world)
  return find_queue_eviction_victim(world, world.upgradeEviction)
    or find_queue_eviction_victim(world, world.heldEviction)
end

function LootDrop.remove(world, id)
  if not world or not id then
    return nil
  end
  local drop = world.drops[id]
  if not drop then
    return nil
  end
  world.drops[id] = nil
  world.count = max(0, (world.count or 0) - 1)
  SpatialGrid.remove(world.grid, drop)
  unlink_eviction(world, drop)
  return drop
end

function LootDrop.spawn(world, spec, now)
  assert(world and spec, "LootDrop.spawn 需要 world 与 spec")
  local tNow = now or 0.0
  local evicted = nil
  local cap = Config.MAX_WORLD_DROPS
  if (world.count or 0) >= cap then
    local victim = pick_eviction_victim(world)
    if victim then
      evicted = LootDrop.remove(world, victim.id)
    end
  end

  world.nextId = (world.nextId or 0) + 1
  world.seq = (world.seq or 0) + 1
  local id = spec.id or ("drop_" .. tostring(world.nextId))
  local tx, tz = Geometry.clamp_to_safe_zone(spec.x or 0.0, spec.z or 0.0)
  local ty = spec.y or Config.SPAWN_DEFAULT_Y
  local source = spec.source or "ice"
  local lockSec = spec.pickupLockSec
  if lockSec == nil then
    lockSec = (source == "kill") and Config.KILL_PICKUP_LOCK_SEC or Config.ICE_PICKUP_LOCK_SEC
  end
  local ttlSec = spec.ttlSec or Config.DROP_TTL_SEC
  local rewardKind = spec.rewardKind or "upgrade"
  local rewardId = spec.rewardId or "blade_level"
  local rewardType = spec.rewardType
  if rewardType == nil and rewardKind == "upgrade" then
    rewardType = UPGRADE_ID_TO_TYPE[rewardId] or Config.UPGRADE_TYPE.BLADE_LEVEL
  end

  local expireAt = tNow + ttlSec
  local drop = {
    id = id,
    seq = world.seq,
    source = source,
    rewardKind = rewardKind,
    rewardId = rewardId,
    rewardType = rewardType,
    originX = spec.originX ~= nil and spec.originX or tx,
    originZ = spec.originZ ~= nil and spec.originZ or tz,
    x = tx,
    y = ty,
    z = tz,
    spawnAt = tNow,
    unlockAt = tNow + max(0.0, lockSec),
    expireAt = expireAt,
    blinkAt = expireAt - Config.DROP_BLINK_SEC,
    isBlinking = false,
    fromDummy = spec.fromDummy == true,
    victimId = spec.victimId,
    iceId = spec.iceId,
    tutorialOwnerId = spec.tutorialOwnerId,
  }
  world.drops[id] = drop
  world.count = (world.count or 0) + 1
  SpatialGrid.add(world.grid, drop)
  queue_eviction(world, drop)
  return drop, evicted
end

function LootDrop.find_body_picker(playerGrid, drop, now)
  if not playerGrid or not drop or not LootDrop.is_pickable(drop, now) then
    return nil
  end
  local r = Config.PICKUP_RADIUS
  local rSq = r * r + 1e-9
  local candCount = SpatialGrid.query_box_raw(playerGrid, drop.x, drop.z, r, pickerQueryBuf)
  if candCount == 0 then
    return nil
  end

  local bestSnap = nil
  local bestDistSq = nil

  for i = 1, candCount do
    local snap = pickerQueryBuf[i]
    local p = snap and snap.player
    local ownerAllowed = drop.tutorialOwnerId == nil
      or (tostring(snap.userId) == tostring(drop.tutorialOwnerId)
        and type(p.tutorial) == "table"
        and p.tutorial.status == "active"
        and not p.tutorial.rewardClaimed
        and not p.tutorial.guaranteeEnded)
    if ownerAllowed and p and StateMatrix.can_pickup_loot(p, now) and Geometry.height_diff_ok(snap.y, drop.y) then
      local dx = snap.x - drop.x
      local dz = snap.z - drop.z
      local d2 = dx * dx + dz * dz
      if d2 <= rSq
        and SpatialTopology.is_combat_interaction_clear(
          snap.x, snap.y or 0.0, snap.z,
          drop.x, drop.y or 0.0, drop.z,
          Config.MAX_HEIGHT_DIFF
        )
      then
        if not bestSnap then
          bestSnap = snap
          bestDistSq = d2
        elseif d2 < bestDistSq - 1e-9 then
          bestSnap = snap
          bestDistSq = d2
        elseif (d2 - bestDistSq) <= 1e-9 and tostring(snap.userId) < tostring(bestSnap.userId) then
          bestSnap = snap
          bestDistSq = d2
        end
      end
    end
  end

  return bestSnap
end

function LootDrop.step_expire(world, now, onExpire, userCtx)
  if not world or (world.count or 0) <= 0 then
    return 0
  end
  local tNow = now or 0.0
  local expired = nil
  for id, drop in pairs(world.drops) do
    if drop.expireAt ~= nil and (tNow + TIME_EPS) >= drop.expireAt then
      if not expired then
        expired = { id }
      else
        expired[#expired + 1] = id
      end
    else
      drop.isBlinking = LootDrop.is_blinking(drop, tNow)
    end
  end
  if not expired then
    return 0
  end
  for i = 1, #expired do
    local removed = LootDrop.remove(world, expired[i])
    if removed and onExpire then
      onExpire(removed, userCtx)
    end
  end
  return #expired
end

return LootDrop
