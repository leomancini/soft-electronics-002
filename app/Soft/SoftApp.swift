import Combine
import SwiftUI

@main
struct SoftApp: App {
    @StateObject private var ble = SoftBLE()

    var body: some Scene {
        WindowGroup {
            ContentView(ble: ble)
                .preferredColorScheme(.dark)
                #if targetEnvironment(macCatalyst)
                .onAppear {
                    for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
                        scene.titlebar?.titleVisibility = .hidden
                        scene.titlebar?.toolbar = nil
                    }
                }
                #endif
        }
    }
}

/// The animation clock, run locally like the board's (phase advances 2*speed per 33 ms)
/// and nudged toward the board's phase whenever a state read reports it.
final class PhaseClock {
    private var base = 0.0, baseTime = Date(), speed = 1.0
    private var drift = 0.0, driftStart = Date()

    func phase(_ now: Date) -> Double {
        let p = base + 2 * speed * now.timeIntervalSince(baseTime) * 1000 / 33
            + drift * min(1, now.timeIntervalSince(driftStart))   // eased in over a second
        return (p.truncatingRemainder(dividingBy: SoftEngine.wrap) + SoftEngine.wrap).truncatingRemainder(dividingBy: SoftEngine.wrap)
    }

    func setSpeed(_ s: Double, now: Date = Date()) {
        base = phase(now); baseTime = now; drift = 0; speed = s
    }

    func sync(remote: Double, latency: Double, speed s: Double, now: Date = Date()) {
        let w = SoftEngine.wrap
        let r = (remote + 2 * s * latency / 33).truncatingRemainder(dividingBy: w)
        let cur = phase(now)
        let d = ((r - cur).truncatingRemainder(dividingBy: w) + w * 1.5).truncatingRemainder(dividingBy: w) - w / 2
        base = abs(d) > 40 ? r : cur
        drift = abs(d) > 40 ? 0 : d
        baseTime = now; driftStart = now; speed = s
    }
}

/// Cools the app's previews (color temperature only, same brightness) to make up for a warm phone display (Night Shift, True Tone),
/// so they match the board. iOS doesn't tell apps whether Night Shift is on, so it's a
/// manual setting at the bottom of the controls sheet. Saved on the phone; the board is untouched.
final class ColorCalibration: ObservableObject {
    static let shared = ColorCalibration()
    @Published var warmth: Double = UserDefaults.standard.double(forKey: "warmth") {
        didSet { UserDefaults.standard.set(warmth, forKey: "warmth") }
    }
    /// 1 = the board's colors; below washes the previews out, above makes them richer.
    @Published var saturation: Double = UserDefaults.standard.object(forKey: "saturation") as? Double ?? 1 {
        didSet { UserDefaults.standard.set(saturation, forKey: "saturation") }
    }
    var isDefault: Bool { warmth == 0 && saturation == 1 }
}

