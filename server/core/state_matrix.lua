-- 5x5 状态交互矩阵与四大主动持有道具纯逻辑（R-030 ~ R-039，纯 Lua 零引擎依赖）
local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
local Stats = require("common.kernel.api").Stats

local StateMatrix = {}

local TIME_EPS = 1e-9

---判断玩家是否处于存活状态
function StateMatrix.is_alive(player)
  return player ~= nil and player.state == Config.PLAYER_STATE.ALIVE
end

---判断玩家是否处于死亡状态
function StateMatrix.is_dead(player)
  return player ~= nil and player.state == Config.PLAYER_STATE.DEAD
end

local function is_timer_active(player, field, now)
  if not StateMatrix.is_alive(player) then
    return false
  end
  return ((player[field] or 0.0) - TIME_EPS) > (now or 0.0)
end

---判断玩家是否处于无敌保护罩状态
function StateMatrix.is_shielded(player, now)
  return is_timer_active(player, "shieldEnd", now)
end

---判断玩家是否处于眩晕控制中
function StateMatrix.is_stunned(player, now)
  return is_timer_active(player, "stunEnd", now)
end

---判断玩家是否处于冰雪减速状态
function StateMatrix.is_slowed(player, now)
  return is_timer_active(player, "slowEnd", now)
end

