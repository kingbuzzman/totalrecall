import Testing

/// Longer time limits than the 15 s scripts/test-timeouts gives each test, for the tests that need them: on a test, or
/// on a suite for every test in it. The script reads the seconds from the name, so a new one is only a new name.
extension Tag {
    /// A recording test on CI: up to three attempts (`RetriedOnCI`) of up to about 16 s each.
    @Tag static var timeout60s: Self
    /// Three attempts of a two-minute recording, about 140 s each with the rig and the checks.
    @Tag static var timeout450s: Self
}
