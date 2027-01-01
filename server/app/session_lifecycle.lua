local Kernel = require("common.kernel.api")
local Config = Kernel.Config
local Geometry = Kernel.Geometry
local Stats = Kernel.Stats
local Protocol = require("common.protocol.api").Protocol
local StateMatrix = require("server.core.api").StateMatrix
local Economy = require("server.shop_rank.api").Economy
local SyncBroadcast = require("server.app.sync_broadcast")
local Tutorial = require("server.app.tutorial")
local BladeSkill = require("server.app.blade_skill")

local SessionLifecycle = {}

local copy_stats = Stats.copy_stats
local TIME_EPS = 1e-9

local function sync_player_archive_floor(ctx, player)
  if not player or player.isDummy or player.isBot or player.permLoadFailed then
    return false
  end
  if Config.is_virtual_user_id(player.userId) then
    return false
  end
  local state = player.globalArchive
  if type(state) ~= "table" then
    return false
  end
  local floorRec = player.archiveFloor
  if type(floorRec) ~= "table" then
    floorRec = { kill = 0, respawn = 0 }
    player.archiveFloor = floorRec
  end
  local baseline = player._baselineArchiveFloor
  local raised = false
  for _, kind in ipairs({ "kill", "respawn" }) do
    local item = state[kind]
    if type(item) == "table" and item.configured ~= false then
      local candidate = floorRec[kind] or 0
      if item.loaded then
        local loadedTotal = (item.base or 0) + (item.delta or 0)
        if loadedTotal > candidate then
          candidate = loadedTotal
        end
      elseif (item.delta or 0) > 0 then
        local deltaFloor = (floorRec[kind] or 0) + item.delta
        if deltaFloor > candidate then
          candidate = deltaFloor
        end
      end
      if candidate > (floorRec[kind] or 0) then
        floorRec[kind] = candidate
      end
      local baseVal = type(baseline) == "table" and (baseline[kind] or 0) or 0
      if (floorRec[kind] or 0) > baseVal then
        raised = true
      end
    end
  end
  if raised then
    if type(baseline) == "table" then
      baseline.kill = floorRec.kill or 0
      baseline.respawn = floorRec.respawn or 0
    end
    ctx.economy:mark_dirty(player)
    return true
  end
  return false
end

local function get_active_session_tokens(ctx)
  local tokens = ctx._activeSessionTokens
  if tokens == nil then
    tokens = {}
    ctx._activeSessionTokens = tokens
  end
  return tokens
end

local function invalidate_session_token(ctx, userId, token)
  local tokens = ctx._activeSessionTokens
  if tokens ~= nil and token ~= nil and tokens[userId] == token then
    tokens[userId] = nil
  end
  if type(token) == "table" then
    token.active = false
    local platform = ctx._platform
    local finish = platform and platform.finish_session_token
    if type(finish) == "function" then
      pcall(finish, userId, token)
    end
  end
end

local function is_session_token_current(ctx, userId, token)
  if type(token) ~= "table" or token.active ~= true then
    return false
  end
  if token.userId == nil or tostring(token.userId) ~= tostring(userId) then
    return false
  end
  local tokens = ctx._activeSessionTokens
  if tokens == nil or tokens[userId] ~= token then
    return false
  end
  local platform = ctx._platform
  local validate = platform and platform.is_session_token_current
  if type(validate) == "function" then
    local ok, current = pcall(validate, userId, token)
    if not ok or current ~= true then
      return false
    end
  end
  return true
end

local function can_start_session_token(ctx, userId, token)
  if type(token) ~= "table" or token.active ~= true then
    return false
  end
  if token.userId == nil or tostring(token.userId) ~= tostring(userId) then
    return false
  end
  local platform = ctx._platform
  local validate = platform and platform.is_session_token_current
  if type(validate) == "function" then
    local ok, current = pcall(validate, userId, token)
    if not ok or current ~= true then
      return false
    end
  end
  return true
end

