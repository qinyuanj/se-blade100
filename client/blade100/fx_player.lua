-- 客户端 P0 核心战斗 3D 特效与音效播放器（60m 视距剔除、对象池复用、碰刀频控）
local Config = require("common.blade100.config")
local Geometry = require("common.blade100.geometry")

local FxPlayer = {}
FxPlayer.__index = FxPlayer

local LIMITS = Config.FX_LIMITS
local VIEW_DIST_SQ = LIMITS.VIEW_DISTANCE * LIMITS.VIEW_DISTANCE

local function get_service_safe(g, name)
  if not g or not g.GetService then
    return nil
  end
  local ok, svc = pcall(function()
    return g:GetService(name)
  end)
  return ok and svc or nil
end

local function make_pair_key(ev, x, z)
  local a = ev.a or ev.attackerId or ev.playerA
  local b = ev.b or ev.defenderId or ev.playerB
  if a ~= nil and b ~= nil then
    local sa, sb = tostring(a), tostring(b)
    if sa <= sb then
      return sa .. "|" .. sb
    end
    return sb .. "|" .. sa
  end
  local gx = math.floor((x or 0.0) / 2.0)
  local gz = math.floor((z or 0.0) / 2.0)
  return "cell|" .. tostring(gx) .. "," .. tostring(gz)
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
      pcall(function() unit.Position = pos end)
    end
    pcall(function()
      unit.Duration = duration
      unit.Visible = true
    end)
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
      pcall(function() unit.Volume = volume end)
    end
    if unit.Play then
      pcall(unit.Play, unit)
    end
  end

  function host.is_effect_unit_alive(unit)
    if not unit then
      return false
    end
    local ok, parent = pcall(function()
      return unit.Parent
    end)
    return ok and parent ~= nil
  end

  function host.is_sound_unit_alive(unit)
    if not unit then
      return false
    end
    local ok, parent = pcall(function()
      return unit.Parent
    end)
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

function FxPlayer:_in_view(x, z)
  if x == nil or z == nil then
    return false
  end
  if not self.host.get_local_position then
    return true
  end
  local lx, _, lz = self.host.get_local_position()
  if lx == nil or lz == nil then
    return true
  end
  return Geometry.xz_distance_sq(lx, lz, x, z) <= VIEW_DIST_SQ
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
      y = ly or Config.SPAWN_DEFAULT_Y
    else
      y = Config.SPAWN_DEFAULT_Y
    end
  end
  return x, y, z
end

function FxPlayer:_play_effect(effectId, x, y, z, duration, maxSize)
  if not effectId or effectId == "" or not self.host.create_effect_unit then
    return false
  end
  local pool = self.effectPools[effectId]
  if not pool then
    pool = create_ring_pool(maxSize or LIMITS.GENERAL_EFFECT_POOL_MAX)
    self.effectPools[effectId] = pool
  end
  local isAliveFn = self.host.is_effect_unit_alive
  if isAliveFn then
    for i = 1, #pool.units do
      if not isAliveFn(pool.units[i]) then
        local fresh = self.host.create_effect_unit(effectId, x, y, z, duration)
        if fresh ~= nil then
          pool.units[i] = fresh
          return true
        end
        return false
      end
    end
  end
  local count = #pool.units
  if count < pool.maxSize then
    local unit = self.host.create_effect_unit(effectId, x, y, z, duration)
    if unit ~= nil then
      pool.units[count + 1] = unit
      return true
    end
    return false
  end
  pool.cursor = (pool.cursor % count) + 1
  local unit = pool.units[pool.cursor]
  if self.host.replay_effect_unit then
    self.host.replay_effect_unit(unit, x, y, z, duration)
  end
  return true
end

function FxPlayer:_play_sound(audioId, x, y, z, volume, maxSize)
  if not audioId or audioId == "" or not self.host.create_sound_unit then
    return false
  end
  local pool = self.soundPools[audioId]
  if not pool then
    pool = create_ring_pool(maxSize or LIMITS.GENERAL_SOUND_POOL_MAX)
    self.soundPools[audioId] = pool
  end
  local isAliveFn = self.host.is_sound_unit_alive
  if isAliveFn then
    for i = 1, #pool.units do
      if not isAliveFn(pool.units[i]) then
        local fresh = self.host.create_sound_unit(audioId, x, y, z, volume)
        if fresh ~= nil then
          pool.units[i] = fresh
          return true
        end
        return false
      end
    end
  end
  local count = #pool.units
  if count < pool.maxSize then
    local unit = self.host.create_sound_unit(audioId, x, y, z, volume)
    if unit ~= nil then
      pool.units[count + 1] = unit
      return true
    end
    return false
  end
  pool.cursor = (pool.cursor % count) + 1
  local unit = pool.units[pool.cursor]
  if self.host.replay_sound_unit then
    self.host.replay_sound_unit(unit, x, y, z, volume)
  end
  return true
end

