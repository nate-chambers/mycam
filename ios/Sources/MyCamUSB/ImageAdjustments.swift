import AVFoundation
import Accelerate

// Look up luma once per pixel. Keep NV12 throughout so preview and encoder use
// the same image, with no RGB conversion. Neutral settings bypass this entirely.
final class ImageAdjustments {
    private var table = [UInt8]()
    private var pool: CVPixelBufferPool?
    private var format: CMVideoFormatDescription?
    private var width = 0, height = 0

    func update(brightness: Double, contrast: Double) {
        table.removeAll(keepingCapacity: true)
        guard brightness != 0 || contrast != 0 else { return }
        for y in 0...255 {
            let level = (Double(y) - 125.5) * (1 + contrast / 100) + 125.5 + brightness
            table.append(UInt8(min(235, max(16, level.rounded()))))
        }
    }

    func releaseBuffers() {
        pool = nil
        format = nil
    }

    private func allocate(_ w: Int, _ h: Int) {
        releaseBuffers()
        width = w
        height = h
        let attrs: [CFString: Any] = [
            kCVPixelBufferWidthKey: w, kCVPixelBufferHeightKey: h,
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]
        ]
        CVPixelBufferPoolCreate(nil, nil, attrs as CFDictionary, &pool)
    }

    private func copyPlanes(from input: CVPixelBuffer, to output: CVPixelBuffer) -> Bool {
        guard CVPixelBufferLockBaseAddress(input, .readOnly) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(input, .readOnly) }
        guard CVPixelBufferLockBaseAddress(output, []) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(output, []) }
        func plane(_ image: CVPixelBuffer, _ index: Int) -> vImage_Buffer {
            vImage_Buffer(data: CVPixelBufferGetBaseAddressOfPlane(image, index),
                          height: vImagePixelCount(CVPixelBufferGetHeightOfPlane(image, index)),
                          width: vImagePixelCount(CVPixelBufferGetWidthOfPlane(image, index)),
                          rowBytes: CVPixelBufferGetBytesPerRowOfPlane(image, index))
        }
        var y = plane(input, 0), target = plane(output, 0)
        var uv = plane(input, 1), color = plane(output, 1)
        return vImageTableLookUp_Planar8(&y, &target, table, 0) == kvImageNoError
            && vImageCopyBuffer(&uv, &color, 2, 0) == kvImageNoError
    }

    func process(_ sample: CMSampleBuffer) -> CMSampleBuffer? {
        guard !table.isEmpty else { return sample }
        guard let input = sample.imageBuffer,
              CVPixelBufferGetPixelFormatType(input) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange else { return nil }
        let w = CVPixelBufferGetWidth(input), h = CVPixelBufferGetHeight(input)
        if pool == nil || w != width || h != height { allocate(w, h) }
        var destination: CVPixelBuffer?
        let limit = [kCVPixelBufferPoolAllocationThresholdKey: 8] as CFDictionary
        guard let pool, CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, pool, limit, &destination) == kCVReturnSuccess,
              let destination else { return nil }
        guard copyPlanes(from: input, to: destination) else { return nil }
        CVBufferPropagateAttachments(input, destination)
        if format == nil {
            CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: destination, formatDescriptionOut: &format)
        }
        guard let format else { return nil }
        var timing = CMSampleTimingInfo(duration: sample.duration, presentationTimeStamp: sample.presentationTimeStamp,
                                      decodeTimeStamp: .invalid)
        var result: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: destination, formatDescription: format,
                                                  sampleTiming: &timing, sampleBufferOut: &result)
        return result
    }
}
