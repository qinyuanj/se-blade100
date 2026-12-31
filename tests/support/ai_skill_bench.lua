local Config = require("common.kernel.api").Config
local Protocol = require("common.protocol.api").Protocol
local Runtime = require("server.app.api").Runtime
local AiConfig = require("server.ai_bots.ai_config")
local AiSkillPolicy = require("server.ai_bots.ai_skill_policy")
local FakeHost = require("tests.support.fake_host")
local CombatTestHelpers = require("tests.support.combat_test_helpers")

local EXPAND_ID = Config.BLADE_SKILL.EXPAND
local FX = Protocol.FX_EVENT_TYPE

local AiSkillBench = {}

local function make_micro_player(uid)
  return {
    userId = uid,
    state = Config.PLAYER_STATE.ALIVE,
    stunEnd = 0.0,
    protectedEnd = 0.0,
    invulnerableEnd = 0.0,
    baseBladeLength = Config.BASE_BLADE_LENGTH,
    blades = { 100 },
    stats = {
      bladeCount = 1,
      baseBladeLength = Config.BASE_BLADE_LENGTH,
      bladeLength = Config.BASE_BLADE_LENGTH,
      bodyRadius = Config.BODY_RADIUS,
    },
    skillActive = {},
    skillCooldowns = {},
  }
end

local function measure_alloc_per_call(iterN, fn)
  collectgarbage("collect")
  collectgarbage("stop")
  local m0 = collectgarbage("count")
  for k = 1, iterN do
    fn(k)
  end
  local m1 = collectgarbage("count")
  collectgarbage("restart")
  return math.max(0.0, (m1 - m0) * 1024.0 / iterN)
end

