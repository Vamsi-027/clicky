//
//  TypedQuestionCard.swift
//  leanring-buddy
//
//  A small card to type a question instead of talking (in a meeting, on a
//  call, in a library) and to scroll back through past answers, spoken or
//  typed. Opened with ⌘⇧Space from anywhere, or "Type a question" in the
//  menu bar panel. A typed question goes through the same path as a spoken
//  one: the screen decision, the strip of sent images, hiding secrets,
//  pointing and drawing. Its answer streams into the card; it is spoken too
//  only when the speaker button is on (off by default, since typing usually
//  means the user can't have Clicky talk). Drawings still play, timed as if
//  spoken.
//
//  The card is a non-activating panel that can take keyboard focus, like
//  Spotlight: the app the user is working in stays the front app, so the
//  screen decision still picks that app's window. Clicky's own windows are
//  never captured, so the card never shows up in what is sent.
//
//  Same light style as the menu bar panel and the strip of sent images.
//

import AppKit
import Carbon.HIToolbox
import Combine
import SwiftUI

@MainActor
final class TypedQuestionCardState: ObservableObject {
    @Published var draftQuestionText: String = ""
    /// Mirrors CompanionManager.isSpeakingTypedAnswers for the speaker button.
    @Published var isSpeakingTypedAnswers: Bool = false
    /// Bumped each time the card is shown, so the field takes focus again.
    @Published var questionFieldFocusRequestCount: Int = 0

    var onSendPressed: ((String) -> Void)?
    var onClosePressed: (() -> Void)?
    var onClearHistoryPressed: (() -> Void)?
    var onSpeakTypedAnswersToggled: ((Bool) -> Void)?
}

/// A panel that can take keyboard focus (for the question field) without
/// activating Clicky, so the app the user was working in stays in front.
private final class TypedQuestionCardKeyablePanel: NSPanel {
    var onEscapePressed: (() -> Void)?

    override var canBecomeKey: Bool { true }

    /// Escape anywhere in the card closes it.
    override func cancelOperation(_ sender: Any?) {
        onEscapePressed?()
    }
}

@MainActor
final class TypedQuestionCardPanelManager {
    let cardState = TypedQuestionCardState()

    private var cardPanel: TypedQuestionCardKeyablePanel?
    private let chatHistoryStore: CompanionChatHistoryStore

    private let cardWidth: CGFloat = 400
    private let cardHeight: CGFloat = 460
    private let distanceFromScreenEdge: CGFloat = 20

    init(chatHistoryStore: CompanionChatHistoryStore) {
        self.chatHistoryStore = chatHistoryStore
    }

    var isCardVisible: Bool {
        cardPanel?.isVisible ?? false
    }

    func showCard() {
        createPanelIfNeeded()
        guard let cardPanel else { return }
        if !cardPanel.isVisible {
            placeCardOnScreenUnderMouseIfItIsElsewhere()
        }
        cardPanel.makeKeyAndOrderFront(nil)
        cardState.questionFieldFocusRequestCount += 1
    }

    func hideCard() {
        cardPanel?.orderOut(nil)
    }

    func toggleCard() {
        if isCardVisible && (cardPanel?.isKeyWindow ?? false) {
            hideCard()
        } else {
            showCard()
        }
    }

    // MARK: - Private

