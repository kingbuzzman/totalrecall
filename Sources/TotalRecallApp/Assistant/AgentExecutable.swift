import Foundation

/// Finds an agent's command as the user's shell would: on the PATH their login shell sets up, which an app opened from
/// the Finder does not get, else in the folders such commands install into.
enum AgentExecutable {
    struct Found: Sendable {
        let url: URL
        /// The PATH to run it with, which it may need to find what it runs in turn, such as node.
        let path: String
    }

    /// The folders commands are installed into when not on the login shell's PATH.
    private static var usualFolders: [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return [
            "\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "\(home)/.claude/local", "\(home)/bin",
            "/usr/bin", "/bin",
        ]
    }

    /// Where `command` is; waits for the login shell, up to a few seconds, so not on the main thread.
    static func find(_ command: String) -> Result<Found, AgentSession.Failure> {
        var seen = Set<String>()
        let folders = ((loginShellPath() ?? []) + usualFolders).filter { !$0.isEmpty && seen.insert($0).inserted }
        let fileManager = FileManager.default
        guard let folder = folders.first(where: { fileManager.isExecutableFile(atPath: "\($0)/\(command)") }) else {
            return .failure(
                AgentSession.Failure(
                    "Can't find \(command): it's neither on your shell's PATH nor in ~/.local/bin, /opt/homebrew/bin "
                        + "or /usr/local/bin. Install it, or pick the other agent in Settings › Assistant."
                )
            )
        }
        return .success(Found(url: URL(filePath: "\(folder)/\(command)"), path: folders.joined(separator: ":")))
    }

    /// The PATH the user's login shell sets up; nil if it does not say within 5 seconds.
    private static func loginShellPath() -> [String]? {
        let marker = "__totalrecall_path__"
        let process = Process()
        process.executableURL = URL(filePath: ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh")
        process.arguments = ["-l", "-c", #"printf '\n%s%s\n' "\#(marker)" "$PATH""#]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do { try process.run() } catch { return nil }
        guard exited.wait(timeout: .now() + 5) == .success else {
            process.terminate()
            return nil
        }
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        guard let line = text.split(separator: "\n").last(where: { $0.hasPrefix(marker) }) else { return nil }
        return line.dropFirst(marker.count).split(separator: ":").map(String.init)
    }
}
