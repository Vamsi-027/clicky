//
//  CompanionScreenCaptureUtility.swift
//  leanring-buddy
//
//  CompanionScreenCapture: one image sent with a question (a display, a
//  cropped window, a page tour part or a recorded reference picture) and
//  where it sits on screen, so [POINT:x,y] and drawings map back to it.
//  ScreenContextSnapshot does the capturing.
//

import AppKit

struct CompanionScreenCapture {
    let imageData: Data
    var label: String
    let isCursorScreen: Bool
    let displayWidthInPoints: Int
    let displayHeightInPoints: Int
    let displayFrame: CGRect
    let screenshotWidthInPixels: Int
    let screenshotHeightInPixels: Int
    /// The part of the display this image shows, in display points with a
    /// top-left origin, when the image is a cropped window rather than the
    /// whole display. Nil means the whole display. Used to map a
    /// [POINT:x,y] in the image back to the right spot on the screen.
    var capturedRegionInDisplayPointsTopLeftOrigin: CGRect? = nil
    /// A short name for this image shown to the user in the strip of sent
    /// images (for example "Xcode window"). `label` is written for the model.
    var descriptionForUser: String = "Your screen"
    /// The sharp image this capture was made from, before it was scaled
    /// down to the size that's sent, so the user can crop or hide parts of
    /// it in the strip's editor without losing detail. Nil when the capture
    /// can't be edited (for example the onboarding demo).
    var sourceImageForEditing: CGImage? = nil
    /// The part of the display `sourceImageForEditing` shows, in display
    /// points with a top-left origin. Nil means the whole display. Edits
    /// are mapped through it to keep [POINT:x,y] landing on the right spot.
    var sourceImageRegionInDisplayPointsTopLeftOrigin: CGRect? = nil
    /// The crop and hidden areas the user applied in the editor, relative
    /// to `sourceImageForEditing`. Kept so reopening the editor shows them.
    var userEdits = SentScreenImageEdits()
    /// For a page tour screenshot: where on the page it was taken, so the
    /// drawing's scrollTo(n) can bring that part of the page back. Nil for
    /// every other image.
    var pageTourScrollPosition: PageTourScrollPosition? = nil
    /// Replaying a saved task: the picture saved around the click while
    /// recording, sent after the screens so the model knows what to look
    /// for. It is not a screen: pointing and drawing never map onto it.
    var isRecordedReferencePicture: Bool = false
}
