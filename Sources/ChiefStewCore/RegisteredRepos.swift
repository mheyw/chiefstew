import Foundation

/// The repos registered in Chief Stew: the app's UserDefaults `repos`, or `$CHIEFSTEW_REPOS`
/// (colon-separated), which overrides it for dev runs. In Core so the bundled `chiefstew`
/// command can read the app's list (`chiefstew ready --all`).
public enum RegisteredRepos {
    public static let key = "repos"
    /// The app's bundle ID when it can't be read from the enclosing app (`./build.sh` default).
    public static let defaultBundleID = "com.mheyw.chiefstew"

    public static func load(environment: [String: String], defaults: UserDefaults?) -> [String] {
        if let override = environment["CHIEFSTEW_REPOS"] {
            return override.split(separator: ":").map { PathMatch.normalize(String($0)) }
        }
        return defaults?.stringArray(forKey: key) ?? []
    }
}
