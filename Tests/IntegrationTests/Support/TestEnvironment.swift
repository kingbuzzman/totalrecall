import Foundation

enum TestEnvironment {
    static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    /// The binaries under test: the release builds in build/bin, or the ones the environment names, such as the
    /// instrumented builds of make coverage.
    static let totalrecall = executable(named: "totalrecall", override: "TOTALRECALL")
    static let transcribe = executable(named: "transcribe", override: "TRANSCRIBE")
    /// totalrecall on made-up hardware (see `AudioTestMode.virtual`), built next to the test bundle, as the integration
    /// tests depend on it.
    static let harness = Bundle(for: TotalRecallProcess.self).bundleURL.deletingLastPathComponent()
        .appendingPathComponent("TotalRecallHarness")

    static let version = (try? String(contentsOf: root.appendingPathComponent("VERSION"), encoding: .utf8))?
        .trimmingCharacters(in: .whitespacesAndNewlines)

    static let isCI = ProcessInfo.processInfo.environment["CI"] == "true"

    /// Whether this is one of GitHub's machines, which lack what a Mac has, such as on-device speech recognition; the
    /// only place a test may be skipped for what the machine lacks.
    static let isGitHubHosted = ProcessInfo.processInfo.environment["RUNNER_ENVIRONMENT"] == "github-hosted"

    /// Whether the binaries are built as the final version (`make FINAL=1`), as for a release.
    static let isFinal = ProcessInfo.processInfo.environment["FINAL"] == "1"

    /// Recordings and logs, kept after the run (CI uploads them).
    static let results: URL = {
        let path = ProcessInfo.processInfo.environment["RESULTS"]
        let results = path.map(URL.init(fileURLWithPath:)) ?? root.appendingPathComponent("build/test-results")
        try? FileManager.default.createDirectory(at: results, withIntermediateDirectories: true)
        return results
    }()

    static func result(_ name: String) -> URL {
        results.appendingPathComponent(name)
    }

    private static func executable(named name: String, override variable: String) -> URL {
        ProcessInfo.processInfo.environment[variable].map(URL.init(fileURLWithPath:))
            ?? root.appendingPathComponent("build/bin/\(name)")
    }
}
