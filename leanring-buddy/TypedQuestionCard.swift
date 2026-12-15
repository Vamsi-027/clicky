//
//  TypedQuestionCard.swift
//  leanring-buddy
//
//  Typing instead of talking (in a meeting, on a call, in a library), at
//  the top of the menu bar panel: past answers, spoken or typed, to scroll
//  back through, and a box to type the next question. Double tap the left
//  Control key from any app to open the panel with the cursor in the box
//  (LeftControlDoubleTapDetector in GlobalPushToTalkShortcutMonitor.swift),
//  or click the menu bar icon.
//
//  A typed question goes through the same path as a spoken one: the screen
//  decision, the strip of sent images, hiding secrets, pointing and drawing.
//  The panel doesn't activate Clicky, so the app the user is working in
//  stays in front and the screen decision still picks its window; Clicky's
//  own windows are never captured. The answer streams in as text; it is
//  spoken too only when the speaker button is on (off by default, since
//  typing usually means Clicky shouldn't talk). Drawings still play, timed
//  as if spoken.
//

import AppKit
import Combine
import SwiftUI

/// The menu bar panel's main page: past answers (or a short welcome when
/// there are none), the typing box, and a footer with the talk shortcut,
/// Clear and Teach a task. Settings live on their own page.
struct PanelChatSection: View {
    @ObservedObject var chatHistoryStore: CompanionChatHistoryStore
    let isSpeakingTypedAnswers: Bool
    /// Bumped by CompanionManager to put the cursor in the box.
    let typedQuestionFieldFocusRequestCount: Int
    let onSendPressed: (String) -> Void
    let onSpeakTypedAnswersToggled: (Bool) -> Void
    let onClearHistoryPressed: () -> Void
    /// "Teach a task" in the footer starts (or stops) Show me once.
    let isRecordingTask: Bool
    let onTeachATaskPressed: () -> Void
    let onEscapePressed: () -> Void

    @State private var draftQuestionText: String = ""
    @FocusState private var isQuestionFieldFocused: Bool

    /// The history has a fixed height so the panel doesn't jump as an
    /// answer streams in; it scrolls past that. The welcome uses the same
    /// height, so the panel is the same size before and after the first
    /// question.
    static let historyHeight: CGFloat = 340
    private static let bottomOfHistoryIdentifier = "bottom of history"

    private var trimmedDraftQuestionText: String {
        draftQuestionText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(spacing: 0) {
            if chatHistoryStore.entries.isEmpty {
                emptyChatWelcome
            } else {
                historyList
            }
            questionComposer
            chatFooter
        }
        .onChange(of: typedQuestionFieldFocusRequestCount) { _, _ in
            isQuestionFieldFocused = true
        }
    }

    // MARK: - Before the first question

    /// One quiet line on what to do, under the mascot. No example chips.
    private var emptyChatWelcome: some View {
        VStack(spacing: 12) {
            ClickyMascotFace(markSize: 40)
                .accessibilityHidden(true)
            VStack(spacing: 4) {
                Text("Ask anything about your screen.")
                    .font(.system(size: 13))
                    .foregroundColor(ClickyPanelStyle.secondaryText)
                HStack(spacing: 4) {
                    Text("Type below, or double tap")
                    ShortcutKeycap(keyText: "\u{2303}")
                    Text("in any app.")
                }
                .font(.system(size: 12))
                .foregroundColor(ClickyPanelStyle.tertiaryText)
            }
            .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .frame(height: Self.historyHeight)
    }

    // MARK: - Footer

    private var chatFooter: some View {
        HStack(spacing: 4) {
            Text("Hold")
            ShortcutKeycap(keyText: "\u{2303}")
            ShortcutKeycap(keyText: "\u{2325}")
            Text("to talk")

            Spacer()

            if !chatHistoryStore.entries.isEmpty {
                TypedQuestionCardTextButton(
                    title: "Clear",
                    helpText: "Forget past questions and answers"
                ) {
                    onClearHistoryPressed()
                }
            }
            TypedQuestionCardTextButton(
                title: isRecordingTask ? "Stop watching" : "Teach a task",
                helpText: isRecordingTask
                    ? "Stop recording and review the steps"
                    : "Do a task once while Clicky watches (or say \u{201C}watch me\u{201D})"
            ) {
                onTeachATaskPressed()
            }
        }
        .font(.system(size: 12))
        .foregroundColor(ClickyPanelStyle.secondaryText)
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.bottom, 10)
    }

