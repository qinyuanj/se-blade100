-- 服务端权威主控骨架（30Hz 固定步长与生命周期主控）
local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
local Protocol = require("common.protocol.api").Protocol
local Stats = require("common.kernel.api").Stats
local SpatialGrid = require("server.core.api").SpatialGrid
local Combat = require("server.combat_arena.api").Combat
local Rng = require("server.core.api").Rng
local LootDrop = require("server.combat_arena.api").LootDrop
local Spawner = require("server.combat_arena.api").Spawner
local StateMatrix = require("server.core.api").StateMatrix
local AiConfig = require("server.ai_bots.api").AiConfig
local LeaderboardStore = require("server.shop_rank.api").LeaderboardStore
local Economy = require("server.shop_rank.api").Economy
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
  Combat.clear_player(self.combatState, userId)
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
      -- 瞬移成功后由 Runtime 原地刷新本帧快照坐标与 playerGrid 桶归属，避免本帧战斗幻影命中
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
    teleport_player = host.teleport_player,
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
      self:_sync_player(dummy, now)
    end,
    unregister_dummy = function(dummyUid)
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
      local reward = Spawner.roll_ice_drop(kind, host.rand)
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
      local upgradeType, rewardId = LootDrop.roll_random_upgrade(host.rand)
      self:_spawn_world_drop({
        source = "gm",
        rewardKind = "upgrade",
        rewardId = rewardId,
        rewardType = upgradeType,
        originX = sx,
        originZ = sz,
        x = sx,
        y = sy or Config.SPAWN_DEFAULT_Y,
        z = sz,
        pickupLockSec = 0.0,
        ttlSec = Config.DROP_TTL_SEC,
        gmSpawned = true,
      }, now, fxEvents)
    end,
    clear_gm_drops = function()
      local dropIds = {}
      for id, drop in pairs(self.lootWorld.drops) do
        if drop.gmSpawned or drop.fromDummy then
          dropIds[#dropIds + 1] = id
        end
      end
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
      player.shieldEnd = 0.0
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
  self.lootWorld = LootDrop.new_world()
  self.worldDrops = self.lootWorld.drops
  self.dropGrid = self.lootWorld.grid
  self.combatState = Combat.new_state()
  self.economy = Economy.new()
  self.leaderboardStore = LeaderboardStore.new(host)
  self._lastLeaderBroadcast = nil
  self.boardBroadcastTicks = 0
  self.populationStepTicks = 0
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
    respawnUiBucket = nil,
    deathSnapshot = nil,
  }
  Economy.clear_respawn_pause(player)
  self.players[userId] = player
  self.playerCount = self.playerCount + 1
  self.leaderboardStore:on_player_join(player, now)
  self:_spawn_into_arena(player, now)
end

---创建竞技场机器人实体（全 0 档 permStats 公平起步，挂载 B_IsBot 等渲染属性）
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
    respawnUiBucket = nil,
    deathSnapshot = nil,
  }
  Economy.clear_respawn_pause(bot)

  bot.stats = Stats.compute(bot.permStats, bot.runStats, false)
  bot.health = bot.stats.maxHealth
  Stats.refill_blades(bot)
  bot.anchor = Geometry.create_anchor(now, 0.0, bot.stats.bladeSpeedRad)
  bot.shieldEnd = now + Config.SPAWN_SHIELD_DURATION

  local sx, sy, sz
  if opts and opts.x ~= nil and opts.z ~= nil then
    sx, sz = Geometry.clamp_to_safe_zone(opts.x, opts.z)
    sy = opts.y or Config.SPAWN_DEFAULT_Y
  else
    local aliveOthers = collect_other_alive_positions(self.players, self.host, botUid)
    sx, sy, sz = Spawner.pick_spawn_position(aliveOthers, self.host.rand)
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

  bot.state = Config.PLAYER_STATE.ALIVE
  self:_sync_player(bot, now)
  return bot
end

---销毁竞技场机器人实体并同步清理战斗引用与榜首裁决
function Runtime:despawn_bot_entity(botUid)
  local bot = botUid and self.players[botUid]
  if not bot or not bot.isBot then
    return false
  end
  local now = self.host.now()
  clear_respawn_timer(bot)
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

