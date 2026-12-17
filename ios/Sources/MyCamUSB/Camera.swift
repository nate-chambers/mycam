import AVFoundation
import Foundation
import Photos
import SwiftUI

struct Lens: Identifiable, Equatable {
    let id: String
    let name: String
    let front: Bool
    let shortName: String

    init(_ lens: AVCaptureDevice) {
        id = lens.uniqueID
        name = lens.localizedName
        front = lens.position == .front
        switch lens.deviceType {
        case .builtInUltraWideCamera: shortName = "0.5×"
        case .builtInTelephotoCamera: shortName = "Tele"
        default: shortName = front ? "Front" : "1×"
        }
    }
}

enum FocusMode: String {
    case fixed, auto, focusing, locked
}

struct Display {
    var mode = CameraMode.usb
    var capture = CaptureState.idle
    var sound = false
    var previewSize = CGSize.zero
    var previewRotation: CGFloat = 0
    var feedback = ""
    var connected = false
    var status = "Waiting for PC"
    var running = false
    var live = false
    var black = false
    var lenses: [Lens] = []
    var lens = ""
    var quality = "1080"
    var outputQuality = "1080"
    var focusMode = FocusMode.fixed
    var autoFocus = false
    var manualFocus = false
    var lensPosition = 0.0
    var fNumber = 0.0
    var preferredRate = 60
    var rate = 60
    var delivered = 0
    var exposure = 0.0, evMin = -2.0, evMax = 2.0
    var brightness = 0.0, contrast = 0.0
    var pointFocus = false
    var zoom: Double = 1
    var zoomMax: Double = 1
    var angle: CGFloat = 90
    var size = ""
    var target: CGPoint?
    var targetID = 0
    var message = ""
}

