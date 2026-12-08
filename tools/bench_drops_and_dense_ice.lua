-- 《百人转刀大比拼》统一世界掉落物 + 高密预览冰箱 百人峰值性能压测原型
-- 复用 tools/bench_blade100.lua 思路，不修改任何生产代码，评估 30Hz 服务端与 60fps 客户端开销
-- 用法：lua tools/bench_drops_and_dense_ice.lua

local function setup_package_path()
  local sep = package.config:sub(1, 1)
  local add = "./?.lua;./?/init.lua"
  if sep == "\\" then
    add = ".\\?.lua;.\\?\\init.lua;./?.lua;./?/init.lua"
  end
  package.path = add .. ";" .. package.path
end
setup_package_path()

local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
local Stats = require("common.kernel.api").Stats
local Combat = require("server.combat_arena.api").Combat
local Rng = require("server.core.api").Rng
local Spawner = require("server.combat_arena.api").Spawner

local floor = math.floor
local cos = math.cos
local sin = math.sin
local abs = math.abs
local min = math.min
local max = math.max
local sqrt = math.sqrt
local TWO_PI = math.pi * 2.0

local HALF = Config.ARENA_HALF_EXTENT
local GRID_SIZE = Config.GRID_SIZE
local INV_CELL = 1.0 / Config.GRID_CELL_SIZE
local MAX_IDX = GRID_SIZE - 1
local FIXED_DT = Config.FIXED_DT
local DROP_RADIUS = 1.1
local DROP_PICKUP_DELAY = 0.35
local DROP_TTL = 25.0
local DROP_SCATTER_MIN = 2.2
local DROP_SCATTER_MAX = 4.2
local DROP_MAX_GLOBAL = 240 -- 全局掉落物硬上限（FIFO 淘汰最早过期项）

local function grid_cell(x, z)
  local cx = floor((x + HALF) * INV_CELL)
  local cz = floor((z + HALF) * INV_CELL)
  if cx < 0 then cx = 0 elseif cx > MAX_IDX then cx = MAX_IDX end
  if cz < 0 then cz = 0 elseif cz > MAX_IDX then cz = MAX_IDX end
  return cx, cz
end

local function make_drop_grid()
  return { cells = {}, lens = {} }
end

local function drop_grid_add(g, d)
  local cx, cz = grid_cell(d.x, d.z)
  local key = cx * GRID_SIZE + cz
  local bucket = g.cells[key]
  if not bucket then
    bucket = {}
    g.cells[key] = bucket
  end
  local len = (g.lens[key] or 0) + 1
  bucket[len] = d
  g.lens[key] = len
  d._gk = key
  d._gi = len
end

local function drop_grid_remove(g, d)
  local key = d._gk
  if key == nil then return end
  local idx = d._gi
  local bucket = g.cells[key]
  local len = g.lens[key] or 0
  if bucket and idx and idx >= 1 and idx <= len then
    local last = bucket[len]
    if idx ~= len then
      bucket[idx] = last
      if last then last._gi = idx end
    end
    bucket[len] = nil
    g.lens[key] = len - 1
  end
  d._gk = nil
  d._gi = nil
end

