import Testing
import Foundation
@testable import piper_objc
import piper_utils

/// A mockable version of Piper that allows us to control memory reporting and observe recreations.
private final class MockPiper: Piper {
    var memoryToReport: UInt64? = nil
    private(set) var recreationCount = 0
    override func getMemoryUsage() -> UInt64? { 
        if let memoryToReport = memoryToReport {
            return memoryToReport
        }
        return MemoryInfo.getMemoryUsage() 
    }
    override func recreateSynthesizer() { 
        recreationCount += 1; super.recreateSynthesizer() 
    }
}

@Suite("Piper Integration Tests", .serialized)
struct PiperIntegrationTests {
    
    init() async throws {
        // Download models once for the entire suite
        Bundle.setupSwizzling()
        try await PiperTestAssets.downloadIfNeeded()
    }

    /// Creates a mock Piper instance for testing.
    private func makeMockPiper() throws -> MockPiper {
        return try MockPiper(
            modelPath: PiperTestAssets.modelPath,
            configPath: PiperTestAssets.configPath,
            espeakNGData: PiperTestAssets.espeakNGDataPath
        )
    }
    @Test("Piper initializes correctly with downloaded models")
    func testPiperInitialization() throws {
        let piper = try Piper(
            modelPath: PiperTestAssets.modelPath,
            configPath: PiperTestAssets.configPath,
            espeakNGData: PiperTestAssets.espeakNGDataPath
        )

        #expect(piper.status == .created)
    }

    @Test("Piper synthesizes text to a WAV file")
    func testSynthesisToFile() async throws {
        let piper = try Piper(
            modelPath: PiperTestAssets.modelPath,
            configPath: PiperTestAssets.configPath,
            espeakNGData: PiperTestAssets.espeakNGDataPath
        )
        
        let outputPath = FileManager.default.temporaryDirectory.appendingPathComponent("test_output.wav").path
        
        await withCheckedContinuation { continuation in
            piper.synthesize("Hello from testing.", toFileAtPath: outputPath) {
                continuation.resume()
            }
        }
        
        #expect(FileManager.default.fileExists(atPath: outputPath))
        let attributes = try? FileManager.default.attributesOfItem(atPath: outputPath)
        let fileSize = attributes?[.size] as? Int64 ?? 0
        #expect(fileSize > 1024, "WAV file should be significantly larger than a header (found \(fileSize) bytes)")
        try? FileManager.default.removeItem(atPath: outputPath)
    }

    @Test("Piper delivers markers to delegate during synthesis")
    func testMarkerDelegate() async throws {
        let piper = try Piper(
            modelPath: PiperTestAssets.modelPath,
            configPath: PiperTestAssets.configPath,
            espeakNGData: PiperTestAssets.espeakNGDataPath
        )
        let delegate = TestPiperDelegate()
        piper.delegate = delegate
        let testString = "Hello world. This is a test."
        piper.synthesize(testString)
        var attempts = 0
        while !piper.completed() && attempts < 20 {
            try await Task.sleep(nanoseconds: 100_000_000)
            attempts += 1
        }
        let allMarkers = delegate.allMarkers.flatMap { $0 }
        #expect(!allMarkers.isEmpty, "Should have received at least one marker")
        #expect(allMarkers.first?.range.location == 0, "First marker range should start at index 0")
        #expect(allMarkers.filter({ $0.type == .sentence }).count >= 2, "Should get at least one marker per sentence")
    }

