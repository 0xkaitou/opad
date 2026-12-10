import Foundation
import UIKit

enum WallpaperCycler {
    static let changedNotification = Notification.Name("opad.wallpaperCycled")

    static func wallpapers(for theme: Theme, documents: URL) -> [URL] {
        WallpaperCatalog.discover(
            themeID: theme.id,
            hostStorageID: theme.hostStorageID,
            hostDirectory: Theme.hostDirectory,
            documents: documents,
            bundleURL: Bundle.main.bundleURL
        )
    }

    static func selectedURL(for theme: Theme, documents: URL, defaults: UserDefaults = .standard) -> URL? {
        let list = wallpapers(for: theme, documents: documents)
        return WallpaperCatalog.selectedWallpaper(themeID: theme.id, wallpapers: list, defaults: defaults)
    }

    @MainActor
    @discardableResult
    static func cycle(wm: WindowManager, defaults: UserDefaults = .standard) -> WallpaperCycleResult {
        let list = wallpapers(for: wm.theme, documents: wm.documents)
        let result = WallpaperCatalog.cycle(themeID: wm.theme.id, wallpapers: list, defaults: defaults)
        if result.didChange {
            NotificationCenter.default.post(name: changedNotification, object: wm.theme.id)
        } else {
            wm.notifications.post(title: "Only one background", kind: .info)
        }
        return result
    }
}
