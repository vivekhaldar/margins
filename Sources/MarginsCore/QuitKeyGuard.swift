import Foundation

public enum QuitPreferences {
    public static let confirmQuitKeyKey = "confirmQuitWithCommandQ"

    /// Chrome-style "press ⌘Q twice or hold it" guard; on by default.
    public static func confirmQuitKey(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: confirmQuitKeyKey) == nil ? true : defaults.bool(forKey: confirmQuitKeyKey)
    }
}

/// Decides when ⌘Q should actually quit: a second press soon after the first, or holding it down.
public struct QuitKeyGuard: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        /// Show the "press again or hold" hint and wait.
        case showHint
        /// Quit now.
        case quit
        case none
    }

    public static let secondPressWindow: TimeInterval = 2
    public static let holdDuration: TimeInterval = 0.8

    public private(set) var armedAt: Date?
    public private(set) var heldSince: Date?

    public init() {}

    public var isArmed: Bool { armedAt != nil }

    public mutating func keyDown(at now: Date, isRepeat: Bool) -> Action {
        if isRepeat {
            guard heldSince != nil else { return .none }
            return holdCheck(at: now)
        }
        if let armedAt, now.timeIntervalSince(armedAt) <= Self.secondPressWindow {
            reset()
            return .quit
        }
        armedAt = now
        heldSince = now
        return .showHint
    }

    /// Q or ⌘ was released.
    public mutating func keyUp() {
        heldSince = nil
    }

    /// Called from a timer `holdDuration` after a press, independent of key-repeat settings.
    public mutating func holdCheck(at now: Date) -> Action {
        guard let heldSince, now.timeIntervalSince(heldSince) >= Self.holdDuration else { return .none }
        reset()
        return .quit
    }

    /// Drops the armed state once the second-press window has passed.
    public mutating func expire(at now: Date) -> Bool {
        guard let armedAt, heldSince == nil, now.timeIntervalSince(armedAt) > Self.secondPressWindow else { return false }
        reset()
        return true
    }

    public mutating func reset() {
        armedAt = nil
        heldSince = nil
    }
}
