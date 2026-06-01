import SwiftUI
import UniformTypeIdentifiers

private let decimalFormatter: NumberFormatter = {
    let f = NumberFormatter()
    f.numberStyle = .decimal
    return f
}()

private let byteFormatter: ByteCountFormatter = {
    let f = ByteCountFormatter()
    f.countStyle = .file
    return f
}()

struct ImportView: View {
    @State private var importer = HealthKitImporter()
    @State private var pickedFile: PickedFile?
    @State private var showFilePicker = false
    @Namespace private var glassNamespace

    private static let cardShape = RoundedRectangle(cornerRadius: 28, style: .continuous)
    private static let smallCardShape = RoundedRectangle(cornerRadius: 20, style: .continuous)

    var body: some View {
        NavigationStack {
            ZStack {
                backgroundGradient
                ScrollView {
                    GlassEffectContainer(spacing: 18) {
                        VStack(spacing: 22) {
                            header
                            filePickerSection
                            if importer.phase != .idle {
                                progressSection
                                    .transition(.opacity)
                            }
                            if importer.phase == .completed {
                                completionSection
                                    .transition(.opacity)
                            }
                            if importer.phase == .failed, let msg = importer.lastErrorMessage {
                                failureSection(msg)
                                    .transition(.opacity)
                            }
                            Spacer(minLength: 12)
                            footer
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 8)
                    }
                    // `.bouncy` overshoots — during the scale rebound a
                    // newly-inserted card is briefly smaller than its final
                    // size while the VStack already reserved the full slot,
                    // leaving a visible empty gap. `.smooth` is a critically
                    // damped spring that lands cleanly on the resting size.
                    .animation(.smooth, value: importer.phase)
                    .animation(.smooth, value: pickedFile)
                    .animation(.smooth, value: importer.takeoutOptions.enabledCategories)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            .navigationTitle("Takeout Health Import")
            .navigationBarTitleDisplayMode(.inline)
        }
        .tint(.pink)
        .fileImporter(
            isPresented: $showFilePicker,
            allowedContentTypes: [.zip, .xml],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                pickedFile = PickedFile(url: url)
            case .failure(let error):
                importer.lastErrorMessage = "File picker error: \(error.localizedDescription) — open Files, make sure the takeout zip is fully downloaded, then try picking it again."
            }
        }
    }

    // MARK: - Background

    private var backgroundGradient: some View {
        LinearGradient(
            colors: [
                Color.pink.opacity(0.18),
                Color(.systemBackground),
                Color.purple.opacity(0.08)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        .ignoresSafeArea()
    }

    // MARK: - Header

    private var header: some View {
        VStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(.pink.gradient)
                    .frame(width: 86, height: 86)
                    .shadow(color: .pink.opacity(0.35), radius: 18, y: 8)
                    .accessibilityHidden(true)
                Image(systemName: "arrow.down.heart.fill")
                    // `.largeTitle` is a semantic Dynamic Type-aware style;
                    // `.system(size:)` would freeze the icon at one size.
                    .font(.largeTitle.weight(.bold))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.white)
                    .accessibilityHidden(true)
            }
            .padding(.top, 8)
            Text("Import your fitness history into Apple Health")
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
            Text("Pick a Google Takeout zip from Fitbit, or a pre-converted Apple Health `export.xml`. Large takeouts take from minutes to a few hours — keep the device plugged in.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 6)
        }
    }

    // MARK: - File picker

    @ViewBuilder
    private var filePickerSection: some View {
        if let pickedFile {
            VStack(alignment: .leading, spacing: 16) {
                fileSummaryRow(for: pickedFile)
                if pickedFile.isZip {
                    Divider().opacity(0.5)
                    optionsBox
                }
                Divider().opacity(0.5)
                HStack(spacing: 10) {
                    Button {
                        importer.startImport(from: pickedFile.url)
                    } label: {
                        Label("Start import", systemImage: "play.fill")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                    }
                    .buttonStyle(.glassProminent)
                    .tint(.pink)
                    .disabled(importer.isRunning || importer.takeoutOptions.enabledCategories.isEmpty)

                    Button {
                        self.pickedFile = nil
                        showFilePicker = true
                    } label: {
                        Label("Choose other", systemImage: "folder")
                            .padding(.vertical, 4)
                    }
                    .buttonStyle(.glass)
                    .disabled(importer.isRunning)
                }

                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "info.circle")
                        .foregroundStyle(.secondary)
                    Text("HealthKit doesn't deduplicate. Running the same file twice creates duplicates — clear them on the Wipe tab if it happens.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(20)
            .glassEffect(.regular, in: Self.cardShape)
            .glassEffectID("file-card", in: glassNamespace)
        } else {
            Button {
                showFilePicker = true
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "doc.badge.plus")
                        .font(.title2)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Select Takeout zip or export.xml")
                            .font(.body.weight(.semibold))
                        Text("Choose a file from Files or iCloud Drive")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: Self.cardShape)
            .glassEffectID("file-card", in: glassNamespace)
            .disabled(importer.isRunning)
        }
    }

    private func fileSummaryRow(for file: PickedFile) -> some View {
        HStack(spacing: 14) {
            Image(systemName: file.isZip ? "doc.zipper" : "doc.text")
                .font(.title2.weight(.semibold))
                .foregroundStyle(.pink.gradient)
                .frame(width: 44, height: 44)
                .background(.pink.opacity(0.12), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(file.url.lastPathComponent)
                    .font(.body.weight(.semibold))
                    .lineLimit(2)
                if let size = file.formattedSize {
                    Text(size)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
        }
    }

    private var optionsBox: some View {
        VStack(alignment: .leading, spacing: 12) {
            // HIG: iOS 26 / Liquid Glass prefers sentence-case section labels
            // over the older all-caps grouped-list convention.
            Label("Options", systemImage: "slider.horizontal.3")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)

            DataCategorySection(enabled: Binding(
                get: { importer.takeoutOptions.enabledCategories },
                set: { importer.takeoutOptions.enabledCategories = $0 }
            ), tint: .pink)

            // Only show toggles for options that affect a selected category.
            // Otherwise they're noise.
            let calorieCategories: Set<HealthDataCategory> = [.activeEnergy, .basalEnergy]
            let caloriesSelected = !importer.takeoutOptions.enabledCategories
                .intersection(calorieCategories).isEmpty
            let heartRateSelected = importer.takeoutOptions.enabledCategories
                .contains(.heartRate)

            if caloriesSelected || heartRateSelected {
                Divider().opacity(0.5)

                if caloriesSelected {
                    Toggle(isOn: Binding(
                        get: { importer.takeoutOptions.splitCaloriesByBMR },
                        set: { importer.takeoutOptions.splitCaloriesByBMR = $0 }
                    )) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Split calories into Active + Basal")
                                .font(.subheadline.weight(.semibold))
                            Text("Uses BMR from your Fitbit profile (Mifflin–St Jeor). Disable to mirror legacy XML behaviour.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .tint(.pink)
                }

                if heartRateSelected {
                    Toggle(isOn: Binding(
                        get: { importer.takeoutOptions.downsampleHeartRateSeconds > 0 },
                        set: { importer.takeoutOptions.downsampleHeartRateSeconds = $0 ? 15 : 0 }
                    )) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Downsample heart rate to 15s")
                                .font(.subheadline.weight(.semibold))
                            Text("Reduces ~14M raw HR samples to ~2.4M without meaningful precision loss.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .tint(.pink)
                }
            }

            Divider().opacity(0.5)

            DateRangeSection(range: Binding(
                get: { importer.takeoutOptions.dateRange },
                set: { importer.takeoutOptions.dateRange = $0 }
            ), tint: .pink)
        }
        .disabled(importer.isRunning)
    }

    // MARK: - Progress

    private var progressSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                phaseBadge
                Spacer()
                if importer.isRunning {
                    Button(role: .destructive) {
                        importer.cancel()
                    } label: {
                        Label("Cancel", systemImage: "stop.fill")
                            .labelStyle(.titleAndIcon)
                    }
                    .buttonStyle(.glass)
                    .tint(.red)
                    .controlSize(.small)
                }
            }

            if importer.isRunning {
                ProgressView()
                    .controlSize(.large)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 4)
                    .accessibilityLabel("Importing")
                    .accessibilityValue("\(importer.recordsSaved) records saved so far")
            }

            VStack(spacing: 8) {
                statRow(label: "Parsed", value: importer.recordsParsed, tint: .blue)
                statRow(label: "Saved",  value: importer.recordsSaved,  tint: .pink)
                statRow(label: "Errors", value: importer.errorsCount,   tint: .orange)
                if importer.startedAt != nil {
                    // TimelineView keeps the elapsed label ticking even when
                    // no other @Observable property changes (e.g. during a
                    // long single-type save). Otherwise SwiftUI would only
                    // redraw when counters bump, and the timer would stall
                    // after lock-screen wake-ups.
                    TimelineView(.periodic(from: .now, by: 1.0)) { ctx in
                        HStack {
                            Label("Elapsed", systemImage: "clock")
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(Self.formatElapsed(importer.elapsed(at: ctx.date) ?? 0))
                                .monospacedDigit()
                                .foregroundStyle(.primary)
                        }
                        .font(.subheadline)
                    }
                }
            }

            if let msg = importer.statusMessage {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(.indigo)
                    Text(msg)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(4)
                }
            }

            if let msg = importer.lastErrorMessage, importer.phase != .failed {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(.orange)
                    Text(msg)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
            }
        }
        .padding(20)
        .glassEffect(.regular.tint(progressTint.opacity(0.18)),
                    in: Self.cardShape)
    }

    private var progressTint: Color {
        switch importer.phase {
        case .completed: return .green
        case .failed:    return .red
        case .cancelled: return .orange
        case .preparing: return .indigo
        default:         return .blue
        }
    }

    // MARK: - Completion / failure

    private var completionSection: some View {
        VStack(spacing: 10) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(.largeTitle, weight: .regular))
                .foregroundStyle(.green.gradient)
                .symbolRenderingMode(.hierarchical)
                .accessibilityHidden(true)
            Text("Import finished")
                .font(.headline)
            Text("Open Health → Browse → Steps (or any other metric) and spot-check a historical day. Errors above are usually individual samples HealthKit rejected as duplicates or out-of-range — the bulk should be saved.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(22)
        .frame(maxWidth: .infinity)
        .glassEffect(.regular.tint(.green.opacity(0.22)),
                    in: Self.cardShape)
    }

    private func failureSection(_ msg: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.title2)
                    .foregroundStyle(.red.gradient)
                    .symbolRenderingMode(.hierarchical)
                    .accessibilityHidden(true)
                Text("Import failed")
                    .font(.headline)
                Spacer()
            }
            Text(msg)
                .font(.footnote)
                .foregroundStyle(.secondary)
            // HIG: error messages should suggest recovery actions, not just
            // describe what failed.
            Label("Pick the file again, or download the zip locally before importing if it lives in iCloud Drive.",
                  systemImage: "arrow.clockwise")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .labelStyle(.titleAndIcon)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular.tint(.red.opacity(0.22)),
                    in: Self.cardShape)
    }

    // MARK: - Footer

    private var footer: some View {
        Text("Source file stays on disk — nothing is bundled into the app.")
            .font(.caption2)
            .foregroundStyle(.tertiary)
            .multilineTextAlignment(.center)
            .padding(.top, 4)
    }

    // MARK: - Bits and pieces

    private var phaseBadge: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(phaseColor)
                .frame(width: 8, height: 8)
            Text(phaseTitle)
                .font(.caption.weight(.semibold))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .glassEffect(.regular.tint(phaseColor.opacity(0.25)), in: Capsule())
    }

    private var phaseTitle: String {
        switch importer.phase {
        case .idle:        return "Idle"
        case .authorizing: return "Requesting permission…"
        case .preparing:   return "Preparing file…"
        case .importing:   return "Importing…"
        case .completed:   return "Done"
        case .cancelled:   return "Cancelled"
        case .failed:      return "Failed"
        }
    }

    private var phaseColor: Color {
        switch importer.phase {
        case .idle:        return .gray
        case .authorizing: return .blue
        case .preparing:   return .indigo
        case .importing:   return .pink
        case .completed:   return .green
        case .cancelled:   return .orange
        case .failed:      return .red
        }
    }

    private func statRow(label: String, value: Int, tint: Color) -> some View {
        HStack(spacing: 10) {
            Circle()
                .fill(tint.gradient)
                .frame(width: 8, height: 8)
            Text(label)
                .foregroundStyle(.secondary)
            Spacer()
            Text(decimalFormatter.string(from: NSNumber(value: value)) ?? "0")
                .monospacedDigit()
                .contentTransition(.numericText(value: Double(value)))
        }
        .font(.subheadline)
        // VoiceOver: read the row as a single "Saved: 1,234" utterance
        // instead of two disjoint elements.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label): \(decimalFormatter.string(from: NSNumber(value: value)) ?? "\(value)")")
    }

    private static func formatElapsed(_ t: TimeInterval) -> String {
        let total = Int(t)
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }
}

struct PickedFile: Equatable {
    let url: URL
    let formattedSize: String?
    let isZip: Bool

    init(url: URL) {
        self.url = url
        self.isZip = url.pathExtension.lowercased() == "zip"
        if let size = Self.fileSize(at: url) {
            self.formattedSize = byteFormatter.string(fromByteCount: size)
        } else {
            self.formattedSize = nil
        }
    }

    private static func fileSize(at url: URL) -> Int64? {
        let started = url.startAccessingSecurityScopedResource()
        defer { if started { url.stopAccessingSecurityScopedResource() } }
        let values = try? url.resourceValues(forKeys: [.fileSizeKey])
        return values?.fileSize.map(Int64.init)
    }
}

#Preview {
    ImportView()
}
