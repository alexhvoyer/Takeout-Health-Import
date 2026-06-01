import SwiftUI

/// Press-and-hold confirmation control for destructive actions where a
/// confirmation dialog would feel like friction. The capsule fills with a
/// highlight overlay as the user holds; releasing before completion rewinds
/// cleanly. `onConfirm` fires once when the hold completes successfully.
///
/// HIG: satisfies "Confirm destructive actions" without forcing a second
/// tap. The continuous fill makes activation deliberate — a stray tap can't
/// trigger it.
///
/// ### Implementation note — why a Task instead of `withAnimation`
/// An earlier version drove `progress` with
/// `withAnimation(.linear(duration: holdDuration)) { progress = 1 }` and
/// relied on a second `withAnimation` in the release branch to interrupt
/// it. SwiftUI doesn't reliably cancel an in-flight implicit animation when
/// a new one targets the same state — the fill kept marching to 1 even
/// after the user released. Driving `progress` manually via a Task makes
/// cancellation instant: `holdTask?.cancel()` halts the update loop on the
/// next 16 ms tick, and the explicit easeOut rewinds without contention.
///
/// ### Accessibility
/// - Long-press doesn't translate to assistive touch the same way, so a
///   standard `.accessibilityAction` (activate) fires `onConfirm` directly
///   on VoiceOver double-tap.
/// - Respects `accessibilityReduceMotion`: skips the fill animation but
///   still requires the full hold duration before firing.
struct HoldToConfirmButton: View {
    let title: String
    let systemImage: String
    let tint: Color
    var isDisabled: Bool = false
    let onConfirm: () -> Void

    /// How long the press must be sustained before `onConfirm` fires.
    /// 0.9s is long enough to make activation deliberate, short enough not
    /// to feel sluggish.
    private let holdDuration: TimeInterval = 0.9
    /// Per-frame update cadence for the progress ticker. 60 Hz is overkill
    /// for a UI bar that's ~250 px wide — 30 Hz looks identical and saves
    /// battery during a 0.9-second hold.
    private let tickInterval: Duration = .milliseconds(33)

    @State private var progress: CGFloat = 0
    @State private var isHolding = false
    @State private var completionTick = false
    /// The currently-running progress ticker. Cancelled on early release;
    /// runs to completion on a successful hold.
    @State private var holdTask: Task<Void, Never>?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                // Base tint — the resting button color.
                Capsule()
                    .fill(tint)
                // Fill overlay — width tracks `progress`.
                Capsule()
                    .fill(.white.opacity(0.32))
                    .frame(width: geo.size.width * progress)
                // Label sits centred above the fill.
                HStack(spacing: 8) {
                    Image(systemName: systemImage)
                    Text(title)
                        .font(.body.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
            }
            .clipShape(Capsule())
        }
        .frame(minHeight: 50)
        .opacity(isDisabled ? 0.45 : 1)
        // Order matters: `.glassEffect` is applied *before* `.scaleEffect`
        // so the press shrinks the whole control — glass material included.
        .glassEffect(.regular.interactive(), in: Capsule())
        .scaleEffect(isHolding ? 0.97 : 1)
        .animation(.spring(response: 0.3, dampingFraction: 0.7), value: isHolding)
        // DragGesture(minimumDistance: 0) is the most reliable way to get
        // press-down and press-up callbacks for a custom hold control.
        // `LongPressGesture` doesn't expose a per-tick state, and
        // `onLongPressGesture(perform:onPressingChanged:)` raced with our
        // own animation in the previous implementation.
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard !isDisabled, holdTask == nil else { return }
                    beginHold()
                }
                .onEnded { _ in
                    endHold()
                }
        )
        // Light impact on the press-down edge, success haptic on completion.
        .sensoryFeedback(.impact(weight: .light), trigger: isHolding) { _, new in new }
        .sensoryFeedback(.success, trigger: completionTick)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityHint("Performs a destructive action that can't be undone. Activate to confirm.")
        .accessibilityAddTraits(.isButton)
        // VoiceOver double-tap fires the action directly — assistive-tech
        // users can't reliably hold a destructive control.
        .accessibilityAction {
            guard !isDisabled else { return }
            completionTick.toggle()
            onConfirm()
        }
    }

    /// Starts the progress ticker. Updates `progress` once per
    /// `tickInterval` until either we hit 1.0 (success) or the task is
    /// cancelled (early release).
    ///
    /// On success the rewind is immediate (no "settle" delay) and
    /// `holdTask` is cleared right after `onConfirm()` — that way a fast
    /// double-press during the post-success rewind is accepted: the new
    /// press starts a fresh hold, takes ownership of `progress` /
    /// `isHolding`, and the in-flight rewind from the previous press is
    /// outvoted by the new `beginHold` reset on the next frame.
    private func beginHold() {
        isHolding = true
        progress = 0
        // `ContinuousClock` is monotonic — immune to NTP / manual clock
        // changes that could otherwise glitch progress during a hold.
        let start = ContinuousClock.now
        let dur = Duration.seconds(holdDuration)
        let reduceMotion = reduceMotion
        holdTask = Task { @MainActor in
            while !Task.isCancelled {
                let elapsed = ContinuousClock.now - start
                let p = elapsed >= dur ? 1.0 : Double(elapsed.components.seconds) +
                    Double(elapsed.components.attoseconds) / 1e18
                let frac = min(1, p / holdDuration)
                progress = reduceMotion ? 1 : CGFloat(frac)
                if frac >= 1 { break }
                try? await Task.sleep(for: tickInterval)
            }
            // If we exited cleanly (not cancelled by an early release), the
            // hold succeeded.
            if !Task.isCancelled, !isDisabled {
                completionTick.toggle()
                onConfirm()
            }
            // Release the slot immediately so a fast second press isn't
            // silently dropped.
            holdTask = nil
            withAnimation(.easeOut(duration: 0.25)) {
                progress = 0
                isHolding = false
            }
        }
    }

    /// Released before completion → cancel the ticker and rewind. If the
    /// success path is already running (`progress >= 1`), the success path
    /// owns the rewind; this branch short-circuits to avoid a double
    /// animation.
    private func endHold() {
        guard let task = holdTask else { return }
        if progress >= 1 { return }
        task.cancel()
        holdTask = nil
        withAnimation(.easeOut(duration: 0.25)) {
            progress = 0
            isHolding = false
        }
    }
}

#Preview {
    VStack(spacing: 24) {
        HoldToConfirmButton(
            title: "Wipe everything this app wrote",
            systemImage: "trash.fill",
            tint: .red,
            onConfirm: { print("confirmed") }
        )
        HoldToConfirmButton(
            title: "Disabled",
            systemImage: "trash.fill",
            tint: .red,
            isDisabled: true,
            onConfirm: {}
        )
    }
    .padding()
}
