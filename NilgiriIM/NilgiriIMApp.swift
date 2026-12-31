import SwiftUI
import UIKit
import UserNotifications

private struct LaunchSplashVisibleKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True while the white launch cover is on screen. The command field
    /// waits to become first responder until this drops.
    var launchSplashVisible: Bool {
        get { self[LaunchSplashVisibleKey.self] }
        set { self[LaunchSplashVisibleKey.self] = newValue }
    }
}

@main
struct NilgiriIMApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var session = IMSession()
    @StateObject private var raidLaunch = RaidLaunchStore()
    @StateObject private var actionMenu = ActionMenuStore()
    /// Launch cover only. Session restore starts in the same appearance and is not gated on this.
    @State private var showLaunchSplash = true

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(session)
                .environmentObject(raidLaunch)
                .environmentObject(actionMenu)
                .environment(\.launchSplashVisible, showLaunchSplash)
                .accessibilityHidden(showLaunchSplash)
                .onAppear {
                    AppDelegate.session = session
                    clearDeliveredNotificationsAndBadge(session)
                }
                .task {
                    await session.restoreOnLaunch()
                    await PushRegistration.request(session: session)
                }
                .task {
                    guard showLaunchSplash else { return }
                    do {
                        try await Task.sleep(for: .seconds(3))
                    } catch {
                        return
                    }
                    showLaunchSplash = false
                }
                .overlay {
                    ZStack {
                        if showLaunchSplash {
                            LaunchSplash()
                                .transition(.opacity)
                        }
                    }
                    .animation(.easeOut(duration: 0.35), value: showLaunchSplash)
                    .allowsHitTesting(showLaunchSplash)
                }
                .alert(
                    session.appStoreUpdate.map { "Version \($0.version) is available on the App Store." } ?? "",
                    isPresented: Binding(
                        get: { session.appStoreUpdate != nil },
                        set: { shown in
                            if shown == false {
                                session.appStoreAlertDidDismiss()
                            }
                        }
                    )
                ) {
                    Button("Update") {
                        session.openAppStoreUpdate()
                    }
                    Button("OK", role: .cancel) {
                        session.acknowledgeAppStoreUpdate()
                    }
                }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                clearDeliveredNotificationsAndBadge(session)
                // Login and creation are not the transcript, so they never reach
                // `sceneBecameActive`. Returning here still checks the store.
                Task { @MainActor in
                    session.checkAppStoreVersionIfDue()
                }
            }
        }
    }
}

/// Launch and every return to the foreground. Delivered alerts are removed;
/// scheduled ones stay. The badge uses the iOS 16 API, then the older icon property.
/// The server counter is cleared after that when a session is already open.
private func clearDeliveredNotificationsAndBadge(_ session: IMSession) {
    let center = UNUserNotificationCenter.current()
    center.removeAllDeliveredNotifications()
    if #available(iOS 16.0, *) {
        center.setBadgeCount(0)
    } else {
        UIApplication.shared.applicationIconBadgeNumber = 0
    }
    // IMSession is @MainActor. This helper is a nonisolated free function.
    Task { @MainActor in
        session.resetServerBadge()
    }
}

