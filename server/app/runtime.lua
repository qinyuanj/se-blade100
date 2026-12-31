local Config = require("common.kernel.api").Config
local Protocol = require("common.protocol.api").Protocol
local Rng = require("server.core.api").Rng
local CombatArena = require("server.combat_arena.api")
local ShopRank = require("server.shop_rank.api")
local LeaderboardStore = ShopRank.LeaderboardStore
local Economy = ShopRank.Economy
local BotManager = require("server.ai_bots.api").BotManager
local GmSandbox = require("server.devtools.gm.api").GmSandbox
local SyncBroadcast = require("server.app.sync_broadcast")
local BladeSkill = require("server.app.blade_skill")
local SessionLifecycle = require("server.app.session_lifecycle")
local CombatSettlement = require("server.app.combat_settlement")
local SubsystemPorts = require("server.app.subsystem_ports")
local RoomSnapshot = require("server.app.room_snapshot")
local SettlementProbe = require("server.app.settlement_probe")
local Tutorial = require("server.app.tutorial")

local Runtime = {}
Runtime.__index = Runtime

function Runtime.new(host, opts)
  assert(host, "Runtime.new 需要注入 host")
  assert(
    type(host.clock) == "table"
      and type(host.world) == "table"
      and type(host.net) == "table"
      and type(host.storage) == "table"
      and type(host.platform) == "table",
    "Runtime.new 需要按 clock/world/net/storage/platform 分组的服务端宿主"
  )
  opts = opts or {}
  local self = setmetatable({}, Runtime)
  self._clock = host.clock
  self._world = host.world
  self._net = host.net
  self._storage = host.storage
  self._platform = host.platform
  self._activeSessionTokens = {}
  self.players = {}
  self.playerCount = 0
  self.botCount = 0
  self.dummyCount = 0
  self._nextLifeId = 0
  self._nextDeathOrder = 0
  self.arena = CombatArena.new()
  self.economy = Economy.new()
  self.leaderboardStore = LeaderboardStore.new(self._storage, self._clock, self._platform)
  self._lastLeaderBroadcast = nil
  self.boardBroadcastTicks = 0
  self.tick = 0
  self.acc = 0.0
  self._snapList = {}
  self._snapByUid = {}
  self._snapLastCount = 0
  self._leaderInfo = { userId = nil, x = 0.0, y = 0.0, z = 0.0, player = nil }
  self._tickHudBuffer = {}
  self.gmSandbox = GmSandbox.new(SubsystemPorts.build_gm_ports(self))
  local botRng = Rng.new(opts.aiSeed or 20260401)
  self.botManager = BotManager.new(SubsystemPorts.build_bot_ports(self), botRng, {
    aiEnabled = (opts.aiEnabled == true),
    targetPopulation = opts.targetPopulation,
    maxBots = opts.maxBots,
    aiSkillsEnabled = opts.aiSkillsEnabled,
  })
  return self
end

function Runtime:on_player_join(userId, name, sessionToken)
  return SessionLifecycle.on_player_join(self, userId, name, sessionToken)
end

function Runtime:on_player_leave(userId, sessionToken)
  return SessionLifecycle.on_player_leave(self, userId, sessionToken)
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

local function step_tick(self, now)
  local probe = SettlementProbe.active
  if probe and not probe.clock then
    probe.clock = self._clock.now
  end
  local started = probe and probe.clock()
  self.tick = self.tick + 1
  local fxEvents = {}
  self._tickHudPending = self._tickHudBuffer
  BladeSkill.step_all(self, now)

  self.gmSandbox:step_dummy_patrol(now)
  local snapshots, snapByUid, snapCount = SyncBroadcast.collect_alive_blade_snapshots(self, now, true)
  local playerGrid = nil
  local hasAiUnits = (self.botCount or 0) > 0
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
        leaderInfo.y = leaderSnap.y or 0.0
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
  CombatSettlement.step_pending_kill_drops(self, now, fxEvents)
  CombatSettlement.spawn_deaths_kill_drops(self, deaths, now, fxEvents)
  SessionLifecycle.step_status_timers(self, now, fxEvents)
  Tutorial.step_tick(self, now)
  CombatSettlement.expire_world_drops(self, now)
  CombatSettlement.step_ice_refill(self, now)

  if self.botManager then
    self.botManager:tick_population(now)
  end
  self.leaderboardStore:step_global_refresh(now, self._storage)
  SyncBroadcast.step_room_leaderboards(self, now)
  if self.leaderboardStore:get_leader_user_id() then
    SyncBroadcast.broadcast_leader_state(self, now, false)
  end
  local hudCount = SyncBroadcast.flush_tick_hud(self, now)
  if #fxEvents > 0 then
    self._net.broadcast_fx(Protocol.pack_fx_batch(fxEvents))
  end
  if probe then
    SettlementProbe.finish_tick(probe, started, deaths and #deaths or 0, #fxEvents, hudCount)
  end
end

function Runtime:on_step(dt)
  if not dt or dt < 0 then
    dt = 0
  end
  self.leaderboardStore.frameHadSettlement = false
  self.acc = self.acc + dt

  local nowFn = self._clock.now
  local steps = 0
  local frameNow
  while self.acc >= Config.FIXED_DT and steps < Config.MAX_STEPS_PER_FRAME do
    self.acc = self.acc - Config.FIXED_DT
    steps = steps + 1
    local now = nowFn()
    frameNow = frameNow or now
    step_tick(self, now)
  end

  if steps >= Config.MAX_STEPS_PER_FRAME and self.acc >= Config.FIXED_DT then
    self.acc = 0.0
  end
  if frameNow ~= nil then
    self.leaderboardStore:step_flush(self.players, frameNow)
  end
end

function Runtime:on_gm_command(userId, payload, isStudio)
  return self.gmSandbox:on_gm_command(userId, payload, isStudio)
end

function Runtime:get_room_snapshot()
  return RoomSnapshot.build_room(self, self._clock.now())
end

function Runtime:get_player_snapshot(userId)
  local player = userId and self.players[userId] or nil
  if not player then
    return nil
  end
  return RoomSnapshot.build_player(player, self._clock.now())
end

function Runtime:spawn_bot(opts)
  if self.botManager then
    local bot, err = self.botManager:spawn_bot(opts)
    if not bot then
      return nil, err
    end
    return RoomSnapshot.build_player(bot, self._clock.now())
  end
  return nil, "no_bot_manager"
end

return Runtime
