import CoreGraphics
import Foundation

enum TouchMode: String {
    case direct
    case trackpad
}

enum SwipeDirection: Equatable {
    case up
    case down
    case left
    case right
}

enum TrackpadAction: Equatable {
    case move(dx: CGFloat, dy: CGFloat)   // points, gain already applied; a drag if between dragBegin/dragEnd
    case click(count: Int)                // left click at the cursor, click state = count
    case rightClick
    case dragBegin
    case dragEnd
    case scrollBegan
    case scroll(dx: Int32, dy: Int32)
    case scrollEnded
    case momentum(vx: CGFloat, vy: CGFloat) // pixels per 16 ms tick
    case zoom(Int32)
    case swipe(SwipeDirection, fingers: Int)
    case threeFingerTap
}

struct TrackpadGesture {
    var pointerSpeed: CGFloat = 1
    var scrollSpeed: CGFloat = 1
    var naturalScrolling = true

    private enum Constants {
        static let slop: CGFloat = 8
        static let tapMaxDurationNs: UInt64 = 250_000_000
        static let multiTapMaxIntervalNs: UInt64 = 300_000_000
        static let multiTapMaxDistance: CGFloat = 100
        static let twoFingerTapMaxDurationNs: UInt64 = 300_000_000
        static let pinchThreshold: CGFloat = 20
        static let scrollThreshold: CGFloat = 8
        static let swipeThreshold: CGFloat = 60
        static let scrollSensitivity: CGFloat = 0.6
        static let zoomSensitivity: CGFloat = 0.5
        static let momentumMaxDelayNs: UInt64 = 50_000_000
        static let momentumMinSpeed: CGFloat = 2
        static let minDtSeconds: CGFloat = 0.004
        static let predictionLeadSeconds: CGFloat = 0.012
        static let accelMinSpeed: CGFloat = 100
        static let accelMaxSpeed: CGFloat = 1500
        static let accelMinGain: CGFloat = 0.8
        static let accelMaxGain: CGFloat = 2.5
    }

    private enum State: Equatable {
        case idle
        case oneFingerPending(canDrag: Bool, nextTapCount: Int)
        case moving
        case dragging
        case twoFingerPending(canTap: Bool)
        case twoFingerScroll
        case twoFingerPinch
        case multiFinger
        case ignoringAfterTwoFinger
        case ignoringUntilAllUp
    }

    private var state: State = .idle
    private var fingerCount: Int = 0
    private var multiFingerAnchor: CGPoint = .zero
    private var multiFingerCanTap: Bool = false
    private var pendingThreeFingerTap: Bool = false

    // Single-finger tracking
    private var firstFingerDownTime: UInt64 = 0
    private var oneFingerDownPosition: CGPoint = .zero
    private var recoveredPosition: CGPoint = .zero
    private var lastSampleTime: UInt64 = 0
    private var smoothedVelocity: CGFloat?

    // Multi-tap chain
    private var lastTapUpTime: UInt64?
    private var lastTapPosition: CGPoint = .zero
    private var lastTapCount: Int = 0

    // Two-finger tracking
    private var twoFingerStartMidpoint: CGPoint = .zero
    private var twoFingerLastMidpoint: CGPoint = .zero
    private var twoFingerStartDistance: CGFloat = 0
    private var twoFingerLastDistance: CGFloat = 0
    private var twoFingerLastTime: UInt64 = 0
    private var scrollRemainderX: CGFloat = 0
    private var scrollRemainderY: CGFloat = 0
    private var zoomRemainder: CGFloat = 0
    private var scrollVelocityX: CGFloat = 0
    private var scrollVelocityY: CGFloat = 0
    private var hasScrollVelocity: Bool = false
    private var lastScrollSampleTime: UInt64?

    mutating func handle(p1: CGPoint, p2: CGPoint, pointerCount: Int, action: Int, now: UInt64) -> [TrackpadAction] {
        guard pointerCount >= 1 else { return [] }
        if pointerCount >= 2 {
            return handleTwoFinger(p1: p1, p2: p2, action: action, now: now)
        }
        return handleOneFinger(point: p1, action: action, now: now)
    }

    mutating func cancel() -> [TrackpadAction] {
        var actions: [TrackpadAction] = []
        if state == .dragging {
            actions.append(.dragEnd)
        } else if state == .twoFingerScroll {
            actions.append(.scrollEnded)
        }
        resetAllState()
        return actions
    }

