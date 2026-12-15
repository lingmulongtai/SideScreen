import XCTest
@testable import SideScreen

final class TrackpadGestureTests: XCTestCase {
    private let ms: UInt64 = 1_000_000

    private func sendOne(
        _ gesture: inout TrackpadGesture,
        at point: CGPoint,
        action: Int,
        now: UInt64
    ) -> [TrackpadAction] {
        gesture.handle(p1: point, p2: .zero, pointerCount: 1, action: action, now: now)
    }

    private func sendTwo(
        _ gesture: inout TrackpadGesture,
        p1: CGPoint,
        p2: CGPoint,
        action: Int,
        now: UInt64
    ) -> [TrackpadAction] {
        gesture.handle(p1: p1, p2: p2, pointerCount: 2, action: action, now: now)
    }

    // MARK: - Tap & Multi-Tap

    func testSingleTapEmitsClickCount1() {
        var g = TrackpadGesture()
        XCTAssertEqual(sendOne(&g, at: CGPoint(x: 100, y: 100), action: 0, now: 1000 * ms), [])
        XCTAssertEqual(sendOne(&g, at: CGPoint(x: 103, y: 102), action: 2, now: 1120 * ms), [.click(count: 1)])
    }

    func testDoubleAndTripleTapIncrementClickCountCappedAt3() {
        var g = TrackpadGesture()
        let p = CGPoint(x: 200, y: 200)

        // Tap 1
        _ = sendOne(&g, at: p, action: 0, now: 1000 * ms)
        XCTAssertEqual(sendOne(&g, at: p, action: 2, now: 1080 * ms), [.click(count: 1)])

        // Tap 2 within 300ms and 100pt
        _ = sendOne(&g, at: CGPoint(x: 240, y: 230), action: 0, now: 1250 * ms)
        XCTAssertEqual(sendOne(&g, at: CGPoint(x: 240, y: 230), action: 2, now: 1330 * ms), [.click(count: 2)])

        // Tap 3 within 300ms and 100pt
        _ = sendOne(&g, at: CGPoint(x: 250, y: 230), action: 0, now: 1500 * ms)
        XCTAssertEqual(sendOne(&g, at: CGPoint(x: 250, y: 230), action: 2, now: 1580 * ms), [.click(count: 3)])

        // Tap 4 stays capped at 3
        _ = sendOne(&g, at: CGPoint(x: 255, y: 230), action: 0, now: 1700 * ms)
        XCTAssertEqual(sendOne(&g, at: CGPoint(x: 255, y: 230), action: 2, now: 1780 * ms), [.click(count: 3)])

        // Tap after > 300ms resets to 1
        _ = sendOne(&g, at: CGPoint(x: 255, y: 230), action: 0, now: 2200 * ms)
        XCTAssertEqual(sendOne(&g, at: CGPoint(x: 255, y: 230), action: 2, now: 2280 * ms), [.click(count: 1)])

        // Tap > 100pt away resets to 1
        _ = sendOne(&g, at: CGPoint(x: 400, y: 230), action: 0, now: 2400 * ms)
        XCTAssertEqual(sendOne(&g, at: CGPoint(x: 400, y: 230), action: 2, now: 2480 * ms), [.click(count: 1)])
    }

    func testTapTooSlowOrMovedProducesNoClick() {
        var g = TrackpadGesture()
        let p = CGPoint(x: 100, y: 100)

        // Too slow (> 250ms) — long press does nothing
        _ = sendOne(&g, at: p, action: 0, now: 1000 * ms)
        XCTAssertEqual(sendOne(&g, at: p, action: 2, now: 1300 * ms), [])

        // Moved past slop before up
        _ = sendOne(&g, at: p, action: 0, now: 2000 * ms)
        _ = sendOne(&g, at: CGPoint(x: 125, y: 100), action: 1, now: 2050 * ms)
        XCTAssertEqual(sendOne(&g, at: CGPoint(x: 125, y: 100), action: 2, now: 2100 * ms), [])
    }

