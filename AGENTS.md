# PortDeck Project Guide

## Project Structure

PortDeck is a native macOS port and local-service manager.

- `Sources/PortDeck/App/`: app entry point, menu bar scene, and dependency setup.
- `Sources/PortDeck/Views/`: service list, service editor, logs, settings, and tunnel UI.
- `Sources/PortDeck/Services/`: scanning, process supervision, HTTP probing, persistence, and external integrations.
- `Sources/PortDeck/Stores/`: observable state and operation coordination.
- `Sources/PortDeck/Models/`: service configuration and runtime types.
- `Sources/PortDeck/Resources/`: application metadata and icons.
- `Tests/PortDeckTests/`: Swift Testing suites.

Application usage is documented in `README.md`. Toolchain, build, debugging, and packaging commands are documented in `docs/DEVELOPMENT.md`.

## Build and Test

```bash
swift build --force-resolved-versions
swift test --force-resolved-versions
./script/build_and_run.sh --verify
```

SwiftPM is the CI build entrypoint. `Package.resolved` pins the test dependencies. The manifest's Swift tools version does not describe the minimum compiler version of all pinned dependencies; see the development guide for toolchain requirements.

`project.yml` generates the optional Xcode project. Both build paths read version and build numbers from `Sources/PortDeck/Resources/Info.plist`. The current project contains the main app only and uses local ad-hoc signing.

The run script stages `dist/PortDeck.app`; `--install` backs up and replaces `/Applications/PortDeck.app`. It requires PortDeck to be closed and does not terminate the app or its services.

## Runtime Invariants

- The SwiftUI initializer calls `ProcessLogCapture.runIfRequested()` before constructing `AppStore`, so the internal log relay does not start another GUI.
- External process controls validate PID, kernel start time, and user identity. Protected processes and PortDeck itself are rejected. Pause, resume, and stop require an in-app confirmation.
- HTTP probes use loopback addresses. LAN and public exposure are explicit application states.
- Quick Tunnel does not require a Cloudflare account or token. Process and tunnel shutdown use ordinary termination rather than forced termination.
- Service configuration and logs are local user data; arguments and environment values are stored as plain JSON. Data locations and permissions are described in the README.

## Test Environment

The test suites cover `netstat` and `lsof` parsers, runtime transitions, persistence, process control, and tunnel failures. Tests use fixtures, injected adapters, and temporary child processes instead of live user services. CI does not depend on Docker, Ollama, cloudflared, Apple accounts, or public Tunnel access.
