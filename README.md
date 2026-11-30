# NeuralTerm

macOS 原生 AI 增强终端（Swift 6 + AppKit + SwiftUI + Darwin PTY）。

## 已实现架构（Phase 1 + AI 基础闭环）

- **`Packages/NeuralTermCore`**：纯 Swift + C 引擎模块（无 UI 依赖，可独立 `swift test`）
  - `CNeuralPTY` / `PTYSession`：基于 Darwin `forkpty` 与 `TIOCSWINSZ` 的伪终端进程管理
  - `ZshIntegration`：通过隔离 `ZDOTDIR` 代理加载用户配置并自动注入 `OSC 133;A/B/C/D`、`OSC 633;E` 与 `OSC 7`
  - `SemanticStreamScanner` & `BlockStore`：从字节流实时切分结构化 `CommandBlock`（命令、目录、纯净输出、退出码、耗时）与备用屏（TUI）状态
  - `TerminalEmulator`：VT500 字符网格引擎（16/256/24-bit TrueColor、CJK 双宽字符、Scrollback、Alternate Screen）
  - `SecretRedactor`、`ContextBuilder`、`KeychainStore`、`OpenAICompatibleProvider`：敏感信息脱敏、Keychain 密钥存储与 OpenAI/Ollama 流式接口
- **`NeuralTermApp`**：macOS 原生桌面界面
  - `TerminalCanvasNSView`：AppKit `NSView` + `NSTextInputClient`（原生中文输入法支持）、鼠标选区复制/粘贴、快捷键编码
  - `CommandBlocksSidebar`：实时命令块卡片流（折叠/复制/AI 诊断抽屉）
  - `AICommandBarOverlay`：`Cmd+K` 自然语言生成 zsh 命令（流式输出，支持仅填入或填入并执行）

## 运行与测试

```bash
# 运行核心单元测试与 PTY 端到端测试
swift test --disable-sandbox --package-path Packages/NeuralTermCore

# 重新生成 Xcode 工程并构建应用
xcodegen generate
xcodebuild -project NeuralTerm.xcodeproj -scheme NeuralTerm -configuration Debug -derivedDataPath .derivedData -IDEPackageSupportDisableManifestSandbox=YES CODE_SIGNING_ALLOWED=NO build
```

构建产物位于 `.derivedData/Build/Products/Debug/NeuralTerm.app`。
