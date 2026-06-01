import SwiftUI

/// Root view shown by the app's `WindowGroup`. Three tabs: Import, Stats,
/// Wipe. iOS 26's default `TabView` already renders the bottom bar as a
/// floating Liquid Glass capsule, so we just compose `Tab` items without
/// further styling.
struct ContentView: View {
    @State private var selection: AppTab = .import_
    /// Drives the "Paused" copy in any in-flight Live Activity. iOS suspends
    /// long-running Tasks ~30s after backgrounding; without this signal the
    /// LA would keep showing the stale "Importing…" copy with frozen counters.
    @Environment(\.scenePhase) private var scenePhase

    enum AppTab: Hashable {
        case import_
        case stats
        case wipe
    }

    var body: some View {
        TabView(selection: $selection) {
            Tab("Import", systemImage: "arrow.down.heart.fill", value: AppTab.import_) {
                ImportView()
            }
            Tab("Stats", systemImage: "chart.bar.fill", value: AppTab.stats) {
                StatsView()
            }
            Tab("Wipe", systemImage: "trash.fill", value: AppTab.wipe) {
                WipeView()
            }
        }
        .tint(.pink)
        .onChange(of: scenePhase) { _, new in
            switch new {
            case .background:
                LiveActivityManager.shared.setBackgrounded(true)
            case .active:
                LiveActivityManager.shared.setBackgrounded(false)
            case .inactive:
                // Transitional state during app-switcher / Control Centre
                // pulls — don't toggle "paused" here, the work is still
                // running.
                break
            @unknown default:
                break
            }
        }
    }
}

#Preview {
    ContentView()
}
