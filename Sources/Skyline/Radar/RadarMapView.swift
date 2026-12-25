import AppKit
import CoreImage
import MapKit
import QuartzCore
import SwiftUI
import SkylineCore

/// MapKit base map with the radar as a MapKit overlay (build 35), alert outlines and the pin on top.
///
/// Threading/layout rules (the cause of the 70dfb90 crash was breaking them):
/// * Nothing in `updateNSView`, `layout()` or MKMapView delegate callbacks writes observed SwiftUI state
///   synchronously. Tile-load progress is coalesced and delivered on the next main-queue turn, and only
///   when it actually changed.
/// * The map's region/size never goes into SwiftUI state.
/// * Frame changes come straight from `RadarPlayback` to the layer view (CALayer opacity), not through
///   SwiftUI, so playing the loop never re-renders or re-lays-out SwiftUI views around the map.
/// * No NSHostingView inside the map (the pin is plain CALayers), so moving the pin can't invalidate
///   constraints mid-layout.
struct RadarMapView: NSViewRepresentable {
    let playback: RadarPlayback
    var center: Coordinate
    var frames: [RadarFrame]
    /// Applied smoothing (`RadarPlayback.smoothing`), not the live slider thumb. Compact and expanded
    /// maps share it, so one level is one cache key.
    var smoothing: Double
    var maxNativeZoom: Int
    var interactive: Bool
    var spanDegrees: Double
    var opacity: Double
    var pinText: String?
    /// Dark or light basemap. Both radar maps read the same stored choice.
    var mapStyle: RadarMapStyle = .dark
    /// true: shows the playback's current frame (and loads the whole loop while it plays);
    /// false: pinned to the newest frame (only that frame is loaded).
    var followsPlayback: Bool
    /// Only one map at a time reports prefetch progress to the playback.
    var reportsProgress: Bool
    /// NWS alert outlines drawn above the radar (CAShapeLayers, repositioned with the map).
    var alerts: [WeatherAlert] = []
    /// When this changes to an alert with an outline, the map frames that outline.
    var focusedAlertID: String?
    /// Points of the map hidden (clipped) on each side; keeps MapKit's legal label and alert framing
    /// inside the visible part.
    var horizontalOverscan: CGFloat = 0
    /// Click on an alert polygon → open its detail (id). Nil when the map is non-interactive.
    var onAlertSelect: ((String) -> Void)? = nil
    /// Bumped to ask the map to re-centre on `center` (the "center on me" button).
    var recenterToken: Int = 0
    /// Storm-motion arrows (empty when the radar is hidden or outside CONUS).
    var stormCells: [StormCell] = []
    /// Speed unit for storm callouts (mph by default).
    var stormSpeedUnit: SpeedUnit = .mph

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> RadarMapContainer {
        SwiftUIUpdatePass.enter(); defer { SwiftUIUpdatePass.leave() }
        let container = RadarMapContainer(interactive: interactive)
        context.coordinator.container = container
        // Before the first region is set: a style change restores the camera, and this map has no size
        // yet, so restoring one afterwards could undo that region.
        container.applyMapStyle(mapStyle)
        // The new map isn't in a window yet, and its delegate is attached only afterwards, so this first
        // region set fires no delegate callbacks inside the SwiftUI update.
        context.coordinator.recenter(on: center, span: spanDegrees)
        container.map.delegate = context.coordinator
        apply(to: container, coordinator: context.coordinator)
        return container
    }

    func updateNSView(_ container: RadarMapContainer, context: Context) {
        SwiftUIUpdatePass.enter(); defer { SwiftUIUpdatePass.leave() }
        let c = context.coordinator
        // L1: never move the map inside a SwiftUI update (setRegion → delegate callbacks → layer work and
        // a layout pass). Note the new centre now (no double dispatch), move on the next main-queue turn.
        if c.center != center { c.scheduleRecenter(on: center, span: spanDegrees) }
        if recenterToken != c.lastRecenterToken {
            c.lastRecenterToken = recenterToken
            DispatchQueue.main.async { [weak c] in c?.recenter(on: center, span: spanDegrees) }
        }
        apply(to: container, coordinator: c)
    }

    private func apply(to container: RadarMapContainer, coordinator c: Coordinator) {
        container.pin.text = pinText
        container.setOverscan(horizontalOverscan)
        container.alertOverlay.onSelect = interactive ? onAlertSelect : nil
        container.alertOverlay.setAlerts(alerts.map { AlertOverlayView.Shape(alert: $0) }, focused: focusedAlertID)
        container.rangeRings.setCenter(center)
        if interactive {
            container.stormOverlay.setCells(stormCells, location: center, speedUnit: stormSpeedUnit)
        }
        if focusedAlertID != c.lastFocusedAlertID {
            c.lastFocusedAlertID = focusedAlertID
            if let id = focusedAlertID, let alert = alerts.first(where: { $0.id == id }), !alert.polygons.isEmpty {
                // Deferred: never move the map (→ delegate callbacks → layer layout) inside a SwiftUI update.
                let rings = alert.polygons
                DispatchQueue.main.async { [weak c] in c?.frame(rings) }
            }
        }
        container.applyMapStyle(mapStyle)
        let radar = container.radar
        radar.setPin(center)
        radar.setMapStyle(mapStyle)
        radar.connect(playback: playback, follows: followsPlayback, reportsProgress: reportsProgress)
        radar.setSmoothing(smoothing)
        radar.setFrames(frames, maxZ: maxNativeZoom)
        radar.setOpacity(Float(opacity))
        if interactive {
            playback.zoomHandler = { [weak c] factor in c?.zoom(by: factor) }
            playback.debugZoomHandler = { [weak c] factor in c?.zoom(by: factor) }
            playback.debugPanHandler = { [weak c] dx, dy in c?.pan(dx: dx, dy: dy) }
            playback.debugRadarZoom = { [weak radar] in radar?.currentZoom ?? -1 }
            playback.debugRadarStats = { [weak radar] in
                guard let radar else { return (0, 0, 0) }
                return (radar.visibleHolesInShownFrame(), radar.missingRingTiles(), radar.heldTileCount)
            }
        }
    }

    static func dismantleNSView(_ container: RadarMapContainer, coordinator: Coordinator) {
        container.map.delegate = nil
        container.radar.disconnect()
        // Menu-bar only after ⌘Q / close: hand MapKit everything back so its engine (vector tiles,
        // Metal buffers) can go. Without this a closed window's MKMapView stayed alive (F).
        container.teardown()
    }

    @MainActor
    final class Coordinator: NSObject, MKMapViewDelegate {
        weak var container: RadarMapContainer?
        var center: Coordinate?
        var lastFocusedAlertID: String?
        var lastRecenterToken = 0

        /// Zooms the map to fit an alert outline.
        func frame(_ rings: [[Coordinate]]) {
            guard let map = container?.map else { return }
            var rect = MKMapRect.null
            for ring in rings {
                for c in ring {
                    let p = MKMapPoint(CLLocationCoordinate2D(latitude: c.latitude, longitude: c.longitude))
                    rect = rect.union(MKMapRect(x: p.x, y: p.y, width: 0, height: 0))
                }
            }
            guard !rect.isNull else { return }
            let minSide = 60_000.0 // keep some context around tiny storm polygons
            if rect.size.width < minSide { rect = rect.insetBy(dx: -(minSide - rect.size.width) / 2, dy: 0) }
            if rect.size.height < minSide { rect = rect.insetBy(dx: 0, dy: -(minSide - rect.size.height) / 2) }
            let side = 60 + (container?.overscan ?? 0)
            map.setVisibleMapRect(rect, edgePadding: NSEdgeInsets(top: 90, left: side, bottom: 140, right: side), animated: true)
        }

        /// Deferred recenter for `updateNSView`. If the location changes again before it runs, only the
        /// latest centre is applied.
        func scheduleRecenter(on c: Coordinate, span: Double) {
            center = c
            DispatchQueue.main.async { [weak self] in
                guard let self, self.center == c else { return }
                self.recenter(on: c, span: span)
            }
        }

        func recenter(on c: Coordinate, span: Double) {
            guard let container else { return }
            center = c
            let coordinate = CLLocationCoordinate2D(latitude: c.latitude, longitude: c.longitude)
            container.map.setRegion(MKCoordinateRegion(center: coordinate,
                                                       span: MKCoordinateSpan(latitudeDelta: span, longitudeDelta: span * 1.3)),
                                    animated: false)
            container.pinCoordinate = coordinate
            container.needsLayout = true
        }

        /// QA/stress hook: zoom in (factor < 1) or out (> 1) around the current centre.
        func zoom(by factor: Double) {
            guard let map = container?.map else { return }
            var region = map.region
            region.span.latitudeDelta = min(max(region.span.latitudeDelta * factor, RadarZoomLimits.minSpan), RadarZoomLimits.maxSpan)
            region.span.longitudeDelta = min(max(region.span.longitudeDelta * factor, RadarZoomLimits.minSpan * 1.3), RadarZoomLimits.maxSpan * 1.3)
            map.setRegion(region, animated: true)
        }

        /// Measurement hook: move the map by a fraction of the visible size, without animation.
        func pan(dx: Double, dy: Double) {
            guard let map = container?.map else { return }
            var r = map.visibleMapRect
            r.origin.x += r.size.width * dx
            r.origin.y += r.size.height * dy
            map.setVisibleMapRect(r, animated: false)
        }

        func mapViewDidChangeVisibleRegion(_ mapView: MKMapView) {
            // Continuous during gestures: MapKit moves the radar itself; only the pin/alerts follow, and
            // edge loading is coalesced (no pruning, no zoom change).
            container?.regionChanged(settled: false)
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: any MKOverlay) -> MKOverlayRenderer {
            if let container, container.radar.isRadarOverlay(overlay) { return container.radar.makeRenderer(for: overlay) }
            return MKOverlayRenderer(overlay: overlay)
        }

        func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
            container?.regionChanged(settled: true)
        }
    }
}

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

/// NWS alert outlines (severity-coloured stroke + light fill) drawn above the radar. Pure CA:
/// paths are recomputed from the map's current projection on layout / region change.
/// All pointer events pass through (so click-drag still pans the map; overscan hitTest on the
/// container from 743803a is untouched). Clicks inside a polygon use an NSClickGestureRecognizer
/// on the map instead of claiming hits.
final class AlertOverlayView: NSView {
    struct Shape: Equatable {
        let id: String
        let rings: [[Coordinate]]
        private let severity: AlertSeverity

        init(alert: WeatherAlert) {
            id = alert.id
            rings = alert.polygons
            severity = alert.severity
        }

