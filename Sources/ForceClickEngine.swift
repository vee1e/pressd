import Foundation

enum EventDisposition: String, Equatable {
    case passThrough = "PASS"
    case swallow = "SWALLOW"
}

struct EngineParameters: Equatable {
    var enabled: Bool
    var forceStage: Int
    var swallowForceClick: Bool
    var swallowWindowSeconds: TimeInterval

    init(
        enabled: Bool = true,
        forceStage: Int = 2,
        swallowForceClick: Bool = true,
        swallowWindowSeconds: TimeInterval = 0.400
    ) {
        self.enabled = enabled
        self.forceStage = forceStage
        self.swallowForceClick = swallowForceClick
        self.swallowWindowSeconds = swallowWindowSeconds
    }

    init(from config: PressdConfig, swallowWindowSeconds: TimeInterval = 0.400) {
        self.enabled = config.enabled
        self.forceStage = config.forceStage
        self.swallowForceClick = config.swallowForceClick
        self.swallowWindowSeconds = swallowWindowSeconds
    }
}

enum EngineInputEvent: Equatable {
    case leftMouseDown
    case leftMouseDragged
    case leftMouseUp
    case pressure(stage: Int, pressure: Float)
}

struct EngineTransition: Equatable {
    let disposition: EventDisposition
    let shouldFireAction: Bool
    let emitNonForceTouchWarning: Bool
    let reason: String
}

/// Pure, deterministic Force Click state machine decoupled from CoreGraphics handles.
///
/// Rules:
/// - Tracks `fingerDown` between `leftMouseDown` and `leftMouseUp`.
/// - When a pressure event with `stage >= forceStage` (default 2) arrives while `fingerDown`,
///   fires the mapped action ONCE per press and marks `forceActive` with a timestamp.
/// - While `forceActive` (within `swallowWindowSeconds` = 400ms of activation), if
///   `swallowForceClick` is enabled:
///   - swallows `leftMouseUp` occurring within the 400ms window,
///   - swallows `leftMouseDown` arriving while `forceActive`,
///   - swallows stage >= `forceStage` pressure events while `forceActive` so native
///     Quick Look / Look Up does not co-fire alongside the mapped action.
/// - Never touches events when no force is active; normal clicks pass through untouched.
/// - Clears `forceActive` on `leftMouseUp` or when the 400ms window expires.
/// - Emits `emitNonForceTouchWarning` once if clicks occur without any pressure events ever arriving.
final class ForceClickStateMachine {
    private(set) var params: EngineParameters
    private(set) var fingerDown: Bool = false
    private(set) var firedForCurrentPress: Bool = false
    private(set) var forceActive: Bool = false
    private(set) var forceActivatedAt: TimeInterval?
    private(set) var everReceivedPressureEvent: Bool = false
    private(set) var nonForceTouchWarningLogged: Bool = false

    init(params: EngineParameters = EngineParameters()) {
        self.params = params
    }

    func updateParameters(_ newParams: EngineParameters) {
        let wasEnabled = params.enabled
        params = newParams
        if wasEnabled && !newParams.enabled {
            resetTransientPressState()
        }
    }

    func resetTransientPressState() {
        fingerDown = false
        firedForCurrentPress = false
        forceActive = false
        forceActivatedAt = nil
    }

    func markNonForceTouchWarningLogged() {
        nonForceTouchWarningLogged = true
    }

    func elapsedSinceForceActivationMs(now: TimeInterval) -> Int? {
        guard let activatedAt = forceActivatedAt else { return nil }
        return Int(((now - activatedAt) * 1000.0).rounded())
    }

    private func expireForceWindowIfNeeded(now: TimeInterval) {
        guard forceActive, let activatedAt = forceActivatedAt else { return }
        if (now - activatedAt) > params.swallowWindowSeconds {
            forceActive = false
            forceActivatedAt = nil
        }
    }