    @Test("Plain text synthesis generates sentence and word markers")
    func testWordAndSentenceMarkers() async throws {
        let piper = try Piper(
            modelPath: PiperTestAssets.modelPath,
            configPath: PiperTestAssets.configPath,
            espeakNGData: PiperTestAssets.espeakNGDataPath
        )
        let delegate = TestPiperDelegate()
        piper.delegate = delegate
        let testString = "This is a test."

        piper.synthesize(testString)

        var attempts = 0
        while !piper.completed() && attempts < 50 {
            try await Task.sleep(nanoseconds: 100_000_000)
            attempts += 1
        }

        let allMarkers = delegate.allMarkers.flatMap { $0 }
        
        #expect(allMarkers.count == 5, "Expected 1 sentence + 4 word markers, but got \(allMarkers.count)")

        let sentenceMarker = allMarkers.first { $0.type == .sentence }
        let wordMarkers = allMarkers.filter { $0.type == .word }

        #expect(sentenceMarker != nil, "Should have one sentence marker")
        #expect(wordMarkers.count == 4, "Should have four word markers")
        #expect(sentenceMarker?.range == NSRange(location: 0, length: 15))
        #expect(wordMarkers.map { $0.range } == [NSRange(location: 0, length: 4), NSRange(location: 5, length: 2), NSRange(location: 8, length: 1), NSRange(location: 10, length: 5)])
    }

    @Test("SSML synthesis generates correct sentence and word markers")
    func testSSMLWordAndSentenceMarkers() async throws {
        let piper = try Piper(
            modelPath: PiperTestAssets.modelPath,
            configPath: PiperTestAssets.configPath,
            espeakNGData: PiperTestAssets.espeakNGDataPath
        )
        let delegate = TestPiperDelegate()
        piper.delegate = delegate
        // The text inside the tags is "This is a test."
        let ssmlString = "<speak>This is a test.</speak>"

        piper.synthesizeSSML(ssmlString, speakerId: 0)

        var attempts = 0
        while !piper.completed() && attempts < 50 {
            try await Task.sleep(nanoseconds: 100_000_000)
            attempts += 1
        }

        let allMarkers = delegate.allMarkers.flatMap { $0 }
        
        #expect(allMarkers.count == 5, "Expected 1 sentence + 4 word markers, but got \(allMarkers.count)")

        let sentenceMarker = allMarkers.first { $0.type == .sentence }
        let wordMarkers = allMarkers.filter { $0.type == .word }.sorted { $0.range.location < $1.range.location }

        #expect(sentenceMarker?.range == NSRange(location: 7, length: 15), "Sentence range should be relative to the full SSML string")
        let expectedWordRanges = [NSRange(location: 7, length: 4), NSRange(location: 12, length: 2), NSRange(location: 15, length: 1), NSRange(location: 17, length: 5)]
        #expect(wordMarkers.map { $0.range } == expectedWordRanges, "Word ranges should be relative to the full SSML string")
    }

    @Test("Public SSML synthesis sends word ranges in the serialized provider request")
    func testEscapedProviderWordMarkers() async throws {
        let piper = try Piper(modelPath: PiperTestAssets.modelPath, configPath: PiperTestAssets.configPath,
                              espeakNGData: PiperTestAssets.espeakNGDataPath)
        let delegate = TestPiperDelegate()
        piper.delegate = delegate
        let encoded = ProviderMarkerRangeTests.reported.replacingOccurrences(of: "'", with: "&apos;")
        let prefix = "<speak><prosody rate='100%'>"
        let xml = prefix + encoded + "</prosody></speak>"
        piper.synthesizeSSML(xml, speakerId: 0)
        defer { piper.cancel() }

        let deadline = Date().addingTimeInterval(60)
        while !piper.completed(), piper.status != .error, Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        try #require(piper.completed())
        #expect(delegate.sampleCount > 0)
        let markers = delegate.allMarkers.flatMap { $0 }.filter { $0.type == .word }
        let words = encoded.split(separator: " ").map(String.init)
        try #require(markers.count == words.count)
        let raw = xml as NSString
        var end = prefix.utf16.count
        for (marker, word) in zip(markers, words) {
            let full = raw.range(of: word, options: .literal, range: NSRange(location: end, length: raw.length - end))
            try #require(full.location != NSNotFound)
            let core = word.trimmingCharacters(in: CharacterSet(charactersIn: ",."))
            let trimmed = NSRange(location: full.location, length: core.utf16.count)
            #expect(marker.range == full || marker.range == trimmed)
            end = NSMaxRange(full)
        }
    }

