import SwiftUI

extension Color {
    /// The brass of the speaker's knobs, darker in light mode so it stays readable.
    static let brass = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.88, green: 0.70, blue: 0.36, alpha: 1)
            : NSColor(srgbRed: 0.60, green: 0.41, blue: 0.08, alpha: 1)
    })
}

struct Panel: View {
    @ObservedObject var model: Model

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            header
            VStack(spacing: 14) {
                Curve(model: model).frame(height: 148)
                presets
            }
            .opacity(dimmed ? 0.4 : 1)
            VStack(spacing: 14) {
                Line(title: "Volume", value: Double(model.volume ?? 0), range: 0...1, origin: 0,
                     text: model.volume.map { "\(Int(($0 * 100).rounded()))" } ?? "Use knob", tint: .primary) {
                    model.setVolume(Float($0))
                }
                .disabled(model.volume == nil)
                Line(title: "Bass", value: Double(model.bass), range: -12...12, origin: 0,
                     text: signed(model.bass), tint: .brass) {
                    model.setBass(Float($0))
                }
                .opacity(dimmed ? 0.4 : 1)
                Line(title: "Treble", value: Double(model.treble), range: -12...12, origin: 0,
                     text: signed(model.treble), tint: .brass) {
                    model.setTreble(Float($0))
                }
                .opacity(dimmed ? 0.4 : 1)
            }
            footer
        }
        .padding(20)
        .frame(width: 320)
    }

    private var dimmed: Bool { !model.running }

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.deviceName).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                Text(status).font(.system(size: 11)).foregroundColor(.secondary)
            }
            Spacer(minLength: 12)
            Toggle("Equalizer", isOn: Binding(get: { model.isOn }, set: { model.setOn($0) }))
                .toggleStyle(.switch)
                .labelsHidden()
                .tint(.brass)
        }
    }

    private var status: String {
        if !model.isOn { return "Off" }
        if !model.matches { return "Waiting for your speaker" }
        if !model.running { return "Not running" }
        return model.limiting ? "Softening peaks" : "On"
    }

    private var presets: some View {
        HStack(spacing: 0) {
            ForEach(names, id: \.self) { name in
                let selected = model.preset == name
                Button { model.choose(name) } label: {
                    Text(name)
                        .font(.system(size: 12, weight: selected ? .semibold : .regular))
                        .foregroundColor(selected ? .brass : .secondary)
                        .padding(.vertical, 5)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                if name != names.last { Spacer(minLength: 0) }
            }
        }
    }

    private var names: [String] { Preset.all.map(\.name) + (model.hasMine ? [Preset.mine] : []) }

    @ViewBuilder private var footer: some View {
        HStack(alignment: .firstTextBaseline) {
            if let problem = model.problem {
                VStack(alignment: .leading, spacing: 4) {
                    Text(problem).font(.system(size: 11)).foregroundColor(.red).fixedSize(horizontal: false, vertical: true)
                    if problem.contains("Privacy") {
                        Button("Open Privacy settings") { model.openPrivacySettings() }.font(.system(size: 11))
                    }
                }
            } else if model.isOn && !model.matches && model.volume != nil {
                Button("Use Kiln with \(model.deviceName)") { model.useThisSpeaker() }
                    .buttonStyle(.plain).font(.system(size: 11)).foregroundColor(.brass).lineLimit(1)
            }
            Spacer(minLength: 8)
            Menu {
                Toggle("Open at login", isOn: Binding(get: { model.opensAtLogin }, set: { model.setOpensAtLogin($0) }))
                Divider()
                Button("Quit Kiln") { model.quit() }
            } label: {
                Image(systemName: "ellipsis").accessibilityLabel("More")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
    }
}

func signed(_ db: Float) -> String {
    db == 0 ? "0" : String(format: "%+.1f", db).replacingOccurrences(of: "-", with: "\u{2212}")
}

func hertz(_ hz: Double) -> String {
    hz < 1000 ? "\(Int(hz)) Hz" : String(format: hz < 10000 ? "%.1f kHz" : "%.0f kHz", hz / 1000)
}

/// The whole equalizer as one line. Drag any point up or down.
struct Curve: View {
    @ObservedObject var model: Model
    private let low = 45.0, high = 21000.0, span = 15.0 // dB shown above and below the middle

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            ZStack(alignment: .topLeading) {
                Path { p in
                    p.move(to: CGPoint(x: 0, y: size.height / 2))
                    p.addLine(to: CGPoint(x: size.width, y: size.height / 2))
                }
                .stroke(Color.primary.opacity(0.14), lineWidth: 1)

                if let b = model.activeBand {
                    Path { p in
                        p.move(to: CGPoint(x: x(b, size), y: 20))
                        p.addLine(to: CGPoint(x: x(b, size), y: size.height))
                    }
                    .stroke(Color.primary.opacity(0.14), lineWidth: 1)
                    Text("\(hertz(kiln_band_hz(Int32(b))))  \(signed(model.bands[b])) dB")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundColor(.secondary)
                        .frame(width: size.width)
                }

                fill(size).fill(Color.brass.opacity(0.12))
                line(size).stroke(Color.brass, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))

                ForEach(0..<10, id: \.self) { b in
                    Circle()
                        .fill(Color.brass)
                        .frame(width: model.activeBand == b ? 13 : 8, height: model.activeBand == b ? 13 : 8)
                        .position(x: x(b, size), y: y(response(kiln_band_hz(Int32(b))), size))
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        // The point nearest to where the drag began stays in hand, however far the mouse moves.
                        let b = nearest(drag.startLocation.x, size)
                        model.activeBand = b
                        let wanted = (0.5 - Double(drag.location.y / size.height)) * 2 * span
                        // Neighbouring bands, Bass and Treble lift this spot too, so leave their share out.
                        let others = response(kiln_band_hz(Int32(b))) - Double(model.bands[b])
                        model.setBand(b, Float(wanted - others))
                    }
                    .onEnded { _ in model.activeBand = nil }
            )
        }
        .accessibilityRepresentation {
            VStack {
                ForEach(0..<10, id: \.self) { b in
                    Slider(value: Binding(get: { Double(model.bands[b]) }, set: { model.setBand(b, Float($0)) }),
                           in: -12...12, step: 1) { Text(hertz(kiln_band_hz(Int32(b)))) }
                }
            }
        }
    }

    private func response(_ hz: Double) -> Double { Double(kiln_response(model.bands, model.bass, model.treble, hz)) }

    private func x(_ band: Int, _ size: CGSize) -> CGFloat {
        CGFloat(log(kiln_band_hz(Int32(band)) / low) / log(high / low)) * size.width
    }

    private func y(_ db: Double, _ size: CGSize) -> CGFloat {
        size.height * CGFloat(0.5 - min(max(db, -span), span) / (2 * span))
    }

    private func nearest(_ px: CGFloat, _ size: CGSize) -> Int {
        (0..<10).min { abs(x($0, size) - px) < abs(x($1, size) - px) } ?? 0
    }

    private func line(_ size: CGSize) -> Path {
        Path { p in
            for i in 0...120 {
                let t = Double(i) / 120
                let point = CGPoint(x: CGFloat(t) * size.width, y: y(response(low * pow(high / low, t)), size))
                if i == 0 { p.move(to: point) } else { p.addLine(to: point) }
            }
        }
    }

    private func fill(_ size: CGSize) -> Path {
        var p = line(size)
        p.addLine(to: CGPoint(x: size.width, y: size.height / 2))
        p.addLine(to: CGPoint(x: 0, y: size.height / 2))
        p.closeSubpath()
        return p
    }
}