        /// Yellow and white disappear on the light map, so the outlines there are darker.
        func color(on style: RadarMapStyle) -> CGColor {
            let light = style == .light
            return switch severity {
            case .extreme: NSColor.systemRed.cgColor
            case .severe: (light ? NSColor(srgbRed: 0.80, green: 0.36, blue: 0, alpha: 1) : .systemOrange).cgColor
            case .moderate: (light ? NSColor(srgbRed: 0.56, green: 0.40, blue: 0, alpha: 1) : .systemYellow).cgColor
            case .minor, .unknown: (light ? NSColor(srgbRed: 0.25, green: 0.25, blue: 0.28, alpha: 1) : .white).cgColor
            }
        }
        static func == (a: Shape, b: Shape) -> Bool { a.id == b.id && a.rings == b.rings }
    }

    weak var map: MKMapView?
    /// Fired on a click inside a polygon (the alert id).
    var onSelect: ((String) -> Void)?
    private var shapes: [Shape] = []
    private var focused: String?
    private var layers: [String: CAShapeLayer] = [:]
    private var paths: [String: CGPath] = [:]
    private var clickRecognizer: NSClickGestureRecognizer?
    private var mapStyle = RadarMapStyle.dark

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Never claim hits — pans/scrolls reach the map (and the container's overscan gate).
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Install a click recognizer on the map so a tap inside a polygon opens the alert without
    /// swallowing click-drag pans (NSClickGestureRecognizer fails when the pointer moves).
    func detachClickRecognizer(from mapView: MKMapView) {
        if let clickRecognizer { mapView.removeGestureRecognizer(clickRecognizer) }
        clickRecognizer = nil
        onSelect = nil
    }

    func attachClickRecognizer(to mapView: MKMapView) {
        guard clickRecognizer == nil else { return }
        let g = NSClickGestureRecognizer(target: self, action: #selector(handleClick(_:)))
        mapView.addGestureRecognizer(g)
        clickRecognizer = g
    }

    @objc private func handleClick(_ gesture: NSClickGestureRecognizer) {
        guard onSelect != nil, gesture.state == .ended, let mapView = gesture.view else { return }
        let inMap = gesture.location(in: mapView)
        let local = convert(inMap, from: mapView)
        if let id = alertID(at: local) { onSelect?(id) }
    }

    private func alertID(at local: CGPoint) -> String? {
        // Prefer the focused outline, then walk back-to-front through drawn paths.
        if let focused, let path = paths[focused], path.contains(local) { return focused }
        for shape in shapes.reversed() {
            if let path = paths[shape.id], path.contains(local) { return shape.id }
        }
        return nil
    }

    func applyMapStyle(_ style: RadarMapStyle) {
        guard style != mapStyle else { return }
        mapStyle = style
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for shape in shapes { layers[shape.id].map { paint(shape, on: $0) } }
        CATransaction.commit()
    }

    private func paint(_ shape: Shape, on l: CAShapeLayer) {
        let color = shape.color(on: mapStyle)
        l.strokeColor = color
        l.fillColor = color.copy(alpha: shape.id == focused ? 0.22 : 0.10)
    }

    func setAlerts(_ new: [Shape], focused newFocus: String?) {
        let withOutlines = new.filter { !$0.rings.isEmpty }
        guard withOutlines != shapes || newFocus != focused else { return }
        shapes = withOutlines
        focused = newFocus
        let ids = Set(shapes.map(\.id))
        for (id, l) in layers where !ids.contains(id) { l.removeFromSuperlayer(); layers[id] = nil; paths[id] = nil }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for shape in shapes {
            let l = layers[shape.id] ?? {
                let l = CAShapeLayer()
                l.actions = ["path": NSNull(), "lineWidth": NSNull(), "fillColor": NSNull()]
                layer?.addSublayer(l)
                layers[shape.id] = l
                return l
            }()
            let isFocused = shape.id == focused
            paint(shape, on: l)
            l.lineWidth = isFocused ? 3 : 1.6
            l.lineJoin = .round
            l.lineDashPattern = isFocused ? nil : [6, 3]
            l.zPosition = isFocused ? 1 : 0
        }
        CATransaction.commit()
        relayout()
    }

    func relayout() {
        guard let map, bounds.width > 0, !shapes.isEmpty else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for shape in shapes {
            let path = CGMutablePath()
            for ring in shape.rings {
                for (i, c) in ring.enumerated() {
                    let p = map.convert(CLLocationCoordinate2D(latitude: c.latitude, longitude: c.longitude), toPointTo: self)
                    if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
                }
                path.closeSubpath()
            }
            layers[shape.id]?.frame = bounds
            layers[shape.id]?.path = path
            paths[shape.id] = path
        }
        CATransaction.commit()
    }
}

/// 10 / 25 / 50 mile range rings around the forecast pin. Geographic mile spacing projected through
/// the current map region so rings grow/shrink with zoom; never claims hits (pass-through).
final class RangeRingsOverlay: NSView {
    weak var map: MKMapView?
    private var center: Coordinate?
    private var ringLayers: [CAShapeLayer] = []
    private var labels: [CATextLayer] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        for _ in 0..<(RangeRings.sets.map(\.count).max() ?? 3) {
            let l = CAShapeLayer()
            l.fillColor = nil
            l.strokeColor = NSColor.white.withAlphaComponent(0.35).cgColor
            l.lineWidth = 1
            l.lineDashPattern = [4, 4]
            l.actions = ["path": NSNull()]
            layer?.addSublayer(l)
            ringLayers.append(l)
            let t = CATextLayer()
            t.fontSize = 10
            t.foregroundColor = NSColor.white.withAlphaComponent(0.7).cgColor
            t.actions = ["position": NSNull(), "string": NSNull()]
            layer?.addSublayer(t)
            labels.append(t)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private var screenScale: CGFloat {
        window?.screen?.backingScaleFactor ?? 2
    }

    /// White rings and labels vanish on the light map, so they are dark there.
    func applyMapStyle(_ style: RadarMapStyle) {
        let light = style == .light
        let ink: NSColor = light ? .black : .white
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for ring in ringLayers { ring.strokeColor = ink.withAlphaComponent(light ? 0.5 : 0.35).cgColor }
        for label in labels { label.foregroundColor = ink.withAlphaComponent(light ? 0.75 : 0.7).cgColor }
        CATransaction.commit()
    }

    func setCenter(_ c: Coordinate) {
        guard center != c else { return }
        center = c
        relayout()
    }

    func relayout() {
        guard let map, let center, bounds.width > 0 else { return }
        let scale = screenScale
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Points per mile at the pin, measured along the 10-mile east radius.
        let c0 = map.convert(CLLocationCoordinate2D(latitude: center.latitude, longitude: center.longitude), toPointTo: self)
        let e10 = RangeRings.destination(from: center, meters: RangeRings.meters(10), bearingDegrees: 90)
        let p10 = map.convert(CLLocationCoordinate2D(latitude: e10.latitude, longitude: e10.longitude), toPointTo: self)
        let rings = RangeRings.visible(pointsPerMile: hypot(p10.x - c0.x, p10.y - c0.y) / 10,
                                       minDimension: min(bounds.width, bounds.height))
        for i in ringLayers.indices {
            guard i < rings.count else { ringLayers[i].isHidden = true; labels[i].isHidden = true; continue }
            let ring = rings[i]
            // Project a true N-mile ring through the current map zoom (samples → screen path).
            let coords = RangeRings.ring(center: center, miles: ring.miles)
            let path = CGMutablePath()
            for (j, c) in coords.enumerated() {
                let p = map.convert(CLLocationCoordinate2D(latitude: c.latitude, longitude: c.longitude), toPointTo: self)
                if j == 0 { path.move(to: p) } else { path.addLine(to: p) }
            }
            path.closeSubpath()
            ringLayers[i].isHidden = false
            ringLayers[i].frame = bounds
            ringLayers[i].path = path
            // Label on the NE diagonal (72 samples: index 9 = 45°), clear of the east/west axis.
            labels[i].isHidden = !ring.showLabel
            if ring.showLabel, coords.count > 9 {
                let ne = coords[9]
                let p = map.convert(CLLocationCoordinate2D(latitude: ne.latitude, longitude: ne.longitude), toPointTo: self)
                labels[i].contentsScale = scale
                labels[i].string = "\(Int(ring.miles)) mi"
                // CR #8 low: room for "250 mi" at 10 pt (≈ 34 pt) with margin; height matches the 10 pt line.
                labels[i].frame = CGRect(x: p.x + 3, y: p.y + 2, width: 56, height: 14)
            }
        }
        CATransaction.commit()
    }
}

/// Storm-motion arrows: tip at the cell, shaft along DRCT, coloured by intensity. At most three
/// cells; only the nearest gets a callout. Never claims hits.
final class StormMotionOverlay: NSView {
    weak var map: MKMapView?
    private var cells: [StormCell] = []
    private var location: Coordinate?
    private var speedUnit: SpeedUnit = .mph
    private var arrows: [String: (shaft: CAShapeLayer, head: CAShapeLayer, label: CATextLayer)] = [:]

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private var screenScale: CGFloat {
        window?.screen?.backingScaleFactor ?? 2
    }

    func setCells(_ new: [StormCell], location loc: Coordinate, speedUnit unit: SpeedUnit) {
        guard new != cells || loc != location || unit != speedUnit else { return }
        cells = new
        location = loc
        speedUnit = unit
        let ids = Set(new.map(\.id))
        for (id, layers) in arrows where !ids.contains(id) {
            layers.shaft.removeFromSuperlayer()
            layers.head.removeFromSuperlayer()
            layers.label.removeFromSuperlayer()
            arrows[id] = nil
        }
        for cell in new where arrows[cell.id] == nil {
            let shaft = CAShapeLayer()
            shaft.fillColor = nil
            shaft.lineWidth = 2.5
            shaft.lineCap = .round
            shaft.actions = ["path": NSNull(), "strokeColor": NSNull()]
            let head = CAShapeLayer()
            head.strokeColor = nil
            head.actions = ["path": NSNull(), "fillColor": NSNull()]
            let label = CATextLayer()
            label.fontSize = 11
            label.foregroundColor = NSColor.white.cgColor
            label.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
            label.cornerRadius = 4
            label.actions = ["position": NSNull(), "string": NSNull(), "opacity": NSNull()]
            layer?.addSublayer(shaft)
            layer?.addSublayer(head)
            layer?.addSublayer(label)
            arrows[cell.id] = (shaft, head, label)
        }
        relayout()
    }

    func relayout() {
        guard let map, let location, bounds.width > 0 else { return }
        let nearestID = cells.first?.id // `relevant` already sorts nearest-first
        let scale = screenScale
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for cell in cells {
            guard let layers = arrows[cell.id] else { continue }
            let origin = map.convert(CLLocationCoordinate2D(latitude: cell.coordinate.latitude,
                                                            longitude: cell.coordinate.longitude),
                                     toPointTo: self)
            // Arrow length scales gently with speed (12–36 pt) so slow cells stay readable.
            let len = min(36.0, max(14.0, cell.speedKnots))
            let off = StormMotion.arrowTipOffset(directionDegrees: cell.directionDegrees, length: len)
            let tip = CGPoint(x: origin.x + off.dx, y: origin.y + off.dy)
            let rgb = StormMotion.arrowColorRGB(maxDBZ: cell.maxDBZ)
            let color = NSColor(calibratedRed: rgb.r, green: rgb.g, blue: rgb.b, alpha: 1).cgColor
            let shaft = CGMutablePath()
            shaft.move(to: origin)
            shaft.addLine(to: tip)
            layers.shaft.frame = bounds
            layers.shaft.path = shaft
            layers.shaft.strokeColor = color
            // Arrowhead: tip plus two points back along ±25° from the motion bearing.
            let headLen = 8.0
            let leftOff = StormMotion.arrowTipOffset(directionDegrees: cell.directionDegrees - 25, length: headLen)
            let rightOff = StormMotion.arrowTipOffset(directionDegrees: cell.directionDegrees + 25, length: headLen)
            let left = CGPoint(x: tip.x - leftOff.dx, y: tip.y - leftOff.dy)
            let right = CGPoint(x: tip.x - rightOff.dx, y: tip.y - rightOff.dy)
            let head = CGMutablePath()
            head.move(to: tip); head.addLine(to: left); head.addLine(to: right); head.closeSubpath()
            layers.head.frame = bounds
            layers.head.path = head
            layers.head.fillColor = color
            layers.label.contentsScale = scale
            if cell.id == nearestID {
                let text = StormMotion.callout(cell: cell, location: location, speedUnit: speedUnit)
                layers.label.opacity = 1
                layers.label.string = "  \(text)  "
                let width = (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11)]).width + 12
                layers.label.frame = CGRect(x: tip.x + 6, y: tip.y - 8, width: width, height: 18)
            } else {
                layers.label.opacity = 0
                layers.label.string = nil
            }
        }
        CATransaction.commit()
    }
}

/// Temperature bubble marking the forecast location (like Apple Weather's pin), drawn with CALayers.
final class PinView: NSView {
    private let bubble = CALayer()
    private let label = CATextLayer()
    private let dot = CALayer()
    private static let font = NSFont.systemFont(ofSize: 13, weight: .semibold)

