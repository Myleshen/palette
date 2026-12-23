import Combine
import Foundation
import PaletteCore
import PalettePlatform

/// Background release check. It never installs anything: the menu item it
/// feeds runs the Homebrew command in the embedded terminal.
@MainActor
final class UpdateService: ObservableObject {
    enum Status: Equatable {
        case idle
        case checking
        case upToDate
        case available(String)
        case failed(String)
    }

    struct Release: Equatable {
        let version: String
        let url: URL
        let channel: UpdateChannel
        let isChannelSwitch: Bool
    }

    @Published private(set) var status: Status = .idle
    @Published private(set) var available: Release?
    @Published private(set) var lastChecked: Date?
    /// Version whose menu notice the user dismissed; stays until a newer
    /// version is offered.
    private(set) var dismissedVersion: String?

    var isUpdateNoticeDismissed: Bool {
        guard let available else { return false }
        return !UpdatePolicy.shouldShowNotice(
            version: available.version,
            dismissedVersion: dismissedVersion
        )
    }

    /// The Homebrew command for the target release, or for the selected channel
    /// when nothing is available yet.
    var updateCommand: String {
        if let available {
            return UpdatePolicy.command(from: currentVersion, to: available.version, includeUpdate: true)
        }
        return UpdatePolicy.command(from: currentVersion, toChannel: selectedChannel, includeUpdate: true)
    }

    var copyUpdateCommand: String {
        if let available {
            return UpdatePolicy.command(from: currentVersion, to: available.version, includeUpdate: false)
        }
        return UpdatePolicy.command(from: currentVersion, toChannel: selectedChannel, includeUpdate: false)
    }

    let currentVersion: String
    var installedChannel: UpdateChannel { UpdatePolicy.installedChannel(for: currentVersion) }
    var selectedChannel: UpdateChannel {
        UpdatePolicy.effectiveChannel(configured: configuredChannel, currentVersion: currentVersion)
    }
    var isPrereleaseChannel: Bool { selectedChannel == .beta }

    /// Fires whenever `available` changes so the status menu can be rebuilt.
    var onAvailabilityChange: (() -> Void)?

    private enum Key {
        static let lastCheck = "updates.lastCheck"
        static let notifiedVersion = "updates.notifiedVersion"
        static let latestVersion = "updates.latestVersion"
        static let latestURL = "updates.latestURL"
        static let failures = "updates.failures"
        static let retryAfter = "updates.retryAfter"
        static let dismissedVersion = "updates.dismissedVersion"
    }

    private enum UpdateError: Error {
        case http(Int)
        case malformed
    }

    private let defaults: UserDefaults
    private let fetch: @MainActor (UpdateChannel) async throws -> ReleaseInfo
    private let notify: @MainActor (String, String, String) -> Void
    private var configuredChannel: UpdateChannel?
    private var automaticEnabled = true
    private var failures = 0
    private var isChecking = false
    private var generation = 0
    private var checkTask: Task<Void, Never>?

    init(
        defaults: UserDefaults = .standard,
        currentVersion: String? = nil,
        fetcher: (@MainActor (UpdateChannel) async throws -> ReleaseInfo)? = nil,
        notifier: (@MainActor (String, String, String) -> Void)? = nil
    ) {
        self.defaults = defaults
        self.currentVersion = currentVersion
            ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ?? "0.0.0"
        self.fetch = fetcher ?? { try await Self.fetchLatest(channel: $0) }
        self.notify = notifier ?? {
            SystemNotification.postIfPermitted(title: $0, body: $1, identifier: $2)
        }
    }

