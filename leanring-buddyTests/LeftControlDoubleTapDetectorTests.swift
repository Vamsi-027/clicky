//
//  LeftControlDoubleTapDetectorTests.swift
//  leanring-buddyTests
//
//  Checks that only two quick taps of the left Control key, alone, open the
//  menu bar panel for typing, and that ordinary shortcuts never do.
//

import CoreGraphics
import Foundation
import Testing
@testable import leanring_buddy

@MainActor
struct LeftControlDoubleTapDetectorTests {
    private let leftControlKeyCode = LeftControlDoubleTapDetector.leftControlKeyCode
    private let startDate = Date(timeIntervalSinceReferenceDate: 1_000)

    /// Feeds one left Control press and release, `pressSeconds` after the
    /// start, held for `heldSeconds`. Returns whether the release completed
    /// a double tap.
    private func tapLeftControl(
        _ leftControlDoubleTapDetector: inout LeftControlDoubleTapDetector,
        pressSeconds: TimeInterval,
        heldSeconds: TimeInterval = 0.1
    ) -> Bool {
        _ = leftControlDoubleTapDetector.handleKeyboardEvent(
            isModifierChange: true,
            keyCode: leftControlKeyCode,
            modifierFlags: .maskControl,
            eventDate: startDate.addingTimeInterval(pressSeconds)
        )
        return leftControlDoubleTapDetector.handleKeyboardEvent(
            isModifierChange: true,
            keyCode: leftControlKeyCode,
            modifierFlags: [],
            eventDate: startDate.addingTimeInterval(pressSeconds + heldSeconds)
        )
    }

    @Test func twoQuickTapsAreADoubleTap() {
        var leftControlDoubleTapDetector = LeftControlDoubleTapDetector()
        #expect(!tapLeftControl(&leftControlDoubleTapDetector, pressSeconds: 0))
        #expect(tapLeftControl(&leftControlDoubleTapDetector, pressSeconds: 0.3))
    }

    @Test func tapsTooFarApartAreNot() {
        var leftControlDoubleTapDetector = LeftControlDoubleTapDetector()
        #expect(!tapLeftControl(&leftControlDoubleTapDetector, pressSeconds: 0))
        #expect(!tapLeftControl(&leftControlDoubleTapDetector, pressSeconds: 1.0))
        // That late tap counts as a new first tap.
        #expect(tapLeftControl(&leftControlDoubleTapDetector, pressSeconds: 1.3))
    }

    @Test func holdingControlIsNotATap() {
        var leftControlDoubleTapDetector = LeftControlDoubleTapDetector()
        #expect(!tapLeftControl(&leftControlDoubleTapDetector, pressSeconds: 0))
        #expect(!tapLeftControl(&leftControlDoubleTapDetector, pressSeconds: 0.3, heldSeconds: 0.8))
    }

    @Test func aKeyBetweenTapsStartsOver() {
        var leftControlDoubleTapDetector = LeftControlDoubleTapDetector()
        #expect(!tapLeftControl(&leftControlDoubleTapDetector, pressSeconds: 0))
        // Control+C style: a key goes down in between.
        _ = leftControlDoubleTapDetector.handleKeyboardEvent(
            isModifierChange: false,
            keyCode: 8,
            modifierFlags: .maskControl,
            eventDate: startDate.addingTimeInterval(0.15)
        )
        #expect(!tapLeftControl(&leftControlDoubleTapDetector, pressSeconds: 0.2))
    }

    @Test func controlWithOptionHeldIsNotATap() {
        var leftControlDoubleTapDetector = LeftControlDoubleTapDetector()
        // Push-to-talk: Option is held while Control goes down and up.
        for pressSeconds in [0.0, 0.3] {
            _ = leftControlDoubleTapDetector.handleKeyboardEvent(
                isModifierChange: true,
                keyCode: leftControlKeyCode,
                modifierFlags: [.maskControl, .maskAlternate],
                eventDate: startDate.addingTimeInterval(pressSeconds)
            )
            let completedDoubleTap = leftControlDoubleTapDetector.handleKeyboardEvent(
                isModifierChange: true,
                keyCode: leftControlKeyCode,
                modifierFlags: .maskAlternate,
                eventDate: startDate.addingTimeInterval(pressSeconds + 0.1)
            )
            #expect(!completedDoubleTap)
        }
    }

    @Test func rightControlDoesNotCount() {
        var leftControlDoubleTapDetector = LeftControlDoubleTapDetector()
        for pressSeconds in [0.0, 0.3] {
            _ = leftControlDoubleTapDetector.handleKeyboardEvent(
                isModifierChange: true,
                keyCode: 62,
                modifierFlags: .maskControl,
                eventDate: startDate.addingTimeInterval(pressSeconds)
            )
            let completedDoubleTap = leftControlDoubleTapDetector.handleKeyboardEvent(
                isModifierChange: true,
                keyCode: 62,
                modifierFlags: [],
                eventDate: startDate.addingTimeInterval(pressSeconds + 0.1)
            )
            #expect(!completedDoubleTap)
        }
    }
}
