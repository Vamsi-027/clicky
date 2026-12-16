//
//  SkillObservation.swift
//  leanring-buddy
//
//  Skills v2 (docs/architecture/skills-v2-architecture.md), the parts that
//  look at the Mac: which files a step created (FSEvents), what text is on
//  screen (Vision), what a step changed (two captures compared), where a
//  menu bar menu is, and the small "look for this" card that shows the
//  recorded picture of a control while guiding. The rules these feed are
//  in SkillSteps.swift.
//
//  Everything stays on the Mac. Nothing here knows about a particular app.
//

import AppKit
import ApplicationServices
import Combine
import CoreGraphics
import CoreServices
import Foundation
import SwiftUI
import Vision

// MARK: - Files Created While Recording Or Guiding

/// Watches the home folder for new files (FSEvents, names only) while a
/// skill is being recorded or guided, so "a new .pdf file" can be a step's
/// result whatever app made it and wherever it was saved. Library folders,
/// hidden files and Clicky's own task folders are ignored.
nonisolated final class FileCreationWatcher: @unchecked Sendable {

    nonisolated struct CreatedFile: Equatable, Sendable {
        let fileName: String
        let path: String
        let creationDate: Date
    }

    private let lock = NSLock()
    private var createdFiles: [CreatedFile] = []
    private var eventStream: FSEventStreamRef?
    private let eventQueue = DispatchQueue(label: "Clicky skill file watcher", qos: .utility)
    /// Only the newest files are kept; a long session can't grow it forever.
    private static let maximumRememberedFiles = 200

    func start() {
        stop()
        let homeFolderPath = FileManager.default.homeDirectoryForCurrentUser.path
        var streamContext = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )
        let streamCallback: FSEventStreamCallback = { _, contextInfo, eventCount, eventPathsPointer, eventFlagsPointer, _ in
            guard let contextInfo else { return }
            let watcher = Unmanaged<FileCreationWatcher>.fromOpaque(contextInfo).takeUnretainedValue()
            // With kFSEventStreamCreateFlagUseCFTypes the paths come as a CFArray of CFString.
            let eventPathsArray = Unmanaged<CFArray>.fromOpaque(eventPathsPointer).takeUnretainedValue() as NSArray
            let eventPaths = eventPathsArray as? [String] ?? []
            var newFilePaths: [String] = []
            for eventIndex in 0..<min(eventCount, eventPaths.count) {
                let eventFlags = eventFlagsPointer[eventIndex]
                let isFile = eventFlags & FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsFile) != 0
                let wasCreated = eventFlags & FSEventStreamEventFlags(kFSEventStreamEventFlagItemCreated) != 0
                let wasRenamed = eventFlags & FSEventStreamEventFlags(kFSEventStreamEventFlagItemRenamed) != 0
                guard isFile, wasCreated || wasRenamed else { continue }
                newFilePaths.append(eventPaths[eventIndex])
            }
            watcher.noteNewFilePaths(newFilePaths)
        }
        let streamFlags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer
        )
        guard let createdStream = FSEventStreamCreate(
            kCFAllocatorDefault,
            streamCallback,
            &streamContext,
            [homeFolderPath] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.3,
            streamFlags
        ) else {
            print("⚠️ Skills: couldn't watch for new files")
            return
        }
        FSEventStreamSetDispatchQueue(createdStream, eventQueue)
        FSEventStreamStart(createdStream)
        eventStream = createdStream
    }

    func stop() {
        guard let eventStream else { return }
        FSEventStreamStop(eventStream)
        FSEventStreamInvalidate(eventStream)
        FSEventStreamRelease(eventStream)
        self.eventStream = nil
    }

    deinit {
        stop()
    }

    /// Files that appeared at or after this date, oldest first.
    func createdFiles(since startDate: Date) -> [CreatedFile] {
        lock.lock()
        defer { lock.unlock() }
        return createdFiles.filter { $0.creationDate >= startDate }
    }

    private func noteNewFilePaths(_ newFilePaths: [String]) {
        let noticeDate = Date()
        let tasksFolderPath = RecordedTaskStore.tasksFolderURL.path
        let acceptedFiles = newFilePaths.compactMap { filePath -> CreatedFile? in
            guard Self.isWorthNoticing(filePath: filePath, tasksFolderPath: tasksFolderPath),
                  FileManager.default.fileExists(atPath: filePath) else { return nil }
            return CreatedFile(fileName: (filePath as NSString).lastPathComponent, path: filePath, creationDate: noticeDate)
        }
        guard !acceptedFiles.isEmpty else { return }
        lock.lock()
        for acceptedFile in acceptedFiles where !createdFiles.contains(where: { $0.path == acceptedFile.path }) {
            createdFiles.append(acceptedFile)
        }
        if createdFiles.count > Self.maximumRememberedFiles {
            createdFiles.removeFirst(createdFiles.count - Self.maximumRememberedFiles)
        }
        lock.unlock()
    }

    /// A file a person would call "the file the step made": not inside
    /// Library, not hidden, not a temporary or partial download.
    static func isWorthNoticing(filePath: String, tasksFolderPath: String) -> Bool {
        if filePath.hasPrefix(tasksFolderPath) { return false }
        let pathComponents = filePath.split(separator: "/").map(String.init)
        if pathComponents.contains("Library") { return false }
        if pathComponents.contains(where: { $0.hasPrefix(".") }) { return false }
        let fileName = pathComponents.last ?? ""
        let lowercasedExtension = (fileName as NSString).pathExtension.lowercased()
        let temporaryExtensions: Set<String> = ["tmp", "part", "crdownload", "download", "swp", "lock", "sb"]
        if temporaryExtensions.contains(lowercasedExtension) { return false }
        if fileName.hasPrefix("~$") { return false }
        return !fileName.isEmpty
    }
}

