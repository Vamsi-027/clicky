//
//  CompanionPanelView.swift
//  leanring-buddy
//
//  The SwiftUI content hosted inside the menu bar panel. Shows the companion
//  voice status, push-to-talk shortcut, and quick settings. Designed to feel
//  like Loom's recording panel — dark, rounded, minimal, and special.
//

import AVFoundation
import SwiftUI

struct CompanionPanelView: View {
    @ObservedObject var companionManager: CompanionManager
    @State private var emailInput: String = ""
    /// Text in the API key field. Cleared once the key is saved so the key
    /// is never left sitting in the panel.
    @State private var pastedAPIKeyInput: String = ""
    @State private var isNeverSendListExpanded: Bool = false
    @State private var neverSendEntryInput: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            panelHeader
            Divider()
                .background(DS.Colors.borderSubtle)
                .padding(.horizontal, 16)

            permissionsCopySection
                .padding(.top, 16)
                .padding(.horizontal, 16)

            if companionManager.hasCompletedOnboarding && companionManager.allPermissionsGranted {
                Spacer()
                    .frame(height: 12)

                chatProviderSection
                    .padding(.horizontal, 16)
            }

            if !companionManager.allPermissionsGranted {
                Spacer()
                    .frame(height: 16)

                settingsSection
                    .padding(.horizontal, 16)
            }

            if !companionManager.hasCompletedOnboarding && companionManager.allPermissionsGranted {
                Spacer()
                    .frame(height: 16)

                startButton
                    .padding(.horizontal, 16)
            }

            if companionManager.hasCompletedOnboarding && companionManager.allPermissionsGranted {
                Spacer()
                    .frame(height: 12)

                alwaysSendAllScreensToggleRow
                    .padding(.horizontal, 16)

                Spacer()
                    .frame(height: 8)

                sentScreenImagesReviewModeRow
                    .padding(.horizontal, 16)

                Spacer()
                    .frame(height: 8)

                hideSensitiveInfoToggleRow
                    .padding(.horizontal, 16)

                Spacer()
                    .frame(height: 8)

                neverSendListSection
                    .padding(.horizontal, 16)

                Spacer()
                    .frame(height: 8)

                drawingSoundsToggleRow
                    .padding(.horizontal, 16)
            }

            // Show Clicky toggle — hidden for now
            // if companionManager.hasCompletedOnboarding && companionManager.allPermissionsGranted {
            //     Spacer()
            //         .frame(height: 16)
            //
            //     showClickyCursorToggleRow
            //         .padding(.horizontal, 16)
            // }

            if companionManager.hasCompletedOnboarding && companionManager.allPermissionsGranted {
                Spacer()
                    .frame(height: 16)

                feedbackButton
                    .padding(.horizontal, 16)
            }

            Spacer()
                .frame(height: 12)

            Divider()
                .background(DS.Colors.borderSubtle)
                .padding(.horizontal, 16)

