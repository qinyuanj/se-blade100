-- CLI 测试只需要仓库模块搜索路径；跨文件隔离由 .busted 的 auto-insulate 负责。
package.path = table.concat({
  "./?.lua",
  "./?/init.lua",
  package.path,
}, ";")

return function()
  return true
end
