-- 竞技场机器人（ArenaBot）零分配局部感知器：复用 20x20 playerGrid 与增量 iceGrid（零引擎依赖）
local Config = require("common.blade100.config")
local AiConfig = require("common.blade100.ai_config")
local StateMatrix = require("common.blade100.state_matrix")
local AiEvaluator = require("common.blade100.ai_evaluator")

local AiPerception = {}

local floor = math.floor
local sqrt = math.sqrt
local abs = math.abs
local pairs = pairs

local TIME_EPS = 1e-9

---创建 Bot 私有的可复用感知结果缓冲（零热路径表分配）
function AiPerception.new_buffer()
  local threats = {}
  for i = 1, AiConfig.THREAT_TOP_K do
    threats[i] = {
      userId = nil,
      player = nil,
      x = 0.0,
      y = 0.0,
      z = 0.0,
      vx = 0.0,
      vz = 0.0,
      dist = 0.0,
      distSq = 0.0,
      rOut = 0.0,
      power = 0.0,
      advRatio = 1.0,
      aliveBlades = 0,
      hp = 0.0,
      maxHp = 100.0,
      walkSpeed = 6.0,
      shielded = false,
      stunned = false,
      slowed = false,
      threatScore = 0.0,
    }
  end

  local nearObstacles = {}
  for i = 1, AiConfig.OBSTACLE_AVOID_MAX do
    nearObstacles[i] = {
      id = nil,
      x = 0.0,
      z = 0.0,
      radius = Config.ICE_BLOCK_RADIUS,
      distSq = 0.0,
    }
  end

  return {
    selfX = 0.0,
    selfY = 0.0,
    selfZ = 0.0,
    selfROut = 0.0,
    selfPower = 0.0,
    selfAliveBlades = 0,
    selfBladeDamageRatio = 0.0,
    selfHpRatio = 1.0,
    selfShielded = false,
    selfShieldRemain = 0.0,
    selfStunned = false,
    selfSlowed = false,
    threatCount = 0,
    threats = threats,
    primaryThreat = nil,
    bestTarget = nil,
    bestTargetScore = -1.0,
    enemiesInFlashRange = 0,
    enemiesInSnowRange = 0,
    bestIce = nil,
    bestIceX = 0.0,
    bestIceZ = 0.0,
    bestIceDist = 0.0,
    bestIceRare = false,
    bestIceHpRatio = 1.0,
    bestOrb = nil,
    bestOrbX = 0.0,
    bestOrbZ = 0.0,
    bestOrbDist = 0.0,
    bestOrbValue = 1.0,
    bestOrbThreatNear = false,
    nearObstacleCount = 0,
    nearObstacles = nearObstacles,
    leaderUid = nil,
    leaderX = 0.0,
    leaderZ = 0.0,
    leaderDist = 0.0,
    leaderAdvRatio = 1.0,
    leaderValid = false,
  }
end

local function compute_grid_cell(x, z)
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

local function update_enemy_velocity(aiState, enemyUid, ex, ez, now, canPredict)
  if not canPredict or not aiState then
    return 0.0, 0.0
  end
  local cache = aiState.enemyPosCache
  if not cache then
    return 0.0, 0.0
  end
  local rec = cache[enemyUid]
  local vx, vz = 0.0, 0.0
  if rec then
    local dt = now - rec.t
    if dt >= 0.03 and dt <= 1.2 then
      vx = (ex - rec.x) / dt
      vz = (ez - rec.z) / dt
      -- 钳制异常瞬移产生的速度毛刺
      local spdSq = vx * vx + vz * vz
      if spdSq > 400.0 then
        vx, vz = 0.0, 0.0
      end
    end
    rec.x = ex
    rec.z = ez
    rec.t = now
  else
    -- 限制缓存表大小，避免长时间运行后累积僵尸键
    local count = aiState.enemyPosCacheCount or 0
    if count >= 24 then
      for k in pairs(cache) do
        cache[k] = nil
      end
      count = 0
    end
    cache[enemyUid] = { x = ex, z = ez, t = now }
    aiState.enemyPosCacheCount = count + 1
  end
  return vx, vz
end

