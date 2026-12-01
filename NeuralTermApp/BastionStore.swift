import AppKit
import Foundation
import NeuralTermCore
import Observation
import SwiftUI
import UniformTypeIdentifiers

@MainActor
@Observable
final class BastionStore {
    private enum Keys {
        static let profiles = "neuralterm.bastion.profiles"
    }

    var profiles: [BastionProfile] = [] {
        didSet { saveProfiles() }
    }

    private let keychain = KeychainStore(service: "com.neuralterm.app.bastion")

    init() {
        loadProfiles()
    }

    func password(for profileID: UUID) -> String {
        keychain.read(account: "pwd.\(profileID.uuidString)") ?? ""
    }

    func setPassword(_ value: String, for profileID: UUID) {
        let account = "pwd.\(profileID.uuidString)"
        if value.isEmpty {
            keychain.delete(account: account)
        } else {
            try? keychain.save(value, account: account)
        }
    }

    func totpSecret(for profileID: UUID) -> String {
        keychain.read(account: "totp.\(profileID.uuidString)") ?? ""
    }

    func setTOTPSecret(_ value: String, for profileID: UUID) {
        let account = "totp.\(profileID.uuidString)"
        if value.isEmpty {
            keychain.delete(account: account)
        } else {
            try? keychain.save(value, account: account)
        }
    }

    func deleteProfile(_ id: UUID) {
        setPassword("", for: id)
        setTOTPSecret("", for: id)
        profiles.removeAll { $0.id == id }
    }

    func upsert(_ profile: BastionProfile, password: String, totpSecret: String) {
        if let idx = profiles.firstIndex(where: { $0.id == profile.id }) {
            profiles[idx] = profile
        } else {
            profiles.append(profile)
        }
        setPassword(password, for: profile.id)
        setTOTPSecret(totpSecret, for: profile.id)
    }

    @discardableResult
    func importFromSSHConfig() -> Int {
        let parsed = SSHConfigParser.loadDefaultConfig()
        var added = 0
        for host in parsed {
            let exists = profiles.contains { $0.host == host.alias || $0.name == host.alias }
            if !exists {
                profiles.append(host.toBastionProfile())
                added += 1
            }
        }
        return added
    }

    /// Finds any stored TOTP secret (preferring the active profile, otherwise first configured profile).
    func bestAvailableTOTPSecret(preferredProfileID: UUID?) -> String? {
        if let preferredProfileID {
            let s = totpSecret(for: preferredProfileID)
            if !s.isEmpty { return s }
        }
        for p in profiles {
            let s = totpSecret(for: p.id)
            if !s.isEmpty { return s }
        }
        return nil
    }

    private func loadProfiles() {
        guard let data = UserDefaults.standard.data(forKey: Keys.profiles),
              let decoded = try? JSONDecoder().decode([BastionProfile].self, from: data) else {
            return
        }
        profiles = decoded
    }

    private func saveProfiles() {
        if let data = try? JSONEncoder().encode(profiles) {
            UserDefaults.standard.set(data, forKey: Keys.profiles)
        }
    }
}

struct BastionProfilesSheet: View {
    @Bindable var bastionStore: BastionStore
    let onConnect: (BastionProfile) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var editingProfile: BastionProfile?
    @State private var isCreatingNew = false
    @State private var importMessage: String?
    @State private var searchText = ""

