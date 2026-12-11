local Kernel = require("common.kernel.api")
local Config = Kernel.Config
local Stats = Kernel.Stats
local Protocol = require("common.protocol.api").Protocol
local SpatialGrid = require("server.core.api").SpatialGrid
local SyncBroadcast = require("server.app.sync_broadcast")
local SessionLifecycle = require("server.app.session_lifecycle")
local CombatSettlement = require("server.app.combat_settlement")

local SubsystemPorts = {}

local copy_stats = Stats.copy_stats

function SubsystemPorts.build_bot_ports(ctx)
  local host = ctx.host
  local getPos = host.get_player_xyz or host.get_player_position
  local aliveState = Config.PLAYER_STATE.ALIVE
  return {
    spawn_bot_entity = function(botUid, displayName, tierId, archetypeId, botOpts)
      return SessionLifecycle.spawn_bot_entity(ctx, botUid, displayName, tierId, archetypeId, botOpts)
    end,
    despawn_bot_entity = function(botUid)
      return SessionLifecycle.despawn_bot_entity(ctx, botUid)
    end,
    move_player = host.move_player,
    jump_player = host.jump_player,
    cast_held_item = function(uid, dirX, dirZ, botSnap, playerGrid)
      local outcome = SessionLifecycle.on_intent(ctx, uid, {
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
      ctx.gmSandbox:set_dummy_patrol(uid, enabled)
    end,
    get_player_position = getPos,
    get_real_player_count = function()
      return ctx.playerCount
    end,
    get_leader_user_id = function()
      return ctx.leaderboardStore:get_leader_user_id()
    end,
    is_player_dead = function(uid)
      local p = ctx.players[uid]
      return p ~= nil and p.state == Config.PLAYER_STATE.DEAD
    end,
    get_dummy = function(uid)
      local p = ctx.players[uid]
      return (p and p.isDummy) and p or nil
    end,
    list_dummy_ids = function()
      local ids = {}
      for uid, p in pairs(ctx.players) do
        if p.isDummy then
          ids[#ids + 1] = uid
        end
      end
      return ids
    end,
    collect_alive_real_positions = function(snapByUid, outX, outZ)
      local count = 0
      for uid, player in pairs(ctx.players) do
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

function SubsystemPorts.build_gm_ports(ctx)
  local host = ctx.host
  return {
    now = host.now,
    rand = host.rand,
    get_tick = function()
      return ctx.tick
    end,
    get_player = function(uid)
      return ctx.players[uid]
    end,
    for_each_player = function(fn)
      for uid, p in pairs(ctx.players) do
        fn(uid, p)
      end
    end,
    get_player_position = host.get_player_position,
    get_player_xyz = host.get_player_xyz,
    get_player_forward = host.get_player_forward,
    teleport_player = function(uid, tx, ty, tz)
      local p = ctx.players[uid]
      if p then
        p._lastSnapX = nil
        p._lastSnapZ = nil
      end
      return host.teleport_player(uid, tx, ty, tz)
    end,
    sync_player = function(player, now)
      SyncBroadcast.sync_player(ctx, player, now)
    end,
    send_hud = function(player, now)
      SyncBroadcast.send_hud(ctx, player, now)
    end,
    send_ui = host.send_ui,
    broadcast_fx = function(fxEvents)
      if host.broadcast_fx then
        host.broadcast_fx(Protocol.pack_fx_batch(fxEvents))
      end
    end,
    register_dummy = function(dummy, sx, sy, sz, now)
      local dummyUid = dummy.userId
      ctx.players[dummyUid] = dummy
      ctx.dummyCount = (ctx.dummyCount or 0) + 1
      ctx.leaderboardStore:on_player_join(dummy, now)
      if host.create_dummy_unit ~= nil then
        host.create_dummy_unit(dummyUid, dummy.name, sx, sy, sz)
        host.configure_character(dummyUid)
      else
        host.teleport_player(dummyUid, sx, sy, sz)
        host.configure_character(dummyUid)
      end
      dummy._lastSnapX = nil
      dummy._lastSnapZ = nil
      SyncBroadcast.sync_player(ctx, dummy, now)
    end,
    unregister_dummy = function(dummyUid)
      local dummy = ctx.players[dummyUid]
      if dummy then
        SessionLifecycle.reset_multi_kill(dummy)
        SessionLifecycle.reset_kill_streak(dummy)
      end
      ctx.players[dummyUid] = nil
      ctx.dummyCount = math.max(0, (ctx.dummyCount or 0) - 1)
      if ctx.botManager then
        ctx.botManager:on_dummy_removed(dummyUid)
      end
      ctx.arena:clear_player(dummyUid)
      host.destroy_character(dummyUid)
    end,
    get_dummy_count = function()
      return ctx.dummyCount or 0
    end,
    apply_upgrade = function(player, upgradeType, now)
      return CombatSettlement.apply_upgrade_and_sync(ctx, player, upgradeType, now)
    end,
    kill_player = function(player, now, fxEvents)
      CombatSettlement.enter_dead_state(ctx, player, nil, nil, now, false, fxEvents)
    end,
    set_sandbox_kills = function(player, killCount, now)
      ctx.leaderboardStore:set_sandbox_kills(player, killCount, now)
    end,
    recompute_and_sync_leader = function(now)
      local change = ctx.leaderboardStore:recompute_leader(ctx.players)
      SyncBroadcast.sync_leader_change(ctx, change, now)
      return change
    end,
    spawn_gm_ice = function(kind, sx, sy, sz)
      local groundY = CombatSettlement.resolve_ground_y(ctx, sx, sy, sz)
      local block = ctx.arena:spawn_gm_ice(kind, sx, groundY, sz, host.rand)
      host.upsert_ice_block(
        block.id, block.kind, block.x, block.y, block.z,
        block.hp, block.maxHp, block.rewardKind, block.rewardId
      )
      return block.id
    end,
    clear_gm_ice = function()
      ctx.arena:clear_gm_ice(function(id)
        host.remove_ice_block(id)
      end)
    end,
    spawn_gm_drop = function(sx, sy, sz, now, fxEvents)
      CombatSettlement.spawn_world_drop(ctx, ctx.arena:build_gm_drop_spec(sx, sy, sz, host.rand), now, fxEvents)
    end,
    clear_gm_drops = function()
      local dropIds = ctx.arena:collect_drop_ids(function(drop)
        return drop.gmSpawned or drop.fromDummy
      end)
      for _, id in ipairs(dropIds) do
        CombatSettlement.remove_world_drop(ctx, id)
      end
    end,
    set_ai_enabled = function(enabled)
      if ctx.botManager then
        ctx.botManager:set_enabled(enabled)
        return ctx.botManager:is_enabled()
      end
      return false
    end,
    set_ai_target_population = function(count)
      if ctx.botManager then
        return ctx.botManager:set_target_population(count)
      end
      return 0
    end,
    clear_all_bots = function()
      if ctx.botManager then
        return ctx.botManager:clear_all_bots()
      end
      return 0
    end,
    toggle_dummy_brain = function(dummyUid, enabled, tier)
      return ctx.botManager:toggle_dummy_brain(dummyUid, enabled, tier)
    end,
    reset_player_for_sandbox = function(player, now)
      player.runStats = copy_stats(nil)
      player.heldItem = ""
      player.stunEnd = 0.0
      player.slowEnd = 0.0
      player.invulnerableEnd = 0.0
      player.protectedEnd = 0.0
      player.reforgeEnd = 0.0
      ctx.leaderboardStore:set_sandbox_kills(player, 0, now)

      SessionLifecycle.clear_respawn_timer(player)
      player.deathSnapshot = nil
      ctx.arena:clear_player(player.userId)
      SyncBroadcast.send_respawn_state(ctx, player, now, { visible = false })

      SessionLifecycle.spawn_into_arena(ctx, player, now)

      local change = ctx.leaderboardStore:recompute_leader(ctx.players)
      SyncBroadcast.sync_leader_change(ctx, change, now)
      if not (change and change.changed) then
        SyncBroadcast.broadcast_leader_state(ctx, now, true)
      end
      SyncBroadcast.broadcast_room_leaderboards(ctx, now)
    end,
  }
end

return SubsystemPorts
