/// カメラの永続識別子（`AVCaptureDevice.uniqueID`）。
public struct CameraIdentifier: Hashable, Codable, Sendable {
    public let uniqueID: String

    public init(uniqueID: String) {
        self.uniqueID = uniqueID
    }
}
