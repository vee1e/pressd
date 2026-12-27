import Darwin
import Foundation

enum ConfigError: Error, LocalizedError, Equatable {
    case invalidJSON(String)
    case invalidField(String)
    case invalidAction(context: String, reason: String)

    var errorDescription: String? {
        switch self {
        case let .invalidJSON(msg):
            return "Invalid config JSON: \(msg)"
        case let .invalidField(msg):
            return "Invalid config field: \(msg)"
        case let .invalidAction(context, reason):
            return "Invalid action in \(context): \(reason)"
        }
    }
}

/// NX_KEYTYPE_* constants from IOKit's ev_keymap.h, keyed by config-facing names.
enum MediaKey {
    static let namedKeys: [String: Int32] = [
        "play": 20,            // NX_KEYTYPE_PLAY (play/pause toggle)
        "next": 21,            // NX_KEYTYPE_NEXT
        "previous": 22,        // NX_KEYTYPE_PREVIOUS
        "fast": 23,            // NX_KEYTYPE_FAST
        "rewind": 24,          // NX_KEYTYPE_REWIND
        "mute": 7,             // NX_KEYTYPE_MUTE
        "sound_up": 0,         // NX_KEYTYPE_SOUND_UP
        "sound_down": 1,       // NX_KEYTYPE_SOUND_DOWN
        "brightness_up": 2,    // NX_KEYTYPE_BRIGHTNESS_UP
        "brightness_down": 3,  // NX_KEYTYPE_BRIGHTNESS_DOWN
    ]
}

enum PressdAction: Equatable {
    case middleClick
    case keyCombo(raw: String, parsed: KeyCombo)
    case shell(command: String)
    case app(bundleId: String?, name: String?)
    case fnTap(delayMs: Int)
    case mediaKey(key: String)
    case none

    var summary: String {
        switch self {
        case .middleClick:
            return "middle_click"
        case let .keyCombo(_, parsed):
            return "key_combo(\(parsed.normalizedDescription))"
        case let .shell(command):
            return "shell(\(command))"
        case let .app(bundleId, name):
            let target = bundleId ?? name ?? "?"
            return "app(\(target))"
        case let .fnTap(delayMs):
            return "fn_tap(\(delayMs)ms)"
        case let .mediaKey(key):
            return "media_key(\(key))"
        case .none:
            return "none"
        }
    }

