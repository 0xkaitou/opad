import Foundation
import Photos
import UIKit

/// Read-only `FilesBackend` mounting the iPad Photos library (Camera Roll) inside Folio Files:
/// `/Recents`, `/Screenshots`, `/Videos`, `/Favorites`, and `/Albums/<Name>`.
/// Supports crisp thumbnails, Spacebar Quick Look, Viewer windows, cross-backend copy to Local/SFTP,
/// and web file uploads (auto-converting HEIC to JPEG when requested for web compatibility).
final class PhotosFilesBackend: FilesBackend, @unchecked Sendable {
    let backendID = "photos:library"

    private let lock = NSLock()
    /// Maps virtual file path -> PHAsset.localIdentifier
    private var assetIndex: [String: String] = [:]
    /// Maps `/Albums/<safeName>` -> PHAssetCollection.localIdentifier
    private var albumIndex: [String: String] = [:]
    private let imageManager = PHCachingImageManager()

    private func ensureAuthorized() async throws {
        let current = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if current == .authorized || current == .limited { return }
        if current == .notDetermined {
            let next = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
            if next == .authorized || next == .limited { return }
        }
        throw FilesError.unsupported("Allow Photos access in Settings › Privacy & Security › Photos › OPad")
    }

    func list(_ path: String, hidden: Bool) async throws -> [FileItem] {
        try await ensureAuthorized()
        switch PhotosVirtualPath.parse(path) {
        case .root:
            return PhotosVirtualPath.SmartFolder.allCases.map { folder in
                FileItem(path: folder.path, name: folder.rawValue, isDirectory: true, size: 0, modified: nil)
            }
        case .smart(let folder):
            return listSmartFolder(folder)
        case .albumsRoot:
            return listUserAlbums()
        case .album(let name):
            return listAlbumAssets(named: name)
        case .asset:
            return []
        }
    }

    func exists(_ path: String) async -> Bool {
        switch PhotosVirtualPath.parse(path) {
        case .root, .smart, .albumsRoot:
            return true
        case .album:
            let norm = FilePath.normalized(path)
            return lock.withLock { albumIndex[norm] != nil }
        case .asset:
            let norm = FilePath.normalized(path)
            return lock.withLock { assetIndex[norm] != nil }
        }
    }

    func makeFolder(_ path: String) async throws {
        throw FilesError.unsupported("Camera Roll is read-only — copy items into Documents or a host folder instead")
    }
    func moveItem(_ path: String, to: String) async throws {
        throw FilesError.unsupported("Camera Roll is read-only — copy items into Documents or a host folder instead")
    }
    func copyItem(_ path: String, to: String) async throws {
        throw FilesError.unsupported("Camera Roll is read-only — copy items into Documents or a host folder instead")
    }
    func removeItem(_ path: String) async throws {
        throw FilesError.unsupported("Camera Roll is read-only — delete photos in the iPad Photos app")
    }
    func importItem(_ url: URL, to path: String) async throws {
        throw FilesError.unsupported("Camera Roll is read-only — paste into Documents or a host folder instead")
    }

    func exportItem(_ path: String) async throws -> (url: URL, temporary: Bool) {
        try await exportItem(path, convertHEICToJPEG: false)
    }

