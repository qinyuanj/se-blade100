local BotManager = require("server.ai_bots.bot_manager")

return {
  BotManager = BotManager,
  new = BotManager.new,
}
