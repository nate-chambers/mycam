import AVFoundation
import CoreImage
import Photos

enum CameraMode {
    case usb, photo, video
}

enum CaptureState: Equatable {
    case idle, requestingMic, requestingPhotos, photographing, recording(Date), saving, unsaved

    var recording: Bool {
        if case .recording = self { return true }
        return false
    }
}

enum LocalMedia {
    case photo(Data)
    case video(URL)

    func save(completion: @escaping (Bool, Error?) -> Void) {
        PHPhotoLibrary.shared().performChanges {
            let asset = PHAssetCreationRequest.forAsset()
            switch self {
            case .photo(let data): asset.addResource(with: .photo, data: data, options: nil)
            case .video(let url): asset.addResource(with: .video, fileURL: url, options: nil)
            }
        } completionHandler: { success, error in
            if success { self.discard() }
            completion(success, error)
        }
    }

    func discard() {
        if case .video(let url) = self { try? FileManager.default.removeItem(at: url) }
    }
}

// Retain one delegate per shutter press until the final callback, including
// failures that occur before didFinishProcessingPhoto.
final class PhotoCapture: NSObject, AVCapturePhotoCaptureDelegate {
    private let brightness: Double
    private let contrast: Double
    private let completion: (LocalMedia?) -> Void
    private var image: Data?

    init(brightness: Double, contrast: Double, completion: @escaping (LocalMedia?) -> Void) {
        self.brightness = brightness
        self.contrast = contrast
        self.completion = completion
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto,
                     error: Error?) {
        guard error == nil, let data = photo.fileDataRepresentation() else { return }
        image = Self.adjust(data, brightness: brightness, contrast: contrast)
    }

    static func adjust(_ data: Data, brightness: Double, contrast: Double) -> Data? {
        guard brightness != 0 || contrast != 0 else { return data }
        guard let source = CIImage(data: data, options: [.applyOrientationProperty: true]),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }

        // Match the preview's video-range luma adjustment in nonlinear RGB.
        // Add the same change to R, G and B to leave chroma alone.
        let gain = contrast / 100
        let bias = brightness / 219 - gain / 2
        let r = 0.2126 * gain, g = 0.7152 * gain, b = 0.0722 * gain
        let adjusted = source.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 1 + r, y: g, z: b, w: 0),
            "inputGVector": CIVector(x: r, y: 1 + g, z: b, w: 0),
            "inputBVector": CIVector(x: r, y: g, z: 1 + b, w: 0),
            "inputBiasVector": CIVector(x: bias, y: bias, z: bias, w: 0)
        ])
        let context = CIContext(options: [.workingColorSpace: space, .cacheIntermediates: false])
        return context.jpegRepresentation(of: adjusted, colorSpace: space)
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
                     error: Error?) {
        completion(error == nil ? image.map(LocalMedia.photo) : nil)
    }
}

// Both inputs come from the same capture session and serial queue. Use the
// first video frame as time zero and ignore any earlier microphone samples.
final class MovieRecorder {
    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput
    private let audio: AVAssetWriterInput?
    private var start: CMTime?
    private var wroteVideo = false

    init(width: Int, height: Int, fps: Int, sound: Bool) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let codec: AVVideoCodecType = width * height >= 3840 * 2160 ? .hevc : .h264
        video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: codec, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoExpectedSourceFrameRateKey: fps,
                AVVideoAllowFrameReorderingKey: false,
                AVVideoAverageBitRateKey: width * height * (fps == 60 ? 8 : 5)
            ]
        ])
        audio = sound ? AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVNumberOfChannelsKey: 1,
            AVSampleRateKey: 44100, AVEncoderBitRateKey: 128000
        ]) : nil
        do {
            for input in [video, audio].compactMap({ $0 }) {
                input.expectsMediaDataInRealTime = true
                guard writer.canAdd(input) else { throw CocoaError(.fileWriteUnknown) }
                writer.add(input)
            }
            guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    func append(_ sample: CMSampleBuffer, isAudio: Bool) -> Bool {
        guard writer.status == .writing else { return false }
        let time = sample.presentationTimeStamp
        if start == nil && !isAudio {
            writer.startSession(atSourceTime: time)
            start = time
        }
        guard let start, time >= start, let input = isAudio ? audio : video,
              input.isReadyForMoreMediaData else { return true }
        guard input.append(sample) else { return false }
        if !isAudio { wroteVideo = true }
        return true
    }

    func finish(completion: @escaping (LocalMedia?) -> Void) {
        let movie = LocalMedia.video(writer.outputURL)
        guard wroteVideo, writer.status == .writing else {
            if writer.status == .writing { writer.cancelWriting() }
            movie.discard()
            completion(nil)
            return
        }
        video.markAsFinished()
        audio?.markAsFinished()
        writer.finishWriting { [writer] in
            if writer.status == .completed {
                completion(movie)
            } else {
                movie.discard()
                completion(nil)
            }
        }
    }
}
