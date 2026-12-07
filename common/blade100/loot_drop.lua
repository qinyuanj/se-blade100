-- 统一世界掉落物（LootDrop）深模块：合并切冰掉落与击杀掉落，内置 20m×20m 增量空间网格（纯 Lua 零引擎依赖）
local Config = require("common.blade100.config")
local Geometry = require("common.blade100.geometry")
local Stats = require("common.blade100.stats")

local LootDrop = {}

local floor = math.floor
local cos = math.cos
local sin = math.sin
local min = math.min
local max = math.max
local TWO_PI = math.pi * 2.0
local TIME_EPS = 1e-9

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
  shield = Config.UPGRADE_TYPE.SHIELD,
  heal_all = Config.UPGRADE_TYPE.HEAL_ALL,
}

local function clamp01(r)
  if r == nil or r < 0.0 then
    return 0.0
  end
  if r >= 1.0 then
    return 1.0 - 1e-12
  end
  return r
end

---将世界 XZ 坐标映射至 20x20 增量空间网格坐标 [0..GRID_SIZE-1]
function LootDrop.grid_coords(x, z)
  local gridSize = Config.GRID_SIZE
  local maxIdx = gridSize - 1
  local half = Config.ARENA_HALF_EXTENT
  local invCell = 1.0 / Config.GRID_CELL_SIZE
  local cx = floor((x + half) * invCell)
  local cz = floor((z + half) * invCell)
  if cx < 0 then cx = 0 elseif cx > maxIdx then cx = maxIdx end
  if cz < 0 then cz = 0 elseif cz > maxIdx then cz = maxIdx end
  return cx, cz
end

---创建 20m×20m 增量空间网格
function LootDrop.new_grid()
  return {
    cells = {},
    lens = {},
  }
end

---向增量空间网格插入一个掉落物（O(1)）
function LootDrop.grid_add(grid, drop)
  if not grid or not drop then
    return
  end
  local cx, cz = LootDrop.grid_coords(drop.x, drop.z)
  local key = cx * Config.GRID_SIZE + cz
  local bucket = grid.cells[key]
  if not bucket then
    bucket = {}
    grid.cells[key] = bucket
  end
  local len = (grid.lens[key] or 0) + 1
  bucket[len] = drop
  grid.lens[key] = len
  drop._gridKey = key
  drop._gridIdx = len
end

---从增量空间网格移除一个掉落物（O(1) swap-remove）
function LootDrop.grid_remove(grid, drop)
  if not grid or not drop or drop._gridKey == nil then
    return
  end
  local key = drop._gridKey
  local idx = drop._gridIdx
  local bucket = grid.cells[key]
  local len = grid.lens[key] or 0
  if bucket and idx and idx >= 1 and idx <= len then
    local last = bucket[len]
    if idx ~= len then
      bucket[idx] = last
      if last then
        last._gridIdx = idx
      end
    end
    bucket[len] = nil
    grid.lens[key] = len - 1
  end
  drop._gridKey = nil
  drop._gridIdx = nil
end

---按给定圆心与半径查询附近网格内的掉落物，写入 outList（可选）并返回数量
function LootDrop.query_nearby(grid, x, z, radius, outList)
  local out = outList or {}
  local n = 0
  if not grid or not grid.cells or not grid.lens then
    return out, 0
  end
  local r = max(0.0, radius or 0.0)
  local rSq = r * r
  local half = Config.ARENA_HALF_EXTENT
  local invCell = 1.0 / Config.GRID_CELL_SIZE
  local gridSize = Config.GRID_SIZE
  local maxIdx = gridSize - 1

  local xMin = floor((x - r + half) * invCell)
  local xMax = floor((x + r + half) * invCell)
  local zMin = floor((z - r + half) * invCell)
  local zMax = floor((z + r + half) * invCell)
  if xMin < 0 then xMin = 0 elseif xMin > maxIdx then xMin = maxIdx end
  if xMax < 0 then xMax = 0 elseif xMax > maxIdx then xMax = maxIdx end
  if zMin < 0 then zMin = 0 elseif zMin > maxIdx then zMin = maxIdx end
  if zMax < 0 then zMax = 0 elseif zMax > maxIdx then zMax = maxIdx end

  local cells = grid.cells
  local lens = grid.lens
  for gx = xMin, xMax do
    local rowBase = gx * gridSize
    for gz = zMin, zMax do
      local key = rowBase + gz
      local len = lens[key]
      if len and len > 0 then
        local bucket = cells[key]
        for i = 1, len do
          local drop = bucket[i]
          if drop then
            local dx = drop.x - x
            local dz = drop.z - z
            if dx * dx + dz * dz <= rSq + 1e-9 then
              n = n + 1
              out[n] = drop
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

---破冰掉落弹射落点：径向随机散射 [1.8m, 3.2m] 并钳制在安全区内
function LootDrop.compute_ice_scatter(originX, originZ, randFn)
  local ang = clamp01(randFn()) * TWO_PI
  local distMin = Config.ICE_DROP_SCATTER_MIN
  local distMax = Config.ICE_DROP_SCATTER_MAX
  local dist = distMin + clamp01(randFn()) * (distMax - distMin)
  local tx = (originX or 0.0) + cos(ang) * dist
  local tz = (originZ or 0.0) + sin(ang) * dist
  return Geometry.clamp_to_safe_zone(tx, tz)
