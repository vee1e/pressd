import Carbon.HIToolbox
import CoreGraphics
import Foundation

private var totalAssertions = 0
private var failedAssertions = 0

private func expect(_ condition: @autoclosure () -> Bool, _ message: String, file: String = #file, line: Int = #line) {
    totalAssertions += 1
    if !condition() {
        failedAssertions += 1
        fputs("FAIL [\(URL(fileURLWithPath: file).lastPathComponent):\(line)]: \(message)\n", stderr)
    }
}

private func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String = "", file: String = #file, line: Int = #line) {
    totalAssertions += 1
    if actual != expected {
        failedAssertions += 1
        let prefix = message.isEmpty ? "" : "\(message) — "
        fputs("FAIL [\(URL(fileURLWithPath: file).lastPathComponent):\(line)]: \(prefix)expected \(expected), got \(actual)\n", stderr)
    }
}

private func expectThrows(_ block: () throws -> Void, _ message: String, file: String = #file, line: Int = #line) {
    totalAssertions += 1
    do {
        try block()
        failedAssertions += 1
        fputs("FAIL [\(URL(fileURLWithPath: file).lastPathComponent):\(line)]: expected error — \(message)\n", stderr)
    } catch {
        // expected
    }
}

private func testKeyComboParser() throws {
    let paste = try KeyComboParser.parse("cmd+shift+v")
    expectEqual(paste.keyCode, CGKeyCode(kVK_ANSI_V), "cmd+shift+v keyCode")
    expectEqual(paste.flags, [.maskCommand, .maskShift], "cmd+shift+v flags")
    expectEqual(paste.isModifierOnly, false)
    expectEqual(paste.normalizedDescription, "cmd+shift+v")

    let space = try KeyComboParser.parse("ctrl+opt+space")
    expectEqual(space.keyCode, CGKeyCode(kVK_Space), "ctrl+opt+space keyCode")
    expectEqual(space.flags, [.maskControl, .maskAlternate], "ctrl+opt+space flags")
    expectEqual(space.isModifierOnly, false)

    let fullscreen = try KeyComboParser.parse("  Command + Control + F ")
    expectEqual(fullscreen.keyCode, CGKeyCode(kVK_ANSI_F))
    expectEqual(fullscreen.flags, [.maskCommand, .maskControl])
    expectEqual(fullscreen.normalizedDescription, "cmd+ctrl+f")

    let soloFn = try KeyComboParser.parse("fn")
    expectEqual(soloFn.keyCode, CGKeyCode(kVK_Function))
    expectEqual(soloFn.flags, [.maskSecondaryFn])
    expectEqual(soloFn.isModifierOnly, true)
    expectEqual(soloFn.normalizedDescription, "fn")

    let arrow = try KeyComboParser.parse("cmd+opt+left")
    expectEqual(arrow.keyCode, CGKeyCode(kVK_LeftArrow))
    expectEqual(arrow.flags, [.maskCommand, .maskAlternate])

    let fkey = try KeyComboParser.parse("shift+f12")
    expectEqual(fkey.keyCode, CGKeyCode(kVK_F12))
    expectEqual(fkey.flags, [.maskShift])

    expectThrows({ _ = try KeyComboParser.parse("") }, "empty string")
    expectThrows({ _ = try KeyComboParser.parse("   ") }, "whitespace string")
    expectThrows({ _ = try KeyComboParser.parse("cmd+") }, "trailing plus")
    expectThrows({ _ = try KeyComboParser.parse("cmd+unknownkey") }, "unknown token")
    expectThrows({ _ = try KeyComboParser.parse("cmd+a+b") }, "two primary keys")
}