    private func createPanelIfNeeded() {
        if cardPanel != nil { return }

        let initialFrame = NSRect(x: 0, y: 0, width: cardWidth, height: cardHeight)
        let typedQuestionCardPanel = TypedQuestionCardKeyablePanel(
            contentRect: initialFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        // Floats over normal windows but stays under the blue cursor
        // overlay, so Clicky can still point at things near the card.
        typedQuestionCardPanel.level = .floating
        typedQuestionCardPanel.isOpaque = false
        typedQuestionCardPanel.backgroundColor = .clear
        typedQuestionCardPanel.hasShadow = true
        typedQuestionCardPanel.appearance = NSAppearance(named: .aqua)
        typedQuestionCardPanel.hidesOnDeactivate = false
        // Drag it by its background (the header) to move it out of the way.
        typedQuestionCardPanel.isMovableByWindowBackground = true
        typedQuestionCardPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        typedQuestionCardPanel.isExcludedFromWindowsMenu = true
        typedQuestionCardPanel.onEscapePressed = { [weak self] in
            self?.cardState.onClosePressed?()
        }

        let hostingView = NSHostingView(rootView: TypedQuestionCardView(
            cardState: cardState,
            chatHistoryStore: chatHistoryStore
        ))
        hostingView.frame = initialFrame
        typedQuestionCardPanel.contentView = hostingView
        cardPanel = typedQuestionCardPanel

        placeCard(onScreen: screenUnderMouse())
    }

    /// First shown in the bottom-right corner of the screen under the
    /// mouse, out of the way of what Clicky points at. If the user moved
    /// it, it stays where they put it, unless they are now working on
    /// another screen.
    private func placeCardOnScreenUnderMouseIfItIsElsewhere() {
        guard let cardPanel, let screenUnderMouse = screenUnderMouse() else { return }
        if screenUnderMouse.frame.intersects(cardPanel.frame) { return }
        placeCard(onScreen: screenUnderMouse)
    }

    private func placeCard(onScreen screen: NSScreen?) {
        guard let cardPanel, let screen else { return }
        let visibleScreenFrame = screen.visibleFrame
        let fittedCardHeight = min(cardHeight, visibleScreenFrame.height - distanceFromScreenEdge * 2)
        cardPanel.setFrame(
            NSRect(
                x: visibleScreenFrame.maxX - distanceFromScreenEdge - cardWidth,
                y: visibleScreenFrame.minY + distanceFromScreenEdge,
                width: cardWidth,
                height: fittedCardHeight
            ),
            display: true
        )
        DispatchQueue.main.async {
            cardPanel.invalidateShadow()
        }
    }

    private func screenUnderMouse() -> NSScreen? {
        let mouseLocation = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { $0.frame.contains(mouseLocation) }) ?? NSScreen.main
    }
}

// MARK: - Keyboard Shortcut

/// ⌘⇧Space from any app opens (or closes) the typing card. A Carbon hot key
/// rather than the push-to-talk event tap, because the tap only listens:
/// the Space would also be typed into the front app. A hot key takes the
/// key press for itself and needs no permission.
@MainActor
final class TypedQuestionCardShortcut {
    /// Shown in the panel and the card, so the shortcut is discoverable.
    static let shortcutDescription = "⌘⇧Space"

    private var registeredHotKey: EventHotKeyRef?
    private var installedEventHandler: EventHandlerRef?
    private let onShortcutPressed: () -> Void

    /// "CLKY", so our hot key is told apart from any other in the app.
    private static let hotKeySignature: OSType = 0x434C_4B59

    init(onShortcutPressed: @escaping () -> Void) {
        self.onShortcutPressed = onShortcutPressed
    }

    func start() {
        guard registeredHotKey == nil else { return }

        var hotKeyPressedEventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        // Hot key events arrive on the main thread's event loop.
        let hotKeyEventHandler: EventHandlerUPP = { _, _, userData in
            guard let userData else { return noErr }
            let typedQuestionCardShortcut = Unmanaged<TypedQuestionCardShortcut>
                .fromOpaque(userData)
                .takeUnretainedValue()
            MainActor.assumeIsolated {
                typedQuestionCardShortcut.onShortcutPressed()
            }
            return noErr
        }
        let handlerInstallStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            hotKeyEventHandler,
            1,
            &hotKeyPressedEventType,
            Unmanaged.passUnretained(self).toOpaque(),
            &installedEventHandler
        )
        guard handlerInstallStatus == noErr else {
            print("⌨️ Typing card: couldn't listen for \(Self.shortcutDescription) (status \(handlerInstallStatus))")
            return
        }

