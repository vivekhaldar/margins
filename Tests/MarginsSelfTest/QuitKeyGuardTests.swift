import Foundation
@testable import MarginsCore

func runQuitKeyGuardTests() {
    let t0 = Date(timeIntervalSince1970: 1_000)

    test("QuitKeyGuard second press quits only within the window") {
        var g = QuitKeyGuard()
        check(g.keyDown(at: t0, isRepeat: false) == .showHint, "first press shows hint")
        g.keyUp()
        check(g.holdCheck(at: t0.addingTimeInterval(1)) == .none, "released press does not quit on hold timer")
        check(g.keyDown(at: t0.addingTimeInterval(1.5), isRepeat: false) == .quit, "second press quits")
        check(!g.isArmed, "quit resets")

        var late = QuitKeyGuard()
        _ = late.keyDown(at: t0, isRepeat: false)
        late.keyUp()
        check(late.expire(at: t0.addingTimeInterval(2.5)), "window expires")
        check(late.keyDown(at: t0.addingTimeInterval(2.6), isRepeat: false) == .showHint, "late press re-arms")
    }

    test("QuitKeyGuard hold quits") {
        var g = QuitKeyGuard()
        _ = g.keyDown(at: t0, isRepeat: false)
        check(g.keyDown(at: t0.addingTimeInterval(0.5), isRepeat: true) == .none, "short hold waits")
        check(!g.expire(at: t0.addingTimeInterval(3)), "held key does not expire")
        check(g.holdCheck(at: t0.addingTimeInterval(QuitKeyGuard.holdDuration + 0.01)) == .quit, "long hold quits")
        check(g.keyDown(at: t0.addingTimeInterval(1), isRepeat: true) == .none, "repeats after quit are ignored")
    }

    test("QuitPreferences defaults on") {
        let defaults = UserDefaults(suiteName: "QuitKeyGuardTests-\(UUID().uuidString)")!
        check(QuitPreferences.confirmQuitKey(in: defaults), "default on")
        defaults.set(false, forKey: QuitPreferences.confirmQuitKeyKey)
        check(!QuitPreferences.confirmQuitKey(in: defaults), "respects opt-out")
    }
}