// Camera setup, VideoToolbox and USB I/O are serialized off the main thread.
final class Camera: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()
    @Published private(set) var display = Display()
    private let queue = DispatchQueue(label: "MyCam.capture", qos: .userInitiated)
    private let output = AVCaptureVideoDataOutput()
    private let photos = AVCapturePhotoOutput()
    private let audio = AVCaptureAudioDataOutput()
    private var photo: PhotoCapture?
    private var movie: MovieRecorder?
    private var unsaved: LocalMedia?
    private var wantsSound = true
    private var saveTask = UIBackgroundTaskIdentifier.invalid
    private lazy var cable = Cable(queue: queue)
    private lazy var encoder = Encoder(queue: queue, cable: cable)
    private let adjustments = ImageAdjustments()
    private var nextFocusRead = 0.0
    private weak var renderer: AVSampleBufferVideoRenderer?
    private var state = Display()
    private var device: AVCaptureDevice?
    private var devices: [AVCaptureDevice] = []
    private var active = false
    private var landscapeAngle: CGFloat = 0
    private var portrait = true
    private var wantsCamera = false
    private var sampleStart = 0.0, sampleCount = 0, sentAtStart = 0
    private var lastPreview = 0.0
    private var fast4K: Bool { state.mode != .photo && state.outputQuality == "2160" && state.rate == 60 }
    private var available: Bool { active && (state.mode != .usb || cable.connected) }
    private var linearBuffers: Bool { state.brightness != 0 || state.contrast != 0 }
    private var pixels = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    private var zoomLimit: Double { min(10, Double(device?.maxAvailableVideoZoomFactor ?? 1)) }

    private func publish() {
        let value = state
        DispatchQueue.main.async { [self] in
            self.display = value
            UIApplication.shared.isIdleTimerDisabled = value.running
            let saving = value.capture == .saving || value.capture == .photographing
            if saving && self.saveTask == .invalid {
                self.saveTask = UIApplication.shared.beginBackgroundTask(withName: "Save capture") { [weak self] in
                    self?.endSaveTask()
                }
            } else if !saving { self.endSaveTask() }
        }
    }

    @MainActor private func endSaveTask() {
        guard saveTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(saveTask)
        saveTask = .invalid
    }

    func foreground(_ enabled: Bool) {
        queue.async { [weak self] in
            guard let self, self.active != enabled else { return }
            self.active = enabled
            if enabled {
                self.cable.onMessage = { [weak self] message in
                    guard self?.state.mode == .usb else { return }
                    self?.command(message)
                }
                self.cable.onStatus = { [weak self] connected, text in
                    guard let self, self.state.mode == .usb else { return }
                    self.state.connected = connected
                    self.state.status = text
                    if !connected { self.stop() } else { self.encoder.allowHEVC = true }
                    self.publish()
                }
                self.encoder.onSize = { [weak self] size in
                    self?.state.size = size
                    self?.publish()
                }
                let saved = UserDefaults.standard.string(forKey: "quality") ?? "1080"
                self.state.quality = saved == "max" ? "2160" : ["1080", "1440", "2160"].contains(saved) ? saved : "1080"
                self.state.preferredRate = UserDefaults.standard.integer(forKey: "fps") == 30 ? 30 : 60
                self.publish()
                if self.state.mode == .usb { self.cable.listen() }
                else { self.openCamera() }
            } else {
                self.stop()
                self.cable.shutdown()
            }
        }
    }

    func select(_ mode: CameraMode) {
        queue.async {
            guard self.active, self.state.capture == .idle, mode != self.state.mode else { return }
            let switchingPage = mode == .usb || self.state.mode == .usb
            if switchingPage { self.stop() }
            self.state.mode = mode
            self.state.message = ""
            self.state.feedback = ""
            if mode == .usb {
                self.cable.listen()
                self.publish()
            } else {
                if switchingPage {
                    self.cable.shutdown()
                    self.state.connected = false
                    self.state.status = "Waiting for PC"
                }
                if self.state.running, let lens = self.device { self.configure(lens) }
                else { self.openCamera() }
            }
        }
    }

    func start() {
        queue.async { self.openCamera() }
    }

    private func openCamera() {
        guard available, !wantsCamera else { return }
        wantsCamera = true
        state.message = ""
        publish()
        AVCaptureDevice.requestAccess(for: .video) { granted in
            self.queue.async {
                guard self.available, self.wantsCamera, !self.state.running else { return }
                guard granted else {
                    self.fail("Allow camera access in Settings → MyCam USB.")
                    return
                }
                self.devices = AVCaptureDevice.DiscoverySession(
                    deviceTypes: [.builtInWideAngleCamera, .builtInUltraWideCamera, .builtInTelephotoCamera],
                    mediaType: .video, position: .unspecified).devices.filter {
                        $0.position == .back || ($0.position == .front && $0.deviceType == .builtInWideAngleCamera)
                    }
                self.state.lenses = self.devices.map(Lens.init)
                let previous = self.devices.first { $0.uniqueID == self.state.lens }
                let back = self.devices.first { $0.position == .back && $0.deviceType == .builtInWideAngleCamera }
                guard let lens = previous ?? back ?? self.devices.first else {
                    self.fail("No camera is available.")
                    return
                }
                self.configure(lens)
            }
        }
    }

    func interrupted() {
        queue.async {
            if self.state.mode != .usb && self.state.running {
                self.fail("Camera interrupted. Try again when the camera is available.")
            }
        }
    }

    private func fail(_ text: String) {
        state.message = text
        if cable.connected { cable.send(["type": "notice", "text": text]) }
        stop()
    }

    private func stop() {
        wantsCamera = false
        if movie != nil { finishMovie() }
        if state.capture == .requestingMic || state.capture == .requestingPhotos { state.capture = .idle }
        if session.isRunning { session.stopRunning() }
        encoder.reset()
        renderer?.flush()
        adjustments.releaseBuffers()
        state.running = false
        state.previewSize = .zero
        state.focusMode = .fixed
        state.live = false
        state.black = false
        state.size = ""
        state.target = nil
        if cable.connected { cable.send(["type": "stop"]) }
        publish()
    }

    private func videoFormat(for lens: AVCaptureDevice) -> (AVCaptureDevice.Format, Int)? {
        // Preserve the selected resolution before falling back to a smaller one.
        // For 1440p the camera's scaler reduces a 4K sensor image before encoding.
        let heights = state.quality == "1080" ? [1080] : state.quality == "1440" ? [1440,2160,1080] : [2160,1080]
        for height in heights {
            let formats = lens.formats.filter {
                let size = $0.formatDescription.dimensions
                return size.height == height && size.width == height * 16 / 9
                    && CMFormatDescriptionGetMediaSubType($0.formatDescription) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            }
            for rate in (state.preferredRate == 60 ? [60,30] : [30]) {
                let supported = formats.filter { format in
                    format.videoSupportedFrameRateRanges.contains {
                        $0.minFrameRate <= Double(rate) && $0.maxFrameRate >= Double(rate)
                    }
                }
                if let format = supported.first(where: { !$0.isVideoBinned }) ?? supported.first {
                    return (format, rate)
                }
            }
        }
        return nil
    }

    // Caller holds the configuration lock.
    private func applyExposure(_ lens: AVCaptureDevice, _ value: Double) {
        state.exposure = min(state.evMax, max(state.evMin, value))
        if state.evMin < state.evMax {
            lens.setExposureTargetBias(Float(state.exposure), completionHandler: nil)
        }
    }

    // Caller holds the configuration lock. Positions are specific to one lens.
    private func configureFocus(_ lens: AVCaptureDevice) {
        state.fNumber = Double(lens.lensAperture)
        state.autoFocus = lens.isFocusModeSupported(.continuousAutoFocus)
        state.pointFocus = lens.isFocusPointOfInterestSupported && lens.isFocusModeSupported(.autoFocus)
        state.manualFocus = lens.isFocusModeSupported(.locked) && lens.isLockingFocusWithCustomLensPositionSupported
        if lens.isFocusModeSupported(.autoFocus) || state.autoFocus {
            lens.automaticallyAdjustsFaceDrivenAutoFocusEnabled = false
            lens.isFaceDrivenAutoFocusEnabled = false
        }
        if state.focusMode == .locked, state.lens == lens.uniqueID, state.manualFocus {
            // Keep the same focus when the frame rate or resolution changes.
            applyFocus(lens, position: state.lensPosition)
        } else {
            applyFocus(lens, position: nil)
        }
    }

    private func applyFocus(_ lens: AVCaptureDevice, position: Double?) {
        state.target = nil
        nextFocusRead = .infinity
        if let position {
            guard lens.isLockingFocusWithCustomLensPositionSupported, (0...1).contains(position) else { return }
            lens.setFocusModeLocked(lensPosition: Float(position), completionHandler: nil)
            state.lensPosition = position
            state.focusMode = .locked
        } else {
            state.lensPosition = Double(lens.lensPosition)
            if state.autoFocus {
                if lens.isFocusPointOfInterestSupported { lens.focusPointOfInterest = CGPoint(x: 0.5, y: 0.5) }
                lens.focusMode = .continuousAutoFocus
                state.focusMode = .auto
                nextFocusRead = 0
            } else {
                state.focusMode = state.pointFocus || state.manualFocus ? .locked : .fixed
            }
        }
    }

    private func setFocus(position: Double?) {
        guard let lens = device else { return }
        do {
            try lens.lockForConfiguration()
            defer { lens.unlockForConfiguration() }
            applyFocus(lens, position: position)
        } catch {
            focusError("Could not adjust focus on this lens.")
        }
        sync()
    }

    // Track the physical position during AF so fine adjustments start at the
    // current focus. Stop polling once the one-shot focus scan has locked.
    private func readFocus(_ now: Double) {
        guard let lens = device else { return }
        let position = Double(lens.lensPosition)
        if state.focusMode == .focusing && lens.focusMode == .locked {
            state.focusMode = .locked
            nextFocusRead = .infinity
        } else {
            nextFocusRead = now + (state.focusMode == .focusing ? 0.05 : 0.2)
            guard abs(position - state.lensPosition) >= 0.001 else { return }
        }
        state.lensPosition = position
        sync()
    }

    func attach(_ renderer: AVSampleBufferVideoRenderer) {
        queue.async { self.renderer = renderer }
    }

    func toggleSound() {
        queue.async {
            guard self.state.mode == .video, self.state.running, self.state.capture == .idle,
                  let lens = self.device else { return }
            self.wantsSound = !self.state.sound
            self.configure(lens)
        }
    }

    private func connectMicrophone() -> Bool {
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
              let mic = AVCaptureDevice.default(for: .audio),
              let input = try? AVCaptureDeviceInput(device: mic), session.canAddInput(input) else { return false }
        session.addInput(input)
        guard session.canAddOutput(audio) else { session.removeInput(input); return false }
        audio.setSampleBufferDelegate(self, queue: queue)
        session.addOutput(audio)
        return true
    }

    private func configure(_ lens: AVCaptureDevice) {
        guard available, wantsCamera, movie == nil else { return }
        if state.mode == .video && wantsSound && AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            state.capture = .requestingMic
            publish()
            AVCaptureDevice.requestAccess(for: .audio) { _ in
                self.queue.async {
                    guard self.state.mode == .video, self.state.capture == .requestingMic else { return }
                    self.state.capture = .idle
                    self.configure(lens)
                }
            }
            return
        }
        guard let input = try? AVCaptureDeviceInput(device: lens) else {
            fail("This lens is in use. Close other camera apps and try again.")
            return
        }
        if session.isRunning { session.stopRunning() }
        encoder.reset()
        renderer?.flush()
        adjustments.releaseBuffers()
        if state.mode == .usb { cable.send(["type": "stop"]) }
        state.message = ""
        state.live = false
        state.size = ""
        state.previewSize = .zero
        state.target = nil
        sampleStart = 0
        encoder.clearStats()
        session.beginConfiguration()
        if session.outputs.contains(output) {
            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
        }
        for old in session.inputs { session.removeInput(old) }
        for old in session.outputs { session.removeOutput(old) }
        session.sessionPreset = state.mode == .photo ? .photo : .high
        guard session.canAddInput(input) else {
            session.commitConfiguration()
            fail("Could not open this lens.")
            return
        }
        session.addInput(input)
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
        guard session.canAddOutput(output) else {
            session.commitConfiguration()
            fail("Could not start video output.")
            return
        }
        session.addOutput(output)
        state.sound = false
        if state.mode == .video && wantsSound {
            state.sound = connectMicrophone()
            if !state.sound {
                wantsSound = false
                feedback("Recording without sound. Check Microphone in Settings → MyCam USB.")
            }
        }
        if state.mode == .photo {
            guard session.canAddOutput(photos) else {
                session.commitConfiguration()
                fail("This camera couldn't start photo capture. Try another lens.")
                return
            }
            session.addOutput(photos)
            photos.maxPhotoQualityPrioritization = .quality
            if let largest = lens.activeFormat.supportedMaxPhotoDimensions.max(by: {
                $0.width * $0.height < $1.width * $1.height
            }) {
                photos.maxPhotoDimensions = largest
            }
        }
        let zoom = lens.uniqueID == state.lens ? state.zoom : 1
        let video = state.mode == .photo ? nil : videoFormat(for: lens)
        guard video != nil || state.mode == .photo else {
            session.commitConfiguration()
            fail("No compatible video format. Try another lens.")
            return
        }
        do {
            try lens.lockForConfiguration()
            defer { lens.unlockForConfiguration() }
            // A preset may choose a 30 fps format. Pin the format and both
            // durations in one transaction before starting video output.
            if let (format, fps) = video {
                lens.activeFormat = format
                if #available(iOS 18.0, *), lens.isAutoVideoFrameRateEnabled {
                    lens.isAutoVideoFrameRateEnabled = false
                }
                let frame = CMTime(value: 1, timescale: CMTimeScale(fps))
                lens.activeVideoMinFrameDuration = frame
                lens.activeVideoMaxFrameDuration = frame
                state.outputQuality = String(min(Int(state.quality) ?? 1080, Int(format.formatDescription.dimensions.height)))
                state.rate = fps
            }
            if lens.isExposureModeSupported(.continuousAutoExposure) { lens.exposureMode = .continuousAutoExposure }
            state.evMin = max(-2, Double(lens.minExposureTargetBias))
            state.evMax = min(2, Double(lens.maxExposureTargetBias))
            applyExposure(lens, state.exposure)
            device = lens
            state.zoomMax = zoomLimit
            state.zoom = max(1, min(zoom, state.zoomMax))
            lens.videoZoomFactor = state.zoom
            configureFocus(lens)
        } catch {
            session.commitConfiguration()
            fail("Could not configure the lens. Try another camera.")
            return
        }
        state.lens = lens.uniqueID
        state.delivered = 0
        encoder.fps = state.rate
        rotateOutput()
        session.commitConfiguration()
        if state.mode == .usb && state.preferredRate != state.rate {
            cable.send(["type": "notice", "text": "This lens and resolution support 30 fps. Try another lens or resolution for 60."])
        }
        state.running = true
        sync()
        session.startRunning()
        if !session.isRunning { fail("Camera interrupted. Reopen MyCam USB.") }
    }

    // A compressed surface can pass directly from the ISP to VideoToolbox.
    // The CPU brightness/contrast filter needs a linear, addressable Y plane.
    private func selectPixels() -> OSType {
        if state.mode == .usb && fast4K && !linearBuffers {
            let available = output.availableVideoPixelFormatTypes
            for type in [kCVPixelFormatType_Lossy_420YpCbCr8BiPlanarVideoRange,
                         kCVPixelFormatType_Lossless_420YpCbCr8BiPlanarVideoRange] where available.contains(type) {
                return type
            }
        }
        return kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    }

    private var outputAngle: CGFloat {
        portrait ? 90 : (device?.position == .front ? 180 - landscapeAngle : landscapeAngle)
    }

    private func rotateOutput() {
        let angle = outputAngle
        pixels = selectPixels()
        let native: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: pixels]
        // Clear the previous dimensions before changing orientation. AVFoundation
        // validates both axes against the current sensor and connection.
        output.automaticallyConfiguresOutputBufferDimensions = false
        output.deliversPreviewSizedOutputBuffers = state.mode == .photo
        output.videoSettings = native
        let outputs: [AVCaptureOutput] = state.mode == .photo ? [output, photos] : [output]
        for target in outputs {
            guard let link = target.connection(with: .video), link.isVideoRotationAngleSupported(angle) else { continue }
            link.videoRotationAngle = angle
            if link.isVideoMirroringSupported {
                link.automaticallyAdjustsVideoMirroring = false
                link.isVideoMirrored = false
            }
            if state.mode != .photo && state.outputQuality == "1440" {
                var settings = native
                settings[kCVPixelBufferWidthKey as String] = angle == 90 ? 1440 : 2560
                settings[kCVPixelBufferHeightKey as String] = angle == 90 ? 2560 : 1440
                output.videoSettings = settings
            }
        }
        state.angle = angle
        state.previewSize = .zero
        state.previewRotation = 0
    }

    private func updateOrientation() {
        guard state.running, state.capture != .requestingMic else { return }
        // Rotate only the viewfinder while a capture has a fixed orientation.
        if movie != nil || photo != nil {
            state.previewRotation = outputAngle - state.angle
            publish()
            return
        }
        guard state.angle != outputAngle else { return }
        session.beginConfiguration()
        rotateOutput()
        session.commitConfiguration()
        publish()
    }

    func orientation(_ orientation: UIInterfaceOrientation) {
        queue.async {
            self.portrait = !orientation.isLandscape
            self.landscapeAngle = orientation == .landscapeLeft ? 180 : 0
            self.updateOrientation()
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard state.running, available else { return }
        if output === audio {
            if movie?.append(sample, isAudio: true) == false { finishMovie() }
            return
        }
        // A camera change may leave a callback queued from the removed input.
        guard connection === output.connection(with: .video) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if now >= nextFocusRead { readFocus(now) }
        guard let frame = adjustments.process(sample), let buffer = frame.imageBuffer else { return }
        let size = CGSize(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
        guard state.mode == .photo || (size.height > size.width) == (state.angle == 90) else { return }
        if state.previewSize != size {
            state.previewSize = size
            publish()
        }
        if state.mode == .usb { stream(frame, now: now) }
        else if movie?.append(frame, isAudio: false) == false { finishMovie() }
        // At 4K60 keep just the local display near 30 Hz.
        if !state.black, (!fast4K || now - lastPreview >= 0.026), let renderer {
            lastPreview = now
            if renderer.requiresFlushToResumeDecoding || renderer.status == .failed { renderer.flush() }
            if renderer.isReadyForMoreMediaData { renderer.enqueue(frame) }
        }
    }

    private func stream(_ frame: CMSampleBuffer, now: Double) {
        if sampleStart == 0 {
            sampleStart = now
            sampleCount = 0
            sentAtStart = encoder.sent
        }
        let elapsed = now - sampleStart
        if elapsed >= 1 {
            cable.send(["type": "rates", "camera": Int((Double(sampleCount) / elapsed).rounded()),
                        "encoded": Int((Double(encoder.sent - sentAtStart) / elapsed).rounded()),
                        "usbSkips": encoder.cableSkips, "encoderSkips": encoder.encoderSkips, "drops": encoder.drops,
                        "compressed": pixels != kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                        "thermal": ProcessInfo.processInfo.thermalState.rawValue])
            encoder.clearStats()
            sampleStart = now
            sampleCount = 0
            sentAtStart = encoder.sent
        }
        sampleCount += 1
        encoder.push(frame)
    }

    private func feedback(_ text: String) {
        state.feedback = text
        publish()
        queue.asyncAfter(deadline: .now() + 4) {
            guard self.state.feedback == text else { return }
            self.state.feedback = ""
            self.publish()
        }
    }

    func shutter() {
        queue.async {
            guard self.state.running, self.state.mode != .usb else { return }
            if self.movie != nil { self.finishMovie(); return }
            guard self.state.capture == .idle, self.state.previewSize != .zero else { return }
            self.state.feedback = ""
            if PHPhotoLibrary.authorizationStatus(for: .addOnly) == .authorized {
                self.capture()
                return
            }
            self.state.capture = .requestingPhotos
            self.publish()
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
                self.queue.async {
                    guard self.state.running, self.state.capture == .requestingPhotos else { return }
                    self.state.capture = .idle
                    guard status == .authorized || status == .limited else {
                        self.feedback("Allow MyCam USB to add to Photos in Settings before capturing.")
                        return
                    }
                    self.capture()
                }
            }
        }
    }

    private func capture() {
        guard state.previewSize != .zero, session.isRunning else {
            feedback("Camera isn't ready. Try again.")
            return
        }
        switch state.mode {
        case .usb: return
        case .photo:
            let settings = AVCapturePhotoSettings()
            settings.maxPhotoDimensions = photos.maxPhotoDimensions
            settings.photoQualityPrioritization = .quality
            let shot = PhotoCapture(brightness: state.brightness, contrast: state.contrast) { media in
                self.queue.async {
                    self.photo = nil
                    self.updateOrientation()
                    self.save(media)
                }
            }
            state.capture = .photographing
            photo = shot
            photos.capturePhoto(with: settings, delegate: shot)
        case .video:
            do {
                movie = try MovieRecorder(width: Int(state.previewSize.width), height: Int(state.previewSize.height),
                                          fps: state.rate, sound: state.sound)
                state.capture = .recording(Date())
            } catch {
                feedback("Couldn't start recording. \(error.localizedDescription)")
                return
            }
        }
        publish()
    }

    private func finishMovie() {
        guard let recording = movie else { return }
        movie = nil
        state.capture = .saving
        publish()
        recording.finish { media in self.queue.async { self.save(media) } }
        if wantsCamera { updateOrientation() }
    }

    private func save(_ media: LocalMedia?) {
        guard let media else {
            state.capture = .idle
            feedback("Capture failed. Check available storage and try again.")
            return
        }
        state.capture = .saving
        publish()
        media.save { success, error in
            self.queue.async {
                if success {
                    self.state.capture = .idle
                    self.feedback("Saved to Photos")
                } else {
                    self.unsaved = media
                    self.state.capture = .unsaved
                    self.state.feedback = error?.localizedDescription ?? "Check storage and Photos access."
                    self.publish()
                }
            }
        }
    }

    func resolveSave(retry: Bool) {
        queue.async {
            guard let media = self.unsaved else { return }
            self.unsaved = nil
            self.state.feedback = ""
            if retry {
                self.save(media)
            } else {
                media.discard()
                self.state.capture = .idle
                self.publish()
            }
        }
    }

    private func sync() {
        publish()
        guard state.running, state.mode == .usb else { return }
        let settings: [String: Any] = [
            "devices": state.lenses.map { ["id": $0.id, "label": $0.name, "short": $0.shortName, "front": $0.front] as [String: Any] },
            "current": state.lens, "point": state.pointFocus, "black": state.black,
            "side": device?.position == .front ? "user" : "environment",
            "quality": state.outputQuality, "focusMode": state.focusMode.rawValue,
            "manualFocus": state.manualFocus, "autoFocus": state.autoFocus,
            "lensPosition": state.lensPosition, "fNumber": state.fNumber,
            "zoom": ["min": 1.0, "max": state.zoomMax, "value": state.zoom],
            "rate": state.rate, "exposure": state.exposure, "evMin": state.evMin, "evMax": state.evMax,
            "brightness": state.brightness, "contrast": state.contrast
        ]
        cable.send(["type": "state", "settings": settings])
    }

    private func focus(_ x: Double, _ y: Double) {
        guard state.running, let lens = device, state.pointFocus, (0...1).contains(x), (0...1).contains(y) else { return }
        var sensor: CGPoint
        switch state.angle {
        case 90: sensor = CGPoint(x: y, y: 1-x)
        case 180: sensor = CGPoint(x: 1-x, y: 1-y)
        default: sensor = CGPoint(x: x, y: y)
        }
        do {
            try lens.lockForConfiguration()
            defer { lens.unlockForConfiguration() }
            // Single-shot AF moves the physical lens once and then locks it.
            lens.focusPointOfInterest = sensor
            lens.focusMode = .autoFocus
            state.focusMode = .focusing
            nextFocusRead = 0
            state.target = CGPoint(x: x, y: y)
            state.targetID += 1
            let id = state.targetID
            sync()
            if state.mode == .usb { cable.send(["type": "focused", "x": x, "y": y]) }
            queue.asyncAfter(deadline: .now() + 1) {
                if id == self.state.targetID { self.state.target = nil; self.publish() }
            }
        } catch { focusError("Lens could not focus.") }
    }

    private func focusError(_ text: String) {
        if state.mode == .usb { cable.send(["type": "notice", "text": text]) }
        else { feedback(text) }
    }

    func action(_ type: String, _ value: Any = true) {
        queue.async { self.command(["type": type, "value": value]) }
    }

    func aim(_ p: CGPoint) { queue.async { self.focus(p.x, p.y) } }

    private func command(_ message: [String: Any]) {
        guard let type = message["type"] as? String else { return }
        if state.capture != .idle && ["lens", "flip", "rate", "quality"].contains(type) { return }
        let value = message["value"]
        if type == "stop" { stop(); return }
        if type == "rate", let fps = value as? Int, [30,60].contains(fps) {
            state.preferredRate = fps
            UserDefaults.standard.set(fps, forKey: "fps")
            if state.running, let device { configure(device) } else { publish() }
            return
        }
        if type == "quality", let choice = value as? String, ["1080", "1440", "2160"].contains(choice) {
            state.quality = choice
            UserDefaults.standard.set(choice, forKey: "quality")
            if state.running, let device { configure(device) } else { publish() }
            return
        }
        guard state.running else { return }
        switch type {
        case "lensPosition":
            if let number = value as? Double, number.isFinite, (0...1).contains(number), state.manualFocus {
                setFocus(position: number)
            }
        case "autoFocus":
            if state.autoFocus { setFocus(position: nil) }
        case "receiving": state.live = true; publish()
        case "delivered":
            if let fps = message["fps"] as? Int, fps != state.delivered {
                state.delivered = fps
                publish()
            }
        case "resetImage", "exposure", "brightness", "contrast":
            let number = type == "resetImage" ? 0.0 : value as? Double
            guard let number, number.isFinite, let device else { return }
            if type == "exposure" || type == "resetImage" {
                do {
                    try device.lockForConfiguration()
                    defer { device.unlockForConfiguration() }
                    applyExposure(device, number)
                } catch { sync(); return }
            }
            let wasLinear = linearBuffers
            if type == "brightness" || type == "resetImage" { state.brightness = min(50, max(-50, number)) }
            if type == "contrast" || type == "resetImage" { state.contrast = min(50, max(-50, number)) }
            adjustments.update(brightness: state.brightness, contrast: state.contrast)
            if fast4K && wasLinear != linearBuffers && pixels != selectPixels() {
                session.beginConfiguration()
                pixels = selectPixels()
                output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: pixels]
                session.commitConfiguration()
                encoder.keyframe = true
            }
            sync()
        case "black": state.black = value as? Bool ?? false; sync()
        case "codec":
            if let codec = value as? String, ["hevc", "h264"].contains(codec) {
                encoder.allowHEVC = codec == "hevc"
                encoder.reset()
                sampleStart = 0
            }
        case "fallback": encoder.fallback()
        case "keyframe": encoder.keyframe = true
        case "lens":
            if let lens = devices.first(where: { $0.uniqueID == value as? String }) { configure(lens) }
        case "flip":
            let target: AVCaptureDevice.Position = device?.position == .front ? .back : .front
            if let lens = devices.first(where: { $0.position == target && $0.deviceType == .builtInWideAngleCamera }) { configure(lens) }
        case "focus":
            if let x = message["x"] as? Double, let y = message["y"] as? Double { focus(x,y) }
        case "zoom":
            if let lens = device, let factor = value as? Double, factor.isFinite {
                do {
                    try lens.lockForConfiguration()
                    defer { lens.unlockForConfiguration() }
                    state.zoom = max(1, min(zoomLimit, factor))
                    lens.videoZoomFactor = state.zoom
                    sync()
                } catch { sync() }
            }
        default: break
        }
    }
}
