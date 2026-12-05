-- 客户端 P0 核心战斗 3D 特效与音效播放器（60m 视距剔除、对象池复用、碰刀频控）
local Config = require("common.blade100.config")

local FxPlayer = {}
FxPlayer.__index = FxPlayer

local floor = math.floor
local type = type
local tostring = tostring
local pcall = pcall

local LIMITS = Config.FX_LIMITS
local VIEW_DIST_SQ = LIMITS.VIEW_DISTANCE * LIMITS.VIEW_DISTANCE
local CLASH_EFFECT_COOLDOWN = LIMITS.CLASH_EFFECT_COOLDOWN
local CLASH_EFFECT_MAX_PER_FRAME = LIMITS.CLASH_EFFECT_MAX_PER_FRAME
local CLASH_EFFECT_POOL_MAX = LIMITS.CLASH_EFFECT_POOL_MAX
local CLASH_SOUND_MIN_INTERVAL = LIMITS.CLASH_SOUND_MIN_INTERVAL
local CLASH_SOUND_POOL_MAX = LIMITS.CLASH_SOUND_POOL_MAX
local GENERAL_EFFECT_POOL_MAX = LIMITS.GENERAL_EFFECT_POOL_MAX
local GENERAL_SOUND_POOL_MAX = LIMITS.GENERAL_SOUND_POOL_MAX
local SPAWN_DEFAULT_Y = Config.SPAWN_DEFAULT_Y
local TELEPORT_ITEM_ID = Config.HELD_ITEM.TELEPORT
local FX_ASSETS = Config.FX_ASSETS

local function get_service_safe(g, name)
  if not g or not g.GetService then
    return nil
  end
  local ok, svc = pcall(g.GetService, g, name)
  return ok and svc or nil
end

local function read_parent(unit)
  return unit.Parent
end

local function write_pos_prop(unit, pos)
  unit.Position = pos
end

local function write_effect_props(unit, duration)
  unit.Duration = duration
  unit.Visible = true
end

local function write_vol_prop(unit, volume)
  unit.Volume = volume
end

local function make_pair_key(ev, x, z)
  local a = ev.a or ev.attackerId or ev.playerA
  local b = ev.b or ev.defenderId or ev.playerB
  if a ~= nil and b ~= nil then
    local ta, tb = type(a), type(b)
    if ta == tb and (ta == "string" or ta == "number") then
      if a <= b then
        return a .. "|" .. b
      end
      return b .. "|" .. a
    end
    local sa, sb = tostring(a), tostring(b)
    if sa <= sb then
      return sa .. "|" .. sb
    end
    return sb .. "|" .. sa
  end
  local gx = floor((x or 0.0) * 0.5)
  local gz = floor((z or 0.0) * 0.5)
  return "cell|" .. gx .. "," .. gz
end

local function create_ring_pool(maxSize)
  return {
    units = {},
    cursor = 0,
    maxSize = maxSize,
  }
end

function FxPlayer.new(fxHost)
  assert(fxHost, "FxPlayer.new 需要注入 fxHost")
  local self = setmetatable({}, FxPlayer)
  self.host = fxHost
  self.effectPools = {}
  self.soundPools = {}
  self.clashPairLastTime = {}
  self._clashPairCount = 0
  self._clashPairPruneAt = -1e9
  self.clashFrameTime = nil
  self.clashFrameCount = 0
  self.lastClashSoundTime = -1e9
  return self
end