/// White cover over the root for about three seconds, then a short fade.
/// Display name, version, and build are read from the generated Info.plist.
/// The app credit and the world credit sit between those two lines, lowered
/// by about an eighth of the screen. The guidebook link is the last line of
/// that text, underlined in visited-link purple. The knight and dice sit on
/// the bottom, scaled to fit in the space under the credits, on the same white.
/// The credits stay black on white in light and dark mode.
private struct LaunchSplash: View {
    @StateObject private var matrixMode = MatrixMode.shared

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.white.ignoresSafeArea()
                VStack(spacing: 12) {
                    VStack(spacing: 22) {
                        VStack(spacing: 6) {
                            Text(appName)
                                .font(.title2.weight(.semibold))
                            Text("by Frederick Manligas Nacino")
                                .font(.subheadline)
                        }
                        VStack(spacing: 4) {
                            Text("Nilgiri the Forgotten World")
                                .font(.title3.bold())
                            Text("by")
                                .font(.subheadline)
                            Text("Robert Jeremy Bogue and Frederick Nacino")
                                .font(.subheadline)
                        }
                        Text(versionLine)
                            .font(.subheadline)
                        Link(destination: Self.guidebookURL) {
                            let ink = MatrixShade.display(Self.guidebookInk, enabled: matrixMode.enabled)
                            Text("Nilgiri IM Client Guidebook")
                                .font(.subheadline)
                                .foregroundStyle(ink)
                                .underline(true, color: ink)
                        }
                        .buttonStyle(.plain)
                    }
                    .foregroundStyle(MatrixShade.display(Color.black, enabled: matrixMode.enabled))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
                    .padding(.top, geo.size.height / 8)
                    .layoutPriority(1)

                    // Whatever is left under the credits. The photo is fitted
                    // inside that space, so it stays below the text.
                    Color.clear
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .overlay(alignment: .bottom) {
                            Image("NilgiriDice")
                                .resizable()
                                .scaledToFit()
                                .accessibilityHidden(true)
                        }
                }
                .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isModal)
    }

    /// `CFBundleDisplayName` ("Nilgiri IM").
    private var appName: String {
        bundleString("CFBundleDisplayName")
    }

    /// Client guidebook. A literal, so the splash always has the line.
    private static let guidebookURL = URL(string: "https://nilgiri.net/nilgiri/im_client")!

    /// Visited-link purple (#551A8B). The splash is white in both appearances,
    /// so this fixed purple stays dark on it. `Color.purple` lightens in dark mode.
    private static let guidebookInk = Color(red: 85.0 / 255.0, green: 26.0 / 255.0, blue: 139.0 / 255.0)

    /// "Version <CFBundleShortVersionString> (build <CFBundleVersion>)".
    private var versionLine: String {
        let version = bundleString("CFBundleShortVersionString")
        let build = bundleString("CFBundleVersion")
        return "Version \(version) (build \(build))"
    }

    private func bundleString(_ key: String) -> String {
        Bundle.main.infoDictionary?[key] as? String ?? ""
    }
}

struct RootView: View {
    @EnvironmentObject private var session: IMSession
    @EnvironmentObject private var raidLaunch: RaidLaunchStore
    @EnvironmentObject private var actionMenu: ActionMenuStore
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if session.token != nil || session.choosingCharacter {
                TranscriptView()
            } else if session.creating {
                CharacterCreateView()
            } else {
                LoginView()
            }
        }
        .fullScreenCover(isPresented: $raidLaunch.presented) {
            RaidView(
                playerName: session.character ?? session.name,
                handoff: raidLaunch.handoff,
                connectedIMHost: raidLaunch.connectedIMHost ?? session.imServerHost
            )
            .id(raidLaunch.presentationID)
            .environmentObject(raidLaunch)
            .environmentObject(actionMenu)
        }
        .onChange(of: session.pendingRaidHandoff) { _, handoff in
            guard let handoff, session.token != nil else { return }
            raidLaunch.openLive(handoff, connectedIMHost: session.imServerHost)
            session.consumeRaidHandoff()
        }
        .onChange(of: session.token) { _, token in
            if token == nil {
                session.consumeRaidHandoff()
                if raidLaunch.presented {
                    raidLaunch.close()
                }
            }
        }
        .onAppear {
            syncOrientationLock()
        }
        .onChange(of: raidLaunch.presented) { _, _ in
            syncOrientationLock()
        }
        .onChange(of: raidLaunch.presentationID) { _, _ in
            syncOrientationLock()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                session.noteCreationBackgrounded()
            } else if phase == .active {
                session.noteCreationForegrounded()
                RaidOrientation.sceneBecameActive(
                    raidPresented: raidLaunch.presented,
                    presentationID: raidLaunch.presentationID
                )
                if raidLaunch.presented == false {
                    syncOrientationLock()
                }
            }
        }
        .onChange(of: session.token) { _, _ in
            syncOrientationLock()
        }
        .onChange(of: session.creating) { _, _ in
            syncOrientationLock()
        }
        .onChange(of: session.choosingCharacter) { _, _ in
            syncOrientationLock()
        }
        .onChange(of: session.createGreeting == nil) { _, _ in
            syncOrientationLock()
        }
        .alert(
            session.outageAlert?.message ?? "",
            isPresented: Binding(
                get: { session.outageAlert != nil },
                set: { shown in
                    if shown == false {
                        session.acknowledgeOutage()
                    }
                }
            )
        ) {
            Button("OK", role: .cancel) {
                session.acknowledgeOutage()
            }
            Button("Retry") {
                Task { await session.retryOutage() }
            }
        }
        .alert(
            session.updateMessage ?? "",
            isPresented: Binding(
                get: { session.updateMessage != nil },
                set: { shown in
                    if shown == false {
                        session.updateMessageAlertDidDismiss()
                    }
                }
            )
        ) {
            Button("OK", role: .cancel) {
                session.acknowledgeUpdateMessage()
            }
        }
    }

    /// Login and the name/email form are portrait on iPhone. Wizard steps
    /// rotate once the greeting is showing. The transcript and iPad stay free.
    /// The 3D raid sandbox locks landscape while it is on screen.
    private func syncOrientationLock() {
        if raidLaunch.presented {
            RaidOrientation.raidPresented(id: raidLaunch.presentationID)
            return
        }
        let phone = UIDevice.current.userInterfaceIdiom == .phone
        let inPlay = session.token != nil || session.choosingCharacter
        let portraitOnly = phone && inPlay == false
            && (session.creating == false || session.createGreeting == nil)
        AppDelegate.orientationLock = portraitOnly ? .portrait : .all
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        for scene in scenes {
            if portraitOnly {
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait))
            }
            let root = scene.keyWindow?.rootViewController ?? scene.windows.first?.rootViewController
            root?.setNeedsUpdateOfSupportedInterfaceOrientations()
        }
    }
}

