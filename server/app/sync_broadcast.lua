local Kernel = require("common.kernel.api")
local Config = Kernel.Config
local Geometry = Kernel.Geometry
local Stats = Kernel.Stats
local ProtocolApi = require("common.protocol.api")
local Protocol = ProtocolApi.Protocol
local PresentationRules = ProtocolApi.PresentationRules
local ServerCore = require("server.core.api")
local SpatialGrid = ServerCore.SpatialGrid
local StateMatrix = ServerCore.StateMatrix

local SyncBroadcast = {}

local function build_fresnel_prop(player, now)
  local mode = PresentationRules.resolve_fresnel_from_booleans(
    player.isLeader == true,
    StateMatrix.is_invulnerable(player, now),
    StateMatrix.is_stunned(player, now),
    StateMatrix.is_slowed(player, now),
    player.isRedName == true,
    StateMatrix.is_protected(player, now),
    StateMatrix.is_speed_boosted(player, now),
    false,
    player.state ~= Config.PLAYER_STATE.ALIVE
  )
  return Protocol.fresnel_spec(mode)
end

function SyncBroadcast.collect_other_alive_positions(ctx, excludeUserId)
  local list = {}
  local getPos = ctx._world.get_player_position
  for uid, p in pairs(ctx.players) do
    if uid ~= excludeUserId and p.state == Config.PLAYER_STATE.ALIVE then
      local px, py, pz = getPos(uid)
      if px ~= nil then
        list[#list + 1] = { x = px, y = py or Config.SPAWN_DEFAULT_Y, z = pz }
      end
    end
  end
  return list
end

function SyncBroadcast.ensure_player_grid(ctx)
  local grid = ctx._playerGrid
  if not grid then
    grid = SpatialGrid.new()
    ctx._playerGrid = grid
  end
  return grid
end

function SyncBroadcast.rebuild_player_grid(ctx, snapshots, snapCount)
  return SpatialGrid.rebuild_snapshots(SyncBroadcast.ensure_player_grid(ctx), snapshots, snapCount)
end

function SyncBroadcast.relocate_snapshot_instant(snap, x, y, z, playerGrid)
  snap.x = x
  if y ~= nil then
    snap.y = y
  end
  snap.z = z
  -- 瞬移等瞬时跳变同步清空本 tick 扫掠历史，避免拼刀沿被跳过的路径误判。
  snap.prevX = snap.x
  snap.prevZ = snap.z
  snap.disp = 0.0
  if playerGrid then
    SpatialGrid.relocate_snapshot(playerGrid, snap)
  end
end

function SyncBroadcast.refresh_snapshot_stats(snap, now)
  if not snap then
    return
  end
  local player = snap.player
  if player then
    Stats.sync_effective_blade_length(player, now)
  end
  snap.bodyRadius = player.stats.bodyRadius
  snap.rIn = snap.bodyRadius
  snap.rOut = snap.bodyRadius + player.stats.bladeLength
  snap.thetaPrev = Geometry.base_angle(player.anchor, now - Config.FIXED_DT)
  snap.dTheta = player.anchor.omegaRad * Config.FIXED_DT
end

function SyncBroadcast.collect_alive_blade_snapshots(ctx, now, reuseBuffers)
  local list = reuseBuffers and ctx._snapList or {}
  local byUserId = reuseBuffers and ctx._snapByUid or {}
  local lastCount = reuseBuffers and ctx._snapLastCount or nil
  if reuseBuffers and byUserId then
    for k in pairs(byUserId) do
      byUserId[k] = nil
    end
  end

  local world = ctx._world
  local getPos = world.get_player_xyz or world.get_player_position
  local baseAngle = Geometry.base_angle
  local tPrev = now - Config.FIXED_DT
  local fixedDt = Config.FIXED_DT
  local defaultY = Config.SPAWN_DEFAULT_Y
  local aliveState = Config.PLAYER_STATE.ALIVE
  local contactOffset = Config.BLADE_CLASH_CONTACT_OFFSET or 0.0
  local maxTickDisp = Config.BLADE_CLASH_MAX_TICK_DISP or 2.0
  local maxTickDispSq = maxTickDisp * maxTickDisp
  local sqrt = math.sqrt
  local n = 0

  for _, player in pairs(ctx.players) do
    if player.state == aliveState then
      local uid = player.userId
      local px, py, pz = getPos(uid)
      if px ~= nil then
        Stats.sync_effective_blade_length(player, now)
        n = n + 1
        local snap = player._snap
        if not snap then
          snap = { player = player, userId = uid }
          player._snap = snap
        end
        local anchor = player.anchor
        local stats = player.stats
        local bodyR = stats.bodyRadius
        local prevX = player._lastSnapX
        local prevZ = player._lastSnapZ
        local disp = 0.0
        if prevX == nil or prevZ == nil then
          prevX = px
          prevZ = pz
        else
          local dx = px - prevX
          local dz = pz - prevZ
          local d2 = dx * dx + dz * dz
          if d2 > maxTickDispSq then
            prevX = px
            prevZ = pz
          elseif d2 > 0.0 then
            disp = sqrt(d2)
          end
        end
        player._lastSnapX = px
        player._lastSnapZ = pz
        snap.userId = uid
        snap.x = px
        snap.y = py or defaultY
        snap.z = pz
        snap.prevX = prevX
        snap.prevZ = prevZ
        snap.disp = disp
        snap.contactOffset = contactOffset
        snap.thetaPrev = baseAngle(anchor, tPrev)
        snap.dTheta = anchor.omegaRad * fixedDt
        snap.bodyRadius = bodyR
        snap.rIn = bodyR
        snap.rOut = bodyR + stats.bladeLength
        list[n] = snap
        byUserId[uid] = snap
      end
    end
  end

  if lastCount and n < lastCount then
    for i = n + 1, lastCount do
      list[i] = nil
    end
  end
  if reuseBuffers then
    ctx._snapLastCount = n
  end
  return list, byUserId, n
end

function SyncBroadcast.sync_player(ctx, player, now)
  local tNow = now or ctx._clock.now()
  Stats.sync_effective_blade_length(player, tNow)
  local attrs = Protocol.pack_player_attrs(player, tNow)
  if player.isDummy then
    attrs[Config.ATTRS.IS_DUMMY] = true
    attrs[Config.ATTRS.DUMMY_ID] = player.userId
    attrs[Config.ATTRS.UNIT_ID] = player.userId
    attrs[Config.ATTRS.DUMMY_PATROL] = player.patrolEnabled == true
  elseif player.isBot then
    attrs[Config.ATTRS.IS_BOT] = true
    attrs[Config.ATTRS.BOT_TIER] = player.botTier or "standard"
    attrs[Config.ATTRS.UNIT_ID] = player.userId
    attrs[Config.ATTRS.DUMMY_ID] = player.userId
  end
  local world = ctx._world
  local canMove = StateMatrix.can_move(player, now)
  if (player.isBot or player.isDummy) and not canMove and world.set_climb_enabled then
    world.set_climb_enabled(player.userId, false)
  end
  local walkSpeed = canMove and player.stats.walkSpeed or 0.0
  local controllerProps = {
    maxHealth = player.stats.maxHealth,
    health = player.health,
    walkSpeed = walkSpeed,
    jumpingEnabled = canMove,
    visible = player.state == Config.PLAYER_STATE.ALIVE,
    scale = player.isRedName == true and Config.RED_NAME_SCALE or 1.0,
    fresnel = build_fresnel_prop(player, now),
  }
  world.sync_player(player.userId, attrs, controllerProps)
end

function SyncBroadcast.send_hud(ctx, player, now)
  if not player or player.isDummy or player.isBot or Config.is_virtual_user_id(player.userId) then
    return
  end
  local pending = ctx._tickHudPending
  if pending then
    pending[player.userId] = player
    return
  end
  local sendUi = ctx._net.send_ui
  if sendUi then
    sendUi(player.userId, Protocol.build_hud_payload(player, now))
  end
end

function SyncBroadcast.flush_tick_hud(ctx, now)
  local pending = ctx._tickHudPending
  if not pending then
    return 0
  end
  ctx._tickHudPending = nil
  local sendUi = ctx._net.send_ui
  local count = 0
  for userId, player in pairs(pending) do
    pending[userId] = nil
    if sendUi and ctx.players[userId] == player then
      sendUi(userId, Protocol.build_hud_payload(player, now))
      count = count + 1
    end
  end
  return count
end

function SyncBroadcast.send_respawn_state(ctx, player, now, extra)
  if not player or player.isDummy or player.isBot or Config.is_virtual_user_id(player.userId) then
    return
  end
  local sendUi = ctx._net.send_ui
  if sendUi then
    sendUi(player.userId, Protocol.build_respawn_payload(player, now, extra))
  end
end

function SyncBroadcast.broadcast_room_leaderboards(ctx, now)
  local broadcastUi = ctx._net.broadcast_ui
  if not broadcastUi then
    return
  end
  local payload = ctx.leaderboardStore:build_broadcast_payload(ctx.players, now, ctx._world.get_player_position)
  broadcastUi(payload)
end

function SyncBroadcast.step_room_leaderboards(ctx, now)
  ctx.boardBroadcastTicks = ctx.boardBroadcastTicks + 1
  local globalDirty = ctx.leaderboardStore:consume_global_boards_dirty()
  if globalDirty or ctx.boardBroadcastTicks >= Config.LEADERBOARD_BROADCAST_TICKS then
    ctx.boardBroadcastTicks = 0
    SyncBroadcast.broadcast_room_leaderboards(ctx, now)
  end
end

function SyncBroadcast.broadcast_leader_state(ctx, now, force)
  local broadcastUi = ctx._net.broadcast_ui
  if not broadcastUi then
    return
  end
  local leaderId = ctx.leaderboardStore:get_leader_user_id()
  local leaderPlayer = leaderId and ctx.players[leaderId] or nil
  local lx, ly, lz = nil, nil, nil
  if leaderPlayer then
    lx, ly, lz = ctx._world.get_player_position(leaderId)
  end
  local state = leaderPlayer and leaderPlayer.state or nil
  local prev = ctx._lastLeaderBroadcast
  local changed = force or (prev == nil)
    or prev.userId ~= leaderId
    or prev.state ~= state
  if not changed and leaderPlayer and lx ~= nil and prev.x ~= nil then
    if Geometry.xz_distance_sq(lx, lz, prev.x, prev.z) > 0.0625 then
      changed = true
    end
  elseif not changed and leaderPlayer and (lx ~= prev.x or lz ~= prev.z) then
    changed = true
  end
  if not changed then
    return
  end
  ctx._lastLeaderBroadcast = {
    userId = leaderId,
    state = state,
    x = lx,
    z = lz,
  }
  local pos = (lx ~= nil) and { x = lx, y = ly or Config.SPAWN_DEFAULT_Y, z = lz } or nil
  broadcastUi(Protocol.build_leader_state_payload(leaderPlayer, pos, now))
end

function SyncBroadcast.sync_leader_change(ctx, change, now)
  if not change or not change.changed then
    return
  end
  if change.prevLeaderId and ctx.players[change.prevLeaderId] then
    local prevLeader = ctx.players[change.prevLeaderId]
    SyncBroadcast.sync_player(ctx, prevLeader, now)
    SyncBroadcast.send_hud(ctx, prevLeader, now)
  end
  if change.newLeaderId and ctx.players[change.newLeaderId] then
    local newLeader = ctx.players[change.newLeaderId]
    SyncBroadcast.sync_player(ctx, newLeader, now)
    SyncBroadcast.send_hud(ctx, newLeader, now)
  end
  SyncBroadcast.broadcast_leader_state(ctx, now, true)
end

return SyncBroadcast
