import SwiftUI

/// Help mode takes over the screen so the phrasings can be read out loud like a teleprompter.
struct HelpCardView: View {
    @Environment(SessionController.self) private var session
    var card: HelpCard

    var body: some View {
        ZStack {
            Theme.slate.ignoresSafeArea()
            Rectangle()
                .strokeBorder(Theme.cue, lineWidth: 6)
                .ignoresSafeArea()
            VStack(alignment: .leading, spacing: 24) {
                content
                Spacer(minLength: 0)
                actions
            }
            .padding(32)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch card {
        case .listening(let language):
            Text(language == .russian ? "Tell me in Russian what you want to say." : "Tell me what you want to say.")
                .font(Theme.script(34, weight: .semibold))
                .foregroundStyle(Theme.paper)
            Text(session.liveText.isEmpty ? "Pause when you're done, or say \u{201C}done\u{201D}." : session.liveText)
                .font(.title3)
                .foregroundStyle(Theme.muted)
        case .thinking(_, let request):
            Text(request)
                .font(.title3)
                .foregroundStyle(Theme.muted)
            ProgressView()
                .tint(Theme.cue)
                .controlSize(.large)
        case .result(let request, let response):
            Text(request)
                .font(.callout)
                .foregroundStyle(Theme.muted)
                .lineLimit(2)
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    ForEach(Array(response.phrasings.enumerated()), id: \.offset) { index, phrasing in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(phrasing.text)
                                .font(Theme.script(index == 0 ? 40 : 28, weight: index == 0 ? .semibold : .regular))
                                .foregroundStyle(index == 0 ? Theme.paper : Theme.paper.opacity(0.8))
                                .fixedSize(horizontal: false, vertical: true)
                            Text(phrasing.tone.rawValue.capitalized)
                                .font(.footnote)
                                .foregroundStyle(Theme.cue)
                        }
                    }
                    if !response.note.isEmpty {
                        Text(response.note)
                            .font(.callout)
                            .foregroundStyle(Theme.muted)
                    }
                }
            }
            .scrollIndicators(.hidden)
        case .failed(let message):
            Text("Couldn't get suggestions.")
                .font(Theme.script(30, weight: .semibold))
                .foregroundStyle(Theme.paper)
            Text(message).font(.callout).foregroundStyle(Theme.alert)
        }
    }

    @ViewBuilder
    private var actions: some View {
        switch card {
        case .listening:
            Button("Done") { session.finishHelpRequest() }
                .buttonStyle(CueButtonStyle())
        case .thinking:
            EmptyView()
        case .result, .failed:
            Button("Back to listening") { session.dismissHelpCard() }
                .buttonStyle(CueButtonStyle())
        }
    }
}

private struct CueButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(Theme.slate)
            .padding(.horizontal, 32)
            .padding(.vertical, 16)
            .background(Theme.cue.opacity(configuration.isPressed ? 0.7 : 1), in: Capsule())
    }
}
