-- 商业化付费复活、支付竞态兜底、复活暂停锁状态机、永久属性上限与持久化（R-004, R-050 ~ R-053）
local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
local Protocol = require("common.protocol.api").Protocol
local Stats = require("common.kernel.api").Stats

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

---兼容早期测试以 (ignoredCtx, player, now, payload) 传入的调用方式，绝不访问首参任何字段
local function unwrap_player_args(a, b, c, d)
  if type(a) == "table" and a.userId == nil and a.isDummy == nil
    and type(b) == "table" and (b.userId ~= nil or b.isDummy ~= nil) then
    return b, c, d
  end
  return a, b, c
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

---初始化单次死亡周期的支付暂停锁状态（单一所有权入口；R-052）
function Economy.init_respawn_pause(player)
  if not player then
    return
  end
  player.respawnPaused = false
  player.respawnPauseEnd = 0.0
  player.respawnPauseStart = 0.0
  player.respawnPauseBudget = Config.RESPAWN_PAUSE_MAX_SECONDS
  player.respawnPauseExhausted = false
end

---清空支付暂停锁状态（复活、离房、沙盒重置统一入口；R-052）
function Economy.clear_respawn_pause(player)
  if not player then
    return
  end
  player.respawnPaused = false
  player.respawnPauseEnd = 0.0
  player.respawnPauseStart = 0.0
  player.respawnPauseBudget = 0.0
  player.respawnPauseExhausted = false
end

---从存储端口读取玩家永久属性（优先保留本进程内曾写盘失败的未落盘记录，并兼容旧存档键名；跳过假人）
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

---记录交易流水已完成（供编排层在消费完付费复活指令后确认幂等）
function Economy:confirm_transaction(txId)
  mark_tx_processed(self, txId)
end

local function recompute_live_perm_stat(player, permKey, deltaSteps, now)
  if player.state ~= Config.PLAYER_STATE.ALIVE then
    return false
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
    local reduced = math.max(
      Config.RESPAWN_CHARM_INSTANT_MIN,
      before - add * Config.RESPAWN_CHARM_REDUCTION
    )
    player.respawnRemain = math.min(before, reduced)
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

local function recover_keep_from_snapshot(player, snap, now, goodsId)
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
  Economy.clear_respawn_pause(player)

  snap.keepRestored = true
  snap.keepRestoredAt = now
  snap.respawnMode = Config.RESPAWN_MODE.KEEP

  local effects = {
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

  return {
    ok = true,
    goodsId = goodsId,
    category = "respawn",
    mode = Config.RESPAWN_MODE.KEEP,
    respawnCount = player.respawnCount,
    recovered = true,
  }, effects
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
        txId = txId,
      },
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
    return recover_keep_from_snapshot(player, snap, now, item.goodsId)
  end

  return { ok = false, reason = "not_dead", goodsId = item.goodsId, mode = mode }, nil
end

---推进死亡倒计时暂停锁状态机（超时结算单一所有权；R-052）
---@return table status { paused = boolean, expired = boolean, sendRespawnState = boolean }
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

---开启死亡倒计时支付暂停锁（同一次死亡周期总计最长 15s，防重复发送续期或超时重锁；R-052）
---返回 (result, effects)，由编排层统一执行 UI 下发与商品弹窗
function Economy:pause_respawn_timer(playerArg, nowArg, payloadArg, legacyPayload)
  local player, now, payload = unwrap_player_args(playerArg, nowArg, payloadArg, legacyPayload)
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
      return {
        handled = true,
        ok = false,
        reason = "already_paused",
        isPaused = true,
        pauseEnd = player.respawnPauseEnd,
        pauseRemain = math.max(0.0, player.respawnPauseEnd - tNow),
      }, nil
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

---取消支付并解除死亡倒计时暂停锁（扣除已消耗预算防止取消后无限重锁；R-052）
---返回 (result, effects)，由编排层统一执行 UI 下发
function Economy:cancel_respawn_pause(playerArg, nowArg, legacyNow)
  local player, now = unwrap_player_args(playerArg, nowArg, legacyNow)
  if is_dummy_user(player and player.userId, player) then
    return { handled = true, ok = false, reason = "dummy_forbidden" }, nil
  end
  if not player or player.state ~= Config.PLAYER_STATE.DEAD then
    return { handled = true, ok = false, reason = "not_dead" }, nil
  end
  local tNow = now or 0.0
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
  return {
    handled = true,
    ok = true,
    isPaused = false,
    pauseRemain = 0.0,
  }, {
    sendRespawnState = true,
  }
end

---处理服务端商业化权威回调（GoodsPurchaseCompleted 唯一发奖入口）
---返回 (result, effects)，由编排层统一执行复活、同步、HUD 与 FX 广播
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

  -- 付费复活需要编排层执行复活成功后通过 confirm_transaction 确认；其他立即生效类当场记录流水幂等
  if res.ok and not (effects and effects.respawn) then
    mark_tx_processed(self, txId)
  end
  return res, effects
end

return Economy
