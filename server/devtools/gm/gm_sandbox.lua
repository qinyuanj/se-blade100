local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
local Protocol = require("common.protocol.api").Protocol
local Stats = require("common.kernel.api").Stats
local GmProtocol = require("common.protocol.api").GmProtocol
local Rng = require("server.core.api").Rng
local StateMatrix = require("server.core.api").StateMatrix

local GmSandbox = {}
GmSandbox.__index = GmSandbox

local copy_stats = Stats.copy_stats

local GM_UPGRADE_BY_STAT = {
  lv = Config.UPGRADE_TYPE.BLADE_LEVEL,
  cnt = Config.UPGRADE_TYPE.BLADE_COUNT,
  spd = Config.UPGRADE_TYPE.BLADE_SPEED,
  len = Config.UPGRADE_TYPE.BLADE_LENGTH,
  move = Config.UPGRADE_TYPE.WALK_SPEED,
  hp = Config.UPGRADE_TYPE.MAX_HEALTH,
}

local GM_ANY_STATE_ACTIONS = {
  reset_sandbox = true,
  clear_dummies = true,
  clear_spawned = true,
  spawn_dummy = true,
  spawn_dummy_batch = true,
  dummy_action = true,
  spawn_ice = true,
  spawn_loot_drop = true,
  add_kill = true,
  ai_set_enabled = true,
  ai_set_target = true,
  ai_clear_bots = true,
  ai_toggle_dummy_brain = true,
}

