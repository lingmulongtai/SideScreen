import CoreGraphics

enum TrackpadScrollPhase: Equatable {
    case began
    case changed
    case ended
    case momentumBegin
    case momentumContinue
    case momentumEnd
}

/// Builds a continuous, phased pixel scroll CGEvent matching a real macOS
/// trackpad stream. When `location` is `nil`, the event keeps macOS's default
/// cursor location so it targets whatever is under the pointer.
func makeTrackpadScrollEvent(
    source: CGEventSource?,
    deltaX: Int32,
    deltaY: Int32,
    phase: TrackpadScrollPhase,
    location: CGPoint? = nil
) -> CGEvent? {
    guard let event = CGEvent(
        scrollWheelEvent2Source: source,
        units: .pixel,
        wheelCount: 2,
        wheel1: deltaY,
        wheel2: deltaX,
        wheel3: 0
    ) else {
        return nil
    }

    event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)

    switch phase {
    case .began:
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: 1)
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: 0)
    case .changed:
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: 2)
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: 0)
    case .ended:
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: 4)
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: 0)
    case .momentumBegin:
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: 0)
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: 1)
    case .momentumContinue:
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: 0)
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: 2)
    case .momentumEnd:
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: 0)
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: 3)
    }

    if let location = location {
        event.location = location
    }
    return event
}

/// Builds the companion macOS gesture CGEvent (undocumented type 29, HID scroll
/// subtype 6) that real trackpads emit alongside active scroll phases.
///
/// AppKit's `NSEvent.trackSwipeEvent` (used by WebKit/Safari/Finder for
/// two-finger page back/forward) consumes updates from this companion gesture
/// stream rather than from scroll wheel events alone:
/// - field 55: event type (`29` = `kCGEventGesture`)
/// - field 110: HID gesture subtype (`6` = `kIOHIDEventTypeScroll`)
/// - field 113: horizontal scroll delta (double, pixels)
/// - field 132: gesture phase (`1` = began, `2` = changed, `4` = ended)
///
/// Returns `nil` for momentum phases, which do not emit companion gesture events.
func makeTrackpadScrollGestureCompanionEvent(
    source: CGEventSource?,
    deltaX: Int32,
    phase: TrackpadScrollPhase,
    location: CGPoint? = nil
) -> CGEvent? {
    let gesturePhase: Int64
    switch phase {
    case .began: gesturePhase = 1
    case .changed: gesturePhase = 2
    case .ended: gesturePhase = 4
    case .momentumBegin, .momentumContinue, .momentumEnd:
        return nil
    }

    guard let event = CGEvent(source: source),
          let typeField = CGEventField(rawValue: 55),
          let subtypeField = CGEventField(rawValue: 110),
          let deltaXField = CGEventField(rawValue: 113),
          let phaseField = CGEventField(rawValue: 132) else {
        return nil
    }

    event.setIntegerValueField(typeField, value: 29)
    event.setIntegerValueField(subtypeField, value: 6)
    event.setDoubleValueField(deltaXField, value: Double(deltaX))
    event.setIntegerValueField(phaseField, value: gesturePhase)

    if let location = location {
        event.location = location
    }
    return event
}