local function insert_threat_sorted(outBuf, maxK, threatScore, enemySnap, enemyPlayer, ex, ey, ez, vx, vz, dist, distSq, ePower, advRatio, aliveBlades, shielded, stunned, slowed)
  local count = outBuf.threatCount
  local threats = outBuf.threats
  local insertPos = nil

  if count < maxK then
    count = count + 1
    outBuf.threatCount = count
    insertPos = count
  elseif threatScore > threats[maxK].threatScore then
    insertPos = maxK
  else
    return nil
  end

  while insertPos > 1 and threatScore > threats[insertPos - 1].threatScore do
    local tmp = threats[insertPos]
    threats[insertPos] = threats[insertPos - 1]
    threats[insertPos - 1] = tmp
    insertPos = insertPos - 1
  end

  local slot = threats[insertPos]
  slot.userId = enemySnap.userId
  slot.player = enemyPlayer
  slot.x = ex
  slot.y = ey
  slot.z = ez
  slot.vx = vx
  slot.vz = vz
  slot.dist = dist
  slot.distSq = distSq
  slot.rOut = enemySnap.rOut or (Config.BODY_RADIUS + (enemyPlayer.stats and enemyPlayer.stats.bladeLength or Config.BASE_BLADE_LENGTH))
  slot.power = ePower
  slot.advRatio = advRatio
  slot.aliveBlades = aliveBlades
  slot.hp = enemyPlayer.health or 0.0
  slot.maxHp = (enemyPlayer.stats and enemyPlayer.stats.maxHealth) or Config.BASE_MAX_HEALTH
  slot.walkSpeed = (enemyPlayer.stats and enemyPlayer.stats.walkSpeed) or Config.BASE_WALK_SPEED
  slot.shielded = shielded
  slot.stunned = stunned
  slot.slowed = slowed
  slot.threatScore = threatScore
  return slot
end

local function eval_reward_priority(bot, rewardKind, rewardId, selfHpRatio)
  if not rewardId or rewardId == "" then
    return 1.0
  end
  local stats = bot and bot.stats
  if rewardKind == "held" then
    local hasHeld = bot and bot.heldItem ~= nil and bot.heldItem ~= ""
    if not hasHeld then
      if rewardId == Config.HELD_ITEM.FLASHBANG or rewardId == Config.HELD_ITEM.SNOWBALL then
        return 1.40
      end
      return 1.30
    end
    return 0.92
  end
  if rewardId == "blade_level" then
    if stats and (stats.bladeLevel or 1) >= Config.MAX_LEVEL then
      return (selfHpRatio < 0.75) and 0.90 or 0.65
    end
    return 1.35
  elseif rewardId == "blade_count" then
    if stats and (stats.bladeCount or 3) >= Config.MAX_BLADE_COUNT then
      return (selfHpRatio < 0.75) and 0.90 or 0.65
    end
    return 1.30
  elseif rewardId == "shield" then
    return (selfHpRatio < 0.65) and 1.45 or 1.25
  elseif rewardId == "heal_all" then
    return (selfHpRatio < 0.60) and 1.50 or 0.85
  elseif rewardId == "blade_speed" or rewardId == "blade_length" then
    return 1.15
  elseif rewardId == "walk_speed" or rewardId == "max_health" then
    return 1.08
  end
  return 1.0
end

