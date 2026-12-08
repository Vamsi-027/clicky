//
//  ScreenCaptureExclusionTests.swift
//  leanring-buddyTests
//
//  Checks auto-hide layers 1 and 2 without talking to other apps: the
//  "Never send" list matching, which windows are left out of the capture,
//  and which Accessibility elements get covered (made-up elements).
//

import CoreGraphics
import Foundation
import Testing
@testable import leanring_buddy

@MainActor
struct ScreenCaptureExclusionTests {

    private func windowCandidate(
        applicationName: String,
        bundleIdentifier: String,
        windowTitle: String = ""
    ) -> CaptureExclusionWindowCandidate {
        CaptureExclusionWindowCandidate(
            windowNumber: 42,
            owningProcessIdentifier: 1234,
            owningApplicationName: applicationName,
            owningApplicationBundleIdentifier: bundleIdentifier,
            windowTitle: windowTitle,
            frameInCoreGraphicsCoordinates: CGRect(x: 0, y: 0, width: 800, height: 600)
        )
    }

    private func reasonToLeaveOut(
        _ windowCandidate: CaptureExclusionWindowCandidate,
        tabAddress: String? = nil,
        neverSendEntries: [String] = NeverSendList.defaultEntries
    ) -> String? {
        ScreenCaptureExclusion.reasonToLeaveOut(
            windowCandidate,
            isBrowserWindow: ScreenCaptureExclusion.browserBundleIdentifiers.contains(windowCandidate.owningApplicationBundleIdentifier),
            tabAddress: tabAddress.flatMap(URL.init(string:)),
            neverSendEntries: neverSendEntries
        )
    }

    // MARK: Never Send List

    @Test func typedWebsitesAreCleanedUp() {
        #expect(NeverSendList.normalizedEntry("https://www.Chase.com/") == "chase.com")
        #expect(NeverSendList.normalizedEntry("  lastpass.com/vault ") == "lastpass.com/vault")
        #expect(NeverSendList.normalizedEntry("1Password") == "1Password")
        #expect(NeverSendList.normalizedEntry("   ") == nil)
    }

    @Test func entriesAreSortedIntoAppsAndWebsites() {
        #expect(NeverSendList.isWebsiteEntry("chase.com"))
        #expect(!NeverSendList.isWebsiteEntry("Keychain Access"))
        #expect(!NeverSendList.isWebsiteEntry("Notes.app"))
    }

    @Test func websiteEntryMatchesSubdomainsAndPaths() {
        let secureChaseAddress = URL(string: "https://secure.chase.com/web/auth/dashboard")!
        #expect(NeverSendList.websiteEntry("chase.com", matchesAddress: secureChaseAddress))
        #expect(!NeverSendList.websiteEntry("chase.com", matchesAddress: URL(string: "https://notchase.com")!))
        #expect(NeverSendList.websiteEntry("lastpass.com/vault", matchesAddress: URL(string: "https://lastpass.com/vault/")!))
        #expect(!NeverSendList.websiteEntry("lastpass.com/vault", matchesAddress: URL(string: "https://lastpass.com/pricing")!))
    }

    @Test func appEntryMatchesExactNameOrBundleIdentifier() {
        #expect(NeverSendList.appEntry("passwords", matchesApplicationName: "Passwords", bundleIdentifier: "com.apple.Passwords"))
        #expect(!NeverSendList.appEntry("Passwords", matchesApplicationName: "My Passwords Notes", bundleIdentifier: "com.example.notes"))
        #expect(NeverSendList.appEntry("com.example.bank", matchesApplicationName: "Bank", bundleIdentifier: "com.example.bank"))
    }

    // MARK: Windows Left Out

    @Test func passwordManagerAppIsLeftOut() {
        #expect(reasonToLeaveOut(windowCandidate(applicationName: "1Password", bundleIdentifier: "com.1password.1password")) != nil)
        #expect(reasonToLeaveOut(windowCandidate(applicationName: "Keychain Access", bundleIdentifier: "com.apple.keychainaccess")) != nil)
    }

    @Test func ordinaryAppIsCaptured() {
        #expect(reasonToLeaveOut(windowCandidate(applicationName: "Xcode", bundleIdentifier: "com.apple.dt.Xcode", windowTitle: "Password.swift")) == nil)
    }

    @Test func browserTabOnListedSiteIsLeftOut() {
        let chromeWindow = windowCandidate(applicationName: "Google Chrome", bundleIdentifier: "com.google.Chrome", windowTitle: "Passwords")
        #expect(reasonToLeaveOut(chromeWindow, tabAddress: "https://vault.zoho.com/app#/unlock") != nil)
        #expect(reasonToLeaveOut(chromeWindow, tabAddress: "https://www.chase.com/") != nil)
        #expect(reasonToLeaveOut(chromeWindow, tabAddress: "https://en.wikipedia.org/wiki/Muscle") == nil)
    }

    @Test func removedSiteIsCapturedAgain() {
        let safariWindow = windowCandidate(applicationName: "Safari", bundleIdentifier: "com.apple.Safari")
        let listWithoutChase = NeverSendList.defaultEntries.filter { $0 != "chase.com" }
        #expect(reasonToLeaveOut(safariWindow, tabAddress: "https://www.chase.com/", neverSendEntries: listWithoutChase) == nil)
    }

    @Test func webVaultTitleIsLeftOutWhenAddressIsUnknown() {
        let firefoxWindow = windowCandidate(applicationName: "Firefox", bundleIdentifier: "org.mozilla.firefox", windowTitle: "Zoho Vault - Passwords")
        #expect(reasonToLeaveOut(firefoxWindow) != nil)
    }

