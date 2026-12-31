local Kernel = require("common.kernel.api")
local Config = Kernel.Config
local Geometry = Kernel.Geometry
local SpatialTopology = Kernel.SpatialTopology
local SpatialGrid = require("server.core.api").SpatialGrid
local Spawner = require("server.combat_arena.spawner")

local IceField = {}

local TIME_EPS = 1e-9
local ICE_BLOCK_MAX_RADIUS = Config.ICE_BLOCK_MAX_RADIUS
local ice_block_radius = Config.ice_block_radius
local iceCombatCandBuf = {}

local function find_earliest_ice_hit(snap, ice, iceRadius)
  if not Geometry.height_diff_ok(snap.y, ice.y) then
    return nil
  end
  local radius = iceRadius or ice.radius or ice_block_radius(ice.kind)
  local reach = snap.rOut + radius + 1e-6
  if math.abs(snap.x - ice.x) > reach or math.abs(snap.z - ice.z) > reach then
    return nil
  end
  if not SpatialTopology.is_combat_interaction_clear(
    snap.x, snap.y or 0.0, snap.z,
    ice.x, ice.y or 0.0, ice.z,
    Config.MAX_HEIGHT_DIFF
  ) then
    return nil
  end
  local player = snap.player
  return Geometry.swept_blades_circle_earliest_hit(
    snap.x, snap.z, snap.rIn, snap.rOut,
    snap.thetaPrev, snap.dTheta,
    player.blades, player.stats.bladeCount,
    ice.x, ice.z, radius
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
    dropBag = Spawner.new_drop_bag(),
    poiCooldownUntil = {},
    zoneRecentBrokenAt = {},
    lastBrokenPos = nil,
  }
end

local function record_ice_break(field, ice, now)
  if not field or not ice then
    return
  end
  if ice.tutorialOwnerId ~= nil then
    return
  end
  local tNow = now or 0.0
  local anchorIdx = ice.poiAnchorIdx
  local zone = ice.poiZone
  if anchorIdx == nil and not ice.gmSpawned then
    local matched = Spawner.find_poi_anchor(ice.x, ice.y, ice.z)
    if matched then
      anchorIdx = matched.anchorIdx
      zone = zone or matched.zone
    end
  end
  if anchorIdx ~= nil then
    field.poiCooldownUntil = field.poiCooldownUntil or {}
    field.poiCooldownUntil[anchorIdx] = tNow + (Config.ICE_POI_ANCHOR_COOLDOWN_SEC or 20.0)
  end
  if zone ~= nil then
    field.zoneRecentBrokenAt = field.zoneRecentBrokenAt or {}
    field.zoneRecentBrokenAt[zone] = tNow
  end
  field.lastBrokenPos = { x = ice.x, y = ice.y or 0.0, z = ice.z }
end

function IceField.clear_player(field, userId)
  if not field or not userId then
    return
  end
  for _, cdMap in pairs(field.hitCooldowns) do
    cdMap[userId] = nil
  end
end

function IceField.clear_players(field, userIds)
  for _, cdMap in pairs(field.hitCooldowns) do
    for userId in pairs(cdMap) do
      if userIds[userId] then
        cdMap[userId] = nil
      end
    end
  end
end

function IceField.spawn_gm_ice(field, kind, sx, sy, sz, rand, now)
  local maxHp = (kind == Config.ICE_KIND.RARE) and Config.ICE_RARE_HP or Config.ICE_NORMAL_HP
  local reward = Spawner.roll_ice_drop(kind, rand)
  field.nextId = field.nextId + 1
  local id = "gm_ice_" .. tostring(field.nextId)
  local block = {
    id = id,
    kind = kind,
    radius = ice_block_radius(kind),
    x = sx,
    y = sy,
    z = sz,
    hp = maxHp,
    maxHp = maxHp,
    rewardKind = reward.kind,
    rewardId = reward.id,
    rewardType = reward.type,
    gmSpawned = true,
    spawnTime = now or 0.0,
  }
  field.blocks[id] = block
  field.count = field.count + 1
  SpatialGrid.add(field.grid, block)
  return block
end

function IceField.spawn_tutorial_ice(field, ownerUserId, sx, sy, sz, now)
  local kind = Config.ICE_KIND.NORMAL
  local maxHp = Config.ICE_NORMAL_HP
  field.nextId = field.nextId + 1
  local id = "tutorial_ice_" .. tostring(field.nextId)
  local block = {
    id = id,
    kind = kind,
    radius = ice_block_radius(kind),
    x = sx,
    y = sy,
    z = sz,
    hp = maxHp,
    maxHp = maxHp,
    rewardKind = "upgrade",
    rewardId = "blade_count",
    rewardType = Config.UPGRADE_TYPE.BLADE_COUNT,
    spawnTime = now or 0.0,
    tutorialOwnerId = ownerUserId,
  }
  field.blocks[id] = block
  field.count = field.count + 1
  SpatialGrid.add(field.grid, block)
  return block
