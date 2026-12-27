import AVFoundation

/// Films the whole match in short pieces, so a crash loses seconds and a clip can be cut while filming carries on.
/// Everything here runs on the frame source's queue.
final class Recorder {
    struct Piece: Codable {
        var file: String
        /// This phone's clock.
        var start: Double
        var end: Double
    }
    struct Failure: LocalizedError { var errorDescription: String? }

    private final class Writer {
        let writer: AVAssetWriter
        let video: AVAssetWriterInput
        let audio: AVAssetWriterInput
        let start: CMTime
        var last: CMTime
        var end: CMTime?
        init(writer: AVAssetWriter, video: AVAssetWriterInput, audio: AVAssetWriterInput, start: CMTime) {
            self.writer = writer; self.video = video; self.audio = audio; self.start = start; last = start
        }
    }

    private let queue: DispatchQueue
    private let pieceLength: Double
    private var folder: URL?
    private var rotation: CGFloat = 0
    private var current: Writer?
    /// Waits briefly for sound that arrives after its pictures.
    private var closing: Writer?
    private var cutSoon = false
    private var number = 0
    private var pieces: [Piece] = []
    private var finishing = 0
    var onProblem: ((String) -> Void)?

    init(queue: DispatchQueue, pieceLength: Double = 10) { self.queue = queue; self.pieceLength = pieceLength }

    func start(matchID: String, rotation: CGFloat) {
        queue.async {
            guard self.folder == nil else { return }
            let folder = Files.recording(matchID)
            self.pieces = Self.index(folder)
            self.number = (self.pieces.compactMap { Int($0.file.dropLast(4)) }.max() ?? 0) + 1
            // A piece lost to a crash isn't in the index but its file may still exist.
            while FileManager.default.fileExists(atPath: folder.appendingPathComponent("\(self.number).mov").path) { self.number += 1 }
            self.rotation = rotation
            self.folder = folder
        }
    }

    func stop() {
        queue.async {
            if let c = self.closing { self.close(c) }
            if let c = self.current { c.end = c.last + CMTime(value: 1, timescale: 60); self.close(c) }
            self.closing = nil; self.current = nil; self.folder = nil
        }
    }

    func video(_ buffer: CMSampleBuffer) {
        guard let folder else { return }
        let time = CMSampleBufferGetPresentationTimeStamp(buffer)
        if let c = closing, (time - c.end!).seconds > 0.5 { close(c); closing = nil }
        if let c = current, cutSoon || (time - c.start).seconds >= pieceLength || c.writer.status == .failed {
            if let old = closing { close(old) }
            c.end = time
            closing = c
            current = nil
            cutSoon = false
        }
        if current == nil {
            if number % 6 == 0, Files.freeBytes < 400_000_000 {
                self.folder = nil
                if let c = closing { close(c); closing = nil }
                onProblem?("This phone is out of space, so filming stopped.")
                return
            }
            guard let w = open(buffer, at: time, in: folder) else { onProblem?("This phone couldn't save video."); return }
            current = w
        }
        guard let c = current, c.video.isReadyForMoreMediaData else { return }
        if c.video.append(buffer) { c.last = time }
    }

    func audio(_ buffer: CMSampleBuffer) {
        let from = CMSampleBufferGetPresentationTimeStamp(buffer)
        let to = from + CMSampleBufferGetDuration(buffer)
        if let c = closing, from < c.end!, c.audio.isReadyForMoreMediaData { c.audio.append(buffer) }
        if let c = current, to > c.start, c.audio.isReadyForMoreMediaData { c.audio.append(buffer) }
    }

