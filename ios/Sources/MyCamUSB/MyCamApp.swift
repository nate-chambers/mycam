import SwiftUI
import AVFoundation

@main
struct MyCamApp: App {
    var body: some Scene {
        WindowGroup { Monitor() }
    }
}

private final class Surface: UIView {
    override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
    var preview: AVSampleBufferDisplayLayer { layer as! AVSampleBufferDisplayLayer }
    var camera: Camera?
    var imageSize = CGSize.zero
    var point: CGPoint?
    private let reticle = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        preview.videoGravity = .resizeAspect
        reticle.isUserInteractionEnabled = false
        reticle.bounds.size = CGSize(width: 62, height: 62)
        reticle.layer.borderWidth = 2
        reticle.layer.cornerRadius = 6
        reticle.layer.borderColor = UIColor.systemOrange.cgColor
        reticle.isHidden = true
        addSubview(reticle)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tap(_:))))
    }

    required init?(coder: NSCoder) { fatalError() }

    private var imageRect: CGRect {
        guard imageSize != .zero else { return .zero }
        return AVMakeRect(aspectRatio: imageSize, insideRect: bounds)
    }

    @objc private func tap(_ gesture: UITapGestureRecognizer) {
        let rect = imageRect
        let position = gesture.location(in: self)
        guard rect.width > 0, rect.height > 0, rect.contains(position) else { return }
        camera?.aim(CGPoint(x: (position.x - rect.minX) / rect.width, y: (position.y - rect.minY) / rect.height))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        reticle.isHidden = point == nil
        if let point {
            let rect = imageRect
            reticle.center = CGPoint(x: rect.minX + point.x * rect.width, y: rect.minY + point.y * rect.height)
        }
    }
}

private struct Preview: UIViewRepresentable {
    let camera: Camera
    let size: CGSize
    let point: CGPoint?

    func makeUIView(context: Context) -> Surface {
        let view = Surface()
        view.camera = camera
        camera.attach(view.preview.sampleBufferRenderer)
        return view
    }

    func updateUIView(_ view: Surface, context: Context) {
        view.imageSize = size
        view.point = point
        view.setNeedsLayout()
    }
}

private struct Monitor: View {
    @StateObject var camera = Camera()
    @State private var showAdjustments = false
    @Environment(\.scenePhase) var phase
    @Environment(\.verticalSizeClass) var vertical
    private let orange = Color(red: 1, green: 0.50, blue: 0.28)
    private var model: Display { camera.display }
    private var local: Bool { model.mode != .usb }
    private var compact: Bool { vertical == .compact }

