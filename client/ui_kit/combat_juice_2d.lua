local VisualAssets  = require("client.ui_kit.visual_assets")
local UiStyle       = require("client.ui_kit.ui_style")
local EuiPrimitives = require("client.ui_kit.eui_primitives")

local COLOR        = UiStyle.COLOR
local COMBAT_JUICE = VisualAssets.COMBAT_JUICE or {}

local floor      = math.floor
local ceil       = math.ceil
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
local set_visible       = EuiPrimitives.set_visible
local set_text          = EuiPrimitives.set_text
local set_color         = EuiPrimitives.set_color
local set_opacity       = EuiPrimitives.set_opacity
local set_ghost_percent = EuiPrimitives.set_ghost_percent
local set_position      = EuiPrimitives.set_position
local set_size          = EuiPrimitives.set_size
local set_font_size     = EuiPrimitives.set_font_size
local set_rect          = EuiPrimitives.set_rect

local HP_FLASH_DURATION = 0.35
local HP_DELTA_DURATION = 0.85

local HEAVY_HIT_DAMAGE_THRESHOLD = COMBAT_JUICE.HEAVY_HIT_DAMAGE_THRESHOLD or 60
local HEAVY_HIT_HP_RATIO         = COMBAT_JUICE.HEAVY_HIT_HP_RATIO or 0.25
local GHOST_BAR_HOLD_SECONDS     = COMBAT_JUICE.GHOST_BAR_HOLD_SECONDS or 0.28
local GHOST_BAR_CATCHUP_SPEED    = COMBAT_JUICE.GHOST_BAR_CATCHUP_SPEED or 55.0
local VIGNETTE_BASE_ALPHA        = COMBAT_JUICE.VIGNETTE_BASE_ALPHA or 0.42
local VIGNETTE_MAX_ALPHA         = COMBAT_JUICE.VIGNETTE_MAX_ALPHA or 0.78
local VIGNETTE_DECAY_PER_SEC     = COMBAT_JUICE.VIGNETTE_DECAY_PER_SEC or 1.8

local FCT_POOL_SIZE   = COMBAT_JUICE.FCT_POOL_SIZE or 10
local FCT_LIFETIME    = COMBAT_JUICE.FCT_LIFETIME or 0.75
local FCT_RISE_PIXELS = COMBAT_JUICE.FCT_RISE_PIXELS or 76.0
local FCT_TARGET_HEAD_OFFSET_Y_METERS = COMBAT_JUICE.FCT_TARGET_HEAD_OFFSET_Y_METERS
local FCT_OFFSET_X    = { 0, -54, 54, -92, 92, -30, 30, -76, 76, 0 }
local FCT_OFFSET_Y    = { 0, 14, -10, 22, -18, 8, -14, 18, -8, 12 }
local ICE_DROP_ANCHOR_CAPACITY = 32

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

local function build_fct_slots(fctLabels)
  local slots = {}
  if not fctLabels then
    return slots
  end
  for i = 1, #fctLabels do
    slots[i] = {
      index       = i,
      node        = fctLabels[i],
      visKey      = "fctVis_" .. i,
      opKey       = "fctOp_" .. i,
      textKey     = "fctText_" .. i,
      colorKey    = "fctColor_" .. i,
      fontSizeKey = "fctFs_" .. i,
      posKey      = "fctPos_" .. i,
      sizeKey     = "fctSize_" .. i,
    }
  end
  return slots
end

local function fct_label_size(width, scale)
  return min(width, max(120, floor(240 * scale + 0.5))), max(24, floor(48 * scale + 0.5))
end

local function reset_free_fct_slots(self)
  local slots, free = self._fctSlots, self._freeFct
  for i = 1, #slots do
    free[i] = slots[i]
  end
end

local function clear_fct_anchor(slot)
  slot.worldX, slot.worldY, slot.worldZ = nil, nil, nil
end

