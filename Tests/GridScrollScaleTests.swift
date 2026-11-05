import AppKit
import CoreGraphics
import Testing
@testable import Madobe

@Suite("Grid scroll scale")
struct GridScrollScaleTests {
    @Test("precise deltas use the configured multiplier")
    func preciseDeltas() throws {
        let event = try makeScrollEvent(precise: true, deltaY: -10)
        #expect(GridScrollScale.multiplier(for: event, configured: 1.5) == 1.5)
        #expect(GridScrollScale.multiplier(for: event, configured: 2.0) == 2.0)
    }

    @Test("mouse wheel line deltas are never scaled")
    func lineDeltas() throws {
        let event = try makeScrollEvent(precise: false, deltaY: -1)
        #expect(event.hasPreciseScrollingDeltas == false)
        #expect(GridScrollScale.multiplier(for: event, configured: 2.0) == nil)
        #expect(GridScrollScale.scaledEvent(event, multiplier: 2.0) == nil)
    }

    @Test("all scroll and momentum phases use the same multiplier")
    func allPhases() throws {
        let phases: [Int64] = [1, 2, 4, 8]
        for phase in phases {
            let event = try makeScrollEvent(
                precise: true,
                deltaY: -10,
                phase: phase,
                momentumPhase: phase
            )
            #expect(GridScrollScale.multiplier(for: event, configured: 2.0) == 2.0)
            let scaled = try #require(
                GridScrollScale.scaledEvent(event, multiplier: 2.0)
            )
            #expect(scaled.phase == event.phase)
            #expect(scaled.momentumPhase == event.momentumPhase)
            #expect(scaled.scrollingDeltaY == -20)
        }
    }

    @Test("scaled event preserves precision and phase")
    func scaledEvent() throws {
        let event = try makeScrollEvent(
            precise: true,
            deltaY: -10,
            phase: 2,
            momentumPhase: 4
        )
        let scaled = try #require(GridScrollScale.scaledEvent(event, multiplier: 1.5))
        #expect(scaled.hasPreciseScrollingDeltas)
        #expect(scaled.scrollingDeltaY == -15)
        #expect(scaled.phase == event.phase)
        #expect(scaled.momentumPhase == event.momentumPhase)
    }

    @Test("multiplier is clamped to the configured range")
    func clampsMultiplier() throws {
        let event = try makeScrollEvent(precise: true, deltaY: -10)
        #expect(GridScrollScale.multiplier(for: event, configured: 0.5) == 1.0)
        #expect(GridScrollScale.multiplier(for: event, configured: 4.0) == 4.0)
        #expect(GridScrollScale.multiplier(for: event, configured: 5.0) == 4.0)
    }
}

private func makeScrollEvent(
    precise: Bool,
    deltaY: CGFloat,
    phase: Int64 = 0,
    momentumPhase: Int64 = 0
) throws -> NSEvent {
    let source = try #require(CGEventSource(stateID: .hidSystemState))
    let units: CGScrollEventUnit = precise ? .pixel : .line
    let wheel = precise ? Int32(deltaY) : Int32(-1)
    let cgEvent = try #require(
        CGEvent(
            scrollWheelEvent2Source: source,
            units: units,
            wheelCount: 1,
            wheel1: wheel,
            wheel2: 0,
            wheel3: 0
        )
    )
    if precise {
        cgEvent.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        cgEvent.setIntegerValueField(
            .scrollWheelEventPointDeltaAxis1,
            value: Int64(deltaY)
        )
    }
    cgEvent.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
    cgEvent.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentumPhase)
    return try #require(NSEvent(cgEvent: cgEvent))
}