    // MARK: - Slop, Predictor Inversion, Accel & Pointer Speed

    func testSlopSuppressesJumpWhenCrossed() {
        var g = TrackpadGesture()
        let dtMs: UInt64 = 16
        let k: CGFloat = 12.0 / 16.0 // 0.75

        // Down at c0 = (100, 100)
        XCTAssertEqual(sendOne(&g, at: CGPoint(x: 100, y: 100), action: 0, now: 1000 * ms), [])

        // True c1 = 104 (within 8pt slop) -> p1 = 104 + 4 * k = 107
        XCTAssertEqual(sendOne(&g, at: CGPoint(x: 104 + 4 * k, y: 100), action: 1, now: (1000 + dtMs) * ms), [])

        // True c2 = 112 (crosses 8pt slop) -> p2 = 112 + 8 * k = 118
        // Crossing slop anchors here without jumping the swallowed 12pt distance
        XCTAssertEqual(sendOne(&g, at: CGPoint(x: 112 + 8 * k, y: 100), action: 1, now: (1000 + 2 * dtMs) * ms), [])

        // True c3 = 113 (+1pt incremental move) -> p3 = 113 + 1 * k = 113.75
        // v = 1 / 0.016 = 62.5 pt/s <= 100 -> accel = 0.8 -> dx = 0.8
        let actions = sendOne(&g, at: CGPoint(x: 113 + 1 * k, y: 100), action: 1, now: (1000 + 3 * dtMs) * ms)
        guard case .move(let dx, let dy)? = actions.first else {
            XCTFail("Expected move action, got \(actions)")
            return
        }
        XCTAssertEqual(dx, 0.8, accuracy: 0.001)
        XCTAssertEqual(dy, 0, accuracy: 0.001)
    }

    func testPredictorInversionRecoversTrueTravelWithoutBackwardsRubberBand() {
        var g = TrackpadGesture()
        let dtNs: UInt64 = 8_333_333 // ~8.33 ms (120 Hz)
        let dtSec = CGFloat(dtNs) / 1_000_000_000
        let k = 0.012 / dtSec

        // Construct known true trajectory:
        // First 5 steps at 2pt/step = 10pt to cross 8pt slop cleanly,
        // then 20 steps at 4pt/step = 80pt (velocity = 4 / 0.008333 = 480 pt/s),
        // then 5 abrupt-stop samples at constant position.
        var truePositions: [CGPoint] = [CGPoint(x: 100, y: 100)]
        for _ in 0..<5 {
            let prev = truePositions.last!
            truePositions.append(CGPoint(x: prev.x + 2, y: prev.y))
        }
        let moveStartIndex = truePositions.count - 1 // x = 110 (slop crossed at step 5)
        for _ in 0..<20 {
            let prev = truePositions.last!
            truePositions.append(CGPoint(x: prev.x + 4, y: prev.y))
        }
        let finalTrueX = truePositions.last!.x
        for _ in 0..<5 {
            truePositions.append(truePositions.last!)
        }

        var now: UInt64 = 1_000_000_000
        XCTAssertEqual(sendOne(&g, at: truePositions[0], action: 0, now: now), [])

        var emittedMoves: [CGFloat] = []
        var stopStartMoveCount = 0

        for i in 1..<truePositions.count {
            now += dtNs
            let cPrev = truePositions[i - 1]
            let cCurr = truePositions[i]
            // Simulate Android's 12ms linear predictor
            let predicted = CGPoint(
                x: cCurr.x + (cCurr.x - cPrev.x) * k,
                y: cCurr.y + (cCurr.y - cPrev.y) * k
            )
            let actions = sendOne(&g, at: predicted, action: 1, now: now)
            for action in actions {
                if case .move(let dx, let dy) = action {
                    XCTAssertGreaterThanOrEqual(dx, 0, "Backwards rubber-band at sample \(i): dx=\(dx)")
                    XCTAssertEqual(dy, 0, accuracy: 0.001)
                    emittedMoves.append(dx)
                }
            }
            if i == moveStartIndex + 20 {
                stopStartMoveCount = emittedMoves.count
            }
        }

        // During the 5 abrupt-stop samples, zero extra movement should be emitted
        XCTAssertEqual(emittedMoves.count, stopStartMoveCount)

        // Expected gain at constant v = 4 / 0.008333333 = 480 pt/s:
        // accel(480) = 0.8 + 1.7 * (480 - 100) / 1400
        let v = 4.0 / dtSec
        let expectedAccel = 0.8 + 1.7 * (v - 100) / 1400
        let expectedTotalTravel = (finalTrueX - truePositions[moveStartIndex].x) * expectedAccel
        let actualTotalTravel = emittedMoves.reduce(0, +)
        XCTAssertEqual(actualTotalTravel, expectedTotalTravel, accuracy: 0.05)
    }

