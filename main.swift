// WattBar: menu bar readout of the power going into (or out of) the battery.
// Build and install: ./build.sh   (compile check only: ./build.sh --check)
// Print what the menu would show, without the UI: WattBar.app/Contents/MacOS/WattBar --dump

import Cocoa
import IOKit

// MARK: - Battery reads

/// Reads single keys from the AppleSmartBattery IO registry entry.
/// Per-key reads cost about a third of copying the whole entry (measured 0.09 ms vs 0.31 ms).
final class BatteryReader {
    private var service: io_registry_entry_t = 0

    func value(_ key: String) -> Any? {
        if service == 0 {
            service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        }
        guard service != 0 else { return nil }
        return IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    var present: Bool { value("Voltage") != nil }
    func num(_ key: String) -> Double { number(value(key)) }
    func flag(_ key: String) -> Bool { (value(key) as? NSNumber)?.boolValue ?? false }
    func dict(_ key: String) -> [String: Any] { value(key) as? [String: Any] ?? [:] }
}

/// IOKit numbers arrive as NSNumber; int64Value keeps the sign of negative amperage.
func number(_ any: Any?) -> Double { Double((any as? NSNumber)?.int64Value ?? 0) }

struct Reading {
    var volts: Double
    var amps: Double          // + charging, - draining
    var external: Bool
    var charging: Bool
    var watts: Double { volts * amps }

    /// The five keys the menu bar needs on every tick.
    init(_ b: BatteryReader) {
        volts = b.num("Voltage") / 1000
        let a = b.num("InstantAmperage") / 1000
        amps = abs(a) < 0.005 ? 0 : a
        external = b.flag("ExternalConnected")
        charging = b.flag("IsCharging")
    }

