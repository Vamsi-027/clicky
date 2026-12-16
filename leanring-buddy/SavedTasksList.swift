//
//  SavedTasksList.swift
//  leanring-buddy
//
//  "Your tasks" (Show me once, part 4): a small card that lists every task
//  taught with "watch me…", so the user can replay, rename or delete one
//  without remembering its name. Opened from the menu bar panel's
//  "Your tasks" row.
//
//  - Replay starts the same guided replay as saying "replay <name>"
//    (TaskReplay.swift). Clicky still never clicks or types for the user.
//  - Rename rewrites the name in that task's task.json. The name is what
//    voice replay matches against, so the new name works by voice at once.
//  - Delete removes the task's folder (task.json, events.jsonl and the
//    recorded pictures) after a confirm in the row itself.
//
//  The file rules (SavedTaskLibrary below) are tested in
//  leanring-buddyTests/SavedTasksListTests.swift. Same light style as the
//  menu bar panel and the review card of a new recording.
//

import AppKit
import Combine
import SwiftUI

// MARK: - Renaming and Deleting on Disk

extension SavedTaskLibrary {

    /// Long enough for a clear name, short enough to fit on one row and be
    /// said back by the voice.
    nonisolated static let longestAllowedTaskNameLength = 80

    /// The name as it will be saved: spaces and line breaks around it
    /// removed, runs of whitespace inside it made one space, cut to the
    /// longest allowed length. Nil when nothing is left, so a blank rename
    /// keeps the old name.
    nonisolated static func cleanedTaskName(_ typedTaskName: String) -> String? {
        let wordsOfTypedName = typedTaskName
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
        guard !wordsOfTypedName.isEmpty else { return nil }
        let singleSpacedName = wordsOfTypedName.joined(separator: " ")
        return String(singleSpacedName.prefix(longestAllowedTaskNameLength))
    }

    /// The folder of one saved task, or nil when the identifier could point
    /// outside the Tasks folder (a slash or "..": never trust an identifier
    /// read from a file with a delete).
    nonisolated static func savedTaskFolderURL(
        forTaskIdentifier taskIdentifier: String,
        inTasksFolder tasksFolderURL: URL = RecordedTaskStore.tasksFolderURL
    ) -> URL? {
        let isPlainFolderName = !taskIdentifier.isEmpty
            && !taskIdentifier.contains("/")
            && !taskIdentifier.contains(":")
            && taskIdentifier != "."
            && taskIdentifier != ".."
        guard isPlainFolderName else { return nil }
        return tasksFolderURL.appendingPathComponent(taskIdentifier, isDirectory: true)
    }

    /// Writes the new name into the task's task.json and returns the
    /// updated task. Nil when the name is blank or the task can't be read
    /// or written (the old name stays).
    @discardableResult
    nonisolated static func renameSavedTask(
        withIdentifier taskIdentifier: String,
        to typedTaskName: String,
        inTasksFolder tasksFolderURL: URL = RecordedTaskStore.tasksFolderURL
    ) -> RecordedTask? {
        guard let newTaskName = cleanedTaskName(typedTaskName),
              let taskFolderURL = savedTaskFolderURL(forTaskIdentifier: taskIdentifier, inTasksFolder: tasksFolderURL),
              var savedTask = try? RecordedTaskStore.readTask(fromTaskFolder: taskFolderURL) else { return nil }
        savedTask.name = newTaskName
        do {
            try RecordedTaskStore.writeTask(savedTask, toTaskFolder: taskFolderURL)
        } catch {
            print("⚠️ Your tasks: couldn't rename \"\(taskIdentifier)\": \(error.localizedDescription)")
            return nil
        }
        return savedTask
    }

    /// Removes the task's whole folder (task.json, events.jsonl, pictures).
    /// Returns false when nothing was deleted.
    @discardableResult
    nonisolated static func deleteSavedTask(
        withIdentifier taskIdentifier: String,
        inTasksFolder tasksFolderURL: URL = RecordedTaskStore.tasksFolderURL
    ) -> Bool {
        guard let taskFolderURL = savedTaskFolderURL(forTaskIdentifier: taskIdentifier, inTasksFolder: tasksFolderURL),
              FileManager.default.fileExists(atPath: taskFolderURL.path) else { return false }
        do {
            try FileManager.default.removeItem(at: taskFolderURL)
            return true
        } catch {
            print("⚠️ Your tasks: couldn't delete \"\(taskIdentifier)\": \(error.localizedDescription)")
            return false
        }
    }

