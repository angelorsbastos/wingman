import CoreBluetooth
import Foundation

/// Helps Ctrl+Alt+I along. The laptop is only a Bluetooth keyboard and trackpad
/// while it's switched on, and iOS often doesn't notice it's back. While it's
/// on, this looks for the laptop and connects to it itself, and tells the
/// laptop each step, with iOS's own error when it refuses (see pc/hub.log).
/// Main thread only. Works while Wingman is open.
final class LaptopFinder: NSObject {
    /// A line for the laptop's log, and whether the pairing itself is gone.
    var report: (_ text: String, _ pairingLost: Bool) -> Void = { _, _ in }

    private static let hid = CBUUID(string: "1812")
    private static let battery = CBUUID(string: "180F")
    /// iOS gets this long to find the laptop by itself first.
    private static let headStart: TimeInterval = 2
    /// iOS tries forever, also at an address the laptop no longer uses.
    private static let connectLimit: TimeInterval = 8

    private var central: CBCentralManager?
    private var laptop: CBPeripheral?  // kept while connecting, or iOS drops it
    private var laptopName: String?
    private var on = false
    private var starting: DispatchWorkItem?
    private var notOurs: Set<UUID> = []  // nameless keyboards that turned out to be another device

    func start(laptopName: String?) {
        self.laptopName = laptopName
        on = true
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.on else { return }
            if let central = self.central {
                self.look(central)
            } else {  // the first time, iOS asks for permission here
                self.central = CBCentralManager(delegate: self, queue: .main)
            }
        }
        starting = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.headStart, execute: work)
    }

    func stop() {
        on = false
        starting?.cancel()
        guard let central, central.state == .poweredOn else { return }
        central.stopScan()
        if let laptop { central.cancelPeripheralConnection(laptop) }
        laptop = nil
    }

    private func look(_ central: CBCentralManager) {
        guard on, laptop == nil else { return }
        guard central.state == .poweredOn else {
            switch central.state {
            case .poweredOff: report("Bluetooth is off on the iPad", false)
            case .unauthorized: report("Wingman isn't allowed to use Bluetooth on the iPad", false)
            default: break  // still starting
            }
            return
        }
        let connected = central.retrieveConnectedPeripherals(withServices: [Self.hid, Self.battery])
        if let known = connected.first(where: { isLaptop($0.name) }) {
            connect(known, central, "already connected to the iPad")
            return
        }
        report("looking for the laptop", false)
        central.scanForPeripherals(withServices: nil)
    }

    private func isLaptop(_ name: String?) -> Bool {
        guard let name, let laptopName else { return false }
        return name.compare(laptopName, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }

    private func connect(_ peripheral: CBPeripheral, _ central: CBCentralManager, _ how: String) {
        report("laptop \(how), connecting", false)
        laptop = peripheral
        peripheral.delegate = self
        central.stopScan()
        central.connect(peripheral)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.connectLimit) { [weak self] in
            guard let self, self.laptop === peripheral, peripheral.state != .connected else { return }
            self.report("no answer from the laptop, looking again", false)
            self.letGo(peripheral, central)
        }
    }

    private func tell(_ what: String, _ error: Error?) {
        guard let error = error as NSError? else {
            report(what, false)
            return
        }
        let lost = error.domain == CBErrorDomain && error.code == CBError.Code.peerRemovedPairingInformation.rawValue
        report("\(what): \(error.localizedDescription) (\(error.domain) \(error.code))", lost)
    }
}

extension LaptopFinder: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        look(central)
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi: NSNumber) {
        guard on, laptop == nil, !notOurs.contains(peripheral.identifier) else { return }
        let services = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
        let name = peripheral.name ?? advertisementData[CBAdvertisementDataLocalNameKey] as? String
        // Windows changes its address all the time and may not send its name:
        // a keyboard without a name is worth a try, one with another name isn't ours
        guard isLaptop(name) || (name == nil && services.contains(Self.hid)) else { return }
        connect(peripheral, central, "found (\(name ?? "no name"), signal \(rssi))")
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard laptop === peripheral else { return }
        if let name = peripheral.name, !isLaptop(name) {  // only now it says who it is
            report("that was another device", false)
            notOurs.insert(peripheral.identifier)
            letGo(peripheral, central)
            return
        }
        report("connected to \(peripheral.name ?? "no name")", false)
        peripheral.discoverServices(nil)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard laptop === peripheral else { return }
        tell("couldn't connect", error)
        lookAgain(central)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard on, laptop === peripheral else { return }  // we let go ourselves
        tell("connection dropped", error)
        lookAgain(central)
    }

    private func letGo(_ peripheral: CBPeripheral, _ central: CBCentralManager) {
        laptop = nil
        central.cancelPeripheralConnection(peripheral)
        lookAgain(central)
    }

    private func lookAgain(_ central: CBCentralManager) {
        laptop = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.look(central) }
    }
}

/// Once connected, read what the laptop offers: a protected part makes iOS
/// switch on the pairing's encryption, and its error says when that's broken.
extension LaptopFinder: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        let services = peripheral.services ?? []
        tell("services: \(services.map(\.uuid.uuidString).joined(separator: ", "))", error)
        services.forEach { peripheral.discoverCharacteristics(nil, for: $0) }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        for part in service.characteristics ?? [] where part.properties.contains(.read) {
            peripheral.readValue(for: part)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        if error != nil { tell("couldn't read \(characteristic.uuid.uuidString)", error) }
    }
}
