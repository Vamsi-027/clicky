//
//  GlobalPushToTalkShortcutMonitor.swift
//  leanring-buddy
//
//  Captures push-to-talk keyboard shortcuts while makesomething is running in the
//  background. Uses a listen-only CGEvent tap so modifier-only shortcuts like
//  ctrl + option behave more like a real system-wide voice tool.
//

import AppKit
import Combine
import CoreGraphics
import Foundation

final class GlobalPushToTalkShortcutMonitor: ObservableObject {
    let shortcutTransitionPublisher = PassthroughSubject<BuddyPushToTalkShortcut.ShortcutTransition, Never>()
    /// Every modifier change and key press, for the dictation key (see
    /// DictationAnywhere.swift). Sent before the push-to-talk transition of
    /// the same event, so a dictation that turns out to be Control+Option
    /// is cancelled before push-to-talk starts.
    let dictationKeyboardEventPublisher = PassthroughSubject<DictationKeyboardEvent, Never>()
    /// Two quick taps of the left Control key alone open the menu bar panel
    /// for typing ("hold Control+Option to talk, double tap Control to type").
    let leftControlDoubleTapPublisher = PassthroughSubject<Void, Never>()
    private var leftControlDoubleTapDetector = LeftControlDoubleTapDetector()

    private var globalEventTap: CFMachPort?
    private var globalEventTapRunLoopSource: CFRunLoopSource?
    /// Mutated exclusively from the CGEvent tap callback, which runs on
    /// `CFRunLoopGetMain()` and therefore always executes on the main thread.
    /// Published so the overlay can hide immediately on key release without
    /// waiting for the async dictation state pipeline to catch up.
    @Published private(set) var isShortcutCurrentlyPressed = false

    deinit {
        stop()
    }

    func start() {
        // If the event tap is already running, don't restart it.
        // Restarting resets isShortcutCurrentlyPressed, which would kill
        // the waveform overlay mid-press when the permission poller calls
        // refreshAllPermissions → start() every few seconds.
        guard globalEventTap == nil else { return }

        let monitoredEventTypes: [CGEventType] = [.flagsChanged, .keyDown, .keyUp]
        let eventMask = monitoredEventTypes.reduce(CGEventMask(0)) { currentMask, eventType in
            currentMask | (CGEventMask(1) << eventType.rawValue)
        }

        let eventTapCallback: CGEventTapCallBack = { _, eventType, event, userInfo in
            guard let userInfo else {
                return Unmanaged.passUnretained(event)
            }

            let globalPushToTalkShortcutMonitor = Unmanaged<GlobalPushToTalkShortcutMonitor>
                .fromOpaque(userInfo)
                .takeUnretainedValue()

            return globalPushToTalkShortcutMonitor.handleGlobalEventTap(
                eventType: eventType,
                event: event
            )
        }

        guard let globalEventTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: eventMask,
            callback: eventTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            print("⚠️ Global push-to-talk: couldn't create CGEvent tap")
            return
        }

        guard let globalEventTapRunLoopSource = CFMachPortCreateRunLoopSource(
            kCFAllocatorDefault,
            globalEventTap,
            0
        ) else {
            CFMachPortInvalidate(globalEventTap)
            print("⚠️ Global push-to-talk: couldn't create event tap run loop source")
            return
        }

        self.globalEventTap = globalEventTap
        self.globalEventTapRunLoopSource = globalEventTapRunLoopSource

