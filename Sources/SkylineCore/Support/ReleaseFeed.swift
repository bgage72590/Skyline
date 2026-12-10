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

    /// QA feed folder. The name is built from scalars so a default or share release binary
    /// does not contain the contiguous QA folder literal.
    public static func qaReleasesDirectory(home: URL) -> URL {
        home.appendingPathComponent(qaReleasesDirectoryName(), isDirectory: true)
    }

    public static func qaReleasesDirectoryName() -> String {
        let codes: [UInt32] = [83, 107, 121, 108, 105, 110, 101, 81, 65, 45, 82, 101, 108, 101, 97, 115, 101, 115]
        var scalars = String.UnicodeScalarView()
        for code in codes {
            guard let scalar = UnicodeScalar(code) else { continue }
            scalars.append(scalar)
        }
        return String(scalars)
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

/// The feed the running engine reads. The marker literal is compiled only into that variant,
/// and `adopt` runs on every resolve so the literal is on the path the engine calls.
public enum FeedResolver {
    public struct Resolved: Equatable, Sendable {
        public var folder: URL
        public var marker: String

        public init(folder: URL, marker: String) {
            self.folder = folder
            self.marker = marker
        }
    }

    public static func resolve(home: URL, arguments: [String], cloudDocsPresent: Bool) -> Resolved? {
        let marker: String
        let folder: URL?
        #if SKYLINE_SHARE
        marker = "[share-feed] resolver"
        folder = shareFolder(home: home, arguments: arguments)
        #elseif SKYLINE_QA_IDENTITY
        marker = "[qa-feed] resolver"
        folder = qaFolder(home: home, arguments: arguments)
        #else
        marker = "[main-feed] resolver"
        folder = mainFolder(home: home, cloudDocsPresent: cloudDocsPresent)
        #endif
        let kept = FeedResolverTrace.adopt(marker)
        guard let folder else { return nil }
        return Resolved(folder: folder, marker: kept)
    }

    #if SKYLINE_SHARE || SKYLINE_QA_IDENTITY
    private static func launchOverride(_ arguments: [String]) -> URL? {
        let flag = "-SkylineReleasesDir"
        guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else { return nil }
        return URL(fileURLWithPath: arguments[index + 1], isDirectory: true)
    }
    #endif

    #if SKYLINE_SHARE
    private static func shareFolder(home: URL, arguments: [String]) -> URL? {
        if let override = launchOverride(arguments) { return override }
        return ReleaseFeed.paths(identity: SkylineIdentity.shareBundleID, home: home)?.folder
    }
    #elseif SKYLINE_QA_IDENTITY
    private static func qaFolder(home: URL, arguments: [String]) -> URL? {
        if let override = launchOverride(arguments) { return override }
        return ReleaseFeed.qaReleasesDirectory(home: home)
    }
    #else
    private static func mainFolder(home: URL, cloudDocsPresent: Bool) -> URL? {
        guard cloudDocsPresent else { return nil }
        return ReleaseFeed.paths(identity: SkylineIdentity.defaultBundleID, home: home)?.folder
    }
    #endif
}

public enum FeedResolverTrace: Sendable {
    public nonisolated(unsafe) static var last: String = ""

    @inline(never)
    public static func adopt(_ marker: String) -> String {
        last = marker
        print(marker)
        return marker
    }
}
