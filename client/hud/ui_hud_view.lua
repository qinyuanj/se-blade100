local PresentationRules       = require("common.protocol.api").PresentationRules
local UiStyle                 = require("client.ui_kit.api").UiStyle
local UiLayout                = require("client.ui_kit.api").UiLayout
local EuiPrimitives           = require("client.ui_kit.api").EuiPrimitives
local HudSurvivalSection      = require("client.hud.hud_survival_section")
local HudStatsSection         = require("client.hud.hud_stats_section")
local HudItemMiniboardSection = require("client.hud.hud_item_miniboard_section")
local HudFeedbackArrowSection = require("client.hud.hud_feedback_arrow_section")
local HudTutorialSection      = require("client.hud.hud_tutorial_section")
local HudSkillSection        = require("client.hud.hud_skill_section")

local build_api = EuiPrimitives.build_api
local resolve_resolution = EuiPrimitives.resolve_resolution
local is_finite_number = EuiPrimitives.is_finite_number
local to_finite = EuiPrimitives.to_finite
local max = math.max
local set_visible = EuiPrimitives.set_visible
local set_rect = EuiPrimitives.set_rect

local UiHudView = {}
UiHudView.__index = UiHudView

local function register_section_nodes(dst, src)
  if type(src) ~= "table" then
    return
  end
  for k, v in pairs(src) do
    dst[k] = v
  end
end

function UiHudView.new()
  local self = setmetatable({}, UiHudView)
  self.initialized = false
  self.ctx = nil
  self.api = nil
  self.layout = nil
  self.nodes = {}
  self._rootCache = {}
  self._layoutCache = {}
  self._localUserId = nil
  self._eventGate = nil
  self._combatHudSuppressed = false
  self._tutorialActive = false
  self.lastHudStats = nil
  self._hudEndInvulnerable = nil
  self._hudEndProtected = nil
  self._fctDead = false
  self._fctLifeId = nil
  self._survival = HudSurvivalSection.new()
  self._stats = HudStatsSection.new()
  self._itemMiniboard = HudItemMiniboardSection.new()
  self._feedbackArrow = HudFeedbackArrowSection.new()
  self._tutorial = HudTutorialSection.new()
  self._skill = HudSkillSection.new()
  return self
end

