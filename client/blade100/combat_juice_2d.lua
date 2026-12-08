-- ============================================================================
-- 客户端 2D 战斗动效引擎（CombatJuice2D）
-- 职责：
--   1. Ghost HP 血条滞留与缓动追赶、血量增减边框闪烁与跳字反馈；
--   2. 受击方向加权边缘红晕（4 条贴边 EUIImage）的触发与衰减；
--   3. 定长对象池 Floating Combat Text（FCT）的分配、最老槽位淘汰、上浮与淡出；
--   4. 统一重击判定 is_heavy_hit(event, fallbackMaxHealth)，供 2D HUD 与 3D FxPlayer 复用。
-- 约束：
--   1. 严格复用 EuiPrimitives 脏写原语，静态零冗余属性写入；
--   2. 纯确定性实现，严禁调用 math.random / math.randomseed；
--   3. require 零副作用，支持无完整 HUD 节点树的独立单元测试。
-- ============================================================================

local VisualAssets  = require("client.blade100.visual_assets")
local UiStyle       = require("client.blade100.ui_style")
local EuiPrimitives = require("client.blade100.eui_primitives")

local STYLE        = UiStyle.STYLE
local COLOR        = UiStyle.COLOR
local COMBAT_JUICE = VisualAssets.COMBAT_JUICE or {}

local floor      = math.floor
local ceil       = math.ceil
local abs        = math.abs
local max        = math.max
local min        = math.min
local sqrt       = math.sqrt
local str_format = string.format

local is_finite_number  = EuiPrimitives.is_finite_number
local to_int            = EuiPrimitives.to_int
local to_round_int      = EuiPrimitives.to_round_int
local to_finite         = EuiPrimitives.to_finite
local ids_match         = EuiPrimitives.ids_match
local scale_font        = EuiPrimitives.scaled_font
local set_dirty         = EuiPrimitives.set_dirty
local set_visible       = EuiPrimitives.set_visible
local set_text          = EuiPrimitives.set_text
local set_color         = EuiPrimitives.set_color
local set_opacity       = EuiPrimitives.set_opacity
local set_ghost_percent = EuiPrimitives.set_ghost_percent
local set_position      = EuiPrimitives.set_position

local HP_FLASH_DURATION = 0.35
local HP_DELTA_DURATION = 0.85

local HEAVY_HIT_DAMAGE_THRESHOLD = COMBAT_JUICE.HEAVY_HIT_DAMAGE_THRESHOLD or 25
local HEAVY_HIT_HP_RATIO         = COMBAT_JUICE.HEAVY_HIT_HP_RATIO or 0.25
local GHOST_BAR_HOLD_SECONDS     = COMBAT_JUICE.GHOST_BAR_HOLD_SECONDS or 0.28
local GHOST_BAR_CATCHUP_SPEED    = COMBAT_JUICE.GHOST_BAR_CATCHUP_SPEED or 55.0
local VIGNETTE_BASE_ALPHA        = COMBAT_JUICE.VIGNETTE_BASE_ALPHA or 0.42
local VIGNETTE_MAX_ALPHA         = COMBAT_JUICE.VIGNETTE_MAX_ALPHA or 0.78
local VIGNETTE_DECAY_PER_SEC     = COMBAT_JUICE.VIGNETTE_DECAY_PER_SEC or 1.8

local FCT_POOL_SIZE   = COMBAT_JUICE.FCT_POOL_SIZE or 10
local FCT_LIFETIME    = COMBAT_JUICE.FCT_LIFETIME or 0.75
local FCT_RISE_PIXELS = COMBAT_JUICE.FCT_RISE_PIXELS or 76.0
local FCT_OFFSET_X    = { 0, -54, 54, -92, 92, -30, 30, -76, 76, 0 }
local FCT_OFFSET_Y    = { 0, 14, -10, 22, -18, 8, -14, 18, -8, 12 }

local VIGNETTE_DIRS = {
  { biasKey = "top",    nodeKey = "img_hitVignetteTop",    visKey = "vignetteTopVis",    opKey = "vignetteTopOp" },
  { biasKey = "bottom", nodeKey = "img_hitVignetteBottom", visKey = "vignetteBottomVis", opKey = "vignetteBottomOp" },
  { biasKey = "left",   nodeKey = "img_hitVignetteLeft",   visKey = "vignetteLeftVis",   opKey = "vignetteLeftOp" },
  { biasKey = "right",  nodeKey = "img_hitVignetteRight",  visKey = "vignetteRightVis",  opKey = "vignetteRightOp" },
}

