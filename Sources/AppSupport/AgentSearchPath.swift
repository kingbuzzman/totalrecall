/// Where to look for an agent's command, as the user's shell would: the PATH their login shell sets up, which an app
/// opened from the Finder does not get, then the folders such commands install into.
package enum AgentSearchPath {
    /// The folders of the PATH a login shell printed on a line of its own after `marker`, among whatever its startup
    /// files printed before; nil if it printed none.
    package static func folders(inShellOutput output: String, after marker: String) -> [String]? {
        guard let line = output.split(separator: "\n").last(where: { $0.hasPrefix(marker) }) else { return nil }
        return line.dropFirst(marker.count).split(separator: ":").map(String.init)
    }

    /// The login shell's folders, if it said, then `usual`, each once, in that order, without empty ones.
    package static func folders(shell: [String]?, usual: [String]) -> [String] {
        var seen = Set<String>()
        return ((shell ?? []) + usual).filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}
