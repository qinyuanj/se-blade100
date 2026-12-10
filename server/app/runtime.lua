local Kernel = require("common.kernel.api")
local Config = Kernel.Config
local Geometry = Kernel.Geometry
local Stats = Kernel.Stats
local Protocol = require("common.protocol.api").Protocol
local ServerCore = require("server.core.api")
local SpatialGrid = ServerCore.SpatialGrid
local Rng = ServerCore.Rng
local StateMatrix = ServerCore.StateMatrix
local CombatArena = require("server.combat_arena.api")
local ShopRank = require("server.shop_rank.api")
local LeaderboardStore = ShopRank.LeaderboardStore
local Economy = ShopRank.Economy
local BotManager = require("server.ai_bots.api").BotManager
local GmSandbox = require("server.devtools.gm.api").GmSandbox
local SyncBroadcast = require("server.app.sync_broadcast")
local SessionLifecycle = require("server.app.session_lifecycle")

local Runtime = {}
Runtime.__index = Runtime

local copy_stats = Stats.copy_stats
local TIME_EPS = 1e-9
local reset_multi_kill = SessionLifecycle.reset_multi_kill
local reset_kill_streak = SessionLifecycle.reset_kill_streak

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

local function build_bot_ports(self)
  local host = self.host
  local getPos = host.get_player_xyz or host.get_player_position
  local aliveState = Config.PLAYER_STATE.ALIVE
  return {
    spawn_bot_entity = function(botUid, displayName, tierId, archetypeId, botOpts)
      return self:spawn_bot_entity(botUid, displayName, tierId, archetypeId, botOpts)
    end,
    despawn_bot_entity = function(botUid, reason)
      return self:despawn_bot_entity(botUid, reason)
    end,
    move_player = host.move_player,
    jump_player = host.jump_player,
    cast_held_item = function(uid, dirX, dirZ, botSnap, playerGrid)
      local outcome = self:on_intent(uid, {
        kind = Config.INTENT_KIND.USE_HELD_ITEM,
        dir = { x = dirX, z = dirZ },
      })
      if outcome and outcome.used and outcome.itemId == Config.HELD_ITEM.TELEPORT and outcome.toX ~= nil and botSnap then
        botSnap.x = outcome.toX
        if outcome.toY ~= nil then
          botSnap.y = outcome.toY
        end
        botSnap.z = outcome.toZ
        if playerGrid then
          SpatialGrid.relocate_snapshot(playerGrid, botSnap)
        end
      end
      return outcome
    end,
    set_dummy_patrol = function(uid, enabled)
      self.gmSandbox:set_dummy_patrol(uid, enabled)
    end,
    get_player_position = getPos,
    get_real_player_count = function()
      return self.playerCount
    end,
    get_leader_user_id = function()
      return self.leaderboardStore:get_leader_user_id()
    end,
    is_player_dead = function(uid)
      local p = self.players[uid]
      return p ~= nil and p.state == Config.PLAYER_STATE.DEAD
    end,
    get_dummy = function(uid)
      local p = self.players[uid]
      return (p and p.isDummy) and p or nil
    end,
    list_dummy_ids = function()
      local ids = {}
      for uid, p in pairs(self.players) do
        if p.isDummy then
          ids[#ids + 1] = uid
        end
      end
      return ids
    end,
    collect_alive_real_positions = function(snapByUid, outX, outZ)
      local count = 0
      for uid, player in pairs(self.players) do
        if (not player.isBot) and (not player.isDummy) and player.state == aliveState then
          local px, pz
          local snap = snapByUid and snapByUid[uid]
          if snap then
            px, pz = snap.x, snap.z
          else
            px, _, pz = getPos(uid)
          end
          if px ~= nil then
            count = count + 1
            outX[count] = px
            outZ[count] = pz
          end
        end
      end
      return count
    end,
  }
end

local function build_gm_ports(self)
  local host = self.host
  return {
    now = host.now,
    rand = host.rand,
    get_tick = function()
      return self.tick
    end,
    get_player = function(uid)
      return self.players[uid]
    end,
    for_each_player = function(fn)
      for uid, p in pairs(self.players) do
        fn(uid, p)
      end
    end,
    get_player_position = host.get_player_position,
    get_player_xyz = host.get_player_xyz,
    get_player_forward = host.get_player_forward,
    teleport_player = function(uid, tx, ty, tz)
      local p = self.players[uid]
      if p then
        p._lastSnapX = nil
        p._lastSnapZ = nil
      end
      return host.teleport_player(uid, tx, ty, tz)
    end,
    sync_player = function(player, now)
      SyncBroadcast.sync_player(self, player, now)
    end,
    send_hud = function(player, now)
      SyncBroadcast.send_hud(self, player, now)
    end,
    send_ui = host.send_ui,
    broadcast_fx = function(fxEvents)
      if host.broadcast_fx then
        host.broadcast_fx(Protocol.pack_fx_batch(fxEvents))
      end
    end,
    register_dummy = function(dummy, sx, sy, sz, now)
      local dummyUid = dummy.userId
      self.players[dummyUid] = dummy
      self.dummyCount = (self.dummyCount or 0) + 1
      self.leaderboardStore:on_player_join(dummy, now)
      if host.create_dummy_unit ~= nil then
        host.create_dummy_unit(dummyUid, dummy.name, sx, sy, sz)
        host.configure_character(dummyUid)
      else
        host.teleport_player(dummyUid, sx, sy, sz)
        host.configure_character(dummyUid)
      end
      dummy._lastSnapX = nil
      dummy._lastSnapZ = nil
      self:_sync_player(dummy, now)
    end,
    unregister_dummy = function(dummyUid)
      local dummy = self.players[dummyUid]
      if dummy then
        reset_multi_kill(dummy)
        reset_kill_streak(dummy)
      end
      self.players[dummyUid] = nil
      self.dummyCount = math.max(0, (self.dummyCount or 0) - 1)
      if self.botManager then
        self.botManager:on_dummy_removed(dummyUid)
      end
      self.arena:clear_player(dummyUid)
      host.destroy_character(dummyUid)
    end,
    get_dummy_count = function()
      return self.dummyCount or 0
    end,
    apply_upgrade = function(player, upgradeType, now)
      return self:_apply_upgrade_and_sync(player, upgradeType, now)
    end,
    kill_player = function(player, now, fxEvents)
      self:_enter_dead_state(player, nil, nil, now, false, fxEvents)
    end,
    set_sandbox_kills = function(player, killCount, now)
      self.leaderboardStore:set_sandbox_kills(player, killCount, now)
    end,
    recompute_and_sync_leader = function(now)
      local change = self.leaderboardStore:recompute_leader(self.players)
      SyncBroadcast.sync_leader_change(self, change, now)
      return change
    end,
    spawn_gm_ice = function(kind, sx, sy, sz)
      local block = self.arena:spawn_gm_ice(kind, sx, sy, sz, host.rand)
      host.upsert_ice_block(block.id, block.kind, block.x, block.y, block.z, block.hp, block.maxHp, block.rewardKind, block.rewardId)
      return block.id
    end,
    clear_gm_ice = function()
      self.arena:clear_gm_ice(function(id)
        host.remove_ice_block(id)
      end)
    end,
    spawn_gm_drop = function(sx, sy, sz, now, fxEvents)
      self:_spawn_world_drop(self.arena:build_gm_drop_spec(sx, sy, sz, host.rand), now, fxEvents)
    end,
    clear_gm_drops = function()
      local dropIds = self.arena:collect_drop_ids(function(drop)
        return drop.gmSpawned or drop.fromDummy
      end)
      for _, id in ipairs(dropIds) do
        self:_remove_world_drop(id)
      end
    end,
    set_ai_enabled = function(enabled)
      self:set_ai_enabled(enabled)
      return self.botManager:is_enabled()
    end,
    set_ai_target_population = function(count)
      return self:set_ai_target_population(count)
    end,
    clear_all_bots = function()
      return self:clear_all_bots()
    end,
    toggle_dummy_brain = function(dummyUid, enabled, tier)
      return self.botManager:toggle_dummy_brain(dummyUid, enabled, tier)
    end,
    reset_player_for_sandbox = function(player, now)
      player.runStats = copy_stats(nil)
      player.heldItem = ""
      player.stunEnd = 0.0
      player.slowEnd = 0.0
      player.invulnerableEnd = 0.0
      player.reforgeEnd = 0.0
      self.leaderboardStore:set_sandbox_kills(player, 0, now)

      SessionLifecycle.clear_respawn_timer(player)
      player.deathSnapshot = nil
      self.arena:clear_player(player.userId)
      SyncBroadcast.send_respawn_state(self, player, now, { visible = false })

      SessionLifecycle.spawn_into_arena(self, player, now)

      local change = self.leaderboardStore:recompute_leader(self.players)
      SyncBroadcast.sync_leader_change(self, change, now)
      if not (change and change.changed) then
        SyncBroadcast.broadcast_leader_state(self, now, true)
      end
      SyncBroadcast.broadcast_room_leaderboards(self, now)
    end,
  }
end

function Runtime.new(host, opts)
  assert(host, "Runtime.new 需要注入 host")
  opts = opts or {}
  local self = setmetatable({}, Runtime)
  self.host = host
  self.players = {}
  self.playerCount = 0
  self.botCount = 0
  self.dummyCount = 0
  self.arena = CombatArena.new()
  self.economy = Economy.new()
  self.leaderboardStore = LeaderboardStore.new(host)
  self._lastLeaderBroadcast = nil
  self.boardBroadcastTicks = 0
  self.tick = 0
  self.acc = 0.0
  self._snapList = {}
  self._snapByUid = {}
  self._snapLastCount = 0
  self._leaderInfo = { userId = nil, x = 0.0, z = 0.0, player = nil }
  self.gmSandbox = GmSandbox.new(build_gm_ports(self))
  local botRng = Rng.new(opts.aiSeed or 20260401)
  self.botManager = BotManager.new(build_bot_ports(self), botRng, {
    aiEnabled = (opts.aiEnabled == true),
    targetPopulation = opts.targetPopulation,
    maxBots = opts.maxBots,
  })
  return self
end

function Runtime:_sync_player(player, now)
  SyncBroadcast.sync_player(self, player, now)
end

function Runtime:on_player_join(userId, name)
  return SessionLifecycle.on_player_join(self, userId, name)
end

function Runtime:spawn_bot_entity(botUid, displayName, tierId, archetypeId, opts)
  return SessionLifecycle.spawn_bot_entity(self, botUid, displayName, tierId, archetypeId, opts)
end

function Runtime:despawn_bot_entity(botUid)
  return SessionLifecycle.despawn_bot_entity(self, botUid)
end

function Runtime:on_player_leave(userId)
  return SessionLifecycle.on_player_leave(self, userId)
end

function Runtime:on_intent(userId, payload)
  return SessionLifecycle.on_intent(self, userId, payload)
end

function Runtime:on_purchase_completed(userId, goodsId, count, txId)
  return SessionLifecycle.on_purchase_completed(self, userId, goodsId, count, txId)
end

function Runtime:on_close()
  return SessionLifecycle.on_close(self)
end

function Runtime:respawn_player(userIdOrPlayer, mode, now, opts)
  return SessionLifecycle.respawn_player(self, userIdOrPlayer, mode, now, opts)
end

function Runtime:_step_ice_refill()
  local target = self:get_ice_target_count()
  self.arena:step_ice_refill(target, function()
    return SyncBroadcast.collect_other_alive_positions(self, nil)
  end, self.host.rand, function(block)
    self.host.upsert_ice_block(block.id, block.kind, block.x, block.y, block.z, block.hp, block.maxHp, block.rewardKind, block.rewardId)
  end)
end

function Runtime:_apply_upgrade_and_sync(player, upgradeType, now, opts)
  local outcome = Stats.apply_upgrade(player, upgradeType, now, opts)
  if outcome.speedChanged and player.anchor then
    Geometry.set_omega_keep_phase(player.anchor, now, outcome.newOmegaRad)
  end
  SyncBroadcast.sync_player(self, player, now)
  SyncBroadcast.send_hud(self, player, now)
  return outcome
end

function Runtime:_host_upsert_drop(drop)
  if self.host.upsert_world_drop then
    self.host.upsert_world_drop(drop)
  end
end

function Runtime:_host_remove_drop(id)
  if self.host.remove_world_drop then
    self.host.remove_world_drop(id)
  end
end

-- 世界掉落贴地：在最终落点（与 LootDrop 相同的安全区钳制）上方向下射线取静态地面高度
function Runtime:_resolve_drop_ground_y(x, y, z)
  local tx, tz = Geometry.clamp_to_safe_zone(x or 0.0, z or 0.0)
  local raycast = self.host.raycast_static
  if raycast then
    local fromY = (y or Config.SPAWN_DEFAULT_Y) + Config.DROP_GROUND_PROBE_UP
    local hit = raycast(tx, fromY, tz, 0.0, -Config.DROP_GROUND_PROBE_DEPTH, 0.0)
    if hit and type(hit.y) == "number" then
      return hit.y
    end
  end
  return Config.DROP_GROUND_FALLBACK_Y
end

function Runtime:_spawn_world_drop(spec, now, fxEvents)
  spec.y = self:_resolve_drop_ground_y(spec.x, spec.y, spec.z)
  local drop, evicted = self.arena:spawn_drop(spec, now)
  if evicted then
    if evicted.gmSpawned then
      self.gmSandbox:on_gm_drop_removed()
    end
    self:_host_remove_drop(evicted.id)
  end
  if drop.gmSpawned then
    self.gmSandbox:on_gm_drop_spawned()
  end
  self:_host_upsert_drop(drop)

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
    })
  end
  return drop, evicted
