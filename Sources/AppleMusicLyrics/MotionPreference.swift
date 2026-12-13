import AppKit

/// The system Reduce Motion setting for the full-screen player. Tests pin
/// `override` because CI runners can report Reduce Motion as on.
enum MotionPreference {
    static var override: Bool?

    static var reduceMotion: Bool {
        override ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
}
