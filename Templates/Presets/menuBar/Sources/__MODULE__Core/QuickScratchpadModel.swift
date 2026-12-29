import Foundation

public struct QuickScratchpadMetrics: Sendable, Equatable {
    public let characterCount: Int
    public let nonWhitespaceCharacterCount: Int
    public let wordCount: Int
    public let lineCount: Int

    public init(
        characterCount: Int,
        nonWhitespaceCharacterCount: Int,
        wordCount: Int,
        lineCount: Int
    ) {
        self.characterCount = characterCount
        self.nonWhitespaceCharacterCount = nonWhitespaceCharacterCount
        self.wordCount = wordCount
        self.lineCount = lineCount
    }

    public var isEmpty: Bool {
        characterCount == 0
    }

    public static let empty = QuickScratchpadMetrics(
        characterCount: 0,
        nonWhitespaceCharacterCount: 0,
        wordCount: 0,
        lineCount: 0
    )
}

public enum ScratchpadTransform: String, CaseIterable, Sendable, Equatable {
    case trimWhitespace
    case uppercase
    case lowercase
}

public enum MenuBarStatusLabelStyle: String, CaseIterable, Sendable, Equatable {
    case iconOnly
    case iconAndWordCount
}

public enum QuickScratchpadModel {
    public static let maxCharacterCount = 50_000

    public static func metrics(for text: String) -> QuickScratchpadMetrics {
        guard !text.isEmpty else {
            return .empty
        }

        let characterCount = text.count
        var nonWhitespaceCount = 0
        for character in text where !character.isWhitespace {
            nonWhitespaceCount += 1
        }

        var wordCount = 0
        text.enumerateSubstrings(
            in: text.startIndex..<text.endIndex,
            options: [.byWords, .substringNotRequired]
        ) { _, _, _, _ in
            wordCount += 1
        }

        let lineCount = text.split(
            omittingEmptySubsequences: false,
            whereSeparator: \.isNewline
        ).count

        return QuickScratchpadMetrics(
            characterCount: characterCount,
            nonWhitespaceCharacterCount: nonWhitespaceCount,
            wordCount: wordCount,
            lineCount: lineCount
        )
    }

    public static func clamp(
        _ text: String,
        maxCharacters: Int = maxCharacterCount
    ) -> (text: String, wasTruncated: Bool) {
        let limit = max(0, maxCharacters)
        guard text.count > limit else {
            return (text, false)
        }
        return (String(text.prefix(limit)), true)
    }

    public static func apply(_ transform: ScratchpadTransform, to text: String) -> String {
        switch transform {
        case .trimWhitespace:
            let lines = text.split(
                omittingEmptySubsequences: false,
                whereSeparator: \.isNewline
            ).map { line -> String in
                let collapsed = line
                    .split(whereSeparator: { $0 == " " || $0 == "\t" })
                    .joined(separator: " ")
                return collapsed.trimmingCharacters(in: .whitespaces)
            }
            return lines
                .joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        case .uppercase:
            return text.uppercased()
        case .lowercase:
            return text.lowercased()
        }
    }

    public static func statusTitle(
        for metrics: QuickScratchpadMetrics,
        style: MenuBarStatusLabelStyle
    ) -> String? {
        switch style {
        case .iconOnly:
            return nil
        case .iconAndWordCount:
            return metrics.wordCount > 0 ? "\(metrics.wordCount)" : nil
        }
    }
}