    /// "4 steps, saved Dec 11" under each task's name. The year is added
    /// only for tasks saved in another year.
    nonisolated static func listDetailText(for savedTask: RecordedTask, now: Date = Date(), calendar: Calendar = .current) -> String {
        let stepCountText = savedTask.steps.count == 1 ? "1 step" : "\(savedTask.steps.count) steps"
        let dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateFormatter.calendar = calendar
        dateFormatter.timeZone = calendar.timeZone
        let isSavedThisYear = calendar.component(.year, from: savedTask.createdDate) == calendar.component(.year, from: now)
        dateFormatter.dateFormat = isSavedThisYear ? "MMM d" : "MMM d, yyyy"
        return "\(stepCountText), saved \(dateFormatter.string(from: savedTask.createdDate))"
    }
}

// MARK: - Card State

@MainActor
final class SavedTasksListPanelState: ObservableObject {
    @Published var savedTasks: [RecordedTask] = []
    /// False until the first read of the Tasks folder finishes, so the card
    /// doesn't flash "No tasks yet" while loading.
    @Published var hasLoadedSavedTasks: Bool = false
    /// False while a new task is being recorded: a replay would talk over
    /// the recording.
    @Published var isReplayAvailable: Bool = true

    /// The one row showing a name field instead of the name.
    @Published var taskIdentifierBeingRenamed: String?
    @Published var typedTaskNameForRename: String = ""
    /// The one row asking "Delete this task?".
    @Published var taskIdentifierAwaitingDeleteConfirmation: String?

    var onReplayPressed: ((RecordedTask) -> Void)?
    var onRenameSaved: ((_ taskIdentifier: String, _ typedTaskName: String) -> Void)?
    var onDeleteConfirmed: ((_ taskIdentifier: String) -> Void)?
    var onTeachNewTaskPressed: (() -> Void)?
    var onClosePressed: (() -> Void)?

    func startRenaming(_ savedTask: RecordedTask) {
        taskIdentifierAwaitingDeleteConfirmation = nil
        taskIdentifierBeingRenamed = savedTask.id
        typedTaskNameForRename = savedTask.name
    }

    func cancelRenaming() {
        taskIdentifierBeingRenamed = nil
        typedTaskNameForRename = ""
    }

    func saveRename() {
        guard let taskIdentifierBeingRenamed else { return }
        onRenameSaved?(taskIdentifierBeingRenamed, typedTaskNameForRename)
        cancelRenaming()
    }

    func askToDelete(_ savedTask: RecordedTask) {
        cancelRenaming()
        taskIdentifierAwaitingDeleteConfirmation = savedTask.id
    }

    func cancelDelete() {
        taskIdentifierAwaitingDeleteConfirmation = nil
    }

    func confirmDelete() {
        guard let taskIdentifierAwaitingDeleteConfirmation else { return }
        onDeleteConfirmed?(taskIdentifierAwaitingDeleteConfirmation)
        self.taskIdentifierAwaitingDeleteConfirmation = nil
    }
}

// MARK: - Card Window

/// Takes keyboard focus for the rename field without activating Clicky,
/// so the app the user was working in stays in front.
private final class SavedTasksListKeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

@MainActor
final class SavedTasksListPanelManager {
    let panelState = SavedTasksListPanelState()

    private var savedTasksListPanel: NSPanel?
    private var loadSavedTasksTask: Task<Void, Never>?
    private var panelStateChangeObserver: AnyCancellable?

    var isShowing: Bool {
        savedTasksListPanel?.isVisible ?? false
    }

    /// Opens the card centered on the screen under the mouse and reads the
    /// Tasks folder fresh, so tasks saved or deleted elsewhere show up.
    func show(isReplayAvailable: Bool) {
        panelState.isReplayAvailable = isReplayAvailable
        panelState.cancelRenaming()
        panelState.cancelDelete()
        createPanelIfNeeded()
        reloadSavedTasks()
        bringPanelForwardAtItsNewSize(centerOnScreenUnderMouse: true)
    }

    func hide() {
        loadSavedTasksTask?.cancel()
        panelState.cancelRenaming()
        panelState.cancelDelete()
        savedTasksListPanel?.orderOut(nil)
    }

    func setReplayAvailable(_ isReplayAvailable: Bool) {
        panelState.isReplayAvailable = isReplayAvailable
    }

    /// Reads every task.json off the main thread (pictures are never read
    /// here, so it stays quick even with many tasks).
    func reloadSavedTasks() {
        loadSavedTasksTask?.cancel()
        loadSavedTasksTask = Task { [weak self] in
            let loadedSavedTasks = await Task.detached(priority: .userInitiated) {
                SavedTaskLibrary.loadAllSavedTasks()
            }.value
            guard !Task.isCancelled, let self else { return }
            self.panelState.savedTasks = loadedSavedTasks
            self.panelState.hasLoadedSavedTasks = true
            print("📋 Your tasks: listed \(loadedSavedTasks.count) saved task(s)")
        }
    }

