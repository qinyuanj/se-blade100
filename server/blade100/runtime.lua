-- 服务端权威主控骨架（30Hz 固定步长与生命周期主控）
local Config = require("common.blade100.config")
local Geometry = require("common.blade100.geometry")
local Protocol = require("common.blade100.protocol")
local Stats = require("common.blade100.stats")
local Spawner = require("server.blade100.spawner")
local StateMatrix = require("common.blade100.state_matrix")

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
  if StateMatrix.is_shielded(player, now) then
    return Protocol.fresnel_spec("shield")
  end
  if player.isLeader then
    return Protocol.fresnel_spec("leader")
  end
  if StateMatrix.is_stunned(player, now) then
    return Protocol.fresnel_spec("stun")
  end
  if StateMatrix.is_slowed(player, now) then
    return Protocol.fresnel_spec("slow")
  end
  return Protocol.fresnel_spec("none")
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
  self.tick = 0
  self.acc = 0.0
  return self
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
  self:_send_hud(player, now)
end

function Runtime:on_player_leave(userId)
  local player = userId and self.players[userId]
  if not player then
    return
  end

  local wasAlive = player.state == Config.PLAYER_STATE.ALIVE or player.state == Config.PLAYER_STATE.SPAWNING
  self.players[userId] = nil
  self.playerCount = math.max(0, self.playerCount - 1)
  for _, cdMap in pairs(self.iceHitCooldowns) do
    cdMap[userId] = nil
  end

  if wasAlive then
    self.host.destroy_character(userId)
  end
end

function Runtime:on_intent(userId, payload)
  if type(payload) ~= "table" then
    return { handled = false, used = false, reason = "invalid_payload" }
  end
  if payload.kind ~= Config.INTENT_KIND.USE_HELD_ITEM then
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

function Runtime:on_purchase_completed(_userId, _goodsId, _count, _txId)
  -- Ticket #7 接入商业化校验
end

function Runtime:on_close()
  -- Ticket #7 / #8 接入 BindToClose 全量刷盘
end

function Runtime:_step_status_timers(now)
  for _, player in pairs(self.players) do
    if StateMatrix.step_timers(player, now) then
      self:_sync_player(player, now)
      self:_send_hud(player, now)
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

function Runtime:_grant_ice_reward(player, ice, now)
  local drop = Spawner.roll_ice_drop(ice.kind, self.host.rand)
  local outcome = nil
  if drop.kind == "upgrade" then
    outcome = Stats.apply_upgrade(player, drop.type, now)
    if outcome.speedChanged then
      Geometry.set_omega_keep_phase(player.anchor, now, outcome.newOmegaRad)
    end
  elseif drop.kind == "held" then
    outcome = Stats.apply_held_item(player, drop.id)
  end
  self:_sync_player(player, now)
  self:_send_hud(player, now)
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

function Runtime:_step_tick(now)
  self.tick = self.tick + 1
  local fxEvents = {}
  self:_step_ice_combat(now, fxEvents)
  self:_step_status_timers(now)
  self.iceRefillTicks = self.iceRefillTicks + 1
  if self.iceRefillTicks >= Config.ICE_REFILL_TICKS then
    self.iceRefillTicks = 0
    self:_refill_ice_blocks()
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

return Runtime
