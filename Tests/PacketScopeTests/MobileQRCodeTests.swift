import CoreImage
import XCTest
@testable import PacketScope

final class MobileQRCodeTests: XCTestCase {
    @MainActor
    func testCertificateAndPairingLinksScanAtStandardAndRetinaScale() throws {
        let detector = try XCTUnwrap(CIDetector(ofType: CIDetectorTypeQRCode, context: nil,
                                                options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]))
        let base = "http://192.168.100.123:51888/.well-known/liuji-ca/01234567-89ab-cdef-0123-456789abcdef/"
        let wifi = MobileProxyInterface(name: "fixture", address: "192.168.100.123", prefixLength: 24)
        let session = try MobilePairingSession(interface: wifi, port: 51888)
        let links = [base + "Liuji-CA.mobileconfig", base + "Liuji-CA.crt", session.url.absoluteString]
        for link in links {
            let url = try XCTUnwrap(URL(string: link))
            for scale: CGFloat in [1, 2] {
                let image = try XCTUnwrap(MobileQRCode.render(url: url, displayScale: scale))
                XCTAssertEqual(image.width, Int(172 * scale))
                XCTAssertEqual(image.height, image.width)
                let codes = detector.features(in: CIImage(cgImage: image)).compactMap { $0 as? CIQRCodeFeature }
                XCTAssertEqual(codes.compactMap(\.messageString), [url.absoluteString])
            }
        }
    }
}