    func testAccelerationCurveAndPointerSpeed() {
        func measureGain(step: CGFloat, dtMs: UInt64, pointerSpeed: CGFloat) -> CGFloat {
            var g = TrackpadGesture(pointerSpeed: pointerSpeed)
            let dtNs = dtMs * ms
            let dtSec = CGFloat(dtMs) / 1000
            let k = 0.012 / max(dtSec, 0.004)
            var now: UInt64 = 1000 * ms

            // Down at 0
            _ = sendOne(&g, at: .zero, action: 0, now: now)

            // Cross slop cleanly with one step to x = 10
            now += dtNs
            let c1 = CGPoint(x: 10, y: 0)
            let p1 = CGPoint(x: c1.x + 10 * k, y: 0)
            _ = sendOne(&g, at: p1, action: 1, now: now)

            // Now send a known true delta = step
            now += dtNs
            let c2 = CGPoint(x: c1.x + step, y: 0)
            let p2 = CGPoint(x: c2.x + step * k, y: 0)
            let actions = sendOne(&g, at: p2, action: 1, now: now)
            guard case .move(let dx, _)? = actions.first else {
                XCTFail("Expected move")
                return 0
            }
            return dx / step
        }

        // Slow: 0.5 pt / 10 ms = 50 pt/s <= 100 -> accel = 0.8
        XCTAssertEqual(measureGain(step: 0.5, dtMs: 10, pointerSpeed: 1.0), 0.8, accuracy: 0.001)
        // Midpoint: 8 pt / 10 ms = 800 pt/s -> accel = 0.8 + 1.7 * 0.5 = 1.65
        XCTAssertEqual(measureGain(step: 8.0, dtMs: 10, pointerSpeed: 1.0), 1.65, accuracy: 0.001)
        // Fast: 20 pt / 10 ms = 2000 pt/s >= 1500 -> accel = 2.5
        XCTAssertEqual(measureGain(step: 20.0, dtMs: 10, pointerSpeed: 1.0), 2.5, accuracy: 0.001)
        // Pointer speed scales linearly
        XCTAssertEqual(measureGain(step: 0.5, dtMs: 10, pointerSpeed: 2.0), 1.6, accuracy: 0.001)
        XCTAssertEqual(measureGain(step: 20.0, dtMs: 10, pointerSpeed: 0.5), 1.25, accuracy: 0.001)
    }

    // MARK: - Tap-and-Drag & Cancel

    func testTapAndDragEmitsBeginMoveAndEnd() {
        var g = TrackpadGesture()
        let p0 = CGPoint(x: 100, y: 100)

        // First tap
        _ = sendOne(&g, at: p0, action: 0, now: 1000 * ms)
        XCTAssertEqual(sendOne(&g, at: p0, action: 2, now: 1060 * ms), [.click(count: 1)])

        // Second touch within 300ms and 100pt
        XCTAssertEqual(sendOne(&g, at: CGPoint(x: 110, y: 100), action: 0, now: 1200 * ms), [])

        // Move past slop -> dragBegin (no jump)
        XCTAssertEqual(sendOne(&g, at: CGPoint(x: 140, y: 100), action: 1, now: 1220 * ms), [.dragBegin])

        // Further move -> .move
        let moveActions = sendOne(&g, at: CGPoint(x: 150, y: 105), action: 1, now: 1240 * ms)
        XCTAssertEqual(moveActions.count, 1)
        if case .move(let dx, let dy) = moveActions[0] {
            XCTAssertGreaterThan(dx, 0)
            XCTAssertGreaterThan(dy, 0)
        } else {
            XCTFail("Expected .move during drag, got \(moveActions)")
        }

        // Lift -> dragEnd
        XCTAssertEqual(sendOne(&g, at: CGPoint(x: 150, y: 105), action: 2, now: 1260 * ms), [.dragEnd])
    }

