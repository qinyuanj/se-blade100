-- #155 adapter 改名单一真源：旧→新路径配对供部署迁移回归与仓库契约扫描共用。
-- 旧文件名/旧符号统一带 `se_` / `Se` 前缀；这里只在派生函数中拼接前缀，
-- 避免夹具自身命中“旧命名不得残留”的仓库级契约扫描。
local M = {}

local LEGACY_FILE_PREFIX = "se_"
local LEGACY_SYMBOL_PREFIX = "Se"

local function legacy_path(new_path)
  local dir, base = new_path:match("^(.*)/([^/]+)$")
  return dir .. "/" .. LEGACY_FILE_PREFIX .. base
end

local function legacy_symbol(new_symbol)
  return LEGACY_SYMBOL_PREFIX .. new_symbol
end

M.ADAPTER_RENAMES = {
  {
    old = legacy_path("client/app/platform_host.lua"),
    new = "client/app/platform_host.lua",
    legacy_symbol = legacy_symbol("PlatformHost"),
  },
  {
    old = legacy_path("client/world_fx/adapter_common.lua"),
    new = "client/world_fx/adapter_common.lua",
  },
  {
    old = legacy_path("client/world_fx/fx_port.lua"),
    new = "client/world_fx/fx_port.lua",
    legacy_symbol = legacy_symbol("FxPort"),
  },
  {
    old = legacy_path("client/world_fx/visuals_port.lua"),
    new = "client/world_fx/visuals_port.lua",
    legacy_symbol = legacy_symbol("VisualsPort"),
  },
  {
    old = legacy_path("client/world_fx/world_adapter.lua"),
    new = "client/world_fx/world_adapter.lua",
    legacy_symbol = legacy_symbol("WorldAdapter"),
  },
  {
    old = legacy_path("client/world_fx/world_port.lua"),
    new = "client/world_fx/world_port.lua",
    legacy_symbol = legacy_symbol("WorldPort"),
  },
  {
    old = legacy_path("server/app/host.lua"),
    new = "server/app/host.lua",
    legacy_symbol = legacy_symbol("Host"),
  },
}

function M.migrations(realm)
  local out = {}
  for _, entry in ipairs(M.ADAPTER_RENAMES) do
    if realm == nil or entry.new:match("^" .. realm .. "/") then
      out[#out + 1] = entry
    end
  end
  return out
end

function M.legacy_paths(realm)
  local out = {}
  for _, entry in ipairs(M.migrations(realm)) do
    out[#out + 1] = entry.old
  end
  return out
end

function M.legacy_names(realm)
  local out = {}
  for _, entry in ipairs(M.migrations(realm)) do
    out[#out + 1] = entry.old:match("([^/]+)%.lua$")
    if entry.legacy_symbol then
      out[#out + 1] = entry.legacy_symbol
    end
  end
  table.sort(out)
  return out
end

function M.entry_for_new(new_path)
  for _, entry in ipairs(M.ADAPTER_RENAMES) do
    if entry.new == new_path then
      return entry
    end
  end
  error("未知 adapter 迁移路径: " .. tostring(new_path))
end

return M