---构造对接 SE 引擎 World 的默认 fxHost（支持测试环境 env 注入）
function FxPlayer.create_se_host(env, clientHost)
  local e = env or {}
  local g = e.game
  local World = get_service_safe(g, "World")
  local Players = get_service_safe(g, "Players")
  local Vector3 = e.Vector3 or _G.Vector3
  local CFrame = e.CFrame or _G.CFrame
  local fadeDist = Config.FX_LIMITS.VIEW_DISTANCE

  local host = {}

  function host.get_time()
    if clientHost and clientHost.get_server_time then
      return clientHost.get_server_time()
    end
    if World and World.GetServerTime then
      return World:GetServerTime()
    end
    return 0.0
  end

  function host.get_local_position()
    if clientHost and clientHost.get_local_position then
      return clientHost.get_local_position()
    end
    return nil
  end

  function host.get_player_position(userId)
    if not userId or not Players or not Players.GetPlayerByUserId then
      return nil
    end
    local okP, player = pcall(Players.GetPlayerByUserId, Players, userId)
    local char = okP and player and player.Character or nil
    if not char or not char.GetPosition then
      return nil
    end
    local okPos, pos = pcall(char.GetPosition, char)
    if okPos and pos then
      return pos.x, pos.y, pos.z
    end
    return nil
  end

  function host.create_effect_unit(effectId, x, y, z, duration)
    if not World or not World.CreateUnit or not Vector3 then
      return nil
    end
    local ok, unit = pcall(World.CreateUnit, World, "EffectUnit", {
      EffectId = effectId,
      Position = Vector3.New(x, y, z),
      Duration = duration,
      ForceLoop = false,
      Visible = true,
      IsMute = true,
    })
    return ok and unit or nil
  end

  function host.replay_effect_unit(unit, x, y, z, duration)
    if not unit or not Vector3 then
      return
    end
    local pos = Vector3.New(x, y, z)
    if unit.PivotTo and CFrame and CFrame.New then
      pcall(unit.PivotTo, unit, CFrame.New(pos))
    else
      pcall(write_pos_prop, unit, pos)
    end
    pcall(write_effect_props, unit, duration)
    if unit.Restart then
      pcall(unit.Restart, unit)
    end
  end

  function host.create_sound_unit(audioId, x, y, z, volume)
    if not World or not World.CreateUnit or not Vector3 then
      return nil
    end
    local ok, unit = pcall(World.CreateUnit, World, "SoundUnit", {
      SoundId = audioId,
      SoundType = "3D",
      Volume = volume,
      Looped = false,
      Duration = -1.0,
      FadeDistance = fadeDist,
      Playing = false,
    })
    if not ok or not unit then
      return nil
    end
    if unit.SetPosition then
      pcall(unit.SetPosition, unit, Vector3.New(x, y, z))
    end
    if unit.Play then
      pcall(unit.Play, unit)
    end
    return unit
  end

  function host.replay_sound_unit(unit, x, y, z, volume)
    if not unit or not Vector3 then
      return
    end
    if unit.Stop then
      pcall(unit.Stop, unit)
    end
    if unit.SetPosition then
      pcall(unit.SetPosition, unit, Vector3.New(x, y, z))
    end
    if unit.SetVolume then
      pcall(unit.SetVolume, unit, volume)
    else
      pcall(write_vol_prop, unit, volume)
    end
    if unit.Play then
      pcall(unit.Play, unit)
    end
  end

  function host.is_effect_unit_alive(unit)
    if not unit then
      return false
    end
    local ok, parent = pcall(read_parent, unit)
    return ok and parent ~= nil
  end

  function host.is_sound_unit_alive(unit)
    if not unit then
      return false
    end
    local ok, parent = pcall(read_parent, unit)
    return ok and parent ~= nil
  end

  function host.destroy_unit(unit)
    if unit and unit.Destroy then
      pcall(unit.Destroy, unit)
    end
  end

  return host
end

function FxPlayer:begin_frame(now)
  self.clashFrameTime = now
  self.clashFrameCount = 0
end

function FxPlayer:_in_view(x, z, lx, lz)
  if x == nil or z == nil then
    return false
  end
  if lx == nil or lz == nil then
    local getLocalPos = self.host.get_local_position
    if not getLocalPos then
      return true
    end
    lx, _, lz = getLocalPos()
    if lx == nil or lz == nil then
      return true
    end
  end
  local dx = x - lx
  local dz = z - lz
  return dx * dx + dz * dz <= VIEW_DIST_SQ