    @Test("Piper synthesizes SSML and notifies delegate")
    func testSSMLSynthesis() async throws {
        let piper = try Piper(
            modelPath: PiperTestAssets.modelPath,
            configPath: PiperTestAssets.configPath,
            espeakNGData: PiperTestAssets.espeakNGDataPath
        )

        let delegate = TestPiperDelegate()
        piper.delegate = delegate

        // Use a simple SSML string with prosody to test both the parser and synthesis pipeline
        let ssml = "<speak>Hello <prosody rate='150%'>world</prosody>!</speak>"
        piper.synthesizeSSML(ssml, speakerId: 0)

        // Wait for completion (status becomes completed).
        // Since this method is asynchronous and delegate-based, we poll the status.
        var attempts = 0
        while !piper.completed() && attempts < 100 {
            try await Task.sleep(nanoseconds: 100_000_000) // 100ms
            attempts += 1
        }

        #expect(piper.completed())
        #expect(delegate.receivedSamples, "Delegate should have received audio samples")
        #expect(delegate.totalBytes > 10000, "Should have produced a reasonable amount of audio data")
    }

    @Test("Piper handles cancellation correctly")
    func testSynthesisCancellation() async throws {
        let piper = try Piper(
            modelPath: PiperTestAssets.modelPath,
            configPath: PiperTestAssets.configPath,
            espeakNGData: PiperTestAssets.espeakNGDataPath
        )

        let delegate = TestPiperDelegate()
        piper.delegate = delegate

        // Long text to ensure we have time to cancel
        let longText = String(repeating: "This is a very long sentence that will take some time to synthesize. ", count: 10)
        
        piper.synthesize(longText)
        
        // Wait slightly for synthesis to start
        try await Task.sleep(nanoseconds: 500_000_000) // 0.5s
        
        piper.cancel()
        
        let samplesAfterCancel = delegate.sampleCount
        
        // Wait to see if more samples arrive
        try await Task.sleep(nanoseconds: 500_000_000)
        
        #expect(delegate.sampleCount <= samplesAfterCancel + 1024, "Synthesis should have stopped or finished current small buffer after cancellation")
        #expect(piper.status == .canceled || piper.status == .completed)
    }

    @Test("Prosody rate actually affects sample count")
    func testSSMLRateImpact() async throws {
        let piper = try Piper(
            modelPath: PiperTestAssets.modelPath,
            configPath: PiperTestAssets.configPath,
            espeakNGData: PiperTestAssets.espeakNGDataPath
        )

        let delegateNormal = TestPiperDelegate()
        let delegateFast = TestPiperDelegate()

        // 1. Normal Speed
        piper.delegate = delegateNormal
        piper.synthesizeSSML("<speak>Check the speed of this voice.</speak>", speakerId: 0)
        while !piper.completed() { try await Task.sleep(nanoseconds: 100_000_000) }
        let normalCount = delegateNormal.sampleCount

        // 2. Fast Speed (200%)
        piper.delegate = delegateFast
        piper.synthesizeSSML("<speak><prosody rate='200%'>Check the speed of this voice.</prosody></speak>", speakerId: 0)
        while !piper.completed() { try await Task.sleep(nanoseconds: 100_000_000) }
        let fastCount = delegateFast.sampleCount

        #expect(fastCount < normalCount, "Fast rate (\(fastCount)) should produce fewer samples than normal rate (\(normalCount))")
    }

