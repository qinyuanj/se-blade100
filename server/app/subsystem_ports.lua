local Kernel = require("common.kernel.api")
local Config = Kernel.Config
local Stats = Kernel.Stats
local Protocol = require("common.protocol.api").Protocol
local ServerCore = require("server.core.api")
local StateMatrix = ServerCore.StateMatrix
local SyncBroadcast = require("server.app.sync_broadcast")
local SessionLifecycle = require("server.app.session_lifecycle")
local CombatSettlement = require("server.app.combat_settlement")
local Tutorial = require("server.app.tutorial")

local SubsystemPorts = {}

local copy_stats = Stats.copy_stats

function SubsystemPorts.build_bot_ports(ctx)
  local clock = ctx._clock
  local world = ctx._world
  local nowFn = clock.now
  local getPos = world.get_player_xyz or world.get_player_position
  local setClimb = world.set_climb_enabled
  local rollPlayer = world.roll_player
  local aliveState = Config.PLAYER_STATE.ALIVE
  return {
    spawn_bot_entity = function(botUid, displayName, tierId, archetypeId, botOpts)
      return SessionLifecycle.spawn_bot_entity(ctx, botUid, displayName, tierId, archetypeId, botOpts)
    end,
    despawn_bot_entity = function(botUid)
      return SessionLifecycle.despawn_bot_entity(ctx, botUid)
    end,
    move_player = world.move_player,
    jump_player = world.jump_player,
    set_climb_enabled = function(uid, enabled)
      if not setClimb then
        return false
      end
      local p = ctx.players[uid]
      if not p or p.isDummy or not p.isBot then
        return setClimb(uid, false)
      end
      local wantEnabled = (enabled == true)
      if wantEnabled then
        local now = nowFn()
        if p.state ~= aliveState or StateMatrix.is_stunned(p, now) then
          wantEnabled = false
        end
      end
      return setClimb(uid, wantEnabled)
    end,
    roll_player = function(uid)
      if not rollPlayer then
        return false
      end
      local p = ctx.players[uid]
      if not p or p.isDummy or not p.isBot or p.state ~= aliveState then
        return false
      end
      if StateMatrix.is_stunned(p, nowFn()) then
        return false
      end
      return rollPlayer(uid)
    end,
    cast_held_item = function(uid, dirX, dirZ, botSnap, playerGrid)
      local outcome = SessionLifecycle.on_intent(ctx, uid, {
        kind = Config.INTENT_KIND.USE_HELD_ITEM,
        dir = { x = dirX, z = dirZ },
      })
      if outcome and outcome.used and outcome.itemId == Config.HELD_ITEM.TELEPORT and outcome.toX ~= nil and botSnap then
        SyncBroadcast.relocate_snapshot_instant(botSnap, outcome.toX, outcome.toY, outcome.toZ, playerGrid)
      end
      return outcome
    end,
    cast_blade_skill = function(uid, skillId)
      local player = ctx.players[uid]
      if not player or not player.isBot or player.isDummy then
        return nil
      end
      return SessionLifecycle.on_intent(ctx, uid, {
        kind = Config.INTENT_KIND.USE_BLADE_SKILL,
        skillId = skillId,
      })
    end,
    get_player_position = getPos,
    get_real_player_count = function()
      return ctx.playerCount
    end,
    is_player_dead = function(uid)
      local p = ctx.players[uid]
      return p ~= nil and p.state == Config.PLAYER_STATE.DEAD
    end,
    get_death_order = function(uid)
      local p = ctx.players[uid]
      return p and p.deathOrder or nil
    end,
    get_death_time = function(uid)
      local p = ctx.players[uid]
      return p and p.lastDeathTime or nil
    end,
    get_kill_board_meta = function(uid)
      local p = ctx.players[uid]
      if not p then
        return nil
      end
      return p.killCount or 0, p.killAchievedAt or 0.0, p.killAchievedSeq or 0
    end,
    collect_alive_real_positions = function(snapByUid, outX, outZ)
      local count = 0
      for uid, player in pairs(ctx.players) do
        if (not player.isBot) and (not player.isDummy) and player.state == aliveState then
          local px, _, pz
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
  local clock = ctx._clock
  local world = ctx._world
  local net = ctx._net
  return {
    now = clock.now,
    get_player = function(uid)
      return ctx.players[uid]
    end,
    for_each_player = function(fn)
      for uid, p in pairs(ctx.players) do
        fn(uid, p)
      end
    end,
    get_player_position = world.get_player_position,
    get_player_xyz = world.get_player_xyz,
    get_player_forward = world.get_player_forward,
    teleport_player = function(uid, tx, ty, tz)
      local p = ctx.players[uid]
      if p then
        p._lastSnapX = nil
        p._lastSnapZ = nil
      end
      return world.teleport_player(uid, tx, ty, tz)
    end,
    sync_player = function(player, now)
      SyncBroadcast.sync_player(ctx, player, now)
    end,
    send_hud = function(player, now)
      SyncBroadcast.send_hud(ctx, player, now)
    end,
    send_respawn_state = function(player, now)
      SyncBroadcast.send_respawn_state(ctx, player, now)
    end,
    clear_perm_save = function(player)
      return ctx.economy:clear_player_perm_save(player, ctx._storage)
    end,
    send_ui = function(uid, payload)
      if net.send_ui then
        return net.send_ui(uid, payload)
      end
    end,
    broadcast_fx = function(fxEvents)
      if net.broadcast_fx then
        net.broadcast_fx(Protocol.pack_fx_batch(fxEvents))
      end
    end,
    register_dummy = function(dummy, sx, sy, sz, now)
      local dummyUid = dummy.userId
      dummy.lifeId = SessionLifecycle.allocate_life_id(ctx)
      ctx.players[dummyUid] = dummy
      ctx.dummyCount = (ctx.dummyCount or 0) + 1
      ctx.leaderboardStore:on_player_join(dummy, now)
      if world.create_dummy_unit ~= nil then
        world.create_dummy_unit(dummyUid, dummy.name, sx, sy, sz)
        world.configure_character(dummyUid)
      else
        world.teleport_player(dummyUid, sx, sy, sz)
        world.configure_character(dummyUid)
      end
      dummy._lastSnapX = nil
      dummy._lastSnapZ = nil
      SyncBroadcast.sync_player(ctx, dummy, now)
    end,
    unregister_dummy = function(dummyUid, cooldownsCleared)
      local dummy = ctx.players[dummyUid]
      if dummy then
        SessionLifecycle.reset_multi_kill(dummy)
        SessionLifecycle.reset_kill_streak(dummy)
      end
      ctx.players[dummyUid] = nil
      ctx.dummyCount = math.max(0, (ctx.dummyCount or 0) - 1)
      if not cooldownsCleared then
        ctx.arena:clear_player(dummyUid)
      end
      world.destroy_character(dummyUid)
    end,
    get_dummy_count = function()
      return ctx.dummyCount or 0
    end,
    apply_upgrade = function(player, upgradeType, now)
      return CombatSettlement.apply_upgrade_and_sync(ctx, player, upgradeType, now)
    end,
    notify_tutorial_stats = function(player, now)
      Tutorial.on_stats_changed(ctx, player, now)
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
      local block = ctx.arena:spawn_gm_ice(kind, sx, groundY, sz, clock.rand)
      world.upsert_ice_block(
        block.id, block.kind, block.x, block.y, block.z,
        block.hp, block.maxHp, block.rewardKind, block.rewardId
      )
      return block.id
    end,
    clear_gm_ice = function()
      ctx.arena:clear_gm_ice(function(id)
        world.remove_ice_block(id)
      end)
    end,
    clear_dummy_drops = function()
      local dropIds = ctx.arena:collect_drop_ids(function(drop)
        return drop.fromDummy == true
      end)
      for _, id in ipairs(dropIds) do
        CombatSettlement.remove_world_drop(ctx, id)
      end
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
    reset_player_for_sandbox = function(player, now)
      player.runStats = copy_stats(nil)
      player.heldItem = ""
      player.stunEnd = 0.0
      player.slowEnd = 0.0
      player.speedBoostEnd = 0.0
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