// MARK: - Reading Text On Screen

nonisolated enum ScreenTextReader {

    /// Every line of text Vision reads in `image`, which shows
    /// `imageAreaOnScreen` (Core Graphics global coordinates). `isAccurate`
    /// is slower and better for small pictures; the fast level is enough
    /// for checking whether words are on screen while guiding.
    static func textLines(in image: CGImage, showingAreaOnScreen imageAreaOnScreen: CGRect, isAccurate: Bool) -> [ScreenTextLine] {
        let textRecognitionRequest = VNRecognizeTextRequest()
        textRecognitionRequest.recognitionLevel = isAccurate ? .accurate : .fast
        // Control names are often not dictionary words.
        textRecognitionRequest.usesLanguageCorrection = false
        let imageRequestHandler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try imageRequestHandler.perform([textRecognitionRequest])
        } catch {
            print("⚠️ Skills: reading text on screen failed: \(error.localizedDescription)")
            return []
        }
        return (textRecognitionRequest.results ?? []).compactMap { textObservation in
            guard let recognizedText = textObservation.topCandidates(1).first else { return nil }
            let normalizedBox = textObservation.boundingBox
            // Vision boxes are normalized with a bottom-left origin.
            return ScreenTextLine(
                text: recognizedText.string,
                frameOnScreen: CGRect(
                    x: imageAreaOnScreen.minX + normalizedBox.minX * imageAreaOnScreen.width,
                    y: imageAreaOnScreen.minY + (1 - normalizedBox.maxY) * imageAreaOnScreen.height,
                    width: normalizedBox.width * imageAreaOnScreen.width,
                    height: normalizedBox.height * imageAreaOnScreen.height
                )
            )
        }
    }
}

/// A picture handed to a background task. CGImage is immutable, so
/// reading it from another thread is safe.
nonisolated struct SkillPictureBox: @unchecked Sendable {
    let image: CGImage
}

// MARK: - What A Step Changed

