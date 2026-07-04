import Foundation
import NaturalLanguage

/// Turns text into a fixed-length vector using Apple's on-device sentence embedding.
/// 100% local, no model download, runs on the Neural Engine on Apple Silicon.
///
/// This is what lets "mindmaps" find a diagram of connected nodes even when the word
/// "mindmap" never appears in the OCR text.
public final class Embedder {

    private let embedding: NLEmbedding?

    public init(language: NLLanguage = .english) {
        // Sentence embeddings capture meaning of short passages, which is what OCR text is.
        self.embedding = NLEmbedding.sentenceEmbedding(for: language)
    }

    /// Whether an embedding model is actually available on this machine.
    public var isAvailable: Bool { embedding != nil }

    public var dimension: Int { embedding?.dimension ?? 0 }

    /// Embed a passage. Long OCR text is truncated to a representative prefix so the
    /// vector reflects the dominant content and stays cheap to compute.
    public func vector(for text: String) -> [Float]? {
        guard let embedding else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let capped = String(trimmed.prefix(1000))
        guard let vec = embedding.vector(for: capped) else { return nil }
        return vec.map { Float($0) }
    }

    /// Cosine similarity in [-1, 1]. Higher means more semantically related.
    public static func cosine(_ a: [Float], _ b: [Float]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var dot: Double = 0, na: Double = 0, nb: Double = 0
        for i in 0..<a.count {
            dot += Double(a[i]) * Double(b[i])
            na += Double(a[i]) * Double(a[i])
            nb += Double(b[i]) * Double(b[i])
        }
        guard na > 0, nb > 0 else { return 0 }
        return dot / (na.squareRoot() * nb.squareRoot())
    }
}
