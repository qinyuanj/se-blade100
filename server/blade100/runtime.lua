-- 服务端权威主控骨架（30Hz 固定步长与生命周期主控）
local Config = require("common.blade100.config")
local Geometry = require("common.blade100.geometry")
local Protocol = require("common.blade100.protocol")
local Stats = require("common.blade100.stats")
local Spawner = require("server.blade100.spawner")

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

local function make_full_blades(bladeCount, bladeMaxDur)
  local blades = {}
  for i = 1, bladeCount do
    blades[i] = bladeMaxDur
  end
  return blades
end

local TIME_EPS = 1e-9

local function build_fresnel_prop(player, now)
  if player.shieldEnd and (player.shieldEnd - TIME_EPS) > now then
    return Protocol.fresnel_spec("shield")
  end
  if player.isLeader then
    return Protocol.fresnel_spec("leader")
  end
  return Protocol.fresnel_spec("none")
end

function Runtime.new(host)
  assert(host, "Runtime.new 需要注入 host")
  local self = setmetatable({}, Runtime)
  self.host = host
  self.players = {}
  self.playerCount = 0
  self.tick = 0
  self.acc = 0.0
  return self
end

function Runtime:_sync_player(player, now)
  local attrs = Protocol.pack_player_attrs(player)
  local isStunned = player.stunEnd and player.stunEnd > now
  local walkSpeed = isStunned and 0.0 or player.stats.walkSpeed
  local controllerProps = {
    maxHealth = player.stats.maxHealth,
    health = player.health,
    walkSpeed = walkSpeed,
    jumpingEnabled = not isStunned,
    visible = player.state == Config.PLAYER_STATE.ALIVE,
    fresnel = build_fresnel_prop(player, now),
  }
  self.host.sync_player(player.userId, attrs, controllerProps)
end

function Runtime:on_player_join(userId, name)
  if not userId or self.players[userId] then
    return
  end

  local now = self.host.now()
  local computed = Stats.compute(nil, nil, false)
  local aliveOthers = collect_other_alive_positions(self.players, self.host, userId)
  local sx, sy, sz = Spawner.pick_spawn_position(aliveOthers, self.host.rand)

  self.host.configure_character(userId)
  self.host.teleport_player(userId, sx, sy, sz)

  local player = {
    userId = userId,
    name = name or userId,
    state = Config.PLAYER_STATE.ALIVE,
    permStats = { lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 },
    runStats = { lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 },
    stats = computed,
    health = computed.maxHealth,
    blades = make_full_blades(computed.bladeCount, computed.bladeMaxDur),
    anchor = Geometry.create_anchor(now, 0.0, computed.bladeSpeedRad),
    shieldEnd = now + Config.SPAWN_SHIELD_DURATION,
    stunEnd = 0.0,
    slowEnd = 0.0,
    heldItem = "",
    isLeader = false,
    reforgeEnd = 0.0,
    killCount = 0,
    respawnCount = 0,
  }
  self.players[userId] = player
  self.playerCount = self.playerCount + 1
  self:_sync_player(player, now)
end

function Runtime:on_player_leave(userId)
  local player = userId and self.players[userId]
  if not player then
    return
  end

  local wasAlive = player.state == Config.PLAYER_STATE.ALIVE or player.state == Config.PLAYER_STATE.SPAWNING
  self.players[userId] = nil
  self.playerCount = math.max(0, self.playerCount - 1)

  if wasAlive then
    self.host.destroy_character(userId)
  end
end

function Runtime:on_intent(_userId, _payload)
  -- Ticket #5 / #7 接入主动道具与付费暂停意图
end

function Runtime:on_purchase_completed(_userId, _goodsId, _count, _txId)
  -- Ticket #7 接入商业化校验
end

function Runtime:on_close()
  -- Ticket #7 / #8 接入 BindToClose 全量刷盘
end

function Runtime:_step_status_timers(now)
  for _, player in pairs(self.players) do
    if player.state == Config.PLAYER_STATE.ALIVE then
      local changed = false
      if player.shieldEnd > 0.0 and (now + TIME_EPS) >= player.shieldEnd then
        player.shieldEnd = 0.0
        changed = true
      end
      if changed then
        self:_sync_player(player, now)
      end
    end
  end
end

function Runtime:_step_tick(now)
  self.tick = self.tick + 1
  -- 预留 6 阶段 30Hz 权威管线入口；Ticket #2 仅推进状态定时器与同步
  self:_step_status_timers(now)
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

return Runtime
