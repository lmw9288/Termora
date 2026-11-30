# NeuralTerm

macOS 原生 AI 增强终端（Swift 6 + AppKit + SwiftUI + Darwin PTY）。

## V2 特性（Warp 式交互 + Ghostty 原生质感）

- **Warp 式主视图与就地命令块（[BlockFeedView.swift](NeuralTermApp/BlockFeedView.swift)）**
  - 移除冗余侧边栏，主视图直接以 `CommandBlock` 卡片流展示，保留 ANSI 16/256/24-bit TrueColor 输出与 `\r` 进度条行覆盖
  - 超过 24 行的输出自动折叠，支持悬浮复制命令/输出、重跑与块内联 **AI 诊断**（失败自动高亮，一键将修复命令填入输入框）
- **现代底部输入编辑器（[ModernInputEditorView.swift](NeuralTermApp/ModernInputEditorView.swift)）**
  - 基于 AppKit `NSTextView`，支持鼠标点击光标定位、原生中文输入法、`Shift+Enter` 多行编辑
  - `↑`/`↓` 浏览历史命令（自动预加载 `~/.zsh_history`），`Tab` 补全本地路径，`Ctrl+C` 中断进程
  - 以 `#` 开头直接进入 **行内 AI 模式**（结合当前目录、Git 分支/脏状态与最近 Block 上下文生成命令，自动密钥脱敏）
- **多标签与分屏 + 极简毛玻璃窗口（[WorkspaceManager.swift](NeuralTermApp/WorkspaceManager.swift) / [NeuralTermApp.swift](NeuralTermApp/NeuralTermApp.swift)）**
  - `⌘T` 新建标签页、`⌘D` 左右分屏、`⌘⇧D` 上下分屏、`⌘]` 切换焦点窗格、`⌘W` 关闭窗格/标签
  - `⌘\` 一键在 **Block 模式** 与 **经典直通终端模式** 间切换；运行 `vim` / `htop` 等全屏 TUI 时自动进入备用屏直通渲染
- **核心引擎（`Packages/NeuralTermCore`）**
  - `CNeuralPTY` / `PTYSession`、`ZshIntegration`（`ZDOTDIR` 代理注入 `OSC 133` + `OSC 633;E` + `OSC 7`）、`TerminalEmulator`、`SecretRedactor`、`KeychainStore`、`OpenAICompatibleProvider`

## 构建与测试

```bash
# 运行核心单元测试与 PTY 端到端测试
swift test --disable-sandbox --package-path Packages/NeuralTermCore

# 重新生成 Xcode 工程并构建 Release 应用
xcodegen generate
xcodebuild -project NeuralTerm.xcodeproj -scheme NeuralTerm -configuration Release -derivedDataPath .derivedData -IDEPackageSupportDisableManifestSandbox=YES CODE_SIGN_IDENTITY="-" CODE_SIGNING_ALLOWED=YES build
```
