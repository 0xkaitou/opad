import CoreGraphics
import Foundation

/// High-frequency UI transients split out of `WindowManager` so 120 Hz workspace drags,
/// bar notices, OSD ticks, and bell toasts only invalidate the small views that render them
/// instead of triggering a 53-view `@ObservedObject var wm` diff across all 9 workspaces.
@MainActor final class ShellTransientState: ObservableObject {
    /// Live 3-finger touchscreen drag offset (pt) of the workspace strip; 0 when no drag is in flight.
    @Published var workspaceDrag: CGFloat = 0
    /// The bar message shown in place of the clock. R22b p-N5: every message clears itself (`BarNotice.lifetime`).
    @Published var notice: String = "" {
        didSet { scheduleNoticeClear() }
    }
    @Published var osd = OSDState()
    @Published var bellToast: String?

    private var noticeClear: Task<Void, Never>?

    private func scheduleNoticeClear() {
        noticeClear?.cancel()
        guard let life = BarNotice.lifetime(for: notice) else { return }
        let shown = notice
        noticeClear = Task { [weak self] in
            try? await Task.sleep(for: .seconds(life))
            guard !Task.isCancelled, let self, self.notice == shown else { return }
            self.notice = ""
        }
    }
}
