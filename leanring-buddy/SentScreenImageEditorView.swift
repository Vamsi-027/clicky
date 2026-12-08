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

        VStack(alignment: .leading, spacing: 10) {
            editingToolsRow

            editablePicture(pictureSizeInPoints: pictureSizeInPoints)

            Text(instructionForSelectedTool)
                .font(.system(size: 11))
                .foregroundColor(DS.Colors.textTertiary)

            if automaticallyHiddenAreaCount > 0 {
                automaticallyHiddenAreasRow
            }

            finishButtonsRow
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

            // Clicky's own boxes over secrets: same solid box, with an
            // amber edge so they read as "found for you".
            if !editorState.currentEdits.isShowingAutomaticallyHiddenAreas {
                ForEach(Array(editorState.currentEdits.automaticallyHiddenAreasInNormalizedImageCoordinates.enumerated()), id: \.offset) { _, automaticallyHiddenAreaInNormalizedImageCoordinates in
                    let automaticallyHiddenAreaInPicture = rectInPicture(
                        forNormalizedArea: automaticallyHiddenAreaInNormalizedImageCoordinates,
                        pictureSizeInPoints: pictureSizeInPoints
                    )
                    Rectangle()
                        .fill(hiddenAreaBoxColor)
                        .overlay(Rectangle().stroke(DS.Colors.warning.opacity(0.8), lineWidth: 1))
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
                    .stroke(Color.white, lineWidth: 1.5)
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
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(DS.Colors.borderSubtle, lineWidth: 1)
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
                .foregroundColor(DS.Colors.warningText)

            Text(isShowingAutomaticallyHiddenAreas
                 ? "\(areaWord) that looked private will be sent uncovered"
                 : "Clicky hid \(areaWord) that looked private (amber edges)")
                .font(.system(size: 11))
                .foregroundColor(DS.Colors.textSecondary)

            Spacer(minLength: 8)

            Button(isShowingAutomaticallyHiddenAreas ? "Hide again" : "Send uncovered") {
                editorState.toggleShowingAutomaticallyHiddenAreas()
            }
            .dsSecondaryButtonStyle(isFullWidth: false)
            .pointerCursor()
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
            Text(editorState.descriptionForUser)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(DS.Colors.textSecondary)
                .lineLimit(1)

            Spacer(minLength: 16)

            editingToolButton(tool: .hideArea, title: "Hide area", systemImageName: "rectangle.fill")
            editingToolButton(tool: .crop, title: "Crop", systemImageName: "crop")

            Button(action: { editorState.undoLastEdit() }) {
                Image(systemName: "arrow.uturn.backward")
                    .font(.system(size: 11, weight: .semibold))
            }
            .dsIconButtonStyle(size: 26, tooltip: "Undo")
            .disabled(editorState.earlierEditsForUndo.isEmpty)
            .pointerCursor(isEnabled: !editorState.earlierEditsForUndo.isEmpty)

            Button(action: { editorState.removeAllEdits() }) {
                Image(systemName: "arrow.counterclockwise")
                    .font(.system(size: 11, weight: .semibold))
            }
            .dsIconButtonStyle(size: 26, tooltip: "Start over")
            .disabled(!editorState.currentEdits.hasUserMadeEdits)
            .pointerCursor(isEnabled: editorState.currentEdits.hasUserMadeEdits)
        }
    }

    private func editingToolButton(
        tool: SentScreenImageEditingTool,
        title: String,
        systemImageName: String
    ) -> some View {
        let isSelected = editorState.selectedEditingTool == tool
        return Button(action: { editorState.selectedEditingTool = tool }) {
            Label(title, systemImage: systemImageName)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(isSelected ? DS.Colors.textPrimary : DS.Colors.textTertiary)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isSelected ? DS.Colors.surface4 : Color.clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(isSelected ? DS.Colors.borderStrong : DS.Colors.borderSubtle, lineWidth: 1)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerCursor()
    }

    private var finishButtonsRow: some View {
        HStack(spacing: 8) {
            Spacer(minLength: 8)

            Button("Cancel") { onCancelEditing() }
                .dsSecondaryButtonStyle(isFullWidth: false)
                .pointerCursor()

            Button(editorState.isQuestionAlreadySent ? "Ask again with this image" : "Done") {
                onFinishEditing(editorState.currentEdits)
            }
            .dsPrimaryButtonStyle(isFullWidth: false)
            .keyboardShortcut(.defaultAction)
            .pointerCursor()
        }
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
