import AppKit
import Carbon.HIToolbox
import CoreGraphics
import Darwin
import Foundation

/// Executes mapped Force Click actions asynchronously off the CGEventTap callback thread.
final class ActionExecutor {
    /// Tag stamped into `.eventSourceUserData` on every synthetic CGEvent posted by pressd
    /// so `EventTapManager` passes its own synthetic events straight through.
    static let syntheticEventTag: Int64 = 0x5052_4553_5344_0001

    private let queue = DispatchQueue(label: "com.local.pressd.actions", qos: .userInteractive)

    init() {}

    func execute(
        action: PressdAction,
        cursorLocation: CGPoint,
        frontmostBundleId: String?,
        matchedPerAppRule: String?
    ) {
        let ruleLabel = matchedPerAppRule ?? "default"
        let appLabel = frontmostBundleId ?? "unknown"
        Logger.shared.info(
            "force click triggered — action=\(action.summary) frontmost=\(appLabel) rule=\(ruleLabel)"
        )

        queue.async { [weak self] in
            self?.run(action: action, cursorLocation: cursorLocation)
        }
    }

    private func run(action: PressdAction, cursorLocation: CGPoint) {
        switch action {
        case .middleClick:
            performMiddleClick(at: cursorLocation)
        case let .keyCombo(_, parsed):
            performKeyCombo(parsed)
        case let .fnTap(delayMs):
            performFnTap(delayMs: delayMs)
        case let .mediaKey(key):
            performMediaKey(key)
        case let .shell(command):
            performShell(command)
        case let .app(bundleId, name):
            performActivateApp(bundleId: bundleId, name: name)
        case .none:
            Logger.shared.info("action none — Force Click swallowed with no replacement action")
        }
    }

    private func makeEventSource() -> CGEventSource? {
        CGEventSource(stateID: .hidSystemState)
    }

    private func tag(_ event: CGEvent) {
        event.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
    }

    // MARK: - middle_click

    private func performMiddleClick(at location: CGPoint) {
        let source = makeEventSource()
        let pos = CGEvent(source: nil)?.location ?? location

        guard let down = CGEvent(
            mouseEventSource: source,
            mouseType: .otherMouseDown,
            mouseCursorPosition: pos,
            mouseButton: .center
        ),
        let up = CGEvent(
            mouseEventSource: source,
            mouseType: .otherMouseUp,
            mouseCursorPosition: pos,
            mouseButton: .center
        ) else {
            Logger.shared.error("middle_click failed: could not construct synthetic mouse events")
            return
        }

        down.setIntegerValueField(.mouseEventClickState, value: 1)
        up.setIntegerValueField(.mouseEventClickState, value: 1)
        tag(down)
        tag(up)

        down.post(tap: .cgSessionEventTap)
        usleep(45_000)
        up.post(tap: .cgSessionEventTap)

        Logger.shared.debug("middle_click posted at (\(Int(pos.x)), \(Int(pos.y)))")
    }

    // MARK: - key_combo

    private func performKeyCombo(_ combo: KeyCombo) {
        let source = makeEventSource()

        guard let down = CGEvent(keyboardEventSource: source, virtualKey: combo.keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: combo.keyCode, keyDown: false) else {
            Logger.shared.error("key_combo failed: could not construct keyboard events for \(combo.normalizedDescription)")
            return
        }

        down.flags = combo.flags
        up.flags = combo.isModifierOnly ? [] : combo.flags
        tag(down)
        tag(up)

        down.post(tap: .cgSessionEventTap)
        usleep(combo.isModifierOnly ? 25_000 : 15_000)
        up.post(tap: .cgSessionEventTap)

        Logger.shared.debug(
            "key_combo posted: \(combo.normalizedDescription) (keyCode=\(combo.keyCode), flags=0x\(String(combo.flags.rawValue, radix: 16)))"
        )
    }

    // MARK: - fn_tap