        let hotKeyIdentifier = EventHotKeyID(signature: Self.hotKeySignature, id: 1)
        let registerStatus = RegisterEventHotKey(
            UInt32(kVK_Space),
            UInt32(cmdKey | shiftKey),
            hotKeyIdentifier,
            GetApplicationEventTarget(),
            0,
            &registeredHotKey
        )
        if registerStatus == noErr {
            print("⌨️ Typing card: \(Self.shortcutDescription) opens it")
        } else {
            // Usually another app already uses this shortcut. The panel's
            // "Type a question" row still opens the card.
            print("⌨️ Typing card: \(Self.shortcutDescription) is taken by another app (status \(registerStatus)), use the menu bar panel")
        }
    }
}

// MARK: - Views

struct TypedQuestionCardView: View {
    @ObservedObject var cardState: TypedQuestionCardState
    @ObservedObject var chatHistoryStore: CompanionChatHistoryStore

    @FocusState private var isQuestionFieldFocused: Bool

    private static let bottomOfHistoryIdentifier = "bottom of history"

    private var trimmedDraftQuestionText: String {
        cardState.draftQuestionText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(spacing: 0) {
            cardHeader

            Rectangle()
                .fill(ClickyPanelStyle.separator)
                .frame(height: 1)

            if chatHistoryStore.entries.isEmpty {
                emptyHistoryMessage
            } else {
                historyList
            }

            questionComposer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clickyLightSurface()
        .tint(ClickyPanelStyle.brandBlue)
        .onChange(of: cardState.questionFieldFocusRequestCount) { _, _ in
            isQuestionFieldFocused = true
        }
        .onAppear {
            isQuestionFieldFocused = true
        }
        // Escape while typing closes the card (the panel's own
        // cancelOperation covers Escape when the field isn't focused).
        .onExitCommand {
            cardState.onClosePressed?()
        }
    }

    // MARK: - Header

    private var cardHeader: some View {
        HStack(spacing: 8) {
            ClickyBrandMark(voiceState: .idle)

            Text("Ask Clicky")
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(ClickyPanelStyle.primaryText)

            Spacer(minLength: 8)

            if !chatHistoryStore.entries.isEmpty {
                TypedQuestionCardTextButton(
                    title: "Clear",
                    helpText: "Forget past questions and answers"
                ) {
                    cardState.onClearHistoryPressed?()
                }
            }

            TypedQuestionCardSpeakerButton(isSpeakingTypedAnswers: cardState.isSpeakingTypedAnswers) {
                cardState.onSpeakTypedAnswersToggled?(!cardState.isSpeakingTypedAnswers)
            }

            PanelIconButton(systemImageName: "xmark", helpText: "Close (Esc)") {
                cardState.onClosePressed?()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    // MARK: - History

    private var emptyHistoryMessage: some View {
        VStack(spacing: 6) {
            Text("Type instead of talking.")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(ClickyPanelStyle.primaryText)
            Text("Clicky looks at your screen and points, same as when you hold ⌃⌥. Answers you hear show up here too.")
                .font(.system(size: 12))
                .foregroundColor(ClickyPanelStyle.secondaryText)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 36)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var historyList: some View {
        ScrollViewReader { scrollViewProxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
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
                .padding(.vertical, 12)
            }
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

    // MARK: - Composer

    private var questionComposer: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Ask about your screen, or anything", text: $cardState.draftQuestionText, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .foregroundColor(ClickyPanelStyle.primaryText)
                .lineLimit(1...5)
                .focused($isQuestionFieldFocused)
                // Return sends. Option-Return adds a new line.
                .onSubmit(sendDraftQuestion)
                .padding(.vertical, 7)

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
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 12)
    }

    private func sendDraftQuestion() {
        let questionText = trimmedDraftQuestionText
        guard !questionText.isEmpty else { return }
        cardState.draftQuestionText = ""
        cardState.onSendPressed?(questionText)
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
                    .help(historyEntry.wasTypedInCard ? "You typed this" : "You said this")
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

/// A small text button in the header ("Clear").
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
