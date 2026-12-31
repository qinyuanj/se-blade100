local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
local Protocol = require("common.protocol.api").Protocol
local Stats = require("common.kernel.api").Stats
local TutorialState = require("common.kernel.api").TutorialState

local Economy = {}
Economy.__index = Economy

local TIME_EPS = 1e-9

local function sanitize_floor_count(value)
  if type(value) ~= "number" or value ~= value or value < 0 or value >= math.huge then
    return 0
  end
  local floored = math.floor(value)
  if floored ~= value then
    return 0
  end
  return floored
end

local function sanitize_archive_floor(raw)
  if type(raw) ~= "table" then
    return { kill = 0, respawn = 0 }
  end
  return {
    kill = sanitize_floor_count(raw.kill),
    respawn = sanitize_floor_count(raw.respawn),
  }
end

Economy.sanitize_archive_floor = sanitize_archive_floor

local function is_dummy_user(userId, player)
  return Config.is_dummy_user_id(userId)
    or (player ~= nil and (player.isDummy == true or Config.is_dummy_user_id(player.userId)))
end

local function build_catalog_index(overrides)
  local byId = {}
  for _, entry in ipairs(Config.SHOP_CATALOG) do
    byId[entry.goodsId] = entry
  end
  if type(overrides) == "table" then
    for goodsId, entry in pairs(overrides) do
      byId[goodsId] = entry
    end
  end
  return byId
end

function Economy.new(opts)
  opts = opts or {}
  local self = setmetatable({}, Economy)
  self.catalogById = build_catalog_index(opts.goodsCatalog)
  self.processedTx = {}
  self.pendingDirty = {}
  return self
end

function Economy:resolve_goods(goodsId)
  if type(goodsId) ~= "string" or goodsId == "" then
    return nil
  end
  return self.catalogById[goodsId]
end

function Economy.build_perm_record(player)
  local record = {
    version = 1,
    permStats = Stats.copy_stats(player and player.permStats, Config.MAX_PERM_STEPS),
    permRespawnCharmCount = Stats.clamp(
      player and player.permRespawnCharmCount or 0,
      0,
      Config.MAX_RESPAWN_CHARMS
    ),
  }
  local floorRec = sanitize_archive_floor(player and player.archiveFloor)
  if floorRec.kill > 0 or floorRec.respawn > 0 then
    record.archiveFloor = floorRec
  end
  local tutorial = TutorialState.copy(player and player.tutorial)
  if tutorial and tutorial.status ~= TutorialState.STATUS.UNAVAILABLE then
    record.tutorial = tutorial
  end
  return record
end

function Economy.init_respawn_pause(player)
  if not player then
    return
  end
  player.respawnPaused = false
  player.respawnPauseEnd = 0.0
  player.respawnPauseStart = 0.0
  player.respawnPauseBudget = Config.RESPAWN_PAUSE_MAX_SECONDS
  player.respawnPauseExhausted = false
  player.respawnPauseGoodsId = nil
  player.respawnPauseLifeId = nil
  player.respawnPauseToken = 0
end

function Economy.clear_respawn_pause(player)
  if not player then
    return
  end
  player.respawnPaused = false
  player.respawnPauseEnd = 0.0
  player.respawnPauseStart = 0.0
  player.respawnPauseBudget = 0.0
  player.respawnPauseExhausted = false
  player.respawnPauseGoodsId = nil
  player.respawnPauseLifeId = nil
end

