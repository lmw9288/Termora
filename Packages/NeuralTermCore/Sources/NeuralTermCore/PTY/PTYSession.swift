import CNeuralPTY
import Darwin
import Foundation

public enum PTYError: Error, LocalizedError {
    case spawnFailed(errno: Int32)

    public var errorDescription: String? {
        switch self {
        case .spawnFailed(let code):
            return "Failed to spawn PTY child process: \(String(cString: strerror(code))) (\(code))"
        }
    }
}

/// Manages a live child shell process attached to a Darwin pseudo-terminal.
public final class PTYSession: @unchecked Sendable {
    public typealias OutputHandler = @Sendable (Data) -> Void
    public typealias ExitHandler = @Sendable (Int32?) -> Void

    private let lock = NSLock()
    private var masterFD: Int32 = -1
    private var childPID: pid_t = -1
    private var readSource: DispatchSourceRead?
    private var integration: ZshIntegration?
    private var isClosed = false
    private let ioQueue = DispatchQueue(label: "com.neuralterm.pty.io", qos: .userInteractive)

    public init() {}

    deinit {
        terminate()
    }

    public func start(
        executable: String = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh",
        arguments: [String]? = nil,
        workingDirectory: String = NSHomeDirectory(),
        cols: UInt16 = 100,
        rows: UInt16 = 32,
        pixelWidth: UInt16 = 0,
        pixelHeight: UInt16 = 0,
        enableZshIntegration: Bool = true,
        onOutput: @escaping OutputHandler,
        onExit: @escaping ExitHandler
    ) throws {
        lock.lock()
        defer { lock.unlock() }

        guard masterFD < 0 else { return }

        let resolvedExec = executable.isEmpty ? "/bin/zsh" : executable
        let argvStrings = arguments ?? [resolvedExec, "-l"]

        var env = ProcessInfo.processInfo.environment
        if enableZshIntegration && resolvedExec.hasSuffix("zsh") {
            let zshIntegration = ZshIntegration()
            env = try zshIntegration.prepareEnvironment(baseEnvironment: env)
            self.integration = zshIntegration
        } else {
            env["TERM"] = env["TERM"] ?? "xterm-256color"
            env["TERM_PROGRAM"] = "NeuralTerm"
        }

        let envStrings = env.map { "\($0.key)=\($0.value)" }

        let cArgv = argvStrings.map { strdup($0) } + [nil]
        let cEnvp = envStrings.map { strdup($0) } + [nil]
        defer {
            for ptr in cArgv where ptr != nil { free(ptr) }
            for ptr in cEnvp where ptr != nil { free(ptr) }
        }

        var pid: pid_t = -1
        let fd = workingDirectory.withCString { cwdPtr in
            resolvedExec.withCString { execPtr in
                neural_pty_spawn(
                    execPtr,
                    cArgv,
                    cEnvp,
                    cwdPtr,
                    cols,
                    rows,
                    pixelWidth,
                    pixelHeight,
                    &pid
                )
            }
        }

        guard fd >= 0 else {
            integration?.cleanup()
            integration = nil
            throw PTYError.spawnFailed(errno: errno)
        }

        self.masterFD = fd
        self.childPID = pid
        self.isClosed = false

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: ioQueue)
        source.setEventHandler { [weak self] in
            self?.handleReadable(onOutput: onOutput, onExit: onExit)
        }
        source.setCancelHandler { [weak self] in
            self?.closeMasterFDIfNeeded()
        }
        self.readSource = source
        source.resume()
    }

    public func write(_ string: String) {
        guard let data = string.data(using: .utf8) else { return }
        write(data)
    }

    public func write(_ data: Data) {
        guard !data.isEmpty else { return }
        ioQueue.async { [weak self] in
            self?.writeSync(data)
        }
    }

    public func resize(cols: UInt16, rows: UInt16, pixelWidth: UInt16 = 0, pixelHeight: UInt16 = 0) {
        lock.lock()
        let fd = masterFD
        lock.unlock()
        guard fd >= 0 else { return }
        _ = neural_pty_resize(fd, cols, rows, pixelWidth, pixelHeight)
    }

    /// Queries the live tty flags (`echo`, `canonical`) so the UI can detect password prompts
    /// or interactive menus (such as JumpServer / ssh / fzf) that do not enter Alternate Screen.
    public func queryTermiosState() -> (echo: Bool, canonical: Bool)? {
        lock.lock()
        let fd = masterFD
        lock.unlock()
        guard fd >= 0 else { return nil }
        var echo: UInt8 = 1
        var icanon: UInt8 = 1
        guard neural_pty_query_termios(fd, &echo, &icanon) == 0 else { return nil }
        return (echo != 0, icanon != 0)
    }

    public func terminate() {
        lock.lock()
        let pid = childPID
        let source = readSource
        let zshInteg = integration
        readSource = nil
        integration = nil
        childPID = -1
        isClosed = true
        lock.unlock()

        source?.cancel()
        if pid > 0 {
            kill(pid, SIGHUP)
        }
        zshInteg?.cleanup()
    }

    private func writeSync(_ data: Data) {
        lock.lock()
        let fd = masterFD
        lock.unlock()
        guard fd >= 0 else { return }

        data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var offset = 0
            while offset < rawBuffer.count {
                let written = Darwin.write(fd, base.advanced(by: offset), rawBuffer.count - offset)
                if written > 0 {
                    offset += written
                } else if written < 0 && (errno == EINTR) {
                    continue
                } else if written < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
                    usleep(1000)
                } else {
                    break
                }
            }
        }
    }

    private func handleReadable(onOutput: OutputHandler, onExit: ExitHandler) {
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while true {
            lock.lock()
            let fd = masterFD
            lock.unlock()
            guard fd >= 0 else { return }

            let count = Darwin.read(fd, &buffer, buffer.count)
            if count > 0 {
                onOutput(Data(buffer[0..<count]))
            } else if count == 0 {
                finishProcess(onExit: onExit)
                return
            } else {
                if errno == EAGAIN || errno == EWOULDBLOCK {
                    return
                }
                if errno == EINTR {
                    continue
                }
                // EIO on macOS PTY means slave closed
                finishProcess(onExit: onExit)
                return
            }
        }
    }

    private func finishProcess(onExit: ExitHandler) {
        lock.lock()
        guard !isClosed else {
            lock.unlock()
            return
        }
        isClosed = true
        let pid = childPID
        let source = readSource
        let zshInteg = integration
        readSource = nil
        integration = nil
        childPID = -1
        lock.unlock()

        source?.cancel()
        zshInteg?.cleanup()

        var exitCode: Int32?
        if pid > 0 {
            var status: Int32 = 0
            if waitpid(pid, &status, WNOHANG) > 0 {
                if (status & 0x7F) == 0 {
                    exitCode = (status >> 8) & 0xFF
                } else {
                    exitCode = 128 + (status & 0x7F)
                }
            }
        }
        onExit(exitCode)
    }

    private func closeMasterFDIfNeeded() {
        lock.lock()
        let fd = masterFD
        masterFD = -1
        lock.unlock()
        if fd >= 0 {
            Darwin.close(fd)
        }
    }
}
