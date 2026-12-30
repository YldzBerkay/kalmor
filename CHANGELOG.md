# Changelog

All notable changes to Kalmor are documented here.

## [1.0.21] — 2026-12-30

### Added
- **Sound in the Displays tab.** A new Sound card sets your Mac's volume, mutes it and switches the output device (speakers, headphones, HDMI). Monitors that accept volume over DDC keep their own slider on their card.

## [1.0.20] — 2026-12-18

### Fixed
- **An AI-controlled browser can no longer pull you away.** When an AI agent or test tool drives its own copy of Chrome and brings it forward right after you click or press Return in your own app, Kalmor took that for a link you opened. It let the browser through and, if macOS's own Space switching is turned off, even followed it to its Space. Apps that another program started and controls now come forward as your choice only when you ⌘Tab to them, pick them in the Dock, click their notification or click their window. Links you open in your own browser still work as before.

## [1.0.19] — 2026-12-10

### Fixed
- **Apps started by scripts can't slip through anymore.** An app that a script, test runner or AI agent had just started (seen with Godot) could be let through and even protected as if you had chosen it: a swipe from a few seconds earlier, or any click you had just made, counted as your intent. Now only a click on that app's own window does. A click before an app launches only counts as opening it when it was in a Finder window, so files opened from Finder still come to the front.
- **Kalmor no longer undoes its own switch-back.** While an app is launching, macOS can carry out Kalmor's switch-back several seconds late. Kalmor took that late arrival for an app's jump and sent you away again. It now recognises its own switch-back however late it lands, and gives a swallowed switch-back key time to take effect.
- **Instant switch-back on macOS 27.** The instant swipe works again on macOS 27, so when an app does pull you away, you're back in about a tenth of a second instead of one to two seconds, even from several Spaces away.
- **Fewer stalls.** Calls to other apps are capped at one second, and watching apps for new windows no longer happens on Kalmor's main thread.

## [1.0.18] — 2026-12-10

### Fixed
- **A busy app can no longer switch off Kalmor's input monitor.** The monitor shared Kalmor's main thread, so when an app that was still launching was slow to answer (seen with Godot), macOS switched the monitor off for not responding. For the next few seconds Kalmor couldn't tell your switches from an app's and let every jump through, leaving you on the wrong Space. The monitor now runs on its own thread and keeps answering whatever else Kalmor is waiting on. In testing with an app that hung for 8 seconds and with Godot launching, it was never switched off and every automatic jump was undone.

## [1.0.17] — 2026-12-10

### Fixed
- **A click no longer lets an app pull you away.** When Kalmor had just blocked an app from taking focus and macOS moved the Space anyway, a click you happened to make in your own window around then made Kalmor treat the jump as yours and leave you there (seen with Godot opening half a second after a click). Right after a blocked focus steal, only explicit navigation (a swipe, ⌘Tab, a Dock click) counts as yours.
- **Typing focus after a blocked focus steal.** 1.0.16 gave focus back by focusing your window directly, and a text field could lose the cursor even though the screen stayed put. Kalmor gives focus back the way 1.0.15 did. The direct window focus is still used to return from two or more Spaces away.
- **Files opened from Finder come to the front.** While an app was starting, Kalmor decided whether you had opened it with a stricter test than it used a moment later, and could pull the previous app back in front, leaving the new window behind it. A click just before the launch now counts as you opening it.

## [1.0.16] — 2026-12-10

### Added
- **Faster way back when an app pulls you far away.** When an app drags you two or more Spaces from where you were, Kalmor now focuses the window you were in and macOS goes straight to its Space in one animation (about half a second in testing) instead of one Space per second. If that doesn't work within 0.8 seconds, it falls back to the keyboard shortcuts as before.

### Fixed
- **Focus goes back to the exact window you were in.** After blocking a focus steal, Kalmor asked macOS to activate your app, which macOS can ignore for a background app. It now also focuses your window directly.
- **A jump right after a click in your browser is no longer let through.** If you clicked in a browser and an app opened a window within 3 seconds, Kalmor could mistake the jump for a link you opened. Kalmor putting your browser back in front no longer counts as a link.
- **The keyboard backlight slider works while Auto is on.** With Auto on, macOS ignores the level it is given whenever the room is bright, so the slider did nothing. Moving the slider now turns Auto off, the card says when macOS is holding the light off, and the level updates while the card is open.
- **HUDs stay readable with Reduce Transparency, Increase Contrast and in light mode.** The battery, USB, reminder, clipboard and volume/brightness HUDs draw a solid background with a clear edge when either setting is on, and the teal, amber and green text is darkened on light backgrounds, where teal was too faint to read.

## [1.0.15] — 2026-12-10