    func testSecondFingerDuringDragEmitsDragEnd() {
        var g = TrackpadGesture()
        let p0 = CGPoint(x: 100, y: 100)

        _ = sendOne(&g, at: p0, action: 0, now: 1000 * ms)
        _ = sendOne(&g, at: p0, action: 2, now: 1050 * ms)
        _ = sendOne(&g, at: p0, action: 0, now: 1150 * ms)
        XCTAssertEqual(sendOne(&g, at: CGPoint(x: 140, y: 100), action: 1, now: 1170 * ms), [.dragBegin])

        // Second finger lands -> dragEnd immediately
        let actions = sendTwo(&g, p1: CGPoint(x: 140, y: 100), p2: CGPoint(x: 200, y: 100), action: 0, now: 1200 * ms)
        XCTAssertEqual(actions, [.dragEnd])

        // Lifting second finger does not emit rightClick since drag was active
        XCTAssertEqual(sendTwo(&g, p1: CGPoint(x: 140, y: 100), p2: CGPoint(x: 200, y: 100), action: 2, now: 1240 * ms), [])
    }

    func testCancelDuringDragEmitsDragEndAndResetsState() {
        var g = TrackpadGesture()
        let p0 = CGPoint(x: 100, y: 100)

        _ = sendOne(&g, at: p0, action: 0, now: 1000 * ms)
        _ = sendOne(&g, at: p0, action: 2, now: 1050 * ms)
        _ = sendOne(&g, at: p0, action: 0, now: 1150 * ms)
        XCTAssertEqual(sendOne(&g, at: CGPoint(x: 140, y: 100), action: 1, now: 1170 * ms), [.dragBegin])

        XCTAssertEqual(g.cancel(), [.dragEnd])
        // Second cancel is a no-op
        XCTAssertEqual(g.cancel(), [])
        // Stray move/up after cancel are no-ops
        XCTAssertEqual(sendOne(&g, at: CGPoint(x: 160, y: 100), action: 1, now: 1200 * ms), [])
        XCTAssertEqual(sendOne(&g, at: CGPoint(x: 160, y: 100), action: 2, now: 1220 * ms), [])
    }

    // MARK: - Two-Finger Scroll, Pinch, Tap & Remaining Finger

    func testTwoFingerScrollAndSubPixelRemainderCarry() {
        var g = TrackpadGesture()
        let p1Start = CGPoint(x: 100, y: 100)
        let p2Start = CGPoint(x: 200, y: 100)

        XCTAssertEqual(sendOne(&g, at: p1Start, action: 0, now: 1000 * ms), [])
        XCTAssertEqual(sendTwo(&g, p1: p1Start, p2: p2Start, action: 0, now: 1010 * ms), [])

        // Cross 8pt scroll threshold (move +10pt in y -> delta * 0.6 = 6)
        let firstScroll = sendTwo(
            &g,
            p1: CGPoint(x: 100, y: 110),
            p2: CGPoint(x: 200, y: 110),
            action: 1,
            now: 1026 * ms
        )
        XCTAssertEqual(firstScroll, [.scroll(dx: 0, dy: 6)])

        // Slow sub-pixel scrolling: 0.4 pt per step -> 0.24 px per step
        // 10 * 0.24 = 2.4 -> should emit two 1-px scrolls without truncating to 0
        var y: CGFloat = 110
        var emittedSubPixel: [Int32] = []
        for step in 1...10 {
            y += 0.4
            let res = sendTwo(
                &g,
                p1: CGPoint(x: 100, y: y),
                p2: CGPoint(x: 200, y: y),
                action: 1,
                now: (1026 + UInt64(step) * 16) * ms
            )
            for a in res {
                if case .scroll(let dx, let dy) = a {
                    XCTAssertEqual(dx, 0)
                    emittedSubPixel.append(dy)
                }
            }
        }
        XCTAssertEqual(emittedSubPixel, [1, 1])
    }

