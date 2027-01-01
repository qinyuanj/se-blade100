local Kernel = require("common.kernel.api")
local Config = Kernel.Config
local Geometry = Kernel.Geometry
local SpatialTopology = Kernel.SpatialTopology
local Stats = Kernel.Stats
local Protocol = require("common.protocol.api").Protocol
local StateMatrix = require("server.core.api").StateMatrix
local Economy = require("server.shop_rank.api").Economy
local SyncBroadcast = require("server.app.sync_broadcast")
local BladeSkill = require("server.app.blade_skill")
local SessionLifecycle = require("server.app.session_lifecycle")
local SettlementProbe = require("server.app.settlement_probe")
local Tutorial = require("server.app.tutorial")

local CombatSettlement = {}

local copy_stats = Stats.copy_stats
local TIME_EPS = 1e-9

local function advance_multi_kill_state(state, now)
  if state.count <= 0 or now > state.expireAt then
    state.count = 0
  end
  state.count = state.count + 1
  state.expireAt = now + Config.MULTI_KILL_WINDOW_SECONDS
end

local function record_multi_kill(player, now)
  local state = {
    count = player.multiKillCount or 0,
    expireAt = player.multiKillExpireAt or 0.0,
  }
  advance_multi_kill_state(state, now)
  player.multiKillCount = state.count
  player.multiKillExpireAt = state.expireAt
  return {
    multiKillCount = state.count,
    suppressMultiKillPresentation = false,
  }
end

local function advance_kill_streak_state(state, isDummy)
  state.count = state.count + 1
  local becameRedName = not isDummy
    and not state.isRedName
    and state.count >= Config.RED_NAME_KILL_STREAK_THRESHOLD
  if becameRedName then
    state.isRedName = true
  end
  return becameRedName
end

local function record_kill_streak(player)
  local state = {
    count = player.killStreak or 0,
    isRedName = player.isRedName == true,
  }
  local becameRedName = advance_kill_streak_state(state, player.isDummy)
  player.killStreak = state.count
  player.isRedName = state.isRedName
  return {
    killStreak = state.count,
    becameRedName = becameRedName,
  }
end

local function append_red_name_entry(fxEvents, killer, killStreak)
  local nickname = killer.name or tostring(killer.userId)
  fxEvents[#fxEvents + 1] = Protocol.build_fx_event(Protocol.FX_EVENT_TYPE.RED_NAME_ENTER, {
    userId = killer.userId,
    nickname = nickname,
    killStreak = killStreak,
    msg = string.format("红名降临：%s 达成5连杀！", nickname),
  })
end

local function append_red_name_shutdown(fxEvents, killer, victim, endedRedNameStreak)
  local killerName = killer.name or tostring(killer.userId)
  local victimName = victim.name or tostring(victim.userId)
  fxEvents[#fxEvents + 1] = Protocol.build_fx_event(Protocol.FX_EVENT_TYPE.RED_NAME_SHUTDOWN, {
    killerId = killer.userId,
    victimId = victim.userId,
    killerName = killerName,
    victimName = victimName,
    endedRedNameStreak = endedRedNameStreak,
    msg = string.format("%s终结了红名玩家：%s，特此嘉奖", killerName, victimName),
  })
end

local function prepare_multi_kill_batch(deaths, deadIds, now)
  local events = {}
  local statesByKiller = {}
  local finalDeathByKiller = {}
  for i, death in ipairs(deaths) do
    local killer = death.killerSnap and death.killerSnap.player or nil
    local victim = death.victimSnap.player
    if killer and killer ~= victim then
      local killerId = killer.userId
      local state = statesByKiller[killerId]
      if not state then
        state = {
          player = killer,
          count = killer.multiKillCount or 0,
          expireAt = killer.multiKillExpireAt or 0.0,
        }
        statesByKiller[killerId] = state
      end
      advance_multi_kill_state(state, now)
      events[i] = {
        killerId = killerId,
        multiKillCount = state.count,
        suppressMultiKillPresentation = true,
      }
      finalDeathByKiller[killerId] = i
    end
  end
  for i, event in pairs(events) do
    if not deadIds[event.killerId] and finalDeathByKiller[event.killerId] == i then
      event.suppressMultiKillPresentation = false
    end
  end
  return events, statesByKiller
