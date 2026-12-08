//
//  SentScreenImagesPreviewView.swift
//  leanring-buddy
//
//  The strip of thumbnails showing exactly which images go to the model
//  with a question. Hosted in a click-accepting, non-activating panel by
//  SentScreenImagesPreviewPanelManager.
//

import SwiftUI

struct SentScreenImagesPreviewView: View {
    @ObservedObject var previewState: SentScreenImagesPreviewState

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let imageEditorState = previewState.imageEditorState {
                SentScreenImageEditorView(
                    editorState: imageEditorState,
                    onFinishEditing: { finishedEdits in
                        previewState.onFinishEditing(imageEditorState.editedImageIndex, finishedEdits)
                    },
                    onCancelEditing: { previewState.onCancelEditing() }
                )
            } else {
                headerRow

                if previewState.previewPhase != .noScreenSent {
                    HStack(alignment: .top, spacing: 10) {
                        ForEach(previewState.previewItems) { previewItem in
                            SentScreenImageThumbnailView(
                                previewItem: previewItem,
                                onRemoveImage: { previewState.onRemoveImage(previewItem.id) },
                                onEditImage: { previewState.onEditImage(previewItem.id) }
                            )
                        }
                    }
                }

                actionButtonsRow
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(DS.Colors.surface1.opacity(0.97))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(DS.Colors.borderSubtle, lineWidth: 1)
        )
        .fixedSize()
    }

    private var headerTitle: String {
        switch previewState.previewPhase {
        case .waitingForUserToSend:
            return previewState.previewItems.isEmpty ? "Clicky won't send your screen" : "Clicky will send"
        case .sentWithQuestion:
            return "Clicky sent"
        case .noScreenSent:
            return "Clicky didn't send your screen"
        }
    }

    private var headerRow: some View {
        HStack(spacing: 8) {
            Image(systemName: previewState.previewPhase == .noScreenSent ? "eye.slash" : "eye")
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(DS.Colors.textTertiary)

            Text(headerTitle)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(DS.Colors.textSecondary)

            Spacer(minLength: 16)

            Button(action: { previewState.onCloseStrip() }) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
            }
            .dsIconButtonStyle(size: 22, tooltip: "Close")
            .pointerCursor()
        }
    }

    @ViewBuilder
    private var actionButtonsRow: some View {
        switch previewState.previewPhase {
        case .waitingForUserToSend:
            HStack(spacing: 8) {
                if !previewState.previewItems.isEmpty {
                    Button("Send without screen") { previewState.onSendWithoutScreen() }
                        .dsSecondaryButtonStyle(isFullWidth: false)
                        .pointerCursor()
                }

                Button(previewState.previewItems.isEmpty ? "Send" : "Send \(imageCountDescription)") {
                    previewState.onSendApprovedImages()
                }
                .dsPrimaryButtonStyle(isFullWidth: false)
                .keyboardShortcut(.defaultAction)
                .pointerCursor()
            }
        case .sentWithQuestion:
            HStack(spacing: 8) {
                Text("Click an image to edit it, or remove it to ask again")
                    .font(.system(size: 11))
                    .foregroundColor(DS.Colors.textTertiary)

                Spacer(minLength: 8)

                Button("Ask again without screen") { previewState.onSendWithoutScreen() }
                    .dsSecondaryButtonStyle(isFullWidth: false)
                    .pointerCursor()
            }
        case .noScreenSent:
            HStack(spacing: 8) {
                Text("This question didn't seem to need it")
                    .font(.system(size: 11))
                    .foregroundColor(DS.Colors.textTertiary)

                Spacer(minLength: 8)

                Button("Ask again with my screen") { previewState.onSendScreensAfterAll() }
                    .dsSecondaryButtonStyle(isFullWidth: false)
                    .pointerCursor()
            }
        }
    }

    private var imageCountDescription: String {
        previewState.previewItems.count == 1 ? "1 image" : "\(previewState.previewItems.count) images"
    }
}

/// One thumbnail with its name underneath and, on hover, a button to remove
/// it from what's sent.
private struct SentScreenImageThumbnailView: View {
    let previewItem: SentScreenImagesPreviewItem
    let onRemoveImage: () -> Void
    let onEditImage: () -> Void

    @State private var isHovered = false

    /// Keeps very wide images (two screens side by side) from making the
    /// strip wider than a screen.
    private let maximumThumbnailWidthInPoints: CGFloat = 220

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ZStack(alignment: .topTrailing) {
                Image(nsImage: previewItem.thumbnailImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: maximumThumbnailWidthInPoints,
                           maxHeight: SentScreenImagesPreviewPanelManager.thumbnailHeightInPoints)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(isHovered ? DS.Colors.borderStrong : DS.Colors.borderSubtle, lineWidth: 1)
                    )
                    // Always shown: what Clicky covered on its own is part
                    // of the receipt, not a hover detail.
                    .overlay(alignment: .bottomLeading) {
                        if previewItem.automaticallyHiddenAreaCount > 0 {
                            automaticallyHiddenAreasBadge
                        }
                    }
                    // Clicking the picture opens the editor.
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if previewItem.canBeEdited { onEditImage() }
                    }
                    .pointerCursor(isEnabled: previewItem.canBeEdited)

                // Only on hover, so the strip reads as a calm receipt until
                // the user reaches for it.
                if isHovered {
                    HStack(spacing: 4) {
                        if previewItem.canBeEdited {
                            Button(action: onEditImage) {
                                Image(systemName: "pencil")
                                    .font(.system(size: 9, weight: .bold))
                            }
                            .dsIconButtonStyle(size: 20, tooltip: "Crop or hide parts")
                            .pointerCursor()
                        }

                        Button(action: onRemoveImage) {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .bold))
                        }
                        .dsIconButtonStyle(size: 20, isDestructiveOnHover: true, tooltip: "Don't send this image")
                        .pointerCursor()
                    }
                    .padding(4)
                }
            }

            Text(previewItem.hasUserEdits ? "\(previewItem.descriptionForUser), edited" : previewItem.descriptionForUser)
                .font(.system(size: 11))
                .foregroundColor(DS.Colors.textTertiary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: maximumThumbnailWidthInPoints, alignment: .leading)
        }
        .onHover { isHovering in
            isHovered = isHovering
        }
    }

    private var automaticallyHiddenAreasBadge: some View {
        HStack(spacing: 3) {
            Image(systemName: "lock.fill")
                .font(.system(size: 8, weight: .bold))
            Text("\(previewItem.automaticallyHiddenAreaCount) hidden")
                .font(.system(size: 9, weight: .semibold))
        }
        .foregroundColor(Color.black.opacity(0.85))
        .padding(.horizontal, 5)
        .padding(.vertical, 2)
        .background(Capsule().fill(DS.Colors.warning))
        .padding(5)
        .allowsHitTesting(false)
    }
}