    private var filteredProfiles: [BastionProfile] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return bastionStore.profiles }
        return bastionStore.profiles.filter { p in
            p.name.localizedCaseInsensitiveContains(q)
                || p.host.localizedCaseInsensitiveContains(q)
                || p.username.localizedCaseInsensitiveContains(q)
                || p.jumpServerTarget.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("堡垒机 / JumpServer 连接管理", systemImage: "shield.lefthalf.filled")
                    .font(.title3.weight(.semibold))
                Spacer()
                Button {
                    let count = bastionStore.importFromSSHConfig()
                    importMessage = count > 0
                        ? "已从 ~/.ssh/config 导入 \(count) 个配置"
                        : "~/.ssh/config 中的主机已全部导入或为空"
                } label: {
                    Label("导入 ~/.ssh/config", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    editingProfile = BastionProfile(name: "", host: "", username: "")
                    isCreatingNew = true
                } label: {
                    Label("新建配置", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }

            if let importMessage {
                Text(importMessage)
                    .font(.caption)
                    .foregroundStyle(.green)
            }

            if bastionStore.profiles.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "server.rack")
                        .font(.system(size: 32))
                        .foregroundStyle(.secondary)
                    Text("尚未添加堡垒机配置")
                        .font(.headline)
                    Text("配置 JumpServer 地址、Keychain 密码和 MFA TOTP 密钥后，可一键直连并在验证时自动提示填入动态码。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 360)
                    Spacer()
                }
                .frame(maxWidth: .infinity, minHeight: 220)
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("搜索堡垒机名称、Host、用户或资产…", text: $searchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))

                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(filteredProfiles) { profile in
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(profile.name.isEmpty ? profile.host : profile.name)
                                            .font(.system(size: 13, weight: .semibold))
                                        if profile.identityFilePath.isEmpty {
                                            Text("本机私钥")
                                                .font(.system(size: 9.5, weight: .medium))
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1)
                                                .background(Color.white.opacity(0.08), in: Capsule())
                                                .foregroundStyle(.secondary)
                                        }
                                        if !bastionStore.totpSecret(for: profile.id).isEmpty {
                                            Text("MFA")
                                                .font(.system(size: 9.5, weight: .bold))
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1)
                                                .background(Color.blue.opacity(0.2), in: Capsule())
                                                .foregroundStyle(.blue)
                                        }
                                        if !profile.jumpServerTarget.isEmpty {
                                            Text("目标: \(profile.jumpServerTarget)")
                                                .font(.system(size: 10, design: .monospaced))
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1)
                                                .background(Color.green.opacity(0.18), in: Capsule())
                                                .foregroundStyle(.green)
                                        }
                                        if !profile.localForward.isEmpty {
                                            Text("隧道 -L")
                                                .font(.system(size: 9.5, weight: .semibold))
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1)
                                                .background(Color.purple.opacity(0.18), in: Capsule())
                                                .foregroundStyle(.purple)
                                        }
                                    }
                                    Text(profile.sshCommandLine)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()

                                Button(role: .destructive) {
                                    bastionStore.deleteProfile(profile.id)
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.caption)
                                }
                                .buttonStyle(.borderless)
                                .help("删除配置")

                                Button("编辑") {
                                    isCreatingNew = false
                                    editingProfile = profile
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)

                                Button("连接") {
                                    onConnect(profile)
                                    dismiss()
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            }
                            .padding(10)
                            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .stroke(Color.white.opacity(0.08), lineWidth: 1)
                            )
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) {
                                onConnect(profile)
                                dismiss()
                            }
                        }
                    }
                }
                .frame(minHeight: 220, maxHeight: 340)
            }

            HStack {
                Text("密码与 MFA 密钥均加密保存在 macOS Keychain 中。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("关闭") { dismiss() }
            }
        }
        .padding(20)
        .frame(width: 580)
        .sheet(item: $editingProfile) { profile in
            BastionProfileEditorSheet(
                initialProfile: profile,
                initialPassword: isCreatingNew ? "" : bastionStore.password(for: profile.id),
                initialTOTPSecret: isCreatingNew ? "" : bastionStore.totpSecret(for: profile.id),
                onSave: { updated, pwd, totp in
                    bastionStore.upsert(updated, password: pwd, totpSecret: totp)
                }
            )
        }
    }
}

private struct BastionProfileEditorSheet: View {
    @State private var name: String
    @State private var host: String
    @State private var port: String
    @State private var username: String
    @State private var identityFilePath: String
    @State private var jumpServerTarget: String
    @State private var proxyJump: String
    @State private var localForward: String
    @State private var password: String
    @State private var totpSecret: String
    private let profileID: UUID
    private let onSave: (BastionProfile, String, String) -> Void
    @Environment(\.dismiss) private var dismiss