end

local function prepare_kill_streak_batch(deaths, deadIds)
  local events = {}
  local statesByKiller = {}
  for i, death in ipairs(deaths) do
    local killer = death.killerSnap and death.killerSnap.player or nil
    local victim = death.victimSnap.player
    if killer and killer ~= victim then
      local killerId = killer.userId
      local state = statesByKiller[killerId]
      if not state then
        state = {
          player = killer,
          count = killer.killStreak or 0,
          isRedName = killer.isRedName == true,
        }
        statesByKiller[killerId] = state
      end
      local becameRedName = advance_kill_streak_state(state, killer.isDummy)
      events[i] = {
        killStreak = state.count,
        becameRedName = becameRedName and not deadIds[killerId] or false,
      }
    end
  end
  return events, statesByKiller
end

local function host_upsert_drop(ctx, drop)
  local upsert = ctx._world.upsert_world_drop
  if upsert then
    upsert(drop)
  end
end

local function host_remove_drop(ctx, id)
  local remove = ctx._world.remove_world_drop
  if remove then
    remove(id)
  end
end

function CombatSettlement.resolve_ground_y(ctx, x, y, z)
  local tx, tz = Geometry.clamp_to_safe_zone(x or 0.0, z or 0.0)
  local raycast = ctx._world.raycast_static
  if raycast then
    local fromY = (y or Config.SPAWN_DEFAULT_Y) + Config.DROP_GROUND_PROBE_UP
    local hit = raycast(tx, fromY, tz, 0.0, -Config.DROP_GROUND_PROBE_DEPTH, 0.0)
    if hit and type(hit.y) == "number" then
      return hit.y
    end
  end
  if y ~= nil and y >= (SpatialTopology.L1_Y - 0.5) then
    return SpatialTopology.get_floor_y(y)
  end
  return Config.DROP_GROUND_FALLBACK_Y
end

function CombatSettlement.apply_upgrade_and_sync(ctx, player, upgradeType, now, opts)
  local outcome = Stats.apply_upgrade(player, upgradeType, now, opts)
  if outcome.speedChanged and player.anchor then
    Geometry.set_omega_keep_phase(player.anchor, now, outcome.newOmegaRad)
  end
  SyncBroadcast.sync_player(ctx, player, now)
  SyncBroadcast.send_hud(ctx, player, now)
  if not (opts and opts.skipTutorial) then
    Tutorial.on_stats_changed(ctx, player, now)
  end
  return outcome
end

local function resolve_ground_y_for_arena(x, y, z, ctx)
  return CombatSettlement.resolve_ground_y(ctx, x, y, z)
end

local function notify_world_drop_spawned(ctx, drop, evicted, fxEvents)
  local probe = SettlementProbe.active
  if probe then
    probe.materialized = probe.materialized + 1
    if evicted then probe.evicted = probe.evicted + 1 end
  end
  if evicted then
    host_remove_drop(ctx, evicted.id)
  end
  host_upsert_drop(ctx, drop)

  if fxEvents then
    fxEvents[#fxEvents + 1] = Protocol.build_fx_event(Protocol.FX_EVENT_TYPE.LOOT_DROP_SPAWN, {
      dropId = drop.id,
      source = drop.source,
      rewardKind = drop.rewardKind,
      rewardId = drop.rewardId,
      rewardType = drop.rewardType,
      originX = drop.originX,
      originZ = drop.originZ,
      x = drop.x,
      y = drop.y,
      z = drop.z,
      unlockAt = drop.unlockAt,
      expireAt = drop.expireAt,
      victimId = drop.victimId,
      iceId = drop.iceId,
      tutorialOwnerId = drop.tutorialOwnerId,
      tutorialReward = drop.tutorialOwnerId ~= nil,
    })
  end
end

function CombatSettlement.remove_world_drop(ctx, id)
  local removed = ctx.arena:remove_drop(id)
  if not removed then
    return nil
  end
  host_remove_drop(ctx, id)
  return removed
