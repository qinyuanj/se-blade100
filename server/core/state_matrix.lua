local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
local SpatialTopology = require("common.kernel.api").SpatialTopology
local Stats = require("common.kernel.api").Stats

local StateMatrix = {}

local TIME_EPS = 1e-9

function StateMatrix.is_alive(player)
  return player ~= nil and player.state == Config.PLAYER_STATE.ALIVE
end

function StateMatrix.is_dead(player)
  return player ~= nil and player.state == Config.PLAYER_STATE.DEAD
end

local function is_timer_active(player, field, now)
  if not StateMatrix.is_alive(player) then
    return false
  end
  return ((player[field] or 0.0) - TIME_EPS) > (now or 0.0)
end

function StateMatrix.is_invulnerable(player, now)
  return is_timer_active(player, "invulnerableEnd", now)
end

function StateMatrix.is_protected(player, now)
  return is_timer_active(player, "protectedEnd", now)
end

function StateMatrix.is_stunned(player, now)
  return is_timer_active(player, "stunEnd", now)
end

function StateMatrix.is_slowed(player, now)
  return is_timer_active(player, "slowEnd", now)
end

function StateMatrix.apply_protected(player, duration, now)
  if not StateMatrix.is_alive(player) then
    return { applied = false, reason = "dead" }
  end
  local tNow = now or 0.0
  local dur = duration or Config.SPAWN_PROTECTED_DURATION
  player.protectedEnd = math.max(player.protectedEnd or 0.0, tNow + dur)
  return {
    applied = true,
    protectedEnd = player.protectedEnd,
  }
end

function StateMatrix.apply_invulnerable(player, duration, now, opts)
  if not StateMatrix.is_alive(player) then
    return { applied = false, reason = "dead" }
  end
  local tNow = now or 0.0
  local dur = duration or Config.ITEM_SHIELD_DURATION
  local cfg = opts or {}

  if cfg.purify == false then
    player.invulnerableEnd = math.max(player.invulnerableEnd or 0.0, tNow + dur)
    return {
      applied = true,
      invulnerableEnd = player.invulnerableEnd,
      purifiedStun = false,
      purifiedSlow = false,
    }
  end

  local maxDur = cfg.maxDuration or Config.MAX_INVULNERABLE_DURATION
  if cfg.accumulate == false then
    player.invulnerableEnd = math.max(player.invulnerableEnd or 0.0, tNow + math.min(maxDur, dur))
  else
    local remain = math.max(0.0, (player.invulnerableEnd or 0.0) - tNow)
    local nextRemain = math.min(maxDur, remain + dur)
    player.invulnerableEnd = tNow + nextRemain
  end

  local purifiedStun = ((player.stunEnd or 0.0) - TIME_EPS) > tNow
  local purifiedSlow = ((player.slowEnd or 0.0) - TIME_EPS) > tNow
  player.protectedEnd = 0.0
  player.stunEnd = 0.0
  player.slowEnd = 0.0
  player.stats = Stats.compute(player.permStats, player.runStats, false, player.isRedName)
  return {
    applied = true,
    invulnerableEnd = player.invulnerableEnd,
    purifiedStun = purifiedStun,
    purifiedSlow = purifiedSlow,
  }
end

local function is_valid_finite_number(v)
  return type(v) == "number" and v == v and math.abs(v) < math.huge
end

local function normalize_xz(x, z)
  if not is_valid_finite_number(x) or not is_valid_finite_number(z) then
    return nil, nil
  end
  local lenSq = x * x + z * z
  if lenSq <= 1e-8 then
    return nil, nil
  end
  local len = math.sqrt(lenSq)
  return x / len, z / len
end

function StateMatrix.resolve_horizontal_direction(dir, fallbackFx, fallbackFz)
  if type(dir) == "table" then
    local nx, nz = normalize_xz(dir.x, dir.z)
    if nx ~= nil then
      return nx, nz
    end
  end
  local fx, fz = normalize_xz(fallbackFx, fallbackFz)
  if fx ~= nil then
    return fx, fz
  end
  return 1.0, 0.0