local function resolve_join_token(ctx, userId, sessionToken)
  local token = sessionToken
  if token == nil then
    local platform = ctx._platform
    local getCurrent = platform and platform.get_session_token
    if type(getCurrent) == "function" then
      local ok, current = pcall(getCurrent, userId)
      if ok and type(current) == "table" then
        token = current
      end
    end
  end
  if token == nil then
    local platform = ctx._platform
    local create = platform and platform.create_session_token
    if type(create) == "function" then
      local ok, issued = pcall(create, userId)
      if ok and type(issued) == "table" then
        token = issued
      end
    end
  end
  if token == nil then
    token = {
      userId = userId,
      active = true,
      storage = ctx._storage,
    }
  end
  return token
end

function SessionLifecycle.allocate_life_id(ctx)
  local nextId = (ctx._nextLifeId or 0) + 1
  ctx._nextLifeId = nextId
  return nextId
end

function SessionLifecycle.clear_respawn_timer(player)
  player.respawnRemain = 0.0
  player.respawnTotal = 0.0
  Economy.clear_respawn_pause(player)
  player.respawnUiBucket = nil
  player.deathTick = nil
end

function SessionLifecycle.reset_multi_kill(player)
  player.multiKillCount = 0
  player.multiKillExpireAt = 0.0
end

function SessionLifecycle.reset_kill_streak(player)
  player.killStreak = 0
  player.isRedName = false
end

local function commit_spawn_into_arena(ctx, player, now)
  player.lifeId = SessionLifecycle.allocate_life_id(ctx)
  player.lifeStartedAt = now
  SessionLifecycle.reset_multi_kill(player)
  SessionLifecycle.reset_kill_streak(player)
  player.state = Config.PLAYER_STATE.SPAWNING
  player.reforgeEnd = 0.0
  player.teleportProtectedEnd = 0.0
  local tutorialRemain = Tutorial.prepare_spawn_protection(player, now)
  if tutorialRemain ~= nil then
    Stats.apply_spawn_protected_state(player, now, 0)
    player.protectedEnd = (tutorialRemain > 0.0) and (now + tutorialRemain) or 0.0
  else
    Stats.apply_spawn_protected_state(player, now)
  end
  player.health = player.stats.maxHealth
  Stats.refill_blades(player)
  player.anchor = Geometry.create_anchor(now, 0.0, player.stats.bladeSpeedRad)

  local aliveOthers = SyncBroadcast.collect_other_alive_positions(ctx, player.userId)
  local sx, sy, sz = ctx.arena:pick_spawn_position(aliveOthers, ctx._clock.rand)
  local world = ctx._world
  world.configure_character(player.userId)
  world.teleport_player(player.userId, sx, sy, sz)
  Tutorial.set_last_position(player, sx, sz)
  player._lastSnapX = nil
  player._lastSnapZ = nil

  player.state = Config.PLAYER_STATE.ALIVE
  Tutorial.on_spawn(ctx, player, now, sx, sy, sz)
  return sx, sy, sz
end

local function notify_spawn(ctx, player, now)
  SyncBroadcast.sync_player(ctx, player, now)
  SyncBroadcast.send_hud(ctx, player, now)
  Tutorial.notify(ctx, player, now)
end

function SessionLifecycle.spawn_into_arena(ctx, player, now)
  local sx, sy, sz = commit_spawn_into_arena(ctx, player, now)
  notify_spawn(ctx, player, now)
  return sx, sy, sz
end

