import Foundation
import PDFKit
import Vision
import CoreGraphics

/// Extracts searchable text from a PDF. Digital PDFs carry a text layer that PDFKit reads
/// directly (fast and exact). Scanned PDFs have no text layer, so we fall back to rendering the
/// first few pages and OCRing them, which is slower but recovers the content.
///
/// PDFs are the single biggest content unlock in a Downloads folder: invoices, contracts,
/// statements, and saved articles all live here and are exactly what "find that thing from three
/// years ago" needs to reach.
public enum PDFAnalyzer: FileAnalyzer {

    public static let handledExtensions: Set<String> = ["pdf"]

    /// Cap the work per document so one giant PDF never stalls indexing. Most of a document's
    /// findable identity (title, sender, subject, key figures) is in the first pages anyway.
    private static let maxTextPages = 20
    private static let maxOCRPages = 5
    /// Below this many characters of embedded text, treat the PDF as scanned and OCR it.
    private static let scannedThreshold = 40

    public static func analyze(url: URL) -> AnalyzedImage? {
        autoreleasepool {
            guard let doc = PDFDocument(url: url), doc.pageCount > 0 else { return nil }

            let text = embeddedText(doc)
            let finalText = text.count >= scannedThreshold ? text : ocrText(doc)

            // A PDF has no meaningful color palette or light/dark UI; tag it so the file-type
            // filter and any per-kind display can distinguish it, and record page dimensions.
            let firstPageSize = doc.page(at: 0)?.bounds(for: .mediaBox).size ?? .zero
            return AnalyzedImage(
                ocrText: finalText,
                width: Int(firstPageSize.width),
                height: Int(firstPageSize.height),
                palette: [],
                signals: ["pdf"]
            )
        }
    }

    /// Concatenate the embedded text layer of the first `maxTextPages` pages.
    private static func embeddedText(_ doc: PDFDocument) -> String {
        var parts: [String] = []
        let pages = min(doc.pageCount, maxTextPages)
        for i in 0..<pages {
            if let page = doc.page(at: i), let s = page.string, !s.isEmpty {
                parts.append(s)
            }
        }
        return parts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Render the first few pages and OCR them, for scanned PDFs with no text layer.
    private static func ocrText(_ doc: PDFDocument) -> String {
        var lines: [String] = []
        let pages = min(doc.pageCount, maxOCRPages)
        for i in 0..<pages {
            autoreleasepool {
                guard let page = doc.page(at: i), let cg = render(page) else { return }
                lines.append(recognize(in: cg))
            }
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Rasterize a PDF page to a CGImage at a resolution high enough for OCR but not wasteful.
    private static func render(_ page: PDFPage) -> CGImage? {
        let bounds = page.bounds(for: .mediaBox)
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        // ~2x for legible small text without exploding memory.
        let scale: CGFloat = 2
        let width = Int(bounds.width * scale)
        let height = Int(bounds.height * scale)
        guard width > 0, height > 0,
              let ctx = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }

        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.scaleBy(x: scale, y: scale)
        page.draw(with: .mediaBox, to: ctx)
        return ctx.makeImage()
    }

    private static func recognize(in cgImage: CGImage) -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        guard (try? handler.perform([request])) != nil, let obs = request.results else { return "" }
        return obs.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }
}