    func testTwoFingerPinchEmitsZoomWithRemainderCarry() {
        var g = TrackpadGesture()
        let p1 = CGPoint(x: 100, y: 100)
        let p2 = CGPoint(x: 200, y: 100) // dist = 100

        _ = sendOne(&g, at: p1, action: 0, now: 1000 * ms)
        _ = sendTwo(&g, p1: p1, p2: p2, action: 0, now: 1010 * ms)

        // Expand distance by 24pt (midpoint unchanged) -> pinch decided, 24 * 0.5 = 12
        let zoom1 = sendTwo(
            &g,
            p1: CGPoint(x: 88, y: 100),
            p2: CGPoint(x: 212, y: 100),
            action: 1,
            now: 1026 * ms
        )
        XCTAssertEqual(zoom1, [.zoom(12)])

        // Tiny pinch steps: +1pt each -> 0.5 zoom per step -> emits on every 2nd step
        let zoom2 = sendTwo(
            &g,
            p1: CGPoint(x: 87.5, y: 100),
            p2: CGPoint(x: 212.5, y: 100),
            action: 1,
            now: 1042 * ms
        )
        XCTAssertEqual(zoom2, [])

        let zoom3 = sendTwo(
            &g,
            p1: CGPoint(x: 87, y: 100),
            p2: CGPoint(x: 213, y: 100),
            action: 1,
            now: 1058 * ms
        )
        XCTAssertEqual(zoom3, [.zoom(1)])
    }

    func testTwoFingerTapEmitsExactlyOneRightClickAndNoLeftClick() {
        var g = TrackpadGesture()
        let p1 = CGPoint(x: 100, y: 100)
        let p2 = CGPoint(x: 180, y: 100)

        XCTAssertEqual(sendOne(&g, at: p1, action: 0, now: 1000 * ms), [])
        XCTAssertEqual(sendTwo(&g, p1: p1, p2: p2, action: 0, now: 1015 * ms), [])
        // First finger of the pair lifts -> rightClick
        XCTAssertEqual(sendTwo(&g, p1: p1, p2: p2, action: 2, now: 1120 * ms), [.rightClick])
        // Remaining finger moves and lifts -> ignored, no left click, no second right click
        XCTAssertEqual(sendOne(&g, at: CGPoint(x: 185, y: 105), action: 1, now: 1135 * ms), [])
        XCTAssertEqual(sendOne(&g, at: CGPoint(x: 185, y: 105), action: 2, now: 1150 * ms), [])
    }

