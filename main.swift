// WattBar: menu bar readout of the power going into (or out of) the battery.
// Build and install: ./build.sh   (compile check only: ./build.sh --check)

import Cocoa
import IOKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var timer: Timer?

    private let statusLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let batteryLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let inputLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let adapterLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.imagePosition = .imageLeading

        let menu = NSMenu()
        for item in [statusLine, batteryLine, inputLine, adapterLine] {
            item.isEnabled = false
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit WattBar", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu

        refresh()
        let t = Timer(timeInterval: 2.0, target: self, selector: #selector(refresh), userInfo: nil, repeats: true)
        RunLoop.main.add(t, forMode: .common)   // keeps ticking while the menu is open
        timer = t
    }

    @objc private func refresh() {
        guard let b = readBattery() else {
            setTitle("no battery", symbol: "exclamationmark.triangle")
            return
        }

        let volts = b.int("Voltage") / 1000.0
        let amps = b.int("InstantAmperage") / 1000.0      // signed: + charging, - discharging
        let watts = volts * amps
        let percent = Int(b.int("CurrentCapacity"))
        let external = b.bool("ExternalConnected")
        let charging = b.bool("IsCharging")
        let full = b.bool("FullyCharged")

        let symbol: String
        let state: String
        if charging {
            symbol = "bolt.fill"; state = "Charging"
        } else if external {
            symbol = "powerplug.fill"; state = full ? "Fully charged" : "On power, not charging"
        } else {
            symbol = "battery.50"; state = "On battery"
        }

        setTitle(String(format: "%.1f W  %.2f A", watts, amps), symbol: symbol)

        statusLine.title = String(format: "%@ · %d%%", state, percent)
        batteryLine.title = String(format: "Battery: %.2f V · %.2f A · %.1f W", volts, amps, watts)

        if let telemetry = b.dict("PowerTelemetryData"), external {
            let inW = telemetry.int("SystemPowerIn") / 1000.0
            let inV = telemetry.int("SystemVoltageIn") / 1000.0
            inputLine.title = String(format: "From charger: %.1f W at %.1f V", inW, inV)
            inputLine.isHidden = false
        } else {
            inputLine.isHidden = true
        }

        if let adapter = b.dict("AdapterDetails"), external, adapter.int("Watts") > 0 {
            let name = (adapter["Description"] as? String) ?? "adapter"
            adapterLine.title = String(format: "Adapter: %.0f W %@", adapter.int("Watts"), name)
            adapterLine.isHidden = false
        } else {
            adapterLine.isHidden = true
        }
    }

    private func setTitle(_ text: String, symbol: String) {
        guard let button = statusItem.button else { return }
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        image?.isTemplate = true
        button.image = image
        button.attributedTitle = NSAttributedString(
            string: " " + text,
            attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)]
        )
    }

    private func readBattery() -> [String: Any]? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }

        var props: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS else { return nil }
        return props?.takeRetainedValue() as? [String: Any]
    }
}

private extension Dictionary where Key == String, Value == Any {
    // IOKit numbers arrive as NSNumber; int64Value keeps the sign of negative amperage.
    func int(_ key: String) -> Double { Double((self[key] as? NSNumber)?.int64Value ?? 0) }
    func bool(_ key: String) -> Bool { (self[key] as? NSNumber)?.boolValue ?? false }
    func dict(_ key: String) -> [String: Any]? { self[key] as? [String: Any] }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