end

function Runtime:_remove_world_drop(id)
  local removed = self.arena:remove_drop(id)
  if not removed then
    return nil
  end
  if removed.gmSpawned then
    self.gmSandbox:on_gm_drop_removed()
  end
  self:_host_remove_drop(id)
  return removed
end

function Runtime:_handle_ice_hit(iceId, ice, hit, dmg, broken, now, fxEvents)
  if broken then
    if ice.gmSpawned then
      self.gmSandbox:on_gm_ice_removed()
    end
    self.host.remove_ice_block(iceId)

    local dropSpec = self.arena:build_ice_drop_spec(iceId, ice, self.host.rand)
    local drop = self:_spawn_world_drop(dropSpec, now, fxEvents)

    fxEvents[#fxEvents + 1] = Protocol.build_fx_event(Protocol.FX_EVENT_TYPE.ICE_BREAK, {
      iceId = iceId,
      iceKind = ice.kind,
      killerId = hit.userId,
      x = ice.x,
      y = ice.y,
      z = ice.z,
      dropId = drop.id,
      rewardKind = dropSpec.rewardKind,
      rewardId = dropSpec.rewardId,
      dropType = dropSpec.rewardType,
      dropX = drop.x,
      dropZ = drop.z,
    })
    return
  end

  self.host.upsert_ice_block(iceId, ice.kind, ice.x, ice.y, ice.z, ice.hp, ice.maxHp, ice.rewardKind, ice.rewardId)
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

