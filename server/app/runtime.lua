local Kernel = require("common.kernel.api")
local Config = Kernel.Config
local Geometry = Kernel.Geometry
local SpatialTopology = Kernel.SpatialTopology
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

local Runtime = {}
Runtime.__index = Runtime

local function collect_other_alive_positions(players, host, excludeUserId)
  local list = {}
  for uid, p in pairs(players) do
    if uid ~= excludeUserId and p.state == Config.PLAYER_STATE.ALIVE then
      local px, py, pz = host.get_player_position(uid)
      if px ~= nil then
        list[#list + 1] = { x = px, y = py or Config.SPAWN_DEFAULT_Y, z = pz }
      end
    end
  end
  return list
end

local copy_stats = Stats.copy_stats

local function clear_player_combat_refs(self, userId)
  for _, cdMap in pairs(self.iceHitCooldowns) do
    cdMap[userId] = nil
  end
  self.arena:clear_player(userId)
end

local function clear_respawn_timer(player)
  player.respawnRemain = 0.0
  player.respawnTotal = 0.0
  Economy.clear_respawn_pause(player)
  player.respawnUiBucket = nil
  player.deathTick = nil
end

local TIME_EPS = 1e-9
local iceCombatCandBuf = {}

local function reset_multi_kill(player)
  player.multiKillCount = 0
  player.multiKillExpireAt = 0.0
end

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

local function reset_kill_streak(player)
  player.killStreak = 0
  player.isRedName = false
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

local function build_fresnel_prop(player, now)
  if player.state ~= Config.PLAYER_STATE.ALIVE then
    return Protocol.fresnel_spec("none")
  end
  local mode = Protocol.resolve_fresnel_mode(
    player.isLeader == true,
    StateMatrix.is_invulnerable(player, now),
    StateMatrix.is_stunned(player, now),
    StateMatrix.is_slowed(player, now),
    player.isRedName == true
  )
  return Protocol.fresnel_spec(mode)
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
      self:_sync_player(player, now)
    end,
    send_hud = function(player, now)
      self:_send_hud(player, now)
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
      clear_player_combat_refs(self, dummyUid)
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
      self:_sync_leader_change(change, now)
      return change
    end,
    spawn_gm_ice = function(kind, sx, sy, sz)
      local maxHp = (kind == Config.ICE_KIND.RARE) and Config.ICE_RARE_HP or Config.ICE_NORMAL_HP
      local reward = self.arena:roll_ice_drop(kind, host.rand)
      self.nextIceId = self.nextIceId + 1
      local id = "gm_ice_" .. tostring(self.nextIceId)
      local block = {
        id = id,
        kind = kind,
        x = sx,
        y = sy,
        z = sz,
        hp = maxHp,
        maxHp = maxHp,
        rewardKind = reward.kind,
        rewardId = reward.id,
        rewardType = reward.type,
        gmSpawned = true,
      }
      self.iceBlocks[id] = block
      self.iceBlockCount = self.iceBlockCount + 1
      SpatialGrid.add(self.iceGrid, block)
      host.upsert_ice_block(id, kind, sx, sy, sz, maxHp, maxHp, block.rewardKind, block.rewardId)
      return id
    end,
    clear_gm_ice = function()
      local iceIds = {}
      for id, ice in pairs(self.iceBlocks) do
        if ice.gmSpawned then
          iceIds[#iceIds + 1] = id
        end
      end
      for _, id in ipairs(iceIds) do
        local ice = self.iceBlocks[id]
        self.iceBlocks[id] = nil
        self.iceBlockCount = math.max(0, self.iceBlockCount - 1)
        SpatialGrid.remove(self.iceGrid, ice)
        self.iceHitCooldowns[id] = nil
        host.remove_ice_block(id)
      end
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

      clear_respawn_timer(player)
      player.deathSnapshot = nil
      clear_player_combat_refs(self, player.userId)
      self:_send_respawn_state(player, now, { visible = false })

      self:_spawn_into_arena(player, now)

      local change = self.leaderboardStore:recompute_leader(self.players)
      self:_sync_leader_change(change, now)
      if not (change and change.changed) then
        self:_broadcast_leader_state(now, true)
      end
      self:_broadcast_room_leaderboards(now)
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
  self.iceBlocks = {}
  self.iceBlockCount = 0
  self.iceGrid = SpatialGrid.new()
  self.nextIceId = 0
  self.iceRefillTicks = 0
  self.iceHitCooldowns = {}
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

function Runtime:_broadcast_room_leaderboards(now)
  if not self.host.broadcast_ui then
    return
  end
  local payload = self.leaderboardStore:build_broadcast_payload(self.players, now, self.host.get_player_position)
  self.host.broadcast_ui(payload)
end

function Runtime:_broadcast_leader_state(now, force)
  if not self.host.broadcast_ui then
    return
  end
  local leaderId = self.leaderboardStore:get_leader_user_id()
  local leaderPlayer = leaderId and self.players[leaderId] or nil
  local lx, ly, lz = nil, nil, nil
  if leaderPlayer then
    lx, ly, lz = self.host.get_player_position(leaderId)
  end
  local state = leaderPlayer and leaderPlayer.state or nil
  local prev = self._lastLeaderBroadcast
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
  self._lastLeaderBroadcast = {
    userId = leaderId,
    state = state,
    x = lx,
    z = lz,
  }
  local pos = (lx ~= nil) and { x = lx, y = ly or Config.SPAWN_DEFAULT_Y, z = lz } or nil
  self.host.broadcast_ui(Protocol.build_leader_state_payload(leaderPlayer, pos, now))
end

function Runtime:_sync_leader_change(change, now)
  if not change or not change.changed then
    return
  end
  if change.prevLeaderId and self.players[change.prevLeaderId] then
    local prevLeader = self.players[change.prevLeaderId]
    self:_sync_player(prevLeader, now)
    self:_send_hud(prevLeader, now)
  end
  if change.newLeaderId and self.players[change.newLeaderId] then
    local newLeader = self.players[change.newLeaderId]
    self:_sync_player(newLeader, now)
    self:_send_hud(newLeader, now)
  end
  self:_broadcast_leader_state(now, true)
end

function Runtime:_sync_player(player, now)
  local attrs = Protocol.pack_player_attrs(player)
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
  local canMove = StateMatrix.can_move(player, now)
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
  self.host.sync_player(player.userId, attrs, controllerProps)
end

function Runtime:_send_hud(player, now)
  if not player or player.isDummy or player.isBot or Config.is_virtual_user_id(player.userId) then
    return
  end
  if self.host.send_ui then
    self.host.send_ui(player.userId, Protocol.build_hud_payload(player, now))
  end
end

function Runtime:_send_respawn_state(player, now, extra)
  if not player or player.isDummy or player.isBot or Config.is_virtual_user_id(player.userId) then
    return
  end
  if self.host.send_ui then
    self.host.send_ui(player.userId, Protocol.build_respawn_payload(player, now, extra))
  end
end

function Runtime:_spawn_into_arena(player, now)
  reset_multi_kill(player)
  reset_kill_streak(player)
  player.state = Config.PLAYER_STATE.SPAWNING
  player.stunEnd = 0.0
  player.slowEnd = 0.0
  player.reforgeEnd = 0.0
  player.stats = Stats.compute(player.permStats, player.runStats, false)
  player.health = player.stats.maxHealth
  Stats.refill_blades(player)
  player.anchor = Geometry.create_anchor(now, 0.0, player.stats.bladeSpeedRad)
  player.invulnerableEnd = now + Config.SPAWN_INVULNERABLE_DURATION

  local aliveOthers = collect_other_alive_positions(self.players, self.host, player.userId)
  local sx, sy, sz = self.arena:pick_spawn_position(aliveOthers, self.host.rand)
  self.host.configure_character(player.userId)
  self.host.teleport_player(player.userId, sx, sy, sz)
  player._lastSnapX = nil
  player._lastSnapZ = nil

  player.state = Config.PLAYER_STATE.ALIVE
  self:_sync_player(player, now)
  self:_send_hud(player, now)
  return sx, sy, sz
end

function Runtime:on_player_join(userId, name)
  if not userId or Config.is_virtual_user_id(userId) or self.players[userId] then
    return
  end

  local now = self.host.now()
  local permStats, permRespawnCharmCount, permDirty, loadOk = self.economy:load_player_perm(self.host, userId)
  local player = {
    userId = userId,
    name = name or userId,
    state = Config.PLAYER_STATE.SPAWNING,
    permStats = permStats,
    permRespawnCharmCount = permRespawnCharmCount,
    permDirty = permDirty == true,
    permLoadFailed = (loadOk == false),
    runStats = copy_stats(nil),
    stats = nil,
    health = 0,
    blades = {},
    anchor = nil,
    invulnerableEnd = 0.0,
    stunEnd = 0.0,
    slowEnd = 0.0,
    heldItem = "",
    isLeader = false,
    reforgeEnd = 0.0,
    killCount = 0,
    multiKillCount = 0,
    multiKillExpireAt = 0.0,
    killStreak = 0,
    isRedName = false,
    respawnCount = 0,
    deathSeq = 0,
    deathTick = nil,
    respawnRemain = 0.0,
    respawnTotal = 0.0,
    respawnUiBucket = nil,
    deathSnapshot = nil,
  }
  Economy.clear_respawn_pause(player)
  self.players[userId] = player
  self.playerCount = self.playerCount + 1
  self.leaderboardStore:on_player_join(player, now)
  self:_spawn_into_arena(player, now)
end

function Runtime:spawn_bot_entity(botUid, displayName, tierId, archetypeId, opts)
  if not botUid or self.players[botUid] then
    return nil
  end
  local now = self.host.now()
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
    stunEnd = 0.0,
    slowEnd = 0.0,
    heldItem = "",
    isLeader = false,
    reforgeEnd = 0.0,
    killCount = 0,
    multiKillCount = 0,
    multiKillExpireAt = 0.0,
    killStreak = 0,
    isRedName = false,
    respawnCount = 0,
    deathSeq = 0,
    deathTick = nil,
    respawnRemain = 0.0,
    respawnTotal = 0.0,
    respawnUiBucket = nil,
    deathSnapshot = nil,
  }
  Economy.clear_respawn_pause(bot)

  bot.stats = Stats.compute(bot.permStats, bot.runStats, false)
  bot.health = bot.stats.maxHealth
  Stats.refill_blades(bot)
  bot.anchor = Geometry.create_anchor(now, 0.0, bot.stats.bladeSpeedRad)
  bot.invulnerableEnd = now + Config.SPAWN_INVULNERABLE_DURATION

  local sx, sy, sz
  if opts and opts.x ~= nil and opts.z ~= nil then
    sx, sz = Geometry.clamp_to_safe_zone(opts.x, opts.z)
    sy = opts.y or Config.SPAWN_DEFAULT_Y
  else
    local aliveOthers = collect_other_alive_positions(self.players, self.host, botUid)
    sx, sy, sz = self.arena:pick_spawn_position(aliveOthers, self.host.rand)
  end

  self.players[botUid] = bot
  self.botCount = (self.botCount or 0) + 1
  self.leaderboardStore:on_player_join(bot, now)

  if self.host.create_bot_unit then
    self.host.create_bot_unit(botUid, bot.name, sx, sy, sz, opts and opts.appearanceSpec)
    self.host.configure_character(botUid)
  else
    self.host.configure_character(botUid)
    self.host.teleport_player(botUid, sx, sy, sz)
  end

  bot._lastSnapX = nil
  bot._lastSnapZ = nil
  bot.state = Config.PLAYER_STATE.ALIVE
  self:_sync_player(bot, now)
  return bot
end

function Runtime:despawn_bot_entity(botUid)
  local bot = botUid and self.players[botUid]
  if not bot or not bot.isBot then
    return false
  end
  local now = self.host.now()
  clear_respawn_timer(bot)
  reset_multi_kill(bot)
  local wasRedName = bot.isRedName == true
  reset_kill_streak(bot)
  if wasRedName then
    bot.stats = Stats.compute(bot.permStats, bot.runStats, StateMatrix.is_slowed(bot, now), false)
    self:_sync_player(bot, now)
  end
  bot.deathSnapshot = nil
  bot.runStats = copy_stats(nil)
  bot.heldItem = ""
  self.players[botUid] = nil
  self.botCount = math.max(0, (self.botCount or 0) - 1)
  clear_player_combat_refs(self, botUid)
  self.host.destroy_character(botUid)

  local change = self.leaderboardStore:recompute_leader(self.players)
  self:_sync_leader_change(change, now)
  return true
end

function Runtime:on_player_leave(userId)
  local player = userId and self.players[userId]
  if not player then
    return
  end

  local now = self.host.now()
  reset_multi_kill(player)
  local wasRedName = player.isRedName == true
  reset_kill_streak(player)
  if wasRedName then
    player.stats = Stats.compute(player.permStats, player.runStats, StateMatrix.is_slowed(player, now), false)
    self:_sync_player(player, now)
  end
  if player.isDummy then
    self.gmSandbox:remove_dummy(userId)
    local change = self.leaderboardStore:recompute_leader(self.players)
    self:_sync_leader_change(change, now)
    return
  end
  if player.isBot then
    if self.botManager then
      self.botManager:remove_bot(userId, "leave")
    else
      self:despawn_bot_entity(userId)
    end
    return
  end
  self.economy:flush_player(player, self.host)
  self.leaderboardStore:flush_player(player, "leave", now)
  clear_respawn_timer(player)
  player.deathSnapshot = nil
  player.runStats = copy_stats(nil)
  player.heldItem = ""

  self.players[userId] = nil
  self.playerCount = math.max(0, self.playerCount - 1)
  clear_player_combat_refs(self, userId)
  self.host.destroy_character(userId)

  local change = self.leaderboardStore:recompute_leader(self.players)
  self:_sync_leader_change(change, now)
end

function Runtime:_apply_economy_effects(player, res, effects, now)
  if not effects then
    return res
  end

  if effects.respawn then
    local spec = effects.respawn
    local r = self:respawn_player(player, spec.mode, now, {
      restoreSnapshot = spec.restoreSnapshot,
    })
    if not r or not r.respawned then
      return { ok = false, reason = r and r.reason or "respawn_failed", goodsId = res and res.goodsId or nil }
    end
    if spec.markKeepRestored and player.deathSnapshot then
      player.deathSnapshot.keepRestored = true
      player.deathSnapshot.keepRestoredAt = now
    end
    res.respawnCount = r.respawnCount
    self.economy:confirm_transaction(spec.txId)
  end

  if effects.syncPlayer then
    self:_sync_player(player, now)
  end
  if effects.sendHud then
    self:_send_hud(player, now)
  end
  if effects.sendRespawnState then
    self:_send_respawn_state(player, now)
  end
  if effects.promptGoods and self.host.prompt_goods then
    self.host.prompt_goods(effects.promptGoods.userId, effects.promptGoods.goodsId)
  end
  if effects.fxEvents and #effects.fxEvents > 0 and self.host.broadcast_fx then
    self.host.broadcast_fx(Protocol.pack_fx_batch(effects.fxEvents))
  end

  return res
end

function Runtime:on_intent(userId, payload)
  if type(payload) ~= "table" then
    return { handled = false, used = false, reason = "invalid_payload" }
  end

  local kind = payload.kind
  if kind == Config.INTENT_KIND.PAUSE_RESPAWN_TIMER then
    local player = userId and self.players[userId]
    if not player then
      return { handled = true, ok = false, reason = "missing_player" }
    end
    local now = self.host.now()
    local res, effects = self.economy:pause_respawn_timer(player, now, payload)
    return self:_apply_economy_effects(player, res, effects, now)
  elseif kind == Config.INTENT_KIND.CANCEL_RESPAWN_PAUSE then
    local player = userId and self.players[userId]
    if not player then
      return { handled = true, ok = false, reason = "missing_player" }
    end
    local now = self.host.now()
    local res, effects = self.economy:cancel_respawn_pause(player, now)
    return self:_apply_economy_effects(player, res, effects, now)
  elseif kind ~= Config.INTENT_KIND.USE_HELD_ITEM then
    return { handled = false, used = false, reason = "unknown_intent" }
  end

  local caster = userId and self.players[userId]
  if not caster then
    return { handled = true, used = false, reason = "missing_player" }
  end

  local now = self.host.now()
  local outcome = StateMatrix.cast_held_item(caster, {
    players = self.players,
    getPosition = self.host.get_player_position,
    getForward = self.host.get_player_forward,
    raycastStatic = self.host.raycast_static,
    teleportPlayer = self.host.teleport_player,
  }, now, payload)

  if not outcome.used then
    return outcome
  end

  if outcome.itemId == Config.HELD_ITEM.TELEPORT then
    caster._lastSnapX = nil
    caster._lastSnapZ = nil
  end

  self:_sync_player(caster, now)
  self:_send_hud(caster, now)
  local fxEvents = {
    Protocol.build_fx_event(Protocol.FX_EVENT_TYPE.HELD_ITEM_USED, {
      casterId = userId,
      itemId = outcome.itemId,
      healAmount = outcome.healAmount,
      fromX = outcome.fromX,
      fromZ = outcome.fromZ,
      toX = outcome.toX,
      toY = outcome.toY,
      toZ = outcome.toZ,
      x = outcome.x,
      z = outcome.z,
      radius = outcome.radius,
      affected = outcome.affected,
    }),
  }
  local controlKind = (outcome.itemId == Config.HELD_ITEM.SNOWBALL and "slow")
    or (outcome.itemId == Config.HELD_ITEM.FLASHBANG and "stun")
    or nil
  if outcome.affected then
    for _, targetId in ipairs(outcome.affected) do
      if targetId ~= userId then
        local target = self.players[targetId]
        if target then
          self:_sync_player(target, now)
          self:_send_hud(target, now)
          if controlKind then
            local tx, ty, tz = nil, nil, nil
            if self.host.get_player_position then
              tx, ty, tz = self.host.get_player_position(targetId)
            end
            if tx == nil then
              tx, ty, tz = target.x, target.y, target.z
            end
            fxEvents[#fxEvents + 1] = Protocol.build_fx_event(Protocol.FX_EVENT_TYPE.CONTROL_APPLIED, {
              controlKind = controlKind,
              casterId = userId,
              targetId = targetId,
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
  self.host.broadcast_fx(Protocol.pack_fx_batch(fxEvents))
  return outcome
end

function Runtime:on_purchase_completed(userId, goodsId, count, txId)
  local now = self.host.now()
  local player = userId and self.players[userId] or nil
  local res, effects = self.economy:process_purchase(player, userId, goodsId, count, txId, now)
  return self:_apply_economy_effects(player, res, effects, now)
end

function Runtime:on_close()
  local ecoRes = self.economy:flush_all(self.players, self.host)
  local boardRes = self.leaderboardStore:flush_dirty_batch(self.players, "close", self.host.now(), true)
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

function Runtime:respawn_player(userIdOrPlayer, mode, now, opts)
  local player = type(userIdOrPlayer) == "table" and userIdOrPlayer
    or (userIdOrPlayer and self.players[userIdOrPlayer])
  if not player or not self.players[player.userId] then
    return { respawned = false, reason = "missing_player" }
  end
  if player.state ~= Config.PLAYER_STATE.DEAD then
    return { respawned = false, reason = "not_dead" }
  end

  local tNow = now or self.host.now()
  local resolvedMode = mode or Config.RESPAWN_MODE.AUTO

  player.state = Config.PLAYER_STATE.RESPAWNING
  if resolvedMode == Config.RESPAWN_MODE.KEEP then
    if opts and opts.restoreSnapshot and player.deathSnapshot then
      player.runStats = copy_stats(player.deathSnapshot.runStats)
      player.heldItem = player.deathSnapshot.heldItem or ""
    end
  else
    player.runStats = copy_stats(nil)
    player.heldItem = ""
  end

  player.respawnCount = (player.respawnCount or 0) + 1
  self.leaderboardStore:on_respawn(player, tNow)
  clear_respawn_timer(player)
  if player.deathSnapshot then
    player.deathSnapshot.respawnMode = resolvedMode
    if resolvedMode == Config.RESPAWN_MODE.AUTO then
      player.deathSnapshot.autoRespawnAt = tNow
    end
  end

  clear_player_combat_refs(self, player.userId)
  local sx, sy, sz = self:_spawn_into_arena(player, tNow)
  self:_send_respawn_state(player, tNow, { visible = false, lastMode = resolvedMode })
  if player.isLeader then
    self:_broadcast_leader_state(tNow, true)
  end

  local ev = Protocol.build_fx_event(Protocol.FX_EVENT_TYPE.PLAYER_RESPAWN, {
    userId = player.userId,
    mode = resolvedMode,
    x = sx,
    y = sy,
    z = sz,
    respawnCount = player.respawnCount,
  })
  if opts and opts.fxEvents then
    opts.fxEvents[#opts.fxEvents + 1] = ev
  elseif self.host.broadcast_fx then
    self.host.broadcast_fx(Protocol.pack_fx_batch({ ev }))
  end

  return {
    respawned = true,
    mode = resolvedMode,
    respawnCount = player.respawnCount,
    x = sx,
    y = sy,
    z = sz,
  }
end

function Runtime:_step_dead_timer(player, now, fxEvents)
  if player.deathTick == self.tick then
    return
  end
  local pauseState = self.economy:step_respawn_pause(player, now)
  if pauseState.paused then
    return
  end

  player.respawnRemain = math.max(0.0, (player.respawnRemain or 0.0) - Config.FIXED_DT)
  if player.respawnRemain <= TIME_EPS then
    if player.isBot and self.botManager and self.botManager:should_retire_on_respawn(player, now) then
      self.botManager:remove_bot(player.userId, "retire")
      return
    end
    self:respawn_player(player, Config.RESPAWN_MODE.AUTO, now, { fxEvents = fxEvents })
    return
  end

  local bucket = math.ceil(player.respawnRemain - TIME_EPS)
  if bucket ~= player.respawnUiBucket or pauseState.sendRespawnState then
    player.respawnUiBucket = bucket
    self:_send_respawn_state(player, now)
  end
end

function Runtime:_step_status_timers(now, fxEvents)
  local activeIds = nil
  for uid, player in pairs(self.players) do
    local needStep = false
    if player.state == Config.PLAYER_STATE.ALIVE then
      if (player.invulnerableEnd or 0.0) > 0.0
        or (player.stunEnd or 0.0) > 0.0
        or (player.slowEnd or 0.0) > 0.0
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
    local player = self.players[activeIds[i]]
    if player then
      if player.state == Config.PLAYER_STATE.ALIVE then
        if (player.multiKillExpireAt or 0.0) > 0.0 and now > player.multiKillExpireAt then
          reset_multi_kill(player)
        end
        local timerChanged = StateMatrix.step_timers(player, now)
        local reforgeChanged = step_player_reforge(player, now, fxEvents)
        if timerChanged or reforgeChanged then
          self:_sync_player(player, now)
          self:_send_hud(player, now)
        end
      elseif player.state == Config.PLAYER_STATE.DEAD then
        self:_step_dead_timer(player, now, fxEvents)
      end
    end
  end
end

function Runtime:_refill_ice_blocks()
  local target = self:get_ice_target_count()
  local alivePositions = collect_other_alive_positions(self.players, self.host, nil)
  self.arena:refill_ice(self.iceBlocks, self.iceBlockCount, target, alivePositions, self.host.rand, function(ix, iy, iz, kind, maxHp, reward)
    self.nextIceId = self.nextIceId + 1
    local id = "ice_" .. tostring(self.nextIceId)
    local block = {
      id = id,
      kind = kind,
      x = ix,
      y = iy,
      z = iz,
      hp = maxHp,
      maxHp = maxHp,
      rewardKind = reward.kind,
      rewardId = reward.id,
      rewardType = reward.type,
    }
    self.iceBlocks[id] = block
    self.iceBlockCount = self.iceBlockCount + 1
    SpatialGrid.add(self.iceGrid, block)
    self.host.upsert_ice_block(id, kind, ix, iy, iz, maxHp, maxHp, block.rewardKind, block.rewardId)
  end)
end

local function refresh_snapshot_stats(snap, now)
  if not snap then
    return
  end
  local player = snap.player
  snap.bodyRadius = player.stats.bodyRadius
  snap.rIn = snap.bodyRadius
  snap.rOut = snap.bodyRadius + player.stats.bladeLength
  snap.thetaPrev = Geometry.base_angle(player.anchor, now - Config.FIXED_DT)
  snap.dTheta = player.anchor.omegaRad * Config.FIXED_DT
end

local function collect_alive_blade_snapshots(players, host, now, snapList, snapByUid, lastCount)
  local list = snapList or {}
  local byUserId = snapByUid or {}
  if snapByUid then
    for k in pairs(byUserId) do
      byUserId[k] = nil
    end
  end
  local getPos = host.get_player_xyz or host.get_player_position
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
  for _, player in pairs(players) do
    if player.state == aliveState then
      local uid = player.userId
      local px, py, pz = getPos(uid)
      if px ~= nil then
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
            -- 超过单 tick 物理位移上限（如瞬移/拉回）时退化为静止点，避免横扫误判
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
  return list, byUserId, n
end

local function find_earliest_ice_hit(snap, ice)
  if not Geometry.height_diff_ok(snap.y, ice.y) then
    return nil
  end
  local reach = snap.rOut + Config.ICE_BLOCK_RADIUS + 1e-6
  if math.abs(snap.x - ice.x) > reach or math.abs(snap.z - ice.z) > reach then
    return nil
  end
  local player = snap.player
  return Geometry.swept_blades_circle_earliest_hit(
    snap.x, snap.z, snap.rIn, snap.rOut,
    snap.thetaPrev, snap.dTheta,
    player.blades, player.stats.bladeCount,
    ice.x, ice.z, Config.ICE_BLOCK_RADIUS
  )
end

local function ensure_player_grid(self)
  local grid = self._playerGrid
  if not grid then
    grid = SpatialGrid.new()
    self._playerGrid = grid
  end
  return grid
end

local function compare_ice_hits(a, b)
  if a.uKey ~= b.uKey then
    return a.uKey < b.uKey
  end
  return tostring(a.userId) < tostring(b.userId)
end

function Runtime:_apply_upgrade_and_sync(player, upgradeType, now, opts)
  local outcome = Stats.apply_upgrade(player, upgradeType, now, opts)
  if outcome.speedChanged and player.anchor then
    Geometry.set_omega_keep_phase(player.anchor, now, outcome.newOmegaRad)
  end
  self:_sync_player(player, now)
  self:_send_hud(player, now)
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
  if y ~= nil and y >= (SpatialTopology.L1_Y - 0.5) then
    return SpatialTopology.get_floor_y(y)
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

function Runtime:_apply_ice_hit(iceId, ice, hit, now, fxEvents)
  local cdMap = self.iceHitCooldowns[iceId]
  if not cdMap then
    cdMap = {}
    self.iceHitCooldowns[iceId] = cdMap
  end
  cdMap[hit.userId] = now
  local dmg = hit.player.stats.bladeMaxDur
  ice.hp = ice.hp - dmg
  if ice.hp <= 0 then
    self.iceBlocks[iceId] = nil
    self.iceBlockCount = math.max(0, self.iceBlockCount - 1)
    SpatialGrid.remove(self.iceGrid, ice)
    if ice.gmSpawned then
      self.gmSandbox:on_gm_ice_removed()
    end
    self.iceHitCooldowns[iceId] = nil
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
    return true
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
  return false
end

function Runtime:_step_ice_combat(now, fxEvents, snapshots, snapByUid, playerGrid)
  if self.iceBlockCount <= 0 then
    return
  end
  if not snapshots then
    snapshots, snapByUid = collect_alive_blade_snapshots(self.players, self.host, now)
  end
  if #snapshots == 0 then
    return
  end

  local grid = playerGrid
  if not grid then
    grid = SpatialGrid.rebuild_snapshots(ensure_player_grid(self), snapshots)
  end

  local iceReachMax = grid.maxROut + Config.ICE_BLOCK_RADIUS + 1e-6
  local cooldowns = self.iceHitCooldowns
  local iceCd = Config.ICE_HIT_COOLDOWN

  local candidateIds = nil
  for id, ice in pairs(self.iceBlocks) do
    if ice and ice.hp > 0 and SpatialGrid.has_any_in_radius(grid, ice.x, ice.z, iceReachMax) then
      if not candidateIds then
        candidateIds = { id }
      else
        candidateIds[#candidateIds + 1] = id
      end
    end
  end

  if not candidateIds then
    return
  end
  if #candidateIds > 1 then
    table.sort(candidateIds)
  end

  for ci = 1, #candidateIds do
    local iceId = candidateIds[ci]
    local ice = self.iceBlocks[iceId]
    if ice and ice.hp > 0 then
      local curReachMax = grid.maxROut + Config.ICE_BLOCK_RADIUS + 1e-6
      local candCount = SpatialGrid.query_box_raw(grid, ice.x, ice.z, curReachMax, iceCombatCandBuf)
      local cdMap = cooldowns[iceId]
      local hits = nil
      for bi = 1, candCount do
        local snap = iceCombatCandBuf[bi]
        local lastHit = cdMap and cdMap[snap.userId]
        if not lastHit or (now + TIME_EPS) >= (lastHit + iceCd) then
          local uHit = find_earliest_ice_hit(snap, ice)
          if uHit ~= nil then
            if not hits then
              hits = {}
            end
            hits[#hits + 1] = {
              player = snap.player,
              userId = snap.userId,
              uHit = uHit,
              uKey = math.floor(uHit * 1e9 + 0.5),
            }
          end
        end
      end

      if hits then
        if #hits > 1 then
          table.sort(hits, compare_ice_hits)
        end
        for hi = 1, #hits do
          local hit = hits[hi]
          if self:_apply_ice_hit(iceId, ice, hit, now, fxEvents) then
            if snapByUid then
              local killerSnap = snapByUid[hit.userId]
              refresh_snapshot_stats(killerSnap, now)
              if killerSnap and killerSnap.rOut > grid.maxROut then
                grid.maxROut = killerSnap.rOut
              end
            end
            break
          end
        end
      end
    end
  end
end

function Runtime:_grant_leader_bounty(killer, victim, now, fxEvents)
  killer.health = killer.stats.maxHealth
  local upgradeType = self.leaderboardStore:roll_bounty_upgrade(self.host.rand)
  local outcome = self:_apply_upgrade_and_sync(killer, upgradeType, now, { refillAllBlades = true })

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
      self:_send_hud(killer, now)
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
      self:_sync_leader_change(leaderChange, now)
      if (not leaderChange.changed) and victim.isLeader then
        self:_broadcast_leader_state(now, true)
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

  self:_sync_player(victim, now)
  self:_send_hud(victim, now)
  self:_send_respawn_state(victim, now)
  self.leaderboardStore:flush_player(victim, "death", now)
  if killer and killer ~= victim then
    self:_send_hud(killer, now)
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
    self:_sync_leader_change(leaderChange, now)
    if (not leaderChange.changed) and victim.isLeader then
      self:_broadcast_leader_state(now, true)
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
    snapshots = collect_alive_blade_snapshots(self.players, self.host, now)
  end
  if #snapshots == 0 then
    return
  end

  local grid = playerGrid
  if not grid then
    grid = SpatialGrid.rebuild_snapshots(ensure_player_grid(self), snapshots)
  end

  self.arena:step_pickups(grid, now, function(dropId, drop, pickerSnap)
    self:_remove_world_drop(dropId)
    local picker = pickerSnap.player
    local outcome = nil
    if drop.rewardKind == "held" then
      outcome = Stats.apply_held_item(picker, drop.rewardId)
      self:_sync_player(picker, now)
      self:_send_hud(picker, now)
    else
      outcome = self:_apply_upgrade_and_sync(picker, drop.rewardType, now, {
        flatOverflowHeal = Config.OVERFLOW_FLAT_HEAL,
      })
    end

    refresh_snapshot_stats(pickerSnap, now)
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
    snapshots, snapByUid = collect_alive_blade_snapshots(self.players, self.host, now)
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
      self:_sync_player(p, now)
      self:_send_hud(p, now)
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
          refresh_snapshot_stats(snapByUid[bounty.killer.userId], now)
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
    self:_sync_leader_change(leaderChange, now)
    if (not leaderChange.changed) and deathOpts.leaderDied then
      self:_broadcast_leader_state(now, true)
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
  local snapshots, snapByUid, snapCount = collect_alive_blade_snapshots(
    self.players, self.host, now,
    self._snapList, self._snapByUid, self._snapLastCount
  )
  self._snapLastCount = snapCount
  local playerGrid = nil
  local hasAiUnits = (self.botCount or 0) > 0 or (self.botManager and self.botManager:has_dummy_brains())
  if snapCount >= 2 or (snapCount > 0 and (self.iceBlockCount > 0 or self.arena:has_drops() or hasAiUnits)) then
    playerGrid = SpatialGrid.rebuild_snapshots(ensure_player_grid(self), snapshots, snapCount)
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
    local worldDrops, dropGrid = self.arena:get_drop_view()
    self.botManager:step_tick(now, self.tick, snapshots, snapByUid, playerGrid, self.iceGrid, worldDrops, leaderInfo, dropGrid)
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
  self:_step_status_timers(now, fxEvents)
  self:_expire_world_drops(now)
  self.iceRefillTicks = self.iceRefillTicks + 1
  if self.iceRefillTicks >= Config.ICE_REFILL_TICKS then
    self.iceRefillTicks = 0
    self:_refill_ice_blocks()
  end
  if self.botManager then
    self.botManager:tick_population(now)
  end
  self.boardBroadcastTicks = self.boardBroadcastTicks + 1
  if self.boardBroadcastTicks >= Config.LEADERBOARD_BROADCAST_TICKS then
    self.boardBroadcastTicks = 0
    self:_broadcast_room_leaderboards(now)
  end
  self.leaderboardStore:step_flush(self.players, now, self.host)
  if self.leaderboardStore:get_leader_user_id() then
    self:_broadcast_leader_state(now, false)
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

function Runtime:get_ice_block_count()
  return self.iceBlockCount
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