        CFRunLoopAddSource(CFRunLoopGetMain(), globalEventTapRunLoopSource, .commonModes)
        CGEvent.tapEnable(tap: globalEventTap, enable: true)
    }

    func stop() {
        isShortcutCurrentlyPressed = false

        if let globalEventTapRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), globalEventTapRunLoopSource, .commonModes)
            self.globalEventTapRunLoopSource = nil
        }

        if let globalEventTap {
            CFMachPortInvalidate(globalEventTap)
            self.globalEventTap = nil
        }
    }

    private func handleGlobalEventTap(
        eventType: CGEventType,
        event: CGEvent
    ) -> Unmanaged<CGEvent>? {
        if eventType == .tapDisabledByTimeout || eventType == .tapDisabledByUserInput {
            if let globalEventTap {
                CGEvent.tapEnable(tap: globalEventTap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        let eventKeyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))

        if eventType == .flagsChanged || eventType == .keyDown {
            dictationKeyboardEventPublisher.send(
                DictationKeyboardEvent(
                    kind: eventType == .flagsChanged ? .flagsChanged : .keyDown,
                    keyCode: eventKeyCode,
                    rawModifierFlags: event.flags.rawValue,
                    date: Date()
                )
            )
        }

        if leftControlDoubleTapDetector.handleKeyboardEvent(
            isModifierChange: eventType == .flagsChanged,
            keyCode: eventKeyCode,
            modifierFlags: event.flags,
            eventDate: Date()
        ) {
            leftControlDoubleTapPublisher.send(())
        }

        let shortcutTransition = BuddyPushToTalkShortcut.shortcutTransition(
            for: eventType,
            keyCode: eventKeyCode,
            modifierFlagsRawValue: event.flags.rawValue,
            wasShortcutPreviouslyPressed: isShortcutCurrentlyPressed
        )

        switch shortcutTransition {
        case .none:
            break
        case .pressed:
            isShortcutCurrentlyPressed = true
            shortcutTransitionPublisher.send(.pressed)
        case .released:
            isShortcutCurrentlyPressed = false
            shortcutTransitionPublisher.send(.released)
        }

        return Unmanaged.passUnretained(event)
    }
}

/// Tells a double tap of the left Control key, alone, from everything else.
/// Each tap is Control going down with no other modifier held and coming up
/// again within `longestTapDurationInSeconds`; the second tap must start
/// within `longestGapBetweenTapsInSeconds` of the first ending. Any other key
/// or modifier in between (Control+C, Control+Option to talk) starts over,
/// so ordinary shortcuts never open the panel.
struct LeftControlDoubleTapDetector {
    static let leftControlKeyCode: UInt16 = 59
    static let longestTapDurationInSeconds: TimeInterval = 0.3
    static let longestGapBetweenTapsInSeconds: TimeInterval = 0.4

    private var leftControlPressedDate: Date?
    private var firstTapEndedDate: Date?

    /// Returns true on the event that completes a double tap.
    mutating func handleKeyboardEvent(
        isModifierChange: Bool,
        keyCode: UInt16,
        modifierFlags: CGEventFlags,
        eventDate: Date
    ) -> Bool {
        let otherModifierFlags: CGEventFlags = [.maskAlternate, .maskCommand, .maskShift, .maskSecondaryFn]
        let isAnotherModifierHeld = !modifierFlags.intersection(otherModifierFlags).isEmpty

        guard isModifierChange, keyCode == Self.leftControlKeyCode, !isAnotherModifierHeld else {
            startOver()
            return false
        }

        let isControlDownNow = modifierFlags.contains(.maskControl)
        if isControlDownNow {
            if let firstTapEndedDate,
               eventDate.timeIntervalSince(firstTapEndedDate) > Self.longestGapBetweenTapsInSeconds {
                self.firstTapEndedDate = nil
            }
            leftControlPressedDate = eventDate
            return false
        }

        guard let leftControlPressedDate,
              eventDate.timeIntervalSince(leftControlPressedDate) <= Self.longestTapDurationInSeconds else {
            startOver()
            return false
        }
        self.leftControlPressedDate = nil

        if firstTapEndedDate != nil {
            firstTapEndedDate = nil
            return true
        }
        firstTapEndedDate = eventDate
        return false
    }

    private mutating func startOver() {
        leftControlPressedDate = nil
        firstTapEndedDate = nil
    }
}
