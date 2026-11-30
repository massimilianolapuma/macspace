import Foundation

/// Tells whether a path is a package (a directory the Finder shows as a single file).
public protocol PackageProbe: Sendable {
    func isPackage(_ path: String) -> Bool
}

/// Asks LaunchServices (`URLResourceValues.isPackage`), so it also recognises package types
/// registered by installed apps that are not in `SafetyTables.packageExtensions`.
public struct SystemPackageProbe: PackageProbe {
    public init() {}

    public func isPackage(_ path: String) -> Bool {
        (try? URL(filePath: path).resourceValues(forKeys: [.isPackageKey]).isPackage) ?? false
    }
}

/// The only disk writes the app makes on items: moving them to the Trash, and removing the local
/// copy of an iCloud item (which stays in iCloud).
public protocol DiskActions: Sendable {
    /// Moves the item at `path` to the Trash and returns its new path inside the Trash, or nil
    /// when the item was moved but the system reported no resulting path.
    func moveToTrash(_ path: String) throws -> String?
    /// Removes the local copy of the iCloud item at `path` (all of a folder's contents); the item
    /// stays in iCloud and is downloaded again when opened. Never deletes.
    func evictLocalCopy(_ path: String) throws
}

/// Whether a cloud item's data has reached the cloud, so removing its local copy loses nothing.
public protocol CloudStatus: Sendable {
    /// True when the file at `path` is fully uploaded, false when it is not; nil when unknown.
    func isUploaded(_ path: String) -> Bool?
}

/// `URLResourceValues.ubiquitousItemIsUploaded`, read now.
public struct SystemCloudStatus: CloudStatus {
    public init() {}

    public func isUploaded(_ path: String) -> Bool? {
        (try? URL(filePath: path).resourceValues(forKeys: [.ubiquitousItemIsUploadedKey]))?.ubiquitousItemIsUploaded
    }
}

/// Moves items with `FileManager.trashItem`, so the Finder's "Put Back" works.
/// Never used by tests: it touches the real Trash.
public struct SystemDiskActions: DiskActions {
    public init() {}

    /// Throws whatever `FileManager.trashItem(at:resultingItemURL:)` throws.
    public func moveToTrash(_ path: String) throws -> String? {
        var resulting: NSURL?
        try FileManager.default.trashItem(at: URL(fileSystemPath: path), resultingItemURL: &resulting)
        return resulting?.path
    }

    /// Throws whatever `FileManager.evictUbiquitousItem(at:)` throws.
    public func evictLocalCopy(_ path: String) throws {
        try FileManager.default.evictUbiquitousItem(at: URL(fileSystemPath: path))
    }
}

extension URL {
    /// A file URL naming exactly the bytes of `path`, as the scan read them. `URL(filePath:)`
    /// decomposes the name (NFC `é` → NFD) on its way to the file system, which on a volume that does
    /// not normalize (NFS, FUSE) names another item, or none (#58).
    public init(fileSystemPath path: String) {
        self = path.withCString { URL(fileURLWithFileSystemRepresentation: $0, isDirectory: false, relativeTo: nil) }
    }
}
