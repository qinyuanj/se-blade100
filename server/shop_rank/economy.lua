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
  player.respawnPauseDetailActive = false
  player.respawnPauseDetailGoodsId = nil
  player.respawnPauseDetailLifeId = nil
  player.respawnPauseStateSeq = (player.respawnPauseStateSeq or 0) + 1
  player.respawnPauseClientSeq = player.respawnPauseClientSeq or 0
  local records = player.respawnPaymentRecords
  if records then
    for i = 1, #records do
      records[i].holdActive = false
    end
  end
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
  player.respawnPauseDetailActive = false
  player.respawnPauseDetailGoodsId = nil
  player.respawnPauseDetailLifeId = nil
  local records = player.respawnPaymentRecords
  if records then
    for i = 1, #records do
      records[i].holdActive = false
    end
  end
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

local function clear_detail_hold(player)
  player.respawnPauseDetailActive = false
  player.respawnPauseDetailGoodsId = nil
  player.respawnPauseDetailLifeId = nil
end

local function has_detail_hold(player)
  return player.respawnPauseDetailActive == true and player.respawnPauseDetailLifeId == player.lifeId
end

local function deactivate_payment_records(player, goodsId, lifeId)
  local records = player.respawnPaymentRecords
  if not records then
    return
  end
  for i = 1, #records do
    local record = records[i]
    if (goodsId == nil or record.goodsId == goodsId)
      and (lifeId == nil or record.lifeId == lifeId)
    then
      record.holdActive = false
    end
  end
end

local function cancel_payment_records(player, goodsId)
  local records = player.respawnPaymentRecords
  if not records then
    return
  end
  for i = 1, #records do
    local record = records[i]
    if goodsId == nil or record.goodsId == goodsId then
      record.active = false
      record.holdActive = false
    end
  end
end

local function has_active_payment(player)
  local records = player.respawnPaymentRecords
  if not records then
    return false
  end
  for i = 1, #records do
    local record = records[i]
    if record.holdActive then
      if record.lifeId == player.lifeId then
        return true
      end
      record.holdActive = false
    end
  end
  return false
end

local function prune_cross_life_holds(player)
  if player.respawnPauseDetailActive and player.respawnPauseDetailLifeId ~= player.lifeId then
    clear_detail_hold(player)
  end
  has_active_payment(player)
end

local function sync_holder_fields(player)
  prune_cross_life_holds(player)
  if has_detail_hold(player) then
    player.respawnPauseGoodsId = player.respawnPauseDetailGoodsId
    player.respawnPauseLifeId = player.lifeId
    return
  end
  local records = player.respawnPaymentRecords
  if records then
    for i = 1, #records do
      local record = records[i]
      if record.holdActive and record.lifeId == player.lifeId then
        player.respawnPauseGoodsId = record.goodsId
        player.respawnPauseLifeId = player.lifeId
        return
      end
    end
  end
  player.respawnPauseGoodsId = nil
  if not player.respawnPaused then
    player.respawnPauseLifeId = nil
  end
end

local function clear_pause_timer_fields(player)
  player.respawnPaused = false
  player.respawnPauseEnd = 0.0
  player.respawnPauseStart = 0.0
  player.respawnPauseGoodsId = nil
  player.respawnPauseLifeId = nil
end

local function release_timer_budget(player, now)
  local spent = math.max(0.0, now - (player.respawnPauseStart or now))
  local prevBudget = player.respawnPauseBudget
  if prevBudget == nil then
    prevBudget = Config.RESPAWN_PAUSE_MAX_SECONDS
  end
  local nextBudget = math.max(0.0, prevBudget - spent)
  if (player.respawnPauseEnd or 0.0) > 0.0 and (now + TIME_EPS) >= player.respawnPauseEnd then
    nextBudget = 0.0
  end
  player.respawnPauseBudget = nextBudget
  if nextBudget <= TIME_EPS then
    player.respawnPauseBudget = 0.0
    player.respawnPauseExhausted = true
  end
end

