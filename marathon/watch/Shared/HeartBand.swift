// The Polar Verity Sense (or any Bluetooth heart-rate sensor) straight to the watch, no iPhone:
// the standard Heart Rate service (0x180D), Heart Rate Measurement (0x2A37). The chosen sensor is
// remembered; during a run the watch keeps asking for it, so it reconnects by itself after a drop.
// The workout session keeps the app running with the screen down, so the link carries on.
//
// Do not also pair the band in the watch's Settings → Bluetooth: then watchOS holds it, not this app.

import CoreBluetooth
import Foundation
import CoachCore

final class HeartBand: NSObject, ObservableObject {
    static let shared = HeartBand()

    static let hrService = CBUUID(string: "180D")
    static let hrMeasurement = CBUUID(string: "2A37")
    private static let rememberedKey = "pacecoach.band.id"
    private static let nameKey = "pacecoach.band.name"

    struct Found: Identifiable, Equatable {
        let id: UUID
        let name: String
        let rssi: Int
    }

    @Published private(set) var state = "off"
    @Published private(set) var bpm: Double?
    @Published private(set) var lastAt: Date?
    @Published private(set) var found: [Found] = []
    @Published private(set) var scanning = false
    /// False when the band says it has no skin contact.
    @Published private(set) var contact = true

    /// Called on the main queue for every reading: bpm, and beat-to-beat intervals (ms) when the
    /// sensor sends them (chest straps do; most optical sensors do not).
    var onReading: ((Double, [Double]) -> Void)?
    @Published private(set) var sendsRR = false

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var wanted = false
    private var peripherals: [UUID: CBPeripheral] = [:]

    var rememberedId: UUID? { UserDefaults.standard.string(forKey: Self.rememberedKey).flatMap(UUID.init(uuidString:)) }
    var rememberedName: String? { UserDefaults.standard.string(forKey: Self.nameKey) }
    /// An optical armband (Polar Verity Sense / OH1, Scosche, Wahoo TICKR Fit…): its beat intervals are
    /// pulse-to-pulse from light, not ECG, so DFA-α1 from them is weighed lightly.
    var isOptical: Bool {
        let n = (rememberedName ?? "").lowercased()
        return ["sense", "oh1", "verity", "rhythm", "tickr fit", "armband", "heartmonitor"].contains { n.contains($0) }
    }
    var connected: Bool { peripheral?.state == .connected }

    private func ensureCentral() {
        if central == nil { central = CBCentralManager(delegate: self, queue: .main) }
    }

    // MARK: - choosing a band

    func scan() {
        ensureCentral()
        found = []
        scanning = true
        if central?.state == .poweredOn { central?.scanForPeripherals(withServices: [Self.hrService]) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in self?.stopScan() }
    }

    func stopScan() {
        central?.stopScan()
        scanning = false
    }

    func choose(_ f: Found) {
        UserDefaults.standard.set(f.id.uuidString, forKey: Self.rememberedKey)
        UserDefaults.standard.set(f.name, forKey: Self.nameKey)
        DiagnosticsLog.shared.record("band", "chose \(f.name)")
        stopScan()
        connect()
    }

    func forget() {
        disconnect()
        UserDefaults.standard.removeObject(forKey: Self.rememberedKey)
        UserDefaults.standard.removeObject(forKey: Self.nameKey)
        state = "off"
        DiagnosticsLog.shared.record("band", "forgotten")
    }

    // MARK: - during a run

    /// Ask for the remembered band and keep asking until `disconnect`.
    func connect() {
        guard rememberedId != nil else { return }
        wanted = true
        ensureCentral()
        if central?.state == .poweredOn { reconnect() } else { state = "waiting for Bluetooth" }
    }

    func disconnect() {
        wanted = false
        if let p = peripheral { central?.cancelPeripheralConnection(p) }
        peripheral = nil
        bpm = nil
        state = rememberedId == nil ? "off" : "not connected"
    }

    private func reconnect() {
        guard wanted, let id = rememberedId, let central else { return }
        let p = peripherals[id] ?? central.retrievePeripherals(withIdentifiers: [id]).first
        guard let p else {
            // Not seen since launch: find it by scanning for the service.
            state = "looking for \(rememberedName ?? "the band")"
            central.scanForPeripherals(withServices: [Self.hrService])
            return
        }
        peripheral = p
        p.delegate = self
        state = "connecting to \(p.name ?? rememberedName ?? "the band")"
        central.connect(p)                                   // no timeout: completes when it is in range
    }