---施加无敌保护罩（默认累加封顶 15s 且净化眩晕与减速；opts.purify == false 时用于传送落点保护且不清减速）（R-030, R-038）
function StateMatrix.apply_shield(player, duration, now, opts)
  if not StateMatrix.is_alive(player) then
    return { applied = false, reason = "dead" }
  end
  local tNow = now or 0.0
  local dur = duration or Config.ITEM_SHIELD_DURATION
  local cfg = opts or {}

  if cfg.purify == false then
    player.shieldEnd = math.max(player.shieldEnd or 0.0, tNow + dur)
    return {
      applied = true,
      shieldEnd = player.shieldEnd,
      purifiedStun = false,
      purifiedSlow = false,
    }
  end

  local maxDur = cfg.maxDuration or Config.MAX_SHIELD_DURATION
  if cfg.accumulate == false then
    player.shieldEnd = math.max(player.shieldEnd or 0.0, tNow + math.min(maxDur, dur))
  else
    local remain = math.max(0.0, (player.shieldEnd or 0.0) - tNow)
    local nextRemain = math.min(maxDur, remain + dur)
    player.shieldEnd = tNow + nextRemain
  end

  local purifiedStun = ((player.stunEnd or 0.0) - TIME_EPS) > tNow
  local purifiedSlow = ((player.slowEnd or 0.0) - TIME_EPS) > tNow
  player.stunEnd = 0.0
  player.slowEnd = 0.0
  player.stats = Stats.compute(player.permStats, player.runStats, false)
  return {
    applied = true,
    shieldEnd = player.shieldEnd,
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

---校验并归一化水平前向向量（优先使用有效客户端摇杆方向，否则回退服务端朝向）（R-038）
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

---计算传送符安全落点：沿水平前向 10m 射线检测静态障碍与空气墙，命中则退回 0.8m，未命中钳制到竞技场内（R-038）
function StateMatrix.compute_teleport_target(px, py, pz, fx, fz, raycastFn)
  local dist = Config.TELEPORT_DISTANCE
  local backoff = Config.TELEPORT_WALL_BACKOFF
  local hit = raycastFn and raycastFn(px, py, pz, fx * dist, 0.0, fz * dist) or nil

  local travel = dist
  local blocked = false
  if hit and hit.hit ~= false and (hit.x ~= nil or hit.distance ~= nil) then
    local hitDist = hit.distance
    if type(hitDist) ~= "number" then
      hitDist = ((hit.x or px) - px) * fx + ((hit.z or pz) - pz) * fz
    end
    travel = math.max(0.0, math.min(dist, hitDist - backoff))
    blocked = true
  end

  local tx, tz = Geometry.clamp_to_arena(px + fx * travel, pz + fz * travel)
  return tx, py, tz, blocked, travel
end

---施加眩晕控制（无敌/死亡免疫，重复仅刷新剩余时间）（R-030, R-031）
function StateMatrix.apply_stun(player, duration, now)
  if not StateMatrix.is_alive(player) then
    return { applied = false, reason = "dead" }
  end
  if StateMatrix.is_shielded(player, now) then
    return { applied = false, reason = "shielded" }
  end
  local tNow = now or 0.0
  local dur = duration or Config.FLASHBANG_DURATION
  player.stunEnd = math.max(player.stunEnd or 0.0, tNow + dur)
  return { applied = true, stunEnd = player.stunEnd }
end

---施加冰雪减速（独立 0.5x 乘区，无敌/死亡免疫，重复仅刷新剩余时间）（R-030, R-036）
function StateMatrix.apply_slow(player, duration, now)
  if not StateMatrix.is_alive(player) then
    return { applied = false, reason = "dead" }
  end
  if StateMatrix.is_shielded(player, now) then
    return { applied = false, reason = "shielded" }
  end
  local tNow = now or 0.0
  local dur = duration or Config.SNOWBALL_DURATION
  player.slowEnd = math.max(player.slowEnd or 0.0, tNow + dur)
  player.stats = Stats.compute(player.permStats, player.runStats, true)
  return { applied = true, slowEnd = player.slowEnd, walkSpeed = player.stats.walkSpeed }
end

---判断玩家当前是否允许移动与跳跃（死亡或眩晕禁止）
function StateMatrix.can_move(player, now)
  return StateMatrix.is_alive(player) and not StateMatrix.is_stunned(player, now)
end

---判断玩家当前是否允许跳跃
function StateMatrix.can_jump(player, now)
  return StateMatrix.can_move(player, now)
end

---判断玩家刀阵是否继续旋转（存活即旋转，包括眩晕与无敌期间）（R-031）
function StateMatrix.can_blade_spin(player)
  return StateMatrix.is_alive(player)
end

---判断玩家是否可破冰（存活即允许，包括无敌与眩晕期）（Q15, Q16）
function StateMatrix.can_break_ice(player)
  return StateMatrix.is_alive(player)
end

---判断玩家是否可与其他玩家发生刀碰刀或本体伤害交互（无敌罩禁止）（R-024, R-030）
function StateMatrix.can_clash_or_hurt_others(player, now)
  return StateMatrix.is_alive(player) and not StateMatrix.is_shielded(player, now)
end

---判断玩家是否可受到伤害（死亡或无敌免疫）
function StateMatrix.can_take_damage(player, now)
  return StateMatrix.is_alive(player) and not StateMatrix.is_shielded(player, now)
end

---计算考虑眩晕与减速后的实时控制器移速
function StateMatrix.effective_walk_speed(player, now)
  if not StateMatrix.can_move(player, now) then
    return 0.0
  end
  local isSlowed = StateMatrix.is_slowed(player, now)
  return Stats.compute(player.permStats, player.runStats, isSlowed).walkSpeed
end

---校验玩家当前是否允许释放主动持有道具（R-030, R-031）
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

---玩家进入死亡状态并清除全部增益与控制状态（保留 heldItem 供死亡快照/金豆保级复活决策，但禁止任何主动释放）（R-030）
function StateMatrix.enter_dead_state(player)
  if not player or player.state == Config.PLAYER_STATE.DEAD then
    return false
  end
  player.state = Config.PLAYER_STATE.DEAD
  player.health = 0
  player.shieldEnd = 0.0
  player.stunEnd = 0.0
  player.slowEnd = 0.0
  player.reforgeEnd = 0.0
  player.stats = Stats.compute(player.permStats, player.runStats, false)
  return true
end

---按 5x5 矩阵规则结算本体伤害与致死状态清理（R-030）
function StateMatrix.apply_damage(player, amount, now)
  if not StateMatrix.is_alive(player) then
    return { applied = false, reason = "dead", damage = 0, died = false }
  end
  if StateMatrix.is_shielded(player, now) then
    return { applied = false, reason = "shielded", damage = 0, died = false }
  end
  local dmg = math.max(0, amount or 0)
  player.health = math.max(0, (player.health or 0) - dmg)
  local died = player.health <= 0
  if died then
    StateMatrix.enter_dead_state(player)
  end
  return { applied = true, damage = dmg, health = player.health, died = died }
end

---步进玩家无敌、眩晕与减速计时器，返回状态变化标志
function StateMatrix.step_timers(player, now)
  if not StateMatrix.is_alive(player) then
    return false
  end
  local changed = false
  local slowExpired = false
  if (player.shieldEnd or 0.0) > 0.0 and (now + TIME_EPS) >= player.shieldEnd then
    player.shieldEnd = 0.0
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
    player.stats = Stats.compute(player.permStats, player.runStats, false)
  end
  return changed
end

local function apply_aoe_control(caster, context, now, radius, duration, applyFn)
  local cx, _, cz = context.getPosition(caster.userId)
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
  local affected = {}
  local immune = {}
  for _, uid in ipairs(ids) do
    local target = context.players[uid]
    if StateMatrix.is_alive(target) then
      local tx, _, tz = context.getPosition(uid)
      if tx ~= nil and Geometry.xz_distance_sq(cx, cz, tx, tz) <= maxDistSq then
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
  StateMatrix.apply_shield(caster, Config.TELEPORT_SHIELD_DURATION, now, { purify = false })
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
    shieldEnd = caster.shieldEnd,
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

---执行主动持有道具释放并更新权威状态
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
