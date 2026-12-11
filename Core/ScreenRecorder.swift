import CoreGraphics
import Foundation

/// Lifecycle state for OPad's native on-iPad H.264 screen recorder.
enum ScreenRecorderState: Equatable, Sendable {
    case idle
    case recording(startedAt: Date)
    case finalizing

    var isRecording: Bool {
        if case .recording = self { return true }
        return false
    }

    var startedAt: Date? {
        if case .recording(let date) = self { return date }
        return nil
    }
}

/// Pure Foundation policy, filename, resolution scaling, and safety limits for OPad's native
/// in-app screen recorder (`AVAssetWriter` H.264 faststart `.mp4`).
enum ScreenRecorderPolicy {
    static let actionName = "capture-record"
    static let maxLongEdge: Int = 1920
    static let targetFPS: Int = 30
    static let targetBitrate: Int = 8_000_000
    static let maxDurationSeconds: TimeInterval = 600
    static let minFreeDiskBytes: Int64 = 100 * 1024 * 1024

    /// Computes H.264-safe even output pixel dimensions capped at `maxLongEdge`.
    static func outputDimensions(
        sourceWidth: CGFloat,
        sourceHeight: CGFloat,
        scale: CGFloat = 1,
        maxLongEdge: Int = maxLongEdge
    ) -> (width: Int, height: Int) {
        let safeScale = max(1, scale)
        let rawW = max(2, Double(sourceWidth) * Double(safeScale))
        let rawH = max(2, Double(sourceHeight) * Double(safeScale))
        let cap = max(2, Double(maxLongEdge))
        let longEdge = max(rawW, rawH)
        let factor = longEdge > cap ? (cap / longEdge) : 1.0
        let w = max(2, (Int((rawW * factor).rounded()) / 2) * 2)
        let h = max(2, (Int((rawH * factor).rounded()) / 2) * 2)
        return (w, h)
    }

    /// Formats elapsed recording seconds as zero-padded `MM:SS` (`00:12`, `01:05`).
    static func formatElapsed(_ seconds: TimeInterval) -> String {
        let whole = max(0, Int(seconds))
        return String(format: "%02d:%02d", whole / 60, whole % 60)
    }

    /// UTC timestamped MP4 filename (`recording-YYYYMMDD-HHMMSS.mp4`).
    static func fileName(at date: Date = Date()) -> String {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = TimeZone(secondsFromGMT: 0)
        fmt.dateFormat = "yyyyMMdd-HHmmss"
        return "recording-\(fmt.string(from: date)).mp4"
    }

    /// `Documents/Captures/` destination folder (automatically visible in Folio Files).
    static func capturesDirectory(in documents: URL) -> URL {
        documents.appendingPathComponent("Captures", isDirectory: true)
    }

    /// Returns `false` only when the destination volume reports strictly less free space than `minimumBytes`.
    static func hasSufficientDiskSpace(at url: URL, minimumBytes: Int64 = minFreeDiskBytes) -> Bool {
        let target = FileManager.default.fileExists(atPath: url.path) ? url : url.deletingLastPathComponent()
        guard let values = try? target.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey
        ]) else {
            return true
        }
        if let important = values.volumeAvailableCapacityForImportantUsage, important > 0 {
            return important >= minimumBytes
        }
        if let available = values.volumeAvailableCapacity, available > 0 {
            return Int64(available) >= minimumBytes
        }
        return true
    }
}
