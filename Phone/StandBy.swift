import CoreMotion
import Observation
import SwiftUI
import UIKit

/// StandBy (4.5): while the iPhone charges on its side with Musiplex open, the screen becomes a clock, the album
/// cover, the lyrics and so on, like Apple's StandBy. Which ones is up to you (Settings › StandBy). iOS lets no app
/// draw over the Lock Screen, so with the iPhone locked it's Apple's own StandBy.
///
/// On the iPad it opens when the iPad charges and nobody has touched it for a minute, whichever way it stands: an iPad
/// lies on its side most of the time it's used.
///
/// It's made to go easy on the battery: black pixels are off, nothing is drawn that didn't change, the app behind it
/// isn't drawn at all, and the server is asked and heard less often. Without a charger it also dims by itself.
@MainActor @Observable
final class StandBy {
    static let shared = StandBy()
    static let pad = UIDevice.current.userInterfaceIdiom == .pad
    static let available = pad || UIDevice.current.userInterfaceIdiom == .phone
    static let symbol = pad ? "platter.2.filled.ipad.landscape" : "platter.2.filled.iphone.landscape"
    static let device = pad ? "iPad" : "iPhone"

    var settings: StandBySettings {
        didSet {
            guard settings != oldValue else { return }
            if let d = try? JSONEncoder().encode(settings) { UserDefaults.standard.set(d, forKey: "standBy") }
            if settings.on != oldValue.on || settings.opens != oldValue.opens { listen(); update() }
            if settings.saver != oldValue.saver { rest() }
        }
    }
    /// Battery, 0…1 (nil: not known).
    private(set) var level: Double?
    private(set) var charging = false
    private(set) var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    /// Saving the battery now: no glow, nothing that moves by itself, and dimmer when it isn't touched.
    var saving: Bool { settings.saves(charging: charging, lowPower: lowPower) }

    /// The ways the app may lie (asked by the app delegate).
    @ObservationIgnored private(set) var mask: UIInterfaceOrientationMask = pad ? .all : .portrait
    /// Room for the camera, on both sides, so nothing moves when the iPhone lies the other way round.
    @ObservationIgnored private(set) var inset: CGFloat = 28
    @ObservationIgnored var browsing = false { didSet { update() } }
    @ObservationIgnored private var typing = false { didSet { update() } }
    @ObservationIgnored private var rule = StandByRule()
    @ObservationIgnored private var turn = StandByTurn()
    @ObservationIgnored private var active = false
    @ObservationIgnored private let motion = CMMotionManager()
    @ObservationIgnored private var fallback: Timer?
    @ObservationIgnored private var window: UIWindow?
    @ObservationIgnored private var unplugged: Task<Void, Never>?
    /// The app's own windows, not drawn while StandBy covers them.
    @ObservationIgnored private var behind: [UIWindow] = []
    @ObservationIgnored private var touchedAt = Date()
    @ObservationIgnored private weak var watched: UIWindow?
    @ObservationIgnored private var idle: Task<Void, Never>?
    /// The iPad: closed by hand, so it stays away until the charger or the app was gone.
    @ObservationIgnored private var sentAway = false
    @ObservationIgnored private var dimming: Task<Void, Never>?
    @ObservationIgnored private var dimmed = false
    /// The iPad's brightness before it was dimmed, and after.
    @ObservationIgnored private var bright: (was: CGFloat, now: CGFloat)?

