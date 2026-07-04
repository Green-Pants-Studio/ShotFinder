import Foundation
import Vision
import CoreImage
import ImageIO

/// Analyzes a single image file: OCR text, dimensions, dominant colors, and coarse UI signals.
///
/// Everything here operates on one image at a time and releases it immediately.
/// That is the whole point: memory stays flat whether the library is 300 images or 85,000,
/// which is exactly where the lightweight competitors fall over.
enum ImageAnalyzer: FileAnalyzer {

    static let handledExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "tiff", "gif", "bmp"]

    /// Run OCR and color analysis on the file at `url`. Returns nil if the file
    /// cannot be read as an image (e.g. a stray .mov or .zip in the folder).
    static func analyze(url: URL) -> AnalyzedImage? {
        autoreleasepool {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
            else {
                return nil
            }

            let width = cgImage.width
            let height = cgImage.height
            let ocrText = recognizeText(in: cgImage)
            let (palette, signals) = analyzeColors(in: cgImage)

            return AnalyzedImage(
                ocrText: ocrText,
                width: width,
                height: height,
                palette: palette,
                signals: signals
            )
        }
    }

    // MARK: - OCR

    private static func recognizeText(in cgImage: CGImage) -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        // Screenshots are full of tiny UI text; do not let Vision skip small strings.
        request.minimumTextHeight = 0.0

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return ""
        }

        guard let observations = request.results else { return "" }
        var lines: [String] = []
        lines.reserveCapacity(observations.count)
        for observation in observations {
            if let candidate = observation.topCandidates(1).first {
                lines.append(candidate.string)
            }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Color + UI signal analysis

    /// Returns a small dominant-color palette (hex strings) and coarse UI signals.
    private static func analyzeColors(in cgImage: CGImage) -> (palette: [String], signals: [String]) {
        // Downscale to a tiny thumbnail and bucket colors. Cheap and stable.
        let sampleSize = 32
        guard let pixels = downsampledRGBA(cgImage, to: sampleSize) else {
            return ([], [])
        }

        var buckets: [UInt32: Int] = [:]
        var totalLuminance = 0.0
        var count = 0

        var i = 0
        while i + 3 < pixels.count {
            let r = pixels[i], g = pixels[i + 1], b = pixels[i + 2]
            // Quantize to 5 bits per channel so near-identical colors merge.
            let key = (UInt32(r >> 3) << 10) | (UInt32(g >> 3) << 5) | UInt32(b >> 3)
            buckets[key, default: 0] += 1
            totalLuminance += (0.2126 * Double(r) + 0.7152 * Double(g) + 0.0722 * Double(b)) / 255.0
            count += 1
            i += 4
        }

        let palette: [String] = buckets
            .sorted { $0.value > $1.value }
            .prefix(6)
            .map { entry in
                let r = UInt8((entry.key >> 10 & 0x1F) << 3)
                let g = UInt8((entry.key >> 5 & 0x1F) << 3)
                let b = UInt8((entry.key & 0x1F) << 3)
                return String(format: "#%02X%02X%02X", r, g, b)
            }

        var signals: [String] = []
        if count > 0 {
            let avgLuminance = totalLuminance / Double(count)
            signals.append(avgLuminance >= 0.5 ? "light-ui" : "dark-ui")
        }
        return (palette, signals)
    }

    /// Draw the image into a small RGBA buffer we can read pixel bytes from.
    private static func downsampledRGBA(_ cgImage: CGImage, to size: Int) -> [UInt8]? {
        let bytesPerPixel = 4
        let bytesPerRow = size * bytesPerPixel
        var data = [UInt8](repeating: 0, count: size * size * bytesPerPixel)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue

        let drawn: Bool = data.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(
                data: raw.baseAddress,
                width: size,
                height: size,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) else {
                return false
            }
            ctx.interpolationQuality = .low
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: size, height: size))
            return true
        }
        return drawn ? data : nil
    }
}
