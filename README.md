# WattBar

A tiny macOS menu bar app that shows the power going into (or out of) the battery: watts and amps, refreshed every 2 seconds. Click it for the details.

<img src="docs/menu.png" width="471" alt="WattBar's menu on a MacBook Pro: a 140 W adapter limited to 94 W by the Mac's USB-C port">

## Install

Open Terminal, paste this command and press Return:

```bash
curl -fsSL https://raw.githubusercontent.com/chsbusch-dot/wattbar/main/install.sh | bash
```

The script downloads the source, compiles it on your Mac and installs `/Applications/WattBar.app`. You need macOS 13 or later and Apple's Xcode Command Line Tools. If the tools are missing, the script opens Apple's installer and asks you to run the command again once it finishes. Run the same command later to update.

There is no prebuilt app to download. WattBar is compiled and signed on your own Mac, so Gatekeeper has nothing to block. To start it at login, add it under Login Items in System Settings.

## Uninstall

Choose Quit WattBar from its menu, then run these commands in Terminal to delete the app and its one preference:

```bash
rm -rf /Applications/WattBar.app
```

```bash
defaults delete com.local.WattBar
```

## Build from a clone

```bash
./build.sh
```

Compiles `main.swift`, draws the icon from `icon.swift`, installs `/Applications/WattBar.app` (ad hoc signed) and launches it. `./build.sh --check` only compiles, with warnings as errors, and is the gate before a merge.

## Where the numbers come from

Everything is read from the `AppleSmartBattery` entry in the IO registry (`ioreg -rn AppleSmartBattery`). Nothing is written to the battery or the charger, and nothing leaves the Mac. WattBar saves one preference: whether this Mac's USB-C ports request 28 V (see below).

| Shown | Key |
| --- | --- |
| Watts, amps | `Voltage` x `InstantAmperage` (negative while draining) |
| From charger | `PowerTelemetryData.SystemPowerIn`, `SystemVoltageIn` |
| Adapter | `AdapterDetails.Watts`, `AdapterVoltage`, `Current`, `Description` |
| Why not charging, charging slowly | `ChargerData.NotChargingReason`, `ChargerData.SlowChargingReason` |
| Time to full, time to empty | `AvgTimeToFull`, `AvgTimeToEmpty` (65535 means still estimating) |
| Charger check | Rating parsed from `AdapterDetails.Name` vs negotiated `Watts`. The cause comes from the charger's offers in `AdapterDetails.UsbHvcMenu` (3 A at 20 V: a 3 A cable) and, over 100 W, from the per-port USB PD records in `PortControllerInfo` (see below). Maxed out when `SystemPowerIn` is within 5% of `Watts`. |
| Health | `BatteryData.NominalChargeCapacity` / `DesignCapacity`, `CycleCount`. System Settings uses its own figure: it showed 83% while this read 81% on the test Mac. |

### Over 100 W: the Mac, the cable or the charger

Above 100 W, USB-C needs 28 V (EPR). The charger, the cable and the Mac's port all have to support it. `PortControllerInfo` holds one record per port, with the raw USB PD objects:

- **The charger:** the port whose fixed offers (`PortControllerPortPDO`) match `UsbHvcMenu` is the current charger. Bit 23 of its first offer says whether it supports 28 V.
- **The Mac:** bit 22 of the Mac's request (`PortControllerActiveContractRdo`) on a USB-C port says whether the Mac's USB-C ports support 28 V, whatever cable is plugged in. It only counts when the request went to a charger that offered 28 V and matches the offer it names. MagSafe requests never count: on a 2021 MacBook Pro, MagSafe's request carries the EPR bit while the USB-C ports' requests don't.
- **The cable:** its e-marker is checked only when the Mac asks for 28 V. If the charger offers 28 V and the Mac asks, but the link stays at 20 V, the cable is the likely cause.

Which record is which port comes from the HPM bus devices (`hpm0`, `hpm1`, ... in unit order), each with a port node below it that carries `PortType` (2 is USB-C, 17 is MagSafe 3). If the number of typed ports doesn't match the number of records, no record counts as USB-C and WattBar says the limit is the Mac's port or the cable.

A USB-C port that is charging right now often reads its request as 0, and a port can keep its last request after the charger is unplugged. So WattBar remembers the answer for the USB-C ports in its preferences (`USBCRequestsEPR`, tied to the port controller firmware in `USBCRequestsEPRFirmware`) and forgets it after a firmware update. Until it has seen an answer, it says the limit is the Mac's port or the cable. To clear it, run `defaults delete com.local.WattBar`. Version 1.4 used `MacRequestsEPR` and could learn it from MagSafe. Version 1.5 ignores that key.

Seen on a 16" MacBook Pro (M1 Max, 2021) with Apple's 140 W adapter, 2026-11-29, all four ports on port controller firmware 2191360:

- USB-C: the adapter offered 28 V, but the Mac's request (`0x478385D6`) had no EPR bit, so USB-C stayed at 20 V × 4.7 A = 94 W.
- MagSafe 3: the request (`0x41C755D5`) has the EPR bit, and the link runs at 28 V × 4.99 A = 140 W. The request names offer 4 (20 V) even at 28 V, so MagSafe's records don't follow the USB-C pattern.

Apple does not document the `NotChargingReason` bits. Codes seen and confirmed so far are in `knownNotChargingReasons` in `main.swift`. Any other code is shown raw, so it can be added once its cause is known.

## Footprint

About 13 MB of memory and under 0.2% CPU (measured 2026-11-29, down from 21 MB and about 1% in the first version). Each 2 s tick reads five battery keys (about 0.04 ms) and redraws the menu bar only when the text changes. The timer has 0.5 s of tolerance so macOS can batch the wakeup. The detail lines are read only while the menu is open.

Print what the menu would show, without the UI:

```bash
/Applications/WattBar.app/Contents/MacOS/WattBar --dump
```

## License

MIT, free to use, change and share. See [LICENSE](LICENSE).
