import Foundation
import CodexMeterCore

final class CodexHelperProcess: @unchecked Sendable {
    private let sendLock = NSLock()
    private let stateLock = NSLock()
    private let maxResponseBytes = 1_048_576
    private let responseTimeout: TimeInterval = 15
    private let helperURLProvider: (() throws -> URL)?
    private let helperCandidateURLsProvider: (() -> [URL])?
    private let beforePublishingLaunch: (() -> Void)?
    private let terminationGrace: TimeInterval
    private var process: Process?
    private var stdinHandle: FileHandle?
    private var stdoutHandle: FileHandle?
    private var stderrHandle: FileHandle?
    private var resetGeneration: UInt64 = 0

    init(
        helperURLProvider: (() throws -> URL)? = nil,
        helperCandidateURLsProvider: (() -> [URL])? = nil,
        beforePublishingLaunch: (() -> Void)? = nil,
        terminationGrace: TimeInterval = 5
    ) {
        self.helperURLProvider = helperURLProvider
        self.helperCandidateURLsProvider = helperCandidateURLsProvider
        self.beforePublishingLaunch = beforePublishingLaunch
        self.terminationGrace = terminationGrace
    }

    deinit {
        _ = shutdown(captureStderr: false)
    }

    func send(_ line: String) throws -> String {
        sendLock.lock()
        defer { sendLock.unlock() }

        try ensureStarted()
        let handles = try currentHandles()

        do {
            try handles.stdin.write(contentsOf: Data((line + "\n").utf8))
        } catch {
            _ = shutdown(captureStderr: false)
            throw error
        }

        do {
            return try CodexHelperLineReader.readLine(
                from: handles.stdout,
                timeout: responseTimeout,
                maxBytes: maxResponseBytes
            )
        } catch {
            let stderr = shutdown(captureStderr: true)
            let message = stderr.map { "\(error.localizedDescription) \($0)" } ?? error.localizedDescription
            throw helperError(CodexSensitiveRedactor.redacted(message), code: 2)
        }
    }

    func reset() {
        // Closing the input lets the helper finish its request and end, and its end
        // interrupts a blocked stdout read. Closing stdout would not wake that read,
        // so the send that reads it, or the next send, closes the other handles.
        stateLock.lock()
        resetGeneration &+= 1
        let process = self.process
        let stdinHandle = self.stdinHandle
        self.stdinHandle = nil
        stateLock.unlock()

        stdinHandle?.closeFile()
        if let process {
            waitForExit(of: process)
        }
    }

    private func ensureStarted() throws {
        stateLock.lock()
        if process?.isRunning == true, stdinHandle != nil {
            stateLock.unlock()
            return
        }
        let launchGeneration = resetGeneration
        stateLock.unlock()

        _ = shutdown(captureStderr: false)

        let helperURL = try helperURLProvider?() ?? locateHelperURL()

        let process = Process()
        process.executableURL = helperURL
        process.environment = Self.helperEnvironment(from: ProcessInfo.processInfo.environment)

        let stdin = Pipe()
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr

        try process.run()
        beforePublishingLaunch?()

        stateLock.lock()
        guard resetGeneration == launchGeneration else {
            stateLock.unlock()
            stdin.fileHandleForWriting.closeFile()
            stdout.fileHandleForReading.closeFile()
            stderr.fileHandleForReading.closeFile()
            if process.isRunning {
                process.terminate()
            }
            throw helperError("Helper operation was cancelled.", code: 5)
        }
        self.process = process
        stdinHandle = stdin.fileHandleForWriting
        stdoutHandle = stdout.fileHandleForReading
        stderrHandle = stderr.fileHandleForReading
        stateLock.unlock()
    }