local function refresh_pause_timer(player, now, reqDur)
  prune_cross_life_holds(player)
  local hasHolds = has_detail_hold(player) or has_active_payment(player)
  sync_holder_fields(player)
  if player.state ~= Config.PLAYER_STATE.DEAD then
    local wasPaused = player.respawnPaused == true
    if wasPaused then
      clear_pause_timer_fields(player)
    end
    return wasPaused, false
  end
  if hasHolds then
    if player.respawnPaused then
      return false, false
    end
    local budget = player.respawnPauseBudget
    if budget == nil then
      budget = Config.RESPAWN_PAUSE_MAX_SECONDS
    end
    if player.respawnPauseExhausted or budget <= TIME_EPS then
      player.respawnPauseExhausted = true
      player.respawnPauseBudget = 0.0
      return false, false
    end
    local dur = tonumber(reqDur) or Config.RESPAWN_PAUSE_MAX_SECONDS
    if dur <= 0 then
      dur = Config.RESPAWN_PAUSE_MAX_SECONDS
    end
    dur = math.min(Config.RESPAWN_PAUSE_MAX_SECONDS, budget, dur)
    player.respawnPaused = true
    player.respawnPauseStart = now
    player.respawnPauseEnd = now + dur
    player.respawnPauseToken = (player.respawnPauseToken or 0) + 1
    player.respawnPauseLifeId = player.lifeId
    return false, true
  end
  if player.respawnPaused then
    release_timer_budget(player, now)
    clear_pause_timer_fields(player)
    return true, false
  end
  return false, false
end

local function record_payment_intent(self, player, goodsId, now)
  if type(goodsId) ~= "string" or self:resolve_goods(goodsId) == nil then
    return false
  end
  local records = player.respawnPaymentRecords
  if not records then
    records = {}
    player.respawnPaymentRecords = records
  end
  -- 同命同商品的未消费购买只对应一个原生弹窗，重复同步仅刷新支付持有不重复入队。
  for i = 1, #records do
    local existing = records[i]
    if existing.active == true and existing.goodsId == goodsId and existing.lifeId == player.lifeId then
      if player.state == Config.PLAYER_STATE.DEAD then
        existing.holdActive = true
      end
      player.respawnPaymentLedgerUsed = true
      return true
    end
  end
  if #records >= 32 then
    table.remove(records, 1)
  end
  records[#records + 1] = {
    goodsId = goodsId,
    lifeId = player.lifeId,
    deathSeq = player.deathSeq,
    requestedAt = now or 0.0,
    active = true,
    holdActive = (player.state == Config.PLAYER_STATE.DEAD),
  }
  player.respawnPaymentLedgerUsed = true
  return true
end

local function find_active_payment_record(player, goodsId, fifo)
  local records = player.respawnPaymentRecords
  if not records then
    return nil
  end
  if fifo then
    for i = 1, #records do
      local record = records[i]
      if record.active == true and record.goodsId == goodsId then
        return i, record
      end
    end
  else
    for i = #records, 1, -1 do
      local record = records[i]
      if record.active == true and record.goodsId == goodsId then
        return i, record
      end
    end
  end
  return nil
end

-- 校验购买记录所属的阵亡代际是否仍是当前快照（含 3s 宽限内免费复活保留的同一快照）。
local function is_record_death_current(player, record)
  local recSeq = record.deathSeq
  if recSeq == nil then
    return true
  end
  local snap = player.deathSnapshot
  if snap and snap.deathSeq ~= nil then
    return snap.deathSeq == recSeq
  end
  return player.deathSeq == recSeq
end

local function is_stale_client_seq(player, payload)
  local seq = payload and tonumber(payload.clientSeq) or nil
  return seq ~= nil and seq < (player.respawnPauseClientSeq or 0)
end

local function apply_client_seq(player, payload)
  local seq = payload and tonumber(payload.clientSeq) or nil
  if seq ~= nil then
    player.respawnPauseClientSeq = seq
  end
end

local function build_pause_prompt(self, player, payload)
  if not (payload and payload.prompt == true and payload.goodsId) then
    return nil
  end
  local item = self:resolve_goods(payload.goodsId)
  local isPermCategory = item and (item.category == "perm_stat" or item.category == "respawn_charm")
  local capped = item and (
    (item.category == "perm_stat" and Stats.is_perm_stat_capped(player.permStats, item.permKey))
    or (item.category == "respawn_charm" and Stats.is_respawn_charm_capped(player.permRespawnCharmCount))
  )
  if (not capped) and not (isPermCategory and player.permLoadFailed) then
    return { userId = player.userId, goodsId = payload.goodsId }
  end
  return nil
end

