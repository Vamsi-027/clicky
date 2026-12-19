//
//  MicrophoneInputFormatCheckTests.swift
//  leanring-buddyTests
//
//  A microphone tap is only installed with a real format: AirPods at
//  24 kHz mono are fine, a missing microphone (0 Hz or 0 channels) is not.
//

import AVFoundation
import Testing
@testable import leanring_buddy

struct MicrophoneInputFormatCheckTests {

    @Test func airPodsAndBuiltInMicrophonesAreUsable() {
        #expect(MicrophoneInputFormatCheck.isUsable(sampleRate: 24_000, channelCount: 1))
        #expect(MicrophoneInputFormatCheck.isUsable(sampleRate: 48_000, channelCount: 1))
    }

    @Test func aMissingMicrophoneIsNotUsable() {
        #expect(!MicrophoneInputFormatCheck.isUsable(sampleRate: 0, channelCount: 1))
        #expect(!MicrophoneInputFormatCheck.isUsable(sampleRate: 48_000, channelCount: 0))
    }
}
