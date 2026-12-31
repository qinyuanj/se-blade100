local Kernel = require("common.kernel.api")
local Config = Kernel.Config
local TutorialState = Kernel.TutorialState
local Protocol = require("common.protocol.api").Protocol
local SyncBroadcast = require("server.app.sync_broadcast")

local Tutorial = {}

local function is_real_player(player)
  if not player or player.isBot or player.isDummy then
    return false
  end
  return not Config.is_virtual_user_id(player.userId)
end

function Tutorial.init_on_join(player, savedTutorial, permStats, loadOk, now)
  local state = TutorialState.resolve_for_player(savedTutorial, permStats, loadOk)
  player.tutorial = state
  player.tutorialDirty = (loadOk ~= false and savedTutorial == nil)
  player._tutorialLastClockAt = now
  player._tutorialLastX = nil
  player._tutorialLastZ = nil
  player._tutorialMoveDist = 0.0
  return state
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

local function mark_tutorial_dirty(ctx, player)
  player.tutorialDirty = true
  if ctx.economy and ctx.economy.mark_dirty then
    ctx.economy:mark_dirty(player)
  end
end

local function check_move_step(ctx, player, state, now)
  if state.step ~= TutorialState.STEP.MOVE then
    return false
  end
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

function Tutorial.step_tick(ctx, now)
  for _, player in pairs(ctx.players or {}) do
    if is_real_player(player) and player.tutorial then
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
        else
          player._tutorialLastClockAt = nil
        end
      end
    end
  end
end

function Tutorial.on_intent(ctx, player, kind, now)
  if kind == Config.INTENT_KIND.RELEARN_TUTORIAL then
    local state = player.tutorial
    Tutorial.notify(ctx, player, now, {
      event = "relearn_hint",
      hintOnly = true,
      feedback = "当前版本重学仅提供提示，请按提示操作",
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
    if not TutorialState.is_active(state) then
      return { handled = true, ok = false, reason = "not_active" }
    end
    state.status = TutorialState.STATUS.SKIPPED
    state.protectionRemain = 0.0
    mark_tutorial_dirty(ctx, player)
    if player.state == Config.PLAYER_STATE.ALIVE then
      local normal = Config.spawn_protected_duration(player)
      player.protectedEnd = now + normal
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
  sendUi(player.userId, Protocol.build_tutorial_payload(player.tutorial, now, extra))
end

return Tutorial