    private func orientation() {
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return }
        camera.orientation(scene.interfaceOrientation)
    }

    var body: some View {
        ZStack {
            Color(white: 0.075).ignoresSafeArea()
            if compact {
                HStack(spacing: 0) {
                    viewfinder
                    VStack(spacing: 4) {
                        if !local || !showAdjustments || !model.running { header }
                        controls
                    }.frame(width: 282)
                }
            } else {
                VStack(spacing: 0) {
                    header
                    viewfinder
                    controls
                }
            }
            if model.black {
                Color.black.ignoresSafeArea().contentShape(Rectangle())
                    .onTapGesture { camera.action("black", false) }
                    .accessibilityLabel("Show camera controls")
                    .accessibilityAddTraits(.isButton)
            }
        }
        .preferredColorScheme(.dark)
        .tint(orange)
        .statusBarHidden(model.black)
        .persistentSystemOverlays(model.black ? .hidden : .automatic)
        .onChange(of: phase, initial: true) { _, next in
            if next == .active { camera.foreground(true); orientation() }
            if next == .background { camera.foreground(false) }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in orientation() }
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureSession.wasInterruptedNotification,
                                                         object: camera.session)) { _ in camera.interrupted() }
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureSession.runtimeErrorNotification,
                                                         object: camera.session)) { _ in camera.interrupted() }
        .onChange(of: vertical) { _, _ in orientation() }
        .alert("Couldn’t save to Photos", isPresented: Binding(get: { model.capture == .unsaved }, set: { _ in })) {
            Button("Try again") { camera.resolveSave(retry: true) }
            Button("Discard", role: .destructive) { camera.resolveSave(retry: false) }
        } message: { Text(model.feedback) }
    }

    @ViewBuilder
    private var header: some View {
        if !local && !model.running {
            ViewThatFits {
                HStack {
                    Label("MyCam", systemImage: "viewfinder.circle.fill").font(.title3.bold()).foregroundStyle(orange)
                    Spacer()
                    Text(model.status).font(.subheadline).lineLimit(1).fixedSize()
                }
                Label(model.status, systemImage: "cable.connector").font(.subheadline)
            }.padding(.horizontal).padding(.top, 10)
        }
        if local || !model.running {
            Picker("Camera destination", selection: Binding(get: { local }, set: { onPhone in
                showAdjustments = false
                camera.select(onPhone ? .photo : .usb)
            })) {
                Text("Stream to PC").tag(false)
                Text("On iPhone").tag(true)
            }
            .pickerStyle(.segmented).disabled(model.capture != .idle)
            .padding(.horizontal, 14).padding(.vertical, 8)
        }
    }

    private var viewfinder: some View {
        ZStack {
            Color.black
            if model.running {
                GeometryReader { proxy in
                    let size = proxy.size
                    let swap = abs(model.previewRotation) == 90
                    Preview(camera: camera, size: model.previewSize, point: model.target)
                        .frame(width: swap ? size.height : size.width, height: swap ? size.width : size.height)
                        .rotationEffect(.degrees(model.previewRotation))
                        .position(x: size.width / 2, y: size.height / 2)
                }
            }
            if local && !model.running {
                VStack(spacing: 16) {
                    if model.message.isEmpty {
                        ProgressView("Opening camera…")
                    } else {
                        Text(model.message).multilineTextAlignment(.center)
                        Button("Try again") { camera.start() }.buttonStyle(.bordered)
                    }
                    if !model.feedback.isEmpty { Text(model.feedback).font(.footnote) }
                }.padding()
            } else if !model.running {
                VStack(spacing: 16) {
                    Image(systemName: "cable.connector").font(.system(size: 38)).foregroundStyle(orange)
                    Text(model.connected ? "Ready to stream" : "Connect by USB")
                        .font(.title2.bold())
                    Text(model.message.isEmpty ? (model.connected ? "Video goes to this PC only." :
                        "Plug your iPhone into the PC and select USB in MyCam on Windows.") : model.message)
                        .foregroundStyle(.secondary).multilineTextAlignment(.center)
                    if model.connected {
                        Button { camera.start() } label: {
                            Label("Start camera", systemImage: "video.fill")
                                .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 8)
                        }.buttonStyle(.borderedProminent).foregroundStyle(.black)
                    }
                }.frame(maxWidth: 300).padding()
            } else {
                VStack {
                    if local {
                        localStatus
                    } else {
                        HStack {
                            Text(model.live ? "Live" : "Sending…").foregroundStyle(orange)
                            Text(model.size).monospacedDigit()
                            if model.delivered > 0 {
                                Text("\(model.delivered) fps on PC").monospacedDigit()
                            }
                        }.font(.subheadline.bold()).padding(10).background(.black.opacity(0.7), in: Capsule())
                    }
                    Spacer()
                    HStack {
                        Text(focusStatus).font(.footnote).lineLimit(1).minimumScaleFactor(0.8)
                            .padding(10).background(.black.opacity(0.7), in: Capsule())
                        Spacer()
                        if model.zoomMax > 1 {
                            HStack(spacing: 6) {
                                Slider(value: Binding(get: { model.zoom }, set: { camera.action("zoom", $0) }),
                                       in: 1...model.zoomMax, step: 0.1)
                                    .accessibilityLabel("Zoom")
                                Text(String(format: "%.1f×", model.zoom)).monospacedDigit().font(.footnote.bold())
                            }.frame(maxWidth: 174).padding(.horizontal, 12).padding(.vertical, 4)
                                .background(.black.opacity(0.75), in: Capsule())
                        }
                    }
                }.padding(12)
            }
        }
    }

    @ViewBuilder
    private var localStatus: some View {
        if model.mode == .video {
            HStack {
                Button { camera.toggleSound() } label: {
                    Label(model.sound ? "On" : "Off", systemImage: model.sound ? "mic.fill" : "mic.slash.fill")
                        .frame(minWidth: 72, minHeight: 44)
                }
                .accessibilityLabel(model.sound ? "Mute microphone" : "Enable microphone")
                .foregroundStyle(model.sound ? .white : orange)
                .background(.black.opacity(0.75), in: Capsule())
                .disabled(model.capture != .idle)
                Spacer()
                if case .recording(let start) = model.capture {
                    Text(start, style: .timer).monospacedDigit().fixedSize()
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(.red, in: RoundedRectangle(cornerRadius: 6))
                        .accessibilityLabel("Recording time")
                    Spacer()
                }
                Menu {
                    resolutionPicker
                    ratePicker
                } label: {
                    HStack(spacing: 6) {
                        Text(model.outputQuality == "2160" ? "4K" : model.outputQuality + "p")
                        Text("\(model.rate) fps")
                        if !model.capture.recording { Image(systemName: "chevron.down") }
                    }.padding(.horizontal, 12).frame(minHeight: 44)
                }
                .accessibilityLabel("Video resolution and frame rate")
                .foregroundStyle(.white).background(.black.opacity(0.75), in: Capsule())
                .disabled(model.capture != .idle)
            }.font(.footnote.bold()).lineLimit(1).minimumScaleFactor(0.8)
        }
        if model.capture == .saving || !model.feedback.isEmpty {
            Text(model.capture == .saving ? "Saving…" : model.feedback)
                .font(.subheadline.weight(.medium)).multilineTextAlignment(.center)
                .padding(10).background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 8))
                .allowsHitTesting(false)
        }
    }

    private var focusStatus: String {
        let prefix = model.fNumber > 0 ? String(format: "ƒ/%.1f · ", model.fNumber) : ""
        switch model.focusMode {
        case .auto: return prefix + (model.pointFocus ? "Tap to lock" : "Autofocus")
        case .focusing: return prefix + "Focusing…"
        case .locked: return prefix + "Focus locked"
        case .fixed: return prefix + "Fixed focus"
        }
    }

    private var focusControl: some View {
        HStack(spacing: 6) {
            Text("Focus")
            if model.manualFocus {
                Text("Near").foregroundStyle(.secondary)
                Slider(value: Binding(get: { model.lensPosition }, set: { camera.action("lensPosition", $0) }),
                       in: 0...1, step: 0.001)
                    .accessibilityLabel("Manual focus, near to far")
                Text("Far").foregroundStyle(.secondary)
            } else {
                Spacer()
            }
            if model.autoFocus {
                Button { camera.action("autoFocus") } label: {
                    Text("Auto").fontWeight(.bold).frame(minWidth: 46, minHeight: 32)
                        .foregroundStyle(model.focusMode == .auto ? .black : .white)
                        .background(model.focusMode == .auto ? orange : Color.white.opacity(0.1), in: Capsule())
                }
                .accessibilityLabel("Continuous autofocus")
                .accessibilityAddTraits(model.focusMode == .auto ? .isSelected : [])
            }
        }.font(.footnote.weight(.medium)).frame(minHeight: vertical == .compact ? 34 : 38)
    }

    private var lenses: some View {
        let front = model.lenses.first(where: { $0.id == model.lens })?.front
        let order = ["0.5×", "1×", "Tele", "Front"]
        let options = local ? model.lenses.sorted {
            (order.firstIndex(of: $0.shortName) ?? 4) < (order.firstIndex(of: $1.shortName) ?? 4)
        } : model.lenses.filter { $0.front == front }
        return HStack(spacing: 6) {
            ForEach(options) { lens in
                Button { camera.action("lens", lens.id) } label: {
                    Text(lens.shortName).font(.subheadline.bold())
                        .frame(minWidth: local ? 56 : 42, minHeight: 34)
                        .foregroundStyle(model.lens == lens.id ? .black : .white)
                        .background(model.lens == lens.id ? orange : Color.white.opacity(0.1), in: Capsule())
                        .frame(minHeight: local ? 44 : 36).contentShape(Rectangle())
                }
                .accessibilityLabel(lens.name)
                .accessibilityAddTraits(model.lens == lens.id ? .isSelected : [])
                .disabled(model.capture != .idle)
            }
            if !local {
                Spacer(minLength: 0)
                reset
            }
        }
    }

    private var reset: some View {
        Button { camera.action("resetImage") } label: {
            HStack(spacing: 4) {
                Image(systemName: "arrow.counterclockwise")
                if !compact || local { Text("Reset") }
            }.font(.subheadline.bold()).frame(minWidth: 32, minHeight: local ? 44 : 36)
        }.accessibilityLabel("Reset exposure, brightness and contrast")
    }

    private var adjustments: some View {
        VStack(spacing: compact ? 1 : 4) {
            adjust("Exposure", "exposure", model.exposure, model.evMin...model.evMax, step: 0.1)
                .disabled(model.evMax <= model.evMin)
            adjust("Brightness", "brightness", model.brightness, -50...50)
            adjust("Contrast", "contrast", model.contrast, -50...50)
            if model.manualFocus || (model.autoFocus && model.pointFocus) { focusControl }
        }
    }

    private var resolutionPicker: some View {
        Picker("Resolution", selection: Binding(get: { model.running ? model.outputQuality : model.quality },
                                              set: { camera.action("quality", $0) })) {
            Text("1080p").tag("1080")
            Text("1440p").tag("1440")
            Text("4K").tag("2160")
        }
    }

    private var ratePicker: some View {
        Picker("Frame rate", selection: Binding(get: { model.running ? model.rate : model.preferredRate },
                                              set: { camera.action("rate", $0) })) {
            Text("30 fps").tag(30)
            Text("60 fps").tag(60)
        }
    }

    private var shutter: some View {
        let video = model.mode == .video
        let recording = model.capture.recording
        let busy = model.capture != .idle && !recording
        return Button { camera.shutter() } label: {
            ZStack {
                Circle().strokeBorder(.white, lineWidth: 4).frame(width: 70, height: 70)
                if busy {
                    ProgressView()
                } else {
                    RoundedRectangle(cornerRadius: recording ? 6 : 29)
                        .fill(video ? Color.red : .white)
                        .frame(width: recording ? 28 : 58, height: recording ? 28 : 58)
                }
            }.contentShape(Circle())
        }
        .disabled(busy || (!recording && model.previewSize == .zero))
        .accessibilityLabel(recording ? "Stop recording" : video ? "Record video" : "Take photo")
    }

    private var localControls: some View {
        VStack(spacing: 2) {
            lenses
            if showAdjustments { adjustments }
            if !compact || !showAdjustments {
                HStack(spacing: 12) {
                    ForEach([CameraMode.photo, .video], id: \.self) { mode in
                        Button { camera.select(mode) } label: {
                            Text(mode == .photo ? "Photo" : "Video")
                                .font(.subheadline.bold()).frame(minWidth: 64, minHeight: 44)
                                .foregroundStyle(mode == model.mode ? orange : .white)
                        }
                        .accessibilityAddTraits(mode == model.mode ? .isSelected : [])
                    }
                }.disabled(model.capture != .idle)
            }
            HStack {
                Button { showAdjustments.toggle() } label: {
                    VStack(spacing: 4) {
                        Image(systemName: "slider.horizontal.3").font(.title3)
                        Text(showAdjustments ? "Hide" : "Controls").font(.caption.bold())
                    }.frame(minWidth: 64, minHeight: 48)
                }
                .accessibilityLabel(showAdjustments ? "Hide camera controls" : "Show camera controls")
                .frame(maxWidth: .infinity)
                shutter
                reset.frame(maxWidth: .infinity)
            }
        }.padding(.horizontal, 14).padding(.vertical, compact ? 4 : 8)
    }

    @ViewBuilder
    private var controls: some View {
        if local {
            if model.running { localControls }
        } else {
            VStack(spacing: compact ? 5 : 9) {
                if model.running {
                    lenses
                    adjustments
                }
                resolutionPicker.pickerStyle(.segmented)
                ratePicker.pickerStyle(.segmented)
                if model.running {
                    HStack(spacing: 8) {
                        action("Flip", "camera.rotate", "flip")
                        action("Stop", "stop.fill", "stop")
                        action("Black", "moon.fill", "black")
                    }
                }
            }.padding(.horizontal, 14).padding(.vertical, compact ? 5 : 10)
        }
    }

    private func adjust(_ label: String, _ key: String, _ value: Double, _ range: ClosedRange<Double>, step: Double = 1) -> some View {
        HStack(spacing: 8) {
            Text(label).frame(width: 76, alignment: .leading)
            Slider(value: Binding(get: { value }, set: { camera.action(key, $0) }),
                   in: range.lowerBound == range.upperBound ? -2...2 : range, step: step)
                .accessibilityLabel(label)
            Text(String(format: step < 1 ? "%+.1f" : "%+.0f", value))
                .monospacedDigit().frame(width: 38, alignment: .trailing)
        }.font(.footnote.weight(.medium)).frame(minHeight: vertical == .compact ? 34 : 38)
    }

    private func action(_ label: String, _ icon: String, _ type: String) -> some View {
        Button { camera.action(type) } label: {
            VStack(spacing: 6) { Image(systemName: icon).font(.title3); Text(label).font(.caption.bold()) }
                .frame(maxWidth: .infinity, minHeight: vertical == .compact ? 48 : 56)
                .background(Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
        }.foregroundStyle(type == "stop" ? .red : .white)
    }
}