    func testRemainingFingerAfterTwoFingerGestureMovesNothingAndThreeToTwoReanchors() {
        var g = TrackpadGesture()
        let p1 = CGPoint(x: 100, y: 100)
        let p2 = CGPoint(x: 200, y: 100)

        _ = sendOne(&g, at: p1, action: 0, now: 1000 * ms)
        _ = sendTwo(&g, p1: p1, p2: p2, action: 0, now: 1010 * ms)
        _ = sendTwo(&g, p1: CGPoint(x: 100, y: 120), p2: CGPoint(x: 200, y: 120), action: 1, now: 1026 * ms)
        _ = sendTwo(&g, p1: CGPoint(x: 100, y: 120), p2: CGPoint(x: 200, y: 120), action: 2, now: 1100 * ms)

        // Remaining finger jumps & moves -> completely ignored
        XCTAssertEqual(sendOne(&g, at: CGPoint(x: 250, y: 250), action: 1, now: 1116 * ms), [])
        XCTAssertEqual(sendOne(&g, at: CGPoint(x: 300, y: 300), action: 1, now: 1132 * ms), [])

        // If (1, count 2) arrives while ignoring (3 fingers -> 2), re-anchor without tap capability
        XCTAssertEqual(sendTwo(&g, p1: CGPoint(x: 300, y: 300), p2: CGPoint(x: 400, y: 300), action: 1, now: 1150 * ms), [])
        // Lifting immediately cannot emit rightClick
        XCTAssertEqual(sendTwo(&g, p1: CGPoint(x: 300, y: 300), p2: CGPoint(x: 400, y: 300), action: 2, now: 1170 * ms), [])

        // Lift final finger
        XCTAssertEqual(sendOne(&g, at: CGPoint(x: 300, y: 300), action: 2, now: 1190 * ms), [])

        // Next fresh 1-finger tap works normally
        XCTAssertEqual(sendOne(&g, at: CGPoint(x: 50, y: 50), action: 0, now: 1300 * ms), [])
        XCTAssertEqual(sendOne(&g, at: CGPoint(x: 50, y: 50), action: 2, now: 1350 * ms), [.click(count: 1)])
    }

    func testMomentumOnlyWhenStillMovingOnLift() {
        // Case 1: fast scroll then immediate lift (< 50ms) -> momentum emitted
        var g1 = TrackpadGesture()
        _ = sendOne(&g1, at: CGPoint(x: 100, y: 100), action: 0, now: 1000 * ms)
        _ = sendTwo(&g1, p1: CGPoint(x: 100, y: 100), p2: CGPoint(x: 200, y: 100), action: 0, now: 1010 * ms)
        // Move +20pt in 16ms -> rawDY = 12 px per 16ms tick
        _ = sendTwo(&g1, p1: CGPoint(x: 100, y: 120), p2: CGPoint(x: 200, y: 120), action: 1, now: 1026 * ms)
        let liftFast = sendTwo(&g1, p1: CGPoint(x: 100, y: 120), p2: CGPoint(x: 200, y: 120), action: 2, now: 1040 * ms)
        guard case .momentum(let vx, let vy)? = liftFast.first else {
            XCTFail("Expected momentum on fast lift, got \(liftFast)")
            return
        }
        XCTAssertEqual(vx, 0, accuracy: 0.001)
        // Real velocity (~12 px/16ms), NOT multiplied by 6x
        XCTAssertEqual(vy, 12, accuracy: 0.5)

        // Case 2: fast scroll, then pause >= 50ms before lift -> no momentum
        var g2 = TrackpadGesture()
        _ = sendOne(&g2, at: CGPoint(x: 100, y: 100), action: 0, now: 1000 * ms)
        _ = sendTwo(&g2, p1: CGPoint(x: 100, y: 100), p2: CGPoint(x: 200, y: 100), action: 0, now: 1010 * ms)
        _ = sendTwo(&g2, p1: CGPoint(x: 100, y: 120), p2: CGPoint(x: 200, y: 120), action: 1, now: 1026 * ms)
        let liftPaused = sendTwo(&g2, p1: CGPoint(x: 100, y: 120), p2: CGPoint(x: 200, y: 120), action: 2, now: 1100 * ms)
        XCTAssertEqual(liftPaused, [])

        // Case 3: very slow scroll (<= 2 px per 16ms) -> no momentum
        var g3 = TrackpadGesture()
        _ = sendOne(&g3, at: CGPoint(x: 100, y: 100), action: 0, now: 1000 * ms)
        _ = sendTwo(&g3, p1: CGPoint(x: 100, y: 100), p2: CGPoint(x: 200, y: 100), action: 0, now: 1010 * ms)
        // Move 9pt over 200ms -> 5.4 px / 200ms = 0.432 px per 16ms tick
        _ = sendTwo(&g3, p1: CGPoint(x: 100, y: 109), p2: CGPoint(x: 200, y: 109), action: 1, now: 1210 * ms)
        let liftSlow = sendTwo(&g3, p1: CGPoint(x: 100, y: 109), p2: CGPoint(x: 200, y: 109), action: 2, now: 1220 * ms)
        XCTAssertEqual(liftSlow, [])
    }