function Economy:load_player_perm(storage, userId)
  if Config.is_dummy_user_id(userId) then
    return Stats.copy_stats(nil, Config.MAX_PERM_STEPS), 0, false, true, { kill = 0, respawn = 0 }, nil
  end
  local pending = self.pendingDirty[userId]
  if pending then
    return Stats.copy_stats(pending.permStats, Config.MAX_PERM_STEPS),
      Stats.clamp(pending.permRespawnCharmCount or 0, 0, Config.MAX_RESPAWN_CHARMS),
      true,
      true,
      sanitize_archive_floor(pending.archiveFloor),
      TutorialState.copy(pending.tutorial)
  end

  local saved, loadOk = nil, true
  if storage and storage.load_perm then
    local callOk, res, okFlag = pcall(storage.load_perm, userId)
    if not callOk then
      loadOk = false
    else
      saved = res
      if okFlag == false then
        loadOk = false
      end
    end
  end
  local rawPerm = (loadOk and saved) and (saved.permStats or saved) or nil
  local permStats = Stats.copy_stats(rawPerm, Config.MAX_PERM_STEPS)
  local charms = (loadOk and saved)
    and (saved.permRespawnCharmCount or saved.permRespawnItemCount or saved.respawnCharms)
    or 0
  local archiveFloor = (loadOk and type(saved) == "table")
      and sanitize_archive_floor(saved.archiveFloor)
    or { kill = 0, respawn = 0 }
  local savedTutorial = (loadOk and type(saved) == "table") and TutorialState.copy(saved.tutorial) or nil
  return permStats, Stats.clamp(charms, 0, Config.MAX_RESPAWN_CHARMS), false, loadOk, archiveFloor, savedTutorial
end

function Economy.mark_dirty(_self, player)
  if not player or not player.userId or player.permLoadFailed or is_dummy_user(player.userId, player) then
    return
  end
  player.permDirty = true
end

local PERM_STAT_KEYS = { "lv", "cnt", "spd", "len", "move", "hp" }

local function tutorials_equal(a, b)
  local ta = type(a) == "table" and TutorialState.sanitize(a) or nil
  local tb = type(b) == "table" and TutorialState.sanitize(b) or nil
  if ta == nil or tb == nil then
    return ta == nil and tb == nil
  end
  if ta.status ~= tb.status or ta.step ~= tb.step
    or ta.rewardClaimed ~= tb.rewardClaimed
    or ta.guaranteeEnded ~= tb.guaranteeEnded
    or ta.hintExpandShown ~= tb.hintExpandShown
    or ta.hintDefenseShown ~= tb.hintDefenseShown
  then
    return false
  end
  return math.abs(ta.protectionRemain - tb.protectionRemain) <= 1e-9
end

local function records_equal(a, b)
  if a == b then
    return true
  end
  if type(a) ~= "table" or type(b) ~= "table" then
    return false
  end
  if (a.version or 1) ~= (b.version or 1) then
    return false
  end
  if (a.permRespawnCharmCount or 0) ~= (b.permRespawnCharmCount or 0) then
    return false
  end
  local pa, pb = a.permStats or {}, b.permStats or {}
  for _, key in ipairs(PERM_STAT_KEYS) do
    if (pa[key] or 0) ~= (pb[key] or 0) then
      return false
    end
  end
  local fa = sanitize_archive_floor(a.archiveFloor)
  local fb = sanitize_archive_floor(b.archiveFloor)
  if fa.kill ~= fb.kill or fa.respawn ~= fb.respawn then
    return false
  end
  if not tutorials_equal(a.tutorial, b.tutorial) then
    return false
  end
  return true
end

local function merge_record_for_save(existing, incoming, onMergedTutorial)
  local merged = {}
  for k, v in pairs(incoming) do
    merged[k] = v
  end
  if incoming.tutorial ~= nil then
    local mergedTutorial = TutorialState.merge_monotonic(
      type(existing) == "table" and existing.tutorial or nil,
      incoming.tutorial
    )
    merged.tutorial = mergedTutorial
    if onMergedTutorial then
      onMergedTutorial(mergedTutorial)
    end
  end
  return merged
end

