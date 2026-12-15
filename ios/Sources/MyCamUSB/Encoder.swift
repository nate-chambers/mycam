import Foundation
import VideoToolbox
import CoreImage
import AVFoundation

// Convert VideoToolbox length-prefixed H.264 / HEVC into an Annex B access unit.
private func annexB(_ sample: CMSampleBuffer) -> Data? {
    guard let block = CMSampleBufferGetDataBuffer(sample),
          let description = CMSampleBufferGetFormatDescription(sample) else { return nil }
    let length = CMBlockBufferGetDataLength(block)
    var bytes = Data(count: length)
    let copied = bytes.withUnsafeMutableBytes {
        CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!)
    }
    guard copied == noErr else { return nil }
    var packet = Data(capacity: length + 128)
    let start: [UInt8] = [0,0,0,1]
    let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[String: Any]]
    if attachments?.first?[kCMSampleAttachmentKey_NotSync as String] as? Bool != true {
        let hevc = CMFormatDescriptionGetMediaSubType(description) == kCMVideoCodecType_HEVC
        // HEVC carries a video parameter set as well as SPS and PPS.
        for i in 0..<(hevc ? 3 : 2) {
            var pointer: UnsafePointer<UInt8>?
            var count = 0
            let getSet = hevc ? CMVideoFormatDescriptionGetHEVCParameterSetAtIndex : CMVideoFormatDescriptionGetH264ParameterSetAtIndex
            guard getSet(description, i, &pointer, &count, nil, nil) == noErr, let pointer else { return nil }
            packet.append(contentsOf: start)
            packet.append(pointer, count: count)
        }
    }
    var index = 0
    while index + 4 <= length {
        let n = bytes[index..<(index+4)].reduce(0) { ($0 << 8) | Int($1) }
        index += 4
        guard n > 0, index + n <= length else { return nil }
        packet.append(contentsOf: start)
        packet.append(bytes[index..<(index+n)])
        index += n
    }
    return packet
}

final class Encoder {
    private let queue: DispatchQueue
    private let cable: Cable
    private var encoder: VTCompressionSession?
    private var epoch = 0
    private var outstanding = 0
    private var lastJPEG = CMTime.invalid
    private var width = 0
    private var height = 0
    private var jpeg = false
    private lazy var ci = CIContext(options: [.cacheIntermediates: false])
    var fps = 60
    var allowHEVC = true
    private var hevc = false
    private(set) var cableSkips = 0, encoderSkips = 0, drops = 0

    func clearStats() { cableSkips = 0; encoderSkips = 0; drops = 0 }
    private(set) var sent = 0
    var keyframe = true
    var onSize: (String) -> Void = { _ in }

    init(queue: DispatchQueue, cable: Cable) {
        self.queue = queue
        self.cable = cable
    }

    func reset() {
        epoch += 1
        if let encoder { VTCompressionSessionInvalidate(encoder) }
        encoder = nil
        outstanding = 0
        width = 0
        height = 0
        keyframe = true
        jpeg = false
        lastJPEG = .invalid
    }

    func fallback() {
        guard !jpeg else { return }
        if hevc {
            allowHEVC = false
            hevc = false
            reset()
            return
        }
        epoch += 1
        if let encoder { VTCompressionSessionInvalidate(encoder) }
        encoder = nil
        outstanding = 0
        jpeg = true
        cable.send(["type": "format", "codec": "mjpeg"])
    }

    private func configure(_ w: Int, _ h: Int) {
        reset()
        width = w
        height = h
        onSize("\(w) × \(h)")
        let fast = fps == 60 && w * h >= 3840 * 2160
        hevc = fast && allowHEVC
        func create(_ spec: CFDictionary?) -> OSStatus {
            VTCompressionSessionCreate(allocator: nil, width: Int32(w), height: Int32(h),
                codecType: hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264, encoderSpecification: spec,
                imageBufferAttributes: nil, compressedDataAllocator: nil, outputCallback: nil,
                refcon: nil, compressionSessionOut: &encoder)
        }
        guard create(nil) == noErr, let encoder else { fallback(); return }
        let properties: [CFString: Any] = [
            kVTCompressionPropertyKey_RealTime: true,
            kVTCompressionPropertyKey_AllowFrameReordering: false,
            kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality: fast,
            kVTCompressionPropertyKey_ProfileLevel: hevc ? kVTProfileLevel_HEVC_Main_AutoLevel : kVTProfileLevel_H264_High_AutoLevel,
            // USB is reliable. New monitors request an IDR immediately on join.
            kVTCompressionPropertyKey_MaxKeyFrameInterval: fps * 4,
            kVTCompressionPropertyKey_ExpectedFrameRate: fps,
            kVTCompressionPropertyKey_AverageBitRate: hevc ? 28_000_000 : min(fps == 60 ? 40_000_000 : 28_000_000, w * h * (fps == 60 ? 8 : 5))
        ]
        for (key, value) in properties {
            VTSessionSetProperty(encoder, key: key, value: value as CFTypeRef)
        }
        guard VTCompressionSessionPrepareToEncodeFrames(encoder) == noErr else { fallback(); return }
        cable.send(["type": "format", "codec": hevc ? "hevc" : "h264", "fps": fps, "width": w, "height": h,
                    "profile": hevc ? "hev1.1.6.L153.B0" : (w * h > 2_228_224 ? "avc1.640034" : "avc1.64002a")])
    }

    func push(_ sample: CMSampleBuffer) {
        guard cable.canSend else { cableSkips += 1; return }
        guard outstanding < 3 else { encoderSkips += 1; return }
        guard let image = CMSampleBufferGetImageBuffer(sample) else { return }
        let w = CVPixelBufferGetWidth(image), h = CVPixelBufferGetHeight(image)
        if width != w || height != h { configure(w,h) }
        let time = CMSampleBufferGetPresentationTimeStamp(sample)
        if jpeg {
            if lastJPEG.isValid && CMTimeGetSeconds(time - lastJPEG) < 0.07 { return }
            lastJPEG = time
            if let data = ci.jpegRepresentation(of: CIImage(cvPixelBuffer: image), colorSpace: CGColorSpaceCreateDeviceRGB()) {
                cable.write(data, frame: true)
            }
            return
        }
        guard let encoder else { return }
        let options = keyframe ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        keyframe = false
        let generation = epoch
        outstanding += 1
        let result = VTCompressionSessionEncodeFrame(encoder, imageBuffer: image,
            presentationTimeStamp: time, duration: CMTime(value: 1, timescale: CMTimeScale(fps)),
            frameProperties: options, infoFlagsOut: nil) { [weak self] status, flags, compressed in
                let data = compressed.flatMap(annexB)
                self?.queue.async { [weak self] in
                    guard let self, self.epoch == generation else { return }
                    self.outstanding -= 1
                    if flags.contains(.frameDropped) { self.drops += 1; self.keyframe = true; return }
                    guard status == noErr, let data else { self.fallback(); return }
                    self.sent += 1
                    self.cable.write(data, frame: true)
                }
            }
        if result != noErr { fallback() }
    }
}
