//
//  SentScreenImageEditorView.swift
//  leanring-buddy
//
//  The editor that opens in the strip of sent images when the user clicks
//  an image: drag to hide an area behind a dark box, or drag to crop the
//  image to the part they want to share. Undo, start over, then Done.
//

import AppKit
import Combine
import SwiftUI

/// What a drag on the editor's picture does.
enum SentScreenImageEditingTool {
    /// Covers the dragged area with a solid dark box.
    case hideArea
    /// Keeps only the dragged area.
    case crop
}

/// State of the editor for one image. Edits are kept relative to the sharp
/// source image and drawn into the sent image only when the user is done.
@MainActor
final class SentScreenImageEditorState: ObservableObject {
    /// Position of the edited image in the strip, so Done maps back to it.
    let editedImageIndex: Int
    let sourceImage: NSImage
    /// Width divided by height of the source image.
    let sourceImageAspectRatio: CGFloat
    let descriptionForUser: String
    /// True when the question already went out, so Done asks it again.
    let isQuestionAlreadySent: Bool

    @Published var selectedEditingTool: SentScreenImageEditingTool = .hideArea
    @Published private(set) var currentEdits: SentScreenImageEdits
    @Published private(set) var earlierEditsForUndo: [SentScreenImageEdits] = []

    init(
        editedImageIndex: Int,
        sourceImage: CGImage,
        descriptionForUser: String,
        existingEdits: SentScreenImageEdits,
        isQuestionAlreadySent: Bool
    ) {
        self.editedImageIndex = editedImageIndex
        self.sourceImage = NSImage(cgImage: sourceImage, size: NSSize(width: sourceImage.width, height: sourceImage.height))
        self.sourceImageAspectRatio = CGFloat(max(1, sourceImage.width)) / CGFloat(max(1, sourceImage.height))
        self.descriptionForUser = descriptionForUser
        self.currentEdits = existingEdits
        self.isQuestionAlreadySent = isQuestionAlreadySent
    }

    /// Applies a drag on the picture with the selected tool.
    func applyDraggedArea(_ draggedAreaInNormalizedImageCoordinates: CGRect) {
        var changedEdits = currentEdits
        switch selectedEditingTool {
        case .hideArea:
            changedEdits.hiddenAreasInNormalizedImageCoordinates.append(draggedAreaInNormalizedImageCoordinates)
        case .crop:
            // A new crop replaces the old one; the whole image stays
            // visible in the editor, so the crop can also be made bigger.
            changedEdits.cropAreaInNormalizedImageCoordinates = draggedAreaInNormalizedImageCoordinates
        }
        replaceCurrentEdits(with: changedEdits)
    }

    func undoLastEdit() {
        guard let previousEdits = earlierEditsForUndo.popLast() else { return }
        currentEdits = previousEdits
    }

    /// Removes every edit the user made (and can itself be undone).
    /// Clicky's own boxes over secrets come back covered.
    func removeAllEdits() {
        guard currentEdits.hasUserMadeEdits else { return }
        var editsWithOnlyAutomaticAreas = SentScreenImageEdits()
        editsWithOnlyAutomaticAreas.automaticallyHiddenAreasInNormalizedImageCoordinates =
            currentEdits.automaticallyHiddenAreasInNormalizedImageCoordinates
        replaceCurrentEdits(with: editsWithOnlyAutomaticAreas)
    }

    /// Uncovers (or covers again) the areas Clicky hid on its own.
    func toggleShowingAutomaticallyHiddenAreas() {
        var changedEdits = currentEdits
        changedEdits.isShowingAutomaticallyHiddenAreas.toggle()
        replaceCurrentEdits(with: changedEdits)
    }

    private func replaceCurrentEdits(with changedEdits: SentScreenImageEdits) {
        earlierEditsForUndo.append(currentEdits)
        currentEdits = changedEdits
    }
}

struct SentScreenImageEditorView: View {
    @ObservedObject var editorState: SentScreenImageEditorState
    let onFinishEditing: (SentScreenImageEdits) -> Void
    let onCancelEditing: () -> Void

    /// Where the current drag started and is now, in the picture's points.
    @State private var dragStartPointInPicture: CGPoint?
    @State private var dragCurrentPointInPicture: CGPoint?

