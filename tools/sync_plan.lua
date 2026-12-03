-- 回同步计划：宿主根的两份 API 存根与 data/ 导出树。
-- eggy.json 含本机绑定信息，三端由仓库管理，二者都不回灌。
local M = {}

M.ROOT_FILES = { "EggyAPI.lua", "EggyEditorAPI.lua" }
M.DATA_DIR = "data"
M.REPO_METADATA = { [".gitkeep"] = true }

function M.normalize_eol(text)
  if text:find("\0", 1, true) then return text end
  return (text:gsub("\r\n", "\n"):gsub("\r", "\n"))
end

-- data/.gitkeep 只负责让 Git 跟踪空目录，不参与宿主与仓库的镜像比较。
function M.is_repo_metadata(rel)
  return M.REPO_METADATA[rel] == true
end

function M.stale_files(host_files, repo_files)
  local host = {}
  for _, file in ipairs(host_files) do
    if not M.is_repo_metadata(file) then host[file] = true end
  end
  local stale = {}
  for _, file in ipairs(repo_files) do
    if not M.is_repo_metadata(file) and not host[file] then stale[#stale + 1] = file end
  end
  table.sort(stale)
  return stale
end

return M