struct ContentView: View {
    @ObservedObject var ble: SoftBLE
    @State private var clock = PhaseClock()
    @State private var detent: PresentationDetent =
        UserDefaults.standard.string(forKey: "demoExpand") == "1" ? .height(Controls.expandedHeight) : .height(Controls.sheetHeight)

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if ble.connected {
                VStack(spacing: 0) {
                    Header(ble: ble)
                        #if targetEnvironment(simulator)
                        .onAppear { DemoMenu.openIfAsked() }
                        #endif
                        .padding(.horizontal, 16)
                    Spacer(minLength: 12)
                    StylePager(ble: ble, clock: clock)
                        .padding(.top, 40)      // room below the header
                        .padding(.bottom, 28)   // and between the style name and the sheet
                    Spacer(minLength: 12)
                    #if targetEnvironment(macCatalyst)
                    // Mac sheets open as centered windows, so the controls stay inline there
                    Controls(ble: ble)
                        .padding(20)
                        .glassEffect(.regular, in: .rect(cornerRadius: 34))
                        .padding(.horizontal, 16)
                    #else
                    Color.clear.frame(height: Controls.sheetHeight)   // room for the sheet
                    #endif
                }
                .padding(.bottom, 8)
            } else if let id = ble.pairedID {
                VStack(spacing: 14) {
                    ProgressView()
                        .controlSize(.large)
                    Text("Looking for Soft Series \(id)…")
                        .font(.body)
                        .foregroundStyle(.secondary)
                    if ble.bluetoothIssue != nil {
                        BluetoothNotice(ble: ble)
                            .font(.subheadline)
                    }
                }
                .frame(maxHeight: .infinity)
                .overlay(alignment: .bottom) {
                    Button("Pair a Different Soft") { ble.forget() }
                        .buttonStyle(.plain)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 28)
                }
            } else {
                PairView(ble: ble)
            }
        }
        // a tap anywhere outside the swiped-up sheet drops it back down
        .simultaneousGesture(TapGesture().onEnded {
            if detent != .height(Controls.sheetHeight) {
                withAnimation(.smooth) { detent = .height(Controls.sheetHeight) }
            }
        })
        #if !targetEnvironment(macCatalyst)
        .sheet(isPresented: .constant(ble.connected)) {
            // Laid out once at full height and pinned to the sheet's top (an overlay doesn't
            // take part in layout), so the sliders stay put while the sheet moves; the sheet
            // just shows more or less of it.
            Color.clear
                .overlay(alignment: .top) {
                    Controls(ble: ble)
                        .padding(.horizontal, 34)
                        .padding(.top, 42)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .clipped()
                .presentationDetents([.height(Controls.sheetHeight), .height(Controls.expandedHeight)], selection: $detent)
                .presentationDragIndicator(.hidden)
                .presentationCornerRadius(56)   // top corners match the bottom ones (the display's)
                .presentationBackground(Color(white: 0.07))   // darker than the default sheet
                .presentationBackgroundInteraction(.enabled)   // the carousel stays usable
                .interactiveDismissDisabled()
        }
        #endif
        .onReceive(ble.phase) { clock.sync(remote: $0.0, latency: $0.1, speed: ble.speed) }
        .onChange(of: ble.speed) { _, s in clock.setSpeed(s) }
    }
}

// MARK: - the styles: a carousel of live previews, the centered one is the selection

struct StylePager: View {
    @ObservedObject var ble: SoftBLE
    let clock: PhaseClock
    @State private var position: Int?           // the centered slot (system scroll view)
    @State private var scrollPos: CGFloat = 0   // fractional slot position while scrolling
    @State private var shownAt = Date()         // the board's first state lands just after this

    /// Card height; the width follows the board's 135x240 screen.
    private let cardH: CGFloat = 325
    private let spacing: CGFloat = 16
    /// Room under each card for its name.
    private let nameGap: CGFloat = 16, nameH: CGFloat = 22
    /// The styles repeat this many times, so the carousel wraps around seamlessly
    /// (it starts in the middle; slots are lazy, so only the visible ones exist).
    private let loops = 200

    private var n: Int { max(1, ble.styles.count) }

    /// The slot nearest `from` that shows style `viz`.
    private func slot(for viz: Int, near from: Int) -> Int {
        let d = ((viz - from % n) % n + n + n / 2) % n - n / 2
        return from + d
    }