    var text: String? {
        didSet { if text != oldValue { relayoutLayers() } }
    }

    private(set) var preferredSize = CGSize(width: 34, height: 36)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        let noActions: [String: any CAAction] = ["bounds": NSNull(), "position": NSNull(), "contents": NSNull(), "string": NSNull()]
        bubble.backgroundColor = NSColor(calibratedRed: 0.13, green: 0.42, blue: 0.95, alpha: 1).cgColor
        bubble.borderColor = NSColor.white.cgColor
        bubble.borderWidth = 2
        bubble.shadowOpacity = 0.35
        bubble.shadowRadius = 3
        bubble.shadowOffset = CGSize(width: 0, height: -1)
        bubble.actions = noActions
        label.font = Self.font
        label.fontSize = 13
        label.foregroundColor = NSColor.white.cgColor
        label.alignmentMode = .center
        label.actions = noActions
        dot.backgroundColor = NSColor.white.cgColor
        dot.cornerRadius = 3.5
        dot.actions = noActions
        layer?.addSublayer(dot)
        layer?.addSublayer(bubble)
        bubble.addSublayer(label)
        relayoutLayers()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        relayoutLayers()
    }

    private var screenScale: CGFloat {
        window?.screen?.backingScaleFactor ?? 2
    }

    private func relayoutLayers() {
        let string = text ?? "•"
        let textWidth = ceil((string as NSString).size(withAttributes: [.font: Self.font]).width)
        let bubbleSize = CGSize(width: max(32, textWidth + 16), height: 26)
        preferredSize = CGSize(width: bubbleSize.width, height: bubbleSize.height + 10)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        label.contentsScale = screenScale
        dot.frame = CGRect(x: bubbleSize.width / 2 - 3.5, y: 0, width: 7, height: 7)
        bubble.frame = CGRect(x: 0, y: 10, width: bubbleSize.width, height: bubbleSize.height)
        bubble.cornerRadius = bubbleSize.height / 2
        label.string = string
        label.frame = CGRect(x: 0, y: (bubbleSize.height - 17) / 2, width: bubbleSize.width, height: 17)
        CATransaction.commit()
    }
}

/// The radar as one world-sized MapKit overlay (build 35) whose renderer paints the shown frame's
/// decoded tiles, so MapKit draws the radar in the same render pass as the base map (no lag or edge pop
/// while panning). The overlay is `.aboveRoads`: rain covers roadways, and Apple's city labels and road
/// shields draw above it. Frame changes are hard cuts in that renderer. Nothing is added above the map.
final class RadarOverlay: NSObject, MKOverlay {
    // Centre of the world rect (review L6); not an annotation and never geocoded.
    let coordinate = MKMapPoint(x: MKMapRect.world.midX, y: MKMapRect.world.midY).coordinate
    let boundingMapRect = MKMapRect.world
    func canReplaceMapContent() -> Bool { false }
}

/// What a renderer draws, swapped atomically from the main thread and read on MapKit's draw threads.
/// Tiles are stored already in draw order (sorted once per change, not per draw call; review M4/L5).
final class RadarDrawState: @unchecked Sendable {
    private let lock = NSLock()
    private var tiles: [(TileKey, CGImage)] = []
    /// True only while a frame is being cleared. The overlay draws nothing in that moment.
    private var hidden = false
    /// Expanded (drawable RGBA) images of the frame on screen; only this frame (plus up to two
    /// expanded ahead off the main thread) is expanded, every other held frame stays packed.
    private var expanded: [TileKey: CGImage] = [:]
    private var frameToken: AnyHashable?
    /// Per committed frame: nearest-neighbour magnification while that tile is enlarged. Under the lock
    /// because `draw` runs on MapKit's threads. Minification stays linear regardless.
    private var rawMagnification = false
    /// Level II sweep or MRMS field for the frame on screen, already painted for the visible map rect.
    /// One image, not a tile pyramid, so a pan cannot mix zooms. Nil while the IEM fallback is showing.
    private var sweepImage: CGImage?
    private var sweepRect: MKMapRect?
    /// The rect and bitmap size `sweepImage` was painted for, to tell when a zoom needs a new one.
    private var sweepRequest: RadarRenderRequest?

    /// Main thread. `token` identifies the frame (generation + index); expansions are reused within it.
    /// `prebuilt`: images already expanded in the background for this frame.
    /// `expandMissing: false` leaves tiles without a prebuilt image out (returned) for the caller to
    /// expand in the background: the off-screen ring around a frame prepared ahead (build 48, M2).
    /// `nearest` is stored with the tiles so a draw can't see one without the other.
    @discardableResult
    func set(_ new: [TileKey: RadarTile], zoom: Int, token: AnyHashable, prebuilt: [TileKey: CGImage]? = nil,
             expandMissing: Bool = true, nearest: Bool? = nil) -> [TileKey: RadarTile] {
        lock.lock()
        let keepSweep = RadarPolicy.keepsScan(tiles: new.count, scanShown: sweepImage != nil, sameFrame: token == frameToken)
        lock.unlock()
        // A late pass over this frame's tiles, which were dropped when its sweep arrived.
        if keepSweep { return [:] }
        if token != frameToken { expanded = prebuilt ?? [:]; frameToken = token }
        else if let prebuilt { expanded.merge(prebuilt) { old, _ in old } }
        expanded = expanded.filter { new[$0.key] != nil }
        var missing: [TileKey: RadarTile] = [:]
        for (key, tile) in new where expanded[key] == nil {
            if expandMissing { expanded[key] = tile.image() } else { missing[key] = tile }
        }
        let ordered = RadarPolicy.drawOrder(Array(expanded.keys), currentZoom: zoom).map { ($0, expanded[$0]!) }
        lock.lock()
        tiles = ordered
        sweepImage = nil
        sweepRect = nil
        sweepRequest = nil
        if let nearest { rawMagnification = nearest }
        lock.unlock()
        return missing
    }
    /// Replaces the tile frame. The image is in map points, so it stays locked while the map moves.
    func setSweep(_ image: CGImage, rect: MKMapRect, request: RadarRenderRequest, token: AnyHashable) {
        expanded = [:]
        frameToken = token
        lock.lock()
        tiles = []
        sweepImage = image
        sweepRect = rect
        sweepRequest = request
        hidden = false
        lock.unlock()
    }
    var token: AnyHashable? { frameToken }
    func clear() {
        expanded = [:]
        frameToken = nil
        lock.lock()
        tiles = []
        sweepImage = nil
        sweepRect = nil
        sweepRequest = nil
        rawMagnification = false
        lock.unlock()
    }
    /// What the renderer draws: the frame on screen, or nothing while hidden behind the crossfade copies.
    func snapshot() -> (tiles: [(TileKey, CGImage)], nearest: Bool, sweep: CGImage?, sweepRect: MKMapRect) {
        lock.lock(); defer { lock.unlock() }
        if hidden { return ([], rawMagnification, nil, .null) }
        return (tiles, rawMagnification, sweepImage, sweepRect ?? .null)
    }
    var isSweep: Bool { lock.lock(); defer { lock.unlock() }; return sweepImage != nil }
    func sweepContains(_ rect: MKMapRect) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let sweepRect else { return false }
        return sweepRect.contains(rect)
    }
    /// True when the picture on screen already covers `request` at about its resolution.
    func sweepCovers(_ request: RadarRenderRequest) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return sweepRequest?.covers(request) == true
    }
    var prefersNearest: Bool { lock.lock(); defer { lock.unlock() }; return rawMagnification }
    func setPrefersNearest(_ value: Bool) { lock.lock(); rawMagnification = value; lock.unlock() }
    /// The frame's tiles even while hidden (for the copies).
    func drawable() -> [(TileKey, CGImage)] { lock.lock(); defer { lock.unlock() }; return tiles }
    var isHidden: Bool { lock.lock(); defer { lock.unlock() }; return hidden }
    func setHidden(_ h: Bool) { lock.lock(); hidden = h; lock.unlock() }
}