### Fixed
- **A busy app can no longer freeze Kalmor and blind the guard.** When an app that was still launching (seen with Godot started in the background) didn't answer, Kalmor waited for it and froze for seconds. macOS then switched Kalmor's input monitor off, your own swipes went unseen, and the guard undid them, sometimes walking back and forth across Spaces. Kalmor now gives focus back without waiting on the other app, uses short timeouts when it watches apps for new or closed windows, and for 3 seconds after its input monitor was interrupted it lets changes through instead of guessing.
- **Swipes between Spaces are matched to the change they cause.** macOS changes the Space when the swipe animation ends: about 0.9 seconds after your fingers lift, and up to 5 seconds was measured. Kalmor used fixed time windows, which were too short for slow animations. It now follows each swipe and keeps it until the next Space change arrives (up to 6 seconds), then uses it up, so one swipe can't excuse a later jump by an app.
- **Switching you back no longer sets off a false alarm.** Kalmor mistook the keys it sends to switch you back for input its monitor had missed, and rebuilt a healthy monitor after every switch-back.
- **Faster switch-back on macOS 27.** The instant swipe is ignored by macOS 27 and only delayed the switch-back by about a second, so Kalmor no longer tries it there.

## [1.0.14] — 2026-12-10

### Added
- **Keyboard backlight control.** The Displays tab has a new Keyboard Backlight card: a slider for your MacBook's keyboard light and an Auto button that lets macOS follow the ambient light, as in Control Center. It reads the current level each time you open the menu, so changes made with the keyboard's own keys show up too. There is no public API for this, so Kalmor loads it at runtime; if a macOS update changes it, the card simply hides.

## [1.0.13] — 2026-12-10

### Fixed
- **A slow swipe between Spaces no longer gets undone.** macOS usually reports a swipe to another Space about 0.9 seconds after the gesture, but sometimes takes much longer (1.8 seconds was seen). Kalmor only counted a swipe for 1.3 seconds, so it took your own swipe for an app pulling you away and moved you back. A swipe that hasn't produced a Space change yet now counts as the cause of the next one for up to 3 seconds; once it has, an app jumping in right after is still blocked.

## [1.0.12] — 2026-12-09

### Fixed
- **Quick password prompts are caught too.** 1.0.11 only checked for a password field every 2 seconds, so a short one (such as a quick sudo prompt) could open and close between checks and still trigger a needless rebuild of the input monitor. Kalmor now also notes the moment macOS switches the monitor off for a password field, so every one is caught however brief.

## [1.0.11] — 2026-12-09

### Fixed
- **No more false alarm while you type a password.** In a password field, macOS keeps keystrokes away from every input monitor, yet still records them as your latest input. Kalmor's deaf-monitor check saw keys the monitor never got, decided the monitor was deaf, and rebuilt a healthy one, leaving the guard off for a moment. Keystrokes no longer count toward that check while a password field is active, nor for 30 seconds after; clicks and scrolling still do.

## [1.0.10] — 2026-12-09

### Fixed
- **Switching you back no longer gets undone.** When an app pulled you to another Space, Kalmor started switching you back, but its focus guard still treated the app that jumped in as the one to keep. On the way back it pushed down the apps on the Spaces it passed, then gave focus to the jumping app again, and macOS moved you right back to it. The focus guard now remembers which app you were using before the jump, steps aside while Kalmor switches back, and returns focus to that app when it lands.

## [1.0.9] — 2026-12-08

### Fixed
- **No more false alarm right after launch.** The deaf-monitor check from 1.0.7 counted clicks and keys from before Kalmor started. It then mistook a freshly installed input monitor for a deaf one and rebuilt it over and over, leaving the guard off for the first few seconds. Only input that happens after the monitor is installed counts now.

## [1.0.8] — 2026-12-08

### Fixed
- **Apps that open on their own no longer slide you to another Space.** When a background app launched by itself (seen with Word and Pages), Kalmor blocked its focus but couldn't hide it, because an app that is still starting up ignores the request. Its first window then opened on another Space and macOS moved you there for a few seconds. Kalmor now keeps hiding such an app during its first 2.5 seconds, and stops as soon as you switch to it yourself.
- **A deaf input monitor is caught sooner.** The check from 1.0.7 now counts scrolling as well as clicks and keys, and runs every 2 seconds instead of only when a decision is needed, so the monitor is rebuilt right away.

## [1.0.7] — 2026-12-08

### Fixed
- **The guard no longer fights your own clicks after macOS mutes its input monitor.** macOS can switch off Kalmor's input monitor during secure input (for example while you type a password), and the monitor sometimes came back unable to hear clicks or keys. Every app switch then looked automatic, so Kalmor kept pulling you back to the previous app: Finder, Chrome and others dropped behind it the moment you clicked them. Kalmor now compares its monitor against macOS's own record of your last click and keypress. If the monitor misses your input, Kalmor stops blocking anything and rebuilds the monitor. Diagnostics now shows the Event Tap as failing while this happens.