function Economy:step_respawn_pause(player, now)
  if not player or not player.respawnPaused then
    return { paused = false, expired = false, sendRespawnState = false }
  end
  local tNow = now or 0.0
  local pauseEnd = player.respawnPauseEnd or 0.0
  if pauseEnd > 0.0 and (tNow + TIME_EPS) >= pauseEnd then
    clear_detail_hold(player)
    deactivate_payment_records(player, nil)
    player.respawnPauseBudget = 0.0
    player.respawnPauseExhausted = true
    clear_pause_timer_fields(player)
    player.respawnPauseStateSeq = (player.respawnPauseStateSeq or 0) + 1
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
  if payload and payload.lifeId ~= nil and player.lifeId ~= nil and payload.lifeId ~= player.lifeId then
    return {
      handled = true,
      ok = false,
      reason = "life_mismatch",
      isPaused = player.respawnPaused == true,
      pauseRemain = math.max(0.0, (player.respawnPauseEnd or tNow) - tNow),
    }, {
      sendRespawnState = true,
    }
  end
  if is_stale_client_seq(player, payload) then
    return {
      handled = true,
      ok = false,
      reason = "stale_client_seq",
      isPaused = player.respawnPaused == true,
      pauseRemain = math.max(0.0, (player.respawnPauseEnd or tNow) - tNow),
    }, {
      sendRespawnState = true,
    }
  end
  if player.respawnPaused then
    self:step_respawn_pause(player, tNow)
  end
  local wasPaused = player.respawnPaused == true
  local prevGoodsId = player.respawnPauseGoodsId
  local prevDetailGoodsId = player.respawnPauseDetailGoodsId
  local holdType = payload and payload.holdType or nil
  local reqGoods = payload and type(payload.goodsId) == "string" and payload.goodsId or nil
  local promptGoods = nil

  if holdType == "payment" then
    if not record_payment_intent(self, player, reqGoods, tNow) then
      return { handled = true, ok = false, reason = "unknown_goods", goodsId = reqGoods }, nil
    end
    promptGoods = build_pause_prompt(self, player, payload)
  else
    local prevDetailLifeId = player.respawnPauseDetailLifeId
    player.respawnPauseDetailActive = true
    player.respawnPauseDetailGoodsId = reqGoods
    player.respawnPauseDetailLifeId = player.lifeId
    -- 离开旧详情后旧原生弹窗已不可再购买：同步清理旧详情的支付持有，不重置共享预算时钟。
    if prevDetailGoodsId ~= nil and prevDetailGoodsId ~= reqGoods then
      deactivate_payment_records(player, prevDetailGoodsId, prevDetailLifeId or player.lifeId)
    end
    if payload and type(payload.prevGoodsId) == "string" and payload.prevGoodsId ~= reqGoods then
      deactivate_payment_records(player, payload.prevGoodsId, player.lifeId)
    end
  end
  apply_client_seq(player, payload)

  local _, started = refresh_pause_timer(player, tNow, payload and payload.duration or nil)
  player.respawnPauseStateSeq = (player.respawnPauseStateSeq or 0) + 1
  local pauseRemain = player.respawnPaused and math.max(0.0, (player.respawnPauseEnd or tNow) - tNow) or 0.0
  if player.respawnPaused then
    if wasPaused and holdType ~= "payment" and prevDetailGoodsId == player.respawnPauseDetailGoodsId and not started then
      return {
        handled = true,
        ok = false,
        reason = "already_paused",
        isPaused = true,
        pauseEnd = player.respawnPauseEnd,
        pauseRemain = pauseRemain,
      }, {
        sendRespawnState = prevGoodsId ~= player.respawnPauseGoodsId,
      }
    end
    return {
      handled = true,
      ok = not wasPaused,
      reason = wasPaused and "already_paused" or nil,
      isPaused = true,
      pauseEnd = player.respawnPauseEnd,
      pauseRemain = pauseRemain,
    }, {
      sendRespawnState = true,
      promptGoods = promptGoods,
    }
  end

  return {
    handled = true,
    ok = false,
    reason = "pause_lock_exhausted",
    isPaused = false,
    pauseRemain = 0.0,
  }, {
    sendRespawnState = true,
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
  if player.respawnPaused then
    self:step_respawn_pause(player, tNow)
  end
  local holdType = payload and payload.holdType or nil
  if payload and payload.lifeId ~= nil and player.lifeId ~= nil and payload.lifeId ~= player.lifeId then
    player.respawnPauseStateSeq = (player.respawnPauseStateSeq or 0) + 1
    return {
      handled = true,
      ok = false,
      reason = "life_mismatch",
      isPaused = player.respawnPaused == true,
      pauseRemain = math.max(0.0, (player.respawnPauseEnd or tNow) - tNow),
    }, {
      sendRespawnState = true,
    }
  end
  if is_stale_client_seq(player, payload) then
    return {
      handled = true,
      ok = false,
      reason = "stale_client_seq",
      isPaused = player.respawnPaused == true,
      pauseRemain = math.max(0.0, (player.respawnPauseEnd or tNow) - tNow),
    }, {
      sendRespawnState = true,
    }
  end
  if holdType == nil and player.respawnPaused and type(payload) == "table" then
    local mismatchGoods = payload.goodsId ~= nil and payload.goodsId ~= player.respawnPauseGoodsId
    local mismatchToken = payload.pauseToken ~= nil and payload.pauseToken ~= player.respawnPauseToken
    if mismatchGoods or mismatchToken then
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

  apply_client_seq(player, payload)

  local prevGoodsId = player.respawnPaused and player.respawnPauseGoodsId or nil
  local prevToken = player.respawnPaused and player.respawnPauseToken or nil
  if holdType == "detail" then
    if payload.goodsId == nil or payload.goodsId == player.respawnPauseDetailGoodsId then
      clear_detail_hold(player)
    end
  elseif holdType == "payment" then
    cancel_payment_records(player, payload.goodsId)
  else
    clear_detail_hold(player)
    deactivate_payment_records(player, nil)
  end

  local released = refresh_pause_timer(player, tNow, nil)
  player.respawnPauseStateSeq = (player.respawnPauseStateSeq or 0) + 1
  return {
    handled = true,
    ok = true,
    isPaused = player.respawnPaused == true,
    pauseRemain = player.respawnPaused and math.max(0.0, (player.respawnPauseEnd or tNow) - tNow) or 0.0,
  }, {
    sendRespawnState = true,
    releasedGoodsId = released and prevGoodsId or nil,
    releasedPauseToken = released and prevToken or nil,
  }
end

function Economy:sync_shop_holds(player, now, payload)
  if is_dummy_user(player and player.userId, player) then
    return { handled = true, ok = false, reason = "dummy_forbidden" }, nil
  end
  if not player then
    return { handled = true, ok = false, reason = "missing_player" }, nil
  end
  payload = payload or {}
  local tNow = now or 0.0
  if payload.lifeId ~= nil and player.lifeId ~= nil and payload.lifeId ~= player.lifeId then
    player.respawnPauseStateSeq = (player.respawnPauseStateSeq or 0) + 1
    return {
      handled = true,
      ok = false,
      reason = "life_mismatch",
      isPaused = player.respawnPaused == true,
    }, { sendRespawnState = true }
  end
  if is_stale_client_seq(player, payload) then
    return {
      handled = true,
      ok = false,
      reason = "stale_client_seq",
      isPaused = player.respawnPaused == true,
      pauseRemain = math.max(0.0, (player.respawnPauseEnd or tNow) - tNow),
    }, { sendRespawnState = true }
  end
  apply_client_seq(player, payload)

  if payload.paymentGoodsId ~= nil and not record_payment_intent(self, player, payload.paymentGoodsId, tNow) then
    return { handled = true, ok = false, reason = "unknown_goods", goodsId = payload.paymentGoodsId }, nil
  end
  if payload.detailOpen ~= nil then
    if payload.detailOpen == true and type(payload.detailGoodsId) == "string" then
      local prevDetailGoodsId = player.respawnPauseDetailGoodsId
      local prevDetailLifeId = player.respawnPauseDetailLifeId
      player.respawnPauseDetailActive = true
      player.respawnPauseDetailGoodsId = payload.detailGoodsId
      player.respawnPauseDetailLifeId = player.lifeId
      if prevDetailGoodsId ~= nil and prevDetailGoodsId ~= payload.detailGoodsId then
        deactivate_payment_records(player, prevDetailGoodsId, prevDetailLifeId or player.lifeId)
      end
    elseif payload.detailOpen == false
      and (payload.detailGoodsId == nil or payload.detailGoodsId == player.respawnPauseDetailGoodsId)
    then
      clear_detail_hold(player)
    end
  end
  if type(payload.prevGoodsId) == "string" and payload.prevGoodsId ~= payload.detailGoodsId then
    deactivate_payment_records(player, payload.prevGoodsId, player.lifeId)
  end

  local prevGoodsId = player.respawnPaused and player.respawnPauseGoodsId or nil
  local prevToken = player.respawnPaused and player.respawnPauseToken or nil
  local released = refresh_pause_timer(player, tNow, nil)
  player.respawnPauseStateSeq = (player.respawnPauseStateSeq or 0) + 1
  return {
    handled = true,
    ok = true,
    isPaused = player.respawnPaused == true,
    pauseRemain = player.respawnPaused and math.max(0.0, (player.respawnPauseEnd or tNow) - tNow) or 0.0,
  }, {
    sendRespawnState = true,
    releasedGoodsId = released and prevGoodsId or nil,
    releasedPauseToken = released and prevToken or nil,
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
  if (item.category == "perm_stat" or item.category == "respawn_charm") and player.permLoadFailed then
    return { ok = false, reason = "perm_load_failed", goodsId = goodsId }, nil
  end

  if item.category == "respawn" then
    -- 官方三参数回调无 txId：同款按发起先后 FIFO 消费最早 active 记录。
    -- 无 pending（含本单已消费后的重复回调）一律不执行复活、保级恢复或清暂停。
    local recIndex, rec = find_active_payment_record(player, goodsId, true)
    if recIndex == nil or rec == nil then
      return { ok = false, reason = "unmatched_payment", goodsId = goodsId }, {
        sendRespawnState = true,
      }
    end
    table.remove(player.respawnPaymentRecords, recIndex)
    local respawnEffects = { sendRespawnState = true }
    if not is_record_death_current(player, rec) then
      -- 旧记录所属快照已被更新一次阵亡替换：只消费旧单，不动当前新快照与当前暂停，新单继续留在队列。
      local prevGoodsId = player.respawnPaused and player.respawnPauseGoodsId or nil
      local prevToken = player.respawnPaused and player.respawnPauseToken or nil
      local released = refresh_pause_timer(player, tNow, nil)
      if released then
        respawnEffects.releasedGoodsId = prevGoodsId
        respawnEffects.releasedPauseToken = prevToken
      end
      return { ok = false, reason = "stale_death_snapshot", goodsId = goodsId }, respawnEffects
    end
    local res, effects = apply_paid_respawn_purchase(player, item, txId, tNow)
    effects = effects or {}
    if effects.keepRecovery then
      effects.keepRecoveryDeathSeq = rec.deathSeq
    end
    if res.ok then
      effects.completedGoodsId = goodsId
    end
    return res, effects
  end

  local recordIndex, record = find_active_payment_record(player, goodsId, false)
  if recordIndex == nil and txId == nil and player.respawnPaymentLedgerUsed then
    return { ok = false, reason = "unmatched_payment", goodsId = goodsId }, nil
  end

  local res, effects
  if item.category == "perm_stat" then
    res, effects = apply_perm_stat_purchase(self, player, item, qty, tNow)
  else
    res, effects = apply_respawn_charm_purchase(self, player, item, qty)
  end
  effects = effects or {}

  if recordIndex ~= nil then
    table.remove(player.respawnPaymentRecords, recordIndex)
  end
  if res.ok and not (effects.respawn or effects.keepRecovery) then
    mark_tx_processed(self, txId)
  end
  if res.ok then
    effects.completedGoodsId = goodsId
  end

  local clearedDetail = false
  if record ~= nil
    and record.lifeId == player.lifeId
    and player.respawnPauseDetailActive
    and player.respawnPauseDetailGoodsId == goodsId
    and player.respawnPauseDetailLifeId == player.lifeId
  then
    clear_detail_hold(player)
    clearedDetail = true
  end
  deactivate_payment_records(player, goodsId, player.lifeId)
  local prevGoodsId = player.respawnPaused and player.respawnPauseGoodsId or nil
  local prevToken = player.respawnPaused and player.respawnPauseToken or nil
  local released = refresh_pause_timer(player, tNow, nil)
  player.respawnPauseStateSeq = (player.respawnPauseStateSeq or 0) + 1
  if clearedDetail then
    effects.closedDetailGoodsId = goodsId
  end
  if released then
    effects.releasedGoodsId = prevGoodsId
    effects.releasedPauseToken = prevToken
  end
  effects.sendRespawnState = true
  return res, effects
end

return Economy