    private init() {
        settings = UserDefaults.standard.data(forKey: "standBy")
            .flatMap { try? JSONDecoder().decode(StandBySettings.self, from: $0) } ?? StandBySettings()
        guard Self.available else { return }
        UIDevice.current.isBatteryMonitoringEnabled = true
        let center = NotificationCenter.default
        for name in [UIDevice.batteryStateDidChangeNotification, UIDevice.batteryLevelDidChangeNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { StandBy.shared.readBattery() }
            }
        }
        for (name, on) in [(UIResponder.keyboardWillShowNotification, true), (UIResponder.keyboardWillHideNotification, false)] {
            center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { StandBy.shared.typing = on }
            }
        }
        center.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                StandBy.shared.lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
                StandBy.shared.rest()
            }
        }
        // Control Center, another app, the lock button: the brightness is the iPad's own again.
        center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { StandBy.shared.dimming?.cancel(); StandBy.shared.dim(false) }
        }
        center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { StandBy.shared.rest() }
        }
        readBattery()
    }

    func setActive(_ on: Bool) {
        guard Self.available else { return }
        active = on
        sentAway = false
        touchedAt = Date()
        if on, watched == nil, let w = scene?.windows.first(where: { $0.windowLevel == .normal }) {
            w.addGestureRecognizer(TouchWatch { StandBy.shared.touched() })
            watched = w
        }
        if on { readBattery() }
        listen()
        update()
    }

    /// Shows it now, charging or not (the buttons in the player and in Settings).
    func show() {
        rule.show()
        listen()
        update()
    }

    func close() {
        rule.close()
        sentAway = Self.pad
        listen()
        update()
    }

    private func readBattery() {
        let device = UIDevice.current
        level = device.batteryLevel >= 0 ? Double(device.batteryLevel) : nil
        #if targetEnvironment(simulator)
        let now = !UserDefaults.standard.bool(forKey: "standByUnplugged")      // it has no battery
        #else
        let now = device.batteryState == .charging || device.batteryState == .full
        #endif
        unplugged?.cancel()
        guard now != charging else { return }
        guard !now else { return setCharging(true) }
        // A charger that loses touch for a moment doesn't end it.
        unplugged = Task {
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { setCharging(false) }
        }
    }

    private func setCharging(_ on: Bool) {
        charging = on
        sentAway = false
        listen()
        update()
        rest()
    }

    /// The sensor runs only while it matters: on screen, and charging (or being tried).
    private func listen() {
        if Self.pad { return waitForQuiet() }
        let wanted = active && ((settings.on && settings.opens && charging) || rule.trying)
        if wanted, motion.isAccelerometerAvailable {
            guard !motion.isAccelerometerActive else { return }
            motion.accelerometerUpdateInterval = 0.5
            motion.startAccelerometerUpdates(to: .main) { data, _ in
                guard let data else { return }
                MainActor.assumeIsolated { StandBy.shared.felt(data.acceleration.x, data.acceleration.y, data.timestamp) }
            }
        } else if wanted {                      // the simulator
            guard fallback == nil else { return }
            UIDevice.current.beginGeneratingDeviceOrientationNotifications()
            fallback = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
                MainActor.assumeIsolated {
                    let way = UIDevice.current.orientation
                    StandBy.shared.felt(way == .landscapeLeft ? -1 : way == .landscapeRight ? 1 : 0, way == .portrait ? -1 : 0,
                                        ProcessInfo.processInfo.systemUptime)
                }
            }
        } else {
            motion.stopAccelerometerUpdates()
            fallback?.invalidate()
            fallback = nil
        }
    }

    private func felt(_ x: Double, _ y: Double, _ time: Double) {
        guard turn.saw(x: x, y: y, at: time) else { return }
        rule.sideways = turn.way != .upright
        update()
    }

    // MARK: Nobody's touching it

    func touched() {
        touchedAt = Date()
        if window != nil { dim(false); rest() }
        else if Self.pad {
            rule.sideways = false
            waitForQuiet()
        }
    }

    /// The iPad: a minute without a touch does what turning does on the iPhone.
    private func waitForQuiet() {
        guard active, settings.on, settings.opens, charging, !sentAway, window == nil else { idle?.cancel(); idle = nil; return }
        guard idle == nil else { return }
        idle = Task {
            while !Task.isCancelled {
                let left = 60 - Date().timeIntervalSince(touchedAt)
                if left <= 0, fillsScreen { break }
                try? await Task.sleep(for: .seconds(max(left, 20)), tolerance: .seconds(2))
            }
            guard !Task.isCancelled else { return }
            idle = nil
            rule.sideways = true
            update()
        }
    }

    /// Not in a small window, or beside another app.
    private var fillsScreen: Bool { scene.map { $0.coordinateSpace.bounds.size == $0.screen.bounds.size } ?? false }

    /// Starts the wait before it dims. Every touch starts it again.
    private func rest() {
        dimming?.cancel()
        guard window != nil, saving else { return dim(false) }
        guard !dimmed else { return }
        dimming = Task {
            try? await Task.sleep(for: .seconds(20), tolerance: .seconds(1))
            if !Task.isCancelled { dim(true) }
        }
    }

    /// The iPhone's screen makes its own light, pixel by pixel, so darker colors are enough. The iPad's has a lamp
    /// behind it: there the brightness goes down, and back up afterwards.
    private func dim(_ on: Bool) {
        guard on != dimmed else { return }
        dimmed = on
        guard Self.pad else {
            UIView.animate(withDuration: on ? 1.2 : 0.2, delay: 0, options: .allowUserInteraction) {
                self.window?.rootViewController?.view.alpha = on ? 0.5 : 1
            }
            return
        }
        guard let screen = scene?.screen else { return }
        if on {
            let was = screen.brightness
            screen.brightness = min(was, max(0.12, was * 0.45))
            bright = (was, screen.brightness)
        } else if let b = bright {
            if abs(screen.brightness - b.now) < 0.03 { screen.brightness = b.was }      // else it was changed since
            bright = nil
        }
    }

    private func update() {
        guard Self.available else { return }
        rule.on = settings.on && settings.opens
        rule.active = active
        rule.charging = charging
        rule.busy = browsing || typing
        rule.update()
        if rule.shown {
            // The top of the phone to the left is "landscape right" for what's on screen.
            if !Self.pad { lie(turn.way == .topRight ? .landscapeLeft : turn.way == .topLeft || window == nil ? .landscapeRight : mask) }
            open()
        } else if window != nil {
            end()
        }
    }

    // MARK: On screen

    private var scene: UIWindowScene? {
        let all = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return all.first { $0.activationState == .foregroundActive } ?? all.first
    }

    /// Turns the screen, with the rotation lock on too.
    private func lie(_ way: UIInterfaceOrientationMask) {
        guard way != mask else { return }
        mask = way
        guard let scene else { return }
        for w in scene.windows { w.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations() }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: way))
    }

    /// In a window of its own, so it covers a sheet too, and everything is where it was afterwards.
    private func open() {
        guard window == nil, let scene else { return }
        idle?.cancel(); idle = nil
        let room = scene.windows.first { !$0.isHidden && $0.windowLevel == .normal }?.safeAreaInsets ?? .zero
        inset = max(room.top, room.bottom, room.left, room.right, 20) + 6
        let w = UIWindow(windowScene: scene)
        w.windowLevel = .normal + 1             // under alerts
        w.overrideUserInterfaceStyle = .dark
        w.backgroundColor = .black
        let host = StandByHost(rootView: AnyView(StandByView().environment(PhoneModel.shared).environment(\.colorScheme, .dark)
            .foregroundStyle(.white).tint(Theme.accent)))
        host.safeAreaRegions = []               // the page measures itself: what iOS keeps free changes while it turns
        host.view.backgroundColor = .black
        host.view.accessibilityViewIsModal = true
        w.rootViewController = host
        w.alpha = 0
        w.isHidden = false
        window = w
        UIApplication.shared.isIdleTimerDisabled = true         // the screen stays on
        w.addGestureRecognizer(TouchWatch { StandBy.shared.touched() })
        PhoneModel.shared.quiet = true
        UIView.animate(withDuration: 0.45) { w.alpha = 1 } completion: { [self] _ in
            // What's behind it would go on drawing: its lyrics, its visualizer, its bars.
            guard window === w else { return }
            behind = scene.windows.filter { $0 !== w && !$0.isHidden && $0.windowLevel == .normal }
            w.makeKey()
            for b in behind { b.isHidden = true }
        }
        rest()
    }

    private func end() {
        guard let w = window else { return }
        dimming?.cancel()
        dim(false)
        window = nil
        touchedAt = Date()
        for b in behind { b.isHidden = false }
        behind.first?.makeKey()
        behind = []
        PhoneModel.shared.quiet = false
        UIApplication.shared.isIdleTimerDisabled = false
        if Self.pad { rule.sideways = false; waitForQuiet() } else { lie(.portrait) }
        UIView.animate(withDuration: 0.35, animations: { w.alpha = 0 }) { _ in
            w.isHidden = true
            w.rootViewController = nil
        }
    }
}

private final class StandByHost: UIHostingController<AnyView> {
    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { StandBy.shared.mask }
}

/// Sees every touch and takes none.
private final class TouchWatch: UIGestureRecognizer {
    private let seen: () -> Void
    init(_ seen: @escaping () -> Void) {
        self.seen = seen
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesEnded = false
    }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) { seen(); state = .failed }
}