function UiHudView:Init(ctx)
  if self.initialized then
    self:Destroy()
  end
  if type(ctx) ~= "table" or not ctx.world or not ctx.rootNode then
    return false
  end

  local world = ctx.world
  local rootNode = ctx.rootNode
  local api = build_api(ctx)
  local layout = ctx.layout
  if not (type(layout) == "table" and layout.hud and is_finite_number(layout.sw) and is_finite_number(layout.sh)) then
    local sw, sh = resolve_resolution(ctx)
    layout = UiLayout.Compute(sw, sh)
  end

  self.ctx = ctx
  self.api = api
  self.layout = layout
  self.nodes = {}
  self._rootCache = {}
  self._layoutCache = {}
  self._localUserId = ctx.localUserId
  self._combatHudSuppressed = false
  self._tutorialActive = false
  self.lastHudStats = nil
  self._hudEndInvulnerable = nil
  self._hudEndProtected = nil
  self._fctDead = false
  self._fctLifeId = nil

  local panelCombatHud = EuiPrimitives.create_unit(world, "EUILayout", {
    Parent              = rootNode,
    Name                = "panel_combatHud",
    Position            = UiStyle.ToVector2(api, layout.sw * 0.5, layout.sh * 0.5),
    Size                = UiStyle.ToVector2(api, layout.sw, layout.sh),
    Visible             = true,
    TouchEnabled        = false,
    SwallowTouchEnabled = false,
    LocalZOrder         = 10,
  })
  self.nodes.panel_combatHud = panelCombatHud

  local survivalNodes = self._survival:init({
    world  = world,
    parent = panelCombatHud,
    api    = api,
    layout = layout,
  })
  local statsNodes = self._stats:init({
    world    = world,
    parent   = panelCombatHud,
    api      = api,
    layout   = layout,
    getGoodsQuote = function(goodsId)
      if self.ctx and self.ctx.getGoodsQuote then
        return self.ctx.getGoodsQuote(goodsId)
      end
      return nil
    end,
    onToggle = function()
      self:ToggleStatsExpanded()
    end,
    onBuyShopItem = function(goodsId)
      if self.ctx and self.ctx.onBuyShopItem then
        self.ctx.onBuyShopItem(goodsId)
      end
    end,
  })
  local itemMiniNodes = self._itemMiniboard:init({
    world              = world,
    parent             = panelCombatHud,
    api                = api,
    layout             = layout,
    onUseHeldItem      = function(player)
      if self.ctx and self.ctx.onUseHeldItem then
        self.ctx.onUseHeldItem(player)
      end
    end,
    onOpenLeaderboards = function()
      if self.ctx and self.ctx.onOpenLeaderboards then
        self.ctx.onOpenLeaderboards()
      end
    end,
  })
  local feedbackArrowNodes = self._feedbackArrow:init({
    world          = world,
    parent         = panelCombatHud,
    rootNode       = rootNode,
    api            = api,
    layout         = layout,
    localUserId    = ctx.localUserId,
    projectWorldToUi = ctx.projectWorldToUi,
    juiceHostNodes = self._survival:get_juice_nodes(),
    showTipsFn     = function(msg, dur)
      if self.ctx and self.ctx.showTipsFn then
        self.ctx.showTipsFn(msg, dur)
      end
    end,
  })
  local tutorialNodes = self._tutorial:init({
    world    = world,
    parent   = panelCombatHud,
    api      = api,
    layout   = layout,
    getLocalPosition = ctx.getLocalPosition,
    projectWorldToUi = ctx.projectWorldToUi,
    onSkip   = function()
      if self.ctx and self.ctx.onSkipTutorial then
        self.ctx.onSkipTutorial()
      end
    end,
    onRelearn = function()
      if self.ctx and self.ctx.onRelearnTutorial then
        self.ctx.onRelearnTutorial()
      end
    end,
  })
  local skillNodes = self._skill:init({
    world = world,
    parent = panelCombatHud,
    api = api,
    layout = layout,
    onUseBladeExpand = function()
      if self.ctx and self.ctx.onUseBladeExpand then
        self.ctx.onUseBladeExpand()
      end
    end,
    onUseBladeDefense = function()
      if self.ctx and self.ctx.onUseBladeDefense then
        self.ctx.onUseBladeDefense()
      end
    end,
  })

  register_section_nodes(self.nodes, survivalNodes)
  register_section_nodes(self.nodes, statsNodes)
  register_section_nodes(self.nodes, itemMiniNodes)
  register_section_nodes(self.nodes, feedbackArrowNodes)
  register_section_nodes(self.nodes, tutorialNodes)
  register_section_nodes(self.nodes, skillNodes)

  self.initialized = true
  self:ApplyLayout(layout)
  return true
end

function UiHudView:Destroy()
  self._stats:destroy()
  self._itemMiniboard:destroy()
  self._skill:destroy()
  self._feedbackArrow:destroy()
  self._tutorial:destroy()
  self._survival:destroy()

  local rootPanel = self.nodes and self.nodes.panel_combatHud or nil
  if rootPanel and rootPanel.RemoveFromParent then
    pcall(function()
      rootPanel:RemoveFromParent()
    end)
  end

  self.initialized = false
  self.ctx = nil
  self.api = nil
  self.layout = nil
  self.nodes = {}
  self._rootCache = {}
  self._layoutCache = {}
  self._localUserId = nil
  self._eventGate = nil
  self._combatHudSuppressed = false
  self._tutorialActive = false
  self.lastHudStats = nil
  self._hudEndInvulnerable = nil
  self._hudEndProtected = nil
  self._fctDead = false
  self._fctLifeId = nil
end

function UiHudView:SetLocalUserId(localUserId)
  self._localUserId = localUserId
  self._feedbackArrow:set_local_user_id(localUserId)
end

function UiHudView:SetEventGate(gate)
  self._eventGate = gate
end