    // MARK: - Single-Finger Handling

    private mutating func handleOneFinger(point: CGPoint, action: Int, now: UInt64) -> [TrackpadAction] {
        switch action {
        case 0:
            return oneFingerDown(at: point, now: now)
        case 1:
            return oneFingerMove(to: point, now: now)
        case 2:
            return oneFingerUp(at: point, now: now)
        default:
            return []
        }
    }

    private mutating func oneFingerDown(at point: CGPoint, now: UInt64) -> [TrackpadAction] {
        fingerCount = 1
        multiFingerCanTap = false
        pendingThreeFingerTap = false
        var actions: [TrackpadAction] = []
        if state == .dragging {
            actions.append(.dragEnd)
        } else if state == .twoFingerScroll {
            actions.append(.scrollEnded)
        }

        let isTapContinuation: Bool
        if let prevUp = lastTapUpTime,
           now >= prevUp,
           (now - prevUp) <= Constants.multiTapMaxIntervalNs,
           hypot(point.x - lastTapPosition.x, point.y - lastTapPosition.y) <= Constants.multiTapMaxDistance {
            isTapContinuation = true
        } else {
            isTapContinuation = false
        }

        let nextCount = isTapContinuation ? min(lastTapCount + 1, 3) : 1

        firstFingerDownTime = now
        oneFingerDownPosition = point
        recoveredPosition = point
        lastSampleTime = now
        smoothedVelocity = nil
        state = .oneFingerPending(canDrag: isTapContinuation, nextTapCount: nextCount)
        return actions
    }

    private mutating func oneFingerMove(to predicted: CGPoint, now: UInt64) -> [TrackpadAction] {
        switch state {
        case .idle, .ignoringAfterTwoFinger, .ignoringUntilAllUp:
            return []
        case .twoFingerScroll:
            state = .ignoringAfterTwoFinger
            return [.scrollEnded]
        case .twoFingerPending, .twoFingerPinch:
            state = .ignoringAfterTwoFinger
            return []
        case .multiFinger:
            state = .ignoringUntilAllUp
            return []
        case .oneFingerPending, .moving, .dragging:
            break
        }

        let dtNs = now >= lastSampleTime ? (now - lastSampleTime) : 0
        let dt = max(CGFloat(dtNs) / 1_000_000_000, Constants.minDtSeconds)
        let k = Constants.predictionLeadSeconds / dt

        // Invert Android 1-finger prediction: c_n = (p_n + k * c_{n-1}) / (1 + k)
        // Written in delta form for numerical stability on abrupt stops.
        let deltaX = (predicted.x - recoveredPosition.x) / (1 + k)
        let deltaY = (predicted.y - recoveredPosition.y) / (1 + k)
        let recovered = CGPoint(x: recoveredPosition.x + deltaX, y: recoveredPosition.y + deltaY)
        recoveredPosition = recovered
        lastSampleTime = now

        switch state {
        case .oneFingerPending(let canDrag, _):
            let distFromDown = hypot(recovered.x - oneFingerDownPosition.x, recovered.y - oneFingerDownPosition.y)
            if distFromDown > Constants.slop {
                clearTapChain()
                if canDrag {
                    state = .dragging
                    return [.dragBegin]
                }
                state = .moving
                return []
            }
            return []

        case .moving, .dragging:
            guard deltaX != 0 || deltaY != 0 else { return [] }
            let rawSpeed = hypot(deltaX, deltaY) / dt
            let velocity: CGFloat
            if let prevVelocity = smoothedVelocity {
                velocity = 0.5 * rawSpeed + 0.5 * prevVelocity
            } else {
                velocity = rawSpeed
            }
            smoothedVelocity = velocity

            let gain = pointerSpeed * acceleration(for: velocity)
            return [.move(dx: deltaX * gain, dy: deltaY * gain)]

        default:
            return []
        }
    }

