import NeuralTermCore
import SwiftUI

struct CommandBlocksSidebar: View {
    let session: TerminalSessionController

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().opacity(0.3)

            if session.blockStore.blocks.isEmpty {
                emptyState
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            ForEach(session.blockStore.blocks) { block in
                                CommandBlockCard(
                                    block: block,
                                    onCopyOutput: {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(block.output, forType: .string)
                                    },
                                    onDiagnose: {
                                        session.diagnose(block: block)
                                    }
                                )
                                .id(block.id)
                            }
                        }
                        .padding(12)
                    }
                    .onChange(of: session.blockStore.blocks.count) { _, _ in
                        if let last = session.blockStore.blocks.last {
                            withAnimation(.easeOut(duration: 0.2)) {
                                proxy.scrollTo(last.id, anchor: .bottom)
                            }
                        }
                    }
                }
            }

            if session.diagnosingBlock != nil {
                Divider().opacity(0.3)
                DiagnosisDrawer(session: session)
            }
        }
        .background(Color(nsColor: NSColor(red: 0.07, green: 0.09, blue: 0.12, alpha: 1)))
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "square.stack.3d.up.fill")
                .foregroundStyle(.blue)
            Text("Command Blocks")
                .font(.headline)
            Spacer()
            Text("\(session.blockStore.blocks.count)")
                .font(.caption.monospacedDigit())
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(.white.opacity(0.08), in: Capsule())
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: "terminal")
                .font(.system(size: 28))
                .foregroundStyle(.secondary)
            Text("等待执行命令")
                .font(.subheadline.weight(.medium))
            Text("每条 zsh 命令都会通过 OSC 133 自动切片成结构化块，支持折叠、复制与报错一键 AI 诊断。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 20)
            Spacer()
        }
    }
}

private struct CommandBlockCard: View {
    let block: CommandBlock
    let onCopyOutput: () -> Void
    let onDiagnose: () -> Void

    @State private var isExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 6) {
                statusBadge
                VStack(alignment: .leading, spacing: 2) {
                    Text(block.command.isEmpty ? "(command)" : block.command)
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .textSelection(.enabled)

                    Text(abbreviateHome(block.cwd))
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                if let duration = block.duration {
                    Text(String(format: "%.2fs", duration))
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }

            if !block.output.isEmpty {
                if isExpanded {
                    Text(block.output)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 6))
                }
            }

            HStack(spacing: 8) {
                if !block.output.isEmpty {
                    Button {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            isExpanded.toggle()
                        }
                    } label: {
                        Label(isExpanded ? "收起输出" : "查看输出", systemImage: isExpanded ? "chevron.up" : "chevron.down")
                    }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                    Button(action: onCopyOutput) {
                        Label("复制", systemImage: "doc.on.doc")
                    }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                Spacer()

                Button(action: onDiagnose) {
                    Label(block.isFailed ? "AI 诊断" : "AI 解释", systemImage: "sparkles")
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            block.isFailed ? Color.red.opacity(0.22) : Color.blue.opacity(0.18),
                            in: Capsule()
                        )
                        .foregroundStyle(block.isFailed ? Color.red : Color.blue)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.white.opacity(0.05))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(block.isFailed ? Color.red.opacity(0.35) : Color.white.opacity(0.08), lineWidth: 1)
                )
        )
    }

    @ViewBuilder
    private var statusBadge: some View {
        if block.isRunning {
            ProgressView()
                .controlSize(.mini)
                .padding(.top, 2)
        } else if let code = block.exitCode {
            Text("\(code)")
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background((code == 0 ? Color.green : Color.red).opacity(0.2), in: Capsule())
                .foregroundStyle(code == 0 ? Color.green : Color.red)
        }
    }

    private func abbreviateHome(_ path: String) -> String {
        let home = NSHomeDirectory()
        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }
}

private struct DiagnosisDrawer: View {
    let session: TerminalSessionController

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("AI 诊断", systemImage: "sparkles")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.blue)
                if session.lastRedactionCount > 0 {
                    Text("已脱敏 \(session.lastRedactionCount) 处密钥")
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.18), in: Capsule())
                        .foregroundStyle(.orange)
                }
                Spacer()
                if session.isDiagnosing {
                    ProgressView().controlSize(.small)
                }
                Button {
                    session.diagnosingBlock = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            if let error = session.aiErrorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            } else {
                ScrollView {
                    Text(session.diagnosisOutput.isEmpty ? "正在分析上下文与报错..." : session.diagnosisOutput)
                        .font(.system(size: 12))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .frame(maxHeight: 160)
            }

            if let suggested = session.extractFirstCodeBlock(from: session.diagnosisOutput), !suggested.isEmpty {
                Button {
                    session.sendInput(suggested)
                } label: {
                    Label("填入修复命令到终端", systemImage: "arrow.turn.down.left")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(12)
        .background(Color.black.opacity(0.25))
    }
}