function AiSkillBench.run_scene(skillsEnabled)
  local host = FakeHost.new({ start_time = 200.0, seed = 9245 })
  local rt = Runtime.new(host.ports, {
    aiEnabled = true,
    targetPopulation = 100,
    maxBots = 100,
  })
  rt:on_player_join("bench_real", "BenchReal")
  CombatTestHelpers.skip_tutorial(rt, "bench_real")
  host:set_player_position("bench_real", -70.0, Config.SPAWN_DEFAULT_Y, -70.0)

  local botIds = {}
  local tiers = { "novice", "standard", "elite" }
  for i = 1, 99 do
    local bx, bz
    if i <= 40 then
      local ang = i * 2.39996
      local r = 8.0 + (i % 6) * 5.0
      bx = -70.0 + r * math.cos(ang)
      bz = -70.0 + r * math.sin(ang)
    elseif i <= 70 then
      local ang = i * 2.39996
      local r = 4.0 + (i % 7) * 3.5
      bx = r * math.cos(ang)
      bz = r * math.sin(ang)
    else
      local ang = i * 2.39996
      local r = 4.0 + (i % 6) * 4.0
      bx = 55.0 + r * math.cos(ang)
      bz = 55.0 + r * math.sin(ang)
    end
    local snap = rt:spawn_bot({
      tier = tiers[(i % 3) + 1],
      archetype = "brawler",
      x = bx,
      z = bz,
    })
    assert(snap, "基准场景 AI 蛋仔生成失败")
    host:set_player_position(snap.userId, bx, Config.SPAWN_DEFAULT_Y, bz)
    botIds[i] = snap.userId
  end

  if not skillsEnabled then
    for i = 1, #botIds do
      local entry = rt.botManager.bots[botIds[i]]
      if entry then
        entry.aiState.skillsEnabled = false
      end
    end
  end

  local world = host.ports.world
  local origSyncPlayer = world.sync_player
  local origConsider = AiSkillPolicy.consider
  local origStepPending = AiSkillPolicy.step_pending
  local origStepTick = rt.botManager.step_tick
  local syncPlayerCalls = 0
  local considerCalls = 0
  local stepPendingCalls = 0
  local stepTickCpuSec = 0.0
  local maxThinks = 0

  local function restore_hooks()
    AiSkillPolicy.consider = origConsider
    AiSkillPolicy.step_pending = origStepPending
    world.sync_player = origSyncPlayer
    rt.botManager.step_tick = origStepTick
  end

  world.sync_player = function(...)
    syncPlayerCalls = syncPlayerCalls + 1
    return origSyncPlayer(...)
  end
  AiSkillPolicy.consider = function(...)
    considerCalls = considerCalls + 1
    return origConsider(...)
  end
  AiSkillPolicy.step_pending = function(...)
    stepPendingCalls = stepPendingCalls + 1
    return origStepPending(...)
  end
  rt.botManager.step_tick = function(mgr, ...)
    local t0 = os.clock()
    local ret = origStepTick(mgr, ...)
    stepTickCpuSec = stepTickCpuSec + (os.clock() - t0)
    if (ret or 0) > maxThinks then
      maxThinks = ret
    end
    return ret
  end

  local ok, runErr = xpcall(function()
    local dt = Config.FIXED_DT
    local warmupTicks = 120
    local measureTicks = 300
    host:tick_frames(rt, warmupTicks, dt)

    considerCalls = 0
    stepPendingCalls = 0
    syncPlayerCalls = 0
    stepTickCpuSec = 0.0
    maxThinks = 0
    local beforeBatches = #host:get_fx_batches()
    local beforeUi = #host:get_ui_messages()

    collectgarbage("collect")
    for _ = 1, measureTicks do
      host:advance(dt)
      if host.step_physics then
        host:step_physics(dt, rt)
      end
      rt:on_step(dt)
    end

    local fxBatches = host:get_fx_batches()
    local skillStarted = 0
    local skillEnded = 0
    for bi = beforeBatches + 1, #fxBatches do
      for _, ev in ipairs(fxBatches[bi]) do
        if ev.type == FX.BLADE_SKILL_STARTED then
          skillStarted = skillStarted + 1
        elseif ev.type == FX.BLADE_SKILL_ENDED then
          skillEnded = skillEnded + 1
        end
      end
    end

    local policyStats = {
      considerUs = 0.0,
      pendingWaitUs = 0.0,
      pendingSuccessUs = 0.0,
      pendingRejectUs = 0.0,
      considerAllocPerCall = 0.0,
      pendingWaitAllocPerCall = 0.0,
      pendingSuccessAllocPerCall = 0.0,
      pendingRejectAllocPerCall = 0.0,
      pathsVerified = false,
    }
    if skillsEnabled then
      local microCases = {}
      local now = host.ports.clock.now()
      for i = 1, #botIds do
        local entry = rt.botManager.bots[botIds[i]]
        if entry and rt.players[botIds[i]] then
          local clone = {}
          for k, v in pairs(entry.aiState) do
            clone[k] = v
          end
          local tier = AiConfig.TIERS[entry.tier] or AiConfig.TIERS.standard
          local botPlayer = rt.players[botIds[i]]
          local bx, by, bz = world.get_player_position(botIds[i])
          microCases[#microCases + 1] = {
            aiState = clone,
            bot = botPlayer,
            perception = entry.aiState.perceptionBuf,
            tier = tier,
            lod = entry.lodLevel or 0,
            bx = bx,
            by = by,
            bz = bz,
          }
        end
      end
      local nCases = math.max(1, #microCases)
      local iterN = 30000
      collectgarbage("collect")
      local t0 = os.clock()
      for k = 1, iterN do
        local c = microCases[((k - 1) % #microCases) + 1]
        c.aiState.pendingSkillId = false
        origConsider(c.bot, c.perception, c.tier, c.lod, now, c.aiState)
      end
      policyStats.considerUs = (os.clock() - t0) * 1e6 / iterN
      policyStats.considerAllocPerCall = measure_alloc_per_call(iterN, function(k)
        local c = microCases[((k - 1) % #microCases) + 1]
        c.aiState.pendingSkillId = false
        origConsider(c.bot, c.perception, c.tier, c.lod, now, c.aiState)
      end)

      local microPlayer = make_micro_player("micro_bot")
      local targetNearPlayer = make_micro_player("micro_target")
      local targetFarPlayer = make_micro_player("micro_target")
      local botSnap = { x = 0.0, y = 2.0, z = 0.0, rOut = 2.6 }
      local snapNear = { micro_target = { x = 4.0, y = 2.0, z = 0.0, rOut = 2.6, player = targetNearPlayer } }
      local snapFar = { micro_target = { x = 60.0, y = 2.0, z = 0.0, rOut = 2.6, player = targetFarPlayer } }
      local function make_path(atOffset, snapByUid)
        return {
          botSnap = botSnap,
          player = microPlayer,
          snapByUid = snapByUid,
          atOffset = atOffset,
          aiState = {
            skillsEnabled = true,
            pendingSkillId = EXPAND_ID,
            pendingSkillAt = now + atOffset,
            pendingSkillTargetUid = "micro_target",
            pendingSkillMisjudge = false,
          },
        }
      end
      local paths = {
        wait = make_path(10.0, snapNear),
        success = make_path(-0.01, snapNear),
        reject = make_path(-0.01, snapFar),
      }
      local function run_pending_once(p, tNow)
        local a = p.aiState
        a.pendingSkillId = EXPAND_ID
        a.pendingSkillAt = tNow + p.atOffset
        a.pendingSkillTargetUid = "micro_target"
        a.pendingSkillMisjudge = false
        return origStepPending(p.botSnap, p.player, p.snapByUid, tNow, a)
      end
      local waitOk, successOk, rejectOk = true, true, true
      for _ = 1, 100 do
        if run_pending_once(paths.wait, now) ~= nil then waitOk = false end
        if run_pending_once(paths.success, now) ~= EXPAND_ID then successOk = false end
        if run_pending_once(paths.reject, now) ~= nil then rejectOk = false end
      end
      policyStats.pathsVerified = waitOk and successOk and rejectOk
      local iterP = 30000
      local function time_path(p)
        collectgarbage("collect")
        local t1 = os.clock()
        for _ = 1, iterP do
          run_pending_once(p, now)
        end
        return (os.clock() - t1) * 1e6 / iterP
      end
      policyStats.pendingWaitUs = time_path(paths.wait)
      policyStats.pendingSuccessUs = time_path(paths.success)
      policyStats.pendingRejectUs = time_path(paths.reject)
      policyStats.pendingWaitAllocPerCall = measure_alloc_per_call(iterP, function()
        run_pending_once(paths.wait, now)
      end)
      policyStats.pendingSuccessAllocPerCall = measure_alloc_per_call(iterP, function()
        run_pending_once(paths.success, now)
      end)
      policyStats.pendingRejectAllocPerCall = measure_alloc_per_call(iterP, function()
        run_pending_once(paths.reject, now)
      end)
      policyStats.microCases = nCases
    end

    local uiMessages = #host:get_ui_messages() - beforeUi
    return {
      botCount = #botIds,
      warmupTicks = warmupTicks,
      measureTicks = measureTicks,
      maxThinks = maxThinks,
      aiOnlyMsPerTick = stepTickCpuSec * 1000.0 / measureTicks,
      considerCallsPerTick = considerCalls / measureTicks,
      stepPendingCallsPerTick = stepPendingCalls / measureTicks,
      skillStarted = skillStarted,
      skillEnded = skillEnded,
      fxBatchesPerTick = (#fxBatches - beforeBatches) / measureTicks,
      uiMessagesPerTick = uiMessages / measureTicks,
      syncPlayerPerTick = syncPlayerCalls / measureTicks,
      policyStats = policyStats,
    }
  end, debug.traceback)

  restore_hooks()
  rt:on_close()
  if not ok then
    error(runErr, 0)
  end
  return runErr
end

return AiSkillBench