function SessionLifecycle.on_player_join(ctx, userId, name, sessionToken)
  if not userId or Config.is_virtual_user_id(userId) or ctx.players[userId] then
    return false
  end

  local joinToken = resolve_join_token(ctx, userId, sessionToken)
  if not can_start_session_token(ctx, userId, joinToken) then
    return false
  end
  local activeTokens = get_active_session_tokens(ctx)
  local previousToken = activeTokens[userId]
  if previousToken ~= nil and previousToken ~= joinToken then
    invalidate_session_token(ctx, userId, previousToken)
  end
  activeTokens[userId] = joinToken

  local now = ctx._clock.now()
  local permStats, permRespawnCharmCount, permDirty, loadOk, archiveFloor, savedTutorial =
    ctx.economy:load_player_perm(ctx._storage, userId)
  if not is_session_token_current(ctx, userId, joinToken) or ctx.players[userId] ~= nil then
    invalidate_session_token(ctx, userId, joinToken)
    return false
  end
  local initFloorKill = archiveFloor and archiveFloor.kill or 0
  local initFloorRespawn = archiveFloor and archiveFloor.respawn or 0
  local player = {
    userId = userId,
    name = name or userId,
    _hostSession = joinToken,
    state = Config.PLAYER_STATE.SPAWNING,
    permStats = permStats,
    permRespawnCharmCount = permRespawnCharmCount,
    archiveFloor = {
      kill = initFloorKill,
      respawn = initFloorRespawn,
    },
    _baselineArchiveFloor = {
      kill = initFloorKill,
      respawn = initFloorRespawn,
    },
    permDirty = permDirty == true,
    permLoadFailed = (loadOk == false),
    runStats = copy_stats(nil),
    stats = nil,
    health = 0,
    blades = {},
    anchor = nil,
    invulnerableEnd = 0.0,
    protectedEnd = 0.0,
    stunEnd = 0.0,
    slowEnd = 0.0,
    speedBoostEnd = 0.0,
    heldItem = "",
    isLeader = false,
    reforgeEnd = 0.0,
    killCount = 0,
    multiKillCount = 0,
    multiKillExpireAt = 0.0,
    killStreak = 0,
    isRedName = false,
    respawnCount = 0,
    lifeId = 0,
    lifeStartedAt = now,
    deathSeq = 0,
    deathTick = nil,
    respawnRemain = 0.0,
    respawnTotal = 0.0,
    respawnUiBucket = nil,
    deathSnapshot = nil,
  }
  Tutorial.init_on_join(player, savedTutorial, permStats, loadOk, now)
  Economy.clear_respawn_pause(player)
  ctx.leaderboardStore:on_player_join(player, now)
  if not is_session_token_current(ctx, userId, joinToken) or ctx.players[userId] ~= nil then
    ctx.leaderboardStore:flush_player(player, "leave", now)
    invalidate_session_token(ctx, userId, joinToken)
    return false
  end
  ctx.players[userId] = player
  ctx.playerCount = ctx.playerCount + 1
  SessionLifecycle.spawn_into_arena(ctx, player, now)
  return true
end

function SessionLifecycle.spawn_bot_entity(ctx, botUid, displayName, tierId, archetypeId, opts)
  if not botUid or ctx.players[botUid] then
    return nil
  end
  local now = ctx._clock.now()
  local bot = {
    userId = botUid,
    name = displayName or botUid,
    isBot = true,
    isDummy = false,
    botTier = tierId or "standard",
    botArchetype = archetypeId or "farmer",
    state = Config.PLAYER_STATE.SPAWNING,
    permStats = copy_stats({}),
    permRespawnCharmCount = 0,
    permDirty = false,
    permLoadFailed = false,
    runStats = copy_stats(nil),
    stats = nil,
    health = 0,
    blades = {},
    anchor = nil,
    invulnerableEnd = 0.0,
    protectedEnd = 0.0,
    stunEnd = 0.0,
    slowEnd = 0.0,
    speedBoostEnd = 0.0,
    heldItem = "",
    isLeader = false,
    reforgeEnd = 0.0,
    killCount = 0,
    multiKillCount = 0,
    multiKillExpireAt = 0.0,
    killStreak = 0,
    isRedName = false,
    respawnCount = 0,
    lifeId = 0,
    lifeStartedAt = now,
    deathSeq = 0,
    deathTick = nil,
    respawnRemain = 0.0,
    respawnTotal = 0.0,
    respawnUiBucket = nil,
    deathSnapshot = nil,
  }
  Economy.clear_respawn_pause(bot)

  Stats.apply_spawn_protected_state(bot, now)
  bot.health = bot.stats.maxHealth
  Stats.refill_blades(bot)
  bot.anchor = Geometry.create_anchor(now, 0.0, bot.stats.bladeSpeedRad)

  local sx, sy, sz
  if opts and opts.x ~= nil and opts.z ~= nil then
    sx, sz = Geometry.clamp_to_safe_zone(opts.x, opts.z)
    sy = opts.y or Config.SPAWN_DEFAULT_Y
  else
    local aliveOthers = SyncBroadcast.collect_other_alive_positions(ctx, botUid)
    sx, sy, sz = ctx.arena:pick_spawn_position(aliveOthers, ctx._clock.rand)
  end

  ctx.players[botUid] = bot
  ctx.botCount = (ctx.botCount or 0) + 1
  ctx.leaderboardStore:on_player_join(bot, now)

  local world = ctx._world
  if world.create_bot_unit then
    world.create_bot_unit(botUid, bot.name, sx, sy, sz, opts and opts.appearanceSpec)
    world.configure_character(botUid)
  else
    world.configure_character(botUid)
    world.teleport_player(botUid, sx, sy, sz)
  end

  bot._lastSnapX = nil
  bot._lastSnapZ = nil
  bot.lifeId = SessionLifecycle.allocate_life_id(ctx)
  bot.state = Config.PLAYER_STATE.ALIVE
  SyncBroadcast.sync_player(ctx, bot, now)
  return bot
