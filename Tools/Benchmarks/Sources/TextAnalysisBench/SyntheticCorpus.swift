import Foundation

struct SyntheticWorkload: Sendable {
    let name: String
    let targetCharacters: Int
    let text: String
}

enum SyntheticCorpus {
    private static let paragraphs: [String] = [
        "Local text inspection keeps drafts private on Apple Silicon hardware. Writers review word counts, reading time, and repeated words offline without touching network sockets or background sync daemons.",
        "Careful editing removes repetition across technical notes, design docs, and Café meeting summaries. Contractions like don't, isn't, and won't stay intact while punctuation—dashes, quotes, and semicolons—separates clauses cleanly.",
        "Swift 6 strict concurrency moves tokenization off the main actor using explicit @concurrent boundaries. Cooperative cancellation checks every 256 words so closing a window or starting a fresher pass stops stale work promptly.",
        "Multilingual passages mix ASCII prose with accented terms such as résumé, naïve, and façade alongside 日本語メモ entries so Unicode word boundaries and case folding remain deterministic on every macOS locale.",
        "Predictable memory bounds matter when users paste long chapters near the 200,000-character limit. Single-pass character counting, bounded repeated-word output, and lazy initialization avoid idle CPU or unbounded caches.",
    ]

    static func standardWorkloads() -> [SyntheticWorkload] {
        [
            generate(name: "small-1k", targetCharacters: 1_000),
            generate(name: "medium-25k", targetCharacters: 25_000),
            generate(name: "large-150k", targetCharacters: 150_000),
        ]
    }

    static func generate(name: String, targetCharacters: Int) -> SyntheticWorkload {
        var buffer = ""
        buffer.reserveCapacity(targetCharacters + 512)

        var sectionIndex = 1
        while buffer.count < targetCharacters {
            let paragraph = paragraphs[(sectionIndex - 1) % paragraphs.count]
            let block = "Section \(sectionIndex): \(paragraph)\n\n"
            buffer.append(block)
            sectionIndex += 1
        }

        if buffer.count > targetCharacters {
            let cutoff = buffer.index(buffer.startIndex, offsetBy: targetCharacters)
            buffer = String(buffer[..<cutoff])
        }

        return SyntheticWorkload(
            name: name,
            targetCharacters: targetCharacters,
            text: buffer
        )
    }
}
