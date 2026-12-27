import PDFKit
import UIKit
import XCTest

/// Builds real PDF files.
enum PDFFixtures {
    static let portrait = CGSize(width: 300, height: 400)
    static let spread = CGSize(width: 600, height: 400)

    /// Every page is transparent except for a square in `color` that covers the upper left quarter of its width.
    static func document(
        _ sizes: [CGSize] = [portrait, portrait],
        title: String? = nil,
        author: String? = nil,
        color: UIColor = .red,
    ) -> Data {
        let format = UIGraphicsPDFRendererFormat()
        var info: [String: Any] = [:]
        info[kCGPDFContextTitle as String] = title
        info[kCGPDFContextAuthor as String] = author
        format.documentInfo = info
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: sizes.first ?? portrait), format: format)
        return renderer.pdfData { context in
            for size in sizes {
                context.beginPage(withBounds: CGRect(origin: .zero, size: size), pageInfo: [:])
                color.setFill()
                context.cgContext.fill(CGRect(x: 0, y: 0, width: size.width / 4, height: size.width / 4))
            }
        }
    }

    /// `data` after `edit` changed it through PDFKit.
    static func edited(
        _ data: Data,
        options: [PDFDocumentWriteOption: Any] = [:],
        _ edit: (PDFDocument) throws -> Void = { _ in },
    ) throws -> Data {
        let document = try XCTUnwrap(PDFDocument(data: data))
        try edit(document)
        return try XCTUnwrap(document.dataRepresentation(options: options))
    }

    /// One empty page; `catalog` is added to the document catalog.
    static func raw(catalog: String) -> Data {
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R \(catalog) >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] >>",
        ]
        var text = "%PDF-1.4\n"
        var offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(text.utf8.count)
            text += "\(index + 1) 0 obj\n\(object)\nendobj\n"
        }
        let start = text.utf8.count
        text += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        text += offsets.map { String(format: "%010d 00000 n \n", $0) }.joined()
        text += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(start)\n%%EOF\n"
        return Data(text.utf8)
    }
}

extension UIImage {
    /// RGB of the pixel at a relative position, measured from the upper left corner.
    func color(atX x: CGFloat, y: CGFloat) throws -> [Int] {
        let image = try XCTUnwrap(cgImage)
        var pixel = [UInt8](repeating: 0, count: 4)
        try pixel.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(
                data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
            ))
            let (width, height) = (CGFloat(image.width), CGFloat(image.height))
            context.draw(image, in: CGRect(
                x: -(x * width).rounded(.down), y: -((1 - y) * height).rounded(.down), width: width, height: height,
            ))
        }
        return pixel.prefix(3).map(Int.init)
    }
}