    private mutating func oneFingerUp(at point: CGPoint, now: UInt64) -> [TrackpadAction] {
        fingerCount = 0
        switch state {
        case .idle:
            return []

        case .ignoringAfterTwoFinger:
            state = .idle
            return []

        case .ignoringUntilAllUp:
            let shouldEmitThreeFingerTap = pendingThreeFingerTap
                && now >= firstFingerDownTime
                && (now - firstFingerDownTime) <= Constants.twoFingerTapMaxDurationNs
            pendingThreeFingerTap = false
            multiFingerCanTap = false
            state = .idle
            return shouldEmitThreeFingerTap ? [.threeFingerTap] : []

        case .oneFingerPending(_, let nextTapCount):
            let elapsed = now >= firstFingerDownTime ? (now - firstFingerDownTime) : UInt64.max
            let dist = hypot(point.x - oneFingerDownPosition.x, point.y - oneFingerDownPosition.y)
            state = .idle
            if dist <= Constants.slop && elapsed <= Constants.tapMaxDurationNs {
                lastTapUpTime = now
                lastTapPosition = point
                lastTapCount = nextTapCount
                return [.click(count: nextTapCount)]
            }
            clearTapChain()
            return []

        case .moving:
            state = .idle
            return []

        case .dragging:
            state = .idle
            return [.dragEnd]

        case .twoFingerScroll:
            state = .idle
            return [.scrollEnded]

        case .twoFingerPending, .twoFingerPinch:
            state = .idle
            return []

        case .multiFinger:
            let shouldEmitThreeFingerTap = multiFingerCanTap
                && now >= firstFingerDownTime
                && (now - firstFingerDownTime) <= Constants.twoFingerTapMaxDurationNs
            pendingThreeFingerTap = false
            multiFingerCanTap = false
            state = .idle
            return shouldEmitThreeFingerTap ? [.threeFingerTap] : []
        }
    }

    // MARK: - Two-Finger and Multi-Finger Handling