end

function SessionLifecycle.despawn_bot_entity(ctx, botUid)
  local bot = botUid and ctx.players[botUid]
  if not bot or not bot.isBot then
    return false
  end
  local now = ctx._clock.now()
  SessionLifecycle.clear_respawn_timer(bot)
  SessionLifecycle.reset_multi_kill(bot)
  local wasRedName = bot.isRedName == true
  SessionLifecycle.reset_kill_streak(bot)
  if wasRedName then
    bot.stats = Stats.compute(
      bot.permStats,
      bot.runStats,
      StateMatrix.is_slowed(bot, now),
      false,
      StateMatrix.is_speed_boosted(bot, now)
    )
    SyncBroadcast.sync_player(ctx, bot, now)
  end
  bot.deathSnapshot = nil
  bot.runStats = copy_stats(nil)
  bot.heldItem = ""
  ctx.players[botUid] = nil
  ctx.botCount = math.max(0, (ctx.botCount or 0) - 1)
  ctx.arena:clear_player(botUid)
  local world = ctx._world
  if world.set_climb_enabled then
    world.set_climb_enabled(botUid, false)
  end
  world.destroy_character(botUid)

  local change = ctx.leaderboardStore:recompute_leader(ctx.players)
  SyncBroadcast.sync_leader_change(ctx, change, now)
  return true
end

function SessionLifecycle.on_player_leave(ctx, userId, sessionToken)
  local player = userId and ctx.players[userId]
  if not player then
    local activeTokens = ctx._activeSessionTokens
    local token = sessionToken
    if token == nil and activeTokens ~= nil then
      token = activeTokens[userId]
    end
    if token ~= nil then
      invalidate_session_token(ctx, userId, token)
    end
    return
  end
  if sessionToken ~= nil and player._hostSession ~= sessionToken then
    return
  end

  local now = ctx._clock.now()
  SessionLifecycle.reset_multi_kill(player)
  local wasRedName = player.isRedName == true
  SessionLifecycle.reset_kill_streak(player)
  if wasRedName then
    player.stats = Stats.compute(
      player.permStats,
      player.runStats,
      StateMatrix.is_slowed(player, now),
      false,
      StateMatrix.is_speed_boosted(player, now)
    )
    SyncBroadcast.sync_player(ctx, player, now)
  end
  if player.isDummy then
    ctx.gmSandbox:remove_dummy(userId)
    local change = ctx.leaderboardStore:recompute_leader(ctx.players)
    SyncBroadcast.sync_leader_change(ctx, change, now)
    return
  end
  if player.isBot then
    if ctx.botManager then
      ctx.botManager:remove_bot(userId, "leave")
    else
      SessionLifecycle.despawn_bot_entity(ctx, userId)
    end
    return
  end
  ctx.leaderboardStore:flush_player(player, "leave", now)
  sync_player_archive_floor(ctx, player)
  Tutorial.on_leave(ctx, player, now)
  ctx.economy:flush_player(player, ctx._storage)
  invalidate_session_token(ctx, userId, player._hostSession)
  SessionLifecycle.clear_respawn_timer(player)
  player.deathSnapshot = nil
  player.runStats = copy_stats(nil)
  player.heldItem = ""

  ctx.players[userId] = nil
  ctx.playerCount = math.max(0, ctx.playerCount - 1)
  if ctx.botManager and ctx.botManager.notify_population_changed then
    ctx.botManager:notify_population_changed()
  end
  ctx.arena:clear_player(userId)
  ctx._world.destroy_character(userId)

  local change = ctx.leaderboardStore:recompute_leader(ctx.players)
  SyncBroadcast.sync_leader_change(ctx, change, now)