end

function FxPlayer:_resolve_pos_in_view(ev, fallbackUserId, fallbackY)
  local x = ev.x
  local y = ev.y
  local z = ev.z
  local host = self.host
  if (x == nil or z == nil) and fallbackUserId and host.get_player_position then
    local px, py, pz = host.get_player_position(fallbackUserId)
    x = x ~= nil and x or px
    y = y ~= nil and y or py
    z = z ~= nil and z or pz
  end
  if x == nil or z == nil then
    return nil, nil, nil
  end
  local getLocalPos = host.get_local_position
  local ly = nil
  if getLocalPos then
    local lx, localY, lz = getLocalPos()
    ly = localY
    if lx ~= nil and lz ~= nil then
      local dx = x - lx
      local dz = z - lz
      if dx * dx + dz * dz > VIEW_DIST_SQ then
        return nil, nil, nil
      end
    end
  end
  if y == nil then
    if fallbackY ~= nil then
      y = fallbackY
    else
      y = ly or SPAWN_DEFAULT_Y
    end
  end
  return x, y, z
end

function FxPlayer:_resolve_pos(ev, fallbackUserId, fallbackY)
  local x = ev.x
  local y = ev.y
  local z = ev.z
  if (x == nil or z == nil) and fallbackUserId and self.host.get_player_position then
    local px, py, pz = self.host.get_player_position(fallbackUserId)
    x = x ~= nil and x or px
    y = y ~= nil and y or py
    z = z ~= nil and z or pz
  end
  if x == nil or z == nil then
    return nil, nil, nil
  end
  if y == nil then
    if fallbackY ~= nil then
      y = fallbackY
    elseif self.host.get_local_position then
      local _, ly = self.host.get_local_position()
      y = ly or SPAWN_DEFAULT_Y
    else
      y = SPAWN_DEFAULT_Y
    end
  end
  return x, y, z
end

function FxPlayer:_play_effect(effectId, x, y, z, duration, maxSize)
  local host = self.host
  local createFn = host.create_effect_unit
  if not effectId or effectId == "" or not createFn then
    return false
  end
  local pool = self.effectPools[effectId]
  if not pool then
    pool = create_ring_pool(maxSize or GENERAL_EFFECT_POOL_MAX)
    self.effectPools[effectId] = pool
  end
  local units = pool.units
  local count = #units
  local isAliveFn = host.is_effect_unit_alive
  if count < pool.maxSize then
    if isAliveFn then
      for i = 1, count do
        if not isAliveFn(units[i]) then
          local fresh = createFn(effectId, x, y, z, duration)
          if fresh ~= nil then
            units[i] = fresh
            return true
          end
          return false
        end
      end
    end
    local unit = createFn(effectId, x, y, z, duration)
    if unit ~= nil then
      units[count + 1] = unit
      return true
    end
    return false
  end
  local cursor = (pool.cursor % count) + 1
  pool.cursor = cursor
  local unit = units[cursor]
  if isAliveFn and not isAliveFn(unit) then
    local fresh = createFn(effectId, x, y, z, duration)
    if fresh ~= nil then
      units[cursor] = fresh
      return true
    end
    return false
  end
  local replayFn = host.replay_effect_unit
  if replayFn then
    replayFn(unit, x, y, z, duration)
  end
  return true
end

