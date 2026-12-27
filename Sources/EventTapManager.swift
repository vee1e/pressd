import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import IOKit

enum EventTapMode: Equatable {
    case stopped
    case active
    case listenOnlyDegraded

    var statusLabel: String {
        switch self {
        case .stopped:
            return "Tap Not Installed"
        case .active:
            return "Listening (Active)"
        case .listenOnlyDegraded:
            return "Listening (Accessibility Required)"
        }
    }
}

final class EventTapManager {
    private static let cgGestureHIDTypeField = CGEventField(rawValue: 110)!

    private var config: PressdConfig
    private let stateMachine: ForceClickStateMachine
    private let actionExecutor: ActionExecutor

    private var tapPort: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var installedPressureRawType: UInt32 = 29
    private var permissionUpgradeTimer: DispatchSourceTimer?
    private(set) var mode: EventTapMode = .stopped {
        didSet {
            if mode != oldValue {
                onStatusChanged?(mode)
            }
        }
    }

    var onStatusChanged: ((EventTapMode) -> Void)?

    init(config: PressdConfig, actionExecutor: ActionExecutor = ActionExecutor()) {
        self.config = config
        self.stateMachine = ForceClickStateMachine(params: EngineParameters(from: config))
        self.actionExecutor = actionExecutor
    }

    deinit {
        stop()
    }

    func start() {
        checkForceTouchHardwarePresenceOnce()
        installTap()
    }

    func stop() {
        stopPermissionUpgradeTimer()
        teardownTap()
        mode = .stopped
    }

    func applyConfig(_ newConfig: PressdConfig) {
        let rawTypeChanged = (newConfig.pressureRawType != installedPressureRawType)
        self.config = newConfig
        self.stateMachine.updateParameters(EngineParameters(from: newConfig))

        if rawTypeChanged && tapPort != nil {
            Logger.shared.info("pressure_raw_type changed to \(newConfig.pressureRawType) — reinstalling event tap")
            installTap()
        } else if tapPort == nil {
            installTap()
        }
    }

