import SwiftUI

/// A line under a text field: a quiet note, or a problem with what was typed.
public nonisolated enum WSIEFieldMessage: Sendable, Hashable {
    /// "Use a city, a neighbourhood or a street."
    case note(String)
    /// "No place by that name." Drawn in `caution` with an icon, and the
    /// field's outline turns `caution`, so color is never alone.
    case problem(String)

    var text: String {
        switch self {
        case .note(let text), .problem(let text): text
        }
    }

    var isProblem: Bool {
        if case .problem = self { true } else { false }
    }
}

/// The one text field (DesignDoc.md, section 2, Text field). Its label is
/// always shown above it, never only a prompt inside it. VoiceOver reads
/// the label and the message with the field, as one element, so the
/// message is heard wherever focus lands on the field. VoiceOver does not
/// read the label again while focus stays on the field, so the field
/// announces a new problem itself; the feature posts nothing.
public struct WSIETextField: View {
    private let label: String
    @Binding private var text: String
    private let prompt: String?
    private let id: String
    private let message: WSIEFieldMessage?
    private let submitLabel: SubmitLabel
    private let onSubmit: () -> Void
    @FocusState private var isFocused: Bool

    /// - Parameters:
    ///   - label: shown above the field and read as its name: "Place".
    ///   - prompt: example text inside the empty field: "City or street".
    ///   - id: the field's accessibility identifier, for the tour and tests.
    ///   - message: a note or a problem under the field.
    ///   - submitLabel, onSubmit: the Return key's name and what it does.
    public init(
        _ label: String,
        text: Binding<String>,
        prompt: String? = nil,
        id: String,
        message: WSIEFieldMessage? = nil,
        submitLabel: SubmitLabel = .done,
        onSubmit: @escaping () -> Void = {}
    ) {
        self.label = label
        self._text = text
        self.prompt = prompt
        self.id = id
        self.message = message
        self.submitLabel = submitLabel
        self.onSubmit = onSubmit
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: WSIERadius.tile, style: .continuous)
        let hasProblem = message?.isProblem == true
        VStack(alignment: .leading, spacing: WSIESpace.s2) {
            Text(label)
                .wsieText(WSIEType.callout)
                .accessibilityHidden(true)
            TextField(text: $text, prompt: prompt.map { Text($0).foregroundStyle(WSIEColor.textSecondary) }) {
                Text(label)
            }
            .wsieText(WSIEType.body)
            .submitLabel(submitLabel)
            .onSubmit(onSubmit)
            .focused($isFocused)
            .padding(.horizontal, WSIESpace.s4)
            .padding(.vertical, WSIESpace.s3)
            .frame(minHeight: WSIESize.minTapTarget)
            .background(WSIEColor.surface, in: shape)
            .overlay {
                shape.strokeBorder(hasProblem ? WSIEColor.caution : WSIEColor.control, lineWidth: WSIESize.controlOutlineWidth)
            }
            // The whole outlined box is the tap target, padding included,
            // not only the line of text inside it.
            .contentShape(shape)
            .onTapGesture { isFocused = true }
            .accessibilityLabel(WSIEFieldCopy.spokenLabel(label, message: message))
            .accessibilityIdentifier(id)
            .onChange(of: message) { old, new in
                if let text = WSIEFieldCopy.announcement(from: old, to: new) {
                    WSIEAnnounce.post(text)
                }
            }
            if let message {
                HStack(alignment: .firstTextBaseline, spacing: WSIESpace.s1) {
                    if hasProblem {
                        WSIESymbol(WSIEIcon.caution, style: WSIEType.footnote, color: WSIEColor.caution)
                    }
                    Text(message.text)
                        .wsieText(WSIEType.footnote, color: hasProblem ? WSIEColor.caution : WSIEColor.textSecondary)
                }
                .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

nonisolated enum WSIEFieldCopy {
    /// What VoiceOver reads as a field's name: the label, then the message,
    /// as two sentences. A label that already ends a sentence ("Where
    /// tonight?", "Search…") takes no second mark.
    static func spokenLabel(_ label: String, message: WSIEFieldMessage?) -> String {
        guard let message else { return label }
        let ended = label.last.map { ".?!…".contains($0) } ?? false
        return "\(label)\(ended ? "" : ".") \(message.text)"
    }

    /// What to announce when the message changes: a problem that is new or
    /// reworded. A note, a cleared message or the same problem again says
    /// nothing.
    static func announcement(from old: WSIEFieldMessage?, to new: WSIEFieldMessage?) -> String? {
        guard let new, new.isProblem, new != old else { return nil }
        return new.text
    }
}