local function observe_fct_life(self, lifeId, isDead, isRespawn)
  local previousLife = self._fctLifeId
  local lifeChanged = false
  if is_finite_number(lifeId) and lifeId > 0 then
    if previousLife ~= nil and (lifeId < previousLife or (isRespawn and lifeId == previousLife)) then
      return
    end
    lifeChanged = previousLife ~= nil and lifeId > previousLife
    self._fctLifeId = lifeId
  end
  -- 有编号的复活 FX 与 HUD 样本共用生命序号；无编号事件仍按旧的复活信号清理。
  if isRespawn or lifeChanged or isDead or self._fctDead then
    self._feedbackArrow:clear_fct()
  end
  if isRespawn or lifeChanged or (self._fctDead and not isDead) then
    self._feedbackArrow:reset_hp_feedback()
  end
  self._fctDead = isDead
end

function UiHudView:UpdateHud(hudStats, maskOverride, now)
  if not self.initialized or type(hudStats) ~= "table" then
    return
  end
  if self.lastHudStats ~= hudStats or not is_finite_number(hudStats.serverTime) then
    local sampledAt = is_finite_number(hudStats.serverTime) and hudStats.serverTime or now
    self._hudEndInvulnerable = nil
    self._hudEndProtected = nil
    if is_finite_number(sampledAt) then
      self._hudEndInvulnerable = sampledAt + max(0.0, to_finite(hudStats.invulnerableRemain, 0.0))
      self._hudEndProtected = sampledAt + max(0.0, to_finite(hudStats.protectedRemain, 0.0))
    end
  end
  self.lastHudStats = hudStats

  local capsules = PresentationRules.derive_hud_capsules(hudStats, self._capsuleScratch, self._eventGate, self._localUserId, now)
  self._capsuleScratch = capsules
  observe_fct_life(self, hudStats.lifeId, capsules.isDead, false)
  local hudLife = (is_finite_number(hudStats.lifeId) and hudStats.lifeId > 0) and hudStats.lifeId or nil
  local isStaleHudLife = hudLife ~= nil and self._fctLifeId ~= nil and hudLife < self._fctLifeId
  local hpPct, hpCurInt, hpMaxInt
  if not isStaleHudLife then
    hpPct, hpCurInt, hpMaxInt = self._feedbackArrow:sync_hp(hudStats.health, hudStats.maxHealth, now)
  end
  local bladeLevel, bladeCount, resolvedHpMaxInt, isDead, stunRemain =
    self._survival:update(hudStats, maskOverride, hpPct, hpCurInt, hpMaxInt, self.layout, self.api, capsules, now)
  self._stats:update(hudStats, bladeLevel, bladeCount, resolvedHpMaxInt, self.api, now)
  self._itemMiniboard:update_held_item(hudStats, isDead, stunRemain, self.api)
  self._skill:update(hudStats, now, self.api)
end

UiHudView.UpdateStats = UiHudView.UpdateHud

function UiHudView:UpdateLeaderArrow(arrowSpec)
  if not self.initialized then
    return
  end
  self._feedbackArrow:update_leader_arrow(arrowSpec, self.layout, self.api)
end

function UiHudView:UpdateMiniBoard(leaderState, boardState, localUserId)
  if not self.initialized then
    return
  end
  if localUserId ~= nil and self._localUserId == nil then
    self._localUserId = localUserId
  end
  self._itemMiniboard:update_mini_board(leaderState, boardState, localUserId, self.lastHudStats, self.api)
end

local function ids_match(a, b)
  if a == nil or b == nil then
    return false
  end
  return a == b or tostring(a) == tostring(b)
end