    func testScrollSpeedScalesScrollAndMomentum() {
        // 2x scrollSpeed: +10pt in 16ms -> 10 * 0.6 * 2.0 = 12 px and 12 px/16ms momentum
        var fast = TrackpadGesture(scrollSpeed: 2.0)
        _ = sendOne(&fast, at: CGPoint(x: 100, y: 100), action: 0, now: 1000 * ms)
        _ = sendTwo(&fast, p1: CGPoint(x: 100, y: 100), p2: CGPoint(x: 200, y: 100), action: 0, now: 1010 * ms)
        let fastScroll = sendTwo(&fast, p1: CGPoint(x: 100, y: 110), p2: CGPoint(x: 200, y: 110), action: 1, now: 1026 * ms)
        XCTAssertEqual(fastScroll, [.scroll(dx: 0, dy: 12)])
        let fastLift = sendTwo(&fast, p1: CGPoint(x: 100, y: 110), p2: CGPoint(x: 200, y: 110), action: 2, now: 1036 * ms)
        guard case .momentum(let fastVX, let fastVY)? = fastLift.first else {
            XCTFail("Expected momentum, got \(fastLift)")
            return
        }
        XCTAssertEqual(fastVX, 0, accuracy: 0.001)
        XCTAssertEqual(fastVY, 12, accuracy: 0.5)

        // 0.5x scrollSpeed: +20pt in 16ms -> 20 * 0.6 * 0.5 = 6 px and 6 px/16ms momentum
        var slow = TrackpadGesture(scrollSpeed: 0.5)
        _ = sendOne(&slow, at: CGPoint(x: 100, y: 100), action: 0, now: 1000 * ms)
        _ = sendTwo(&slow, p1: CGPoint(x: 100, y: 100), p2: CGPoint(x: 200, y: 100), action: 0, now: 1010 * ms)
        let slowScroll = sendTwo(&slow, p1: CGPoint(x: 100, y: 120), p2: CGPoint(x: 200, y: 120), action: 1, now: 1026 * ms)
        XCTAssertEqual(slowScroll, [.scroll(dx: 0, dy: 6)])
        let slowLift = sendTwo(&slow, p1: CGPoint(x: 100, y: 120), p2: CGPoint(x: 200, y: 120), action: 2, now: 1036 * ms)
        guard case .momentum(let slowVX, let slowVY)? = slowLift.first else {
            XCTFail("Expected momentum, got \(slowLift)")
            return
        }
        XCTAssertEqual(slowVX, 0, accuracy: 0.001)
        XCTAssertEqual(slowVY, 6, accuracy: 0.5)
    }

    func testNaturalScrollingFalseFlipsBothScrollAxesAndMomentum() {
        var g = TrackpadGesture(scrollSpeed: 1.0, naturalScrolling: false)
        _ = sendOne(&g, at: CGPoint(x: 100, y: 100), action: 0, now: 1000 * ms)
        _ = sendTwo(&g, p1: CGPoint(x: 100, y: 100), p2: CGPoint(x: 200, y: 100), action: 0, now: 1010 * ms)

        // Move (+10, +20) in 16ms -> (-6, -12) when naturalScrolling is false
        let scroll = sendTwo(&g, p1: CGPoint(x: 110, y: 120), p2: CGPoint(x: 210, y: 120), action: 1, now: 1026 * ms)
        XCTAssertEqual(scroll, [.scroll(dx: -6, dy: -12)])

        let lift = sendTwo(&g, p1: CGPoint(x: 110, y: 120), p2: CGPoint(x: 210, y: 120), action: 2, now: 1036 * ms)
        guard case .momentum(let vx, let vy)? = lift.first else {
            XCTFail("Expected flipped momentum, got \(lift)")
            return
        }
        XCTAssertEqual(vx, -6, accuracy: 0.5)
        XCTAssertEqual(vy, -12, accuracy: 0.5)

        // Zoom remains unaffected by scrollSpeed / naturalScrolling
        var zoomGesture = TrackpadGesture(scrollSpeed: 2.0, naturalScrolling: false)
        _ = sendOne(&zoomGesture, at: CGPoint(x: 100, y: 100), action: 0, now: 2000 * ms)
        _ = sendTwo(&zoomGesture, p1: CGPoint(x: 100, y: 100), p2: CGPoint(x: 200, y: 100), action: 0, now: 2010 * ms)
        let zoom = sendTwo(&zoomGesture, p1: CGPoint(x: 88, y: 100), p2: CGPoint(x: 212, y: 100), action: 1, now: 2026 * ms)
        XCTAssertEqual(zoom, [.zoom(12)])
    }

