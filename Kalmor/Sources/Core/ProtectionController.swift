import AppKit
import Combine

/// One logged decision, shown in the menu's "Recent events".
struct DecisionEvent {
    enum Verdict: String { case reverted = "↩︎ reverted", wouldRevert = "⚑ would revert", allowed = "✓ allowed", ignored = "· ignored", failed = "✗ failed" }
    let date: Date
    let verdict: Verdict
    let reason: String
    let appName: String?
    let bundleID: String?
}

/// Orchestrates: SpaceWatcher → classify (user vs automatic) → app filter → switch back → verify.
final class ProtectionController: ObservableObject {
    let settings: Settings
    let watcher: SpaceWatcher
    let input = UserInputMonitor()
    let activations = AppActivationTracker()
    let switcher = SpaceSwitcher()
    let pull = WindowPullManager()
    let focusGuard = FocusGuard()

    @Published private(set) var pausedUntil: TimeInterval = 0
    @Published private(set) var recentEvents: [DecisionEvent] = []
    @Published private(set) var lastTrigger: ActivationRecord?

    /// While set, Space changes on that display are our own switch-back (feedback-loop guard).
    private var pendingSelfSwitch: (displayID: String, target: CGSSpaceID, deadline: TimeInterval)?
    /// A switch-back Kalmor has asked for and not yet seen land. macOS can take many seconds to carry it
    /// out while an app is launching, long after any deadline; the arrival is still Kalmor's own.
    private var awaitedReturn: (displayID: String, target: CGSSpaceID, postedAt: TimeInterval)?
    /// Ignore changes until this time (wake from sleep, display reconfiguration, screen unlock).
    private var settleUntil: TimeInterval = 0
    /// Revert timestamps per app — stops a tug-of-war with an app that keeps stealing focus.
    private var revertHistory: [String: [TimeInterval]] = [:]
    private var backoffUntil: [String: TimeInterval] = [:]
    private var observers: [NSObjectProtocol] = []
    private var tapRetryTimer: Timer?

    init(settings: Settings = .shared, provider: SpaceProviding = CGSSpaceProvider()) {
        self.settings = settings
        self.watcher = SpaceWatcher(provider: provider)
    }

    var isPaused: Bool { now() < pausedUntil }
    var pauseRemaining: TimeInterval { max(0, pausedUntil - now()) }

    // MARK: Lifecycle

