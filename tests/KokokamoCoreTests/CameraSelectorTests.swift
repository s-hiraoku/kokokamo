import AVFoundation
import Foundation
import XCTest
@testable import KokokamoCore

final class CameraSelectorTests: XCTestCase {
    private let builtIn = CameraDeviceInfo(
        id: CameraIdentifier(uniqueID: "builtin-facetime"),
        localizedName: "FaceTime HD Camera",
        isBuiltIn: true
    )
    private let usbA = CameraDeviceInfo(
        id: CameraIdentifier(uniqueID: "usb-cam-a"),
        localizedName: "USB Webcam A",
        isBuiltIn: false
    )
    private let usbB = CameraDeviceInfo(
        id: CameraIdentifier(uniqueID: "usb-cam-b"),
        localizedName: "USB Webcam B",
        isBuiltIn: false
    )

    func testDefaultsToBuiltInCameraEvenWhenListedAfterExternal() {
        let result = CameraSelector.select(from: [usbA, builtIn, usbB])

        XCTAssertEqual(result.selected, builtIn)
        XCTAssertFalse(result.usedFallback)
        XCTAssertFalse(result.preferredCameraUnavailable)
    }

    func testFallsBackToFirstExternalCameraWhenBuiltInUnavailable() {
        let result = CameraSelector.select(from: [usbA, usbB])

        XCTAssertEqual(result.selected, usbA)
        XCTAssertTrue(result.usedFallback)
        XCTAssertFalse(result.preferredCameraUnavailable)
    }

    func testRespectsPreferredCameraWhenConnected() {
        let result = CameraSelector.select(
            from: [builtIn, usbA, usbB],
            preferredID: usbB.id
        )

        XCTAssertEqual(result.selected, usbB)
        XCTAssertFalse(result.usedFallback)
        XCTAssertFalse(result.preferredCameraUnavailable)
    }

    func testFallsBackWhenPreferredCameraDisconnected() {
        let result = CameraSelector.select(
            from: [usbA, builtIn],
            preferredID: usbB.id
        )

        XCTAssertEqual(result.selected, builtIn)
        XCTAssertTrue(result.usedFallback)
        XCTAssertTrue(result.preferredCameraUnavailable)
    }

    func testIgnoresDisconnectedDevicesAndHandlesNoCamera() {
        let disconnectedBuiltIn = CameraDeviceInfo(
            id: builtIn.id,
            localizedName: builtIn.localizedName,
            isBuiltIn: true,
            isConnected: false
        )

        let fallbackResult = CameraSelector.select(from: [disconnectedBuiltIn, usbA])
        XCTAssertEqual(fallbackResult.selected, usbA)
        XCTAssertTrue(fallbackResult.usedFallback)

        let emptyResult = CameraSelector.select(from: [disconnectedBuiltIn])
        XCTAssertNil(emptyResult.selected)
        XCTAssertFalse(emptyResult.usedFallback)
    }

    func testDiffReportsAddedAndRemovedCameras() {
        let event = CameraSelector.diff(
            previous: [builtIn, usbA],
            current: [builtIn, usbB],
            selected: builtIn
        )

        XCTAssertEqual(event.devices, [builtIn, usbB])
        XCTAssertEqual(event.selected, builtIn)
        XCTAssertEqual(event.added, [usbB])
        XCTAssertEqual(event.removed, [usbA])
    }

    func testAVFoundationCameraDiscoveryNotifiesOnConnectAndDisconnect() {
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func increment() {
                lock.lock()
                value += 1
                lock.unlock()
            }
            var count: Int {
                lock.lock()
                defer { lock.unlock() }
                return value
            }
        }

        let center = NotificationCenter()
        let discovery = AVFoundationCameraDiscovery(notificationCenter: center)
        let counter = Counter()

        discovery.startObservingChanges { _ in
            counter.increment()
        }

        center.post(name: AVCaptureDevice.wasConnectedNotification, object: nil)
        center.post(name: AVCaptureDevice.wasDisconnectedNotification, object: nil)
        XCTAssertEqual(counter.count, 2)

        discovery.stopObservingChanges()
        center.post(name: AVCaptureDevice.wasConnectedNotification, object: nil)
        XCTAssertEqual(counter.count, 2)
    }
}