end

local function raycast_arena_boundary_dist(px, pz, fx, fz, maxDist, halfExtent)
  local bestDist = nil
  if fx > 1e-9 then
    local d = (halfExtent - px) / fx
    if d >= 0.0 and d <= maxDist and (bestDist == nil or d < bestDist) then
      bestDist = d
    end
  elseif fx < -1e-9 then
    local d = (-halfExtent - px) / fx
    if d >= 0.0 and d <= maxDist and (bestDist == nil or d < bestDist) then
      bestDist = d
    end
  end
  if fz > 1e-9 then
    local d = (halfExtent - pz) / fz
    if d >= 0.0 and d <= maxDist and (bestDist == nil or d < bestDist) then
      bestDist = d
    end
  elseif fz < -1e-9 then
    local d = (-halfExtent - pz) / fz
    if d >= 0.0 and d <= maxDist and (bestDist == nil or d < bestDist) then
      bestDist = d
    end
  end
  return bestDist
end

function StateMatrix.compute_teleport_target(px, py, pz, fx, fz, raycastFn)
  local dist = Config.TELEPORT_DISTANCE
  local backoff = Config.TELEPORT_WALL_BACKOFF
  local curY = py or 0.0
  local bestHitDist = nil

  -- 1. 引擎射线检测（实机路径）
  local hit = raycastFn and raycastFn(px, curY, pz, fx * dist, 0.0, fz * dist) or nil
  if hit and hit.hit ~= false and (hit.x ~= nil or hit.distance ~= nil) then
    local hitDist = hit.distance
    if type(hitDist) ~= "number" then
      hitDist = ((hit.x or px) - px) * fx + ((hit.z or pz) - pz) * fz
    end
    if hitDist >= 0.0 and hitDist <= dist then
      bestHitDist = hitDist
    end
  end

  -- 2. 静态障碍 AABB 确定性 2D 线段求交（离线模拟与实机兜底）
  local obHit, obT = SpatialTopology.raycast_obstacles_2d(
    px, pz, px + fx * dist, pz + fz * dist, curY, 0.0, false
  )
  if obHit and obT ~= nil then
    local obDist = obT * dist
    if bestHitDist == nil or obDist < bestHitDist then
      bestHitDist = obDist
    end
  end

  -- 3. 200m 战场边界求交（±ARENA_HALF_EXTENT 退让 backoff）
  local arenaHalf = SpatialTopology.ARENA_HALF_EXTENT or Config.ARENA_HALF_EXTENT
  local boundDist = raycast_arena_boundary_dist(px, pz, fx, fz, dist, arenaHalf)
  if boundDist ~= nil and (bestHitDist == nil or boundDist < bestHitDist) then
    bestHitDist = boundDist
  end

  local travel = dist
  local blocked = false
  if bestHitDist ~= nil then
    travel = math.max(0.0, math.min(dist, bestHitDist - backoff))
    blocked = true
  end

  local safeLimit = math.max(0.0, arenaHalf - backoff)
  local rawTx = px + fx * travel
  local rawTz = pz + fz * travel
  local tx = math.max(-safeLimit, math.min(safeLimit, rawTx))
  local tz = math.max(-safeLimit, math.min(safeLimit, rawTz))
  if math.abs(tx - rawTx) > 1e-9 or math.abs(tz - rawTz) > 1e-9 then
    blocked = true
    travel = math.sqrt((tx - px) * (tx - px) + (tz - pz) * (tz - pz))
  end

  -- 4. 落点兜底：若仍落入静态障碍 AABB 内，沿路径安全回退至未阻塞点
  if SpatialTopology.is_point_blocked(tx, curY, tz, 0.0) then
    blocked = true
    local fallbackTravel = 0.0
    local fallbackX = math.max(-safeLimit, math.min(safeLimit, px))
    local fallbackZ = math.max(-safeLimit, math.min(safeLimit, pz))
    local step = 0.25
    local d = travel - step
    while d > 0.0 do
      local cx = math.max(-safeLimit, math.min(safeLimit, px + fx * d))
      local cz = math.max(-safeLimit, math.min(safeLimit, pz + fz * d))
      if not SpatialTopology.is_point_blocked(cx, curY, cz, 0.0) then
        fallbackX, fallbackZ, fallbackTravel = cx, cz, d
        break
      end
      d = d - step
    end
    tx, tz, travel = fallbackX, fallbackZ, fallbackTravel
  end

  return tx, py, tz, blocked, travel
