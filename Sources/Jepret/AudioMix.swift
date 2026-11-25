import AVFoundation

/// Menggabung beberapa track audio di satu MP4 jadi SATU track AAC stereo.
/// Video disalin apa adanya (tanpa encode ulang), jadi cepat dan tidak menurunkan kualitas.
/// Dipakai setelah rekam "Suara Mac + Mikrofon": selama merekam suara Mac & mic ditulis ke
/// dua track terpisah (waktu keduanya dari jam yang sama), lalu dicampur di sini supaya
/// terdengar di semua pemutar (banyak pemutar/WhatsApp hanya memutar track audio pertama).
enum AudioMix {
    /// Volume per track, urut sesuai track audio di file (0 = suara Mac, 1 = mic).
    /// Suara Mac sedikit diturunkan supaya suara bicara tidak tenggelam.
    static let defaultVolumes: [Float] = [0.75, 1.0]

    static func mixAudioTracks(at url: URL, volumes: [Float] = defaultVolumes) async throws {
        let asset = AVURLAsset(url: url)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard audioTracks.count >= 2 else { return }
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let duration = try await asset.load(.duration)

        let tmp = url.deletingLastPathComponent().appendingPathComponent(".jepret-campur-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = CMTimeRange(start: .zero, duration: duration)
        let writer = try AVAssetWriter(outputURL: tmp, fileType: .mp4)
        var pairs: [(AVAssetReaderOutput, AVAssetWriterInput)] = []

        for track in videoTracks {
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { throw MixError.failed("reader video") }
            reader.add(output)
            let hint = try await track.load(.formatDescriptions).first
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: hint)
            input.transform = try await track.load(.preferredTransform)
            input.expectsMediaDataInRealTime = false
            guard writer.canAdd(input) else { throw MixError.failed("writer video") }
            writer.add(input)
            pairs.append((output, input))
        }

        let mixOutput = AVAssetReaderAudioMixOutput(audioTracks: audioTracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false,
            AVLinearPCMIsBigEndianKey: false,
        ])
        let mix = AVMutableAudioMix()
        mix.inputParameters = audioTracks.enumerated().map { i, track in
            let p = AVMutableAudioMixInputParameters(track: track)
            p.setVolume(i < volumes.count ? volumes[i] : 1, at: .zero)
            return p
        }
        mixOutput.audioMix = mix
        guard reader.canAdd(mixOutput) else { throw MixError.failed("reader audio") }
        reader.add(mixOutput)
        let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 160_000,
        ])
        audioInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(audioInput) else { throw MixError.failed("writer audio") }
        writer.add(audioInput)
        pairs.append((mixOutput, audioInput))

        guard reader.startReading() else { throw MixError.failed(reader.error?.localizedDescription ?? "mulai baca") }
        guard writer.startWriting() else { throw MixError.failed(writer.error?.localizedDescription ?? "mulai tulis") }
        writer.startSession(atSourceTime: .zero)

        let group = DispatchGroup()
        for (i, (output, input)) in pairs.enumerated() {
            group.enter()
            let pump = Pump(output: output, input: input, reader: reader, group: group)
            input.requestMediaDataWhenReady(on: DispatchQueue(label: "jepret.campur.\(i)"), using: { pump.run() })
        }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            group.notify(queue: .global()) { done.resume() }
        }

        if reader.status == .failed || writer.status == .failed {
            writer.cancelWriting()
            throw MixError.failed(reader.error?.localizedDescription ?? writer.error?.localizedDescription ?? "-")
        }
        writer.endSession(atSourceTime: duration)
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw MixError.failed(writer.error?.localizedDescription ?? "tutup file")
        }
        // Ganti file asli secara atomik; kalau gagal, file asli (2 track) tetap utuh.
        _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
    }

    /// Salin sampel dari satu output reader ke satu input writer sampai habis.
    private final class Pump: @unchecked Sendable {
        let output: AVAssetReaderOutput
        let input: AVAssetWriterInput
        let reader: AVAssetReader
        let group: DispatchGroup
        private var done = false

        init(output: AVAssetReaderOutput, input: AVAssetWriterInput, reader: AVAssetReader, group: DispatchGroup) {
            self.output = output
            self.input = input
            self.reader = reader
            self.group = group
        }

        func run() {
            while !done && input.isReadyForMoreMediaData {
                guard reader.status == .reading, let buffer = output.copyNextSampleBuffer() else { return finish() }
                if !input.append(buffer) {
                    reader.cancelReading()
                    return finish()
                }
            }
        }

        private func finish() {
            guard !done else { return }
            done = true
            input.markAsFinished()
            group.leave()
        }
    }

    enum MixError: LocalizedError {
        case failed(String)
        var errorDescription: String? {
            if case .failed(let m) = self { return "Gagal menggabung suara: \(m)" }
            return nil
        }
    }
}
