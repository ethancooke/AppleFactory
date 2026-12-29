import Testing

@testable import __MODULE__Core

@Suite("QuickScratchpadModel")
struct QuickScratchpadModelTests {

    @Test("Empty text reports zero metrics")
    func emptyMetrics() {
        let metrics = QuickScratchpadModel.metrics(for: "")
        #expect(metrics == .empty)
        #expect(metrics.isEmpty)
    }

    @Test("Whitespace-only text reports characters and lines with zero words")
    func whitespaceMetrics() {
        let metrics = QuickScratchpadModel.metrics(for: "   \n\t  ")
        #expect(!metrics.isEmpty)
        #expect(metrics.characterCount == 7)
        #expect(metrics.nonWhitespaceCharacterCount == 0)
        #expect(metrics.wordCount == 0)
        #expect(metrics.lineCount == 2)
    }

    @Test("Counts Unicode words, characters, and mixed line endings accurately")
    func unicodeAndLineEndings() {
        let input = "Café naïve\r\nsecond line, with punctuation!"
        let metrics = QuickScratchpadModel.metrics(for: input)
        #expect(metrics.wordCount == 6)
        #expect(metrics.lineCount == 2)
        #expect(metrics.characterCount == input.count)
        #expect(metrics.nonWhitespaceCharacterCount < metrics.characterCount)
    }

    @Test("Trim whitespace normalizes spaces per line and outer blank lines")
    func trimWhitespaceTransform() {
        let input = "\n  hello   \t world  \n   second   line \n\n"
        let trimmed = QuickScratchpadModel.apply(.trimWhitespace, to: input)
        #expect(trimmed == "hello world\nsecond line")
    }

    @Test("Uppercase and lowercase transforms preserve Unicode characters")
    func caseTransforms() {
        #expect(QuickScratchpadModel.apply(.uppercase, to: "Atelier Café") == "ATELIER CAFÉ")
        #expect(QuickScratchpadModel.apply(.lowercase, to: "ATELIER CAFÉ") == "atelier café")
    }

    @Test("Clamp enforces maximum character count cleanly")
    func clampEnforcesLimit() {
        let under = QuickScratchpadModel.clamp("hello", maxCharacters: 10)
        #expect(under.text == "hello")
        #expect(!under.wasTruncated)

        let exact = QuickScratchpadModel.clamp("hello", maxCharacters: 5)
        #expect(exact.text == "hello")
        #expect(!exact.wasTruncated)

        let over = QuickScratchpadModel.clamp("hello world", maxCharacters: 5)
        #expect(over.text == "hello")
        #expect(over.wasTruncated)
    }

    @Test("Status title reflects label style and non-empty word count")
    func statusTitleFormatting() {
        let empty = QuickScratchpadMetrics.empty
        let twoWords = QuickScratchpadModel.metrics(for: "two words")

        #expect(QuickScratchpadModel.statusTitle(for: empty, style: .iconOnly) == nil)
        #expect(QuickScratchpadModel.statusTitle(for: twoWords, style: .iconOnly) == nil)
        #expect(QuickScratchpadModel.statusTitle(for: empty, style: .iconAndWordCount) == nil)
        #expect(QuickScratchpadModel.statusTitle(for: twoWords, style: .iconAndWordCount) == "2")
    }
}
