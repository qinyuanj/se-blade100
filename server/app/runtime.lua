local Kernel = require("common.kernel.api")
local Config = Kernel.Config
local Stats = Kernel.Stats
local Protocol = require("common.protocol.api").Protocol
local ServerCore = require("server.core.api")
local SpatialGrid = ServerCore.SpatialGrid
local Rng = ServerCore.Rng
local CombatArena = require("server.combat_arena.api")
local ShopRank = require("server.shop_rank.api")
local LeaderboardStore = ShopRank.LeaderboardStore
local Economy = ShopRank.Economy
local BotManager = require("server.ai_bots.api").BotManager
local GmSandbox = require("server.devtools.gm.api").GmSandbox
local SyncBroadcast = require("server.app.sync_broadcast")
local SessionLifecycle = require("server.app.session_lifecycle")
local CombatSettlement = require("server.app.combat_settlement")

local Runtime = {}
Runtime.__index = Runtime

local copy_stats = Stats.copy_stats
local reset_multi_kill = SessionLifecycle.reset_multi_kill
local reset_kill_streak = SessionLifecycle.reset_kill_streak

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
      return CombatSettlement.apply_upgrade_and_sync(self, player, upgradeType, now)
    end,
    kill_player = function(player, now, fxEvents)
      CombatSettlement.enter_dead_state(self, player, nil, nil, now, false, fxEvents)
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
      CombatSettlement.spawn_world_drop(self, self.arena:build_gm_drop_spec(sx, sy, sz, host.rand), now, fxEvents)
    end,
    clear_gm_drops = function()
      local dropIds = self.arena:collect_drop_ids(function(drop)
        return drop.gmSpawned or drop.fromDummy
      end)
      for _, id in ipairs(dropIds) do
        CombatSettlement.remove_world_drop(self, id)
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
  CombatSettlement.step_ice_combat(self, now, fxEvents, snapshots, snapByUid, playerGrid)
  local deaths = CombatSettlement.step_pvp_combat(self, now, fxEvents, snapshots, snapByUid, playerGrid)
  if self.arena:has_drops() then
    if playerGrid and deaths and #deaths > 0 then
      for i = 1, #snapshots do
        if snapshots[i].rOut > playerGrid.maxROut then
          playerGrid.maxROut = snapshots[i].rOut
        end
      end
    end
    CombatSettlement.step_world_drop_pickups(self, now, fxEvents, snapshots, playerGrid)
  end
  CombatSettlement.spawn_deaths_kill_drops(self, deaths, now, fxEvents)
  SessionLifecycle.step_status_timers(self, now, fxEvents)
  CombatSettlement.expire_world_drops(self, now)
  CombatSettlement.step_ice_refill(self)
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
