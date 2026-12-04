-- 服务端权威主控骨架（30Hz 固定步长与生命周期主控）
local Config = require("common.blade100.config")
local Combat = require("common.blade100.combat")
local Geometry = require("common.blade100.geometry")
local Protocol = require("common.blade100.protocol")
local Stats = require("common.blade100.stats")
local Spawner = require("server.blade100.spawner")
local LeaderboardStore = require("server.blade100.leaderboard_store")
local StateMatrix = require("common.blade100.state_matrix")
local Economy = require("server.blade100.economy")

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
  Combat.clear_player(self.combatState, userId)
end

local function clear_respawn_timer(player)
  player.respawnRemain = 0.0
  player.respawnTotal = 0.0
  player.respawnPaused = false
  player.respawnPauseEnd = 0.0
  player.respawnPauseStart = 0.0
  player.respawnPauseBudget = 0.0
  player.respawnPauseExhausted = false
  player.respawnUiBucket = nil
  player.deathTick = nil
end

local TIME_EPS = 1e-9

local function build_fresnel_prop(player, now)
  if player.state ~= Config.PLAYER_STATE.ALIVE then
    return Protocol.fresnel_spec("none")
  end
  local mode = Protocol.resolve_fresnel_mode(
    player.isLeader == true,
    StateMatrix.is_shielded(player, now),
    StateMatrix.is_stunned(player, now),
    StateMatrix.is_slowed(player, now)
  )
  return Protocol.fresnel_spec(mode)
end

function Runtime.new(host)
  assert(host, "Runtime.new 需要注入 host")
  local self = setmetatable({}, Runtime)
  self.host = host
  self.players = {}
  self.playerCount = 0
  self.iceBlocks = {}
  self.iceBlockCount = 0
  self.nextIceId = 0
  self.iceRefillTicks = 0
  self.iceHitCooldowns = {}
  self.soulOrbs = {}
  self.soulOrbCount = 0
  self.nextSoulOrbId = 0
  self.combatState = Combat.new_state()
  self.economy = Economy.new()
  self.leaderboardStore = LeaderboardStore.new(host)
  self._lastLeaderBroadcast = nil
  self.boardBroadcastTicks = 0
  self.tick = 0
  self.acc = 0.0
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
  local canMove = StateMatrix.can_move(player, now)
  local walkSpeed = canMove and player.stats.walkSpeed or 0.0
  local controllerProps = {
    maxHealth = player.stats.maxHealth,
    health = player.health,
    walkSpeed = walkSpeed,
    jumpingEnabled = canMove,
    visible = player.state == Config.PLAYER_STATE.ALIVE,
    fresnel = build_fresnel_prop(player, now),
  }
  self.host.sync_player(player.userId, attrs, controllerProps)
end

function Runtime:_send_hud(player, now)
  if self.host.send_ui then
    self.host.send_ui(player.userId, Protocol.build_hud_payload(player, now))
  end
end

function Runtime:_send_respawn_state(player, now, extra)
  if self.host.send_ui then
    self.host.send_ui(player.userId, Protocol.build_respawn_payload(player, now, extra))
  end
end

function Runtime:_spawn_into_arena(player, now)
  player.state = Config.PLAYER_STATE.SPAWNING
  player.stunEnd = 0.0
  player.slowEnd = 0.0
  player.reforgeEnd = 0.0
  player.stats = Stats.compute(player.permStats, player.runStats, false)
  player.health = player.stats.maxHealth
  Stats.refill_blades(player)
  player.anchor = Geometry.create_anchor(now, 0.0, player.stats.bladeSpeedRad)
  player.shieldEnd = now + Config.SPAWN_SHIELD_DURATION

  local aliveOthers = collect_other_alive_positions(self.players, self.host, player.userId)
  local sx, sy, sz = Spawner.pick_spawn_position(aliveOthers, self.host.rand)
  self.host.configure_character(player.userId)
  self.host.teleport_player(player.userId, sx, sy, sz)

  player.state = Config.PLAYER_STATE.ALIVE
  self:_sync_player(player, now)
  self:_send_hud(player, now)
  return sx, sy, sz