/// Full-screen quick-reference card. The picture is fitted on black.
/// Pinch scales it up to five times that fit, and a drag pans while it is
/// zoomed. A tap on either guide line opens that page. Any other tap closes
/// the card when the picture is still at the fit scale.
struct QuickReferenceCard: View {
    var onClose: () -> Void

    var body: some View {
        QuickReferenceZoom(onClose: onClose)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black)
            .ignoresSafeArea()
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isModal)
            .accessibilityLabel("Quick reference")
            .accessibilityHint("Pinch to zoom. Tap to close.")
            .accessibilityAction(named: Text("Close")) {
                onClose()
            }
            .accessibilityAction(named: Text("Ultimate Beginner's Guide to playing DikuMUD")) {
                UIApplication.shared.open(QuickReferenceLinks.beginner)
            }
            .accessibilityAction(named: Text("Strategy for Newbies Guide")) {
                UIApplication.shared.open(QuickReferenceLinks.strategy)
            }
    }
}

/// Purple guide phrases on the quick-reference image, in normalised image
/// coordinates (top-left origin). Measured on the 3200×1920 asset:
/// beginner glyphs x 0.4869-0.6781, y 0.8792-0.8938;
/// strategy glyphs x 0.5419-0.6550, y 0.9000-0.9146.
/// Each rect is padded about 12px on the left, 32px on the right, and 48px
/// into the white margin above the first line and below the second. The two
/// rects meet in the gap between the lines, so a tap lands on one of them.
private enum QuickReferenceLinks {
    static let beginner = URL(string: "https://nilgiri.net/nilgiri/ultimate-beginners-guide")!
    static let strategy = URL(string: "https://nilgiri.net/nilgiri/newbie-strategy")!

    private static let areas: [(url: URL, rect: CGRect)] = [
        (beginner, CGRect(x: 0.483, y: 0.854, width: 0.205, height: 0.043)),
        (strategy, CGRect(x: 0.538, y: 0.897, width: 0.127, height: 0.043)),
    ]

    static func url(atX x: CGFloat, y: CGFloat) -> URL? {
        let point = CGPoint(x: x, y: y)
        for area in areas where area.rect.contains(point) {
            return area.url
        }
        return nil
    }
}

private struct QuickReferenceZoom: UIViewRepresentable {
    var onClose: () -> Void

    func makeUIView(context: Context) -> QuickReferenceCanvas {
        let canvas = QuickReferenceCanvas()
        canvas.onClose = onClose
        return canvas
    }

    func updateUIView(_ canvas: QuickReferenceCanvas, context: Context) {
        canvas.onClose = onClose
    }
}