    /// Heart Rate Measurement: flags, then a uint8 or uint16 bpm (bit 0); bits 1–2 sensor contact;
    /// bit 3 energy expended (uint16, skipped); bit 4 RR intervals (uint16s in 1/1024 s) to the end.
    static func parse(_ data: Data) -> (bpm: Double, contact: Bool?, rr: [Double])? {
        let b = [UInt8](data)
        guard b.count >= 2 else { return nil }
        let wide = b[0] & 0x01 != 0
        let bpm = wide ? (b.count >= 3 ? Double(UInt16(b[1]) | UInt16(b[2]) << 8) : 0) : Double(b[1])
        let contactSupported = b[0] & 0x04 != 0
        let contact: Bool? = contactSupported ? (b[0] & 0x02 != 0) : nil
        var i = wide ? 3 : 2
        if b[0] & 0x08 != 0 { i += 2 }
        var rr: [Double] = []
        if b[0] & 0x10 != 0 {
            while i + 1 < b.count {
                rr.append(Double(UInt16(b[i]) | UInt16(b[i + 1]) << 8) / 1024 * 1000)
                i += 2
            }
        }
        return bpm > 0 ? (bpm, contact, rr) : nil
    }
}

extension HeartBand: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        DiagnosticsLog.shared.record("band", "bluetooth state \(central.state.rawValue)")
        switch central.state {
        case .poweredOn:
            if scanning { central.scanForPeripherals(withServices: [Self.hrService]) }
            if wanted { reconnect() }
        case .unauthorized: state = "Bluetooth not allowed — Settings → Privacy → Bluetooth"
        case .poweredOff: state = "Bluetooth is off"
        default: break
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover p: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        peripherals[p.identifier] = p
        let name = p.name ?? (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? "Heart-rate sensor"
        if scanning {
            let f = Found(id: p.identifier, name: name, rssi: RSSI.intValue)
            if let i = found.firstIndex(where: { $0.id == f.id }) { found[i] = f } else { found.append(f) }
            found.sort { $0.rssi > $1.rssi }
        }
        if wanted, p.identifier == rememberedId, peripheral == nil || peripheral?.state == .disconnected {
            if !scanning { central.stopScan() }
            reconnect()
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect p: CBPeripheral) {
        state = "connected — waiting for heart rate"
        DiagnosticsLog.shared.record("band", "connected \(p.name ?? "")")
        p.discoverServices([Self.hrService])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        DiagnosticsLog.shared.record("band", "connect failed: \(error?.localizedDescription ?? "?")")
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.reconnect() }
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        bpm = nil
        DiagnosticsLog.shared.record("band", "disconnected \(error?.localizedDescription ?? "")")
        if wanted {
            state = "reconnecting"
            central.connect(p)
        } else {
            state = "not connected"
        }
    }
}

extension HeartBand: CBPeripheralDelegate {
    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        guard let s = p.services?.first(where: { $0.uuid == Self.hrService }) else {
            state = "this device has no heart-rate service"
            return
        }
        p.discoverCharacteristics([Self.hrMeasurement], for: s)
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        guard let c = s.characteristics?.first(where: { $0.uuid == Self.hrMeasurement }) else { return }
        p.setNotifyValue(true, for: c)
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        guard let data = c.value, let r = Self.parse(data) else { return }
        if let ct = r.contact, ct != contact {
            contact = ct
            DiagnosticsLog.shared.record("band", ct ? "skin contact" : "no skin contact")
        }
        if r.contact == false { state = "no skin contact — tighten the band"; return }
        if bpm == nil { DiagnosticsLog.shared.record("band", "streaming") }
        bpm = r.bpm
        lastAt = Date()
        state = "streaming"
        if !r.rr.isEmpty && !sendsRR {
            sendsRR = true
            DiagnosticsLog.shared.record("band", "beat-to-beat intervals: on (DFA-α1 threshold estimates)")
        }
        onReading?(r.bpm, r.rr)
    }
}
