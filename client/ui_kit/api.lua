local VisualAssets = require("client.ui_kit.visual_assets")
local EuiPrimitives = require("client.ui_kit.eui_primitives")
local UiStyle = require("client.ui_kit.ui_style")
local UiLayout = require("client.ui_kit.ui_layout")
local CombatJuice2D = require("client.ui_kit.combat_juice_2d")
local RespawnHudMemo = require("client.ui_kit.respawn_hud_memo")
local UiProjection = require("client.ui_kit.ui_projection")
local PriceDisplay = require("client.ui_kit.price_display")

return {
  VisualAssets = VisualAssets,
  UiStyle = UiStyle,
  UiLayout = UiLayout,
  PriceDisplay = PriceDisplay,
  EuiPrimitives = EuiPrimitives,
  CombatJuice2D = CombatJuice2D,
  RespawnHudMemo = RespawnHudMemo,
  UiProjection = UiProjection,
}
