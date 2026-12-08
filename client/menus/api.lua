-- 模块公开门面（client/menus）：外部调用方仅允许经本文件引入本模块能力。
local UiLeaderboardView = require("client.menus.ui_leaderboard_view")
local UiRespawnShopView = require("client.menus.ui_respawn_shop_view")

return {
  UiLeaderboardView = UiLeaderboardView,
  UiRespawnShopView = UiRespawnShopView,
}