end

local function restore_snapshot_progress(player, snap)
  player.runStats = copy_stats(snap.runStats)
  player.heldItem = snap.heldItem or ""
end

local function commit_respawn(ctx, player, mode, now, restoreSnapshot)
  if not player or not ctx.players[player.userId] then
    return { respawned = false, reason = "missing_player" }
  end
  if player.state ~= Config.PLAYER_STATE.DEAD then
    return { respawned = false, reason = "not_dead" }
  end

  local resolvedMode = mode or Config.RESPAWN_MODE.AUTO

  player.state = Config.PLAYER_STATE.RESPAWNING
  if resolvedMode == Config.RESPAWN_MODE.KEEP then
    if restoreSnapshot and player.deathSnapshot then
      restore_snapshot_progress(player, player.deathSnapshot)
    end
  else
    player.runStats = copy_stats(nil)
    player.heldItem = ""
  end

  player.respawnCount = (player.respawnCount or 0) + 1
  ctx.leaderboardStore:on_respawn(player, now)
  SessionLifecycle.clear_respawn_timer(player)
  if player.deathSnapshot then
    player.deathSnapshot.respawnMode = resolvedMode
    if resolvedMode == Config.RESPAWN_MODE.AUTO then
      player.deathSnapshot.autoRespawnAt = now
    end
  end

  ctx.arena:clear_player(player.userId)
  local sx, sy, sz = commit_spawn_into_arena(ctx, player, now)
  return {
    respawned = true,
    mode = resolvedMode,
    respawnCount = player.respawnCount,
    x = sx,
    y = sy,
    z = sz,
  }
end

