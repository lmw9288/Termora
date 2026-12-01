# Termora

Termora is a native macOS terminal with command blocks, SSH and bastion workflows, and an optional AI assistant. It is built with Swift 6, SwiftUI, AppKit, and a Darwin PTY.

## Features

- **Command feed and terminal modes** — view commands and output as searchable, copyable blocks; switch to a direct terminal view for interactive full-screen programs.
- **Tabs, splits, and workspace presets** — create tabs and split panes, then save a layout, working directories, terminal modes, and bastion-profile references for later.
- **SSH and bastion profiles** — import hosts from `~/.ssh/config`, use the local SSH agent or key files, and configure ProxyJump, port forwarding, passwords, and TOTP.
- **AI connections** — connect to OpenAI-compatible services, including Ollama, OpenAI, DeepSeek, OpenRouter, and custom endpoints. Each connection keeps its own model, endpoint, and Keychain API key.
- **Terminal agent** — the bundled OpenAI Agents SDK runtime can inspect redacted terminal context and propose commands. Command execution remains subject to Termora's read-only policy and user approval.
- **Command palette and snippets** — search commands, recent history, and reusable parameterized snippets.
- **Themes and appearance** — choose separate light and dark terminal themes, adjust font size and window opacity.
- **Local diagnostics** — rotating logs are written to `~/Library/Logs/Termora/termora.log`; log events omit prompts, commands, terminal output, URLs, and credentials.

## Requirements

- macOS 14 or later
- Xcode 16 or later with Swift 6
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) to generate the Xcode project
- Node.js 22 or later to use the terminal agent (Node.js is not bundled)

## Build

```bash
xcodegen generate
xcodebuild \
  -project NeuralTerm.xcodeproj \
  -scheme NeuralTerm \
  -configuration Release \
  -derivedDataPath .derivedData \
  -IDEPackageSupportDisableManifestSandbox=YES \
  CODE_SIGN_IDENTITY=- \
  CODE_SIGNING_ALLOWED=YES \
  build
```

The app is produced at `.derivedData/Build/Products/Release/Termora.app`. This local build uses an ad-hoc signature. The project does not enable App Sandbox because it runs the user's shell and PTY; it is not a notarized public distribution build.

## Build the Agent runtime

The Agent runtime is bundled with the app. Rebuild it after changing `AgentRuntime/agent-runner.mjs` or its dependencies:

```bash
cd AgentRuntime
npm ci
npm run build
```

`npm run build` bundles the pinned Agent SDK dependencies, copies the runner into the app resources, and regenerates the bundled third-party notices. Termora looks for a Node.js 22+ executable in common installation locations. Set `TERMORA_NODE_PATH` if Node.js is installed elsewhere.

## Run core tests

```bash
swift test --package-path Packages/NeuralTermCore
```

## Security and privacy

- AI API keys, bastion passwords, and TOTP secrets are stored in macOS Keychain. Workspace presets do not contain passwords or command output.
- Termora attempts to redact common API-key formats, bearer tokens, and private-key blocks before sending terminal context to the configured AI endpoint. Redaction is heuristic; review sensitive data before using AI features.
- AI prompts and attached terminal context are sent to the endpoint configured for the active AI connection. Review that provider's data-handling policy.
- Terminal commands run with the privileges of the current macOS user. Treat AI-proposed commands and SSH destinations as untrusted input and review them before execution.
- The app's development build is not sandboxed or notarized. Use only builds and source you trust.

## Third-party notices

The bundled Agent runtime contains third-party packages. Their package versions and license texts are included in [`NeuralTermApp/Resources/THIRD_PARTY_NOTICES.txt`](NeuralTermApp/Resources/THIRD_PARTY_NOTICES.txt) and regenerated from `AgentRuntime/package-lock.json`.

## License

No license has been added for Termora's own source code. Reuse and redistribution permissions have not been specified. This does not change the licenses of third-party dependencies listed in the notices file.
