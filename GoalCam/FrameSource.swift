import AVFoundation
import UIKit

/// Where a camera phone's pictures come from. Callbacks arrive on `queue`, stamped with the phone's steady clock.
protocol FrameSource: AnyObject {
    var queue: DispatchQueue { get }
    var onVideo: ((CMSampleBuffer) -> Void)? { get set }
    var onAudio: ((CMSampleBuffer) -> Void)? { get set }
    var onProblem: ((String?) -> Void)? { get set }
    /// Set before recording: 0 or 180.
    var rotation: CGFloat { get }
    /// Degrees across the picture, when known.
    var fieldOfView: Double? { get }
    /// Holds focus and colour still while filming. Exposure stays free, because daylight changes over a match.
    func hold(_ on: Bool)
    func start()
    func stop()
}

final class CameraSource: NSObject, FrameSource, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    let queue = DispatchQueue(label: "goalcam.frames", qos: .userInitiated)
    let session = AVCaptureSession()
    var onVideo: ((CMSampleBuffer) -> Void)?
    var onAudio: ((CMSampleBuffer) -> Void)?
    var onProblem: ((String?) -> Void)?
    private(set) var rotation: CGFloat = 0
    private(set) var fieldOfView: Double?
    private let control = DispatchQueue(label: "goalcam.camera")
    private let video = AVCaptureVideoDataOutput()
    private let audio = AVCaptureAudioDataOutput()
    private var input: AVCaptureDeviceInput?
    private var configured = false
    private var wanted = false
    private var observers: [NSObjectProtocol] = []

    static var hasWide: Bool { AVCaptureDevice.default(.builtInUltraWideCamera, for: .video, position: .back) != nil }

    func start() {
        Task {
            guard await AVCaptureDevice.requestAccess(for: .video) else {
                self.onProblem?("Camera access is off. Turn it on in Settings.")
                return
            }
            let mic = await AVCaptureDevice.requestAccess(for: .audio)
            control.async {
                self.wanted = true
                if !self.configured { self.configure(mic: mic) }
                if self.configured, !self.session.isRunning { self.session.startRunning() }
            }
        }
    }

    func stop() { control.async { self.wanted = false; self.session.stopRunning() } }

    /// Phones are mounted sideways, but either way up.
    func setRotation(_ angle: CGFloat) { rotation = abs(angle - 180) < 45 ? 180 : 0 }

    private var wide = false
    func use(wide: Bool, done: @escaping () -> Void) {
        control.async {
            self.wide = wide
            defer { done() }
            guard self.configured else { return }
            self.session.beginConfiguration()
            self.setCamera(wide: wide)
            self.session.commitConfiguration()
        }
    }

    private func configure(mic: Bool) {
        session.beginConfiguration()
        session.sessionPreset = .inputPriority
        guard setCamera(wide: wide), session.canAddOutput(video) else {
            session.commitConfiguration()
            onProblem?("The camera couldn't start.")
            return
        }
        video.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
        video.alwaysDiscardsLateVideoFrames = true
        video.setSampleBufferDelegate(self, queue: queue)
        session.addOutput(video)
        if let c = video.connection(with: .video), c.isVideoStabilizationSupported { c.preferredVideoStabilizationMode = .off }
        if mic, let device = AVCaptureDevice.default(for: .audio),
           let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) {
            session.addInput(input)
            audio.setSampleBufferDelegate(self, queue: queue)
            if session.canAddOutput(audio) { session.addOutput(audio) }
        }
        session.commitConfiguration()
        configured = true
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil) { [weak self] _ in
                guard let self else { return }
                self.control.asyncAfter(deadline: .now() + 0.5) { if self.wanted { self.session.startRunning() } }
            },
            center.addObserver(forName: AVCaptureSession.wasInterruptedNotification, object: session, queue: nil) { [weak self] _ in
                self?.onProblem?("Filming is paused. Keep GOAL-CAM open on this phone.")
            },
            center.addObserver(forName: AVCaptureSession.interruptionEndedNotification, object: session, queue: nil) { [weak self] _ in
                self?.onProblem?(nil)
            },
        ]
    }

    @discardableResult private func setCamera(wide: Bool) -> Bool {
        guard let device = AVCaptureDevice.default(wide ? .builtInUltraWideCamera : .builtInWideAngleCamera, for: .video, position: .back),
              let new = try? AVCaptureDeviceInput(device: device) else { return false }
        if let input { session.removeInput(input) }
        guard session.canAddInput(new) else {
            if let input { session.addInput(input) }
            return false
        }
        session.addInput(new)
        input = new
        // 1080p at 60 frames a second, or the fastest it has.
        let formats = device.formats.filter {
            let size = CMVideoFormatDescriptionGetDimensions($0.formatDescription)
            return size.width == 1920 && size.height == 1080
                && CMFormatDescriptionGetMediaSubType($0.formatDescription) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        }
        func top(_ f: AVCaptureDevice.Format) -> Double { f.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0 }
        guard let format = formats.filter({ top($0) >= 60 }).min(by: { top($0) < top($1) }) ?? formats.max(by: { top($0) < top($1) }),
              (try? device.lockForConfiguration()) != nil else { return true }
        device.activeFormat = format
        let duration = CMTime(value: 1, timescale: CMTimeScale(min(60, top(format))))
        device.activeVideoMinFrameDuration = duration
        device.activeVideoMaxFrameDuration = duration
        if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
        // Look past the net rather than at it.
        if device.isAutoFocusRangeRestrictionSupported { device.autoFocusRangeRestriction = .far }
        device.unlockForConfiguration()
        fieldOfView = Double(device.isGeometricDistortionCorrectionEnabled ? format.geometricDistortionCorrectedVideoFieldOfView : format.videoFieldOfView)
        if let c = video.connection(with: .video), c.isVideoStabilizationSupported { c.preferredVideoStabilizationMode = .off }
        return true
    }

    func hold(_ on: Bool) {
        control.async {
            guard let device = self.input?.device, (try? device.lockForConfiguration()) != nil else { return }
            let focus: AVCaptureDevice.FocusMode = on ? .locked : .continuousAutoFocus
            if device.isFocusModeSupported(focus) { device.focusMode = focus }
            let white: AVCaptureDevice.WhiteBalanceMode = on ? .locked : .continuousAutoWhiteBalance
            if device.isWhiteBalanceModeSupported(white) { device.whiteBalanceMode = white }
            device.unlockForConfiguration()
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput buffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        // Session time isn't always the steady clock, so restamp.
        guard let clock = session.synchronizationClock else { return }
        let host = CMClockGetHostTimeClock()
        var stamped = buffer
        if !CFEqual(clock, host) {
            var timing = CMSampleTimingInfo(
                duration: CMSampleBufferGetDuration(buffer),
                presentationTimeStamp: CMSyncConvertTime(CMSampleBufferGetPresentationTimeStamp(buffer), from: clock, to: host),
                decodeTimeStamp: .invalid)
            if output === audio { timing.duration = CMTime(value: 1, timescale: 48000) }
            var copy: CMSampleBuffer?
            CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: buffer, sampleTimingEntryCount: 1,
                                                  sampleTimingArray: &timing, sampleBufferOut: &copy)
            guard let copy else { return }
            stamped = copy
        }
        output === video ? onVideo?(stamped) : onAudio?(stamped)
    }
}

