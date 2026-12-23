import DishCatalogue
import DishEngine
import SwiftUI
import WSIEDesign

/// One question (DesignDoc.md, Answer card): the prompt, its answer cards,
/// the answers so far as stickers with Undo, and "Just tell me", which
/// recommends from them.
struct DecideQuestionView: View {
    let model: DecideModel
    let asked: AskedQuestion
    /// The multi-choice card picked and not yet sent with Done.
    @State private var picked: Set<String> = []
    @Environment(WSIEHaptics.self) private var haptics: WSIEHaptics?

    var body: some View {
        DecidePage(model: model, readyID: DecideID.question, startsOver: true) {
            // No step indicator: the row of answers that grows is the
            // progress. VoiceOver hears the question's number, with no
            // total, since the questions stop once the dish is clear.
            Text(asked.question.prompt)
                .wsieText(WSIEType.title)
                .accessibilityLabel("Question \(asked.number). \(asked.question.prompt)")
                .accessibilityAddTraits(.isHeader)
                .fixedSize(horizontal: false, vertical: true)
            answers
            // Pending: `WSIESoFarRow(label:stickers:undoTitle:onUndo:)`,
            // whose label only names the group to VoiceOver (asked of the
            // design owner); "So far" then leaves the screen. Swapped at
            // the merge of main that brings it.
            WSIESoFarRow(
                title: "So far",
                stickers: DecideQuestionCopy.stickers(model.session?.actions ?? [], model.deps.catalogue.vocabulary),
                undoTitle: "Undo",
                onUndo: model.questionCanUndo ? { undo() } : nil
            )
            WSIESecondaryButton("Just tell me") {
                haptics?.play(DecideRevealCopy.feedback(model.justTellMe(), .justTellMe))
            }
        }
    }

    @ViewBuilder private var answers: some View {
        switch asked.question.kind {
        case .pair:
            if let pair = DecideQuestionCopy.pair(asked.options) {
                WSIEEitherOrQuestion(
                    first: Self.card(pair.first),
                    second: Self.card(pair.second),
                    eitherTitle: "Either",
                    // No "Not sure": a pair's only no-preference option in
                    // questions.json is `either`, and no button sends an
                    // answer it does not name.
                    onPick: { pick($0.id) },
                    onEither: { pickEither(pair.either.id) }
                )
            } else {
                stacked
            }
        case .ternary:
            stacked
        case .multi:
            WSIEMultiChoiceQuestion(
                options: asked.options.map(Self.card),
                selection: Binding(
                    get: { picked },
                    // One answer per question: the newest card replaces
                    // the one before (`AskedQuestion.answer` takes one id).
                    set: { picked = $0.subtracting(picked).isEmpty ? $0 : $0.subtracting(picked) }
                ),
                doneTitle: "Done",
                onDone: {
                    if let id = picked.first { pick(id) }
                }
            )
        }
    }

    private var stacked: some View {
        WSIEStackedQuestion(options: asked.options.map(Self.card)) { pick($0.id) }
    }

    /// Each haptic follows its act and plays only when the act happened:
    /// feedback confirms a result (3.2, "Haptics").
    private func pick(_ optionId: String) {
        if model.answer(optionId) { haptics?.play(.answerPicked) }
    }

    private func pickEither(_ optionId: String) {
        if model.answer(optionId) { haptics?.play(.eitherOrNotSure) }
    }

    private func undo() {
        if model.undo() { haptics?.play(.undo) }
    }

    /// No question art yet: `WSIEDishArtMap` draws dishes only (branch report).
    private static func card(_ option: QuestionOption) -> WSIEAnswerOption {
        WSIEAnswerOption(id: option.id, title: option.label)
    }
}

/// The question screen's words, from `questions.json`. Pure, for tests.
enum DecideQuestionCopy {
    /// A pair's two cards and its no-preference option, by role. Nil when
    /// the question lacks one of them; the screen then stacks its options.
    static func pair(_ options: [QuestionOption]) -> (first: QuestionOption, second: QuestionOption, either: QuestionOption)? {
        guard let first = options.first(where: { $0.role == .a }),
              let second = options.first(where: { $0.role == .b }),
              let either = options.first(where: { $0.role == .either }) else { return nil }
        return (first, second, either)
    }

    /// One sticker per answer in `actions`, in order. Its words are the
    /// option's reason phrase with a capital first letter ("Spicy"), else
    /// its label ("Surprise me"). A refine or a swap has no sticker.
    static func stickers(_ actions: [SessionAction], _ vocabulary: Vocabulary) -> [WSIESticker] {
        actions.compactMap { action in
            guard case let .answer(answer) = action,
                  let question = vocabulary.questions.first(where: { $0.id == answer.questionId }),
                  let option = question.options.first(where: { $0.id == answer.optionId }) else { return nil }
            return WSIESticker(id: answer.questionId, label: label(option))
        }
    }

    static func label(_ option: QuestionOption) -> String {
        guard let phrase = option.reasonPhrase, let first = phrase.first else { return option.label }
        return first.uppercased() + phrase.dropFirst()
    }
}
