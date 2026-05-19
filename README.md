# HRVmonitor

A minimal iOS app that streams heart-rate variability (HRV) from a Bluetooth chest strap in real time. Shows BPM, a noisy beat-to-beat HRV value (weighted toward the just-measured R-R interval), and a smoothed average, with a live two-line chart.

## What you need

### Hardware
- **iPhone** running iOS 26 or later.
- **Bluetooth heart rate strap** with R-R interval support over the standard BLE Heart Rate Profile (UUID `0x180D`). Recommended:
  - **COOSPO H808S Heart Rate Monitor Chest Strap** — search Amazon for: `COOSPO H808S`. ~$30. Confirmed to expose R-R intervals over BLE.
  - Alternatives that also work: COOSPO H6, COOSPO H6M, Polar H9, Polar H10, Wahoo TICKR.
  - Wrist-based optical monitors (HW9, Apple Watch sensors via 3rd-party bridges) tend to not expose clean R-R intervals — avoid if you want accurate HRV.

### Mac toolchain
- **macOS** matching the latest Xcode (Sequoia or newer for Xcode 26).
- **Xcode 26 or later** — install from the Mac App Store.
- **Xcode Command Line Tools**:
  ```
  xcode-select --install
  ```
- **An Apple ID** signed into Xcode (free account works for sideloading to your own device). Settings → Accounts in Xcode.

## Setup

```bash
git clone git@github.com:CalamariDude/hrvmonitor.git
cd hrvmonitor
open HRVmonitor.xcodeproj
```

In Xcode:
1. Select the `HRVmonitor` target → Signing & Capabilities → set **Team** to your own Apple ID/team. Change the Bundle Identifier if `titan.HRVmonitor` is taken (e.g. `<yourname>.HRVmonitor`).
2. Plug your iPhone in via USB. Unlock it. Tap **Trust This Computer** if prompted.
3. On the iPhone: **Settings → Privacy & Security → Developer Mode → ON**. Restart the phone if it asks.
4. In Xcode's scheme bar (top center), pick your iPhone as the destination.
5. Hit **▶ Run** (⌘R). Xcode will build, sign, and launch the app on the device.

## Pairing the strap

1. Strap on the heart rate monitor. Wet the electrodes if it's a chest strap (sweat or water on the sensors). It powers on when it makes skin contact.
2. In the app, tap **Scan for HRM**.
3. Pick your strap from the list (it'll show as "COOSPO H808S" or similar).
4. Once connected, tap **Start Measurement**.

The app will start displaying:
- **BPM** — current heart rate.
- **HRV (live)** — instantaneous variability, dominated by the just-measured R-R interval. Jumpy by design.
- **avg** — 10-second moving average of the live value. The trend line.
- **Chart** — translucent thin line is the live value; thicker indigo line is the average.

## Notes

- The app uses CoreBluetooth and the standard BLE Heart Rate Service. No proprietary protocols, no cloud, no account.
- Data is in-memory only. Nothing is stored or sent off-device.
- HRV values shown are based on a weighted recent-RR-difference metric, not strict RMSSD over a fixed window — chosen for real-time responsiveness.

## Troubleshooting

- **Strap won't show up in scan**: wet the contact pads, make sure it's not still paired to another app/watch, restart Bluetooth on the iPhone.
- **App fails to launch with "Launchd job spawn failed"**: Developer Mode is off, or the developer cert isn't trusted. See setup step 3, and also Settings → General → VPN & Device Management → trust your developer profile.
- **HRV reads 0 forever**: the strap is connecting but isn't publishing R-R intervals. Wrist-based monitors and some cheap straps don't. Use a chest strap from the recommended list above.