local function spawn_world_drop(state, rng, sourceKind, dropKind, dropId, dropType, ox, oy, oz, now, idxInBurst, burstTotal)
  -- 全局硬上限防百人混战实体爆炸：淘汰最早生成的一枚
  if state.dropCount >= state.maxDrops then
    local oldestId, oldestTime = nil, math.huge
    for id, d in pairs(state.drops) do
      if d.createdAt < oldestTime then
        oldestTime = d.createdAt
        oldestId = id
      end
    end
    if oldestId then
      local old = state.drops[oldestId]
      state.drops[oldestId] = nil
      state.dropCount = state.dropCount - 1
      if state.useDropGrid then drop_grid_remove(state.dropGrid, old) end
      state.evicted = state.evicted + 1
    end
  end

  -- 确定性扇形弹射落点（避开出生点正中央，防刚切冰/刚击杀瞬吸看不清掉落物）
  local baseAng = rng.nextFloat() * TWO_PI
  local ang = baseAng + (idxInBurst - 1) * (TWO_PI / max(1, burstTotal))
  local dist = DROP_SCATTER_MIN + rng.nextFloat() * (DROP_SCATTER_MAX - DROP_SCATTER_MIN)
  local tx, tz = Geometry.clamp_to_safe_zone(ox + cos(ang) * dist, oz + sin(ang) * dist)

  state.nextDropId = state.nextDropId + 1
  local id = state.nextDropId
  local drop = {
    id = id,
    sourceKind = sourceKind, -- "ice" | "kill"
    dropKind = dropKind,     -- "upgrade" | "held"
    dropId = dropId,
    dropType = dropType,
    x = tx,
    y = oy or Config.SPAWN_DEFAULT_Y,
    z = tz,
    spawnX = ox,
    spawnZ = oz,
    createdAt = now,
    pickupReadyAt = now + DROP_PICKUP_DELAY,
    expireAt = now + DROP_TTL,
  }
  state.drops[id] = drop
  state.dropCount = state.dropCount + 1
  if state.dropCount > state.peakDrops then
    state.peakDrops = state.dropCount
  end
  if state.useDropGrid then
    drop_grid_add(state.dropGrid, drop)
  end
  state.spawnedDrops = state.spawnedDrops + 1
  return drop
end

