import Foundation
import Testing
@testable import Madobe

@Suite("Selection model")
struct SelectionModelTests {
    private let orderedIDs: [Int64] = [1, 2, 3, 4, 5]

    @Test("replaces the selection with a single image")
    func replace() {
        let state = SelectionModel.select(
            id: 3,
            in: orderedIDs,
            state: SelectionState(ids: [1, 2], anchorID: 1, primaryID: 2),
            modifiers: .replace
        )
        #expect(state == SelectionState(ids: [3], anchorID: 3, primaryID: 3))
    }

    @Test("extends a range forward and backward from the anchor")
    func range() {
        let anchored = SelectionState(ids: [2], anchorID: 2, primaryID: 2)

        let forward = SelectionModel.select(
            id: 4,
            in: orderedIDs,
            state: anchored,
            modifiers: .range
        )
        #expect(forward.ids == [2, 3, 4])
        #expect(forward.anchorID == 2)
        #expect(forward.primaryID == 4)

        let backward = SelectionModel.select(
            id: 1,
            in: orderedIDs,
            state: anchored,
            modifiers: .range
        )
        #expect(backward.ids == [1, 2])
        #expect(backward.anchorID == 2)
        #expect(backward.primaryID == 1)
    }

    @Test("range without an anchor falls back to a single selection")
    func rangeWithoutAnchor() {
        let state = SelectionModel.select(
            id: 4,
            in: orderedIDs,
            state: .empty,
            modifiers: .range
        )
        #expect(state == SelectionState(ids: [4], anchorID: 4, primaryID: 4))
    }

    @Test("toggles an image and keeps the primary selection consistent")
    func toggle() {
        let first = SelectionModel.select(
            id: 2,
            in: orderedIDs,
            state: .empty,
            modifiers: .toggle
        )
        #expect(first.ids == [2])
        #expect(first.primaryID == 2)

        let second = SelectionModel.select(
            id: 4,
            in: orderedIDs,
            state: first,
            modifiers: .toggle
        )
        #expect(second.ids == [2, 4])
        #expect(second.primaryID == 4)
        #expect(second.anchorID == 4)

        let third = SelectionModel.select(
            id: 4,
            in: orderedIDs,
            state: second,
            modifiers: .toggle
        )
        #expect(third.ids == [2])
        #expect(third.primaryID == 2)
    }

    @Test("ignores an id outside the current list")
    func ignoresUnknownID() {
        let state = SelectionState(ids: [1], anchorID: 1, primaryID: 1)
        let result = SelectionModel.select(
            id: 99,
            in: orderedIDs,
            state: state,
            modifiers: .replace
        )
        #expect(result == state)
    }

    @Test("handles an empty list")
    func emptyList() {
        let state = SelectionModel.select(
            id: 1,
            in: [],
            state: .empty,
            modifiers: .replace
        )
        #expect(state == .empty)
    }
}

@Suite("Drag payload")
struct DragPayloadTests {
    @Test("round-trips image IDs")
    func roundTrip() {
        let ids: [Int64] = [12, 3, 999]
        let payload = DragPayload.string(for: ids)
        #expect(payload.hasPrefix(DragPayload.prefix))
        #expect(DragPayload.imageIDs(from: payload) == ids)
    }

    @Test("round-trips an empty list")
    func emptyList() {
        let payload = DragPayload.string(for: [])
        #expect(DragPayload.imageIDs(from: payload) == [])
    }

    @Test("rejects unrelated text")
    func rejectsUnrelatedText() {
        #expect(DragPayload.imageIDs(from: "hello") == nil)
        #expect(DragPayload.imageIDs(from: "image:1,2") == nil)
    }

    @Test("rejects malformed JSON")
    func rejectsMalformedJSON() {
        #expect(DragPayload.imageIDs(from: DragPayload.prefix + "{") == nil)
        #expect(DragPayload.imageIDs(from: DragPayload.prefix + "\"text\"") == nil)
        #expect(DragPayload.imageIDs(from: DragPayload.prefix + "[1,\"x\"]") == nil)
    }
}
