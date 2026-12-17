local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry

local CombatTestHelpers = {}

function CombatTestHelpers.spawn_kill_drop(host, rt, opts)
  opts = opts or {}
  local killerId = opts.killerId or "drop_killer"
  local victimId = opts.victimId or "drop_victim"
  local x = opts.x or 0.0
  local y = opts.y or 2.0
  local z = opts.z or 0.0
  local dt = opts.dt or Config.FIXED_DT

  local killer = rt:get_player(killerId)
  if not killer then
    rt:on_player_join(killerId, opts.killerName or killerId)
    killer = rt:get_player(killerId)
  end
  local victim = rt:get_player(victimId)
  if not victim then
    rt:on_player_join(victimId, opts.victimName or victimId)
    victim = rt:get_player(victimId)
  end

  local existingDropIds = {}
  for id in pairs(host:get_world_drops()) do
    existingDropIds[id] = true
  end

  killer.invulnerableEnd = 0.0
  killer.protectedEnd = 0.0
  victim.invulnerableEnd = 0.0
  victim.protectedEnd = 0.0
  victim.runStats.lv = math.max(1, victim.runStats.lv or 0)
  for i = 1, victim.stats.bladeCount do
    victim.blades[i] = 0
  end
  victim.health = 1

  local ang = Geometry.base_angle(killer.anchor, host.now() + Config.FIXED_DT * 0.5)
  host:set_player_position(killerId, x, y, z)
  host:set_player_position(victimId, x + 2.0 * math.cos(ang), y, z + 2.0 * math.sin(ang))
  host:tick_frames(rt, 1, dt)
  assert(victim.state == Config.PLAYER_STATE.DEAD, "expected victim to die from kill drop setup")

  if opts.leaveKiller then
    rt:on_player_leave(killerId)
  end
  if opts.leaveVictim then
    rt:on_player_leave(victimId)
  end

  for id, drop in pairs(host:get_world_drops()) do
    if not existingDropIds[id] then
      return id, drop
    end
  end
  return nil, nil
end

function CombatTestHelpers.count_fx_events(host, eventType, iceId)
  local total = 0
  local batches = host:get_fx_batches()
  for i = 1, #batches do
    local batch = batches[i]
    for j = 1, #batch do
      local ev = batch[j]
      if ev.type == eventType and (iceId == nil or ev.iceId == iceId) then
        total = total + 1
      end
    end
  end
  return total
end

return CombatTestHelpers