final class RadarOverlayRenderer: MKOverlayRenderer {
    let state: RadarDrawState

    init(overlay: RadarOverlay, state: RadarDrawState) {
        self.state = state
        super.init(overlay: overlay)
    }

    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
        let snap = state.snapshot()
        if let image = snap.sweep, snap.sweepRect.intersects(mapRect) {
            let cg = rect(for: snap.sweepRect)
            // Painted at about the screen's resolution. Linear filtering keeps it smooth while a pinch
            // magnifies it, until the settled zoom paints it again.
            context.interpolationQuality = .medium
            context.saveGState()
            context.translateBy(x: cg.minX, y: cg.maxY)
            context.scaleBy(x: 1, y: -1)
            context.draw(image, in: CGRect(origin: .zero, size: cg.size))
            context.restoreGState()
            return
        }
        guard !snap.tiles.isEmpty else { return }
        for (key, image) in snap.tiles {
            let r = TileMath.rect(key)
            let tileRect = MKMapRect(x: r.x, y: r.y, width: r.width, height: r.height)
            guard tileRect.intersects(mapRect) else { continue }
            let cg = rect(for: tileRect)
            // One context quality covers both directions. `.none` only when this tile is magnified, so
            // zooming out (and a higher-zoom placeholder drawn small) stays smooth and doesn't shimmer.
            let transform = context.ctm
            let scale = hypot(transform.a, transform.c)
            let magnified = abs(cg.width * scale) > CGFloat(image.width) + 0.5
            context.interpolationQuality = (snap.nearest && magnified) ? .none : .medium
            context.saveGState()
            // MapKit's context is y-down; CGImage draws y-up.
            context.translateBy(x: cg.minX, y: cg.maxY)
            context.scaleBy(x: 1, y: -1)
            context.draw(image, in: CGRect(origin: .zero, size: cg.size))
            context.restoreGState()
        }
    }
}

/// Radar tile manager: loads and holds each frame's decoded (losslessly packed) tiles and hands frames
/// to the overlay's renderer. Invisible and click-through; it only borrows the container's size.
final class RadarLayerView: NSView {
    nonisolated(unsafe) static var liveTiles = 0
    /// Tiles added since launch (measurement log: a steady loop should stop adding).
    nonisolated(unsafe) static var addedTiles = 0
    weak var map: MKMapView? {
        didSet { attachOverlays() }
    }

    /// Per-frame zoom budget. Playing never lowers the zoom (quality first).
    static let tileBudget = max(40, UserDefaults.standard.object(forKey: "SkylineTileBudget") as? Int ?? 160)

    let overlay = RadarOverlay()
    private let states = [RadarDrawState()]
    private var renderers: [RadarOverlayRenderer?] = [nil]
    /// Frame index (in `active`) on screen; may lag `index` while the target frame is still loading.
    private var shownFrame: Int?
    /// Frame the playback is waiting on, and when that wait started. Nil once that frame is shown.
    private var waitTarget: (token: AnyHashable, since: CFTimeInterval)?
    private var fade = RadarCrossfade(shown: 0)

    /// One prefetched set of frames. A fresh-scan set loads as `pending` (shown frame + next 3 only,
    /// while the old set keeps playing) and is swapped in once its shown frame is complete; the old set
    /// is released at the swap.
    private final class Generation {
        let frames: [RadarFrame]
        var tiles: [[TileKey: RadarTile]]
        var requested: [Set<TileKey>]
        var missing: [Set<TileKey>]
        /// Shown unmasked while their QC mask was unavailable (CR #6.3); re-requested after back-off.
        var provisional: [Set<TileKey>]
        let level2ID = UUID()
        /// Level II sweeps or MRMS fields, by frame.
        var scans = RadarLoopScans()
        var listing: Task<Void, Never>?
        var loads: [Int: Task<Void, Never>] = [:]

        deinit {
            listing?.cancel()
            loads.values.forEach { $0.cancel() }
            RadarLayerView.liveTiles -= tiles.reduce(0) { $0 + $1.count }
        }

        init(frames: [RadarFrame]) {
            self.frames = frames
            tiles = Array(repeating: [:], count: frames.count)
            requested = Array(repeating: [], count: frames.count)
            missing = Array(repeating: [], count: frames.count)
            provisional = Array(repeating: [], count: frames.count)
        }

        /// A Level II sweep or an MRMS field replaces that frame's tiles. The two are never drawn together.
        func hasGrid(_ i: Int) -> Bool { scans[i] != nil }

        func isComplete(_ i: Int, desired: [TileKey]) -> Bool {
            guard tiles.indices.contains(i) else { return true }
            if hasGrid(i) { return true }
            return RadarPolicy.isShowable(have: Set(tiles[i].keys), resolved: missing[i], desired: desired)
        }
    }

    private var active: Generation?
    private var pending: Generation?
    private var maxZ = 7
    private var zoom = 0
    /// Zoom whose edge ring is loading but not drawn yet. 0 when the drawn zoom is the one the camera wants.
    private var pendingZoom = 0
    private var desired: [TileKey] = [] { didSet { desiredSet = Set(desired) } }
    private var desiredSet: Set<TileKey> = []
    private var keep: Set<TileKey> = []
    /// Edge ring of the zoom that is loading but not drawn yet.
    private var proposedKeep: Set<TileKey> = []
    private var index = 0
    private var opacity: Float = Float(RadarOpacity.defaultValue)
    /// Basemap the tiles and sweeps on screen were painted for.
    private var mapStyle = RadarMapStyle.dark
    /// One pass of `request` ignores the failure cache so a style change can repaint tiles that are
    /// still inside a network back-off.
    private var reloadingForMapStyle = false
    /// Level the slider has settled on. `shownSmoothing` is the level of the frame on screen; it lags
    /// while a new local or RainViewer generation is loading so raw pixels aren't blurred in the meantime.
    private var targetSmoothing = RadarSmoothing.defaultValue
    private var shownSmoothing = RadarSmoothing.defaultValue
    private var retryObserver: NSObjectProtocol?