function UiHudView:PushFxEvent(ev, localUserId, now, worldDecided, sourceSuppressed)
  if not self.initialized or type(ev) ~= "table" then
    return
  end
  local effLocalId = localUserId
  if effLocalId ~= nil then
    self._localUserId = effLocalId
  else
    effLocalId = self._localUserId
  end
  if ev.type == "player_respawn" and effLocalId ~= nil and ids_match(ev.userId, effLocalId) then
    observe_fct_life(self, ev.lifeId, false, true)
  end
  if not worldDecided and self.lastHudStats ~= nil and effLocalId ~= nil then
    local targetMatches = (ev.type == "player_hit" and ids_match(ev.victimId, effLocalId))
      or (ev.type == "control_applied" and ids_match(ev.targetId, effLocalId))
    if targetMatches then
      local localFlags = PresentationRules.extract_state_flags_from_hud(self.lastHudStats, self._flagScratch)
      self._flagScratch = localFlags
      local evLife = (type(ev.lifeId) == "number" and ev.lifeId > 0 and is_finite_number(ev.lifeId)) and ev.lifeId or nil
      local hudLife = localFlags.lifeId
      if evLife ~= nil and hudLife ~= nil and evLife < hudLife then
        return
      end
      if evLife == nil or hudLife == nil or evLife == hudLife then
        if not localFlags.dead and is_finite_number(now) and self._hudEndInvulnerable ~= nil then
          localFlags.invulnerable = self._hudEndInvulnerable > now
          localFlags.protected = self._hudEndProtected > now
        end
        if PresentationRules.is_cue_blocked(ev.type, localFlags) then
          return
        end
      end
    end
  end
  self._feedbackArrow:push_fx_event(ev, effLocalId, now, self.api, sourceSuppressed)
  self._survival:push_fx_event(ev, effLocalId, now)
end

UiHudView.OnCombatFx = UiHudView.PushFxEvent

function UiHudView:SetStatsExpanded(expanded)
  if not self.initialized then
    return false
  end
  if self._tutorialActive then
    return false
  end
  return self._stats:set_expanded(expanded)
end

function UiHudView:ToggleStatsExpanded()
  return self:SetStatsExpanded(not self:IsStatsExpanded())
end

function UiHudView:IsStatsExpanded()
  return self._stats:is_expanded()
end

function UiHudView:UpdateTutorial(state, now)
  if not self.initialized then
    return
  end
  local active = type(state) == "table" and state.active == true and state.hintOnly ~= true
  if active ~= self._tutorialActive then
    self._tutorialActive = active
    self._stats:set_suppressed(active)
    self._itemMiniboard:set_hidden(active)
  end
  self._tutorial:update(state, now)
  self._skill:update_hint(state, now, self.api)
end

function UiHudView:SetCombatHudSuppressed(suppressed)
  if not self.initialized then
    return false
  end
  local flag = (suppressed == true)
  self._combatHudSuppressed = flag
  set_visible(self._rootCache, "combatHudVisible", self.nodes.panel_combatHud, not flag)
  self._feedbackArrow:set_suppressed(flag, self.layout, self.api)
  return flag
end

function UiHudView:IsCombatHudSuppressed()
  return self._combatHudSuppressed == true
end

function UiHudView:ApplyLayout(layoutOrSw, sh, deferFctPosition)
  if not self.initialized then
    return false
  end
  local layout
  if type(layoutOrSw) == "table" and layoutOrSw.hud and is_finite_number(layoutOrSw.sw) and is_finite_number(layoutOrSw.sh) then
    layout = layoutOrSw
  elseif is_finite_number(layoutOrSw) and is_finite_number(sh) then
    layout = UiLayout.Compute(layoutOrSw, sh)
  else
    return false
  end

  local oldLayout = self.layout
  local oldSw = oldLayout and oldLayout.sw or layout.sw
  local oldSh = oldLayout and oldLayout.sh or layout.sh
  self.layout = layout

  set_rect(self._layoutCache, "panel_combatHud", self.nodes.panel_combatHud, layout.sw * 0.5, layout.sh * 0.5, layout.sw, layout.sh, self.api)
  self._survival:apply_layout(layout, self.api)
  self._stats:apply_layout(layout, self.api)
  self._itemMiniboard:apply_layout(layout, self.api)
  self._feedbackArrow:apply_layout(layout, oldSw, oldSh, self.api, deferFctPosition)
  self._tutorial:apply_layout(layout, self.api)
  self._skill:apply_layout(layout, self.api)
  return true
end

UiHudView.Relayout = UiHudView.ApplyLayout

function UiHudView:Step(now, dt)
  if not self.initialized then
    return
  end
  self._feedbackArrow:step(now, dt, self.api)
  self._tutorial:step(now, dt)
  self._survival:step(now, dt, self.api)
  self._skill:step(now, self.api)
  self._stats:step(now)
end

return UiHudView
