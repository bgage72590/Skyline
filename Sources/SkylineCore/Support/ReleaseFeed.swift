import Foundation

/// Where a build publishes and where an updater reads. The default identity keeps today's
/// `CloudDocs/Skyline` paths. The share identity uses `CloudDocs/Skyline-Releases` only.
public enum ReleaseFeed {
    public struct Paths: Equatable, Sendable {
        public var folder: URL
        public var zip: URL
        public var version: URL
        public var sha256: URL

        public init(folder: URL, zip: URL, version: URL, sha256: URL) {
            self.folder = folder
            self.zip = zip
            self.version = version
            self.sha256 = sha256
        }
    }

    public static func paths(identity: String, home: URL) -> Paths? {
        let folderName: String
        if identity == SkylineIdentity.defaultBundleID {
            folderName = "Skyline"
        } else if identity == SkylineIdentity.shareBundleID {
            folderName = "Skyline-Releases"
        } else {
            return nil
        }
        let folder = home.appendingPathComponent(
            "Library/Mobile Documents/com~apple~CloudDocs/\(folderName)", isDirectory: true)
        return Paths(
            folder: folder,
            zip: folder.appendingPathComponent("Skyline.zip"),
            version: folder.appendingPathComponent("Skyline.version"),
            sha256: folder.appendingPathComponent("Skyline.sha256"))
    }
}

/// A share releases directory is refused when it is Brian's data folder or contains his sync files.
public enum ShareReleasesDirectory {
    public enum Refusal: String, Equatable, Sendable {
        case basenameSkyline = "basename_skyline"
        case containsSync = "contains_sync"
        case containsAccuracy = "contains_accuracy"
    }

    /// `fileExists` is given the full path of `sync.json` or `accuracy.json` inside `url`.
    public static func validate(url: URL, fileExists: (String) -> Bool) -> Refusal? {
        if url.lastPathComponent == "Skyline" { return .basenameSkyline }
        if fileExists(url.appendingPathComponent("sync.json").path) { return .containsSync }
        if fileExists(url.appendingPathComponent("accuracy.json").path) { return .containsAccuracy }
        return nil
    }
}