    // MARK: - Private

    private func createPanelIfNeeded() {
        if savedTasksListPanel != nil { return }

        let initialFrame = NSRect(x: 0, y: 0, width: 420, height: 200)
        let newSavedTasksListPanel = SavedTasksListKeyablePanel(
            contentRect: initialFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        newSavedTasksListPanel.level = .floating
        newSavedTasksListPanel.isOpaque = false
        newSavedTasksListPanel.backgroundColor = .clear
        newSavedTasksListPanel.hasShadow = true
        newSavedTasksListPanel.appearance = NSAppearance(named: .aqua)
        newSavedTasksListPanel.ignoresMouseEvents = false
        newSavedTasksListPanel.hidesOnDeactivate = false
        newSavedTasksListPanel.becomesKeyOnlyIfNeeded = true
        // Dragging anywhere on the card's background moves it.
        newSavedTasksListPanel.isMovableByWindowBackground = true
        newSavedTasksListPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        newSavedTasksListPanel.isExcludedFromWindowsMenu = true

        let hostingView = NSHostingView(rootView: SavedTasksListCardView(panelState: panelState))
        hostingView.frame = initialFrame
        newSavedTasksListPanel.contentView = hostingView
        savedTasksListPanel = newSavedTasksListPanel

        // Rows come and go (loading, delete, rename field), so refit the
        // card to its content after each change, keeping its top edge put.
        panelStateChangeObserver = panelState.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async {
                self?.resizePanelKeepingTopEdge()
            }
        }
    }

    private func bringPanelForwardAtItsNewSize(centerOnScreenUnderMouse: Bool) {
        guard let savedTasksListPanel else { return }
        if centerOnScreenUnderMouse {
            centerPanelOnScreenUnderMouse()
        }
        savedTasksListPanel.orderFrontRegardless()
        // SwiftUI applies new content on the next run loop pass.
        DispatchQueue.main.async { [weak self] in
            self?.centerPanelOnScreenUnderMouse()
        }
    }

    private func centerPanelOnScreenUnderMouse() {
        guard let savedTasksListPanel, let hostingView = savedTasksListPanel.contentView else { return }
        hostingView.layoutSubtreeIfNeeded()
        let fittingSize = hostingView.fittingSize

        let mouseLocation = NSEvent.mouseLocation
        guard let screenUnderMouse = NSScreen.screens.first(where: { $0.frame.contains(mouseLocation) }) ?? NSScreen.main else { return }
        let visibleScreenFrame = screenUnderMouse.visibleFrame

        let panelWidth = min(fittingSize.width, visibleScreenFrame.width - 40)
        let panelHeight = min(fittingSize.height, visibleScreenFrame.height - 40)
        // A little above the middle, where a Spotlight-like card sits.
        let panelOriginX = visibleScreenFrame.midX - panelWidth / 2
        let panelTopY = visibleScreenFrame.maxY - visibleScreenFrame.height * 0.22
        savedTasksListPanel.setFrame(
            NSRect(x: panelOriginX, y: panelTopY - panelHeight, width: panelWidth, height: panelHeight),
            display: true
        )
        DispatchQueue.main.async {
            savedTasksListPanel.invalidateShadow()
        }
    }

    private func resizePanelKeepingTopEdge() {
        guard let savedTasksListPanel, savedTasksListPanel.isVisible,
              let hostingView = savedTasksListPanel.contentView else { return }
        hostingView.layoutSubtreeIfNeeded()
        let fittingSize = hostingView.fittingSize
        let currentFrame = savedTasksListPanel.frame
        guard abs(currentFrame.height - fittingSize.height) > 0.5 || abs(currentFrame.width - fittingSize.width) > 0.5 else { return }
        savedTasksListPanel.setFrame(
            NSRect(
                x: currentFrame.minX,
                y: currentFrame.maxY - fittingSize.height,
                width: fittingSize.width,
                height: fittingSize.height
            ),
            display: true
        )
        DispatchQueue.main.async {
            savedTasksListPanel.invalidateShadow()
        }
    }
}

// MARK: - Views

/// "Your tasks"
///   Convert and Move a Screenshot            ✎  🗑  Replay
///   7 steps, saved Dec 11
///   ...
/// Or say "replay" and a task's name          Teach a new task
struct SavedTasksListCardView: View {
    @ObservedObject var panelState: SavedTasksListPanelState

