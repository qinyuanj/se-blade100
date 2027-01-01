local Kernel = require("common.kernel.api")
local Config = Kernel.Config
local Geometry = Kernel.Geometry
local SpatialTopology = Kernel.SpatialTopology
local TutorialState = Kernel.TutorialState
local BladeSkillMath = Kernel.BladeSkillMath
local Protocol = require("common.protocol.api").Protocol
local SyncBroadcast = require("server.app.sync_broadcast")
local StateMatrix = require("server.core.api").StateMatrix

local Tutorial = {}
local mark_tutorial_dirty

local function is_real_player(player)
  if not player or player.isBot or player.isDummy then
    return false
  end
  return not Config.is_virtual_user_id(player.userId)
end

local function is_valid_tutorial_victim(victim)
  if not victim or victim.isDummy or Config.is_dummy_user_id(victim.userId) then
    return false
  end
  return victim.isBot == true or is_real_player(victim)
end

local function get_player_pos(ctx, userId)
  local world = ctx._world
  if not world then
    return nil
  end
  local getPos = world.get_player_xyz or world.get_player_position
  if not getPos then
    return nil
  end
  local x, y, z = getPos(userId)
  if type(x) ~= "number" or type(z) ~= "number" then
    return nil
  end
  return x, y or Config.SPAWN_DEFAULT_Y, z
end

local function resolve_ground_y_for_tutorial(x, y, z, ctx)
  local tx, tz = Geometry.clamp_to_safe_zone(x or 0.0, z or 0.0)
  local world = ctx and ctx._world or nil
  local raycast = world and world.raycast_static or nil
  if raycast then
    local fromY = (y or Config.SPAWN_DEFAULT_Y) + Config.DROP_GROUND_PROBE_UP
    local hit = raycast(tx, fromY, tz, 0.0, -Config.DROP_GROUND_PROBE_DEPTH, 0.0)
    if hit and type(hit.y) == "number" then
      return hit.y
    end
  end
  if y ~= nil and y >= (SpatialTopology.L1_Y - 0.5) then
    return SpatialTopology.get_floor_y(y)
  end
  return Config.DROP_GROUND_FALLBACK_Y
end

local function remove_owned_targets(ctx, player)
  if not player or not ctx or not ctx.arena or not ctx.arena.remove_tutorial_targets then
    return 0
  end
  local world = ctx._world
  local nIce, nDrop = ctx.arena:remove_tutorial_targets(
    player.userId,
    function(id)
      if world and world.remove_ice_block then
        world.remove_ice_block(id)
      end
    end,
    function(drop)
      if world and world.remove_world_drop then
        world.remove_world_drop(drop.id)
      end
    end
  )
  player._tutorialTarget = nil
  return (nIce or 0) + (nDrop or 0)
end

local function target_exists(ctx, player, target)
  if not target or not ctx or not ctx.arena then
    return false
  end
  if target.kind == "ice" then
    local blocks = ctx.arena:get_ice_view()
    local ice = blocks and blocks[target.id] or nil
    return ice ~= nil
      and (ice.hp or 0) > 0
      and ice.tutorialOwnerId ~= nil
      and tostring(ice.tutorialOwnerId) == tostring(player.userId)
  elseif target.kind == "drop" then
    local drops = ctx.arena:get_drop_view()
    local drop = drops and drops[target.id] or nil
    return drop ~= nil
      and drop.tutorialOwnerId ~= nil
      and tostring(drop.tutorialOwnerId) == tostring(player.userId)
  end
  return false
end

local function find_tutorial_spot(ctx, px, py, pz, kind)
  local distances
  if kind == "ice" then
    distances = {
      Config.TUTORIAL_ICE_DISTANCE or 4.2,
      (Config.TUTORIAL_ICE_DISTANCE or 4.2) + 0.6,
      (Config.TUTORIAL_ICE_DISTANCE or 4.2) + 1.2,
      (Config.TUTORIAL_ICE_DISTANCE or 4.2) + 1.8,
    }
  else
    distances = {
      Config.TUTORIAL_DROP_DISTANCE or 2.4,
      (Config.TUTORIAL_DROP_DISTANCE or 2.4) + 0.4,
      (Config.TUTORIAL_DROP_DISTANCE or 2.4) - 0.4,
      (Config.TUTORIAL_DROP_DISTANCE or 2.4) + 0.8,
    }
  end
  local pad = (kind == "ice") and 1.2 or 0.4
  local playerY = py or Config.SPAWN_DEFAULT_Y
  local platform = SpatialTopology.resolve_platform_id(px, playerY, pz)
  local iceBlocks = ctx.arena:get_ice_view()
  for di = 1, #distances do
    local dist = distances[di]
    for ai = 0, 15 do
      local ang = (ai / 16.0) * math.pi * 2.0
      local x = px + math.cos(ang) * dist
      local z = pz + math.sin(ang) * dist
      x, z = Geometry.clamp_to_safe_zone(x, z)
      local y = SpatialTopology.resolve_support_y(x, playerY, z, 0.2)
      if math.abs(y - playerY) <= Config.MAX_HEIGHT_DIFF
        and SpatialTopology.resolve_platform_id(x, y, z) == platform
        and SpatialTopology.is_point_supported(x, y, z, 0.2)
        and not SpatialTopology.is_point_blocked(x, y, z, pad)
        and SpatialTopology.is_combat_interaction_clear(
          px, playerY, pz, x, y, z, Config.MAX_HEIGHT_DIFF
        )
      then
        local overlap = false
        if kind == "ice" and iceBlocks then
          for _, block in pairs(iceBlocks) do
            if block.hp > 0 and math.abs((block.y or 0.0) - y) <= Config.MAX_HEIGHT_DIFF then
              local dx, dz = block.x - x, block.z - z
              if dx * dx + dz * dz < 2.6 * 2.6 then
                overlap = true
                break
              end
            end
          end
        end
        if not overlap then
          return x, y, z
        end
      end
    end
  end
  return nil