            footerSection
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
        }
        .frame(width: 320)
        .background(panelBackground)
    }

    // MARK: - Header

    private var panelHeader: some View {
        HStack {
            HStack(spacing: 8) {
                // Animated status dot
                Circle()
                    .fill(statusDotColor)
                    .frame(width: 8, height: 8)
                    .shadow(color: statusDotColor.opacity(0.6), radius: 4)

                Text("Clicky")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(DS.Colors.textPrimary)
            }

            Spacer()

            Text(statusText)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(DS.Colors.textTertiary)

            Button(action: {
                NotificationCenter.default.post(name: .clickyDismissPanel, object: nil)
            }) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(DS.Colors.textTertiary)
                    .frame(width: 20, height: 20)
                    .background(
                        Circle()
                            .fill(Color.white.opacity(0.08))
                    )
            }
            .buttonStyle(.plain)
            .pointerCursor()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    // MARK: - Permissions Copy

    @ViewBuilder
    private var permissionsCopySection: some View {
        if companionManager.hasCompletedOnboarding && companionManager.allPermissionsGranted {
            Text("Hold Control+Option to talk.")
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(DS.Colors.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else if companionManager.allPermissionsGranted && !companionManager.hasSubmittedEmail {
            VStack(alignment: .leading, spacing: 4) {
                Text("Drop your email to get started.")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(DS.Colors.textSecondary)
                Text("If I keep building this, I'll keep you in the loop.")
                    .font(.system(size: 11))
                    .foregroundColor(DS.Colors.textTertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else if companionManager.allPermissionsGranted {
            Text("You're all set. Hit Start to meet Clicky.")
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(DS.Colors.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else if companionManager.hasCompletedOnboarding {
            // Permissions were revoked after onboarding — tell user to re-grant
            VStack(alignment: .leading, spacing: 6) {
                Text("Permissions needed")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(DS.Colors.textSecondary)

                Text("Some permissions were revoked. Grant all four below to keep using Clicky.")
                    .font(.system(size: 11))
                    .foregroundColor(DS.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Text("Hi, this is Clicky.")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(DS.Colors.textSecondary)

                Text("An AI buddy that helps you learn stuff as you use your computer.")
                    .font(.system(size: 11))
                    .foregroundColor(DS.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)

                Text("Nothing runs in the background. Clicky will only take a screenshot when you press the hot key. So, you can give that permission in peace. If you are still sus, eh, I can't do much there champ.")
                    .font(.system(size: 11))
                    .foregroundColor(Color(red: 0.9, green: 0.4, blue: 0.4))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Email + Start Button

    @ViewBuilder
    private var startButton: some View {
        if !companionManager.hasCompletedOnboarding && companionManager.allPermissionsGranted {
            if !companionManager.hasSubmittedEmail {
                VStack(spacing: 8) {
                    TextField("Enter your email", text: $emailInput)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                        .foregroundColor(DS.Colors.textPrimary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                                .fill(Color.white.opacity(0.08))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                                .stroke(DS.Colors.borderSubtle, lineWidth: 0.5)
                        )

                    Button(action: {
                        companionManager.submitEmail(emailInput)
                    }) {
                        Text("Submit")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(DS.Colors.textOnAccent)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(
                                RoundedRectangle(cornerRadius: DS.CornerRadius.large, style: .continuous)
                                    .fill(emailInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                          ? DS.Colors.accent.opacity(0.4)
                                          : DS.Colors.accent)
                            )
                    }
                    .buttonStyle(.plain)
                    .pointerCursor()
                    .disabled(emailInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            } else {
                Button(action: {
                    companionManager.triggerOnboarding()
                }) {
                    Text("Start")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(DS.Colors.textOnAccent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(
                            RoundedRectangle(cornerRadius: DS.CornerRadius.large, style: .continuous)
                                .fill(DS.Colors.accent)
                        )
                }
                .buttonStyle(.plain)
                .pointerCursor()
            }
        }
    }

    // MARK: - Permissions

    private var settingsSection: some View {
        VStack(spacing: 2) {
            Text("PERMISSIONS")
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .foregroundColor(DS.Colors.textTertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 6)

            microphonePermissionRow

            accessibilityPermissionRow

            screenRecordingPermissionRow

            if companionManager.hasScreenRecordingPermission {
                screenContentPermissionRow
            }

        }
    }

    private var accessibilityPermissionRow: some View {
        let isGranted = companionManager.hasAccessibilityPermission
        return HStack {
            HStack(spacing: 8) {
                Image(systemName: "hand.raised")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(isGranted ? DS.Colors.textTertiary : DS.Colors.warning)
                    .frame(width: 16)

                Text("Accessibility")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(DS.Colors.textSecondary)
            }

            Spacer()

            if isGranted {
                HStack(spacing: 4) {
                    Circle()
                        .fill(DS.Colors.success)
                        .frame(width: 6, height: 6)
                    Text("Granted")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(DS.Colors.success)
                }
            } else {
                HStack(spacing: 6) {
                    Button(action: {
                        // Triggers the system accessibility prompt (AXIsProcessTrustedWithOptions)
                        // on first attempt, then opens System Settings on subsequent attempts.
                        WindowPositionManager.requestAccessibilityPermission()
                    }) {
                        Text("Grant")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(DS.Colors.textOnAccent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(
                                Capsule()
                                    .fill(DS.Colors.accent)
                            )
                    }
                    .buttonStyle(.plain)
                    .pointerCursor()

                    Button(action: {
                        // Reveals the app in Finder so the user can drag it into
                        // the Accessibility list if it doesn't appear automatically
                        // (common with unsigned dev builds).
                        WindowPositionManager.revealAppInFinder()
                        WindowPositionManager.openAccessibilitySettings()
                    }) {
                        Text("Find App")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(DS.Colors.textSecondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(
                                Capsule()
                                    .stroke(DS.Colors.borderSubtle, lineWidth: 0.8)
                            )
                    }
                    .buttonStyle(.plain)
                    .pointerCursor()
                }
            }
        }
        .padding(.vertical, 6)
    }

    private var screenRecordingPermissionRow: some View {
        let isGranted = companionManager.hasScreenRecordingPermission
        return HStack {
            HStack(spacing: 8) {
                Image(systemName: "rectangle.dashed.badge.record")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(isGranted ? DS.Colors.textTertiary : DS.Colors.warning)
                    .frame(width: 16)

                VStack(alignment: .leading, spacing: 1) {
                    Text("Screen Recording")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(DS.Colors.textSecondary)

                    Text(isGranted
                         ? "Only takes a screenshot when you use the hotkey"
                         : "Quit and reopen after granting")
                        .font(.system(size: 10))
                        .foregroundColor(DS.Colors.textTertiary)
                }
            }

            Spacer()

            if isGranted {
                HStack(spacing: 4) {
                    Circle()
                        .fill(DS.Colors.success)
                        .frame(width: 6, height: 6)
                    Text("Granted")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(DS.Colors.success)
                }
            } else {
                Button(action: {
                    // Triggers the native macOS screen recording prompt on first
                    // attempt (auto-adds app to the list), then opens System Settings
                    // on subsequent attempts.
                    WindowPositionManager.requestScreenRecordingPermission()
                }) {
                    Text("Grant")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(DS.Colors.textOnAccent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(
                            Capsule()
                                .fill(DS.Colors.accent)
                        )
                }
                .buttonStyle(.plain)
                .pointerCursor()
            }
        }
        .padding(.vertical, 6)
    }

    private var screenContentPermissionRow: some View {
        let isGranted = companionManager.hasScreenContentPermission
        return HStack {
            HStack(spacing: 8) {
                Image(systemName: "eye")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(isGranted ? DS.Colors.textTertiary : DS.Colors.warning)
                    .frame(width: 16)

                Text("Screen Content")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(DS.Colors.textSecondary)
            }

            Spacer()

            if isGranted {
                HStack(spacing: 4) {
                    Circle()
                        .fill(DS.Colors.success)
                        .frame(width: 6, height: 6)
                    Text("Granted")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(DS.Colors.success)
                }
            } else {
                Button(action: {
                    companionManager.requestScreenContentPermission()
                }) {
                    Text("Grant")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(DS.Colors.textOnAccent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(
                            Capsule()
                                .fill(DS.Colors.accent)
                        )
                }
                .buttonStyle(.plain)
                .pointerCursor()
            }
        }
        .padding(.vertical, 6)
    }

    private var microphonePermissionRow: some View {
        let isGranted = companionManager.hasMicrophonePermission
        return HStack {
            HStack(spacing: 8) {
                Image(systemName: "mic")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(isGranted ? DS.Colors.textTertiary : DS.Colors.warning)
                    .frame(width: 16)

                Text("Microphone")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(DS.Colors.textSecondary)
            }

            Spacer()

            if isGranted {
                HStack(spacing: 4) {
                    Circle()
                        .fill(DS.Colors.success)
                        .frame(width: 6, height: 6)
                    Text("Granted")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(DS.Colors.success)
                }
            } else {
                Button(action: {
                    // Triggers the native macOS microphone permission dialog on
                    // first attempt. If already denied, opens System Settings.
                    let status = AVCaptureDevice.authorizationStatus(for: .audio)
                    if status == .notDetermined {
                        AVCaptureDevice.requestAccess(for: .audio) { _ in }
                    } else {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }) {
                    Text("Grant")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(DS.Colors.textOnAccent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(
                            Capsule()
                                .fill(DS.Colors.accent)
                        )
                }
                .buttonStyle(.plain)
                .pointerCursor()
            }
        }
        .padding(.vertical, 6)
    }

    private func permissionRow(
        label: String,
        iconName: String,
        isGranted: Bool,
        settingsURL: String
    ) -> some View {
        HStack {
            HStack(spacing: 8) {
                Image(systemName: iconName)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(isGranted ? DS.Colors.textTertiary : DS.Colors.warning)
                    .frame(width: 16)

                Text(label)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(DS.Colors.textSecondary)
            }

            Spacer()

            if isGranted {
                HStack(spacing: 4) {
                    Circle()
                        .fill(DS.Colors.success)
                        .frame(width: 6, height: 6)
                    Text("Granted")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(DS.Colors.success)
                }
            } else {
                Button(action: {
                    if let url = URL(string: settingsURL) {
                        NSWorkspace.shared.open(url)
                    }
                }) {
                    Text("Grant")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(DS.Colors.textOnAccent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(
                            Capsule()
                                .fill(DS.Colors.accent)
                        )
                }
                .buttonStyle(.plain)
                .pointerCursor()
            }
        }
        .padding(.vertical, 6)
    }



    // MARK: - Always Send All Screens Toggle

    /// Off by default: Clicky decides on the Mac which screen or window each
    /// question needs and sends only that. On: every display is sent in
    /// full on every question, the way Clicky worked before.
    private var alwaysSendAllScreensToggleRow: some View {
        HStack {
            HStack(spacing: 8) {
                Image(systemName: "rectangle.on.rectangle")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(DS.Colors.textTertiary)
                    .frame(width: 16)

                VStack(alignment: .leading, spacing: 1) {
                    Text("Always send all my screens")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(DS.Colors.textSecondary)

                    Text(companionManager.isAlwaysSendingAllScreens
                         ? "Every screen goes with every question"
                         : "Only the screen or window a question needs")
                        .font(.system(size: 11))
                        .foregroundColor(DS.Colors.textTertiary)
                }
            }

            Spacer()

            Toggle("", isOn: Binding(
                get: { companionManager.isAlwaysSendingAllScreens },
                set: { companionManager.setAlwaysSendingAllScreens($0) }
            ))
            .toggleStyle(.switch)
            .labelsHidden()
            .tint(DS.Colors.accent)
            .scaleEffect(0.8)
            .pointerCursor()
        }
        .padding(.vertical, 4)
    }

    // MARK: - Hide Sensitive Info Toggle

    /// On by default: card numbers, keys, codes, password manager windows
    /// and notification banners are covered on the Mac before any image is
    /// uploaded. See SensitiveScreenAreaDetector.swift.
    private var hideSensitiveInfoToggleRow: some View {
        HStack {
            HStack(spacing: 8) {
                Image(systemName: "lock.shield")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(DS.Colors.textTertiary)
                    .frame(width: 16)

                VStack(alignment: .leading, spacing: 1) {
                    Text("Hide secrets before sending")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(DS.Colors.textSecondary)

                    Text(companionManager.isHidingSensitiveInfoBeforeSending
                         ? "Cards, keys, codes and password apps are covered on your Mac"
                         : "Images are sent as captured")
                        .font(.system(size: 11))
                        .foregroundColor(DS.Colors.textTertiary)
                }
            }

            Spacer()

            Toggle("", isOn: Binding(
                get: { companionManager.isHidingSensitiveInfoBeforeSending },
                set: { companionManager.setHidingSensitiveInfoBeforeSending($0) }
            ))
            .toggleStyle(.switch)
            .labelsHidden()
            .tint(DS.Colors.accent)
            .scaleEffect(0.8)
            .pointerCursor()
        }
        .padding(.vertical, 4)
    }

    // MARK: - Drawing Sounds Toggle

    /// Off by default: soft sounds as Clicky draws on screen. See
    /// ScreenDrawingPenSound in ScreenDrawingConductor.swift.
    private var drawingSoundsToggleRow: some View {
        HStack {
            HStack(spacing: 8) {
                Image(systemName: "pencil.and.scribble")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(DS.Colors.textTertiary)
                    .frame(width: 16)

                VStack(alignment: .leading, spacing: 1) {
                    Text("Drawing sounds")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(DS.Colors.textSecondary)

                    Text("Soft pen sounds while Clicky draws on screen")
                        .font(.system(size: 11))
                        .foregroundColor(DS.Colors.textTertiary)
                }
            }

            Spacer()

            Toggle("", isOn: Binding(
                get: { companionManager.isPlayingDrawingSounds },
                set: { companionManager.setPlayingDrawingSounds($0) }
            ))
            .toggleStyle(.switch)
            .labelsHidden()
            .tint(DS.Colors.accent)
            .scaleEffect(0.8)
            .pointerCursor()
        }
        .padding(.vertical, 4)
    }

    // MARK: - Never Send List

    /// Apps and websites whose windows are left out of every screenshot
    /// (not just covered). Collapsed to one row; "Edit" shows the list.
    /// See ScreenCaptureExclusion.swift.
    private var neverSendListSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                HStack(spacing: 8) {
                    Image(systemName: "hand.raised")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(DS.Colors.textTertiary)
                        .frame(width: 16)

                    VStack(alignment: .leading, spacing: 1) {
                        Text("Never send these apps or sites")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(DS.Colors.textSecondary)

                        Text("\(companionManager.neverSendListEntries.count) left out of screenshots, plus private windows")
                            .font(.system(size: 11))
                            .foregroundColor(DS.Colors.textTertiary)
                    }
                }

                Spacer()

                smallTextButton(title: isNeverSendListExpanded ? "Done" : "Edit") {
                    isNeverSendListExpanded.toggle()
                }
            }
            .padding(.vertical, 4)

            if isNeverSendListExpanded {
                neverSendListEditor
            }
        }
    }

    private var neverSendListEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                TextField("App name or website, like chase.com", text: $neverSendEntryInput)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundColor(DS.Colors.textPrimary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                            .fill(Color.white.opacity(0.08))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                            .stroke(DS.Colors.borderSubtle, lineWidth: 0.5)
                    )
                    .onSubmit {
                        addTypedNeverSendEntry()
                    }

                let isNeverSendEntryInputEmpty = neverSendEntryInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                Button(action: {
                    addTypedNeverSendEntry()
                }) {
                    Text("Add")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(DS.Colors.textOnAccent)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                                .fill(isNeverSendEntryInputEmpty ? DS.Colors.accent.opacity(0.4) : DS.Colors.accent)
                        )
                }
                .buttonStyle(.plain)
                .pointerCursor(isEnabled: !isNeverSendEntryInputEmpty)
                .disabled(isNeverSendEntryInputEmpty)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(companionManager.neverSendListEntries, id: \.self) { neverSendEntry in
                        NeverSendListEntryRow(
                            neverSendEntry: neverSendEntry,
                            onRemove: {
                                companionManager.removeNeverSendListEntry(neverSendEntry)
                            }
                        )
                    }
                }
            }
            .frame(maxHeight: 150)

            HStack {
                Text("Browser tabs are matched by their address.")
                    .font(.system(size: 11))
                    .foregroundColor(DS.Colors.textTertiary)
                Spacer()
                smallTextButton(title: "Reset to defaults") {
                    companionManager.resetNeverSendListToDefaults()
                }
            }
        }
        .padding(.leading, 24)
    }

    private func addTypedNeverSendEntry() {
        companionManager.addNeverSendListEntry(neverSendEntryInput)
        neverSendEntryInput = ""
    }

    // MARK: - Show What Clicky Sends

    /// Off, "Show while sending" (default: a strip of the images sent with
    /// each question, no added wait) or "Ask before sending" (nothing is
    /// uploaded until the user presses Send in the strip).
    private var sentScreenImagesReviewModeRow: some View {
        HStack {
            HStack(spacing: 8) {
                Image(systemName: "eye")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(DS.Colors.textTertiary)
                    .frame(width: 16)

                VStack(alignment: .leading, spacing: 1) {
                    Text("Show what Clicky sends")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(DS.Colors.textSecondary)

                    Text(companionManager.sentScreenImagesReviewMode.explanationForSettings)
                        .font(.system(size: 11))
                        .foregroundColor(DS.Colors.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer()

            Menu {
                ForEach(SentScreenImagesReviewMode.allCases, id: \.self) { reviewMode in
                    Button(action: {
                        companionManager.setSentScreenImagesReviewMode(reviewMode)
                    }) {
                        if reviewMode == companionManager.sentScreenImagesReviewMode {
                            Label(reviewMode.displayNameForSettings, systemImage: "checkmark")
                        } else {
                            Text(reviewMode.displayNameForSettings)
                        }
                    }
                }
            } label: {
                menuLabel(text: companionManager.sentScreenImagesReviewMode.displayNameForSettings)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .pointerCursor()
        }
        .padding(.vertical, 4)
    }

    // MARK: - Show Clicky Cursor Toggle

    private var showClickyCursorToggleRow: some View {
        HStack {
            HStack(spacing: 8) {
                Image(systemName: "cursorarrow")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(DS.Colors.textTertiary)
                    .frame(width: 16)

                Text("Show Clicky")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(DS.Colors.textSecondary)
            }

            Spacer()

            Toggle("", isOn: Binding(
                get: { companionManager.isClickyCursorEnabled },
                set: { companionManager.setClickyCursorEnabled($0) }
            ))
            .toggleStyle(.switch)
            .labelsHidden()
            .tint(DS.Colors.accent)
            .scaleEffect(0.8)
        }
        .padding(.vertical, 4)
    }

    private var speechToTextProviderRow: some View {
        HStack {
            HStack(spacing: 8) {
                Image(systemName: "mic.badge.waveform")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(DS.Colors.textTertiary)
                    .frame(width: 16)

                Text("Speech to Text")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(DS.Colors.textSecondary)
            }

            Spacer()

            Text(companionManager.buddyDictationManager.transcriptionProviderDisplayName)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(DS.Colors.textTertiary)
        }
        .padding(.vertical, 4)
    }

    // MARK: - Chat Provider

    /// Where answers come from: the ChatGPT plan sign-in, a pasted API key,
    /// or the Clicky Worker, plus the model picker for that provider.
    private var chatProviderSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            chatProviderPickerRow

            switch companionManager.selectedChatProviderKind {
            case .chatGPTSignIn:
                chatGPTSignInContent
            case .openAIAPIKey, .anthropicAPIKey, .geminiAPIKey:
                pastedAPIKeyContent(for: companionManager.selectedChatProviderKind)
            case .clickyWorker:
                EmptyView()
            }

            if !companionManager.availableChatModelOptions.isEmpty {
                modelPickerRow
            }
        }
        .padding(.vertical, 4)
    }

    private var chatProviderPickerRow: some View {
        HStack {
            Text("Answers from")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(DS.Colors.textSecondary)

            Spacer()

            Menu {
                ForEach(BuddyChatProviderKind.allCases) { providerKind in
                    Button(action: {
                        pastedAPIKeyInput = ""
                        companionManager.setSelectedChatProviderKind(providerKind)
                    }) {
                        if providerKind == companionManager.selectedChatProviderKind {
                            Label(providerKind.displayName, systemImage: "checkmark")
                        } else {
                            Text(providerKind.displayName)
                        }
                    }
                }
            } label: {
                menuLabel(text: companionManager.selectedChatProviderKind.displayName)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .pointerCursor()
        }
    }

    // MARK: - Sign in with ChatGPT

    @ViewBuilder
    private var chatGPTSignInContent: some View {
        let chatGPTSignInManager = companionManager.chatGPTSignInManager

        VStack(alignment: .leading, spacing: 8) {
            if chatGPTSignInManager.isSigningIn {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Finish signing in in your browser…")
                        .font(.system(size: 11))
                        .foregroundColor(DS.Colors.textTertiary)
                    Spacer()
                    smallTextButton(title: "Cancel") {
                        chatGPTSignInManager.cancelSignIn()
                    }
                }
            } else if chatGPTSignInManager.isSignedIn {
                HStack(spacing: 6) {
                    Circle()
                        .fill(chatGPTSignInManager.isPlanUsageEnabled ? DS.Colors.success : DS.Colors.warning)
                        .frame(width: 6, height: 6)
                    Text(chatGPTSignInManager.signedInAccountEmail ?? "Signed in")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(DS.Colors.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    smallTextButton(title: "Sign out") {
                        chatGPTSignInManager.signOut()
                    }
                }

                if chatGPTSignInManager.isPlanUsageEnabled {
                    HStack {
                        Text("Using your ChatGPT plan")
                            .font(.system(size: 11))
                            .foregroundColor(DS.Colors.textTertiary)
                        Spacer()
                        smallTextButton(title: "Manage usage") {
                            NSWorkspace.shared.open(ChatGPTSignInManager.manageUsagePageURL)
                        }
                    }
                } else {
                    Text("ChatGPT plan usage isn't allowed for Clicky yet.")
                        .font(.system(size: 11))
                        .foregroundColor(DS.Colors.warning)
                    primaryActionButton(title: "Allow plan usage") {
                        chatGPTSignInManager.startSignIn(forceConsentScreen: true)
                    }
                }
            } else {
                Text("Use your ChatGPT Plus or Pro plan. No API key needed.")
                    .font(.system(size: 11))
                    .foregroundColor(DS.Colors.textTertiary)
                primaryActionButton(title: "Continue with ChatGPT") {
                    chatGPTSignInManager.startSignIn()
                }
            }

            if let lastSignInErrorMessage = chatGPTSignInManager.lastSignInErrorMessage {
                Text(lastSignInErrorMessage)
                    .font(.system(size: 11))
                    .foregroundColor(DS.Colors.destructiveText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Pasted API Key

    @ViewBuilder
    private func pastedAPIKeyContent(for providerKind: BuddyChatProviderKind) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if companionManager.providerKindsWithSavedAPIKey.contains(providerKind) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(DS.Colors.success)
                        .frame(width: 6, height: 6)
                    Text("Key saved ••••\(companionManager.savedAPIKeySuffix(for: providerKind) ?? "")")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(DS.Colors.textSecondary)
                    Spacer()
                    smallTextButton(title: "Remove") {
                        companionManager.removeAPIKey(for: providerKind)
                    }
                }
            } else {
                HStack(spacing: 6) {
                    SecureField(providerKind.apiKeyFieldPlaceholder, text: $pastedAPIKeyInput)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .foregroundColor(DS.Colors.textPrimary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                                .fill(Color.white.opacity(0.08))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                                .stroke(DS.Colors.borderSubtle, lineWidth: 0.5)
                        )
                        .onSubmit {
                            savePastedAPIKey(for: providerKind)
                        }

                    let isPastedAPIKeyEmpty = pastedAPIKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    Button(action: {
                        savePastedAPIKey(for: providerKind)
                    }) {
                        Text("Save")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(DS.Colors.textOnAccent)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(
                                RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                                    .fill(isPastedAPIKeyEmpty ? DS.Colors.accent.opacity(0.4) : DS.Colors.accent)
                            )
                    }
                    .buttonStyle(.plain)
                    .pointerCursor(isEnabled: !isPastedAPIKeyEmpty)
                    .disabled(isPastedAPIKeyEmpty)
                }

                HStack {
                    Text("Stored in your Mac's Keychain.")
                        .font(.system(size: 11))
                        .foregroundColor(DS.Colors.textTertiary)
                    Spacer()
                    if let apiKeyCreationPageURL = providerKind.apiKeyCreationPageURL {
                        smallTextButton(title: "Get a key") {
                            NSWorkspace.shared.open(apiKeyCreationPageURL)
                        }
                    }
                }
            }
        }
    }

    private func savePastedAPIKey(for providerKind: BuddyChatProviderKind) {
        companionManager.saveAPIKey(pastedAPIKeyInput, for: providerKind)
        pastedAPIKeyInput = ""
    }

    // MARK: - Model Picker

    private var modelPickerRow: some View {
        let effectiveSelectedModelIdentifier = companionManager.effectiveSelectedModelIdentifier
        let selectedModelDisplayName = companionManager.availableChatModelOptions
            .first(where: { $0.modelIdentifier == effectiveSelectedModelIdentifier })?
            .displayName ?? effectiveSelectedModelIdentifier

        return HStack {
            Text("Model")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(DS.Colors.textSecondary)

            Spacer()

            Menu {
                ForEach(companionManager.availableChatModelOptions) { modelOption in
                    Button(action: {
                        companionManager.setSelectedModel(modelOption.modelIdentifier)
                    }) {
                        if modelOption.modelIdentifier == effectiveSelectedModelIdentifier {
                            Label(modelOption.displayName, systemImage: "checkmark")
                        } else {
                            Text(modelOption.displayName)
                        }
                    }
                }
            } label: {
                menuLabel(text: selectedModelDisplayName)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .pointerCursor()
        }
    }

    // MARK: - Chat Provider Building Blocks

    /// Pill-shaped label for the provider and model menus, matching the old
    /// segmented model picker's look.
    private func menuLabel(text: String) -> some View {
        HStack(spacing: 4) {
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(DS.Colors.textPrimary)
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 8, weight: .semibold))
                .foregroundColor(DS.Colors.textTertiary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.white.opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(DS.Colors.borderSubtle, lineWidth: 0.5)
        )
    }

    private func primaryActionButton(title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(DS.Colors.textOnAccent)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                        .fill(DS.Colors.accent)
                )
        }
        .buttonStyle(.plain)
        .pointerCursor()
    }

    private func smallTextButton(title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(DS.Colors.textTertiary)
                .underline()
        }
        .buttonStyle(.plain)
        .pointerCursor()
    }

    // MARK: - Feedback Button

    private var feedbackButton: some View {
        Button(action: {
            if let url = URL(string: "https://github.com/Vamsi-027/clicky/issues") {
                NSWorkspace.shared.open(url)
            }
        }) {
            HStack(spacing: 8) {
                Image(systemName: "bubble.left.fill")
                    .font(.system(size: 12, weight: .medium))

                VStack(alignment: .leading, spacing: 2) {
                    Text("Got feedback? Open an issue")
                        .font(.system(size: 12, weight: .semibold))
                    Text("Bugs, ideas, anything — on GitHub.")
                        .font(.system(size: 10))
                        .foregroundColor(DS.Colors.textTertiary)
                }
            }
            .foregroundColor(DS.Colors.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                    .fill(Color.white.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                    .stroke(DS.Colors.borderSubtle, lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
        .pointerCursor()
    }

    // MARK: - Footer

    private var footerSection: some View {
        HStack {
            Button(action: {
                NSApp.terminate(nil)
            }) {
                HStack(spacing: 6) {
                    Image(systemName: "power")
                        .font(.system(size: 11, weight: .medium))
                    Text("Quit Clicky")
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundColor(DS.Colors.textTertiary)
            }
            .buttonStyle(.plain)
            .pointerCursor()

            if companionManager.hasCompletedOnboarding {
                Spacer()

                Button(action: {
                    companionManager.replayOnboarding()
                }) {
                    HStack(spacing: 6) {
                        Image(systemName: "play.circle")
                            .font(.system(size: 11, weight: .medium))
                        Text("Watch Onboarding Again")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .foregroundColor(DS.Colors.textTertiary)
                }
                .buttonStyle(.plain)
                .pointerCursor()
            }
        }
    }

    // MARK: - Visual Helpers

    private var panelBackground: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(DS.Colors.background)
            .shadow(color: Color.black.opacity(0.5), radius: 20, x: 0, y: 10)
            .shadow(color: Color.black.opacity(0.3), radius: 4, x: 0, y: 2)
    }

    private var statusDotColor: Color {
        if !companionManager.isOverlayVisible {
            return DS.Colors.textTertiary
        }
        switch companionManager.voiceState {
        case .idle:
            return DS.Colors.success
        case .listening:
            return DS.Colors.blue400
        case .processing, .responding:
            return DS.Colors.blue400
        }
    }

    private var statusText: String {
        if !companionManager.hasCompletedOnboarding || !companionManager.allPermissionsGranted {
            return "Setup"
        }
        if !companionManager.isOverlayVisible {
            return "Ready"
        }
        switch companionManager.voiceState {
        case .idle:
            return "Active"
        case .listening:
            return "Listening"
        case .processing:
            return "Processing"
        case .responding:
            return "Responding"
        }
    }

}

/// One entry of the "Never send these apps or sites" list, with a remove
/// button that brightens on hover.
private struct NeverSendListEntryRow: View {
    let neverSendEntry: String
    let onRemove: () -> Void

    @State private var isHoveringRemoveButton: Bool = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: NeverSendList.isWebsiteEntry(neverSendEntry) ? "globe" : "app")
                .font(.system(size: 10))
                .foregroundColor(DS.Colors.textTertiary)
                .frame(width: 14)

            Text(neverSendEntry)
                .font(.system(size: 12))
                .foregroundColor(DS.Colors.textSecondary)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer()

            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(isHoveringRemoveButton ? DS.Colors.textPrimary : DS.Colors.textTertiary)
                    .frame(width: 18, height: 18)
                    .background(
                        Circle()
                            .fill(Color.white.opacity(isHoveringRemoveButton ? 0.12 : 0))
                    )
            }
            .buttonStyle(.plain)
            .onHover { isHovering in
                isHoveringRemoveButton = isHovering
            }
            .pointerCursor()
            .help("Remove from the list")
        }
        .padding(.vertical, 2)
    }
}
