import Foundation
import Synchronization

struct FrameKey: Hashable, Sendable {
    var length: UInt32
    var hash: UInt32
    var fileName: String { "\(length)-\(hash)" }
}

/// Large frames kept on disk, so that a known screen needs no download. One file per frame.
///
/// It is only a cache: any problem with it means a download, never an error.
public final class FrameCache: Sendable {
    private struct Entry {
        var size: Int
        var used: Date
    }

    private let folder: URL
    private let limit: Int
    private let entries: Mutex<[String: Entry]>

    /// `folder` must be used for nothing else.
    public init(folder: URL, limit: Int = 100 * 1024 * 1024) {
        self.folder = folder
        self.limit = limit
        let files = FileManager.default
        try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        var found: [String: Entry] = [:]
        for file in (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? [] {
            guard let v = try? file.resourceValues(forKeys: Set(keys)) else { continue }
            found[file.lastPathComponent] = Entry(size: v.fileSize ?? 0, used: v.contentModificationDate ?? .distantPast)
        }
        entries = Mutex(found)
    }

    /// The frame, if it is stored and undamaged.
    func get(_ key: FrameKey) -> Data? {
        entries.withLock { entries in
            let file = folder.appending(path: key.fileName)
            guard let entry = entries[key.fileName] else { return nil }
            // The size goes first: a damaged file may be too large to read.
            guard entry.size == Int(key.length), let data = try? Data(contentsOf: file), data.count == Int(key.length), xxHash32(data) == key.hash else {
                entries[key.fileName] = nil
                try? FileManager.default.removeItem(at: file)
                return nil
            }
            entries[key.fileName]?.used = .now
            try? FileManager.default.setAttributes([.modificationDate: Date.now], ofItemAtPath: file.path)
            return data
        }
    }

    func add(_ key: FrameKey, _ data: Data) {
        guard data.count == Int(key.length), data.count <= limit, xxHash32(data) == key.hash else { return }
        entries.withLock { entries in
            guard (try? data.write(to: folder.appending(path: key.fileName), options: .atomic)) != nil else { return }
            entries[key.fileName] = Entry(size: data.count, used: .now)
            trim(&entries)
        }
    }

    public var size: Int { entries.withLock { $0.values.reduce(0) { $0 + $1.size } } }

    public func clear() {
        entries.withLock { entries in
            for name in entries.keys { try? FileManager.default.removeItem(at: folder.appending(path: name)) }
            entries = [:]
        }
    }

    private func trim(_ entries: inout [String: Entry]) {
        var total = entries.values.reduce(0) { $0 + $1.size }
        for (name, entry) in entries.sorted(by: { $0.value.used < $1.value.used }) {
            guard total > limit else { return }
            try? FileManager.default.removeItem(at: folder.appending(path: name))
            entries[name] = nil
            total -= entry.size
        }
    }
}