local function remember_ice_drop_anchor(self, dropId, x, y, z)
  if dropId == nil or not is_finite_number(x) or not is_finite_number(y) or not is_finite_number(z) then
    return
  end
  local anchors = self._iceDropAnchors
  for i = #anchors, 1, -1 do
    if ids_match(anchors[i].dropId, dropId) then
      table.remove(anchors, i)
      break
    end
  end
  anchors[#anchors + 1] = { dropId = dropId, x = x, y = y, z = z }
  if #anchors > ICE_DROP_ANCHOR_CAPACITY then
    table.remove(anchors, 1)
  end
end

local function take_ice_drop_anchor(self, dropId)
  if dropId == nil then
    return nil
  end
  local anchors = self._iceDropAnchors
  for i = #anchors, 1, -1 do
    local anchor = anchors[i]
    if ids_match(anchor.dropId, dropId) then
      table.remove(anchors, i)
      return anchor
    end
  end
  return nil
end

local function hide_fct_slot(cache, slot)
  set_visible(cache, slot.visKey, slot.node, false)
  set_opacity(cache, slot.opKey, slot.node, 0.0)
  clear_fct_anchor(slot)
end

local function init_cache(nodes)
  local cache = {}
  if nodes and nodes.bar_hpGhost and is_finite_number(nodes.bar_hpGhost.Percent) then
    cache.hpGhostPercent = nodes.bar_hpGhost.Percent
  end
  if nodes and nodes.bar_selfHealthGhost and is_finite_number(nodes.bar_selfHealthGhost.Percent) then
    cache.selfHealthGhostPercent = nodes.bar_selfHealthGhost.Percent
  end
  if nodes and nodes.bar_hpFlash and nodes.bar_hpFlash.Visible == false then
    cache.hpFlashVisible = false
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
  self._projectWorldToUi = opts.projectWorldToUi
  self._lastMaxHealth = to_finite(opts.defaultMaxHealth, 0)
  self:reset()
  return self
end

-- 清理时只隐藏在播节点，然后恢复固定池的初始取用与散射顺序。
function CombatJuice2D:clear_fct()
  if not self._activeFct or self._fctSeq == 0 then
    return
  end
  local active = self._activeFct
  for i = #active, 1, -1 do
    hide_fct_slot(self._cache, active[i])
    active[i] = nil
  end
  reset_free_fct_slots(self)
  self._fctSeq = 0
end

function CombatJuice2D:reset()
  self:clear_fct()
  self._iceDropAnchors = {}
  self._cache = init_cache(self.nodes)
  self._lastNow = nil
  self._hpTargetPct = 100
  self._hpGhostPct = 100
  self._hpGhostHoldUntil = 0.0
  self._hpGhostInitialized = false
  self._lastHealthVal = nil
  self._hpFlashRemain = 0.0
  self._hpDeltaRemain = 0.0
  self._vignetteAlpha = 0.0
  self._vignetteBias = { top = 1.0, bottom = 1.0, left = 1.0, right = 1.0 }
  if not self._fctSlots then
    self._fctSlots = build_fct_slots(self.nodes.fctLabels)
    self._activeFct, self._freeFct = {}, {}
    reset_free_fct_slots(self)
  end
  self._fctWidth, self._fctHeight = fct_label_size(self.layout.sw or 1920, self.layout.scale or 1.0)
  for i = 1, #self._fctSlots do
    local slot = self._fctSlots[i]
    self._cache[slot.posKey] = { x = math.huge, y = math.huge }
    self._cache[slot.sizeKey] = { w = math.huge, h = math.huge }
  end
  self._fctSeq = 0
end

function CombatJuice2D:set_local_user_id(localUserId)
  self._localUserId = localUserId
end

function CombatJuice2D:set_fct_suppressed(suppressed)
  if suppressed and not self._fctSuppressed then
    self:clear_fct()
  end
  self._fctSuppressed = suppressed
end

function CombatJuice2D:reset_hp_feedback()
  self._hpGhostInitialized = false
  self._lastHealthVal = nil
  self._hpFlashRemain = 0
  self._hpDeltaRemain = 0
  set_visible(self._cache, "hpDeltaVisible", self.nodes.label_hpDelta, false)
  set_visible(self._cache, "hpFlashVisible", self.nodes.bar_hpFlash, false)
end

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
    set_ghost_percent(cache, "selfHealthGhostPercent", nodes.bar_selfHealthGhost, hpPct, true)
  elseif hpPct < self._hpTargetPct then
    if self._hpGhostPct < self._hpTargetPct then
      self._hpGhostPct = self._hpTargetPct
      set_ghost_percent(cache, "hpGhostPercent", nodes.bar_hpGhost, self._hpGhostPct, true)
      set_ghost_percent(cache, "selfHealthGhostPercent", nodes.bar_selfHealthGhost, self._hpGhostPct, true)
    end
    self._hpGhostHoldUntil = tNow + GHOST_BAR_HOLD_SECONDS
    self._hpTargetPct = hpPct
  else
    local prevTarget = self._hpTargetPct
    self._hpTargetPct = hpPct
    if hpPct > prevTarget or hpPct >= self._hpGhostPct then
      self._hpGhostPct = hpPct
      set_ghost_percent(cache, "hpGhostPercent", nodes.bar_hpGhost, hpPct, true)
      set_ghost_percent(cache, "selfHealthGhostPercent", nodes.bar_selfHealthGhost, hpPct, true)
    end
  end

  local hpCurInt = to_int(ceil(health), 0)
  local hpMaxInt = to_int(ceil(maxHealth), 100)
  if self._lastHealthVal ~= nil and hpCurInt ~= self._lastHealthVal then
    local diff = hpCurInt - self._lastHealthVal
    if diff < 0 then
      self._hpFlashRemain = HP_FLASH_DURATION
      self._hpDeltaRemain = HP_DELTA_DURATION
      set_color(cache, "hpFlashColor", nodes.bar_hpFlash, COLOR.HP_FLASH_DAMAGE, api)
      set_visible(cache, "hpFlashVisible", nodes.bar_hpFlash, true)
      set_text(cache, "hpDeltaText", nodes.label_hpDelta, str_format("-%d", -diff))
      set_color(cache, "hpDeltaColor", nodes.label_hpDelta, COLOR.FCT_VICTIM, api, "TextColor")
      set_opacity(cache, "hpDeltaOpacity", nodes.label_hpDelta, 1.0)
      set_visible(cache, "hpDeltaVisible", nodes.label_hpDelta, true)
    elseif diff > 0 then
      self._hpFlashRemain = HP_FLASH_DURATION
      self._hpDeltaRemain = HP_DELTA_DURATION
      set_color(cache, "hpFlashColor", nodes.bar_hpFlash, COLOR.HP_FLASH_HEAL, api)
      set_visible(cache, "hpFlashVisible", nodes.bar_hpFlash, true)
      set_text(cache, "hpDeltaText", nodes.label_hpDelta, str_format("+%d", diff))
      set_color(cache, "hpDeltaColor", nodes.label_hpDelta, COLOR.FCT_HEAL, api, "TextColor")
      set_opacity(cache, "hpDeltaOpacity", nodes.label_hpDelta, 1.0)
      set_visible(cache, "hpDeltaVisible", nodes.label_hpDelta, true)
    end
  end
  self._lastHealthVal = hpCurInt

  return hpPct, hpCurInt, hpMaxInt
end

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
      local incomingWorldX = -nx
      local incomingWorldZ = -nz
      local inScreenX = incomingWorldX
      local inScreenY = -incomingWorldZ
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

local function draw_fct(self, slot, progress, threshold, spawning)
  local node, cache, api = slot.node, self._cache, self.api
  local baseX, baseY = slot.baseX, slot.baseY
  if slot.worldX ~= nil then
    local ux, uy, _, visible, supported = self._projectWorldToUi(slot.worldX, slot.worldY, slot.worldZ)
    if spawning and supported == false then
      clear_fct_anchor(slot)
    elseif visible == true then
      baseX, baseY = ux + slot.offsetX, uy + slot.offsetY
    else
      set_visible(cache, slot.visKey, node, false)
      return
    end
  end
  local inv = 1.0 - progress
  local eased = 1.0 - inv * inv
  local opacity = min(1.0, inv / 0.4)
  set_position(cache, slot.posKey, node, baseX + slot.driftX * progress, baseY + slot.riseY * eased, api, threshold)
  set_opacity(cache, slot.opKey, node, opacity)
  set_visible(cache, slot.visKey, node, true)
end

local function update_active_fct(self, now, threshold)
  local active, free = self._activeFct, self._freeFct
  local i = 1
  while i <= #active do
    local slot = active[i]
    local age = (now or slot.spawnTime) - slot.spawnTime
    if age >= FCT_LIFETIME then
      hide_fct_slot(self._cache, slot)
      active[i] = active[#active]
      active[#active] = nil
      local at = #free + 1
      for f = 1, #free do
        if free[f].index > slot.index then
          at = f
          break
        end
      end
      table.insert(free, at, slot)
    else
      draw_fct(self, slot, max(0, age / FCT_LIFETIME), threshold)
      i = i + 1
    end
  end
end

local function take_fct_slot(active, free)
  if #free > 0 then
    local slot = table.remove(free, 1)
    active[#active + 1] = slot
    return slot
  end
  local oldest = active[1]
  for i = 2, #active do
    local slot = active[i]
    if slot.spawnTime < oldest.spawnTime or (slot.spawnTime == oldest.spawnTime and slot.seq < oldest.seq) then
      oldest = slot
    end
  end
  return oldest
end

local function spawn_fct(self, text, colorRgb, fontSize, originX, originY, spawnNow, worldX, worldY, worldZ)
  if self._fctSuppressed then
    return nil
  end
  local slot = take_fct_slot(self._activeFct, self._freeFct)
  if not slot then
    return nil
  end

  local scale = self.layout.scale or 1.0
  self._fctSeq = self._fctSeq + 1
  local offsetIdx = ((self._fctSeq - 1) % #FCT_OFFSET_X) + 1
  local offX = FCT_OFFSET_X[offsetIdx] * scale
  local offY = FCT_OFFSET_Y[offsetIdx] * scale
  slot.seq = self._fctSeq
  slot.spawnTime = is_finite_number(spawnNow) and spawnNow or (self._lastNow or 0.0)
  slot.baseX, slot.baseY = originX + offX, originY + offY
  slot.offsetX, slot.offsetY = offX, offY
  slot.driftX = offX * 0.25
  slot.riseY = FCT_RISE_PIXELS * scale
  slot.baseFontSize = fontSize or 26
  slot.anchorOffsetIdx = offsetIdx
  if type(self._projectWorldToUi) == "function"
    and is_finite_number(worldX) and is_finite_number(worldY) and is_finite_number(worldZ) then
    slot.worldX, slot.worldY, slot.worldZ = worldX, worldY, worldZ
  else
    clear_fct_anchor(slot)
  end

  local node, cache, api = slot.node, self._cache, self.api
  set_size(cache, slot.sizeKey, node, self._fctWidth, self._fctHeight, api)
  set_text(cache, slot.textKey, node, text)
  set_color(cache, slot.colorKey, node, colorRgb, api, "TextColor")
  set_font_size(cache, slot.fontSizeKey, node, scale_font(slot.baseFontSize, scale))
  draw_fct(self, slot, 0.0, nil, true)
end

function CombatJuice2D:process_combat_juice(ev, localId, tNow, sourceSuppressed)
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

    if ids_match(ev.attackerId, localId) and not sourceSuppressed then
      local txt = isHeavy and str_format("-%d!", dmg) or str_format("-%d", dmg)
      local clr = isHeavy and COLOR.FCT_ATTACK_HEAVY or COLOR.FCT_ATTACK
      local fs = isHeavy and 32 or 26
      local headY = is_finite_number(ev.y) and ev.y + FCT_TARGET_HEAD_OFFSET_Y_METERS or nil
      spawn_fct(self, txt, clr, fs, cx, sh * 0.58, tNow, ev.x, headY, ev.z)
    end
    if ids_match(ev.victimId, localId) then
      spawn_fct(self, str_format("-%d", dmg), COLOR.FCT_VICTIM, 28, cx, sh * 0.42, tNow)
      self:trigger_damage_vignette(ev)
    end
  elseif evType == "ice_hit" then
    if ids_match(ev.attackerId, localId) then
      local dmg = to_round_int(max(0, to_finite(ev.damage, 0)), 0)
      spawn_fct(self, str_format("-%d", dmg), COLOR.FCT_ICE, 24, cx, sh * 0.56, tNow, ev.x, ev.y, ev.z)
    end
  elseif evType == "blade_break" then
    if ids_match(ev.ownerId, localId) then
      spawn_fct(self, "碎刀!", COLOR.FCT_BREAK, 28, cx, sh * 0.46, tNow)
    end
  elseif evType == "player_kill" then
    if ids_match(ev.killerId, localId) and not sourceSuppressed and ev.isMutualKill then
      spawn_fct(self, "同归于尽!", COLOR.FCT_KILL, 34, cx, sh * 0.62, tNow)
    end
  elseif evType == "ice_break" then
    if ids_match(ev.killerId, localId) then
      -- 现网 ice_break 不带 healAmount，记录 dropId→冰块坐标供 ice 掉落物拾取回复锚定；保留旧载荷兼容。
      remember_ice_drop_anchor(self, ev.dropId, ev.x, ev.y, ev.z)
      local healAmt = floor(to_finite(ev.healAmount, 0))
      if healAmt > 0 then
        spawn_fct(self, str_format("+%d", healAmt), COLOR.FCT_HEAL, 26, cx, sh * 0.50, tNow, ev.x, ev.y, ev.z)
      end
    end
  elseif evType == "loot_drop_pickup" then
    local anchor = ev.source == "ice" and take_ice_drop_anchor(self, ev.dropId) or nil
    if ids_match(ev.userId, localId) then
      local healAmt = floor(to_finite(ev.healAmount, 0))
      if healAmt > 0 then
        if anchor then
          spawn_fct(self, str_format("+%d", healAmt), COLOR.FCT_HEAL, 26, cx, sh * 0.50, tNow, anchor.x, anchor.y, anchor.z)
        else
          spawn_fct(self, str_format("+%d", healAmt), COLOR.FCT_HEAL, 26, cx, sh * 0.50, tNow)
        end
      end
    end
  end
end

function CombatJuice2D:push_fx_event(ev, localUserId, now, sourceSuppressed)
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

  self:process_combat_juice(ev, effLocalId, tNow, sourceSuppressed)
end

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

  if self._hpGhostInitialized and self._hpGhostPct > self._hpTargetPct and effDt > 0 and tNow >= (self._hpGhostHoldUntil or 0) then
    self._hpGhostPct = max(self._hpTargetPct, self._hpGhostPct - GHOST_BAR_CATCHUP_SPEED * effDt)
    local reached = (self._hpGhostPct <= self._hpTargetPct + 1e-6)
    if reached then
      self._hpGhostPct = self._hpTargetPct
    end
    set_ghost_percent(cache, "hpGhostPercent", nodes.bar_hpGhost, self._hpGhostPct, reached)
    set_ghost_percent(cache, "selfHealthGhostPercent", nodes.bar_selfHealthGhost, self._hpGhostPct, reached)
  end

  if (self._hpFlashRemain or 0) > 0 and effDt > 0 then
    self._hpFlashRemain = max(0.0, self._hpFlashRemain - effDt)
    if self._hpFlashRemain <= 0 then
      set_visible(cache, "hpFlashVisible", nodes.bar_hpFlash, false)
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

  update_active_fct(self, tNow)
end

function CombatJuice2D:Relayout(newLayout, deferFctPosition)
  if type(newLayout) ~= "table" then
    return false
  end
  local oldLayout = self.layout or { sw = 1920, sh = 1080, scale = 1.0 }
  local oldSw = (is_finite_number(oldLayout.sw) and oldLayout.sw > 0) and oldLayout.sw or 1920
  local oldSh = (is_finite_number(oldLayout.sh) and oldLayout.sh > 0) and oldLayout.sh or 1080
  local oldScale = (is_finite_number(oldLayout.scale) and oldLayout.scale > 0) and oldLayout.scale or 1.0

  local newSw = (is_finite_number(newLayout.sw) and newLayout.sw > 0) and newLayout.sw or oldSw
  local newSh = (is_finite_number(newLayout.sh) and newLayout.sh > 0) and newLayout.sh or oldSh
  local newScale = (is_finite_number(newLayout.scale) and newLayout.scale > 0) and newLayout.scale or oldScale

  local rx = newSw / oldSw
  local ry = newSh / oldSh

  self.layout = newLayout
  local nodes = self.nodes
  local cache = self._cache
  local api = self.api
  if not nodes then
    return true
  end

  local vThick = max(16, floor(56 * newScale + 0.5))
  local maxThick = max(1, floor(min(newSw, newSh) * 0.30))
  if vThick > maxThick then
    vThick = maxThick
  end
  set_rect(cache, "vignetteTop",    nodes.img_hitVignetteTop,    newSw * 0.5,          newSh - vThick * 0.5, newSw,  vThick, api)
  set_rect(cache, "vignetteBottom", nodes.img_hitVignetteBottom, newSw * 0.5,          vThick * 0.5,         newSw,  vThick, api)
  set_rect(cache, "vignetteLeft",   nodes.img_hitVignetteLeft,   vThick * 0.5,         newSh * 0.5,          vThick, newSh,  api)
  set_rect(cache, "vignetteRight",  nodes.img_hitVignetteRight,  newSw - vThick * 0.5, newSh * 0.5,          vThick, newSh,  api)

  self._fctWidth, self._fctHeight = fct_label_size(newSw, newScale)
  local active = self._activeFct
  for i = 1, #active do
    local slot = active[i]
    set_size(cache, slot.sizeKey, slot.node, self._fctWidth, self._fctHeight, api)
    set_font_size(cache, slot.fontSizeKey, slot.node, scale_font(slot.baseFontSize, newScale))
    if slot.worldX ~= nil then
      -- 世界锚点按新尺寸再投影；只有散射、漂移和上浮按新 scale 缩放。
      slot.offsetX = FCT_OFFSET_X[slot.anchorOffsetIdx] * newScale
      slot.offsetY = FCT_OFFSET_Y[slot.anchorOffsetIdx] * newScale
      slot.driftX = slot.offsetX * 0.25
      slot.riseY = FCT_RISE_PIXELS * newScale
    else
      slot.baseX, slot.baseY = slot.baseX * rx, slot.baseY * ry
      slot.driftX, slot.riseY = slot.driftX * rx, slot.riseY * ry
    end
  end
  if not deferFctPosition then
    update_active_fct(self, self._lastNow, 0.5)
  end

  return true
end

return CombatJuice2D
