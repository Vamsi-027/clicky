//
//  ScreenCaptureExclusion.swift
//  leanring-buddy
//
//  Auto-hide, layer 1: some windows are left out of the screenshot itself,
//  so their pixels are never captured, not just covered afterwards.
//  ScreenCaptureKit can capture a display while skipping chosen windows
//  (the same way Clicky already skips its own overlay), so the capture
//  shows whatever is behind them.
//
//  Left out:
//  - Apps and websites on the "Never send these apps or sites" list,
//    which starts with password managers, Keychain Access, web password
//    vaults and the big US banks and payment sites, and can be edited in
//    the panel. A browser window is matched by the address of the tab it
//    shows, read through Accessibility (the same data VoiceOver reads),
//    and by its title for known web vaults when the address can't be read.
//  - Private browsing windows (found by their window title).
//
//  This runs whether or not "Hide secrets before sending" is on: the list
//  is the user's own choice. The left-out windows are still covered with a
//  box in the images (see ScreenContextSnapshot.leftOutWindowAreas) so the
//  model knows something is hidden there instead of seeing the desktop.
//

import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

// MARK: - Never Send List

/// The user's list of apps and websites that are never sent. An entry with
/// a dot and no spaces ("chase.com", "lastpass.com/vault") is a website;
/// anything else is an app name ("1Password", "Keychain Access") or a
/// bundle identifier.
nonisolated enum NeverSendList {

    static let userDefaultsKey = "neverSendAppsAndSites"

    /// What the list starts with. The user can remove any of these.
    static let defaultEntries: [String] = [
        // Password manager apps.
        "1Password", "1Password 7", "Bitwarden", "Keychain Access", "Passwords",
        "Dashlane", "LastPass", "KeePassXC", "KeePassium", "Enpass", "Proton Pass",
        "NordPass", "RoboForm", "Keeper Password Manager",
        // Web password vaults.
        "vault.zoho.com", "vault.zoho.eu", "vault.zoho.in", "vault.bitwarden.com",
        "vault.bitwarden.eu", "1password.com", "lastpass.com/vault", "app.dashlane.com",
        "keepersecurity.com/vault", "passwords.google.com", "pass.proton.me", "nordpass.com",
        // Banks, cards and payments (US).
        "chase.com", "bankofamerica.com", "wellsfargo.com", "citi.com", "capitalone.com",
        "usbank.com", "pnc.com", "truist.com", "ally.com", "sofi.com", "discover.com",
        "americanexpress.com", "schwab.com", "fidelity.com", "vanguard.com", "robinhood.com",
        "paypal.com", "venmo.com", "coinbase.com"
    ]

    static func isWebsiteEntry(_ entry: String) -> Bool {
        entry.contains(".") && !entry.contains(" ") && !entry.lowercased().hasSuffix(".app")
    }

    /// Cleans up what the user typed: "https://www.Chase.com/" becomes
    /// "chase.com"; app names keep their spelling. Nil for empty input.
    static func normalizedEntry(_ typedEntry: String) -> String? {
        var cleanedEntry = typedEntry.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedEntry.isEmpty else { return nil }
        guard isWebsiteEntry(cleanedEntry) else { return cleanedEntry }

        cleanedEntry = cleanedEntry.lowercased()
        for schemePrefix in ["https://", "http://"] where cleanedEntry.hasPrefix(schemePrefix) {
            cleanedEntry.removeFirst(schemePrefix.count)
        }
        if cleanedEntry.hasPrefix("www.") {
            cleanedEntry.removeFirst("www.".count)
        }
        while cleanedEntry.hasSuffix("/") {
            cleanedEntry.removeLast()
        }
        return cleanedEntry.isEmpty ? nil : cleanedEntry
    }

    /// A website entry matches its own host and every subdomain of it
    /// ("chase.com" matches "secure.chase.com"), and, when the entry has a
    /// path ("lastpass.com/vault"), only addresses under that path.
    static func websiteEntry(_ websiteEntry: String, matchesAddress address: URL) -> Bool {
        guard let addressHost = address.host?.lowercased() else { return false }
        let entryParts = websiteEntry.lowercased().split(separator: "/", maxSplits: 1)
        guard let entryHostPart = entryParts.first else { return false }
        let entryHost = String(entryHostPart)

        let hostMatches = addressHost == entryHost || addressHost.hasSuffix("." + entryHost)
        guard hostMatches else { return false }

        if entryParts.count > 1 {
            let entryPathPrefix = "/" + entryParts[1]
            return address.path.lowercased().hasPrefix(entryPathPrefix)
        }
        return true
    }

    /// App entries match the app's name exactly (ignoring case) or its
    /// bundle identifier. Exact on purpose: "Passwords" must not match
    /// every app with "passwords" somewhere in its name.
    static func appEntry(_ appEntry: String, matchesApplicationName applicationName: String, bundleIdentifier: String) -> Bool {
        let lowercasedEntry = appEntry.lowercased()
        return lowercasedEntry == applicationName.lowercased()
            || (!bundleIdentifier.isEmpty && lowercasedEntry == bundleIdentifier.lowercased())
    }
}

