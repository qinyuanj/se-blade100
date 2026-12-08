-- 模块公开门面（server/ai_bots）：外部调用方仅允许经本文件引入本模块能力。
local AiConfig = require("server.ai_bots.ai_config")
local ArenaBotBrain = require("server.ai_bots.arena_bot_brain")
local BotManager = require("server.ai_bots.bot_manager")

return {
  AiConfig = AiConfig,
  ArenaBotBrain = ArenaBotBrain,
  BotManager = BotManager,
}