    var body: some View {
        let cardW = cardH * CGFloat(SoftEngine.W) / CGFloat(SoftEngine.H)
        let step = cardW + spacing
        GeometryReader { geo in
            ScrollView(.horizontal) {
                LazyHStack(spacing: spacing) {
                    ForEach(0..<(n * loops), id: \.self) { i in
                        let off = abs(CGFloat(i) - scrollPos)
                        let d = min(1, off)
                        VStack(spacing: nameGap) {
                            StyleView(ble: ble, clock: clock, viz: i % n, active: off < 1.6)
                                .frame(width: cardW, height: cardH)
                                .clipShape(.rect(cornerRadius: 24))
                                .opacity(1 - 0.75 * d)
                                .scaleEffect(1 - 0.06 * d)
                            // the name rides along with its card and fades in as it centers
                            Text(i % n < ble.styles.count ? ble.styles[i % n].name : "")
                                .font(.headline)
                                .fixedSize()
                                .frame(width: cardW, height: nameH)
                                .opacity(max(0, 1 - 1.8 * off))
                        }
                        .onTapGesture { withAnimation(.smooth) { position = i } }
                        .accessibilityHidden(true)   // the pager itself is the adjustable element
                        .id(i)
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, (geo.size.width - cardW) / 2, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
            .scrollPosition(id: $position, anchor: .center)
            .scrollIndicators(.hidden)
            .onScrollGeometryChange(for: CGFloat.self) { g in
                (g.contentOffset.x + g.contentInsets.leading) / step
            } action: { _, p in
                scrollPos = p
            }
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.2),
                                         .init(color: .black, location: 0.8), .init(color: .clear, location: 1)],
                                 startPoint: .leading, endPoint: .trailing))
        }
        .frame(height: cardH + nameGap + nameH)
        .accessibilityElement()
        .accessibilityLabel("Style")
        .accessibilityValue(ble.viz < ble.styles.count ? ble.styles[ble.viz].name : "")
        .accessibilityAdjustableAction { dir in
            ble.setViz(dir == .increment ? (ble.viz + 1) % n : (ble.viz + n - 1) % n)
        }
        .onAppear {
            shownAt = Date()
            let start = n * (loops / 2) + ble.viz
            position = start
            scrollPos = CGFloat(start)
        }
        .onChange(of: position) { _, p in if let p, p % n != ble.viz { ble.setViz(p % n) } }
        .onChange(of: ble.viz) { _, v in
            guard let p = position, p % n != v else { return }
            let to = slot(for: v, near: p)
            // On connect the board's saved style arrives a moment after the carousel shows:
            // jump straight there. Later changes (from another phone) slide.
            if Date().timeIntervalSince(shownAt) < 2 {
                var t = Transaction(); t.disablesAnimations = true
                withTransaction(t) { position = to; scrollPos = CGFloat(to) }
            } else {
                withAnimation(.smooth) { position = to }
            }
        }
    }
}

/// One style, live, as the board would show it in the current color.
struct StyleView: View {
    @ObservedObject var ble: SoftBLE
    let clock: PhaseClock
    let viz: Int
    let active: Bool
    @State private var renderer = SoftRenderer()
    @ObservedObject private var cal = ColorCalibration.shared

    var body: some View {
        TimelineView(.animation(paused: !active)) { ctx in
            if active, viz < ble.styles.count,
               let img = renderer.render(viz: viz, stops: ble.styles[viz].stops, hue: ble.hue,
                                         phase: clock.phase(ctx.date), zoom: ble.zoom, warmth: cal.warmth, saturation: cal.saturation) {
                Image(decorative: img, scale: 1)
                    .resizable()
                    .interpolation(.medium)
                    .aspectRatio(contentMode: .fill)
            } else {
                Color.black
            }
        }
        // The backlight looks far brighter at low PWM than a linear scale suggests, so
        // the preview follows a perceptual (gamma) curve; screen off dims it right down.
        .overlay(Color.black.opacity(ble.on ? 1 - pow(ble.brightness / 255, 0.45) : 0.85))
        .animation(.easeOut(duration: 0.3), value: ble.on)
    }
}

// MARK: - header: screen power, board name, battery

struct Header: View {
    @ObservedObject var ble: SoftBLE

    var body: some View {
        GlassEffectContainer {
            HStack(spacing: 10) {
                Button {
                    ble.setOn(!ble.on)
                } label: {
                    Image(systemName: "power")
                        .font(.system(size: 16, weight: .semibold))
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                // white when the screen is on, dim gray when it's off
                .foregroundStyle(ble.on ? AnyShapeStyle(.white) : AnyShapeStyle(.tertiary))
                .animation(.easeOut(duration: 0.2), value: ble.on)
                .accessibilityLabel("Screen")
                .accessibilityValue(ble.on ? "On" : "Off")
                Menu {
                    if ble.demo {
                        Button("Exit Demo", systemImage: "xmark") { ble.forget() }
                    } else {
                        Button("Show Number", systemImage: "number") { ble.flashCode() }
                            .disabled(ble.codeShowing)
                        Button("Disconnect", systemImage: "antenna.radiowaves.left.and.right.slash") { ble.forget() }
                    }
                } label: {
                    HStack(spacing: 5) {   // plain text with a chevron: a dropdown, not a button
                        Text(ble.name)
                            .font(.subheadline.weight(.semibold))
                        Image(systemName: "chevron.down")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.secondary)
                    }
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 10)
                    .contentShape(.rect)
                }
                .tint(.white)   // keep the name white, not the accent color
                Spacer()
                if let pct = ble.battery {
                    BatteryBadge(percent: pct, plugged: ble.plugged, charging: ble.charging)
                        .padding(.trailing, 6)   // just the badge, no glass behind it
                }
            }
        }
    }
}