    /// The Codex crates in the helper read their own environment variables in every build, and
    /// some of them change where the saved sign-in is sent or which one is used. The service
    /// inherits the variables of the login session, so only the names the helper needs pass on.
    /// The proxy names are among them, because the connection stays encrypted end to end. The
    /// names that add a certificate authority are not, because they would end that.
    static func helperEnvironment(from environment: [String: String]) -> [String: String] {
        let allowed: Set<String> = [
            "HOME", "CFFIXED_USER_HOME", "APP_SANDBOX_CONTAINER_ID", "TMPDIR", "PATH",
            "USER", "LOGNAME", "LANG", "LC_ALL", "LC_CTYPE", "__CF_USER_TEXT_ENCODING",
            "HTTPS_PROXY", "https_proxy", "ALL_PROXY", "all_proxy", "NO_PROXY", "no_proxy"
        ]
        return environment.filter { name, _ in
            #if DEBUG
            if name.hasPrefix("CODEXEX_HELPER_") { return true }
            #endif
            return allowed.contains(name)
        }
    }

    private func currentHandles() throws -> (stdin: FileHandle, stdout: FileHandle) {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard let stdinHandle, let stdoutHandle else {
            throw helperError("Helper process handles are unavailable.", code: 1)
        }
        return (stdinHandle, stdoutHandle)
    }

    @discardableResult
    private func shutdown(captureStderr: Bool) -> String? {
        stateLock.lock()
        let process = self.process
        let stdinHandle = self.stdinHandle
        let stdoutHandle = self.stdoutHandle
        let stderrHandle = self.stderrHandle
        self.process = nil
        self.stdinHandle = nil
        self.stdoutHandle = nil
        self.stderrHandle = nil
        stateLock.unlock()

        stdinHandle?.closeFile()
        if let process {
            // Stdout stays open until then, so that the helper can still write its answer.
            waitForExit(of: process)
        }
        stdoutHandle?.closeFile()
        guard captureStderr, let stderrHandle else {
            stderrHandle?.closeFile()
            return nil
        }
        let data = stderrHandle.readDataToEndOfFile()
        stderrHandle.closeFile()
        return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
    }

    /// Waits for a helper whose input is closed. It may be replacing the saved sign-in
    /// tokens, and stopping it before the new ones are written signs the person out, so
    /// it gets time to finish. The next helper would use the same tokens and starts later.
    private func waitForExit(of process: Process) {
        if hasExited(process, within: terminationGrace) { return }
        process.terminate()
        if hasExited(process, within: 1) { return }
        kill(process.processIdentifier, SIGKILL)
    }

    /// `waitUntilExit` can miss the end of a process that another thread started.
    private func hasExited(_ process: Process, within seconds: TimeInterval) -> Bool {
        let deadline = DispatchTime.now() + seconds
        while process.isRunning {
            if DispatchTime.now() >= deadline { return false }
            Thread.sleep(forTimeInterval: 0.01)
        }
        return true
    }

    private func helperError(_ message: String, code: Int) -> NSError {
        NSError(domain: "CodexHelperProcess", code: code, userInfo: [NSLocalizedDescriptionKey: message])
    }

    private func locateHelperURL() throws -> URL {
        let fileManager = FileManager.default
        let candidateURLs = helperCandidateURLsProvider?() ?? helperCandidateURLs()

        // FileManager takes a decoded filesystem path, including spaces and %.
        if let helperURL = candidateURLs.first(where: { fileManager.fileExists(atPath: $0.path) }) {
            return helperURL
        }

        let searchedPaths = candidateURLs.map(\.path).joined(separator: ", ")
        throw helperError("Embedded helper is missing. Checked: \(searchedPaths)", code: 4)
    }

    private func helperCandidateURLs() -> [URL] {
        var candidates: [URL] = []

        if let executableURL = Bundle.main.executableURL {
            candidates.append(
                executableURL
                    .deletingLastPathComponent()
                    .deletingLastPathComponent()
                    .appending(path: "Helpers/codexex-helper")
            )

            candidates.append(
                executableURL
                    .deletingLastPathComponent()
                    .deletingLastPathComponent()
                    .deletingLastPathComponent()
                    .deletingLastPathComponent()
                    .deletingLastPathComponent()
                    .appending(path: "Helpers/codexex-helper")
            )
        }

        let bundleURL = Bundle.main.bundleURL
        candidates.append(
            bundleURL
                .appending(path: "Contents/Helpers/codexex-helper")
        )
        candidates.append(
            bundleURL
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appending(path: "Helpers/codexex-helper")
        )

        return Array(NSOrderedSet(array: candidates)) as? [URL] ?? candidates
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