    func handle(_ event: EngineInputEvent, now: TimeInterval) -> EngineTransition {
        guard params.enabled else {
            resetTransientPressState()
            return EngineTransition(
                disposition: .passThrough,
                shouldFireAction: false,
                emitNonForceTouchWarning: false,
                reason: "disabled"
            )
        }

        expireForceWindowIfNeeded(now: now)

        switch event {
        case .leftMouseDown:
            if forceActive {
                let disp: EventDisposition = params.swallowForceClick ? .swallow : .passThrough
                return EngineTransition(
                    disposition: disp,
                    shouldFireAction: false,
                    emitNonForceTouchWarning: false,
                    reason: "leftMouseDown while forceActive"
                )
            } else {
                fingerDown = true
                firedForCurrentPress = false
                return EngineTransition(
                    disposition: .passThrough,
                    shouldFireAction: false,
                    emitNonForceTouchWarning: false,
                    reason: "normal leftMouseDown -> fingerDown=true"
                )
            }

        case .leftMouseDragged:
            return EngineTransition(
                disposition: .passThrough,
                shouldFireAction: false,
                emitNonForceTouchWarning: false,
                reason: "leftMouseDragged (fingerDown=\(fingerDown), forceActive=\(forceActive))"
            )

        case .leftMouseUp:
            let wasForceActive = forceActive
            let hadFingerDown = fingerDown

            fingerDown = false
            firedForCurrentPress = false
            forceActive = false
            forceActivatedAt = nil

            var shouldWarn = false
            if hadFingerDown && !everReceivedPressureEvent && !nonForceTouchWarningLogged {
                nonForceTouchWarningLogged = true
                shouldWarn = true
            }

            if wasForceActive && params.swallowForceClick {
                return EngineTransition(
                    disposition: .swallow,
                    shouldFireAction: false,
                    emitNonForceTouchWarning: shouldWarn,
                    reason: "leftMouseUp within \(Int(params.swallowWindowSeconds * 1000))ms force window -> swallow & clear forceActive"
                )
            } else {
                return EngineTransition(
                    disposition: .passThrough,
                    shouldFireAction: false,
                    emitNonForceTouchWarning: shouldWarn,
                    reason: wasForceActive
                        ? "leftMouseUp within force window (swallow disabled) -> pass & clear forceActive"
                        : "normal leftMouseUp -> pass"
                )
            }

        case let .pressure(stage, _):
            everReceivedPressureEvent = true

            if fingerDown && stage >= params.forceStage {
                if !firedForCurrentPress {
                    firedForCurrentPress = true
                    forceActive = true
                    forceActivatedAt = now
                    let disp: EventDisposition = params.swallowForceClick ? .swallow : .passThrough
                    return EngineTransition(
                        disposition: disp,
                        shouldFireAction: true,
                        emitNonForceTouchWarning: false,
                        reason: "stage \(stage) >= \(params.forceStage) while fingerDown -> fire action & set forceActive"
                    )
                } else {
                    let disp: EventDisposition = (forceActive && params.swallowForceClick) ? .swallow : .passThrough
                    return EngineTransition(
                        disposition: disp,
                        shouldFireAction: false,
                        emitNonForceTouchWarning: false,
                        reason: "stage \(stage) >= \(params.forceStage) (already fired for press, forceActive=\(forceActive))"
                    )
                }
            } else if forceActive && stage >= params.forceStage && params.swallowForceClick {
                return EngineTransition(
                    disposition: .swallow,
                    shouldFireAction: false,
                    emitNonForceTouchWarning: false,
                    reason: "stage \(stage) while forceActive"
                )
            } else {
                return EngineTransition(
                    disposition: .passThrough,
                    shouldFireAction: false,
                    emitNonForceTouchWarning: false,
                    reason: "pressure stage \(stage) (fingerDown=\(fingerDown), forceActive=\(forceActive))"
                )
            }
        }
    }
}
