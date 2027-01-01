local Kernel = require("common.kernel.api")
local Config = Kernel.Config
local Stats = Kernel.Stats
local TutorialState = Kernel.TutorialState
local StateMatrix = require("server.core.api").StateMatrix

local RoomSnapshot = {}

local ALIVE_STATE = Config.PLAYER_STATE.ALIVE
local copy_stats = Stats.copy_stats

local function copy_array(src)
  local out = {}
  if type(src) ~= "table" then
    return out
  end
  for i = 1, #src do
    out[i] = src[i]
  end
  return out
end

local function copy_shallow(src)
  if type(src) ~= "table" then
    return nil
  end
  local out = {}
  for k, v in pairs(src) do
    out[k] = v
  end
  return out
end

local function copy_death_snapshot(snap)
  if type(snap) ~= "table" then
    return nil
  end
  local out = {
    deathId = snap.deathId,
    deathSeq = snap.deathSeq,
    userId = snap.userId,
    deathTime = snap.deathTime,
    deathTick = snap.deathTick,
    killerId = snap.killerId,
    isMutualKill = snap.isMutualKill == true,
    pos = type(snap.pos) == "table" and {
      x = snap.pos.x,
      y = snap.pos.y,
      z = snap.pos.z,
    } or nil,
    permStats = copy_stats(snap.permStats),
    runStats = copy_stats(snap.runStats),
    heldItem = snap.heldItem or "",
    killStreak = snap.killStreak,
    isSlowed = snap.isSlowed == true,
    isSpeedBoosted = snap.isSpeedBoosted == true,
    respawnMode = snap.respawnMode,
    autoRespawnAt = snap.autoRespawnAt,
    keepRestored = snap.keepRestored == true,
    keepRestoredAt = snap.keepRestoredAt,
  }
  return out
end

local function copy_ice_block(block)
  return {
    id = block.id,
    kind = block.kind,
    x = block.x,
    y = block.y,
    z = block.z,
    hp = block.hp,
    maxHp = block.maxHp,
    rewardKind = block.rewardKind,
    rewardId = block.rewardId,
    rewardType = block.rewardType,
    gmSpawned = block.gmSpawned == true,
    spawnTime = block.spawnTime or 0.0,
    poiAnchorIdx = block.poiAnchorIdx,
    poiZone = block.poiZone,
    tutorialOwnerId = block.tutorialOwnerId,
  }
end

local function copy_world_drop(drop)
  return {
    id = drop.id,
    seq = drop.seq,
    source = drop.source,
    rewardKind = drop.rewardKind,
    rewardId = drop.rewardId,
    rewardType = drop.rewardType,
    originX = drop.originX,
    originZ = drop.originZ,
    x = drop.x,
    y = drop.y,
    z = drop.z,
    spawnAt = drop.spawnAt,
    unlockAt = drop.unlockAt,
    expireAt = drop.expireAt,
    blinkAt = drop.blinkAt,
    isBlinking = drop.isBlinking == true,
    fromDummy = drop.fromDummy == true,
    victimId = drop.victimId,
    iceId = drop.iceId,
    tutorialOwnerId = drop.tutorialOwnerId,
  }
end

local function copy_tutorial_target(target)
  if type(target) ~= "table" then
    return nil
  end
  return {
    kind = target.kind,
    id = target.id,
    ownerUserId = target.ownerUserId,
    x = target.x,
    y = target.y,
    z = target.z,
    rewardKind = target.rewardKind,
    rewardId = target.rewardId,
    rewardType = target.rewardType,
  }
end

local function copy_bot_summary(entry)
  local aiState = entry.aiState
  return {
    userId = entry.userId,
    displayName = entry.displayName,
    tier = entry.tier,
    archetype = entry.archetype,
    lodLevel = entry.lodLevel,
    nearestRealDist = entry.nearestRealDist,
    lastThinkTick = entry.lastThinkTick,
    lastMoving = entry.lastMoving == true,
    lastDirX = entry.lastDirX or 0.0,
    lastDirZ = entry.lastDirZ or 0.0,
    lastClimbEnabled = entry.lastClimbEnabled == true,
    liquidityMaxRespawns = entry.liquidityMaxRespawns,
    currentIntent = aiState and aiState.currentIntent or nil,
    climbPhase = aiState and aiState.climbPhase or nil,
    climbSlot = aiState and aiState.climbSlot or 0,
    climbGateOpen = aiState and (aiState.climbGateOpen == true) or false,
    gapPhase = aiState and aiState.gapPhase or nil,
    stuckCount = aiState and aiState.stuckCount or 0,
  }
end

