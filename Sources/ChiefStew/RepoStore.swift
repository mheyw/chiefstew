import ChiefStewCore
import Foundation

/// The registered repos. UserDefaults `repos`; `$CHIEFSTEW_REPOS` (colon-separated) overrides it
/// for dev runs. Nothing is registered automatically: the Add Repo wizard suggests git repos it
/// finds, and the owner picks (review: autoseed-executes-unreviewed-repos). The reading lives in
/// Core (`RegisteredRepos`), shared with `chiefstew ready --all`.
enum RepoStore {
    static let key = RegisteredRepos.key

    static func load(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        defaults: UserDefaults = .standard
    ) -> [String] {
        RegisteredRepos.load(environment: environment, defaults: defaults)
    }

    /// Repos to suggest, without touching macOS-protected folders (see RepoSuggestions).
    static func suggestions() -> [String] { RepoSuggestions.find() }
}