    init(
        initialProfile: BastionProfile,
        initialPassword: String,
        initialTOTPSecret: String,
        onSave: @escaping (BastionProfile, String, String) -> Void
    ) {
        self.profileID = initialProfile.id
        _name = State(initialValue: initialProfile.name)
        _host = State(initialValue: initialProfile.host)
        _port = State(initialValue: String(initialProfile.port))
        _username = State(initialValue: initialProfile.username)
        _identityFilePath = State(initialValue: initialProfile.identityFilePath)
        _jumpServerTarget = State(initialValue: initialProfile.jumpServerTarget)
        _proxyJump = State(initialValue: initialProfile.proxyJump)
        _localForward = State(initialValue: initialProfile.localForward)
        _password = State(initialValue: initialPassword)
        _totpSecret = State(initialValue: initialTOTPSecret)
        self.onSave = onSave
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("编辑堡垒机配置")
                .font(.title3.weight(.semibold))

            Form {
                TextField("显示名称 (如: 生产 JumpServer)", text: $name)
                TextField("主机地址 (Host / IP)", text: $host)
                TextField("端口 (默认 22)", text: $port)
                TextField("用户名 (Username)", text: $username)

                HStack(spacing: 8) {
                    TextField("私钥路径 (留空自动用本机默认私钥)", text: $identityFilePath)
                    Button("选择…") {
                        pickSSHKeyFile()
                    }
                    .controlSize(.small)
                    if !identityFilePath.isEmpty {
                        Button("重置默认") {
                            identityFilePath = ""
                        }
                        .controlSize(.small)
                    }
                }

                SecureField("登录密码 (可选，存入 Keychain)", text: $password)
                SecureField("MFA / TOTP Secret 或 otpauth:// (可选)", text: $totpSecret)
                TextField("Opt> 快捷目标资产 (可选，如 192.0.2.20)", text: $jumpServerTarget)
                TextField("ProxyJump 多跳主机 -J (可选，如 ops@bastion-a)", text: $proxyJump)
                TextField("本地端口转发 -L (可选，如 15432:192.0.2.5:5432)", text: $localForward)
            }
            .formStyle(.grouped)

            let localKeys = BastionProfile.detectLocalSSHKeyNames()
            if identityFilePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(localKeys.isEmpty
                    ? "留空将自动使用本机 SSH Agent 与 ~/.ssh/config 默认认证。"
                    : "留空将自动使用本机 SSH Agent 与默认私钥（已检测到：\(localKeys.joined(separator: ", "))）。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if !totpSecret.isEmpty, let preview = TOTPGenerator.generate(secretOrURI: totpSecret) {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.shield.fill")
                        .foregroundStyle(.green)
                    Text("动态码校验通过：\(preview.digits)（剩余 \(preview.remainingSeconds)s）")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.green)
                }
            }

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("保存") {
                    let parsedPort = Int(port) ?? 22
                    let profile = BastionProfile(
                        id: profileID,
                        name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                        host: host.trimmingCharacters(in: .whitespacesAndNewlines),
                        port: parsedPort > 0 ? parsedPort : 22,
                        username: username.trimmingCharacters(in: .whitespacesAndNewlines),
                        identityFilePath: identityFilePath.trimmingCharacters(in: .whitespacesAndNewlines),
                        jumpServerTarget: jumpServerTarget.trimmingCharacters(in: .whitespacesAndNewlines),
                        proxyJump: proxyJump.trimmingCharacters(in: .whitespacesAndNewlines),
                        localForward: localForward.trimmingCharacters(in: .whitespacesAndNewlines)
                    )
                    onSave(profile, password, totpSecret.trimmingCharacters(in: .whitespacesAndNewlines))
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 540)
    }

    private func pickSSHKeyFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.directoryURL = URL(fileURLWithPath: (NSHomeDirectory() as NSString).appendingPathComponent(".ssh"))
        if panel.runModal() == .OK, let url = panel.url {
            identityFilePath = url.path
        }
    }
}