function GmSandbox.build_presets(preset, count, rng)
  local out = {}
  if preset ~= "mixed" then
    for i = 1, count do
      out[i] = preset
    end
    return out
  end

  local mix = Config.GM_BATCH_MIX
  local nZero = math.floor(count * (mix.zero_blade or 0.0))
  local nMaxed = math.floor(count * (mix.maxed or 0.0))
  local nNormal = math.max(0, count - nZero - nMaxed)
  for _ = 1, nNormal do
    out[#out + 1] = "normal"
  end
  for _ = 1, nZero do
    out[#out + 1] = "zero_blade"
  end
  for _ = 1, nMaxed do
    out[#out + 1] = "maxed"
  end
  return Rng.shuffle(out, rng)
end

function GmSandbox.build_grid(count)
  local n = math.max(1, math.ceil(math.sqrt(count)))
  local extent = Config.SAFE_HALF_EXTENT
  local cellSize = (extent * 2.0) / n
  local cells = {}
  for ix = 0, n - 1 do
    for iz = 0, n - 1 do
      cells[#cells + 1] = {
        x = -extent + cellSize * (ix + 0.5),
        z = -extent + cellSize * (iz + 0.5),
        size = cellSize,
      }
    end
  end
  return cells
end

local function is_far_enough(x, z, list, minDist)
  local minSq = minDist * minDist
  for _, pos in ipairs(list) do
    if Geometry.xz_distance_sq(x, z, pos.x, pos.z) < minSq then
      return false
    end
  end
  return true
end

local function inside_exclusion_zone(x, z, zones, scale)
  for _, zone in ipairs(zones) do
    local r = zone.r * scale
    if Geometry.xz_distance_sq(x, z, zone.x, zone.z) < r * r then
      return true
    end
  end
  return false
end

local function build_phases()
  local tiers = Config.GM_BATCH_DUMMY_MIN_DIST_TIERS
  return {
    { dist = tiers[1], zoneScale = 1.0 },
    { dist = tiers[2], zoneScale = 1.0 },
    { dist = tiers[3], zoneScale = 0.5 },
    { dist = tiers[3], zoneScale = 0.0 },
    { dist = 0.0, zoneScale = 0.0 },
  }
end

---按棋盘格落点；onCreate(x, z, preset) 负责真正创建假人并返回
---{ zoneRadius = number|nil }（满配假人返回禁区半径），创建失败返回 nil
---@return integer spawned 实际落点数
function GmSandbox.place(opts)
  local count = opts.count
  local rng = opts.rng
  local presets = opts.presets
  local playerPositions = opts.playerPositions or {}
  local exclusionZones = opts.exclusionZones or {}
  local playerMinDist = opts.playerMinDist or Config.GM_BATCH_PLAYER_MIN_DIST
  local jitterBase = opts.jitter or Config.GM_BATCH_CELL_JITTER

  local cells = opts.cells or GmSandbox.build_grid(count)
  Rng.shuffle(cells, rng)

  local placed = {}
  local spawned = 0
  local phases = build_phases()

  for phaseIdx, phase in ipairs(phases) do
    if spawned >= count then
      break
    end
    for _, cell in ipairs(cells) do
      if spawned >= count then
        break
      end
      local jitter = cell.size * jitterBase * (1.0 + (phaseIdx - 1) * 0.5)
      local cx = cell.x + (rng.nextFloat() - 0.5) * jitter
      local cz = cell.z + (rng.nextFloat() - 0.5) * jitter
      cx, cz = Geometry.clamp_to_safe_zone(cx, cz)
      local okPlayer = is_far_enough(cx, cz, playerPositions, playerMinDist)
      local okDummy = is_far_enough(cx, cz, placed, phase.dist)
      local okZone = not inside_exclusion_zone(cx, cz, exclusionZones, phase.zoneScale)
      if okPlayer and okDummy and okZone then
        local dummyPreset = presets[spawned + 1] or "normal"
        local created = opts.onCreate(cx, cz, dummyPreset)
        if created ~= nil then
          spawned = spawned + 1
          placed[#placed + 1] = { x = cx, z = cz }
          if created.zoneRadius then
            exclusionZones[#exclusionZones + 1] = {
              x = cx,
              z = cz,
              r = created.zoneRadius,
            }
          end
        end
      end
    end
  end

  return spawned
end

function GmSandbox.new(ports)
  assert(type(ports) == "table", "GmSandbox.new 需要注入 ports 窄端口表")
  local self = setmetatable({}, GmSandbox)
  self.ports = ports
  self.dummyCount = 0
  self.nextDummySeq = 0
  self.gmSpawnedIceCount = 0
  self.gmSpawnedDropCount = 0
  return self
end

function GmSandbox:get_dummy_count()
  return self.dummyCount or 0
end

function GmSandbox:on_gm_ice_removed()
  self.gmSpawnedIceCount = math.max(0, (self.gmSpawnedIceCount or 0) - 1)
end

function GmSandbox:on_gm_drop_spawned()
  self.gmSpawnedDropCount = (self.gmSpawnedDropCount or 0) + 1
end

function GmSandbox:on_gm_drop_removed()
  self.gmSpawnedDropCount = math.max(0, (self.gmSpawnedDropCount or 0) - 1)
end

function GmSandbox:set_dummy_patrol(dummyUid, enabled)
  local dummy = dummyUid and self.ports.get_player(dummyUid)
  if dummy and dummy.isDummy then
    dummy.patrolEnabled = (enabled == true)
  end
end

function GmSandbox:remove_dummy(dummyUid)
  local dummy = dummyUid and self.ports.get_player(dummyUid)
  if not dummy or not dummy.isDummy then
    return false
  end
  self.dummyCount = math.max(0, (self.dummyCount or 0) - 1)
  self.ports.unregister_dummy(dummyUid)
  return true
end

function GmSandbox:step_dummy_patrol(now)
  if (self.dummyCount or 0) <= 0 and ((not self.ports.get_dummy_count) or (self.ports.get_dummy_count() or 0) <= 0) then
    return
  end
  local radius = Config.GM_DUMMY_PATROL_RADIUS
  local speed = Config.GM_DUMMY_PATROL_SPEED
  local angSpeed = (radius > 1e-6) and (speed / radius) or 0.0
  local dummyIds = {}
  self.ports.for_each_player(function(uid, player)
    if player.isDummy and player.state == Config.PLAYER_STATE.ALIVE and player.patrolEnabled then
      dummyIds[#dummyIds + 1] = uid
    end
  end)
  if #dummyIds == 0 then
    return
  end
  table.sort(dummyIds)
  local getPos = self.ports.get_player_xyz or self.ports.get_player_position
  for _, uid in ipairs(dummyIds) do
    local dummy = self.ports.get_player(uid)
    if dummy and not StateMatrix.is_stunned(dummy, now) then
      local mul = StateMatrix.is_slowed(dummy, now) and Config.SLOW_SPEED_MULTIPLIER or 1.0
      local phase = (dummy.patrolPhase or 0.0) + angSpeed * mul * Config.FIXED_DT
      dummy.patrolPhase = phase
      local origin = dummy.patrolOrigin or { x = 0.0, y = Config.SPAWN_DEFAULT_Y, z = 0.0 }
      local targetX = origin.x + math.sin(phase) * radius
      local nx, nz = Geometry.clamp_to_safe_zone(targetX, origin.z)
      local _, curY = getPos(uid)
      self.ports.teleport_player(uid, nx, curY or origin.y or Config.SPAWN_DEFAULT_Y, nz)
    end
  end
end

local SQRT_HALF = math.sqrt(0.5)
local DUMMY_SPAWN_ROTATIONS = {
  { c = 1.0, s = 0.0 },
  { c = SQRT_HALF, s = SQRT_HALF },
  { c = SQRT_HALF, s = -SQRT_HALF },
  { c = 0.0, s = 1.0 },
  { c = 0.0, s = -1.0 },
  { c = -SQRT_HALF, s = SQRT_HALF },
  { c = -SQRT_HALF, s = -SQRT_HALF },
  { c = -1.0, s = 0.0 },
}

local function pick_safe_dummy_spawn_xz(px, pz, fx, fz, targetDist)
  local requiredDist = math.max(0.0, targetDist - 1e-6)
  local requiredDistSq = requiredDist * requiredDist
  local bestX, bestZ, bestDistSq = nil, nil, -1.0

  local function try_dir(dx, dz)
    local cx, cz = Geometry.clamp_to_safe_zone(px + dx * targetDist, pz + dz * targetDist)
    local d2 = Geometry.xz_distance_sq(px, pz, cx, cz)
    if d2 >= requiredDistSq then
      return cx, cz
    end
    if bestX == nil or d2 > bestDistSq + 1e-9 then
      bestX, bestZ, bestDistSq = cx, cz, d2
    end
    return nil, nil
  end

  for _, rot in ipairs(DUMMY_SPAWN_ROTATIONS) do
    local dx = fx * rot.c - fz * rot.s
    local dz = fx * rot.s + fz * rot.c
    local rx, rz = try_dir(dx, dz)
    if rx ~= nil then
      return rx, rz
    end
  end

  local centerDistSq = px * px + pz * pz
  if centerDistSq > 1e-8 then
    local invLen = 1.0 / math.sqrt(centerDistSq)
    local rx, rz = try_dir(-px * invLen, -pz * invLen)
    if rx ~= nil then
      return rx, rz
    end
  end

  return bestX, bestZ
end

function GmSandbox:_get_player_pos_and_forward(userId)
  local px, py, pz, yaw = self.ports.get_player_position(userId)
  local sy = py or Config.SPAWN_DEFAULT_Y
  local fbx, fbz = nil, nil
  if self.ports.get_player_forward then
    fbx, fbz = self.ports.get_player_forward(userId)
  elseif yaw ~= nil then
    fbx, fbz = math.cos(yaw), math.sin(yaw)
  end
  local fx, fz = StateMatrix.resolve_horizontal_direction(nil, fbx, fbz)
  return px or 0.0, sy, pz or 0.0, fx, fz
end

function GmSandbox:_get_gm_spawn_pos(userId, dist)
  local px, sy, pz, fx, fz = self:_get_player_pos_and_forward(userId)
  local stepDist = dist or Config.GM_SPAWN_FORWARD_DIST
  local sx, sz = Geometry.clamp_to_safe_zone(px + fx * stepDist, pz + fz * stepDist)
  return sx, sy, sz
end

function GmSandbox:_get_dummy_spawn_pos(userId, targetDist)
  local px, sy, pz, fx, fz = self:_get_player_pos_and_forward(userId)
  local sx, sz = pick_safe_dummy_spawn_xz(px, pz, fx, fz, targetDist)
  return sx, sy, sz
end

function GmSandbox:_find_nearest_dummy(userId)
  local px, _, pz = self.ports.get_player_position(userId)
  local refX = px or 0.0
  local refZ = pz or 0.0
  local bestDummy = nil
  local bestDistSq = nil
  local bestUid = nil

  self.ports.for_each_player(function(uid, p)
    if p.isDummy and p.state == Config.PLAYER_STATE.ALIVE then
      local dx, _, dz = self.ports.get_player_position(uid)
      local tx = dx or (p.patrolOrigin and p.patrolOrigin.x) or 0.0
      local tz = dz or (p.patrolOrigin and p.patrolOrigin.z) or 0.0
      local d2 = Geometry.xz_distance_sq(refX, refZ, tx, tz)
      local isBetter = false
      if not bestDummy then
        isBetter = true
      elseif math.abs(d2 - bestDistSq) > 1e-9 then
        isBetter = d2 < bestDistSq
      else
        isBetter = tostring(uid) < tostring(bestUid)
      end
      if isBetter then
        bestDummy = p
        bestDistSq = d2
        bestUid = uid
      end
    end
  end)

  return bestDummy
end

function GmSandbox:clear_all_dummies(now, opts)
  local dummyIds = {}
  self.ports.for_each_player(function(uid, p)
    if p.isDummy then
      dummyIds[#dummyIds + 1] = uid
    end
  end)
  table.sort(dummyIds)
  for _, uid in ipairs(dummyIds) do
    self:remove_dummy(uid)
  end
  self.dummyCount = 0
  if not (opts and opts.skipLeaderSync) then
    self.ports.recompute_and_sync_leader(now)
  end
end

function GmSandbox:clear_gm_spawned()
  self.ports.clear_gm_ice()
  self.gmSpawnedIceCount = 0
  self.ports.clear_gm_drops()
  self.gmSpawnedDropCount = 0
end

function GmSandbox:create_dummy(preset, sx, sy, sz, now)
  self.nextDummySeq = (self.nextDummySeq or 0) + 1
  local seq = self.nextDummySeq
  local dummyUid = Config.GM_DUMMY_PREFIX .. tostring(seq)
  local dummyName = "Dummy#" .. tostring(seq)

  local runStats
  if preset == "maxed" then
    runStats = copy_stats(GmProtocol.MAX_TOTAL_STEPS)
  else
    runStats = copy_stats(nil)
  end
  local computedStats = Stats.compute(nil, runStats, false)
  local disableReforge = (preset == "zero_blade")

  local dummy = {
    userId = dummyUid,
    name = dummyName,
    isDummy = true,
    state = Config.PLAYER_STATE.ALIVE,
    permStats = copy_stats(nil),
    permRespawnCharmCount = 0,
    permDirty = false,
    permLoadFailed = false,
    runStats = runStats,
    stats = computedStats,
    health = computedStats.maxHealth,
    blades = {},
    anchor = Geometry.create_anchor(now, 0.0, computedStats.bladeSpeedRad),
    invulnerableEnd = 0.0,
    stunEnd = 0.0,
    slowEnd = 0.0,
    heldItem = "",
    isLeader = false,
    reforgeEnd = 0.0,
    killCount = 0,
    multiKillCount = 0,
    multiKillExpireAt = 0.0,
    respawnCount = 0,
    deathSeq = 0,
    patrolEnabled = false,
    patrolOrigin = { x = sx, y = sy, z = sz },
    patrolPhase = 0.0,
    disableReforge = disableReforge,
  }

  if disableReforge then
    for i = 1, computedStats.bladeCount do
      dummy.blades[i] = 0
    end
  else
    Stats.refill_blades(dummy)
  end

  self.dummyCount = (self.dummyCount or 0) + 1
  self.ports.register_dummy(dummy, sx, sy, sz, now)
  return dummy
end

local function compute_dummy_outer_radius(preset)
  if preset == "zero_blade" then
    return Config.BODY_RADIUS
  elseif preset == "maxed" then
    return Config.BODY_RADIUS + Config.MAX_BLADE_LENGTH
  end
  return Config.BODY_RADIUS + Config.BASE_BLADE_LENGTH
end

local function compute_dummy_spawn_distance(preset, playerBodyRadius)
  local dummyROut = compute_dummy_outer_radius(preset)
  local bodyRadius = playerBodyRadius or Config.BODY_RADIUS
  local safeDist = dummyROut + bodyRadius + Config.GM_DUMMY_SPAWN_SAFE_BUFFER
  return math.max(Config.GM_SPAWN_FORWARD_DIST, safeDist)
end

function GmSandbox:_gm_spawn_dummy(userId, preset, now)
  if (self.dummyCount or 0) >= Config.GM_MAX_DUMMIES then
    return { ok = false, reason = "dummy_limit_reached" }
  end

  local player = self.ports.get_player(userId)
  local playerBodyRadius = (player and player.stats and player.stats.bodyRadius) or Config.BODY_RADIUS
  local targetDist = compute_dummy_spawn_distance(preset, playerBodyRadius)
  local sx, sy, sz = self:_get_dummy_spawn_pos(userId, targetDist)
  local dummy = self:create_dummy(preset, sx, sy, sz, now)
  return { ok = true, dummyId = dummy.userId }
end

local function collect_spawn_context(ports)
  local positions = {}
  local zones = {}
  ports.for_each_player(function(uid, p)
    if p.state == Config.PLAYER_STATE.ALIVE then
      local px, _, pz = ports.get_player_position(uid)
      if px ~= nil then
        positions[#positions + 1] = { x = px, z = pz }
        if p.stats and (p.stats.bladeLevel or 0) >= Config.GM_BATCH_EXCLUDE_LEVEL then
          zones[#zones + 1] = {
            x = px,
            z = pz,
            r = (p.stats.bladeLength or 0.0) + Config.GM_BATCH_EXCLUDE_PAD,
          }
        end
      end
    end
  end)
  return positions, zones
end

function GmSandbox:_gm_spawn_dummy_batch(preset, count, now)
  local requested = math.max(Config.GM_BATCH_MIN, math.min(Config.GM_BATCH_MAX, math.floor(count or 0)))
  self:clear_all_dummies(now)

  local tick = self.ports.get_tick() or 0
  local seed = tick * 2654435761 + requested * 40503 + (now * 1000.0)
  local rng = Rng.new(math.floor(seed))
  local presets = GmSandbox.build_presets(preset, requested, rng)
  local playerPositions, exclusionZones = collect_spawn_context(self.ports)
  local y = Config.SPAWN_DEFAULT_Y

  local spawned = GmSandbox.place({
    count = requested,
    rng = rng,
    presets = presets,
    playerPositions = playerPositions,
    exclusionZones = exclusionZones,
    onCreate = function(cx, cz, dummyPreset)
      local dummy = self:create_dummy(dummyPreset, cx, y, cz, now)
      if dummyPreset == "maxed" then
        return { zoneRadius = (dummy.stats.bladeLength or 0.0) + Config.GM_BATCH_EXCLUDE_PAD }
      end
      return {}
    end,
  })

  return { ok = true, spawned = spawned, requested = requested }
end

function GmSandbox:_gm_dummy_action(userId, op, now)
  local dummy = self:_find_nearest_dummy(userId)
  if not dummy then
    return { ok = false, reason = "no_dummy" }
  end

  if op == "shield" then
    StateMatrix.apply_invulnerable(dummy, Config.ITEM_SHIELD_DURATION, now)
    self.ports.sync_player(dummy, now)
    return { ok = true, dummyId = dummy.userId }
  elseif op == "stun" then
    local out = StateMatrix.apply_stun(dummy, Config.FLASHBANG_DURATION, now)
    self.ports.sync_player(dummy, now)
    return { ok = true, applied = out.applied == true, dummyId = dummy.userId }
  elseif op == "slow" then
    local out = StateMatrix.apply_slow(dummy, Config.SNOWBALL_DURATION, now)
    self.ports.sync_player(dummy, now)
    return { ok = true, applied = out.applied == true, dummyId = dummy.userId }
  elseif op == "break_all" then
    dummy.blades = dummy.blades or {}
    for i = 1, dummy.stats.bladeCount do
      dummy.blades[i] = 0
    end
    if (not dummy.disableReforge) and (dummy.reforgeEnd or 0.0) <= 0.0 then
      dummy.reforgeEnd = now + Config.REFORGE_DURATION
    end
    self.ports.sync_player(dummy, now)
    return { ok = true, dummyId = dummy.userId }
  elseif op == "refill" then
    dummy.disableReforge = false
    dummy.health = dummy.stats.maxHealth
    Stats.refill_blades(dummy)
    self.ports.sync_player(dummy, now)
    return { ok = true, dummyId = dummy.userId }
  elseif op == "pull" then
    local tx, ty, tz = self:_get_gm_spawn_pos(userId, Config.GM_SPAWN_FORWARD_DIST)
    self.ports.teleport_player(dummy.userId, tx, ty, tz)
    dummy.patrolOrigin = { x = tx, y = ty, z = tz }
    dummy.patrolPhase = 0.0
    return { ok = true, dummyId = dummy.userId }
  elseif op == "toggle_patrol" then
    dummy.patrolEnabled = not (dummy.patrolEnabled == true)
    if dummy.patrolEnabled then
      local dx, dy, dz = self.ports.get_player_position(dummy.userId)
      dummy.patrolOrigin = {
        x = dx or 0.0,
        y = dy or Config.SPAWN_DEFAULT_Y,
        z = dz or 0.0,
      }
      dummy.patrolPhase = 0.0
    end
    self.ports.sync_player(dummy, now)
    return { ok = true, dummyId = dummy.userId, patrolEnabled = dummy.patrolEnabled }
  elseif op == "make_leader" then
    local maxKills = 0
    self.ports.for_each_player(function(_, p)
      local k = p.killCount or 0
      if k > maxKills then
        maxKills = k
      end
    end)
    self.ports.set_sandbox_kills(dummy, math.max(Config.LEADER_MIN_KILLS, maxKills + 1), now)
    self.ports.recompute_and_sync_leader(now)
    return { ok = true, dummyId = dummy.userId }
  end

  return { ok = false, reason = "invalid_arg" }
end

function GmSandbox:_execute_gm_action(player, cmd, now, fxEvents)
  local action = cmd.action
  local userId = player.userId
  local ports = self.ports

  if action == "upgrade_stat" then
    local upgradeType = GM_UPGRADE_BY_STAT[cmd.stat]
    ports.apply_upgrade(player, upgradeType, now)
    return { ok = true }
  elseif action == "max_all_stats" then
    player.runStats = player.runStats or copy_stats(nil)
    local perm = player.permStats or {}
    for k, maxTotal in pairs(GmProtocol.MAX_TOTAL_STEPS) do
      player.runStats[k] = math.max(0, maxTotal - (perm[k] or 0))
    end
    local isSlowed = StateMatrix.is_slowed(player, now)
    local oldOmega = player.stats and player.stats.bladeSpeedRad or 0.0
    player.stats = Stats.compute(player.permStats, player.runStats, isSlowed, player.isRedName)
    if player.anchor and player.stats.bladeSpeedRad ~= oldOmega then
      Geometry.set_omega_keep_phase(player.anchor, now, player.stats.bladeSpeedRad)
    end
    player.health = player.stats.maxHealth
    Stats.refill_blades(player)
    ports.sync_player(player, now)
    ports.send_hud(player, now)
    return { ok = true }
  elseif action == "reset_stats" then
    player.runStats = copy_stats(nil)
    player.stunEnd = 0.0
    player.slowEnd = 0.0
    local oldOmega = player.stats and player.stats.bladeSpeedRad or 0.0
    player.stats = Stats.compute(player.permStats, player.runStats, false, player.isRedName)
    if player.anchor and player.stats.bladeSpeedRad ~= oldOmega then
      Geometry.set_omega_keep_phase(player.anchor, now, player.stats.bladeSpeedRad)
    end
    player.health = player.stats.maxHealth
    Stats.refill_blades(player)
    ports.sync_player(player, now)
    ports.send_hud(player, now)
    return { ok = true }
  elseif action == "apply_shield" then
    StateMatrix.apply_invulnerable(player, Config.ITEM_SHIELD_DURATION, now)
    ports.sync_player(player, now)
    ports.send_hud(player, now)
    return { ok = true }
  elseif action == "clear_shield" then
    player.invulnerableEnd = 0.0
    ports.sync_player(player, now)
    ports.send_hud(player, now)
    return { ok = true }
  elseif action == "apply_stun" then
    local out = StateMatrix.apply_stun(player, Config.FLASHBANG_DURATION, now)
    ports.sync_player(player, now)
    ports.send_hud(player, now)
    return { ok = true, applied = out.applied == true }
  elseif action == "apply_slow" then
    local out = StateMatrix.apply_slow(player, Config.SNOWBALL_DURATION, now)
    ports.sync_player(player, now)
    ports.send_hud(player, now)
    return { ok = true, applied = out.applied == true }
  elseif action == "clear_controls" then
    player.stunEnd = 0.0
    player.slowEnd = 0.0
    player.stats = Stats.compute(player.permStats, player.runStats, false, player.isRedName)
    ports.sync_player(player, now)
    ports.send_hud(player, now)
    return { ok = true }
  elseif action == "break_one_blade" then
    player.blades = player.blades or {}
    local targetSlot = nil
    for i = 1, player.stats.bladeCount do
      if (player.blades[i] or 0) > 0 then
        targetSlot = i
        break
      end
    end
    if not targetSlot then
      return { ok = false, reason = "no_alive_blades" }
    end
    player.blades[targetSlot] = 0
    if Stats.count_alive_blades(player) == 0 and (player.reforgeEnd or 0.0) <= 0.0 then
      player.reforgeEnd = now + Config.REFORGE_DURATION
    end
    local px, _, pz = ports.get_player_position(userId)
    fxEvents[#fxEvents + 1] = Protocol.build_fx_event(Protocol.FX_EVENT_TYPE.BLADE_BREAK, {
      ownerId = userId,
      attackerId = userId,
      slot = targetSlot - 1,
      remainingBlades = Stats.count_alive_blades(player),
      x = px or 0.0,
      z = pz or 0.0,
    })
    ports.sync_player(player, now)
    ports.send_hud(player, now)
    return { ok = true }
  elseif action == "break_all_blades" then
    player.blades = player.blades or {}
    for i = 1, player.stats.bladeCount do
      player.blades[i] = 0
    end
    if (player.reforgeEnd or 0.0) <= 0.0 then
      player.reforgeEnd = now + Config.REFORGE_DURATION
    end
    ports.sync_player(player, now)
    ports.send_hud(player, now)
    return { ok = true }
  elseif action == "refill_blades" then
    Stats.refill_blades(player)
    ports.sync_player(player, now)
    ports.send_hud(player, now)
    return { ok = true }
  elseif action == "damage_self_half" then
    local dmg = (player.health > 1)
      and math.min(player.health - 1, math.max(1, math.floor(player.health * 0.5)))
      or 0
    local out = StateMatrix.apply_damage(player, dmg, now)
    ports.sync_player(player, now)
    ports.send_hud(player, now)
    return { ok = true, applied = out.applied == true }
  elseif action == "kill_self" then
    player.invulnerableEnd = 0.0
    ports.kill_player(player, now, fxEvents)
    return { ok = true }
  elseif action == "add_kill" then
    ports.set_sandbox_kills(player, (player.killCount or 0) + 1, now)
    ports.recompute_and_sync_leader(now)
    ports.send_hud(player, now)
    return { ok = true }
  elseif action == "give_held_item" then
    Stats.apply_held_item(player, cmd.itemId)
    ports.sync_player(player, now)
    ports.send_hud(player, now)
    return { ok = true }
  elseif action == "spawn_ice" then
    if (self.gmSpawnedIceCount or 0) >= Config.GM_MAX_SPAWNED_ICE then
      return { ok = false, reason = "quota_exceeded" }
    end
    local sx, sy, sz = self:_get_gm_spawn_pos(userId, Config.GM_SPAWN_FORWARD_DIST)
    local id = ports.spawn_gm_ice(cmd.kind, sx, sy, sz)
    self.gmSpawnedIceCount = (self.gmSpawnedIceCount or 0) + 1
    return { ok = true, iceId = id }
  elseif action == "spawn_loot_drop" then
    if (self.gmSpawnedDropCount or 0) >= Config.GM_MAX_SPAWNED_DROPS then
      return { ok = false, reason = "quota_exceeded" }
    end
    local sx, sy, sz = self:_get_gm_spawn_pos(userId, Config.GM_SPAWN_FORWARD_DIST)
    ports.spawn_gm_drop(sx, sy, sz, now, fxEvents)
    return { ok = true }
  elseif action == "clear_spawned" then
    self:clear_gm_spawned()
    return { ok = true }
  elseif action == "spawn_dummy" then
    return self:_gm_spawn_dummy(userId, cmd.preset, now)
  elseif action == "spawn_dummy_batch" then
    return self:_gm_spawn_dummy_batch(cmd.preset, cmd.count, now)
  elseif action == "dummy_action" then
    return self:_gm_dummy_action(userId, cmd.op, now)
  elseif action == "clear_dummies" then
    self:clear_all_dummies(now)
    return { ok = true }
  elseif action == "ai_set_enabled" then
    local enabled = (cmd.enabled == "on" or cmd.enabled == true)
    local actual = ports.set_ai_enabled(enabled)
    return { ok = true, enabled = actual }
  elseif action == "ai_set_target" then
    local target = ports.set_ai_target_population(cmd.count)
    return { ok = true, targetPopulation = target }
  elseif action == "ai_clear_bots" then
    local removed = ports.clear_all_bots()
    return { ok = true, removed = removed }
  elseif action == "ai_toggle_dummy_brain" then
    return ports.toggle_dummy_brain(cmd.dummyUid, cmd.enabled, cmd.tier)
  elseif action == "reset_sandbox" then
    self:clear_all_dummies(now, { skipLeaderSync = true })
    self:clear_gm_spawned()
    ports.reset_player_for_sandbox(player, now)
    return { ok = true }
  end

  return { ok = false, reason = "unknown_action" }
end

function GmSandbox:on_gm_command(userId, payload, isStudio)
  if isStudio ~= true then
    return { ok = false, reason = "not_studio" }
  end
  if not userId or Config.is_virtual_user_id(userId) then
    return { ok = false, reason = "invalid_sender" }
  end
  local ports = self.ports
  local player = ports.get_player(userId)
  if not player then
    return { ok = false, reason = "missing_player" }
  end

  local valid, cmdOrErr = GmProtocol.validate_command(payload)
  if not valid then
    local actionName = type(payload) == "table" and type(payload.action) == "string" and payload.action or nil
    if ports.send_ui then
      ports.send_ui(userId, GmProtocol.build_ack(false, actionName, cmdOrErr))
    end
    return { ok = false, reason = cmdOrErr }
  end

  local cmd = cmdOrErr
  if (not GM_ANY_STATE_ACTIONS[cmd.action]) and player.state ~= Config.PLAYER_STATE.ALIVE then
    if ports.send_ui then
      ports.send_ui(userId, GmProtocol.build_ack(false, cmd.action, "player_dead"))
    end
    return { ok = false, reason = "player_dead" }
  end

  local now = ports.now()
  local fxEvents = {}
  local res = self:_execute_gm_action(player, cmd, now, fxEvents)

  if #fxEvents > 0 and ports.broadcast_fx then
    ports.broadcast_fx(fxEvents)
  end
  if ports.send_ui then
    local ack = GmProtocol.build_ack(res.ok == true, cmd.action, res.reason, {
      spawned = res.spawned,
      requested = res.requested,
      target = res.targetPopulation,
    })
    ports.send_ui(userId, ack)
  end

  return res
end

return GmSandbox
