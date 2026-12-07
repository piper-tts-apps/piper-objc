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
        // </p> emits a pause node, so nodes.last is the pause, not the text node.
        let last = try #require(nodes.last(where: { $0.kind == .text }))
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
        // </p> emits a pause node, so nodes.last is the pause, not the text node.
        let last = try #require(nodes.last(where: { $0.kind == .text }))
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


    // MARK: - Round 2: seeded fuzz / property + long passages (Dec 6, 2026)

    /// Deterministic splitmix64 PRNG: fixed seeds only, so every run generates the same cases.
    private struct SeededRNG {
        private var state: UInt64
        init(seed: UInt64) { state = seed }
        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
        mutating func nextInt(_ upper: Int) -> Int { Int(next() % UInt64(upper)) }
    }

    /// Word pool whose aligned tokenization is known from round 1: apostrophes (all spellings),
    /// numeric refs, emoji, combining accents, hyphen/number words. No &amp;/&quot;/&lt;/&gt;
    /// words here - their aligned tokenization is unproven, so they get their own
    /// unaligned-only fuzz test below.
    private static let fuzzPoolAligned: [String] = [
        "the", "phone", "design", "price", "again", "here", "now", "fast", "bright", "screen",
        "go", "repeat", "words", "clear", "great", "light", "day", "all", "new", "top",
        "respects,", "fast,", "again,", "here,",
        "Motorola&apos;s", "it&apos;s", "don&apos;t", "John&apos;s", "can&apos;t", "won&apos;t",
        "it&#39;s", "John&#39;s", "it&#x27;s",
        "l&apos;amour", "d&apos;Artagnan", "&apos;tis", "dogs&apos;", "&apos;quoted&apos;",
        "&#128512;", "&#x1F600;", "&#x1F642;", "🙂", "👩🏽‍💻",
        "Cafe\u{301}", "noe\u{308}l", "well-known", "27-inch", "X-ray", "2026",
    ]

    private static let fuzzPoolEntities: [String] = [
        "A&amp;B", "R&amp;D", "&quot;hi&quot;", "&lt;tag&gt;", "&amp;",
    ]

    /// Expected words for the aligned path, as literal substrings of the xml: the aligned
    /// tokenizer drops surrounding punctuation, so strip a leading/trailing escaped
    /// apostrophe ("&apos;", "&#39;", "&#x27;") and trailing "." / "," from the SOURCE
    /// spelling (e.g. "&apos;tis" -> "tis", "dogs&apos;" -> "dogs", "again." -> "again").
    /// A mid-word apostrophe stays: the marker covers the whole source word
    /// (e.g. "Motorola&apos;s", "it&apos;s"). Mirrors what round 1 proved.
    /// The first version of this helper decoded the escapes instead, so a sentence-final
    /// word like "can&apos;t." became "can't" - never a literal substring of the xml.
    /// The markers were pointing at the right source words; the expectation was wrong.
    private static func alignedExpected(_ sourceWords: [String]) -> [String] {
        sourceWords.map { word in
            var result = word
            var changed = true
            while changed {
                changed = false
                for escape in ["&apos;", "&#39;", "&#x27;"] {
                    if result.hasPrefix(escape) {
                        result.removeFirst(escape.count)
                        changed = true
                    }
                    if result.hasSuffix(escape) {
                        result.removeLast(escape.count)
                        changed = true
                    }
                }
                if result.hasSuffix(".") || result.hasSuffix(",") {
                    result.removeLast()
                    changed = true
                }
            }
            return result
        }
    }

    /// One deterministic fuzz case: 1-3 sentences of 4-9 pool words, wrapped in a randomly
    /// chosen tag wrapper. Returns the xml, the source-spelling words in order (sentence-final
    /// words carry their "."), and the <speak>...</speak> span the markers must lie inside.
    private static func fuzzCase(seed: UInt64, index: Int, pool: [String])
        -> (xml: String, sourceWords: [String], speakRange: NSRange) {
        var rng = SeededRNG(seed: seed &+ UInt64(index) &* 0x9E3779B97F4A7C15)
        let sentenceCount = 1 + rng.nextInt(3)
        var sentences: [String] = []
        var words: [String] = []
        for _ in 0..<sentenceCount {
            let count = 4 + rng.nextInt(6)
            var sentenceWords: [String] = []
            for _ in 0..<count {
                sentenceWords.append(pool[rng.nextInt(pool.count)])
            }
            sentenceWords[count - 1] += "."
            words += sentenceWords
            sentences.append(sentenceWords.joined(separator: " "))
        }
        let body = sentences.joined(separator: " ")
        let wrappers: [(String, String)] = [
            ("<speak>", "</speak>"),
            ("<speak><prosody rate='100%'>", "</prosody></speak>"),
            ("<speak><p><s>", "</s></p></speak>"),
            ("<speak><voice>", "</voice></speak>"),
        ]
        let wrapper = wrappers[rng.nextInt(wrappers.count)]
        let xml = wrapper.0 + body + wrapper.1
        let speakRange = NSRange(location: wrapper.0.utf16.count,
                                 length: (xml as NSString).length - wrapper.0.utf16.count - wrapper.1.utf16.count)
        return (xml, words, speakRange)
    }

    /// Property checks for one fuzz case: exact ranges (checkRanges), plus the invariants -
    /// count, no NSNotFound, non-empty, inside the speak span, strictly increasing and
    /// non-overlapping, and each marker's substring equals the expected source spelling.
    /// Failures are recorded with the case label and the case is skipped, so one bad case
    /// never aborts the whole fuzz run.
    private static func checkInvariants(_ markers: [PiperSpeechMarker], _ expected: [String],
                                        in xml: String, speakRange: NSRange, label: String) {
        let raw = xml as NSString
        var end = speakRange.location
        for (marker, word) in zip(markers, expected) {
            #expect(marker.range.location != NSNotFound, "\(label): marker has NSNotFound range")
            #expect(marker.range.length > 0, "\(label): empty marker range")
            #expect(marker.range.location >= speakRange.location, "\(label): marker before speak span")
            #expect(NSMaxRange(marker.range) <= NSMaxRange(speakRange), "\(label): marker past speak span")
            #expect(marker.range.location >= end, "\(label): markers out of order or overlapping")
            if marker.range.location != NSNotFound, marker.range.length > 0,
               marker.range.location >= 0, NSMaxRange(marker.range) <= raw.length {
                #expect(raw.substring(with: marker.range) == word,
                        "\(label): marker substring '\(raw.substring(with: marker.range))' != '\(word)'")
            }
            end = NSMaxRange(marker.range)
        }
    }

    private func checkFuzzCase(_ xml: String, _ sourceWords: [String], speakRange: NSRange,
                               aligned: Bool, label: String) {
        let expected = aligned ? Self.alignedExpected(sourceWords) : sourceWords
        let markers: [PiperSpeechMarker]
        do {
            markers = try wordMarkers(xml, aligned: aligned)
        } catch {
            #expect(Bool(false), "\(label): wordMarkers threw \(error)")
            return
        }
        guard markers.count == expected.count else {
            #expect(markers.count == expected.count,
                    "\(label): expected \(expected.count) markers, got \(markers.count) for \(xml)")
            return
        }
        do {
            try Self.checkRanges(markers, expected, in: xml, after: speakRange.location)
        } catch {
            #expect(Bool(false), "\(label): checkRanges threw \(error)")
        }
        Self.checkInvariants(markers, expected, in: xml, speakRange: speakRange, label: label)
        // Every node of valid generated input must be indexed: no NSNotFound source range.
        var nodes: [SSMLNode] = []
        SSMLParser().parse(ssml: xml) { nodes.append($0) }
        #expect(!nodes.isEmpty, "\(label): no nodes parsed")
        for node in nodes {
            #expect(node.ssmlRange.location != NSNotFound, "\(label): node unindexed: \(node.text)")
        }
    }

    @Test(arguments: [true, false])
    func fuzzSeededMarkerRanges(aligned: Bool) {
        for seed in [UInt64(1), 42, 20261206] {
            for index in 0..<20 {
                let c = Self.fuzzCase(seed: seed, index: index, pool: Self.fuzzPoolAligned)
                checkFuzzCase(c.xml, c.sourceWords, speakRange: c.speakRange, aligned: aligned,
                              label: "seed=\(seed) index=\(index) aligned=\(aligned)")
            }
        }
    }

    @Test func fuzzSeededMarkerRangesUnalignedEntities() {
        let pool = Self.fuzzPoolAligned + Self.fuzzPoolEntities
        for seed in [UInt64(7), 99] {
            for index in 0..<15 {
                let c = Self.fuzzCase(seed: seed, index: index, pool: pool)
                checkFuzzCase(c.xml, c.sourceWords, speakRange: c.speakRange, aligned: false,
                              label: "entities seed=\(seed) index=\(index)")
            }
        }
    }

    @Test(arguments: [true, false])
    func longMotorolaParagraph(aligned: Bool) throws {
        // The full reported paragraph as four sentences: escaped apostrophes in sentences
        // 1, 2 and 3, and the repeated word "again" across sentence 4.
        let sentences = [
            "In some respects, it feels like Motorola's design process was simply to take every fancy component it could get its hands on and shove it in the Signature 27.",
            "It's clear the phone's camera is fast, and it's bright in low light.",
            "The phone's battery lasts all day, and the phone's screen stays bright.",
            "Again and again, the design impresses, and again the price surprises.",
        ]
        let escaped = sentences.map { $0.replacingOccurrences(of: "'", with: "&apos;") }
        let xml = "<speak>" + escaped.joined(separator: " ") + "</speak>"
        var sourceWords: [String] = []
        for sentence in escaped { sourceWords += sentence.split(separator: " ").map(String.init) }
        #expect(sourceWords.count == 65)
        let expected = aligned ? Self.alignedExpected(sourceWords) : sourceWords
        let markers = try wordMarkers(xml, aligned: aligned)
        try Self.checkRanges(markers, expected, in: xml, after: 7)
        Self.checkInvariants(markers, expected, in: xml,
                             speakRange: NSRange(location: 7, length: (xml as NSString).length - 15),
                             label: "longMotorola aligned=\(aligned)")
    }

    @Test(arguments: [true, false])
    func longMixedPassage(aligned: Bool) throws {
        // 160 words: a 20-word vocabulary rotated 8 times, in 14 sentences of 12 words
        // (last sentence 4), with two sentences in <prosody> and two in <p>.
        let base: [String] = ["the", "phone", "Motorola&apos;s", "design", "price", "again", "go", "repeat",
                              "fast", "bright", "screen", "it&apos;s", "clear", "well-known", "2026",
                              "&#x1F600;", "Cafe\u{301}", "don&apos;t", "here", "now"]
        var words: [String] = []
        for round in 0..<8 {
            for i in 0..<base.count {
                words.append(base[(round * 7 + i) % base.count])
            }
        }
        var sentences: [String] = []
        var index = 0
        while index < words.count {
            let end = min(index + 12, words.count)
            var chunk = Array(words[index..<end])
            chunk[chunk.count - 1] += "."
            sentences.append(chunk.joined(separator: " "))
            index = end
        }
        var parts: [String] = []
        for (i, sentence) in sentences.enumerated() {
            switch i {
            case 2, 3: parts.append("<prosody rate='90%'>" + sentence + "</prosody>")
            case 6, 7: parts.append("<p>" + sentence + "</p>")
            default: parts.append(sentence)
            }
        }
        let xml = "<speak>" + parts.joined(separator: " ") + "</speak>"
        var sourceWords: [String] = []
        for sentence in sentences { sourceWords += sentence.split(separator: " ").map(String.init) }
        #expect(sourceWords.count == 160)
        let expected = aligned ? Self.alignedExpected(sourceWords) : sourceWords
        let markers = try wordMarkers(xml, aligned: aligned)
        try Self.checkRanges(markers, expected, in: xml, after: 7)
        Self.checkInvariants(markers, expected, in: xml,
                             speakRange: NSRange(location: 7, length: (xml as NSString).length - 15),
                             label: "longMixed aligned=\(aligned)")
    }

    // MARK: - SSML-lite interaction coverage (Dec 6, 2026, PR #21 follow-up)
    // Already covered elsewhere, not duplicated here: say-as + escaped word
    // (sayAsAroundEscapedWord), nested prosody + escaped word (nestedProsody),
    // break 500ms / strong, and the long passages in round 2.

    @Test(arguments: [true, false])
    func escapedApostropheInsideNamedProsodyRate(aligned: Bool) throws {
        // Named slow takes the multiplier path, 75% takes the legacy AV path;
        // in both cases the marker must point at the source spelling.
        for prefix in ["<speak><prosody rate='slow'>", "<speak><prosody rate='75%'>"] {
            let xml = prefix + "Motorola&apos;s design is bold</prosody></speak>"
            try Self.checkRanges(wordMarkers(xml, aligned: aligned),
                                 ["Motorola&apos;s", "design", "is", "bold"],
                                 in: xml, after: prefix.utf16.count)
        }
    }

    @Test(arguments: [true, false])
    func escapedApostropheAfterBreak(aligned: Bool) throws {
        let single = "<speak>One <break time='500ms'/> Motorola&apos;s design</speak>"
        try Self.checkRanges(wordMarkers(single, aligned: aligned),
                             ["One", "Motorola&apos;s", "design"], in: single, after: 7)
        // Multiple breaks in a row, including a bare <break/> (medium default).
        let multiple = "<speak>One <break/> <break time='250ms'/> Motorola&apos;s design again</speak>"
        try Self.checkRanges(wordMarkers(multiple, aligned: aligned),
                             ["One", "Motorola&apos;s", "design", "again"], in: multiple, after: 7)
    }

    @Test func subAliasEmitsNoMarkers() throws {
        // <sub> alias text never appears in the request, so locateChunk must
        // return nil for it (no markers, rather than wrong ones). The next
        // real text node must still map correctly.
        let xml = "<speak><sub alias='Doctor'>Dr.</sub> speaks now</speak>"
        var nodes: [SSMLNode] = []
        SSMLParser().parse(ssml: xml) { nodes.append($0) }
        let sub = try #require(nodes.first)
        #expect(sub.text == "Doctor")
        var cursor = 0
        #expect(sub.locateChunk("Doctor", from: &cursor) == nil)
        // The sub range itself still points at the original word.
        let raw = xml as NSString
        #expect(sub.ssmlRange == raw.range(of: "Dr."))
        let text = try #require(nodes.last(where: { $0.kind == .text && $0.text != "Doctor" }))
        var cursor2 = 0
        let chunk = try #require(text.locateChunk("speaks now", from: &cursor2))
        #expect(chunk.sourceRange == raw.range(of: "speaks now"))
    }

    @Test(arguments: [true, false])
    func spellMarkersMapToSourceLetters(aligned: Bool) throws {
        let xml = "<speak><spell>ABC</spell> now</speak>"
        try Self.checkRanges(wordMarkers(xml, aligned: aligned),
                             ["A", "B", "C", "now"], in: xml, after: 7)
    }

    @Test(arguments: [true, false])
    func escapedApostropheInsidePhonemeFallback(aligned: Bool) throws {
        let prefix = "<speak><phoneme alphabet='ipa' ph='təˈmeɪtoʊ'>"
        let xml = prefix + "Motorola&apos;s</phoneme> design</speak>"
        try Self.checkRanges(wordMarkers(xml, aligned: aligned),
                             ["Motorola&apos;s", "design"], in: xml, after: prefix.utf16.count)
    }

    @Test func combinedLongPassageSSMLLiteAndEscapes() throws {
        // SSML-lite tags AND escaped apostrophes / repeated words in one
        // passage. No <sub>: its alias has no words in the request, so it
        // is covered separately by subAliasEmitsNoMarkers.
        let xml = "<speak><prosody rate='slow'>Motorola&apos;s design is bold.</prosody>"
            + "<break time='250ms'/>"
            + "<say-as interpret-as='date'>2026-11-02</say-as> <spell>ABC</spell>"
            + "<p>It&apos;s John&apos;s design again.</p>"
            + "<emphasis level='strong'>Really bold design.</emphasis>"
            + "<phoneme alphabet='ipa' ph='təˈmeɪtoʊ'>tomato</phoneme></speak>"
        let expected = ["Motorola&apos;s", "design", "is", "bold.", "2026-11-02",
                        "A", "B", "C", "It&apos;s", "John&apos;s", "design", "again.",
                        "Really", "bold", "design.", "tomato"]
        let markers = try wordMarkers(xml, aligned: false)
        try Self.checkRanges(markers, expected, in: xml, after: 7)
        Self.checkInvariants(markers, expected, in: xml,
                             speakRange: NSRange(location: 7, length: (xml as NSString).length - 15),
                             label: "combined SSML-lite + escapes")
    }
}