    private func open(_ buffer: CMSampleBuffer, at time: CMTime, in folder: URL) -> Writer? {
        guard let format = CMSampleBufferGetFormatDescription(buffer) else { return nil }
        let size = CMVideoFormatDescriptionGetDimensions(format)
        let url = folder.appendingPathComponent("\(number).mov")
        number += 1
        guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mov) else { return nil }
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: size.width, AVVideoHeightKey: size.height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 14_000_000,
                AVVideoMaxKeyFrameIntervalDurationKey: 1,
                AVVideoAllowFrameReorderingKey: false,
            ] as [String: Any],
        ])
        video.expectsMediaDataInRealTime = true
        if rotation == 180 {
            video.transform = CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: CGFloat(size.width), ty: CGFloat(size.height))
        }
        // Uncompressed sound joins cleanly between pieces.
        let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
        audio.expectsMediaDataInRealTime = true
        guard writer.canAdd(video), writer.canAdd(audio) else { return nil }
        writer.add(video); writer.add(audio)
        guard writer.startWriting() else { return nil }
        writer.startSession(atSourceTime: time)
        return Writer(writer: writer, video: video, audio: audio, start: time)
    }

    private func close(_ w: Writer) {
        guard let end = w.end, let folder = folder ?? w.writer.outputURL.deletingLastPathComponent() as URL?,
              w.writer.status == .writing else { return }
        w.video.markAsFinished(); w.audio.markAsFinished()
        w.writer.endSession(atSourceTime: end)
        finishing += 1
        w.writer.finishWriting {
            self.queue.async {
                self.finishing -= 1
                guard w.writer.status == .completed else { return }
                self.pieces.append(.init(file: w.writer.outputURL.lastPathComponent, start: w.start.seconds, end: end.seconds))
                self.pieces.sort { $0.start < $1.start }
                try? JSONEncoder().encode(self.pieces).write(to: folder.appendingPathComponent("index.json"), options: .atomic)
            }
        }
    }

    static func index(_ folder: URL) -> [Piece] {
        (try? JSONDecoder().decode([Piece].self, from: Data(contentsOf: folder.appendingPathComponent("index.json")))) ?? []
    }

    /// Cuts part of the match, waiting for it to be filmed first. Times are on this phone's clock.
    func clip(matchID: String, from: Double, to: Double) async throws -> (url: URL, start: Double, duration: Double) {
        let wait = to - localNow()
        if wait > 0 { try await Task.sleep(for: .seconds(wait)) }
        var found: [Piece] = []
        for attempt in 0..<60 {
            let done = await withCheckedContinuation { (reply: CheckedContinuation<Bool, Never>) in
                queue.async {
                    let live = self.current.map { $0.start.seconds < to } ?? false
                    if live, attempt == 0 { self.cutSoon = true }
                    found = self.folder?.lastPathComponent == Files.safe(matchID) ? self.pieces : Self.index(Files.recording(matchID))
                    reply.resume(returning: !live && self.closing == nil && self.finishing == 0)
                }
            }
            if done || (found.last?.end ?? 0) >= to { break }
            try await Task.sleep(for: .milliseconds(150))
        }
        return try await Self.join(found, folder: Files.recording(matchID), from: from, to: to)
    }

    /// If filming stopped partway, keeps only what came after, so times in the clip stay true.
    static func unbroken(_ pieces: [Piece]) -> [Piece] {
        var run: [Piece] = []
        for p in pieces.sorted(by: { $0.start < $1.start }) {
            if let last = run.last, p.start - last.end > 0.2 { run = [] }
            run.append(p)
        }
        return run
    }

    static func join(_ pieces: [Piece], folder: URL, from: Double, to: Double) async throws -> (url: URL, start: Double, duration: Double) {
        let parts = unbroken(pieces.filter { $0.end > from && $0.start < to })
        guard let first = parts.first else { throw Failure(errorDescription: "This phone wasn't filming then.") }
        let movie = AVMutableComposition()
        guard let video = movie.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let audio = movie.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw Failure(errorDescription: "The clip couldn't be made.") }
        var cursor = CMTime.zero
        for p in parts {
            let asset = AVURLAsset(url: folder.appendingPathComponent(p.file))
            guard let v = try await asset.loadTracks(withMediaType: .video).first else { continue }
            let whole = try await v.load(.timeRange)
            let a = CMTime(seconds: max(0, from - p.start), preferredTimescale: 48000)
            let b = CMTimeMinimum(CMTime(seconds: to - p.start, preferredTimescale: 48000), whole.end)
            guard b > a else { continue }
            let range = CMTimeRange(start: a, end: b)
            try video.insertTimeRange(range, of: v, at: cursor)
            if cursor == .zero { video.preferredTransform = try await v.load(.preferredTransform) }
            if let s = try await asset.loadTracks(withMediaType: .audio).first {
                let r = range.intersection(try await s.load(.timeRange))
                if r.duration > .zero { try? audio.insertTimeRange(r, of: s, at: cursor + (r.start - a)) }
            }
            cursor = cursor + range.duration
        }
        guard cursor > .zero else { throw Failure(errorDescription: "This phone wasn't filming then.") }
        if audio.segments.isEmpty { movie.removeTrack(audio) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        guard let export = AVAssetExportSession(asset: movie, presetName: AVAssetExportPresetPassthrough) else {
            throw Failure(errorDescription: "The clip couldn't be made.")
        }
        export.outputURL = url
        export.outputFileType = .mov
        await export.export()
        guard export.status == .completed else { throw export.error ?? Failure(errorDescription: "The clip couldn't be made.") }
        return (url, max(from, first.start), cursor.seconds)
    }
}

