-- 模块公开门面（client/hud）：外部调用方仅允许经本文件引入本模块能力。
local HudController = require("client.hud.hud_controller")
local UiHudView = require("client.hud.ui_hud_view")

return {
  HudController = HudController,
  UiHudView = UiHudView,
}
