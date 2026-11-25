import AVFoundation
import CoreVideo

/// `Jepret --mixtest <folder>`: uji AudioMix tanpa layar, mic, atau speaker.
/// Membuat MP4 sintetis: video 2 detik + track A (440 Hz stereo, mulai 0 s, meniru suara Mac)
/// + track B (1500 Hz mono, mulai 0,5 s, meniru mic). Lalu mencampur dan memeriksa:
/// 1 track audio, 1 track video dengan jumlah frame sama, durasi sama, dan kedua nada
/// terdengar di waktu yang benar (sinkron).
enum MixTest {
    static let rate = 48_000
    static let seconds = 2.0
    static let fps = 30
    static let micStart = 0.5

    static func run(folder: String) async -> Bool {
        let dir = URL(fileURLWithPath: folder)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("campur-sintetis.mp4")
        do {
            try makeSynthetic(url: url)
            let before = try await stats(url)
            guard before.audioTracks == 2 else { return fail("file sintetis punya \(before.audioTracks) track audio, harusnya 2") }

            try await AudioMix.mixAudioTracks(at: url, volumes: [1, 1])
            let after = try await stats(url)
            guard after.audioTracks == 1 else { return fail("hasil punya \(after.audioTracks) track audio, harusnya 1") }
            guard after.videoTracks == 1 else { return fail("hasil punya \(after.videoTracks) track video") }
            guard after.videoFrames == before.videoFrames else {
                return fail("frame video \(before.videoFrames) → \(after.videoFrames)")
            }
            guard abs(after.duration - before.duration) < 0.05 else {
                return fail(String(format: "durasi %.3f → %.3f", before.duration, after.duration))
            }

            let pcm = try await decodeMono(url)
            guard Double(pcm.count) / Double(rate) > seconds - 0.1 else {
                return fail(String(format: "audio hasil cuma %.2f s", Double(pcm.count) / Double(rate)))
            }
            // Sebelum mic mulai: hanya 440 Hz. Setelahnya: dua-duanya.
            let early = (tone(pcm, 440, 0.1, 0.4), tone(pcm, 1500, 0.1, 0.4))
            let late = (tone(pcm, 440, 1.0, 1.8), tone(pcm, 1500, 1.0, 1.8))
            let summary = String(format: "awal(440=%.3f 1500=%.3f) akhir(440=%.3f 1500=%.3f)", early.0, early.1, late.0, late.1)
            guard early.0 > 0.05, early.1 < early.0 * 0.1 else { return fail("awal salah: \(summary)") }
            guard late.0 > 0.05, late.1 > 0.05 else { return fail("kedua nada tidak ada di akhir: \(summary)") }

            print(String(format: "MIXTEST OK audio=%d→%d video=%d frame=%d→%d durasi=%.3f→%.3f s %@ → %@",
                         before.audioTracks, after.audioTracks, after.videoTracks, before.videoFrames, after.videoFrames,
                         before.duration, after.duration, summary, url.path))
            return true
        } catch {
            return fail(error.localizedDescription)
        }
    }

    private static func fail(_ msg: String) -> Bool {
        FileHandle.standardError.write(Data("MIXTEST GAGAL: \(msg)\n".utf8))
        return false
    }

    // MARK: - File sintetis