// MARK: - Which Windows To Leave Out

/// One on-screen app window, as ScreenCaptureKit lists it, copied into a
/// plain value so the Accessibility lookups can run off the main thread.
nonisolated struct CaptureExclusionWindowCandidate: Sendable {
    let windowNumber: CGWindowID
    let owningProcessIdentifier: pid_t
    let owningApplicationName: String
    let owningApplicationBundleIdentifier: String
    let windowTitle: String
    /// Core Graphics global coordinates (top-left origin of the main display).
    let frameInCoreGraphicsCoordinates: CGRect
}

/// A window that was left out of the capture, and why.
nonisolated struct WindowLeftOutOfCapture: Sendable {
    let windowNumber: CGWindowID
    let frameInCoreGraphicsCoordinates: CGRect
    /// Shown in the logs only, for example "1Password (never send list)".
    let reasonForLogs: String
}

nonisolated enum ScreenCaptureExclusion {

    /// Looking up browser tab addresses talks to other apps and can hang on
    /// a busy one, so it stops after this long. It runs before the capture,
    /// while speech-to-text is still finishing.
    static let browserAddressLookupTimeBudgetInSeconds: TimeInterval = 0.25

    /// Browsers whose tab address is read through Accessibility.
    static let browserBundleIdentifiers: Set<String> = [
        "com.apple.Safari", "com.apple.SafariTechnologyPreview",
        "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.canary",
        "org.chromium.Chromium", "com.microsoft.edgemac", "com.brave.Browser",
        "company.thebrowser.Browser", "com.operasoftware.Opera", "com.vivaldi.Vivaldi",
        "org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition", "app.zen-browser.zen",
        "ai.perplexity.comet"
    ]

    /// Chromium-based browsers only build their Accessibility tree for web
    /// pages once an app asks for it (the "AXManualAccessibility" switch,
    /// which Chromium and Electron support for exactly this purpose).
    static let chromiumBrowserBundleIdentifiers: Set<String> = [
        "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.canary",
        "org.chromium.Chromium", "com.microsoft.edgemac", "com.brave.Browser",
        "company.thebrowser.Browser", "com.operasoftware.Opera", "com.vivaldi.Vivaldi",
        "ai.perplexity.comet"
    ]

    /// Words browsers put in the title of a private window: Firefox
    /// ("— Private Browsing"), Edge ("InPrivate"), Chrome's new incognito
    /// tab ("New Incognito Tab"). Safari and Chrome don't mark every
    /// private window's title, so this is best effort.
    private static let privateBrowsingWindowTitleFragments = [
        "private browsing", "incognito", "inprivate", "private window"
    ]

    static func isPrivateBrowsingWindowTitle(_ windowTitle: String) -> Bool {
        let lowercasedWindowTitle = windowTitle.lowercased()
        return privateBrowsingWindowTitleFragments.contains { titleFragment in
            lowercasedWindowTitle.contains(titleFragment)
        }
    }

    /// Decides which windows to leave out. Reads browser tab addresses
    /// through Accessibility, so call it off the main thread.
    static func findWindowsToLeaveOut(
        among windowCandidates: [CaptureExclusionWindowCandidate],
        neverSendEntries: [String]
    ) -> [WindowLeftOutOfCapture] {
        let lookupDeadline = Date().addingTimeInterval(browserAddressLookupTimeBudgetInSeconds)

        // Tab addresses, one Accessibility pass per browser app.
        var tabAddressByWindowNumber: [CGWindowID: URL] = [:]
        let browserWindowsByProcessIdentifier = Dictionary(
            grouping: windowCandidates.filter { windowCandidate in
                browserBundleIdentifiers.contains(windowCandidate.owningApplicationBundleIdentifier)
            },
            by: \.owningProcessIdentifier
        )
        for (browserProcessIdentifier, browserWindows) in browserWindowsByProcessIdentifier {
            guard Date() < lookupDeadline else { break }
            let isChromiumBrowser = browserWindows.contains { browserWindow in
                chromiumBrowserBundleIdentifiers.contains(browserWindow.owningApplicationBundleIdentifier)
            }
            let tabAddresses = BrowserTabAddressReader.readTabAddresses(
                ofBrowserProcess: browserProcessIdentifier,
                windowFramesByWindowNumber: Dictionary(uniqueKeysWithValues: browserWindows.map { browserWindow in
                    (browserWindow.windowNumber, browserWindow.frameInCoreGraphicsCoordinates)
                }),
                turnOnChromiumAccessibility: isChromiumBrowser,
                deadline: lookupDeadline
            )
            tabAddressByWindowNumber.merge(tabAddresses) { firstAddress, _ in firstAddress }
        }

        return windowCandidates.compactMap { windowCandidate in
            let isBrowserWindow = browserBundleIdentifiers.contains(windowCandidate.owningApplicationBundleIdentifier)
            guard let reasonForLogs = reasonToLeaveOut(
                windowCandidate,
                isBrowserWindow: isBrowserWindow,
                tabAddress: tabAddressByWindowNumber[windowCandidate.windowNumber],
                neverSendEntries: neverSendEntries
            ) else { return nil }
            return WindowLeftOutOfCapture(
                windowNumber: windowCandidate.windowNumber,
                frameInCoreGraphicsCoordinates: windowCandidate.frameInCoreGraphicsCoordinates,
                reasonForLogs: reasonForLogs
            )
        }
    }

    /// The rules, kept free of Accessibility calls so they can be unit
    /// tested. Nil means the window is captured as usual.
    static func reasonToLeaveOut(
        _ windowCandidate: CaptureExclusionWindowCandidate,
        isBrowserWindow: Bool,
        tabAddress: URL?,
        neverSendEntries: [String]
    ) -> String? {
        for neverSendEntry in neverSendEntries where !NeverSendList.isWebsiteEntry(neverSendEntry) {
            if NeverSendList.appEntry(
                neverSendEntry,
                matchesApplicationName: windowCandidate.owningApplicationName,
                bundleIdentifier: windowCandidate.owningApplicationBundleIdentifier
            ) {
                return "\(windowCandidate.owningApplicationName) (never send list)"
            }
        }

        guard isBrowserWindow else { return nil }

        if isPrivateBrowsingWindowTitle(windowCandidate.windowTitle) {
            return "\(windowCandidate.owningApplicationName) private window"
        }

        if let tabAddress {
            for neverSendEntry in neverSendEntries where NeverSendList.isWebsiteEntry(neverSendEntry) {
                if NeverSendList.websiteEntry(neverSendEntry, matchesAddress: tabAddress) {
                    return "\(tabAddress.host ?? neverSendEntry) (never send list)"
                }
            }
        }

        // The address couldn't be read (or didn't match), but the tab's
        // title says it's a web password vault.
        if SensitiveWindowFinder.isWebPasswordManagerWindowTitle(windowCandidate.windowTitle) {
            return "web password vault (window title)"
        }
        return nil
    }
}

