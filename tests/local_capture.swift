import AVFoundation
import CoreImage

// Run with the Mac SDK. No camera, microphone or Photos permissions needed.
@main
struct LocalCaptureCheck {
    static func finish(_ recorder: MovieRecorder) async -> LocalMedia? {
        await withCheckedContinuation { continuation in
            recorder.finish { continuation.resume(returning: $0) }
        }
    }

    static func main() async throws {
        let source = CIImage(color: .gray).cropped(to: CGRect(x: 0, y: 0, width: 360, height: 640))
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CIContext(options: [.workingColorSpace: space])
        let data = context.jpegRepresentation(of: source, colorSpace: space)!
        precondition(PhotoCapture.adjust(data, brightness: 0, contrast: 0) == data)
        let bright = PhotoCapture.adjust(data, brightness: 40, contrast: 0)!
        func red(_ bytes: Data) -> Int {
            let image = CIImage(data: bytes)!
            precondition(image.extent.size == source.extent.size)
            var pixel = [UInt8](repeating: 0, count: 4)
            context.render(image, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                           format: .RGBA8, colorSpace: space)
            return Int(pixel[0])
        }
        precondition((42...52).contains(red(bright) - red(data)))

        let empty = try MovieRecorder(width: 360, height: 640, fps: 30, sound: false)
        let cancelled = await finish(empty)
        precondition(cancelled == nil)

        var raw: CVPixelBuffer?
        let type = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        precondition(CVPixelBufferCreate(nil, 360, 640, type, nil, &raw) == kCVReturnSuccess)
        let buffer = raw!
        CVPixelBufferLockBaseAddress(buffer, [])
        for plane in 0...1 {
            let size = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane) * CVPixelBufferGetHeightOfPlane(buffer, plane)
            memset(CVPixelBufferGetBaseAddressOfPlane(buffer, plane)!, 128, size)
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        let format = try CMVideoFormatDescription(imageBuffer: buffer)
        let recording = try MovieRecorder(width: 360, height: 640, fps: 30, sound: false)
        let adjustments = ImageAdjustments()
        adjustments.update(brightness: 20, contrast: 10)
        for index in 0..<12 {
            let timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30),
                                            presentationTimeStamp: CMTime(value: 900 + Int64(index), timescale: 30),
                                            decodeTimeStamp: .invalid)
            let sample = try CMSampleBuffer(imageBuffer: buffer, formatDescription: format, sampleTiming: timing)
            precondition(recording.append(adjustments.process(sample)!, isAudio: false))
            try await Task.sleep(for: .milliseconds(33))
        }
        let result = await finish(recording)
        guard case .video(let url) = result else { fatalError("Movie was not written") }
        defer { result?.discard() }
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let sound = try await asset.loadTracks(withMediaType: .audio)
        let duration = try await asset.load(.duration)
        precondition(tracks.count == 1 && sound.isEmpty)
        let size = try await tracks[0].load(.naturalSize)
        precondition(size == source.extent.size && (0.2...0.5).contains(duration.seconds))
    }
}
