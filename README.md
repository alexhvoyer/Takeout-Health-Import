# Takeout Health Import

An iOS app that pulls your Fitbit history out of a Google Takeout archive and
writes it into Apple Health — steps, heart rate, sleep stages, workouts,
calories, distance, and more — without sending a single byte off your device.

> Built for iOS 26. Bring-your-own-developer-team to sideload, or join an Apple
> Developer account on your iPhone via Xcode.

---

## What it does

Fitbit shut the door on most third-party sync paths, but you can still pull
your full history out of Google Takeout. The export is a tangle of per-day
CSVs and per-session JSONs — useful if you're a script, painful if you're a
person. This app reads the zip directly, normalises each record into a
`HKSample`, and batches it into the HealthKit store.

| Data type | Source files in the takeout | Apple Health type |
|---|---|---|
| Steps | `steps_*.csv` | Steps |
| Heart rate | `heart_rate_*.csv` | Heart Rate |
| Distance | `distance_*.csv` | Walking + Running Distance |
| Floors | `floors_*.csv` | Flights Climbed |
| Calories (split by BMR) | `calories_*.csv` + `Profile.csv` | Active Energy / Resting Energy |
| Blood oxygen | `oxygen_saturation_*.csv`, `daily_spo2.csv` | Oxygen Saturation |
| Respiratory rate | `daily_respiratory_rate.csv` | Respiratory Rate |
| Heart-rate variability | `daily_heart_rate_variability.csv` | HRV |
| Sleep | `sleep-*.json` | Sleep Analysis (deep / core / REM / awake) |
| Workouts | `exercise-*.json` | Workout (60+ activity types mapped) |
| Body weight | `weight.csv` | Body Mass |

The calorie split is the interesting bit. Fitbit's per-minute calorie file
reports a single number that mixes basal and active burn. The app computes
your basal rate from the Mifflin–St Jeor equation using `Profile.csv`
(height, weight, age, sex) and subtracts it from each minute's total, so
Apple Health gets a proper Resting + Active split instead of a single
"everything's active" column.

## Features

**Import tab**
- Drag-in any Google Takeout `.zip` from Files / iCloud Drive — even
  byte-range-only iCloud stubs get materialised into the sandbox before parse.
- Per-category multi-select. Skip what you don't want.
- Date range filter (last 14 days / last year / all time / custom).
- Heart-rate downsampling (default 15 s) to cut the ~14 M raw HR samples
  into ~2.4 M without meaningful precision loss.
- Live progress: parsed / saved / errors counters with monotonic elapsed
  timer, recovery hints on failure.

**Stats tab**
- Per-category sample count — counts only what *this app* has written
  (bundle-ID-matched `HKSource`s, so renames across app versions don't
  fragment the totals).
- Chunked `HKSampleQuery` over 365-day windows: bounded memory even for
  multi-year, 5-second-cadence heart-rate archives.

**Wipe tab**
- Bulk-delete every sample this app ever wrote, with the same date-range
  and per-category controls as Import.
- Press-and-hold confirmation — no second tap, no chance of an accidental
  delete.

**Live Activities + Dynamic Island**
- All three flows (import, wipe, stats) surface on the Lock Screen and
  Dynamic Island while they run.
- Outcome-driven UI: animated symbol while running, green seal on success,
  red triangle on failure, orange stop on cancel — visible for ~6 s before
  auto-dismiss.
- 25-second deferred pause flag rides the background-task grace window so
  the counters don't lie about being paused while iOS is still letting work
  through.
- Tap the activity → opens the app.

**iOS 26 polish**
- Liquid Glass UI throughout (`.glassEffect`, `GlassEffectContainer`,
  `Tab(_:systemImage:value:)`, `.buttonStyle(.glassProminent)`).
- Full Dynamic Type, VoiceOver labels with row-collapsed accessibility,
  `accessibilityReduceMotion`-aware animations.
- HIG-aligned recovery hints in every error card.

## Tech stack

