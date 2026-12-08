-- 模块公开门面（server/combat_arena）：外部调用方仅允许经本文件引入本模块能力。
local Combat = require("server.combat_arena.combat")
local LootDrop = require("server.combat_arena.loot_drop")
local Spawner = require("server.combat_arena.spawner")

return {
  Combat = Combat,
  LootDrop = LootDrop,
  Spawner = Spawner,
}