local function scan_ice_ring(outBuf, iceGrid, cx, cz, ring, selfX, selfZ, needObstacles, selfPower, bot, selfHpRatio)
  local gridSize = Config.GRID_SIZE
  local maxIdx = gridSize - 1
  local xMin = cx - ring
  local xMax = cx + ring
  local zMin = cz - ring
  local zMax = cz + ring
  if xMin < 0 then xMin = 0 end
  if xMax > maxIdx then xMax = maxIdx end
  if zMin < 0 then zMin = 0 end
  if zMax > maxIdx then zMax = maxIdx end

  local cells = iceGrid.cells
  local lens = iceGrid.lens
  local obsDistSqMax = AiConfig.OBSTACLE_AVOID_DIST * AiConfig.OBSTACLE_AVOID_DIST
  local obsMax = AiConfig.OBSTACLE_AVOID_MAX
  local bestIce = outBuf.bestIce
  local bestIceScore = -1.0

  for gx = xMin, xMax do
    local rowBase = gx * gridSize
    for gz = zMin, zMax do
      -- 若扩展至外环（ring == 2），跳过内圈已扫描的 3x3
      if ring <= 1 or abs(gx - cx) == ring or abs(gz - cz) == ring then
        local key = rowBase + gz
        local len = lens[key]
        if len and len > 0 then
          local bucket = cells[key]
          for i = 1, len do
            local block = bucket[i]
            if block and (block.hp or 0) > 0 then
              local dx = block.x - selfX
              local dz = block.z - selfZ
              local d2 = dx * dx + dz * dz
              if needObstacles and d2 <= obsDistSqMax and outBuf.nearObstacleCount < obsMax then
                local oi = outBuf.nearObstacleCount + 1
                outBuf.nearObstacleCount = oi
                local ob = outBuf.nearObstacles[oi]
                ob.id = block.id
                ob.x = block.x
                ob.z = block.z
                ob.radius = block.radius or Config.ICE_BLOCK_RADIUS
                ob.distSq = d2
              end

              local dist = sqrt(d2)
              local isRare = block.kind == Config.ICE_KIND.RARE
              local maxHp = block.maxHp or (isRare and Config.ICE_RARE_HP or Config.ICE_NORMAL_HP)
              local hpRatio = maxHp > 0 and (block.hp / maxHp) or 1.0
              local rarityBonus = isRare and 1.35 or 1.0
              local previewBonus = eval_reward_priority(bot, block.rewardKind, block.rewardId, selfHpRatio)
              -- 残血冰块优先级提高，前期弱刀时稍微降低高血稀有冰权重以免原地刮痧过久
              local earlyRarePenalty = (isRare and selfPower < 95.0) and 0.85 or 1.0
              local score = rarityBonus * previewBonus * earlyRarePenalty * (1.0 + 0.35 * (1.0 - hpRatio)) / (dist + 6.0)
              if score > bestIceScore then
                bestIceScore = score
                bestIce = block
                outBuf.bestIce = block
                outBuf.bestIceX = block.x
                outBuf.bestIceZ = block.z
                outBuf.bestIceDist = dist
                outBuf.bestIceRare = isRare
                outBuf.bestIceHpRatio = hpRatio
              end
            end
          end
        end
      end
    end
  end

  return bestIce ~= nil
end

