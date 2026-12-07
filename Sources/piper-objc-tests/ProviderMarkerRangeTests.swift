import Foundation
import Testing
@testable import piper_objc
@testable import piper_utils

@Suite("Provider marker source ranges")
struct ProviderMarkerRangeTests {
    static let reported = "In some respects, it feels like Motorola's design process was simply to take every fancy component it could get its hands on and shove it in the Signature 27."
    static let control = "The phone features a big 6.8-inch Extreme AMOLED Duo display, which is based on the same tandem OLED tech Apple used in the new ProLED MacBook Pro. Unsurprisingly, it looks awesome."

    private func wordMarkers(_ xml: String, aligned: Bool) throws -> [PiperSpeechMarker] {
        var nodes: [SSMLNode] = []
        SSMLParser().parse(ssml: xml) { nodes.append($0) }
        let groups = aligned ? PiperAlignmentParser.group(phonemes: [97, 0, 98, 0], ids: [5, 6], alignments: [8, 16]) : []
        var result: [PiperSpeechMarker] = []
        var startByte = 12
        for node in nodes {
            var cursor = 0
            for sentence in PiperSentencesExtractor.extract(from: node.text) {
                let source = try #require(node.locateChunk(sentence, from: &cursor))
                let markers = PiperSpeechMarker.markers(for: sentence, source: source, startByteOffset: startByte,
                                                       totalBytes: 1024, groups: groups)
                let local = NSRange(location: 0, length: sentence.utf16.count)
                let timing = aligned
                    ? PiperSpeechMarker.generateMarkersWithAlignment(for: sentence, sentenceNSRange: local,
                                                                     startByteOffset: startByte, groups: groups)
                    : PiperSpeechMarker.generateMarkers(for: sentence, sentenceNSRange: local,
                                                        startByteOffset: startByte, totalBytes: 1024)
                #expect(markers.map(\.byteOffset) == timing.map(\.byteOffset))
                #expect(markers.first?.range == source.sourceRange)
                result += markers.filter { $0.type == .word }
                startByte += 1024
            }
        }
        return result
    }

    static func checkRanges(_ markers: [PiperSpeechMarker], _ expected: [String], in xml: String,
                            after start: Int) throws {
        let raw = xml as NSString
        var end = start
        try #require(markers.count == expected.count)
        for (marker, word) in zip(markers, expected) {
            let range = raw.range(of: word, options: .literal, range: NSRange(location: end, length: raw.length - end))
            try #require(range.location != NSNotFound)
            #expect(marker.range == range)
            end = NSMaxRange(range)
        }
    }

    @Test(arguments: ["'", "&apos;", "&#39;", "&#x27;"], [true, false])
    func reportedSentence(apostrophe: String, aligned: Bool) throws {
        let escaped = Self.reported.replacingOccurrences(of: "'", with: apostrophe)
        for prefix in ["<speak>", "<speak><prosody rate=\"100%\">",
                       "<speak version=\"1.0\" xml:lang=\"en-US\"><prosody rate=\"100.0%\" volume=\"0dB\">"] {
            let xml = prefix + escaped + (prefix.hasSuffix("<speak>") ? "</speak>" : "</prosody></speak>")
            let words = escaped.split(separator: " ").map {
                aligned ? String($0).trimmingCharacters(in: CharacterSet(charactersIn: ",.")) : String($0)
            }
            try Self.checkRanges(wordMarkers(xml, aligned: aligned), words, in: xml, after: prefix.utf16.count)
        }
    }

