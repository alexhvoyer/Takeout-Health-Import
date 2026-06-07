//
//  Takeout_Health_ImportApp.swift
//  Takeout Health Import
//
//  Created by Alexander Khvoynitsky on 5/23/26.
//

import SwiftUI

@main
struct Takeout_Health_ImportApp: App {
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
