<p align="center">
  <img src="assets/icon.png" width="128" height="128" alt="Kalmor App Icon" />
</p>

<h1 align="center">Kalmor</h1>

<p align="center">
  <strong>Calm armor for macOS.</strong><br/>
  One lightweight, native Swift menu-bar utility that tames Spaces, external monitors, windows, clipboard history, mice, keyboards, and Finder — with <strong>SIP enabled</strong>.
</p>

<p align="center">
  <a href="https://github.com/YldzBerkay/kalmor/releases/latest">
    <img src="https://img.shields.io/github/v/release/YldzBerkay/kalmor?style=for-the-badge&color=2ea043&label=Download" alt="Download Latest Release" />
  </a>
  <a href="https://github.com/YldzBerkay/kalmor/actions/workflows/build.yml">
    <img src="https://img.shields.io/github/actions/workflow/status/YldzBerkay/kalmor/build.yml?branch=main&style=for-the-badge&label=Build" alt="Build Status" />
  </a>
  <img src="https://img.shields.io/badge/macOS-14%2B%20(Sonoma%20%E2%86%92%20Tahoe)-1f6feb?style=for-the-badge&logo=apple&logoColor=white" alt="macOS 14+" />
  <img src="https://img.shields.io/badge/Apple%20Silicon-M1%20or%20later-7c3aed?style=for-the-badge&logo=apple&logoColor=white" alt="Apple Silicon (M1 or later) only" />
  <a href="LICENSE">
    <img src="https://img.shields.io/badge/License-Noncommercial%20(Personal%20Use)-orange?style=for-the-badge" alt="Noncommercial License" />
  </a>
  <a href="https://buymeacoffee.com/yberkayarda">
    <img src="https://img.shields.io/badge/Buy%20Me%20a%20Coffee-Support-FFDD00?style=for-the-badge&logo=buy-me-a-coffee&logoColor=black" alt="Buy Me a Coffee" />
  </a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: light)" srcset="assets/banner-light.png" />
    <img src="assets/banner.png" width="100%" alt="Kalmor — the Kalmor popover on the Guard tab, clipboard history and the USB-C link-speed HUD on macOS Tahoe" />
  </picture>
</p>

<p align="center">
  <img src="assets/kalmor-demo.gif" width="100%" alt="Kalmor demo — window snapping, Space &amp; Focus Guard, external display control, USB-C link speed, clipboard history and the charger HUD" />
  <br/><sub>Prefer video? <a href="assets/kalmor-demo.mp4">Watch the 32-second demo (MP4)</a>.</sub>
</p>

<table>
  <tr>
    <td align="center"><img src="assets/screens/popover-windows.png" alt="Windows tab — drag-to-edge snapping and snap layouts" /><br/><sub><b>Windows</b> ⌘1</sub></td>
    <td align="center"><img src="assets/screens/popover-guard.png" alt="Guard tab — Space &amp; Focus Guard with recent blocked events" /><br/><sub><b>Guard</b> ⌘2</sub></td>
    <td align="center"><img src="assets/screens/popover-displays.png" alt="Displays tab — brightness, contrast and volume over DDC/CI" /><br/><sub><b>Displays</b> ⌘3</sub></td>
    <td align="center"><img src="assets/screens/popover-tools.png" alt="Tools tab — clipboard, Finder, mouse &amp; keyboard tweaks" /><br/><sub><b>Tools</b> ⌘4</sub></td>
  </tr>
</table>

<table>
  <tr>
    <td align="center" width="55%"><img src="assets/screens/clipboard.png" alt="Clipboard history panel opened with Control-Option-V" /><br/><sub><b>Clipboard history</b> ⌃⌥V</sub></td>
    <td align="center" width="45%"><img src="assets/screens/huds.png" alt="USB-C link speed, charger and slow-cable HUDs" /><br/><sub><b>USB-C &amp; charger HUDs</b></sub></td>
  </tr>
</table>

<p align="center"><sub>Visuals are design renders of Kalmor's interface; the shipping app may differ slightly.</sub></p>

---

## Why Kalmor?

macOS is amazing — until a background process yanks you out of your full-screen app to Desktop 1, your external monitor ignores your brightness keys, your mouse scrolls backwards, Finder refuses to `⌘X` cut-and-paste, and you need **six different menu-bar apps** just to feel at home.

**Kalmor** replaces all of them in a single, zero-bloat native Swift/SwiftUI app designed for **macOS 14–27 (including Tahoe Liquid Glass)** — with **System Integrity Protection (SIP) kept 100% enabled**.