    var title: String { String(format: "%.1f W  %.2f A", watts, amps) }
    var symbol: String { charging ? "bolt.fill" : (external ? "powerplug.fill" : "battery.50") }
}

/// NotChargingReason bits we have actually seen, with what was true at the time.
/// Apple does not document these. Anything not listed is shown as its raw code.
let knownNotChargingReasons: [Int64: String] = [
    // MacBookPro18,2 at 80% on a healthy 94 W charger, pmset "not charging", 2026-11-29
    0x1000000: "on hold by macOS battery management",
]

let unknownMinutes = 65535.0

func duration(minutes: Double) -> String {
    let m = Int(minutes)
    return m >= 60 ? "\(m / 60) h \(m % 60) min" : "\(m) min"
}

/// "140W USB-C Power Adapter" -> 140. Apple adapters put the rating first in the name.
func ratedWatts(_ name: String) -> Double? {
    let digits = name.prefix(while: \.isNumber)
    guard !digits.isEmpty, name.dropFirst(digits.count).first == "W" else { return nil }
    return Double(digits)
}

/// One USB PD power offer from the charger (an entry of AdapterDetails.UsbHvcMenu).
struct Offer {
    let volts: Double
    let amps: Double
}

func offers(_ adapter: [String: Any]) -> [Offer] {
    (adapter["UsbHvcMenu"] as? [[String: Any]] ?? []).map {
        Offer(volts: number($0["MaxVoltage"]) / 1000, amps: number($0["MaxCurrent"]) / 1000)
    }
}

// MARK: - USB PD port records

/// One entry of AppleSmartBattery.PortControllerInfo, one per port: raw USB PD objects.
/// PDOs are the offers of the charger last seen on the port, the RDO is the Mac's request.
/// A USB-C port that is charging right now often reads RDO 0; a port can keep its last request
/// after the charger is unplugged. MagSafe reports its live request.
struct PortRecord {
    let pdos: [UInt32]
    let rdo: UInt32
    let firmware: Int64
    let usbC: Bool          // known to be a USB-C port, not MagSafe
}

/// The type of each port, in PortControllerInfo order: 2 is USB-C, 17 is MagSafe 3.
/// The records follow the HPM bus devices in unit order (hpm0, hpm1, hpm2 are USB-C and hpm5 is
/// MagSafe on a 2021 MacBook Pro, matched by their plug counts), each with a port node below it
/// that carries PortType. Ports don't change while the app runs, so this is read once.
enum PortTypes {
    static let usbC = 2
    static let inOrder: [Int] = {
        var found: [(unit: Int, type: Int)] = []
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleHPMBusDevice"), &it) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(it) }
        while case let dev = IOIteratorNext(it), dev != 0 {
            defer { IOObjectRelease(dev) }
            var name = [CChar](repeating: 0, count: 128)
            guard IORegistryEntryGetName(dev, &name) == KERN_SUCCESS else { continue }
            let s = String(cString: name)
            guard s.hasPrefix("hpm"), let unit = Int(s.dropFirst(3)),
                  let type = IORegistryEntrySearchCFProperty(dev, kIOServicePlane, "PortType" as CFString, kCFAllocatorDefault,
                                                             IOOptionBits(kIORegistryIterateRecursively)) as? NSNumber else { continue }
            found.append((unit, type.intValue))
        }
        return found.sorted { $0.unit < $1.unit }.map(\.type)
    }()
}

/// types: port types in record order. A record counts as USB-C only when every record has a type.
func portRecords(_ b: BatteryReader, types: [Int] = PortTypes.inOrder) -> [PortRecord] {
    func raw(_ any: Any?) -> UInt32 { UInt32(truncatingIfNeeded: (any as? NSNumber)?.int64Value ?? 0) }
    let entries = b.value("PortControllerInfo") as? [[String: Any]] ?? []
    let typed = types.count == entries.count
    return entries.enumerated().map { i, e in
        let pdos = (e["PortControllerPortPDO"] as? [Any] ?? []).map(raw)
        return PortRecord(pdos: Array(pdos.prefix { $0 != 0 }), rdo: raw(e["PortControllerActiveContractRdo"]),
                          firmware: Int64(number(e["PortControllerFwVersion"])), usbC: typed && types[i] == PortTypes.usbC)
    }
}

/// Fixed-supply source PDO: bits 31..30 are 0, voltage in 50 mV units at 19..10, current in 10 mA at 9..0.
func isFixed(_ pdo: UInt32) -> Bool { pdo >> 30 == 0 }
func offer(_ pdo: UInt32) -> Offer { Offer(volts: Double((pdo >> 10) & 0x3FF) * 0.05, amps: Double(pdo & 0x3FF) * 0.01) }
/// Bit 23 of the first PDO: the charger supports EPR (28 V and up).
func offersEPR(_ pdos: [UInt32]) -> Bool { pdos.first.map { isFixed($0) && $0 & (1 << 23) != 0 } ?? false }

/// True when a port's fixed offers are the ones the current adapter reports.
func sameOffers(_ pdos: [UInt32], _ menu: [Offer]) -> Bool {
    let fixed = pdos.filter(isFixed).map(offer)
    return !menu.isEmpty && fixed.count == menu.count
        && zip(fixed, menu).allSatisfy { abs($0.volts - $1.volts) < 0.03 && abs($0.amps - $1.amps) < 0.006 }
}

/// Whether the current charger offers EPR, from a port that recorded its offers. nil if none did.
func chargerOffersEPR(_ ports: [PortRecord], _ menu: [Offer]) -> Bool? {
    ports.first { sameOffers($0.pdos, menu) }.map { offersEPR($0.pdos) }
}

/// The Mac's answer in one recorded request: RDO bit 22 says whether the Mac (the sink) supports
/// EPR, whatever the cable. Read only from a request to a charger that offered EPR, and only when
/// the request fits the offer it names (position at 31..28, operating current at 19..10).
func macAsksEPR(_ p: PortRecord) -> Bool? {
    let pos = Int(p.rdo >> 28)
    guard p.rdo != 0, offersEPR(p.pdos), pos >= 1, pos <= p.pdos.count, isFixed(p.pdos[pos - 1]),
          (p.rdo >> 10) & 0x3FF <= p.pdos[pos - 1] & 0x3FF else { return nil }
    return p.rdo & (1 << 22) != 0
}

/// Whether this Mac's USB-C ports ask for EPR. Live when a USB-C port holds a request to an EPR
/// charger, otherwise the last answer seen, kept per port-controller firmware (an update can change it).
/// nil until one has been seen. MagSafe never counts: on a 2021 MacBook Pro its request carries
/// bit 22 and the USB-C ports' requests don't, on the same firmware.
func usbCRequestsEPR(_ ports: [PortRecord], _ store: UserDefaults = .standard) -> Bool? {
    let answerKey = "USBCRequestsEPR", firmwareKey = "USBCRequestsEPRFirmware"
    let ports = ports.filter(\.usbC)
    if let p = ports.first(where: { macAsksEPR($0) != nil }), let live = macAsksEPR(p) {
        if store.object(forKey: answerKey) as? Bool != live || (store.object(forKey: firmwareKey) as? NSNumber)?.int64Value != p.firmware {
            store.set(live, forKey: answerKey)
            store.set(p.firmware, forKey: firmwareKey)
        }
        return live
    }
    guard let firmware = (store.object(forKey: firmwareKey) as? NSNumber)?.int64Value,
          ports.contains(where: { $0.firmware == firmware }) else { return nil }
    return store.object(forKey: answerKey) as? Bool
}

/// Why a charger runs below the rating in its name, read from what it offered the Mac.
/// USB PD rules: a source offers more than 3 A only over a 5 A e-marked cable, and anything
/// above 100 W needs 28 V or more (EPR), which needs EPR on the charger, the cable and the port.
/// chargerEPR and macEPR are nil when no port record says.
func shortfall(rated: Double, negotiatedW: Double, offers: [Offer], chargerEPR: Bool?, macEPR: Bool?) -> [String] {
    let head = String(format: "⚠︎ Getting %.0f of its %.0f W", negotiatedW, rated)
    guard let top = offers.max(by: { $0.volts < $1.volts }), top.volts <= 20.5 else { return [head] }
    if top.amps <= 3.0 && rated > 70 {
        return [head + ": the cable carries only 3 A", "    Use a 5 A (100 W or 240 W) USB-C cable"]
    }
    guard rated > 100 else { return [head] }
    switch (chargerEPR, macEPR) {
    case (false?, _):
        return [head + ": the charger offers no 28 V", "    Over 100 W needs a charger that offers 28 V (EPR)"]
    case (true?, false?):
        return [head + ": limited by this Mac's USB-C port",
                "    The charger offers 28 V, but the Mac never asks for it",
                String(format: "    The cable is not the limit. For %.0f W, use MagSafe", rated)]
    case (true?, true?):
        return [head + ": likely the cable",
                "    The Mac asks for 28 V, but the link never got it",
                "    Use a USB-C cable rated 240 W"]
    case (true?, nil):
        return [head + ": this link stops at 20 V",
                "    The charger offers 28 V. This Mac's port or the cable didn't take it",
                "    MagSafe avoids both"]
    default:
        return [head + ": this link stops at 20 V", "    Over 100 W needs 28 V: use the MagSafe cable"]
    }
}

/// The menu's detail lines. Only built while the menu is open (or for --dump).
func detailLines(_ b: BatteryReader, _ r: Reading) -> [String] {
    var lines: [String] = []
    let full = b.flag("FullyCharged")
    let draining = r.amps < 0

    // State and time estimate
    let state: String
    if r.charging { state = "Charging" }
    else if r.external && full { state = "Fully charged" }
    else if r.external && draining { state = "Plugged in, but draining" }
    else if r.external { state = "Not charging" }
    else { state = "On battery" }
    lines.append("\(state) · \(Int(b.num("CurrentCapacity")))%")

    if r.charging {
        let t = b.num("AvgTimeToFull")
        lines.append(t > 0 && t < unknownMinutes ? "Full in \(duration(minutes: t))" : "Full in: estimating")
    } else if !r.external {
        let t = b.num("AvgTimeToEmpty")
        if t > 0 && t < unknownMinutes { lines.append("Empty in \(duration(minutes: t))") }
    }

    lines.append(String(format: "Battery: %.2f V · %.2f A · %.1f W", r.volts, r.amps, r.watts))

    // Why it is not charging, or charging slowly
    let chargerData = b.dict("ChargerData")
    if r.external && !r.charging && !full {
        let code = Int64(number(chargerData["NotChargingReason"]))
        if draining {
            lines.append("Why: the charger can't keep up with the Mac")
        } else if code != 0 {
            let label = knownNotChargingReasons[code] ?? "not charging"
            lines.append(String(format: "Why: %@ (code 0x%llX)", label, code))
        } else {
            lines.append("Why: no reason reported")
        }
    }
    let slow = Int64(number(chargerData["SlowChargingReason"]))
    if r.charging && slow != 0 {
        lines.append(String(format: "Charging slowly (code 0x%llX)", slow))
    }

    // Charger check
    if r.external {
        let adapter = b.dict("AdapterDetails")
        let negotiatedW = number(adapter["Watts"])
        let name = (adapter["Name"] as? String) ?? (adapter["Description"] as? String) ?? "Adapter"
        if negotiatedW > 0 {
            lines.append("Charger: \(name)")
            lines.append(String(format: "Running at %.0f W (%.0f V × %.2f A)",
                                negotiatedW, number(adapter["AdapterVoltage"]) / 1000, number(adapter["Current"]) / 1000))
        }
        let telemetry = b.dict("PowerTelemetryData")
        let inW = number(telemetry["SystemPowerIn"]) / 1000
        if inW > 0 {
            lines.append(String(format: "Drawing %.1f W at %.1f V", inW, number(telemetry["SystemVoltageIn"]) / 1000))
        }
        let menu = offers(adapter)
        let ports = portRecords(b)
        let macEPR = usbCRequestsEPR(ports)     // runs every time, so a seen answer is remembered
        if let rated = ratedWatts(name), negotiatedW > 0, rated > negotiatedW + 2 {
            lines += shortfall(rated: rated, negotiatedW: negotiatedW, offers: menu,
                               chargerEPR: chargerOffersEPR(ports, menu), macEPR: macEPR)
        }
        if negotiatedW > 0 && inW >= 0.95 * negotiatedW {
            lines.append(String(format: "⚠︎ Charger maxed out (%.0f of %.0f W)", inW, negotiatedW))
        }
    }

    // Battery health, as System Settings computes it (nominal / design)
    let data = b.dict("BatteryData")
    let design = number(data["DesignCapacity"])
    let nominal = number(data["NominalChargeCapacity"])
    if design > 0 && nominal > 0 {
        lines.append(String(format: "Health: %.0f%% (%.0f of %.0f mAh) · %.0f cycles",
                            (nominal / design * 100).rounded(), nominal, design, b.num("CycleCount")))
    }
    return lines
}

// MARK: - App

/// One detail line of the menu, drawn as a plain label. AppKit dims a disabled menu item whatever
/// color its title asks for, and an enabled item highlights on hover, so each line is a view.
/// A view sits flush with the menu's edge, so the label takes a standard item's inset and row height.
final class DetailRow: NSView {
    /// Measured from a throwaway menu: padding around a one-letter title (assumed equal on both
    /// sides) and the height one more item adds. On macOS 27 this gives 16 pt and 24 pt.
    private static let metrics: (inset: CGFloat, height: CGFloat) = {
        func size(_ count: Int) -> NSSize {
            let m = NSMenu()
            for _ in 0..<count { m.addItem(withTitle: "A", action: nil, keyEquivalent: "") }
            return m.size
        }
        let one = size(1), two = size(2)
        let text = ("A" as NSString).size(withAttributes: [.font: NSFont.menuFont(ofSize: 0)]).width
        return (((one.width - text) / 2).rounded(), two.height - one.height)
    }()

