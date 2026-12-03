# CLI 采用 Windows 原生环境

部署依赖 Windows `robocopy`，编辑器与 `editor-cli` 也运行在 Windows，因此仓库 CLI、测试与 CI 统一采用 Windows 原生路径和进程模型，不维护 WSL、macOS 或 Linux 的并行实现。

这一约束用单一接缝换取可验证的路径、引用和子进程语义；若未来需要跨平台，必须重新设计该接缝及 transport 测试，而不是零散增加路径转换分支。
