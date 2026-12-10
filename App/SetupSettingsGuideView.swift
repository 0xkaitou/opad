import SwiftUI
import UIKit

/// Visual step-by-step "Which Buttons to Press" iPadOS Settings walkthrough cards opened from `/setup`
/// when activating iPadOS Keyboard or Guided Access. Sharp 0px Omarchy aesthetic, strictly StockMotion curves.
struct SetupSettingsGuideView: View {
    @ObservedObject var wm: WindowManager
    let kind: SetupSettingsGuide
    @State private var notice: String?

    private var theme: Theme { wm.theme }
    private var guidedAccessActive: Bool { UIAccessibility.isGuidedAccessEnabled }

    var body: some View {
        ZStack {
            Color.black.opacity(0.55)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { dismissGuide(markReviewed: kind == .keyboard) }
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 16) {
                header
                explanation
                stepOnePath
                stepTwoSwitches
                stepThreeRow
                if let notice {
                    Text(notice)
                        .font(StockAppearance.font(size: 11, weight: .medium))
                        .foregroundStyle(Color(theme.warn))
                }
                footerButtons
            }
            .padding(22)
            .frame(maxWidth: 560)
            .background(Color(theme.bg))
            .overlay {
                Rectangle().strokeBorder(Color(theme.borderActive), lineWidth: ShellGeometry.borderWidth)
            }
            .padding(.horizontal, 24)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(kind == .keyboard ? "setup-guide-keyboard" : "setup-guide-guided-access")
        }
        .onDisappear {
            if kind == .keyboard {
                SetupTUIPermissions.markKeyboardGuideReviewed()
            }
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text("IPADOS SETTINGS WALKTHROUGH")
                        .font(StockAppearance.font(size: 10, weight: .bold))
                        .foregroundStyle(Color(theme.accent))
                    if kind == .guidedAccess {
                        Text(guidedAccessActive ? "ACTIVE" : "RECOMMENDED")
                            .font(StockAppearance.font(size: 10, weight: .bold))
                            .foregroundStyle(Color(theme.bg))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color(guidedAccessActive ? theme.ok : theme.accent))
                    } else {
                        Text("OPTIONAL")
                            .font(StockAppearance.font(size: 10, weight: .bold))
                            .foregroundStyle(Color(theme.fgMuted))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color(theme.surface))
                    }
                }
                Text(kind == .keyboard ? "Optional Hardware Keyboard Tweaks" : "Make OPad Feel Native")
                    .font(StockAppearance.font(size: 18, weight: .bold))
                    .foregroundStyle(Color(theme.fg))
            }
            Spacer(minLength: 8)
            Button { dismissGuide(markReviewed: kind == .keyboard) } label: {
                Text("Esc")
                    .font(StockAppearance.font(size: 11, weight: .medium))
                    .foregroundStyle(Color(theme.fgMuted))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color(theme.surface))
                    .overlay { Rectangle().strokeBorder(Color(theme.borderInactive), lineWidth: 1) }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close walkthrough")
        }
    }

    // MARK: - 1-Line Explanation

    private var explanation: some View {
        Text(
            kind == .keyboard
                ? "Stops iPadOS from auto-correcting code or turning '--' into em-dashes, and optionally remaps Caps Lock -> Esc for Vim (optional since OPad already has Backtick -> Esc!)."
                : "Locks out iPadOS swipe bars & Control Center so the bottom Dock sits flush and Super/Cmd hotkeys never leak."
        )
        .font(StockAppearance.font(size: 12, weight: .regular))
        .foregroundStyle(Color(theme.fgMuted))
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Step 1: Breadcrumb Path

    private var stepOnePath: some View {
        let crumbs: [(icon: String?, label: String)] = kind == .keyboard
            ? [("gearshape.fill", "Settings"), (nil, "General"), (nil, "Keyboard"), (nil, "Hardware Keyboard")]
            : [("gearshape.fill", "Settings"), ("accessibility", "Accessibility"), ("lock.rectangle.on.rectangle", "Guided Access")]

        return VStack(alignment: .leading, spacing: 8) {
            stepLabel(number: "1", title: "Open this screen in iPadOS Settings")
            HStack(spacing: 6) {
                ForEach(Array(crumbs.enumerated()), id: \.offset) { idx, crumb in
                    let isLast = idx == crumbs.count - 1
                    HStack(spacing: 5) {
                        if let icon = crumb.icon {
                            Image(systemName: icon)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Color(isLast ? theme.bg : theme.accent))
                        }
                        Text(crumb.label)
                            .font(StockAppearance.font(size: 11, weight: isLast ? .bold : .medium))
                            .foregroundStyle(Color(isLast ? theme.bg : theme.fg))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color(isLast ? theme.accent : theme.surface))
                    .overlay {
                        Rectangle().strokeBorder(Color(isLast ? theme.accent : theme.borderInactive), lineWidth: 1)
                    }

                    if !isLast {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Color(theme.fgMuted))
                    }
                }
            }
        }
    }

    // MARK: - Step 2: Visual Mock iPadOS Switches

    private var stepTwoSwitches: some View {
        VStack(alignment: .leading, spacing: 8) {
            stepLabel(number: "2", title: kind == .keyboard ? "Flip these two switches OFF" : "Turn these switches ON")
            VStack(spacing: 0) {
                if kind == .keyboard {
                    mockSwitchRow(title: "Auto-Correction", subtitle: "Keeps terminal & code typos untouched", isOn: false)
                    Rectangle().fill(Color(theme.borderInactive).opacity(0.6)).frame(height: 1)
                    mockSwitchRow(title: "Smart Punctuation", subtitle: "Stops '--' turning into em-dashes", isOn: false)
                } else {
                    mockSwitchRow(title: "Guided Access", subtitle: "Locks OPad into fullscreen kiosk mode", isOn: true)
                    Rectangle().fill(Color(theme.borderInactive).opacity(0.6)).frame(height: 1)
                    mockSwitchRow(title: "Passcode Settings -> Face ID", subtitle: "Instant biometric unlock when exiting", isOn: true)
                }
            }
            .background(Color(theme.surface))
            .overlay {
                Rectangle().strokeBorder(Color(theme.borderInactive), lineWidth: 1)
            }
        }
    }

    private func mockSwitchRow(title: String, subtitle: String, isOn: Bool) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(StockAppearance.font(size: 12, weight: .semibold))
                    .foregroundStyle(Color(theme.fg))
                Text(subtitle)
                    .font(StockAppearance.font(size: 10, weight: .regular))
                    .foregroundStyle(Color(theme.fgMuted))
            }
            Spacer(minLength: 8)
            HStack(spacing: 8) {
                Text(isOn ? "ON" : "OFF")
                    .font(StockAppearance.font(size: 10, weight: .bold))
                    .foregroundStyle(Color(isOn ? theme.ok : theme.fgMuted))
                // Realistic miniature iPadOS pill toggle graphic
                ZStack(alignment: isOn ? .trailing : .leading) {
                    Capsule()
                        .fill(isOn ? Color(theme.ok) : Color(theme.bg))
                        .frame(width: 40, height: 22)
                        .overlay {
                            Capsule().strokeBorder(isOn ? Color(theme.ok) : Color(theme.borderInactive), lineWidth: 1)
                        }
                    Circle()
                        .fill(Color.white)
                        .frame(width: 18, height: 18)
                        .padding(2)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    // MARK: - Step 3: Optional Remap / Return & Triple-Click

    private var stepThreeRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            if kind == .keyboard {
                stepLabel(number: "3", title: "Optional Vim remap (skip if Backtick -> Esc is enough)")
                HStack(spacing: 8) {
                    Text("Modifier Keys")
                        .font(StockAppearance.font(size: 12, weight: .medium))
                        .foregroundStyle(Color(theme.fg))
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color(theme.fgMuted))
                    Text("Caps Lock Key")
                        .font(StockAppearance.font(size: 12, weight: .medium))
                        .foregroundStyle(Color(theme.fg))
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color(theme.fgMuted))
                    Spacer(minLength: 4)
                    HStack(spacing: 4) {
                        Text("Escape")
                            .font(StockAppearance.font(size: 12, weight: .bold))
                        Image(systemName: "checkmark")
                            .font(.system(size: 11, weight: .bold))
                    }
                    .foregroundStyle(Color(theme.bg))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color(theme.ok))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Color(theme.surface))
                .overlay {
                    Rectangle().strokeBorder(Color(theme.borderInactive), lineWidth: 1)
                }
            } else {
                stepLabel(number: "3", title: "Lock in from OPad (auto-detected live)")
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Image(systemName: "power")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Color(theme.accent))
                        Text("Return to OPad  ->  Triple-click the top button  ->  tap Start")
                            .font(StockAppearance.font(size: 12, weight: .semibold))
                            .foregroundStyle(Color(theme.fg))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text("OPad auto-detects Guided Access live! Triple-click again anytime to exit.")
                        .font(StockAppearance.font(size: 10, weight: .regular))
                        .foregroundStyle(Color(theme.fgMuted))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Color(theme.surface))
                .overlay {
                    Rectangle().strokeBorder(Color(theme.accent).opacity(0.75), lineWidth: 1)
                }
            }
        }
    }

    // MARK: - Footer Buttons

    private var footerButtons: some View {
        HStack(spacing: 10) {
            Button { openSystemSettings() } label: {
                HStack(spacing: 6) {
                    Text("Open iPadOS Settings")
                        .font(StockAppearance.font(size: 12, weight: .bold))
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 11, weight: .bold))
                }
                .foregroundStyle(Color(theme.bg))
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(Color(theme.accent))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("setup-guide-open-settings")

            Spacer()

            Button { dismissGuide(markReviewed: kind == .keyboard) } label: {
                Text("Done (Esc)")
                    .font(StockAppearance.font(size: 12, weight: .semibold))
                    .foregroundStyle(Color(theme.fg))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(Color(theme.surface))
                    .overlay {
                        Rectangle().strokeBorder(Color(theme.borderInactive), lineWidth: 1)
                    }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("setup-guide-done")
        }
        .padding(.top, 4)
    }

    private func stepLabel(number: String, title: String) -> some View {
        HStack(spacing: 7) {
            Text(number)
                .font(StockAppearance.font(size: 10, weight: .bold))
                .foregroundStyle(Color(theme.bg))
                .frame(width: 18, height: 18)
                .background(Color(theme.accent))
            Text(title)
                .font(StockAppearance.font(size: 12, weight: .semibold))
                .foregroundStyle(Color(theme.fg))
        }
    }

    private func openSystemSettings() {
        if UIAccessibility.isGuidedAccessEnabled {
            notice = "Triple-click the top button to exit Guided Access before opening iPadOS Settings."
            return
        }
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    private func dismissGuide(markReviewed: Bool) {
        if markReviewed {
            SetupTUIPermissions.markKeyboardGuideReviewed()
        }
        wm.dismiss()
    }
}