-- 击杀掉落：从受害者升级过的局内属性池随机抽取 min(3, totalUpgrades) 件（不重复抽超已升次数）
local function spawn_kill_drops(state, rng, victimRunStats, vx, vy, vz, now)
  local bag = {}
  local keys = {
    { k = "lv", t = 1, id = "blade_level" },
    { k = "cnt", t = 2, id = "blade_count" },
    { k = "spd", t = 3, id = "blade_speed" },
    { k = "len", t = 4, id = "blade_length" },
    { k = "move", t = 5, id = "walk_speed" },
    { k = "hp", t = 6, id = "max_health" },
  }
  for i = 1, #keys do
    local entry = keys[i]
    local n = victimRunStats[entry.k] or 0
    for _ = 1, n do
      bag[#bag + 1] = entry
    end
  end
  local total = #bag
  if total == 0 then
    return 0
  end
  local dropN = min(3, total)
  -- Fisher-Yates 部分洗牌（确定性 RNG）
  for i = 1, dropN do
    local j = i + floor(rng.nextFloat() * (total - i + 1))
    bag[i], bag[j] = bag[j], bag[i]
    local chosen = bag[i]
    spawn_world_drop(state, rng, "kill", "upgrade", chosen.id, chosen.t, vx, vy, vz, now, i, dropN)
  end
  return dropN
end

local function build_scenario(spec)
  local rng = Rng.new(spec.seed or 20261207)
  local state = {
    useDropGrid = spec.useDropGrid,
    maxDrops = spec.maxDrops or DROP_MAX_GLOBAL,
    players = {},
    snapshots = {},
    playerGrid = { cells = {}, lens = {}, usedKeys = {}, usedCount = 0, coordX = {}, coordZ = {}, maxROut = 0, snapCount = 0 },
    iceBlocks = {},
    iceCount = 0,
    nextIceId = 0,
    drops = {},
    dropCount = 0,
    nextDropId = 0,
    dropGrid = make_drop_grid(),
    peakDrops = 0,
    spawnedDrops = 0,
    pickedDrops = 0,
    expiredDrops = 0,
    evicted = 0,
    iceBreaks = 0,
    kills = 0,
    pickupChecks = 0,
  }

  -- 100 名玩家分簇分布并持续移动
  local clusters = 6
  for i = 1, spec.playerCount do
    local c = (i - 1) % clusters
    local inC = floor((i - 1) / clusters)
    local cx = -125.0 + c * 50.0
    local cz = ((c % 2 == 0) and -45.0 or 45.0)
    local ang = inC * 2.399963229728653
    local rad = 4.0 + (inC % 7) * 3.2
    local x, z = Geometry.clamp_to_safe_zone(cx + cos(ang) * rad, cz + sin(ang) * rad)
    local runStats = { lv = 4, cnt = 3, spd = 3, len = 2, move = 2, hp = 3 }
    local computed = Stats.compute(nil, runStats, false)
    local p = {
      userId = "p_" .. i,
      state = Config.PLAYER_STATE.ALIVE,
      permStats = { lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 },
      runStats = runStats,
      stats = computed,
      health = computed.maxHealth,
      blades = {},
      shieldEnd = 0.0,
    }
    Stats.refill_blades(p)
    local snap = {
      userId = p.userId,
      player = p,
      x = x,
      y = Config.SPAWN_DEFAULT_Y,
      z = z,
      vx = cos(i * 1.1) * 7.5,
      vz = sin(i * 1.1) * 7.5,
      rIn = Config.BODY_RADIUS,
      rOut = Config.BODY_RADIUS + computed.bladeLength,
      thetaPrev = (i * 0.4) % TWO_PI,
      dTheta = computed.bladeSpeedRad * FIXED_DT,
    }
    state.players[i] = p
    state.snapshots[i] = snap
  end

  -- 预刷高密冰箱（前置 roll 决定内部道具，供客户端直接预览！）
  for i = 1, spec.iceCount do
    local ix = -175.0 + rng.nextFloat() * 350.0
    local iz = -175.0 + rng.nextFloat() * 350.0
    local kind = Spawner.roll_ice_kind(rng.nextFloat)
    local previewDrop = Spawner.roll_ice_drop(kind, rng.nextFloat)
    local maxHp = (kind == Config.ICE_KIND.RARE) and Config.ICE_RARE_HP or Config.ICE_NORMAL_HP
    state.nextIceId = i
    state.iceBlocks[i] = {
      id = i,
      kind = kind,
      x = ix,
      y = Config.SPAWN_DEFAULT_Y,
      z = iz,
      hp = maxHp,
      maxHp = maxHp,
      -- 前置 roll 好的内含道具，冰箱一出生即确定外观预览
      previewKind = previewDrop.kind,
      previewId = previewDrop.id,
      previewType = previewDrop.type,
    }
    state.iceCount = state.iceCount + 1
  end

  -- 预铺初始世界掉落物（模拟激战稳态峰值）
  for i = 1, spec.initDrops do
    local dx = -165.0 + rng.nextFloat() * 330.0
    local dz = -165.0 + rng.nextFloat() * 330.0
    spawn_world_drop(state, rng, "ice", "upgrade", "blade_level", 1, dx, 2.0, dz, 95.0, 1, 1)
  end

  return state, rng
end

local function step_player_grid(state)
  local g = state.playerGrid
  for i = 1, g.usedCount do
    g.lens[g.usedKeys[i]] = 0
  end
  local used = 0
  local maxROut = 0.0
  local snaps = state.snapshots
  local n = #snaps
  for i = 1, n do
    local s = snaps[i]
    -- 模拟移动反弹
    local nx = s.x + s.vx * FIXED_DT
    local nz = s.z + s.vz * FIXED_DT
    if nx < -180 or nx > 180 then s.vx = -s.vx; nx = max(-180, min(180, nx)) end
    if nz < -180 or nz > 180 then s.vz = -s.vz; nz = max(-180, min(180, nz)) end
    s.x, s.z = nx, nz
    s.thetaPrev = (s.thetaPrev + s.dTheta) % TWO_PI
    if s.rOut > maxROut then maxROut = s.rOut end
    local cx, cz = grid_cell(nx, nz)
    g.coordX[i], g.coordZ[i] = cx, cz
    local key = cx * GRID_SIZE + cz
    local len = g.lens[key] or 0
    if len == 0 then
      used = used + 1
      g.usedKeys[used] = key
    end
    local bucket = g.cells[key]
    if not bucket then bucket = {}; g.cells[key] = bucket end
    len = len + 1
    bucket[len] = s
    g.lens[key] = len
  end
  g.usedCount = used
  g.maxROut = maxROut
  g.snapCount = n
end

local function step_drops_pickup(state, now)
  local bodyReach = Config.BODY_RADIUS + DROP_RADIUS
  local bodyReachSq = bodyReach * bodyReach
  local snaps = state.snapshots

  if state.useDropGrid then
    -- 玩家查周围 1 格内掉落物（或掉落物查 playerGrid，此处按玩家查 dropGrid，因掉落物不移动只需更新一次）
    local cells = state.dropGrid.cells
    local lens = state.dropGrid.lens
    local coordX = state.playerGrid.coordX
    local coordZ = state.playerGrid.coordZ
    for i = 1, #snaps do
      local s = snaps[i]
      local cx, cz = coordX[i], coordZ[i]
      local xMin = cx > 0 and (cx - 1) or 0
      local xMax = cx < MAX_IDX and (cx + 1) or MAX_IDX
      local zMin = cz > 0 and (cz - 1) or 0
      local zMax = cz < MAX_IDX and (cz + 1) or MAX_IDX
      for gx = xMin, xMax do
        local rowBase = gx * GRID_SIZE
        for gz = zMin, zMax do
          local key = rowBase + gz
          local len = lens[key]
          if len and len > 0 then
            local bucket = cells[key]
            local bi = 1
            while bi <= len do
              local d = bucket[bi]
              state.pickupChecks = state.pickupChecks + 1
              if now >= d.pickupReadyAt then
                local dx = s.x - d.x
                local dz = s.z - d.z
                if dx * dx + dz * dz <= bodyReachSq then
                  state.drops[d.id] = nil
                  state.dropCount = state.dropCount - 1
                  drop_grid_remove(state.dropGrid, d)
                  state.pickedDrops = state.pickedDrops + 1
                  len = lens[key] or 0
                  -- 当前槽被末尾覆盖，继续检查 bi
                else
                  bi = bi + 1
                end
              else
                bi = bi + 1
              end
            end
          end
        end
      end
    end
  else
    -- 线性遍历（现行 soulOrbs 做法对比）
    local toRemove = {}
    for id, d in pairs(state.drops) do
      if now >= d.pickupReadyAt then
        for i = 1, #snaps do
          local s = snaps[i]
          state.pickupChecks = state.pickupChecks + 1
          local dx = s.x - d.x
          local dz = s.z - d.z
          if dx * dx + dz * dz <= bodyReachSq then
            toRemove[#toRemove + 1] = id
            break
          end
        end
      end
    end
    for i = 1, #toRemove do
      state.drops[toRemove[i]] = nil
      state.dropCount = state.dropCount - 1
      state.pickedDrops = state.pickedDrops + 1
    end
  end
end

local function step_expire_drops(state, now)
  local expired = {}
  for id, d in pairs(state.drops) do
    if now >= d.expireAt then
      expired[#expired + 1] = d
    end
  end
  for i = 1, #expired do
    local d = expired[i]
    state.drops[d.id] = nil
    state.dropCount = state.dropCount - 1
    if state.useDropGrid then drop_grid_remove(state.dropGrid, d) end
    state.expiredDrops = state.expiredDrops + 1
  end
end

local function run_server_bench(spec)
  local ticks = 300 -- 10 秒 30Hz 模拟
  local runs = 5
  local times = {}
  local lastState

  for r = 1, runs do
    local state, rng = build_scenario(spec)
    collectgarbage("collect")
    local memBefore = collectgarbage("count")
    local t0 = os.clock()
    local now = 100.0

    for tick = 1, ticks do
      now = now + FIXED_DT
      step_player_grid(state)

      -- 模拟每帧冰块破冰产生 1 个掉落物（按 spec.iceBreaksPerSec）
      if spec.iceBreaksPerTick > 0 and (tick % spec.iceBreakStride == 0) then
        for b = 1, spec.iceBreaksPerTick do
          local s = state.snapshots[((tick * 7 + b) % #state.snapshots) + 1]
          local drop = Spawner.roll_ice_drop("normal", rng.nextFloat)
          spawn_world_drop(state, rng, "ice", drop.kind, drop.id, drop.type, s.x, s.y, s.z, now, 1, 1)
          state.iceBreaks = state.iceBreaks + 1
        end
      end

      -- 模拟百人激战击杀产生最多 3 个掉落物（按 spec.killsPerSec）
      if spec.killStride > 0 and (tick % spec.killStride == 0) then
        local victim = state.snapshots[(tick % #state.snapshots) + 1]
        spawn_kill_drops(state, rng, victim.player.runStats, victim.x, victim.y, victim.z, now)
        state.kills = state.kills + 1
      end

      -- 拾取判定（统一世界掉落物）
      step_drops_pickup(state, now)

      -- 过期清理（每 10 tick 即 3Hz 扫描一次 vs 每 tick）
      if spec.lazyExpire then
        if tick % 10 == 0 then step_expire_drops(state, now) end
      else
        step_expire_drops(state, now)
      end
    end

    local ms = (os.clock() - t0) * 1000.0
    times[r] = ms / ticks
    state._memDelta = collectgarbage("count") - memBefore
    lastState = state
  end

  table.sort(times)
  local med = times[math.ceil(#times / 2)]
  print(string.format(
    "[%-28s] med=%.4f ms/tick | mem=%6.1fKB | peakDrops=%3d | checks/t=%5d | spawn=%3d pick=%3d exp=%2d evict=%2d",
    spec.name, med, lastState._memDelta, lastState.peakDrops,
    floor(lastState.pickupChecks / ticks),
    lastState.spawnedDrops, lastState.pickedDrops, lastState.expiredDrops, lastState.evicted
  ))
end

-- 客户端 60m AOI 内高密冰箱预览 + 弹跳掉落物视觉单位数估算
local function run_client_entity_budget()
  print("\n--- 客户端 60m 视距（面积 pi*60^2 ≈ 11,310 m^2，占 370x370 安全区 8.26%）同屏渲染单位预算 ---")
  local areaRatio = (math.pi * 60.0 * 60.0) / (370.0 * 370.0)
  local cases = {
    { name = "现行基线(220冰, 16球, 无预览)", ice = 220, drops = 16, previewUnitsPerIce = 0 },
    { name = "推荐方案A(330冰+内置预览, 160掉落)", ice = 330, drops = 160, previewUnitsPerIce = 1 },
    { name = "提密方案B(390冰+内置预览, 200掉落)", ice = 390, drops = 200, previewUnitsPerIce = 1 },
    { name = "极端峰值(390冰+预览+光效, 240掉落)", ice = 390, drops = 240, previewUnitsPerIce = 1.2 },
  }
  print(string.format("%-38s | %8s | %8s | %10s | %10s", "方案", "全图冰/掉", "视距均冰", "视距均掉", "视距总新增Unit"))
  print(string.rep("-", 90))
  for _, c in ipairs(cases) do
    local visIce = c.ice * areaRatio
    local visDrops = c.drops * areaRatio
    -- 团战热点按 2.2x 局部聚集系数估算峰值
    local peakVisUnits = (visIce * (1 + c.previewUnitsPerIce) + visDrops) * 2.2
    print(string.format(
      "%-38s | %3d / %3d | %8.1f | %8.1f | 均%4.1f / 热点%5.1f",
      c.name, c.ice, c.drops, visIce, visDrops,
      visIce * (1 + c.previewUnitsPerIce) + visDrops, peakVisUnits
    ))
  end
end

print("=== 百人转刀大比拼：统一世界掉落物 + 高密冰箱 30Hz 服务端压测（100人, 300 ticks, n=5） ===")
run_server_bench({ name = "baseline_linear_20drops",    playerCount = 100, iceCount = 220, initDrops = 20,  useDropGrid = false, iceBreaksPerTick = 1, iceBreakStride = 6, killStride = 15, lazyExpire = false, maxDrops = 240 })
run_server_bench({ name = "v2_linear_150drops",         playerCount = 100, iceCount = 330, initDrops = 150, useDropGrid = false, iceBreaksPerTick = 1, iceBreakStride = 2, killStride = 10, lazyExpire = false, maxDrops = 240 })
run_server_bench({ name = "v2_grid_150drops_330ice",    playerCount = 100, iceCount = 330, initDrops = 150, useDropGrid = true,  iceBreaksPerTick = 1, iceBreakStride = 2, killStride = 10, lazyExpire = true,  maxDrops = 240 })
run_server_bench({ name = "v2_grid_240drops_390ice",    playerCount = 100, iceCount = 390, initDrops = 220, useDropGrid = true,  iceBreaksPerTick = 2, iceBreakStride = 2, killStride = 6,  lazyExpire = true,  maxDrops = 240 })
run_server_bench({ name = "v2_linear_240drops_extreme", playerCount = 100, iceCount = 390, initDrops = 220, useDropGrid = false, iceBreaksPerTick = 2, iceBreakStride = 2, killStride = 6,  lazyExpire = false, maxDrops = 240 })

run_client_entity_budget()
