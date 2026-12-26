import AppKit
import MapKit
import QuartzCore
import SkylineCore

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