function FxPlayer:_play_sound(audioId, x, y, z, volume, maxSize)
  local host = self.host
  local createFn = host.create_sound_unit
  if not audioId or audioId == "" or not createFn then
    return false
  end
  local pool = self.soundPools[audioId]
  if not pool then
    pool = create_ring_pool(maxSize or GENERAL_SOUND_POOL_MAX)
    self.soundPools[audioId] = pool
  end
  local units = pool.units
  local count = #units
  local isAliveFn = host.is_sound_unit_alive
  if count < pool.maxSize then
    if isAliveFn then
      for i = 1, count do
        if not isAliveFn(units[i]) then
          local fresh = createFn(audioId, x, y, z, volume)
          if fresh ~= nil then
            units[i] = fresh
            return true
          end
          return false
        end
      end
    end
    local unit = createFn(audioId, x, y, z, volume)
    if unit ~= nil then
      units[count + 1] = unit
      return true
    end
    return false
  end
  local cursor = (pool.cursor % count) + 1
  pool.cursor = cursor
  local unit = units[cursor]
  if isAliveFn and not isAliveFn(unit) then
    local fresh = createFn(audioId, x, y, z, volume)
    if fresh ~= nil then
      units[cursor] = fresh
      return true
    end
    return false
  end
  local replayFn = host.replay_sound_unit
  if replayFn then
    replayFn(unit, x, y, z, volume)
  end
  return true
end

function FxPlayer:_handle_blade_clash(ev, now)
  local cfg = FX_ASSETS.blade_clash
  if not cfg then
    return
  end
  if self.clashFrameTime ~= now then
    self.clashFrameTime = now
    self.clashFrameCount = 0
  end
  local canEffect = self.clashFrameCount < CLASH_EFFECT_MAX_PER_FRAME
  local canSound = (now - self.lastClashSoundTime) >= CLASH_SOUND_MIN_INTERVAL
  if not canEffect and not canSound then
    return
  end
  local x, y, z = self:_resolve_pos_in_view(ev, ev.a or ev.b, nil)
  if x == nil then
    return
  end
  if canEffect then
    local pairMap = self.clashPairLastTime
    if self._clashPairCount > 256 and (now - self._clashPairPruneAt) >= 2.0 then
      self._clashPairPruneAt = now
      local kept = 0
      for k, t in pairs(pairMap) do
        if (now - t) >= CLASH_EFFECT_COOLDOWN then
          pairMap[k] = nil
        else
          kept = kept + 1
        end
      end
      self._clashPairCount = kept
    end
    local pairKey = make_pair_key(ev, x, z)
    local lastPair = pairMap[pairKey]
    if not lastPair or (now - lastPair) >= CLASH_EFFECT_COOLDOWN then
      if lastPair == nil then
        self._clashPairCount = self._clashPairCount + 1
      end
      pairMap[pairKey] = now
      self.clashFrameCount = self.clashFrameCount + 1
      self:_play_effect(cfg.effectId, x, y, z, cfg.duration, CLASH_EFFECT_POOL_MAX)
    end
  end
  if canSound then
    self.lastClashSoundTime = now
    self:_play_sound(cfg.audioId, x, y, z, cfg.volume, CLASH_SOUND_POOL_MAX)
  end
end

function FxPlayer:_handle_held_item_used(ev)
  local itemCfg = ev.itemId and FX_ASSETS.held_item_used and FX_ASSETS.held_item_used[ev.itemId]
  if not itemCfg then
    return
  end
  if ev.itemId == TELEPORT_ITEM_ID then
    local fx = ev.fromX ~= nil and ev.fromX or ev.x
    local fz = ev.fromZ ~= nil and ev.fromZ or ev.z
    local fy = ev.y or SPAWN_DEFAULT_Y
    local tx = ev.toX ~= nil and ev.toX or ev.x
    local tz = ev.toZ ~= nil and ev.toZ or ev.z
    local ty = ev.toY ~= nil and ev.toY or fy
    local lx, lz = nil, nil
    if self.host.get_local_position then
      lx, _, lz = self.host.get_local_position()
    end
    local departInView = fx ~= nil and fz ~= nil and self:_in_view(fx, fz, lx, lz)
    local arriveInView = tx ~= nil and tz ~= nil and self:_in_view(tx, tz, lx, lz)
    if departInView then
      self:_play_effect(itemCfg.departEffectId, fx, fy, fz, itemCfg.duration, GENERAL_EFFECT_POOL_MAX)
    end
    if arriveInView then
      self:_play_effect(itemCfg.arriveEffectId, tx, ty, tz, itemCfg.duration, GENERAL_EFFECT_POOL_MAX)
      self:_play_sound(itemCfg.audioId, tx, ty, tz, itemCfg.volume, GENERAL_SOUND_POOL_MAX)
    elseif departInView then
      self:_play_sound(itemCfg.audioId, fx, fy, fz, itemCfg.volume, GENERAL_SOUND_POOL_MAX)
    end
    return
  end

  local x, y, z = self:_resolve_pos_in_view(ev, ev.casterId, nil)
  if x == nil then
    return
  end
  self:_play_effect(itemCfg.effectId, x, y, z, itemCfg.duration, GENERAL_EFFECT_POOL_MAX)
  self:_play_sound(itemCfg.audioId, x, y, z, itemCfg.volume, GENERAL_SOUND_POOL_MAX)