    static func parse(from dict: [String: Any], context: String) throws -> PressdAction {
        guard let rawType = dict["type"] as? String else {
            throw ConfigError.invalidAction(context: context, reason: "missing string field \"type\"")
        }
        let type = rawType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        switch type {
        case "middle_click":
            return .middleClick

        case "key_combo":
            guard let keys = dict["keys"] as? String else {
                throw ConfigError.invalidAction(context: context, reason: "key_combo requires string field \"keys\"")
            }
            do {
                let parsed = try KeyComboParser.parse(keys)
                return .keyCombo(raw: keys, parsed: parsed)
            } catch {
                throw ConfigError.invalidAction(context: context, reason: error.localizedDescription)
            }

        case "shell":
            guard let command = dict["command"] as? String,
                  !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ConfigError.invalidAction(context: context, reason: "shell requires non-empty string field \"command\"")
            }
            return .shell(command: command)

        case "app":
            var bundleId = (dict["bundle_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            var name = (dict["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let generic = (dict["app"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !generic.isEmpty {
                if generic.contains(".") {
                    if bundleId == nil || bundleId?.isEmpty == true {
                        bundleId = generic
                    }
                } else {
                    if name == nil || name?.isEmpty == true {
                        name = generic
                    }
                }
            }
            if bundleId?.isEmpty == true { bundleId = nil }
            if name?.isEmpty == true { name = nil }
            guard bundleId != nil || name != nil else {
                throw ConfigError.invalidAction(
                    context: context,
                    reason: "app requires non-empty \"bundle_id\", \"name\", or \"app\""
                )
            }
            return .app(bundleId: bundleId, name: name)

        case "fn_tap":
            var delayMs = 30
            if let rawDelay = dict["delay_ms"] {
                guard let parsedDelay = PressdConfig.extractStrictInt(rawDelay) else {
                    throw ConfigError.invalidAction(context: context, reason: "fn_tap \"delay_ms\" must be an integer")
                }
                guard (1...2000).contains(parsedDelay) else {
                    throw ConfigError.invalidAction(context: context, reason: "fn_tap \"delay_ms\" must be between 1 and 2000")
                }
                delayMs = parsedDelay
            }
            return .fnTap(delayMs: delayMs)

        case "media_key":
            let key: String
            if let rawKey = dict["key"] as? String {
                let normalized = rawKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard MediaKey.namedKeys[normalized] != nil else {
                    throw ConfigError.invalidAction(
                        context: context,
                        reason: "media_key \"key\" must be one of: \(MediaKey.namedKeys.keys.sorted().joined(separator: ", "))"
                    )
                }
                key = normalized
            } else {
                key = "play"
            }
            return .mediaKey(key: key)

        case "none":
            return .none

        default:
            throw ConfigError.invalidAction(
                context: context,
                reason: "unknown action type '\(rawType)' (expected one of: middle_click, key_combo, shell, app, fn_tap, media_key, none)"
            )
        }
    }

    func toJSONDictionary() -> [String: Any] {
        switch self {
        case .middleClick:
            return ["type": "middle_click"]
        case let .keyCombo(raw, _):
            return ["type": "key_combo", "keys": raw]
        case let .shell(command):
            return ["type": "shell", "command": command]
        case let .app(bundleId, name):
            var dict: [String: Any] = ["type": "app"]
            if let bundleId = bundleId { dict["bundle_id"] = bundleId }
            if let name = name { dict["name"] = name }
            return dict
        case let .fnTap(delayMs):
            if delayMs == 30 {
                return ["type": "fn_tap"]
            }
            return ["type": "fn_tap", "delay_ms": delayMs]
        case let .mediaKey(key):
            if key == "play" {
                return ["type": "media_key"]
            }
            return ["type": "media_key", "key": key]
        case .none:
            return ["type": "none"]
        }
    }
}

struct ResolvedAction: Equatable {
    let action: PressdAction
    let matchedBundleId: String?
}

struct PressdConfig: Equatable {
    var enabled: Bool
    var debug: Bool
    var pressureRawType: UInt32
    var forceStage: Int
    var swallowForceClick: Bool
    var showMenuBar: Bool
    var defaultAction: PressdAction
    var perApp: [String: PressdAction]

    static let `default` = PressdConfig(
        enabled: true,
        debug: false,
        pressureRawType: 29,
        forceStage: 2,
        swallowForceClick: true,
        showMenuBar: true,
        defaultAction: .middleClick,
        perApp: [:]
    )

    init(
        enabled: Bool = true,
        debug: Bool = false,
        pressureRawType: UInt32 = 29,
        forceStage: Int = 2,
        swallowForceClick: Bool = true,
        showMenuBar: Bool = true,
        defaultAction: PressdAction = .middleClick,
        perApp: [String: PressdAction] = [:]
    ) {
        self.enabled = enabled
        self.debug = debug
        self.pressureRawType = pressureRawType
        self.forceStage = forceStage
        self.swallowForceClick = swallowForceClick
        self.showMenuBar = showMenuBar
        self.defaultAction = defaultAction
        self.perApp = perApp
    }

    static func parse(jsonData: Data) throws -> PressdConfig {
        let rawObj: Any
        do {
            rawObj = try JSONSerialization.jsonObject(with: jsonData, options: [])
        } catch {
            throw ConfigError.invalidJSON(error.localizedDescription)
        }

        guard let root = rawObj as? [String: Any] else {
            throw ConfigError.invalidJSON("root value must be a JSON object")
        }

        var cfg = PressdConfig.default

        if let rawEnabled = root["enabled"] {
            guard let val = extractStrictBool(rawEnabled) else {
                throw ConfigError.invalidField("\"enabled\" must be a boolean")
            }
            cfg.enabled = val
        }

        if let rawDebug = root["debug"] {
            guard let val = extractStrictBool(rawDebug) else {
                throw ConfigError.invalidField("\"debug\" must be a boolean")
            }
            cfg.debug = val
        }

        if let rawShowMenuBar = root["show_menu_bar"] {
            guard let val = extractStrictBool(rawShowMenuBar) else {
                throw ConfigError.invalidField("\"show_menu_bar\" must be a boolean")
            }
            cfg.showMenuBar = val
        }

        if let rawPressureType = root["pressure_raw_type"] {
            guard let val = extractStrictInt(rawPressureType), (1...63).contains(val) else {
                throw ConfigError.invalidField("\"pressure_raw_type\" must be an integer between 1 and 63")
            }
            cfg.pressureRawType = UInt32(val)
        }

        if let rawForceStage = root["force_stage"] {
            guard let val = extractStrictInt(rawForceStage), (1...2).contains(val) else {
                throw ConfigError.invalidField("\"force_stage\" must be 1 or 2")
            }
            cfg.forceStage = val
        }

        if let rawSwallow = root["swallow_force_click"] {
            guard let val = extractStrictBool(rawSwallow) else {
                throw ConfigError.invalidField("\"swallow_force_click\" must be a boolean")
            }
            cfg.swallowForceClick = val
        }

        if let rawDefaultAction = root["default_action"] {
            guard let actionDict = rawDefaultAction as? [String: Any] else {
                throw ConfigError.invalidField("\"default_action\" must be a JSON object")
            }
            cfg.defaultAction = try PressdAction.parse(from: actionDict, context: "default_action")
        }

        if let rawPerApp = root["per_app"] {
            guard let perAppDict = rawPerApp as? [String: Any] else {
                throw ConfigError.invalidField("\"per_app\" must be a JSON object mapping bundle IDs to action objects")
            }
            var parsedPerApp: [String: PressdAction] = [:]
            for (bundleId, value) in perAppDict {
                let trimmedId = bundleId.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmedId.isEmpty else {
                    throw ConfigError.invalidField("\"per_app\" contains an empty bundle identifier key")
                }
                guard let actionDict = value as? [String: Any] else {
                    throw ConfigError.invalidField("\"per_app[\(bundleId)]\" must be a JSON object")
                }
                parsedPerApp[trimmedId] = try PressdAction.parse(from: actionDict, context: "per_app[\(trimmedId)]")
            }
            cfg.perApp = parsedPerApp
        }

        return cfg
    }

    func serializePrettyJSON() throws -> Data {
        var perAppJSON: [String: Any] = [:]
        for (bundleId, action) in perApp {
            perAppJSON[bundleId] = action.toJSONDictionary()
        }

        let dict: [String: Any] = [
            "enabled": enabled,
            "debug": debug,
            "pressure_raw_type": Int(pressureRawType),
            "force_stage": forceStage,
            "swallow_force_click": swallowForceClick,
            "show_menu_bar": showMenuBar,
            "default_action": defaultAction.toJSONDictionary(),
            "per_app": perAppJSON
        ]

        var data = try JSONSerialization.data(
            withJSONObject: dict,
            options: [.prettyPrinted, .sortedKeys]
        )
        data.append(0x0A) // trailing newline
        return data
    }

    func resolveAction(frontmostBundleId: String?) -> ResolvedAction {
        guard let frontmost = frontmostBundleId, !frontmost.isEmpty else {
            return ResolvedAction(action: defaultAction, matchedBundleId: nil)
        }

        if let exact = perApp[frontmost] {
            return ResolvedAction(action: exact, matchedBundleId: frontmost)
        }

        let lower = frontmost.lowercased()
        for key in perApp.keys.sorted() {
            if key.lowercased() == lower, let action = perApp[key] {
                return ResolvedAction(action: action, matchedBundleId: key)
            }
        }

        return ResolvedAction(action: defaultAction, matchedBundleId: nil)
    }

    var summaryLine: String {
        "enabled=\(enabled) debug=\(debug) pressure_raw_type=\(pressureRawType) force_stage=\(forceStage) swallow=\(swallowForceClick) default=\(defaultAction.summary) per_app=\(perApp.count)"
    }

    fileprivate static func extractStrictBool(_ value: Any) -> Bool? {
        guard let num = value as? NSNumber else { return nil }
        guard CFGetTypeID(num) == CFBooleanGetTypeID() else { return nil }
        return num.boolValue
    }

    fileprivate static func extractStrictInt(_ value: Any) -> Int? {
        guard let num = value as? NSNumber else { return nil }
        guard CFGetTypeID(num) != CFBooleanGetTypeID() else { return nil }
        let dbl = num.doubleValue
        guard dbl.isFinite && dbl.rounded() == dbl else { return nil }
        return num.intValue
    }
}

final class ConfigManager {
    let configFileURL: URL
    private let lock = NSLock()
    private var currentStorage: PressdConfig
    private let watchQueue = DispatchQueue(label: "com.local.pressd.config-watch")

    private var fileWatchSource: DispatchSourceFileSystemObject?
    private var dirWatchSource: DispatchSourceFileSystemObject?
    private var debounceWorkItem: DispatchWorkItem?
    private var lastSelfWrittenAt: TimeInterval = 0
    private var lastSelfWrittenData: Data?

    var onConfigChanged: ((PressdConfig) -> Void)?

    var current: PressdConfig {
        lock.lock()
        defer { lock.unlock() }
        return currentStorage
    }

    static var defaultConfigURL: URL {
        if let custom = ProcessInfo.processInfo.environment["PRESSD_CONFIG_PATH"], !custom.isEmpty {
            return URL(fileURLWithPath: (custom as NSString).expandingTildeInPath)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/pressd", isDirectory: true)
            .appendingPathComponent("config.json", isDirectory: false)
    }

    init(configFileURL: URL? = nil) {
        self.configFileURL = configFileURL ?? Self.defaultConfigURL
        self.currentStorage = .default
        ensureConfigFileExists()
        loadInitial()
    }

    deinit {
        stopWatching()
    }

    private func ensureConfigFileExists() {
        let fm = FileManager.default
        let dirURL = configFileURL.deletingLastPathComponent()
        try? fm.createDirectory(at: dirURL, withIntermediateDirectories: true)

        guard !fm.fileExists(atPath: configFileURL.path) else { return }

        if let exampleURL = Bundle.main.url(forResource: "config.example", withExtension: "json"),
           let exampleData = try? Data(contentsOf: exampleURL) {
            do {
                try exampleData.write(to: configFileURL, options: .atomic)
                Logger.shared.info("seeded default config from bundle at \(configFileURL.path)")
                return
            } catch {
                Logger.shared.warn("failed to seed config from bundle: \(error.localizedDescription)")
            }
        }

        do {
            let data = try PressdConfig.default.serializePrettyJSON()
            try data.write(to: configFileURL, options: .atomic)
            Logger.shared.info("wrote default config to \(configFileURL.path)")
        } catch {
            Logger.shared.error("failed to create default config at \(configFileURL.path): \(error.localizedDescription)")
        }
    }

    private func loadInitial() {
        do {
            let data = try Data(contentsOf: configFileURL)
            let parsed = try PressdConfig.parse(jsonData: data)
            lock.lock()
            currentStorage = parsed
            lock.unlock()
            Logger.shared.debugEnabled = parsed.debug
            Logger.shared.info("config loaded (\(configFileURL.path)): \(parsed.summaryLine)")
        } catch {
            Logger.shared.error(
                "failed to load initial config at \(configFileURL.path): \(error.localizedDescription) — using defaults"
            )
        }
    }

    func startWatching() {
        watchQueue.async { [weak self] in
            self?.armDirectoryWatcher()
            self?.armFileWatcher()
        }
    }

    func stopWatching() {
        watchQueue.sync {
            debounceWorkItem?.cancel()
            debounceWorkItem = nil
            fileWatchSource?.cancel()
            fileWatchSource = nil
            dirWatchSource?.cancel()
            dirWatchSource = nil
        }
    }

    func reload(reason: String) {
        watchQueue.async { [weak self] in
            self?.performReload(reason: reason, fromWatcher: false)
        }
    }

    func updateAndPersist(_ mutate: (inout PressdConfig) -> Void, reason: String) {
        lock.lock()
        var updated = currentStorage
        mutate(&updated)
        currentStorage = updated
        lock.unlock()

        Logger.shared.debugEnabled = updated.debug

        do {
            let data = try updated.serializePrettyJSON()
            watchQueue.sync {
                self.lastSelfWrittenData = data
                self.lastSelfWrittenAt = ProcessInfo.processInfo.systemUptime
            }
            let dirURL = configFileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
            try data.write(to: configFileURL, options: .atomic)
            Logger.shared.info("config updated and persisted (reason=\(reason)): \(updated.summaryLine)")
        } catch {
            Logger.shared.error("failed to persist config (reason=\(reason)): \(error.localizedDescription)")
        }

        notifyChanged(updated)
    }

    private func performReload(reason: String, fromWatcher: Bool) {
        guard FileManager.default.fileExists(atPath: configFileURL.path) else {
            Logger.shared.warn("config reload skipped (reason=\(reason)): file does not exist at \(configFileURL.path)")
            return
        }

        do {
            let data = try Data(contentsOf: configFileURL)

            if fromWatcher,
               let selfData = lastSelfWrittenData,
               data == selfData,
               (ProcessInfo.processInfo.systemUptime - lastSelfWrittenAt) < 1.0 {
                // Skip duplicate reload triggered by our own menu persistence write.
                return
            }

            let parsed = try PressdConfig.parse(jsonData: data)
            lock.lock()
            currentStorage = parsed
            lock.unlock()
            Logger.shared.debugEnabled = parsed.debug
            Logger.shared.info("config reloaded (reason=\(reason)): \(parsed.summaryLine)")
            notifyChanged(parsed)
        } catch {
            Logger.shared.error(
                "config reload failed (reason=\(reason)): \(error.localizedDescription) — keeping previous valid config"
            )
        }
    }

    private func notifyChanged(_ config: PressdConfig) {
        DispatchQueue.main.async { [weak self] in
            self?.onConfigChanged?(config)
        }
    }

    private func scheduleWatcherReload() {
        debounceWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.performReload(reason: "file_watch", fromWatcher: true)
            self.armFileWatcher()
        }
        debounceWorkItem = item
        watchQueue.asyncAfter(deadline: .now() + .milliseconds(150), execute: item)
    }

    private func armFileWatcher() {
        fileWatchSource?.cancel()
        fileWatchSource = nil

        let fd = Darwin.open(configFileURL.path, O_EVTONLY)
        guard fd >= 0 else {
            return
        }

        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .extend, .attrib, .delete, .rename, .revoke],
            queue: watchQueue
        )
        src.setEventHandler { [weak self] in
            self?.scheduleWatcherReload()
        }
        src.setCancelHandler {
            Darwin.close(fd)
        }
        fileWatchSource = src
        src.resume()
    }

    private func armDirectoryWatcher() {
        dirWatchSource?.cancel()
        dirWatchSource = nil

        let dirPath = configFileURL.deletingLastPathComponent().path
        let fd = Darwin.open(dirPath, O_EVTONLY)
        guard fd >= 0 else {
            Logger.shared.warn("could not watch config directory \(dirPath)")
            return
        }

        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete],
            queue: watchQueue
        )
        src.setEventHandler { [weak self] in
            self?.scheduleWatcherReload()
        }
        src.setCancelHandler {
            Darwin.close(fd)
        }
        dirWatchSource = src
        src.resume()
    }
}