    @Test("Piper handles empty strings gracefully")
    func testEmptyStringSynthesis() async throws {
        let piper = try Piper(
            modelPath: PiperTestAssets.modelPath,
            configPath: PiperTestAssets.configPath,
            espeakNGData: PiperTestAssets.espeakNGDataPath
        )

        let delegate = TestPiperDelegate()
        piper.delegate = delegate

        piper.synthesize("   ")
        
        var attempts = 0
        while !piper.completed() && attempts < 20 {
            try await Task.sleep(nanoseconds: 100_000_000)
            attempts += 1
        }

        #expect(piper.completed())
        #expect(delegate.sampleCount == 0, "Should not produce samples for empty whitespace")
    }

    @Test("Piper recreates synthesizer when memory threshold is exceeded")
    func testMemoryThresholdRecreation() async throws {
        let piper = try Piper(
            modelPath: PiperTestAssets.modelPath,
            configPath: PiperTestAssets.configPath,
            espeakNGData: PiperTestAssets.espeakNGDataPath
        )

        // Set threshold to 1 byte to guarantee recreation is triggered
        piper.memoryThresholdBytes = 1

        let delegate = TestPiperDelegate()
        piper.delegate = delegate

        // Synthesize multiple sentences to trigger the loop checks
        piper.synthesize("First sentence. Second sentence.")

        var attempts = 0
        while !piper.completed() && attempts < 100 {
            try await Task.sleep(nanoseconds: 100_000_000)
            attempts += 1
        }

        #expect(piper.completed())
        #expect(delegate.receivedSamples, "Should still successfully produce audio samples after recreation")
        #expect(delegate.sampleCount > 0)
    }

    // MARK: - Memory Management Tests

    @Test("Threshold Not Set: Synthesizer is NOT recreated even with high memory")
    func testThresholdNotSet() async throws {
        let piper = try makeMockPiper()

        // Set a high mock memory usage
        piper.memoryToReport = 1_000_000_000 // 1 GB
        // Ensure memoryThresholdBytes is nil (default)
        piper.memoryThresholdBytes = nil

        let delegate = TestPiperDelegate()
        piper.delegate = delegate

        piper.synthesize("This is a test.")
        while !piper.completed() { try await Task.sleep(nanoseconds: 100_000_000) }

        #expect(piper.recreationCount == 0, "Synthesizer should not be recreated when threshold is not set.")
        #expect(delegate.sampleCount > 0, "Synthesis should complete successfully.")
    }

    @Test("Threshold Not Exceeded: Synthesizer is NOT recreated")
    func testThresholdNotExceeded() async throws {
        let piper = try makeMockPiper()

        piper.memoryToReport = 500 // 500 bytes of memory usage
        piper.memoryThresholdBytes = 1000 // Threshold is 1000 bytes

        let delegate = TestPiperDelegate()
        piper.delegate = delegate

        piper.synthesize("This is a test.")
        while !piper.completed() { try await Task.sleep(nanoseconds: 100_000_000) }

        #expect(piper.recreationCount == 0, "Synthesizer should not be recreated when memory is below threshold.")
        #expect(delegate.sampleCount > 0, "Synthesis should complete successfully.")
    }

    @Test("Threshold Exceeded: Synthesizer IS recreated")
    func testThresholdExceeded() async throws {
        let piper = try makeMockPiper()

        piper.memoryToReport = 1001 // 1001 bytes of memory usage
        piper.memoryThresholdBytes = 1000 // Threshold is 1000 bytes

        let delegate = TestPiperDelegate()
        piper.delegate = delegate

        piper.synthesize("This is a test.")
        while !piper.completed() { try await Task.sleep(nanoseconds: 100_000_000) }

        #expect(piper.recreationCount == 1, "Synthesizer should be recreated once when memory exceeds threshold.")
        #expect(delegate.sampleCount > 0, "Synthesis should complete successfully after recreation.")
    }

