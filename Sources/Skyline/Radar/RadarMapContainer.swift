import AppKit
import MapKit
import QuartzCore
import SkylineCore

/// Hosts the map, the radar layers and the pin at the same frame. Pure AppKit/CA: no SwiftUI inside.
enum RadarZoomLimits {
    static let minCameraDistance: CLLocationDistance = 60_000      // ~25 km across: a metro area
    static let maxCameraDistance: CLLocationDistance = 6_000_000   // ~2,500 km across
    static let minSpan = 0.5, maxSpan = 30.0                        // degrees latitude, for programmatic zoom
}

final class RadarMapContainer: NSView {
    /// Live instance / tile-layer counts, for the stress test's memory log (main thread only).
    nonisolated(unsafe) static var live = 0
    /// Live MKMapViews owned by containers (each is a whole VectorKit engine, ~100 MB once drawn).
    nonisolated(unsafe) static var liveMaps = 0
    /// The map, until `teardown`. AppKit can keep a dismantled container alive (its key-view loop
    /// table, SwiftUI's platform-view host), and before build 104 that kept the whole MapKit engine
    /// alive too: one more per window close/reopen (the ~1 GB climb). A torn-down container drops its
    /// map; late async callers get a detached placeholder that is never put in a window.
    private var ownedMap: MKMapView?
    var map: MKMapView { ownedMap ?? Self.detachedMap }
    private static let detachedMap = MKMapView(frame: .zero)
    private(set) var isTornDown = false
    let radar = RadarLayerView()
    let rangeRings = RangeRingsOverlay()
    let stormOverlay = StormMotionOverlay()
    let alertOverlay = AlertOverlayView()
    let pin = PinView()
    var pinCoordinate: CLLocationCoordinate2D?

    init(interactive: Bool) {
        ownedMap = MKMapView()
        super.init(frame: .zero)
        Self.live += 1
        Self.liveMaps += 1
        // City and state names stay MapKit's, drawn above this overlay (`.aboveRoads`), including over
        // heavy echoes. `.muted` was the dim basemap: it desaturates and darkens the map so an overlay
        // wins, and it still looked dim with the screen at full brightness. `.default` is the normal
        // Apple map. The app forces darkAqua, so a light map sets this view's own appearance to aqua.
        applyMapStyle(.dark)
        // Radar is meaningless at street level (NEXRAD's finest tiles are ~1 km) and MapKit's vector
        // data for dense street-level and continent-wide views is the app's biggest memory cost, so
        // keep the camera between "metro area" and "half a continent".
        map.cameraZoomRange = MKMapView.CameraZoomRange(minCenterCoordinateDistance: RadarZoomLimits.minCameraDistance,
                                                        maxCenterCoordinateDistance: RadarZoomLimits.maxCameraDistance)
        map.isZoomEnabled = interactive
        map.isScrollEnabled = interactive
        map.isRotateEnabled = false
        map.isPitchEnabled = false
        map.showsCompass = false
        map.showsZoomControls = false
        map.showsScale = false
        if interactive {
            // Keep Apple Maps' legal attribution clear of the timeline bar.
            map.additionalSafeAreaInsets = NSEdgeInsets(top: 0, left: 0, bottom: 84, right: 0)
        }
        addSubview(map)
        addSubview(radar) // invisible tile manager; the radar itself is drawn by MapKit
        addSubview(rangeRings)
        addSubview(stormOverlay)
        addSubview(alertOverlay)
        addSubview(pin)
        radar.map = map
        rangeRings.map = map
        stormOverlay.map = map
        alertOverlay.map = map
        if interactive { alertOverlay.attachClickRecognizer(to: map) }
        rangeRings.isHidden = !interactive
        stormOverlay.isHidden = !interactive
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    deinit {
        Self.live -= 1
        if ownedMap != nil { Self.liveMaps -= 1 }
    }

    /// The SwiftUI view went away (window closed, radar hidden): give everything heavy back now rather
    /// than when (if) AppKit lets the container go. Idempotent.
    func teardown() {
        guard !isTornDown, let map = ownedMap else { return }
        isTornDown = true
        map.delegate = nil
        radar.releaseAll()
        alertOverlay.detachClickRecognizer(from: map)
        map.removeOverlays(map.overlays)
        map.removeAnnotations(map.annotations)
        // Break key-view links: AppKit's previous-key-view table holds views strongly.
        for view in [self, map, radar, rangeRings, stormOverlay, alertOverlay, pin] as [NSView] { view.nextKeyView = nil }
        superview?.nextKeyView = nil
        radar.removeFromSuperview()
        map.removeFromSuperview()
        ownedMap = nil
        Self.liveMaps -= 1
    }

    /// Last basemap applied. Nil until the first `applyMapStyle`, which does not restore the camera.
    private var appliedStyle: RadarMapStyle?

    /// Standard (not muted) basemap in dark or light. Restores the camera when the style changes so
    /// MapKit replacing `preferredConfiguration` does not jump the view.
    func applyMapStyle(_ style: RadarMapStyle) {
        guard appliedStyle != style else { return }
        // Copy: MKMapCamera is a reference, and replacing the configuration can move the live one.
        let saved = appliedStyle == nil ? nil : map.camera.copy() as? MKMapCamera
        appliedStyle = style
        rangeRings.applyMapStyle(style)
        alertOverlay.applyMapStyle(style)
        map.appearance = NSAppearance(named: style == .light ? .aqua : .darkAqua)
        let config = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .default)
        config.pointOfInterestFilter = .excludingAll
        map.preferredConfiguration = config
        if let saved { map.camera = saved }
    }

