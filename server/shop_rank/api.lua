-- 模块公开门面（server/shop_rank）：外部调用方仅允许经本文件引入本模块能力。
local Economy = require("server.shop_rank.economy")
local LeaderboardStore = require("server.shop_rank.leaderboard_store")

return {
  Economy = Economy,
  LeaderboardStore = LeaderboardStore,
}