end

function StateMatrix.apply_stun(player, duration, now)
  if not StateMatrix.is_alive(player) then
    return { applied = false, reason = "dead" }
  end
  if StateMatrix.is_invulnerable(player, now) then
    return { applied = false, reason = "invulnerable" }
  end
  if StateMatrix.is_protected(player, now) then
    return { applied = false, reason = "protected" }
  end
  local tNow = now or 0.0
  local dur = duration or Config.FLASHBANG_DURATION
  player.stunEnd = math.max(player.stunEnd or 0.0, tNow + dur)
  return { applied = true, stunEnd = player.stunEnd }
end

function StateMatrix.apply_slow(player, duration, now)
  if not StateMatrix.is_alive(player) then
    return { applied = false, reason = "dead" }
  end
  if StateMatrix.is_invulnerable(player, now) then
    return { applied = false, reason = "invulnerable" }
  end
  if StateMatrix.is_protected(player, now) then
    return { applied = false, reason = "protected" }
  end
  local tNow = now or 0.0
  local dur = duration or Config.SNOWBALL_DURATION
  player.slowEnd = math.max(player.slowEnd or 0.0, tNow + dur)
  player.stats = Stats.compute(player.permStats, player.runStats, true, player.isRedName)
  return { applied = true, slowEnd = player.slowEnd, walkSpeed = player.stats.walkSpeed }
end

function StateMatrix.can_move(player, now)
  return StateMatrix.is_alive(player) and not StateMatrix.is_stunned(player, now)
end

function StateMatrix.can_jump(player, now)
  return StateMatrix.can_move(player, now)
end

function StateMatrix.can_blade_spin(player)
  return StateMatrix.is_alive(player)
end

function StateMatrix.can_break_ice(player)
  return StateMatrix.is_alive(player)
end

function StateMatrix.can_pickup_loot(player, now)
  return StateMatrix.is_alive(player) and not StateMatrix.is_stunned(player, now)
end

function StateMatrix.is_control_immune(player, now)
  return StateMatrix.is_alive(player)
    and (StateMatrix.is_invulnerable(player, now) or StateMatrix.is_protected(player, now))
end

function StateMatrix.can_attack_others(player, now)
  if not StateMatrix.is_alive(player) then
    return false
  end
  if StateMatrix.is_invulnerable(player, now) then
    return true
  end
  return not StateMatrix.is_protected(player, now)
end

function StateMatrix.can_clash_or_hurt_others(player, now)
  return StateMatrix.can_attack_others(player, now)
end

function StateMatrix.is_blade_durability_immune(player, now)
  return StateMatrix.is_invulnerable(player, now)
end

function StateMatrix.can_take_damage(player, now)
  return StateMatrix.is_alive(player)
    and not StateMatrix.is_invulnerable(player, now)
    and not StateMatrix.is_protected(player, now)
end

