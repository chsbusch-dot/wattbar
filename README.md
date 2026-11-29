# WattBar

A tiny macOS menu bar app that shows the power going into (or out of) the battery: watts and amps, refreshed every 2 seconds. Click it for the details.

## Build and install

```bash
./build.sh
```

Compiles `main.swift`, draws the icon from `icon.swift`, installs `/Applications/WattBar.app` (ad-hoc signed) and launches it. `./build.sh --check` only compiles, with warnings as errors, and is the gate before a merge.

## Where the numbers come from

Everything is read from the `AppleSmartBattery` entry in the IO registry (`ioreg -rn AppleSmartBattery`), the same data System Settings uses. Nothing is written and nothing leaves the Mac.

| Shown | Key |
| --- | --- |
| Watts, amps | `Voltage` x `InstantAmperage` (negative while draining) |
| From charger | `PowerTelemetryData.SystemPowerIn`, `SystemVoltageIn` |
| Adapter | `AdapterDetails.Watts`, `AdapterVoltage`, `Current`, `Description` |
| Why not charging, charging slowly | `ChargerData.NotChargingReason`, `ChargerData.SlowChargingReason` |
| Time to full, time to empty | `AvgTimeToFull`, `AvgTimeToEmpty` (65535 means still estimating) |
| Charger check | rating parsed from `AdapterDetails.Name` vs negotiated `Watts`; the cause comes from the charger's offers in `AdapterDetails.UsbHvcMenu` (3 A at 20 V: a 3 A cable; nothing above 20 V on a charger rated over 100 W: the link never reached 28 V); maxed out when `SystemPowerIn` is within 5% of `Watts` |
| Health | `BatteryData.NominalChargeCapacity` / `DesignCapacity` (matches System Settings), `CycleCount` |

Apple does not document the `NotChargingReason` bits. Codes we have seen and confirmed are in `knownNotChargingReasons` in `main.swift`; any other code is shown raw so it can be added once its cause is known.

## Footprint

About 13 MB of memory and under 0.2% CPU (measured 2026-11-29; the first version used 21 MB and about 1%). Each 2 s tick reads five battery keys (about 0.04 ms) and redraws the menu bar only when the text changes. The timer has 0.5 s of tolerance so macOS can batch the wakeup. The detail lines are read only while the menu is open.

Print what the menu would show, without the UI:

```bash
/Applications/WattBar.app/Contents/MacOS/WattBar --dump
```