end

local function collect_ice_refill_alive_positions(ctx)
  return SyncBroadcast.collect_other_alive_positions(ctx, nil)
end

local function on_ice_refill_spawn(block, ctx)
  ctx._world.upsert_ice_block(
    block.id, block.kind, block.x, block.y, block.z,
    block.hp, block.maxHp, block.rewardKind, block.rewardId
  )
end

local function on_ice_refill_removed(iceId, _, ctx)
  ctx._world.remove_ice_block(iceId)
end

function CombatSettlement.step_ice_refill(ctx, now)
  local tNow = now or (ctx._clock and ctx._clock.now and ctx._clock.now()) or 0.0
  ctx.arena:step_ice_refill(
    ctx.playerCount + (ctx.botCount or 0),
    collect_ice_refill_alive_positions,
    ctx._clock.rand,
    tNow,
    on_ice_refill_spawn,
    on_ice_refill_removed,
    ctx
  )
end

local function handle_ice_hit(ctx, iceId, ice, hit, dmg, broken, now, fxEvents)
  if broken then
    if ice.gmSpawned then
      ctx.gmSandbox:on_gm_ice_removed()
    end
    ctx._world.remove_ice_block(iceId)

    local drop, evicted = ctx.arena:spawn_ice_drop(
      iceId, ice, ctx._clock.rand, now, resolve_ground_y_for_arena, ctx
    )
    notify_world_drop_spawned(ctx, drop, evicted, fxEvents)
    Tutorial.on_ice_broken(ctx, ice, hit, drop, now)

    fxEvents[#fxEvents + 1] = Protocol.build_fx_event(Protocol.FX_EVENT_TYPE.ICE_BREAK, {
      iceId = iceId,
      iceKind = ice.kind,
      killerId = hit.userId,
      x = ice.x,
      y = ice.y,
      z = ice.z,
      dropId = drop.id,
      rewardKind = drop.rewardKind,
      rewardId = drop.rewardId,
      dropType = drop.rewardType,
      dropX = drop.x,
      dropZ = drop.z,
      tutorialOwnerId = ice.tutorialOwnerId,
      tutorialReward = ice.tutorialOwnerId ~= nil,
    })
    return
  end

  ctx._world.upsert_ice_block(iceId, ice.kind, ice.x, ice.y, ice.z, ice.hp, ice.maxHp, ice.rewardKind, ice.rewardId)
  fxEvents[#fxEvents + 1] = Protocol.build_fx_event(Protocol.FX_EVENT_TYPE.ICE_HIT, {
    iceId = iceId,
    iceKind = ice.kind,
    attackerId = hit.userId,
    damage = dmg,
    hp = ice.hp,
    maxHp = ice.maxHp,
    x = ice.x,
    y = ice.y,
    z = ice.z,
  })
end

local function on_ice_combat_hit(iceId, ice, hit, dmg, broken, args)
  handle_ice_hit(args.ctx, iceId, ice, hit, dmg, broken, args.now, args.fxEvents)
  if broken and args.snapByUid then
    local killerSnap = args.snapByUid[hit.userId]
    SyncBroadcast.refresh_snapshot_stats(killerSnap, args.now)
    if killerSnap and killerSnap.rOut > args.grid.maxROut then
      args.grid.maxROut = killerSnap.rOut
    end
  end
end

function CombatSettlement.step_ice_combat(ctx, now, fxEvents, snapshots, snapByUid, playerGrid)
  if not ctx.arena:has_ice_blocks() then
    return
  end
  if not snapshots then
    snapshots, snapByUid = SyncBroadcast.collect_alive_blade_snapshots(ctx, now, false)
  end
  if #snapshots == 0 then
    return
  end

  local grid = playerGrid
  if not grid then
    grid = SyncBroadcast.rebuild_player_grid(ctx, snapshots)
  end

  local args = ctx._iceCombatArgs
  if not args then
    args = { ctx = ctx }
    ctx._iceCombatArgs = args
  end
  args.now = now
  args.fxEvents = fxEvents
  args.snapByUid = snapByUid
  args.grid = grid
  ctx.arena:step_ice_combat(snapshots, grid, now, on_ice_combat_hit, args)
  args.fxEvents = nil
  args.snapByUid = nil
  args.grid = nil
