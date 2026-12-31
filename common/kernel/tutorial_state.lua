local Config = require("common.kernel.config")

local TutorialState = {}

TutorialState.MAX_PROTECTION_SECONDS = Config.TUTORIAL_PROTECTION_SECONDS
TutorialState.MOVE_DISTANCE = Config.TUTORIAL_MOVE_DISTANCE

TutorialState.STATUS = {
  ACTIVE = "active",
  COMPLETED = "completed",
  SKIPPED = "skipped",
  UNAVAILABLE = "unavailable",
}

TutorialState.STEP = {
  MOVE = "move",
  BREAK_ICE = "break_ice",
  PICKUP = "pickup",
  BLADE_COUNT = "blade_count",
  COMBAT = "combat",
  DONE = "done",
}

TutorialState.STEP_ORDER = {
  TutorialState.STEP.MOVE,
  TutorialState.STEP.BREAK_ICE,
  TutorialState.STEP.PICKUP,
  TutorialState.STEP.BLADE_COUNT,
  TutorialState.STEP.COMBAT,
}

TutorialState.STEP_INDEX = {
  [TutorialState.STEP.MOVE] = 1,
  [TutorialState.STEP.BREAK_ICE] = 2,
  [TutorialState.STEP.PICKUP] = 3,
  [TutorialState.STEP.BLADE_COUNT] = 4,
  [TutorialState.STEP.COMBAT] = 5,
  [TutorialState.STEP.DONE] = #TutorialState.STEP_ORDER + 1,
}

TutorialState.HINTS = {
  [TutorialState.STEP.MOVE] = "拖动摇杆，靠近冰块",
  [TutorialState.STEP.BREAK_ICE] = "让旋转的刀碰到冰块！",
  [TutorialState.STEP.PICKUP] = "碰到掉落物就能拾取",
  [TutorialState.STEP.BLADE_COUNT] = "捡起刀数上限强化，多一把刀！",
  [TutorialState.STEP.COMBAT] = "用旋转的刀击中对手！",
  [TutorialState.STEP.DONE] = "教学完成！",
}
TutorialState.COMBAT_ENGAGE_HINT = "保护结束，开始交战！"

TutorialState.SKILL_HINT = {
  EXPAND = "expand",
  DEFENSE = "defense",
}

TutorialState.SKILL_HINT_TEXT = {
  [TutorialState.SKILL_HINT.EXPAND] = "点扩张或按 Q，攻击更远的敌人！",
  [TutorialState.SKILL_HINT.DEFENSE] = "点收刀或按 R，减少拼刀损耗！",
}

TutorialState.SKILL_HINT_KEY = {
  [TutorialState.SKILL_HINT.EXPAND] = "Q",
  [TutorialState.SKILL_HINT.DEFENSE] = "R",
}

local VALID_STATUS = {
  active = true,
  completed = true,
  skipped = true,
  unavailable = true,
}

local VALID_STEP = {
  move = true,
  break_ice = true,
  pickup = true,
  blade_count = true,
  combat = true,
  done = true,
}

local PERM_KEYS = { "lv", "cnt", "spd", "len", "move", "hp" }

local function is_finite_number(value)
  return type(value) == "number" and value == value and value > -math.huge and value < math.huge
end

local function clamp(value, minValue, maxValue)
  if value < minValue then
    return minValue
  end
  if value > maxValue then
    return maxValue
  end
  return value
end

function TutorialState.default_state()
  return {
    status = TutorialState.STATUS.ACTIVE,
    step = TutorialState.STEP.MOVE,
    protectionRemain = TutorialState.MAX_PROTECTION_SECONDS,
    rewardClaimed = false,
    guaranteeEnded = false,
    hintExpandShown = false,
    hintDefenseShown = false,
  }
end

function TutorialState.has_perm_upgrade(permStats)
  if type(permStats) ~= "table" then
    return false
  end
  for i = 1, #PERM_KEYS do
    local value = permStats[PERM_KEYS[i]]
    if type(value) == "number" and value > 0 then
      return true
    end
  end
  return false
end

function TutorialState.sanitize(raw)
  if type(raw) ~= "table" then
    return nil
  end
  local status = raw.status
  if not VALID_STATUS[status] then
    if raw.completed == true then
      status = TutorialState.STATUS.COMPLETED
    elseif raw.skipped == true then
      status = TutorialState.STATUS.SKIPPED
    else
      status = TutorialState.STATUS.ACTIVE
    end
  end
  local step = raw.step
  if not VALID_STEP[step] then
    step = TutorialState.STEP.MOVE
  end
  if status == TutorialState.STATUS.COMPLETED then
    step = TutorialState.STEP.DONE
  end
  local remain = raw.protectionRemain
  if not is_finite_number(remain) then
    remain = 0.0
  end
  remain = clamp(remain, 0.0, TutorialState.MAX_PROTECTION_SECONDS)
  if status ~= TutorialState.STATUS.ACTIVE then
    remain = 0.0
  end
  return {
    status = status,
    step = step,
    protectionRemain = remain,
    rewardClaimed = raw.rewardClaimed == true,
    guaranteeEnded = raw.guaranteeEnded == true or raw.rewardClaimed == true,
    hintExpandShown = raw.hintExpandShown == true,
    hintDefenseShown = raw.hintDefenseShown == true,
  }