    private let label = NSTextField(labelWithString: "")

    init() {
        let m = Self.metrics
        super.init(frame: NSRect(x: 0, y: 0, width: 2 * m.inset, height: m.height))
        label.font = NSFont.menuFont(ofSize: 0)
        label.textColor = .labelColor
        addSubview(label)
    }

    required init?(coder: NSCoder) { nil }

    func show(_ text: String) {
        guard text != label.stringValue else { return }
        let m = Self.metrics
        label.stringValue = text
        label.sizeToFit()
        // A label pads its text on both sides, so shift it left by that padding.
        let textWidth = (text as NSString).size(withAttributes: [.font: label.font as Any]).width
        let x = (m.inset - (label.frame.width - textWidth) / 2).rounded()
        label.setFrameOrigin(NSPoint(x: x, y: ((m.height - label.frame.height) / 2).rounded()))
        setFrameSize(NSSize(width: x + label.frame.width + m.inset, height: m.height))
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var timer: Timer?
    private let battery = BatteryReader()
    private let titleFont = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)

    private var menuIsOpen = false
    private var shownTitle = ""
    private var shownSymbol = ""
    private var symbols: [String: NSImage] = [:]
    private var detailItems: [NSMenuItem] = []
    private var detailRows: [DetailRow] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.imagePosition = .imageLeading

