import AppKit
import Darwin
import Foundation

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var configManager: ConfigManager?
    private var eventTapManager: EventTapManager?
    private var statusBarController: StatusBarController?
    private var signalSources: [DispatchSourceSignal] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        let osVer = ProcessInfo.processInfo.operatingSystemVersionString
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"
        Logger.shared.info("pressd v\(version) starting (pid=\(getpid()), macOS=\(osVer))")

        guard SingleInstanceLock.acquire() else {
            Logger.shared.error("another pressd instance already holds the lock — exiting")
            exit(0)
        }

        installSignalHandlers()

        let cfgManager = ConfigManager()
        self.configManager = cfgManager

        let tapManager = EventTapManager(config: cfgManager.current)
        self.eventTapManager = tapManager

        let statusBar = StatusBarController(configManager: cfgManager, eventTapManager: tapManager)
        self.statusBarController = statusBar

        cfgManager.onConfigChanged = { [weak tapManager, weak statusBar] newConfig in
            Logger.shared.debugEnabled = newConfig.debug
            tapManager?.applyConfig(newConfig)
            statusBar?.refreshUI()
        }

        tapManager.onStatusChanged = { [weak statusBar] _ in
            DispatchQueue.main.async {
                statusBar?.refreshUI()
            }
        }

        tapManager.start()
        cfgManager.startWatching()
        statusBar.refreshUI()
    }

    func applicationWillTerminate(_ notification: Notification) {
        Logger.shared.info("pressd shutting down")
        configManager?.stopWatching()
        eventTapManager?.stop()
    }

    private func installSignalHandlers() {
        for sig in [SIGINT, SIGTERM] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler {
                Logger.shared.info("received signal \(sig) — terminating")
                NSApplication.shared.terminate(nil)
            }
            source.resume()
            signalSources.append(source)
        }
    }
}

private enum SingleInstanceLock {
    private static var lockFD: Int32 = -1

    static func acquire() -> Bool {
        let lockURL = ConfigManager.defaultConfigURL
            .deletingLastPathComponent()
            .appendingPathComponent("pressd.lock")
        try? FileManager.default.createDirectory(
            at: lockURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let fd = Darwin.open(lockURL.path, O_CREAT | O_RDWR, 0o644)
        guard fd >= 0 else {
            return true
        }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            Darwin.close(fd)
            return false
        }
        lockFD = fd
        return true
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
