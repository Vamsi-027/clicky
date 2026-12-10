//
//  SentScreenImagesPreviewView.swift
//  leanring-buddy
//
//  The strip of thumbnails showing exactly which images go to the model
//  with a question. Hosted in a click-accepting, non-activating panel by
//  SentScreenImagesPreviewPanelManager. Same light, translucent look as the
//  menu bar panel (ClickyPanelStyle): content on top, a quiet action bar
//  at the bottom with the hint on the left and the buttons on the right.
//

import SwiftUI

struct SentScreenImagesPreviewView: View {
    @ObservedObject var previewState: SentScreenImagesPreviewState

    var body: some View {
        Group {
            if let imageEditorState = previewState.imageEditorState {
                SentScreenImageEditorView(
                    editorState: imageEditorState,
                    onFinishEditing: { finishedEdits in
                        previewState.onFinishEditing(imageEditorState.editedImageIndex, finishedEdits)
                    },
                    onCancelEditing: { previewState.onCancelEditing() }
                )
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 12) {
                        headerRow

                        if previewState.previewPhase != .noScreenSent {
                            HStack(alignment: .top, spacing: 12) {
                                ForEach(previewState.previewItems) { previewItem in
                                    SentScreenImageThumbnailView(
                                        previewItem: previewItem,
                                        onRemoveImage: { previewState.onRemoveImage(previewItem.id) },
                                        onEditImage: { previewState.onEditImage(previewItem.id) }
                                    )
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 12)
                    .padding(.bottom, 14)

                    ClickyStripActionBar {
                        actionBarContent
                    }
                }
            }
        }
        .clickyLightSurface()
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
            ClickyBrandMark(voiceState: .idle)

            Text(headerTitle)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(ClickyPanelStyle.primaryText)

            if previewState.previewPhase != .noScreenSent && !previewState.previewItems.isEmpty {
                Text(imageCountDescription)
                    .font(.system(size: 12))
                    .foregroundColor(ClickyPanelStyle.tertiaryText)
            }

            Spacer(minLength: 24)

            PanelIconButton(systemImageName: "xmark", helpText: "Close") {
                previewState.onCloseStrip()
            }
        }
    }

    @ViewBuilder
    private var actionBarContent: some View {
        switch previewState.previewPhase {
        case .waitingForUserToSend:
            ClickyStripHintText(
                text: previewState.previewItems.isEmpty
                    ? "Nothing from your screen goes with this question"
                    : "Click an image to crop or hide parts"
            )

            Spacer(minLength: 16)

            if !previewState.previewItems.isEmpty {
                ClickyQuietButton(title: "Send without screen") {
                    previewState.onSendWithoutScreen()
                }
            }

            ClickyFilledButton(
                title: previewState.previewItems.isEmpty ? "Send" : "Send \(imageCountDescription)",
                showsReturnKeyHint: true
            ) {
                previewState.onSendApprovedImages()
            }
            .keyboardShortcut(.defaultAction)
        case .sentWithQuestion:
            ClickyStripHintText(text: "Click an image to edit it, or remove it to ask again")

            Spacer(minLength: 16)

            ClickyQuietButton(title: "Ask again without screen") {
                previewState.onSendWithoutScreen()
            }
        case .noScreenSent:
            ClickyStripHintText(text: "This question didn't seem to need it")

            Spacer(minLength: 16)

            ClickyQuietButton(title: "Ask again with my screen") {
                previewState.onSendScreensAfterAll()
            }
        }
    }

    private var imageCountDescription: String {
        previewState.previewItems.count == 1 ? "1 image" : "\(previewState.previewItems.count) images"
    }
}

/// One thumbnail with its name underneath and, on hover, buttons to edit it
/// or remove it from what's sent.
private struct SentScreenImageThumbnailView: View {
    let previewItem: SentScreenImagesPreviewItem
    let onRemoveImage: () -> Void
    let onEditImage: () -> Void

    @State private var isHovered = false

