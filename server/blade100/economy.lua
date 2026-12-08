-- 商业化付费复活、支付竞态兜底、永久属性上限与持久化（R-004, R-050 ~ R-053）
local Config = require("common.blade100.config")
local Geometry = require("common.blade100.geometry")
local Protocol = require("common.blade100.protocol")
local Stats = require("common.blade100.stats")

local Economy = {}
Economy.__index = Economy

local TIME_EPS = 1e-9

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

---解析商品元数据（不存在则返回 nil）
function Economy:resolve_goods(goodsId)
  if type(goodsId) ~= "string" or goodsId == "" then
    return nil
  end
  return self.catalogById[goodsId]
end

---构造用于写入 Blade100_Perm_v1 的独立持久化记录
function Economy.build_perm_record(player)
  return {
    version = 1,
    permStats = Stats.copy_stats(player and player.permStats, Config.MAX_PERM_STEPS),
    permRespawnCharmCount = Stats.clamp(
      player and player.permRespawnCharmCount or 0,
      0,
      Config.MAX_RESPAWN_CHARMS
    ),
  }
end

---从 Host 读取玩家永久属性（优先保留本进程内曾写盘失败的未落盘记录，并兼容旧存档键名；跳过假人）
function Economy:load_player_perm(host, userId)
  if Config.is_dummy_user_id(userId) then
    return Stats.copy_stats(nil, Config.MAX_PERM_STEPS), 0, false, true
  end
  local pending = self.pendingDirty[userId]
  if pending then
    return Stats.copy_stats(pending.permStats, Config.MAX_PERM_STEPS),
      Stats.clamp(pending.permRespawnCharmCount or 0, 0, Config.MAX_RESPAWN_CHARMS),
      true,
      true
  end

  local saved, loadOk = nil, true
  if host and host.load_perm then
    local callOk, res, okFlag = pcall(host.load_perm, userId)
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
  return permStats, Stats.clamp(charms, 0, Config.MAX_RESPAWN_CHARMS), false, loadOk
end

---标记玩家永久资产存在未持久化变更（假人隔离）
function Economy:mark_dirty(player)
  if not player or not player.userId or player.permLoadFailed or is_dummy_user(player.userId, player) then
    return
  end
  player.permDirty = true
  self.pendingDirty[player.userId] = Economy.build_perm_record(player)
end

local function flush_record(self, host, userId, record, player)
  if player and player.permLoadFailed then
    return false, "perm_load_failed"
  end
  if not host or not host.save_perm then
    return false, "save_perm_unavailable"
  end
  local ok, err = host.save_perm(userId, record)
  if ok then
    self.pendingDirty[userId] = nil
    if player then
      player.permDirty = false
    end
    return true, nil
  end
  self.pendingDirty[userId] = record
  if player then
    player.permDirty = true
  end
  return false, err
end

---将单个玩家的脏永久资产写入 Blade100_Perm_v1（无变更时不写库；读档失败禁止覆写；假人隔离）
function Economy:flush_player(player, host)
  if not player or not player.userId or is_dummy_user(player.userId, player) then
    return true, 0
  end
  if player.permLoadFailed then
    return false, 0, "perm_load_failed"
  end
  local uid = player.userId
  if not player.permDirty and not self.pendingDirty[uid] then
    return true, 0
  end
  local record = Economy.build_perm_record(player)
  local ok, err = flush_record(self, host, uid, record, player)
  return ok, ok and 1 or 0, err
end

