//
//  ClickyFonts.swift
//  leanring-buddy
//
//  Clicky's display face, Shantell Sans (SIL Open Font License 1.1), the
//  same handwriting-like face as the download site, so the app and the site
//  read as one brand. It is used only where Clicky "speaks" or names a
//  place: titles, the wordmark, and the labels Clicky draws on screen.
//  Controls and body text stay in the system font, as Mac users expect.
//
//  The two files in Fonts/ are static, Latin-only cuts of the variable font
//  (weight 700 and 600, informality 20, no bounce), registered for this
//  process only at launch. If they ever fail to load, SwiftUI falls back to
//  the system font on its own, so nothing breaks.
//

import AppKit
import CoreText
import SwiftUI

enum ClickyFonts {
    static let displayBoldPostScriptName = "ShantellSans-Bold"
    static let displaySemiBoldPostScriptName = "ShantellSans-SemiBold"

    private static let bundledFontFileNames = ["ShantellSans-Bold", "ShantellSans-SemiBold"]

    /// Registers the bundled font files with Core Text for this process.
    static func registerBundledFonts() {
        for bundledFontFileName in bundledFontFileNames {
            // Xcode usually copies Fonts/ flat into Resources; the folder
            // is checked too in case it is kept.
            let fontFileURL = Bundle.main.url(forResource: bundledFontFileName, withExtension: "ttf")
                ?? Bundle.main.url(forResource: bundledFontFileName, withExtension: "ttf", subdirectory: "Fonts")
            guard let fontFileURL else {
                print("⚠️ Fonts: \(bundledFontFileName).ttf is missing from the app bundle")
                continue
            }
            var registrationError: Unmanaged<CFError>?
            let didRegister = CTFontManagerRegisterFontsForURL(fontFileURL as CFURL, .process, &registrationError)
            if !didRegister, let registrationError {
                // Already registered (a second launch path) is harmless.
                print("⚠️ Fonts: couldn't register \(bundledFontFileName): \(registrationError.takeRetainedValue())")
            }
        }
    }

    /// Titles and the wordmark.
    static func display(size: CGFloat) -> Font {
        .custom(displayBoldPostScriptName, size: size)
    }

    /// Clicky's own short words: speech pills and labels drawn on screen.
    static func spoken(size: CGFloat) -> Font {
        .custom(displaySemiBoldPostScriptName, size: size)
    }
}