function RoomSnapshot.build_player(player, now)
  if not player then
    return nil
  end
  local tNow = now or 0.0
  local stats = player.stats
  local isBot = player.isBot == true
  local isDummy = player.isDummy == true
  local kind = (isBot and "bot") or (isDummy and "dummy") or "player"
  local patrolEnabled = nil
  if isDummy then
    patrolEnabled = player.patrolEnabled == true
  end
  local tutorialSnap = TutorialState.snapshot(player.tutorial)
  local tutorialTarget = copy_tutorial_target(player._tutorialTarget)
  if tutorialSnap then
    tutorialSnap.target = tutorialTarget
  end
  return {
    userId = player.userId,
    name = player.name,
    kind = kind,
    isBot = isBot,
    isDummy = isDummy,
    botTier = player.botTier,
    botArchetype = player.botArchetype,
    patrolEnabled = patrolEnabled,
    state = player.state,
    isAlive = player.state == ALIVE_STATE,
    health = player.health or 0,
    maxHealth = stats and stats.maxHealth or 0,
    bladeCount = stats and stats.bladeCount or 0,
    aliveBladeCount = Stats.count_alive_blades(player),
    blades = copy_array(player.blades),
    stats = copy_shallow(stats),
    runStats = copy_stats(player.runStats),
    permStats = copy_stats(player.permStats),
    permRespawnCharmCount = player.permRespawnCharmCount or 0,
    permDirty = player.permDirty == true,
    permLoadFailed = player.permLoadFailed == true,
    heldItem = player.heldItem or "",
    -- ADR-0002：五类战斗状态语义保持独立
    isInvulnerable = StateMatrix.is_invulnerable(player, tNow),
    isProtected = StateMatrix.is_protected(player, tNow),
    isStunned = StateMatrix.is_stunned(player, tNow),
    isSlowed = StateMatrix.is_slowed(player, tNow),
    isSpeedBoosted = StateMatrix.is_speed_boosted(player, tNow),
    invulnerableEnd = player.invulnerableEnd or 0.0,
    protectedEnd = player.protectedEnd or 0.0,
    stunEnd = player.stunEnd or 0.0,
    slowEnd = player.slowEnd or 0.0,
    speedBoostEnd = player.speedBoostEnd or 0.0,
    reforgeEnd = player.reforgeEnd or 0.0,
    isLeader = player.isLeader == true,
    isRedName = player.isRedName == true,
    killCount = player.killCount or 0,
    killStreak = player.killStreak or 0,
    multiKillCount = player.multiKillCount or 0,
    multiKillExpireAt = player.multiKillExpireAt or 0.0,
    respawnCount = player.respawnCount or 0,
    lifeId = player.lifeId or 0,
    deathSeq = player.deathSeq or 0,
    respawnRemain = player.respawnRemain or 0.0,
    respawnTotal = player.respawnTotal or 0.0,
    respawnPaused = player.respawnPaused == true,
    respawnPauseGoodsId = player.respawnPauseGoodsId,
    respawnPauseEnd = player.respawnPauseEnd or 0.0,
    respawnPauseStart = player.respawnPauseStart or 0.0,
    respawnPauseBudget = player.respawnPauseBudget or 0.0,
    respawnPauseExhausted = player.respawnPauseExhausted == true,
    dirtyKillDelta = player.dirtyKillDelta or 0,
    dirtyRespawnDelta = player.dirtyRespawnDelta or 0,
    deathSnapshot = copy_death_snapshot(player.deathSnapshot),
    tutorial = tutorialSnap,
    tutorialTarget = tutorialTarget,
  }
end

function RoomSnapshot.build_room(ctx, now)
  local tNow = now or 0.0
  local playersSnap = {}
  local totalEntities = 0
  local aliveCount = 0
  local alivePlayers = 0
  local aliveBots = 0
  local aliveDummies = 0

  for uid, player in pairs(ctx.players) do
    totalEntities = totalEntities + 1
    if player.state == ALIVE_STATE then
      aliveCount = aliveCount + 1
      if player.isBot then
        aliveBots = aliveBots + 1
      elseif player.isDummy then
        aliveDummies = aliveDummies + 1
      else
        alivePlayers = alivePlayers + 1
      end
    end
    playersSnap[uid] = RoomSnapshot.build_player(player, tNow)
  end

  local iceSnap = {}
  local iceBlocks = ctx.arena:get_ice_view()
  if iceBlocks then
    for id, block in pairs(iceBlocks) do
      iceSnap[id] = copy_ice_block(block)
    end
  end

  local dropSnap = {}
  local worldDrops = ctx.arena:get_drop_view()
  if worldDrops then
    for id, drop in pairs(worldDrops) do
      dropSnap[id] = copy_world_drop(drop)
    end
  end

  local bm = ctx.botManager
  local botIds = {}
  local botsSnap = {}
  if bm then
    local list = bm.botList or {}
    local entries = bm.bots or {}
    for i = 1, #list do
      local uid = list[i]
      botIds[i] = uid
      local entry = entries[uid]
      if entry then
        botsSnap[uid] = copy_bot_summary(entry)
      end
    end
  end

  return {
    tick = ctx.tick or 0,
    now = tNow,
    leaderUserId = ctx.leaderboardStore and ctx.leaderboardStore:get_leader_user_id() or nil,
    counts = {
      players = ctx.playerCount or 0,
      bots = ctx.botCount or 0,
      dummies = ctx.gmSandbox and ctx.gmSandbox:get_dummy_count() or 0,
      totalEntities = totalEntities,
      alive = aliveCount,
      alivePlayers = alivePlayers,
      aliveBots = aliveBots,
      aliveDummies = aliveDummies,
      iceBlocks = ctx.arena:get_ice_count(),
      worldDrops = ctx.arena:get_drop_count(),
    },
    ai = {
      enabled = bm and bm:is_enabled() or false,
      targetPopulation = bm and bm:get_target_population() or 0,
      maxBots = bm and bm.maxBots or 0,
      botCount = ctx.botCount or 0,
      botIds = botIds,
      bots = botsSnap,
    },
    players = playersSnap,
    iceBlocks = iceSnap,
    worldDrops = dropSnap,
  }
end

return RoomSnapshot
