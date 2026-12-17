import XCTest
@testable import CmdsCore

final class DevicePointerTests: XCTestCase {
    let size = CGSize(width: 1080, height: 2400)

    func testSmallMovementIsATapAtTheStart() {
        XCTAssertEqual(DevicePointer.gesture(start: CGPoint(x: 100.7, y: 200.2), end: CGPoint(x: 140, y: 230), seconds: 0.1,
                                             size: size, screenDistance: 3), .tap(x: 100, y: 200))
    }

    func testDragIsASwipeWithItsDuration() {
        XCTAssertEqual(DevicePointer.gesture(start: CGPoint(x: 500, y: 2000), end: CGPoint(x: 500, y: 400), seconds: 0.35,
                                             size: size, screenDistance: 200),
                       .swipe(x1: 500, y1: 2000, x2: 500, y2: 400, milliseconds: 350))
    }

    func testEndOutsideIsPulledToTheEdgeAndDurationIsBounded() {
        XCTAssertEqual(DevicePointer.gesture(start: CGPoint(x: 10, y: 10), end: CGPoint(x: -50, y: 5000), seconds: 0.001,
                                             size: size, screenDistance: 90),
                       .swipe(x1: 10, y1: 10, x2: 0, y2: 2399, milliseconds: 50))
        XCTAssertEqual(DevicePointer.gesture(start: CGPoint(x: 10, y: 10), end: CGPoint(x: 20, y: 500), seconds: 60,
                                             size: size, screenDistance: 90),
                       .swipe(x1: 10, y1: 10, x2: 20, y2: 500, milliseconds: AndroidInput.maxSwipeMilliseconds))
    }

    func testPressOutsideThePictureIsNothing() {
        XCTAssertNil(DevicePointer.gesture(start: CGPoint(x: -1, y: 10), end: .zero, seconds: 0.1, size: size, screenDistance: 0))
        XCTAssertNil(DevicePointer.gesture(start: CGPoint(x: 1080, y: 10), end: .zero, seconds: 0.1, size: size, screenDistance: 0))
        XCTAssertNil(DevicePointer.gesture(start: .zero, end: .zero, seconds: 0.1, size: .zero, screenDistance: 0))
    }
}