---执行一次零分配局部环境感知，写入 outBuf
function AiPerception.perceive(botSnap, aiState, worldView, now, lodLevel, outBuf)
  local bot = botSnap.player
  local tier = AiConfig.get_tier(aiState and aiState.tier)
  local sx, sy, sz = botSnap.x, botSnap.y or 0.0, botSnap.z

  local selfPower, selfAliveBlades, selfBladeDamageRatio = AiEvaluator.evaluate_power(bot, now, true, tier, nil)
  local maxHp = (bot.stats and bot.stats.maxHealth) or Config.BASE_MAX_HEALTH
  local selfShielded = StateMatrix.is_shielded(bot, now)
  local selfShieldRemain = selfShielded and math.max(0.0, (bot.shieldEnd or 0.0) - now) or 0.0

  outBuf.selfX = sx
  outBuf.selfY = sy
  outBuf.selfZ = sz
  outBuf.selfROut = botSnap.rOut or (Config.BODY_RADIUS + (bot.stats and bot.stats.bladeLength or Config.BASE_BLADE_LENGTH))
  outBuf.selfPower = selfPower
  outBuf.selfAliveBlades = selfAliveBlades
  outBuf.selfBladeDamageRatio = selfBladeDamageRatio
  outBuf.selfHpRatio = maxHp > 0 and math.max(0.0, math.min(1.0, (bot.health or 0.0) / maxHp)) or 0.0
  outBuf.selfShielded = selfShielded
  outBuf.selfShieldRemain = selfShieldRemain
  outBuf.selfStunned = StateMatrix.is_stunned(bot, now)
  outBuf.selfSlowed = StateMatrix.is_slowed(bot, now)

  outBuf.threatCount = 0
  outBuf.primaryThreat = nil
  outBuf.bestTarget = nil
  outBuf.bestTargetScore = -1.0
  outBuf.enemiesInFlashRange = 0
  outBuf.enemiesInSnowRange = 0
  outBuf.bestIce = nil
  outBuf.bestIceDist = 0.0
  outBuf.bestOrb = nil
  outBuf.bestOrbDist = 0.0
  outBuf.bestOrbThreatNear = false
  outBuf.nearObstacleCount = 0
  outBuf.leaderValid = false

  local cx, cz = compute_grid_cell(sx, sz)
  local gridSize = Config.GRID_SIZE
  local maxIdx = gridSize - 1
  local lod = lodLevel or 0

  -- 1. 扫描 20x20 playerGrid 的 3x3 邻域（LOD 2 跳过精细敌情仅做低开销破冰与游荡）
  local playerGrid = worldView.playerGrid
  if lod <= 1 and playerGrid and playerGrid.cells and playerGrid.lens then
    local cells = playerGrid.cells
    local lens = playerGrid.lens
    local xMin = cx > 0 and (cx - 1) or 0
    local xMax = cx < maxIdx and (cx + 1) or maxIdx
    local zMin = cz > 0 and (cz - 1) or 0
    local zMax = cz < maxIdx and (cz + 1) or maxIdx
    local canPredict = (lod == 0) and tier.canPredictVelocity
    local flashRangeSq = Config.FLASHBANG_RADIUS * Config.FLASHBANG_RADIUS
    local snowRangeSq = Config.SNOWBALL_RADIUS * Config.SNOWBALL_RADIUS
    local maxH = Config.MAX_HEIGHT_DIFF
    local selfUid = botSnap.userId

    for gx = xMin, xMax do
      local rowBase = gx * gridSize
      for gz = zMin, zMax do
        local key = rowBase + gz
        local len = lens[key]
        if len and len > 0 then
          local bucket = cells[key]
          for i = 1, len do
            local eSnap = bucket[i]
            if eSnap and eSnap.userId ~= selfUid then
              local ePlayer = eSnap.player
              if ePlayer and StateMatrix.is_alive(ePlayer) then
                local ey = eSnap.y or 0.0
                if abs(sy - ey) <= maxH + 2.0 then
                  local ex, ez = eSnap.x, eSnap.z
                  local dx = ex - sx
                  local dz = ez - sz
                  local d2 = dx * dx + dz * dz
                  if d2 <= 1600.0 then -- 40m 有效感知半径
                    local dist = sqrt(d2)
                    local eShielded = StateMatrix.is_shielded(ePlayer, now)
                    local eStunned = StateMatrix.is_stunned(ePlayer, now)
                    local eSlowed = StateMatrix.is_slowed(ePlayer, now)
                    if not eShielded then
                      if d2 <= flashRangeSq then
                        outBuf.enemiesInFlashRange = outBuf.enemiesInFlashRange + 1
                      end
                      if d2 <= snowRangeSq then
                        outBuf.enemiesInSnowRange = outBuf.enemiesInSnowRange + 1
                      end
                    end

                    local ePower, eAliveBlades = AiEvaluator.evaluate_power(
                      ePlayer, now, false, tier, aiState and aiState.powerBiasSeed
                    )
                    local advRatio = selfPower / (ePower + 10.0)
                    local vx, vz = update_enemy_velocity(aiState, eSnap.userId, ex, ez, now, canPredict)

                    -- 威胁分：越强、越近、非无敌威胁越高
                    local shieldMul = eShielded and 0.12 or 1.0
                    local dangerFactor = (ePower + 15.0) / (selfPower + 15.0)
                    local threatScore = shieldMul * dangerFactor * (32.0 / (dist + 4.0))

                    local slot = insert_threat_sorted(
                      outBuf, AiConfig.THREAT_TOP_K, threatScore,
                      eSnap, ePlayer, ex, ey, ez, vx, vz, dist, d2,
                      ePower, advRatio, eAliveBlades, eShielded, eStunned, eSlowed
                    )

                    -- 追杀候选：非无敌、自身优势或对方脆弱
                    if slot and not eShielded and dist <= 32.0 then
                      local vulnBonus = (eAliveBlades == 0 or (ePlayer.health or 0) <= ((ePlayer.stats and ePlayer.stats.maxHealth or 100) * 0.35)) and 1.35 or 1.0
                      local ccBonus = (eStunned or eSlowed) and 1.25 or 1.0
                      local targetScore = advRatio * vulnBonus * ccBonus * (26.0 / (dist + 5.0))
                      if targetScore > outBuf.bestTargetScore then
                        outBuf.bestTargetScore = targetScore
                        outBuf.bestTarget = slot
                      end
                    end
                  end
                end
              end
            end
          end
        end
      end
    end

    if outBuf.threatCount > 0 then
      outBuf.primaryThreat = outBuf.threats[1]
    end
  end

  -- 2. 扫描增量 iceGrid（先 3x3；若未发现冰块且 LOD <= 1 扩展至 5x5）
  local iceGrid = worldView.iceGrid
  local selfHpRatio = outBuf.selfHpRatio
  if iceGrid and iceGrid.cells and iceGrid.lens then
    local found = scan_ice_ring(outBuf, iceGrid, cx, cz, 1, sx, sz, lod <= 1, selfPower, bot, selfHpRatio)
    if not found and lod <= 1 then
      scan_ice_ring(outBuf, iceGrid, cx, cz, 2, sx, sz, false, selfPower, bot, selfHpRatio)
    end
  end

  -- 3. 扫描世界掉落物（优先走 20m×20m 增量 dropGrid 3x3 邻域，兼容旧 worldDrops/soulOrbs 表）
  outBuf.bestOrbValue = 1.0
  if lod <= 1 then
    local bestOrb = nil
    local bestOrbDist = 36.0
    local bestOrbScore = -1.0
    local bestOrbVal = 1.0
    local maxDropDistSq = 36.0 * 36.0

    local function consider_drop(drop)
      if not drop then
        return
      end
      if drop.expireAt ~= nil and (drop.expireAt - TIME_EPS) <= now then
        return
      end
      -- 防瞬吸期内允许提前 0.5s 开始靠近，避免傻站等待
      if drop.unlockAt ~= nil and (drop.unlockAt - now) > 0.50 then
        return
      end
      local dx = drop.x - sx
      local dz = drop.z - sz
      local d2 = dx * dx + dz * dz
      if d2 < maxDropDistSq then
        local dist = sqrt(d2)
        local val = eval_reward_priority(bot, drop.rewardKind, drop.rewardId, selfHpRatio)
        local score = val / (dist + 4.0)
        if score > bestOrbScore then
          bestOrbScore = score
          bestOrbDist = dist
          bestOrbVal = val
          bestOrb = drop
        end
      end
    end

    local dropGrid = worldView.dropGrid
    if dropGrid and dropGrid.cells and dropGrid.lens then
      local cells = dropGrid.cells
      local lens = dropGrid.lens
      local xMin = cx > 0 and (cx - 1) or 0
      local xMax = cx < maxIdx and (cx + 1) or maxIdx
      local zMin = cz > 0 and (cz - 1) or 0
      local zMax = cz < maxIdx and (cz + 1) or maxIdx
      for gx = xMin, xMax do
        local rowBase = gx * gridSize
        for gz = zMin, zMax do
          local key = rowBase + gz
          local len = lens[key]
          if len and len > 0 then
            local bucket = cells[key]
            for i = 1, len do
              consider_drop(bucket[i])
            end
          end
        end
      end
    else
      local drops = worldView.worldDrops or worldView.soulOrbs
      if drops then
        for _, drop in pairs(drops) do
          consider_drop(drop)
        end
      end
    end

    if bestOrb then
      outBuf.bestOrb = bestOrb
      outBuf.bestOrbX = bestOrb.x
      outBuf.bestOrbZ = bestOrb.z
      outBuf.bestOrbDist = bestOrbDist
      outBuf.bestOrbValue = bestOrbVal
      -- 检查掉落物 8m 内是否有优势强敌蹲守
      local threats = outBuf.threats
      for i = 1, outBuf.threatCount do
        local t = threats[i]
        if not t.shielded and t.advRatio < 0.90 then
          local odx = t.x - bestOrb.x
          local odz = t.z - bestOrb.z
          if odx * odx + odz * odz <= 64.0 then
            outBuf.bestOrbThreatNear = true
            break
          end
        end
      end
    end
  end

  -- 4. 读取全局榜首信息（供 HuntLeader 决策）
  local leaderInfo = worldView.leaderInfo
  if leaderInfo and leaderInfo.userId and leaderInfo.userId ~= botSnap.userId and leaderInfo.x ~= nil then
    local ldx = leaderInfo.x - sx
    local ldz = leaderInfo.z - sz
    local lDist = sqrt(ldx * ldx + ldz * ldz)
    outBuf.leaderUid = leaderInfo.userId
    outBuf.leaderX = leaderInfo.x
    outBuf.leaderZ = leaderInfo.z
    outBuf.leaderDist = lDist
    if leaderInfo.player and StateMatrix.is_alive(leaderInfo.player) and not StateMatrix.is_shielded(leaderInfo.player, now) then
      local lPower = AiEvaluator.evaluate_power(leaderInfo.player, now, false, tier, aiState and aiState.powerBiasSeed)
      outBuf.leaderAdvRatio = selfPower / (lPower + 10.0)
      outBuf.leaderValid = true
    end
  end

  return outBuf
end

return AiPerception