end

local function emit_drop_spawn_fx(ctx, drop)
  if not ctx or not ctx._net or not ctx._net.broadcast_fx or not drop then
    return
  end
  local ev = Protocol.build_fx_event(Protocol.FX_EVENT_TYPE.LOOT_DROP_SPAWN, {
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
    tutorialOwnerId = drop.tutorialOwnerId,
  })
  ctx._net.broadcast_fx(Protocol.pack_fx_batch({ ev }))
end

local function spawn_ice_target(ctx, player, now, x, y, z)
  local block = ctx.arena:spawn_tutorial_ice(player.userId, x, y, z, now)
  if not block then
    return nil
  end
  if ctx._world and ctx._world.upsert_ice_block then
    ctx._world.upsert_ice_block(
      block.id, block.kind, block.x, block.y, block.z,
      block.hp, block.maxHp, block.rewardKind, block.rewardId
    )
  end
  player._tutorialTarget = {
    kind = "ice",
    id = block.id,
    ownerUserId = player.userId,
    x = block.x,
    y = block.y,
    z = block.z,
    rewardKind = block.rewardKind,
    rewardId = block.rewardId,
    rewardType = block.rewardType,
  }
  return block
end

local function spawn_drop_target(ctx, player, now, x, y, z)
  local drop, evicted = ctx.arena:spawn_tutorial_drop(
    player.userId, x, y, z, now, resolve_ground_y_for_tutorial, ctx
  )
  if not drop then
    return nil
  end
  if evicted and ctx._world and ctx._world.remove_world_drop then
    ctx._world.remove_world_drop(evicted.id)
  end
  if ctx._world and ctx._world.upsert_world_drop then
    ctx._world.upsert_world_drop(drop)
  end
  emit_drop_spawn_fx(ctx, drop)
  player._tutorialTarget = {
    kind = "drop",
    id = drop.id,
    ownerUserId = player.userId,
    x = drop.x,
    y = drop.y,
    z = drop.z,
    rewardKind = drop.rewardKind,
    rewardId = drop.rewardId,
    rewardType = drop.rewardType,
  }
  return drop
end

local function target_from_drop(player, drop)
  if not drop then
    return nil
  end
  return {
    kind = "drop",
    id = drop.id,
    ownerUserId = player.userId,
    x = drop.x,
    y = drop.y,
    z = drop.z,
    rewardKind = drop.rewardKind,
    rewardId = drop.rewardId,
    rewardType = drop.rewardType,
  }
end

local function build_target_payload(ctx, player)
  if player and player._tutorialRelearn and player._tutorialRelearn.active then
    return nil
  end
  local target = player and player._tutorialTarget or nil
  if type(target) ~= "table" then
    return nil
  end
  local out = {
    kind = target.kind,
    id = target.id,
    ownerUserId = target.ownerUserId or (player and player.userId),
    x = target.x,
    y = target.y,
    z = target.z,
    rewardKind = target.rewardKind,
    rewardId = target.rewardId,
    rewardType = target.rewardType,
  }
  local px, _, pz = get_player_pos(ctx, player.userId)
  if px ~= nil and pz ~= nil then
    local dx = (target.x or 0.0) - px
    local dz = (target.z or 0.0) - pz
    local dist = math.sqrt(dx * dx + dz * dz)
    out.dx = dx
    out.dz = dz
    out.distance = dist
    out.angleDeg = math.deg(math.atan(dz, dx))
  end
  return out
end

local function ensure_target(ctx, player, now, opts)
  local state = player.tutorial
  if not TutorialState.is_active(state) or state.rewardClaimed or state.guaranteeEnded then
    if player._tutorialTarget then
      remove_owned_targets(ctx, player)
    end
    return false
  end
  local step = state.step
  local desired = nil
  if step == TutorialState.STEP.MOVE or step == TutorialState.STEP.BREAK_ICE then
    desired = "ice"
  elseif step == TutorialState.STEP.PICKUP or step == TutorialState.STEP.BLADE_COUNT then
    desired = "drop"
  end
  if desired == nil then
    if player._tutorialTarget then
      remove_owned_targets(ctx, player)
    end
    return false
  end
  if player._tutorialTargetStep ~= step then
    player._tutorialTargetStep = step
    player._tutorialRecoveryCount = 0
    player._tutorialSpawnedStep = nil
    local cur = player._tutorialTarget
    if not (cur and cur.kind == desired) then
      player._tutorialTarget = nil
    end
  end
  local target = player._tutorialTarget
  if target and target.kind == desired and target_exists(ctx, player, target) then
    player._tutorialSpawnedStep = step
    return true
  end
  local spawnedBefore = player._tutorialSpawnedStep == step
  if spawnedBefore then
    local count = player._tutorialRecoveryCount or 0
    if count >= (Config.TUTORIAL_MAX_TARGET_RECOVERIES or 2) then
      if player._tutorialTarget then
        remove_owned_targets(ctx, player)
      end
      return false
    end
    player._tutorialRecoveryCount = count + 1
  end
  remove_owned_targets(ctx, player)
  local px, py, pz = get_player_pos(ctx, player.userId)
  if px == nil or pz == nil then
    return false
  end
  local sx, sy, sz = find_tutorial_spot(ctx, px, py, pz, desired)
  if not sx then
    return false
  end
  local spawned
  if desired == "ice" then
    spawned = spawn_ice_target(ctx, player, now, sx, sy, sz)
  else
    spawned = spawn_drop_target(ctx, player, now, sx, sy, sz)
  end
  if not spawned then
    return false
  end
  player._tutorialSpawnedStep = step
  if not (opts and opts.silent) then
    Tutorial.notify(ctx, player, now, { event = "target_updated" })
  end
  return true