| Feature | What It Does |
|---|---|
| **Space & Focus Guard** | Blocks background apps and popups from stealing focus or sliding your desktop — smartly allows your own link clicks, notification banner clicks & app launches via `ppid` + input intent, with instant switch-back |
| **External Monitor Control** | Hardware brightness, contrast, volume & mute over Apple Silicon **DDC/CI (`IOAVService`)** + native Apple display control + smooth software dimming fallback + media keys & native OSD |
| **Window Snapping & Management** | 21 window layouts, drag-to-edge translucent preview, customizable shortcuts, **Smart Green Button** (maximize instead of fullscreen), and **Auto-Quit** on last window close |
| **Clipboard History** | Searchable text, code & **screenshot/image** history (`⌃⌥V`) with pinning; automatically ignores password managers |
| **External Mouse & Keyboard Fixes** | Reverses **only** external mouse wheel scroll (keeps Apple Trackpad natural!), mouse side buttons (Back/Forward), and Windows-style `Home`/`End` keys |
| **Finder Enhancer** | Real Windows-style `⌘X → ⌘V` cut & paste in Finder + one-click *Folders on Top*, *Show Hidden Files*, and *Path Bar* |
| **USB-C / Thunderbolt Speed Peek** | Event-driven 4-second Liquid Glass HUD showing real link speed (`480 Mbps` slow-cable warning vs `10–40 Gbps`), 10 GB transfer estimate, **live battery remaining time**, & 1-click Eject |
| **Charger & Battery Power HUD** | Instant plug/unplug Liquid Glass HUD (`96W Charger Connected · 48m to full` or `On Battery · 5h 12m left`), live wattage (`±W`), battery health %, cycle count & temperature |
| **Context-Aware Reminders & Screen Time** | Active screen-time nudges (pauses when away), per-app time limits, trigger-on-app-open reminders, and local-only daily screen time |

---

## Download & Install

> **Requirements:** a Mac with **Apple Silicon (M1 or later)** running **macOS 14 Sonoma or newer**. Intel Macs are not supported.