    /// Restores the cached answer immediately, then checks only when the
    /// 12-hour window and the failure backoff both allow it.
    func start(automatic: Bool, configuredChannel: UpdateChannel? = nil) {
        automaticEnabled = automatic
        self.configuredChannel = configuredChannel
        lastChecked = defaults.object(forKey: Key.lastCheck) as? Date
        failures = defaults.integer(forKey: Key.failures)
        dismissedVersion = defaults.string(forKey: Key.dismissedVersion)
        available = nil
        status = .idle
        if let version = defaults.string(forKey: Key.latestVersion),
           let raw = defaults.string(forKey: Key.latestURL),
           let url = URL(string: raw) {
            let targetChannel = UpdatePolicy.installedChannel(for: version)
            let fitsChannel = targetChannel == .stable || selectedChannel == .beta
            if fitsChannel,
               UpdatePolicy.shouldOffer(
                   currentVersion: currentVersion,
                   selectedChannel: selectedChannel,
                   targetVersion: version
               ) {
                available = Release(
                    version: version,
                    url: url,
                    channel: targetChannel,
                    isChannelSwitch: UpdatePolicy.isChannelSwitch(
                        currentVersion: currentVersion,
                        targetVersion: version
                    )
                )
                status = .available(version)
            }
        }
        onAvailabilityChange?()
        checkAutomatically()
    }

    func setAutomatic(_ enabled: Bool) {
        automaticEnabled = enabled
        if enabled { checkAutomatically() }
    }

    /// Hides the menu-bar update notice for the offered version. Settings
    /// keeps the explicit Update/Switch button so the update is still reachable.
    func dismissUpdateNotice() {
        guard let available else { return }
        dismissedVersion = available.version
        defaults.set(available.version, forKey: Key.dismissedVersion)
        onAvailabilityChange?()
    }

    /// Switching channel invalidates any in-flight check and drops answers from
    /// the old channel. It only re-checks when automatic checks are on: a
    /// manual-only setup resets state and waits for the Check now button.
    func setChannel(_ configured: UpdateChannel?) {
        let previous = selectedChannel
        configuredChannel = configured
        guard selectedChannel != previous else { return }
        generation += 1
        checkTask?.cancel()
        checkTask = nil
        isChecking = false
        available = nil
        status = .idle
        lastChecked = nil
        defaults.removeObject(forKey: Key.latestVersion)
        defaults.removeObject(forKey: Key.latestURL)
        defaults.removeObject(forKey: Key.lastCheck)
        onAvailabilityChange?()
        if automaticEnabled { checkAutomatically() }
    }

    /// Silent by design: failures leave the last known answer on screen.
    func checkAutomatically() {
        guard automaticEnabled, !isChecking else { return }
        let now = Date()
        let retryAfter = defaults.object(forKey: Key.retryAfter) as? Date
        guard UpdatePolicy.isCheckDue(lastCheck: lastChecked, now: now),
              UpdatePolicy.isRetryAllowed(retryAfter: retryAfter, now: now) else { return }
        run(automatic: true, now: now)
    }

    /// The Settings button: ignores the check window and the backoff, and
    /// reports a failure instead of hiding it.
    func checkNow() {
        guard !isChecking else { return }
        run(automatic: false, now: Date())
    }

    private func run(automatic: Bool, now: Date) {
        guard SemanticVersion(currentVersion) != nil else {
            if !automatic { status = .failed("Couldn't read the installed version.") }
            return
        }
        isChecking = true
        status = .checking
        let channel = selectedChannel
        let requestGeneration = generation
        let fetch = self.fetch
        checkTask?.cancel()
        checkTask = Task { [weak self] in
            do {
                let release = try await fetch(channel)
                guard let self, !Task.isCancelled,
                      self.generation == requestGeneration,
                      self.selectedChannel == channel else { return }
                self.finish(release: release, checkedAt: now)
            } catch {
                guard let self, !Task.isCancelled,
                      self.generation == requestGeneration,
                      self.selectedChannel == channel else { return }
                self.fail(error, automatic: automatic, now: now)
            }
        }
    }

