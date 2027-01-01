local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
local Stats = require("common.kernel.api").Stats
local Protocol = require("common.protocol.api").Protocol

local CombatTestHelpers = {}

local DAMAGE_HELPER_PREFIX = "__test_dmg_helper_"
local STREAK_FODDER_PREFIX = "__test_streak_fodder_"
local PARK_GRID_ORIGIN_X = -180.0
local PARK_GRID_ORIGIN_Z = -180.0
local PARK_GRID_COLUMNS = 10
local PARK_GRID_SPACING = 16.0
local PARK_PLAYER_Y = 2.0
local helperSeq = 0

local function next_helper_id(prefix)
  helperSeq = helperSeq + 1
  return prefix .. tostring(helperSeq)
end

local function sorted_keys(tbl)
  local keys = {}
  if type(tbl) ~= "table" then
    return keys
  end
  for k in pairs(tbl) do
    keys[#keys + 1] = k
  end
  table.sort(keys, function(a, b)
    return tostring(a) < tostring(b)
  end)
  return keys
end

function CombatTestHelpers.get_anchor_from_attrs(attrs)
  assert(type(attrs) == "table", "expected character attrs table")
  return {
    anchorTime = attrs[Config.ATTRS.ANCHOR_TIME] or 0.0,
    anchorTheta = attrs[Config.ATTRS.ANCHOR_THETA] or 0.0,
    omegaRad = attrs[Config.ATTRS.OMEGA] or 0.0,
  }
end

function CombatTestHelpers.get_anchor(host, userId)
  local char = host:get_character(userId)
  assert(char and char.attrs, "missing character attrs for " .. tostring(userId))
  return CombatTestHelpers.get_anchor_from_attrs(char.attrs)
end

function CombatTestHelpers.gm_upgrade(rt, userId, stat, times)
  local count = times or 1
  for _ = 1, count do
    local res = rt:on_gm_command(userId, { action = "upgrade_stat", stat = stat }, true)
    assert(res and res.ok, "gm upgrade_stat failed for " .. tostring(userId) .. ": " .. tostring(res and res.reason))
  end
end

function CombatTestHelpers.gm_give_item(rt, userId, itemId)
  local res = rt:on_gm_command(userId, { action = "give_held_item", itemId = itemId }, true)
  assert(res and res.ok, "gm give_held_item failed for " .. tostring(userId) .. ": " .. tostring(res and res.reason))
  return res
end

function CombatTestHelpers.gm_reset_stats(rt, userId)
  local res = rt:on_gm_command(userId, { action = "reset_stats" }, true)
  assert(res and res.ok, "gm reset_stats failed for " .. tostring(userId) .. ": " .. tostring(res and res.reason))
  return res
end

function CombatTestHelpers.gm_break_all_blades(rt, userId)
  local res = rt:on_gm_command(userId, { action = "break_all_blades" }, true)
  assert(res and res.ok, "gm break_all_blades failed for " .. tostring(userId) .. ": " .. tostring(res and res.reason))
  return res
end

function CombatTestHelpers.gm_apply_shield(rt, userId)
  local res = rt:on_gm_command(userId, { action = "apply_shield" }, true)
  assert(res and res.ok, "gm apply_shield failed for " .. tostring(userId) .. ": " .. tostring(res and res.reason))
  return res
end

function CombatTestHelpers.gm_max_all_stats(rt, userId)
  local res = rt:on_gm_command(userId, { action = "max_all_stats" }, true)
  assert(res and res.ok, "gm max_all_stats failed for " .. tostring(userId) .. ": " .. tostring(res and res.reason))
  return res
end

function CombatTestHelpers.gm_kill_self(rt, userId)
  local res = rt:on_gm_command(userId, { action = "kill_self" }, true)
  assert(res and res.ok, "gm kill_self failed for " .. tostring(userId) .. ": " .. tostring(res and res.reason))
  return res
end

-- 走真实立即/保级购买链路：先发送支付持有 intent 登记 active pending，再回调官方三参数成交。
function CombatTestHelpers.purchase_respawn(rt, userId, goodsId, count, txId)
  local snap = rt:get_player_snapshot(userId)
  rt:on_intent(userId, {
    kind = Config.INTENT_KIND.SYNC_SHOP_HOLDS,
    paymentGoodsId = goodsId,
    lifeId = snap and snap.lifeId or nil,
  })
  return rt:on_purchase_completed(userId, goodsId, count, txId)
end

function CombatTestHelpers.find_alive_blade_slot(snap)
  if not snap or not snap.blades or not snap.bladeCount then
    return nil
  end
  for s = 0, snap.bladeCount - 1 do
    if (snap.blades[s + 1] or 0) > 0 then
      return s
    end
  end
  return nil
end

function CombatTestHelpers.park_other_players(host, rt, excludeSet)
  local roomSnap = rt:get_room_snapshot()
  local uids = {}
  for uid, p in pairs(roomSnap.players) do
    if p.state == Config.PLAYER_STATE.ALIVE and (not excludeSet or not excludeSet[uid]) then
      uids[#uids + 1] = uid
    end
  end
  table.sort(uids)
  CombatTestHelpers.park_players_grid(host, uids)
end

function CombatTestHelpers.park_players_grid(host, userIds)
  local sortedIds = {}
  for idx, uid in ipairs(userIds or {}) do
    sortedIds[idx] = uid
  end
  table.sort(sortedIds)
  for idx, uid in ipairs(sortedIds) do
    local x, y, z = CombatTestHelpers.park_grid_position(idx - 1)
    host:set_player_position(uid, x, y, z)
  end
end

function CombatTestHelpers.park_grid_position(zeroBasedIndex, spacing)
  local step = spacing or PARK_GRID_SPACING
  local col = zeroBasedIndex % PARK_GRID_COLUMNS
  local row = math.floor(zeroBasedIndex / PARK_GRID_COLUMNS)
  return PARK_GRID_ORIGIN_X + col * step, PARK_PLAYER_Y, PARK_GRID_ORIGIN_Z + row * step
end

function CombatTestHelpers.wait_immunity_end(host, rt, userIds, dt)
  local stepDt = dt or Config.FIXED_DT
  local guard = 0
  while guard < 900 do
    local pending = false
    for _, uid in ipairs(userIds) do
      local snap = rt:get_player_snapshot(uid)
      if snap and snap.state == Config.PLAYER_STATE.ALIVE and (snap.isProtected or snap.isInvulnerable) then
        pending = true
        break
      end
    end
    if not pending then
      return
    end
    guard = guard + 1
    CombatTestHelpers.park_other_players(host, rt, nil)
    host:tick_frames(rt, 1, stepDt)
  end
  error("timed out waiting for protection/invulnerability to expire")
end

function CombatTestHelpers.skip_tutorial(rt, userId)
  local snap = rt:get_player_snapshot(userId)
  if snap and not snap.isBot and not snap.isDummy and snap.tutorial and snap.tutorial.active then
    rt:on_intent(userId, { kind = Config.INTENT_KIND.SKIP_TUTORIAL })
  end
end

function CombatTestHelpers.reforge_to_single_blade(host, rt, userId, dt)
  local stepDt = dt or Config.FIXED_DT
  CombatTestHelpers.park_other_players(host, rt, nil)
  CombatTestHelpers.gm_break_all_blades(rt, userId)
  local frames = math.ceil(Config.REFORGE_DURATION / stepDt)
  host:tick_frames(rt, frames, stepDt)
  local snap = rt:get_player_snapshot(userId)
  assert(snap and snap.aliveBladeCount == 1 and (snap.blades[1] or 0) > 0, "expected single reforged blade in slot 0")
  return snap
end

local function is_direction_clear_of_blades(host, targetSnap, targetId, dirAngle, tMid)
  if not targetSnap or (targetSnap.aliveBladeCount or 0) == 0 then
    return true
  end
  local anchor = CombatTestHelpers.get_anchor(host, targetId)
  local base = Geometry.base_angle(anchor, tMid)
  local count = targetSnap.bladeCount or 0
  local minSep = math.min(0.95, (math.pi / math.max(1, count)) * 0.75)
  for s = 0, count - 1 do
    if (targetSnap.blades[s + 1] or 0) > 0 then
      local bladeAng = Geometry.slot_angle(base, s, count)
      if Geometry.angle_diff(bladeAng, dirAngle) < minSep then
        return false
      end
    end
  end
  return true
end

function CombatTestHelpers.damage_player_to(host, rt, targetId, targetHp, opts)
  opts = opts or {}
  local snap = rt:get_player_snapshot(targetId)
  assert(snap and snap.state == Config.PLAYER_STATE.ALIVE, "target must be alive for damage_player_to")
  if snap.health <= targetHp then
    return snap
  end

  local helperId = next_helper_id(DAMAGE_HELPER_PREFIX)
  rt:on_player_join(helperId, helperId)
  CombatTestHelpers.gm_reset_stats(rt, helperId)
  CombatTestHelpers.gm_upgrade(rt, helperId, "spd", 1)
  CombatTestHelpers.gm_apply_shield(rt, helperId)

  local fightX = opts.x or 150.0
  local fightY = opts.y or 2.0
  local fightZ = opts.z or 150.0
  local origX, origY, origZ = host.ports.world.get_player_position(targetId)

  local guard = 0
  while guard < 400 do
    guard = guard + 1
    snap = rt:get_player_snapshot(targetId)
    assert(snap and snap.state == Config.PLAYER_STATE.ALIVE, "target died unexpectedly during damage_player_to")
    local need = snap.health - targetHp
    if need <= 0 then
      break
    end
    if snap.isProtected or snap.isInvulnerable then
      CombatTestHelpers.park_other_players(host, rt, nil)
      host:tick_frames(rt, 1, Config.FIXED_DT)
    else
      local wantDmg = math.min(Stats.blade_max_dur(Config.MAX_LEVEL), math.floor(need / 10) * 10)
      assert(wantDmg >= 10, "damage_player_to requires delta to be a multiple of 10, got need=" .. tostring(need))
      local helperSnap = rt:get_player_snapshot(helperId)
      local wantLv = math.floor((wantDmg - Config.BASE_BLADE_DUR) / Config.STEP_BLADE_DUR + 0.5)
      if helperSnap.stats.bladeLevel ~= wantLv then
        CombatTestHelpers.gm_reset_stats(rt, helperId)
        if wantLv > Config.BASE_LEVEL then
          CombatTestHelpers.gm_upgrade(rt, helperId, "lv", wantLv - Config.BASE_LEVEL)
        end
        if rt:get_player_snapshot(helperId).stats.bladeSpeedDeg == snap.stats.bladeSpeedDeg then
          CombatTestHelpers.gm_upgrade(rt, helperId, "spd", 1)
        end
        CombatTestHelpers.gm_apply_shield(rt, helperId)
      else
        if helperSnap.stats.bladeSpeedDeg == snap.stats.bladeSpeedDeg then
          CombatTestHelpers.gm_upgrade(rt, helperId, "spd", 1)
        end
        if not helperSnap.isInvulnerable then
          CombatTestHelpers.gm_apply_shield(rt, helperId)
        end
      end

      local now = host.ports.clock.now()
      local tMid = now + Config.FIXED_DT * 0.5
      local helperAnchor = CombatTestHelpers.get_anchor(host, helperId)
      local helperBase = Geometry.base_angle(helperAnchor, tMid)
      local helperSnapNow = rt:get_player_snapshot(helperId)
      local chosenAng = nil
      for s = 0, helperSnapNow.bladeCount - 1 do
        if (helperSnapNow.blades[s + 1] or 0) > 0 then
          local ang = Geometry.slot_angle(helperBase, s, helperSnapNow.bladeCount)
          local dirFromTarget = ang + math.pi
          if opts.allowClash or is_direction_clear_of_blades(host, snap, targetId, dirFromTarget, tMid) then
            chosenAng = ang
            break
          end
        end
      end

      if not chosenAng then
        CombatTestHelpers.park_other_players(host, rt, nil)
        host:tick_frames(rt, 1, Config.FIXED_DT)
      else
        CombatTestHelpers.park_other_players(host, rt, { [helperId] = true, [targetId] = true })
        local tipHitDist = helperSnapNow.stats.bodyRadius + helperSnapNow.stats.bladeLength + snap.stats.bodyRadius - 0.35
        host:set_player_position(targetId, fightX, fightY, fightZ)
        host:set_player_position(helperId, fightX - tipHitDist * math.cos(chosenAng), fightY, fightZ - tipHitDist * math.sin(chosenAng))
        host:tick_frames(rt, 1, Config.FIXED_DT)
        host:set_player_position(helperId, -180.0, fightY, 180.0)
        host:tick_frames(rt, 8, Config.FIXED_DT)
      end
    end
  end

  rt:on_player_leave(helperId)
  if origX ~= nil then
    host:set_player_position(targetId, origX, origY or fightY, origZ)
  end
  snap = rt:get_player_snapshot(targetId)
  assert(snap and snap.health == targetHp, "expected target hp=" .. tostring(targetHp) .. ", got " .. tostring(snap and snap.health))
  return snap
end

function CombatTestHelpers.kill_by_pvp(host, rt, killerId, victimId, opts)
  opts = opts or {}
  local dt = opts.dt or Config.FIXED_DT
  local fightX = opts.x
  local fightY = opts.y or 2.0
  local fightZ = opts.z

  local killerSnap = rt:get_player_snapshot(killerId)
  local victimSnap = rt:get_player_snapshot(victimId)
  assert(killerSnap, "missing killer: " .. tostring(killerId))
  assert(victimSnap, "missing victim: " .. tostring(victimId))

  if fightX == nil or fightZ == nil then
    local fightIdx = (victimSnap.respawnCount or 0) % 10
    fightX = fightX or (-90.0 + fightIdx * 20.0)
    fightZ = fightZ or (((victimSnap.respawnCount or 0) % 2 == 0) and -40.0 or 40.0)
  end

  if opts.breakVictimBlades and not victimSnap.isBot and not victimSnap.isDummy then
    CombatTestHelpers.gm_break_all_blades(rt, victimId)
  end

  local exclude = { [killerId] = true, [victimId] = true }
  local guard = 0
  while guard < 800 do
    victimSnap = rt:get_player_snapshot(victimId)
    if (not victimSnap) or victimSnap.state ~= Config.PLAYER_STATE.ALIVE then
      break
    end
    killerSnap = rt:get_player_snapshot(killerId)
    assert(killerSnap and killerSnap.state == Config.PLAYER_STATE.ALIVE, "killer must stay alive during kill_by_pvp")
    guard = guard + 1

    local now = host.ports.clock.now()
    local immune = killerSnap.isProtected or victimSnap.isProtected or victimSnap.isInvulnerable
    local aliveSlot = CombatTestHelpers.find_alive_blade_slot(killerSnap)

    if opts.parkOthers ~= false then
      CombatTestHelpers.park_other_players(host, rt, exclude)
    end

    if immune or aliveSlot == nil then
      host:set_player_position(killerId, -160.0, fightY, 160.0)
      host:set_player_position(victimId, 160.0, fightY, -160.0)
      host:tick_frames(rt, 1, dt)
    else
      local anchor = CombatTestHelpers.get_anchor(host, killerId)
      local ang = Geometry.slot_angle(Geometry.base_angle(anchor, now + dt * 0.5), aliveSlot, killerSnap.bladeCount)
      local dist = opts.hitDist or 2.0
      if opts.victimFixedPos then
        host:set_player_position(victimId, fightX, fightY, fightZ)
        host:set_player_position(killerId, fightX - dist * math.cos(ang), fightY, fightZ - dist * math.sin(ang))
      else
        host:set_player_position(killerId, fightX, fightY, fightZ)
        host:set_player_position(victimId, fightX + dist * math.cos(ang), fightY, fightZ + dist * math.sin(ang))
      end
      host:tick_frames(rt, 1, dt)
      victimSnap = rt:get_player_snapshot(victimId)
      if victimSnap and victimSnap.state == Config.PLAYER_STATE.ALIVE then
        host:set_player_position(victimId, 160.0, fightY, -160.0)
        host:tick_frames(rt, 8, dt)
      end
    end
  end

  victimSnap = rt:get_player_snapshot(victimId)
  if victimSnap then
    assert(victimSnap.state == Config.PLAYER_STATE.DEAD, "expected victim to die from kill_by_pvp")
  else
    assert(Config.is_dummy_user_id(victimId), "non-dummy victim disappeared unexpectedly")
  end
  return host.ports.clock.now()
end

function CombatTestHelpers.grant_kill_streak(host, rt, killerId, count, opts)
  opts = opts or {}
  local dt = opts.dt or Config.FIXED_DT
  local fightX = opts.x or 0.0
  local fightY = opts.y or 2.0
  local fightZ = opts.z or 30.0

  local killerSnap = rt:get_player_snapshot(killerId)
  assert(killerSnap and killerSnap.state == Config.PLAYER_STATE.ALIVE, "killer must be alive for grant_kill_streak")
  if killerSnap.isProtected then
    CombatTestHelpers.wait_immunity_end(host, rt, { killerId }, dt)
  end

  local fodderIds = {}
  for _ = 1, count do
    local fid = next_helper_id(STREAK_FODDER_PREFIX)
    rt:on_player_join(fid, fid)
    CombatTestHelpers.gm_reset_stats(rt, fid)
    fodderIds[#fodderIds + 1] = fid
  end

  killerSnap = rt:get_player_snapshot(killerId)
  local hitDmg = killerSnap.stats.bladeMaxDur
  for _, fid in ipairs(fodderIds) do
    CombatTestHelpers.damage_player_to(host, rt, fid, math.min(10, hitDmg), { x = 140.0, y = fightY, z = 140.0, allowClash = true })
  end
  for _, fid in ipairs(fodderIds) do
    CombatTestHelpers.gm_break_all_blades(rt, fid)
  end

  local exclude = { [killerId] = true }
  for _, fid in ipairs(fodderIds) do
    exclude[fid] = true
  end
  CombatTestHelpers.park_other_players(host, rt, exclude)

  killerSnap = rt:get_player_snapshot(killerId)
  local aliveSlot = CombatTestHelpers.find_alive_blade_slot(killerSnap)
  if aliveSlot == nil then
    host:tick_frames(rt, math.ceil(Config.REFORGE_DURATION / dt) + 1, dt)
    killerSnap = rt:get_player_snapshot(killerId)
    aliveSlot = CombatTestHelpers.find_alive_blade_slot(killerSnap)
  end
  assert(aliveSlot ~= nil, "killer has no alive blade for grant_kill_streak")

  local now = host.ports.clock.now()
  local anchor = CombatTestHelpers.get_anchor(host, killerId)
  local ang = Geometry.slot_angle(Geometry.base_angle(anchor, now + dt * 0.5), aliveSlot, killerSnap.bladeCount)
  host:set_player_position(killerId, fightX, fightY, fightZ)
  for _, fid in ipairs(fodderIds) do
    host:set_player_position(fid, fightX + 2.0 * math.cos(ang), fightY, fightZ + 2.0 * math.sin(ang))
  end
  host:tick_frames(rt, 1, dt)

  for _, fid in ipairs(fodderIds) do
    local fs = rt:get_player_snapshot(fid)
    assert(fs and fs.state == Config.PLAYER_STATE.DEAD, "expected streak fodder to die: " .. tostring(fid))
    rt:on_player_leave(fid)
  end

  if opts.expireMultiKill then
    CombatTestHelpers.park_other_players(host, rt, nil)
    host:set_time(host.ports.clock.now() + Config.MULTI_KILL_WINDOW_SECONDS + 0.1)
    host:tick_frames(rt, 1, dt)
  end

  return rt:get_player_snapshot(killerId)
end

function CombatTestHelpers.find_or_spawn_ice(host, rt, opts)
  opts = opts or {}
  local wantKind = opts.kind
  local wantRewardKind = opts.rewardKind
  local wantRewardId = opts.rewardId
  local excludeIds = opts.excludeIds or {}
  local gmUserId = opts.gmUserId

  local function find_matching()
    local blocks = host:get_ice_blocks()
    local ids = {}
    for id in pairs(blocks) do
      ids[#ids + 1] = id
    end
    table.sort(ids)
    for _, id in ipairs(ids) do
      if not excludeIds[id] and not tostring(id):match("^tutorial_ice_") then
        local b = blocks[id]
        local kindOk = (not wantKind) or (b.kind == wantKind)
        local rKindOk = (not wantRewardKind) or (b.rewardKind == wantRewardKind)
        local rIdOk = (not wantRewardId) or (b.rewardId == wantRewardId)
        if kindOk and rKindOk and rIdOk then
          return b
        end
      end
    end
    return nil
  end

  local found = find_matching()
  if found then
    return found
  end

  local tempSeed = nil
  local roomSnap = rt:get_room_snapshot()
  if roomSnap.counts.players == 0 then
    tempSeed = next_helper_id("__ice_seed_")
    rt:on_player_join(tempSeed, tempSeed)
    host:set_player_position(tempSeed, -180.0, 2.0, -180.0)
  end

  local spawnerUid = gmUserId or tempSeed
  if not spawnerUid then
    for _, uid in ipairs(sorted_keys(roomSnap.players)) do
      local p = roomSnap.players[uid]
      if p and not p.isBot and not p.isDummy then
        spawnerUid = uid
        break
      end
    end
  end

  for _ = 1, 15 do
    CombatTestHelpers.park_other_players(host, rt, nil)
    host:tick_frames(rt, 60, Config.FIXED_DT)
    found = find_matching()
    if found then
      break
    end
  end

  local attempts = 0
  while (not found) and spawnerUid and attempts < 80 do
    attempts = attempts + 1
    local res = rt:on_gm_command(spawnerUid, { action = "spawn_ice", kind = wantKind or Config.ICE_KIND.NORMAL }, true)
    if not res.ok and res.reason == "quota_exceeded" then
      local blocks = host:get_ice_blocks()
      for _, id in ipairs(sorted_keys(blocks)) do
        local b = blocks[id]
        if b and not excludeIds[id] then
          local breaker = tempSeed or spawnerUid
          host:set_player_position(breaker, b.x - 2.0, b.y, b.z)
          local breakGuard = 0
          while host:get_ice_blocks()[id] and breakGuard < 40 do
            breakGuard = breakGuard + 1
            host:tick_frames(rt, 6, Config.FIXED_DT)
          end
          break
        end
      end
    else
      found = find_matching()
    end
  end

  if tempSeed then
    rt:on_player_leave(tempSeed)
  end

  assert(
    found ~= nil,
    string.format(
      "failed to find ice matching kind=%s rewardKind=%s rewardId=%s",
      tostring(wantKind), tostring(wantRewardKind), tostring(wantRewardId)
    )
  )
  return found
end

function CombatTestHelpers.spawn_ice_drop(host, rt, opts)
  opts = opts or {}
  local dt = opts.dt or Config.FIXED_DT
  local ice = CombatTestHelpers.find_or_spawn_ice(host, rt, {
    kind = opts.kind,
    rewardKind = opts.rewardKind,
    rewardId = opts.rewardId,
    excludeIds = opts.excludeIds,
    gmUserId = opts.gmUserId,
  })

  local existingDrops = {}
  for id in pairs(host:get_world_drops()) do
    existingDrops[id] = true
  end

  local breakerId = next_helper_id("__ice_breaker_")
  rt:on_player_join(breakerId, breakerId)
  CombatTestHelpers.gm_reset_stats(rt, breakerId)
  CombatTestHelpers.gm_upgrade(rt, breakerId, "lv", 10)
  CombatTestHelpers.park_other_players(host, rt, { [breakerId] = true })
  host:set_player_position(breakerId, ice.x - 2.0, ice.y, ice.z)

  local guard = 0
  while host:get_ice_blocks()[ice.id] and guard < 120 do
    guard = guard + 1
    CombatTestHelpers.park_other_players(host, rt, { [breakerId] = true })
    host:tick_frames(rt, 2, dt)
  end
  rt:on_player_leave(breakerId)

  local newDropId, newDrop = nil, nil
  for _, id in ipairs(sorted_keys(host:get_world_drops())) do
    if not existingDrops[id] then
      newDropId = id
      newDrop = host:get_world_drops()[id]
      break
    end
  end
  assert(newDrop ~= nil, "expected world drop from broken ice")

  if opts.waitPickupLock ~= false then
    local lockTicks = math.ceil((Config.ICE_PICKUP_LOCK_SEC or 0.5) / dt) + 2
    CombatTestHelpers.park_other_players(host, rt, nil)
    host:tick_frames(rt, lockTicks, dt)
  end

  return newDropId, newDrop
end

function CombatTestHelpers.spawn_ai_bot(host, rt, opts)
  opts = opts or {}
  local beforeIds = {}
  for _, uid in ipairs(rt:get_room_snapshot().ai.botIds) do
    beforeIds[uid] = true
  end

  local snap = rt:get_room_snapshot()
  local wantTotal = snap.counts.players + snap.counts.bots + 1
  if opts.gmUserId then
    local res = rt:on_gm_command(opts.gmUserId, { action = "ai_set_target", count = wantTotal }, true)
    assert(res and res.ok, "gm ai_set_target failed: " .. tostring(res and res.reason))
  end

  local guard = 0
  while guard < 10 do
    guard = guard + 1
    CombatTestHelpers.park_other_players(host, rt, nil)
    host:tick_frames(rt, 60, Config.FIXED_DT)
    for _, uid in ipairs(rt:get_room_snapshot().ai.botIds) do
      if not beforeIds[uid] then
        return uid
      end
    end
  end
  error("failed to spawn AI bot via standard backfill")
end

function CombatTestHelpers.spawn_kill_drop(host, rt, opts)
  opts = opts or {}
  local killerId = opts.killerId or "drop_killer"
  local victimId = opts.victimId or "drop_victim"
  local x = opts.x or 0.0
  local y = opts.y or 2.0
  local z = opts.z or 0.0
  local dt = opts.dt or Config.FIXED_DT

  local killerSnap = rt:get_player_snapshot(killerId)
  if not killerSnap then
    rt:on_player_join(killerId, opts.killerName or killerId)
    CombatTestHelpers.gm_reset_stats(rt, killerId)
    CombatTestHelpers.gm_upgrade(rt, killerId, "lv", 19)
  end

  local victimSnap = rt:get_player_snapshot(victimId)
  if not victimSnap then
    rt:on_player_join(victimId, opts.victimName or victimId)
  end
  CombatTestHelpers.gm_reset_stats(rt, victimId)
  CombatTestHelpers.gm_upgrade(rt, victimId, "lv", 1)
  CombatTestHelpers.gm_break_all_blades(rt, victimId)

  local existingDropIds = {}
  for id in pairs(host:get_world_drops()) do
    existingDropIds[id] = true
  end

  CombatTestHelpers.kill_by_pvp(host, rt, killerId, victimId, {
    x = x,
    y = y,
    z = z,
    dt = dt,
    victimFixedPos = true,
  })

  if opts.leaveKiller then
    rt:on_player_leave(killerId)
  end
  if opts.leaveVictim then
    rt:on_player_leave(victimId)
  end

  local drops = host:get_world_drops()
  for _, id in ipairs(sorted_keys(drops)) do
    local drop = drops[id]
    if drop and not existingDropIds[id] then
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

function CombatTestHelpers.count_player_kill_events(host, victimId, killerId)
  local total = 0
  local eventType = Protocol.FX_EVENT_TYPE.PLAYER_KILL
  local batches = host:get_fx_batches()
  for i = 1, #batches do
    local batch = batches[i]
    for j = 1, #batch do
      local ev = batch[j]
      if
        ev.type == eventType
        and ev.victimId == victimId
        and (killerId == nil or ev.killerId == killerId)
      then
        total = total + 1
      end
    end
  end
  return total
end

return CombatTestHelpers
