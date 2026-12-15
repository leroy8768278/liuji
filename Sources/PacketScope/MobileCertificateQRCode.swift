import CoreImage.CIFilterBuiltins
import SwiftUI

struct MobileCertificateQRCode: View {
    let url: URL
    @Environment(\.displayScale) private var displayScale
    @State private var image: CGImage?

    private static let side: CGFloat = 172
    private static let context = CIContext()

    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: displayScale)
                    .interpolation(.none)
                    .accessibilityElement()
                    .accessibilityLabel("手机安装证书二维码，可用手机相机扫描或复制下载链接")
            } else {
                Label("二维码生成失败，请复制下载链接", systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.black)
                    .padding(12)
            }
        }
        .frame(width: Self.side, height: Self.side)
        .background(.white)
        .onChange(of: url, initial: true) { image = Self.render(url: url, displayScale: displayScale) }
        .onChange(of: displayScale) { image = Self.render(url: url, displayScale: displayScale) }
    }

    static func render(url: URL, displayScale: CGFloat) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(url.absoluteString.utf8)
        filter.correctionLevel = "M"
        guard let matrix = filter.outputImage else { return nil }

        // Use whole screen pixels per module and leave a four-module quiet zone on each side.
        let pixels = (side * displayScale).rounded()
        let scale = floor(pixels / (matrix.extent.width + 8))
        guard scale >= 1 else { return nil }
        let inset = floor((pixels - matrix.extent.width * scale) / 2)
        let transform = CGAffineTransform(translationX: inset, y: inset).scaledBy(x: scale, y: scale)
        let code = matrix.samplingNearest().transformed(by: transform)
        let bounds = CGRect(x: 0, y: 0, width: pixels, height: pixels)
        return context.createCGImage(code.composited(over: CIImage(color: .white)), from: bounds)
    }
}