private func testConfigParserAndResolution() throws {
    let sampleJSON = """
    {
      "enabled": true,
      "debug": false,
      "pressure_raw_type": 29,
      "force_stage": 2,
      "swallow_force_click": true,
      "default_action": { "type": "middle_click" },
      "per_app": {
        "com.google.Chrome": { "type": "key_combo", "keys": "cmd+ctrl+f" },
        "com.apple.Terminal": { "type": "fn_tap" },
        "com.apple.finder": { "type": "shell", "command": "echo hello" },
        "com.apple.Safari": { "type": "app", "bundle_id": "com.apple.Notes" },
        "com.apple.Music": { "type": "media_key", "key": "next" },
        "com.apple.Preview": { "type": "none" }
      }
    }
    """.data(using: .utf8)!

    let cfg = try PressdConfig.parse(jsonData: sampleJSON)
    expectEqual(cfg.enabled, true)
    expectEqual(cfg.debug, false)
    expectEqual(cfg.pressureRawType, 29)
    expectEqual(cfg.forceStage, 2)
    expectEqual(cfg.swallowForceClick, true)
    expectEqual(cfg.defaultAction, .middleClick)
    expectEqual(cfg.perApp.count, 6)

    // Per-app resolution (exact, case-insensitive, fallback)
    let chromeAction = cfg.resolveAction(frontmostBundleId: "com.google.Chrome")
    expectEqual(chromeAction.matchedBundleId, "com.google.Chrome")
    if case let .keyCombo(_, parsed) = chromeAction.action {
        expectEqual(parsed.keyCode, CGKeyCode(kVK_ANSI_F))
        expectEqual(parsed.flags, [.maskCommand, .maskControl])
    } else {
        expect(false, "expected Chrome action to be keyCombo")
    }

    let caseInsensitive = cfg.resolveAction(frontmostBundleId: "COM.APPLE.TERMINAL")
    expectEqual(caseInsensitive.action, .fnTap(delayMs: 30))

    // media_key parsing (default, explicit, invalid)
    let musicAction = cfg.resolveAction(frontmostBundleId: "com.apple.Music")
    expectEqual(musicAction.action, .mediaKey(key: "next"))

    do {
        let defaultMedia = try PressdAction.parse(from: ["type": "media_key"], context: "test")
        expectEqual(defaultMedia, .mediaKey(key: "play"))
    } catch {
        expect(false, "media_key with no key should default to play: \(error)")
    }

    do {
        _ = try PressdAction.parse(from: ["type": "media_key", "key": "bogus"], context: "test")
        expect(false, "media_key with unknown key should throw")
    } catch {
        expect(true, "media_key with unknown key threw as expected")
    }

    do {
        let serializedMedia = try PressdAction.parse(from: ["type": "media_key", "key": "play"], context: "test")
        expectEqual(serializedMedia.toJSONDictionary() as? [String: String], ["type": "media_key"])
    } catch {
        expect(false, "media_key round-trip failed: \(error)")
    }

    let fallback = cfg.resolveAction(frontmostBundleId: "com.unknown.App")
    expectEqual(fallback.action, .middleClick)
    expectEqual(fallback.matchedBundleId, nil)

    let nilFrontmost = cfg.resolveAction(frontmostBundleId: nil)
    expectEqual(nilFrontmost.action, .middleClick)

    // Round-trip serialization preserves full structure
    let serialized = try cfg.serializePrettyJSON()
    let reparsed = try PressdConfig.parse(jsonData: serialized)
    expectEqual(reparsed, cfg, "round-trip config JSON equality")

    // Empty JSON uses defaults
    let minimal = try PressdConfig.parse(jsonData: Data("{}".utf8))
    expectEqual(minimal, PressdConfig.default)

    // Validation failures
    expectThrows({
        _ = try PressdConfig.parse(jsonData: Data("""
        { "pressure_raw_type": 99 }
        """.utf8))
    }, "out-of-range pressure_raw_type")

    expectThrows({
        _ = try PressdConfig.parse(jsonData: Data("""
        { "force_stage": 0 }
        """.utf8))
    }, "invalid force_stage 0")

    expectThrows({
        _ = try PressdConfig.parse(jsonData: Data("""
        { "default_action": { "type": "key_combo", "keys": "cmd+notakey" } }
        """.utf8))
    }, "invalid key_combo in config")

    expectThrows({
        _ = try PressdConfig.parse(jsonData: Data("""
        { "default_action": { "type": "shell", "command": "   " } }
        """.utf8))
    }, "empty shell command")
}

