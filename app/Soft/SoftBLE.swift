import Combine
import CoreBluetooth
import Foundation

struct SoftStyle: Equatable {
    let name: String
    let stops: [[Int]]   // [pos, hue offset mod 256, sat, val]
}

/// Bluetooth link to a Soft board, and the app's copy of its settings. The GATT protocol
/// is documented above `beginBle()` in soft/soft.ino:
///   state  read/notify  compact JSON (reads include the animation phase "p"; notifications don't)
///   set    write        query string, e.g. "hue=40&viz=2"
///   styles read         binary color stops for each visualization
final class SoftBLE: NSObject, ObservableObject {
    static let service = CBUUID(string: "4c0e0001-dc08-4c94-8a4e-8eba7851b457")
    static let stateChar = CBUUID(string: "4c0e0002-dc08-4c94-8a4e-8eba7851b457")
    static let setChar = CBUUID(string: "4c0e0003-dc08-4c94-8a4e-8eba7851b457")
    static let stylesChar = CBUUID(string: "4c0e0004-dc08-4c94-8a4e-8eba7851b457")

    // Board state, as last known (local changes apply immediately).
    @Published var connected = false
    @Published var name = ""
    @Published var styles: [SoftStyle] = []
    @Published var viz = 0
    @Published var hue = 190
    @Published var speed = 1.0
    @Published var zoom = 1.0
    @Published var brightness = 255.0
    @Published var on = true
    @Published var battery: Int?
    @Published var plugged = false
    @Published var charging = false
    @Published var codeShowing = false   // the board's number is on its screen

    /// The board this app is paired with, by ID ("2-431"); nil until the user pairs.
    @Published var pairedID: String? = UserDefaults.standard.string(forKey: "pairedID")
    /// IDs of unpaired-for boards seen nearby (for the pairing screen).
    @Published var nearby: [String] = []
    @Published private(set) var pairing = false
    @Published var pairError: String?
    /// Bluetooth's state, so the app can say why it finds nothing (off, or not allowed).
    @Published private(set) var bluetooth: CBManagerState = .unknown
    /// Showing a pretend board (no hardware needed): "Try a Demo" on the pairing screen.
    @Published private(set) var demo = false

    /// Fresh phase from a state read: (phase, one-way latency in ms). For the preview clock.
    let phase = PassthroughSubject<(Double, Double), Never>()

    private var central: CBCentralManager!
    private var board: CBPeripheral?
    private var stateCh: CBCharacteristic?
    private var setCh: CBCharacteristic?
    private var pending: [(String, String)] = []   // settings waiting to be written, in order
    private var writing = false
    private var touched: [String: Date] = [:]   // local changes win over board state for a moment
    private var readStarted: Date?
    private var poll: Timer?
    private var seen: [String: CBPeripheral] = [:]   // nearby boards by ID
    private var pendingCode: String?                 // the number the user typed
    private var pairTimeout: Timer?
    // While the pairing screen is open, the app briefly connects to each board nearby and
    // asks it to show its number ("code=12"), every 10 s so the numbers stay up.
    private var showingNumbers = false
    private var pinging: String?                     // ID of the board being asked
    private var pinged: [String: Date] = [:]
    private var pingTimeout: Timer?

    override init() {
        super.init()
        #if targetEnvironment(simulator)
        DispatchQueue.main.async { self.startSimulatorDemo() }
        #else
        central = CBCentralManager(delegate: self, queue: .main)
        #endif
    }

    // MARK: settings

    func setViz(_ v: Int) { viz = v; send("viz", "\(v)") }
    func setHue(_ v: Int) { hue = v; send("hue", "\(v)") }
    func setSpeed(_ v: Double) { speed = v; send("speed", String(format: "%.2f", v)) }
    func setZoom(_ v: Double) { zoom = v; send("zoom", String(format: "%.2f", v)) }
    func setBrightness(_ v: Double) { brightness = v; send("brightness", "\(Int(v.rounded()))") }
    func setOn(_ v: Bool) { on = v; send("on", v ? "1" : "0") }
    /// Shows the board's number on its screen for a few seconds.
    func flashCode(seconds: Int = 4) { send("code", "\(seconds)") }

    // MARK: pairing
    // Each board shows its number (its ID) on screen at power-on and when its BOOT button is
    // pressed. Typing that number pairs the app with that board; from then on it connects
    // only to it. (The ID is also in the advertised name, so this picks your board out of
    // the ones nearby; it isn't a security boundary.)

