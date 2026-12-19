import AppKit
import ScreenCaptureKit
import CoreMedia
import QuartzCore
import os

/// Listens to what's playing (system audio, via ScreenCaptureKit) while the song banner is up, and turns it
/// into beats and loudness for the live notch: the cover thumps on each beat, harder in loud parts, and the
/// bars follow bass → treble. Audio is analysed in memory as it arrives; nothing is recorded or kept.
///
/// Uses the Screen & System Audio Recording permission (the same one Screen Snip uses) and never asks for
/// it by itself: without it, the banner falls back to a steady pulse.
final class AudioPulse: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    static let shared = AudioPulse()

    struct Snapshot {
        /// Audio is flowing and being analysed.
        var active = false
        /// `CACurrentMediaTime()` of the last detected beat, and how hard it hit (0…1).
        var lastBeat: Double = 0
        var beatStrength: Double = 0
        /// Overall loudness relative to the recent loudest moment (0…1).
        var level: Double = 0
        /// Bass, low-mid, high-mid and treble, each 0…1.
        var bands: [Double] = [0, 0, 0, 0]

        /// The beat's kick right now: full on the beat, fading over ~150 ms.
        func kick(at now: Double) -> Double {
            beatStrength * exp(-max(0, now - lastBeat) * 7)
        }
    }

    private static let log = Logger(subsystem: "com.harshat.NotchWidget", category: "audiopulse")
    private let lock = OSAllocatedUnfairLock(initialState: Snapshot())
    private var buffersSeen = 0
    var snapshot: Snapshot { lock.withLock { $0 } }

    private let queue = DispatchQueue(label: "com.harshat.NotchWidget.audiopulse", qos: .userInteractive)
    @MainActor private var stream: SCStream?
    @MainActor private var generation = 0

    // Analysis state (touched only on `queue`).
    private var lp: [Float] = [0, 0, 0, 0]
    private var coeff: [Float] = []
    private var sampleRate: Float = 48_000
    private var chunk: [Float] = []
    private var peak: Double = 0.02
    private var bandPeak: [Double] = [0.01, 0.01, 0.01, 0.01]
    private var smoothBands: [Double] = [0, 0, 0, 0]
    private var bassAverage: Double = 0
    private var lastBeat: Double = 0

    var permitted: Bool { CGPreflightScreenCaptureAccess() }

    // MARK: Start / stop

    @MainActor
    func start() {
        guard stream == nil else { return }
        guard permitted else {
            Self.log.notice("No Screen & System Audio Recording permission; using the steady pulse")
            return
        }
        Self.log.notice("Starting audio listening")
        generation += 1
        let gen = generation
        Task { await begin(gen) }
    }

    @MainActor
    func stop() {
        generation += 1
        let s = stream
        stream = nil
        lock.withLock { $0.active = false }
        Task { try? await s?.stopCapture() }
    }

    @MainActor
    private func begin(_ gen: Int) async {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            guard gen == generation, let display = content.displays.first else { return }
            let me = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
            let filter = SCContentFilter(display: display, excludingApplications: me, exceptingWindows: [])
            let cfg = SCStreamConfiguration()
            cfg.capturesAudio = true
            cfg.excludesCurrentProcessAudio = true
            cfg.sampleRate = 48_000
            cfg.channelCount = 1
            // Video is required by the API but unused: keep it tiny and slow.
            cfg.width = 2
            cfg.height = 2
            cfg.minimumFrameInterval = CMTime(value: 1, timescale: 1)
            cfg.queueDepth = 3
            cfg.showsCursor = false

            let s = SCStream(filter: filter, configuration: cfg, delegate: self)
            try s.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
            queue.sync { resetAnalysis(rate: 48_000); buffersSeen = 0 }
            try await s.startCapture()
            guard gen == generation else {
                try? await s.stopCapture()
                return
            }
            stream = s
            Self.log.notice("Audio stream started")
        } catch {
            Self.log.error("Audio stream failed: \(error.localizedDescription, privacy: .public)")
            lock.withLock { $0.active = false }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        Self.log.error("Audio stream stopped: \(error.localizedDescription, privacy: .public)")
        lock.withLock { $0.active = false }
        Task { @MainActor in if self.stream === stream { self.stream = nil } }
    }

    // MARK: Analysis

    private func resetAnalysis(rate: Float) {
        sampleRate = rate
        // One-pole low-passes at 150 Hz, 600 Hz, 2.5 kHz and 8 kHz; differences between them give four bands.
        coeff = [150, 600, 2_500, 8_000].map { exp(-2 * Float.pi * $0 / rate) }
        lp = [0, 0, 0, 0]
        chunk = []
        chunk.reserveCapacity(512)
        peak = 0.02
        bandPeak = [0.01, 0.01, 0.01, 0.01]
        smoothBands = [0, 0, 0, 0]
        bassAverage = 0
        lastBeat = 0
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sampleBuffer.isValid else { return }
        buffersSeen += 1
        if buffersSeen == 1 || buffersSeen % 200 == 0 {
            let fmt = sampleBuffer.formatDescription?.audioStreamBasicDescription
            Self.log.notice("Audio buffers: \(self.buffersSeen, privacy: .public), frames \(sampleBuffer.numSamples, privacy: .public), rate \(fmt?.mSampleRate ?? 0, privacy: .public), flags \(fmt?.mFormatFlags ?? 0, privacy: .public), ch \(fmt?.mChannelsPerFrame ?? 0, privacy: .public), level \(self.snapshot.level, privacy: .public)")
        }
        try? sampleBuffer.withAudioBufferList { list, _ in
            guard let buf = list.first, let data = buf.mData else { return }
            let n = Int(buf.mDataByteSize) / MemoryLayout<Float>.size
            let samples = UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self), count: n)
            for x in samples {
                chunk.append(x)
                if chunk.count == 512 {   // ~10.7 ms at 48 kHz
                    analyse(chunk)
                    chunk.removeAll(keepingCapacity: true)
                }
            }
        }
    }

    private func analyse(_ block: [Float]) {
        var sumSq: Double = 0
        var bandSq: [Double] = [0, 0, 0, 0]
        for x in block {
            for i in 0..<4 { lp[i] = coeff[i] * lp[i] + (1 - coeff[i]) * x }
            let b0 = lp[0], b1 = lp[1] - lp[0], b2 = lp[2] - lp[1], b3 = lp[3] - lp[2]
            bandSq[0] += Double(b0 * b0)
            bandSq[1] += Double(b1 * b1)
            bandSq[2] += Double(b2 * b2)
            bandSq[3] += Double(b3 * b3)
            sumSq += Double(x * x)
        }
        let n = Double(block.count)
        let rms = (sumSq / n).squareRoot()

        // Loudness relative to the loudest recent moment (slow-falling peak), so quiet songs still move.
        peak = max(rms, peak * 0.9985, 0.004)
        let level = min(1, rms / peak)

        var bands = [Double](repeating: 0, count: 4)
        for i in 0..<4 {
            let r = (bandSq[i] / n).squareRoot()
            bandPeak[i] = max(r, bandPeak[i] * 0.998, 0.001)
            let target = min(1, r / bandPeak[i])
            // Fast attack, slower release, like a VU meter.
            smoothBands[i] += (target - smoothBands[i]) * (target > smoothBands[i] ? 0.6 : 0.12)
            bands[i] = smoothBands[i]
        }

        // Beat: a jump in bass energy well above its recent average (~0.7 s), at most ~220 BPM.
        let bass = (bandSq[0] + 0.5 * bandSq[1]) / n
        let now = CACurrentMediaTime()
        var beatStrength: Double?
        if bassAverage > 0, bass > bassAverage * 1.45, bass > 1e-7, now - lastBeat > 0.27, rms > 0.002 {
            let jump = min(1, (bass / bassAverage - 1) / 1.6)
            beatStrength = max(0.35, jump) * (0.45 + 0.55 * level)
            lastBeat = now
        }
        bassAverage = bassAverage == 0 ? bass : bassAverage * 0.985 + bass * 0.015

        let finalBands = bands
        let hit = beatStrength
        lock.withLock { s in
            s.active = true
            s.level = level
            s.bands = finalBands
            if let beatStrength = hit {
                s.lastBeat = now
                s.beatStrength = beatStrength
            }
        }
    }
}