    private let cardWidth: CGFloat = 420
    /// Up to this many rows show without scrolling.
    private let rowsShownWithoutScrolling = 6
    private let estimatedRowHeight: CGFloat = 50

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header

            Rectangle()
                .fill(ClickyPanelStyle.separator)
                .frame(height: 1)

            if !panelState.hasLoadedSavedTasks {
                Color.clear.frame(height: 60)
            } else if panelState.savedTasks.isEmpty {
                emptyState
            } else {
                taskList
            }

            if panelState.hasLoadedSavedTasks && !panelState.savedTasks.isEmpty {
                ClickyStripActionBar {
                    ClickyStripHintText(text: "Or say \u{201C}replay\u{201D} and a task\u{2019}s name")
                    Spacer(minLength: 8)
                    ClickyQuietButton(title: "Teach a new task", isEnabled: panelState.isReplayAvailable) {
                        panelState.onTeachNewTaskPressed?()
                    }
                }
            }
        }
        .frame(width: cardWidth)
        .clickyLightSurface()
        .onExitCommand {
            // Escape backs out one level: the rename or delete question
            // first, then the card itself.
            if panelState.taskIdentifierBeingRenamed != nil {
                panelState.cancelRenaming()
            } else if panelState.taskIdentifierAwaitingDeleteConfirmation != nil {
                panelState.cancelDelete()
            } else {
                panelState.onClosePressed?()
            }
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("Your tasks")
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(ClickyPanelStyle.primaryText)
            if panelState.hasLoadedSavedTasks && !panelState.savedTasks.isEmpty {
                Text("\(panelState.savedTasks.count)")
                    .font(.system(size: 13).monospacedDigit())
                    .foregroundColor(ClickyPanelStyle.tertiaryText)
            }
            Spacer()
            SavedTasksListIconButton(systemImageName: "xmark", helpText: "Close", isDestructive: false) {
                panelState.onClosePressed?()
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 10)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("No tasks yet. Do a task once while Clicky watches, and it can guide you through it next time.")
                .font(.system(size: 13))
                .foregroundColor(ClickyPanelStyle.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                ClickyFilledButton(title: "Teach Clicky a task") {
                    panelState.onTeachNewTaskPressed?()
                }
                .disabled(!panelState.isReplayAvailable)
                Text("or say \u{201C}watch me\u{201D}")
                    .font(.system(size: 11))
                    .foregroundColor(ClickyPanelStyle.tertiaryText)
            }
        }
        .padding(14)
    }

    @ViewBuilder
    private var taskList: some View {
        let rows = VStack(alignment: .leading, spacing: 0) {
            ForEach(panelState.savedTasks, id: \.id) { savedTask in
                SavedTaskRow(panelState: panelState, savedTask: savedTask)
            }
        }
        .padding(ClickyPanelStyle.listInset)

        if panelState.savedTasks.count <= rowsShownWithoutScrolling {
            rows
        } else {
            // A ScrollView has no natural height in a card sized to fit, so
            // give it one: about six rows, the rest scroll.
            ScrollView {
                rows
            }
            .frame(height: CGFloat(rowsShownWithoutScrolling) * estimatedRowHeight + ClickyPanelStyle.listInset * 2)
        }
    }
}

/// One task: its name and "N steps, saved <date>", with Rename, Delete
/// and Replay. The row turns into a name field while renaming and into a
/// "Delete this task?" question before deleting.
private struct SavedTaskRow: View {
    @ObservedObject var panelState: SavedTasksListPanelState
    let savedTask: RecordedTask

    @State private var isHovering = false
    @FocusState private var isRenameFieldFocused: Bool

    private var isBeingRenamed: Bool {
        panelState.taskIdentifierBeingRenamed == savedTask.id
    }

    private var isAwaitingDeleteConfirmation: Bool {
        panelState.taskIdentifierAwaitingDeleteConfirmation == savedTask.id
    }

    var body: some View {
        Group {
            if isBeingRenamed {
                renameContent
            } else if isAwaitingDeleteConfirmation {
                deleteConfirmationContent
            } else {
                normalContent
            }
        }
        .padding(.horizontal, ClickyPanelStyle.rowHorizontalPadding)
        .padding(.vertical, 7)
        .frame(minHeight: 44)
        .background(
            RoundedRectangle(cornerRadius: ClickyPanelStyle.rowCornerRadius, style: .continuous)
                .fill(isHovering && !isBeingRenamed ? ClickyPanelStyle.rowHoverFill : Color.clear)
        )
        .onHover { isHoveringNow in
            isHovering = isHoveringNow
        }
        .animation(.easeOut(duration: 0.12), value: isHovering)
    }