function StateMatrix.can_interact_in_pvp(playerA, playerB, now)
  if not StateMatrix.is_alive(playerA) or not StateMatrix.is_alive(playerB) then
    return false
  end
  local invA = StateMatrix.is_invulnerable(playerA, now)
  local invB = StateMatrix.is_invulnerable(playerB, now)
  if invA and invB then
    return false
  end
  if (not invA and StateMatrix.is_protected(playerA, now))
    or (not invB and StateMatrix.is_protected(playerB, now))
  then
    return false
  end
  return true
end

function StateMatrix.effective_walk_speed(player, now)
  if not StateMatrix.can_move(player, now) then
    return 0.0
  end
  local isSlowed = StateMatrix.is_slowed(player, now)
  return Stats.compute(player.permStats, player.runStats, isSlowed, player.isRedName).walkSpeed
end

function StateMatrix.can_use_held_item(player, now)
  if not player then
    return false, "missing_player"
  end
  if not StateMatrix.is_alive(player) then
    return false, "dead"
  end
  if StateMatrix.is_stunned(player, now) then
    return false, "stunned"
  end
  if not player.heldItem or player.heldItem == "" then
    return false, "no_held_item"
  end
  return true, nil
end

function StateMatrix.enter_dead_state(player)
  if not player or player.state == Config.PLAYER_STATE.DEAD then
    return false
  end
  player.state = Config.PLAYER_STATE.DEAD
  player.health = 0
  player.invulnerableEnd = 0.0
  player.protectedEnd = 0.0
  player.stunEnd = 0.0
  player.slowEnd = 0.0
  player.reforgeEnd = 0.0
  player.stats = Stats.compute(player.permStats, player.runStats, false, player.isRedName)
  return true
end

function StateMatrix.apply_damage(player, amount, now)
  if not StateMatrix.is_alive(player) then
    return { applied = false, reason = "dead", damage = 0, died = false }
  end
  if StateMatrix.is_invulnerable(player, now) then
    return { applied = false, reason = "invulnerable", damage = 0, died = false }
  end
  if StateMatrix.is_protected(player, now) then
    return { applied = false, reason = "protected", damage = 0, died = false }
  end
  local dmg = math.max(0, amount or 0)
  player.health = math.max(0, (player.health or 0) - dmg)
  local died = player.health <= 0
  if died then
    StateMatrix.enter_dead_state(player)
  end
  return { applied = true, damage = dmg, health = player.health, died = died }
end

function StateMatrix.step_timers(player, now)
  if not StateMatrix.is_alive(player) then
    return false
  end
  local changed = false
  local slowExpired = false
  if (player.invulnerableEnd or 0.0) > 0.0 and (now + TIME_EPS) >= player.invulnerableEnd then
    player.invulnerableEnd = 0.0
    changed = true
  end
  if (player.protectedEnd or 0.0) > 0.0 and (now + TIME_EPS) >= player.protectedEnd then
    player.protectedEnd = 0.0
    changed = true
  end
  if (player.stunEnd or 0.0) > 0.0 and (now + TIME_EPS) >= player.stunEnd then
    player.stunEnd = 0.0
    changed = true
  end
  if (player.slowEnd or 0.0) > 0.0 and (now + TIME_EPS) >= player.slowEnd then
    player.slowEnd = 0.0
    slowExpired = true
    changed = true
  end
  if slowExpired then
    player.stats = Stats.compute(player.permStats, player.runStats, false, player.isRedName)
  end
  return changed
end

