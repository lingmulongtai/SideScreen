import CoreFoundation
import Foundation

struct SystemTrackpadPreferences: Equatable {
    var naturalScrolling: Bool = true
    var scrollEnabled: Bool = true
    var momentumScrollEnabled: Bool = true
    var pinchEnabled: Bool = true
    var rightClickEnabled: Bool = true
    var threeFingerVertSwipe: Int = 2
    var threeFingerHorizSwipe: Int = 2
    var fourFingerVertSwipe: Int = 2
    var fourFingerHorizSwipe: Int = 2
    var threeFingerDrag: Bool = false
    var threeFingerTapGesture: Int = 0
    var showMissionControlGestureEnabled: Bool = true
    var showAppExposeGestureEnabled: Bool = false

    /// Reads the user's current macOS Trackpad and Dock gesture preferences via
    /// CFPreferences, applying macOS defaults when keys are absent:
    /// - natural scrolling, scroll, momentum, pinch, right click: on
    /// - three-finger vertical/horizontal swipe: 2 (Mission Control / Spaces)
    /// - four-finger vertical/horizontal swipe: 2
    /// - Mission Control gesture: on; App Exposé gesture: off
    /// - three-finger drag: off; three-finger tap: 0 (off)
    static func current() -> SystemTrackpadPreferences {
        let trackpadDomain = "com.apple.AppleMultitouchTrackpad" as CFString
        let dockDomain = "com.apple.dock" as CFString
        CFPreferencesAppSynchronize(trackpadDomain)
        CFPreferencesAppSynchronize(dockDomain)
        CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)

        return SystemTrackpadPreferences(
            naturalScrolling: readBool("com.apple.swipescrolldirection", domain: kCFPreferencesAnyApplication, defaultValue: true),
            scrollEnabled: readBool("TrackpadScroll", domain: trackpadDomain, defaultValue: true),
            momentumScrollEnabled: readBool("TrackpadMomentumScroll", domain: trackpadDomain, defaultValue: true),
            pinchEnabled: readBool("TrackpadPinch", domain: trackpadDomain, defaultValue: true),
            rightClickEnabled: readBool("TrackpadRightClick", domain: trackpadDomain, defaultValue: true),
            threeFingerVertSwipe: readInt("TrackpadThreeFingerVertSwipeGesture", domain: trackpadDomain, defaultValue: 2),
            threeFingerHorizSwipe: readInt("TrackpadThreeFingerHorizSwipeGesture", domain: trackpadDomain, defaultValue: 2),
            fourFingerVertSwipe: readInt("TrackpadFourFingerVertSwipeGesture", domain: trackpadDomain, defaultValue: 2),
            fourFingerHorizSwipe: readInt("TrackpadFourFingerHorizSwipeGesture", domain: trackpadDomain, defaultValue: 2),
            threeFingerDrag: readBool("TrackpadThreeFingerDrag", domain: trackpadDomain, defaultValue: false),
            threeFingerTapGesture: readInt("TrackpadThreeFingerTapGesture", domain: trackpadDomain, defaultValue: 0),
            showMissionControlGestureEnabled: readBool("showMissionControlGestureEnabled", domain: dockDomain, defaultValue: true),
            showAppExposeGestureEnabled: readBool("showAppExposeGestureEnabled", domain: dockDomain, defaultValue: false)
        )
    }

    private static func readBool(_ key: String, domain: CFString, defaultValue: Bool) -> Bool {
        guard let value = CFPreferencesCopyAppValue(key as CFString, domain) else {
            return defaultValue
        }
        if let number = value as? NSNumber {
            return number.boolValue
        }
        return defaultValue
    }

    private static func readInt(_ key: String, domain: CFString, defaultValue: Int) -> Int {
        guard let value = CFPreferencesCopyAppValue(key as CFString, domain) else {
            return defaultValue
        }
        if let number = value as? NSNumber {
            return number.intValue
        }
        return defaultValue
    }
}

enum SystemSwipeAction: Equatable {
    case missionControl
    case appExpose
    case spaceLeft
    case spaceRight
}

func resolveSwipeAction(
    direction: SwipeDirection,
    fingers: Int,
    preferences: SystemTrackpadPreferences
) -> SystemSwipeAction? {
    let clampedFingers = fingers >= 4 ? 4 : fingers
    guard clampedFingers == 3 || clampedFingers == 4 else { return nil }

    switch direction {
    case .up:
        let setting = clampedFingers == 3 ? preferences.threeFingerVertSwipe : preferences.fourFingerVertSwipe
        guard setting == 2, preferences.showMissionControlGestureEnabled else { return nil }
        return .missionControl

    case .down:
        let setting = clampedFingers == 3 ? preferences.threeFingerVertSwipe : preferences.fourFingerVertSwipe
        guard setting == 2, preferences.showAppExposeGestureEnabled else { return nil }
        return .appExpose

    case .left:
        let setting = clampedFingers == 3 ? preferences.threeFingerHorizSwipe : preferences.fourFingerHorizSwipe
        guard setting == 2 else { return nil }
        return preferences.naturalScrolling ? .spaceRight : .spaceLeft

    case .right:
        let setting = clampedFingers == 3 ? preferences.threeFingerHorizSwipe : preferences.fourFingerHorizSwipe
        guard setting == 2 else { return nil }
        return preferences.naturalScrolling ? .spaceLeft : .spaceRight
    }
}
