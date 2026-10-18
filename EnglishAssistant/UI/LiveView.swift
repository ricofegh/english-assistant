import SwiftUI

/// The screen propped next to the camera. Readable at a glance from a couple of meters.
struct LiveView: View {
    @Environment(SessionController.self) private var session
    @Environment(SettingsStore.self) private var settings
    @State private var showSettings = false

    var body: some View {
        @Bindable var session = session
        ZStack {
            Theme.slate.ignoresSafeArea()
            VStack(alignment: .leading, spacing: 0) {
                topBar
                    .padding(.horizontal, 24)
                    .padding(.top, 8)
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(.horizontal, 24)
                bottomBar
                    .padding(.horizontal, 24)
                    .padding(.bottom, 12)
            }
            if let card = session.helpCard {
                HelpCardView(card: card)
                    .transition(.opacity)
            }
        }
        .preferredColorScheme(.dark)
        .animation(.easeOut(duration: 0.2), value: session.helpCard != nil)
        .sheet(isPresented: $showSettings) { SettingsView() }
        .sheet(isPresented: $session.needsAPIKey) {
            APIKeySheet { Task { await session.start() } }
        }
    }

    // MARK: Top

    private var topBar: some View {
        HStack(spacing: 16) {
            ModeBadge(mode: session.mode, listening: session.phase == .listening, level: session.inputLevel)
            Spacer()
            if let clarity = session.clarity {
                ClarityMeter(value: clarity)
            }
            Button { showSettings = true } label: {
                Image(systemName: "gearshape")
                    .font(.title3)
                    .foregroundStyle(Theme.muted)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Settings")
            .disabled(session.phase != .idle)
        }
    }

    // MARK: Middle

    @ViewBuilder
    private var content: some View {
        switch session.phase {
        case .idle:
            IdlePrompt(error: session.errorMessage, hasKey: settings.hasGatewayKey)
        case .starting(let message):
            Text(message)
                .font(.title3)
                .foregroundStyle(Theme.muted)
                .padding(.top, 48)
        case .listening:
            FeedView(feed: session.feed)
        }
    }

    // MARK: Bottom

    private var bottomBar: some View {
        VStack(alignment: .leading, spacing: 12) {
            if session.phase == .listening {
                Text(session.liveText.isEmpty ? "Listening…" : session.liveText)
                    .font(.callout)
                    .foregroundStyle(Theme.muted)
                    .lineLimit(2)
                    .truncationMode(.head)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityLabel("Heard: \(session.liveText)")
                if let error = session.errorMessage {
                    Text(error).font(.footnote).foregroundStyle(Theme.alert)
                }
            }
            HStack {
                if session.phase == .listening {
                    SessionTally(feed: session.feed, cost: session.sessionCost)
                }
                Spacer()
                startStopButton
            }
        }
    }

    private var startStopButton: some View {
        Button {
            Task {
                if session.phase == .idle { await session.start() } else { await session.stop() }
            }
        } label: {
            Text(session.phase == .idle ? "Start listening" : "Stop")
                .font(.headline)
                .padding(.horizontal, 28)
                .padding(.vertical, 14)
                .foregroundStyle(session.phase == .idle ? Theme.slate : Theme.paper)
                .background(session.phase == .idle ? Theme.pencil : Theme.slateRaised, in: Capsule())
        }
        .disabled({ if case .starting = session.phase { return true }; return false }())
    }
}

// MARK: - Pieces

private struct ModeBadge: View {
    var mode: SessionStateMachine.Mode
    var listening: Bool
    var level: Float

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(listening ? color : Theme.muted.opacity(0.4))
                .frame(width: 10, height: 10)
                .scaleEffect(listening ? 1 + CGFloat(level) * 0.6 : 1)
                .animation(.linear(duration: 0.15), value: level)
            Text(label)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(listening ? color : Theme.muted)
        }
        .accessibilityElement(children: .combine)
    }

    private var label: String {
        guard listening else { return "Not listening" }
        switch mode {
        case .english: return "English"
        case .help(.russian): return "Help, in Russian"
        case .help(.english): return "Help, in English"
        }
    }

    private var color: Color { mode == .english ? Theme.pencil : Theme.cue }
}

private struct ClarityMeter: View {
    var value: Double

    var body: some View {
        HStack(spacing: 6) {
            Text("Clarity")
                .font(.footnote)
                .foregroundStyle(Theme.muted)
            Capsule()
                .fill(Theme.slateRaised)
                .frame(width: 64, height: 6)
                .overlay(alignment: .leading) {
                    Capsule()
                        .fill(value < 0.6 ? Theme.cue : Theme.pencil)
                        .frame(width: 64 * value, height: 6)
                }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Clarity \(Int(value * 100)) percent")
    }
}

private struct SessionTally: View {
    var feed: [FeedEntry]
    var cost: Double

    var body: some View {
        let checked = feed.compactMap { entry -> Bool? in
            if case .done(let analysis) = entry.status { return analysis.items.isEmpty }
            return nil
        }
        let clean = checked.filter { $0 }.count
        VStack(alignment: .leading, spacing: 2) {
            if !checked.isEmpty {
                Text("\(clean) of \(checked.count) sentences clean")
            }
            if cost > 0 {
                Text(cost, format: .currency(code: "USD").precision(.fractionLength(cost < 0.01 ? 4 : 2)))
            }
        }
        .font(.footnote)
        .foregroundStyle(Theme.muted)
    }
}

private struct IdlePrompt: View {
    var error: String?
    var hasKey: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Talk to your camera.\nFixes show up here.")
                .font(Theme.script(38, weight: .semibold))
                .foregroundStyle(Theme.paper)
            Text("Say \u{201C}help in Russian\u{201D} or \u{201C}help in English\u{201D} when you get stuck, then describe what you want to say.")
                .font(.body)
                .foregroundStyle(Theme.muted)
                .frame(maxWidth: 520, alignment: .leading)
            if !hasKey {
                Text("You'll be asked for your Vercel AI Gateway key when you start.")
                    .font(.footnote)
                    .foregroundStyle(Theme.muted)
            }
            if let error {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(Theme.alert)
            }
        }
        .padding(.top, 48)
    }
}
