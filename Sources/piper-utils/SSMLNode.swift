//
//  SSMLNode.swift
//  piper-objc
//
//  Created by Ihor Shevchuk on 2026-03-08.
//

import Foundation

public enum SSMLNodeKind {
    case text
    case pause
    case phoneme
}

public struct SSMLNode {
    /// Text to synthesize, precomposed (NFC). For most nodes this is the
    /// decoded source text. For <sub> it is the alias and for <spell> the
    /// space-separated letters, so it can differ from `decoded` below.
    public let text: String
    /// Rate as parsed. For legacy nodes this is an AV-style rate where
    /// 0.5 is normal (VoiceOver ssmlRepresentation) or a percent/float
    /// multiplier that Piper.getOptions interprets via its dual path.
    /// For named-rate nodes (`usesMultiplierPath` true) this is a rate
    /// multiplier (1.0 normal, <1 slower, >1 faster) that getOptions
    /// converts as 1/rate, bypassing the AV curve. See Piper.getOptions.
    public let lengthScale: Float
    public let ssmlRange: NSRange
    public let kind: SSMLNodeKind
    /// Pause duration in milliseconds. Only meaningful when kind == .pause.
    public let pauseMs: Int
    /// Post-synthesis gain, 1.0 is unchanged. Only SSML-lite prosody
    /// volume sets this; legacy nodes are always 1.0.
    public let volume: Float
    /// IPA / espeak phoneme string for kind == .phoneme. Not injected
    /// into libpiper in v1 - Piper synthesizes `text` (the fallback)
    /// instead. See SSMLParser for the reason.
    public let phonemes: String?
    /// True when lengthScale is a rate multiplier from an SSML-lite
    /// named rate (x-slow..x-fast, piper-objc's existing keyword values).
    /// False for the legacy AV/percent path.
    public let usesMultiplierPath: Bool
    /// Emphasis rate factor (1.0 = none, 0.85 = strong, 0.95 = moderate,
    /// 1.10 = reduced). Piper.getOptions divides length_scale by this.
    public let emphasisFactor: Float
    /// Original decoded text as delivered by XMLParser, before any
    /// spoken-text transform (sub alias, spell spacing). Marker ranges
    /// are located in this text and projected through `index` to the
    /// original request; `text` is what is synthesized.
    fileprivate let decoded: NSString
    private let index: XMLTextSourceMap?
    private static let nonWhitespace = CharacterSet.whitespacesAndNewlines.inverted

    public init(text: String, lengthScale: Float,
                ssmlRange: NSRange = NSRange(location: 0, length: 0)) {
        self.init(text: text, lengthScale: lengthScale, ssmlRange: ssmlRange,
                  kind: .text, pauseMs: 0, volume: 1.0, phonemes: nil,
                  usesMultiplierPath: false, emphasisFactor: 1.0)
    }

    public init(text: String, lengthScale: Float, ssmlRange: NSRange,
                kind: SSMLNodeKind, pauseMs: Int, volume: Float,
                phonemes: String?, usesMultiplierPath: Bool,
                emphasisFactor: Float) {
        self.text = text
        self.lengthScale = lengthScale
        self.ssmlRange = ssmlRange
        self.kind = kind
        self.pauseMs = pauseMs
        self.volume = volume
        self.phonemes = phonemes
        self.usesMultiplierPath = usesMultiplierPath
        self.emphasisFactor = emphasisFactor
        self.decoded = text as NSString
        self.index = nil
    }

    /// Parser entry point: `spoken` is the text to synthesize (after the
    /// sub/spell transforms), `decoded` is the original decoded text the
    /// source map was built for. `ssmlRange` covers the decoded text in
    /// the original request, so a <sub> alias still points at the
    /// original word, not at text that never appeared in the request.
    init(spoken: String, decoded: String, lengthScale: Float, index: XMLTextSourceMap?,
         kind: SSMLNodeKind, pauseMs: Int, volume: Float, phonemes: String?,
         usesMultiplierPath: Bool, emphasisFactor: Float) {
        self.text = spoken.precomposedStringWithCanonicalMapping
        self.decoded = decoded as NSString
        self.lengthScale = lengthScale
        self.index = index
        self.ssmlRange = index?.sourceRange(for: NSRange(location: 0, length: decoded.utf16.count))
            ?? NSRange(location: NSNotFound, length: 0)
        self.kind = kind
        self.pauseMs = pauseMs
        self.volume = volume
        self.phonemes = phonemes
        self.usesMultiplierPath = usesMultiplierPath
        self.emphasisFactor = emphasisFactor
    }