// MARK: - controls

/// Color, speed, scale, screen and brightness. On iPhone they live in a bottom sheet.
struct Controls: View {
    @ObservedObject var ble: SoftBLE
    @ObservedObject private var cal = ColorCalibration.shared
    static let sheetHeight: CGFloat = 272
    /// Swiped up: also shows the Night Shift section, with the previews still in view.
    static let expandedHeight: CGFloat = 480

    var body: some View {
        VStack(spacing: 0) {
            sliders
            #if !targetEnvironment(macCatalyst)
            // below the fold: always laid out (so nothing moves), revealed by swiping the sheet up
            Divider()
                .padding(.top, 36)
            PhoneDisplaySection(cal: cal)
                .padding(.top, 24)
            #endif
        }
    }

    private var sliders: some View {
        GlassEffectContainer(spacing: 12) {
                VStack(spacing: 30) {
                    ControlRow(icon: "paintpalette") {
                        SpectrumSlider(hue: Binding(get: { ble.hue }, set: { ble.setHue($0) }))
                    }

                    ControlRow(icon: "gauge.with.dots.needle.67percent") {
                        GlassSlider(value: Binding(get: { ble.speed }, set: { ble.setSpeed(($0 * 20).rounded() / 20) }), in: 0...4)
                            .accessibilityLabel("Speed")
                    }
                    ControlRow(icon: "plus.magnifyingglass") {
                        GlassSlider(value: Binding(get: { ble.zoom }, set: { ble.setZoom(($0 * 20).rounded() / 20) }), in: 0.4...3)
                            .accessibilityLabel("Scale")
                    }
                    ControlRow(icon: "sun.max") {
                        GlassSlider(value: Binding(get: { ble.brightness }, set: { ble.setBrightness($0.rounded()) }), in: 5...255)
                            .accessibilityLabel("Brightness")
                    }
                    .disabled(!ble.on)   // the screen is off
                    .opacity(ble.on ? 1 : 0.35)
                }
        }
    }
}

/// Below the board's controls, shown only when the sheet is swiped up: cools the previews to
/// make up for a warm phone display (Night Shift). A phone setting, not the board's.
struct PhoneDisplaySection: View {
    @ObservedObject var cal: ColorCalibration

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("Calibration")
                    .font(.headline)
                Spacer()
                Button("Reset") { withAnimation(.smooth) { cal.warmth = 0; cal.saturation = 1 } }
                    .buttonStyle(.plain)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .opacity(cal.isDefault ? 0 : 1)
                    .disabled(cal.isDefault)
            }
            ControlRow(icon: "thermometer.sun") {
                GlassSlider(value: $cal.warmth, in: 0...1)
                    .accessibilityLabel("Night Shift correction")
                    .accessibilityHint("Slide until the previews match your Soft")
            }
            .padding(.top, 18)
            ControlRow(icon: "drop.halffull") {
                GlassSlider(value: $cal.saturation, in: 0.4...1.6)
                    .accessibilityLabel("Saturation")
                    .accessibilityHint("Slide until the previews match your Soft")
            }
            .padding(.top, 30)
        }
    }
}

struct ControlRow<Content: View>: View {
    let icon: String
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 26) {
            Image(systemName: icon)
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(.tertiary)
                .frame(width: 28)
            content
        }
    }
}

/// Hue picker: the spectrum as the track, a glass knob filled with the picked color.
/// Hue wraps at 256 (back to red), so the track stops at pink to show red only once.
struct SpectrumSlider: View {
    @Binding var hue: Int
    @ObservedObject private var cal = ColorCalibration.shared
    private let knob: CGFloat = 34
    private let top = 232