local function notify_respawn(ctx, player, now, respawn, fxEvents)
  notify_spawn(ctx, player, now)
  SyncBroadcast.send_respawn_state(ctx, player, now, { visible = false, lastMode = respawn.mode })
  if player.isLeader then
    SyncBroadcast.broadcast_leader_state(ctx, now, true)
  end

  local ev = Protocol.build_fx_event(Protocol.FX_EVENT_TYPE.PLAYER_RESPAWN, {
    userId = player.userId,
    mode = respawn.mode,
    x = respawn.x,
    y = respawn.y,
    z = respawn.z,
    respawnCount = respawn.respawnCount,
    lifeId = player.lifeId,
    serverTime = now,
  })
  if fxEvents then
    fxEvents[#fxEvents + 1] = ev
  elseif ctx._net.broadcast_fx then
    ctx._net.broadcast_fx(Protocol.pack_fx_batch({ ev }))
  end
end

local function apply_keep_recovery(player, snap, now)
  restore_snapshot_progress(player, snap)
  local tutorialRemain = Tutorial.prepare_spawn_protection(player, now)
  player.teleportProtectedEnd = 0.0
  if tutorialRemain ~= nil then
    Stats.apply_spawn_protected_state(player, now, 0)
    player.protectedEnd = (tutorialRemain > 0.0) and (now + tutorialRemain) or 0.0
  else
    Stats.apply_spawn_protected_state(player, now)
  end
  player.health = player.stats.maxHealth
  Stats.refill_blades(player)
  if player.anchor then
    Geometry.set_omega_keep_phase(player.anchor, now, player.stats.bladeSpeedRad)
  end
  Economy.clear_respawn_pause(player)

  snap.keepRestored = true
  snap.keepRestoredAt = now
  snap.respawnMode = Config.RESPAWN_MODE.KEEP
end

function SessionLifecycle.apply_economy_effects(ctx, player, res, effects, now)
  if not effects then
    return res
  end

  local respawn
  if effects.respawn then
    local spec = effects.respawn
    respawn = commit_respawn(ctx, player, spec.mode, now, spec.restoreSnapshot)
    if not respawn.respawned then
      return { ok = false, reason = respawn.reason, goodsId = res and res.goodsId or nil }
    end
    if spec.markKeepRestored and player.deathSnapshot then
      player.deathSnapshot.keepRestored = true
      player.deathSnapshot.keepRestoredAt = now
    end
    res.respawnCount = respawn.respawnCount
  end

  local respawnStateExtra = nil
  if effects.releasedGoodsId ~= nil
    or effects.releasedPauseToken ~= nil
    or effects.closedDetailGoodsId ~= nil
    or effects.completedGoodsId ~= nil
  then
    respawnStateExtra = {
      releasedGoodsId = effects.releasedGoodsId,
      releasedPauseToken = effects.releasedPauseToken,
      closedDetailGoodsId = effects.closedDetailGoodsId,
      completedGoodsId = effects.completedGoodsId,
    }
  end
  if effects.keepRecovery then
    local snap = player.deathSnapshot
    if not snap
      or player.state ~= Config.PLAYER_STATE.ALIVE
      or (effects.keepRecoveryDeathSeq ~= nil and snap.deathSeq ~= nil and snap.deathSeq ~= effects.keepRecoveryDeathSeq)
    then
      return { ok = false, reason = "not_dead", goodsId = res and res.goodsId or nil }
    end
    apply_keep_recovery(player, snap, now)
    respawnStateExtra = {
      visible = false,
      lastMode = Config.RESPAWN_MODE.KEEP,
      releasedGoodsId = respawnStateExtra and respawnStateExtra.releasedGoodsId or nil,
      releasedPauseToken = respawnStateExtra and respawnStateExtra.releasedPauseToken or nil,
      completedGoodsId = effects.completedGoodsId,
    }
  end

  if effects.confirmTxId ~= nil then
    ctx.economy:confirm_transaction(effects.confirmTxId)
  end

  if respawn then
    notify_respawn(ctx, player, now, respawn)
  end
  if effects.syncPlayer then
    SyncBroadcast.sync_player(ctx, player, now)
  end
  if effects.sendHud then
    SyncBroadcast.send_hud(ctx, player, now)
  end
  if effects.sendRespawnState or respawnStateExtra then
    SyncBroadcast.send_respawn_state(ctx, player, now, respawnStateExtra)
  end
  if effects.promptGoods and ctx._platform.prompt_goods then
    ctx._platform.prompt_goods(effects.promptGoods.userId, effects.promptGoods.goodsId)
  end
  if effects.fxEvents and #effects.fxEvents > 0 and ctx._net.broadcast_fx then
    ctx._net.broadcast_fx(Protocol.pack_fx_batch(effects.fxEvents))
  end

  return res
end

function SessionLifecycle.on_intent(ctx, userId, payload)
  if type(payload) ~= "table" then
    return { handled = false, used = false, reason = "invalid_payload" }
  end

  local kind = payload.kind
  if kind == Config.INTENT_KIND.PAUSE_RESPAWN_TIMER then
    local player = userId and ctx.players[userId]
    if not player then
      return { handled = true, ok = false, reason = "missing_player" }
    end
    local now = ctx._clock.now()
    local res, effects = ctx.economy:pause_respawn_timer(player, now, payload)
    return SessionLifecycle.apply_economy_effects(ctx, player, res, effects, now)
  elseif kind == Config.INTENT_KIND.CANCEL_RESPAWN_PAUSE then
    local player = userId and ctx.players[userId]
    if not player then
      return { handled = true, ok = false, reason = "missing_player" }
    end
    local now = ctx._clock.now()
    local res, effects = ctx.economy:cancel_respawn_pause(player, now, payload)
    return SessionLifecycle.apply_economy_effects(ctx, player, res, effects, now)
  elseif kind == Config.INTENT_KIND.SYNC_SHOP_HOLDS then
    local player = userId and ctx.players[userId]
    if not player then
      return { handled = true, ok = false, reason = "missing_player" }
    end
    local now = ctx._clock.now()
    local res, effects = ctx.economy:sync_shop_holds(player, now, payload)
    return SessionLifecycle.apply_economy_effects(ctx, player, res, effects, now)
  elseif kind == Config.INTENT_KIND.SKIP_TUTORIAL or kind == Config.INTENT_KIND.RELEARN_TUTORIAL then
    local player = userId and ctx.players[userId]
    if not player then
      return { handled = true, ok = false, reason = "missing_player" }
    end
    local now = ctx._clock.now()
    return Tutorial.on_intent(ctx, player, kind, now)
  elseif kind == Config.INTENT_KIND.USE_BLADE_SKILL then
    local player = userId and ctx.players[userId]
    if not player then
      return { handled = true, ok = false, used = false, reason = "missing_player" }
    end
    local skillId = payload.skillId
    if skillId == nil then
      skillId = Config.BLADE_SKILL.EXPAND
    end
    if type(skillId) ~= "string" then
      return { handled = true, ok = false, used = false, reason = "unknown_skill" }
    end
    return BladeSkill.cast(ctx, player, skillId, ctx._clock.now())
  elseif kind ~= Config.INTENT_KIND.USE_HELD_ITEM then
    return { handled = false, used = false, reason = "unknown_intent" }
  end

  local caster = userId and ctx.players[userId]
  if not caster then
    return { handled = true, used = false, reason = "missing_player" }
  end

  local world = ctx._world
  local now = ctx._clock.now()
  local outcome = StateMatrix.cast_held_item(caster, {
    players = ctx.players,
    getPosition = world.get_player_position,
    getForward = world.get_player_forward,
    raycastStatic = world.raycast_static,
    teleportPlayer = world.teleport_player,
  }, now, payload)

  if not outcome.used then
    return outcome
  end

  if outcome.itemId == Config.HELD_ITEM.TELEPORT then
    caster._lastSnapX = nil
    caster._lastSnapZ = nil
  elseif outcome.itemId == Config.HELD_ITEM.INVULNERABLE_SHIELD then
    Tutorial.on_protection_cleared(ctx, caster, now)
  end

  SyncBroadcast.sync_player(ctx, caster, now)
  SyncBroadcast.send_hud(ctx, caster, now)
  local fxEvents = {
    Protocol.build_fx_event(Protocol.FX_EVENT_TYPE.HELD_ITEM_USED, {
      casterId = userId,
      itemId = outcome.itemId,
      lifeId = caster.lifeId,
      serverTime = now,
      invulnerableEnd = outcome.invulnerableEnd,
      protectedEnd = outcome.protectedEnd,
      healAmount = outcome.healAmount,
      fromX = outcome.fromX,
      fromZ = outcome.fromZ,
      toX = outcome.toX,
      toY = outcome.toY,
      toZ = outcome.toZ,
      x = outcome.x,
      z = outcome.z,
      radius = outcome.radius,
      duration = outcome.duration,
      affected = outcome.affected,
    }),
  }
  local controlKind = (outcome.itemId == Config.HELD_ITEM.SNOWBALL and "slow")
    or (outcome.itemId == Config.HELD_ITEM.FLASHBANG and "stun")
    or nil
  if outcome.affected then
    for _, targetId in ipairs(outcome.affected) do
      if targetId ~= userId then
        local target = ctx.players[targetId]
        if target then
          SyncBroadcast.sync_player(ctx, target, now)
          SyncBroadcast.send_hud(ctx, target, now)
          if controlKind then
            local tx, ty, tz = nil, nil, nil
            if world.get_player_position then
              tx, ty, tz = world.get_player_position(targetId)
            end
            if tx == nil then
              tx, ty, tz = target.x, target.y, target.z
            end
            fxEvents[#fxEvents + 1] = Protocol.build_fx_event(Protocol.FX_EVENT_TYPE.CONTROL_APPLIED, {
              controlKind = controlKind,
              casterId = userId,
              targetId = targetId,
              lifeId = target.lifeId,
              serverTime = now,
              duration = outcome.duration,
              x = tx,
              y = ty,
              z = tz,
            })
          end
        end
      end
    end
  end
  ctx._net.broadcast_fx(Protocol.pack_fx_batch(fxEvents))
  return outcome