end

---击杀掉落弹射落点：1~3 件按均匀扇形（3 件为 120°）散射 [2.5m, 4.2m] 并钳制在安全区内
function LootDrop.compute_kill_scatter(originX, originZ, count, randFn)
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
    local tx, tz = Geometry.clamp_to_safe_zone(ox + cos(ang) * dist, oz + sin(ang) * dist)
    out[i] = { x = tx, z = tz }
  end
  return out
end

---击杀掉落抽取（D2=A）：仅统计受害者本局升级记录 runStats（不计 permStats，绝不修改输入表）
---按本局升级明细无放回随机抽 min(maxCount, totalUpgraded) 件；未升级返回空表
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
  -- Fisher-Yates 部分无放回洗牌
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

---创建统一世界掉落物容器
function LootDrop.new_world()
  return {
    drops = {},
    count = 0,
    nextId = 0,
    seq = 0,
    grid = LootDrop.new_grid(),
  }
end

---判断掉落物当前是否可拾取（度过防瞬吸锁定期且未过期）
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

---判断掉落物当前是否进入最后 5s 闪烁期
function LootDrop.is_blinking(drop, now)
  if not drop or drop.expireAt == nil then
    return false
  end
  local remain = drop.expireAt - (now or 0.0)
  return remain <= (Config.DROP_BLINK_SEC + TIME_EPS)
end

-- FIFO 淘汰：超 MAX_WORLD_DROPS 上限时优先淘汰最老普通升级球（rewardKind == "upgrade"），优先保留主动道具（"held"）
local function pick_eviction_victim(world)
  local oldestUpgrade = nil
  local oldestAny = nil
  for _, drop in pairs(world.drops) do
    if oldestAny == nil or drop.seq < oldestAny.seq then
      oldestAny = drop
    end
    if drop.rewardKind ~= "held" then
      if oldestUpgrade == nil or drop.seq < oldestUpgrade.seq then
        oldestUpgrade = drop
      end
    end
  end
  return oldestUpgrade or oldestAny
end

---移除指定 ID 的世界掉落物，返回被移除的 drop（若存在）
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
  LootDrop.grid_remove(world.grid, drop)
  return drop
end

---生成一个新的世界掉落物并写入空间网格；超限时自动执行 FIFO 淘汰并返回 (drop, evictedDrop)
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
    gmSpawned = spec.gmSpawned == true,
    fromDummy = spec.fromDummy == true,
    victimId = spec.victimId,
    iceId = spec.iceId,
  }
  world.drops[id] = drop
  world.count = (world.count or 0) + 1
  LootDrop.grid_add(world.grid, drop)
  return drop, evicted
end

---使用 playerGrid 查找单个掉落物的本体碰撞拾取者（仅本体半径 PICKUP_RADIUS，刀锋不吸取；同帧最近优先，等距按 UserId 字典序）
function LootDrop.find_body_picker(playerGrid, drop, now)
  if not playerGrid or not drop or not LootDrop.is_pickable(drop, now) then
    return nil
  end
  local r = Config.PICKUP_RADIUS
  local rSq = r * r + 1e-9
  local half = Config.ARENA_HALF_EXTENT
  local invCell = 1.0 / Config.GRID_CELL_SIZE
  local gridSize = Config.GRID_SIZE
  local maxIdx = gridSize - 1

  local xMin = floor((drop.x - r + half) * invCell)
  local xMax = floor((drop.x + r + half) * invCell)
  local zMin = floor((drop.z - r + half) * invCell)
  local zMax = floor((drop.z + r + half) * invCell)
  if xMin < 0 then xMin = 0 elseif xMin > maxIdx then xMin = maxIdx end
  if xMax < 0 then xMax = 0 elseif xMax > maxIdx then xMax = maxIdx end
  if zMin < 0 then zMin = 0 elseif zMin > maxIdx then zMin = maxIdx end
  if zMax < 0 then zMax = 0 elseif zMax > maxIdx then zMax = maxIdx end

  local cells = playerGrid.cells
  local lens = playerGrid.lens
  local aliveState = Config.PLAYER_STATE.ALIVE
  local bestSnap = nil
  local bestDistSq = nil

  for gx = xMin, xMax do
    local rowBase = gx * gridSize
    for gz = zMin, zMax do
      local key = rowBase + gz
      local len = lens[key]
      if len and len > 0 then
        local bucket = cells[key]
        for i = 1, len do
          local snap = bucket[i]
          local p = snap and snap.player
          if p and p.state == aliveState and Geometry.height_diff_ok(snap.y, drop.y) then
            local dx = snap.x - drop.x
            local dz = snap.z - drop.z
            local d2 = dx * dx + dz * dz
            if d2 <= rSq then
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
      end
    end
  end

  return bestSnap
end

---过期清理并更新剩余掉落物的最后 5s 闪烁标记；对每个过期掉落物调用 onExpire(drop)
function LootDrop.step_expire(world, now, onExpire)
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
      onExpire(removed)
    end
  end
  return #expired
end

return LootDrop