end

function Tutorial.init_on_join(player, savedTutorial, permStats, loadOk, now)
  local state = TutorialState.resolve_for_player(savedTutorial, permStats, loadOk)
  player.tutorial = state
  player.tutorialDirty = (loadOk ~= false and savedTutorial == nil)
  player._tutorialBaseBladeCount = Config.BASE_BLADE_COUNT + ((permStats and permStats.cnt) or 0)
  player._tutorialLastClockAt = now
  player._tutorialLastX = nil
  player._tutorialLastZ = nil
  player._tutorialMoveDist = 0.0
  player._tutorialTarget = nil
  player._tutorialTargetStep = nil
  player._tutorialSpawnedStep = nil
  player._tutorialRecoveryCount = 0
  player._tutorialRelearn = nil
  return state
end

function Tutorial.on_spawn(ctx, player, now, _sx, _sy, _sz)
  if not is_real_player(player) or not player.tutorial then
    return
  end
  remove_owned_targets(ctx, player)
  player._tutorialTarget = nil
  player._tutorialTargetStep = nil
  player._tutorialSpawnedStep = nil
  player._tutorialRecoveryCount = 0
  if not TutorialState.is_active(player.tutorial) then
    return
  end
  ensure_target(ctx, player, now, { silent = true })
end

function Tutorial.on_leave(ctx, player, _now)
  if not is_real_player(player) then
    return
  end
  remove_owned_targets(ctx, player)
  player._tutorialTarget = nil
  player._tutorialTargetStep = nil
  player._tutorialSpawnedStep = nil
  player._tutorialRecoveryCount = 0
  player._tutorialRelearn = nil
end

function Tutorial.prepare_spawn_protection(player, now)
  if not is_real_player(player) then
    return nil
  end
  local state = player.tutorial
  if not TutorialState.is_active(state) then
    return nil
  end
  player._tutorialLastClockAt = now
  player._tutorialLastX = nil
  player._tutorialLastZ = nil
  player._tutorialMoveDist = 0.0
  return math.max(0.0, state.protectionRemain or 0.0)
end

function Tutorial.set_last_position(player, x, z)
  if not player then
    return
  end
  player._tutorialLastX = x
  player._tutorialLastZ = z
  player._tutorialMoveDist = 0.0
end

function Tutorial.on_ice_broken(ctx, ice, hit, drop, now)
  if not ice or not hit then
    return
  end
  local player = ctx.players and ctx.players[hit.userId]
  if not is_real_player(player) or not player.tutorial then
    return
  end
  local relearn = player._tutorialRelearn
  if relearn and relearn.active then
    local nextStep = nil
    if relearn.step == TutorialState.STEP.BREAK_ICE then
      nextStep = TutorialState.STEP.PICKUP
    elseif relearn.step == TutorialState.STEP.MOVE then
      nextStep = TutorialState.STEP.BREAK_ICE
    end
    if nextStep then
      relearn.step = nextStep
      Tutorial.notify(ctx, player, now, {
        event = "relearn_step",
        completedStep = TutorialState.STEP.BREAK_ICE,
        nextStep = nextStep,
        feedback = "破冰成功，继续下一步！",
        feedbackUntil = now + 1.2,
      })
    end
    return
  end
  if not ice.tutorialOwnerId then
    return
  end
  if tostring(hit.userId) ~= tostring(ice.tutorialOwnerId) then
    return
  end
  local state = player.tutorial
  if not TutorialState.is_active(state) or state.rewardClaimed or state.guaranteeEnded then
    return
  end
  if state.step == TutorialState.STEP.MOVE then
    state.step = TutorialState.STEP.BREAK_ICE
  end
  if state.step ~= TutorialState.STEP.BREAK_ICE then
    return
  end
  state.step = TutorialState.STEP.PICKUP
  mark_tutorial_dirty(ctx, player)
  player._tutorialTarget = target_from_drop(player, drop)
  player._tutorialTargetStep = TutorialState.STEP.PICKUP
  player._tutorialSpawnedStep = TutorialState.STEP.PICKUP
  player._tutorialRecoveryCount = 0
  Tutorial.notify(ctx, player, now, {
    event = "step_completed",
    completedStep = TutorialState.STEP.BREAK_ICE,
    nextStep = TutorialState.STEP.PICKUP,
    feedback = "教学冰块击碎！",
    feedbackUntil = now + 1.8,
  })
end