/// Hosts the fitted image. The scroll view is the safe area; the canvas
/// behind it is the black full-screen margin. Zoom scale 1 is the fit, and
/// 5 is the maximum.
private final class QuickReferenceCanvas: UIView, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    var onClose: () -> Void = {}

    private let scrollView = UIScrollView()
    private let imageView = UIImageView()
    private var applying = false
    private var centering = false
    private var lastFitSize: CGSize = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        isMultipleTouchEnabled = true
        scrollView.backgroundColor = .black
        scrollView.delegate = self
        scrollView.bouncesZoom = true
        scrollView.bounces = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.decelerationRate = .fast
        scrollView.accessibilityElementsHidden = true
        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = 5
        imageView.contentMode = .scaleToFill
        imageView.isUserInteractionEnabled = false
        imageView.isAccessibilityElement = false
        imageView.image = UIImage(named: "QuickReference")
        scrollView.addSubview(imageView)
        addSubview(scrollView)

        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        tap.cancelsTouchesInView = false
        scrollView.addGestureRecognizer(tap)

        let margin = UITapGestureRecognizer(target: self, action: #selector(marginTapped))
        margin.delegate = self
        addGestureRecognizer(margin)

        isAccessibilityElement = false
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard applying == false else { return }
        applying = true
        let fittedFrame = bounds.inset(by: safeAreaInsets)
        if fittedFrame.width > 1, fittedFrame.height > 1 {
            scrollView.frame = fittedFrame
            applyFitIfNeeded()
        }
        applying = false
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        setNeedsLayout()
    }

    func viewForZooming(in _: UIScrollView) -> UIView? {
        imageView.image == nil ? nil : imageView
    }

    func scrollViewDidZoom(_: UIScrollView) {
        centerImage()
    }

    func gestureRecognizer(_: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        scrollView.frame.contains(touch.location(in: self)) == false
    }

    /// A point in the image view's bounds is a normalised image coordinate
    /// at every zoom, because the bounds stay at the fitted size and the
    /// scroll view's transform scales them.
    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        let point = gesture.location(in: imageView)
        let size = imageView.bounds.size
        if size.width > 1, size.height > 1,
           point.x >= 0, point.y >= 0, point.x <= size.width, point.y <= size.height {
            let nx = point.x / size.width
            let ny = point.y / size.height
            if let url = QuickReferenceLinks.url(atX: nx, y: ny) {
                UIApplication.shared.open(url)
                return
            }
        }
        guard zoomedIn == false else { return }
        onClose()
    }

    @objc private func marginTapped() {
        guard zoomedIn == false else { return }
        onClose()
    }

    private var zoomedIn: Bool {
        scrollView.zoomScale > 1.05
    }

    private func applyFitIfNeeded() {
        guard let image = imageView.image else { return }
        let size = scrollView.bounds.size
        guard size.width > 1, size.height > 1 else { return }
        guard size != lastFitSize else { return }
        let scale = min(size.width / image.size.width, size.height / image.size.height)
        guard scale > 0, scale.isFinite else { return }
        var fitted = CGSize(width: floor(image.size.width * scale), height: floor(image.size.height * scale))
        fitted.width = min(fitted.width, size.width)
        fitted.height = min(fitted.height, size.height)
        let ratio = lastFitSize == .zero ? 1 : min(5, max(1, scrollView.zoomScale))
        lastFitSize = size
        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = 5
        scrollView.setZoomScale(1, animated: false)
        scrollView.contentOffset = .zero
        imageView.frame = CGRect(origin: .zero, size: fitted)
        scrollView.contentSize = fitted
        if ratio > 1.05 {
            scrollView.setZoomScale(ratio, animated: false)
        }
        centerImage()
    }

    /// A dimension smaller than the scroll view moves to the middle, so the
    /// fitted picture sits in the black. `center` leaves the zoom transform
    /// alone. A dimension larger than the scroll view stays put for panning.
    private func centerImage() {
        guard centering == false else { return }
        centering = true
        defer { centering = false }
        let boundsSize = scrollView.bounds.size
        let contentSize = scrollView.contentSize
        guard boundsSize.width > 1, boundsSize.height > 1 else { return }
        guard contentSize.width > 1, contentSize.height > 1 else { return }
        let offsetX = max((boundsSize.width - contentSize.width) * 0.5, 0)
        let offsetY = max((boundsSize.height - contentSize.height) * 0.5, 0)
        let center = CGPoint(
            x: contentSize.width * 0.5 + offsetX,
            y: contentSize.height * 0.5 + offsetY
        )
        if imageView.center != center {
            imageView.center = center
        }
    }
}