    func pair(code: String) {
        pairError = nil
        pendingCode = code
        pairing = true
        pairTimeout?.invalidate()
        pairTimeout = Timer.scheduledTimer(withTimeInterval: 8, repeats: false) { [weak self] _ in
            guard let self, self.pairing else { return }
            self.pairing = false
            self.pendingCode = nil
            if let b = self.board { self.central.cancelPeripheralConnection(b) }
            self.pairError = "No Soft with number \(code) nearby."
        }
        if let id = seen.keys.first(where: { Self.code(of: $0) == code }), board == nil { connect(seen[id]!) }
    }

    /// The pairing screen is open: nearby boards show their numbers.
    func showNumbers(_ on: Bool) {
        showingNumbers = on
        if on { pinged.removeAll(); scan() }
    }

    func cancelPairing() {
        pairTimeout?.invalidate()
        pairing = false
        pendingCode = nil
    }

    /// Unpairs (or leaves the demo) and goes back to the pairing screen.
    func forget() {
        demo = false
        UserDefaults.standard.removeObject(forKey: "pairedID")
        pairedID = nil
        if let b = board { central.cancelPeripheralConnection(b) } else { reset() }
    }

    /// Why no board can be found, when Bluetooth itself is the reason; nil when it's fine.
    var bluetoothIssue: String? {
        switch bluetooth {
        case .poweredOff: "Turn on Bluetooth to find your Soft"
        case .unauthorized: "Allow Bluetooth for Soft in Settings"
        case .unsupported: "This device doesn’t have Bluetooth"
        default: nil
        }
    }

    // MARK: demo
    // A pretend board with the firmware's styles, so the app can be tried without a Soft
    // (and reviewed by App Review, who don't have one). Nothing is sent anywhere; the
    // previews run on the phone's own clock. Disconnect in the name menu leaves it.

    func startDemo() {
        cancelPairing()
        pairError = nil
        demo = true
        central?.stopScan()
        if let b = board { central.cancelPeripheralConnection(b) }
        styles = Self.demoStyles
        name = "Demo Soft"
        viz = 8; hue = 190; speed = 1; zoom = 1; brightness = 255; on = true
        battery = 88; plugged = false; charging = false; codeShowing = false
        connected = true
    }

    /// "2-431" -> "431"
    static func code(of id: String) -> String { String(id.split(separator: "-").last ?? "") }
    /// "Soft Series 2-431" -> "2-431"
    static func id(fromName n: String?) -> String? {
        guard let n, n.hasPrefix("Soft Series ") else { return nil }
        return String(n.dropFirst("Soft Series ".count))
    }

    /// Writes are coalesced: while one is in flight, newer values replace older ones for
    /// the same key, so dragging a slider never queues up a backlog.
    private func send(_ key: String, _ value: String) {
        touched[key] = Date()
        pending.removeAll { $0.0 == key }
        pending.append((key, value))
        flush()
    }

    private func flush() {
        guard !writing, !pending.isEmpty, let board, let setCh else { return }
        let q = pending.map { "\($0.0)=\($0.1)" }.joined(separator: "&")
        pending.removeAll()
        writing = true
        board.writeValue(Data(q.utf8), for: setCh, type: .withResponse)
    }

    private func readState() {
        guard let board, let stateCh else { return }
        readStarted = Date()
        board.readValue(for: stateCh)
    }

    /// Board state JSON with short keys: id v h p s z b o bat pl ch c
    private func apply(_ d: [String: Any]) {
        let now = Date()
        func fresh(_ k: String) -> Bool { now.timeIntervalSince(touched[k] ?? .distantPast) > 1.5 }
        if let id = d["id"] as? String {
            name = "Soft Series \(id)"
            if pendingCode != nil, Self.code(of: id) == pendingCode {   // paired
                pendingCode = nil
                pairing = false
                pairTimeout?.invalidate()
                pairedID = id
                UserDefaults.standard.set(id, forKey: "pairedID")
                flashCode(seconds: 3)   // the number lights up on the board that paired
                connected = !styles.isEmpty
            }
        }
        if fresh("viz"), let v = d["v"] as? Int, v != viz { viz = v }
        if fresh("hue"), let v = d["h"] as? Int, v != hue { hue = v }
        if fresh("speed"), let v = d["s"] as? Double, v != speed { speed = v }
        if fresh("zoom"), let v = d["z"] as? Double, v != zoom { zoom = v }
        if fresh("brightness"), let v = d["b"] as? Double, v != brightness { brightness = v }
        if fresh("on"), let v = d["o"] as? Int, (v != 0) != on { on = v != 0 }
        let bat = d["bat"] as? Int
        if bat != battery { battery = bat }
        let pl = (d["pl"] as? Int ?? 0) != 0, ch = (d["ch"] as? Int ?? 0) != 0
        if pl != plugged { plugged = pl }
        if ch != charging { charging = ch }
        let c = (d["c"] as? Int ?? 0) != 0
        if c != codeShowing { codeShowing = c }
    }