function Runtime:_step_ice_combat(now, fxEvents, snapshots, snapByUid, playerGrid)
  if not self.arena:has_ice_blocks() then
    return
  end
  if not snapshots then
    snapshots, snapByUid = SyncBroadcast.collect_alive_blade_snapshots(self, now, false)
  end
  if #snapshots == 0 then
    return
  end

  local grid = playerGrid
  if not grid then
    grid = SyncBroadcast.rebuild_player_grid(self, snapshots)
  end

  self.arena:step_ice_combat(snapshots, grid, now, function(iceId, ice, hit, dmg, broken)
    self:_handle_ice_hit(iceId, ice, hit, dmg, broken, now, fxEvents)
    if broken and snapByUid then
      local killerSnap = snapByUid[hit.userId]
      SyncBroadcast.refresh_snapshot_stats(killerSnap, now)
      if killerSnap and killerSnap.rOut > grid.maxROut then
        grid.maxROut = killerSnap.rOut
      end
    end
  end)
end

function Runtime:_grant_leader_bounty(killer, victim, now, fxEvents)
  killer.health = killer.stats.maxHealth
  local upgradeType = self.leaderboardStore:roll_bounty_upgrade(self.host.rand)
  local outcome = self:_apply_upgrade_and_sync(killer, upgradeType, now)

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

