@testable import PaddrCore
import XCTest

final class OutputArbiterTests: XCTestCase {
    func testOverlappingKeyOwnershipReleasesAfterLastOwner() throws {
        let key = try KeyCatalog.resolve("space")
        var arbiter = OutputArbiter()

        XCTAssertEqual(arbiter.process([.key(key, isPressed: true)], from: .leftPad), [.key(key, isPressed: true)])
        XCTAssertTrue(arbiter.process([.key(key, isPressed: true)], from: .rightPad).isEmpty)
        XCTAssertTrue(arbiter.process([.key(key, isPressed: false)], from: .leftPad).isEmpty)
        XCTAssertEqual(arbiter.process([.key(key, isPressed: false)], from: .rightPad), [.key(key, isPressed: false)])
    }

    func testOverlappingMouseOwnershipAndDuplicatePresses() {
        var arbiter = OutputArbiter()
        let down = TrackpadOutputAction.mouseButton(.left, isPressed: true)
        let up = TrackpadOutputAction.mouseButton(.left, isPressed: false)

        XCTAssertEqual(arbiter.process([down], from: .leftPad), [down])
        XCTAssertTrue(arbiter.process([down], from: .leftPad).isEmpty)
        XCTAssertTrue(arbiter.process([down], from: .rightPad).isEmpty)
        XCTAssertTrue(arbiter.process([up], from: .leftPad).isEmpty)
        XCTAssertEqual(arbiter.process([up], from: .rightPad), [up])
    }

    func testTapCannotInterruptHeldBinding() throws {
        let key = try KeyCatalog.resolve("return")
        var arbiter = OutputArbiter()
        _ = arbiter.process([.key(key, isPressed: true)], from: .leftPad)

        XCTAssertTrue(arbiter.process([
            .key(key, isPressed: true),
            .key(key, isPressed: false),
        ], from: .rightPad).isEmpty)
        XCTAssertEqual(arbiter.process([.key(key, isPressed: false)], from: .leftPad), [
            .key(key, isPressed: false),
        ])
    }

    func testCrossingZonesWithSameBindingDoesNotFlicker() throws {
        let key = try KeyCatalog.resolve("w")
        var arbiter = OutputArbiter()
        _ = arbiter.process([.key(key, isPressed: true)], from: .leftPad)

        XCTAssertTrue(arbiter.process([
            .key(key, isPressed: false),
            .key(key, isPressed: true),
        ], from: .leftPad).isEmpty)
        XCTAssertEqual(arbiter.process([.key(key, isPressed: false)], from: .leftPad), [
            .key(key, isPressed: false),
        ])
    }

    func testGlobalReleaseIsIdempotent() throws {
        let key = try KeyCatalog.resolve("a")
        var arbiter = OutputArbiter()
        _ = arbiter.process([.key(key, isPressed: true)], from: .leftPad)
        _ = arbiter.process([.mouseButton(.right, isPressed: true)], from: .rightPad)

        let releases = arbiter.releaseAll()
        XCTAssertEqual(releases.count, 2)
        XCTAssertTrue(releases.contains(.key(key, isPressed: false)))
        XCTAssertTrue(releases.contains(.mouseButton(.right, isPressed: false)))
        XCTAssertTrue(arbiter.releaseAll().isEmpty)
    }