private func testForceClickStateMachine() {
    let sm = ForceClickStateMachine(params: EngineParameters(
        enabled: true,
        forceStage: 2,
        swallowForceClick: true,
        swallowWindowSeconds: 0.400
    ))

    // 1. Normal click (stage 1) passes completely untouched
    let t1 = sm.handle(.leftMouseDown, now: 1.000)
    expectEqual(t1.disposition, .passThrough)
    expectEqual(t1.shouldFireAction, false)

    let t2 = sm.handle(.pressure(stage: 1, pressure: 0.45), now: 1.020)
    expectEqual(t2.disposition, .passThrough)
    expectEqual(t2.shouldFireAction, false)

    let t3 = sm.handle(.leftMouseUp, now: 1.090)
    expectEqual(t3.disposition, .passThrough)
    expectEqual(t3.shouldFireAction, false)
    expectEqual(t3.emitNonForceTouchWarning, false)

    // 2. Deep press Force Click fires ONCE, swallows stage 2 pressure, secondary mouseDown, and mouseUp within 400ms
    expectEqual(sm.handle(.leftMouseDown, now: 2.000).disposition, .passThrough)
    expectEqual(sm.handle(.pressure(stage: 1, pressure: 0.60), now: 2.030).disposition, .passThrough)

    let force1 = sm.handle(.pressure(stage: 2, pressure: 0.85), now: 2.100)
    expectEqual(force1.shouldFireAction, true, "first stage 2 triggers action")
    expectEqual(force1.disposition, .swallow, "stage 2 pressure event swallowed")
    expectEqual(sm.forceActive, true)

    let force2 = sm.handle(.pressure(stage: 2, pressure: 0.95), now: 2.150)
    expectEqual(force2.shouldFireAction, false, "subsequent stage 2 during same press must not re-fire")
    expectEqual(force2.disposition, .swallow)

    let spuriousDown = sm.handle(.leftMouseDown, now: 2.180)
    expectEqual(spuriousDown.disposition, .swallow, "leftMouseDown while forceActive is swallowed")

    let releaseWithinWindow = sm.handle(.leftMouseUp, now: 2.320) // 220ms < 400ms
    expectEqual(releaseWithinWindow.disposition, .swallow, "leftMouseUp within 400ms is swallowed")
    expectEqual(sm.forceActive, false, "forceActive cleared on mouseUp")

    // Immediately following normal click must pass through untouched
    expectEqual(sm.handle(.leftMouseDown, now: 2.400).disposition, .passThrough)
    expectEqual(sm.handle(.leftMouseUp, now: 2.460).disposition, .passThrough)

    // 3. Long deep press (> 400ms): does NOT double-fire, and mouseUp after 400ms expires forceActive & passes through
    expectEqual(sm.handle(.leftMouseDown, now: 5.000).disposition, .passThrough)
    let longForce = sm.handle(.pressure(stage: 2, pressure: 0.90), now: 5.050)
    expectEqual(longForce.shouldFireAction, true)
    let heldAfterExpiry = sm.handle(.pressure(stage: 2, pressure: 0.92), now: 5.600) // 550ms > 400ms
    expectEqual(heldAfterExpiry.shouldFireAction, false, "must not re-fire after 400ms while still held")
    expectEqual(sm.forceActive, false, "forceActive expired after 400ms")
    let lateUp = sm.handle(.leftMouseUp, now: 5.650)
    expectEqual(lateUp.disposition, .passThrough, "mouseUp after 400ms window passes through")

    // 4. Non-Force-Touch warning fires exactly once when clicks occur without any pressure events
    let mouseOnlySM = ForceClickStateMachine()
    _ = mouseOnlySM.handle(.leftMouseDown, now: 10.0)
    let firstMouseUp = mouseOnlySM.handle(.leftMouseUp, now: 10.05)
    expectEqual(firstMouseUp.emitNonForceTouchWarning, true, "first click without pressure warns once")

    _ = mouseOnlySM.handle(.leftMouseDown, now: 11.0)
    let secondMouseUp = mouseOnlySM.handle(.leftMouseUp, now: 11.05)
    expectEqual(secondMouseUp.emitNonForceTouchWarning, false, "second click does not repeat warning")
}

private func testSafeNSEventBridge() {
    var reason: NSString?
    let nilSnap = PressdExtractPressureEvent(nil, &reason)
    expectEqual(nilSnap.converted.boolValue, false)
    expectEqual(nilSnap.isPressureEvent.boolValue, false)
    expectEqual(nilSnap.hadException.boolValue, false)

    if let mouseEv = CGEvent(
        mouseEventSource: nil,
        mouseType: .leftMouseDown,
        mouseCursorPosition: CGPoint(x: 10, y: 20),
        mouseButton: .left
    ) {
        let mouseSnap = PressdExtractPressureEvent(mouseEv, &reason)
        expectEqual(mouseSnap.isPressureEvent.boolValue, false)
        expectEqual(mouseSnap.hadException.boolValue, false)
    }
}

@main
enum RunTests {
    static func main() {
        do {
            try testKeyComboParser()
            try testConfigParserAndResolution()
            testForceClickStateMachine()
            testSafeNSEventBridge()
        } catch {
            failedAssertions += 1
            fputs("UNCAUGHT TEST ERROR: \(error)\n", stderr)
        }

        if failedAssertions > 0 {
            fputs("FAILED: \(failedAssertions) of \(totalAssertions) assertions failed.\n", stderr)
            exit(1)
        } else {
            print("PASSED: all \(totalAssertions) assertions succeeded.")
            exit(0)
        }
    }
}