        let menu = NSMenu()
        menu.delegate = self
        for _ in 0..<16 {
            let row = DetailRow()
            let item = NSMenuItem()
            item.view = row
            item.isHidden = true
            detailItems.append(item)
            detailRows.append(row)
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit WattBar", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu

        refresh()
        let t = Timer(timeInterval: 2.0, target: self, selector: #selector(refresh), userInfo: nil, repeats: true)
        t.tolerance = 0.5                       // lets macOS batch this wakeup with others
        RunLoop.main.add(t, forMode: .common)   // keeps ticking while the menu is open
        timer = t
    }

    func menuWillOpen(_ menu: NSMenu) { menuIsOpen = true; refresh() }
    func menuDidClose(_ menu: NSMenu) { menuIsOpen = false }

    @objc private func refresh() {
        guard battery.present else {
            show(title: "no battery", symbol: "exclamationmark.triangle")
            return
        }
        let r = Reading(battery)
        show(title: r.title, symbol: r.symbol)

        if menuIsOpen {
            let lines = detailLines(battery, r)
            for (i, item) in detailItems.enumerated() {
                item.isHidden = i >= lines.count
                if i < lines.count { detailRows[i].show(lines[i]) }
            }
        }
    }

    /// Touches the status item only when something changed, so an unchanged tick costs no redraw.
    private func show(title: String, symbol: String) {
        guard let button = statusItem.button else { return }
        if symbol != shownSymbol {
            if symbols[symbol] == nil {
                let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
                image?.isTemplate = true
                symbols[symbol] = image
            }
            button.image = symbols[symbol]
            shownSymbol = symbol
        }
        if title != shownTitle {
            button.attributedTitle = NSAttributedString(string: " " + title, attributes: [.font: titleFont])
            shownTitle = title
        }
    }
}

if CommandLine.arguments.contains("--dump") {
    let b = BatteryReader()
    guard b.present else { print("no battery"); exit(1) }
    let r = Reading(b)
    print("[\(r.symbol)] \(r.title)")
    detailLines(b, r).forEach { print("  " + $0) }
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