    private func finish(release: ReleaseInfo, checkedAt: Date) {
        isChecking = false
        checkTask = nil
        lastChecked = checkedAt
        defaults.set(checkedAt, forKey: Key.lastCheck)
        failures = 0
        defaults.set(0, forKey: Key.failures)
        defaults.removeObject(forKey: Key.retryAfter)

        let version = release.version.description
        if UpdatePolicy.shouldOffer(
            currentVersion: currentVersion,
            selectedChannel: selectedChannel,
            targetVersion: version
        ) {
            let targetChannel = UpdatePolicy.installedChannel(for: version)
            let isSwitch = UpdatePolicy.isChannelSwitch(currentVersion: currentVersion, targetVersion: version)
            available = Release(
                version: version,
                url: release.url,
                channel: targetChannel,
                isChannelSwitch: isSwitch
            )
            defaults.set(version, forKey: Key.latestVersion)
            defaults.set(release.url.absoluteString, forKey: Key.latestURL)
            status = .available(version)
            if UpdatePolicy.shouldNotify(
                version: version,
                lastNotified: defaults.string(forKey: Key.notifiedVersion)
            ) {
                defaults.set(version, forKey: Key.notifiedVersion)
                if isSwitch {
                    notify(
                        "Palette \(version) (\(targetChannel.title)) is available",
                        "Switch to the \(targetChannel.title) channel from the Palette menu. Relaunch Palette when Homebrew finishes.",
                        "palette.update.\(version)"
                    )
                } else {
                    notify(
                        "Palette \(version) is available",
                        "Update with Homebrew from the Palette menu.",
                        "palette.update.\(version)"
                    )
                }
            }
        } else {
            available = nil
            status = .upToDate
            defaults.removeObject(forKey: Key.latestVersion)
            defaults.removeObject(forKey: Key.latestURL)
        }
        onAvailabilityChange?()
    }

    private func fail(_ error: Error, automatic: Bool, now: Date) {
        isChecking = false
        checkTask = nil
        failures += 1
        defaults.set(failures, forKey: Key.failures)
        defaults.set(
            now.addingTimeInterval(UpdatePolicy.retryDelay(failures: failures)),
            forKey: Key.retryAfter
        )
        let message = Self.describe(error)
        if automatic {
            // A background failure stays silent and keeps an offered release
            // on screen instead of replacing it with a transient error.
            if let available {
                status = .available(available.version)
            } else {
                status = .idle
            }
        } else {
            status = .failed(message)
        }
        Log.shared.warn("Update check failed: \(message)", source: "updates")
    }

    private nonisolated static func fetchLatest(channel: UpdateChannel) async throws -> ReleaseInfo {
        let endpoint = channel == .beta ? UpdatePolicy.releasesListAPI : UpdatePolicy.releasesAPI
        var request = URLRequest(url: endpoint)
        request.timeoutInterval = 10
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Palette", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw UpdateError.malformed }
        guard http.statusCode == 200 else { throw UpdateError.http(http.statusCode) }
        let release = channel == .beta
            ? UpdatePolicy.parseReleases(data, includePrereleases: true)
            : UpdatePolicy.parseRelease(data)
        guard let release else { throw UpdateError.malformed }
        if channel == .stable,
           UpdatePolicy.installedChannel(for: release.version.description) != .stable {
            throw UpdateError.malformed
        }
        return release
    }

    private static func describe(_ error: Error) -> String {
        switch error {
        case UpdateError.http(403), UpdateError.http(429):
            return "GitHub is rate-limiting update checks. Try again later."
        case UpdateError.http(let status):
            return "GitHub returned HTTP \(status)."
        case UpdateError.malformed:
            return "GitHub's answer didn't look like a release."
        case let urlError as URLError:
            return urlError.code == .notConnectedToInternet || urlError.code == .networkConnectionLost
                ? "You're offline; couldn't check for updates."
                : "Couldn't reach GitHub: \(urlError.localizedDescription)"
        default:
            return "Couldn't check for updates: \(error.localizedDescription)"
        }
    }
}