    // MARK: - History

    private var historyList: some View {
        ScrollViewReader { scrollViewProxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(chatHistoryStore.entries.enumerated()), id: \.element.id) { entryIndex, historyEntry in
                        if isFirstEntryOfItsDay(at: entryIndex) {
                            TypedQuestionCardDayHeading(dayDate: historyEntry.askedDate)
                        }
                        TypedQuestionCardHistoryEntryView(historyEntry: historyEntry)
                    }
                    Color.clear
                        .frame(height: 1)
                        .id(Self.bottomOfHistoryIdentifier)
                }
                .padding(.horizontal, 14)
                .padding(.top, 6)
                .padding(.bottom, 4)
            }
            .frame(height: Self.historyHeight)
            .defaultScrollAnchor(.bottom)
            // Follow a new question and the answer as it streams in.
            .onChange(of: chatHistoryStore.entries.last?.answerText) { _, _ in
                scrollViewProxy.scrollTo(Self.bottomOfHistoryIdentifier, anchor: .bottom)
            }
            .onChange(of: chatHistoryStore.entries.count) { _, _ in
                scrollViewProxy.scrollTo(Self.bottomOfHistoryIdentifier, anchor: .bottom)
            }
        }
    }

    private func isFirstEntryOfItsDay(at entryIndex: Int) -> Bool {
        guard entryIndex > 0 else { return true }
        let entries = chatHistoryStore.entries
        return !Calendar.current.isDate(entries[entryIndex].askedDate, inSameDayAs: entries[entryIndex - 1].askedDate)
    }

    // MARK: - Typing box

    private var questionComposer: some View {
        HStack(alignment: .bottom, spacing: 4) {
            TextField("Ask Clicky anything", text: $draftQuestionText, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .foregroundColor(ClickyPanelStyle.primaryText)
                .lineLimit(1...4)
                .focused($isQuestionFieldFocused)
                // Return sends. Option-Return adds a new line.
                .onSubmit(sendDraftQuestion)
                .onExitCommand(perform: onEscapePressed)
                .padding(.vertical, 7)

            TypedQuestionCardSpeakerButton(isSpeakingTypedAnswers: isSpeakingTypedAnswers) {
                onSpeakTypedAnswersToggled(!isSpeakingTypedAnswers)
            }
            .padding(.bottom, 4)

            TypedQuestionCardSendButton(isEnabled: !trimmedDraftQuestionText.isEmpty, action: sendDraftQuestion)
                .padding(.bottom, 3)
        }
        .padding(.leading, 11)
        .padding(.trailing, 4)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(ClickyPanelStyle.fieldFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    isQuestionFieldFocused ? ClickyPanelStyle.brandBlue : ClickyPanelStyle.fieldEdge,
                    lineWidth: 1
                )
        )
        .contentShape(Rectangle())
        // A click anywhere on the box (not only on the text) starts typing.
        .onTapGesture {
            isQuestionFieldFocused = true
        }
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .padding(.bottom, 8)
    }

    private func sendDraftQuestion() {
        let questionText = trimmedDraftQuestionText
        guard !questionText.isEmpty else { return }
        draftQuestionText = ""
        onSendPressed(questionText)
        isQuestionFieldFocused = true
    }
}

/// "Today", "Yesterday" or a date, above the first question of each day.
private struct TypedQuestionCardDayHeading: View {
    let dayDate: Date

    private var dayTitle: String {
        if Calendar.current.isDateInToday(dayDate) { return "Today" }
        if Calendar.current.isDateInYesterday(dayDate) { return "Yesterday" }
        return dayDate.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
    }