local FCT_OUTLINE_COLOR = { r = 20, g = 22, b = 30, a = 235, _euiKind = "Color" }

local CombatJuice2D = {}
CombatJuice2D.__index = CombatJuice2D

CombatJuice2D.FCT_POOL_SIZE     = FCT_POOL_SIZE
CombatJuice2D.FCT_OUTLINE_COLOR = FCT_OUTLINE_COLOR
CombatJuice2D.VIGNETTE_DIRS     = VIGNETTE_DIRS

---统一重击判定：伤害绝对值达到阈值，或占最大生命值比例达到阈值即视为重击
function CombatJuice2D.is_heavy_hit(event, fallbackMaxHealth)
  if type(event) ~= "table" then
    return false
  end
  local dmg = max(0, to_finite(event.damage, 0))
  if dmg <= 0 then
    return false
  end
  if dmg >= HEAVY_HIT_DAMAGE_THRESHOLD then
    return true
  end
  local maxHp = to_finite(event.maxHealth, 0)
  if maxHp <= 0 then
    maxHp = to_finite(fallbackMaxHealth, 0)
  end
  return maxHp > 0 and (dmg / maxHp) >= HEAVY_HIT_HP_RATIO
end

local function build_fct_slots(fctLabels, layout)
  local slots = {}
  if type(fctLabels) ~= "table" then
    return slots
  end
  local sw = (layout and layout.sw) or 1920
  local sh = (layout and layout.sh) or 1080
  local scale = (layout and layout.scale) or 1.0
  local initX, initY = sw * 0.5, sh * 0.5
  for i = 1, #fctLabels do
    local node = fctLabels[i]
    slots[i] = {
      node        = node,
      active      = false,
      seq         = 0,
      spawnTime   = 0.0,
      duration    = FCT_LIFETIME,
      baseX       = initX,
      baseY       = initY,
      driftX      = 0.0,
      riseY       = FCT_RISE_PIXELS * scale,
      visKey      = "fctVis_" .. i,
      opKey       = "fctOp_" .. i,
      textKey     = "fctText_" .. i,
      colorKey    = "fctColor_" .. i,
      fontSizeKey = "fctFs_" .. i,
      posKey      = "fctPos_" .. i,
    }
  end
  return slots
end

local function init_cache(nodes)
  local cache = {}
  if nodes and nodes.bar_hpGhost and is_finite_number(nodes.bar_hpGhost.Percent) then
    cache.hpGhostPercent = nodes.bar_hpGhost.Percent
  end
  if nodes and nodes.panel_topBarOuter and nodes.panel_topBarOuter.Color ~= nil then
    cache.hpOuterColor = EuiPrimitives.color_key(STYLE.WOOD_OUTER_COLOR)
  end
  if nodes and nodes.label_hpDelta then
    if nodes.label_hpDelta.Visible == false then
      cache.hpDeltaVisible = false
    end
    if nodes.label_hpDelta.Text == "" then
      cache.hpDeltaText = ""
    end
    if is_finite_number(nodes.label_hpDelta.Opacity) then
      cache.hpDeltaOpacity = nodes.label_hpDelta.Opacity
    end
  end
  if nodes then
    for i = 1, #VIGNETTE_DIRS do
      local d = VIGNETTE_DIRS[i]
      local n = nodes[d.nodeKey]
      if n then
        if n.Visible == false then
          cache[d.visKey] = false
        end
        if is_finite_number(n.Opacity) then
          cache[d.opKey] = n.Opacity
        end
      end
    end
  end
  return cache
end

function CombatJuice2D.new(opts)
  opts = opts or {}
  local self = setmetatable({}, CombatJuice2D)
  self.nodes = opts.nodes or {}
  self.api = opts.api or EuiPrimitives.build_api()
  self.layout = opts.layout or { sw = 1920, sh = 1080, scale = 1.0 }
  self._localUserId = opts.localUserId
  self._lastMaxHealth = to_finite(opts.defaultMaxHealth, 0)
  self:reset()
  return self
end