/// A thin slider that fills from its origin, so Bass grows out from the middle.
struct Line: View {
    let title: String
    let value: Double
    let range: ClosedRange<Double>
    let origin: Double
    let text: String
    let tint: Color
    let change: (Double) -> Void

    var body: some View {
        HStack(spacing: 12) {
            Text(title).font(.system(size: 12)).frame(width: 46, alignment: .leading)
            GeometryReader { geo in
                let width = geo.size.width, mid = geo.size.height / 2
                let at = position(value) * width, from = position(origin) * width
                ZStack(alignment: .topLeading) {
                    Capsule().fill(Color.primary.opacity(0.14)).frame(width: width, height: 3).position(x: width / 2, y: mid)
                    Capsule().fill(tint).frame(width: max(abs(at - from), 0.01), height: 3).position(x: (at + from) / 2, y: mid)
                    Circle().fill(tint).frame(width: 12, height: 12).position(x: at, y: mid)
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                    let t = min(max(Double(drag.location.x / max(width, 1)), 0), 1)
                    change(range.lowerBound + t * (range.upperBound - range.lowerBound))
                })
            }
            .frame(height: 20)
            Text(text).font(.system(size: 12).monospacedDigit()).foregroundColor(.secondary)
                .lineLimit(1).fixedSize().frame(width: 36, alignment: .trailing)
        }
        .accessibilityRepresentation {
            Slider(value: Binding(get: { value }, set: { change($0) }), in: range) { Text(title) }
        }
    }

    private func position(_ v: Double) -> CGFloat {
        CGFloat((min(max(v, range.lowerBound), range.upperBound) - range.lowerBound) / (range.upperBound - range.lowerBound))
    }
}