function FxPlayer:_handle_blade_clash(ev, now)
  local cfg = Config.FX_ASSETS.blade_clash
  if not cfg then
    return
  end
  local x, y, z = self:_resolve_pos(ev, ev.a or ev.b, nil)
  if not self:_in_view(x, z) then
    return
  end
  if self.clashFrameTime ~= now then
    self.clashFrameTime = now
    self.clashFrameCount = 0
  end
  local pairKey = make_pair_key(ev, x, z)
  local lastPair = self.clashPairLastTime[pairKey]
  if (not lastPair or (now - lastPair) >= LIMITS.CLASH_EFFECT_COOLDOWN)
    and self.clashFrameCount < LIMITS.CLASH_EFFECT_MAX_PER_FRAME
  then
    self.clashPairLastTime[pairKey] = now
    self.clashFrameCount = self.clashFrameCount + 1
    self:_play_effect(cfg.effectId, x, y, z, cfg.duration, LIMITS.CLASH_EFFECT_POOL_MAX)
  end
  if (now - self.lastClashSoundTime) >= LIMITS.CLASH_SOUND_MIN_INTERVAL then
    self.lastClashSoundTime = now
    self:_play_sound(cfg.audioId, x, y, z, cfg.volume, LIMITS.CLASH_SOUND_POOL_MAX)
  end
end

function FxPlayer:_handle_held_item_used(ev)
  local itemCfg = ev.itemId and Config.FX_ASSETS.held_item_used and Config.FX_ASSETS.held_item_used[ev.itemId]
  if not itemCfg then
    return
  end
  if ev.itemId == Config.HELD_ITEM.TELEPORT then
    local fx = ev.fromX ~= nil and ev.fromX or ev.x
    local fz = ev.fromZ ~= nil and ev.fromZ or ev.z
    local fy = ev.y or Config.SPAWN_DEFAULT_Y
    local tx = ev.toX ~= nil and ev.toX or ev.x
    local tz = ev.toZ ~= nil and ev.toZ or ev.z
    local ty = ev.toY ~= nil and ev.toY or fy
    local departInView = fx ~= nil and fz ~= nil and self:_in_view(fx, fz)
    local arriveInView = tx ~= nil and tz ~= nil and self:_in_view(tx, tz)
    if departInView then
      self:_play_effect(itemCfg.departEffectId, fx, fy, fz, itemCfg.duration, LIMITS.GENERAL_EFFECT_POOL_MAX)
    end
    if arriveInView then
      self:_play_effect(itemCfg.arriveEffectId, tx, ty, tz, itemCfg.duration, LIMITS.GENERAL_EFFECT_POOL_MAX)
      self:_play_sound(itemCfg.audioId, tx, ty, tz, itemCfg.volume, LIMITS.GENERAL_SOUND_POOL_MAX)
    elseif departInView then
      self:_play_sound(itemCfg.audioId, fx, fy, fz, itemCfg.volume, LIMITS.GENERAL_SOUND_POOL_MAX)
    end
    return
  end

  local x, y, z = self:_resolve_pos(ev, ev.casterId, nil)
  if not self:_in_view(x, z) then
    return
  end
  self:_play_effect(itemCfg.effectId, x, y, z, itemCfg.duration, LIMITS.GENERAL_EFFECT_POOL_MAX)
  self:_play_sound(itemCfg.audioId, x, y, z, itemCfg.volume, LIMITS.GENERAL_SOUND_POOL_MAX)
end

---处理单条 Blade100_FX 战斗事件
function FxPlayer:handle_event(ev)
  if type(ev) ~= "table" or not ev.type then
    return
  end
  local now = self.host.get_time and self.host.get_time() or 0.0
  local kind = ev.type

  if kind == "blade_clash" then
    self:_handle_blade_clash(ev, now)
    return
  end

  if kind == "held_item_used" then
    self:_handle_held_item_used(ev)
    return
  end

  if kind == "ice_break" then
    local cfg = Config.FX_ASSETS.ice_break
    local x, y, z = self:_resolve_pos(ev, nil, Config.SPAWN_DEFAULT_Y)
    if cfg and self:_in_view(x, z) then
      self:_play_effect(cfg.effectId, x, y, z, cfg.duration, LIMITS.GENERAL_EFFECT_POOL_MAX)
      self:_play_sound(cfg.audioId, x, y, z, cfg.volume, LIMITS.GENERAL_SOUND_POOL_MAX)
    end
    return
  end

  if kind == "blade_break" then
    local cfg = Config.FX_ASSETS.blade_break
    local x, y, z = self:_resolve_pos(ev, ev.ownerId, nil)
    if cfg and self:_in_view(x, z) then
      self:_play_effect(cfg.effectId, x, y, z, cfg.duration, LIMITS.GENERAL_EFFECT_POOL_MAX)
      self:_play_sound(cfg.audioId, x, y, z, cfg.volume, LIMITS.GENERAL_SOUND_POOL_MAX)
    end
    return
  end

  if kind == "player_kill" then
    local cfg = Config.FX_ASSETS.player_kill
    local x, y, z = self:_resolve_pos(ev, ev.victimId, Config.SPAWN_DEFAULT_Y)
    if cfg and self:_in_view(x, z) then
      local effectId = (ev.isDoubleKill == true and cfg.doubleKillEffectId) or cfg.effectId
      self:_play_effect(effectId, x, y, z, cfg.duration, LIMITS.GENERAL_EFFECT_POOL_MAX)
      self:_play_sound(cfg.audioId, x, y, z, cfg.volume, LIMITS.GENERAL_SOUND_POOL_MAX)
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
  self.clashFrameTime = nil
  self.clashFrameCount = 0
  self.lastClashSoundTime = -1e9
end

return FxPlayer
