import SwiftUI

/// Voice Mode's orb: colours that drift, swell with your voice, and turn
/// faster while the model thinks.
struct VoiceOrb: View {
    enum Mood { case off, listening, thinking, speaking }

    let mood: Mood
    let symbol: String
    /// How loud you are, from 0 to 1.
    let level: Double

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var colors: [Color] {
        let accent = AppTheme.Colors.accentPrimary
        switch mood {
        case .off: return [.gray.opacity(0.7), .gray.opacity(0.5), .gray.opacity(0.6)]
        case .listening: return [accent, .cyan, accent.opacity(0.7)]
        case .thinking: return [accent, .purple, .pink]
        case .speaking: return [accent, .mint, .teal]
        }
    }

    private var speed: Double {
        switch mood {
        case .off: 0
        case .listening: 0.5
        case .thinking: 1.6
        case .speaking: 0.9
        }
    }

    var body: some View {
        let swell = mood == .listening && !reduceMotion ? 1 + level * 0.35 : 1
        ZStack {
            Circle()
                .fill(colors[0].opacity(0.14))
                .frame(width: 190, height: 190)
                .scaleEffect(swell)
            TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion || mood == .off)) { time in
                blobs(at: time.date.timeIntervalSinceReferenceDate)
            }
            .frame(width: 140, height: 140)
            .clipShape(Circle())
            .overlay { Circle().stroke(.white.opacity(0.25), lineWidth: 1).allowsHitTesting(false) }
            .shadow(color: colors[0].opacity(0.45), radius: 22)
            .scaleEffect(1 + (swell - 1) * 0.5)
            Image(systemName: symbol)
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.3), radius: 3)
                .contentTransition(.symbolEffect(.replace))
        }
        .frame(width: 260, height: 260)
        .animation(.easeOut(duration: 0.15), value: level)
        .animation(.easeInOut(duration: 0.5), value: mood)
        .contentShape(Circle())
    }

    private func blobs(at time: TimeInterval) -> some View {
        let turn = time.truncatingRemainder(dividingBy: 3600) * speed
        return ZStack {
            colors[0]
            ForEach(0..<3, id: \.self) { index in
                let angle = turn * (1 + Double(index) * 0.35) + Double(index) * 2.1
                Circle()
                    .fill(colors[(index + 1) % colors.count])
                    .frame(width: 100, height: 100)
                    .offset(x: cos(angle) * 38, y: sin(angle * 0.8) * 38)
                    .blur(radius: 22)
            }
        }
    }
}