1. Download the latest **`Kalmor.dmg`** from [**GitHub Releases**](https://github.com/YldzBerkay/kalmor/releases/latest).
2. Open `Kalmor.dmg` and drag **Kalmor** into your **Applications** folder.
3. Launch **Kalmor** from Applications.
   > Kalmor is signed with a Developer ID and **notarized by Apple** (since v1.0.2), so it opens without Gatekeeper warnings.
4. Follow the built-in Setup checklist to grant **Accessibility** and **Input Monitoring** permissions.

---

## How to Use

Click the **Kalmor** icon in your menu bar (or use `⌘1`–`⌘4` inside the popover to jump between tabs):

- **Windows (`⌘1`)**: Snap windows via **drag-to-edge** (with translucent preview) or keyboard shortcuts, toggle **Smart Green Button** (`⌥ + click` still enters native Fullscreen), and toggle **Auto-Quit on Last Window Close**.
- **Guard (`⌘2`)**: Keep your focus and Space locked when background scripts, popups, or browser tabs try to steal attention. Press **`⌃⌥⌘P`** anytime to pause protection for 30 seconds.
- **Displays (`⌘3`)**: Adjust brightness, contrast, and speaker volume on built-in & external monitors with native Control Center sliders or your Mac keyboard's F1/F2/F10–F12 keys. A **Sound** card sets the Mac's own volume, mute and output device. On MacBooks, a **Keyboard Backlight** slider (with Auto) sits right below.
- **Tools (`⌘4`)**: View live **Battery & Power** stats (time remaining, wattage, health, cycles), see **USB-C / Thunderbolt Link Speed** on plug-in (with 1-click Eject), access **Clipboard History** (text + screenshots), and toggle **External Mouse Reverse Scroll**, **Side Buttons**, **Windows `Home`/`End`**, and **Finder `⌘X → ⌘V`**.

### Default Keyboard Shortcuts *(100% Customizable in Customize › Shortcuts)*

| Action | Default Shortcut |
|---|---|
| Left / Right / Top / Bottom Half | `⌃ ⌥ ←` / `⌃ ⌥ →` / `⌃ ⌥ ↑` / `⌃ ⌥ ↓` |
| Maximize / Center / Restore | `⌃ ⌥ ↵` / `⌃ ⌥ C` / `⌃ ⌥ ⌫` |
| Quarters (Top-Left, Top-Right, Bottom-Left, Bottom-Right) | `⌃ ⌥ U` / `⌃ ⌥ I` / `⌃ ⌥ J` / `⌃ ⌥ K` |
| Thirds (First / Center / Last / First Two / Last Two) | `⌃ ⌥ D` / `⌃ ⌥ F` / `⌃ ⌥ G` / `⌃ ⌥ E` / `⌃ ⌥ T` |
| Maximize Height / Smaller / Larger | `⌃ ⌥ ⇧ ↑` / `⌃ ⌥ -` / `⌃ ⌥ +` |
| Move Window to Next / Previous Display | `⌃ ⌥ ⌘ →` / `⌃ ⌥ ⌘ ←` |
| Active Display Brightness Up / Down | `⌃ ⌥ ⌘ ↑` / `⌃ ⌥ ⌘ ↓` |
| Searchable Clipboard History Popup | `⌃ ⌥ V` |
| Pause / Resume Space Guard (30s) | `⌃ ⌥ ⌘ P` |

---

## Privacy & Permissions

Kalmor has **no analytics, no telemetry and no account**. Everything it does happens on your Mac.

### Why each permission is needed

| Permission | Why Kalmor asks for it |
|---|---|
| **Accessibility** | Moving and resizing other apps' windows (snapping, Smart Green Button), keeping focus on your current app, and observing window/app events for Space & Focus Guard and Auto-Quit. |
| **Input Monitoring** | A global event tap that tells *your* Space swipes, clicks and shortcuts apart from automatic switches, and powers the mouse/keyboard fixes (reverse external wheel, side buttons, `Home`/`End`, Finder `⌘X`). Keystrokes are handled in memory and are **never stored or sent anywhere**; ordinary typing is not logged (only Space/Mission Control shortcut hits appear in debug-level system logs). |

### What is stored, and where

| Data | Location | Notes |
|---|---|---|
| Settings, shortcuts, reminders, screen-time totals | `UserDefaults` (`~/Library/Preferences/`) | Plain property list, local only. |
| Clipboard history (text) | `UserDefaults` | **Stored unencrypted.** Last 40 unpinned items. Copies from password managers that mark the clipboard as concealed/transient (e.g. 1Password) are skipped. |
| Clipboard history (images/screenshots) | `~/Library/Application Support/Kalmor/ClipboardImages/` | **Unencrypted PNG files**, deleted when the item leaves the history. |

You can turn clipboard history off, choose how long it is kept (**1 / 7 / 30 days** or the last 40 items), and wipe it with **Delete All History** in **Customize › General**. Pinned items are kept until you unpin or delete them.

### Network

The only network request Kalmor makes is an update check against the public GitHub Releases API (`api.github.com/repos/YldzBerkay/kalmor/releases/latest`). No personal data is sent.

---

## Compatibility & Private APIs

Some features have no public macOS API, so Kalmor uses a few **private frameworks** (SIP stays enabled):

| Feature | Private API |
|---|---|
| Space detection, Space switch-back, pulling new windows onto the current Space | CoreGraphics `CGS*` / SkyLight `SLS*` |
| External monitor brightness, contrast & volume (DDC/CI on Apple Silicon) | IOKit `IOAVService*` |
| Native Apple display brightness | `DisplayServices` |

Every private symbol is resolved at runtime with `dlsym` and nothing is linked against private frameworks. If a macOS update removes or renames a symbol, **the matching feature turns itself off instead of crashing the app** (DDC falls back to software dimming, Space Guard stops switching back). The rest of Kalmor keeps working.

Kalmor is tested on **macOS 14 Sonoma through macOS 27**. A new macOS release can still break individual features before an update ships. If something stops working after an OS update, please [open an issue](https://github.com/YldzBerkay/kalmor/issues) with your macOS version and the feature affected.

Because these APIs and a global event tap need the App Sandbox **disabled** (see [`Kalmor.entitlements`](Kalmor/Kalmor.entitlements)), Kalmor cannot be distributed through the Mac App Store.

---

## Languages & Contributing

Kalmor ships with **English** and **Türkçe** out of the box (automatically matching your macOS language, or switchable anytime in **Customize › General › App Language**).

**Want Kalmor in your own language?**
We would love your help! Fork the repo, add your language code to `AppLanguage` and your translation dictionary to `communityTranslations` in [`Kalmor/Sources/Support/L10n.swift`](Kalmor/Sources/Support/L10n.swift), and open a **Pull Request**!

Bug fixes, new window layouts, and macOS QoL improvements are always welcome too.

---

## Build from Source

Requires **macOS 14+** and **Xcode 16+**.

```bash
git clone https://github.com/YldzBerkay/kalmor.git
cd kalmor
./scripts/build-dmg.sh
```

Or open `Kalmor.xcodeproj` in Xcode and press `⌘R`.

---

## Support the Project

<p align="center">
  <a href="https://buymeacoffee.com/yberkayarda">
    <img src="https://cdn.buymeacoffee.com/buttons/v2/default-yellow.png" width="217" alt="Buy Me A Coffee" />
  </a>
</p>

> *"If Kalmor just saved your sanity from macOS yanking you across three Spaces mid-sentence — or spared you from buying 6 separate menu-bar apps — consider fueling the developer with a coffee! Warning: caffeine directly converts into fewer macOS annoyances and more questionable late-night commits."* ☕️😄
>
> 👉 **[buymeacoffee.com/yberkayarda](https://buymeacoffee.com/yberkayarda)**

---

## License

Kalmor is released under the **[PolyForm Noncommercial License 1.0.0](LICENSE)**.

- **You CAN:** Download, use for free for personal & non-commercial purposes, inspect the source code, fork, modify, and contribute Pull Requests.
- **You CANNOT:** Sell, resell, rebrand for sale, distribute on any paid store, or use this software or derivative works for commercial purposes without written permission from the author (**Berkay Arda Yıldız**).
