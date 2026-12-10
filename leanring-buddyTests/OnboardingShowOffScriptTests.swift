//
//  OnboardingShowOffScriptTests.swift
//  leanring-buddyTests
//
//  Checks the onboarding tour's built-in show-off drawing (played when the
//  model can't write one) and the check that decides whether a model reply
//  is a usable show-off.
//

import CoreGraphics
import Foundation
import Testing
@testable import leanring_buddy

@MainActor
struct OnboardingShowOffScriptTests {

    private func makeScreenCapture(widthInPixels: Int, heightInPixels: Int, widthInPoints: Int, heightInPoints: Int) -> CompanionScreenCapture {
        CompanionScreenCapture(
            imageData: Data(),
            label: "",
            isCursorScreen: true,
            displayWidthInPoints: widthInPoints,
            displayHeightInPoints: heightInPoints,
            displayFrame: CGRect(x: 0, y: 0, width: widthInPoints, height: heightInPoints),
            screenshotWidthInPixels: widthInPixels,
            screenshotHeightInPixels: heightInPixels
        )
    }

    /// The lines between the ```draw fence and the closing fence.
    private func blockLines(of drawingScript: String) -> [String] {
        drawingScript
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("```") }
    }

    @Test func builtInShowOffIsAUsableDrawing() {
        let screenCapture = makeScreenCapture(widthInPixels: 1024, heightInPixels: 640, widthInPoints: 1440, heightInPoints: 900)
        let builtInScript = CompanionManager.builtInOnboardingShowOffScript(for: screenCapture)
        #expect(CompanionManager.isUsableOnboardingShowOffScript(builtInScript))
    }

    @Test func everyBuiltInShowOffLineIsADrawingCall() {
        let screenCapture = makeScreenCapture(widthInPixels: 1024, heightInPixels: 640, widthInPoints: 1440, heightInPoints: 900)
        let builtInScript = CompanionManager.builtInOnboardingShowOffScript(for: screenCapture)

        let scriptLines = blockLines(of: builtInScript)
        #expect(scriptLines.count >= 10)
        for scriptLine in scriptLines {
            guard case .command = ScreenDrawingLineParser.parse(scriptLine) else {
                Issue.record("not a drawing call: \(scriptLine)")
                continue
            }
        }
    }

    @Test func builtInStickyNotesStayOnScreen() {
        // A small screen: the three notes in a row must still fit.
        let screenCapture = makeScreenCapture(widthInPixels: 1024, heightInPixels: 640, widthInPoints: 1280, heightInPoints: 800)
        let builtInScript = CompanionManager.builtInOnboardingShowOffScript(for: screenCapture)

        let stickyNoteLines = blockLines(of: builtInScript).filter { $0.hasPrefix("sticky(") }
        #expect(stickyNoteLines.count == 3)
        for stickyNoteLine in stickyNoteLines {
            guard case .command(.sticky(let x, let y, _), _) = ScreenDrawingLineParser.parse(stickyNoteLine) else {
                Issue.record("sticky line didn't parse: \(stickyNoteLine)")
                continue
            }
            #expect(x >= 0 && x < 1024)
            #expect(y >= 0 && y < 640)
        }
    }

    @Test func builtInShowOffWavesOnTheOtherDisplays() {
        let screenCapture = makeScreenCapture(widthInPixels: 1024, heightInPixels: 640, widthInPoints: 1440, heightInPoints: 900)
        let otherDisplayScreenCapture = CompanionScreenCapture(
            imageData: Data(),
            label: "",
            isCursorScreen: false,
            displayWidthInPoints: 1920,
            displayHeightInPoints: 1080,
            displayFrame: CGRect(x: 1440, y: 0, width: 1920, height: 1080),
            screenshotWidthInPixels: 1920,
            screenshotHeightInPixels: 1080
        )
        let builtInScript = CompanionManager.builtInOnboardingShowOffScript(
            for: screenCapture,
            otherDisplayScreenCaptures: [otherDisplayScreenCapture]
        )

        var markCountOnSecondDisplay = 0
        for scriptLine in blockLines(of: builtInScript) {
            guard case .command(_, let markOptions) = ScreenDrawingLineParser.parse(scriptLine) else {
                Issue.record("not a drawing call: \(scriptLine)")
                continue
            }
            if markOptions.screenNumber == 2 {
                markCountOnSecondDisplay += 1
            }
        }
        #expect(markCountOnSecondDisplay == 2)
    }

    @Test func everyOpeningLineIsADrawingCall() {
        let screenCapture = makeScreenCapture(widthInPixels: 1440, heightInPixels: 900, widthInPoints: 1440, heightInPoints: 900)
        let openingScript = CompanionManager.onboardingOpeningScript(for: screenCapture)

        let scriptLines = blockLines(of: openingScript)
        #expect(scriptLines.filter { $0.hasPrefix("trace(") }.count == 3)
        for scriptLine in scriptLines {
            guard case .command = ScreenDrawingLineParser.parse(scriptLine) else {
                Issue.record("not a drawing call: \(scriptLine)")
                continue
            }
        }
    }

    @Test func systemSettingsSwitchNamedAfterTheAppWins() {
        let switchFrame = SystemSettingsAppSwitchFinder.switchFrame(
            forAppNamed: "Clicky",
            appNameTextFrames: [],
            switchFramesWithNames: [
                (CGRect(x: 600, y: 200, width: 38, height: 22), "Zoom"),
                (CGRect(x: 600, y: 240, width: 38, height: 22), "Clicky")
            ]
        )
        #expect(switchFrame == CGRect(x: 600, y: 240, width: 38, height: 22))
    }

    @Test func systemSettingsSwitchOnTheAppsRowIsFound() {
        let switchFrame = SystemSettingsAppSwitchFinder.switchFrame(
            forAppNamed: "Clicky",
            appNameTextFrames: [CGRect(x: 300, y: 244, width: 50, height: 16)],
            switchFramesWithNames: [
                (CGRect(x: 600, y: 200, width: 38, height: 22), ""),
                (CGRect(x: 600, y: 241, width: 38, height: 22), ""),
                (CGRect(x: 100, y: 241, width: 38, height: 22), "")
            ]
        )
        #expect(switchFrame == CGRect(x: 600, y: 241, width: 38, height: 22))
    }

    @Test func plainReplyIsNotAUsableShowOff() {
        #expect(!CompanionManager.isUsableOnboardingShowOffScript("hi! i'm clicky, nice to meet you."))
    }

    @Test func drawingWithTooFewBeatsIsNotAUsableShowOff() {
        let shortDrawing = """
        ```draw
        say("hi there")
        ring(10, 10, 100, 20, "title")
        ```
        """
        #expect(!CompanionManager.isUsableOnboardingShowOffScript(shortDrawing))
    }
}