    private func performFnTap(delayMs: Int) {
        let clampedMs = max(1, min(delayMs, 2000))
        let source = makeEventSource()
        let fnKeyCode = CGKeyCode(kVK_Function) // 63

        guard let down = CGEvent(keyboardEventSource: source, virtualKey: fnKeyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: fnKeyCode, keyDown: false) else {
            Logger.shared.error("fn_tap failed: could not construct Fn keyboard events")
            return
        }

        down.flags = .maskSecondaryFn
        up.flags = []
        tag(down)
        tag(up)

        down.post(tap: .cgSessionEventTap)
        usleep(UInt32(clampedMs) * 1000)
        up.post(tap: .cgSessionEventTap)

        Logger.shared.debug("fn_tap posted (keyCode=\(fnKeyCode), delay=\(clampedMs)ms)")
    }

    // MARK: - media_key

    private func performMediaKey(_ name: String) {
        guard let keyType = MediaKey.namedKeys[name] else {
            Logger.shared.error("media_key failed: unknown key '\(name)'")
            return
        }

        // NX system-defined media key (subtype 8): data1 = (keyType << 16) | keyState,
        // where 0xA00 = key down and 0xB00 = key up. Posted at the HID level so the
        // system routes it to whatever is currently playing.
        for down in [true, false] {
            let data1 = (Int(keyType) << 16) | (down ? 0xA00 : 0xB00)
            guard let ev = NSEvent.otherEvent(
                with: .systemDefined,
                location: NSPoint(x: 0, y: 0),
                modifierFlags: NSEvent.ModifierFlags(rawValue: 0),
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: 0,
                context: nil,
                subtype: 8,
                data1: data1,
                data2: -1
            ), let cg = ev.cgEvent else {
                Logger.shared.error("media_key failed: could not construct systemDefined event")
                return
            }
            tag(cg)
            cg.post(tap: .cghidEventTap)
            if down {
                usleep(10_000)
            }
        }
        Logger.shared.debug("media_key posted (key=\(name), nxType=\(keyType))")
    }

    // MARK: - shell

    private func performShell(_ command: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command]

        if Logger.shared.debugEnabled {
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            pipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                guard !data.isEmpty,
                      let text = String(data: data, encoding: .utf8)?
                        .trimmingCharacters(in: .whitespacesAndNewlines),
                      !text.isEmpty else {
                    return
                }
                Logger.shared.debug("shell output: \(text)")
            }
        } else {
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
        }

        process.terminationHandler = { terminated in
            if let pipe = terminated.standardOutput as? Pipe {
                pipe.fileHandleForReading.readabilityHandler = nil
            }
            if terminated.terminationStatus == 0 {
                Logger.shared.debug("shell exited 0: \(command)")
            } else {
                Logger.shared.warn("shell exited \(terminated.terminationStatus): \(command)")
            }
        }

        do {
            try process.run()
        } catch {
            Logger.shared.error("shell failed to launch '\(command)': \(error.localizedDescription)")
        }
    }

    // MARK: - app

    private func performActivateApp(bundleId: String?, name: String?) {
        let workspace = NSWorkspace.shared

        // 1. Activate an already-running instance if found.
        if let running = workspace.runningApplications.first(where: { app in
            if let bid = bundleId, app.bundleIdentifier?.caseInsensitiveCompare(bid) == .orderedSame {
                return true
            }
            if let nm = name, app.localizedName?.caseInsensitiveCompare(nm) == .orderedSame {
                return true
            }
            return false
        }) {
            DispatchQueue.main.async {
                running.activate()
            }
            Logger.shared.debug("activated running app \(bundleId ?? name ?? "?")")
            return
        }

        // 2. Launch by bundle identifier.
        if let bundleId = bundleId,
           let appURL = workspace.urlForApplication(withBundleIdentifier: bundleId) {
            let openCfg = NSWorkspace.OpenConfiguration()
            workspace.openApplication(at: appURL, configuration: openCfg) { _, error in
                if let error = error {
                    Logger.shared.error("app launch failed for \(bundleId): \(error.localizedDescription)")
                } else {
                    Logger.shared.debug("launched app \(bundleId)")
                }
            }
            return
        }

        // 3. Launch by application name via /usr/bin/open -a.
        if let name = name {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            proc.arguments = ["-a", name]
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            do {
                try proc.run()
                Logger.shared.debug("launched app by name '\(name)'")
            } catch {
                Logger.shared.error("app launch failed for '\(name)': \(error.localizedDescription)")
            }
            return
        }

        Logger.shared.error("app action could not resolve target (bundle_id=\(bundleId ?? "nil"), name=\(name ?? "nil"))")
    }
}
