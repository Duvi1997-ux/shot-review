import Foundation
import os

// MARK: - Share access

/// Lists and copies frames on the render PC's share. Blocking calls: the executor runs them on a GCD
/// thread with a time-out, because SMB can hang when the network drops.
public protocol RenderPCShareAccess: Sendable {
    /// Non-hidden `*.png` files in `folder` with their sizes; nil when the folder doesn't exist (yet).
    /// Throws `FileShareAccess.ShareMissing` when the share itself isn't mounted.
    func listPNGs(in folder: URL, shareRoot: URL) throws -> [String: Int64]?
    func copy(_ source: URL, to destination: URL) throws
}

public struct FileShareAccess: RenderPCShareAccess {
    public struct ShareMissing: Error {}

    private let requireMountPoint: Bool

    /// `requireMountPoint`: an unmounted `/Volumes/Renders` can be a plain folder; it must not look empty.
    public init(requireMountPoint: Bool = true) {
        self.requireMountPoint = requireMountPoint
    }

    public func listPNGs(in folder: URL, shareRoot: URL) throws -> [String: Int64]? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: shareRoot.path),
              !requireMountPoint || NetFSShareMounter.isMountPoint(shareRoot.path) else { throw ShareMissing() }
        guard fm.fileExists(atPath: folder.path) else { return nil }
        let items = try fm.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles]
        )
        var sizes: [String: Int64] = [:]
        for url in items where url.pathExtension.lowercased() == "png" {
            sizes[url.lastPathComponent] = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return sizes
    }

    public func copy(_ source: URL, to destination: URL) throws {
        try FileManager.default.copyItem(at: source, to: destination)
    }
}

/// Share work that may outlive the wait for it: at most one listing and one copy at a time, and
/// copies that finish late are still announced.
final class ShareWork: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock()
    private var listing = false
    private var copying: String?
    private var finished: [String] = []

    func beginListing() -> Bool {
        lock.withLock {
            guard !listing else { return false }
            listing = true
            return true
        }
    }

    func endListing() { lock.withLock { listing = false } }

    func beginCopy(_ name: String) -> Bool {
        lock.withLock {
            guard copying == nil else { return false }
            copying = name
            return true
        }
    }

    func endCopy(_ name: String, copied: Bool) {
        lock.withLock {
            if copying == name { copying = nil }
            if copied { finished.append(name) }
        }
    }

    var copyInFlight: Bool { lock.withLock { copying != nil } }

    func takeFinished() -> [String] {
        lock.withLock {
            defer { finished.removeAll() }
            return finished
        }
    }
}

/// A copied frame counts only when it is a whole PNG: the signature at the start, the IEND chunk at the end.
enum PNGCheck {
    struct Truncated: Error {}

    static let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    static let iend: [UInt8] = [0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82]

    static func isComplete(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd(), size >= UInt64(signature.count + iend.count) else { return false }
        try? handle.seek(toOffset: 0)
        guard let head = try? handle.read(upToCount: signature.count), Array(head) == signature else { return false }
        try? handle.seek(toOffset: size - UInt64(iend.count))
        guard let tail = try? handle.read(upToCount: iend.count) else { return false }
        return Array(tail) == iend
    }
}