    private(set) var overscan: CGFloat = 0
    /// Moves MapKit's own chrome (legal label) out of the clipped margins. Deferred to the next main-queue
    /// turn: never change AppKit layout inputs inside a SwiftUI update pass. No-op when unchanged.
    func setOverscan(_ value: CGFloat) {
        guard value != overscan else { return }
        overscan = value
        DispatchQueue.main.async { [weak self] in
            guard let self, self.overscan == value else { return }
            self.map.additionalSafeAreaInsets = NSEdgeInsets(top: 0, left: value, bottom: 0, right: value)
            self.radar.horizontalInset = value
            self.radar.updateTiles(allowZoomChange: true)
        }
    }

    /// Visible card is `bounds` inset by `overscan` on each side. SwiftUI `.clipShape` only clips
    /// drawing; without this, the invisible overscan still receives trackpad scroll/zoom and pans
    /// the map while the pointer is over the forecast column.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard overscan > 0 else { return super.hitTest(point) }
        let local = convert(point, from: superview)
        let visible = bounds.insetBy(dx: overscan, dy: 0)
        guard visible.contains(local) else { return nil }
        return super.hitTest(point)
    }

    /// QA EXT1: moving to a display with another backing scale (or a scale change) mid-fade hands the
    /// frame back to MapKit like a resize, so the copies never linger at the old scale.
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        radar.sizeDidChange()
    }

    override func layout() {
        super.layout()
        map.frame = bounds
        let resized = radar.frame.size != bounds.size
        radar.frame = bounds
        if resized { radar.sizeDidChange() }
        rangeRings.frame = bounds
        stormOverlay.frame = bounds
        alertOverlay.frame = bounds
        radar.updateTiles(allowZoomChange: true)
        rangeRings.relayout()
        stormOverlay.relayout()
        alertOverlay.relayout()
        layoutPin()
    }

    func regionChanged(settled: Bool) {
        if settled { radar.updateTiles(allowZoomChange: true) } else { radar.gestureMoved() }
        rangeRings.relayout()
        stormOverlay.relayout()
        alertOverlay.relayout()
        layoutPin()
    }

    private func layoutPin() {
        guard let pinCoordinate, bounds.width > 0 else { pin.isHidden = true; return }
        let point = map.convert(pinCoordinate, toPointTo: self)
        let size = pin.preferredSize
        pin.isHidden = !bounds.insetBy(dx: -size.width, dy: -size.height).contains(point)
        // Bottom dot sits on the coordinate (this view is not flipped: y grows upward).
        let frame = CGRect(x: (point.x - size.width / 2).rounded(), y: (point.y - 4).rounded(),
                           width: size.width, height: size.height)
        if pin.frame != frame { pin.frame = frame }
    }
}