end

function SessionLifecycle.on_purchase_completed(ctx, userId, goodsId, count, txId)
  local now = ctx._clock.now()
  local player = userId and ctx.players[userId] or nil
  local res, effects = ctx.economy:process_purchase(player, userId, goodsId, count, txId, now)
  return SessionLifecycle.apply_economy_effects(ctx, player, res, effects, now)
end

function SessionLifecycle.on_close(ctx)
  ctx.arena:clear_pending_kill_drops()
  local boardRes = ctx.leaderboardStore:flush_dirty_batch(ctx.players, "close", ctx._clock.now(), true)
  for _, player in pairs(ctx.players or {}) do
    sync_player_archive_floor(ctx, player)
  end
  local ecoRes = ctx.economy:flush_all(ctx.players, ctx._storage)
  ctx.leaderboardStore:close()
  return {
    economy = ecoRes,
    leaderboards = boardRes,
  }
end

local function step_player_reforge(player, now, fxEvents)
  if player.state ~= Config.PLAYER_STATE.ALIVE or (player.reforgeEnd or 0.0) <= 0.0 then
    return false
  end
  if Stats.count_alive_blades(player) > 0 then
    player.reforgeEnd = 0.0
    return true
  end
  if (now + TIME_EPS) >= player.reforgeEnd then
    player.reforgeEnd = 0.0
    player.blades = player.blades or {}
    for i = 1, player.stats.bladeCount do
      player.blades[i] = (i == 1) and player.stats.bladeMaxDur or 0
    end
    if fxEvents then
      fxEvents[#fxEvents + 1] = Protocol.build_fx_event(Protocol.FX_EVENT_TYPE.BLADE_REFORGE, {
        userId = player.userId,
        slot = 0,
        bladeMaxDur = player.stats.bladeMaxDur,
      })
    end
    return true
  end
  return false