function Runtime:_enter_dead_state(victim, killer, victimPos, now, isMutualKill, fxEvents, opts)
  local multiKillEvent = opts and opts.multiKillEvents and opts.multiKillEvents[opts.deathIndex] or nil
  local killStreakEvent = opts and opts.killStreakEvents and opts.killStreakEvents[opts.deathIndex] or nil
  if killer then
    killer.killCount = (killer.killCount or 0) + 1
    if killer ~= victim and not multiKillEvent then
      multiKillEvent = record_multi_kill(killer, now)
    end
    if killer ~= victim and not (opts and opts.killStreakEvents) then
      killStreakEvent = record_kill_streak(killer)
      killer.stats = Stats.compute(killer.permStats, killer.runStats, StateMatrix.is_slowed(killer, now), killer.isRedName)
      self:_sync_player(killer, now)
    end
  end

  local endedRedName = victim.isRedName == true and not victim.isDummy
  local endedRedNameStreak = endedRedName and (victim.killStreak or 0) or nil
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
  reset_multi_kill(victim)
  reset_kill_streak(victim)
  local killInfo = self.leaderboardStore:on_kill(killer, victim, now)

  local pos = victimPos
  if not pos then
    local vx, vy, vz = self.host.get_player_position(victim.userId)
    pos = { x = vx or 0.0, y = vy or Config.SPAWN_DEFAULT_Y, z = vz or 0.0 }
  end

  local playerKillEvent = Protocol.build_fx_event(Protocol.FX_EVENT_TYPE.PLAYER_KILL, {
    killerId = killer and killer.userId or nil,
    victimId = victim.userId,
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

  if victim.isDummy then
    StateMatrix.enter_dead_state(victim)
    victim._lastSnapX = nil
    victim._lastSnapZ = nil
    victim.blades = {}
    self.gmSandbox:remove_dummy(victim.userId)
    if killer and killer ~= victim and not killer.isDummy then
      SyncBroadcast.send_hud(self, killer, now)
    end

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
        self:_grant_leader_bounty(killer, victim, now, fxEvents)
      end
      local leaderChange = self.leaderboardStore:recompute_leader(self.players)
      SyncBroadcast.sync_leader_change(self, leaderChange, now)
      if (not leaderChange.changed) and victim.isLeader then
        SyncBroadcast.broadcast_leader_state(self, now, true)
      end
    end

    fxEvents[#fxEvents + 1] = playerKillEvent
    if isShutdown then
      append_red_name_shutdown(opts and opts.shutdownEvents or fxEvents, killer, victim, endedRedNameStreak)
    end
    return
  end

  victim.deathSeq = (victim.deathSeq or 0) + 1
  victim.deathTick = self.tick
  victim.deathSnapshot = {
    deathId = tostring(victim.userId) .. "#" .. tostring(victim.deathSeq),
    deathSeq = victim.deathSeq,
    userId = victim.userId,
    deathTime = now,
    deathTick = self.tick,
    killerId = killer and killer.userId or nil,
    isMutualKill = isMutualKill == true,
    pos = { x = pos.x, y = pos.y, z = pos.z },
    runStats = copy_stats(victim.runStats),
    heldItem = victim.heldItem or "",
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
  self.arena:clear_player(victim.userId)

  SyncBroadcast.sync_player(self, victim, now)
  SyncBroadcast.send_hud(self, victim, now)
  SyncBroadcast.send_respawn_state(self, victim, now)
  self.leaderboardStore:flush_player(victim, "death", now)
  if killer and killer ~= victim then
    SyncBroadcast.send_hud(self, killer, now)
  end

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
      self:_grant_leader_bounty(killer, victim, now, fxEvents)
    end
    local leaderChange = self.leaderboardStore:recompute_leader(self.players)
    SyncBroadcast.sync_leader_change(self, leaderChange, now)
    if (not leaderChange.changed) and victim.isLeader then
      SyncBroadcast.broadcast_leader_state(self, now, true)
    end
  end

  fxEvents[#fxEvents + 1] = playerKillEvent
  if isShutdown then
    append_red_name_shutdown(opts and opts.shutdownEvents or fxEvents, killer, victim, endedRedNameStreak)
  end
end

function Runtime:_spawn_kill_drops(victim, x, y, z, now, fxEvents, opts)
  local specs = self.arena:build_kill_drop_specs(victim, x, y, z, self.host.rand, opts)
  if not specs then
    return 0
  end
  for i = 1, #specs do
    self:_spawn_world_drop(specs[i], now, fxEvents)
  end
  return #specs
end

function Runtime:_step_world_drop_pickups(now, fxEvents, snapshots, playerGrid)
  if not self.arena:has_drops() then
    return
  end
  if not snapshots then
    snapshots = SyncBroadcast.collect_alive_blade_snapshots(self, now, false)
  end
  if #snapshots == 0 then
    return
  end

  local grid = playerGrid
  if not grid then
    grid = SyncBroadcast.rebuild_player_grid(self, snapshots)
  end

  self.arena:step_pickups(grid, now, function(dropId, drop, pickerSnap)
    self:_remove_world_drop(dropId)
    local picker = pickerSnap.player
    local outcome = nil
    if drop.rewardKind == "held" then
      outcome = Stats.apply_held_item(picker, drop.rewardId)
      SyncBroadcast.sync_player(self, picker, now)
      SyncBroadcast.send_hud(self, picker, now)
    else
      outcome = self:_apply_upgrade_and_sync(picker, drop.rewardType, now, {
        flatOverflowHeal = Config.OVERFLOW_FLAT_HEAL,
      })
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
      x = drop.x,
      y = drop.y,
      z = drop.z,
    })
  end)
end

function Runtime:_expire_world_drops(now)
  self.arena:expire_drops(now, function(removed)
    if removed.gmSpawned then
      self.gmSandbox:on_gm_drop_removed()
    end
    self:_host_remove_drop(removed.id)
  end)
end

function Runtime:_step_pvp_combat(now, fxEvents, snapshots, snapByUid, playerGrid)
  if not snapshots then
    snapshots, snapByUid = SyncBroadcast.collect_alive_blade_snapshots(self, now, false)
  end
  if #snapshots < 2 then
    return nil
  end
  local clashChanged, damaged, deaths = self.arena:step_pvp(snapshots, playerGrid, self.tick, now, fxEvents)
  if not clashChanged then
    return nil
  end

  local deadIds = {}
  for _, d in ipairs(deaths) do
    deadIds[d.victimSnap.userId] = true
  end

  local toSync = {}
  for uid, _ in pairs(clashChanged) do
    if not deadIds[uid] then
      local p = self.players[uid]
      if p and p.state == Config.PLAYER_STATE.ALIVE and Stats.count_alive_blades(p) == 0 and (p.reforgeEnd or 0.0) <= 0.0 then
        if not p.disableReforge then
          p.reforgeEnd = now + Config.REFORGE_DURATION
        end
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
    local p = self.players[uid]
    if p then
      SyncBroadcast.sync_player(self, p, now)
      SyncBroadcast.send_hud(self, p, now)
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
  for deathIndex, d in ipairs(deaths) do
    deathOpts.deathIndex = deathIndex
    deathOpts.death = d
    local victim = d.victimSnap.player
    local killer = d.killerSnap and d.killerSnap.player or nil
    self:_enter_dead_state(victim, killer, d.victimSnap, now, d.isMutualKill, fxEvents, deathOpts)
  end
  for killerId, state in pairs(deathOpts.multiKillStates) do
    if deadIds[killerId] then
      reset_multi_kill(state.player)
    else
      state.player.multiKillCount = state.count
      state.player.multiKillExpireAt = state.expireAt
    end
  end
  for killerId, state in pairs(deathOpts.killStreakStates) do
    if deadIds[killerId] then
      reset_kill_streak(state.player)
    else
      state.player.killStreak = state.count
      state.player.isRedName = state.isRedName
      state.player.stats = Stats.compute(
        state.player.permStats,
        state.player.runStats,
        StateMatrix.is_slowed(state.player, now),
        state.player.isRedName
      )
      self:_sync_player(state.player, now)
    end
  end

  for _, event in ipairs(deathOpts.shutdownEvents) do
    fxEvents[#fxEvents + 1] = event
  end

  if #deaths > 0 then
    for _, bounty in ipairs(deathOpts.pendingBounties) do
      if bounty.killer.state == Config.PLAYER_STATE.ALIVE then
        self:_grant_leader_bounty(bounty.killer, bounty.victim, now, fxEvents)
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

    local leaderChange = self.leaderboardStore:recompute_leader(self.players)
    SyncBroadcast.sync_leader_change(self, leaderChange, now)
    if (not leaderChange.changed) and deathOpts.leaderDied then
      SyncBroadcast.broadcast_leader_state(self, now, true)
    end
  end

  return deaths
end

function Runtime:_step_dummy_patrol(now)
  self.gmSandbox:step_dummy_patrol(now)
end

function Runtime:_step_tick(now)
  self.tick = self.tick + 1
  local fxEvents = {}
  self.gmSandbox:step_dummy_patrol(now)
  local snapshots, snapByUid, snapCount = SyncBroadcast.collect_alive_blade_snapshots(self, now, true)
  local playerGrid = nil
  local hasAiUnits = (self.botCount or 0) > 0 or (self.botManager and self.botManager:has_dummy_brains())
  if snapCount >= 2 or (snapCount > 0 and (self.arena:has_ice_blocks() or self.arena:has_drops() or hasAiUnits)) then
    playerGrid = SyncBroadcast.rebuild_player_grid(self, snapshots, snapCount)
  end
  if self.botManager and hasAiUnits then
    local leaderInfo = nil
    local leaderId = self.leaderboardStore:get_leader_user_id()
    if leaderId then
      local leaderSnap = snapByUid[leaderId]
      local leaderPlayer = self.players[leaderId]
      if leaderSnap and leaderPlayer then
        leaderInfo = self._leaderInfo
        leaderInfo.userId = leaderId
        leaderInfo.x = leaderSnap.x
        leaderInfo.z = leaderSnap.z
        leaderInfo.player = leaderPlayer
      end
    end
    local _, iceGrid = self.arena:get_ice_view()
    local worldDrops, dropGrid = self.arena:get_drop_view()
    self.botManager:step_tick(now, self.tick, snapshots, snapByUid, playerGrid, iceGrid, worldDrops, leaderInfo, dropGrid)
  end
  self:_step_ice_combat(now, fxEvents, snapshots, snapByUid, playerGrid)
  local deaths = self:_step_pvp_combat(now, fxEvents, snapshots, snapByUid, playerGrid)
  if self.arena:has_drops() then
    if playerGrid and deaths and #deaths > 0 then
      for i = 1, #snapshots do
        if snapshots[i].rOut > playerGrid.maxROut then
          playerGrid.maxROut = snapshots[i].rOut
        end
      end
    end
    self:_step_world_drop_pickups(now, fxEvents, snapshots, playerGrid)
  end
  if deaths then
    for _, d in ipairs(deaths) do
      local vs = d.victimSnap
      local isDummyVictim = (vs.player and vs.player.isDummy == true) or Config.is_dummy_user_id(vs.userId)
      local dropOpts = nil
      if isDummyVictim or d.isShutdown then
        dropOpts = { fromDummy = isDummyVictim, shutdown = d.isShutdown == true }
      end
      self:_spawn_kill_drops(vs.player, vs.x, vs.y, vs.z, now, fxEvents, dropOpts)
    end
  end
  SessionLifecycle.step_status_timers(self, now, fxEvents)
  self:_expire_world_drops(now)
  self:_step_ice_refill()
  if self.botManager then
    self.botManager:tick_population(now)
  end
  SyncBroadcast.step_room_leaderboards(self, now)
  self.leaderboardStore:step_flush(self.players, now, self.host)
  if self.leaderboardStore:get_leader_user_id() then
    SyncBroadcast.broadcast_leader_state(self, now, false)
  end
  if #fxEvents > 0 then
    self.host.broadcast_fx(Protocol.pack_fx_batch(fxEvents))
  end
end

function Runtime:on_step(dt)
  if not dt or dt < 0 then
    dt = 0
  end
  self.acc = self.acc + dt

  local steps = 0
  while self.acc >= Config.FIXED_DT and steps < Config.MAX_STEPS_PER_FRAME do
    self.acc = self.acc - Config.FIXED_DT
    steps = steps + 1
    self:_step_tick(self.host.now())
  end

  if steps >= Config.MAX_STEPS_PER_FRAME and self.acc >= Config.FIXED_DT then
    self.acc = 0.0
  end
end

function Runtime:on_gm_command(userId, payload, isStudio)
  return self.gmSandbox:on_gm_command(userId, payload, isStudio)
end

function Runtime:get_tick()
  return self.tick
end

function Runtime:get_player(userId)
  return self.players[userId]
end

function Runtime:get_player_count()
  return self.playerCount
end

function Runtime:get_real_player_count()
  return self.playerCount
end

function Runtime:get_bot_count()
  return self.botCount or 0
end

function Runtime:set_ai_enabled(enabled)
  if self.botManager then
    self.botManager:set_enabled(enabled)
  end
end

function Runtime:set_ai_target_population(count)
  if self.botManager then
    return self.botManager:set_target_population(count)
  end
  return 0
end

function Runtime:clear_all_bots()
  if self.botManager then
    return self.botManager:clear_all_bots()
  end
  return 0
end

function Runtime:spawn_bot(opts)
  if self.botManager then
    return self.botManager:spawn_bot(opts)
  end
  return nil, "no_bot_manager"
end

function Runtime:remove_bot(botUid, reason)
  if self.botManager then
    return self.botManager:remove_bot(botUid, reason)
  end
  return false
end

function Runtime:get_dummy_count()
  return self.gmSandbox:get_dummy_count()
end

function Runtime:get_server_time()
  return self.host.now()
end

function Runtime:get_ice_target_count()
  return self.arena:target_ice_count(self.playerCount + (self.botCount or 0))
end

function Runtime:get_ice_blocks()
  local blocks = self.arena:get_ice_view()
  return blocks
end

function Runtime:get_ice_block_count()
  return self.arena:get_ice_count()
end

function Runtime:get_world_drops()
  local drops = self.arena:get_drop_view()
  return drops
end

function Runtime:get_world_drop_count()
  return self.arena:get_drop_count()
end

function Runtime:get_drop_grid()
  local _, grid = self.arena:get_drop_view()
  return grid
end

function Runtime:get_leader_user_id()
  return self.leaderboardStore:get_leader_user_id()
end

function Runtime:get_room_leaderboard(boardKind, limit)
  return self.leaderboardStore:get_room_board(self.players, boardKind, limit)
end

function Runtime:flush_leaderboards(force)
  return self.leaderboardStore:flush_dirty_batch(self.players, force and "close" or "manual", self.host.now(), force == true)
end

return Runtime