    /// Exports a photo or video to a temporary local file (`convertHEICToJPEG: true` for web attachments like X).
    func exportItem(_ path: String, convertHEICToJPEG: Bool) async throws -> (url: URL, temporary: Bool) {
        try await ensureAuthorized()
        let norm = FilePath.normalized(path)
        let assetID = lock.withLock { assetIndex[norm] }
        guard let assetID,
              let asset = PHAsset.fetchAssets(withLocalIdentifiers: [assetID], options: nil).firstObject else {
            throw FilesError.notFound(FilePath.name(path))
        }
        let rawName = FilePath.name(norm)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("opad-photo-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        if asset.mediaType == .image {
            let lower = rawName.lowercased()
            let needsJPEG = convertHEICToJPEG && (lower.hasSuffix(".heic") || lower.hasSuffix(".heif"))
            if needsJPEG {
                let data = try await requestImageData(for: asset)
                if let img = UIImage(data: data), let jpeg = img.jpegData(compressionQuality: 0.92) {
                    let outName = PhotosVirtualPath.webCompatibleFilename(rawName, convertHEIC: true)
                    let outURL = dir.appendingPathComponent(outName)
                    try jpeg.write(to: outURL, options: .atomic)
                    return (outURL, true)
                }
            }
            let data = try await requestImageData(for: asset)
            let outURL = dir.appendingPathComponent(rawName)
            try data.write(to: outURL, options: .atomic)
            return (outURL, true)
        }

        // Video or live resource: write primary resource straight to disk.
        let resources = PHAssetResource.assetResources(for: asset)
        guard let primary = resources.first(where: { $0.type == .video || $0.type == .fullSizeVideo }) ?? resources.first else {
            throw FilesError.notFound(rawName)
        }
        let outURL = dir.appendingPathComponent(rawName)
        let opts = PHAssetResourceRequestOptions()
        opts.isNetworkAccessAllowed = true
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            PHAssetResourceManager.default().writeData(for: primary, toFile: outURL, options: opts) { error in
                if let error { cont.resume(throwing: error) } else { cont.resume() }
            }
        }
        return (outURL, true)
    }

    func read(_ path: String, limit: Int) async throws -> Data {
        let exported = try await exportItem(path, convertHEICToJPEG: true)
        defer { if exported.temporary { try? FileManager.default.removeItem(at: exported.url.deletingLastPathComponent()) } }
        let handle = try FileHandle(forReadingFrom: exported.url)
        defer { try? handle.close() }
        return try handle.read(upToCount: limit) ?? Data()
    }

    func thumbnail(for path: String, size: CGSize = CGSize(width: 144, height: 144)) async -> UIImage? {
        let norm = FilePath.normalized(path)
        guard let assetID = lock.withLock({ assetIndex[norm] }),
              let asset = PHAsset.fetchAssets(withLocalIdentifiers: [assetID], options: nil).firstObject else {
            return nil
        }
        let opts = PHImageRequestOptions()
        opts.deliveryMode = .opportunistic
        opts.resizeMode = .fast
        opts.isNetworkAccessAllowed = true
        opts.isSynchronous = false
        return await withCheckedContinuation { cont in
            var resumed = false
            imageManager.requestImage(for: asset, targetSize: size, contentMode: .aspectFill, options: opts) { image, info in
                let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                let cancelled = (info?[PHImageCancelledKey] as? Bool) ?? false
                let hasError = info?[PHImageErrorKey] != nil
                if !resumed && (!degraded || cancelled || hasError) {
                    resumed = true
                    cont.resume(returning: image)
                }
            }
        }
    }

    // MARK: PhotoKit Queries

    private func listSmartFolder(_ folder: PhotosVirtualPath.SmartFolder) -> [FileItem] {
        let opts = PHFetchOptions()
        opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        opts.fetchLimit = 500
        let fetched: PHFetchResult<PHAsset>
        switch folder {
        case .recents:
            fetched = PHAsset.fetchAssets(with: opts)
        case .screenshots:
            opts.predicate = NSPredicate(format: "(mediaSubtype & %d) != 0", PHAssetMediaSubtype.photoScreenshot.rawValue)
            fetched = PHAsset.fetchAssets(with: .image, options: opts)
        case .videos:
            fetched = PHAsset.fetchAssets(with: .video, options: opts)
        case .favorites:
            opts.predicate = NSPredicate(format: "isFavorite == YES")
            fetched = PHAsset.fetchAssets(with: opts)
        case .albums:
            return listUserAlbums()
        }
        return mapAssets(fetched, inFolder: folder.path)
    }

    private func listUserAlbums() -> [FileItem] {
        let collections = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
        var taken = Set<String>()
        var out: [FileItem] = []
        var nextAlbums: [String: String] = [:]
        collections.enumerateObjects { col, _, _ in
            let raw = PhotosVirtualPath.safeComponent(col.localizedTitle ?? "", fallback: "Album")
            let name = FileNaming.unique(raw, taken: taken)
            taken.insert(name)
            let path = FilePath.join(PhotosVirtualPath.SmartFolder.albums.path, name)
            nextAlbums[path] = col.localIdentifier
            out.append(FileItem(path: path, name: name, isDirectory: true, size: 0, modified: col.endDate))
        }
        lock.withLock {
            for (k, v) in nextAlbums { albumIndex[k] = v }
        }
        return out.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func listAlbumAssets(named name: String) -> [FileItem] {
        let folderPath = FilePath.join(PhotosVirtualPath.SmartFolder.albums.path, name)
        var colID = lock.withLock { albumIndex[folderPath] }
        if colID == nil {
            _ = listUserAlbums()
            colID = lock.withLock { albumIndex[folderPath] }
        }
        guard let colID,
              let col = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [colID], options: nil).firstObject else {
            return []
        }
        let opts = PHFetchOptions()
        opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        opts.fetchLimit = 500
        let fetched = PHAsset.fetchAssets(in: col, options: opts)
        return mapAssets(fetched, inFolder: folderPath)
    }

    private static func primaryResource(in resources: [PHAssetResource]) -> PHAssetResource? {
        for r in resources {
            switch r.type {
            case .photo, .video, .fullSizePhoto, .fullSizeVideo:
                return r
            default:
                continue
            }
        }
        return resources.first
    }

    private func mapAssets(_ fetched: PHFetchResult<PHAsset>, inFolder folderPath: String) -> [FileItem] {
        var taken = Set<String>()
        var out: [FileItem] = []
        var mapped: [String: String] = [:]
        out.reserveCapacity(fetched.count)
        fetched.enumerateObjects { asset, idx, _ in
            let resources = PHAssetResource.assetResources(for: asset)
            let primary = Self.primaryResource(in: resources)
            let fallbackExt = asset.mediaType == .video ? "mov" : "jpg"
            let rawName = PhotosVirtualPath.safeComponent(primary?.originalFilename ?? "", fallback: "Asset_\(idx + 1).\(fallbackExt)")
            let uniqueName = FileNaming.unique(rawName, taken: taken)
            taken.insert(uniqueName)
            let fullPath = FilePath.join(folderPath, uniqueName)
            let size = (primary?.value(forKey: "fileSize") as? NSNumber)?.int64Value ?? 0
            mapped[fullPath] = asset.localIdentifier
            out.append(FileItem(
                path: fullPath, name: uniqueName, isDirectory: false,
                size: size, modified: asset.creationDate ?? asset.modificationDate
            ))
        }
        lock.withLock {
            for (k, v) in mapped { assetIndex[k] = v }
        }
        return out
    }

    private func requestImageData(for asset: PHAsset) async throws -> Data {
        let opts = PHImageRequestOptions()
        opts.isNetworkAccessAllowed = true
        opts.deliveryMode = .highQualityFormat
        opts.version = .current
        return try await withCheckedThrowingContinuation { cont in
            PHImageManager.default().requestImageDataAndOrientation(for: asset, options: opts) { data, _, _, info in
                if let data {
                    cont.resume(returning: data)
                } else if let err = info?[PHImageErrorKey] as? Error {
                    cont.resume(throwing: err)
                } else {
                    cont.resume(throwing: FilesError.notFound("Photo unavailable"))
                }
            }
        }
    }
}