    // MARK: connection

    private func scan() {
        guard central != nil, central.state == .poweredOn, board == nil, !demo else { return }
        central.scanForPeripherals(withServices: [Self.service], options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
    }

    private func connect(_ p: CBPeripheral) {
        central.stopScan()
        board = p
        p.delegate = self
        central.connect(p)
    }

    private func reset() {
        poll?.invalidate()
        pingTimeout?.invalidate()
        if let id = pinging { pinged[id] = Date() }
        pinging = nil
        board = nil
        stateCh = nil
        setCh = nil
        writing = false
        pending.removeAll()
        connected = demo
        scan()
    }

    /// styles characteristic: count, then per style: name length, name, stop count,
    /// and 4 bytes per stop (pos, hue offset mod 256, sat, val).
    private func decodeStyles(_ d: Data) -> [SoftStyle] {
        let b = [UInt8](d)
        guard !b.isEmpty else { return [] }
        var out: [SoftStyle] = []
        var i = 1
        for _ in 0..<Int(b[0]) {
            guard i < b.count else { break }
            let nl = Int(b[i]); i += 1
            let name = String(decoding: b[i..<min(i + nl, b.count)], as: UTF8.self); i += nl
            guard i < b.count else { break }
            let n = Int(b[i]); i += 1
            var stops: [[Int]] = []
            for _ in 0..<n where i + 3 < b.count {
                stops.append([Int(b[i]), Int(b[i + 1]), Int(b[i + 2]), Int(b[i + 3])])
                i += 4
            }
            out.append(SoftStyle(name: name, stops: stops))
        }
        return out
    }
}

extension SoftBLE: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ c: CBCentralManager) {
        bluetooth = c.state
        if c.state == .poweredOn { scan() } else { reset() }
    }

    func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral, advertisementData: [String: Any], rssi: NSNumber) {
        guard board == nil, !demo,
              let id = Self.id(fromName: advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? p.name) else { return }
        if seen[id] == nil {
            seen[id] = p
            nearby = seen.keys.sorted()
        }
        if id == pairedID || (pendingCode != nil && Self.code(of: id) == pendingCode) {
            connect(p)
        } else if showingNumbers, pairedID == nil, pendingCode == nil,
                  Date().timeIntervalSince(pinged[id] ?? .distantPast) > 10 {
            pinging = id
            connect(p)
            pingTimeout = Timer.scheduledTimer(withTimeInterval: 5, repeats: false) { [weak self] _ in
                guard let self, let b = self.board, self.pinging != nil else { return }
                self.central.cancelPeripheralConnection(b)
            }
        }
    }

    func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
        p.discoverServices([Self.service])
    }


    func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) { reset() }
    func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) { reset() }
}

extension SoftBLE: CBPeripheralDelegate {
    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        guard let svc = p.services?.first(where: { $0.uuid == Self.service }) else { return }
        p.discoverCharacteristics([Self.stateChar, Self.setChar, Self.stylesChar], for: svc)
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor svc: CBService, error: Error?) {
        if pinging != nil {   // just ask it to show its number, then let go
            if let set = svc.characteristics?.first(where: { $0.uuid == Self.setChar }) {
                p.writeValue(Data("code=12".utf8), for: set, type: .withResponse)
            } else { central.cancelPeripheralConnection(p) }
            return
        }
        for ch in svc.characteristics ?? [] {
            switch ch.uuid {
            case Self.stateChar:
                stateCh = ch
                p.setNotifyValue(true, for: ch)
            case Self.setChar:
                setCh = ch
            case Self.stylesChar:
                p.readValue(for: ch)
            default: break
            }
        }
        readState()
        // keep the preview's clock lined up with the board's
        poll = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.readState() }
    }

    func peripheral(_ p: CBPeripheral, didWriteValueFor ch: CBCharacteristic, error: Error?) {
        if pinging != nil { central.cancelPeripheralConnection(p); return }
        writing = false
        flush()
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor ch: CBCharacteristic, error: Error?) {
        guard error == nil, !demo, let data = ch.value else { return }
        if ch.uuid == Self.stylesChar {
            styles = decodeStyles(data)
            connected = !styles.isEmpty && pendingCode == nil && pairedID != nil
            return
        }
        guard ch.uuid == Self.stateChar,
              let d = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        apply(d)
        // Reads carry the phase; notifications don't.
        if let p = d["p"] as? Double {
            let rtt = readStarted.map { Date().timeIntervalSince($0) * 1000 } ?? 0
            phase.send((p, rtt / 2))
        }
    }
}

