std = "lua54"

include_files = {
  ".busted",
  "common/**/*.lua",
  "server/**/*.lua",
  "client/**/*.lua",
  "tools/**/*.lua",
  "tests/**/*.lua",
}

exclude_files = {
  "**/packages/**",
  "server/_trigger/**",
  "EggyAPI.lua",
  "EggyEditorAPI.lua",
  "data/**",
  "docs/**",
  "tmp/**",
  "target/**",
  ".toolcache/**",
  ".metrics/**",
}

read_globals = {
  math = {
    fields = { "atan2" },
  },
}

ignore = {
  "212/self",
  "212/_.*",
  "213/_.*",
  "611",
  "612",
  "613",
  "614",
  "621",
  "631",
}

files["tests"] = {
  std = "+busted",
}

files["server/app/host.lua"] = {
  read_globals = {
    "CFrame",
    "Color",
    "Color3",
    "DataStoreGetOptions",
    "Enums",
    "RaycastParams",
    "RemoteEvent",
    "Vector3",
    "game",
  },
}

files["tools/e2e/ui_aspect_probe.lua"] = {
  read_globals = {
    "Vector2",
    "game",
  },
}

files["tools/e2e/kill_settlement_probe.lua"] = {
  read_globals = {
    "game",
  },
}

files["tools/fast_runner.lua"] = {
  ignore = {
    "122",
    "212/self",
    "212/_.*",
    "213/_.*",
    "611",
    "612",
    "613",
    "614",
    "621",
    "631",
  },
}