    /// The picture is fitted inside this box so the editor stays a
    /// comfortable size on a laptop screen.
    private let largestPictureSizeInPoints = CGSize(width: 680, height: 400)

    private let hiddenAreaBoxColor = Color(white: 0.22)

    var body: some View {
        let pictureSizeInPoints = fittedPictureSizeInPoints

        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                editingToolsRow

                editablePicture(pictureSizeInPoints: pictureSizeInPoints)

                Text(instructionForSelectedTool)
                    .font(.system(size: 11))
                    .foregroundColor(ClickyPanelStyle.secondaryText)

                if automaticallyHiddenAreaCount > 0 {
                    automaticallyHiddenAreasRow
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 14)

            ClickyStripActionBar {
                finishButtonsRowContent
            }
        }
    }

    // MARK: - Picture

    private var fittedPictureSizeInPoints: CGSize {
        let widthIfHeightFits = largestPictureSizeInPoints.height * editorState.sourceImageAspectRatio
        if widthIfHeightFits <= largestPictureSizeInPoints.width {
            return CGSize(width: widthIfHeightFits, height: largestPictureSizeInPoints.height)
        }
        return CGSize(
            width: largestPictureSizeInPoints.width,
            height: largestPictureSizeInPoints.width / editorState.sourceImageAspectRatio
        )
    }

    private func editablePicture(pictureSizeInPoints: CGSize) -> some View {
        ZStack(alignment: .topLeading) {
            Image(nsImage: editorState.sourceImage)
                .resizable()
                .frame(width: pictureSizeInPoints.width, height: pictureSizeInPoints.height)

            ForEach(Array(editorState.currentEdits.hiddenAreasInNormalizedImageCoordinates.enumerated()), id: \.offset) { _, hiddenAreaInNormalizedImageCoordinates in
                let hiddenAreaInPicture = rectInPicture(
                    forNormalizedArea: hiddenAreaInNormalizedImageCoordinates,
                    pictureSizeInPoints: pictureSizeInPoints
                )
                ZStack {
                    Rectangle()
                        .fill(hiddenAreaBoxColor)
                    if hiddenAreaInPicture.width > 24 && hiddenAreaInPicture.height > 24 {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(Color.white.opacity(0.5))
                    }
                }
                .frame(width: hiddenAreaInPicture.width, height: hiddenAreaInPicture.height)
                .offset(x: hiddenAreaInPicture.minX, y: hiddenAreaInPicture.minY)
            }

            // Clicky's own boxes over secrets: same solid box, with a
            // dashed white edge so they read as "found for you".
            if !editorState.currentEdits.isShowingAutomaticallyHiddenAreas {
                ForEach(Array(editorState.currentEdits.automaticallyHiddenAreasInNormalizedImageCoordinates.enumerated()), id: \.offset) { _, automaticallyHiddenAreaInNormalizedImageCoordinates in
                    let automaticallyHiddenAreaInPicture = rectInPicture(
                        forNormalizedArea: automaticallyHiddenAreaInNormalizedImageCoordinates,
                        pictureSizeInPoints: pictureSizeInPoints
                    )
                    Rectangle()
                        .fill(hiddenAreaBoxColor)
                        .overlay(Rectangle().stroke(Color.white.opacity(0.85), style: StrokeStyle(lineWidth: 1, dash: [3, 2])))
                        .frame(width: automaticallyHiddenAreaInPicture.width, height: automaticallyHiddenAreaInPicture.height)
                        .offset(x: automaticallyHiddenAreaInPicture.minX, y: automaticallyHiddenAreaInPicture.minY)
                        .allowsHitTesting(false)
                }
            }

            if let cropAreaInNormalizedImageCoordinates = editorState.currentEdits.cropAreaInNormalizedImageCoordinates {
                let cropAreaInPicture = rectInPicture(
                    forNormalizedArea: cropAreaInNormalizedImageCoordinates,
                    pictureSizeInPoints: pictureSizeInPoints
                )
                // Dim everything outside the crop so it reads as "not sent".
                AreaOutsideRectShape(keptRect: cropAreaInPicture)
                    .fill(Color.black.opacity(0.6), style: FillStyle(eoFill: true))
                    .frame(width: pictureSizeInPoints.width, height: pictureSizeInPoints.height)
                    .allowsHitTesting(false)
                Rectangle()
                    .stroke(ClickyPanelStyle.brandBlue, lineWidth: 2)
                    .frame(width: cropAreaInPicture.width, height: cropAreaInPicture.height)
                    .offset(x: cropAreaInPicture.minX, y: cropAreaInPicture.minY)
                    .allowsHitTesting(false)
            }

            if let dragStartPointInPicture, let dragCurrentPointInPicture {
                let draggedRectInPicture = CGRect(
                    x: min(dragStartPointInPicture.x, dragCurrentPointInPicture.x),
                    y: min(dragStartPointInPicture.y, dragCurrentPointInPicture.y),
                    width: abs(dragCurrentPointInPicture.x - dragStartPointInPicture.x),
                    height: abs(dragCurrentPointInPicture.y - dragStartPointInPicture.y)
                )
                Rectangle()
                    .fill(editorState.selectedEditingTool == .hideArea ? hiddenAreaBoxColor.opacity(0.7) : Color.clear)
                    .overlay(
                        Rectangle()
                            .stroke(DS.Colors.overlayCursorBlue, style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
                    )
                    .frame(width: draggedRectInPicture.width, height: draggedRectInPicture.height)
                    .offset(x: draggedRectInPicture.minX, y: draggedRectInPicture.minY)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: pictureSizeInPoints.width, height: pictureSizeInPoints.height, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(ClickyPanelStyle.panelEdge, lineWidth: 1)
        )
        .contentShape(Rectangle())
        // Crosshair over the picture says "drag here to mark an area".
        .overlay(CrosshairCursorView().allowsHitTesting(false))
        .gesture(
            DragGesture(minimumDistance: 3, coordinateSpace: .local)
                .onChanged { dragValue in
                    dragStartPointInPicture = dragValue.startLocation
                    dragCurrentPointInPicture = dragValue.location
                }
                .onEnded { dragValue in
                    dragStartPointInPicture = nil
                    dragCurrentPointInPicture = nil
                    if let draggedAreaInNormalizedImageCoordinates = SentScreenImageEditing.normalizedArea(
                        fromDragStart: dragValue.startLocation,
                        to: dragValue.location,
                        inPictureOfSize: pictureSizeInPoints
                    ) {
                        editorState.applyDraggedArea(draggedAreaInNormalizedImageCoordinates)
                    }
                }
        )
    }

    private func rectInPicture(forNormalizedArea normalizedArea: CGRect, pictureSizeInPoints: CGSize) -> CGRect {
        CGRect(
            x: normalizedArea.minX * pictureSizeInPoints.width,
            y: normalizedArea.minY * pictureSizeInPoints.height,
            width: normalizedArea.width * pictureSizeInPoints.width,
            height: normalizedArea.height * pictureSizeInPoints.height
        )
    }

    private var automaticallyHiddenAreaCount: Int {
        editorState.currentEdits.automaticallyHiddenAreasInNormalizedImageCoordinates.count
    }

    /// Says what Clicky hid on its own and lets the user uncover it when
    /// the question is about exactly that.
    private var automaticallyHiddenAreasRow: some View {
        let isShowingAutomaticallyHiddenAreas = editorState.currentEdits.isShowingAutomaticallyHiddenAreas
        let areaWord = automaticallyHiddenAreaCount == 1 ? "1 thing" : "\(automaticallyHiddenAreaCount) things"
        return HStack(spacing: 8) {
            Image(systemName: isShowingAutomaticallyHiddenAreas ? "lock.open" : "lock.fill")
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(ClickyPanelStyle.primaryText)

            Text(isShowingAutomaticallyHiddenAreas
                 ? "\(areaWord) that looked private will be sent uncovered"
                 : "Clicky hid \(areaWord) that looked private (dashed edges)")
                .font(.system(size: 11))
                .foregroundColor(ClickyPanelStyle.secondaryText)

            Spacer(minLength: 8)

            ClickyQuietButton(title: isShowingAutomaticallyHiddenAreas ? "Hide again" : "Send uncovered") {
                editorState.toggleShowingAutomaticallyHiddenAreas()
            }
        }
    }

    private var instructionForSelectedTool: String {
        switch editorState.selectedEditingTool {
        case .hideArea:
            return "Drag over anything you don't want to share. It's covered before the image leaves your Mac."
        case .crop:
            return "Drag around the part you want to share. Only that part is sent."
        }
    }

    // MARK: - Buttons

    private var editingToolsRow: some View {
        HStack(spacing: 8) {
            ClickyBrandMark(voiceState: .idle)

            Text(editorState.descriptionForUser)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(ClickyPanelStyle.primaryText)
                .lineLimit(1)

            Spacer(minLength: 16)

            // Hide area / Crop as one segmented switch, like a native
            // segmented control: a grey track with the chosen tool raised
            // in white.
            HStack(spacing: 2) {
                editingToolSegment(tool: .hideArea, title: "Hide area", systemImageName: "rectangle.fill")
                editingToolSegment(tool: .crop, title: "Crop", systemImageName: "crop")
            }
            .padding(2)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(ClickyPanelStyle.keycapFill)
            )

            HStack(spacing: 2) {
                SentScreenImageEditorIconButton(
                    systemImageName: "arrow.uturn.backward",
                    helpText: "Undo",
                    isEnabled: !editorState.earlierEditsForUndo.isEmpty
                ) {
                    editorState.undoLastEdit()
                }

                SentScreenImageEditorIconButton(
                    systemImageName: "arrow.counterclockwise",
                    helpText: "Start over",
                    isEnabled: editorState.currentEdits.hasUserMadeEdits
                ) {
                    editorState.removeAllEdits()
                }
            }
        }
    }

    private func editingToolSegment(
        tool: SentScreenImageEditingTool,
        title: String,
        systemImageName: String
    ) -> some View {
        let isSelected = editorState.selectedEditingTool == tool
        return Button(action: {
            withAnimation(.easeOut(duration: 0.12)) {
                editorState.selectedEditingTool = tool
            }
        }) {
            HStack(spacing: 5) {
                Image(systemName: systemImageName)
                    .font(.system(size: 10, weight: .medium))
                Text(title)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
            }
            .foregroundColor(isSelected ? ClickyPanelStyle.primaryText : ClickyPanelStyle.secondaryText)
            .padding(.horizontal, 10)
            .frame(height: 22)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isSelected ? Color.white : Color.clear)
                    .shadow(color: Color.black.opacity(isSelected ? 0.12 : 0), radius: 1, y: 0.5)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerCursor()
    }

    @ViewBuilder
    private var finishButtonsRowContent: some View {
        Spacer(minLength: 16)

        ClickyQuietButton(title: "Cancel") { onCancelEditing() }

        ClickyFilledButton(
            title: editorState.isQuestionAlreadySent ? "Ask again with this image" : "Done",
            showsReturnKeyHint: true
        ) {
            onFinishEditing(editorState.currentEdits)
        }
        .keyboardShortcut(.defaultAction)
    }
}

