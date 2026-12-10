import Foundation

/// One baked identity for every on-disk path. `build-app.sh --shared` passes `-DSKYLINE_SHARE`;
/// Package.swift is unchanged. Pure helpers take the identity as a parameter so both variants are
/// tested on the default build.
public enum SkylineIdentity {
    public static let defaultBundleID = "com.briangage.Skyline"
    public static let shareBundleID = "com.briangage.Skyline.share"
    public static let qaBundleID = "com.briangage.Skyline.qa"
    public static let defaultWidgetBundleID = "com.briangage.Skyline.Widget"
    public static let shareWidgetBundleID = "com.briangage.Skyline.share.Widget"
    public static let qaWidgetBundleID = "com.briangage.Skyline.qa.Widget"
    /// MacBook Neo leaf of "Skyline Local Signing". The only leaf the share installer accepts.
    public static let neoLeafSHA1 = "54F905943CCCFD406F9E8CE0089B192DCA6B7F30"
    /// Retired M1 Max leaf. Brian's installer still accepts it; the share installer does not.
    public static let m1LeafSHA1 = "7e4d9f1dc62e5fc81f7d9c2b3f882a9eb15a28d6"

    #if SKYLINE_SHARE && SKYLINE_QA_IDENTITY
    #error("SKYLINE_SHARE and SKYLINE_QA_IDENTITY are mutually exclusive")
    #endif

    #if SKYLINE_SHARE
    public static let bundleID = shareBundleID
    public static let widgetBundleID = shareWidgetBundleID
    public static let isShareBuild = true
    public static let isQABuild = false
    #elseif SKYLINE_QA_IDENTITY
    public static let bundleID = qaBundleID
    public static let widgetBundleID = qaWidgetBundleID
    public static let isShareBuild = false
    public static let isQABuild = true
    #else
    public static let bundleID = defaultBundleID
    public static let widgetBundleID = defaultWidgetBundleID
    public static let isShareBuild = false
    public static let isQABuild = false
    #endif

    public static func isShare(_ identity: String) -> Bool { identity == shareBundleID }
    public static func isDefault(_ identity: String) -> Bool { identity == defaultBundleID }
    public static func isQA(_ identity: String) -> Bool { identity == qaBundleID }

    /// `-SkylineSyncFile` suite. The share build ignores that flag; this is the default-build suite.
    public static func overrideSuite(for identity: String) -> String {
        if identity == shareBundleID { return "com.briangage.Skyline.share.synctest" }
        if identity == qaBundleID { return "com.briangage.Skyline.qa.synctest" }
        return "com.briangage.Skyline.synctest"
    }

    public static func applicationSupportDirectory(identity: String, base: URL) -> URL {
        base.appendingPathComponent(identity, isDirectory: true)
    }

    public static func verificationDirectory(identity: String, base: URL) -> URL {
        base.appendingPathComponent("\(identity)/verification", isDirectory: true)
    }

    public static func benchmarkDirectory(identity: String, base: URL) -> URL {
        base.appendingPathComponent("\(identity)/verification/benchmark", isDirectory: true)
    }

    public static func forecastHistoryDirectory(identity: String, base: URL) -> URL {
        base.appendingPathComponent(identity, isDirectory: true)
    }

    public static func responsesDirectory(identity: String, base: URL) -> URL {
        base.appendingPathComponent("\(identity)/responses", isDirectory: true)
    }

    public static func radarTilesDirectory(identity: String, base: URL) -> URL {
        base.appendingPathComponent("\(identity)/radar-tiles", isDirectory: true)
    }

    public static func updateMarkerURL(identity: String, home: URL) -> URL {
        home.appendingPathComponent("Library/Caches/\(identity)/update-in-progress")
    }

    public static func cacheDirectory(identity: String, home: URL) -> URL {
        home.appendingPathComponent("Library/Caches/\(identity)", isDirectory: true)
    }

    public static func widgetRelativeDirectory(identity: String) -> String {
        "Library/Application Support/\(identity)/Widget"
    }

    public static func widgetEntitlementPath(identity: String) -> String {
        "/Library/Application Support/\(identity)/Widget/"
    }
}
