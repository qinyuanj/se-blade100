local Arena = require("server.combat_arena.arena")
local LootDrop = require("server.combat_arena.loot_drop")

return {
  Arena = Arena,
  LootDrop = LootDrop,
  new = Arena.new,
}
