local Kernel = require("common.kernel.api")
local Config = Kernel.Config
local Stats = Kernel.Stats
local BladeSkillMath = Kernel.BladeSkillMath
local Protocol = require("common.protocol.api").Protocol
local SyncBroadcast = require("server.app.sync_broadcast")

-- 刀阵扩张服务端生命周期服务：负责发动、终止、逐拍推进与冷却持久（跨阵亡/重铸保留）
local BladeSkill = {}

local EXPAND = Config.BLADE_SKILL.EXPAND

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
  BladeSkillMath.ensure_tables(player)
  local cdEnd = now + profile.cooldown
  local activeEnd = now + profile.duration
  player.skillCooldowns[skillId] = cdEnd
  player.skillActive[skillId] = { startAt = now, endAt = activeEnd }
  player._skillLastHudCdSec = math.ceil(profile.cooldown - 1e-6)
  Stats.sync_effective_blade_length(player, now)

  SyncBroadcast.sync_player(ctx, player, now)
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

-- 每拍在收集碰撞快照前推进：自然到期清理、全碎/阵亡即时终止、冷却秒级 HUD 刷新
function BladeSkill.step_all(ctx, now)
  local uids = {}
  for uid, player in pairs(ctx.players) do
    if player.skillActive or player.skillCooldowns or player._skillLastHudCdSec ~= nil then
      uids[#uids + 1] = uid
    end
  end
  table.sort(uids, function(a, b) return tostring(a) < tostring(b) end)

  local fxEvents = {}
  for _, uid in ipairs(uids) do
    local player = ctx.players[uid]
    if player then
      local terminatedReason = nil
      local activeRec = BladeSkillMath.get_raw_active(player, EXPAND, now)
      local hasActiveEntry = player.skillActive and player.skillActive[EXPAND] ~= nil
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
        local ev = BladeSkill.terminate_with_event(ctx, player, EXPAND, terminatedReason, now)
        if ev then
          fxEvents[#fxEvents + 1] = ev
        end
        SyncBroadcast.sync_player(ctx, player, now)
        SyncBroadcast.send_hud(ctx, player, now)
      elseif activeRec ~= nil then
        Stats.sync_effective_blade_length(player, now)
        -- 同步展开/收缩曲线到可见刀长；host 内部按值缓存，未变化属性不会重复写引擎
        SyncBroadcast.sync_player(ctx, player, now)
      end

      local cdEnd = BladeSkillMath.get_cooldown_end(player, EXPAND)
      local cdRemain = math.max(0.0, cdEnd - now)
      local cdSec = math.ceil(cdRemain - 1e-6)
      if cdSec ~= player._skillLastHudCdSec then
        player._skillLastHudCdSec = cdSec
        SyncBroadcast.send_hud(ctx, player, now)
      end
    end
  end

  if #fxEvents > 0 then
    ctx._net.broadcast_fx(Protocol.pack_fx_batch(fxEvents))
  end
end

return BladeSkill