function CombatJuice2D:reset()
  self._cache = init_cache(self.nodes)
  self._lastNow = nil
  self._hpTargetPct = 100
  self._hpGhostPct = 100
  self._hpGhostHoldUntil = 0.0
  self._hpGhostInitialized = false
  self._lastHealthVal = nil
  self._hpFlashRemain = 0.0
  self._hpFlashKind = nil
  self._hpDeltaRemain = 0.0
  self._vignetteAlpha = 0.0
  self._vignetteBias = { top = 1.0, bottom = 1.0, left = 1.0, right = 1.0 }
  self._fctSlots = build_fct_slots(self.nodes.fctLabels, self.layout)
  self._fctSeq = 0
end

function CombatJuice2D:set_local_user_id(localUserId)
  self._localUserId = localUserId
end

---同步血量并驱动 Ghost HP 滞留/回血同步、边框闪色与增减跳字
function CombatJuice2D:sync_hp(healthVal, maxHealthVal, now)
  if is_finite_number(now) then
    self._lastNow = now
  end
  local health = max(0, to_finite(healthVal, 0))
  local maxHealth = max(1, to_finite(maxHealthVal, 100))
  self._lastMaxHealth = maxHealth

  local hpPct = max(0, min(100, (health / maxHealth) * 100))
  local nodes = self.nodes
  local cache = self._cache
  local api = self.api
  local tNow = self._lastNow or 0.0

  if not self._hpGhostInitialized then
    self._hpGhostInitialized = true
    self._hpTargetPct = hpPct
    self._hpGhostPct = hpPct
    self._hpGhostHoldUntil = tNow
    set_ghost_percent(cache, "hpGhostPercent", nodes.bar_hpGhost, hpPct, true)
  elseif hpPct < self._hpTargetPct then
    if self._hpGhostPct < self._hpTargetPct then
      self._hpGhostPct = self._hpTargetPct
      set_ghost_percent(cache, "hpGhostPercent", nodes.bar_hpGhost, self._hpGhostPct, true)
    end
    self._hpGhostHoldUntil = tNow + GHOST_BAR_HOLD_SECONDS
    self._hpTargetPct = hpPct
  else
    self._hpTargetPct = hpPct
    if hpPct >= self._hpGhostPct then
      self._hpGhostPct = hpPct
      set_ghost_percent(cache, "hpGhostPercent", nodes.bar_hpGhost, hpPct, true)
    end
  end

  local hpCurInt = to_int(ceil(health), 0)
  local hpMaxInt = to_int(ceil(maxHealth), 100)
  if self._lastHealthVal ~= nil and hpCurInt ~= self._lastHealthVal then
    local diff = hpCurInt - self._lastHealthVal
    if diff < 0 then
      self._hpFlashRemain = HP_FLASH_DURATION
      self._hpFlashKind = "damage"
      self._hpDeltaRemain = HP_DELTA_DURATION
      set_color(cache, "hpOuterColor", nodes.panel_topBarOuter, COLOR.HP_FLASH_DAMAGE, api)
      set_text(cache, "hpDeltaText", nodes.label_hpDelta, str_format("-%d", -diff))
      set_color(cache, "hpDeltaColor", nodes.label_hpDelta, COLOR.FCT_VICTIM, api, "TextColor")
      set_opacity(cache, "hpDeltaOpacity", nodes.label_hpDelta, 1.0)
      set_visible(cache, "hpDeltaVisible", nodes.label_hpDelta, true)
    elseif diff > 0 then
      self._hpFlashRemain = HP_FLASH_DURATION
      self._hpFlashKind = "heal"
      self._hpDeltaRemain = HP_DELTA_DURATION
      set_color(cache, "hpOuterColor", nodes.panel_topBarOuter, COLOR.HP_FLASH_HEAL, api)
      set_text(cache, "hpDeltaText", nodes.label_hpDelta, str_format("+%d", diff))
      set_color(cache, "hpDeltaColor", nodes.label_hpDelta, COLOR.FCT_HEAL, api, "TextColor")
      set_opacity(cache, "hpDeltaOpacity", nodes.label_hpDelta, 1.0)
      set_visible(cache, "hpDeltaVisible", nodes.label_hpDelta, true)
    end
  end
  self._lastHealthVal = hpCurInt

  return hpPct, hpCurInt, hpMaxInt
end