---关服前全量刷盘所有在线脏玩家及离房失败残留脏记录（R-053）
function Economy:flush_all(players, host)
  local recordsByUid = {}
  local uids = {}

  for uid, player in pairs(players or {}) do
    if (not is_dummy_user(uid, player)) and (not player.permLoadFailed) and (player.permDirty or self.pendingDirty[uid]) then
      recordsByUid[uid] = {
        record = Economy.build_perm_record(player),
        player = player,
      }
      uids[#uids + 1] = uid
    end
  end

  for uid, pending in pairs(self.pendingDirty) do
    if (not Config.is_dummy_user_id(uid)) and (not recordsByUid[uid]) then
      recordsByUid[uid] = {
        record = {
          version = pending.version or 1,
          permStats = Stats.copy_stats(pending.permStats, Config.MAX_PERM_STEPS),
          permRespawnCharmCount = Stats.clamp(pending.permRespawnCharmCount or 0, 0, Config.MAX_RESPAWN_CHARMS),
        },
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
    local ok = flush_record(self, host, uid, entry.record, entry.player)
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

local function sync_perm_stat_live(runtime, player, permKey, deltaSteps, now)
  if player.state ~= Config.PLAYER_STATE.ALIVE then
    return
  end
  local isSlowed = (player.slowEnd or 0.0) > now
  local oldMaxHp = player.stats and player.stats.maxHealth or Config.BASE_MAX_HEALTH
  local oldOmega = player.stats and player.stats.bladeSpeedRad or 0.0
  player.stats = Stats.compute(player.permStats, player.runStats, isSlowed)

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

  runtime:_sync_player(player, now)
end

local function apply_perm_stat_purchase(self, runtime, player, item, qty, now)
  local key = item.permKey
  local current = player.permStats and player.permStats[key] or 0
  if current >= Config.MAX_PERM_STEPS then
    return { ok = false, reason = "perm_stat_capped", goodsId = item.goodsId, permKey = key }
  end

  local add = math.min(qty, Config.MAX_PERM_STEPS - current)
  player.permStats[key] = current + add
  self:mark_dirty(player)

  sync_perm_stat_live(runtime, player, key, add, now)
  runtime:_send_hud(player, now)
  if player.state == Config.PLAYER_STATE.DEAD then
    runtime:_send_respawn_state(player, now)
  end
  if runtime.host.broadcast_fx then
    runtime.host.broadcast_fx(Protocol.pack_fx_batch({
      Protocol.build_fx_event(Protocol.FX_EVENT_TYPE.PERM_ITEM_PURCHASED, {
        userId = player.userId,
        goodsId = item.goodsId,
        category = item.category,
        permKey = key,
        newValue = player.permStats[key],
        label = item.label,
      }),
    }))
  end

  return {
    ok = true,
    goodsId = item.goodsId,
    category = item.category,
    permKey = key,
    granted = add,
    newValue = player.permStats[key],
  }
end

local function apply_respawn_charm_purchase(self, runtime, player, item, qty, now)
  local current = player.permRespawnCharmCount or 0
  if current >= Config.MAX_RESPAWN_CHARMS then
    return { ok = false, reason = "respawn_charm_capped", goodsId = item.goodsId }
  end

  local add = math.min(qty, Config.MAX_RESPAWN_CHARMS - current)
  player.permRespawnCharmCount = current + add
  self:mark_dirty(player)

  if player.state == Config.PLAYER_STATE.DEAD then
    local before = math.max(0.0, player.respawnRemain or 0.0)
    local reduced = math.max(
      Config.RESPAWN_CHARM_INSTANT_MIN,
      before - add * Config.RESPAWN_CHARM_REDUCTION
    )
    player.respawnRemain = math.min(before, reduced)
    player.respawnUiBucket = (player.respawnRemain > TIME_EPS)
      and math.ceil(player.respawnRemain - TIME_EPS)
      or 0
    runtime:_send_respawn_state(player, now)
  end

  runtime:_send_hud(player, now)
  if runtime.host.broadcast_fx then
    runtime.host.broadcast_fx(Protocol.pack_fx_batch({
      Protocol.build_fx_event(Protocol.FX_EVENT_TYPE.PERM_ITEM_PURCHASED, {
        userId = player.userId,
        goodsId = item.goodsId,
        category = item.category,
        newValue = player.permRespawnCharmCount,
        respawnRemain = player.respawnRemain,
        label = item.label,
      }),
    }))
  end

  return {
    ok = true,
    goodsId = item.goodsId,
    category = item.category,
    granted = add,
    newValue = player.permRespawnCharmCount,
    respawnRemain = player.respawnRemain,
  }
end

local function recover_keep_from_snapshot(runtime, player, snap, now, goodsId)
  player.runStats = Stats.copy_stats(snap.runStats)
  player.heldItem = snap.heldItem or ""
  local isSlowed = (player.slowEnd or 0.0) > now
  player.stats = Stats.compute(player.permStats, player.runStats, isSlowed)
  player.health = player.stats.maxHealth
  Stats.refill_blades(player)
  if player.anchor then
    Geometry.set_omega_keep_phase(player.anchor, now, player.stats.bladeSpeedRad)
  end
  player.shieldEnd = math.max(player.shieldEnd or 0.0, now + Config.SPAWN_SHIELD_DURATION)
  player.respawnPaused = false
  player.respawnPauseEnd = 0.0

  snap.keepRestored = true
  snap.keepRestoredAt = now
  snap.respawnMode = Config.RESPAWN_MODE.KEEP

  runtime:_sync_player(player, now)
  runtime:_send_hud(player, now)
  if runtime.host.broadcast_fx then
    runtime.host.broadcast_fx(Protocol.pack_fx_batch({
      Protocol.build_fx_event(Protocol.FX_EVENT_TYPE.KEEP_RESPAWN_RESTORED, {
        userId = player.userId,
        mode = Config.RESPAWN_MODE.KEEP,
        deathId = snap.deathId,
      }),
    }))
  end

  return {
    ok = true,
    goodsId = goodsId,
    category = "respawn",
    mode = Config.RESPAWN_MODE.KEEP,
    respawnCount = player.respawnCount,
    recovered = true,
  }
end

local function apply_paid_respawn_purchase(runtime, player, item, now)
  local mode = item.respawnMode
  if player.state == Config.PLAYER_STATE.DEAD then
    local res = runtime:respawn_player(player, mode, now, {
      restoreSnapshot = (mode == Config.RESPAWN_MODE.KEEP),
    })
    if not res or not res.respawned then
      return { ok = false, reason = res and res.reason or "respawn_failed", goodsId = item.goodsId }
    end
    if mode == Config.RESPAWN_MODE.KEEP and player.deathSnapshot then
      player.deathSnapshot.keepRestored = true
      player.deathSnapshot.keepRestoredAt = now
    end
    return {
      ok = true,
      goodsId = item.goodsId,
      category = item.category,
      mode = mode,
      respawnCount = res.respawnCount,
      recovered = false,
    }
  end

  if mode == Config.RESPAWN_MODE.KEEP and player.state == Config.PLAYER_STATE.ALIVE then
    local snap = player.deathSnapshot
    if not snap then
      return { ok = false, reason = "not_dead", goodsId = item.goodsId, mode = mode }
    end
    if snap.keepRestored then
      return { ok = false, reason = "already_restored", goodsId = item.goodsId, mode = mode }
    end
    if snap.respawnMode ~= Config.RESPAWN_MODE.AUTO or not snap.autoRespawnAt then
      return { ok = false, reason = "not_auto_respawn", goodsId = item.goodsId, mode = mode }
    end
    if (now - snap.autoRespawnAt) > (Config.DEATH_SNAPSHOT_GRACE_SECONDS + TIME_EPS) then
      return { ok = false, reason = "grace_window_expired", goodsId = item.goodsId, mode = mode }
    end
    return recover_keep_from_snapshot(runtime, player, snap, now, item.goodsId)
  end

  return { ok = false, reason = "not_dead", goodsId = item.goodsId, mode = mode }
end

---开启死亡倒计时支付暂停锁（同一次死亡周期总计最长 15s，防重复发送续期或超时重锁；R-052）
function Economy:pause_respawn_timer(runtime, player, now, payload)
  if is_dummy_user(player and player.userId, player) then
    return { handled = true, ok = false, reason = "dummy_forbidden" }
  end
  if not player or player.state ~= Config.PLAYER_STATE.DEAD then
    return { handled = true, ok = false, reason = "not_dead" }
  end

  local tNow = now or runtime.host.now()

  if player.respawnPaused then
    if (player.respawnPauseEnd or 0.0) > (tNow + TIME_EPS) then
      return {
        handled = true,
        ok = false,
        reason = "already_paused",
        isPaused = true,
        pauseEnd = player.respawnPauseEnd,
        pauseRemain = math.max(0.0, player.respawnPauseEnd - tNow),
      }
    end
    player.respawnPaused = false
    player.respawnPauseEnd = 0.0
    player.respawnPauseStart = 0.0
    player.respawnPauseBudget = 0.0
    player.respawnPauseExhausted = true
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
    }
  end

  local reqDur = payload and tonumber(payload.duration) or Config.RESPAWN_PAUSE_MAX_SECONDS
  if not reqDur or reqDur <= 0 then
    reqDur = Config.RESPAWN_PAUSE_MAX_SECONDS
  end
  local dur = math.min(Config.RESPAWN_PAUSE_MAX_SECONDS, budget, reqDur)

  player.respawnPaused = true
  player.respawnPauseStart = tNow
  player.respawnPauseEnd = tNow + dur
  runtime:_send_respawn_state(player, tNow)

  if payload and payload.prompt == true and payload.goodsId and runtime.host.prompt_goods then
    local item = self:resolve_goods(payload.goodsId)
    local isPermCategory = item and (item.category == "perm_stat" or item.category == "respawn_charm")
    local capped = item and (
      (item.category == "perm_stat" and Stats.is_perm_stat_capped(player.permStats, item.permKey))
      or (item.category == "respawn_charm" and Stats.is_respawn_charm_capped(player.permRespawnCharmCount))
    )
    if (not capped) and not (isPermCategory and player.permLoadFailed) then
      runtime.host.prompt_goods(player.userId, payload.goodsId)
    end
  end

  return {
    handled = true,
    ok = true,
    isPaused = true,
    pauseEnd = player.respawnPauseEnd,
    pauseRemain = dur,
  }
end

---取消支付并解除死亡倒计时暂停锁（扣除已消耗预算防止取消后无限重锁；R-052）
function Economy:cancel_respawn_pause(runtime, player, now)
  if is_dummy_user(player and player.userId, player) then
    return { handled = true, ok = false, reason = "dummy_forbidden" }
  end
  if not player or player.state ~= Config.PLAYER_STATE.DEAD then
    return { handled = true, ok = false, reason = "not_dead" }
  end
  local tNow = now or runtime.host.now()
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
  runtime:_send_respawn_state(player, tNow)
  return {
    handled = true,
    ok = true,
    isPaused = false,
    pauseRemain = 0.0,
  }
end

---处理服务端商业化权威回调（GoodsPurchaseCompleted 唯一发奖入口）
function Economy:process_purchase(runtime, userId, goodsId, count, txId, now)
  if not userId then
    return { ok = false, reason = "missing_user" }
  end
  if Config.is_dummy_user_id(userId) then
    return { ok = false, reason = "dummy_forbidden" }
  end
  if is_tx_duplicate(self, txId) then
    return { ok = false, duplicate = true, reason = "duplicate_transaction", txId = txId }
  end

  local item = self:resolve_goods(goodsId)
  if not item then
    return { ok = false, reason = "unknown_goods", goodsId = goodsId }
  end

  local qty = (count == nil) and 1 or tonumber(count)
  if not qty or qty <= 0 then
    return { ok = false, reason = "invalid_quantity" }
  end
  qty = math.floor(qty)
  if qty <= 0 then
    return { ok = false, reason = "invalid_quantity" }
  end

  local player = runtime:get_player(userId)
  if not player then
    return { ok = false, reason = "missing_player" }
  end
  if player.isDummy == true or Config.is_dummy_user_id(player.userId) then
    return { ok = false, reason = "dummy_forbidden" }
  end

  local tNow = now or runtime.host.now()
  local res
  if item.category == "perm_stat" or item.category == "respawn_charm" then
    if player.permLoadFailed then
      return { ok = false, reason = "perm_load_failed", goodsId = goodsId }
    end
    if item.category == "perm_stat" then
      res = apply_perm_stat_purchase(self, runtime, player, item, qty, tNow)
    else
      res = apply_respawn_charm_purchase(self, runtime, player, item, qty, tNow)
    end
  elseif item.category == "respawn" then
    res = apply_paid_respawn_purchase(runtime, player, item, tNow)
  else
    res = { ok = false, reason = "unsupported_goods", goodsId = goodsId }
  end

  if res.ok then
    mark_tx_processed(self, txId)
  end
  return res
end

return Economy