/// Undo and Start over: a plain glyph that gets a grey rounded fill on hover,
/// like the toolbar buttons in Raycast and Arc.
private struct SentScreenImageEditorIconButton: View {
    let systemImageName: String
    let helpText: String
    let isEnabled: Bool
    let action: () -> Void

    @State private var isHovering: Bool = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImageName)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(isHovering && isEnabled ? ClickyPanelStyle.primaryText : ClickyPanelStyle.secondaryText)
                .frame(width: 26, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isHovering && isEnabled ? ClickyPanelStyle.rowHoverFill : Color.clear)
                )
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.4)
        .onHover { isHoveringNow in
            isHovering = isHoveringNow
        }
        .pointerCursor(isEnabled: isEnabled)
        .help(helpText)
    }
}

/// The whole frame minus one rectangle (filled with the even-odd rule), used
/// to dim what a crop leaves out.
private struct AreaOutsideRectShape: Shape {
    let keptRect: CGRect

    func path(in rect: CGRect) -> Path {
        var areaOutsidePath = Path()
        areaOutsidePath.addRect(rect)
        areaOutsidePath.addRect(keptRect)
        return areaOutsidePath
    }
}

/// Shows a crosshair over the editor's picture. Uses AppKit cursor rects
/// like the design system's pointer cursor (rather than NSCursor push/pop
/// in onHover, which can leave the cursor stack unbalanced) and lets every
/// mouse event through to the drag gesture underneath.
private struct CrosshairCursorView: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        CrosshairCursorNSView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        nsView.window?.invalidateCursorRects(for: nsView)
    }
}

private final class CrosshairCursorNSView: NSView {
    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}