---触发受击方向加权边缘红晕
function CombatJuice2D:trigger_damage_vignette(ev)
  if type(ev) ~= "table" then
    return
  end
  local nodes = self.nodes
  local cache = self._cache
  local maxHp = to_finite(ev.maxHealth, 0)
  if maxHp <= 0 then
    maxHp = self._lastMaxHealth or 0
  end
  maxHp = max(1, maxHp)
  local dmg = max(0, to_finite(ev.damage, 0))
  local ratio = max(0, min(1, dmg / maxHp))

  local heavyRatio = max(0.05, HEAVY_HIT_HP_RATIO)
  local intensity = min(1.0, ratio / heavyRatio)
  local targetAlpha = VIGNETTE_BASE_ALPHA + (VIGNETTE_MAX_ALPHA - VIGNETTE_BASE_ALPHA) * intensity

  self._vignetteAlpha = max(self._vignetteAlpha or 0.0, targetAlpha)

  local dx = ev.hitDirX
  local dz = ev.hitDirZ
  if not is_finite_number(dx) or not is_finite_number(dz) then
    if is_finite_number(ev.x) and is_finite_number(ev.z) and is_finite_number(ev.attackerX) and is_finite_number(ev.attackerZ) then
      dx = ev.x - ev.attackerX
      dz = ev.z - ev.attackerZ
    end
  end

  local bias = self._vignetteBias
  if is_finite_number(dx) and is_finite_number(dz) then
    local len = sqrt(dx * dx + dz * dz)
    if len > 1e-6 then
      local nx = dx / len
      local nz = dz / len
      -- hitDir 由攻击者指向受击者，来向取反；EggyUI 屏幕 +X 向右、+Y 向上（对应世界 -Z）
      local inScreenX = -nx
      local inScreenY = nz
      bias.right  = 0.65 + 0.35 * max(0, inScreenX)
      bias.left   = 0.65 + 0.35 * max(0, -inScreenX)
      bias.top    = 0.65 + 0.35 * max(0, inScreenY)
      bias.bottom = 0.65 + 0.35 * max(0, -inScreenY)
    else
      bias.top, bias.bottom, bias.left, bias.right = 1.0, 1.0, 1.0, 1.0
    end
  else
    bias.top, bias.bottom, bias.left, bias.right = 1.0, 1.0, 1.0, 1.0
  end

  local alpha = self._vignetteAlpha
  for i = 1, #VIGNETTE_DIRS do
    local d = VIGNETTE_DIRS[i]
    local node = nodes[d.nodeKey]
    local op = max(0.0, min(1.0, alpha * (bias[d.biasKey] or 1.0)))
    set_visible(cache, d.visKey, node, true)
    set_opacity(cache, d.opKey, node, op)
  end
end