local function flush_record(self, storage, userId, record, player)
  if player and player.permLoadFailed then
    return false, "perm_load_failed"
  end
  if not storage or not storage.save_perm then
    self.pendingDirty[userId] = record
    if player then
      player.permDirty = true
      player.tutorialDirty = true
    end
    return false, "save_perm_unavailable"
  end
  local savedTutorial = nil
  if player then
    player.permDirty = false
    player.tutorialDirty = false
  end
  local ok, err = storage.save_perm(userId, record, function(existing, incoming)
    return merge_record_for_save(existing, incoming, function(mergedTutorial)
      savedTutorial = mergedTutorial
    end)
  end)
  if ok then
    local savedRecord = record
    if savedTutorial then
      savedRecord = merge_record_for_save(nil, record)
      savedRecord.tutorial = TutorialState.copy(savedTutorial)
    end
    if player and savedTutorial then
      local cur = player.tutorial
      if cur and (cur.status ~= savedTutorial.status
        or cur.step ~= savedTutorial.step
        or cur.rewardClaimed ~= savedTutorial.rewardClaimed
        or cur.guaranteeEnded ~= savedTutorial.guaranteeEnded) then
        player.tutorial = TutorialState.copy(savedTutorial)
        player._tutorialStorageMerged = true
      end
    end
    if player then
      if not player.permDirty and not player.tutorialDirty
        and tutorials_equal(player.tutorial, savedRecord.tutorial)
      then
        self.pendingDirty[userId] = nil
      end
    elseif self.pendingDirty[userId] and records_equal(self.pendingDirty[userId], savedRecord) then
      self.pendingDirty[userId] = nil
    end
    return true, nil
  end
  self.pendingDirty[userId] = record
  if player then
    player.permDirty = true
    player.tutorialDirty = true
  end
  return false, err
end

function Economy:flush_player(player, storage)
  if not player or not player.userId or is_dummy_user(player.userId, player) then
    return true, 0
  end
  if player.permLoadFailed then
    return false, 0, "perm_load_failed"
  end
  local uid = player.userId
  if not player.permDirty and not player.tutorialDirty and not self.pendingDirty[uid] then
    return true, 0
  end
  local record = Economy.build_perm_record(player)
  local ok, err = flush_record(self, storage, uid, record, player)
  return ok, ok and 1 or 0, err
end

-- 仅供 Studio GM 试玩清空永久存档调用：永久强化与减时卡一并清零并立即落盘。
function Economy:clear_player_perm_save(player, storage)
  if not player or not player.userId or is_dummy_user(player.userId, player) then
    return { ok = false, reason = "invalid_player" }
  end
  if player.permLoadFailed then
    return { ok = false, reason = "perm_load_failed" }
  end
  player.permStats = Stats.copy_stats(nil, Config.MAX_PERM_STEPS)
  player.permRespawnCharmCount = 0
  self:mark_dirty(player)
  local saved = self:flush_player(player, storage)
  return { ok = true, saved = saved == true }
end