nonisolated enum StepChangeMeasurer {

    /// Pictures are compared at one pixel per this many points: enough to
    /// see a dialog, a new row or a changed value, cheap to compare.
    static let comparisonPointsPerPixel: CGFloat = 3

    /// What changed between two pictures of the same area of the screen
    /// (taken before and after a step), with the text that appeared and
    /// went away in the changed part. `areaOnScreen` is the area both
    /// pictures show; `windowOrigin` turns it into window coordinates.
    static func observedChange(
        before pictureBefore: SkillPictureBox,
        after pictureAfter: SkillPictureBox,
        areaOnScreen: CGRect,
        windowOriginOnScreen: CGPoint,
        createdFileNames: [String]
    ) -> StepObservedChange {
        var observedChange = StepObservedChange(createdFileNames: createdFileNames)
        let comparisonWidth = Int(areaOnScreen.width / comparisonPointsPerPixel)
        let comparisonHeight = Int(areaOnScreen.height / comparisonPointsPerPixel)
        guard comparisonWidth > 4, comparisonHeight > 4,
              let grayBefore = GrayscalePixelBuffer.make(from: pictureBefore.image, width: comparisonWidth, height: comparisonHeight),
              let grayAfter = GrayscalePixelBuffer.make(from: pictureAfter.image, width: comparisonWidth, height: comparisonHeight),
              let changedAreaInPixels = ChangedAreaFinder.changedArea(before: grayBefore, after: grayAfter) else {
            return observedChange
        }

        let changedAreaInAreaPoints = CGRect(
            x: changedAreaInPixels.minX * comparisonPointsPerPixel,
            y: changedAreaInPixels.minY * comparisonPointsPerPixel,
            width: changedAreaInPixels.width * comparisonPointsPerPixel,
            height: changedAreaInPixels.height * comparisonPointsPerPixel
        )
        let changedAreaOnScreen = changedAreaInAreaPoints
            .offsetBy(dx: areaOnScreen.minX, dy: areaOnScreen.minY)
            .insetBy(dx: -8, dy: -8)
            .intersection(areaOnScreen)
        guard !changedAreaOnScreen.isNull, changedAreaOnScreen.width > 2, changedAreaOnScreen.height > 2 else {
            return observedChange
        }
        observedChange.changedAreaInWindow = changedAreaOnScreen.offsetBy(dx: -windowOriginOnScreen.x, dy: -windowOriginOnScreen.y)

        // Read only the changed part, in both pictures.
        let linesBefore = textLines(in: pictureBefore.image, part: changedAreaOnScreen, ofAreaOnScreen: areaOnScreen)
        let linesAfter = textLines(in: pictureAfter.image, part: changedAreaOnScreen, ofAreaOnScreen: areaOnScreen)
        let lineDifference = TextLineDifference.appearedAndGoneLines(before: linesBefore, after: linesAfter)
        observedChange.appearedTextLines = lineDifference.appeared
        observedChange.disappearedTextLines = lineDifference.gone
        return observedChange
    }

    private static func textLines(in picture: CGImage, part partOnScreen: CGRect, ofAreaOnScreen areaOnScreen: CGRect) -> [String] {
        let pixelsPerPointHorizontally = CGFloat(picture.width) / max(1, areaOnScreen.width)
        let pixelsPerPointVertically = CGFloat(picture.height) / max(1, areaOnScreen.height)
        let partInPixels = CGRect(
            x: (partOnScreen.minX - areaOnScreen.minX) * pixelsPerPointHorizontally,
            y: (partOnScreen.minY - areaOnScreen.minY) * pixelsPerPointVertically,
            width: partOnScreen.width * pixelsPerPointHorizontally,
            height: partOnScreen.height * pixelsPerPointVertically
        ).integral
        guard let partPicture = picture.cropping(to: partInPixels) else { return [] }
        return ScreenTextReader.textLines(in: partPicture, showingAreaOnScreen: partOnScreen, isAccurate: true).map(\.text)
    }
}

// MARK: - Menu Bar Menus

nonisolated enum MenuBarItemLocator {

    private static let messagingTimeoutInSeconds: Float = 0.25

    /// The menu bar item with this title in the app ("File"), Core
    /// Graphics coordinates; nil when there is none.
    static func menuBarItemFrame(titled menuTitle: String, inApplicationWithProcessIdentifier processIdentifier: pid_t) -> CGRect? {
        let applicationElement = AXUIElementCreateApplication(processIdentifier)
        AXUIElementSetMessagingTimeout(applicationElement, messagingTimeoutInSeconds)
        var menuBarValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(applicationElement, kAXMenuBarAttribute as CFString, &menuBarValue) == .success,
              let menuBarValue, CFGetTypeID(menuBarValue) == AXUIElementGetTypeID() else { return nil }
        let menuBarElement = menuBarValue as! AXUIElement
        let wantedTitle = ReplayTargetScoring.normalizedName(menuTitle)
        for menuBarItemElement in AccessibilityElementReading.children(of: menuBarElement) {
            AXUIElementSetMessagingTimeout(menuBarItemElement, messagingTimeoutInSeconds)
            guard ReplayTargetScoring.normalizedName(AccessibilityElementReading.stringAttribute(kAXTitleAttribute, of: menuBarItemElement)) == wantedTitle else { continue }
            return AccessibilityElementReading.frameInCoreGraphicsCoordinates(of: menuBarItemElement)
        }
        return nil
    }

    /// Is a menu of this app's menu bar open right now?
    static func isAnyMenuBarMenuOpen(inApplicationWithProcessIdentifier processIdentifier: pid_t) -> Bool {
        let applicationElement = AXUIElementCreateApplication(processIdentifier)
        AXUIElementSetMessagingTimeout(applicationElement, messagingTimeoutInSeconds)
        var menuBarValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(applicationElement, kAXMenuBarAttribute as CFString, &menuBarValue) == .success,
              let menuBarValue, CFGetTypeID(menuBarValue) == AXUIElementGetTypeID() else { return false }
        let menuBarElement = menuBarValue as! AXUIElement
        for menuBarItemElement in AccessibilityElementReading.children(of: menuBarElement) {
            var selectedValue: CFTypeRef?
            if AXUIElementCopyAttributeValue(menuBarItemElement, kAXSelectedAttribute as CFString, &selectedValue) == .success,
               (selectedValue as? Bool) == true {
                return true
            }
        }
        return false
    }
}