end

function TutorialState.copy(raw)
  return TutorialState.sanitize(raw)
end

function TutorialState.merge_monotonic(remoteRaw, localRaw)
  local remote = TutorialState.sanitize(remoteRaw)
  local localState = TutorialState.sanitize(localRaw)
  if remote == nil then
    return localState
  end
  if localState == nil then
    return remote
  end

  local status
  local step
  local remain
  if remote.status == TutorialState.STATUS.COMPLETED or localState.status == TutorialState.STATUS.COMPLETED then
    status = TutorialState.STATUS.COMPLETED
    step = TutorialState.STEP.DONE
    remain = 0.0
  elseif remote.status == TutorialState.STATUS.SKIPPED or localState.status == TutorialState.STATUS.SKIPPED then
    status = TutorialState.STATUS.SKIPPED
    step = (localState.status == TutorialState.STATUS.SKIPPED and localState.step) or remote.step
    remain = 0.0
  else
    status = TutorialState.STATUS.ACTIVE
    if TutorialState.step_index(remote.step) > TutorialState.step_index(localState.step) then
      step = remote.step
    else
      step = localState.step
    end
    remain = math.min(remote.protectionRemain, localState.protectionRemain)
  end

  local rewardClaimed = remote.rewardClaimed or localState.rewardClaimed
  return TutorialState.sanitize({
    status = status,
    step = step,
    protectionRemain = remain,
    rewardClaimed = rewardClaimed,
    guaranteeEnded = remote.guaranteeEnded or localState.guaranteeEnded or rewardClaimed,
    hintExpandShown = remote.hintExpandShown or localState.hintExpandShown,
    hintDefenseShown = remote.hintDefenseShown or localState.hintDefenseShown,
  })
end

function TutorialState.resolve_for_player(raw, permStats, loadOk)
  if loadOk == false then
    return {
      status = TutorialState.STATUS.UNAVAILABLE,
      step = TutorialState.STEP.MOVE,
      protectionRemain = 0.0,
      rewardClaimed = false,
      guaranteeEnded = true,
      hintExpandShown = false,
      hintDefenseShown = false,
    }
  end
  local saved = TutorialState.sanitize(raw)
  if saved then
    return saved
  end
  if TutorialState.has_perm_upgrade(permStats) then
    return {
      status = TutorialState.STATUS.SKIPPED,
      step = TutorialState.STEP.MOVE,
      protectionRemain = 0.0,
      rewardClaimed = false,
      guaranteeEnded = true,
      hintExpandShown = false,
      hintDefenseShown = false,
    }
  end
  return TutorialState.default_state()
end

function TutorialState.is_active(state)
  return type(state) == "table" and state.status == TutorialState.STATUS.ACTIVE
end

function TutorialState.is_finished(state)
  return type(state) == "table"
    and (state.status == TutorialState.STATUS.COMPLETED or state.status == TutorialState.STATUS.SKIPPED)
end

function TutorialState.step_index(step)
  return TutorialState.STEP_INDEX[step] or 1
end

function TutorialState.hint_for(step)
  return TutorialState.HINTS[step] or TutorialState.HINTS[TutorialState.STEP.MOVE]
end

function TutorialState.next_step(step)
  local index = TutorialState.STEP_INDEX[step]
  if not index or index >= #TutorialState.STEP_ORDER then
    return TutorialState.STEP.DONE
  end
  return TutorialState.STEP_ORDER[index + 1]
end

function TutorialState.snapshot(state)
  local copy = TutorialState.sanitize(state)
  if not copy then
    return nil
  end
  local active = copy.status == TutorialState.STATUS.ACTIVE
  local completed = copy.status == TutorialState.STATUS.COMPLETED
  local skipped = copy.status == TutorialState.STATUS.SKIPPED
  local guaranteeEnded = copy.guaranteeEnded == true
  return {
    status = copy.status,
    step = copy.step,
    protectionRemain = copy.protectionRemain,
    rewardClaimed = copy.rewardClaimed,
    guaranteeEnded = guaranteeEnded,
    hintExpandShown = copy.hintExpandShown,
    hintDefenseShown = copy.hintDefenseShown,
    guaranteeActive = active and not copy.rewardClaimed and not guaranteeEnded,
    active = active,
    finished = completed or skipped,
    completed = completed,
    skipped = skipped,
    stepIndex = TutorialState.step_index(copy.step),
    stepCount = #TutorialState.STEP_ORDER,
  }
end

return TutorialState