    @Test("Threshold Exactly Met: Synthesizer is NOT recreated")
    func testThresholdExactlyMet() async throws {
        let piper = try makeMockPiper()

        piper.memoryToReport = 1000 // Exactly 1000 bytes
        piper.memoryThresholdBytes = 1000 // Threshold is 1000 bytes

        let delegate = TestPiperDelegate()
        piper.delegate = delegate

        piper.synthesize("This is a test.")
        while !piper.completed() { try await Task.sleep(nanoseconds: 100_000_000) }

        #expect(piper.recreationCount == 0, "Synthesizer should not be recreated when memory exactly meets threshold (uses >).")
        #expect(delegate.sampleCount > 0, "Synthesis should complete successfully.")
    }

    @Test("Zero Threshold: Synthesizer is recreated for each sentence")
    func testZeroThreshold() async throws {
        let piper = try makeMockPiper()

        piper.memoryToReport = 1 // Report minimal memory usage
        piper.memoryThresholdBytes = 0 // Threshold is 0, so it will always be exceeded

        let delegate = TestPiperDelegate()
        piper.delegate = delegate

        let text = "First sentence. Second sentence. Third sentence."
        piper.synthesize(text)
        while !piper.completed() { try await Task.sleep(nanoseconds: 100_000_000) }

        #expect(piper.recreationCount == 3, "Synthesizer should be recreated for each of the 3 sentences.")
        #expect(delegate.sampleCount > 0, "Synthesis should complete successfully despite multiple recreations.")
    }

    @Test("Piper modern API – initializes and synthesizes using PiperCreateOptions")
    func testPiperModernAPIWithOptions() async throws {
        let options = PiperCreateOptions(
            modelPath: PiperTestAssets.modelPath,
            configPath: PiperTestAssets.configPath,
            espeakDataPath: PiperTestAssets.espeakNGDataPath,
            dataDir: nil,
            g2pwModelDir: nil
        )
        let piper = try Piper(options: options)

        let delegate = TestPiperDelegate()
        piper.delegate = delegate

        let outputPath = FileManager.default.temporaryDirectory.appendingPathComponent("test_modern_options.wav").path

        // Test both delegate-based and file-based synthesis paths work with options API
        await withCheckedContinuation { continuation in
            piper.synthesize("Hello from modern Piper options API.", toFileAtPath: outputPath) {
                continuation.resume()
            }
        }

        #expect(FileManager.default.fileExists(atPath: outputPath))
        let attrs = try? FileManager.default.attributesOfItem(atPath: outputPath)
        let size = attrs?[.size] as? Int64 ?? 0
        #expect(size > 1024, "WAV from modern API should be >1KB (found \(size) bytes)")

        // Also verify delegate path produces markers and samples
        let piper2 = try Piper(options: options)
        let delegate2 = TestPiperDelegate()
        piper2.delegate = delegate2
        piper2.synthesize("Modern API marker test. Second sentence.")
        var attempts = 0
        while !piper2.completed() && attempts < 50 {
            try await Task.sleep(nanoseconds: 100_000_000)
            attempts += 1
        }
        #expect(delegate2.receivedSamples, "Modern API should deliver samples via delegate")
        #expect(delegate2.sampleCount > 0)
        let allMarkers = delegate2.allMarkers.flatMap { $0 }
        #expect(!allMarkers.isEmpty, "Modern API should generate markers")
        #expect(allMarkers.filter { $0.type == .sentence }.count >= 1)

        try? FileManager.default.removeItem(atPath: outputPath)
    }

    @Test("Piper modern API with explicit dataDir/g2pw (Chinese-ready) – backward compatible for English")
    func testPiperModernAPIWithDataDir() async throws {
        // For English, dataDir/g2pw are optional – passing them as nil or empty should still work
        // This validates the piper_create_with_options fields don't break existing voices
        let options = PiperCreateOptions(
            modelPath: PiperTestAssets.modelPath,
            configPath: PiperTestAssets.configPath,
            espeakDataPath: PiperTestAssets.espeakNGDataPath,
            dataDir: FileManager.default.temporaryDirectory.path, // valid dir but irrelevant for English
            g2pwModelDir: nil
        )
        let piper = try Piper(options: options)
        let delegate = TestPiperDelegate()
        piper.delegate = delegate
        piper.synthesize("Data dir option should not break English synthesis.")
        var attempts = 0
        while !piper.completed() && attempts < 50 {
            try await Task.sleep(nanoseconds: 100_000_000)
            attempts += 1
        }
        #expect(piper.completed())
        #expect(delegate.sampleCount > 0, "English voice should synthesize even when dataDir is set")
    }