    private weak var playback: RadarPlayback?
    /// The forecast pin. Only for the shadow record of what a scan shows over it (`ShadowRainLogger`): nothing
    /// that is drawn depends on it.
    private var pin: Coordinate?
    private var follows = true
    private var reportsProgress = false
    private var progressScheduled = false
    private var gestureWorkScheduled = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        retryObserver = NotificationCenter.default.addObserver(forName: RadarImageCache.retryNotification, object: nil,
                                                               queue: .main) { [weak self] note in
            let slot = note.userInfo?[RadarImageCache.precipSlotKey] as? Date
            MainActor.assumeIsolated {
                if let slot { self?.precipMaskArrived(slot) }
                self?.retryMissingTiles()
            }
        }
    }

    deinit {
        if let retryObserver { NotificationCenter.default.removeObserver(retryObserver) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private func attachOverlays() {
        guard let map else { return }
        // Above roadways, below city labels and road shields. Roads stay under the rain.
        if !map.overlays.contains(where: { $0 === overlay }) { map.addOverlay(overlay, level: .aboveRoads) }
    }

    func isRadarOverlay(_ overlay: any MKOverlay) -> Bool { overlay === self.overlay }

    /// The map delegate asks for the overlay's renderer.
    func makeRenderer(for overlay: any MKOverlay) -> RadarOverlayRenderer {
        let r = RadarOverlayRenderer(overlay: self.overlay, state: states[0])
        r.alpha = CGFloat(opacity)
        renderers[0] = r
        return r
    }

    private func retryMissingTiles() {
        guard playback?.isVisible == true, RadarImageCache.shared.isOnline else { return }
        var changed = false
        for g in [active, pending].compactMap({ $0 }) {
            for i in g.frames.indices where !g.missing[i].isEmpty {
                let frame = g.frames[i]
                let before = g.missing[i].count
                g.missing[i] = g.missing[i].filter { key in
                    guard let url = frame.url(z: key.z, x: key.x, y: key.y) else { return true }
                    return RadarImageCache.shared.recentlyFailed(url)
                }
                if g.missing[i].count != before { changed = true }
            }
            for i in g.frames.indices where !g.provisional[i].isEmpty {
                let frame = g.frames[i]
                if g.provisional[i].contains(where: { key in
                    frame.url(z: key.z, x: key.x, y: key.y).map { !RadarImageCache.shared.recentlyFailed($0) } ?? false
                }) { changed = true }
            }
        }
        if changed { updateTiles(allowZoomChange: false) }
        if let g = active, let i = shownFrame, g.hasGrid(i) { presentGrid(g, i) }
        loadScansSoon()
    }

    /// What this map fetches and keeps of the loop. A map that doesn't follow the playback shows one frame.
    private var hold: RadarLoopHold { (follows ? playback?.hold : nil) ?? RadarLoopHold() }

    /// Playback started/stopped needing the whole loop. The tile zoom is kept; only the bitmap size
    /// changes while the loop is moving. Once the loop is let go (`RadarLoopHold`), only the frame on
    /// screen stays: its scan, its tiles and its picture.
    func loopHoldChanged() {
        if !hold.keepsPictures {
            let shown = active.flatMap { g in shownFrame.map { paintToken(g, $0) } }
            frameCache.trim(keeping: shown)
            ahead = [:]
            aheadOrder = []
        }
        frameCache.byteBudget = hold.keepsPictures ? RadarPaintBudget.extraBytes : RadarPaintBudget.restFrameBytes
        loadScansSoon()
        updateTiles(allowZoomChange: false)
        // Now, not on the next turn: paused, the progress was that of one frame, and the clock is about to ask.
        reportProgress()
    }

    /// The MRMS snow and hail mask for `slot` arrived. Pictures painted without it are dropped, so the
    /// frame on screen is painted again now (`retryMissingTiles`) and the others on their next pass.
    private func precipMaskArrived(_ slot: Date) {
        precipArrivals[slot, default: 0] += 1
        frameCache.dropPending(precipSlot: slot)
    }

    // MARK: Playback connection

    func connect(playback p: RadarPlayback, follows f: Bool, reportsProgress r: Bool) {
        let isNew = playback !== p || f != follows
        if playback !== p {
            playback?.removeSink(self)
            playback = p
        }
        reportsProgress = r
        follows = f
        if follows { p.addSink(self) } else { p.removeSink(self) }
        let wanted = follows ? p.index : lastIndex
        if wanted != index {
            index = wanted
            showTarget(animated: false)
        }
        if r { scheduleProgressReport() }
        // The big map opened or closed: this map takes the loop over, or lets go of it.
        if isNew { DispatchQueue.main.async { [weak self] in self?.loopHoldChanged() } }
    }

    func disconnect() {
        playback?.removeSink(self)
        playback = nil
        cancelFade()
    }

    /// Teardown (the container is going away): drop every held frame, prepared image and copy now.
    func releaseAll() {
        disconnect()
        dropAhead()
        aheadInFlight = [:]
        active = nil
        pending = nil
        shownFrame = nil
        states.forEach { $0.clear() }
        renderers = [nil]
        map = nil
    }

    private var lastIndex: Int { max(0, ((pending ?? active)?.frames.count ?? 1) - 1) }

    /// Called by RadarPlayback when its frame index changes (timer or scrubber) — never during layout.
    func playbackIndexChanged(_ newIndex: Int, animated: Bool) {
        guard follows, newIndex != index else { return }
        index = newIndex
        if let g = active, !g.hasGrid(shownIndex(g)) {
            request(ringTiles(), in: g, frames: [shownIndex(g)])
            loadScansSoon()
        }
        showTarget(animated: animated)
    }

    /// Repaint when the basemap changes. Level II / MRMS pictures carry the style on the render
    /// request; IEM tiles are dropped and fetched again in the new ramp.
    func setMapStyle(_ style: RadarMapStyle) {
        guard style != mapStyle else { return }
        mapStyle = style
        // A paint for the other basemap is not wanted. Pictures already painted stay in the cache: a
        // request only matches a picture painted for its own style, so switching back is instant.
        paintEpoch.invalidateAll()
        inFlight.removeAll()
        var dropped = false
        for g in [active, pending].compactMap({ $0 }) where dropRidgeTiles(in: g) {
            dropped = true
        }
        if let g = active, let i = shownFrame, g.hasGrid(i) {
            presentGrid(g, i)
        }
        if dropped {
            reloadingForMapStyle = true
            updateTiles(allowZoomChange: false, prune: false)
            reloadingForMapStyle = false
        }
        renderers[0]?.setNeedsDisplay()
    }

    /// Clears IEM tiles (the ones painted with `RadarPalette`). RainViewer and HRRR keep their own colours.
    private func dropRidgeTiles(in g: Generation) -> Bool {
        var dropped = false
        for i in g.tiles.indices {
            guard g.frames[i].urlTemplate.contains("ridge::") else { continue }
            let count = g.tiles[i].count
            guard count > 0 || !g.missing[i].isEmpty || !g.requested[i].isEmpty || !g.provisional[i].isEmpty else { continue }
            Self.liveTiles -= count
            g.tiles[i] = [:]
            g.requested[i] = []
            g.missing[i] = []
            g.provisional[i] = []
            dropped = true
        }
        return dropped
    }

    /// Applied smoothing from playback. URL changes wait for the pending generation (the old frame stays).
    /// A level that doesn't change URLs (composite, HRRR, MRMS, RainViewer between 0 and 0.5) redraws now.
    func setSmoothing(_ q: Double) {
        let quantized = RadarSmoothing.quantize(q)
        guard quantized != targetSmoothing else { return }
        targetSmoothing = quantized
        guard let frames = active?.frames, !frames.isEmpty,
              RadarSmoothing.applying(frames, q: quantized).map(\.id) != frames.map(\.id) else {
            shownSmoothing = quantized
            applyShownFilter()
            return
        }
    }

    private func filterIsRaw(_ frame: RadarFrame) -> Bool {
        RadarSmoothing.displayFilter(q: shownSmoothing, frame: frame, layer: playback?.layer ?? .reflectivity) == .raw
    }

    /// Redraw the frame on screen with this frame's filter.
    private func applyShownFilter() {
        if let g = active, let i = shownFrame, g.frames.indices.contains(i) {
            states[0].setPrefersNearest(filterIsRaw(g.frames[i]))
            if g.hasGrid(i) { presentGrid(g, i) }
        }
        renderers[0]?.setNeedsDisplay()
    }

    func setOpacity(_ value: Float) {
        guard value != opacity else { return }
        opacity = value
        applyAlphas()
    }

    // MARK: Frames

    func setFrames(_ frames: [RadarFrame], maxZ: Int) {
        let ids = frames.map(\.id)
        if ids == (pending ?? active)?.frames.map(\.id), maxZ == self.maxZ { return }
        self.maxZ = maxZ
        let generation = Generation(frames: frames)
        if active == nil || frames.isEmpty || active?.frames.isEmpty == true {
            pending = nil
            dropAhead()
            active = generation
            shownFrame = nil
        } else {
            pending = generation
        }
        index = follows ? min(playback?.index ?? lastIndex, max(0, frames.count - 1)) : lastIndex
        zoom = 0
        updateTiles(allowZoomChange: true)
        showTarget(animated: false)
        findScans(generation)
    }

    /// Looks up the scan file of each frame: Level II for a site, MRMS for the national view. Tiles stay up until a
    /// scan arrives, and stay up if there is none or it can't be read.
    private func findScans(_ g: Generation) {
        let frames = g.frames
        guard !frames.isEmpty else { return }
        g.listing = Task { [weak self, weak g] in
            var files = await Level2FrameLoader.files(for: frames)
            if files.isEmpty { files = await MRMSFrameLoader.files(for: frames) }
            guard !Task.isCancelled, let self, let g else { return }
            g.scans.found(files)
            self.loadScans()
        }
    }

    private var scansScheduled = false
    /// On the next main-queue turn: a scan that is in memory goes up at once, and that must not happen inside a
    /// SwiftUI update.
    private func loadScansSoon() {
        guard !scansScheduled else { return }
        scansScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.scansScheduled = false
            self?.loadScans()
        }
    }

    /// Fetches the scans this map needs, two at a time, and lets go of the ones it doesn't. Paused, that is the frame on
    /// screen; the rest of the loop comes with Play or a scrub.
    private func loadScans() {
        guard playback != nil else { return } // closed since; the loop is another map's now
        let sets = [pending, active].compactMap { $0 } // the refreshed set first: it shows next
        if follows, !hold.keepsScans {
            RadarScanCache.shared.holdLoop([])
        } else if follows, sets.first?.scans.isListed == true {
            RadarScanCache.shared.holdLoop(sets.reduce(into: []) { $0.formUnion($1.scans.names) })
        }
        var found: [(Generation, Int)] = []
        for g in sets {
            let kept = keptScans(g)
            for i in g.scans.release(keeping: kept) { g.loads.removeValue(forKey: i)?.cancel() }
            found += g.scans.adopt(kept, from: .shared).map { (g, $0) }
        }
        var free = RadarLoopScans.atOnce - sets.reduce(0) { $0 + $1.scans.loadingCount }
        for g in sets where free > 0 {
            for (i, file) in g.scans.start(neededFrames(g), slots: free) {
                free -= 1
                g.loads[i] = Task { [weak self, weak g] in
                    let scan = await RadarScanCache.shared.scan(file)
                    guard !Task.isCancelled, let self, let g else { return }
                    g.loads[i] = nil
                    g.scans.arrived(scan, frame: i)
                    if scan != nil { self.gridArrived(g, i) }
                    self.loadScans()
                }
            }
        }
        for (g, i) in found { gridArrived(g, i) }
    }

    /// Every frame while the loop is kept. Otherwise the one wanted, and the one on screen until that shows.
    private func keptScans(_ g: Generation) -> Set<Int> {
        if hold.keepsScans { return Set(g.frames.indices) }
        var kept: Set<Int> = [shownIndex(g)]
        if g === active, let shownFrame { kept.insert(shownFrame) }
        return kept
    }

    func setPin(_ pin: Coordinate) { self.pin = pin }

    /// Measurement only: hands an observed frame's scan to the shadow log, which writes down what it shows over the
    /// pin at most once in 5 minutes. The scan is already decoded, so this asks the network for nothing, and the log
    /// turns away the loop's older frames before doing any work.
    private func notePinEcho(_ g: Generation, _ i: Int) {
        guard let pin, g.frames.indices.contains(i), !g.frames[i].isForecast, let scan = g.scans[i] else { return }
        ShadowRainLogger.shared.radarScanShown(scan, pin: pin)
    }

    /// A scan takes the place of its frame's tiles, and goes up if that frame is the one wanted: on screen as tiles, or
    /// still waiting for them while the frame before it shows.
    private func gridArrived(_ g: Generation, _ i: Int) {
        notePinEcho(g, i)
        let removed = g.tiles[i].count
        g.tiles[i] = [:]
        g.requested[i] = []
        g.missing[i] = []
        g.provisional[i] = []
        Self.liveTiles -= removed
        scheduleProgressReport()
        guard g === active else { return promotePendingIfReady() }
        if shownFrame == i || shownIndex(g) == i { presentGrid(g, i) }
    }

    /// Paints a Level II sweep or MRMS field for the visible map off the main thread, then hard-cuts
    /// to it inside the overlay. Nothing is added above the map. A picture already painted for this
    /// frame and this view is shown at once; the loop does not paint it again.
    private func presentGrid(_ g: Generation, _ i: Int) {
        guard g.hasGrid(i), let request = gridRequest(g, i) else { return }
        states[0].setHidden(false)
        fade.show(i, at: CACurrentMediaTime(), animated: false)
        shownFrame = i
        fade.finish()
        let token = paintToken(g, i)
        if let hit = frameCache.picture(token: token, covering: request) {
            show(hit.picture, request: hit.request, source: pictureSource(g, i), token: Self.token(g, i),
                 generation: g, index: i, cached: true)
            prepareNextGrid(after: i, in: g)
            return
        }
        // The same frame for about the same view is already painting (a resize and the settle after it,
        // or the frame prepared ahead). Its completion shows it.
        if let flying = inFlight[token], flying.covers(request) { return }
        startPaint(g, i, request: request)
    }

    /// Play, pause, or the end of a scrub changed how many pixels the frame on screen should use.
    func playbackMotionChanged() {
        guard follows, let g = active, let i = shownFrame, g.hasGrid(i) else { return }
        presentGrid(g, i)
    }

    private func show(_ picture: RadarGridPicture, request: RadarRenderRequest, source: RadarPictureSource,
                      token: AnyHashable, generation g: Generation, index i: Int, cached: Bool) {
        let kind = source == .mrms ? "source=mrms draw=field" : "source=level2 draw=sweep"
        SkylineLog.radarLevel2("radar level2 site=\(g.scans[i]?.sweep?.site ?? "USCOMP") index=\(i) \(kind) px=\(picture.image.width)x\(picture.image.height) smooth=\(request.smooth) cached=\(cached ? "hit" : "miss")")
        publish(source)
        states[0].setSweep(picture.image, rect: picture.rect, request: request, token: token)
        renderers[0]?.setNeedsDisplay()
    }

    /// While the loop plays, paints the next uncached frame for the same view so the step to it is a
    /// swap. One frame ahead; the cache keeps every frame of this view after the first pass.
    private func prepareNextGrid(after i: Int, in g: Generation) {
        guard playback?.isRunning == true, follows, g.frames.count > 1 else { return }
        let next = (i + 1) % g.frames.count
        guard g.hasGrid(next), let request = gridRequest(g, next) else { return }
        let token = paintToken(g, next)
        if frameCache.picture(token: token, covering: request) != nil { return }
        if let flying = inFlight[token], flying.covers(request) { return }
        startPaint(g, next, request: request)
    }

    /// Starts one paint for `i`. A newer paint of the same frame, or a dropped generation, makes
    /// `wanted` false so a queued paint does not run.
    private func startPaint(_ g: Generation, _ i: Int, request: RadarRenderRequest) {
        let token = paintToken(g, i)
        let epoch = paintEpoch.begin(token)
        inFlight[token] = request
        let job = gridJob(g, i)
        let arrivals = job.precipSlot.map { precipArrivals[$0, default: 0] } ?? 0
        let site = job.site
        let source = job.source
        let epochs = paintEpoch
        Task { [weak self, weak g] in
            let painted = await job.paint(request) { epochs.isLive(token, epoch) }
            DispatchQueue.main.async { [weak self, weak g] in
                guard let self, let g else { return }
                self.finishPaint(painted, token: token, request: request, epoch: epoch, arrivals: arrivals,
                                 generation: g, index: i, site: site, source: source)
            }
        }
    }

    private func finishPaint(_ paint: RadarGridPaint, token: RadarFrameToken, request: RadarRenderRequest,
                             epoch: Int, arrivals: Int, generation g: Generation, index i: Int, site: String,
                             source: RadarPictureSource) {
        guard paintEpoch.isLive(token, epoch) else { return }
        inFlight[token] = nil
        guard let painted = paint.picture else {
            if active === g, shownFrame == i {
                SkylineLog.radarLevel2("radar level2 site=\(site) index=\(i) source=\(source == .mrms ? "mrms" : "level2") draw=failed")
                // This frame has nothing to put up. An older picture of it can stay; another frame's can't.
                if states[0].token != Self.token(g, i) {
                    states[0].clear()
                    renderers[0]?.setNeedsDisplay()
                }
            }
            return
        }
        // The snow and hail mask landed while this was painting without it. Show it for now, but paint
        // the frame once more with the mask instead of keeping this picture.
        let late = paint.pendingPrecip.map { precipArrivals[$0, default: 0] != arrivals } ?? false
        let again = late && precipRepaints.insert(token).inserted
        if !again {
            frameCache.store(painted, token: token, request: request,
                             bytes: painted.image.width * painted.image.height * 4, pendingPrecip: paint.pendingPrecip)
        }
        guard active === g, shownFrame == i else { return }
        show(painted, request: request, source: source, token: Self.token(g, i), generation: g, index: i, cached: false)
        if again { presentGrid(g, i) } else { prepareNextGrid(after: i, in: g) }
    }

    private func pictureSource(_ g: Generation, _ i: Int) -> RadarPictureSource {
        g.scans[i]?.sweep != nil ? .level2 : .mrms
    }

    private func paintToken(_ g: Generation, _ i: Int) -> RadarFrameToken {
        RadarFrameToken(generation: g.level2ID, index: i)
    }

    /// Everything a background paint needs from frame `i`, copied so the paint never touches the view.
    private func gridJob(_ g: Generation, _ i: Int) -> RadarGridJob {
        RadarGridJob(sweep: g.scans[i]?.sweep, field: g.scans[i]?.field, template: g.frames[i].urlTemplate)
    }

    /// The visible map plus a margin, at the bitmap size the zoom calls for. Nil before layout.
    private func gridRequest(_ g: Generation, _ i: Int) -> RadarRenderRequest? {
        guard let map, g.frames.indices.contains(i), bounds.width > 1, bounds.height > 1 else { return nil }
        let visible = visibleRect(map.visibleMapRect)
        let viewWidth = Double(max(bounds.width - 2 * horizontalInset, 1))
        let viewHeight = Double(bounds.height)
        let smooth = !filterIsRaw(g.frames[i])
        let centre = MKMapPoint(x: visible.x + visible.width / 2, y: visible.y + visible.height / 2).coordinate
        let pointMeters = visible.width / viewWidth * RadarRenderRequest.metersPerMapPoint(latitude: centre.latitude)
        // Split into typed steps: the one-line form timed out the macOS type checker.
        let scan = g.scans[i]
        let sweepMeters: Double? = scan?.sweep?.gateSpacingMeters
        var fieldMeters: Double = 1_000
        if let field = scan?.field {
            fieldMeters = field.spec.delta * 111_000 * cos(centre.latitude * .pi / 180)
        }
        let dataMeters = sweepMeters ?? fieldMeters
        let scale = Double(window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2)
        // A moving loop paints at most one pixel per point and under the playback cap. Pausing or
        // finishing a scrub paints the frame on screen at the still-frame scale. Play pressed while
        // the loop is still loading is not moving yet: the frame waiting on screen stays sharp.
        let moving = follows && (playback?.isRunning == true || playback?.isScrubbingRadar == true)
        let ppp = RadarRenderRequest.pixelsPerPoint(dataMeters: dataMeters, pointMeters: pointMeters,
                                                    backingScale: scale, smooth: smooth, playing: moving)
        let cap = moving ? RadarPaintBudget.playbackMaxPixels : RadarPaintBudget.restMaxPixels
        return RadarRenderRequest.padded(visibleX: visible.x, visibleY: visible.y, visibleWidth: visible.width,
                                         visibleHeight: visible.height, viewWidth: viewWidth, viewHeight: viewHeight,
                                         pixelsPerPoint: ppp, maxPixels: cap, smooth: smooth, mapStyle: mapStyle)
    }

    /// A pan that leaves the painted margin, or (once settled) a zoom that changes the resolution the
    /// view needs, paints the picture again. Mid-gesture only the margin is checked, so a pinch does
    /// not paint every step; MapKit scales the current picture until it settles.
    private func refreshSweepCoverage(settled: Bool) {
        guard let g = active, let i = shownFrame, g.hasGrid(i), states[0].isSweep, let map else { return }
        if !settled {
            // One paint at a time while a gesture moves the map; the margin covers the rest of it.
            guard inFlight[paintToken(g, i)] == nil else { return }
            let seen = visibleRect(map.visibleMapRect)
            if !states[0].sweepContains(MKMapRect(x: seen.x, y: seen.y, width: seen.width, height: seen.height)) {
                presentGrid(g, i)
            }
            return
        }
        guard let request = gridRequest(g, i), !states[0].sweepCovers(request) else { return }
        presentGrid(g, i)
    }

    /// Painted frames for this view. A second pass over the loop reuses them.
    private let frameCache = RadarFrameCache<RadarGridPicture>(byteBudget: RadarPaintBudget.restFrameBytes)
    /// Bumped per frame so a replaced paint does not run, and cleared when the generation is dropped.
    private let paintEpoch = RadarPaintEpoch()
    /// Requests whose paint has been queued or is running.
    private var inFlight: [RadarFrameToken: RadarRenderRequest] = [:]
    /// Times each snow and hail mask has arrived, so a paint can tell one landed while it ran.
    private var precipArrivals: [Date: Int] = [:]
    /// Frames already painted again for a mask that landed mid-paint; once each per set of scans.
    private var precipRepaints: Set<RadarFrameToken> = []

    private static func token(_ g: Generation, _ i: Int) -> AnyHashable { AnyHashable([ObjectIdentifier(g).hashValue, i]) }

    private func shownIndex(_ g: Generation) -> Int { min(max(index, 0), max(g.frames.count - 1, 0)) }

    private func shownTileKeys() -> Set<TileKey> {
        guard let g = active, let i = shownFrame, g.tiles.indices.contains(i) else { return [] }
        return Set(g.tiles[i].keys)
    }

    private func shownResolved() -> Set<TileKey> {
        guard let g = active, let i = shownFrame, g.missing.indices.contains(i) else { return [] }
        return g.missing[i]
    }

    // MARK: Showing frames
    // Every frame change is a hard cut in the overlay, paused or playing, so place names stay above
    // the rain and the image stays locked to the map.

    /// Shows the playback's frame once every on-screen tile of it is resolved (or after
    /// `RadarPolicy.incompleteTimeout`); until then the previous frame stays on screen. Frames come
    /// expanded from a background queue. `animated` is ignored: every change is a hard cut.
    private func showTarget(animated: Bool) {
        guard let g = active, !g.frames.isEmpty else {
            cancelFade()
            states[0].clear()
            renderers[0]?.setNeedsDisplay()
            shownFrame = nil
            return
        }
        let target = shownIndex(g)
        if target == shownFrame {
            if g.hasGrid(target), !states[0].isSweep { presentGrid(g, target) }
            waitTarget = nil
            return
        }
        if g.hasGrid(target) {
            presentGrid(g, target)
            waitTarget = nil
            return
        }
        let token0 = Self.token(g, target)
        if waitTarget?.token != token0 { waitTarget = (token0, CACurrentMediaTime()) }
        guard RadarPolicy.shouldShow(complete: g.isComplete(target, desired: desired), nothingShown: shownFrame == nil,
                                     waited: CACurrentMediaTime() - waitTarget!.since) else {
            // Review L2: a tile stuck neither loaded nor missing must not freeze the display while the
            // index moves on. Show the frame anyway after a short wait (its missing tiles fill in).
            let retryAfter = RadarPolicy.incompleteTimeout + 0.05
            DispatchQueue.main.asyncAfter(deadline: .now() + retryAfter) { [weak self] in
                self?.showTargetIfStillWaiting(token0)
            }
            return
        }
        waitTarget = nil
        let token = Self.token(g, target)
        let onScreen = !states[0].drawable().isEmpty
        // Review M1 (build 47): frames are expanded off the main thread. On a miss the current frame
        // stays on screen and the switch happens once the background expansion lands.
        guard let images = takeExpanded(token) ?? (onScreen ? nil : expandNow(g.tiles[target].filter { desiredSet.contains($0.key) })) else {
            expand(g, target) { [weak self] in
                guard let self, let g2 = self.active, g2 === g, self.shownIndex(g2) == target, self.shownFrame != target else { return }
                self.showTarget(animated: animated)
            }
            return
        }
        // Hard cut inside the overlay. A layer above the map would cover place names and drift on a pan.
        _ = animated
        fade.show(target, at: CACurrentMediaTime(), animated: false)
        shownFrame = target
        commit(g, target, token: token, images: images)
        fade.finish()
        expandAhead()
    }

    /// Shows the waited frame again only while `token` is still the one being waited on.
    private func showTargetIfStillWaiting(_ token: AnyHashable) {
        guard waitTarget?.token == token else { return }
        showTarget(animated: true)
    }

    /// Hands a frame to the overlay renderer. One zoom, in map space, so a pan cannot shift it.
    private func commit(_ g: Generation, _ i: Int, token: AnyHashable, images: [TileKey: CGImage]) {
        states[0].setHidden(false)
        let nearest = g.frames.indices.contains(i) && filterIsRaw(g.frames[i])
        let ring = states[0].set(g.tiles[i], zoom: zoom, token: token, prebuilt: images, expandMissing: false, nearest: nearest)
        if !states[0].isSweep {
            if g.frames.indices.contains(i), let site = Level2FrameLoader.siteID(g.frames[i].urlTemplate) {
                let label = NexradStation.station(id: site)?.icao ?? site
                SkylineLog.radarLevel2("radar level2 site=\(label) index=\(i) source=iem draw=tiles")
            }
            publish(playback?.provider == .rainViewer ? .rainViewer : .iem)
        }
        renderers[0]?.setNeedsDisplay()
        expandInBackground(ring, g, i, token: token)
    }

    /// Tiles of the shown frame without an image yet: expanded (PNG decode) on the expand queue, then
    /// drawn, so the main thread never decodes a batch (review M2, build 56).
    private func expandInBackground(_ ring: [TileKey: RadarTile], _ g: Generation, _ i: Int, token: AnyHashable) {
        guard !ring.isEmpty else { return }
        ringWork?.cancel()
        let work = DispatchWorkItem { [weak self, weak g] in
            var images: [TileKey: CGImage] = [:]
            autoreleasepool { for (key, tile) in ring { images[key] = tile.image() } }
            DispatchQueue.main.async {
                guard let self, let g, self.states[0].token == token, g.tiles.indices.contains(i) else { return }
                self.states[0].set(g.tiles[i], zoom: self.zoom, token: token, prebuilt: images, expandMissing: false)
                for key in images.keys {
                    let r = TileMath.rect(key)
                    self.renderers[0]?.setNeedsDisplay(MKMapRect(x: r.x, y: r.y, width: r.width, height: r.height))
                }
            }
        }
        ringWork = work
        Self.expandQueue.async(execute: work)
    }
    private var ringWork: DispatchWorkItem?

    /// A resize or a backing-scale change asks MapKit to redraw, and paints a sweep or field again
    /// at the new size.
    func sizeDidChange() {
        renderers[0]?.setNeedsDisplay()
        paintEpoch.invalidateAll()
        inFlight.removeAll()
        guard let g = active, let i = shownFrame, g.hasGrid(i) else { return }
        presentGrid(g, i)
    }

    private func publish(_ source: RadarPictureSource) {
        guard follows else { return }
        playback?.notePicture(source)
    }

    /// Drops a frame-change in progress. The overlay is already the only thing drawing the radar.
    private func cancelFade() {
        fade.finish()
        if states[0].isHidden {
            states[0].setHidden(false)
            renderers[0]?.setNeedsDisplay()
        }
    }

    // MARK: Expanding frames off the main thread (review M1/M3)

    private static let expandQueue = DispatchQueue(label: "skyline.radar.expand", qos: .userInitiated)
    private var ahead: [AnyHashable: [TileKey: CGImage]] = [:]
    private var aheadOrder: [AnyHashable] = []
    private var aheadInFlight: [AnyHashable: [() -> Void]] = [:]

    private func takeExpanded(_ token: AnyHashable) -> [TileKey: CGImage]? {
        guard let images = ahead.removeValue(forKey: token) else { return nil }
        aheadOrder.removeAll { $0 == token }
        return images
    }

    /// First frame only (nothing on screen to hold): the visible tiles are expanded at once; the pan
    /// ring follows from the background via `commit` (review M2, build 56).
    private func expandNow(_ tiles: [TileKey: RadarTile]) -> [TileKey: CGImage] {
        tiles.compactMapValues { $0.image() }
    }

    /// Expands the next two frames in the background, so a switch only swaps images.
    private func expandAhead() {
        guard let g = active, g.frames.count > 1, let shown = shownFrame else { return }
        for step in 1...min(aheadLimit, g.frames.count - 1) {
            let i = (shown + step) % g.frames.count
            if g.isComplete(i, desired: desired) { expand(g, i, then: nil) }
        }
    }

    private func expand(_ g: Generation, _ i: Int, then done: (() -> Void)?) {
        let token = Self.token(g, i)
        if ahead[token] != nil { done.map { DispatchQueue.main.async(execute: $0) }; return }
        if aheadInFlight[token] != nil { if let done { aheadInFlight[token]!.append(done) }; return }
        aheadInFlight[token] = done.map { [$0] } ?? []
        // The whole frame with its pan ring (review M2: no blank edges after a switch).
        let tiles = g.tiles[i]
        Self.expandQueue.async { [weak self] in
            var images: [TileKey: CGImage] = [:]
            autoreleasepool { for (key, tile) in tiles { images[key] = tile.image() } }
            DispatchQueue.main.async {
                guard let self else { return }
                let callbacks = self.aheadInFlight.removeValue(forKey: token) ?? []
                guard self.active === g else { return }
                // Tiles that arrived while expanding are added on the next show (RadarDrawState.set).
                self.ahead[token] = images
                self.aheadOrder.removeAll { $0 == token }
                self.aheadOrder.append(token)
                // Two prepared frames at most (each ~12-25 MB expanded).
                while self.aheadOrder.count > self.aheadLimit { self.ahead[self.aheadOrder.removeFirst()] = nil }
                callbacks.forEach { $0() }
            }
        }
    }

    /// Frames prepared ahead: 2, or 1 on large windows (full screen on a 1440p/4K display), where each
    /// prepared frame with its ring is 40-80 MB. Memory only: the prepared frame is still ready in time.
    private var aheadLimit: Int { bounds.width * bounds.height > 2_000_000 ? 1 : 2 }

    /// Also drops painted frames and forgets an in-flight paint. The next generation has its own id.
    private func dropAhead() {
        ahead = [:]
        aheadOrder = []
        paintEpoch.invalidateAll()
        inFlight.removeAll()
        frameCache.removeAll()
        precipArrivals.removeAll()
        precipRepaints.removeAll()
    }

    private func applyAlphas() {
        renderers[0]?.alpha = CGFloat(opacity)
    }

    /// The frame on screen gained or lost tiles (loading, pruning, zoom change): redraw it in place.
    private func refreshShown(_ key: TileKey? = nil) {
        guard let g = active, let f = shownFrame, g.tiles.indices.contains(f), !g.hasGrid(f) else { return }
        let token = Self.token(g, f)
        if let key, let image = g.tiles[f][key]?.image() {
            // Only the arriving tile is expanded here; a ring still expanding in the background joins later.
            states[0].set(g.tiles[f], zoom: zoom, token: token, prebuilt: [key: image], expandMissing: false)
        } else {
            let missing = states[0].set(g.tiles[f], zoom: zoom, token: token, prebuilt: [:], expandMissing: false)
            expandInBackground(missing, g, f, token: token)
        }
        if let key {
            let r = TileMath.rect(key)
            renderers[0]?.setNeedsDisplay(MKMapRect(x: r.x, y: r.y, width: r.width, height: r.height))
        } else {
            renderers[0]?.setNeedsDisplay()
        }
    }

    // MARK: Tiles

    var horizontalInset: CGFloat = 0

    private func visibleRect(_ v: MKMapRect) -> MapRectValue {
        let frac = bounds.width > 1 ? min(max(Double(horizontalInset / bounds.width), 0), 0.45) : 0
        let dx = v.size.width * frac
        return MapRectValue(x: v.origin.x + dx, y: v.origin.y, width: v.size.width - 2 * dx, height: v.size.height)
    }

    private func ringTiles() -> [TileKey] {
        guard let map else { return [] }
        return TileMath.tiles(covering: visibleRect(map.visibleMapRect), z: zoom, margin: 1)
    }

    /// Frames a generation needs, in load order (shown, next 3, rest). A fresh-scan generation loading
    /// while the old one plays holds only the shown frame and the next 3 until it is swapped in.
    private func neededFrames(_ g: Generation) -> [Int] { frames(of: g, wholeLoop: hold.fetchesLoop) }

    private func frames(of g: Generation, wholeLoop: Bool) -> [Int] {
        let limit = g === pending && active?.frames.isEmpty == false
        return RadarPolicy.loadOrder(count: g.frames.count, shown: shownIndex(g), holdsLoop: wholeLoop, limitToAhead: limit)
    }

    /// Mid-gesture: MapKit already moves the radar with the map. Edge loading is coalesced to at most
    /// one pass per 150 ms, and nothing is pruned until the gesture settles.
    func gestureMoved() {
        // The overlay is in map points, so it moves with the map. Edge tiles load below; nothing is pruned.
        refreshSweepCoverage(settled: false)
        guard !gestureWorkScheduled else { return }
        gestureWorkScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self else { return }
            self.gestureWorkScheduled = false
            self.updateTiles(allowZoomChange: false, prune: false)
        }
    }

    func updateTiles(allowZoomChange: Bool, prune doPrune: Bool = true) {
        guard let map, bounds.width > 1, bounds.height > 1 else { return }
        let v = map.visibleMapRect
        guard v.size.width > 0 else { return }
        let visible = visibleRect(v)
        let proposed = RadarPolicy.zoom(visible: visible, viewWidth: Double(max(bounds.width - 2 * horizontalInset, 1)), maxZ: maxZ,
                                        perFrameBudget: Self.tileBudget)
        let before = zoom
        let gridShown: Bool = {
            guard let g = active, let i = shownFrame else { return false }
            return g.hasGrid(i)
        }()
        func commitProposed() {
            if self.zoom == 0 { self.zoom = proposed; return }
            guard allowZoomChange, proposed != self.zoom else { return }
            if gridShown { self.zoom = proposed; return }
            let proposedVisible = TileMath.tiles(covering: visible, z: proposed, margin: 0)
            self.zoom = RadarPolicy.commitZoom(shown: self.zoom, proposed: proposed, have: self.shownTileKeys(),
                                               resolved: self.shownResolved(), visible: proposedVisible)
        }
        commitProposed()
        func stageRings() -> (ring: [TileKey], preload: [TileKey]) {
            self.pendingZoom = proposed == self.zoom ? 0 : proposed
            self.desired = TileMath.tiles(covering: visible, z: self.zoom, margin: 0)
            let ring = TileMath.tiles(covering: visible, z: self.zoom, margin: 1)
            let preload = self.pendingZoom == 0 ? [] : TileMath.tiles(covering: visible, z: self.pendingZoom, margin: 1)
            self.keep = Set(ring)
            self.proposedKeep = Set(preload)
            return (ring, preload)
        }
        let staged = stageRings()
        for g in [active, pending].compactMap({ $0 }) {
            // The drawn ring, plus the next zoom's ring so a settled pan can switch without a hole.
            request(staged.ring + staged.preload, in: g, frames: neededFrames(g))
        }
        // Cache hits land during request. Commit once those tiles are actually held, then prune.
        commitProposed()
        _ = stageRings()
        var shownChanged = zoom != before
        if doPrune {
            for g in [active, pending].compactMap({ $0 }) {
                let kept = Set(frames(of: g, wholeLoop: hold.keepsPictures))
                for i in g.frames.indices where prune(g, i, needed: kept.contains(i)) && g === active && i == shownFrame {
                    shownChanged = true
                }
            }
        }
        if shownChanged { refreshShown() }
        refreshSweepCoverage(settled: allowZoomChange)
        promotePendingIfReady()
        if shownFrame != active.map(shownIndex) { showTarget(animated: false) }
        scheduleProgressReport()
    }

    private func request(_ keys: [TileKey], in g: Generation?, frames: [Int]) {
        guard let g else { return }
        for i in frames where g.frames.indices.contains(i) {
            if g.hasGrid(i) { continue }
            let frame = g.frames[i]
            for key in keys where (g.tiles[i][key] == nil || g.provisional[i].contains(key))
                && !g.missing[i].contains(key) && !g.requested[i].contains(key) {
                guard let url = frame.url(z: key.z, x: key.x, y: key.y) else { continue }
                // Only IEM reflectivity tiles are painted per basemap. RainViewer and HRRR tiles look
                // the same on both, so a style change must neither cancel nor ignore their downloads.
                let perStyle = frame.urlTemplate.contains("ridge::")
                let style = perStyle ? mapStyle : .dark
                // A provisional (unmasked) tile stays on screen until its back-off is over.
                if g.tiles[i][key] != nil, RadarImageCache.shared.recentlyFailed(url), !reloadingForMapStyle { continue }
                if let image = RadarImageCache.shared.image(for: url, style: style) {
                    addTile(image, key: key, frame: i, in: g)
                } else if RadarImageCache.shared.recentlyFailed(url), !reloadingForMapStyle {
                    if let unmasked = RadarImageCache.shared.provisionalImage(for: url, style: style) {
                        addTile(unmasked, key: key, frame: i, in: g, provisional: true)
                    } else { g.missing[i].insert(key) }
                } else {
                    g.requested[i].insert(key)
                    RadarImageCache.shared.load(url, style: style, wanted: { [weak self, weak g] in
                        guard let self, !perStyle || self.mapStyle == style, let g, self.active === g || self.pending === g else { return false }
                        let zoomOK = key.z == self.zoom || key.z == self.pendingZoom
                        return zoomOK && !g.hasGrid(i) && self.neededFrames(g).contains(i)
                    }, cancelled: { [weak g] in
                        g?.requested[i].remove(key)
                    }) { [weak self, weak g] image in
                        guard let self, let g else { return }
                        guard !perStyle || self.mapStyle == style else { return }
                        g.requested[i].remove(key)
                        if let image {
                            self.addTile(image, key: key, frame: i, in: g, provisional: RadarImageCache.shared.isProvisional(url))
                        } else if g.tiles[i][key] == nil { g.missing[i].insert(key) }
                        if key.z == self.pendingZoom { self.updateTiles(allowZoomChange: true) }
                        self.promotePendingIfReady()
                        // The playback's frame may have become complete: show it now.
                        if g === self.active, i == self.shownIndex(g), self.shownFrame != i { self.showTarget(animated: false) }
                        self.scheduleProgressReport()
                    }
                }
            }
        }
    }

    private func addTile(_ image: RadarTile, key: TileKey, frame i: Int, in g: Generation, provisional: Bool = false) {
        if g.hasGrid(i) { return }
        let replacing = g.tiles[i][key] != nil
        let acceptedZoom = key.z == zoom || key.z == pendingZoom
        guard (!replacing || g.provisional[i].contains(key)) && acceptedZoom else { return }
        if provisional { g.provisional[i].insert(key) } else { g.provisional[i].remove(key) }
        g.tiles[i][key] = image
        if !replacing { Self.liveTiles += 1 }
        Self.addedTiles += 1
        if g === active, i == shownFrame { refreshShown(key) }
    }

    /// Drops tiles outside the drawn ring and the preloaded next-zoom ring, and frames no longer
    /// needed. Only runs once a gesture settles. Returns whether anything went.
    @discardableResult
    private func prune(_ g: Generation, _ i: Int, needed: Bool) -> Bool {
        // Never empty the frame on screen (or fading in): it stays until its replacement shows.
        let onScreen = g === active && i == shownFrame
        let held = keep.union(proposedKeep)
        var removed = 0
        for key in Array(g.tiles[i].keys) {
            // Keep the drawn ring and the preloaded next-zoom ring. Drop anything else once settled.
            let stale = (!needed && !onScreen) || !held.contains(key)
            if stale { g.tiles[i][key] = nil; g.provisional[i].remove(key); removed += 1 }
        }
        Self.liveTiles -= removed
        g.missing[i] = g.missing[i].filter { $0.z == zoom }
        return removed > 0
    }

    /// Whether a refreshed set can take over the screen: its frame has loaded, and it is a picture. A dry one
    /// counts, so the old rain goes when the rain does.
    private func canTakeOver(_ p: Generation) -> Bool {
        let i = shownIndex(p)
        guard p.frames.indices.contains(i), p.isComplete(i, desired: desired) else { return false }
        let frame = p.frames[i]
        let knownEmpty = !desired.isEmpty && desired.allSatisfy { key in
            frame.url(z: key.z, x: key.x, y: key.y).map { RadarImageCache.shared.isKnownEmpty($0) } ?? false
        }
        return RadarPolicy.hasDrawable(tiles: p.tiles[i].count, grid: p.hasGrid(i), knownEmpty: knownEmpty)
    }

    private func promotePendingIfReady() {
        guard let p = pending, canTakeOver(p) else { return }
        // Swap: the old set is released here, then the new one fills the rest of its loop.
        // A1b: a new scan or newest-frame upgrade bypasses `RadarPlayback.crossfade`. While the
        // loop is playing the swap is a hard cut; when it is not, one fade then the hand-back.
        let wasShowing = shownFrame != nil && !states[0].drawable().isEmpty
        // The new generation was rendered at the level the slider settled on.
        shownSmoothing = targetSmoothing
        active = p
        pending = nil
        dropAhead()
        shownFrame = nil
        showTarget(animated: wasShowing && playback?.isPlaying != true)
        updateTilesSoon()
        loadScansSoon()
    }

    private var updateScheduled = false
    private func updateTilesSoon() {
        guard !updateScheduled else { return }
        updateScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.updateScheduled = false
            self?.updateTiles(allowZoomChange: false)
        }
    }

    private func scheduleProgressReport() {
        guard reportsProgress, !progressScheduled else { return }
        progressScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.progressScheduled = false
            self?.reportProgress()
        }
    }

    private func reportProgress() {
        guard reportsProgress, let playback, let value = currentProgress() else { return }
        playback.reportProgress(value)
    }

    /// Same times and forecast flags: a smoothing change or the newest-scan upgrade. Keep reporting the
    /// playing set so `progress` doesn't drop and the clock doesn't pause (R3-3). A new scan has different
    /// times and still waits on the pending set.
    private func progressGeneration() -> Generation? {
        if let pending, let active, !active.frames.isEmpty,
           pending.frames.count == active.frames.count,
           zip(pending.frames, active.frames).allSatisfy({ $0.time == $1.time && $0.isForecast == $1.isForecast }) {
            return active
        }
        return pending ?? active
    }

    /// Nil when this map has no tile list yet, so it does not overwrite a loop another map already loaded.
    /// A frame with a decoded sweep counts as finished: its tiles were cleared on purpose.
    private func currentProgress() -> Double? {
        guard let g = progressGeneration(), !g.frames.isEmpty, !desired.isEmpty else { return nil }
        let needed = neededFrames(g)
        guard !needed.isEmpty else { return nil }
        var resolved = 0
        for i in needed {
            if g.hasGrid(i) {
                resolved += desired.count
            } else {
                resolved += desired.reduce(0) { $0 + ((g.tiles[i][$1] != nil || g.missing[i].contains($1)) ? 1 : 0) }
            }
        }
        return RadarPolicy.reportedProgress(Double(resolved) / Double(needed.count * desired.count),
                                            oldPictureUp: g === pending && !canTakeOver(g))
    }

    // MARK: Measurement (pan test, memory log)

    /// On-screen tiles of the frame being shown that are neither loaded nor known-missing.
    func visibleHolesInShownFrame() -> Int {
        guard let g = active, let f = shownFrame else { return desired.count }
        return desired.filter { g.tiles[f][$0] == nil && !g.missing[f].contains($0) }.count
    }

    /// Ring tiles not yet loaded, over every needed frame (edge readiness for a pan).
    func missingRingTiles() -> Int {
        guard let g = active else { return 0 }
        return neededFrames(g).reduce(0) { n, i in n + keep.filter { g.tiles[i][$0] == nil && !g.missing[i].contains($0) }.count }
    }

    var currentZoom: Int { zoom }
    var heldTileCount: Int { [active, pending].compactMap { $0 }.reduce(0) { $0 + $1.tiles.reduce(0) { $0 + $1.count } } }
}

/// DEBUG tripwire for the crash rule above (L1): set while SwiftUI runs `makeNSView`/`updateNSView`, and
/// checked by `RadarPlayback`'s observed setters, so a future synchronous state write from inside an
/// update pass fails loudly in debug builds instead of looping in release.
@MainActor
enum SwiftUIUpdatePass {
    private(set) static var depth = 0
    static var isActive: Bool { depth > 0 }
    static func enter() { depth += 1 }
    static func leave() { depth -= 1 }
    static func assertOutside(_ what: @autoclosure () -> String) {
        #if DEBUG
        assert(!isActive, "Observed state (\(what())) written inside a SwiftUI view update")
        #endif
    }
}