end

---处理单条 Blade100_FX 战斗事件
function FxPlayer:handle_event(ev)
  if type(ev) ~= "table" then
    return
  end
  local kind = ev.type
  if not kind then
    return
  end

  if kind == "blade_clash" then
    local getTime = self.host.get_time
    self:_handle_blade_clash(ev, getTime and getTime() or 0.0)
    return
  end

  if kind == "held_item_used" then
    self:_handle_held_item_used(ev)
    return
  end

  if kind == "ice_break" then
    local cfg = FX_ASSETS.ice_break
    if cfg then
      local x, y, z = self:_resolve_pos_in_view(ev, nil, SPAWN_DEFAULT_Y)
      if x ~= nil then
        self:_play_effect(cfg.effectId, x, y, z, cfg.duration, GENERAL_EFFECT_POOL_MAX)
        self:_play_sound(cfg.audioId, x, y, z, cfg.volume, GENERAL_SOUND_POOL_MAX)
      end
    end
    return
  end

  if kind == "blade_break" then
    local cfg = FX_ASSETS.blade_break
    if cfg then
      local x, y, z = self:_resolve_pos_in_view(ev, ev.ownerId, nil)
      if x ~= nil then
        self:_play_effect(cfg.effectId, x, y, z, cfg.duration, GENERAL_EFFECT_POOL_MAX)
        self:_play_sound(cfg.audioId, x, y, z, cfg.volume, GENERAL_SOUND_POOL_MAX)
      end
    end
    return
  end

  if kind == "player_kill" then
    local cfg = FX_ASSETS.player_kill
    if cfg then
      local x, y, z = self:_resolve_pos_in_view(ev, ev.victimId, SPAWN_DEFAULT_Y)
      if x ~= nil then
        local effectId = (ev.isDoubleKill == true and cfg.doubleKillEffectId) or cfg.effectId
        self:_play_effect(effectId, x, y, z, cfg.duration, GENERAL_EFFECT_POOL_MAX)
        self:_play_sound(cfg.audioId, x, y, z, cfg.volume, GENERAL_SOUND_POOL_MAX)
      end
    end
  end
end

---销毁所有池化 EffectUnit 与 SoundUnit
function FxPlayer:destroy()
  if self.host.destroy_unit then
    for _, pool in pairs(self.effectPools) do
      for _, unit in ipairs(pool.units) do
        self.host.destroy_unit(unit)
      end
    end
    for _, pool in pairs(self.soundPools) do
      for _, unit in ipairs(pool.units) do
        self.host.destroy_unit(unit)
      end
    end
  end
  self.effectPools = {}
  self.soundPools = {}
  self.clashPairLastTime = {}
  self._clashPairCount = 0
  self._clashPairPruneAt = -1e9
  self.clashFrameTime = nil
  self.clashFrameCount = 0
  self.lastClashSoundTime = -1e9
end

return FxPlayer