end

function IceField.remove_tutorial_ice(field, ownerUserId, onRemoved)
  local ids = {}
  for id, ice in pairs(field.blocks) do
    if ice.tutorialOwnerId ~= nil and tostring(ice.tutorialOwnerId) == tostring(ownerUserId) then
      ids[#ids + 1] = id
    end
  end
  table.sort(ids)
  for i = 1, #ids do
    local id = ids[i]
    local ice = field.blocks[id]
    field.blocks[id] = nil
    field.count = math.max(0, field.count - 1)
    SpatialGrid.remove(field.grid, ice)
    field.hitCooldowns[id] = nil
    if onRemoved then
      onRemoved(id, ice)
    end
  end
  return #ids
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

local function compare_idle_candidates(a, b)
  if a.spawnTime ~= b.spawnTime then
    return a.spawnTime < b.spawnTime
  end
  return tostring(a.id) < tostring(b.id)
end

function IceField.recycle_idle(field, now, alivePositions, onRemoved, opts, userCtx)
  local tNow = now or 0.0
  local l0Ttl = (opts and opts.l0Ttl) or Config.ICE_IDLE_TTL_SEC or 45.0
  local poiTtl = (opts and opts.poiTtl) or Config.ICE_POI_IDLE_TTL_SEC or 35.0
  local safeDist = (opts and opts.safeDist) or Config.ICE_IDLE_RECYCLE_SAFE_DIST or 14.0
  local safeDistSq = safeDist * safeDist
  local maxRecycle = (opts and opts.maxRecycle) or Config.ICE_IDLE_RECYCLE_MAX_PER_CYCLE or 6
  if maxRecycle <= 0 or (field.count or 0) <= 0 then
    return 0
  end

  local nAlive = alivePositions and #alivePositions or 0
  local candidates = nil
  for _, block in pairs(field.blocks) do
    if block and not block.gmSpawned and block.tutorialOwnerId == nil
      and block.hp == block.maxHp and block.spawnTime ~= nil
    then
      local ttl = (SpatialTopology.get_layer_index(block.y) >= 1) and poiTtl or l0Ttl
      if (tNow + TIME_EPS - block.spawnTime) >= ttl then
        local safe = true
        for i = 1, nAlive do
          local pos = alivePositions[i]
          if math.abs((pos.y or 0.0) - (block.y or 0.0)) <= Config.MAX_HEIGHT_DIFF then
            local dx = pos.x - block.x
            local dz = pos.z - block.z
            if dx * dx + dz * dz <= safeDistSq then
              safe = false
              break
            end
          end
        end
        if safe then
          if not candidates then
            candidates = { block }
          else
            candidates[#candidates + 1] = block
          end
        end
      end
    end
  end

  if not candidates then
    return 0
  end
  if #candidates > 1 then
    table.sort(candidates, compare_idle_candidates)
  end

  local nRecycle = math.min(#candidates, maxRecycle)
  for i = 1, nRecycle do
    local block = candidates[i]
    local id = block.id
    field.blocks[id] = nil
    field.count = math.max(0, field.count - 1)
    SpatialGrid.remove(field.grid, block)
    field.hitCooldowns[id] = nil
    if onRemoved then
      onRemoved(id, block, userCtx)
    end
  end
  return nRecycle
end

local function collect_held_stock_counts(blocks, worldDrops)
  local counts = {}
  local order = Config.HELD_ITEM_ORDER
  for i = 1, #order do
    counts[order[i]] = 0
  end
  if blocks then
    for _, b in pairs(blocks) do
      if b and (b.hp or 0) > 0 and b.rewardKind == "held" and counts[b.rewardId] ~= nil then
        counts[b.rewardId] = counts[b.rewardId] + 1
      end
    end
  end
  if worldDrops then
    for _, d in pairs(worldDrops) do
      if d and d.rewardKind == "held" and counts[d.rewardId] ~= nil then
        counts[d.rewardId] = counts[d.rewardId] + 1
      end
    end
  end
  return counts
end

local function resolve_refill_opts(opts)
  if type(opts) == "number" then
    return opts, nil, nil
  end
  if type(opts) == "table" then
    return opts.now or 0.0, opts.worldDrops, opts
  end
  return 0.0, nil, nil
end

function IceField.refill(field, target, alivePositions, rand, onSpawn, opts, userCtx)
  local normalCount = 0
  for _, block in pairs(field.blocks) do
    if block and block.tutorialOwnerId == nil then
      normalCount = normalCount + 1
    end
  end
  local quota = Spawner.refill_quota(normalCount, target)
  if quota <= 0 then
    return 0
  end

  local tNow, worldDrops = resolve_refill_opts(opts)

  field.dropBag = field.dropBag or Spawner.new_drop_bag()
  local stockCounts = collect_held_stock_counts(field.blocks, worldDrops)
  local minQuota, nominalQuota = Spawner.compute_held_quotas(target)
  local stockCtx = {
    counts = stockCounts,
    minQuota = minQuota,
    nominalQuota = nominalQuota,
  }

  local poiState = {
    now = tNow,
    poiCooldownUntil = field.poiCooldownUntil,
    zoneRecentBrokenAt = field.zoneRecentBrokenAt,
    lastBrokenPos = field.lastBrokenPos,
  }

  local spawned = 0
  local poiBudget = math.max(1, math.ceil(quota * 0.45))
  local poiSpawned = 0
  for _ = 1, quota do
    local ix, iy, iz, anchor = nil, nil, nil, nil
    if poiSpawned < poiBudget then
      ix, iy, iz, anchor = Spawner.pick_poi_ice_anchor(field.blocks, alivePositions, rand, poiState)
      if ix ~= nil then
        poiSpawned = poiSpawned + 1
      end
    end
    if ix == nil then
      ix, iy, iz = Spawner.pick_ice_position(field.blocks, alivePositions, rand)
    end
    if ix ~= nil then
      local kind = Spawner.roll_ice_kind(rand, anchor)
      local reward = Spawner.roll_ice_drop_stateful(field.dropBag, kind, rand, anchor, stockCtx)
      local maxHp = (kind == Config.ICE_KIND.RARE) and Config.ICE_RARE_HP or Config.ICE_NORMAL_HP
      field.nextId = field.nextId + 1
      local id = "ice_" .. tostring(field.nextId)
      local block = {
        id = id,
        kind = kind,
        radius = ice_block_radius(kind),
        x = ix,
        y = iy,
        z = iz,
        hp = maxHp,
        maxHp = maxHp,
        rewardKind = reward.kind,
        rewardId = reward.id,
        rewardType = reward.type,
        spawnTime = tNow,
        poiAnchorIdx = anchor and anchor.anchorIdx or nil,
        poiZone = anchor and anchor.zone or nil,
      }
      field.blocks[id] = block
      field.count = field.count + 1
      SpatialGrid.add(field.grid, block)
      if reward.kind == "held" and stockCounts[reward.id] ~= nil then
        stockCounts[reward.id] = stockCounts[reward.id] + 1
      end
      if onSpawn then
        onSpawn(block, userCtx)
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

function IceField.step_refill(field, playerCount, alivePositionsOrFn, rand, opts, onSpawn, onRemoved, userCtx)
  if not IceField.tick_refill(field) then
    return 0, false, 0
  end
  local tNow, _, recycleOpts = resolve_refill_opts(opts)
  local target = Spawner.target_ice_count(playerCount)
  local alivePositions = type(alivePositionsOrFn) == "function" and alivePositionsOrFn(userCtx) or alivePositionsOrFn
  local recycled = IceField.recycle_idle(field, tNow, alivePositions, onRemoved, recycleOpts, userCtx)
  local spawned = IceField.refill(field, target, alivePositions, rand, onSpawn, opts, userCtx)
  return spawned, true, recycled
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

  local iceReachMax = grid.maxROut + ICE_BLOCK_MAX_RADIUS + 1e-6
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
      local iceRadius = ice.radius or ice_block_radius(ice.kind)
      local curReachMax = grid.maxROut + iceRadius + 1e-6
      local candCount = SpatialGrid.query_box_raw(grid, ice.x, ice.z, curReachMax, iceCombatCandBuf)
      local cdMap = cooldowns[iceId]
      local hits = nil
      for bi = 1, candCount do
        local snap = iceCombatCandBuf[bi]
        local ownerAllowed = ice.tutorialOwnerId == nil
          or tostring(snap.userId) == tostring(ice.tutorialOwnerId)
        local lastHit = cdMap and cdMap[snap.userId]
        if ownerAllowed and (not lastHit or (now + TIME_EPS) >= (lastHit + iceCd)) then
          local uHit = find_earliest_ice_hit(snap, ice, iceRadius)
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
            record_ice_break(field, ice, now)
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