    /// The board's color for hue `h`, with the same Night Shift calibration as the previews,
    /// so a spot on the track looks like what the board will show.
    static func color(_ h: Int, _ cal: ColorCalibration = .shared) -> Color {
        let c = SoftEngine.hsv(h, 255, 255)
        var px = UInt32(c.0) | UInt32(c.1) << 8 | UInt32(c.2) << 16 | 0xFF00_0000
        if cal.warmth > 0 || cal.saturation != 1 { px = SoftRenderer.cool(px, cal.warmth, cal.saturation) }
        return Color(red: Double(px & 0xFF) / 255, green: Double(px >> 8 & 0xFF) / 255, blue: Double(px >> 16 & 0xFF) / 255)
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, travel = max(1, w - knob)
            let stops = stride(from: 0, through: top, by: 8).map { h in
                Gradient.Stop(color: Self.color(h, cal), location: (knob / 2 + travel * CGFloat(h) / CGFloat(top)) / w)
            }
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(LinearGradient(stops: stops, startPoint: .leading, endPoint: .trailing))
                    .frame(height: 14)   // full width: lines up with the icons and the other sliders' ends
                GlassKnob(size: knob)
                    .offset(x: travel * CGFloat(min(hue, top)) / CGFloat(top))
            }
            .frame(height: knob)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                let h = Int(((g.location.x - knob / 2) / travel * CGFloat(top)).rounded())
                let v = min(top, max(0, h))
                if v != hue { hue = v }
            })
        }
        .frame(height: knob)
        .accessibilityElement()
        .accessibilityLabel("Color")
        .accessibilityValue("\(hue * 360 / 256) degrees")
        .accessibilityAdjustableAction { dir in
            hue = dir == .increment ? min(top, hue + 8) : max(0, hue - 8)
        }
    }
}

// MARK: - pairing

/// First run: type the number your Soft shows on its screen.
struct PairView: View {
    @ObservedObject var ble: SoftBLE
    @State private var code = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 28) {
            Spacer()
            VStack(spacing: 10) {
                Text("Pair Your Soft")
                    .font(.largeTitle.bold())
                Text("Enter the number on your Soft")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 320)
            }

            Group {
                if ble.pairing {
                    HStack(spacing: 8) { ProgressView(); Text("Connecting…") }
                } else if ble.bluetoothIssue != nil {
                    BluetoothNotice(ble: ble)
                } else if let e = ble.pairError {
                    Text(e).foregroundStyle(.orange)
                } else {
                    Text(ble.nearby.isEmpty ? "No Softs nearby yet" : ble.nearby.count == 1 ? "1 Soft nearby" : "\(ble.nearby.count) Softs nearby")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.subheadline)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(height: 24)   // fixed, so the digit boxes never move

            GlassEffectContainer(spacing: 10) {
                VStack(spacing: 10) {   // stacked like the number on the board
                    ForEach(0..<3, id: \.self) { i in
                        let ch = i < code.count ? String(code[code.index(code.startIndex, offsetBy: i)]) : ""
                        Text(ch)
                            .font(.system(size: 40, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .frame(width: 72, height: 64)
                            .glassEffect(.regular, in: .rect(cornerRadius: 18))
                            .overlay {
                                if i == code.count && !ble.pairing {
                                    RoundedRectangle(cornerRadius: 18).strokeBorder(.white.opacity(0.6), lineWidth: 2)
                                }
                            }
                    }
                }
            }
            .accessibilityElement()
            .accessibilityLabel("Number")
            .accessibilityValue(code.isEmpty ? "empty" : code.map(String.init).joined(separator: " "))

            Spacer()
            Keypad(code: $code, enabled: !ble.pairing)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 12)
        // no Soft at hand: look around the app with a pretend one
        .overlay(alignment: .topTrailing) {
            Button("Try a Demo") { ble.startDemo() }
                .buttonStyle(.plain)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .contentShape(.rect)
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(characters: .decimalDigits) { k in   // typing works too (Mac, hardware keyboards)
            if code.count < 3 && !ble.pairing { code += k.characters }
            return .handled
        }
        .onKeyPress(.delete) { if !code.isEmpty && !ble.pairing { code.removeLast() }; return .handled }
        .onAppear { focused = true; ble.showNumbers(true) }
        .onDisappear { ble.showNumbers(false) }
        .onChange(of: code) { _, v in
            let digits = String(v.filter(\.isNumber).prefix(3))
            if digits.count == 3 { ble.pair(code: digits) } else { ble.cancelPairing(); ble.pairError = nil }
        }
        .onChange(of: ble.pairError) { _, e in if e != nil { code = "" } }
    }
}

/// Says why no Soft can be found when Bluetooth is off or not allowed. Not allowed: a tap
/// opens the app's page in Settings, where the switch is.
struct BluetoothNotice: View {
    @ObservedObject var ble: SoftBLE

    var body: some View {
        if ble.bluetooth == .unauthorized, let url = URL(string: UIApplication.openSettingsURLString) {
            Button {
                UIApplication.shared.open(url)
            } label: {
                HStack(spacing: 4) {
                    Text(ble.bluetoothIssue ?? "")
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                }
            }
            .buttonStyle(.plain)
            .foregroundStyle(.orange)
        } else {
            Text(ble.bluetoothIssue ?? "").foregroundStyle(.orange)
        }
    }
}

/// Digits only: 1-9, then 0 and delete. Glass keys, no letters.
struct Keypad: View {
    @Binding var code: String
    let enabled: Bool

    var body: some View {
        let rows: [[String]] = [["1", "2", "3"], ["4", "5", "6"], ["7", "8", "9"], ["", "0", "⌫"]]
        GlassEffectContainer(spacing: 12) {
            VStack(spacing: 12) {
                ForEach(rows, id: \.self) { row in
                    HStack(spacing: 12) {
                        ForEach(row, id: \.self) { k in
                            if k.isEmpty {
                                Color.clear.frame(maxWidth: .infinity, maxHeight: 58)
                            } else {
                                Button {
                                    if k == "⌫" { if !code.isEmpty { code.removeLast() } }
                                    else if code.count < 3 { code += k }
                                } label: {
                                    Group {
                                        if k == "⌫" { Image(systemName: "delete.left") } else { Text(k) }
                                    }
                                    .font(.system(size: 28, weight: .medium, design: .rounded))
                                    .frame(maxWidth: .infinity, minHeight: 58)
                                    .contentShape(.rect)
                                }
                                .buttonStyle(.plain)
                                .glassEffect(.regular.interactive(), in: .capsule)
                                .accessibilityLabel(k == "⌫" ? "Delete" : k)
                            }
                        }
                    }
                }
            }
        }
        .disabled(!enabled)
        .frame(maxWidth: 360)
    }
}

#if targetEnvironment(simulator)
/// For screenshots: -demoMenu 1 opens the board menu (the first menu button on screen).
enum DemoMenu {
    static func openIfAsked() {
        guard UserDefaults.standard.string(forKey: "demoMenu") == "1" else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
                for w in scene.windows {
                    if let b = find(in: w), let i = b.contextMenuInteraction {
                        let sel = NSSelectorFromString("_presentMenuAtLocation:")
                        if i.responds(to: sel) {
                            i.perform(sel, with: NSValue(cgPoint: CGPoint(x: b.bounds.midX, y: b.bounds.midY)))
                        } else { b.performPrimaryAction() }
                        return
                    }
                }
            }
        }
    }

    private static func find(in v: UIView) -> UIButton? {
        if let b = v as? UIButton, b.menu != nil || b.showsMenuAsPrimaryAction { return b }
        for s in v.subviews { if let b = find(in: s) { return b } }
        return nil
    }
}
#endif

