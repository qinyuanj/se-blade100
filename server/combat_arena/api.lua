local Arena = require("server.combat_arena.arena")

return {
  Arena = Arena,
  new = Arena.new,
  count_alive_blades = Arena.count_alive_blades,
}
