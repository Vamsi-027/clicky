//
//  SavedTasksListTests.swift
//  leanring-buddyTests
//
//  Checks the "Your tasks" file rules: cleaning a typed name, renaming a
//  saved task in its task.json, deleting only inside the Tasks folder, and
//  the "N steps, saved <date>" line. Uses a throwaway Tasks folder, never
//  the real one.
//

import Foundation
import Testing
@testable import leanring_buddy

@MainActor
struct SavedTasksListTests {

    private func makeThrowawayTasksFolder() throws -> URL {
        let tasksFolderURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClickySavedTasksListTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tasksFolderURL, withIntermediateDirectories: true)
        return tasksFolderURL
    }

    private func makeTask(identifier: String, name: String, stepCount: Int, createdDate: Date = Date(timeIntervalSince1970: 0)) -> RecordedTask {
        let steps = (0..<stepCount).map { stepIndex in
            RecordedTaskStep(instruction: "Step \(stepIndex + 1)", kind: .click, eventIndices: [stepIndex])
        }
        return RecordedTask(id: identifier, name: name, createdDate: createdDate, steps: steps)
    }

    @discardableResult
    private func saveTask(_ recordedTask: RecordedTask, in tasksFolderURL: URL) throws -> URL {
        let taskFolderURL = tasksFolderURL.appendingPathComponent(recordedTask.id, isDirectory: true)
        try FileManager.default.createDirectory(
            at: taskFolderURL.appendingPathComponent(RecordedTaskStore.picturesFolderName, isDirectory: true),
            withIntermediateDirectories: true
        )
        try RecordedTaskStore.writeTask(recordedTask, toTaskFolder: taskFolderURL)
        return taskFolderURL
    }

    // MARK: - Names

    @Test func cleanedTaskNameTrimsAndJoinsWhitespace() {
        #expect(SavedTaskLibrary.cleanedTaskName("  Make a   new\nbranch  ") == "Make a new branch")
    }

    @Test func blankNameIsRejectedSoTheOldNameStays() {
        #expect(SavedTaskLibrary.cleanedTaskName("   \n ") == nil)
        #expect(SavedTaskLibrary.cleanedTaskName("") == nil)
    }

    @Test func longNameIsCut() {
        let longName = String(repeating: "a", count: 200)
        #expect(SavedTaskLibrary.cleanedTaskName(longName)?.count == SavedTaskLibrary.longestAllowedTaskNameLength)
    }

    // MARK: - Rename

    @Test func renameRewritesTaskJSONAndKeepsSteps() throws {
        let tasksFolderURL = try makeThrowawayTasksFolder()
        defer { try? FileManager.default.removeItem(at: tasksFolderURL) }
        let taskFolderURL = try saveTask(makeTask(identifier: "2026-12-11 143005", name: "Old name", stepCount: 3), in: tasksFolderURL)

        let renamedTask = SavedTaskLibrary.renameSavedTask(
            withIdentifier: "2026-12-11 143005",
            to: " Convert and move a screenshot ",
            inTasksFolder: tasksFolderURL
        )

        #expect(renamedTask?.name == "Convert and move a screenshot")
        let taskReadBack = try RecordedTaskStore.readTask(fromTaskFolder: taskFolderURL)
        #expect(taskReadBack.name == "Convert and move a screenshot")
        #expect(taskReadBack.steps.count == 3)
        #expect(taskReadBack.id == "2026-12-11 143005")
    }

    @Test func blankRenameLeavesTheFileAlone() throws {
        let tasksFolderURL = try makeThrowawayTasksFolder()
        defer { try? FileManager.default.removeItem(at: tasksFolderURL) }
        let taskFolderURL = try saveTask(makeTask(identifier: "task-one", name: "Keep me", stepCount: 1), in: tasksFolderURL)

        #expect(SavedTaskLibrary.renameSavedTask(withIdentifier: "task-one", to: "  ", inTasksFolder: tasksFolderURL) == nil)
        #expect(try RecordedTaskStore.readTask(fromTaskFolder: taskFolderURL).name == "Keep me")
    }

    @Test func renamedTaskIsFoundByVoiceUnderItsNewName() throws {
        let tasksFolderURL = try makeThrowawayTasksFolder()
        defer { try? FileManager.default.removeItem(at: tasksFolderURL) }
        try saveTask(makeTask(identifier: "task-one", name: "Untitled task", stepCount: 2), in: tasksFolderURL)

        SavedTaskLibrary.renameSavedTask(withIdentifier: "task-one", to: "File a bug report", inTasksFolder: tasksFolderURL)
        let savedTasks = SavedTaskLibrary.loadAllSavedTasks(inTasksFolder: tasksFolderURL)

        let replayRequest = TaskReplayRequestDetector.classify("replay file a bug report", savedTasks: savedTasks)
        #expect(replayRequest == .replay(savedTasks[0]))
    }

    // MARK: - Delete

    @Test func deleteRemovesOnlyThatTasksFolder() throws {
        let tasksFolderURL = try makeThrowawayTasksFolder()
        defer { try? FileManager.default.removeItem(at: tasksFolderURL) }
        let deletedTaskFolderURL = try saveTask(makeTask(identifier: "task-one", name: "One", stepCount: 1), in: tasksFolderURL)
        let keptTaskFolderURL = try saveTask(makeTask(identifier: "task-two", name: "Two", stepCount: 1), in: tasksFolderURL)

        #expect(SavedTaskLibrary.deleteSavedTask(withIdentifier: "task-one", inTasksFolder: tasksFolderURL))
        #expect(!FileManager.default.fileExists(atPath: deletedTaskFolderURL.path))
        #expect(FileManager.default.fileExists(atPath: keptTaskFolderURL.path))
        #expect(SavedTaskLibrary.loadAllSavedTasks(inTasksFolder: tasksFolderURL).map(\.id) == ["task-two"])
    }

    @Test func identifiersThatCouldLeaveTheTasksFolderAreRefused() throws {
        let tasksFolderURL = try makeThrowawayTasksFolder()
        defer { try? FileManager.default.removeItem(at: tasksFolderURL) }

        for unsafeTaskIdentifier in ["..", ".", "", "../Other", "a/b", "a:b"] {
            #expect(SavedTaskLibrary.savedTaskFolderURL(forTaskIdentifier: unsafeTaskIdentifier, inTasksFolder: tasksFolderURL) == nil)
            #expect(!SavedTaskLibrary.deleteSavedTask(withIdentifier: unsafeTaskIdentifier, inTasksFolder: tasksFolderURL))
        }
        #expect(FileManager.default.fileExists(atPath: tasksFolderURL.path))
    }

    @Test func deletingAMissingTaskReportsNothingDeleted() throws {
        let tasksFolderURL = try makeThrowawayTasksFolder()
        defer { try? FileManager.default.removeItem(at: tasksFolderURL) }
        #expect(!SavedTaskLibrary.deleteSavedTask(withIdentifier: "never-saved", inTasksFolder: tasksFolderURL))
    }

    // MARK: - List

    @Test func listIsNewestFirstAndSkipsUnsavedRecordings() throws {
        let tasksFolderURL = try makeThrowawayTasksFolder()
        defer { try? FileManager.default.removeItem(at: tasksFolderURL) }
        try saveTask(makeTask(identifier: "older", name: "Older", stepCount: 1, createdDate: Date(timeIntervalSince1970: 100)), in: tasksFolderURL)
        try saveTask(makeTask(identifier: "newer", name: "Newer", stepCount: 1, createdDate: Date(timeIntervalSince1970: 200)), in: tasksFolderURL)
        // A recording still on the review card has events but no task.json.
        try FileManager.default.createDirectory(
            at: tasksFolderURL.appendingPathComponent("unsaved", isDirectory: true),
            withIntermediateDirectories: true
        )

        #expect(SavedTaskLibrary.loadAllSavedTasks(inTasksFolder: tasksFolderURL).map(\.id) == ["newer", "older"])
    }

    @Test func detailTextShowsStepCountAndDate() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let savedDate = calendar.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: 12))!
        let sameYearNow = calendar.date(from: DateComponents(year: 2026, month: 12, day: 14))!
        let nextYearNow = calendar.date(from: DateComponents(year: 2027, month: 1, day: 3))!

        let sevenStepTask = makeTask(identifier: "a", name: "A", stepCount: 7, createdDate: savedDate)
        let oneStepTask = makeTask(identifier: "b", name: "B", stepCount: 1, createdDate: savedDate)

        #expect(SavedTaskLibrary.listDetailText(for: sevenStepTask, now: sameYearNow, calendar: calendar) == "7 steps, saved Dec 11")
        #expect(SavedTaskLibrary.listDetailText(for: oneStepTask, now: sameYearNow, calendar: calendar) == "1 step, saved Dec 11")
        #expect(SavedTaskLibrary.listDetailText(for: sevenStepTask, now: nextYearNow, calendar: calendar) == "7 steps, saved Dec 11, 2026")
    }
}