    @Test("Break advances marker byte offsets by exactly the pause")
    func testBreakAdvancesMarkerByteOffsets() async throws {
        let piper = try Piper(
            modelPath: PiperTestAssets.modelPath,
            configPath: PiperTestAssets.configPath,
            espeakNGData: PiperTestAssets.espeakNGDataPath
        )
        // Without a break, for the baseline.
        let noBreakDelegate = TestPiperDelegate()
        piper.delegate = noBreakDelegate
        piper.synthesizeSSML("<speak>One. Two.</speak>", speakerId: 0)
        var attempts = 0
        while !piper.completed() && attempts < 50 {
            try await Task.sleep(nanoseconds: 100_000_000)
            attempts += 1
        }
        try #require(piper.completed())
        let noBreakWords = noBreakDelegate.allMarkers.flatMap { $0 }
            .filter { $0.type == .word }.sorted { $0.byteOffset < $1.byteOffset }
        try #require(noBreakWords.count == 2)
        let noBreakTwo = noBreakWords[1]
        let noBreakSamples = noBreakDelegate.sampleCount
        // With a 500 ms break between the sentences.
        let breakDelegate = TestPiperDelegate()
        piper.delegate = breakDelegate
        piper.synthesizeSSML("<speak>One. <break time='500ms'/> Two.</speak>", speakerId: 0)
        attempts = 0
        while !piper.completed() && attempts < 50 {
            try await Task.sleep(nanoseconds: 100_000_000)
            attempts += 1
        }
        try #require(piper.completed())
        let breakWords = breakDelegate.allMarkers.flatMap { $0 }
            .filter { $0.type == .word }.sorted { $0.byteOffset < $1.byteOffset }
        try #require(breakWords.count == 2)
        let breakTwo = breakWords[1]
        let breakSamples = breakDelegate.sampleCount
        // 500 ms of silence: 8000 samples at 16 kHz, 11025 at 22050 Hz, each
        // 4 bytes, so the byte-offset shift is 32000-44100 bytes. Use wide
        // bounds so the test does not depend on the exact voice sample rate.
        #expect(breakTwo.byteOffset > noBreakTwo.byteOffset)
        #expect(breakTwo.byteOffset - noBreakTwo.byteOffset >= 30000)
        #expect(breakTwo.byteOffset - noBreakTwo.byteOffset < 100000)
        #expect(breakSamples - noBreakSamples >= 7500)
        #expect(breakSamples - noBreakSamples < 20000)
    }

    @Test("Leading break is skipped: no silence, first word at byte offset 0")
    func testLeadingBreakSkipped() async throws {
        let piper = try Piper(
            modelPath: PiperTestAssets.modelPath,
            configPath: PiperTestAssets.configPath,
            espeakNGData: PiperTestAssets.espeakNGDataPath
        )
        // Leading break first, on a fresh Piper: lastSpeechSampleRate is
        // still nil, so deliverPause must skip it. (A reused Piper would
        // already know the sample rate, so order matters here.)
        let leadDelegate = TestPiperDelegate()
        piper.delegate = leadDelegate
        piper.synthesizeSSML("<speak><break time='500ms'/> Hello world.</speak>", speakerId: 0)
        var attempts = 0
        while !piper.completed() && attempts < 50 {
            try await Task.sleep(nanoseconds: 100_000_000)
            attempts += 1
        }
        try #require(piper.completed())
        let leadWords = leadDelegate.allMarkers.flatMap { $0 }.filter { $0.type == .word }
        try #require(leadWords.count == 2)
        #expect(leadWords.sorted { $0.byteOffset < $1.byteOffset }.first?.byteOffset == 0)
        let leadSamples = leadDelegate.sampleCount
        let noLeadDelegate = TestPiperDelegate()
        piper.delegate = noLeadDelegate
        piper.synthesizeSSML("<speak>Hello world.</speak>", speakerId: 0)
        attempts = 0
        while !piper.completed() && attempts < 50 {
            try await Task.sleep(nanoseconds: 100_000_000)
            attempts += 1
        }
        try #require(piper.completed())
        // A 500 ms leading pause would add 8000+ samples; the counts must
        // be close, not 500 ms apart.
        #expect(abs(leadSamples - noLeadDelegate.sampleCount) < 2000)
    }

