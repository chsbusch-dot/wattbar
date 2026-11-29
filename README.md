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
| Not charging / slow charging | `ChargerData.NotChargingReason`, `ChargerData.SlowChargingReason` |
| Time to full | `AvgTimeToFull` (65535 means still estimating) |
| Health | `NominalChargeCapacity` / `DesignCapacity`, `CycleCount`, `Temperature` |