    func testSameFrameHandoffAcrossSourcesPreservesContinuityAliasesDragAndReleaseBeforePress() throws {
        let space = try KeyCatalog.resolve("space")
        let namedReturn = try KeyCatalog.resolve("return")
        let codedReturn = try KeyCatalog.resolve("code:36")
        let wKey = try KeyCatalog.resolve("w")
        let dKey = try KeyCatalog.resolve("d")

        // Pad -> Rear and Rear -> Pad handoff produce zero intermediate edges.
        for (first, second): (OutputSource, OutputSource) in [(.leftPad, .rearL4), (.rearL4, .leftPad)] {
            var arbiter = OutputArbiter()
            XCTAssertEqual(
                arbiter.processFrame([(first, [.key(space, isPressed: true)])]),
                [.key(space, isPressed: true)]
            )
            XCTAssertEqual(
                arbiter.processFrame([
                    (.leftPad, [.key(space, isPressed: first != .leftPad)]),
                    (.rearL4, [.key(space, isPressed: first == .leftPad)]),
                ]),
                []
            )
            XCTAssertEqual(
                arbiter.processFrame([(second, [.key(space, isPressed: false)])]),
                [.key(space, isPressed: false)]
            )
        }

        // Key-code aliases handed off in one frame emit no flicker.
        do {
            var arbiter = OutputArbiter()
            XCTAssertEqual(
                arbiter.processFrame([(.leftPad, [.key(namedReturn, isPressed: true)])]),
                [.key(namedReturn, isPressed: true)]
            )
            XCTAssertEqual(
                arbiter.processFrame([
                    (.leftPad, [.key(namedReturn, isPressed: false)]),
                    (.rearL4, [.key(codedReturn, isPressed: true)]),
                ]),
                []
            )
            XCTAssertEqual(
                arbiter.processFrame([(.rearL4, [.key(codedReturn, isPressed: false)])]),
                [.key(codedReturn, isPressed: false)]
            )
        }

        // Different bindings still emit release before press, and mouse-left handoff keeps motion continuous.
        do {
            var arbiter = OutputArbiter()
            _ = arbiter.processFrame([
                (.leftPad, [.key(wKey, isPressed: true)]),
                (.rightPad, [.mouseButton(.left, isPressed: true)]),
            ])
            let emitted = arbiter.processFrame([
                (.leftPad, [.key(wKey, isPressed: false)]),
                (.rightPad, [.mouseButton(.left, isPressed: false)]),
                (.rearL4, [.key(dKey, isPressed: true)]),
                (.rightGrip, [.mouseButton(.left, isPressed: true)]),
                (.gyro, [.mouseMove(dx: 3, dy: -2)]),
            ])
            XCTAssertEqual(emitted, [
                .key(wKey, isPressed: false),
                .key(dKey, isPressed: true),
                .mouseMove(dx: 3, dy: -2),
            ])
        }

        // Real taps emit when unheld, and are suppressed when another source holds or takes over the key.
        do {
            var arbiter = OutputArbiter()
            XCTAssertEqual(
                arbiter.processFrame([
                    (.leftPad, [.key(space, isPressed: true), .key(space, isPressed: false)]),
                ]),
                [.key(space, isPressed: true), .key(space, isPressed: false)]
            )
            XCTAssertEqual(
                arbiter.processFrame([
                    (.leftPad, [.key(space, isPressed: true), .key(space, isPressed: false)]),
                    (.rearL4, [.key(space, isPressed: true)]),
                ]),
                [.key(space, isPressed: true)]
            )
        }

        // Continuous motion keeps its exact order relative to button releases and taps.
        do {
            var arbiter = OutputArbiter()
            _ = arbiter.processFrame([(.rightGrip, [.mouseButton(.left, isPressed: true)])])
            XCTAssertEqual(
                arbiter.processFrame([
                    (.leftPad, [.mouseMove(dx: 8, dy: -4)]),
                    (.rightGrip, [.mouseButton(.left, isPressed: false)]),
                ]),
                [
                    .mouseMove(dx: 8, dy: -4),
                    .mouseButton(.left, isPressed: false),
                ]
            )
            XCTAssertEqual(
                arbiter.processFrame([
                    (.leftPad, [.mouseMove(dx: 5, dy: 2)]),
                    (.rightPad, [.mouseButton(.left, isPressed: true), .mouseButton(.left, isPressed: false)]),
                ]),
                [
                    .mouseMove(dx: 5, dy: 2),
                    .mouseButton(.left, isPressed: true),
                    .mouseButton(.left, isPressed: false),
                ]
            )
        }

        // When multiple existing owners release the same button in one frame, the release
        // is emitted at the last owner's position so intervening pointer motion still drags.
        do {
            var arbiter = OutputArbiter()
            _ = arbiter.processFrame([
                (.leftPad, [.mouseButton(.left, isPressed: true)]),
                (.rightGrip, [.mouseButton(.left, isPressed: true)]),
            ])
            XCTAssertEqual(
                arbiter.processFrame([
                    (.leftPad, [.mouseButton(.left, isPressed: false)]),
                    (.rightPad, [.mouseMove(dx: 6, dy: -3)]),
                    (.rightGrip, [.mouseButton(.left, isPressed: false)]),
                ]),
                [
                    .mouseMove(dx: 6, dy: -3),
                    .mouseButton(.left, isPressed: false),
                ]
            )
        }

        // A tap after the final owner releases still emits, while a tap before the final
        // owner releases or during a same-frame handoff remains suppressed.
        do {
            var arbiter = OutputArbiter()
            _ = arbiter.processFrame([(.leftPad, [.mouseButton(.left, isPressed: true)])])
            XCTAssertEqual(
                arbiter.processFrame([
                    (.leftPad, [.mouseButton(.left, isPressed: false)]),
                    (.rightPad, [.mouseButton(.left, isPressed: true), .mouseButton(.left, isPressed: false)]),
                ]),
                [
                    .mouseButton(.left, isPressed: false),
                    .mouseButton(.left, isPressed: true),
                    .mouseButton(.left, isPressed: false),
                ]
            )

            _ = arbiter.processFrame([
                (.leftPad, [.mouseButton(.left, isPressed: true)]),
                (.rightGrip, [.mouseButton(.left, isPressed: true)]),
            ])
            XCTAssertEqual(
                arbiter.processFrame([
                    (.leftPad, [.mouseButton(.left, isPressed: false)]),
                    (.rightPad, [.mouseButton(.left, isPressed: true), .mouseButton(.left, isPressed: false)]),
                    (.rightGrip, [.mouseButton(.left, isPressed: false)]),
                ]),
                [.mouseButton(.left, isPressed: false)]
            )

            _ = arbiter.processFrame([(.leftPad, [.mouseButton(.left, isPressed: true)])])
            XCTAssertEqual(
                arbiter.processFrame([
                    (.leftPad, [.mouseButton(.left, isPressed: false)]),
                    (.rightPad, [.mouseButton(.left, isPressed: true), .mouseButton(.left, isPressed: false)]),
                    (.rightGrip, [.mouseButton(.left, isPressed: true)]),
                ]),
                []
            )
        }
    }
}
