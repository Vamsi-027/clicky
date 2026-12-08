//
//  SensitiveScreenAreaDetectorTests.swift
//  leanring-buddyTests
//
//  Checks the auto-hide pattern checks with plain strings (no Vision), the
//  window-covering geometry, and how found areas land in a sent image.
//

import CoreGraphics
import Testing
@testable import leanring_buddy

@MainActor
struct SensitiveScreenAreaDetectorTests {

    private func coveredTexts(in textLine: String) -> [String] {
        SensitiveTextFinder.findSensitiveText(in: textLine).map { sensitiveTextMatch in
            String(textLine[sensitiveTextMatch.matchedRange])
        }
    }

    private func coveredKinds(in textLine: String) -> [SensitiveScreenAreaKind] {
        SensitiveTextFinder.findSensitiveText(in: textLine).map(\.kind)
    }

    // MARK: Text

    @Test func cardNumberPassingLuhnIsCovered() {
        #expect(coveredTexts(in: "Card 4242 4242 4242 4242 exp 12/28") == ["4242 4242 4242 4242"])
        #expect(coveredKinds(in: "4242-4242-4242-4242") == [.paymentCardNumber])
    }

    @Test func digitRunFailingLuhnIsLeftAlone() {
        #expect(coveredTexts(in: "Order 4242 4242 4242 4241").isEmpty)
        #expect(coveredTexts(in: "Call 312-555-0199").isEmpty)
    }

    @Test func luhnCheckMatchesKnownNumbers() {
        #expect(SensitiveTextFinder.passesLuhnCheck("4242424242424242"))
        #expect(SensitiveTextFinder.passesLuhnCheck("378282246310005"))
        #expect(!SensitiveTextFinder.passesLuhnCheck("1234567890123"))
    }

    @Test func socialSecurityNumberIsCovered() {
        #expect(coveredTexts(in: "SSN: 123-45-6789") == ["123-45-6789"])
    }

    @Test func validIBANIsCoveredAndInvalidOneIsNot() {
        #expect(coveredTexts(in: "IBAN: GB82 WEST 1234 5698 7654 32 thanks") == ["GB82 WEST 1234 5698 7654 32"])
        #expect(SensitiveTextFinder.isValidInternationalBankAccountNumber("DE89 3704 0044 0532 0130 00"))
        #expect(!SensitiveTextFinder.isValidInternationalBankAccountNumber("GB83 WEST 1234 5698 7654 32"))
    }

    @Test func knownKeyFormatsAreCovered() {
        #expect(coveredTexts(in: "OPENAI_API_KEY=sk-proj-abcdefghijklmnopqrstuvwxyz123456") == ["sk-proj-abcdefghijklmnopqrstuvwxyz123456"])
        #expect(coveredTexts(in: "aws key AKIAIOSFODNN7EXAMPLE here") == ["AKIAIOSFODNN7EXAMPLE"])
        #expect(coveredKinds(in: "token ghp_abcdefghijklmnopqrstuvwxyz0123456789").contains(.secretKeyOrToken))
    }

    @Test func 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() {
        #expect(coveredTexts(in: "password: \"hunter22\"") == ["hunter22"])
        // Too short to be worth covering.
        #expect(coveredTexts(in: "password: hunter2").isEmpty)
    }

    @Test func oneTimeCodeNeedsAContextWord() {
        #expect(coveredTexts(in: "Your verification code is 482913") == ["482913"])
        #expect(coveredKinds(in: "Your verification code is 482 913") == [.oneTimeCode])
        #expect(coveredTexts(in: "Revenue 482913 this quarter").isEmpty)
        #expect(coveredTexts(in: "Error code 404").isEmpty)
    }

    @Test func plainTextIsLeftAlone() {
        #expect(coveredTexts(in: "Build succeeded in 12.4 seconds").isEmpty)
        #expect(coveredTexts(in: "someone@example.com, (312) 555-0199").isEmpty)
    }

    // MARK: Values Next To Labels

    private func textLine(_ text: String, x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat = 16) -> RecognizedTextLine {
        RecognizedTextLine(text: text, frameInDisplayPointsTopLeftOrigin: CGRect(x: x, y: y, width: width, height: height))
    }

    @Test func revealedPasswordRightOfLabelIsCovered() {
        let recognizedTextLines = [
            textLine("Username", x: 100, y: 100, width: 70),
            textLine("alex.sample", x: 300, y: 100, width: 90),
            textLine("Password", x: 100, y: 140, width: 70),
            textLine("Tr0ub4dor&3xample", x: 300, y: 140, width: 140),
            textLine("Copy", x: 460, y: 140, width: 35)
        ]

        #expect(SecretLabelLayoutFinder.indicesOfValuesNextToSecretLabels(in: recognizedTextLines) == [3])
    }

    @Test func revealedPasswordUnderLabelIsCovered() {
        let recognizedTextLines = [
            textLine("Password", x: 100, y: 100, width: 70, height: 14),
            textLine("Show", x: 400, y: 120, width: 35),
            textLine("correct-horse-battery", x: 102, y: 122, width: 170),
            textLine("Website", x: 100, y: 170, width: 60, height: 14)
        ]

        #expect(SecretLabelLayoutFinder.indicesOfValuesNextToSecretLabels(in: recognizedTextLines) == [2])
    }

