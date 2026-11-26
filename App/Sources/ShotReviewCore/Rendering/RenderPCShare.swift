import Foundation
import os

// MARK: - Share access

/// Lists and copies frames on the render PC's share. Blocking calls: the executor runs them on a GCD
/// thread with a time-out, because SMB can hang when the network drops.
public protocol RenderPCShareAccess: Sendable {
    /// Non-hidden `*.png` files in `folder` with their sizes; nil when the folder doesn't exist (yet).
    /// Throws `FileShareAccess.ShareMissing` when the share itself isn't mounted.
    func listPNGs(in folder: URL, shareRoot: URL) throws -> [String: Int64]?
    /// Copies a frame. Only ever called for a name the same pass's listing showed: opening a name the SMB
    /// client hasn't listed yet makes macOS cache "no such file" for it, and every later ask renews that.
    func copy(_ source: URL, to destination: URL) throws
    /// A kernel watch on `folder` (Finder does the same for open windows): the SMB client then asks the server
    /// for change notifications, which may refresh its listing sooner. Nil when not supported; called only for
    /// a folder that has shown up in a listing. `onChange` may be called on any thread.
    func watch(folder: URL, onChange: @escaping @Sendable () -> Void) -> (any ShareWatch)?
}

/// A kernel watch on a folder of the share; `cancel()` closes it.
public protocol ShareWatch: Sendable {
    func cancel()
}

extension RenderPCShareAccess {
    public func watch(folder: URL, onChange: @escaping @Sendable () -> Void) -> (any ShareWatch)? { nil }
}

public struct FileShareAccess: RenderPCShareAccess {
    public struct ShareMissing: Error {}

    /// Names in a folder with their sizes (folders count as size 0).
    public typealias Lister = @Sendable (URL) throws -> [String: Int64]

    private let requireMountPoint: Bool
    private let lister: Lister

    /// `requireMountPoint`: an unmounted `/Volumes/Renders` can be a plain folder; it must not look empty.
    public init(requireMountPoint: Bool = true) {
        self.init(requireMountPoint: requireMountPoint, lister: Self.liveList)
    }

    init(requireMountPoint: Bool, lister: @escaping Lister) {
        self.requireMountPoint = requireMountPoint
        self.lister = lister
    }

    public static func liveList(_ folder: URL) throws -> [String: Int64] {
        let items = try FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles]
        )
        var sizes: [String: Int64] = [:]
        for url in items {
            sizes[url.lastPathComponent] = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return sizes
    }

    /// macOS's SMB client remembers "no such file" for a path asked about before it exists (for half a
    /// minute or more, even after the PC has made it). So the job's folder is never touched until its name
    /// shows up in a listing of the folder above it, walking down from the share root; "absent" is
    /// decided from those listings only.
    public func listPNGs(in folder: URL, shareRoot: URL) throws -> [String: Int64]? {
        guard FileManager.default.fileExists(atPath: shareRoot.path),
              !requireMountPoint || NetFSShareMounter.isMountPoint(shareRoot.path) else { throw ShareMissing() }
        let root = shareRoot.standardizedFileURL.pathComponents
        let target = folder.standardizedFileURL.pathComponents
        if target.count > root.count, Array(target.prefix(root.count)) == root {
            var current = shareRoot
            for component in target.dropFirst(root.count) {
                guard try lister(current)[component] != nil else { return nil }
                current = current.appendingPathComponent(component, isDirectory: true)
            }
        } else {
            let parent = folder.deletingLastPathComponent()
            guard try lister(parent)[folder.lastPathComponent] != nil else { return nil }
        }
        return try lister(folder).filter { name, _ in
            !name.hasPrefix(".") && (name as NSString).pathExtension.lowercased() == "png"
        }
    }

    public func copy(_ source: URL, to destination: URL) throws {
        try FileManager.default.copyItem(at: source, to: destination)
    }

    /// `O_EVTONLY` + a vnode source on the folder; events closer than half a second apart are reported once.
    public func watch(folder: URL, onChange: @escaping @Sendable () -> Void) -> (any ShareWatch)? {
        let fd = open(folder.path, O_EVTONLY)
        guard fd >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .extend, .attrib, .link], queue: .global(qos: .utility)
        )
        let lastReport = OSAllocatedUnfairLock<ContinuousClock.Instant?>(initialState: nil)
        source.setEventHandler {
            let report: Bool = lastReport.withLock { last in
                let now = ContinuousClock.now
                if let last, last.duration(to: now) < .milliseconds(500) { return false }
                last = now
                return true
            }
            if report { onChange() }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        return FolderWatch(source: source)
    }
}

private final class FolderWatch: ShareWatch, @unchecked Sendable {
    private let source: any DispatchSourceFileSystemObject
    init(source: any DispatchSourceFileSystemObject) { self.source = source }
    func cancel() { source.cancel() }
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
