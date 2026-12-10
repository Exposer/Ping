import Foundation

/// Single source of truth for the app's version and bundle identity.
///
/// `build_app.sh` reads these values out of this file to generate
/// `Info.plist`, so do not change the `static let … = "…"` shape of the
/// three constants below without updating the script's parsing.
/// `Package.swift` carries no version: `swift run` builds the same code
/// without a bundle, and the bundle metadata only exists in the .app.
public enum AppVersion {
    /// Marketing version, e.g. "1.3.0".
    public static let marketing = "1.3.0"
    /// Build number, incremented on every release.
    public static let build = "4"
    /// Bundle identifier. This is a placeholder: replace it with your own
    /// identifier (ideally under a Team ID you control) before distributing
    /// the app. System notifications need a stable, unique identifier to
    /// be delivered reliably; `com.example.*` is not one.
    public static let bundleIdentifier = "com.example.Ping"
}