local function apply_aoe_control(caster, context, now, radius, duration, applyFn)
  local cx, cy, cz = context.getPosition(caster.userId)
  if cx == nil then
    return {}, {}
  end

  local ids = {}
  for uid, _ in pairs(context.players or {}) do
    if uid ~= caster.userId then
      ids[#ids + 1] = uid
    end
  end
  table.sort(ids)

  local maxDistSq = radius * radius + 1e-9
  local maxHeightDiff = (Config.ITEM_AOE_MAX_HEIGHT_DIFF or 3.0) + 1e-9
  local casterY = cy or 0.0
  local affected = {}
  local immune = {}
  for _, uid in ipairs(ids) do
    local target = context.players[uid]
    if StateMatrix.is_alive(target) then
      local tx, ty, tz = context.getPosition(uid)
      if tx ~= nil
        and math.abs((ty or 0.0) - casterY) <= maxHeightDiff
        and Geometry.xz_distance_sq(cx, cz, tx, tz) <= maxDistSq
      then
        local out = applyFn(target, duration, now)
        if out.applied then
          affected[#affected + 1] = uid
        else
          immune[#immune + 1] = uid
        end
      end
    end
  end
  return affected, immune, cx, cz
end

local function cast_potion(caster)
  caster.heldItem = ""
  local beforeHp = caster.health or 0
  caster.health = caster.stats.maxHealth
  Stats.refill_blades(caster)
  return {
    used = true,
    itemId = Config.HELD_ITEM.POTION,
    healAmount = caster.health - beforeHp,
    affected = { caster.userId },
  }
end

local function cast_teleport(caster, context, now, payload)
  local px, py, pz, yaw = context.getPosition(caster.userId)
  if px == nil then
    return { used = false, reason = "missing_position" }
  end
  local fbx, fbz = nil, nil
  if context.getForward then
    fbx, fbz = context.getForward(caster.userId)
  elseif yaw ~= nil then
    fbx, fbz = math.cos(yaw), math.sin(yaw)
  end
  local fx, fz = StateMatrix.resolve_horizontal_direction(payload and payload.dir, fbx, fbz)
  local curY = py or Config.SPAWN_DEFAULT_Y
  local tx, ty, tz, blocked, travel = StateMatrix.compute_teleport_target(
    px, curY, pz, fx, fz, context.raycastStatic
  )
  caster.heldItem = ""
  if context.teleportPlayer then
    context.teleportPlayer(caster.userId, tx, ty, tz)
  end
  StateMatrix.apply_protected(caster, Config.TELEPORT_PROTECTED_DURATION, now)
  return {
    used = true,
    itemId = Config.HELD_ITEM.TELEPORT,
    fromX = px,
    fromZ = pz,
    toX = tx,
    toY = ty,
    toZ = tz,
    dirX = fx,
    dirZ = fz,
    blocked = blocked,
    travel = travel,
    invulnerableEnd = caster.invulnerableEnd,
    protectedEnd = caster.protectedEnd,
    affected = { caster.userId },
  }
end

local function cast_aoe_item(caster, context, now, itemId)
  caster.heldItem = ""
  local isSnowball = itemId == Config.HELD_ITEM.SNOWBALL
  local radius = isSnowball and Config.SNOWBALL_RADIUS or Config.FLASHBANG_RADIUS
  local duration = isSnowball and Config.SNOWBALL_DURATION or Config.FLASHBANG_DURATION
  local applyFn = isSnowball and StateMatrix.apply_slow or StateMatrix.apply_stun
  local affected, immune, cx, cz = apply_aoe_control(caster, context, now, radius, duration, applyFn)
  return {
    used = true,
    itemId = itemId,
    x = cx,
    z = cz,
    radius = radius,
    duration = duration,
    affected = affected,
    immune = immune,
  }
end

function StateMatrix.cast_held_item(caster, context, now, payload)
  local ok, reason = StateMatrix.can_use_held_item(caster, now)
  if not ok then
    return { used = false, reason = reason }
  end

  local itemId = caster.heldItem
  if itemId == Config.HELD_ITEM.POTION then
    return cast_potion(caster)
  elseif itemId == Config.HELD_ITEM.TELEPORT then
    return cast_teleport(caster, context, now, payload)
  elseif itemId == Config.HELD_ITEM.SNOWBALL or itemId == Config.HELD_ITEM.FLASHBANG then
    return cast_aoe_item(caster, context, now, itemId)
  end

  return { used = false, reason = "unknown_item" }
end

return StateMatrix
