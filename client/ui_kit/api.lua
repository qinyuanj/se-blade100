-- 模块公开门面（client/ui_kit）：外部调用方仅允许经本文件引入本模块能力。
local VisualAssets = require("client.ui_kit.visual_assets")
local UiStyle = require("client.ui_kit.ui_style")
local UiLayout = require("client.ui_kit.ui_layout")
local EuiPrimitives = require("client.ui_kit.eui_primitives")
local CombatJuice2D = require("client.ui_kit.combat_juice_2d")

return {
  VisualAssets = VisualAssets,
  UiStyle = UiStyle,
  UiLayout = UiLayout,
  EuiPrimitives = EuiPrimitives,
  CombatJuice2D = CombatJuice2D,
}
