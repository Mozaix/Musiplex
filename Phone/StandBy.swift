import CoreMotion
import Observation
import SwiftUI
import UIKit

/// StandBy (4.5): while the iPhone charges on its side with Musiplex open, the screen becomes a clock, the album
/// cover, the lyrics and so on, like Apple's StandBy. Which ones is up to you (Settings › StandBy). iOS lets no app
/// draw over the Lock Screen, so with the iPhone locked it's Apple's own StandBy.
@MainActor @Observable
final class StandBy {
    static let shared = StandBy()
    /// An iPad lies on its side most of the time it charges, so this would only be in the way there.
    static let available = UIDevice.current.userInterfaceIdiom == .phone
    static let symbol = "platter.2.filled.iphone.landscape"

    var settings: StandBySettings {
        didSet {
            guard settings != oldValue else { return }
            if let d = try? JSONEncoder().encode(settings) { UserDefaults.standard.set(d, forKey: "standBy") }
            if settings.on != oldValue.on { listen(); update() }
        }
    }
    /// Battery, 0…1 (nil: not known).
    private(set) var level: Double?
    private(set) var charging = false

    /// The ways the app may lie (asked by the app delegate).
    @ObservationIgnored private(set) var mask = UIInterfaceOrientationMask.portrait
    @ObservationIgnored var browsing = false { didSet { update() } }
    @ObservationIgnored private var typing = false { didSet { update() } }
    @ObservationIgnored private var rule = StandByRule()
    @ObservationIgnored private var turn = StandByTurn()
    @ObservationIgnored private var active = false
    @ObservationIgnored private let motion = CMMotionManager()
    @ObservationIgnored private var fallback: Timer?
    @ObservationIgnored private var window: UIWindow?
    @ObservationIgnored private var unplugged: Task<Void, Never>?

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
        readBattery()
    }

    func setActive(_ on: Bool) {
        guard Self.available else { return }
        active = on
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
        listen()
        update()
    }

    private func readBattery() {
        let device = UIDevice.current
        level = device.batteryLevel >= 0 ? Double(device.batteryLevel) : nil
        #if targetEnvironment(simulator)
        let now = true                          // it has no battery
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
        listen()
        update()
    }

    /// The sensor runs only while it matters: on screen, and charging (or being tried).
    private func listen() {
        let wanted = active && ((settings.on && charging) || rule.trying)
        if wanted, motion.isAccelerometerAvailable {
            guard !motion.isAccelerometerActive else { return }
            motion.accelerometerUpdateInterval = 0.25
            motion.startAccelerometerUpdates(to: .main) { data, _ in
                guard let data else { return }
                MainActor.assumeIsolated { StandBy.shared.felt(data.acceleration.x, data.acceleration.y, data.timestamp) }
            }
        } else if wanted {                      // the simulator
            guard fallback == nil else { return }
            UIDevice.current.beginGeneratingDeviceOrientationNotifications()
            fallback = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { _ in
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

    private func update() {
        guard Self.available else { return }
        rule.on = settings.on
        rule.active = active
        rule.charging = charging
        rule.busy = browsing || typing
        rule.update()
        if rule.shown {
            // The top of the phone to the left is "landscape right" for what's on screen.
            lie(turn.way == .topRight ? .landscapeLeft : turn.way == .topLeft || window == nil ? .landscapeRight : mask)
            open()
        } else if window != nil {
            end()
        }
    }

    // MARK: On screen

    /// Room for the camera, on both sides, so nothing moves when the phone lies the other way round.
    var inset: CGFloat {
        let i = scene?.windows.first?.safeAreaInsets ?? .zero
        return max(i.top, i.bottom, i.left, i.right, 20) + 6
    }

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
        UIView.animate(withDuration: 0.45) { w.alpha = 1 }
    }

    private func end() {
        guard let w = window else { return }
        window = nil
        UIApplication.shared.isIdleTimerDisabled = false
        lie(.portrait)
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