---统一消费 Economy 返回的纯效果指令（同步、HUD、复活态、付费复活、商品弹窗与 FX 广播）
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
      if (player.shieldEnd or 0.0) > 0.0
        or (player.stunEnd or 0.0) > 0.0
        or (player.slowEnd or 0.0) > 0.0
        or (player.reforgeEnd or 0.0) > 0.0 then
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
      local reward = Spawner.roll_ice_drop(kind, self.host.rand)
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
        rewardKind = reward.kind,
        rewardId = reward.id,
        rewardType = reward.type,
      }
      self.iceBlocks[id] = block
      self.iceBlockCount = self.iceBlockCount + 1
      SpatialGrid.add(self.iceGrid, block)
      self.host.upsert_ice_block(id, kind, ix, iy, iz, maxHp, maxHp, block.rewardKind, block.rewardId)
    end
  end
end

local function refresh_snapshot_stats(snap, now)
  if not snap then
    return
  end
  local player = snap.player
  snap.rIn = player.stats.bodyRadius
  snap.rOut = player.stats.bodyRadius + player.stats.bladeLength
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
        snap.userId = uid
        snap.x = px
        snap.y = py or defaultY
        snap.z = pz
        snap.thetaPrev = baseAngle(anchor, tPrev)
        snap.dTheta = anchor.omegaRad * fixedDt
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
  elseif self.host.upsert_soul_orb then
    self.host.upsert_soul_orb(drop.id, drop.x, drop.y, drop.z, drop)
  end
end

function Runtime:_host_remove_drop(id)
  if self.host.remove_world_drop then
    self.host.remove_world_drop(id)
  elseif self.host.remove_soul_orb then
    self.host.remove_soul_orb(id)
  end
end

function Runtime:_spawn_world_drop(spec, now, fxEvents)
  local drop, evicted = LootDrop.spawn(self.lootWorld, spec, now)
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
  local removed = LootDrop.remove(self.lootWorld, id)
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

    local rewardKind = ice.rewardKind
    local rewardId = ice.rewardId
    local rewardType = ice.rewardType
    if not rewardKind or not rewardId then
      local fallback = Spawner.roll_ice_drop(ice.kind, self.host.rand)
      rewardKind = fallback.kind
      rewardId = fallback.id
      rewardType = fallback.type
    end
    local dx, dz = LootDrop.compute_ice_scatter(ice.x, ice.z, self.host.rand)
    local drop = self:_spawn_world_drop({
      source = "ice",
      rewardKind = rewardKind,
      rewardId = rewardId,
      rewardType = rewardType,
      originX = ice.x,
      originZ = ice.z,
      x = dx,
      y = ice.y,
      z = dz,
      pickupLockSec = Config.ICE_PICKUP_LOCK_SEC,
      ttlSec = Config.DROP_TTL_SEC,
      iceId = iceId,
    }, now, fxEvents)

    fxEvents[#fxEvents + 1] = Protocol.build_fx_event(Protocol.FX_EVENT_TYPE.ICE_BREAK, {
      iceId = iceId,
      iceKind = ice.kind,
      killerId = hit.userId,
      x = ice.x,
      y = ice.y,
      z = ice.z,
      dropId = drop.id,
      rewardKind = rewardKind,
      rewardId = rewardId,
      dropType = rewardType,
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

  -- 先用空间网格快速筛出存在至少一个有效近邻候选的冰块，仅对这些少数冰块按 iceId 排序结算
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

---玩家生命归零进入死亡状态：记录击杀、清理增益控制、隐藏刀阵、保存死亡快照并启动复活倒计时（R-030, R-050）；假人死亡立即清理且不进复活循环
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

  if victim.isDummy then
    StateMatrix.enter_dead_state(victim)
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

    fxEvents[#fxEvents + 1] = Protocol.build_fx_event(Protocol.FX_EVENT_TYPE.PLAYER_KILL, {
      killerId = killer and killer.userId or nil,
      victimId = victim.userId,
      isDoubleKill = isDoubleKill == true,
      x = pos.x,
      y = pos.y,
      z = pos.z,
    })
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
  Economy.init_respawn_pause(victim)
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

  fxEvents[#fxEvents + 1] = Protocol.build_fx_event(Protocol.FX_EVENT_TYPE.PLAYER_KILL, {
    killerId = killer and killer.userId or nil,
    victimId = victim.userId,
    isDoubleKill = isDoubleKill == true,
    x = pos.x,
    y = pos.y,
    z = pos.z,
  })
end

