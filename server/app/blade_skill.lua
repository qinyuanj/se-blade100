local Kernel = require("common.kernel.api")
local Config = Kernel.Config
local Stats = Kernel.Stats
local BladeSkillMath = Kernel.BladeSkillMath
local Protocol = require("common.protocol.api").Protocol
local SyncBroadcast = require("server.app.sync_broadcast")

-- 双招生效服务端生命周期服务：负责发动、终止、逐拍推进与冷却持久（跨阵亡/重铸保留）
local BladeSkill = {}

local SKILL_IDS = { Config.BLADE_SKILL.EXPAND, Config.BLADE_SKILL.DEFENSE }
local stepUids = {}
local stepFxEvents = {}

local function compare_uid(a, b)
  return tostring(a) < tostring(b)
end

local function has_tracked_work(player, now)
  local active = player.skillActive
  for i = 1, #SKILL_IDS do
    local skillId = SKILL_IDS[i]
    if active and active[skillId] ~= nil then
      return true
    end
  end
  -- AI 没有客户端冷却秒数 HUD；无生效双招后无需在冷却期逐拍驻留跟踪
  if player.isBot then
    return false
  end
  local cds = player.skillCooldowns
  local cdMap = player._skillLastHudCdSecMap
  for i = 1, #SKILL_IDS do
    local skillId = SKILL_IDS[i]
    if (cds and (cds[skillId] or 0.0) > now) or (cdMap and (cdMap[skillId] or 0) > 0) then
      return true
    end
  end
  return false
end

local function make_skill_event(ctx, evType, player, skillId, now, reason, activeEnd, cooldownEnd, duration)
  local getPos = ctx._world and (ctx._world.get_player_xyz or ctx._world.get_player_position)
  local x, y, z
  if getPos then
    x, y, z = getPos(player.userId)
  end
  if x == nil then
    x, y, z = player.x or 0.0, player.y or Config.SPAWN_DEFAULT_Y, player.z or 0.0
  elseif y == nil then
    y = player.y or Config.SPAWN_DEFAULT_Y
  end
  return Protocol.build_fx_event(evType, {
    userId = player.userId,
    skillId = skillId,
    lifeId = player.lifeId,
    serverTime = now,
    reason = reason,
    activeEnd = activeEnd,
    cooldownEnd = cooldownEnd,
    duration = duration,
    x = x,
    y = y,
    z = z,
  })
end

function BladeSkill.can_cast(player, skillId, now)
  return BladeSkillMath.can_cast(player, skillId, now)
end

-- 立即结束效果（不动冷却）；返回是否实际清除了生效记录
function BladeSkill.terminate(player, skillId, now)
  local had = player and player.skillActive and player.skillActive[skillId] ~= nil
  if had then
    player.skillActive[skillId] = nil
  end
  if player then
    Stats.sync_effective_blade_length(player, now or 0.0)
  end
  return had == true
end

function BladeSkill.terminate_with_event(ctx, player, skillId, reason, now)
  if not player or not player.skillActive or player.skillActive[skillId] == nil then
    Stats.sync_effective_blade_length(player, now or 0.0)
    return nil
  end
  local rec = player.skillActive[skillId]
  BladeSkill.terminate(player, skillId, now)
  return make_skill_event(ctx, Protocol.FX_EVENT_TYPE.BLADE_SKILL_ENDED, player, skillId, now,
    reason, 0.0, BladeSkillMath.get_cooldown_end(player, skillId),
    rec and (rec.endAt - rec.startAt) or Config.BLADE_EXPAND_DURATION)
end