    @Test func labelsAndButtonsAreNotTakenForSecrets() {
        #expect(SecretLabelLayoutFinder.isSecretLabel("API Key:"))
        #expect(SecretLabelLayoutFinder.isSecretLabel("Wi-Fi Password"))
        #expect(!SecretLabelLayoutFinder.isSecretLabel("Password Strength"))
        #expect(!SecretLabelLayoutFinder.couldBeSecretValue("Forgot password?"))
        #expect(!SecretLabelLayoutFinder.couldBeSecretValue("Show"))
        #expect(!SecretLabelLayoutFinder.couldBeSecretValue("This is a long sentence of normal text"))
    }

    @Test func farAwayTextIsLeftAlone() {
        let recognizedTextLines = [
            textLine("Password", x: 100, y: 100, width: 70),
            textLine("SomethingElse123", x: 100, y: 400, width: 140)
        ]

        #expect(SecretLabelLayoutFinder.indicesOfValuesNextToSecretLabels(in: recognizedTextLines).isEmpty)
    }

    // MARK: Windows

    @Test func webPasswordManagerTabsAreRecognized() {
        #expect(SensitiveWindowFinder.isWebPasswordManagerWindowTitle("Zoho Vault - Passwords"))
        #expect(SensitiveWindowFinder.isWebPasswordManagerWindowTitle("Bitwarden Web vault"))
        #expect(!SensitiveWindowFinder.isWebPasswordManagerWindowTitle("Inbox - Gmail"))
    }

    @Test func passwordManagerNamesAreRecognized() {
        #expect(SensitiveWindowFinder.isPasswordManagerApplicationName("1Password 8"))
        #expect(SensitiveWindowFinder.isPasswordManagerApplicationName("Bitwarden"))
        #expect(SensitiveWindowFinder.isPasswordManagerApplicationName("Passwords"))
        #expect(!SensitiveWindowFinder.isPasswordManagerApplicationName("Passwords Generator Pro"))
        #expect(!SensitiveWindowFinder.isPasswordManagerApplicationName("Xcode"))
    }

    @Test func windowPartBehindAnotherWindowIsNotCovered() {
        let passwordManagerFrame = CGRect(x: 0, y: 0, width: 400, height: 300)
        // A window in front covering the right half.
        let frontWindowFrame = CGRect(x: 200, y: -50, width: 500, height: 500)

        let visibleParts = SensitiveWindowFinder.visibleParts(
            of: passwordManagerFrame,
            belowWindowFrames: [frontWindowFrame]
        )

        #expect(visibleParts == [CGRect(x: 0, y: 0, width: 200, height: 300)])
    }

    @Test func fullyCoveredWindowHasNoVisibleParts() {
        let visibleParts = SensitiveWindowFinder.visibleParts(
            of: CGRect(x: 100, y: 100, width: 100, height: 100),
            belowWindowFrames: [CGRect(x: 0, y: 0, width: 500, height: 500)]
        )

        #expect(visibleParts.isEmpty)
    }

    @Test func cutInTheMiddleLeavesFourPiecesWithTheSameArea() {
        let remainingPieces = SensitiveWindowFinder.subtracting(
            CGRect(x: 40, y: 40, width: 20, height: 20),
            from: CGRect(x: 0, y: 0, width: 100, height: 100)
        )
        let remainingArea = remainingPieces.reduce(0) { areaSoFar, remainingPiece in
            areaSoFar + remainingPiece.width * remainingPiece.height
        }

        #expect(remainingPieces.count == 4)
        #expect(remainingArea == 100 * 100 - 20 * 20)
    }

    // MARK: Placing Areas In Sent Images

    @Test func areaIsPlacedInsideAWindowCrop() {
        let windowRegion = CGRect(x: 100, y: 100, width: 400, height: 200)
        let cardNumberArea = CGRect(x: 200, y: 150, width: 100, height: 20)

        let normalizedArea = SensitiveScreenAreaHiding.normalizedArea(
            of: cardNumberArea,
            withinSourceRegionInDisplayPoints: windowRegion
        )

        #expect(normalizedArea == CGRect(x: 0.25, y: 0.25, width: 0.25, height: 0.1))
    }

    @Test func areaOutsideTheImageIsSkipped() {
        let normalizedArea = SensitiveScreenAreaHiding.normalizedArea(
            of: CGRect(x: 0, y: 0, width: 50, height: 50),
            withinSourceRegionInDisplayPoints: CGRect(x: 100, y: 100, width: 400, height: 200)
        )

        #expect(normalizedArea == nil)
    }

    @Test func automaticBoxesCanBeUncoveredByTheUser() {
        var imageEdits = SentScreenImageEdits()
        imageEdits.automaticallyHiddenAreasInNormalizedImageCoordinates = [CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.05)]

        #expect(imageEdits.areasCoveredByBoxesInNormalizedImageCoordinates.count == 1)
        #expect(imageEdits.hasAnyEdits)
        #expect(!imageEdits.hasUserMadeEdits)

        imageEdits.isShowingAutomaticallyHiddenAreas = true

        #expect(imageEdits.areasCoveredByBoxesInNormalizedImageCoordinates.isEmpty)
        #expect(imageEdits.hasUserMadeEdits)
        #expect(imageEdits.automaticallyHiddenAreaCountStillCovered == 0)
    }
}