    /// Keeps very wide images (two screens side by side) from making the
    /// strip wider than a screen.
    private let maximumThumbnailWidthInPoints: CGFloat = 220
    private let thumbnailCornerRadius: CGFloat = 8

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topTrailing) {
                Image(nsImage: previewItem.thumbnailImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: maximumThumbnailWidthInPoints,
                           maxHeight: SentScreenImagesPreviewPanelManager.thumbnailHeightInPoints)
                    .clipShape(RoundedRectangle(cornerRadius: thumbnailCornerRadius, style: .continuous))
                    // A hairline at rest; a Clicky blue ring on hover says
                    // "click to edit" without any extra chrome.
                    .overlay(
                        RoundedRectangle(cornerRadius: thumbnailCornerRadius, style: .continuous)
                            .strokeBorder(
                                isHovered && previewItem.canBeEdited ? ClickyPanelStyle.brandBlue : ClickyPanelStyle.panelEdge,
                                lineWidth: isHovered && previewItem.canBeEdited ? 2 : 1
                            )
                    )
                    // Always shown: what Clicky covered on its own is part
                    // of the receipt, not a hover detail.
                    .overlay(alignment: .bottomLeading) {
                        if previewItem.automaticallyHiddenAreaCount > 0 {
                            automaticallyHiddenAreasLabel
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
                            ClickyFloatingIconButton(
                                systemImageName: "crop",
                                helpText: "Crop or hide parts",
                                action: onEditImage
                            )
                        }

                        ClickyFloatingIconButton(
                            systemImageName: "xmark",
                            helpText: "Don't send this image",
                            action: onRemoveImage
                        )
                    }
                    .padding(6)
                }
            }
            .animation(.easeOut(duration: 0.12), value: isHovered)

            Text(previewItem.hasUserEdits ? "\(previewItem.descriptionForUser), edited" : previewItem.descriptionForUser)
                .font(.system(size: 11))
                .foregroundColor(ClickyPanelStyle.secondaryText)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: maximumThumbnailWidthInPoints, alignment: .leading)
        }
        .onHover { isHovering in
            isHovered = isHovering
        }
    }

    /// A small white label on the picture: readable on any screenshot, and
    /// amber text marks it as something Clicky did on its own.
    private var automaticallyHiddenAreasLabel: some View {
        HStack(spacing: 3) {
            Image(systemName: "lock.fill")
                .font(.system(size: 8, weight: .semibold))
            Text("\(previewItem.automaticallyHiddenAreaCount) hidden")
                .font(.system(size: 10, weight: .semibold))
        }
        .foregroundColor(ClickyPanelStyle.warningText)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(Color.white.opacity(0.94))
        )
        .shadow(color: Color.black.opacity(0.12), radius: 1, y: 0.5)
        .padding(6)
        .allowsHitTesting(false)
        .help("Clicky covered things that looked private")
    }
}

// MARK: - Shared Strip Building Blocks

extension View {
    /// The light, translucent surface the strip and its editor sit on, the
    /// same material and white wash as the menu bar panel.
    func clickyLightSurface() -> some View {
        self
            .background(
                ZStack {
                    PanelVisualEffectBackground()
                    ClickyPanelStyle.panelWhiteWash
                }
            )
            .clipShape(RoundedRectangle(cornerRadius: ClickyPanelStyle.panelCornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: ClickyPanelStyle.panelCornerRadius, style: .continuous)
                    .strokeBorder(ClickyPanelStyle.panelEdge, lineWidth: 0.5)
            )
            .environment(\.colorScheme, .light)
    }
}

/// The bottom bar of the strip and the editor, like the panel's action bar:
/// a hairline on top, a faint fill, and its content in one row.
struct ClickyStripActionBar<ActionBarContent: View>: View {
    @ViewBuilder let content: () -> ActionBarContent

    var body: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(ClickyPanelStyle.separator)
                .frame(height: 1)

            HStack(spacing: 8) {
                content()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ClickyPanelStyle.actionBarFill)
        }
    }
}

struct ClickyStripHintText: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundColor(ClickyPanelStyle.tertiaryText)
            .lineLimit(1)
    }
}

/// The main button of the strip or editor (Send, Done): Clicky blue. With
/// `showsReturnKeyHint` it shows a small ↩ so the Return shortcut is
/// discoverable, as Raycast does.
struct ClickyFilledButton: View {
    let title: String
    var showsReturnKeyHint: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                if showsReturnKeyHint {
                    Text("↩")
                        .font(.system(size: 11, weight: .medium))
                        .opacity(0.7)
                }
            }
            .foregroundColor(.white)
            .padding(.horizontal, 12)
            .frame(height: 26)
        }
        .buttonStyle(PanelFilledButtonStyle(cornerRadius: 7))
        .pointerCursor()
    }
}

/// A secondary button: white with a thin edge, grey fill on hover.
struct ClickyQuietButton: View {
    let title: String
    var isEnabled: Bool = true
    let action: () -> Void

    @State private var isHovering: Bool = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(ClickyPanelStyle.primaryText)
                .padding(.horizontal, 11)
                .frame(height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(isHovering && isEnabled ? Color(white: 0.96) : ClickyPanelStyle.fieldFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(ClickyPanelStyle.fieldEdge, lineWidth: 1)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.45)
        .onHover { isHoveringNow in
            isHovering = isHoveringNow
        }
        .pointerCursor(isEnabled: isEnabled)
    }
}

/// A small white round button that floats on a picture (edit, remove), with
/// a soft shadow so it reads on any screenshot.
private struct ClickyFloatingIconButton: View {
    let systemImageName: String
    let helpText: String
    let action: () -> Void

    @State private var isHovering: Bool = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImageName)
                .font(.system(size: 9.5, weight: .bold))
                .foregroundColor(isHovering ? ClickyPanelStyle.brandBlueForText : ClickyPanelStyle.primaryText)
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color.white))
                .shadow(color: Color.black.opacity(0.18), radius: 2, y: 1)
        }
        .buttonStyle(.plain)
        .onHover { isHoveringNow in
            isHovering = isHoveringNow
        }
        .pointerCursor()
        .help(helpText)
    }
}
