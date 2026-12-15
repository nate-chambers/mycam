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
    var portrait = true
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
        let size = portrait ? CGSize(width: 9, height: 16) : CGSize(width: 16, height: 9)
        return AVMakeRect(aspectRatio: size, insideRect: bounds)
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
    let angle: CGFloat
    let point: CGPoint?

    func makeUIView(context: Context) -> Surface {
        let view = Surface()
        view.camera = camera
        camera.attach(view.preview.sampleBufferRenderer)
        return view
    }

    func updateUIView(_ view: Surface, context: Context) {
        view.portrait = angle == 90
        view.point = point
        view.setNeedsLayout()
    }
}

private struct Monitor: View {
    @StateObject var camera = Camera()
    @Environment(\.scenePhase) var phase
    @Environment(\.verticalSizeClass) var vertical
    private let orange = Color(red: 1, green: 0.50, blue: 0.28)
    private var model: Display { camera.display }

    private func orientation() {
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return }
        camera.orientation(scene.interfaceOrientation)
    }

    var body: some View {
        ZStack {
            Color(white: 0.075).ignoresSafeArea()
            if vertical == .compact {
                HStack(spacing: 0) {
                    viewfinder
                    VStack(spacing: 4) {
                        if !model.running { header }
                        controls
                    }.frame(width: 282)
                }
            } else {
                VStack(spacing: 0) {
                    if !model.running { header }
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
        .onChange(of: vertical) { _, _ in orientation() }
    }

    private var header: some View {
        ViewThatFits {
            HStack {
                Label("MyCam", systemImage: "viewfinder.circle.fill").font(.title3.bold()).foregroundStyle(orange)
                Spacer()
                Text(model.status).font(.subheadline).lineLimit(1).fixedSize()
            }
            Label(model.status, systemImage: "cable.connector").font(.subheadline)
        }.padding()
    }

    private var viewfinder: some View {
        ZStack {
            Color.black
            Preview(camera: camera, angle: model.angle, point: model.target)
            if !model.running {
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
                    HStack {
                        Text(model.live ? "Live" : "Sending…").foregroundStyle(orange)
                        Text(model.size).monospacedDigit()
                        if model.delivered > 0 {
                            Text("\(model.delivered) fps on PC").monospacedDigit()
                        }
                    }.font(.subheadline.bold()).padding(10).background(.black.opacity(0.7), in: Capsule())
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

    private var controls: some View {
        let compact = vertical == .compact
        return VStack(spacing: compact ? 5 : 9) {
            if model.running {
                HStack(spacing: 6) {
                    ForEach(model.lenses.filter { $0.front == model.lenses.first(where: { $0.id == model.lens })?.front }) { lens in
                        Button { camera.action("lens", lens.id) } label: {
                            Text(lens.shortName).font(.subheadline.bold())
                                .frame(minWidth: 42, minHeight: 34)
                                .foregroundStyle(model.lens == lens.id ? .black : .white)
                                .background(model.lens == lens.id ? orange : Color.white.opacity(0.1), in: Capsule())
                        }.accessibilityLabel(lens.name)
                    }
                    Spacer(minLength: 0)
                    Button { camera.action("resetImage") } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.counterclockwise")
                            if !compact { Text("Reset") }
                        }.font(.subheadline.bold()).frame(minWidth: 32, minHeight: 36)
                    }.accessibilityLabel("Reset exposure, brightness and contrast")
                }
                VStack(spacing: compact ? 1 : 4) {
                    adjust("Exposure", "exposure", model.exposure, model.evMin...model.evMax, step: 0.1)
                        .disabled(model.evMax <= model.evMin)
                    adjust("Brightness", "brightness", model.brightness, -50...50)
                    adjust("Contrast", "contrast", model.contrast, -50...50)
                    if model.manualFocus || (model.autoFocus && model.pointFocus) { focusControl }
                }
            }
            Picker("Resolution", selection: Binding(get: { model.running ? model.outputQuality : model.quality },
                                                   set: { camera.action("quality", $0) })) {
                Text("1080p").tag("1080")
                Text("1440p").tag("1440")
                Text("4K").tag("2160")
            }.pickerStyle(.segmented)
            Picker("Frame rate", selection: Binding(get: { model.running ? model.rate : model.preferredRate },
                                                    set: { camera.action("rate", $0) })) {
                Text("30 fps").tag(30)
                Text("60 fps").tag(60)
            }.pickerStyle(.segmented)
            if model.running {
                HStack(spacing: 8) {
                    action("Flip", "camera.rotate", "flip")
                    action("Stop", "stop.fill", "stop")
                    action("Black", "moon.fill", "black")
                }
            }
        }.padding(.horizontal, 14).padding(.vertical, compact ? 5 : 10)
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
