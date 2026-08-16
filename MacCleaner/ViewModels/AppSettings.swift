import Foundation
import Observation

/// User preferences, persisted to `UserDefaults`.
@MainActor
@Observable
final class AppSettings {

    static let shared = AppSettings()

    private enum Key {
        static let largeFileThresholdMB = "largeFileThresholdMB"
        static let requireConfirmation = "requireConfirmation"
        static let showDeveloperTargets = "showDeveloperTargets"
        static let hideEmptyTargets = "hideEmptyTargets"
    }

    @ObservationIgnored private let defaults: UserDefaults

    /// Minimum size for a file to appear under "Large Files".
    var largeFileThresholdMB: Int {
        didSet { defaults.set(largeFileThresholdMB, forKey: Key.largeFileThresholdMB) }
    }

    /// Show the confirmation sheet before anything is removed. On by default, and
    /// deliberately prominent in Settings — turning it off is the user's call, but
    /// it should be a deliberate one.
    var requireConfirmation: Bool {
        didSet { defaults.set(requireConfirmation, forKey: Key.requireConfirmation) }
    }

    var showDeveloperTargets: Bool {
        didSet { defaults.set(showDeveloperTargets, forKey: Key.showDeveloperTargets) }
    }

    var hideEmptyTargets: Bool {
        didSet { defaults.set(hideEmptyTargets, forKey: Key.hideEmptyTargets) }
    }

    var largeFileThresholdBytes: Int64 { Int64(largeFileThresholdMB) * 1024 * 1024 }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [
            Key.largeFileThresholdMB: 250,
            Key.requireConfirmation: true,
            Key.showDeveloperTargets: true,
            Key.hideEmptyTargets: true,
        ])
        self.largeFileThresholdMB = defaults.integer(forKey: Key.largeFileThresholdMB)
        self.requireConfirmation = defaults.bool(forKey: Key.requireConfirmation)
        self.showDeveloperTargets = defaults.bool(forKey: Key.showDeveloperTargets)
        self.hideEmptyTargets = defaults.bool(forKey: Key.hideEmptyTargets)
    }
}