    @Test(arguments: [true, false])
    func workingControl(aligned: Bool) throws {
        let xml = "<speak>" + Self.control + "</speak>"
        let markers = try wordMarkers(xml, aligned: aligned)
        var words = Self.control.split(separator: " ").map(String.init)
        // NaturalLanguage and the Linux fallback may split the decimal differently.
        if markers.count == words.count + 1, let i = words.firstIndex(of: "6.8-inch") {
            words.replaceSubrange(i...i, with: ["6.", "8-inch"])
        }
        if aligned { words = words.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ",.")) } }
        try Self.checkRanges(markers, words, in: xml, after: 7)
    }

    @Test(arguments: [true, false])
    func sourceSpellingAndWhitespace(aligned: Bool) throws {
        let prefix = "<?xml version='1.0'?>\n<speak hint='go > go'>"
        let xml = prefix + "👩🏽‍💻  Cafe\u{301} &#x1F642; go\r\n  go <prosody>R&amp;D</prosody> go</speak>"
        try Self.checkRanges(wordMarkers(xml, aligned: aligned),
                             ["👩🏽‍💻", "Cafe\u{301}", "&#x1F642;", "go", "go", "R&amp;D", "go"],
                             in: xml, after: prefix.utf16.count)
        var nodes: [SSMLNode] = []
        SSMLParser().parse(ssml: xml) { nodes.append($0) }
        let first = try #require(nodes.first)
        #expect(first.text.utf8.elementsEqual(first.text.precomposedStringWithCanonicalMapping.utf8))
    }

    @Test func commentsAndRepeatedText() throws {
        let prefix = "<speak hint='repeat'>"
        let xml = prefix + "re<!-- repeat > -->peat <voice>repeat</voice> <?test ignored?>repeat</speak>"
        let markers = try wordMarkers(xml, aligned: true)
        try Self.checkRanges(markers, ["re<!-- repeat > -->peat", "repeat", "repeat"], in: xml, after: prefix.utf16.count)
    }
    @Test func escapedCharactersAndEmptyElements() throws {
        let prefix = "<speak xml:lang='en-US'>"
        let words = ["e&#x301;", "&quot;quote&quot;", "&lt;x&gt;", "again", "again"]
        let xml = prefix + words[0] + " " + words[1] + " " + words[2]
                         + " <break/>" + words[3] + "<break time='2ms'/> " + words[4] + "</speak>"
        try Self.checkRanges(wordMarkers(xml, aligned: false), words, in: xml, after: prefix.utf16.count)
    }

    @Test func unindexedEntityDoesNotDisplaceNextElement() throws {
        let xml = "<!DOCTYPE speak [<!ENTITY vendor 'tool'>]><speak><p>first &vendor;</p><p>after</p></speak>"
        var nodes: [SSMLNode] = []
        SSMLParser().parse(ssml: xml) { nodes.append($0) }
        let last = try #require(nodes.last)
        #expect(last.text == "after")
        #expect(last.ssmlRange == (xml as NSString).range(of: "after"))
        if let first = nodes.first, first.text.hasPrefix("first") {
            #expect(first.ssmlRange.location == NSNotFound)
        }
    }

    @Test func plainTextKeepsUTF16Base() throws {
        let text = "🙂 repeat  repeat"
        let node = SSMLNode(text: text, lengthScale: 1, ssmlRange: NSRange(location: 20, length: text.utf16.count))
        var cursor = 0
        var chunk = try #require(node.locateChunk("🙂 repeat repeat", from: &cursor))
        #expect(chunk.sourceRange == node.ssmlRange)
        #expect(chunk.wordRange(for: NSRange(location: 0, length: 2)) == NSRange(location: 20, length: 2))
        #expect(chunk.wordRange(for: NSRange(location: 3, length: 6)) == NSRange(location: 23, length: 6))
        #expect(chunk.wordRange(for: NSRange(location: 10, length: 6)) == NSRange(location: 31, length: 6))
        #expect(chunk.wordRange(for: NSRange(location: NSNotFound, length: 1)) == nil)
    }

    // MARK: - Additional coverage (Dec 6, 2026, PR #24 follow-up)

    @Test(arguments: [true, false])
    func multipleEscapedApostrophesAndRepeatedWord(aligned: Bool) throws {
        let xml = "<speak>Motorola&apos;s design and Motorola&apos;s price again</speak>"
        let words = ["Motorola&apos;s", "design", "and", "Motorola&apos;s", "price", "again"]
        try Self.checkRanges(wordMarkers(xml, aligned: aligned), words, in: xml, after: 7)
    }

    @Test(arguments: [true, false])
    func apostropheAtWordEdges(aligned: Bool) throws {
        let xml = "<speak>&apos;tis the dogs&apos; day and &apos;quoted&apos; words</speak>"
        // Aligned path trims surrounding punctuation, so the core is the
        // word without its leading/trailing apostrophe.
        let words = aligned
            ? ["tis", "the", "dogs", "day", "and", "quoted", "words"]
            : ["&apos;tis", "the", "dogs&apos;", "day", "and", "&apos;quoted&apos;", "words"]
        try Self.checkRanges(wordMarkers(xml, aligned: aligned), words, in: xml, after: 7)
    }

    @Test(arguments: [true, false])
    func frenchApostropheWords(aligned: Bool) throws {
        let xml = "<speak>l&apos;amour and d&apos;Artagnan met here</speak>"
        try Self.checkRanges(wordMarkers(xml, aligned: aligned),
                             ["l&apos;amour", "and", "d&apos;Artagnan", "met", "here"], in: xml, after: 7)
    }

    @Test func otherEntitiesMidWordAndBoundaries() throws {
        let xml = "<speak>A&amp;B and rock &amp; roll say &quot;hi&quot; there and &lt;tag&gt; here</speak>"
        try Self.checkRanges(wordMarkers(xml, aligned: false),
                             ["A&amp;B", "and", "rock", "&amp;", "roll", "say", "&quot;hi&quot;", "there", "and", "&lt;tag&gt;", "here"],
                             in: xml, after: 7)
    }

    @Test(arguments: [true, false])
    func numericSurrogatePairReferences(aligned: Bool) throws {
        let xml = "<speak>&#128512; decimal and &#x1F600; hex then Motorola&apos;s again</speak>"
        try Self.checkRanges(wordMarkers(xml, aligned: aligned),
                             ["&#128512;", "decimal", "and", "&#x1F600;", "hex", "then", "Motorola&apos;s", "again"],
                             in: xml, after: 7)
    }

    @Test(arguments: [true, false])
    func loneCarriageReturnSeparators(aligned: Bool) throws {
        let xml = "<speak>first\rsecond\rMotorola&apos;s\rlast</speak>"
        try Self.checkRanges(wordMarkers(xml, aligned: aligned),
                             ["first", "second", "Motorola&apos;s", "last"], in: xml, after: 7)
    }

    @Test(arguments: [true, false])
    func nestedParagraphAndSentence(aligned: Bool) throws {
        let xml = "<speak><p><s>Motorola&apos;s design</s></p><p>second Motorola&apos;s price</p></speak>"
        try Self.checkRanges(wordMarkers(xml, aligned: aligned),
                             ["Motorola&apos;s", "design", "second", "Motorola&apos;s", "price"], in: xml, after: 7)
    }

    @Test(arguments: [true, false])
    func nestedProsody(aligned: Bool) throws {
        let xml = "<speak><prosody rate='100%'><prosody rate='50%'>Motorola&apos;s design</prosody></prosody></speak>"
        try Self.checkRanges(wordMarkers(xml, aligned: aligned),
                             ["Motorola&apos;s", "design"], in: xml, after: 7)
    }

    @Test(arguments: [true, false])
    func sayAsAroundEscapedWord(aligned: Bool) throws {
        let xml = "<speak>say <say-as interpret-as='characters'>Motorola&apos;s</say-as> now</speak>"
        try Self.checkRanges(wordMarkers(xml, aligned: aligned),
                             ["say", "Motorola&apos;s", "now"], in: xml, after: 7)
    }

    @Test(arguments: [true, false])
    func literalEmojiFollowedByEscapedWord(aligned: Bool) throws {
        let xml = "<speak>🙂 Motorola&apos;s design</speak>"
        try Self.checkRanges(wordMarkers(xml, aligned: aligned),
                             ["🙂", "Motorola&apos;s", "design"], in: xml, after: 7)
    }

    @Test func hyphenNumberWordWithEscapedApostrophe() throws {
        let xml = "<speak>The 6.8-inch Motorola&apos;s display is here</speak>"
        let markers = try wordMarkers(xml, aligned: false)
        var words = ["The", "6.8-inch", "Motorola&apos;s", "display", "is", "here"]
        // Same split handling as workingControl: the decimal may tokenize as 6. / 8-inch.
        if markers.count == words.count + 1, let i = words.firstIndex(of: "6.8-inch") {
            words.replaceSubrange(i...i, with: ["6.", "8-inch"])
        }
        try Self.checkRanges(markers, words, in: xml, after: 7)
    }

    @Test func unknownEntityViaDTDHasNoSourceRange() throws {
        // DTD-defined entity: XMLParser resolves it, but XMLTextSourceMap
        // cannot decode the name, so its init returns nil and the node gets
        // ssmlRange NSNotFound. locateChunk must then return nil, not a
        // wrong range. The following node must still map correctly.
        let xml = "<!DOCTYPE speak [<!ENTITY vendor 'tool'>]><speak><p>first &vendor; word</p><p>after</p></speak>"
        var nodes: [SSMLNode] = []
        SSMLParser().parse(ssml: xml) { nodes.append($0) }
        let first = try #require(nodes.first)
        #expect(first.text == "first  word")  // DTD entity dropped by XMLParser, not expanded to "tool"
        #expect(first.ssmlRange.location == NSNotFound)
        var cursor = 0
        #expect(first.locateChunk("first  word", from: &cursor) == nil)
        let last = try #require(nodes.last)
        #expect(last.text == "after")
        #expect(last.ssmlRange == (xml as NSString).range(of: "after"))
    }

    @Test func malformedEntityFallsBackToPlainText() throws {
        // Bare &unknown; / &#xZZ; are not XML-valid, so XMLParser fails and
        // SSMLParser falls back to treating the whole string as one
        // plain-text node (range 0..<length). That is the pre-existing
        // fallback in SSMLParser.parse, not the source-map nil path above.
        // Assert no crash and that the fallback range is exactly the whole string.
        for xml in ["<speak>before &unknown; after</speak>", "<speak>before &#xZZ; after</speak>"] {
            var nodes: [SSMLNode] = []
            SSMLParser().parse(ssml: xml) { nodes.append($0) }
            #expect(nodes.count == 1)
            let node = try #require(nodes.first)
            #expect(node.text == xml)
            #expect(node.ssmlRange == NSRange(location: 0, length: (xml as NSString).length))
        }
    }

}