---从定长 FCT 对象池分配槽位（池满按最老 spawnTime/seq 淘汰）并激活飘字
function CombatJuice2D:spawn_fct(text, colorRgb, fontSize, originX, originY, spawnNow)
  local slots = self._fctSlots
  if not slots or #slots == 0 then
    return nil
  end

  local chosen = nil
  for i = 1, #slots do
    if not slots[i].active then
      chosen = slots[i]
      break
    end
  end
  if not chosen then
    local oldest = slots[1]
    for i = 2, #slots do
      local s = slots[i]
      if s.spawnTime < oldest.spawnTime or (s.spawnTime == oldest.spawnTime and s.seq < oldest.seq) then
        oldest = s
      end
    end
    chosen = oldest
  end

  local scale = (self.layout and self.layout.scale) or 1.0
  self._fctSeq = (self._fctSeq or 0) + 1
  local offsetIdx = ((self._fctSeq - 1) % #FCT_OFFSET_X) + 1
  local offX = FCT_OFFSET_X[offsetIdx] * scale
  local offY = FCT_OFFSET_Y[offsetIdx] * scale
  local baseX = originX + offX
  local baseY = originY + offY

  chosen.active = true
  chosen.seq = self._fctSeq
  chosen.spawnTime = is_finite_number(spawnNow) and spawnNow or (self._lastNow or 0.0)
  chosen.duration = FCT_LIFETIME
  chosen.baseX = baseX
  chosen.baseY = baseY
  chosen.driftX = offX * 0.25
  chosen.riseY = FCT_RISE_PIXELS * scale

  local node = chosen.node
  if not node then
    return chosen
  end

  local cache = self._cache
  local api = self.api
  set_text(cache, chosen.textKey, node, text)
  set_color(cache, chosen.colorKey, node, colorRgb, api, "TextColor")
  set_dirty(cache, chosen.fontSizeKey, scale_font(fontSize, scale), node, "FontSize")
  set_position(cache, chosen.posKey, node, baseX, baseY, api)
  set_opacity(cache, chosen.opKey, node, 1.0)
  set_visible(cache, chosen.visKey, node, true)
  return chosen
end

---处理单条战斗事件的 2D 动效（仅响应本地玩家参与事件，旁观/路人事件绝不占用槽位）
function CombatJuice2D:process_combat_juice(ev, localId, tNow)
  if type(ev) ~= "table" or localId == nil then
    return
  end
  local layout = self.layout
  if not layout then
    return
  end
  local sw, sh = layout.sw, layout.sh
  local cx = sw * 0.5
  local evType = ev.type

  if evType == "player_hit" then
    local dmg = to_round_int(max(0, to_finite(ev.damage, 0)), 0)
    local isHeavy = CombatJuice2D.is_heavy_hit(ev, self._lastMaxHealth)

    if ids_match(ev.attackerId, localId) then
      local txt = isHeavy and str_format("-%d!", dmg) or str_format("-%d", dmg)
      local clr = isHeavy and COLOR.FCT_ATTACK_HEAVY or COLOR.FCT_ATTACK
      local fs = isHeavy and 32 or 26
      self:spawn_fct(txt, clr, fs, cx, sh * 0.58, tNow)
    end
    if ids_match(ev.victimId, localId) then
      self:spawn_fct(str_format("-%d", dmg), COLOR.FCT_VICTIM, 28, cx, sh * 0.42, tNow)
      self:trigger_damage_vignette(ev)
    end
  elseif evType == "ice_hit" then
    if ids_match(ev.attackerId, localId) then
      local dmg = to_round_int(max(0, to_finite(ev.damage, 0)), 0)
      self:spawn_fct(str_format("-%d", dmg), COLOR.FCT_ICE, 24, cx, sh * 0.56, tNow)
    end
  elseif evType == "blade_break" then
    if ids_match(ev.ownerId, localId) then
      self:spawn_fct("断刀!", COLOR.FCT_BREAK, 28, cx, sh * 0.46, tNow)
    end
  elseif evType == "player_kill" then
    if ids_match(ev.killerId, localId) then
      local txt = ev.isDoubleKill and "双杀!" or "击杀!"
      self:spawn_fct(txt, COLOR.FCT_KILL, 34, cx, sh * 0.62, tNow)
    end
  elseif evType == "ice_break" then
    if ids_match(ev.killerId, localId) then
      local healAmt = floor(to_finite(ev.healAmount, 0))
      if healAmt > 0 then
        self:spawn_fct(str_format("+%d", healAmt), COLOR.FCT_HEAL, 26, cx, sh * 0.50, tNow)
      end
    end
  elseif evType == "loot_drop_pickup" then
    if ids_match(ev.userId, localId) then
      local healAmt = floor(to_finite(ev.healAmount, 0))
      if healAmt > 0 then
        self:spawn_fct(str_format("+%d", healAmt), COLOR.FCT_HEAL, 26, cx, sh * 0.50, tNow)
      end
    end
  end
end

---入口：推送单条 FX 事件并触发 2D 动效
function CombatJuice2D:push_fx_event(ev, localUserId, now)
  if type(ev) ~= "table" then
    return
  end
  local tNow = is_finite_number(now) and now or (self._lastNow or 0)
  if is_finite_number(now) then
    self._lastNow = now
  end

  local effLocalId = localUserId
  if effLocalId ~= nil then
    self._localUserId = effLocalId
  else
    effLocalId = self._localUserId
  end

  self:process_combat_juice(ev, effLocalId, tNow)
end

---按帧推进 Ghost HP 缓动、边框闪色/跳字、边缘红晕衰减与 FCT 飘字池
function CombatJuice2D:step(now, dt)
  local hasNow = is_finite_number(now)
  local hasDt = is_finite_number(dt) and dt > 0
  local prevNow = self._lastNow
  local effDt = 0
  if hasDt then
    effDt = dt
  elseif hasNow and prevNow ~= nil then
    effDt = max(0, now - prevNow)
  end

  local tNow
  if hasNow then
    tNow = now
    self._lastNow = now
  elseif effDt > 0 then
    tNow = (prevNow or 0) + effDt
    self._lastNow = tNow
  else
    tNow = prevNow or 0
  end

  local nodes = self.nodes
  local cache = self._cache
  local api = self.api

  -- 1. 血条 Ghost Bar 延迟追赶与增减动效衰减
  if self._hpGhostInitialized and self._hpGhostPct > self._hpTargetPct and effDt > 0 and tNow >= (self._hpGhostHoldUntil or 0) then
    self._hpGhostPct = max(self._hpTargetPct, self._hpGhostPct - GHOST_BAR_CATCHUP_SPEED * effDt)
    local reached = (self._hpGhostPct <= self._hpTargetPct + 1e-6)
    if reached then
      self._hpGhostPct = self._hpTargetPct
    end
    set_ghost_percent(cache, "hpGhostPercent", nodes.bar_hpGhost, self._hpGhostPct, reached)
  end

  if (self._hpFlashRemain or 0) > 0 and effDt > 0 then
    self._hpFlashRemain = max(0.0, self._hpFlashRemain - effDt)
    if self._hpFlashRemain <= 0 then
      self._hpFlashKind = nil
      set_color(cache, "hpOuterColor", nodes.panel_topBarOuter, STYLE.WOOD_OUTER_COLOR, api)
    end
  end

  if (self._hpDeltaRemain or 0) > 0 and effDt > 0 then
    self._hpDeltaRemain = max(0.0, self._hpDeltaRemain - effDt)
    if self._hpDeltaRemain <= 0 then
      set_visible(cache, "hpDeltaVisible", nodes.label_hpDelta, false)
      set_opacity(cache, "hpDeltaOpacity", nodes.label_hpDelta, 0.0)
    else
      local ratio = self._hpDeltaRemain / HP_DELTA_DURATION
      local op = (ratio < 0.4) and max(0.0, min(1.0, ratio / 0.4)) or 1.0
      set_opacity(cache, "hpDeltaOpacity", nodes.label_hpDelta, op)
    end
  end

  -- 2. 受击边缘红晕衰减（归零时强制 Visible = false）
  if (self._vignetteAlpha or 0) > 0 and effDt > 0 then
    self._vignetteAlpha = max(0.0, self._vignetteAlpha - VIGNETTE_DECAY_PER_SEC * effDt)
    if self._vignetteAlpha <= 0 then
      self._vignetteAlpha = 0.0
      for i = 1, #VIGNETTE_DIRS do
        local d = VIGNETTE_DIRS[i]
        local node = nodes[d.nodeKey]
        set_visible(cache, d.visKey, node, false)
        set_opacity(cache, d.opKey, node, 0.0)
      end
    else
      local bias = self._vignetteBias
      local alpha = self._vignetteAlpha
      for i = 1, #VIGNETTE_DIRS do
        local d = VIGNETTE_DIRS[i]
        local node = nodes[d.nodeKey]
        set_opacity(cache, d.opKey, node, max(0.0, min(1.0, alpha * (bias[d.biasKey] or 1.0))))
      end
    end
  end

  -- 3. 定长 FCT 对象池步进（EggyUI +Y 向上，缓出上浮 + 尾段 40% 淡出）
  local slots = self._fctSlots
  if slots then
    for i = 1, #slots do
      local slot = slots[i]
      if slot.active then
        local dur = slot.duration
        local progress = (dur > 0) and ((tNow - slot.spawnTime) / dur) or 1.0
        if progress < 0 then
          progress = 0
        end
        if progress >= 1.0 then
          slot.active = false
          set_visible(cache, slot.visKey, slot.node, false)
          set_opacity(cache, slot.opKey, slot.node, 0.0)
        else
          local inv = 1.0 - progress
          local easeOut = 1.0 - inv * inv
          local newX = slot.baseX + slot.driftX * progress
          local newY = slot.baseY + slot.riseY * easeOut
          set_position(cache, slot.posKey, slot.node, newX, newY, api)
          local newOp = 1.0
          if progress >= 0.6 then
            newOp = max(0.0, min(1.0, 1.0 - (progress - 0.6) / 0.4))
          end
          set_opacity(cache, slot.opKey, slot.node, newOp)
        end
      end
    end
  end
end

return CombatJuice2D