    init(decoded: String, lengthScale: Float, index: XMLTextSourceMap?) {
        self.init(spoken: decoded, decoded: decoded, lengthScale: lengthScale, index: index,
                  kind: .text, pauseMs: 0, volume: 1.0, phonemes: nil,
                  usesMultiplierPath: false, emphasisFactor: 1.0)
    }

    public static func pause(milliseconds: Int) -> SSMLNode {
        SSMLNode(text: "", lengthScale: 1.0,
                 ssmlRange: NSRange(location: 0, length: 0),
                 kind: .pause, pauseMs: milliseconds, volume: 1.0,
                 phonemes: nil, usesMultiplierPath: false, emphasisFactor: 1.0)
    }

    fileprivate func project(_ range: NSRange) -> NSRange? {
        guard ssmlRange.location >= 0, ssmlRange.location != NSNotFound, range.location >= 0, range.length > 0,
              range.location <= decoded.length, range.length <= decoded.length - range.location else { return nil }
        if let index {
            return index.sourceRange(for: range)
        }
        guard NSMaxRange(range) <= ssmlRange.length, NSMaxRange(range) <= Int.max - ssmlRange.location else { return nil }
        return NSRange(location: ssmlRange.location + range.location, length: range.length)
    }

    /// Locate each extracted chunk once, in order. The extractor can collapse
    /// whitespace, and speech uses NFC while the request can be decomposed.
    /// The chunk is a sentence extracted from `text` (spoken); it is located
    /// in `decoded`. When the spoken text differs from the decoded text
    /// (a <sub> alias) the chunk is not found and this returns nil, so no
    /// wrong marker ranges are emitted for it. For <spell> the single-letter
    /// tokens are found sequentially in the decoded text.
    public func locateChunk(_ chunk: String, from cursor: inout Int) -> SSMLChunk? {
        guard ssmlRange.location != NSNotFound, let start = nextText(at: cursor) else { return nil }
        let rest = NSRange(location: start, length: decoded.length - start)
        let exact = decoded.range(of: chunk, options: [.anchored, .literal], range: rest)
        let span: NSRange
        if exact.location != NSNotFound {
            span = exact
        } else {
            var end = start
            for token in chunk.split(whereSeparator: \.isWhitespace) {
                guard let next = nextText(at: end) else {
                    cursor = NSNotFound
                    return nil
                }
                let remaining = NSRange(location: next, length: decoded.length - next)
                let matched = decoded.range(of: String(token), options: .anchored, range: remaining)
                guard matched.location != NSNotFound else {
                    cursor = NSNotFound
                    return nil
                }
                end = NSMaxRange(matched)
            }
            span = NSRange(location: start, length: end - start)
        }
        guard let source = project(span) else { return nil }
        cursor = NSMaxRange(span)
        return SSMLChunk(node: self, text: chunk as NSString, decodedRange: span,
                         sourceRange: source, exact: exact.location != NSNotFound)
    }

    private func nextText(at position: Int) -> Int? {
        guard position >= 0, position < decoded.length else { return nil }
        let rest = NSRange(location: position, length: decoded.length - position)
        let location = decoded.rangeOfCharacter(from: Self.nonWhitespace,
                                               options: [], range: rest).location
        return location == NSNotFound ? nil : location
    }
}

/// Maps ordered word markers for one chunk into the original request.
public struct SSMLChunk {
    public let sourceRange: NSRange
    private let node: SSMLNode
    private let text: NSString
    private let decodedRange: NSRange
    private let exact: Bool
    private var nextWord: Int

    fileprivate init(node: SSMLNode, text: NSString, decodedRange: NSRange, sourceRange: NSRange, exact: Bool) {
        self.node = node
        self.text = text
        self.decodedRange = decodedRange
        self.sourceRange = sourceRange
        self.exact = exact
        self.nextWord = decodedRange.location
    }

    public mutating func wordRange(for local: NSRange) -> NSRange? {
        guard local.location >= 0, local.location < text.length, local.length > 0,
              local.length <= text.length - local.location else { return nil }
        if exact {
            return node.project(NSRange(location: decodedRange.location + local.location, length: local.length))
        }
        let rest = NSRange(location: nextWord, length: NSMaxRange(decodedRange) - nextWord)
        let match = node.decoded.range(of: text.substring(with: local), options: [], range: rest)
        guard match.location != NSNotFound else { return nil }
        nextWord = NSMaxRange(match)
        return node.project(match)
    }
}
