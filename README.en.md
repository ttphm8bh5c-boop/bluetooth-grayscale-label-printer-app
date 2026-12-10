# Bluetooth Grayscale Label Printer App (iOS)

[繁體中文](README.md) | **English** | [🌐 Project Web Page (ZH / EN)](https://ttphm8bh5c-boop.github.io/bluetooth-grayscale-label-printer-app/)

A 100% offline iOS Core Bluetooth photo printing app built with SwiftUI for thermal photo and label printers that support **300 dpi and native 16-level grayscale (Protocol V4)** — currently verified and supported on **NIIMBOT B1 Pro** and **NIIMBOT B21 Pro**.  
Connect directly via Core Bluetooth with no account login, no network requests, and no reliance on vendor cloud services. All photo cropping, resampling, and anti-moiré filtering run strictly inside iPhone memory.

---

## Disclaimer & Trademark Notice

- This project is an **unofficial, independent open-source interoperability implementation** and is not affiliated with, authorized, sponsored, or endorsed by NIIMBOT.
- Product names and model identifiers mentioned in this repository (such as NIIMBOT, B1 Pro, B21 Pro, and T54) are used strictly for hardware compatibility identification under **Nominative Fair Use**. All trademarks belong to their respective owners.
- This app does **not** bypass any hardware DRM or cryptographic protection; it sends user-selected raster image data over standard Bluetooth GATT characteristics based on public community protocol documentation.
- If used to print photographed screen displays (such as clinical or educational reference records), **this tool is for auxiliary image organization and label printing only — it is NOT a medical device and must NOT be used for clinical diagnosis**.

---

## Supported Printers

| Model | Model ID | Resolution | Status |
| :--- | :--- | :--- | :--- |
| **NIIMBOT B1 Pro** | `4097` (`0x1001`) | 300 dpi (576 px) | Hardware-verified (including `T54*80-100` photo paper) |
| **NIIMBOT B21 Pro** | `785` (`0x0311`) | 300 dpi (576 px) | Protocol-compatible (shared V4 + `0x8D` 16-level grayscale) |

> Standard 203 dpi models (such as B1 `4096` and B21 `768`) differ in resolution and framing requirements; upon connection the app displays a clear warning and blocks printing to prevent misprints.

---

## Key Features

- **Local-Only Photo Picking & Interactive Framing**: Opens directly to `PHPickerViewController` (single selection, no full photo library permission required), supporting pinch-to-zoom, drag-to-crop, 90° clockwise rotation, and automatic 90° orientation matching for landscape photos on portrait label rolls.
- **Automatic 2D FFT Anti-Moiré (`vDSP_fft2d_zip`)**: Uses Apple Accelerate azimuthal-baseline 2D FFT notch filtering to automatically suppress periodic horizontal/grid scanlines when photographing CRT or LCD monitors while keeping fine text and measurement ticks sharp.
- **Native 16-Level Grayscale (`0x8D`) & 5-Step Instant Tone Presets**: Defaults to 300 dpi native 16-level grayscale output with one-tap switching to serpentine Floyd-Steinberg dithering (`0x84`/`0x85`), invert, and 5 instant tone levels (`Very Light` to `Very Dark`) powered by a cached luminance stage.
- **RFID Auto Paper-Type Detection & Registration**: Reads roll RFID metadata (`0x1A` → `0x1B`) on connect and automatically applies sensor modes — Gap (`1`), Black Mark / Photo Paper (`2`), Continuous (`3`), and Perforated (`4`) — including centered top lead-in padding for `T54*80-100` photo labels.
- **macOS Desktop Sticky-Note & Photo Edition (`MacApp/`)**: Native SwiftUI macOS desktop app featuring 4 crisp 300 dpi sticky-note templates (Framed, Ruled Lines, Checklist with vector checkboxes, Minimal) with timestamps and overflow warnings, plus Apple Photos Library picker (`PhotosPicker`, `⇧⌘O`), Finder files, drag-and-drop, and clipboard image pasting (`⇧⌘V`).
- **Strict Local Privacy**: Zero `URLSession` calls, zero analytics SDKs, no temporary image files written to disk, and no image data in logs. `UserDefaults` stores only the last printer UUID/name and label size preferences.

---

## Build & Install with Xcode

1. Open `B1ProPhotoPrinter.xcodeproj` in Xcode.
2. Under **Signing & Capabilities**, select your own **Signing Team** and change **Bundle Identifier** to a unique identifier (for example, `com.yourname.grayscalelabelprinter`).
3. Connect your iPhone (with **Settings > Privacy & Security > Developer Mode** enabled), choose your device, and press **Run (`⌘R`)**.
4. On first install, if prompted about an untrusted developer certificate, trust your signing certificate under **Settings > General > VPN & Device Management**.

### Command-Line Testing & Device Build

```bash
# Run unit tests on iOS Simulator (protocol packets, 16-gray RLE vectors, 2D FFT anti-moiré)
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
xcodebuild \
  -project "B1ProPhotoPrinter.xcodeproj" \
  -scheme "B1ProPhotoPrinter" \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  test

# Build for a physical iPhone (replace <YOUR_DEVICE_ID>, <YOUR_TEAM_ID>, and <YOUR_BUNDLE_ID>)
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
xcodebuild \
  -project "B1ProPhotoPrinter.xcodeproj" \
  -scheme "B1ProPhotoPrinter" \
  -destination 'id=<YOUR_DEVICE_ID>' \
  DEVELOPMENT_TEAM=<YOUR_TEAM_ID> \
  PRODUCT_BUNDLE_IDENTIFIER=<YOUR_BUNDLE_ID> \
  -allowProvisioningUpdates \
  clean build

# Build the macOS Desktop App (outputs build/藍牙灰階照片標籤機.app)
bash MacApp/scripts/build_macos_app.sh
```

---

## License & Open-Source Acknowledgments (MIT)

Released under the [MIT License](LICENSE).  
NIIMBOT Protocol V4 packet framing and 16-level grayscale (`0x8D`) encoding reference and credit the following MIT-licensed open-source projects:

- [`iscarelli/niimbot-web-bluetooth`](https://github.com/iscarelli/niimbot-web-bluetooth) (MIT License)
- [`MultiMote/niimbluelib`](https://github.com/MultiMote/niimbluelib) (MIT License)
