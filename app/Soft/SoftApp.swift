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

struct ContentView: View {
    @ObservedObject var ble: SoftBLE
    @State private var clock = PhaseClock()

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
                    StyleSwitcher(ble: ble)
                        .padding(.top, 16)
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
        #if !targetEnvironment(macCatalyst)
        .sheet(isPresented: .constant(ble.connected)) {
            Controls(ble: ble)
                .padding(.horizontal, 34)
                .padding(.top, 42)
                .frame(maxHeight: .infinity, alignment: .top)
                .presentationDetents([.height(Controls.sheetHeight), .medium])
                .presentationDragIndicator(.hidden)
                .presentationCornerRadius(56)   // top corners match the bottom ones (the display's)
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
    private let cardH: CGFloat = 300
    private let spacing: CGFloat = 16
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
                        let d = min(1, abs(CGFloat(i) - scrollPos))
                        StyleView(ble: ble, clock: clock, viz: i % n, active: abs(CGFloat(i) - scrollPos) < 1.6)
                            .frame(width: cardW, height: cardH)
                            .clipShape(.rect(cornerRadius: 24))
                            .opacity(1 - 0.65 * d)
                            .scaleEffect(1 - 0.06 * d)
                            .onTapGesture { withAnimation(.smooth) { position = i } }
                            .accessibilityHidden(true)   // the style name below is adjustable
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
        .frame(height: cardH)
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

    var body: some View {
        TimelineView(.animation(paused: !active)) { ctx in
            if active, viz < ble.styles.count,
               let img = renderer.render(viz: viz, stops: ble.styles[viz].stops, hue: ble.hue,
                                         phase: clock.phase(ctx.date), zoom: ble.zoom) {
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
                    Button("Show Number", systemImage: "number") { ble.flashCode() }
                        .disabled(ble.codeShowing)
                    Button("Forget This Soft", systemImage: "antenna.radiowaves.left.and.right.slash") { ble.forget() }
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
    static let sheetHeight: CGFloat = 248

    var body: some View {
        GlassEffectContainer(spacing: 12) {
                VStack(spacing: 22) {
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

/// The current style's name, fading through black when it changes; swipe or tap the
/// carousel to change style.
struct StyleSwitcher: View {
    @ObservedObject var ble: SoftBLE
    @State private var shown = ""
    @State private var visible = true
    @State private var fade: Task<Void, Never>?

    private var name: String { ble.viz < ble.styles.count ? ble.styles[ble.viz].name : "" }

    var body: some View {
        let n = max(1, ble.styles.count)
        Text(shown)
            .font(.headline)
            .opacity(visible ? 1 : 0)
            .onAppear { shown = name }
            .onChange(of: name) { _, new in
                fade?.cancel()
                fade = Task { @MainActor in
                    withAnimation(.easeIn(duration: 0.14)) { visible = false }
                    try? await Task.sleep(for: .milliseconds(140))
                    if Task.isCancelled { return }
                    shown = new
                    withAnimation(.easeOut(duration: 0.2)) { visible = true }
                }
            }
            .accessibilityLabel("Style")
            .accessibilityValue(name)
            .accessibilityAdjustableAction { dir in
                ble.setViz(dir == .increment ? (ble.viz + 1) % n : (ble.viz + n - 1) % n)
            }
    }
}

struct ControlRow<Content: View>: View {
    let icon: String
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 20) {
            Image(systemName: icon)
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 28)
            content
        }
    }
}

/// Hue picker: the spectrum as the track, a glass knob filled with the picked color.
/// Hue wraps at 256 (back to red), so the track stops at pink to show red only once.
struct SpectrumSlider: View {
    @Binding var hue: Int
    private let knob: CGFloat = 34
    private let top = 232

    static func color(_ h: Int) -> Color {
        let c = SoftEngine.hsv(h, 255, 255)
        return Color(red: Double(c.0) / 255, green: Double(c.1) / 255, blue: Double(c.2) / 255)
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, travel = max(1, w - knob)
            let stops = stride(from: 0, through: top, by: 8).map { h in
                Gradient.Stop(color: Self.color(h), location: (knob / 2 + travel * CGFloat(h) / CGFloat(top)) / w)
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
