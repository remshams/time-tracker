import Foundation
import TrackerClient

final class UserDefaultsConnectionSettings: ConnectionSettingsRepository {
    private let defaults: UserDefaults
    private let key = "tracker.connection"

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func load() -> ConnectionSettings? {
        defaults.data(forKey: key).flatMap {
            try? JSONDecoder().decode(ConnectionSettings.self, from: $0)
        }
    }

    func save(_ settings: ConnectionSettings) {
        if let data = try? JSONEncoder().encode(settings) { defaults.set(data, forKey: key) }
    }
}

final class UserDefaultsTrackingPreferences: TrackingPreferencesRepository {
    private let defaults: UserDefaults
    private let key = "tracker.pauseOnScreenLock"

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func load() -> TrackingPreferences {
        TrackingPreferences(pauseOnScreenLock: defaults.bool(forKey: key))
    }

    func save(_ preferences: TrackingPreferences) {
        defaults.set(preferences.pauseOnScreenLock, forKey: key)
    }
}

final class UserDefaultsMenuBarPreferences {
    private let defaults: UserDefaults
    private let key = "tracker.showDailyTotalInMenuBar"

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func load() -> Bool { defaults.object(forKey: key) as? Bool ?? true }

    func save(_ showDailyTotal: Bool) { defaults.set(showDailyTotal, forKey: key) }
}

final class UserDefaultsTaskOrder: TaskOrderRepository {
    private let defaults: UserDefaults
    private let key = "tracker.taskOrder"

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func load() -> TaskOrder { defaults.string(forKey: key).flatMap(TaskOrder.init(rawValue:)) ?? .newestFirst }

    func save(_ order: TaskOrder) { defaults.set(order.rawValue, forKey: key) }
}

final class UserDefaultsCollapsedGroups: CollapsedGroupsRepository {
    private let defaults: UserDefaults
    private let key = "tracker.collapsedProjects"

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func load() -> Set<String> { Set(defaults.stringArray(forKey: key) ?? []) }

    func save(_ groups: Set<String>) { defaults.set(groups.sorted(), forKey: key) }
}

final class UserDefaultsDefaultProject: DefaultProjectRepository {
    private let defaults: UserDefaults
    private let key = "tracker.defaultProject"

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func load() -> String? { defaults.string(forKey: key) }

    func save(_ projectID: String?) { defaults.set(projectID, forKey: key) }
}

final class UserDefaultsSwitchTimeInterval: SwitchTimeIntervalRepository {
    private let defaults: UserDefaults
    private let key = "tracker.quickTrackSwitchTimeInterval"

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func load() -> SwitchTimeInterval {
        (defaults.object(forKey: key) as? Int).flatMap(SwitchTimeInterval.init(rawValue:)) ?? .standard
    }

    func save(_ interval: SwitchTimeInterval) { defaults.set(interval.rawValue, forKey: key) }
}

final class UserDefaultsLastTrackedTasks: LastTrackedTaskRepository {
    private let defaults: UserDefaults
    private let key = "tracker.lastTrackedTasks"
    private let startsKey = "tracker.lastTrackedTaskStarts"

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func load(for settings: ConnectionSettings) -> LastTrackedTask? {
        let connection = settings.trackingIdentityKey
        guard let taskID = defaults.dictionary(forKey: key)?[connection] as? String else { return nil }
        let latestStarts = defaults.dictionary(forKey: startsKey)?[connection] as? [String: String]
        return LastTrackedTask(taskID: taskID, latestStarts: latestStarts ?? [:])
    }

    func save(_ task: LastTrackedTask, for settings: ConnectionSettings) {
        save(task.taskID, forKey: key, settings: settings)
        save(task.latestStarts, forKey: startsKey, settings: settings)
    }

    private func save(_ value: Any, forKey key: String, settings: ConnectionSettings) {
        var values = defaults.dictionary(forKey: key) ?? [:]
        values[settings.trackingIdentityKey] = value
        defaults.set(values, forKey: key)
    }
}

final class UserDefaultsGlobalShortcutPreferences {
    private let defaults: UserDefaults
    private let key = "tracker.globalShortcuts"

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func load() -> GlobalShortcuts {
        guard let data = defaults.data(forKey: key),
            let shortcuts = try? JSONDecoder().decode(GlobalShortcuts.self, from: data)
        else { return .defaults }
        return shortcuts
    }

    func save(_ shortcuts: GlobalShortcuts) {
        if let data = try? JSONEncoder().encode(shortcuts) { defaults.set(data, forKey: key) }
    }
}
