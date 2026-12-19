import LapidaryCore
import SwiftUI

/// A label column on the left and only the text on the right, so a preset's name never reads as
/// part of the result and every text starts at the same place for comparing.
///
/// Equatable so a row is laid out again only when something it shows changed. Without that,
/// every snapshot of one streaming card rebuilt the text of all the others.
struct ResultRow: View, Equatable {
    static let labelWidth: CGFloat = 124

    let row: PanelModel.Row
    let number: Int
    let isSelected: Bool
    /// Set only when this row used a different model than the rest of the run.
    let modelName: String?

    private var card: PanelModel.Card { row.lead }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            label
                .frame(width: Self.labelWidth, alignment: .leading)
            content
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .background {
            RoundedRectangle(cornerRadius: 12)
                .fill(isSelected ? Color.accentColor.opacity(0.22) : .clear)
        }
        .contentShape(.rect(cornerRadius: 12))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var label: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(row.cards) { member in
                Text(member.job.preset.name)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            Text(status)
                .font(.subheadline)
                .foregroundStyle(statusColor)
            if let modelName {
                Text(modelName)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch card.phase {
        case .waiting where card.text.isEmpty:
            placeholder
        case .waiting, .streaming:
            resultText(card.text)
        case .failed(.cancelled):
            Text("Stopped before it finished.")
                .font(.callout)
                .foregroundStyle(.secondary)
        case .failed(let error):
            Text(error.userMessage)
                .font(.callout)
                .foregroundStyle(.red)
                .textSelection(.enabled)
        case .done(let result):
            if case .refused(let detail) = result.finish {
                Text(detail.map { String(localized: "The provider declined this text: \($0)") }
                    ?? String(localized: "The provider declined this text. Try another model."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    if card.showsDiff, let diff = card.diff, diff.changeRatio > 0 {
                        resultText(DiffText.attributed(diff))
                    } else {
                        resultText(card.text)
                    }
                    notes(result)
                }
            }
        }
    }

    private func resultText(_ text: String) -> some View {
        resultText(AttributedString(text))
    }

    private func resultText(_ text: AttributedString) -> some View {
        Text(text)
            .font(.title3)
            .lineSpacing(3)
            .foregroundStyle(.primary)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var placeholder: some View {
        VStack(alignment: .leading, spacing: 9) {
            Capsule().fill(.quaternary).frame(height: 9)
            Capsule().fill(.quaternary).frame(width: 220, height: 9)
        }
        // Capsules have no text baseline, so give them one where a first line of text would sit.
        .alignmentGuide(.firstTextBaseline) { dimensions in dimensions[.top] + 8 }
        .accessibilityHidden(true)
    }

    @ViewBuilder private func notes(_ result: CardResult) -> some View {
        if result.finish == .truncated {
            Text("The output reached the token limit. Retry to allow a longer answer.")
                .font(.callout)
                .foregroundStyle(.orange)
        }
        ForEach(result.notes, id: \.self) { note in
            if case .servedByFallback(let model) = note {
                Text("Served by the fallback model \(model).")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var status: String {
        let shortcut = number <= 9 ? "⌘\(number)" : nil
        return [shortcut, phaseLabel].compactMap { $0 }.joined(separator: " · ")
    }

    private var phaseLabel: String? {
        switch card.phase {
        case .waiting: return String(localized: "Waiting")
        case .streaming: return String(localized: "Writing…")
        case .failed(.cancelled): return String(localized: "Stopped")
        case .failed: return String(localized: "Failed")
        case .done(let result):
            switch result.finish {
            case .refused: return String(localized: "Declined")
            case .truncated: return String(localized: "Cut off")
            case .complete:
                if row.cards.count > 1 { return String(localized: "same text") }
                guard let diff = card.diff else { return nil }
                return diff.changeCount == 0
                    ? String(localized: "No changes")
                    : String(localized: "\(diff.changeCount) changes")
            }
        }
    }

    private var statusColor: Color {
        switch card.phase {
        case .failed(.cancelled): .secondary
        case .failed: .red
        case .done(let result) where result.finish == .truncated: .orange
        case .done(let result) where result.finish != .complete: .orange
        default: .secondary
        }
    }
}

enum DiffText {
    /// Tinted runs, with removals struck through. A space separates a removal from the word that
    /// replaced it, which the diff itself does not hold.
    static func attributed(_ diff: WordDiff) -> AttributedString {
        var text = AttributedString()
        var previous: WordDiff.Segment?
        for segment in diff.segments {
            switch segment {
            case .same(let piece):
                text += AttributedString(piece)
            case .removed(let piece):
                var run = AttributedString(piece)
                run.strikethroughStyle = .single
                run.backgroundColor = Color.red.opacity(0.3)
                text += run
            case .added(let piece):
                // Only between words: "pediu," becoming "pediu." needs no gap.
                if case .removed(let removed)? = previous,
                   removed.last?.isLetter == true || removed.last?.isNumber == true,
                   piece.first?.isLetter == true || piece.first?.isNumber == true {
                    text += AttributedString(" ")
                }
                var run = AttributedString(piece)
                run.backgroundColor = Color.green.opacity(0.3)
                text += run
            }
            previous = segment
        }
        return text
    }
}