// MARK: - Browser Tab Addresses

/// Reads the address of the tab each browser window shows, through
/// Accessibility: the web page's own address (AXURL of the AXWebArea) or,
/// when the page isn't exposed (Firefox), the text in the address bar.
nonisolated enum BrowserTabAddressReader {

    /// The window's toolbar and page are usually within a few hundred
    /// elements of the window. The page's own contents are never walked.
    private static let maximumElementsVisitedPerWindow = 400

    static func readTabAddresses(
        ofBrowserProcess browserProcessIdentifier: pid_t,
        windowFramesByWindowNumber: [CGWindowID: CGRect],
        turnOnChromiumAccessibility: Bool,
        deadline: Date
    ) -> [CGWindowID: URL] {
        let browserApplicationElement = AXUIElementCreateApplication(browserProcessIdentifier)
        AccessibilityElementReading.setShortMessagingTimeout(on: browserApplicationElement)

        if turnOnChromiumAccessibility {
            AccessibilityElementReading.turnOnChromiumAccessibilityTree(in: browserApplicationElement)
        }

        var tabAddressByWindowNumber: [CGWindowID: URL] = [:]
        for browserWindowElement in AccessibilityElementReading.windows(of: browserApplicationElement) {
            guard Date() < deadline else { break }
            guard let accessibilityWindowFrame = AccessibilityElementReading.frameInCoreGraphicsCoordinates(of: browserWindowElement),
                  let matchingWindowNumber = AccessibilityElementReading.windowNumber(
                    matching: accessibilityWindowFrame,
                    in: windowFramesByWindowNumber
                  ),
                  tabAddressByWindowNumber[matchingWindowNumber] == nil else { continue }

            if let tabAddress = findTabAddress(inBrowserWindow: browserWindowElement, deadline: deadline) {
                tabAddressByWindowNumber[matchingWindowNumber] = tabAddress
            }
        }
        return tabAddressByWindowNumber
    }

    private static func findTabAddress(inBrowserWindow browserWindowElement: AXUIElement, deadline: Date) -> URL? {
        var elementsToVisit: [AXUIElement] = [browserWindowElement]
        var visitedElementCount = 0
        var addressBarText: String?

        // Breadth first: the web page and the address bar sit a few levels
        // under the window, well before the page's contents.
        while !elementsToVisit.isEmpty,
              visitedElementCount < maximumElementsVisitedPerWindow,
              Date() < deadline {
            let element = elementsToVisit.removeFirst()
            visitedElementCount += 1
            AccessibilityElementReading.setShortMessagingTimeout(on: element)

            let elementRole = AccessibilityElementReading.stringAttribute(kAXRoleAttribute, of: element)
            if elementRole == "AXWebArea" {
                if let pageAddress = AccessibilityElementReading.urlAttribute(kAXURLAttribute, of: element),
                   pageAddress.host != nil {
                    return pageAddress
                }
                // Don't walk into the page itself.
                continue
            }

            if elementRole == kAXTextFieldRole as String, addressBarText == nil {
                let fieldIdentifier = AccessibilityElementReading.stringAttribute("AXIdentifier", of: element)?.lowercased() ?? ""
                let fieldDescription = AccessibilityElementReading.stringAttribute(kAXDescriptionAttribute, of: element)?.lowercased() ?? ""
                if fieldIdentifier.contains("address") || fieldDescription.contains("address") {
                    addressBarText = AccessibilityElementReading.stringAttribute(kAXValueAttribute, of: element)
                }
            }

            elementsToVisit.append(contentsOf: AccessibilityElementReading.children(of: element))
        }

        return addressBarText.flatMap(address(fromAddressBarText:))
    }

    /// Address bars often hide "https://" ("chase.com/accounts").
    static func address(fromAddressBarText addressBarText: String) -> URL? {
        let trimmedText = addressBarText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedText.isEmpty, !trimmedText.contains(" ") else { return nil }
        let textWithScheme = trimmedText.contains("://") ? trimmedText : "https://" + trimmedText
        guard let address = URL(string: textWithScheme), address.host?.contains(".") == true else { return nil }
        return address
    }
}