    func testStrayEventsWithoutDownAreNoOps() {
        var g = TrackpadGesture()
        XCTAssertEqual(sendOne(&g, at: CGPoint(x: 100, y: 100), action: 1, now: 1000 * ms), [])
        XCTAssertEqual(sendOne(&g, at: CGPoint(x: 100, y: 100), action: 2, now: 1010 * ms), [])
        XCTAssertEqual(sendTwo(&g, p1: CGPoint(x: 100, y: 100), p2: CGPoint(x: 200, y: 100), action: 1, now: 1020 * ms), [])
        XCTAssertEqual(sendTwo(&g, p1: CGPoint(x: 100, y: 100), p2: CGPoint(x: 200, y: 100), action: 2, now: 1030 * ms), [])
    }

    // MARK: - clampedCursor

    func testClampedCursorEmptyDisplaysReturnsCurrent() {
        let current = CGPoint(x: 42, y: 84)
        XCTAssertEqual(clampedCursor(from: current, dx: 10, dy: -5, displays: []), current)
    }

    func testClampedCursorCrossesBetweenAdjacentDisplays() {
        let primary = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let secondary = CGRect(x: 1920, y: 0, width: 1920, height: 1200)
        let displays = [primary, secondary]

        let crossed = clampedCursor(from: CGPoint(x: 1915, y: 500), dx: 15, dy: 0, displays: displays)
        XCTAssertEqual(crossed, CGPoint(x: 1930, y: 500))
    }

    func testClampedCursorSlidesAlongEdge() {
        let primary = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let displays = [primary]

        // Pushing past bottom-right corner slides along x and clamps y to maxY - 1
        let slid = clampedCursor(from: CGPoint(x: 1000, y: 1075), dx: 20, dy: 30, displays: displays)
        XCTAssertEqual(slid, CGPoint(x: 1020, y: 1079))

        // Pushing past top-left clamps to minX / minY
        let topLeft = clampedCursor(from: CGPoint(x: 5, y: 5), dx: -20, dy: -20, displays: displays)
        XCTAssertEqual(topLeft, CGPoint(x: 0, y: 0))
    }

    func testClampedCursorHandlesDiagonalGapAndOutsideCurrent() {
        // Secondary display offset vertically: gap above secondary at x >= 1920, y < 200
        let primary = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let secondary = CGRect(x: 1920, y: 200, width: 1920, height: 1000)
        let displays = [primary, secondary]

        // Moving diagonally into the gap clamps to primary's right edge while keeping y motion
        let gapSlide = clampedCursor(from: CGPoint(x: 1915, y: 100), dx: 20, dy: 15, displays: displays)
        XCTAssertEqual(gapSlide, CGPoint(x: 1919, y: 115))

        // Current outside all displays falls back to nearest display
        let fromOutside = clampedCursor(from: CGPoint(x: 2000, y: 150), dx: 10, dy: -10, displays: displays)
        // Distance to secondary (y=200) is 50; distance to primary (x=1919) is 81 -> nearest is secondary
        XCTAssertEqual(fromOutside, CGPoint(x: 2010, y: 200))
    }
}