    var body: some View {
        Text(dayTitle)
            .font(.system(size: 11, weight: .medium))
            .foregroundColor(ClickyPanelStyle.tertiaryText)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.top, 2)
    }
}

/// The question on the right in a pale blue bubble, Clicky's answer below
/// it on the left as plain text (selectable, to copy a command or a name).
private struct TypedQuestionCardHistoryEntryView: View {
    let historyEntry: CompanionChatHistoryEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Spacer(minLength: 48)
                Text(historyEntry.questionText)
                    .font(.system(size: 13))
                    .foregroundColor(ClickyPanelStyle.primaryText)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(ClickyPanelStyle.brandBlue.opacity(0.12))
                    )
                    .help(historyEntry.wasTypedInPanel ? "You typed this" : "You said this")
            }

            answerContent
                .padding(.trailing, 24)
        }
    }

    @ViewBuilder
    private var answerContent: some View {
        switch historyEntry.answerState {
        case .answering where historyEntry.answerText.isEmpty:
            Text("Looking…")
                .font(.system(size: 13))
                .foregroundColor(ClickyPanelStyle.tertiaryText)
        case .failed:
            Text(historyEntry.answerText)
                .font(.system(size: 13))
                .foregroundColor(ClickyPanelStyle.errorText)
                .fixedSize(horizontal: false, vertical: true)
        default:
            VStack(alignment: .leading, spacing: 4) {
                if !historyEntry.answerText.isEmpty {
                    Text(historyEntry.answerText)
                        .font(.system(size: 13))
                        .foregroundColor(ClickyPanelStyle.primaryText)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let drawnOnScreenDescription = historyEntry.drawnOnScreenDescription {
                    Text("Drew on screen: \(drawnOnScreenDescription)")
                        .font(.system(size: 11))
                        .foregroundColor(ClickyPanelStyle.tertiaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if historyEntry.answerState == .stopped {
                    Text("Stopped")
                        .font(.system(size: 11))
                        .foregroundColor(ClickyPanelStyle.tertiaryText)
                }
            }
        }
    }
}

/// The round blue arrow button at the end of the question field.
private struct TypedQuestionCardSendButton: View {
    let isEnabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.up")
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(.white)
                .frame(width: 24, height: 24)
        }
        .buttonStyle(PanelFilledButtonStyle(cornerRadius: 12))
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.35)
        .pointerCursor(isEnabled: isEnabled)
        .help("Send (Return)")
    }
}

/// Speaker on: typed answers are read aloud too. Off (default): they only
/// show in the card, and any drawing plays without the voice.
private struct TypedQuestionCardSpeakerButton: View {
    let isSpeakingTypedAnswers: Bool
    let action: () -> Void

    @State private var isHovering: Bool = false

    var body: some View {
        Button(action: action) {
            Image(systemName: isSpeakingTypedAnswers ? "speaker.wave.2.fill" : "speaker.slash")
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(isSpeakingTypedAnswers ? ClickyPanelStyle.brandBlueForText : ClickyPanelStyle.secondaryText)
                .frame(width: 24, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isHovering ? ClickyPanelStyle.rowHoverFill : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHoveringNow in
            isHovering = isHoveringNow
        }
        .pointerCursor()
        .help(isSpeakingTypedAnswers ? "Typed answers are read aloud. Click to keep them quiet" : "Typed answers stay quiet. Click to hear them too")
    }
}

/// A small text button in the chat footer ("Clear", "Teach a task").
private struct TypedQuestionCardTextButton: View {
    let title: String
    let helpText: String
    let action: () -> Void

    @State private var isHovering: Bool = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12))
                .foregroundColor(isHovering ? ClickyPanelStyle.primaryText : ClickyPanelStyle.secondaryText)
                .padding(.horizontal, 6)
                .frame(height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isHovering ? ClickyPanelStyle.rowHoverFill : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHoveringNow in
            isHovering = isHoveringNow
        }
        .pointerCursor()
        .help(helpText)
    }
}