    private var normalContent: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(savedTask.name)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(ClickyPanelStyle.primaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(SavedTaskLibrary.listDetailText(for: savedTask))
                    .font(.system(size: 11))
                    .foregroundColor(ClickyPanelStyle.tertiaryText)
                    .lineLimit(1)
            }
            // The summary the clean-up call wrote, when there is one, says
            // what the task does without opening anything.
            .help(savedTask.summary ?? savedTask.name)
            // Double-clicking the name renames it, as in Finder.
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                panelState.startRenaming(savedTask)
            }

            Spacer(minLength: 8)

            // Rename and delete only show on hover, so the list reads as a
            // list of names, not a wall of buttons.
            HStack(spacing: 2) {
                SavedTasksListIconButton(systemImageName: "pencil", helpText: "Rename", isDestructive: false) {
                    panelState.startRenaming(savedTask)
                }
                SavedTasksListIconButton(systemImageName: "trash", helpText: "Delete", isDestructive: true) {
                    panelState.askToDelete(savedTask)
                }
            }
            .opacity(isHovering ? 1 : 0)
            .allowsHitTesting(isHovering)

            ClickyQuietButton(title: "Replay", isEnabled: panelState.isReplayAvailable) {
                panelState.onReplayPressed?(savedTask)
            }
            .help(panelState.isReplayAvailable ? "Clicky guides you through it, one step at a time" : "Finish the recording first")
        }
    }

    private var renameContent: some View {
        HStack(spacing: 8) {
            TextField("Task name", text: $panelState.typedTaskNameForRename)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .padding(.horizontal, 9)
                .frame(height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(ClickyPanelStyle.fieldFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(ClickyPanelStyle.brandBlue.opacity(0.6), lineWidth: 1.5)
                )
                .focused($isRenameFieldFocused)
                .onSubmit {
                    panelState.saveRename()
                }
                .onAppear {
                    // The card has to be the key window before the field can
                    // take typing; a non-activating panel only becomes key
                    // when asked.
                    NSApp.windows
                        .first { $0 is SavedTasksListKeyablePanel }?
                        .makeKey()
                    isRenameFieldFocused = true
                }

            ClickyQuietButton(title: "Cancel") {
                panelState.cancelRenaming()
            }
            ClickyFilledButton(title: "Save", showsReturnKeyHint: true) {
                panelState.saveRename()
            }
            .disabled(SavedTaskLibrary.cleanedTaskName(panelState.typedTaskNameForRename) == nil)
        }
    }

    private var deleteConfirmationContent: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Delete \u{201C}\(savedTask.name)\u{201D}?")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(ClickyPanelStyle.primaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("Its steps and pictures are removed from this Mac.")
                    .font(.system(size: 11))
                    .foregroundColor(ClickyPanelStyle.tertiaryText)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            ClickyQuietButton(title: "Keep") {
                panelState.cancelDelete()
            }
            SavedTasksListDeleteButton {
                panelState.confirmDelete()
            }
        }
    }
}

/// A small round icon button (rename, delete, close). Grey until hovered;
/// the delete icon turns red on hover so it reads as destructive.
private struct SavedTasksListIconButton: View {
    let systemImageName: String
    let helpText: String
    let isDestructive: Bool
    let action: () -> Void

    @State private var isHovering = false

    private var iconColor: Color {
        guard isHovering else { return ClickyPanelStyle.tertiaryText }
        return isDestructive ? ClickyPanelStyle.errorText : ClickyPanelStyle.primaryText
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImageName)
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(iconColor)
                .frame(width: 24, height: 24)
                .background(
                    Circle()
                        .fill(isHovering ? ClickyPanelStyle.rowPressedFill : Color.clear)
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { isHoveringNow in
            isHovering = isHoveringNow
        }
        .pointerCursor()
        .help(helpText)
    }
}

/// "Delete" in the row's confirm: white with red text, a light red fill on
/// hover. Red only here, where it means something.
private struct SavedTasksListDeleteButton: View {
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Text("Delete")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(ClickyPanelStyle.errorText)
                .padding(.horizontal, 11)
                .frame(height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(isHovering ? ClickyPanelStyle.errorText.opacity(0.08) : ClickyPanelStyle.fieldFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(ClickyPanelStyle.errorText.opacity(0.35), lineWidth: 1)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHoveringNow in
            isHovering = isHoveringNow
        }
        .pointerCursor()
    }
}
