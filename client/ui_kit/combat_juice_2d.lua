local VisualAssets  = require("client.ui_kit.visual_assets")
local UiStyle       = require("client.ui_kit.ui_style")
local EuiPrimitives = require("client.ui_kit.eui_primitives")

local STYLE        = UiStyle.STYLE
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
local set_dirty         = EuiPrimitives.set_dirty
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
local FCT_TARGET_HEAD_OFFSET_Y = COMBAT_JUICE.FCT_TARGET_HEAD_OFFSET_Y or 1.8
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
      baseFontSize = 26,
      visKey      = "fctVis_" .. i,
      opKey       = "fctOp_" .. i,
      textKey     = "fctText_" .. i,
      colorKey    = "fctColor_" .. i,
      fontSizeKey = "fctFs_" .. i,
      posKey      = "fctPos_" .. i,
      -- 世界锚定飘字：命中瞬间世界坐标锚点与散射序号；未锚定时 worldAnchored 为 false。
      worldAnchored   = false,
      worldX          = 0.0,
      worldY          = 0.0,
      worldZ          = 0.0,
      anchorOffsetIdx = 0,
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
  self._projectWorldToUi = opts.projectWorldToUi
  self._lastMaxHealth = to_finite(opts.defaultMaxHealth, 0)
  self:reset()
  return self
end

-- 生命周期清理：立即隐藏全部在播飘字节点并把槽位、世界锚点与散射序恢复到干净初始态。
function CombatJuice2D:clear_fct()
  local slots = self._fctSlots
  if not slots then
    return
  end
  local cache = self._cache
  local layout = self.layout
  local sw = (layout and layout.sw) or 1920
  local sh = (layout and layout.sh) or 1080
  local scale = (layout and layout.scale) or 1.0
  local centerX = sw * 0.5
  local centerY = sh * 0.5
  for i = 1, #slots do
    local slot = slots[i]
    slot.active = false
    slot.seq = 0
    slot.spawnTime = 0.0
    slot.duration = FCT_LIFETIME
    slot.baseX = centerX
    slot.baseY = centerY
    slot.driftX = 0.0
    slot.riseY = FCT_RISE_PIXELS * scale
    slot.baseFontSize = 26
    slot.worldAnchored = false
    slot.worldX = 0.0
    slot.worldY = 0.0
    slot.worldZ = 0.0
    slot.anchorOffsetIdx = 0
    local node = slot.node
    if node then
      set_visible(cache, slot.visKey, node, false)
      set_opacity(cache, slot.opKey, node, 0.0)
    end
  end
  self._fctSeq = 0
end

function CombatJuice2D:reset()
  self:clear_fct()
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

-- 共享世界坐标投影四标量返回（ux, uy, depth, visible）。
-- 空实现的全空返回视为未接入投影（调用方回退原屏幕坐标）；返回了数值却非有限则是无效投影，隐藏已锚定飘字。
local function project_world_point(projector, x, y, z)
  if type(projector) ~= "function" then
    return nil, nil, false, false
  end
  local ux, uy, depth, visible = projector(x, y, z)
  if ux == nil and uy == nil and depth == nil then
    return nil, nil, false, false
  end
  if not is_finite_number(ux) or not is_finite_number(uy) then
    return nil, nil, true, false
  end
  return ux, uy, true, visible == true and is_finite_number(depth) and depth > 0
end

