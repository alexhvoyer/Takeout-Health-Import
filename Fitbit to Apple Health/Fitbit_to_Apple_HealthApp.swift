//
//  Fitbit_to_Apple_HealthApp.swift
//  Fitbit to Apple Health
//
//  Created by Alexander Khvoynitsky on 5/23/26.
//

import SwiftUI

@main
struct Fitbit_to_Apple_HealthApp: App {
    init() {
        // Sweep any Live Activity left over from a previous session that
        // was force-quit or crashed. Otherwise the Lock Screen would show
        // a frozen "Importing…" card until iOS' ~8h stale window kicks in.
        LiveActivityManager.shared.endOrphanedActivities()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