    private static func makeSynthetic(url: URL) throws {
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let w = 320, h = 240
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h,
        ])
        video.expectsMediaDataInRealTime = true
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h,
        ])
        writer.add(video)
        func audioInput(_ ch: Int) -> AVAssetWriterInput {
            let a = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: ch,
                AVEncoderBitRateKey: ch == 1 ? 64_000 : 128_000,
            ])
            a.expectsMediaDataInRealTime = true
            writer.add(a)
            return a
        }
        let sys = audioInput(2), mic = audioInput(1)
        guard writer.startWriting() else { throw AudioMix.MixError.failed(writer.error?.localizedDescription ?? "tulis sintetis") }
        writer.startSession(atSourceTime: .zero)

        let frames = Int(seconds * Double(fps))
        let chunk = rate / fps
        for i in 0..<frames {
            let t = CMTime(value: CMTimeValue(i), timescale: CMTimeScale(fps))
            guard let pool = adaptor.pixelBufferPool else { throw AudioMix.MixError.failed("pool") }
            var pb: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb)
            guard let pb else { throw AudioMix.MixError.failed("pixel buffer") }
            CVPixelBufferLockBaseAddress(pb, [])
            memset(CVPixelBufferGetBaseAddress(pb), Int32(i * 4 % 256), CVPixelBufferGetDataSize(pb))
            CVPixelBufferUnlockBaseAddress(pb, [])
            try wait(video)
            adaptor.append(pb, withPresentationTime: t)

            let start = i * chunk
            try wait(sys)
            sys.append(try sine(freq: 440, channels: 2, start: start, count: chunk))
            if Double(start) >= micStart * Double(rate) {
                try wait(mic)
                mic.append(try sine(freq: 1500, channels: 1, start: start, count: chunk))
            }
        }
        video.markAsFinished(); sys.markAsFinished(); mic.markAsFinished()
        writer.endSession(atSourceTime: CMTime(seconds: seconds, preferredTimescale: 600))
        let sem = DispatchSemaphore(value: 0)
        writer.finishWriting { sem.signal() }
        sem.wait()
        guard writer.status == .completed else { throw AudioMix.MixError.failed(writer.error?.localizedDescription ?? "tutup sintetis") }
    }

    private static func wait(_ input: AVAssetWriterInput) throws {
        let deadline = Date().addingTimeInterval(5)
        while !input.isReadyForMoreMediaData {
            if Date() > deadline { throw AudioMix.MixError.failed("writer sintetis macet") }
            usleep(1000)
        }
    }

    private static func sine(freq: Double, channels: Int, start: Int, count: Int) throws -> CMSampleBuffer {
        var samples = [Float](repeating: 0, count: count * channels)
        for n in 0..<count {
            let v = Float(0.3 * sin(2 * .pi * freq * Double(start + n) / Double(rate)))
            for c in 0..<channels { samples[n * channels + c] = v }
        }
        var asbd = AudioStreamBasicDescription(
            mSampleRate: Double(rate), mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: UInt32(4 * channels), mFramesPerPacket: 1, mBytesPerFrame: UInt32(4 * channels),
            mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 32, mReserved: 0)
        var format: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0,
                                       magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
        let bytes = samples.count * 4
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil,
                                           customBlockSource: nil, offsetToData: 0, dataLength: bytes, flags: 0, blockBufferOut: &block)
        guard let format, let block else { throw AudioMix.MixError.failed("buffer audio") }
        samples.withUnsafeBytes { _ = CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes) }
        var out: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: count,
            presentationTimeStamp: CMTime(value: CMTimeValue(start), timescale: CMTimeScale(rate)),
            packetDescriptions: nil, sampleBufferOut: &out)
        guard let out else { throw AudioMix.MixError.failed("sample buffer") }
        return out
    }

    // MARK: - Pemeriksaan

    private struct Stats { var audioTracks = 0, videoTracks = 0, videoFrames = 0; var duration = 0.0 }

    private static func stats(_ url: URL) async throws -> Stats {
        let asset = AVURLAsset(url: url)
        var s = Stats()
        s.audioTracks = try await asset.loadTracks(withMediaType: .audio).count
        let videos = try await asset.loadTracks(withMediaType: .video)
        s.videoTracks = videos.count
        s.duration = try await asset.load(.duration).seconds
        if let v = videos.first {
            let reader = try AVAssetReader(asset: asset)
            let out = AVAssetReaderTrackOutput(track: v, outputSettings: nil)
            reader.add(out)
            reader.startReading()
            while let b = out.copyNextSampleBuffer() { s.videoFrames += CMSampleBufferGetNumSamples(b) }
        }
        return s
    }

    private static func decodeMono(_ url: URL) async throws -> [Float] {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { return [] }
        let reader = try AVAssetReader(asset: asset)
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false,
            AVLinearPCMIsBigEndianKey: false,
        ])
        reader.add(out)
        reader.startReading()
        var pcm: [Float] = []
        while let b = out.copyNextSampleBuffer(), let block = CMSampleBufferGetDataBuffer(b) {
            let n = CMBlockBufferGetDataLength(block) / 4
            var chunk = [Float](repeating: 0, count: n)
            chunk.withUnsafeMutableBytes { _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: n * 4, destination: $0.baseAddress!) }
            pcm += chunk
        }
        return pcm
    }

    /// Amplitudo nada `freq` di rentang waktu (Goertzel), ±0,3 untuk sinus penuh.
    private static func tone(_ pcm: [Float], _ freq: Double, _ from: Double, _ to: Double) -> Double {
        let a = Int(from * Double(rate)), b = min(Int(to * Double(rate)), pcm.count)
        guard b > a else { return 0 }
        let k = 2 * cos(2 * .pi * freq / Double(rate))
        var s1 = 0.0, s2 = 0.0
        for i in a..<b {
            let s0 = Double(pcm[i]) + k * s1 - s2
            s2 = s1; s1 = s0
        }
        let power = s1 * s1 + s2 * s2 - k * s1 * s2
        return 2 * sqrt(max(power, 0)) / Double(b - a)
    }
}
