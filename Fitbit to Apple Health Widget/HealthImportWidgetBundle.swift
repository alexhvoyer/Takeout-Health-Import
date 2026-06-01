import SwiftUI
import WidgetKit

/// `@main` entry point for the widget extension. Hosts the three Live
/// Activities the app drives — import, wipe, stats. No home-screen widgets
/// for now; this extension exists solely for ActivityKit surfaces (Lock
/// Screen card and Dynamic Island).
@main
struct HealthImportWidgetBundle: WidgetBundle {
    var body: some Widget {
        ImportLiveActivity()
        WipeLiveActivity()
        StatsLiveActivity()
    }
}