function CombatJuice2D:spawn_fct(text, colorRgb, fontSize, originX, originY, spawnNow, worldX, worldY, worldZ)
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
  chosen.baseFontSize = fontSize or 26
  chosen.anchorOffsetIdx = offsetIdx
  chosen.worldAnchored = false
  chosen.worldX = 0.0
  chosen.worldY = 0.0
  chosen.worldZ = 0.0

  local worldVisible = nil
  local projector = self._projectWorldToUi
  if type(projector) == "function"
    and is_finite_number(worldX) and is_finite_number(worldY) and is_finite_number(worldZ) then
    local ux, uy, anchored, visible = project_world_point(projector, worldX, worldY, worldZ)
    if anchored then
      chosen.worldAnchored = true
      chosen.worldX = worldX
      chosen.worldY = worldY
      chosen.worldZ = worldZ
      if ux ~= nil then
        chosen.baseX = ux + offX
        chosen.baseY = uy + offY
      end
      worldVisible = visible
    end
  end

  local node = chosen.node
  if not node then
    return chosen
  end

  local cache = self._cache
  local api = self.api
  set_text(cache, chosen.textKey, node, text)
  set_color(cache, chosen.colorKey, node, colorRgb, api, "TextColor")
  set_dirty(cache, chosen.fontSizeKey, scale_font(fontSize, scale), node, "FontSize")
  set_position(cache, chosen.posKey, node, chosen.baseX, chosen.baseY, api)
  set_opacity(cache, chosen.opKey, node, 1.0)
  set_visible(cache, chosen.visKey, node, worldVisible ~= false)
  return chosen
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
      local wx, wy, wz = ev.x, ev.y, ev.z
      if is_finite_number(wx) and is_finite_number(wy) and is_finite_number(wz) then
        self:spawn_fct(txt, clr, fs, cx, sh * 0.58, tNow, wx, wy + FCT_TARGET_HEAD_OFFSET_Y, wz)
      else
        self:spawn_fct(txt, clr, fs, cx, sh * 0.58, tNow)
      end
    end
    if ids_match(ev.victimId, localId) then
      self:spawn_fct(str_format("-%d", dmg), COLOR.FCT_VICTIM, 28, cx, sh * 0.42, tNow)
      self:trigger_damage_vignette(ev)
    end
  elseif evType == "ice_hit" then
    if ids_match(ev.attackerId, localId) then
      local dmg = to_round_int(max(0, to_finite(ev.damage, 0)), 0)
      local wx, wy, wz = ev.x, ev.y, ev.z
      if is_finite_number(wx) and is_finite_number(wy) and is_finite_number(wz) then
        self:spawn_fct(str_format("-%d", dmg), COLOR.FCT_ICE, 24, cx, sh * 0.56, tNow, wx, wy, wz)
      else
        self:spawn_fct(str_format("-%d", dmg), COLOR.FCT_ICE, 24, cx, sh * 0.56, tNow)
      end
    end
  elseif evType == "blade_break" then
    if ids_match(ev.ownerId, localId) then
      self:spawn_fct("碎刀!", COLOR.FCT_BREAK, 28, cx, sh * 0.46, tNow)
    end
  elseif evType == "player_kill" then
    if ids_match(ev.killerId, localId) and not sourceSuppressed and ev.isMutualKill then
      self:spawn_fct("同归于尽!", COLOR.FCT_KILL, 34, cx, sh * 0.62, tNow)
    end
  elseif evType == "ice_break" then
    if ids_match(ev.killerId, localId) then
      local healAmt = floor(to_finite(ev.healAmount, 0))
      if healAmt > 0 then
        local wx, wy, wz = ev.x, ev.y, ev.z
        if is_finite_number(wx) and is_finite_number(wy) and is_finite_number(wz) then
          self:spawn_fct(str_format("+%d", healAmt), COLOR.FCT_HEAL, 26, cx, sh * 0.50, tNow, wx, wy, wz)
        else
          self:spawn_fct(str_format("+%d", healAmt), COLOR.FCT_HEAL, 26, cx, sh * 0.50, tNow)
        end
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
  local api = self.api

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

  local slots = self._fctSlots
  local projector = self._projectWorldToUi
  local fctScale = (self.layout and self.layout.scale) or 1.0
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
          local newOp = 1.0
          if progress >= 0.6 then
            newOp = max(0.0, min(1.0, 1.0 - (progress - 0.6) / 0.4))
          end
          if slot.worldAnchored and type(projector) == "function" then
            local ux, uy, anchored, visible = project_world_point(projector, slot.worldX, slot.worldY, slot.worldZ)
            if anchored and visible then
              local offX = FCT_OFFSET_X[slot.anchorOffsetIdx] * fctScale
              local offY = FCT_OFFSET_Y[slot.anchorOffsetIdx] * fctScale
              local newX = ux + offX + slot.driftX * progress
              local newY = uy + offY + slot.riseY * easeOut
              set_position(cache, slot.posKey, slot.node, newX, newY, api)
              set_visible(cache, slot.visKey, slot.node, true)
              set_opacity(cache, slot.opKey, slot.node, newOp)
            else
              set_visible(cache, slot.visKey, slot.node, false)
            end
          else
            local newX = slot.baseX + slot.driftX * progress
            local newY = slot.baseY + slot.riseY * easeOut
            set_position(cache, slot.posKey, slot.node, newX, newY, api)
            set_opacity(cache, slot.opKey, slot.node, newOp)
          end
        end
      end
    end
  end