    func start() {
        MainThreadLag.shared.start()
        for (name, ok) in CGSPrivate.shared.healthReport() {
            Log.cgs.info("\(name, privacy: .public): \(ok ? "ok" : "MISSING", privacy: .public)")
        }
        activations.start()
        startInputMonitor()
        switcher.onBeforeSyntheticDockSwipe = { [weak self] count in
            self?.input.expectSyntheticDockSwipes(count)
        }

        pull.currentSnapshot = { [weak self] in self?.watcher.current }
        pull.userIsNavigating = { [weak self] in
            guard let self else { return false }
            return self.input.timeSinceNavigation() < self.settings.navWindow || self.input.hasPendingSwipe() || self.isPaused || self.isSuppressed || !self.settings.protectionEnabled
        }
        pull.isProtected = { [weak self] in self?.settings.isProtected(against: $0) ?? false }
        pull.isEnabled = { [weak self] in
            guard let self else { return false }
            return self.settings.pullNewWindows && self.settings.protectionEnabled && !self.settings.logOnly
        }
        pull.start()

        focusGuard.isFocusBlockingEnabled = { [weak self] in
            guard let self else { return false }
            return self.settings.protectionEnabled && self.settings.blockAutoFocus && !self.isPaused && !self.isSuppressed && now() >= self.settleUntil
        }
        focusGuard.isHideAutoLaunchedEnabled = { [weak self] in
            guard let self else { return false }
            return self.settings.protectionEnabled && self.settings.hideAutoLaunchedApps && !self.isPaused && !self.isSuppressed && now() >= self.settleUntil
        }
        focusGuard.isLogOnly = { [weak self] in self?.settings.logOnly ?? false }
        focusGuard.isInputMonitorRunning = { [weak self] in self?.input.isHealthy ?? false }
        focusGuard.isUserNavigation = { [weak self] in
            guard let self else { return false }
            if self.input.timeSinceNavigation() < self.settings.navWindow { return true }
            if !self.settings.strictInput, self.input.timeSinceAny() < self.settings.inputWindow { return true }
            return false
        }
        focusGuard.hasPendingSwipe = { [weak self] in self?.input.hasPendingSwipe() ?? false }
        focusGuard.didClickFinderWindow = { [weak self] in (self?.input.timeSinceFinderWindowClick() ?? .infinity) < 2.0 }
        focusGuard.isUserLaunchIntent = { [weak self] in
            guard let self else { return false }
            // Apps opened via Dock/Finder/Spotlight/Raycast can take 1-4 s to finish launching.
            return self.input.timeSinceLaunchIntent() < 4.0
        }
        focusGuard.isRecentGlobalHotkey = { [weak self] in
            guard let self else { return false }
            return self.input.timeSinceGlobalHotkey() < 0.5
        }
        focusGuard.isRecentLeftClick = { [weak self] in
            guard let self else { return false }
            return self.input.timeSinceLeftClick() < 1.1
        }
        focusGuard.didOpenLinkGesture = { [weak self] in
            self?.input.didOpenLinkGesture(within: 3.0) ?? false
        }
        focusGuard.didClickNotificationBanner = { [weak self] in
            guard let self else { return false }
            return self.input.didClickNotificationZone(within: 2.8)
        }
        focusGuard.didUserClickApp = { [weak self] pid in
            self?.input.didUserClickWindow(of: pid) ?? false
        }
        focusGuard.isProtected = { [weak self] in self?.settings.isProtected(against: $0) ?? false }
        focusGuard.onEvent = { [weak self] verdict, reason, app in
            guard let self else { return }
            let rec = ActivationRecord(bundleID: app.bundleIdentifier, name: app.localizedName ?? "?",
                                       pid: app.processIdentifier, time: now())
            self.lastTrigger = rec
            self.recentEvents.insert(DecisionEvent(date: Date(), verdict: verdict, reason: reason,
                                                   appName: rec.name, bundleID: rec.bundleID), at: 0)
            if self.recentEvents.count > 20 { self.recentEvents.removeLast() }
        }
        focusGuard.onIntentionalActivation = { [weak self] app in
            self?.followIntentionalActivationIfNeeded(app)
        }
        focusGuard.start()

        watcher.onChange = { [weak self] change in self?.handle(change) }
        watcher.start()

        let wsnc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            observers.append(wsnc.addObserver(forName: name, object: nil, queue: .main) { [weak self] n in
                self?.settle(reason: n.name.rawValue)
            })
        }
        observers.append(NotificationCenter.default.addObserver(forName: .kalmorWillShowOwnUI, object: nil, queue: .main) { [weak self] n in
            self?.suppressForOwnUI("showing \(n.object as? String ?? "own UI")")
        })
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.settle(reason: "screen parameters changed")
        })
    }

    /// (Re)try the event tap; permissions may be granted while we run.
    func startInputMonitor() {
        if input.start() { tapRetryTimer?.invalidate(); tapRetryTimer = nil; return }
        guard tapRetryTimer == nil else { return }
        tapRetryTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            guard let self else { return }
            if self.input.start() {
                self.tapRetryTimer?.invalidate(); self.tapRetryTimer = nil
                Log.input.info("event tap started after permission grant")
            }
        }
    }

    func restartPullManager() { pull.stop(); pull.start() }

    private func settle(reason: String) {
        settleUntil = now() + 2.0
        pendingSelfSwitch = nil
        watcher.resync(reason: reason)
    }

    // MARK: Escape hatch

    func pause(for seconds: TimeInterval) {
        pausedUntil = now() + seconds
        Log.decision.notice("protection paused for \(Int(seconds))s")
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds + 0.05) { [weak self] in
            self?.objectWillChange.send()
        }
    }

    func resume() { pausedUntil = 0 }

    /// Kalmor itself is about to show a window or open System Settings: macOS may move you to it,
    /// and that is wanted. Changes during the next few seconds are allowed.
    private var suppressedUntil: TimeInterval = 0
    var isSuppressed: Bool { now() < suppressedUntil }
    func suppressForOwnUI(_ reason: String, seconds: TimeInterval = 4) {
        suppressedUntil = max(suppressedUntil, now() + seconds)
        Log.decision.info("allowing space changes for \(Int(seconds))s: \(reason, privacy: .public)")
    }

    // MARK: Decision

    private func handle(_ change: SpaceChange) {
        // 1. Our own switch-back (and intermediate steps of a multi-step ⌃arrow walk).
        if let p = pendingSelfSwitch, p.displayID == change.displayID, change.at < p.deadline {
            Log.decision.debug("self-induced change \(change.description, privacy: .public) — ignored")
            return
        }
        // Our own switch-back arriving late. Without this, Kalmor took its own return for an app's jump
        // and sent the user away again.
        if let r = awaitedReturn, r.displayID == change.displayID, r.target == change.toID, now() - r.postedAt < 20 {
            awaitedReturn = nil
            Log.decision.notice("late arrival of Kalmor's own switch-back \(change.description, privacy: .public) after \((now() - r.postedAt).ms) — ignored")
            return
        }
        // A trackpad swipe changes the Space only when its animation ends (about 0.9 s later, up to ~5 s),
        // so each finished swipe is matched to the change it causes instead of to a time window.
        let steps = (change.from?.indexOnDisplay).flatMap { f in (change.to?.indexOnDisplay).map { abs($0 - f) } } ?? 1
        let swipeLanded = input.consumeSwipe(steps: steps, at: change.at)
        // 2. Global gates.
        guard settings.protectionEnabled else { return log(.ignored, "protection off", change, nil) }
        if isPaused { return log(.ignored, "paused (\(Int(pauseRemaining))s left)", change, nil) }
        if change.at < settleUntil { return log(.ignored, "settling after wake/display change", change, nil) }
        if isSuppressed { return log(.allowed, "Kalmor opened a window / System Settings", change, nil) }
        // 3. Topology cases that are never "unwanted".
        guard change.fromSpaceStillExists else {
            focusGuard.syncAnchorToFrontmost()
            return log(.allowed, "previous space was destroyed (full-screen exit?)", change, nil)
        }
        if change.toSpaceIsNew {
            focusGuard.syncAnchorToFrontmost()
            return log(.allowed, "destination is a brand-new space (app entered full screen)", change, nil)
        }

        // 4. Give the didActivateApplication notification a moment to arrive, then classify.
        DispatchQueue.main.asyncAfter(deadline: .now() + settings.decisionDelay) { [weak self] in
            self?.classify(change, swipeLanded: swipeLanded)
        }
    }

    private func classify(_ change: SpaceChange, swipeLanded: Bool = false) {
        // The switch-back may have been confirmed while this decision was waiting.
        if let p = pendingSelfSwitch, p.displayID == change.displayID, p.target == change.toID, now() < p.deadline {
            Log.decision.debug("self-induced change \(change.description, privacy: .public) — ignored (confirmed meanwhile)")
            return
        }
        let nav = input.timeSinceNavigation(at: change.at)
        let any = input.timeSinceAny(at: change.at)
        let trigger = activations.trigger(around: change.at)
        lastTrigger = trigger
        let inputDesc = "nav=\(nav.ms)(\(input.lastNavigation?.kind.rawValue ?? "-")) any=\(any.ms)(\(input.lastAny?.kind.rawValue ?? "-"))"

        if !input.isRunning {
            return log(.ignored, "no input monitor (permission missing) — cannot tell user from app", change, trigger)
        }
        if !input.isHealthy {
            focusGuard.syncAnchorToFrontmost()
            return log(.ignored, "input monitor is not hearing input — cannot tell user from app", change, trigger)
        }
        if nav < settings.navWindow {
            focusGuard.syncAnchorToFrontmost()
            return log(.allowed, "user navigation \(inputDesc)", change, trigger)
        }
        // Kalmor has just stopped an app from taking focus, and the Space moved anyway: that is the app's
        // doing. A click or key the user happened to make in their own window around then (sending a
        // message, placing the cursor) must not excuse it; only explicit navigation above does.
        let justBlocked = now() - focusGuard.lastBlockAt < 2.5
        // A swipe can wait several seconds for its Space change, but not when an app was just blocked:
        // then only a swipe from the last moments is believed, so an old one cannot excuse the app.
        if swipeLanded, !justBlocked || nav < 2.5 {
            focusGuard.syncAnchorToFrontmost()
            return log(.allowed, "trackpad swipe landed \(inputDesc)", change, trigger)
        }
        if !justBlocked, input.didClickNotificationZone(within: 2.8, at: change.at) {
            focusGuard.syncAnchorToFrontmost()
            return log(.allowed, "notification/widget click \(inputDesc)", change, trigger)
        }
        if !justBlocked, input.timeSinceFinderWindowClick(at: change.at) < 2.0 {
            focusGuard.syncAnchorToFrontmost()
            return log(.allowed, "Finder file/window click \(inputDesc)", change, trigger)
        }
        if !justBlocked, input.timeSinceLeftClick(at: change.at) < 0.9,
           input.lastAny?.kind == .click || (trigger.map { input.didUserClickWindow(of: $0.pid, at: change.at) } ?? false) {
            focusGuard.syncAnchorToFrontmost()
            return log(.allowed, "link/button click \(inputDesc)", change, trigger)
        }
        let frontBundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        // Not a browser another program started and drives (an AI agent's automated Chrome).
        let browserLaunchedByMacOS = trigger.map { FocusGuard.parentPID(of: $0.pid) == 1 } ?? true
        if !justBlocked, browserLaunchedByMacOS, input.didOpenLinkGesture(within: 3.0, at: change.at),
           BrowserApps.isBrowser(trigger?.bundleID) || BrowserApps.isBrowser(frontBundle) {
            focusGuard.syncAnchorToFrontmost()
            return log(.allowed, "link opened in browser \(inputDesc)", change, trigger)
        }
        if !justBlocked, !settings.strictInput, any < settings.inputWindow {
            focusGuard.syncAnchorToFrontmost()
            return log(.allowed, "recent user input (non-strict) \(inputDesc)", change, trigger)
        }
        if !settings.isProtected(against: trigger?.bundleID) {
            focusGuard.syncAnchorToFrontmost()
            return log(.allowed, "app is not protected by the app list \(inputDesc)", change, trigger)
        }
        let key = trigger?.bundleID ?? "unknown"
        if let until = backoffUntil[key], now() < until {
            return log(.ignored, "backing off from \(key) (tug-of-war guard)", change, trigger)
        }
        // A pulled window means prevention worked but macOS switched anyway; still revert.
        if let p = pull.lastPull, now() - p.time < 1.0 {
            Log.decision.info("note: window was pulled \((now() - p.time).ms) ago, Space still changed")
        }
        if settings.logOnly { return log(.wouldRevert, "automatic switch \(inputDesc)", change, trigger) }

        revert(change, trigger: trigger, reason: "automatic switch \(inputDesc)")
    }

    /// True when `com.apple.dock workspaces-auto-swoosh` is explicitly set to false, meaning macOS Dock
    /// will not automatically swoosh Spaces on window ordering / app activation.
    var isDockAutoSwooshDisabled: Bool {
        CFPreferencesAppSynchronize("com.apple.dock" as CFString)
        guard let val = CFPreferencesCopyAppValue("workspaces-auto-swoosh" as CFString, "com.apple.dock" as CFString) as? Bool else {
            return false
        }
        return !val
    }

    /// When `workspaces-auto-swoosh` is off, macOS focuses an intentionally chosen app (⌘Tab, Dock click,
    /// Spotlight/Raycast, link) without switching to its Space. Follow it there ourselves (instantly via DockSwipe).
    private func followIntentionalActivationIfNeeded(_ app: NSRunningApplication) {
        guard settings.protectionEnabled, !isPaused, !isSuppressed, isDockAutoSwooshDisabled else { return }
        // Don't interfere if the user is already switching Spaces via swipe, Space shortcut, or Mission Control.
        if let nav = input.lastNavigation, now() - nav.time < 1.2,
           nav.kind == .trackpadSwipe || nav.kind == .spaceShortcut || nav.kind == .missionControlKey {
            return
        }
        let pid = app.processIdentifier
        let startSnap = watcher.peek()
        let startSpaceID = startSnap?.activeSpaceID ?? startSnap?.displays.first?.currentSpaceID

        // Wait 80 ms so any native Space change or window placement settles first.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self, weak app] in
            guard let self, let app, !app.isTerminated,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
            guard let snap = self.watcher.peek(),
                  let activeID = snap.activeSpaceID ?? snap.displays.first?.currentSpaceID,
                  activeID == startSpaceID, // already switched on its own
                  let currentSpace = snap.space(activeID),
                  let display = snap.display(currentSpace.displayID) else { return }

            let switcher = self.switcher
            Self.windowQueue.async { [weak self] in
                let wins = switcher.windows(onScreenOnly: false, spacesFor: pid).filter(\.isRealWindow)
                guard !wins.isEmpty else { return }
                // Already has a real window on the current Space: stay put.
                if wins.contains(where: { $0.spaces.contains(activeID) }) { return }
                // Pick the frontmost real window's Space on the same display.
                guard let targetSpace = wins.lazy.compactMap({ w in
                    display.spaces.first { w.spaces.contains($0.id) }
                }).first else { return }

                DispatchQueue.main.async { [weak self] in
                    guard let self,
                          NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
                    let methods = self.switcher.candidateMethods(to: targetSpace, from: currentSpace,
                                                                 allowInstantSwipe: self.settings.instantSwitchBack,
                                                                 allowCGS: false)
                    guard let first = methods.first else { return }
                    self.guardSelfSwitch(display.displayID, targetSpace.id, until: now() + 1.5)
                    Log.decision.notice("following intentional activation of \(app.localizedName ?? "?", privacy: .public) to \(targetSpace.description, privacy: .public) via \(first.rawValue, privacy: .public)")
                    _ = self.switcher.perform(first, to: targetSpace, from: currentSpace)
                }
            }
        }
    }

    private static let windowQueue = DispatchQueue(label: "dev.kalmor.windows", qos: .userInteractive)

    /// `SpaceSwitcher.windowLeading`, asked off the main thread and given 150 ms: if the window server is
    /// slow to answer (an app is launching), the switch-back goes ahead with the shortcuts instead.
    private func leadingWindow(of app: NSRunningApplication, to target: CGSSpaceID, from current: CGSSpaceID) -> CGWindowID? {
        final class Box { var id: CGWindowID? }
        let box = Box(), done = DispatchSemaphore(value: 0), switcher = self.switcher
        Self.windowQueue.async {
            box.id = switcher.windowLeading(app, to: target, from: current)
            done.signal()
        }
        guard done.wait(timeout: .now() + 0.15) == .success else {
            Log.switcher.info("window list slow to answer; using shortcuts")
            return nil
        }
        return box.id
    }

    /// Window to focus for the one-animation switch-back, chosen when the revert starts.
    private var revertWindow: (id: CGWindowID, pid: pid_t)?

    private func revert(_ change: SpaceChange, trigger: ActivationRecord?, reason: String) {
        guard let fresh = watcher.peek(), let target = fresh.space(change.fromID) else {
            return log(.failed, "previous space vanished before revert", change, trigger)
        }
        // If the user already moved on (e.g. pressed ⌃→ during the decision delay), don't fight.
        if let cur = fresh.display(change.displayID)?.currentSpaceID, cur != change.toID {
            return log(.ignored, "space changed again before revert", change, trigger)
        }
        var methods = switcher.candidateMethods(to: target, from: fresh.space(change.toID),
                                                allowInstantSwipe: settings.instantSwitchBack,
                                                allowCGS: settings.allowCGSSwitchFallback)
        // The shortcuts walk one Space per animation (about a second each). Focusing the window the user
        // was in goes straight to its Space in one, so try that before them when it is sure to lead there.
        let jumpAt = (trigger?.time ?? change.at) - 0.1
        revertWindow = nil
        // Not when that app is already frontmost (focus was given back but the Space moved anyway):
        // focusing its window again changes nothing then, and waiting for it only delays the shortcuts.
        // Only for two or more Spaces away: one step by shortcut takes about as long, and is surer.
        let stepsAway = fresh.space(change.toID).map { abs($0.indexOnDisplay - target.indexOnDisplay) } ?? 1
        if stepsAway >= 2, let app = focusGuard.appBeforeJump(at: jumpAt),
           NSWorkspace.shared.frontmostApplication?.processIdentifier != app.processIdentifier,
           let wid = leadingWindow(of: app, to: target.id, from: change.toID) {
            revertWindow = (wid, app.processIdentifier)
            methods.insert(.focusWindow, at: methods.first == .instantDockSwipe ? 1 : 0)
        }
        guard !methods.isEmpty else {
            return log(.failed, "no usable switch method — enable Mission Control shortcuts", change, trigger)
        }
        noteRevert(for: trigger?.bundleID ?? "unknown")
        focusGuard.beginSpaceRevert(jumpAt: jumpAt, excludingPID: trigger?.pid, timeout: 12)
        runSwitch(methods, index: 0, targetID: target.id, change: change, trigger: trigger, reason: reason, started: now())
    }

    /// Extend the self-switch guard; never shortened, never cleared early (late notifications exist).
    private func guardSelfSwitch(_ displayID: String, _ target: CGSSpaceID, until deadline: TimeInterval) {
        let d = max(deadline, pendingSelfSwitch?.displayID == displayID ? pendingSelfSwitch!.deadline : 0)
        pendingSelfSwitch = (displayID, target, d)
        if awaitedReturn?.target != target || awaitedReturn?.displayID != displayID {
            awaitedReturn = (displayID, target, now())
        }
    }

    /// Drive one switch method to completion by polling the real Space state every 50 ms.
    /// `instantDockSwipe` and `arrowShortcut` walk ONE step at a time: post, wait for the step to land,
    /// recompute from a fresh snapshot (Spaces may have been reordered), post again.
    private func runSwitch(_ methods: [SwitchMethod], index: Int, targetID: CGSSpaceID, change: SpaceChange,
                           trigger: ActivationRecord?, reason: String, started: TimeInterval) {
        let method = methods[index]
        let display = change.displayID
        guard let snap = watcher.peek(), let target = snap.space(targetID),
              let curID = snap.display(display)?.currentSpaceID else {
            focusGuard.endSpaceRevert(succeeded: false)
            return log(.failed, "lost track of spaces during revert", change, trigger)
        }
        let steps = snap.space(curID).map { abs($0.indexOnDisplay - target.indexOnDisplay) } ?? 1
        let timeout: TimeInterval
        switch method {
        case .instantDockSwipe: timeout = 0.45 + 0.15 * Double(max(0, steps - 1))
        case .cgsPrivate:       timeout = 0.6
        case .focusWindow:      timeout = 0.8
        default:                timeout = 3.0 + 1.2 * Double(max(0, steps - 1))
        }
        var deadline = now() + timeout
        guardSelfSwitch(display, targetID, until: deadline + 1.0)

        var lastSeen = curID
        var lastPress = now()
        var presses = 1
        let performed = method == .focusWindow
            ? (revertWindow.map { switcher.focusWindow($0.id, pid: $0.pid) } ?? false)
            : switcher.perform(method, to: target, from: snap.space(curID))
        guard performed else {
            return next("could not perform \(method.rawValue)")
        }

        func tick() {
            guard let s = watcher.peek(), let cur = s.display(display)?.currentSpaceID, let tgt = s.space(targetID) else {
                return next("spaces unavailable")
            }
            if cur == targetID {
                if method == .instantDockSwipe { switcher.recordInstantSwipeResult(succeeded: true) }
                // Done: shrink the guard to a short tail (late notifications arrive within ~60 ms;
                // keep slightly longer if a stalled retry press was sent so a queued hop doesn't ping-pong).
                pendingSelfSwitch = (display, targetID, now() + (presses > 1 ? 1.5 : 0.7))
                awaitedReturn = nil
                watcher.resync(reason: "revert done")
                focusGuard.endSpaceRevert(succeeded: true)
                return log(.reverted, "\(reason) via \(method.rawValue) (\(presses) step\(presses == 1 ? "" : "s")) in \((now() - started).ms)", change, trigger)
            }
            if now() > deadline {
                if method == .instantDockSwipe { switcher.recordInstantSwipeResult(succeeded: false) }
                return next("\(method.rawValue) did not reach \(targetID) (at \(cur))")
            }
            let landed = cur != lastSeen
            let stalled = method != .instantDockSwipe && method != .focusWindow && now() - lastPress > 1.6 && presses < 2
            // instantDockSwipe already posted all `steps` in a single burst; never re-post mid-transition
            // (overshooting past the last Space wedges the Dock on macOS 27).
            let isStepMethod = (method == .arrowShortcut)
            if (isStepMethod && (landed || stalled)) || (method == .desktopShortcut && stalled) {
                lastSeen = cur; lastPress = now(); presses += 1
                // A press that had to be repeated (the first one was swallowed, e.g. by an app that was
                // hogging the keyboard as it launched) needs a full animation to land.
                if stalled, deadline < now() + 1.8 {
                    deadline = now() + 1.8
                    guardSelfSwitch(display, targetID, until: deadline + 1.0)
                }
                Log.switcher.debug("\(landed ? "step landed" : "press stalled", privacy: .public) at \(cur); stepping again")
                _ = switcher.perform(method, to: tgt, from: s.space(cur))
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: tick)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: tick)

        func next(_ why: String) {
            Log.switcher.error("\(why, privacy: .public)")
            if index + 1 < methods.count {
                runSwitch(methods, index: index + 1, targetID: targetID, change: change, trigger: trigger, reason: reason, started: started)
            } else {
                // Keep a 2.5 s tail guard on failure: if the Dock executes our queued shortcut late
                // and lands on targetID, don't mistakenly revert the user back to the wrong Space!
                pendingSelfSwitch = (display, targetID, now() + 2.5)
                watcher.resync(reason: "revert failed")
                focusGuard.endSpaceRevert(succeeded: false)
                log(.failed, "all switch methods failed (\(methods.map(\.rawValue).joined(separator: ","))): \(why)", change, trigger)
            }
        }
    }


    /// 3 reverts for the same app within 6 s → stop reverting that app for 10 s.
    private func noteRevert(for key: String) {
        let t = now()
        var h = (revertHistory[key] ?? []).filter { t - $0 < 6 }
        h.append(t)
        revertHistory[key] = h
        if h.count >= 3 {
            backoffUntil[key] = t + 10
            revertHistory[key] = []
            Log.decision.notice("tug-of-war with \(key, privacy: .public): backing off for 10s")
        }
    }

    private func log(_ verdict: DecisionEvent.Verdict, _ reason: String, _ change: SpaceChange, _ trigger: ActivationRecord?) {
        let msg = "\(verdict.rawValue) \(change.description) trigger=\(trigger?.description ?? "-") — \(reason)"
        switch verdict {
        case .reverted, .wouldRevert: Log.decision.notice("\(msg, privacy: .public)")
        case .failed: Log.decision.error("\(msg, privacy: .public)")
        default: Log.decision.notice("\(msg, privacy: .public)")
        }
        recentEvents.insert(DecisionEvent(date: Date(), verdict: verdict, reason: reason,
                                          appName: trigger?.name, bundleID: trigger?.bundleID), at: 0)
        if recentEvents.count > 20 { recentEvents.removeLast() }
    }
}
