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

/// Why a charger runs below the rating in its name, read from what it offered the Mac.
/// USB PD rules: a source offers more than 3 A only over a 5 A e-marked cable, and anything
/// above 100 W needs 28 V or more (EPR), which needs EPR on the charger, the cable and the port.
func shortfall(rated: Double, negotiatedW: Double, offers: [Offer]) -> [String] {
    let head = String(format: "⚠︎ Getting %.0f of its %.0f W", negotiatedW, rated)
    guard let top = offers.max(by: { $0.volts < $1.volts }), top.volts <= 20.5 else { return [head] }
    if top.amps <= 3.0 && rated > 70 {
        return [head + ": the cable carries only 3 A", "    Use a 5 A (100 W or 240 W) USB-C cable"]
    }
    if rated > 100 {
        return [head + ": this link stops at 20 V", "    Over 100 W needs 28 V: use the MagSafe cable"]
    }
    return [head]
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
        if let rated = ratedWatts(name), negotiatedW > 0, rated > negotiatedW + 2 {
            lines += shortfall(rated: rated, negotiatedW: negotiatedW, offers: offers(adapter))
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

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.imagePosition = .imageLeading

        let menu = NSMenu()
        menu.delegate = self
        for _ in 0..<14 {
            let item = NSMenuItem(title: "", action: nil, keyEquivalent: "")
            item.isEnabled = false
            item.isHidden = true
            detailItems.append(item)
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
                if i < lines.count { item.title = lines[i] }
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
