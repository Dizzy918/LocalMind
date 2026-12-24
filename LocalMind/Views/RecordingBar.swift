import SwiftUI

extension Notification.Name {
    static let recordMeeting = Notification.Name("LocalMind.recordMeeting")
}

/// The recording going on, over the top of the window: how long, how loud,
/// and the buttons to end it.
struct RecordingBarHost: ViewModifier {
    private let recorder = MeetingRecorder.shared
    @AppStorage("activeProfileID") private var profileID = ""

    init() {}

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                RecordingBar(recorder: recorder)
                    .padding(.top, 56)
                    .animation(AppTheme.Animations.quick, value: recorder.phase == .idle)
            }
            .onReceive(NotificationCenter.default.publisher(for: .recordMeeting)) { _ in
                Task { await recorder.start(for: UUID(uuidString: profileID)) }
            }
            .onAppear {
                if MeetingRecorder.isOffered { recorder.lookForWaiting(for: UUID(uuidString: profileID)) }
            }
            .alert("Can’t Record", isPresented: Binding(
                get: { recorder.problem != nil }, set: { if !$0 { recorder.problem = nil } }
            )) {
                Button("OK") {}
            } message: {
                Text(recorder.problem ?? "")
            }
    }
}

struct RecordingBar: View {
    let recorder: MeetingRecorder
    @State private var asksToDiscard = false

    var body: some View {
        if recorder.phase != .idle {
            HStack(spacing: AppTheme.Spacing.md) {
                switch recorder.phase {
                case .idle: EmptyView()
                case .recording(let isPaused): recording(isPaused: isPaused)
                case .writing(let fraction): writing(fraction)
                case .waiting(_, let reason): waiting(reason)
                }
            }
            .controlSize(.small)
            .font(AppTheme.Typography.caption)
            .padding(.horizontal, AppTheme.Spacing.lg)
            .padding(.vertical, AppTheme.Spacing.sm)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(.separator).allowsHitTesting(false))
            .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
            .frame(maxWidth: 560)
            .transition(.opacity)
            .confirmationDialog("Discard this recording?", isPresented: $asksToDiscard) {
                Button("Discard Recording", role: .destructive) { recorder.discard() }
            } message: {
                Text("It hasn’t been written up, and can’t be brought back.")
            }
        }
    }

    @ViewBuilder
    private func recording(isPaused: Bool) -> some View {
        TimelineView(.periodic(from: .now, by: isPaused ? 1 : 0.1)) { _ in
            HStack(spacing: AppTheme.Spacing.sm) {
                Image(systemName: isPaused ? "pause.circle.fill" : "record.circle.fill")
                    .foregroundStyle(isPaused ? AnyShapeStyle(.secondary) : AnyShapeStyle(.red))
                    .accessibilityHidden(true)
                Text((isPaused ? "Paused at " : "Recording ") + RecordingText.clock(recorder.seconds))
                    .monospacedDigit()
                if !isPaused { SoundLevel(level: recorder.level) }
            }
            .allowsHitTesting(false)
        }
        Divider().frame(height: 16)
        Button(isPaused ? "Resume" : "Pause") { recorder.pauseOrGoOn() }
        Button("Discard") { asksToDiscard = true }
        Button("Stop and Write Up") { recorder.stop() }
            .buttonStyle(.borderedProminent)
    }

    @ViewBuilder
    private func writing(_ fraction: Double?) -> some View {
        ProgressView().controlSize(.small)
        Text("Writing down what was said…" + (fraction.map { " " + $0.formatted(.percent.precision(.fractionLength(0))) } ?? ""))
            .monospacedDigit()
        Button("Not Now") { recorder.stopWriting() }
    }

    @ViewBuilder
    private func waiting(_ reason: String?) -> some View {
        Image(systemName: "waveform").foregroundStyle(.secondary).accessibilityHidden(true)
        Text(reason ?? "A recording hasn’t been written up yet.")
            .fixedSize(horizontal: false, vertical: true)
        if case .waiting(let file, _) = recorder.phase {
            Button(reason == nil ? "Write Up" : "Try Again") { recorder.writeUp(file) }
        }
        Menu {
            Button("Show in Finder") { recorder.showInFinder() }
            Button("Later") { recorder.later() }
            Button("Discard…", role: .destructive) { asksToDiscard = true }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("More for this recording")
    }
}

/// Five bars that move with the sound, so it's plain the microphone hears.
private struct SoundLevel: View {
    let level: Double

    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<5, id: \.self) { index in
                Capsule()
                    .fill(level * 5 > Double(index) ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary))
                    .frame(width: 3, height: 5 + CGFloat(index) * 2.5)
            }
        }
        .accessibilityHidden(true)
    }
}