local function should_handle_drop_pickup(picker, drop)
  if not is_real_player(picker) or not picker.tutorial or not drop then
    return false
  end
  local relearn = picker._tutorialRelearn
  if relearn and relearn.active then
    return true
  end
  local state = picker.tutorial
  return TutorialState.is_active(state) and not state.rewardClaimed and not state.guaranteeEnded
end

function Tutorial.needs_drop_pickup(picker, drop)
  return should_handle_drop_pickup(picker, drop)
end

function Tutorial.on_drop_pickup(ctx, picker, drop, info, now)
  if not should_handle_drop_pickup(picker, drop) then
    return
  end
  local data = type(info) == "table" and info or {}
  local beforeCount = data.bladeCountBefore or 0
  local afterCount = data.bladeCountAfter or 0
  local increased = afterCount > beforeCount
  local bladeChange = data.bladeChange
  if bladeChange == nil then
    bladeChange = increased and "new_blade" or "none"
  end
  local relearn = picker._tutorialRelearn
  if relearn and relearn.active then
    local capped = (picker.stats and picker.stats.bladeCount or afterCount) >= Config.MAX_BLADE_COUNT
    local nextStep = nil
    if relearn.step == TutorialState.STEP.PICKUP then
      nextStep = (increased or capped) and TutorialState.STEP.COMBAT or TutorialState.STEP.BLADE_COUNT
    elseif relearn.step == TutorialState.STEP.BLADE_COUNT and (increased or capped) then
      nextStep = TutorialState.STEP.COMBAT
    end
    if nextStep then
      relearn.step = nextStep
      Tutorial.notify(ctx, picker, now, {
        event = "relearn_step",
        nextStep = nextStep,
        bladeChange = bladeChange,
        feedback = capped and "刀数已达上限，继续交战！" or TutorialState.hint_for(nextStep),
      })
    end
    return
  end
  local state = picker.tutorial
  if not TutorialState.is_active(state) or state.rewardClaimed or state.guaranteeEnded then
    return
  end
  local isTutorialDrop = drop.tutorialOwnerId ~= nil
    and tostring(drop.tutorialOwnerId) == tostring(picker.userId)

  if isTutorialDrop then
    remove_owned_targets(ctx, picker)
    picker._tutorialTarget = nil
    picker._tutorialTargetStep = nil
    picker._tutorialSpawnedStep = nil
    state.rewardClaimed = true
    state.guaranteeEnded = true
    local completedSteps = {}
    local step = state.step
    if step == TutorialState.STEP.PICKUP then
      state.step = TutorialState.STEP.BLADE_COUNT
      mark_tutorial_dirty(ctx, picker)
      completedSteps[#completedSteps + 1] = TutorialState.STEP.PICKUP
      Tutorial.notify(ctx, picker, now, {
        event = "step_completed",
        completedStep = TutorialState.STEP.PICKUP,
        nextStep = TutorialState.STEP.BLADE_COUNT,
        completedSteps = { TutorialState.STEP.PICKUP },
        bladeChange = bladeChange,
        feedback = "拾取成功！",
        feedbackUntil = now + 1.2,
      })
      step = TutorialState.STEP.BLADE_COUNT
    end
    if step == TutorialState.STEP.BLADE_COUNT then
      completedSteps[#completedSteps + 1] = TutorialState.STEP.BLADE_COUNT
    elseif step ~= TutorialState.STEP.PICKUP then
      completedSteps[#completedSteps + 1] = step
      completedSteps[#completedSteps + 1] = TutorialState.STEP.BLADE_COUNT
    end
    state.step = TutorialState.STEP.COMBAT
    mark_tutorial_dirty(ctx, picker)
    local feedback = increased and "刀数上限提升！" or "刀数已达上限，继续交战！"
    Tutorial.notify(ctx, picker, now, {
      event = "step_completed",
      completedStep = TutorialState.STEP.BLADE_COUNT,
      nextStep = TutorialState.STEP.COMBAT,
      completedSteps = completedSteps,
      bladeChange = bladeChange,
      feedback = feedback,
      feedbackUntil = now + 2.0,
    })
    return
  end

  if increased then
    local oldStep = state.step
    state.guaranteeEnded = true
    remove_owned_targets(ctx, picker)
    picker._tutorialTarget = nil
    picker._tutorialTargetStep = nil
    picker._tutorialSpawnedStep = nil
    local feedback = "已提前提升刀数上限，继续交战！"
    if oldStep == TutorialState.STEP.COMBAT then
      mark_tutorial_dirty(ctx, picker)
      Tutorial.notify(ctx, picker, now, {
        event = "guarantee_ended",
        bladeChange = bladeChange,
        feedback = feedback,
        feedbackUntil = now + 2.0,
      })
      return
    end
    state.step = TutorialState.STEP.COMBAT
    mark_tutorial_dirty(ctx, picker)
    Tutorial.notify(ctx, picker, now, {
      event = "step_completed",
      completedStep = oldStep,
      nextStep = TutorialState.STEP.COMBAT,
      completedSteps = { oldStep, TutorialState.STEP.BLADE_COUNT },
      bladeChange = bladeChange,
      feedback = feedback,
      feedbackUntil = now + 2.0,
    })
    return
  end

  if state.step == TutorialState.STEP.PICKUP then
    state.step = TutorialState.STEP.BLADE_COUNT
    mark_tutorial_dirty(ctx, picker)
    Tutorial.notify(ctx, picker, now, {
      event = "step_completed",
      completedStep = TutorialState.STEP.PICKUP,
      nextStep = TutorialState.STEP.BLADE_COUNT,
      completedSteps = { TutorialState.STEP.PICKUP },
      bladeChange = bladeChange,
      feedback = "拾取完成！",
      feedbackUntil = now + 1.8,
    })
  end
end

function Tutorial.on_stats_changed(ctx, player, now)
  if not is_real_player(player) or not player.tutorial or not player.stats then
    return
  end
  local relearn = player._tutorialRelearn
  if relearn and relearn.active then
    local base = player._tutorialBaseBladeCount or Config.BASE_BLADE_COUNT
    local capped = player.stats.bladeCount >= Config.MAX_BLADE_COUNT
    if relearn.step == TutorialState.STEP.BLADE_COUNT and (player.stats.bladeCount > base or capped) then
      relearn.step = TutorialState.STEP.COMBAT
      Tutorial.notify(ctx, player, now, {
        event = "relearn_step",
        nextStep = TutorialState.STEP.COMBAT,
        feedback = capped and "刀数已达上限，继续交战！" or TutorialState.hint_for(TutorialState.STEP.COMBAT),
      })
    end
    return
  end
  local state = player.tutorial
  if not TutorialState.is_active(state) or state.rewardClaimed or state.guaranteeEnded then
    return
  end
  local count = player.stats.bladeCount or 0
  local base = player._tutorialBaseBladeCount or Config.BASE_BLADE_COUNT
  local capped = count >= Config.MAX_BLADE_COUNT
  local increased = count > base
  if not capped and not increased then
    return
  end
  local oldStep = state.step
  state.guaranteeEnded = true
  remove_owned_targets(ctx, player)
  local feedback = capped and "刀数已达上限，继续交战！" or "已提前提升刀数上限，继续交战！"
  player._tutorialTarget = nil
  player._tutorialTargetStep = nil
  player._tutorialSpawnedStep = nil
  if oldStep == TutorialState.STEP.COMBAT then
    mark_tutorial_dirty(ctx, player)
    Tutorial.notify(ctx, player, now, {
      event = "guarantee_ended",
      feedback = feedback,
      feedbackUntil = now + 2.0,
    })
    return
  end
  state.step = TutorialState.STEP.COMBAT
  mark_tutorial_dirty(ctx, player)
  Tutorial.notify(ctx, player, now, {
    event = "step_completed",
    completedStep = oldStep,
    nextStep = TutorialState.STEP.COMBAT,
    completedSteps = { oldStep, TutorialState.STEP.PICKUP, TutorialState.STEP.BLADE_COUNT },
    feedback = feedback,
    feedbackUntil = now + 2.0,
  })
end

function Tutorial.complete_combat(ctx, player, now, feedback)
  if not is_real_player(player) or not player.tutorial then
    return false
  end
  local state = player.tutorial
  if not TutorialState.is_active(state) or state.step ~= TutorialState.STEP.COMBAT then
    return false
  end
  state.status = TutorialState.STATUS.COMPLETED
  state.step = TutorialState.STEP.DONE
  state.protectionRemain = 0.0
  state.guaranteeEnded = true
  remove_owned_targets(ctx, player)
  mark_tutorial_dirty(ctx, player)
  SyncBroadcast.send_hud(ctx, player, now)
  Tutorial.notify(ctx, player, now, {
    event = "tutorial_completed",
    completedStep = TutorialState.STEP.COMBAT,
    nextStep = TutorialState.STEP.DONE,
    feedback = feedback or "教学完成！",
    feedbackUntil = now + 2.4,
  })
  return true
end

function Tutorial.on_protection_cleared(ctx, player, now)
  if not is_real_player(player) or not player.tutorial then
    return
  end
  player.tutorial.protectionRemain = 0.0
  mark_tutorial_dirty(ctx, player)
  Tutorial.notify(ctx, player, now, {
    event = "protection_cleared",
    protectionRemain = 0.0,
  })
end

function Tutorial.on_blade_damage(ctx, attackerId, victimId, damage, now)
  if type(damage) ~= "number" or damage <= 0.0 or attackerId == nil or attackerId == victimId then
    return false
  end
  local player = ctx.players and ctx.players[attackerId] or nil
  local victim = ctx.players and ctx.players[victimId] or nil
  if not is_valid_tutorial_victim(victim) or not is_real_player(player) or not player.tutorial then
    return false
  end
  local relearn = player._tutorialRelearn
  if relearn and relearn.active then
    if relearn.step ~= TutorialState.STEP.COMBAT or not StateMatrix.can_attack_others(player, now) then
      return false
    end
    player._tutorialRelearn = nil
    local state = player.tutorial
    Tutorial.notify(ctx, player, now, {
      event = "relearn_completed",
      hintOnly = true,
      active = false,
      canSkip = false,
      step = state.step,
      protectionRemain = 0.0,
      feedback = "重学提示完成：已用旋转的刀击中对手！",
      feedbackUntil = now + 2.4,
    })
    return true
  end
  local state = player.tutorial
  if not TutorialState.is_active(state) or state.step ~= TutorialState.STEP.COMBAT then
    return false
  end
  if not StateMatrix.can_attack_others(player, now) then
    return false
  end
  return Tutorial.complete_combat(ctx, player, now)
end

local function consume_protection(player, now)
  local state = player.tutorial
  local last = player._tutorialLastClockAt
  player._tutorialLastClockAt = now
  if not TutorialState.is_active(state) then
    return false, false
  end
  local before = state.protectionRemain or 0.0
  if before <= 0.0 or type(last) ~= "number" or now <= last then
    return false, false
  end
  local elapsed = now - last
  local after = math.max(0.0, before - elapsed)
  if after <= 1e-9 then
    after = 0.0
  end
  state.protectionRemain = after
  return after <= 0.0, after ~= before
end

local function has_blade_add_experience(player)
  local state = player and player.tutorial or nil
  if not state or state.status == TutorialState.STATUS.UNAVAILABLE then
    return false
  end
  if TutorialState.is_active(state) and (state.protectionRemain or 0.0) > 0.0 then
    return false
  end
  if not TutorialState.is_active(state) then
    local baseCount = player._tutorialBaseBladeCount or Config.BASE_BLADE_COUNT
    local bladeCount = player.stats and player.stats.bladeCount or 0
    return bladeCount > baseCount
  end
  return TutorialState.step_index(state.step) >= TutorialState.STEP_INDEX[TutorialState.STEP.COMBAT]
end

local function can_show_skill_hint(player, skillId, now)
  local ok = BladeSkillMath.can_cast(player, skillId, now)
  return ok == true
end

local function total_alive_durability(player)
  local total = 0
  local count = player and player.stats and player.stats.bladeCount or 0
  for i = 1, count do
    local dur = player.blades and player.blades[i] or 0
    if dur > 0 then
      total = total + dur
    end
  end
  return total
end

local function is_expand_candidate(player, px, py, pz, normalReach, expandedReach, uid, other, ox, oy, oz, now)
  if uid == player.userId or other.state ~= Config.PLAYER_STATE.ALIVE or not other.stats then
    return false
  end
  if ox == nil or oz == nil or math.abs((oy or py) - py) > Config.MAX_HEIGHT_DIFF then
    return false
  end
  if StateMatrix.is_protected(other, now) or StateMatrix.is_invulnerable(other, now) then
    return false
  end
  local otherBody = other.stats.bodyRadius or Config.BODY_RADIUS
  local dx, dz = ox - px, oz - pz
  local dist = math.sqrt(dx * dx + dz * dz)
  return dist > normalReach + otherBody + 1e-6 and dist <= expandedReach + otherBody + 1e-6
end

local function is_defense_candidate(player, px, py, pz, normalReach, ownDurability, uid, other, ox, oy, oz, now)
  if uid == player.userId or other.state ~= Config.PLAYER_STATE.ALIVE or not other.stats then
    return false
  end
  if ox == nil or oz == nil or math.abs((oy or py) - py) > Config.MAX_HEIGHT_DIFF then
    return false
  end
  if StateMatrix.is_protected(other, now) or StateMatrix.is_invulnerable(other, now) then
    return false
  end
  if BladeSkillMath.count_alive_blades(other) <= 0 then
    return false
  end
  local otherBody = other.stats.bodyRadius or Config.BODY_RADIUS
  local dx, dz = ox - px, oz - pz
  local dist = math.sqrt(dx * dx + dz * dz)
  if dist <= normalReach + otherBody + Config.TUTORIAL_DEFENSE_CLOSE_MARGIN + 1e-6 then
    return true
  end
  return dist <= normalReach + otherBody + Config.TUTORIAL_DEFENSE_DURABILITY_MARGIN + 1e-6
    and ownDurability > 0 and total_alive_durability(other) > ownDurability
end

local function scan_skill_situations(ctx, player, now, wantExpand, wantDefense)
  local expandFound, defenseFound = false, false
  local px, py, pz = get_player_pos(ctx, player.userId)
  local stats = player.stats
  if px == nil or pz == nil or not stats then
    return false, false
  end
  local ownBody = stats.bodyRadius or Config.BODY_RADIUS
  local baseLen = stats.baseBladeLength or stats.bladeLength or Config.BASE_BLADE_LENGTH
  local normalReach = ownBody + baseLen
  local expandedReach = normalReach + Config.BLADE_EXPAND_BONUS_LENGTH
  local ownDurability = wantDefense and total_alive_durability(player) or 0
  for uid, other in pairs(ctx.players or {}) do
    if uid ~= player.userId and other.state == Config.PLAYER_STATE.ALIVE then
      local ox, oy, oz = get_player_pos(ctx, uid)
      if wantExpand and not expandFound then
        expandFound = is_expand_candidate(
          player, px, py, pz, normalReach, expandedReach, uid, other, ox, oy, oz, now
        )
      end
      if wantDefense and not defenseFound then
        defenseFound = is_defense_candidate(
          player, px, py, pz, normalReach, ownDurability, uid, other, ox, oy, oz, now
        )
      end
      if (not wantExpand or expandFound) and (not wantDefense or defenseFound) then
        return expandFound, defenseFound
      end
    end
  end
  return expandFound, defenseFound
end

local function step_skill_hint(ctx, player, now)
  local state = player.tutorial
  local prev = player._skillHint
  local prevKind = type(prev) == "table" and prev.kind or nil
  local expandShown = state.hintExpandShown == true
  local defenseShown = state.hintDefenseShown == true
  local prevKeepable = false
  if prevKind ~= nil then
    local prevSkillId = prevKind == TutorialState.SKILL_HINT.EXPAND
      and Config.BLADE_SKILL.EXPAND or Config.BLADE_SKILL.DEFENSE
    local prevShown = prevKind == TutorialState.SKILL_HINT.EXPAND and expandShown or defenseShown
    prevKeepable = prevShown and can_show_skill_hint(player, prevSkillId, now)
  end

  local needExpand = not expandShown
  local needDefense = not defenseShown
  local canDiscover = has_blade_add_experience(player)
  local allowExpand = canDiscover and needExpand and can_show_skill_hint(player, Config.BLADE_SKILL.EXPAND, now)
  local allowDefense = canDiscover and needDefense and can_show_skill_hint(player, Config.BLADE_SKILL.DEFENSE, now)
  local wantExpand = (prevKeepable and prevKind == TutorialState.SKILL_HINT.EXPAND) or allowExpand == true
  local wantDefense = (prevKeepable and prevKind == TutorialState.SKILL_HINT.DEFENSE) or allowDefense == true

  local expandReady, defenseReady = false, false
  if wantExpand or wantDefense then
    expandReady, defenseReady = scan_skill_situations(ctx, player, now, wantExpand, wantDefense)
  end
  if prevKeepable then
    local stillValid
    if prevKind == TutorialState.SKILL_HINT.EXPAND then
      stillValid = expandReady
    else
      stillValid = defenseReady
    end
    if stillValid then
      return
    end
  end

  local nextKind = nil
  if defenseReady and allowDefense then
    nextKind = TutorialState.SKILL_HINT.DEFENSE
  elseif expandReady and allowExpand then
    nextKind = TutorialState.SKILL_HINT.EXPAND
  end
  if nextKind == prevKind then
    return
  end
  if nextKind == nil then
    player._skillHint = nil
  else
    local isDefense = nextKind == TutorialState.SKILL_HINT.DEFENSE
    if isDefense then
      state.hintDefenseShown = true
    else
      state.hintExpandShown = true
    end
    mark_tutorial_dirty(ctx, player)
    player._skillHint = {
      kind = nextKind,
      skillId = isDefense and Config.BLADE_SKILL.DEFENSE or Config.BLADE_SKILL.EXPAND,
      key = TutorialState.SKILL_HINT_KEY[nextKind],
      text = TutorialState.SKILL_HINT_TEXT[nextKind],
    }
  end
  Tutorial.notify(ctx, player, now, {
    event = nextKind == nil and "skill_hint_cleared" or "skill_hint",
  })
end

mark_tutorial_dirty = function(ctx, player)
  player.tutorialDirty = true
  if ctx.economy and ctx.economy.mark_dirty then
    ctx.economy:mark_dirty(player)
  end
end

local function has_reached_move_distance(player, ctx)
  local world = ctx._world
  local getPos = world.get_player_xyz or world.get_player_position
  if not getPos then
    return false
  end
  local px, _, pz = getPos(player.userId)
  if type(px) ~= "number" or type(pz) ~= "number" then
    return false
  end
  local lastX = player._tutorialLastX
  local lastZ = player._tutorialLastZ
  if type(lastX) ~= "number" or type(lastZ) ~= "number" then
    player._tutorialLastX = px
    player._tutorialLastZ = pz
    return false
  end
  local dx = px - lastX
  local dz = pz - lastZ
  local distSq = dx * dx + dz * dz
  player._tutorialLastX = px
  player._tutorialLastZ = pz
  local maxDisp = Config.BLADE_CLASH_MAX_TICK_DISP or 2.0
  if distSq > maxDisp * maxDisp then
    player._tutorialMoveDist = 0.0
    return false
  end
  if distSq <= 0.0 then
    return false
  end
  local moved = (player._tutorialMoveDist or 0.0) + math.sqrt(distSq)
  local need = Config.TUTORIAL_MOVE_DISTANCE or TutorialState.MOVE_DISTANCE
  if moved < need then
    player._tutorialMoveDist = moved
    return false
  end
  player._tutorialMoveDist = 0.0
  return true
end

local function check_move_step(ctx, player, state, now)
  if state.step ~= TutorialState.STEP.MOVE or not has_reached_move_distance(player, ctx) then
    return false
  end
  local completedStep = state.step
  local nextStep = TutorialState.next_step(completedStep)
  state.step = nextStep
  mark_tutorial_dirty(ctx, player)
  Tutorial.notify(ctx, player, now, {
    event = "step_completed",
    completedStep = completedStep,
    nextStep = nextStep,
    feedback = "移动完成！",
    feedbackUntil = now + 1.6,
  })
  return true
end

local function check_relearn_move_step(ctx, player, relearn, now)
  if relearn.step ~= TutorialState.STEP.MOVE or not has_reached_move_distance(player, ctx) then
    return false
  end
  relearn.step = TutorialState.STEP.BREAK_ICE
  Tutorial.notify(ctx, player, now, {
    event = "relearn_step",
    completedStep = TutorialState.STEP.MOVE,
    nextStep = TutorialState.STEP.BREAK_ICE,
    feedback = "移动完成！",
    feedbackUntil = now + 1.6,
  })
  return true
end

function Tutorial.step_tick(ctx, now)
  for _, player in pairs(ctx.players or {}) do
    if is_real_player(player) and player.tutorial then
      if player._tutorialStorageMerged then
        player._tutorialStorageMerged = nil
        remove_owned_targets(ctx, player)
        player._tutorialTargetStep = nil
        player._tutorialSpawnedStep = nil
        player._tutorialRecoveryCount = 0
        Tutorial.notify(ctx, player, now, { event = "storage_merged" })
      end
      local state = player.tutorial
      if TutorialState.is_active(state) then
        if player.state == Config.PLAYER_STATE.ALIVE then
          local expired, changed = consume_protection(player, now)
          if changed then
            mark_tutorial_dirty(ctx, player)
          end
          if expired then
            Tutorial.notify(ctx, player, now, { event = "protection_expired" })
          end
          check_move_step(ctx, player, state, now)
          Tutorial.on_stats_changed(ctx, player, now)
          ensure_target(ctx, player, now)
        else
          player._tutorialLastClockAt = nil
        end
      end
      local relearn = player._tutorialRelearn
      if relearn and relearn.active and player.state == Config.PLAYER_STATE.ALIVE then
        check_relearn_move_step(ctx, player, relearn, now)
      end
      step_skill_hint(ctx, player, now)
    end
  end
end

function Tutorial.on_intent(ctx, player, kind, now)
  if kind == Config.INTENT_KIND.RELEARN_TUTORIAL then
    local state = player.tutorial
    if state then
      state.hintExpandShown = false
      state.hintDefenseShown = false
    end
    player._skillHint = nil
    local relearnActive = TutorialState.is_finished(state)
    local startStep = state and state.step or TutorialState.STEP.COMBAT
    if startStep == TutorialState.STEP.DONE then
      startStep = TutorialState.STEP.COMBAT
    elseif TutorialState.step_index(startStep) > TutorialState.STEP_INDEX[TutorialState.STEP.COMBAT] then
      startStep = TutorialState.STEP.MOVE
    end
    player._tutorialRelearn = relearnActive and { active = true, step = startStep } or nil
    player._tutorialLastX = nil
    player._tutorialLastZ = nil
    player._tutorialMoveDist = 0.0
    Tutorial.notify(ctx, player, now, {
      event = "relearn_hint",
      hintOnly = true,
      active = relearnActive,
      canSkip = relearnActive,
      step = relearnActive and startStep or (state and state.step),
      protectionRemain = 0.0,
      hint = TutorialState.hint_for(relearnActive and startStep or TutorialState.STEP.COMBAT),
      feedback = "重学提示已开启，可随时点跳过关闭。",
      feedbackUntil = now + 2.4,
    })
    return {
      handled = true,
      ok = true,
      hintOnly = true,
      reason = "hint_only",
      status = state and state.status or nil,
      step = state and state.step or nil,
    }
  end
  if kind == Config.INTENT_KIND.SKIP_TUTORIAL then
    local state = player.tutorial
    local relearn = player and player._tutorialRelearn or nil
    if relearn and relearn.active then
      player._tutorialRelearn = nil
      Tutorial.notify(ctx, player, now, {
        event = "relearn_closed",
        hintOnly = true,
        active = false,
        canSkip = false,
        step = state and state.step or TutorialState.STEP.DONE,
        protectionRemain = 0.0,
        feedback = "已关闭重学提示",
        feedbackUntil = now + 1.6,
      })
      return { handled = true, ok = true, hintOnly = true, reason = "relearn_closed" }
    end
    if not TutorialState.is_active(state) then
      return { handled = true, ok = false, reason = "not_active" }
    end
    state.status = TutorialState.STATUS.SKIPPED
    state.protectionRemain = 0.0
    state.guaranteeEnded = true
    remove_owned_targets(ctx, player)
    mark_tutorial_dirty(ctx, player)
    if player.state == Config.PLAYER_STATE.ALIVE then
      local bornAt = player.lifeStartedAt or now
      local normalEnd = bornAt + Config.spawn_protected_duration(player)
      local currentEnd = player.protectedEnd or 0.0
      local itemEnd = player.teleportProtectedEnd or 0.0
      if itemEnd <= now then
        itemEnd = 0.0
      end
      player.protectedEnd = math.max(math.min(currentEnd, normalEnd), itemEnd, 0.0)
      SyncBroadcast.sync_player(ctx, player, now)
      SyncBroadcast.send_hud(ctx, player, now)
    end
    Tutorial.notify(ctx, player, now, {
      event = "skipped",
      feedback = "已跳过教学",
      feedbackUntil = now + 1.6,
    })
    return { handled = true, ok = true, status = TutorialState.STATUS.SKIPPED, step = state.step }
  end
  return { handled = false, used = false, reason = "unknown_intent" }
end

function Tutorial.notify(ctx, player, now, extra)
  if not is_real_player(player) or not player.tutorial then
    return
  end
  local sendUi = ctx._net and ctx._net.send_ui
  if not sendUi then
    return
  end
  local opts = {}
  if type(extra) == "table" then
    for k, v in pairs(extra) do
      opts[k] = v
    end
  end
  opts.target = build_target_payload(ctx, player)
  if opts.skillHint == nil then
    opts.skillHint = player._skillHint
  end
  local relearn = player._tutorialRelearn
  if relearn and relearn.active then
    opts.hintOnly = true
    opts.active = true
    opts.canSkip = true
    opts.step = relearn.step
    opts.protectionRemain = 0.0
    opts.hint = TutorialState.hint_for(relearn.step)
    opts.target = nil
  end
  sendUi(player.userId, Protocol.build_tutorial_payload(player.tutorial, now, opts))
end

return Tutorial