function BladeSkill.terminate_all_with_events(ctx, player, reason, now, fxEvents)
  if not player or not player.skillActive then
    return
  end
  for _, skillId in ipairs(SKILL_IDS) do
    local ev = BladeSkill.terminate_with_event(ctx, player, skillId, reason, now)
    if ev and fxEvents then
      fxEvents[#fxEvents + 1] = ev
    end
  end
  Stats.sync_effective_blade_length(player, now or 0.0)
end

function BladeSkill.cast(ctx, player, skillId, now)
  local ok, reason = BladeSkillMath.can_cast(player, skillId, now)
  if not ok then
    -- 失败不修改冷却也不叠加生效；补发权威 HUD 让客户端立即收敛
    SyncBroadcast.send_hud(ctx, player, now)
    return {
      handled = true,
      ok = false,
      used = false,
      skillId = skillId,
      reason = reason,
    }
  end

  local profile = BladeSkillMath.get_profile(skillId)
  if not profile then
    SyncBroadcast.send_hud(ctx, player, now)
    return { handled = true, ok = false, used = false, skillId = skillId, reason = "unknown_skill" }
  end
  BladeSkillMath.ensure_tables(player)
  local cdEnd = now + profile.cooldown
  local activeEnd = now + profile.duration
  player.skillCooldowns[skillId] = cdEnd
  player.skillActive[skillId] = { startAt = now, endAt = activeEnd }
  if not player.isBot then
    player._skillLastHudCdSecMap = player._skillLastHudCdSecMap or {}
    player._skillLastHudCdSecMap[skillId] = math.ceil(profile.cooldown - 1e-6)
  end
  Stats.sync_effective_blade_length(player, now)

  SyncBroadcast.sync_player(ctx, player, now)
  player._bladeSkillLastExpandEnd = BladeSkillMath.get_active_end(player, SKILL_IDS[1], now)
  player._bladeSkillLastDefenseEnd = BladeSkillMath.get_active_end(player, SKILL_IDS[2], now)
  player._bladeSkillLastLength = player.stats and player.stats.bladeLength or nil
  player._bladeSkillLastBase = player.stats and player.stats.baseBladeLength or nil
  SyncBroadcast.send_hud(ctx, player, now)
  local ev = make_skill_event(ctx, Protocol.FX_EVENT_TYPE.BLADE_SKILL_STARTED, player, skillId, now,
    nil, activeEnd, cdEnd, profile.duration)
  ctx._net.broadcast_fx(Protocol.pack_fx_batch({ ev }))

  return {
    handled = true,
    ok = true,
    used = true,
    skillId = skillId,
    duration = profile.duration,
    cooldown = profile.cooldown,
    activeEnd = activeEnd,
    cooldownEnd = cdEnd,
  }
end

-- 每拍在收集碰撞快照前推进两招：自然到期清理、全碎/阵亡即时终止、冷却秒级 HUD 刷新
function BladeSkill.step_all(ctx, now)
  local uids = stepUids
  local n = 0
  for uid, player in pairs(ctx.players) do
    if has_tracked_work(player, now) then
      n = n + 1
      uids[n] = uid
    end
  end
  for i = n + 1, #uids do
    uids[i] = nil
  end
  table.sort(uids, compare_uid)

  local fxEvents = stepFxEvents
  local fxCount = 0
  for i = 1, n do
    local uid = uids[i]
    local player = ctx.players[uid]
    if player then
      local playerDirty = false
      local hudDirty = false
      local hadActiveEntry = false
      for _, skillId in ipairs(SKILL_IDS) do
        local terminatedReason = nil
        local activeRec = BladeSkillMath.get_raw_active(player, skillId, now)
        local hasActiveEntry = player.skillActive and player.skillActive[skillId] ~= nil
        if hasActiveEntry then
          hadActiveEntry = true
        end
        if hasActiveEntry then
          if player.state ~= Config.PLAYER_STATE.ALIVE then
            terminatedReason = "dead"
          elseif BladeSkillMath.count_alive_blades(player) <= 0 then
            terminatedReason = "shattered"
          elseif activeRec == nil then
            terminatedReason = "expired"
          end
        end

        if terminatedReason then
          local ev = BladeSkill.terminate_with_event(ctx, player, skillId, terminatedReason, now)
          if ev then
            fxCount = fxCount + 1
            fxEvents[fxCount] = ev
          end
          playerDirty = true
          hudDirty = true
        end

        if not player.isBot then
          local cdEnd = BladeSkillMath.get_cooldown_end(player, skillId)
          local cdRemain = math.max(0.0, cdEnd - now)
          local cdSec = math.ceil(cdRemain - 1e-6)
          local cdMap = player._skillLastHudCdSecMap
          if not cdMap then
            cdMap = {}
            player._skillLastHudCdSecMap = cdMap
          end
          if cdSec ~= cdMap[skillId] then
            cdMap[skillId] = cdSec
            hudDirty = true
            if cdSec == 0 then
              playerDirty = true
            end
          end
        end
      end
      if hadActiveEntry or player._bladeSkillLastLength == nil then
        local _, prevBase = Stats.sync_effective_blade_length(player, now)
        local newLength = player.stats and player.stats.bladeLength
        if player._bladeSkillLastLength ~= nil and player._bladeSkillLastLength ~= newLength then
          playerDirty = true
        elseif player._bladeSkillLastBase ~= nil and player._bladeSkillLastBase ~= prevBase then
          playerDirty = true
        end
        local expandEnd = BladeSkillMath.get_active_end(player, SKILL_IDS[1], now)
        local defenseEnd = BladeSkillMath.get_active_end(player, SKILL_IDS[2], now)
        if player._bladeSkillLastExpandEnd ~= expandEnd or player._bladeSkillLastDefenseEnd ~= defenseEnd then
          playerDirty = true
        end
        player._bladeSkillLastLength = newLength
        player._bladeSkillLastBase = prevBase
        player._bladeSkillLastExpandEnd = expandEnd
        player._bladeSkillLastDefenseEnd = defenseEnd
      end
      if playerDirty then
        SyncBroadcast.sync_player(ctx, player, now)
      end
      if hudDirty then
        SyncBroadcast.send_hud(ctx, player, now)
      end
    end
  end
  for i = 1, n do
    uids[i] = nil
  end

  if fxCount > 0 then
    ctx._net.broadcast_fx(Protocol.pack_fx_batch(fxEvents))
  end
  for i = 1, fxCount do
    fxEvents[i] = nil
  end
end

return BladeSkill