end

function CombatSettlement.grant_leader_bounty(ctx, killer, victim, now, fxEvents)
  killer.health = killer.stats.maxHealth
  local upgradeType = ctx.leaderboardStore:roll_bounty_upgrade(ctx._clock.rand)
  local outcome = CombatSettlement.apply_upgrade_and_sync(ctx, killer, upgradeType, now, { refillAllBlades = true })

  if fxEvents then
    local rewardId = Protocol.UPGRADE_ID_BY_TYPE[upgradeType] or "blade_level"
    fxEvents[#fxEvents + 1] = Protocol.build_fx_event(Protocol.FX_EVENT_TYPE.LEADER_BOUNTY, {
      killerId = killer.userId,
      victimId = victim and victim.userId or nil,
      rewardKind = "upgrade",
      rewardId = rewardId,
      dropType = upgradeType,
      dropId = rewardId,
      overflow = outcome.overflow == true,
      healAmount = outcome.healAmount or 0,
    })
  end
end

local function finalize_death_leader_and_events(
  ctx, victim, killer, killInfo, now, fxEvents, opts, playerKillEvent, isShutdown, endedRedNameStreak
)
  local batchDeadIds = opts and opts.deadIds or nil
  local killerAlive = killer and killer ~= victim
    and (not batchDeadIds or not batchDeadIds[killer.userId])
    and killer.state == Config.PLAYER_STATE.ALIVE
  local shouldBounty = killInfo.wasLeaderKill and killerAlive

  if opts and opts.deferLeaderUpdate then
    if shouldBounty and opts.pendingBounties then
      opts.pendingBounties[#opts.pendingBounties + 1] = { killer = killer, victim = victim }
    end
    if victim.isLeader then
      opts.leaderDied = true
    end
  else
    if shouldBounty then
      CombatSettlement.grant_leader_bounty(ctx, killer, victim, now, fxEvents)
    end
    local leaderChange = ctx.leaderboardStore:recompute_leader(ctx.players)
    SyncBroadcast.sync_leader_change(ctx, leaderChange, now)
    if (not leaderChange.changed) and victim.isLeader then
      SyncBroadcast.broadcast_leader_state(ctx, now, true)
    end
  end

  fxEvents[#fxEvents + 1] = playerKillEvent
  if isShutdown then
    append_red_name_shutdown(opts and opts.shutdownEvents or fxEvents, killer, victim, endedRedNameStreak)
  end
end

function CombatSettlement.enter_dead_state(ctx, victim, killer, victimPos, now, isMutualKill, fxEvents, opts)
  local multiKillEvent = opts and opts.multiKillEvents and opts.multiKillEvents[opts.deathIndex] or nil
  local killStreakEvent = opts and opts.killStreakEvents and opts.killStreakEvents[opts.deathIndex] or nil
  if killer then
    killer.killCount = (killer.killCount or 0) + 1
    if killer ~= victim and not multiKillEvent then
      multiKillEvent = record_multi_kill(killer, now)
    end
    if killer ~= victim and not (opts and opts.killStreakEvents) then
      killStreakEvent = record_kill_streak(killer)
      killer.stats = Stats.compute(
        killer.permStats,
        killer.runStats,
        StateMatrix.is_slowed(killer, now),
        killer.isRedName,
        StateMatrix.is_speed_boosted(killer, now)
      )
      SyncBroadcast.sync_player(ctx, killer, now)
    end
  end

  local endedRedName = victim.isRedName == true and not victim.isDummy
  local endedRedNameStreak = endedRedName and (victim.killStreak or 0) or nil
  local preDeathKillStreak = victim.killStreak or 0
  local isShutdown = endedRedName and killer ~= nil and killer ~= victim
  if opts and opts.death then
    opts.death.endedRedName = endedRedName
    opts.death.endedRedNameStreak = endedRedNameStreak
    opts.death.isShutdown = isShutdown
    opts.death.killerName = killer and killer.name or nil
    opts.death.victimName = victim.name
  end
  if killStreakEvent and killStreakEvent.becameRedName then
    append_red_name_entry(fxEvents, killer, killStreakEvent.killStreak)
  end
  SessionLifecycle.reset_multi_kill(victim)
  SessionLifecycle.reset_kill_streak(victim)
  local killInfo = ctx.leaderboardStore:on_kill(killer, victim, now)

  local pos = victimPos
  if not pos then
    local vx, vy, vz = ctx._world.get_player_position(victim.userId)
    pos = { x = vx or 0.0, y = vy or Config.SPAWN_DEFAULT_Y, z = vz or 0.0 }
  end

  local playerKillEvent = Protocol.build_fx_event(Protocol.FX_EVENT_TYPE.PLAYER_KILL, {
    killerId = killer and killer.userId or nil,
    killerLifeId = killer and killer.lifeId or nil,
    victimId = victim.userId,
    lifeId = victim.lifeId,
    serverTime = now,
    isMutualKill = isMutualKill == true,
    multiKillCount = multiKillEvent and multiKillEvent.multiKillCount or nil,
    suppressMultiKillPresentation = multiKillEvent and multiKillEvent.suppressMultiKillPresentation,
    killStreak = killStreakEvent and killStreakEvent.killStreak or nil,
    becameRedName = killStreakEvent and killStreakEvent.becameRedName or false,
    endedRedName = endedRedName,
    endedRedNameStreak = endedRedNameStreak,
    killerName = killer and killer.name or nil,
    victimName = victim.name,
    x = pos.x,
    y = pos.y,
    z = pos.z,
  })

  BladeSkill.terminate_all_with_events(ctx, victim, "dead", now, fxEvents)
  if victim.isDummy then
    StateMatrix.enter_dead_state(victim)
    victim._lastSnapX = nil
    victim._lastSnapZ = nil
    victim.blades = {}
    ctx.gmSandbox:remove_dummy(victim.userId, opts and opts.deadIds ~= nil)
    if killer and killer ~= victim and not killer.isDummy then
      SyncBroadcast.send_hud(ctx, killer, now)
    end
    finalize_death_leader_and_events(
      ctx, victim, killer, killInfo, now, fxEvents, opts, playerKillEvent, isShutdown, endedRedNameStreak
    )
    return
  end

  victim.deathSeq = (victim.deathSeq or 0) + 1
  ctx._nextDeathOrder = (ctx._nextDeathOrder or 0) + 1
  victim.deathOrder = ctx._nextDeathOrder
  victim.deathTick = ctx.tick
  victim.deathSnapshot = {
    deathId = tostring(victim.userId) .. "#" .. tostring(victim.deathSeq),
    deathSeq = victim.deathSeq,
    userId = victim.userId,
    deathTime = now,
    deathTick = ctx.tick,
    killerId = killer and killer.userId or nil,
    isMutualKill = isMutualKill == true,
    pos = { x = pos.x, y = pos.y, z = pos.z },
    permStats = copy_stats(victim.permStats),
    runStats = copy_stats(victim.runStats),
    heldItem = victim.heldItem or "",
    killStreak = preDeathKillStreak > 0 and preDeathKillStreak or nil,
    isSlowed = StateMatrix.is_slowed(victim, now),
    isSpeedBoosted = StateMatrix.is_speed_boosted(victim, now),
    respawnMode = nil,
    autoRespawnAt = nil,
    keepRestored = false,
  }

  local waitSec = Stats.respawn_wait_seconds(victim.respawnCount, victim.permRespawnCharmCount)
  victim.respawnTotal = waitSec
  victim.respawnRemain = waitSec
  Economy.init_respawn_pause(victim)
  victim.respawnUiBucket = math.ceil(waitSec - TIME_EPS)

  StateMatrix.enter_dead_state(victim)
  victim._lastSnapX = nil
  victim._lastSnapZ = nil
  victim.lastKillerId = killer and killer.userId or nil
  victim.lastDeathTime = now
  victim.blades = {}
  if not (opts and opts.deadIds) then
    ctx.arena:clear_player(victim.userId)
  end

  SyncBroadcast.sync_player(ctx, victim, now)
  if not (opts and opts.deadIds) then
    SyncBroadcast.send_hud(ctx, victim, now)
    SyncBroadcast.send_respawn_state(ctx, victim, now)
  end
  if killer and killer ~= victim then
    SyncBroadcast.send_hud(ctx, killer, now)
  end

  finalize_death_leader_and_events(
    ctx, victim, killer, killInfo, now, fxEvents, opts, playerKillEvent, isShutdown, endedRedNameStreak
  )
end

local KILL_DROP_OPTS_DUMMY = { fromDummy = true, shutdown = false }
local KILL_DROP_OPTS_SHUTDOWN = { fromDummy = false, shutdown = true }

local function resolve_ground_y_for_kill_drop(x, y, z, args)
  return CombatSettlement.resolve_ground_y(args.ctx, x, y, z)
end

local function on_kill_drop_spawned(drop, evicted, args)
  notify_world_drop_spawned(args.ctx, drop, evicted, args.fxEvents)
end

function CombatSettlement.spawn_kill_drops(ctx, victim, x, y, z, now, fxEvents, opts)
  local args = ctx._killDropArgs
  if not args then
    args = { ctx = ctx }
    ctx._killDropArgs = args
  end
  args.fxEvents = fxEvents
  local drops = ctx.arena:spawn_kill_drops(
    victim, x, y, z, ctx._clock.rand, now, opts,
    resolve_ground_y_for_kill_drop, on_kill_drop_spawned, args, ctx.tick
  )
  args.fxEvents = nil
  return #drops
end

function CombatSettlement.spawn_deaths_kill_drops(ctx, deaths, now, fxEvents)
  if not deaths then
    return
  end
  for _, d in ipairs(deaths) do
    local vs = d.victimSnap
    local isDummyVictim = (vs.player and vs.player.isDummy == true) or Config.is_dummy_user_id(vs.userId)
    local dropOpts = nil
    if isDummyVictim then
      dropOpts = KILL_DROP_OPTS_DUMMY
    elseif d.isShutdown then
      dropOpts = KILL_DROP_OPTS_SHUTDOWN
    end
    CombatSettlement.spawn_kill_drops(ctx, vs.player, vs.x, vs.y, vs.z, now, fxEvents, dropOpts)
  end
end

function CombatSettlement.step_pending_kill_drops(ctx, now, fxEvents)
  local args = ctx._killDropArgs
  if not args then
    args = { ctx = ctx }
    ctx._killDropArgs = args
  end
  args.fxEvents = fxEvents
  ctx.arena:step_pending_kill_drops(now, on_kill_drop_spawned, args, ctx.tick)
  args.fxEvents = nil
end

local function on_world_drop_pickup(dropId, drop, pickerSnap, args)
  local ctx = args.ctx
  local now = args.now
  local grid = args.grid
  local fxEvents = args.fxEvents
  CombatSettlement.remove_world_drop(ctx, dropId)
  local picker = pickerSnap.player
  local bladeCountBefore = picker.stats and picker.stats.bladeCount or 0
  local aliveBladeBefore = Stats.count_alive_blades(picker)
  local outcome
  if drop.rewardKind == "held" then
    outcome = Stats.apply_held_item(picker, drop.rewardId, { repairOneBlade = true })
    SyncBroadcast.sync_player(ctx, picker, now)
    SyncBroadcast.send_hud(ctx, picker, now)
  else
    outcome = CombatSettlement.apply_upgrade_and_sync(ctx, picker, drop.rewardType, now, {
      flatOverflowHeal = Config.OVERFLOW_FLAT_HEAL,
      skipTutorial = true,
    })
  end
  local bladeCountAfter = picker.stats and picker.stats.bladeCount or 0
  local aliveBladeAfter = Stats.count_alive_blades(picker)
  local bladeChange = "none"
  if bladeCountAfter > bladeCountBefore then
    bladeChange = "new_blade"
  elseif aliveBladeAfter > aliveBladeBefore then
    bladeChange = "repair"
  end
  if Tutorial.needs_drop_pickup(picker, drop) then
    Tutorial.on_drop_pickup(ctx, picker, drop, {
      bladeCountBefore = bladeCountBefore,
      bladeCountAfter = bladeCountAfter,
      aliveBladeBefore = aliveBladeBefore,
      aliveBladeAfter = aliveBladeAfter,
      bladeChange = bladeChange,
    }, now)
  end

  SyncBroadcast.refresh_snapshot_stats(pickerSnap, now)
  if pickerSnap.rOut > grid.maxROut then
    grid.maxROut = pickerSnap.rOut
  end

  fxEvents[#fxEvents + 1] = Protocol.build_fx_event(Protocol.FX_EVENT_TYPE.LOOT_DROP_PICKUP, {
    dropId = dropId,
    userId = picker.userId,
    source = drop.source,
    rewardKind = drop.rewardKind,
    rewardId = drop.rewardId,
    dropType = drop.rewardType,
    overflow = outcome and outcome.overflow == true or false,
    healAmount = outcome and outcome.healAmount or 0,
    replacedHeldItem = outcome and outcome.replaced or nil,
    bladeChange = bladeChange,
    bladeCountBefore = bladeCountBefore,
    bladeCountAfter = bladeCountAfter,
    aliveBladeBefore = aliveBladeBefore,
    aliveBladeAfter = aliveBladeAfter,
    tutorialOwnerId = drop.tutorialOwnerId,
    tutorialReward = drop.tutorialOwnerId ~= nil,
    x = drop.x,
    y = drop.y,
    z = drop.z,
  })
end

function CombatSettlement.step_world_drop_pickups(ctx, now, fxEvents, snapshots, playerGrid)
  if not ctx.arena:has_drops() then
    return
  end
  if not snapshots then
    snapshots = SyncBroadcast.collect_alive_blade_snapshots(ctx, now, false)
  end
  if #snapshots == 0 then
    return
  end

  local grid = playerGrid
  if not grid then
    grid = SyncBroadcast.rebuild_player_grid(ctx, snapshots)
  end

  local args = ctx._pickupArgs
  if not args then
    args = { ctx = ctx }
    ctx._pickupArgs = args
  end
  args.now = now
  args.grid = grid
  args.fxEvents = fxEvents
  ctx.arena:step_pickups(grid, now, on_world_drop_pickup, args)
  args.grid = nil
  args.fxEvents = nil
end

local function on_world_drop_expired(removed, ctx)
  host_remove_drop(ctx, removed.id)
end

function CombatSettlement.expire_world_drops(ctx, now)
  if not ctx.arena:has_drops() then
    return
  end
  ctx.arena:expire_drops(now, on_world_drop_expired, ctx)
end

function CombatSettlement.step_pvp_combat(ctx, now, fxEvents, snapshots, snapByUid, playerGrid)
  if not snapshots then
    snapshots, snapByUid = SyncBroadcast.collect_alive_blade_snapshots(ctx, now, false)
  end
  if #snapshots < 2 then
    return nil
  end
  local damageHitsOut = ctx._pvpDamageHitsOut
  if not damageHitsOut then
    damageHitsOut = {}
    ctx._pvpDamageHitsOut = damageHitsOut
  end
  local clashChanged, damaged, deaths, damageHits, damageHitCount =
    ctx.arena:step_pvp(snapshots, playerGrid, ctx.tick, now, fxEvents, damageHitsOut)
  if not clashChanged then
    return nil
  end

  if damageHits then
    local hitCount = damageHitCount or #damageHits
    for i = 1, hitCount do
      local hit = damageHits[i]
      Tutorial.on_blade_damage(ctx, hit.attackerId, hit.victimId, hit.damage, now)
    end
  end

  local deadIds = {}
  for _, d in ipairs(deaths) do
    deadIds[d.victimSnap.userId] = true
  end

  local toSync = {}
  for uid, _ in pairs(clashChanged) do
    if not deadIds[uid] then
      local p = ctx.players[uid]
      if p and p.state == Config.PLAYER_STATE.ALIVE and Stats.count_alive_blades(p) == 0 then
        if (p.reforgeEnd or 0.0) <= 0.0 and not p.disableReforge then
          p.reforgeEnd = now + Config.REFORGE_DURATION
        end
        BladeSkill.terminate_all_with_events(ctx, p, "shattered", now, fxEvents)
      end
      toSync[uid] = true
    end
  end
  for uid, _ in pairs(damaged) do
    if not deadIds[uid] then
      toSync[uid] = true
    end
  end

  for uid, _ in pairs(toSync) do
    local p = ctx.players[uid]
    if p then
      SyncBroadcast.sync_player(ctx, p, now)
      SyncBroadcast.send_hud(ctx, p, now)
    end
  end

  local deathOpts = {
    deadIds = deadIds,
    deferLeaderUpdate = true,
    pendingBounties = {},
    shutdownEvents = {},
    leaderDied = false,
  }
  deathOpts.multiKillEvents, deathOpts.multiKillStates = prepare_multi_kill_batch(deaths, deadIds, now)
  deathOpts.killStreakEvents, deathOpts.killStreakStates = prepare_kill_streak_batch(deaths, deadIds)
  if #deaths == 1 then
    ctx.arena:clear_player(deaths[1].victimSnap.userId)
  elseif #deaths > 1 then
    ctx.arena:clear_players(deadIds)
  end
  for deathIndex, d in ipairs(deaths) do
    deathOpts.deathIndex = deathIndex
    deathOpts.death = d
    local victim = d.victimSnap.player
    local killer = d.killerSnap and d.killerSnap.player or nil
    CombatSettlement.enter_dead_state(ctx, victim, killer, d.victimSnap, now, d.isMutualKill, fxEvents, deathOpts)
  end
  for killerId, state in pairs(deathOpts.multiKillStates) do
    if deadIds[killerId] then
      SessionLifecycle.reset_multi_kill(state.player)
    else
      state.player.multiKillCount = state.count
      state.player.multiKillExpireAt = state.expireAt
    end
  end
  for killerId, state in pairs(deathOpts.killStreakStates) do
    if deadIds[killerId] then
      SessionLifecycle.reset_kill_streak(state.player)
    else
      state.player.killStreak = state.count
      state.player.isRedName = state.isRedName
      state.player.stats = Stats.compute(
        state.player.permStats,
        state.player.runStats,
        StateMatrix.is_slowed(state.player, now),
        state.player.isRedName,
        StateMatrix.is_speed_boosted(state.player, now)
      )
      SyncBroadcast.sync_player(ctx, state.player, now)
    end
  end

  for _, event in ipairs(deathOpts.shutdownEvents) do
    fxEvents[#fxEvents + 1] = event
  end

  if #deaths > 0 then
    for _, bounty in ipairs(deathOpts.pendingBounties) do
      if bounty.killer.state == Config.PLAYER_STATE.ALIVE then
        CombatSettlement.grant_leader_bounty(ctx, bounty.killer, bounty.victim, now, fxEvents)
        if snapByUid then
          SyncBroadcast.refresh_snapshot_stats(snapByUid[bounty.killer.userId], now)
        end
      end
    end
    local writeIdx = 0
    for i = 1, #snapshots do
      local snap = snapshots[i]
      if not deadIds[snap.userId] then
        writeIdx = writeIdx + 1
        snapshots[writeIdx] = snap
      elseif snapByUid then
        snapByUid[snap.userId] = nil
      end
    end
    for i = writeIdx + 1, #snapshots do
      snapshots[i] = nil
    end

    local leaderChange = ctx.leaderboardStore:recompute_leader(ctx.players)
    SyncBroadcast.sync_leader_change(ctx, leaderChange, now)
    if (not leaderChange.changed) and deathOpts.leaderDied then
      SyncBroadcast.broadcast_leader_state(ctx, now, true)
    end
    for uid in pairs(deadIds) do
      local player = ctx.players[uid]
      if player and player.state == Config.PLAYER_STATE.DEAD then
        SyncBroadcast.send_hud(ctx, player, now)
        SyncBroadcast.send_respawn_state(ctx, player, now)
      end
    end
  end

  return deaths
end

return CombatSettlement
