import Foundation
import Testing
@testable import NeuralTermCore

@Suite("Bastion & VT Enhancement Tests")
struct BastionAndVTEnhancementTests {
    @Test("TOTPGenerator matches RFC 6238 SHA1 test vector")
    func totpRFCVector() {
        // RFC 6238 Appendix B test secret "12345678901234567890" in Base32 = GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ
        let secret = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"
        let t59 = Date(timeIntervalSince1970: 59)
        let code = TOTPGenerator.generate(secretOrURI: "otpauth://totp/JumpServer?secret=\(secret)&digits=8&period=30", at: t59)
        #expect(code?.digits == "94287082")
        #expect(code?.remainingSeconds == 1)
    }

    @Test("BastionPromptDetector identifies MFA, Password, Opt> menu, and disconnects")
    func promptDetection() {
        #expect(BastionPromptDetector.detect(in: "Please input [MFA auth]: ") == .mfa)
        #expect(BastionPromptDetector.detect(in: "admin@jump.example.com's password:") == .password)
        #expect(BastionPromptDetector.detect(in: "Enter passphrase for key '/Users/testuser/.ssh/id_ed25519':") == .password)
        #expect(BastionPromptDetector.detect(in: "Page: 1/3\nOpt> ") == .jumpServerMenu)
        #expect(BastionPromptDetector.detect(in: "Connection to jump.example.com closed.") == .disconnected)
    }

    @Test("BastionProfile omits -i flag when identityFilePath is empty to use local default SSH keys")
    func defaultLocalKeyCommand() {
        let profile = BastionProfile(name: "Prod Jump", host: "jump.example.com", username: "ops")
        #expect(!profile.sshCommandLine.contains(" -i "))
        #expect(profile.sshCommandLine == "ssh -o ServerAliveInterval=30 -o ServerAliveCountMax=3 ops@jump.example.com")

        let tunnel = BastionProfile(
            name: "DB Tunnel",
            host: "db-gateway",
            username: "ops",
            proxyJump: "bastion-a",
            localForward: "15432:192.0.2.5:5432 16379:198.51.100.6:6379"
        )
        #expect(tunnel.sshCommandLine.contains("-J bastion-a"))
        #expect(tunnel.sshCommandLine.contains("-L 15432:192.0.2.5:5432 -L 16379:198.51.100.6:6379"))
    }

    @Test("InteractiveCommandClassifier catches ssh, tmux, kubectl exec, and ignores ls")
    func interactiveClassification() {
        #expect(InteractiveCommandClassifier.isInteractiveOrRemote("ssh -p 2222 ops@jump.example.com"))
        #expect(InteractiveCommandClassifier.isInteractiveOrRemote("kubectl exec -it pod-1 -- bash"))
        #expect(!InteractiveCommandClassifier.isInteractiveOrRemote("ls -la"))
        #expect(!InteractiveCommandClassifier.isInteractiveOrRemote("git status"))
    }

    @Test("TerminalEmulator decodes DEC Special Graphics box-drawing and supports search")
    func decBoxDrawingAndSearch() {
        let emu = TerminalEmulator(cols: 20, rows: 4)
        emu.feed(Data("\u{1B}(0lqqqk\u{1B}(B\r\nJumpServer Opt>".utf8))

        let snap = emu.snapshot()
        let line0 = snap.visibleRows[0].prefix(5).map { String($0.character) }.joined()
        #expect(line0 == "┌───┐")

        let plain = emu.recentPlainText(maxLines: 10)
        #expect(plain.contains("┌───┐"))
        #expect(plain.contains("JumpServer Opt>"))

        let hits = emu.search(query: "JumpServer")
        #expect(hits.count == 1)
        #expect(hits[0].totalRow == 1)
        #expect(hits[0].col == 0)
    }

    @Test("SSHConfigParser parses Host aliases and ignores wildcards")
    func sshConfigParsing() {
        let sample = """
        # global defaults
        Host *
            ServerAliveInterval 60

        Host jms
            User limingwei
            Port 2222
            HostName jms.ddpurse.com

        Host aws
            HostName 44.235.241.213
            User root
        """
        let hosts = SSHConfigParser.parse(sample)
        #expect(hosts.count == 2)
        #expect(hosts[0].alias == "jms")
        #expect(hosts[0].port == 2222)
        #expect(hosts[0].user == "limingwei")
        #expect(hosts[0].toBastionProfile().sshCommandLine == "ssh -o ServerAliveInterval=30 -o ServerAliveCountMax=3 -p 2222 limingwei@jms")
        #expect(hosts[1].alias == "aws")
        #expect(hosts[1].port == 22)
    }

    @Test("SafeCommandClassifier allows read-only inspection and blocks mutations")
    func safeCommandClassification() {
        #expect(SafeCommandClassifier.isSafeReadOnly("ls -la"))
        #expect(SafeCommandClassifier.isSafeReadOnly("ps aux | grep python"))
        #expect(SafeCommandClassifier.isSafeReadOnly("git status"))
        #expect(!SafeCommandClassifier.isSafeReadOnly("rm -rf /tmp/foo"))
        #expect(!SafeCommandClassifier.isSafeReadOnly("echo hi > out.txt"))
        #expect(!SafeCommandClassifier.isSafeReadOnly("ls && sudo reboot"))
    }

    @Test("TerminalEmulator updates cursor style via DECSCUSR")
    func decscusrCursorStyle() {
        let emu = TerminalEmulator(cols: 20, rows: 4)
        #expect(emu.snapshot().cursorStyle == .block)

        emu.feed(Data("\u{1B}[6 q".utf8))
        #expect(emu.snapshot().cursorStyle == .bar)

        emu.feed(Data("\u{1B}[4 q".utf8))
        #expect(emu.snapshot().cursorStyle == .underline)

        emu.feed(Data("\u{1B}[2 q".utf8))
        #expect(emu.snapshot().cursorStyle == .block)
    }
}