end

local function step_dead_timer(ctx, player, now, fxEvents)
  if player.deathTick == ctx.tick then
    return
  end
  local pauseState = ctx.economy:step_respawn_pause(player, now)
  if pauseState.paused then
    return
  end

  player.respawnRemain = math.max(0.0, (player.respawnRemain or 0.0) - Config.FIXED_DT)
  if player.respawnRemain <= TIME_EPS then
    if player.isBot and ctx.botManager and ctx.botManager:should_retire_on_respawn(player, now) then
      ctx.botManager:remove_bot(player.userId, "retire")
      return
    end
    local respawn = commit_respawn(ctx, player, Config.RESPAWN_MODE.AUTO, now)
    if respawn.respawned then
      notify_respawn(ctx, player, now, respawn, fxEvents)
    end
    return
  end

  local bucket = math.ceil(player.respawnRemain - TIME_EPS)
  if bucket ~= player.respawnUiBucket or pauseState.sendRespawnState then
    player.respawnUiBucket = bucket
    SyncBroadcast.send_respawn_state(ctx, player, now)
  end
end

function SessionLifecycle.step_status_timers(ctx, now, fxEvents)
  local activeIds = nil
  for uid, player in pairs(ctx.players) do
    local needStep = false
    if player.state == Config.PLAYER_STATE.ALIVE then
      if (player.invulnerableEnd or 0.0) > 0.0
        or (player.protectedEnd or 0.0) > 0.0
        or (player.stunEnd or 0.0) > 0.0
        or (player.slowEnd or 0.0) > 0.0
        or (player.speedBoostEnd or 0.0) > 0.0
        or (player.reforgeEnd or 0.0) > 0.0
        or (player.multiKillExpireAt or 0.0) > 0.0 then
        needStep = true
      end
    elseif player.state == Config.PLAYER_STATE.DEAD then
      needStep = true
    end
    if needStep then
      if not activeIds then
        activeIds = { uid }
      else
        activeIds[#activeIds + 1] = uid
      end
    end
  end
  if not activeIds then
    return
  end
  if #activeIds > 1 then
    table.sort(activeIds)
  end

  for i = 1, #activeIds do
    local player = ctx.players[activeIds[i]]
    if player then
      if player.state == Config.PLAYER_STATE.ALIVE then
        if (player.multiKillExpireAt or 0.0) > 0.0 and now > player.multiKillExpireAt then
          SessionLifecycle.reset_multi_kill(player)
        end
        local timerChanged = StateMatrix.step_timers(player, now)
        local reforgeChanged = step_player_reforge(player, now, fxEvents)
        if timerChanged or reforgeChanged then
          SyncBroadcast.sync_player(ctx, player, now)
          SyncBroadcast.send_hud(ctx, player, now)
        end
      elseif player.state == Config.PLAYER_STATE.DEAD then
        step_dead_timer(ctx, player, now, fxEvents)
      end
    end
  end
end

return SessionLifecycle