function Runtime:_spawn_kill_drops(victim, x, y, z, now, fxEvents, opts)
  if not victim or not victim.runStats then
    return 0
  end
  local rolled = LootDrop.roll_kill_drops(victim.runStats, self.host.rand, Config.KILL_DROP_MAX_COUNT)
  local n = #rolled
  if n == 0 then
    return 0
  end
  local spots = LootDrop.compute_kill_scatter(x, z, n, self.host.rand)
  local fromDummy = opts and opts.fromDummy == true or false
  local oy = y or Config.SPAWN_DEFAULT_Y
  for i = 1, n do
    local item = rolled[i]
    local spot = spots[i]
    self:_spawn_world_drop({
      source = "kill",
      rewardKind = item.kind,
      rewardId = item.id,
      rewardType = item.type,
      originX = x,
      originZ = z,
      x = spot.x,
      y = oy,
      z = spot.z,
      pickupLockSec = Config.KILL_PICKUP_LOCK_SEC,
      ttlSec = Config.DROP_TTL_SEC,
      fromDummy = fromDummy,
      victimId = victim.userId,
    }, now, fxEvents)
  end
  return n
end

function Runtime:_step_world_drop_pickups(now, fxEvents, snapshots, playerGrid)
  if (self.lootWorld.count or 0) <= 0 then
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

  local candidateIds = nil
  for id, drop in pairs(self.lootWorld.drops) do
    if LootDrop.is_pickable(drop, now) then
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

  for i = 1, #candidateIds do
    local dropId = candidateIds[i]
    local drop = self.lootWorld.drops[dropId]
    if drop then
      local pickerSnap = LootDrop.find_body_picker(grid, drop, now)
      if pickerSnap then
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
      end
    end
  end
end

function Runtime:_expire_world_drops(now)
  if (self.lootWorld.count or 0) <= 0 then
    return
  end
  LootDrop.step_expire(self.lootWorld, now, function(removed)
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
  local neighborPairs = Combat.collect_neighbor_pairs_flat(snapshots, playerGrid, now)
  local pairCount = neighborPairs.flat and neighborPairs.count or #neighborPairs
  if pairCount == 0 then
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
        if snapByUid then
          refresh_snapshot_stats(snapByUid[bounty.killer.userId], now)
        end
      end
    end
    -- 原地过滤掉本帧死亡玩家，保证后续复用 snapshots 的阶段与重新采集完全等价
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
  if snapCount >= 2 or (snapCount > 0 and (self.iceBlockCount > 0 or (self.lootWorld.count or 0) > 0 or hasAiUnits)) then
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
    self.botManager:step_tick(now, self.tick, snapshots, snapByUid, playerGrid, self.iceGrid, self.worldDrops, leaderInfo, self.dropGrid)
  end
  self:_step_ice_combat(now, fxEvents, snapshots, snapByUid, playerGrid)
  local deaths = self:_step_pvp_combat(now, fxEvents, snapshots, snapByUid, playerGrid)
  if (self.lootWorld.count or 0) > 0 then
    if playerGrid and deaths and #deaths > 0 then
      -- 有人死亡导致 snapshots 变化，更新 maxROut 即可；bucket 中死亡玩家由 state == ALIVE 过滤跳过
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
      self:_spawn_kill_drops(vs.player, vs.x, vs.y, vs.z, now, fxEvents, isDummyVictim and { fromDummy = true } or nil)
    end
  end
  self:_step_status_timers(now, fxEvents)
  self:_expire_world_drops(now)
  self.iceRefillTicks = self.iceRefillTicks + 1
  if self.iceRefillTicks >= Config.ICE_REFILL_TICKS then
    self.iceRefillTicks = 0
    self:_refill_ice_blocks()
  end
  self.populationStepTicks = self.populationStepTicks + 1
  if self.populationStepTicks >= AiConfig.POPULATION_STEP_TICKS then
    self.populationStepTicks = 0
    if self.botManager then
      self.botManager:step_population(now)
    end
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

  -- 超过单帧追帧上限时截断残余时间，防止卡顿雪崩
  if steps >= Config.MAX_STEPS_PER_FRAME and self.acc >= Config.FIXED_DT then
    self.acc = 0.0
  end
end

---Studio-only 权威 GM 面板指令唯一入口（委托给 GmSandbox 深模块，非 Studio 首行硬拒）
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
  return Spawner.target_ice_count(self.playerCount + (self.botCount or 0))
end

function Runtime:get_ice_block_count()
  return self.iceBlockCount
end

function Runtime:get_world_drops()
  return self.lootWorld.drops
end

function Runtime:get_world_drop_count()
  return self.lootWorld.count or 0
end

function Runtime:get_drop_grid()
  return self.lootWorld.grid
end

function Runtime:get_soul_orb_count()
  return self.lootWorld.count or 0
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