function Economy:flush_all(players, storage)
  local recordsByUid = {}
  local uids = {}

  for uid, player in pairs(players or {}) do
    if (not is_dummy_user(uid, player))
      and (not player.permLoadFailed)
      and (player.permDirty or player.tutorialDirty or self.pendingDirty[uid])
    then
      recordsByUid[uid] = {
        record = Economy.build_perm_record(player),
        player = player,
      }
      uids[#uids + 1] = uid
    end
  end

  for uid, pending in pairs(self.pendingDirty) do
    if (not Config.is_dummy_user_id(uid)) and (not recordsByUid[uid]) then
      local copiedRecord = {
        version = pending.version or 1,
        permStats = Stats.copy_stats(pending.permStats, Config.MAX_PERM_STEPS),
        permRespawnCharmCount = Stats.clamp(pending.permRespawnCharmCount or 0, 0, Config.MAX_RESPAWN_CHARMS),
      }
      local pendingFloor = sanitize_archive_floor(pending.archiveFloor)
      if pendingFloor.kill > 0 or pendingFloor.respawn > 0 then
        copiedRecord.archiveFloor = pendingFloor
      end
      local pendingTutorial = TutorialState.copy(pending.tutorial)
      if pendingTutorial and pendingTutorial.status ~= TutorialState.STATUS.UNAVAILABLE then
        copiedRecord.tutorial = pendingTutorial
      end
      recordsByUid[uid] = {
        record = copiedRecord,
        player = nil,
      }
      uids[#uids + 1] = uid
    end
  end

  table.sort(uids, function(a, b)
    return tostring(a) < tostring(b)
  end)

  local savedCount = 0
  local failedCount = 0
  for _, uid in ipairs(uids) do
    local entry = recordsByUid[uid]
    local ok = flush_record(self, storage, uid, entry.record, entry.player)
    if ok then
      savedCount = savedCount + 1
    else
      failedCount = failedCount + 1
    end
  end

  return {
    savedCount = savedCount,
    failedCount = failedCount,
  }
end

local function is_tx_duplicate(self, txId)
  if txId == nil or txId == "" then
    return false
  end
  return self.processedTx[tostring(txId)] == true
end

local function mark_tx_processed(self, txId)
  if txId == nil or txId == "" then
    return
  end
  self.processedTx[tostring(txId)] = true
end

function Economy:confirm_transaction(txId)
  mark_tx_processed(self, txId)
end

local function recompute_live_perm_stat(player, permKey, deltaSteps, now)
  if player.state ~= Config.PLAYER_STATE.ALIVE then
    return false
  end
  local isSlowed = (player.slowEnd or 0.0) > now
  local isSpeedBoosted = (player.speedBoostEnd or 0.0) > now
  local oldMaxHp = player.stats and player.stats.maxHealth or Config.BASE_MAX_HEALTH
  local oldOmega = player.stats and player.stats.bladeSpeedRad or 0.0
  player.stats = Stats.compute(player.permStats, player.runStats, isSlowed, player.isRedName, isSpeedBoosted)
  Stats.sync_effective_blade_length(player, now)

  if permKey == "hp" then
    local dHp = player.stats.maxHealth - oldMaxHp
    if dHp > 0 then
      player.health = math.min(player.stats.maxHealth, (player.health or 0) + dHp)
    end
  elseif permKey == "spd" and player.stats.bladeSpeedRad ~= oldOmega and player.anchor then
    Geometry.set_omega_keep_phase(player.anchor, now, player.stats.bladeSpeedRad)
  elseif (permKey == "lv" or permKey == "cnt") and deltaSteps > 0 then
    Stats.refill_blades(player)
  end

  return true
end

local function apply_perm_stat_purchase(self, player, item, qty, now)
  local key = item.permKey
  local current = player.permStats and player.permStats[key] or 0
  if current >= Config.MAX_PERM_STEPS then
    return { ok = false, reason = "perm_stat_capped", goodsId = item.goodsId, permKey = key }, nil
  end

  local add = math.min(qty, Config.MAX_PERM_STEPS - current)
  player.permStats[key] = current + add
  self:mark_dirty(player)

  local syncedLive = recompute_live_perm_stat(player, key, add, now)
  local effects = {
    syncPlayer = syncedLive,
    sendHud = true,
    sendRespawnState = (player.state == Config.PLAYER_STATE.DEAD),
    fxEvents = {
      Protocol.build_fx_event(Protocol.FX_EVENT_TYPE.PERM_ITEM_PURCHASED, {
        userId = player.userId,
        goodsId = item.goodsId,
        category = item.category,
        permKey = key,
        newValue = player.permStats[key],
        label = item.label,
      }),
    },
  }

  return {
    ok = true,
    goodsId = item.goodsId,
    category = item.category,
    permKey = key,
    granted = add,
    newValue = player.permStats[key],
  }, effects
end

local function apply_respawn_charm_purchase(self, player, item, qty)
  local current = player.permRespawnCharmCount or 0
  if current >= Config.MAX_RESPAWN_CHARMS then
    return { ok = false, reason = "respawn_charm_capped", goodsId = item.goodsId }, nil
  end

  local add = math.min(qty, Config.MAX_RESPAWN_CHARMS - current)
  player.permRespawnCharmCount = current + add
  self:mark_dirty(player)

  local isDead = (player.state == Config.PLAYER_STATE.DEAD)
  if isDead then
    local before = math.max(0.0, player.respawnRemain or 0.0)
    local reduced = Config.compute_charm_reduced_wait(before, add)
    player.respawnRemain = math.min(before, reduced)
    local elapsed = math.max(0.0, (player.respawnTotal or 0.0) - before)
    player.respawnTotal = elapsed + player.respawnRemain
    player.respawnUiBucket = (player.respawnRemain > TIME_EPS)
      and math.ceil(player.respawnRemain - TIME_EPS)
      or 0
  end

  local effects = {
    sendHud = true,
    sendRespawnState = isDead,
    fxEvents = {
      Protocol.build_fx_event(Protocol.FX_EVENT_TYPE.PERM_ITEM_PURCHASED, {
        userId = player.userId,
        goodsId = item.goodsId,
        category = item.category,
        newValue = player.permRespawnCharmCount,
        respawnRemain = player.respawnRemain,
        label = item.label,
      }),
    },
  }

  return {
    ok = true,
    goodsId = item.goodsId,
    category = item.category,
    granted = add,
    newValue = player.permRespawnCharmCount,
    respawnRemain = player.respawnRemain,
  }, effects
end

local function build_keep_recovery_effects(player, snap, txId, goodsId)
  return {
    ok = true,
    goodsId = goodsId,
    category = "respawn",
    mode = Config.RESPAWN_MODE.KEEP,
    respawnCount = player.respawnCount,
    recovered = true,
  }, {
    keepRecovery = true,
    confirmTxId = txId,
    syncPlayer = true,
    sendHud = true,
    fxEvents = {
      Protocol.build_fx_event(Protocol.FX_EVENT_TYPE.KEEP_RESPAWN_RESTORED, {
        userId = player.userId,
        mode = Config.RESPAWN_MODE.KEEP,
        deathId = snap.deathId,
      }),
    },
  }
end

local function apply_paid_respawn_purchase(player, item, txId, now)
  local mode = item.respawnMode
  if player.state == Config.PLAYER_STATE.DEAD then
    return {
      ok = true,
      goodsId = item.goodsId,
      category = item.category,
      mode = mode,
      recovered = false,
    }, {
      respawn = {
        mode = mode,
        restoreSnapshot = (mode == Config.RESPAWN_MODE.KEEP),
        markKeepRestored = (mode == Config.RESPAWN_MODE.KEEP),
      },
      confirmTxId = txId,
    }
  end

  if mode == Config.RESPAWN_MODE.KEEP and player.state == Config.PLAYER_STATE.ALIVE then
    local snap = player.deathSnapshot
    if not snap then
      return { ok = false, reason = "not_dead", goodsId = item.goodsId, mode = mode }, nil
    end
    if snap.keepRestored then
      return { ok = false, reason = "already_restored", goodsId = item.goodsId, mode = mode }, nil
    end
    if snap.respawnMode ~= Config.RESPAWN_MODE.AUTO or not snap.autoRespawnAt then
      return { ok = false, reason = "not_auto_respawn", goodsId = item.goodsId, mode = mode }, nil
    end
    if (now - snap.autoRespawnAt) > (Config.DEATH_SNAPSHOT_GRACE_SECONDS + TIME_EPS) then
      return { ok = false, reason = "grace_window_expired", goodsId = item.goodsId, mode = mode }, nil
    end
    return build_keep_recovery_effects(player, snap, txId, item.goodsId)
  end

  return { ok = false, reason = "not_dead", goodsId = item.goodsId, mode = mode }, nil
end

function Economy:step_respawn_pause(player, now)
  if not player or not player.respawnPaused then
    return { paused = false, expired = false, sendRespawnState = false }
  end
  local tNow = now or 0.0
  local pauseEnd = player.respawnPauseEnd or 0.0
  if pauseEnd > 0.0 and (tNow + TIME_EPS) >= pauseEnd then
    player.respawnPaused = false
    player.respawnPauseEnd = 0.0
    player.respawnPauseStart = 0.0
    player.respawnPauseBudget = 0.0
    player.respawnPauseExhausted = true
    return { paused = false, expired = true, sendRespawnState = true }
  end
  return { paused = true, expired = false, sendRespawnState = false }
end

function Economy:pause_respawn_timer(player, now, payload)
  if is_dummy_user(player and player.userId, player) then
    return { handled = true, ok = false, reason = "dummy_forbidden" }, nil
  end
  if not player or player.state ~= Config.PLAYER_STATE.DEAD then
    return { handled = true, ok = false, reason = "not_dead" }, nil
  end

  local tNow = now or 0.0

  if player.respawnPaused then
    local pauseStep = self:step_respawn_pause(player, tNow)
    if pauseStep.paused then
      local reqGoods = payload and type(payload.goodsId) == "string" and payload.goodsId or nil
      local holderChanged = reqGoods ~= nil and reqGoods ~= player.respawnPauseGoodsId
      if holderChanged then
        player.respawnPauseGoodsId = reqGoods
        player.respawnPauseLifeId = player.lifeId
      end
      return {
        handled = true,
        ok = false,
        reason = "already_paused",
        isPaused = true,
        pauseEnd = player.respawnPauseEnd,
        pauseRemain = math.max(0.0, player.respawnPauseEnd - tNow),
      }, holderChanged and { sendRespawnState = true } or nil
    end
  end

  local budget = player.respawnPauseBudget
  if budget == nil then
    budget = Config.RESPAWN_PAUSE_MAX_SECONDS
  end
  if player.respawnPauseExhausted or budget <= TIME_EPS then
    player.respawnPauseExhausted = true
    player.respawnPauseBudget = 0.0
    return {
      handled = true,
      ok = false,
      reason = "pause_lock_exhausted",
      isPaused = false,
      pauseRemain = 0.0,
    }, nil
  end

  local reqDur = payload and tonumber(payload.duration) or Config.RESPAWN_PAUSE_MAX_SECONDS
  if not reqDur or reqDur <= 0 then
    reqDur = Config.RESPAWN_PAUSE_MAX_SECONDS
  end
  local dur = math.min(Config.RESPAWN_PAUSE_MAX_SECONDS, budget, reqDur)

  player.respawnPaused = true
  player.respawnPauseStart = tNow
  player.respawnPauseEnd = tNow + dur
  player.respawnPauseToken = (player.respawnPauseToken or 0) + 1
  player.respawnPauseGoodsId = (payload and type(payload.goodsId) == "string") and payload.goodsId or nil
  player.respawnPauseLifeId = player.lifeId

  local promptGoods = nil
  if payload and payload.prompt == true and payload.goodsId then
    local item = self:resolve_goods(payload.goodsId)
    local isPermCategory = item and (item.category == "perm_stat" or item.category == "respawn_charm")
    local capped = item and (
      (item.category == "perm_stat" and Stats.is_perm_stat_capped(player.permStats, item.permKey))
      or (item.category == "respawn_charm" and Stats.is_respawn_charm_capped(player.permRespawnCharmCount))
    )
    if (not capped) and not (isPermCategory and player.permLoadFailed) then
      promptGoods = {
        userId = player.userId,
        goodsId = payload.goodsId,
      }
    end
  end

  return {
    handled = true,
    ok = true,
    isPaused = true,
    pauseEnd = player.respawnPauseEnd,
    pauseRemain = dur,
  }, {
    sendRespawnState = true,
    promptGoods = promptGoods,
  }
end

function Economy:cancel_respawn_pause(player, now, payload)
  if is_dummy_user(player and player.userId, player) then
    return { handled = true, ok = false, reason = "dummy_forbidden" }, nil
  end
  if not player or player.state ~= Config.PLAYER_STATE.DEAD then
    return { handled = true, ok = false, reason = "not_dead" }, nil
  end
  local tNow = now or 0.0
  if player.respawnPaused and type(payload) == "table" then
    local mismatchGoods = payload.goodsId ~= nil and payload.goodsId ~= player.respawnPauseGoodsId
    local mismatchToken = payload.pauseToken ~= nil and payload.pauseToken ~= player.respawnPauseToken
    local mismatchLife = payload.lifeId ~= nil and player.lifeId ~= nil and payload.lifeId ~= player.lifeId
    if mismatchGoods or mismatchToken or mismatchLife then
      return {
        handled = true,
        ok = false,
        reason = "pause_holder_mismatch",
        isPaused = true,
        pauseRemain = math.max(0.0, (player.respawnPauseEnd or tNow) - tNow),
      }, {
        sendRespawnState = true,
      }
    end
  end
  local releasedGoodsId = player.respawnPaused and player.respawnPauseGoodsId or nil
  local releasedPauseToken = player.respawnPaused and player.respawnPauseToken or nil
  if player.respawnPaused then
    local spent = math.max(0.0, tNow - (player.respawnPauseStart or tNow))
    local prevBudget = player.respawnPauseBudget
    if prevBudget == nil then
      prevBudget = Config.RESPAWN_PAUSE_MAX_SECONDS
    end
    local nextBudget = math.max(0.0, prevBudget - spent)
    if (player.respawnPauseEnd or 0.0) > 0.0 and (tNow + TIME_EPS) >= player.respawnPauseEnd then
      nextBudget = 0.0
    end
    player.respawnPauseBudget = nextBudget
    if nextBudget <= TIME_EPS then
      player.respawnPauseBudget = 0.0
      player.respawnPauseExhausted = true
    end
  end
  player.respawnPaused = false
  player.respawnPauseEnd = 0.0
  player.respawnPauseStart = 0.0
  player.respawnPauseGoodsId = nil
  player.respawnPauseLifeId = nil
  return {
    handled = true,
    ok = true,
    isPaused = false,
    pauseRemain = 0.0,
  }, {
    sendRespawnState = true,
    releasedGoodsId = releasedGoodsId,
    releasedPauseToken = releasedPauseToken,
  }
end

function Economy:process_purchase(player, userId, goodsId, count, txId, now)
  if not userId then
    return { ok = false, reason = "missing_user" }, nil
  end
  if Config.is_dummy_user_id(userId) then
    return { ok = false, reason = "dummy_forbidden" }, nil
  end
  if is_tx_duplicate(self, txId) then
    return { ok = false, duplicate = true, reason = "duplicate_transaction", txId = txId }, nil
  end

  local item = self:resolve_goods(goodsId)
  if not item then
    return { ok = false, reason = "unknown_goods", goodsId = goodsId }, nil
  end

  local qty = (count == nil) and 1 or tonumber(count)
  if not qty or qty <= 0 then
    return { ok = false, reason = "invalid_quantity" }, nil
  end
  qty = math.floor(qty)
  if qty <= 0 then
    return { ok = false, reason = "invalid_quantity" }, nil
  end

  if not player then
    return { ok = false, reason = "missing_player" }, nil
  end
  if player.isDummy == true or Config.is_dummy_user_id(player.userId) then
    return { ok = false, reason = "dummy_forbidden" }, nil
  end

  local tNow = now or 0.0
  local res, effects
  if item.category == "perm_stat" or item.category == "respawn_charm" then
    if player.permLoadFailed then
      return { ok = false, reason = "perm_load_failed", goodsId = goodsId }, nil
    end
    if item.category == "perm_stat" then
      res, effects = apply_perm_stat_purchase(self, player, item, qty, tNow)
    else
      res, effects = apply_respawn_charm_purchase(self, player, item, qty)
    end
  elseif item.category == "respawn" then
    res, effects = apply_paid_respawn_purchase(player, item, txId, tNow)
  else
    res = { ok = false, reason = "unsupported_goods", goodsId = goodsId }
  end

  if res.ok and not (effects and (effects.respawn or effects.keepRecovery)) then
    mark_tx_processed(self, txId)
  end
  if res.ok and effects and effects.sendRespawnState
    and player.state == Config.PLAYER_STATE.DEAD
    and player.respawnPaused then
    local pauseLifeMatches = player.respawnPauseLifeId == nil or player.respawnPauseLifeId == player.lifeId
    if player.respawnPauseGoodsId == goodsId and pauseLifeMatches then
      local _, cancelEffects = self:cancel_respawn_pause(player, tNow)
      effects.sendRespawnState = true
      if cancelEffects then
        effects.releasedGoodsId = cancelEffects.releasedGoodsId
        effects.releasedPauseToken = cancelEffects.releasedPauseToken
      end
    end
  end
  return res, effects
end

return Economy
