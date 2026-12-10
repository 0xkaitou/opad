import Foundation

/// Grid size in character cells.
struct PTYSize: Equatable { var columns: Int; var rows: Int }

/// Pure bookkeeping for keeping a remote PTY the same size as the on-screen terminal grid.
/// `latest` is always the last measured grid (even before a channel exists); `sent` is what the
/// *current* channel last agreed to. A new channel resets `sent` to the size it was opened with,
/// so a grid change that happened before/while it opened is replayed as a window-change.
struct PTYSizeSync: Equatable {
    private(set) var latest = PTYSize(columns: 80, rows: 24)
    private(set) var sent: PTYSize?

    /// Record a measured grid. Returns false for zero/negative sizes (layout not ready) or no change.
    @discardableResult
    mutating func measured(columns: Int, rows: Int) -> Bool {
        guard columns > 0, rows > 0 else { return false }
        let size = PTYSize(columns: columns, rows: rows)
        guard size != latest else { return false }
        latest = size
        return true
    }

    /// Size to put in the pty-req when opening a channel.
    var requestSize: PTYSize { latest }

    mutating func channelOpened(requested: PTYSize) { sent = requested }
    mutating func channelClosed() { sent = nil }

    /// A window-change to send now, if the channel is open and the grid differs from what it was told.
    var pendingWindowChange: PTYSize? { (sent != nil && sent != latest) ? latest : nil }

    mutating func windowChangeSent(_ size: PTYSize) { sent = size }
}