## [1.0.6] — 2026-12-07

### Fixed
- **Links opened from other apps now reach the browser.** Clicking a link in a chat app, terminal or editor no longer gets Chrome (or Safari, Firefox, Arc, Edge, Brave, your default browser…) pushed back. Browsers can take a couple of seconds to come forward, which was longer than the old 1.1 s click window. A browser that activates within 3 s of a physical click, ⌘-click or Return is now treated as yours. Other apps that jump forward on their own are still blocked.

## [1.0.5] — 2026-12-07

### Changed
- **Refreshed design.** A calm teal accent replaces the system blue across the popover, sliders, toggles, clipboard panel, snap preview and HUDs. Rows use System-Settings-style solid icon tiles.
  - The popover header shows the app icon, a status pill and a Customize (⌘,) button.
  - Tabs show their ⌘1–⌘4 shortcuts.
  - The Guard tab opens with a master **Space & Focus Guard** card.
  - Recent events get verdict chips.
  - The footer holds Diagnostics & Logs, Setup and Quit ⌘Q.
  - The popover is 372 pt wide and fits its content up to 540 pt. Switching tabs no longer makes the header jump, and the popover no longer opens above the menu bar.
- README: new banner (light and dark), a 32-second demo GIF/MP4, popover screens, the clipboard panel and the HUDs.

## [1.0.4] — 2026-12-07

### Fixed & Added
- **ColorSync-preserving display gamma engine.** Software brightness, contrast, and warmth now transform the display's calibrated 256-entry ColorSync ICC LUT instead of replacing it with a flat linear ramp — preventing washed-out contrast. Built-in displays no longer touch gamma when changing brightness.
- **More display controls.** Every display card now includes a **Contrast** slider (hardware DDC `0x12` or ColorSync-preserving software contrast), a 1-click **Reset Colors (`↺`)** button (`CGDisplayRestoreColorSyncSettings()`), and an expandable **More** section with **Warmth / Night Tint** and DDC **Input Source** switching (`HDMI 1`, `HDMI 2`, `DP 1`, `USB-C`).
- **Polished DMG installer.** Custom Retina `@2x` background artwork, pixel-centered icons, and off-canvas hidden files.

## [1.0.3] — 2026-12-07

### Fixed
- **Multi-monitor DDC/CI bus matching.** External displays on Apple Silicon are now matched to their exact `DCPAVServiceProxy` via `IOMobileFramebufferShim` (`dispext0` / `dispext1`) by serial, vendor+model, or product name. Blind fallback is disabled with 2+ external displays so two sliders can never control the same monitor's brightness.
- **Complete English localization.** Translated remaining window titles (`Settings & Customize`, `Setup`), diagnostics labels, menu-bar tooltips, and clipboard image labels when English is selected.
- **Clearer Mission Control setup instructions.** Onboarding now shows the exact System Settings path (`Keyboard Shortcuts… › Mission Control › expand ▸`) to enable Space-switching shortcuts.

## [1.0.2] — 2026-12-07

### Highlights
- **Signed & notarized by Apple.** Kalmor is now signed with a Developer ID certificate, runs with the hardened runtime and is notarized, so it opens without the Gatekeeper “unidentified developer” warning.
- **Clipboard history retention.** Choose how long clipboard history is kept (1 / 7 / 30 days, or the last 40 items) and wipe it with **Delete All History** in **Customize › General**. Pinned items are never expired.

### Changed
- **Rebrand completed.** The app, bundle and project are now named **Kalmor** everywhere (bundle ID `dev.kalmor.Kalmor`, previously `dev.spaceguard.SpaceGuard`).
  - Settings, shortcuts, reminders, screen time and clipboard history are migrated automatically on first launch.
  - Any running copy of the old `SpaceGuard.app` is quit so the two never run side by side.
- README: new **Privacy & Permissions** and **Compatibility & Private APIs** sections.

### Developer
- GitHub Actions CI builds Debug and Release on every push and pull request.
- `scripts/build-dmg.sh` now enforces hardened runtime and secure timestamps for Developer ID builds, signs the DMG, and fails loudly if notarization is rejected.

### Upgrade notes (from 1.0.0 / 1.0.1)
macOS ties permissions and login items to the bundle ID, so after updating:
1. Grant **Accessibility** and **Input Monitoring** again (the setup checklist opens automatically).
2. Turn **Launch at Login** back on in **Customize › General**.
3. Delete the old `SpaceGuard.app` from **Applications** and remove its stale entries from **System Settings › Privacy & Security**.

## [1.0.1] — 2026-12-07
- 10× lower idle CPU (lazy popover lifecycle, coalesced background timers).
- Notification Center & widget click fix.

## [1.0.0] — 2026-12-07
- Initial release.
