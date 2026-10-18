import SwiftUI

/// Newest feedback on top. The latest sentence with issues gets the large proof-mark treatment;
/// everything older steps back so the eye goes to one thing.
struct FeedView: View {
    var feed: [FeedEntry]

    var body: some View {
        let entries = Array(feed.reversed())
        let headlineID = entries.first(where: \.hasIssues)?.id
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                if entries.isEmpty {
                    Text("Start talking. Each sentence is checked when you pause.")
                        .font(.title3)
                        .foregroundStyle(Theme.muted)
                        .padding(.top, 48)
                }
                ForEach(entries) { entry in
                    EntryView(entry: entry, prominent: entry.id == headlineID)
                        .opacity(entry.id == headlineID || entry.id == entries.first?.id ? 1 : 0.55)
                }
            }
            .padding(.vertical, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.hidden)
    }
}

private extension FeedEntry {
    var hasIssues: Bool {
        if case .done(let analysis) = status { return !analysis.items.isEmpty || !unclearWords.isEmpty }
        return false
    }
}

private struct EntryView: View {
    var entry: FeedEntry
    var prominent: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: prominent ? 18 : 10) {
            switch entry.status {
            case .checking:
                Text(entry.sentence)
                    .font(.body)
                    .foregroundStyle(Theme.muted)
                    .lineLimit(2)
            case .failed(let message):
                Text(entry.sentence).font(.body).foregroundStyle(Theme.muted).lineLimit(2)
                Text(message).font(.footnote).foregroundStyle(Theme.alert)
            case .done(let analysis):
                if analysis.items.isEmpty, entry.unclearWords.isEmpty {
                    Label(entry.sentence, systemImage: "checkmark")
                        .font(.body)
                        .foregroundStyle(Theme.muted)
                        .lineLimit(2)
                } else {
                    ForEach(Array(analysis.items.enumerated()), id: \.offset) { _, item in
                        ProofMark(item: item, prominent: prominent)
                    }
                    if !analysis.betterVersion.isEmpty {
                        Text(analysis.betterVersion)
                            .font(Theme.script(prominent ? 24 : 17))
                            .foregroundStyle(Theme.paper)
                            .padding(.leading, 14)
                            .overlay(alignment: .leading) {
                                Rectangle().fill(Theme.pencil).frame(width: 3)
                            }
                            .accessibilityLabel("Better: \(analysis.betterVersion)")
                    }
                    if !entry.unclearWords.isEmpty {
                        Text("Say these more clearly: \(entry.unclearWords.joined(separator: ", "))")
                            .font(prominent ? .callout : .footnote)
                            .foregroundStyle(Theme.cue)
                    }
                }
            }
        }
    }
}

/// What you said, struck through, with the fix written large beneath it.
private struct ProofMark: View {
    var item: FeedbackItem
    var prominent: Bool
    @State private var struck = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: prominent ? 6 : 2) {
            Text(item.original)
                .font(prominent ? .title3 : .callout)
                .foregroundStyle(Theme.muted)
                .overlay(alignment: .leading) {
                    // The strike draws across once, like a pen stroke.
                    Rectangle()
                        .fill(item.kind == .likelyMisheard ? Theme.cue : Theme.pencil)
                        .frame(height: prominent ? 2 : 1.5)
                        .scaleEffect(x: struck ? 1 : 0, anchor: .leading)
                }
            Text(item.suggestion)
                .font(Theme.script(prominent ? 44 : 22, weight: .semibold))
                .foregroundStyle(item.kind == .likelyMisheard ? Theme.cue : Theme.pencil)
                .fixedSize(horizontal: false, vertical: true)
            if prominent {
                Text(item.why)
                    .font(.callout)
                    .foregroundStyle(Theme.paper.opacity(0.8))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Instead of \(item.original), say \(item.suggestion). \(item.why)")
        .onAppear {
            if reduceMotion { struck = true } else {
                withAnimation(.easeInOut(duration: 0.35).delay(0.05)) { struck = true }
            }
        }
    }
}