extension SoftBLE {
    /// The firmware's styles, for the demo (generated from the stop arrays in
    /// soft/soft.ino; regenerate if they change).
    static let demoStyles: [SoftStyle] = [
        SoftStyle(name: "Plasma", stops: [[0,0,150,255], [51,21,110,255], [102,43,60,255], [153,235,140,255], [204,213,170,245], [255,0,150,255]]),
        SoftStyle(name: "Silk", stops: [[0,0,240,60], [100,0,200,200], [140,8,50,255], [170,0,170,230], [255,246,240,60]]),
        SoftStyle(name: "Lava", stops: [[0,128,180,22], [96,128,160,45], [116,0,255,150], [128,0,240,255], [180,16,150,255], [255,28,50,255]]),
        SoftStyle(name: "Ripples", stops: [[0,0,255,40], [90,0,240,150], [170,12,170,240], [230,24,60,255], [255,24,20,255]]),
        SoftStyle(name: "Aurora", stops: [[0,150,200,10], [90,0,255,110], [170,24,200,230], [230,48,120,255], [255,56,40,255]]),
        SoftStyle(name: "Tunnel", stops: [[0,0,255,20], [64,0,220,220], [110,10,60,255], [150,128,160,200], [200,128,230,70], [255,0,255,20]]),
        SoftStyle(name: "Kaleido", stops: [[0,0,230,250], [60,40,140,255], [110,85,230,190], [160,85,255,40], [210,226,220,200], [255,0,230,250]]),
        SoftStyle(name: "Topo", stops: []),
        SoftStyle(name: "Bloom", stops: [[0,0,255,30], [80,244,230,160], [160,10,130,250], [220,30,40,255], [255,0,255,30]]),
        SoftStyle(name: "Groovy", stops: [[0,0,230,250], [58,0,230,250], [64,40,170,255], [122,40,170,255], [128,216,255,150], [186,216,255,150], [192,20,90,255], [255,20,90,255]]),
        SoftStyle(name: "Swirl", stops: [[0,0,255,40], [40,0,240,230], [80,20,120,255], [120,0,240,230], [160,0,255,40], [200,226,220,160], [255,0,255,40]]),
        SoftStyle(name: "Weave", stops: [[0,0,255,10], [40,0,240,90], [140,0,150,240], [150,22,230,70], [255,22,110,225]]),
        SoftStyle(name: "Cells", stops: [[0,0,250,20], [120,10,230,110], [200,24,140,230], [255,40,30,255]]),
        SoftStyle(name: "Fog", stops: [[0,0,180,40], [110,10,110,150], [200,24,50,235], [255,30,15,255]]),
        SoftStyle(name: "Wobble", stops: [[0,0,200,255], [127,24,140,255], [128,70,255,70], [255,100,230,200]]),
        SoftStyle(name: "Dots", stops: [[0,0,220,18], [100,236,230,170], [180,0,180,250], [255,24,60,255]]),
    ]
}

#if targetEnvironment(simulator)
// The simulator has no Bluetooth, so it always shows the pretend board.
extension SoftBLE {
    /// Launch arguments pick what to show (for screenshots): -demoScreen pair|looking,
    /// -demoViz <n>, -demoHue <n>, -demoMenu 1 (opens the board menu), -demoOff 1 (screen off), -demoExpand 1 (controls sheet swiped up).
    func startSimulatorDemo() {
        let d = UserDefaults.standard
        styles = Self.demoStyles
        name = "Soft Series 2-431"
        viz = d.string(forKey: "demoViz").flatMap { Int($0) } ?? 8
        hue = d.string(forKey: "demoHue").flatMap { Int($0) } ?? hue
        battery = 88
        on = d.string(forKey: "demoOff") != "1"
        if d.string(forKey: "demoExpand") == "1" { ColorCalibration.shared.warmth = 0.6 }
        switch d.string(forKey: "demoScreen") {
        case "pair": pairedID = nil; nearby = ["2-431"]
        case "looking": pairedID = "2-431"
        default: pairedID = "2-431"; connected = true
        }
    }
}
#endif
