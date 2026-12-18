local M = {}

M.ADAPTER_RENAMES = {
  {
    old = "client/app/se_platform_host.lua",
    new = "client/app/platform_host.lua",
    legacy_symbol = "SePlatformHost",
  },
  {
    old = "client/world_fx/se_adapter_common.lua",
    new = "client/world_fx/adapter_common.lua",
  },
  {
    old = "client/world_fx/se_fx_port.lua",
    new = "client/world_fx/fx_port.lua",
    legacy_symbol = "SeFxPort",
  },
  {
    old = "client/world_fx/se_visuals_port.lua",
    new = "client/world_fx/visuals_port.lua",
    legacy_symbol = "SeVisualsPort",
  },
  {
    old = "client/world_fx/se_world_adapter.lua",
    new = "client/world_fx/world_adapter.lua",
    legacy_symbol = "SeWorldAdapter",
  },
  {
    old = "client/world_fx/se_world_port.lua",
    new = "client/world_fx/world_port.lua",
    legacy_symbol = "SeWorldPort",
  },
  {
    old = "server/app/se_host.lua",
    new = "server/app/host.lua",
    legacy_symbol = "SeHost",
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