    private mutating func handleTwoFinger(p1: CGPoint, p2: CGPoint, action: Int, now: UInt64) -> [TrackpadAction] {
        let midpoint = CGPoint(x: (p1.x + p2.x) * 0.5, y: (p1.y + p2.y) * 0.5)
        let distance = hypot(p2.x - p1.x, p2.y - p1.y)

        switch action {
        case 0:
            fingerCount = max(fingerCount, 1) + 1
            clearTapChain()

            if state == .ignoringUntilAllUp {
                pendingThreeFingerTap = false
                return []
            }

            if fingerCount >= 3 {
                if state == .multiFinger {
                    // 4th or 5th finger keeps the state and anchor, and cannot be a 3-finger tap.
                    multiFingerCanTap = false
                    return []
                }
                var actions: [TrackpadAction] = []
                let canTap: Bool
                switch state {
                case .idle:
                    firstFingerDownTime = now
                    canTap = (fingerCount == 3)
                case .oneFingerPending, .twoFingerPending(canTap: true):
                    canTap = (fingerCount == 3)
                case .dragging:
                    actions.append(.dragEnd)
                    canTap = false
                case .twoFingerScroll:
                    actions.append(.scrollEnded)
                    canTap = false
                case .moving, .twoFingerPending(canTap: false), .twoFingerPinch,
                        .multiFinger, .ignoringAfterTwoFinger, .ignoringUntilAllUp:
                    canTap = false
                }
                enterMultiFinger(anchor: midpoint, canTap: canTap)
                return actions
            }

            var actions: [TrackpadAction] = []
            let canTap: Bool
            switch state {
            case .idle:
                firstFingerDownTime = now
                canTap = true
            case .oneFingerPending:
                canTap = true
            case .dragging:
                actions.append(.dragEnd)
                canTap = false
            case .twoFingerScroll:
                actions.append(.scrollEnded)
                canTap = false
            case .moving, .twoFingerPending, .twoFingerPinch, .multiFinger,
                    .ignoringAfterTwoFinger, .ignoringUntilAllUp:
                canTap = false
            }

            anchorTwoFinger(midpoint: midpoint, distance: distance, now: now, canTap: canTap)
            return actions

        case 1:
            if state == .multiFinger {
                let dx = midpoint.x - multiFingerAnchor.x
                let dy = midpoint.y - multiFingerAnchor.y
                let travel = hypot(dx, dy)
                if travel > Constants.slop {
                    multiFingerCanTap = false
                }
                if travel > Constants.swipeThreshold {
                    let direction: SwipeDirection
                    if abs(dx) >= abs(dy) {
                        direction = dx < 0 ? .left : .right
                    } else {
                        direction = dy < 0 ? .up : .down
                    }
                    let swipeFingers = min(fingerCount, 4)
                    multiFingerCanTap = false
                    pendingThreeFingerTap = false
                    state = .ignoringUntilAllUp
                    return [.swipe(direction, fingers: swipeFingers)]
                }
                return []
            }

            guard state == .twoFingerPending(canTap: true)
                    || state == .twoFingerPending(canTap: false)
                    || state == .twoFingerScroll
                    || state == .twoFingerPinch else {
                return []
            }

            var actions: [TrackpadAction] = []
            if case .twoFingerPending = state {
                let distChange = abs(distance - twoFingerStartDistance)
                let midTravel = hypot(midpoint.x - twoFingerStartMidpoint.x, midpoint.y - twoFingerStartMidpoint.y)
                if distChange > Constants.pinchThreshold && distChange > midTravel {
                    state = .twoFingerPinch
                } else if midTravel > Constants.scrollThreshold {
                    state = .twoFingerScroll
                    actions.append(.scrollBegan)
                }
            }

            switch state {
            case .twoFingerScroll:
                // Empirically on macOS, posting positive CGEvent pixel scroll deltas
                // scrolls opposite to macOS Natural Scrolling (verified when
                // com.apple.swipescrolldirection == true). Invert the sign here so
                // naturalScrolling == true matches macOS Natural Scrolling and
                // naturalScrolling == false reverses it.
                let direction: CGFloat = naturalScrolling ? -1 : 1
                let scrollScale = Constants.scrollSensitivity * scrollSpeed * direction
                let rawDX = (midpoint.x - twoFingerLastMidpoint.x) * scrollScale
                let rawDY = (midpoint.y - twoFingerLastMidpoint.y) * scrollScale

                let dtNs = now >= twoFingerLastTime ? (now - twoFingerLastTime) : 0
                let dtMs = max(CGFloat(dtNs) / 1_000_000, Constants.minDtSeconds * 1000)
                let instVX = rawDX * (16 / dtMs)
                let instVY = rawDY * (16 / dtMs)
                if hasScrollVelocity {
                    scrollVelocityX = 0.5 * instVX + 0.5 * scrollVelocityX
                    scrollVelocityY = 0.5 * instVY + 0.5 * scrollVelocityY
                } else {
                    scrollVelocityX = instVX
                    scrollVelocityY = instVY
                    hasScrollVelocity = true
                }
                lastScrollSampleTime = now

                scrollRemainderX += rawDX
                scrollRemainderY += rawDY
                let intX = Int32(scrollRemainderX)
                let intY = Int32(scrollRemainderY)
                scrollRemainderX -= CGFloat(intX)
                scrollRemainderY -= CGFloat(intY)
                if intX != 0 || intY != 0 {
                    actions.append(.scroll(dx: intX, dy: intY))
                }

            case .twoFingerPinch:
                let rawZoom = (distance - twoFingerLastDistance) * Constants.zoomSensitivity
                zoomRemainder += rawZoom
                let intZoom = Int32(zoomRemainder)
                zoomRemainder -= CGFloat(intZoom)
                if intZoom != 0 {
                    actions.append(.zoom(intZoom))
                }

            default:
                break
            }

            twoFingerLastMidpoint = midpoint
            twoFingerLastDistance = distance
            twoFingerLastTime = now
            return actions

        case 2:
            guard state != .idle else { return [] }
            fingerCount = max(fingerCount - 1, 1)

            switch state {
            case .multiFinger:
                pendingThreeFingerTap = multiFingerCanTap
                multiFingerCanTap = false
                state = .ignoringUntilAllUp
                return []

            case .ignoringUntilAllUp:
                return []

            case .twoFingerPending(let canTap):
                state = .ignoringAfterTwoFinger
                if canTap,
                   now >= firstFingerDownTime,
                   (now - firstFingerDownTime) <= Constants.twoFingerTapMaxDurationNs {
                    return [.rightClick]
                }
                return []

            case .twoFingerScroll:
                state = .ignoringAfterTwoFinger
                var actions: [TrackpadAction] = [.scrollEnded]
                if let lastTime = lastScrollSampleTime,
                   now >= lastTime,
                   (now - lastTime) < Constants.momentumMaxDelayNs,
                   hypot(scrollVelocityX, scrollVelocityY) > Constants.momentumMinSpeed {
                    actions.append(.momentum(vx: scrollVelocityX, vy: scrollVelocityY))
                }
                return actions

            case .twoFingerPinch:
                state = .ignoringAfterTwoFinger
                return []

            case .ignoringAfterTwoFinger, .idle, .oneFingerPending, .moving, .dragging:
                return []
            }

        default:
            return []
        }
    }

