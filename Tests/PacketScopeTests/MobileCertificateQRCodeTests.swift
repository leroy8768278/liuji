import CoreImage
import XCTest
@testable import PacketScope

final class MobileCertificateQRCodeTests: XCTestCase {
    @MainActor
    func testCertificateLinksScanAtStandardAndRetinaScale() throws {
        let detector = try XCTUnwrap(CIDetector(ofType: CIDetectorTypeQRCode, context: nil,
                                                options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]))
        let base = "http://192.168.100.123:51888/.well-known/liuji-ca/01234567-89ab-cdef-0123-456789abcdef/"
        for filename in ["Liuji-CA.mobileconfig", "Liuji-CA.crt"] {
            let url = try XCTUnwrap(URL(string: base + filename))
            for scale: CGFloat in [1, 2] {
                let image = try XCTUnwrap(MobileCertificateQRCode.render(url: url, displayScale: scale))
                XCTAssertEqual(image.width, Int(172 * scale))
                XCTAssertEqual(image.height, image.width)
                let codes = detector.features(in: CIImage(cgImage: image)).compactMap { $0 as? CIQRCodeFeature }
                XCTAssertEqual(codes.compactMap(\.messageString), [url.absoluteString])
            }
        }
    }
}