// MARK: - Accessibility Helpers

/// Small wrappers around the Accessibility C API, shared by the browser
/// address reader and SensitiveAccessibilityFieldFinder.
nonisolated enum AccessibilityElementReading {

    /// One Accessibility call waits at most this long for the other app.
    static let messagingTimeoutInSeconds: Float = 0.05

    static func setShortMessagingTimeout(on element: AXUIElement) {
        AXUIElementSetMessagingTimeout(element, messagingTimeoutInSeconds)
    }

    /// Asks a Chromium browser or Electron app to build its Accessibility
    /// tree. Other apps ignore the attribute.
    static func turnOnChromiumAccessibilityTree(in applicationElement: AXUIElement) {
        AXUIElementSetAttributeValue(applicationElement, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    }

    static func stringAttribute(_ attributeName: String, of element: AXUIElement) -> String? {
        var attributeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attributeName as CFString, &attributeValue) == .success else {
            return nil
        }
        return attributeValue as? String
    }

    static func urlAttribute(_ attributeName: String, of element: AXUIElement) -> URL? {
        var attributeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attributeName as CFString, &attributeValue) == .success else {
            return nil
        }
        if let address = attributeValue as? URL {
            return address
        }
        if let addressText = attributeValue as? String {
            return URL(string: addressText)
        }
        return nil
    }

    static func children(of element: AXUIElement) -> [AXUIElement] {
        var childrenValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenValue) == .success else {
            return []
        }
        return childrenValue as? [AXUIElement] ?? []
    }

    static func windows(of applicationElement: AXUIElement) -> [AXUIElement] {
        var windowsValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(applicationElement, kAXWindowsAttribute as CFString, &windowsValue) == .success else {
            return []
        }
        return windowsValue as? [AXUIElement] ?? []
    }

    /// AXPosition and AXSize use the same global top-left-origin points as
    /// the window list (CGWindowListCopyWindowInfo).
    static func frameInCoreGraphicsCoordinates(of element: AXUIElement) -> CGRect? {
        var positionValue: CFTypeRef?
        var sizeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &positionValue) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeValue) == .success else {
            return nil
        }
        return frame(fromPositionValue: positionValue, sizeValue: sizeValue)
    }

    static func frame(fromPositionValue positionValue: CFTypeRef?, sizeValue: CFTypeRef?) -> CGRect? {
        guard let positionValue, let sizeValue,
              CFGetTypeID(positionValue) == AXValueGetTypeID(),
              CFGetTypeID(sizeValue) == AXValueGetTypeID() else { return nil }
        var elementPosition = CGPoint.zero
        var elementSize = CGSize.zero
        guard AXValueGetValue(positionValue as! AXValue, .cgPoint, &elementPosition),
              AXValueGetValue(sizeValue as! AXValue, .cgSize, &elementSize) else { return nil }
        return CGRect(origin: elementPosition, size: elementSize)
    }

    /// There's no public way to get a window number from an Accessibility
    /// window, so windows are matched by frame (within a couple of points).
    static func windowNumber(matching accessibilityWindowFrame: CGRect, in windowFramesByWindowNumber: [CGWindowID: CGRect]) -> CGWindowID? {
        let allowedDifferenceInPoints: CGFloat = 2
        return windowFramesByWindowNumber.first { _, windowFrame in
            abs(windowFrame.minX - accessibilityWindowFrame.minX) <= allowedDifferenceInPoints
                && abs(windowFrame.minY - accessibilityWindowFrame.minY) <= allowedDifferenceInPoints
                && abs(windowFrame.width - accessibilityWindowFrame.width) <= allowedDifferenceInPoints
                && abs(windowFrame.height - accessibilityWindowFrame.height) <= allowedDifferenceInPoints
        }?.key
    }
}