    // MARK: - Helpers

    private mutating func enterMultiFinger(anchor: CGPoint, canTap: Bool) {
        multiFingerAnchor = anchor
        multiFingerCanTap = canTap
        pendingThreeFingerTap = false
        scrollRemainderX = 0
        scrollRemainderY = 0
        zoomRemainder = 0
        scrollVelocityX = 0
        scrollVelocityY = 0
        hasScrollVelocity = false
        lastScrollSampleTime = nil
        state = .multiFinger
    }

    private mutating func anchorTwoFinger(midpoint: CGPoint, distance: CGFloat, now: UInt64, canTap: Bool) {
        twoFingerStartMidpoint = midpoint
        twoFingerLastMidpoint = midpoint
        twoFingerStartDistance = distance
        twoFingerLastDistance = distance
        twoFingerLastTime = now
        scrollRemainderX = 0
        scrollRemainderY = 0
        zoomRemainder = 0
        scrollVelocityX = 0
        scrollVelocityY = 0
        hasScrollVelocity = false
        lastScrollSampleTime = nil
        state = .twoFingerPending(canTap: canTap)
    }

    private mutating func clearTapChain() {
        lastTapUpTime = nil
        lastTapPosition = .zero
        lastTapCount = 0
    }

    private mutating func resetAllState() {
        state = .idle
        fingerCount = 0
        multiFingerAnchor = .zero
        multiFingerCanTap = false
        pendingThreeFingerTap = false
        firstFingerDownTime = 0
        oneFingerDownPosition = .zero
        recoveredPosition = .zero
        lastSampleTime = 0
        smoothedVelocity = nil
        clearTapChain()
        twoFingerStartMidpoint = .zero
        twoFingerLastMidpoint = .zero
        twoFingerStartDistance = 0
        twoFingerLastDistance = 0
        twoFingerLastTime = 0
        scrollRemainderX = 0
        scrollRemainderY = 0
        zoomRemainder = 0
        scrollVelocityX = 0
        scrollVelocityY = 0
        hasScrollVelocity = false
        lastScrollSampleTime = nil
    }

    private func acceleration(for speed: CGFloat) -> CGFloat {
        if speed <= Constants.accelMinSpeed {
            return Constants.accelMinGain
        }
        if speed >= Constants.accelMaxSpeed {
            return Constants.accelMaxGain
        }
        let ratio = (speed - Constants.accelMinSpeed) / (Constants.accelMaxSpeed - Constants.accelMinSpeed)
        return Constants.accelMinGain + (Constants.accelMaxGain - Constants.accelMinGain) * ratio
    }
}

func clampedCursor(from current: CGPoint, dx: CGFloat, dy: CGFloat, displays: [CGRect]) -> CGPoint {
    guard !displays.isEmpty else { return current }
    let target = CGPoint(x: current.x + dx, y: current.y + dy)
    if displays.contains(where: { $0.contains(target) }) {
        return target
    }

    let anchorRect: CGRect
    if let containing = displays.first(where: { $0.contains(current) }) {
        anchorRect = containing
    } else {
        anchorRect = displays.min { lhs, rhs in
            squaredDistance(from: current, to: lhs) < squaredDistance(from: current, to: rhs)
        } ?? displays[0]
    }

    return clamp(target, to: anchorRect)
}

private func clamp(_ point: CGPoint, to rect: CGRect) -> CGPoint {
    let maxX = max(rect.minX, rect.maxX - 1)
    let maxY = max(rect.minY, rect.maxY - 1)
    return CGPoint(
        x: min(max(point.x, rect.minX), maxX),
        y: min(max(point.y, rect.minY), maxY)
    )
}

private func squaredDistance(from point: CGPoint, to rect: CGRect) -> CGFloat {
    let clamped = clamp(point, to: rect)
    let dx = point.x - clamped.x
    let dy = point.y - clamped.y
    return dx * dx + dy * dy
}