    @Test func privateBrowsingWindowIsLeftOut() {
        let firefoxPrivateWindow = windowCandidate(applicationName: "Firefox", bundleIdentifier: "org.mozilla.firefox", windowTitle: "News — Private Browsing")
        #expect(reasonToLeaveOut(firefoxPrivateWindow) != nil)
        let edgePrivateWindow = windowCandidate(applicationName: "Microsoft Edge", bundleIdentifier: "com.microsoft.edgemac", windowTitle: "[InPrivate] New tab")
        #expect(reasonToLeaveOut(edgePrivateWindow) != nil)
        // A note titled "incognito" in a non-browser app is not a private window.
        #expect(reasonToLeaveOut(windowCandidate(applicationName: "Notes", bundleIdentifier: "com.apple.Notes", windowTitle: "Incognito ideas")) == nil)
    }

    @Test func addressBarTextBecomesAnAddress() {
        #expect(BrowserTabAddressReader.address(fromAddressBarText: "chase.com/accounts")?.host == "chase.com")
        #expect(BrowserTabAddressReader.address(fromAddressBarText: "https://vault.zoho.com/")?.host == "vault.zoho.com")
        #expect(BrowserTabAddressReader.address(fromAddressBarText: "how to reset my password") == nil)
    }

    @Test func accessibilityWindowIsMatchedByFrame() {
        let windowFrames: [CGWindowID: CGRect] = [
            7: CGRect(x: 0, y: 25, width: 1200, height: 800),
            9: CGRect(x: 300, y: 100, width: 600, height: 400)
        ]
        #expect(AccessibilityElementReading.windowNumber(matching: CGRect(x: 301, y: 100, width: 600, height: 399), in: windowFrames) == 9)
        #expect(AccessibilityElementReading.windowNumber(matching: CGRect(x: 50, y: 50, width: 600, height: 400), in: windowFrames) == nil)
    }

    // MARK: Accessibility Fields

    private func textElement(
        role: String = "AXStaticText",
        isSecureTextField: Bool = false,
        valueText: String,
        ownLabelText: String = "",
        frame: CGRect
    ) -> AccessibilityTextElement {
        AccessibilityTextElement(
            role: role,
            isSecureTextField: isSecureTextField,
            valueText: valueText,
            ownLabelText: ownLabelText,
            frameInCoreGraphicsCoordinates: frame
        )
    }

    @Test func passwordBoxIsCovered() {
        let passwordBox = textElement(role: "AXTextField", isSecureTextField: true, valueText: "", frame: CGRect(x: 100, y: 100, width: 200, height: 24))
        let coveredFrames = SensitiveAccessibilityFieldFinder.sensitiveFrames(in: [passwordBox])
        #expect(coveredFrames.map(\.kind) == [.passwordField])
    }

    @Test func revealedPasswordInLabeledFieldIsCovered() {
        let revealedPasswordField = textElement(role: "AXTextField", valueText: "Tr0ub4dor&3", ownLabelText: "Password", frame: CGRect(x: 100, y: 100, width: 200, height: 24))
        let coveredFrames = SensitiveAccessibilityFieldFinder.sensitiveFrames(in: [revealedPasswordField])
        #expect(coveredFrames.map(\.kind) == [.labeledSecretField])
    }

    @Test func revealedPasswordBesideLabelIsCovered() {
        // How a web vault shows a revealed password: a "Password" label and
        // the value as separate pieces of text on the same row.
        let passwordLabel = textElement(valueText: "Password", frame: CGRect(x: 100, y: 200, width: 70, height: 16))
        let revealedPassword = textElement(valueText: "Tr0ub4dor&3", frame: CGRect(x: 260, y: 200, width: 110, height: 16))
        let showButtonText = textElement(valueText: "Show", frame: CGRect(x: 180, y: 200, width: 40, height: 16))
        let coveredFrames = SensitiveAccessibilityFieldFinder.sensitiveFrames(in: [passwordLabel, showButtonText, revealedPassword])
        #expect(coveredFrames.count == 1)
        #expect(coveredFrames.first?.frameInCoreGraphicsCoordinates == revealedPassword.frameInCoreGraphicsCoordinates)
    }

    @Test func keyInShortTextIsCovered() {
        let keyText = textElement(valueText: "sk-proj-abcdefghijklmnopqrstuvwx1234", frame: CGRect(x: 10, y: 10, width: 300, height: 16))
        #expect(SensitiveAccessibilityFieldFinder.sensitiveFrames(in: [keyText]).map(\.kind) == [.secretKeyOrToken])
    }

    @Test func ordinaryTextIsLeftAlone() {
        let headingText = textElement(valueText: "Forgot password?", frame: CGRect(x: 10, y: 10, width: 120, height: 16))
        let searchField = textElement(role: "AXTextField", valueText: "muscle anatomy", ownLabelText: "Search", frame: CGRect(x: 10, y: 40, width: 200, height: 24))
        #expect(SensitiveAccessibilityFieldFinder.sensitiveFrames(in: [headingText, searchField]).isEmpty)
    }

    @Test func secretFieldLabelsAreRecognized() {
        #expect(SensitiveAccessibilityFieldFinder.containsSecretFieldLabel("Enter your password"))
        #expect(SensitiveAccessibilityFieldFinder.containsSecretFieldLabel("API Key"))
        #expect(SensitiveAccessibilityFieldFinder.containsSecretFieldLabel("CVV"))
        #expect(!SensitiveAccessibilityFieldFinder.containsSecretFieldLabel("Email address"))
    }
}