    func requestAccessibilityPrompt() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(options)
        Logger.shared.info("requested Accessibility permission prompt (AXIsProcessTrusted=\(trusted))")
        if trusted && mode != .active {
            installTap()
        }
    }

    private func installTap() {
        teardownTap()

        let rawPressureType = config.pressureRawType
        installedPressureRawType = rawPressureType

        let mask: CGEventMask =
            (CGEventMask(1) << CGEventMask(rawPressureType)) |
            (CGEventMask(1) << CGEventMask(CGEventType.leftMouseDown.rawValue)) |
            (CGEventMask(1) << CGEventMask(CGEventType.leftMouseUp.rawValue)) |
            (CGEventMask(1) << CGEventMask(CGEventType.leftMouseDragged.rawValue))

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let callback: CGEventTapCallBack = { proxy, type, event, userInfo in
            guard let userInfo = userInfo else {
                return Unmanaged.passUnretained(event)
            }
            let manager = Unmanaged<EventTapManager>.fromOpaque(userInfo).takeUnretainedValue()
            return manager.handleTapCallback(proxy: proxy, type: type, event: event)
        }

        // Primary path: active tap at kCGSessionEventTap, kCGHeadInsertEventTap, kCGEventTapOptionDefault
        if let activePort = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: selfPtr
        ) {
            attachTapPort(activePort)
            stopPermissionUpgradeTimer()
            mode = .active
            Logger.shared.info(
                "event tap installed — listening (mode=active, tap=kCGSessionEventTap/head/default, mask=0x\(String(mask, radix: 16)), pressure_raw_type=\(rawPressureType), force_stage=\(config.forceStage), swallow=\(config.swallowForceClick))"
            )
            return
        }

        let axTrusted = AXIsProcessTrusted()
        Logger.shared.warn(
            "active CGEventTap (kCGEventTapOptionDefault) creation returned nil (AXIsProcessTrusted=\(axTrusted)); grant Accessibility permission to pressd.app in System Settings -> Privacy & Security -> Accessibility"
        )

        // Degraded fallback when Accessibility has not yet been granted: install listen-only tap so the
        // runloop tap is live for status/debug observation and automatically upgrades to defaultTap once trusted.
        if let passivePort = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: selfPtr
        ) {
            attachTapPort(passivePort)
            mode = .listenOnlyDegraded
            Logger.shared.info(
                "event tap installed — listening (mode=listen_only_degraded, tap=kCGSessionEventTap/head/listenOnly, mask=0x\(String(mask, radix: 16)), pressure_raw_type=\(rawPressureType); waiting for Accessibility permission to upgrade to active tap)"
            )
            startPermissionUpgradeTimer()
        } else {
            mode = .stopped
            Logger.shared.error("CGEventTap creation failed in both default and listenOnly modes (check Accessibility & Input Monitoring permissions)")
            startPermissionUpgradeTimer()
        }
    }

    private func attachTapPort(_ port: CFMachPort) {
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        self.tapPort = port
        self.runLoopSource = source
    }

    private func teardownTap() {
        if let port = tapPort {
            CGEvent.tapEnable(tap: port, enable: false)
            CFMachPortInvalidate(port)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        runLoopSource = nil
        tapPort = nil
    }

    private func startPermissionUpgradeTimer() {
        guard permissionUpgradeTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + .seconds(3), repeating: .seconds(3))
        timer.setEventHandler { [weak self] in
            guard let self = self else { return }
            if self.mode != .active && AXIsProcessTrusted() {
                Logger.shared.info("Accessibility trust detected — upgrading event tap to active mode (kCGEventTapOptionDefault)")
                self.installTap()
            } else if self.mode == .stopped {
                self.installTap()
            }
        }
        permissionUpgradeTimer = timer
        timer.resume()
    }

    private func stopPermissionUpgradeTimer() {
        permissionUpgradeTimer?.cancel()
        permissionUpgradeTimer = nil
    }

    private func handleTapCallback(
        proxy: CGEventTapProxy,
        type: CGEventType,
        event: CGEvent
    ) -> Unmanaged<CGEvent>? {
        // 1. Re-enable tap immediately on out-of-band disable notifications.
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            let reason = (type == .tapDisabledByTimeout) ? "timeout" : "user_input"
            Logger.shared.warn("event tap disabled by \(reason) — re-enabling")
            if let port = tapPort {
                CGEvent.tapEnable(tap: port, enable: true)
            }
            stateMachine.resetTransientPressState()
            return Unmanaged.passUnretained(event)
        }

        // 2. Always pass through synthetic events posted by pressd itself.
        if event.getIntegerValueField(.eventSourceUserData) == ActionExecutor.syntheticEventTag {
            return Unmanaged.passUnretained(event)
        }

        let now = ProcessInfo.processInfo.systemUptime
        let rawType = type.rawValue

        // 3. Mouse state tracking (direct CGEvent field reads only — never convert mouse CGEvents to NSEvent).
        if type == .leftMouseDown || type == .leftMouseUp || type == .leftMouseDragged {
            let inputEvent: EngineInputEvent
            let typeName: String
            switch type {
            case .leftMouseDown:
                inputEvent = .leftMouseDown
                typeName = "leftMouseDown"
            case .leftMouseUp:
                inputEvent = .leftMouseUp
                typeName = "leftMouseUp"
            default:
                inputEvent = .leftMouseDragged
                typeName = "leftMouseDragged"
            }

            let transition = stateMachine.handle(inputEvent, now: now)
            if transition.emitNonForceTouchWarning {
                Logger.shared.warn(
                    "mouse click completed without any pressure events arriving (raw_type=\(config.pressureRawType)) — current pointing device may not be a Force Touch trackpad"
                )
            }

            if Logger.shared.debugEnabled {
                let loc = event.location
                let clickState = event.getIntegerValueField(.mouseEventClickState)
                let button = event.getIntegerValueField(.mouseEventButtonNumber)
                let cgPressure = event.getDoubleValueField(.mouseEventPressure)
                let subtype = event.getIntegerValueField(.mouseEventSubtype)
                let elapsedStr = stateMachine.elapsedSinceForceActivationMs(now: now).map { "\($0)ms" } ?? "n/a"
                let effectiveDisp = (mode == .active) ? transition.disposition.rawValue : "PASS(listen_only)"
                Logger.shared.debug(
                    "mouse event=\(typeName)(raw=\(rawType)) decision=\(effectiveDisp) clickState=\(clickState) btn=\(button) subtype=\(subtype) cgPressure=\(String(format: "%.3f", cgPressure)) flags=0x\(String(event.flags.rawValue, radix: 16)) loc=(\(Int(loc.x)),\(Int(loc.y))) state=[fingerDown=\(stateMachine.fingerDown), forceActive=\(stateMachine.forceActive), forceElapsed=\(elapsedStr)] reason=\"\(transition.reason)\""
                )
            }

            if transition.disposition == .swallow && mode == .active {
                return nil
            }
            return Unmanaged.passUnretained(event)
        }

        // 4. Raw pressure / gesture event (default raw CGEventType 29).
        if rawType == config.pressureRawType {
            var exceptionReason: NSString?
            let snap = PressdExtractPressureEvent(event, &exceptionReason)

            if snap.hadException.boolValue {
                Logger.shared.debug(
                    "guarded NSEvent conversion caught exception on raw_type=\(rawType): \(exceptionReason ?? "unknown") — passing event untouched"
                )
                return Unmanaged.passUnretained(event)
            }

            let cgPressure = event.getDoubleValueField(.mouseEventPressure)
            let cgSubtype = event.getIntegerValueField(.mouseEventSubtype)
            let cgHIDType = event.getIntegerValueField(Self.cgGestureHIDTypeField)
            let loc = event.location

            guard snap.converted.boolValue && snap.isPressureEvent.boolValue else {
                // Raw type 29 also carries non-pressure gestures (magnify, rotate, swipe, begin/end gesture).
                if Logger.shared.debugEnabled {
                    Logger.shared.debug(
                        "gesture event raw_type=\(rawType) non-pressure (converted=\(snap.converted.boolValue), nsType=\(snap.nsEventType), cgHIDType=\(cgHIDType), cgSubtype=\(cgSubtype), cgPressure=\(String(format: "%.3f", cgPressure))) decision=PASS"
                    )
                }
                return Unmanaged.passUnretained(event)
            }

            let stage = Int(snap.stage)
            let nsPressure = snap.pressure
            let transition = stateMachine.handle(.pressure(stage: stage, pressure: nsPressure), now: now)

            if Logger.shared.debugEnabled {
                let effectiveDisp = (mode == .active) ? transition.disposition.rawValue : "PASS(listen_only)"
                Logger.shared.debug(
                    "pressure event raw_type=\(rawType) nsType=\(snap.nsEventType) stage=\(stage) pressure=\(String(format: "%.3f", nsPressure)) stageTransition=\(String(format: "%.3f", Double(snap.stageTransition))) phase=0x\(String(snap.phase, radix: 16)) cgHIDType=\(cgHIDType) cgPressure=\(String(format: "%.3f", cgPressure)) flags=0x\(String(event.flags.rawValue, radix: 16)) loc=(\(Int(loc.x)),\(Int(loc.y))) decision=\(effectiveDisp) fire=\(transition.shouldFireAction) state=[fingerDown=\(stateMachine.fingerDown), forceActive=\(stateMachine.forceActive)] reason=\"\(transition.reason)\""
                )
            }

            if transition.shouldFireAction {
                let frontmostBundleId = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
                let resolved = config.resolveAction(frontmostBundleId: frontmostBundleId)
                actionExecutor.execute(
                    action: resolved.action,
                    cursorLocation: loc,
                    frontmostBundleId: frontmostBundleId,
                    matchedPerAppRule: resolved.matchedBundleId
                )
            }

            if transition.disposition == .swallow && mode == .active {
                return nil
            }
            return Unmanaged.passUnretained(event)
        }

        return Unmanaged.passUnretained(event)
    }

    private func checkForceTouchHardwarePresenceOnce() {
        guard let matching = IOServiceMatching("AppleMultitouchDevice") else { return }
        var iterator: io_iterator_t = 0
        let kr = IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator)
        guard kr == KERN_SUCCESS else { return }
        defer { IOObjectRelease(iterator) }

        var anyMultitouch = false
        var anyForceSupported = false
        var service = IOIteratorNext(iterator)
        while service != 0 {
            defer {
                IOObjectRelease(service)
                service = IOIteratorNext(iterator)
            }
            anyMultitouch = true
            if let prop = IORegistryEntryCreateCFProperty(
                service,
                "ForceSupported" as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue() as? Bool, prop {
                anyForceSupported = true
                break
            }
            if let prop = IORegistryEntryCreateCFProperty(
                service,
                "ActuateDetents" as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue() {
                _ = prop
                anyForceSupported = true
                break
            }
        }

        if !anyMultitouch {
            Logger.shared.warn(
                "no AppleMultitouchDevice found in IORegistry (headless Mac or standard mouse only) — no Force Touch pressure events will arrive unless a Force Touch trackpad is connected"
            )
            stateMachine.markNonForceTouchWarningLogged()
        } else if !anyForceSupported {
            Logger.shared.warn(
                "multitouch device present without ForceSupported property — device may not emit Force Touch stage 2 pressure events"
            )
        } else {
            Logger.shared.info("Force Touch capable multitouch device detected in IORegistry")
        }
    }
}
