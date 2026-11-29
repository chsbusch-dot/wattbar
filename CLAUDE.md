# wattbar

Personal macOS menu bar app (single file, `main.swift`), no Xcode project.

- Gate: `./build.sh --check` (compiles with warnings as errors). No CI.
- Install: `./build.sh` replaces `/Applications/WattBar.app` and relaunches it.
- Public one-line install: `install.sh` (curl | bash) downloads main's tarball and runs `build.sh` from it. Test a change with a local tarball: `git archive --format=tar.gz --prefix=wattbar-main/ HEAD -o <file>`, then `cat install.sh | WATTBAR_TARBALL=file://<file> bash`.
- Read-only: the app only reads the IO registry. Keep it that way (no SMC writes, no charge-limit control). Its only write is its own preference `USBCRequestsEPR` (see README).
- Battery keys are undocumented Apple internals. Check a new key with `ioreg -rn AppleSmartBattery -w0` before using it, and keep raw reason codes visible when a bit is not decoded.