// MARK: - "Look For This" Card

@MainActor
final class SkillReferencePictureState: ObservableObject {
    @Published var picture: NSImage?
    @Published var caption: String = "Look for this"
}

/// While guiding a skill, a small card near the bottom of the screen
/// shows the recorded picture of the control ("look for this") whenever
/// Clicky found it by looking at the screen or asked the model, so the
/// person can check the ring against what they did last time. It never
/// takes clicks or focus.
@MainActor
final class SkillReferencePicturePanelManager {
    private let pictureState = SkillReferencePictureState()
    private var picturePanel: NSPanel?

    static let cardWidth: CGFloat = 240

    func showPicture(_ pictureImage: CGImage, caption: String, onScreenContaining pointInAppKitCoordinates: CGPoint?) {
        pictureState.picture = NSImage(cgImage: pictureImage, size: NSSize(width: pictureImage.width, height: pictureImage.height))
        pictureState.caption = caption
        let picturePanel = makePanelIfNeeded()

        let pictureAspectRatio = CGFloat(pictureImage.height) / max(1, CGFloat(pictureImage.width))
        let cardHeight = Self.cardWidth * pictureAspectRatio + 40
        let screen = pointInAppKitCoordinates.flatMap { point in NSScreen.screens.first(where: { $0.frame.contains(point) }) }
            ?? NSScreen.main
        let visibleFrame = screen?.visibleFrame ?? .zero
        // Bottom-left corner, clear of the sent-images strip in the middle.
        let panelFrame = CGRect(
            x: visibleFrame.minX + 20,
            y: visibleFrame.minY + 20,
            width: Self.cardWidth + 20,
            height: cardHeight
        )
        picturePanel.setFrame(panelFrame, display: true)
        picturePanel.orderFrontRegardless()
    }

    func hide() {
        picturePanel?.orderOut(nil)
        pictureState.picture = nil
    }

    private func makePanelIfNeeded() -> NSPanel {
        if let picturePanel { return picturePanel }
        let createdPanel = NSPanel(
            contentRect: CGRect(x: 0, y: 0, width: Self.cardWidth + 20, height: 180),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        createdPanel.isFloatingPanel = true
        createdPanel.level = .floating
        createdPanel.backgroundColor = .clear
        createdPanel.isOpaque = false
        createdPanel.hasShadow = false
        createdPanel.ignoresMouseEvents = true
        createdPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        createdPanel.contentView = NSHostingView(rootView: SkillReferencePictureCard(pictureState: pictureState))
        picturePanel = createdPanel
        return createdPanel
    }
}

private struct SkillReferencePictureCard: View {
    @ObservedObject var pictureState: SkillReferencePictureState

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(pictureState.caption)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundColor(Color(red: 0.12, green: 0.13, blue: 0.16))
            if let picture = pictureState.picture {
                Image(nsImage: picture)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(Color(red: 0.2, green: 0.5, blue: 1.0), lineWidth: 2)
                    )
            }
        }
        .padding(10)
        .frame(width: SkillReferencePicturePanelManager.cardWidth, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.white.opacity(0.96))
                .shadow(color: Color.black.opacity(0.18), radius: 8, x: 0, y: 3)
        )
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
    }
}
