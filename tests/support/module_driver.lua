-- 以指定仓库根调用子命令模块 main 的测试驱动。
local module_name, repo_root, command = arg[1], arg[2], arg[3]
package.path = repo_root .. "/?.lua;" .. repo_root .. "/?/init.lua;" .. package.path
local mod = require(module_name)
local args = {}
for index = 4, #arg do args[#args + 1] = arg[index] end
local code = mod.main(args, { repo_root = repo_root, command = command })
os.exit(type(code) == "number" and code or 0)