enum Reel {
    /// Each goal in full from behind the net, then the finish again from the other angles.
    static func make(_ match: Match) async throws -> URL {
        let folder = Files.match(match.id)
        let movie = AVMutableComposition()
        guard let video = movie.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let audio = movie.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw Recorder.Failure(errorDescription: "The highlights couldn't be made.") }
        let canvas = CGSize(width: 1920, height: 1080)
        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: video)
        var cursor = CMTime.zero
        for goal in match.goals.sorted(by: { $0.time < $1.time }) {
            for (i, clip) in goal.orderedClips.enumerated() {
                let asset = AVURLAsset(url: folder.appendingPathComponent(clip.file))
                guard let v = try? await asset.loadTracks(withMediaType: .video).first else { continue }
                let whole = try await v.load(.timeRange)
                let moment = goal.time - clip.start
                let range = i == 0 ? whole : whole.intersection(CMTimeRange(
                    start: CMTime(seconds: max(0, moment - 7), preferredTimescale: 600),
                    end: CMTime(seconds: moment + 2, preferredTimescale: 600)))
                guard range.duration > .zero else { continue }
                try video.insertTimeRange(range, of: v, at: cursor)
                if let s = try? await asset.loadTracks(withMediaType: .audio).first {
                    let r = range.intersection(try await s.load(.timeRange))
                    if r.duration > .zero { try? audio.insertTimeRange(r, of: s, at: cursor + (r.start - range.start)) }
                }
                let size = try await v.load(.naturalSize)
                let fit = min(canvas.width / size.width, canvas.height / size.height)
                layer.setTransform(try await v.load(.preferredTransform).concatenating(CGAffineTransform(scaleX: fit, y: fit)), at: cursor)
                cursor = cursor + range.duration
            }
        }
        guard cursor > .zero else { throw Recorder.Failure(errorDescription: "There are no clips to join yet.") }
        if audio.segments.isEmpty { movie.removeTrack(audio) }
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: cursor)
        instruction.layerInstructions = [layer]
        let picture = AVMutableVideoComposition()
        picture.instructions = [instruction]
        picture.renderSize = canvas
        picture.frameDuration = CMTime(value: 1, timescale: 60)
        guard let export = AVAssetExportSession(asset: movie, presetName: AVAssetExportPreset1920x1080) else {
            throw Recorder.Failure(errorDescription: "The highlights couldn't be made.")
        }
        let url = folder.appendingPathComponent("Highlights.mp4")
        try? FileManager.default.removeItem(at: url)
        export.videoComposition = picture
        export.outputURL = url
        export.outputFileType = .mp4
        await export.export()
        guard export.status == .completed else { throw export.error ?? Recorder.Failure(errorDescription: "The highlights couldn't be made.") }
        return url
    }
}