end

function Runtime:on_player_join(userId, name)
  if not userId or self.players[userId] then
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
    shieldEnd = 0.0,
    stunEnd = 0.0,
    slowEnd = 0.0,
    heldItem = "",
    isLeader = false,
    reforgeEnd = 0.0,
    killCount = 0,
    respawnCount = 0,
    deathSeq = 0,
    deathTick = nil,
    respawnRemain = 0.0,
    respawnTotal = 0.0,
    respawnPaused = false,
    respawnPauseEnd = 0.0,
    respawnUiBucket = nil,
    deathSnapshot = nil,
  }
  self.players[userId] = player
  self.playerCount = self.playerCount + 1
  self.leaderboardStore:on_player_join(player, now)
  self:_spawn_into_arena(player, now)
end

function Runtime:on_player_leave(userId)
  local player = userId and self.players[userId]
  if not player then
    return
  end

  local now = self.host.now()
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
    return self.economy:pause_respawn_timer(self, player, self.host.now(), payload)
  elseif kind == Config.INTENT_KIND.CANCEL_RESPAWN_PAUSE then
    local player = userId and self.players[userId]
    if not player then
      return { handled = true, ok = false, reason = "missing_player" }
    end
    return self.economy:cancel_respawn_pause(self, player, self.host.now())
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

  self:_sync_player(caster, now)
  self:_send_hud(caster, now)
  local fxEvents = {
    {
      type = "held_item_used",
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
    },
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
            fxEvents[#fxEvents + 1] = {
              type = "control_applied",
              controlKind = controlKind,
              casterId = userId,
              targetId = targetId,
              duration = outcome.duration,
            }
          end
        end
      end
    end
  end
  self.host.broadcast_fx(fxEvents)
  return outcome
end

function Runtime:on_purchase_completed(userId, goodsId, count, txId)
  return self.economy:process_purchase(self, userId, goodsId, count, txId, self.host.now())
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
  if Combat.count_alive_blades(player) > 0 then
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
      fxEvents[#fxEvents + 1] = {
        type = "blade_reforge",
        userId = player.userId,
        slot = 0,
        bladeMaxDur = player.stats.bladeMaxDur,
      }
    end
    return true
  end
  return false
end

---统一复活玩家主路径（供自动复活、乐园币复活与金豆保级复活共用；R-041, R-051, R-052）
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

  local ev = {
    type = "player_respawn",
    userId = player.userId,
    mode = resolvedMode,
    x = sx,
    y = sy,
    z = sz,
    respawnCount = player.respawnCount,
  }
  if opts and opts.fxEvents then
    opts.fxEvents[#opts.fxEvents + 1] = ev
  elseif self.host.broadcast_fx then
    self.host.broadcast_fx({ ev })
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
  local pauseExpired = false
  if player.respawnPaused and (player.respawnPauseEnd or 0.0) > 0.0 and (now + TIME_EPS) >= player.respawnPauseEnd then
    player.respawnPaused = false
    player.respawnPauseEnd = 0.0
    player.respawnPauseStart = 0.0
    player.respawnPauseBudget = 0.0
    player.respawnPauseExhausted = true
    pauseExpired = true
  end
  if player.respawnPaused then
    return
  end

  player.respawnRemain = math.max(0.0, (player.respawnRemain or 0.0) - Config.FIXED_DT)
  if player.respawnRemain <= TIME_EPS then
    self:respawn_player(player, Config.RESPAWN_MODE.AUTO, now, { fxEvents = fxEvents })
    return
  end

  local bucket = math.ceil(player.respawnRemain - TIME_EPS)
  if bucket ~= player.respawnUiBucket or pauseExpired then
    player.respawnUiBucket = bucket
    self:_send_respawn_state(player, now)
  end
end

function Runtime:_step_status_timers(now, fxEvents)
  local userIds = {}
  for uid, _ in pairs(self.players) do
    userIds[#userIds + 1] = uid
  end
  table.sort(userIds)

  for _, uid in ipairs(userIds) do
    local player = self.players[uid]
    if player then
      if player.state == Config.PLAYER_STATE.ALIVE then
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
  local quota = Spawner.refill_quota(self.iceBlockCount, target)
  if quota <= 0 then
    return
  end

  local alivePositions = collect_other_alive_positions(self.players, self.host, nil)
  for _ = 1, quota do
    local ix, iy, iz = Spawner.pick_ice_position(self.iceBlocks, alivePositions, self.host.rand)
    if ix ~= nil then
      local kind = Spawner.roll_ice_kind(self.host.rand)
      local maxHp = (kind == Config.ICE_KIND.RARE) and Config.ICE_RARE_HP or Config.ICE_NORMAL_HP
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
      }
      self.iceBlocks[id] = block
      self.iceBlockCount = self.iceBlockCount + 1
      self.host.upsert_ice_block(id, kind, ix, iy, iz, maxHp, maxHp)
    end
  end
end

local function collect_alive_blade_snapshots(players, host, now)
  local list = {}
  local tPrev = now - Config.FIXED_DT
  for _, player in pairs(players) do
    if player.state == Config.PLAYER_STATE.ALIVE then
      local px, py, pz = host.get_player_position(player.userId)
      if px ~= nil then
        list[#list + 1] = {
          player = player,
          userId = player.userId,
          x = px,
          y = py or Config.SPAWN_DEFAULT_Y,
          z = pz,
          thetaPrev = Geometry.base_angle(player.anchor, tPrev),
          dTheta = player.anchor.omegaRad * Config.FIXED_DT,
          rIn = player.stats.bodyRadius,
          rOut = player.stats.bodyRadius + player.stats.bladeLength,
        }
      end
    end
  end
  return list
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
  local count = player.stats.bladeCount
  local bestU = nil
  for slot = 0, count - 1 do
    local dur = player.blades[slot + 1]
    if dur and dur > 0 then
      local theta0 = Geometry.slot_angle(snap.thetaPrev, slot, count)
      local hit, uHit = Geometry.swept_blade_circle_hit(
        snap.x, snap.z, snap.rIn, snap.rOut, theta0, snap.dTheta,
        ice.x, ice.z, Config.ICE_BLOCK_RADIUS
      )
      if hit and (bestU == nil or uHit < bestU) then
        bestU = uHit
      end
    end
  end
  return bestU
end

local function compare_ice_hits(a, b)
  if a.uKey ~= b.uKey then
    return a.uKey < b.uKey
  end
  return tostring(a.userId) < tostring(b.userId)
end

function Runtime:_collect_sorted_ice_hits(snapshots, ice, now)
  local cdMap = self.iceHitCooldowns[ice.id]
  local hits = {}
  for _, snap in ipairs(snapshots) do
    local lastHit = cdMap and cdMap[snap.userId]
    if not lastHit or (now + TIME_EPS) >= (lastHit + Config.ICE_HIT_COOLDOWN) then
      local uHit = find_earliest_ice_hit(snap, ice)
      if uHit ~= nil then
        hits[#hits + 1] = {
          player = snap.player,
          userId = snap.userId,
          uHit = uHit,
          uKey = math.floor(uHit * 1e9 + 0.5),
        }
      end
    end
  end
  if #hits > 1 then
    table.sort(hits, compare_ice_hits)
  end
  return hits
end

function Runtime:_apply_upgrade_and_sync(player, upgradeType, now)
  local outcome = Stats.apply_upgrade(player, upgradeType, now)
  if outcome.speedChanged and player.anchor then
    Geometry.set_omega_keep_phase(player.anchor, now, outcome.newOmegaRad)
  end
  self:_sync_player(player, now)
  self:_send_hud(player, now)
  return outcome
end

function Runtime:_grant_ice_reward(player, ice, now)
  local drop = Spawner.roll_ice_drop(ice.kind, self.host.rand)
  local outcome = nil
  if drop.kind == "upgrade" then
    outcome = self:_apply_upgrade_and_sync(player, drop.type, now)
  elseif drop.kind == "held" then
    outcome = Stats.apply_held_item(player, drop.id)
    self:_sync_player(player, now)
    self:_send_hud(player, now)
  else
    self:_sync_player(player, now)
    self:_send_hud(player, now)
  end
  return drop, outcome or {}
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
    self.iceHitCooldowns[iceId] = nil
    self.host.remove_ice_block(iceId)
    local drop, outcome = self:_grant_ice_reward(hit.player, ice, now)
    fxEvents[#fxEvents + 1] = {
      type = "ice_break",
      iceId = iceId,
      iceKind = ice.kind,
      killerId = hit.userId,
      x = ice.x,
      y = ice.y,
      z = ice.z,
      dropKind = drop.kind,
      dropId = drop.id,
      dropType = drop.type,
      overflow = outcome.overflow == true,
      healAmount = outcome.healAmount or 0,
      replacedHeldItem = outcome.replaced,
    }
    return true
  end

  self.host.upsert_ice_block(iceId, ice.kind, ice.x, ice.y, ice.z, ice.hp, ice.maxHp)
  fxEvents[#fxEvents + 1] = {
    type = "ice_hit",
    iceId = iceId,
    iceKind = ice.kind,
    attackerId = hit.userId,
    damage = dmg,
    hp = ice.hp,
    maxHp = ice.maxHp,
    x = ice.x,
    y = ice.y,
    z = ice.z,
  }
  return false
end

function Runtime:_step_ice_combat(now, fxEvents)
  if self.iceBlockCount <= 0 then
    return
  end
  local snapshots = collect_alive_blade_snapshots(self.players, self.host, now)
  if #snapshots == 0 then
    return
  end

  local iceIds = {}
  for id, _ in pairs(self.iceBlocks) do
    iceIds[#iceIds + 1] = id
  end
  table.sort(iceIds)

  for _, iceId in ipairs(iceIds) do
    local ice = self.iceBlocks[iceId]
    if ice and ice.hp > 0 then
      local hits = self:_collect_sorted_ice_hits(snapshots, ice, now)
      for _, hit in ipairs(hits) do
        if self:_apply_ice_hit(iceId, ice, hit, now, fxEvents) then
          break
        end
      end
    end
  end
end

local UPGRADE_ID_BY_TYPE = {
  [1] = "blade_level",
  [2] = "blade_count",
  [3] = "blade_speed",
  [4] = "blade_length",
  [5] = "walk_speed",
  [6] = "max_health",
}

function Runtime:_grant_leader_bounty(killer, victim, now, fxEvents)
  killer.health = killer.stats.maxHealth
  local upgradeType = self.leaderboardStore:roll_bounty_upgrade(self.host.rand)
  local outcome = self:_apply_upgrade_and_sync(killer, upgradeType, now)

  if fxEvents then
    fxEvents[#fxEvents + 1] = {
      type = "leader_bounty",
      killerId = killer.userId,
      victimId = victim and victim.userId or nil,
      dropType = upgradeType,
      dropId = UPGRADE_ID_BY_TYPE[upgradeType] or "blade_level",
      overflow = outcome.overflow == true,
      healAmount = outcome.healAmount or 0,
    }
  end
end

---玩家生命归零进入死亡状态：记录击杀、清理增益控制、隐藏刀阵、保存死亡快照并启动复活倒计时（R-030, R-050）
function Runtime:_enter_dead_state(victim, killer, victimPos, now, isDoubleKill, fxEvents, opts)
  if killer then
    killer.killCount = (killer.killCount or 0) + 1
  end
  local killInfo = self.leaderboardStore:on_kill(killer, victim, now)

  local pos = victimPos
  if not pos then
    local vx, vy, vz = self.host.get_player_position(victim.userId)
    pos = { x = vx or 0.0, y = vy or Config.SPAWN_DEFAULT_Y, z = vz or 0.0 }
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
    isDoubleKill = isDoubleKill == true,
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
  victim.respawnPaused = false
  victim.respawnPauseEnd = 0.0
  victim.respawnPauseStart = 0.0
  victim.respawnPauseBudget = Config.RESPAWN_PAUSE_MAX_SECONDS
  victim.respawnPauseExhausted = false
  victim.respawnUiBucket = math.ceil(waitSec - TIME_EPS)

  StateMatrix.enter_dead_state(victim)
  victim.lastKillerId = killer and killer.userId or nil
  victim.lastDeathTime = now
  victim.blades = {}
  Combat.clear_player(self.combatState, victim.userId)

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

  fxEvents[#fxEvents + 1] = {
    type = "player_kill",
    killerId = killer and killer.userId or nil,
    victimId = victim.userId,
    isDoubleKill = isDoubleKill == true,
    x = pos.x,
    y = pos.y,
    z = pos.z,
  }
end

function Runtime:_spawn_soul_orb(victimId, x, y, z, now, fxEvents)
  local ox, oz = Geometry.clamp_to_safe_zone(x, z)
  local oy = y or Config.SPAWN_DEFAULT_Y
  self.nextSoulOrbId = self.nextSoulOrbId + 1
  local id = "soul_" .. tostring(self.nextSoulOrbId)
  local orb = {
    id = id,
    x = ox,
    y = oy,
    z = oz,
    expireAt = now + Config.SOUL_ORB_DURATION,
  }
  self.soulOrbs[id] = orb
  self.soulOrbCount = self.soulOrbCount + 1
  self.host.upsert_soul_orb(id, ox, oy, oz)

  fxEvents[#fxEvents + 1] = {
    type = "soul_orb_spawn",
    orbId = id,
    victimId = victimId,
    x = ox,
    y = oy,
    z = oz,
    expireAt = orb.expireAt,
  }
end

function Runtime:_step_soul_orb_pickups(now, fxEvents)
  if self.soulOrbCount <= 0 then
    return
  end
  local snapshots = collect_alive_blade_snapshots(self.players, self.host, now)
  if #snapshots == 0 then
    return
  end

  local orbIds = {}
  for id, _ in pairs(self.soulOrbs) do
    orbIds[#orbIds + 1] = id
  end
  table.sort(orbIds)

  for _, orbId in ipairs(orbIds) do
    local orb = self.soulOrbs[orbId]
    if orb then
      local pickerSnap = Combat.find_soul_orb_picker(snapshots, orb)
      if pickerSnap then
        self.soulOrbs[orbId] = nil
        self.soulOrbCount = math.max(0, self.soulOrbCount - 1)
        self.host.remove_soul_orb(orbId)

        local picker = pickerSnap.player
        local upgradeType = Combat.roll_soul_orb_upgrade(self.host.rand)
        local outcome = self:_apply_upgrade_and_sync(picker, upgradeType, now)

        -- 刷新快照信息，确保同一帧拾取多个球时刀长/刀数/掩码即时生效
        pickerSnap.rOut = picker.stats.bodyRadius + picker.stats.bladeLength
        pickerSnap.thetaPrev = Geometry.base_angle(picker.anchor, now - Config.FIXED_DT)
        pickerSnap.dTheta = picker.anchor.omegaRad * Config.FIXED_DT

        fxEvents[#fxEvents + 1] = {
          type = "soul_orb_pickup",
          orbId = orbId,
          userId = picker.userId,
          dropType = upgradeType,
          dropId = UPGRADE_ID_BY_TYPE[upgradeType] or "blade_level",
          overflow = outcome.overflow == true,
          healAmount = outcome.healAmount or 0,
          x = orb.x,
          y = orb.y,
          z = orb.z,
        }
      end
    end
  end
end

function Runtime:_expire_soul_orbs(now)
  if self.soulOrbCount <= 0 then
    return
  end
  for id, orb in pairs(self.soulOrbs) do
    if (now + TIME_EPS) >= orb.expireAt then
      self.soulOrbs[id] = nil
      self.soulOrbCount = math.max(0, self.soulOrbCount - 1)
      self.host.remove_soul_orb(id)
    end
  end
end

function Runtime:_step_pvp_combat(now, fxEvents)
  local snapshots = collect_alive_blade_snapshots(self.players, self.host, now)
  if #snapshots < 2 then
    return nil
  end
  local neighborPairs = Combat.collect_neighbor_pairs(snapshots)
  if #neighborPairs == 0 then
    return nil
  end

  local clashChanged = Combat.step_blade_clash(self.combatState, snapshots, self.tick, now, fxEvents, neighborPairs)
  local damaged, deaths = Combat.step_body_combat(self.combatState, snapshots, now, fxEvents, neighborPairs)

  local deadIds = {}
  for _, d in ipairs(deaths) do
    deadIds[d.victimSnap.userId] = true
  end

  local toSync = {}
  for uid, _ in pairs(clashChanged) do
    if not deadIds[uid] then
      local p = self.players[uid]
      if p and p.state == Config.PLAYER_STATE.ALIVE and Combat.count_alive_blades(p) == 0 and (p.reforgeEnd or 0.0) <= 0.0 then
        p.reforgeEnd = now + Config.REFORGE_DURATION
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
    leaderDied = false,
  }
  for _, d in ipairs(deaths) do
    local victim = d.victimSnap.player
    local killer = d.killerSnap and d.killerSnap.player or nil
    self:_enter_dead_state(victim, killer, d.victimSnap, now, d.isDoubleKill, fxEvents, deathOpts)
  end

  if #deaths > 0 then
    for _, bounty in ipairs(deathOpts.pendingBounties) do
      if bounty.killer.state == Config.PLAYER_STATE.ALIVE then
        self:_grant_leader_bounty(bounty.killer, bounty.victim, now, fxEvents)
      end
    end
    local leaderChange = self.leaderboardStore:recompute_leader(self.players)
    self:_sync_leader_change(leaderChange, now)
    if (not leaderChange.changed) and deathOpts.leaderDied then
      self:_broadcast_leader_state(now, true)
    end
  end

  return deaths
end

function Runtime:_step_tick(now)
  self.tick = self.tick + 1
  local fxEvents = {}
  self:_step_ice_combat(now, fxEvents)
  local deaths = self:_step_pvp_combat(now, fxEvents)
  self:_step_soul_orb_pickups(now, fxEvents)
  if deaths then
    for _, d in ipairs(deaths) do
      local vs = d.victimSnap
      self:_spawn_soul_orb(vs.userId, vs.x, vs.y, vs.z, now, fxEvents)
    end
  end
  self:_step_status_timers(now, fxEvents)
  self:_expire_soul_orbs(now)
  self.iceRefillTicks = self.iceRefillTicks + 1
  if self.iceRefillTicks >= Config.ICE_REFILL_TICKS then
    self.iceRefillTicks = 0
    self:_refill_ice_blocks()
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
    self.host.broadcast_fx(fxEvents)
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

  -- 超过单帧追帧上限时截断残余时间，防止卡顿雪崩
  if steps >= Config.MAX_STEPS_PER_FRAME and self.acc >= Config.FIXED_DT then
    self.acc = 0.0
  end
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

function Runtime:get_server_time()
  return self.host.now()
end

function Runtime:get_ice_target_count()
  return Spawner.target_ice_count(self.playerCount)
end

function Runtime:get_ice_block_count()
  return self.iceBlockCount
end

function Runtime:get_soul_orb_count()
  return self.soulOrbCount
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