- **Swift 5** / **iOS 26.0** deployment
- **SwiftUI** with `@Observable` view models
- **HealthKit** — sample save, source query, anchored deletes
- **ActivityKit** + **WidgetKit** — Live Activities & Dynamic Island
- **ZIPFoundation** ([weichsel/ZIPFoundation](https://github.com/weichsel/ZIPFoundation))
  for archive iteration
- **Foundation** — `XMLParser` (legacy path, since removed), `NSFileCoordinator`
  for iCloud materialisation
- Modern Swift concurrency (`async/await`, `Task`, `CheckedContinuation`,
  `actor`-free with `@MainActor` + `nonisolated` discipline)

## Architecture

Two targets:

```
Fitbit to Apple Health/           # main app target (iOS 26.0)
├── Fitbit_to_Apple_HealthApp.swift   # @main, orphan-LA reaper
├── RootView.swift                    # TabView host, scenePhase wiring
├── ContentView.swift                 # ImportView
├── StatsView.swift  WipeView.swift
├── HealthKitImporter.swift           # @Observable batch save pipeline
├── HealthKitCleanup.swift            # bulk-delete via predicate
├── HealthStats.swift                 # chunked HKSampleQuery counter
├── FitbitTakeoutSource.swift         # zip iterator + dispatcher
├── FitbitTakeoutParsers.swift        # per-minute CSV / daily / JSON parsers
├── FitbitProfile.swift               # Profile.csv + Mifflin–St Jeor BMR
├── HealthTypeRegistry.swift          # writable HKSampleType set
├── HealthDataCategory.swift          # user-facing category model
├── BatchSink.swift                   # parser ↔ HK save backpressure
├── LiveActivityManager.swift         # start / update / end + orphan reap
├── BackgroundTaskHolder.swift        # beginBackgroundTask wrapper
├── IdleTimerGate.swift               # ref-counted screen-on
├── HoldToConfirmButton.swift         # press-and-hold destructive control
└── DataCategorySection.swift  DateRangeSection.swift

Fitbit to Apple Health Widget/    # widget extension target
├── HealthImportWidgetBundle.swift    # @main WidgetBundle
├── ImportLiveActivity.swift          # LA + DI for import
├── WipeLiveActivity.swift            # LA + DI for wipe
├── StatsLiveActivity.swift           # LA + DI for stats
└── LiveActivityFormatting.swift      # palette + decimal/elapsed helpers

Shared Live Activity/             # dual-target source membership
└── LiveActivityAttributes.swift      # ActivityAttributes for all 3 flows
```

`LiveActivityAttributes.swift` is compiled into both the main app and the
widget extension so `ActivityKit` matches the same type identity across
processes — Apple's documented pattern for cross-process activities.

## Building

```sh
git clone <this-repo>
cd "Fitbit to Apple Health"

# Set up your own signing — see "Signing" below
cp Config/Config.local.example.xcconfig Config/Config.local.xcconfig
$EDITOR Config/Config.local.xcconfig          # fill in team + bundle ID

open "Fitbit to Apple Health.xcodeproj"
```

Build & run on a device (iOS 26.0+). Live Activities don't render in the
simulator. Dependencies resolve automatically via Swift Package Manager
(ZIPFoundation 0.9.19+).

### Signing

Signing values live in `.xcconfig` files instead of being hard-coded into
the project, so you set yours once and never touch the project file:

| File | Tracked? | Purpose |
|---|---|---|
| `Config/Config.xcconfig` | ✅ committed | Wired into the project. Holds placeholder defaults (`com.example.…`). **Don't edit.** |
| `Config/Config.local.example.xcconfig` | ✅ committed | Template you copy. |
| `Config/Config.local.xcconfig` | ❌ gitignored | Your real Team ID + bundle ID. Overrides the placeholders. |

```
// Config/Config.local.xcconfig
APP_DEVELOPMENT_TEAM = ABCDE12345              // your 10-char Team ID
APP_BUNDLE_ID        = com.yourname.TakeoutHealthImport
```

The project reads these as `$(APP_DEVELOPMENT_TEAM)` and `$(APP_BUNDLE_ID)`
(the widget appends `.LiveActivities` automatically). Find your Team ID in
**Xcode → Settings → Accounts**, or at
<https://developer.apple.com/account> → Membership. A free personal team
works for sideloading to your own device — note free-team apps expire after
7 days and need re-signing.

If you skip this step the project still opens and builds with the
placeholder IDs, but Xcode will refuse to sign until you supply a team.

> **Note on the bundle ID for HealthKit:** HealthKit requires an *explicit*
> App ID (not a wildcard), and an explicit App ID is globally unique on
> Apple's side — so you can't reuse someone else's prefix. Pick your own.

## Using it

1. Go to <https://takeout.google.com>, request a **Fitbit** export, wait for
   the email (can take days for multi-year accounts), download the zip.
2. AirDrop / iCloud the zip onto your iPhone.
3. Open the app, **Import** tab → **Choose file** → pick the zip.
4. Toggle categories you want, set a date range if needed, **Start import**.
5. Keep the device plugged in. Multi-year archives can take an hour or two —
   the Live Activity will keep you posted.
6. Check **Stats** to confirm counts, or **Wipe** to roll back.

## Privacy

- Everything happens **on your device**. There's no backend, no telemetry,
  no analytics.
- The zip you pick stays in its original location (iCloud / Files). Only a
  short-lived sandbox copy is made for parsing reliability and deleted on
  exit.
- HealthKit permissions are requested for the categories you import,
  separately from read-back for Stats / Wipe — both grant/deny lists are
  managed in **Settings → Apps → Health → Data Access & Devices → Takeout
  Health Import**.
- The app's `HKSource` is identified by its bundle ID. Wipe and Stats only
  ever touch samples whose source bundle ID matches the app — Apple Watch
  data and samples from other apps are never enumerated, counted, or
  deleted.

## Known limitations

- iOS suspends third-party apps after ~30 seconds in the background. We
  request a background task to extend that window, but multi-hour imports
  need the app foregrounded (screen stays on automatically via
  `isIdleTimerDisabled`).
- HealthKit doesn't deduplicate on save. Running the same import twice will
  produce duplicates — use the Wipe tab to clear before re-importing.
- Heart rate is downsampled to 15 s by default. You can disable it under
  Options if you want every Fitbit sample at native ~5 s cadence (caveat:
  many millions of writes).
- Live Activities can't push updates from a fully-suspended process. The
  on-screen "Paused — open the app to continue" copy is what you'll see if
  you background past the grace window.

## License

MIT — do whatever, just don't blame me if Apple Health does something
weird.

## Credits

- Built primarily with [Claude Code](https://claude.com/claude-code) /
  Claude Opus, with the human acting as architect, test driver, and design
  reviewer. Commit messages preserve the co-authorship.
- [ZIPFoundation](https://github.com/weichsel/ZIPFoundation) by Thomas
  Zoechling.
- Apple's WWDC22 ActivityKit and WWDC25 Liquid Glass sessions for the
  Dynamic Island and visual patterns.
