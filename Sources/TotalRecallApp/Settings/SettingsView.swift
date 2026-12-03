import SwiftUI

/// Settings, a tab for each part: where recordings go, which calendars and when their meetings start, how they are
/// recorded and transcribed, the assistant, and the version. Changes apply from the next recording. The window is as
/// tall as it is made, `minimumHeight` at least, the same whichever tab shows, a tab that holds more scrolling; and as
/// tall the next time it opens. So no tab sizes itself to what it holds, as `.fixedSize` on its form would: laid out
/// that tall in a shorter window, it would not scroll, and what did not fit would be out of reach.
struct SettingsView: View {
    /// The shortest the window can be made.
    static let minimumHeight: CGFloat = 360
    /// The tab shown: General each time Settings opens, as the last one looked at is not kept.
    @State private var tab = 0
    /// How tall the window was made, saved a moment after it stops changing: not at every step of a drag, as each
    /// change to the settings file is written whole, and told to the app.
    @Setting(AppSettings.Key.settingsHeight) private var savedHeight = 560
    @State private var height: CGFloat?

    var body: some View {
        TabView(selection: $tab) {
            Tab("General", systemImage: "gearshape", value: 0) { GeneralSettings() }
            Tab("Calendars", systemImage: "calendar", value: 1) { CalendarSettings() }
            Tab("Recording", systemImage: "waveform", value: 2) { RecordingSettings() }
            Tab("Transcript", systemImage: "text.bubble", value: 3) { TranscriptSettings() }
            Tab("Assistant", systemImage: "sparkles", value: 4) { AssistantSettings() }
            Tab("About", systemImage: "info.circle", value: 5) { AboutSettings() }
        }
        .frame(width: 540)
        .frame(minHeight: Self.minimumHeight, idealHeight: CGFloat(savedHeight), maxHeight: .infinity)
        .onGeometryChange(for: CGFloat.self) {
            $0.size.height
        } action: {
            height = $0
        }
        .task(id: height) {
            guard let height, Int(height.rounded()) != savedHeight else { return }
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            savedHeight = Int(height.rounded())
        }
    }
}