/// A drawn pitch with a moving ball and a beep each second. Used by the practice game and the tests.
final class PracticeSource: FrameSource {
    let queue = DispatchQueue(label: "goalcam.practice", qos: .userInitiated)
    var onVideo: ((CMSampleBuffer) -> Void)?
    var onAudio: ((CMSampleBuffer) -> Void)?
    var onProblem: ((String?) -> Void)?
    let rotation: CGFloat = 0
    let fieldOfView: Double? = nil
    func hold(_ on: Bool) {}
    private let fps = 30
    private var timer: DispatchSourceTimer?
    private var pool: CVPixelBufferPool?
    private var audioTime = CMTime.invalid

    func start() {
        guard timer == nil else { return }
        CVPixelBufferPoolCreate(nil, nil, [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey: 1280, kCVPixelBufferHeightKey: 720,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &pool)
        audioTime = CMClockGetTime(CMClockGetHostTimeClock())
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: 1.0 / Double(fps))
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }
    func stop() { timer?.cancel(); timer = nil }

    private func tick() {
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        if let v = picture(now) { onVideo?(v) }
        while audioTime < now {
            if let a = sound(audioTime) { onAudio?(a) }
            audioTime = audioTime + CMTime(value: 1024, timescale: 48000)
        }
    }

    private func picture(_ time: CMTime) -> CMSampleBuffer? {
        guard let pool else { return nil }
        var out: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out)
        guard let out else { return nil }
        CVPixelBufferLockBaseAddress(out, [])
        defer { CVPixelBufferUnlockBaseAddress(out, []) }
        guard let g = CGContext(data: CVPixelBufferGetBaseAddress(out), width: 1280, height: 720, bitsPerComponent: 8,
                                bytesPerRow: CVPixelBufferGetBytesPerRow(out), space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        g.setFillColor(CGColor(red: 0.16, green: 0.42, blue: 0.62, alpha: 1))
        g.fill(CGRect(x: 0, y: 0, width: 1280, height: 720))
        g.setStrokeColor(CGColor(gray: 1, alpha: 0.9)); g.setLineWidth(6)
        g.stroke(CGRect(x: 140, y: 110, width: 1000, height: 500))
        g.move(to: CGPoint(x: 640, y: 110)); g.addLine(to: CGPoint(x: 640, y: 610)); g.strokePath()
        g.strokeEllipse(in: CGRect(x: 550, y: 270, width: 180, height: 180))
        let f = SamplePositions.frame(at: time.seconds)
        func dot(_ x: Double, _ y: Double, _ r: Double) {
            g.fillEllipse(in: CGRect(x: 140 + x * 25 - r, y: 610 - y * 25 - r, width: r * 2, height: r * 2))
        }
        for p in f.people {
            g.setFillColor(p.team == "A" ? CGColor(red: 1, green: 0.8, blue: 0.2, alpha: 1) : CGColor(gray: 0.95, alpha: 1))
            dot(p.x, p.y, 20)
        }
        g.setFillColor(CGColor(gray: 0.05, alpha: 1))
        if let b = f.ball { dot(b.x, b.y, 10) }

        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: out, formatDescriptionOut: &format)
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: CMTimeScale(fps)), presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard let format else { return nil }
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: out, formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample)
        return sample
    }

    private func sound(_ time: CMTime) -> CMSampleBuffer? {
        var d = AudioStreamBasicDescription(mSampleRate: 48000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
        var format: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &d, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
        let t0 = time.seconds
        var samples = (0..<1024).map { i -> Int16 in
            let t = t0 + Double(i) / 48000
            return t.truncatingRemainder(dividingBy: 1) < 0.05 ? Int16(sin(t * 2 * .pi * 880) * 3000) : 0
        }
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: 2048, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: 2048, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        guard let block, let format else { return nil }
        CMBlockBufferReplaceDataBytes(with: &samples, blockBuffer: block, offsetIntoDestination: 0, dataLength: 2048)
        var out: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1024, presentationTimeStamp: time, packetDescriptions: nil, sampleBufferOut: &out)
        return out
    }
}