end

function CombatJuice2D:Relayout(newLayout)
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

  local hud = newLayout.hud
  if hud and hud.topPanelSize and hud.hpBarSize and nodes.bar_hpGhost then
    local topW, topH = hud.topPanelSize.w, hud.topPanelSize.h
    local topBorder = min(6 * newScale, max(0, min(topW, topH) * 0.12))
    local topInnerW = max(1, topW - topBorder)
    local topInnerH = max(1, topH - topBorder)
    local hpW = max(1, min(hud.hpBarSize.w, topInnerW - 4))
    local hpH = max(1, min(hud.hpBarSize.h, topInnerH * 0.58))
    set_size(cache, "hpGhostSize", nodes.bar_hpGhost, hpW, hpH, api)
  end

  local slots = self._fctSlots
  if slots then
    local fctW = min(newSw, max(min(120, newSw), floor(240 * newScale + 0.5)))
    local fctH = max(24, floor(48 * newScale + 0.5))
    local tNow = self._lastNow
    for i = 1, #slots do
      local slot = slots[i]
      local node = slot.node
      if node then
        set_size(cache, "fctSize_" .. i, node, fctW, fctH, api)
      end
      if slot.active then
        local dur = slot.duration
        local refNow = is_finite_number(tNow) and tNow or slot.spawnTime
        local progress = (dur > 0) and ((refNow - slot.spawnTime) / dur) or 0
        if progress < 0 then
          progress = 0
        elseif progress > 1 then
          progress = 1
        end
        local inv = 1.0 - progress
        local easeOut = 1.0 - inv * inv
        if slot.worldAnchored then
          -- 世界锚定飘字不能乘 rx/ry 缩放投影坐标：按新 scale 重算散射、漂移与上浮并立即重投影。
          local offX = FCT_OFFSET_X[slot.anchorOffsetIdx] * newScale
          local offY = FCT_OFFSET_Y[slot.anchorOffsetIdx] * newScale
          slot.driftX = offX * 0.25
          slot.riseY = FCT_RISE_PIXELS * newScale
          local ux, uy, anchored, visible = project_world_point(self._projectWorldToUi, slot.worldX, slot.worldY, slot.worldZ)
          if anchored then
            if ux ~= nil then
              slot.baseX = ux + offX
              slot.baseY = uy + offY
            end
            if visible then
              if node then
                local curX = ux + offX + slot.driftX * progress
                local curY = uy + offY + slot.riseY * easeOut
                set_position(cache, slot.posKey, node, curX, curY, api, 0.5)
                set_visible(cache, slot.visKey, node, true)
              end
            elseif node then
              set_visible(cache, slot.visKey, node, false)
            end
          elseif node then
            set_visible(cache, slot.visKey, node, false)
          end
        else
          slot.baseX = slot.baseX * rx
          slot.baseY = slot.baseY * ry
          slot.driftX = slot.driftX * rx
          slot.riseY = slot.riseY * ry
          if node then
            local curX = slot.baseX + slot.driftX * progress
            local curY = slot.baseY + slot.riseY * easeOut
            set_position(cache, slot.posKey, node, curX, curY, api, 0.5)
          end
        end
        if node then
          set_font_size(cache, slot.fontSizeKey, node, scale_font(slot.baseFontSize or 26, newScale))
        end
      else
        slot.baseX = newSw * 0.5
        slot.baseY = newSh * 0.5
        slot.driftX = 0.0
        slot.riseY = FCT_RISE_PIXELS * newScale
        if node then
          set_position(cache, slot.posKey, node, slot.baseX, slot.baseY, api, 0.5)
          set_font_size(cache, slot.fontSizeKey, node, scale_font(26, newScale))
        end
      end
    end
  end

  return true
end

return CombatJuice2D