    @Test("Prosody volume scales samples on a copy, silent gives zero samples")
    func testVolumeGainScalesSamples() async throws {
        let piper = try Piper(
            modelPath: PiperTestAssets.modelPath,
            configPath: PiperTestAssets.configPath,
            espeakNGData: PiperTestAssets.espeakNGDataPath
        )
        let normalDelegate = SampleCapturingDelegate()
        piper.delegate = normalDelegate
        piper.synthesizeSSML("<speak>Hello world.</speak>", speakerId: 0)
        var attempts = 0
        while !piper.completed() && attempts < 50 {
            try await Task.sleep(nanoseconds: 100_000_000)
            attempts += 1
        }
        try #require(piper.completed())
        let normalMax = normalDelegate.maxAbs
        let normalCount = normalDelegate.sampleCount
        #expect(normalMax > 0.05, "normal synthesis must produce audible samples")
        #expect(normalCount > 0)
        // Loud (1.4x gain) must be louder, clamped at 1.0, and must not
        // change the sample count: gain is post-synthesis, not a rate.
        let loudDelegate = SampleCapturingDelegate()
        piper.delegate = loudDelegate
        let loudXML = "<speak><prosody volume='loud'>Hello world.</prosody></speak>"
        piper.synthesizeSSML(loudXML, speakerId: 0)
        attempts = 0
        while !piper.completed() && attempts < 50 {
            try await Task.sleep(nanoseconds: 100_000_000)
            attempts += 1
        }
        try #require(piper.completed())
        #expect(loudDelegate.maxAbs > normalMax * 1.2, "loud gain should scale samples up")
        #expect(loudDelegate.maxAbs <= 1.0, "gain is clamped to [-1, 1]")
        #expect(abs(loudDelegate.sampleCount - normalCount) < normalCount / 5)
        // Markers must still point at the original words under volume gain.
        let loudWords = loudDelegate.allMarkers.flatMap { $0 }.filter { $0.type == .word }
        #expect(loudWords.count == 2)
        let raw = loudXML as NSString
        #expect(loudWords.sorted { $0.byteOffset < $1.byteOffset }.first?.range.location == raw.range(of: "Hello").location)
        // Silent (0.0 gain) must still deliver samples, all zero.
        let silentDelegate = SampleCapturingDelegate()
        piper.delegate = silentDelegate
        piper.synthesizeSSML("<speak><prosody volume='silent'>Hello world.</prosody></speak>", speakerId: 0)
        attempts = 0
        while !piper.completed() && attempts < 50 {
            try await Task.sleep(nanoseconds: 100_000_000)
            attempts += 1
        }
        try #require(piper.completed())
        #expect(silentDelegate.sampleCount > 0, "silent volume still delivers (zero) samples")
        #expect(silentDelegate.maxAbs == 0, "silent volume must give zero-amplitude samples")
    }