/// The sliders' knob: a translucent glass bubble.
struct GlassKnob: View {
    let size: CGFloat
    var body: some View {
        Color.clear
            .frame(width: size, height: size)
            .glassEffect(.regular.interactive(), in: .circle)
    }
}

/// A grayscale slider in the same shape as the color slider: a capsule track, lighter up
/// to the value, and a glass knob.
struct GlassSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    private let knob: CGFloat = 34

    init(value: Binding<Double>, in range: ClosedRange<Double>) {
        _value = value
        self.range = range
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, travel = max(1, w - knob)
            let f = CGFloat((min(max(value, range.lowerBound), range.upperBound) - range.lowerBound) / (range.upperBound - range.lowerBound))
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.14)).frame(height: 14)
                Capsule().fill(.white.opacity(0.6)).frame(width: knob / 2 + travel * f, height: 14)
                GlassKnob(size: knob).offset(x: travel * f)
            }
            .frame(height: knob)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                let t = min(1, max(0, (g.location.x - knob / 2) / travel))
                let v = range.lowerBound + Double(t) * (range.upperBound - range.lowerBound)
                if v != value { value = v }
            })
        }
        .frame(height: knob)
        .accessibilityElement()
        .accessibilityValue("\(Int(((value - range.lowerBound) / (range.upperBound - range.lowerBound) * 100).rounded())) percent")
        .accessibilityAdjustableAction { dir in
            let step = (range.upperBound - range.lowerBound) / 20
            value = dir == .increment ? min(range.upperBound, value + step) : max(range.lowerBound, value - step)
        }
    }
}