    @Test("Named slow is slower than normal, legacy 75% is faster than normal")
    func testNamedSlowVsLegacy75Rate() async throws {
        let piper = try Piper(
            modelPath: PiperTestAssets.modelPath,
            configPath: PiperTestAssets.configPath,
            espeakNGData: PiperTestAssets.espeakNGDataPath
        )
        let text = "Check the speed of this voice."
        func sampleCount(for xml: String) async throws -> Int {
            let delegate = TestPiperDelegate()
            piper.delegate = delegate
            piper.synthesizeSSML(xml, speakerId: 0)
            var attempts = 0
            while !piper.completed() && attempts < 50 {
                try await Task.sleep(nanoseconds: 100_000_000)
                attempts += 1
            }
            try #require(piper.completed())
            return delegate.sampleCount
        }
        let normal = try await sampleCount(for: "<speak>\(text)</speak>")
        // Named slow: multiplier 0.75, length_scale 1/0.75 = 1.333, slower.
        let slow = try await sampleCount(for: "<speak><prosody rate='slow'>\(text)</prosody></speak>")
        // Legacy 75%: AV curve, speedRatio 2.1, length_scale 0.476, faster.
        // This is the Ivan Icin case: 75% must NOT be treated as slow.
        let legacy75 = try await sampleCount(for: "<speak><prosody rate='75%'>\(text)</prosody></speak>")
        #expect(Double(slow) > Double(normal) * 1.15, "named slow should produce more samples than normal")
        #expect(Double(legacy75) < Double(normal) * 0.8, "legacy 75% should produce fewer samples than normal")
        #expect(Double(slow) > Double(legacy75) * 1.5, "named slow must be much slower than legacy 75%")
    }
}

/// A simple delegate for testing synthesis output.
private final class TestPiperDelegate: NSObject, PiperDelegate, @unchecked Sendable {
    func piperDidGenerateMarkers(_ markers: [piper_objc.PiperSpeechMarker]) {
        markerLock.lock(); _markers.append(markers); markerLock.unlock()
    }
    
    private let lock = NSLock()
    private var _sampleCount = 0
    private var _receivedSamples = false

    private let markerLock = NSLock()
    private var _markers: [[piper_objc.PiperSpeechMarker]] = []

    var sampleCount: Int {
        lock.lock(); defer { lock.unlock() }; return _sampleCount
    }

    var receivedSamples: Bool {
        lock.lock(); defer { lock.unlock() }; return _receivedSamples
    }

    var totalBytes: Int {
        sampleCount * MemoryLayout<Float>.size
    }

    var allMarkers: [[piper_objc.PiperSpeechMarker]] {
        markerLock.lock(); defer { markerLock.unlock() }; return _markers
    }

    func piperDidReceiveSamples(_ samples: UnsafePointer<Float>, withSize count: Int) {
        lock.lock()
        defer { lock.unlock() }
        if count > 0 {
            _receivedSamples = true
            _sampleCount += count
        }
    }
}


/// A delegate that captures the actual audio samples (for volume-gain
/// tests), in addition to counting them like TestPiperDelegate.
private final class SampleCapturingDelegate: NSObject, PiperDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var _samples: [Float] = []
    private let markerLock = NSLock()
    private var _markers: [[PiperSpeechMarker]] = []

    var samples: [Float] {
        lock.lock(); defer { lock.unlock() }; return _samples
    }

    var sampleCount: Int {
        lock.lock(); defer { lock.unlock() }; return _samples.count
    }

    var maxAbs: Float {
        samples.map { abs($0) }.max() ?? 0
    }

    var allMarkers: [[PiperSpeechMarker]] {
        markerLock.lock(); defer { markerLock.unlock() }; return _markers
    }

    func piperDidGenerateMarkers(_ markers: [PiperSpeechMarker]) {
        markerLock.lock(); _markers.append(markers); markerLock.unlock()
    }

    func piperDidReceiveSamples(_ samples: UnsafePointer<Float>, withSize count: Int) {
        lock.lock(); defer { lock.unlock() }
        if count > 0 {
            _samples.append(contentsOf: UnsafeBufferPointer(start: samples, count: count))
        }
    }
}
