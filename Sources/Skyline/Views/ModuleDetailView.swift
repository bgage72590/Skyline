import Charts
import SwiftUI
import SkylineCore

/// Modules that open a detail panel when tapped (as in Apple Weather).
enum DetailModule: String, CaseIterable, Identifiable {
    case conditions, uv, sun, wind, precipitation, feelsLike, humidity, visibility, pressure, airQuality, moon, confidence, accuracy
    var id: String { rawValue }

    var title: String {
        switch self {
        case .conditions: "Conditions"
        case .uv: "UV Index"
        case .sun: "Sun"
        case .wind: "Wind"
        case .precipitation: "Precipitation"
        case .feelsLike: "Feels Like"
        case .humidity: "Humidity"
        case .visibility: "Visibility"
        case .pressure: "Pressure"
        case .airQuality: "Air Quality"
        case .moon: "Moon"
        case .confidence: "Forecast Confidence"
        case .accuracy: "Forecast Accuracy"
        }
    }

    var symbol: String {
        switch self {
        case .conditions: "thermometer.medium"
        case .uv: "sun.max.fill"
        case .sun: "sunrise.fill"
        case .wind: "wind"
        case .precipitation: "drop.fill"
        case .feelsLike: "thermometer.medium"
        case .humidity: "humidity.fill"
        case .visibility: "eye.fill"
        case .pressure: "gauge.with.dots.needle.33percent"
        case .airQuality: "aqi.medium"
        case .moon: "moon.fill"
        case .confidence: "checkmark.seal.fill"
        case .accuracy: "scope"
        }
    }
}

struct ModuleSelection: Identifiable, Equatable {
    var module: DetailModule
    var day: Date?
    var id: String { module.rawValue }
}

private struct ChartPoint: Identifiable {
    let time: Date
    let value: Double
    /// Model spread in display units (temperature charts only): shaded as value ± spread/2.
    var spread: Double? = nil
    var id: Date { time }
}

/// Module detail. Wide windows show it as an inspector column beside the radar (`inspector: true`);
/// narrow windows show it as a sheet-style panel over the forecast.
struct ModuleDetailView: View {
    let report: WeatherReport
    var inspector = false
    @Environment(WeatherStore.self) private var store
    @State private var module: DetailModule
    @State private var day: Date
    @State private var scrub: Date?

    init(report: WeatherReport, selection: ModuleSelection, inspector: Bool = false) {
        self.report = report
        self.inspector = inspector
        _module = State(initialValue: selection.module)
        _day = State(initialValue: selection.day ?? report.upcomingDays().first?.date ?? Date())
    }

    private var units: DisplayUnits { store.units }
    private var tz: TimeZone { report.timeZone }
    /// Today first: a forecast from before midnight still starts with yesterday.
    private var days: [DailyForecast] { report.upcomingDays() }
    private var selectedDay: DailyForecast? { days.first { $0.date == day } ?? days.first }

    var body: some View {
        if inspector {
            ScrollView { panel.padding(.bottom, 8) }
                .scrollIndicators(.automatic)
                .frame(maxHeight: .infinity, alignment: .top)
                .glassPanel(cornerRadius: 16)
        } else {
            // Hugs its content when it fits; scrolls inside the panel when the window is short.
            ViewThatFits(in: .vertical) {
                panel.fixedSize(horizontal: false, vertical: true)
                ScrollView { panel }.scrollIndicators(.automatic)
            }
            .frame(maxWidth: 760)
            .glassPanel()
            .shadow(color: .black.opacity(0.3), radius: 30, y: 10)
        }
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Menu {
                    ForEach(DetailModule.allCases) { m in
                        Button { module = m } label: { Label(m.title, systemImage: m.symbol) }
                    }
                } label: {
                    Label(module.title, systemImage: module.symbol).font(.title3.weight(.semibold))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                Spacer()
                CircleButton(systemImage: inspector ? "sidebar.leading" : "xmark",
                             help: inspector ? "Close inspector (Esc)" : "Close (Esc)") { close() }
                    .keyboardShortcut(.cancelAction)
            }
            if module == .accuracy {
                AccuracyPanel(location: report.location, units: units)
            } else {
            dayStrip
            if let d = selectedDay {
                let now = Date()
                let dateLabel = DailyDateLabel.label(day: d.date, now: now, timeZone: tz)
                VStack(alignment: .leading, spacing: 2) {
                    selectedDayCaption(dateLabel)
                    headline(d, isToday: DailyDateLabel.isToday(day: d.date, now: now, timeZone: tz))
                }
                if module == .confidence {
                    confidenceTable(d)
                    confidenceChanges
                } else if module == .sun {
                    sunBody(d)
                } else if module == .moon {
                    moonBody(d)
                } else if module == .airQuality {
                    airBody(d)
                } else {
                    chart(d)
                }
                if !summary(d).isEmpty {
                    Text(summary(d))
                        .font(.callout)
                        .foregroundStyle(.white)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
            }
        }
        .padding(inspector ? 16 : 20)
        .foregroundStyle(.white)
    }

    private func close() {
        withAnimation(.spring(response: 0.38, dampingFraction: 0.9)) { store.activeModule = nil }
    }

    // MARK: Pieces

    private var dayStrip: some View {
        let now = Date()
        let shown = selectedDay?.date
        return HStack(spacing: 0) {
            ForEach(days) { d in
                let selected = d.date == shown
                let spoken = DailyDateLabel.label(day: d.date, now: now, timeZone: tz).accessibility
                Button {
                    day = d.date
                    scrub = nil
                } label: {
                    VStack(spacing: 4) {
                        Text(String(Fmt.weekday(d.date, tz).prefix(1))).font(.caption2.weight(.semibold)).opacity(0.7)
                        Text(Fmt.string(d.date, template: "d", timeZone: tz))
                            .font(.callout.weight(.semibold))
                            .frame(width: 30, height: 30)
                            .background(selected ? Color.white : Color.clear, in: Circle())
                            .foregroundStyle(selected ? Color.black : Color.white)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(spoken)
                .accessibilityAddTraits(.isButton)
            }
        }
    }

    private func selectedDayCaption(_ label: DailyDateLabel) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(label.weekdayTitle)
                .font(.title3.weight(.semibold))
            Text(label.dateLine)
                .font(.caption)
                .foregroundStyle(Glass.secondaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label.accessibility)
    }

    @ViewBuilder
    private func headline(_ d: DailyForecast, isToday: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            switch module {
            case .conditions, .feelsLike:
                Text(units.temperatureString(isToday ? (module == .conditions ? report.current.temperature : report.current.apparentTemperature) : d.high, withUnit: true))
                    .font(.system(size: 40, weight: .medium))
                    .lineLimit(1).minimumScaleFactor(0.7)
                WeatherSymbol(condition: d.condition, isDay: true, size: 26)
                Text("H:\(units.temperatureString(d.high, withUnit: true))  L:\(units.temperatureString(d.low, withUnit: true))")
                    .font(.title3).opacity(0.85)
                    .lineLimit(1).minimumScaleFactor(0.7)
            case .uv:
                readout(.uv(d.uvIndexMax))
            case .wind:
                readout(.wind(on: d, units: units))
            case .precipitation:
                readout(.precipitation(on: d, units: units))
            case .humidity:
                readout(.humidity(on: d, in: report))
            case .visibility:
                Text(units.visibilityString(d.hours(from: report.hourly, timeZone: tz).compactMap(\.visibility).min()))
                    .font(.system(size: 40, weight: .medium))
                Text("Lowest").font(.title3).opacity(0.85)
            case .pressure:
                readout(.pressure(on: d, in: report, now: Date(), units: units))
            case .sun:
                sunHeadline(d)
            case .moon:
                moonHeadline(d)
            case .airQuality:
                airHeadline(d)
            case .accuracy:
                EmptyView()
            case .confidence:
                let a = ForecastConfidence.assess(day: d, modelSeries: report.modelSeries, timeZone: tz, now: Date())
                Text(a.levelName).font(.system(size: 40, weight: .medium))
                if let text = ForecastConfidence.detailText(a, delta: { units.temperatureDelta($0) }) {
                    Text(text).font(.title3).opacity(0.85)
                }
            }
        }
    }

    @ViewBuilder
    private func readout(_ r: DetailReadout) -> some View {
        Text(r.value).font(.system(size: 40, weight: .medium))
        Text(r.detail).font(.title3).opacity(0.85)
    }

    private func points(_ d: DailyForecast) -> [ChartPoint] {
        d.hours(from: report.hourly, timeZone: tz).compactMap { h in
            let v: Double?
            switch module {
            // Today's hours that have passed show what the city's station measured, where it reported.
            case .conditions: v = units.temperature(report.observedTemperature(at: h.time) ?? h.temperature)
            case .feelsLike: v = h.apparentTemperature.map(units.temperature)
            case .uv: v = h.uvIndex
            case .wind: v = h.windSpeed.map(units.speed)
            case .precipitation: v = h.precipitationProbability
            case .humidity: v = h.humidity
            case .visibility: v = h.visibility.map(units.distance)
            case .pressure: v = h.pressure.map { units.pressure($0) }
            case .sun, .moon, .airQuality, .confidence, .accuracy: v = nil
            }
            // A measured hour has no spread between models.
            let measured = module == .conditions && report.observedTemperature(at: h.time) != nil
            let spread = (module == .conditions && !measured) ? h.temperatureSpread.map(units.temperatureDelta) : nil
            return v.map { ChartPoint(time: h.time, value: $0, spread: spread) }
        }
    }

    /// Y range from this day's own data (with a minimum span, so a steady day reads as gentle, not
    /// flat on a fixed 0–100 scale and not noise blown up to full height).
    private func domain(_ pts: [ChartPoint]) -> ClosedRange<Double> {
        if module == .precipitation || module == .humidity { return 0...100 }
        let lows = pts.map { $0.value - ($0.spread ?? 0) / 2 }
        let highs = pts.map { $0.value + ($0.spread ?? 0) / 2 }
        var lo = lows.min() ?? 0, hi = highs.max() ?? 1
        let minSpan: Double = switch module {
        case .conditions, .feelsLike: 8
        case .uv: 4
        case .pressure: units.pressureStep
        case .sun, .moon, .airQuality: 4
        default: 4
        }
        if hi - lo < minSpan { let mid = (hi + lo) / 2; lo = mid - minSpan / 2; hi = mid + minSpan / 2 }
        let pad = (hi - lo) * 0.18
        if module == .uv || module == .wind || module == .visibility { return max(0, lo - pad)...(hi + pad * 1.6) }
        return (lo - pad)...(hi + pad * 1.6) // extra headroom for the scrubber callout
    }

    private func valueText(_ v: Double) -> String {
        switch module {
        case .conditions, .feelsLike: "\(Int(v.rounded()))°"
        case .uv: "\(Int(v.rounded())) \(UVScale.category(v))"
        case .wind: "\(Int(v.rounded())) \(units.speedUnit)"
        case .precipitation: "\(Int(v.rounded()))% chance"
        case .humidity: "\(Int(v.rounded()))%"
        case .visibility: String(format: "%.1f", v)
        case .pressure: units.pressure == .inHg ? String(format: "%.2f inHg", v) : "\(Int(v.rounded())) hPa"
        case .sun, .moon, .airQuality, .confidence, .accuracy: ""
        }
    }

    /// " · observed" for an hour the station measured, " · past" for any other hour behind the clock.
    private func pastLabel(_ time: Date, now: Date) -> String {
        if module == .conditions, report.observedTemperature(at: time) != nil { return " · observed" }
        return time < now ? " · past" : ""
    }

    @ViewBuilder
    private func chart(_ d: DailyForecast) -> some View {
        let pts = points(d)
        let domain = domain(pts)
        let now = report.current.time
        let isToday = DailyDateLabel.isToday(day: d.date, now: Date(), timeZone: tz)
        // Past hours dotted, forecast solid; the forecast series starts at the last past point so they join.
        let past = pts.filter { $0.time <= now }
        let future = pts.filter { $0.time >= (past.last?.time ?? .distantPast) }
        let selected = scrub.flatMap { s in pts.first { $0.time == s } }
        if pts.isEmpty {
            Text("No hourly data for this day.").frame(maxWidth: .infinity, minHeight: 240)
        } else {
            Chart {
                if module == .precipitation {
                    ForEach(pts) { p in
                        BarMark(x: .value("Hour", p.time, unit: .hour), y: .value(module.title, p.value))
                            .foregroundStyle(Color(red: 0.4, green: 0.75, blue: 1.0).opacity(p.time < now ? 0.55 : 1))
                    }
                } else {
                    ForEach(pts) { p in
                        if let spread = p.spread, spread > 0 {
                            AreaMark(x: .value("Hour", p.time),
                                     yStart: .value("Low", p.value - spread / 2),
                                     yEnd: .value("High", p.value + spread / 2),
                                     series: .value("Layer", "Model spread"))
                                .interpolationMethod(.catmullRom)
                                .foregroundStyle(.white.opacity(0.16))
                        }
                    }
                    ForEach(pts) { p in
                        AreaMark(x: .value("Hour", p.time), yStart: .value("Base", domain.lowerBound),
                                 yEnd: .value(module.title, p.value), series: .value("Layer", "Fill"))
                            .interpolationMethod(.catmullRom)
                            .foregroundStyle(LinearGradient(colors: [lineColors.last!.opacity(0.28), .clear],
                                                            startPoint: .top, endPoint: .bottom))
                    }
                    ForEach(past) { p in
                        LineMark(x: .value("Hour", p.time), y: .value(module.title, p.value), series: .value("Part", "Past"))
                            .interpolationMethod(.catmullRom)
                            .lineStyle(StrokeStyle(lineWidth: 3, lineCap: .round, dash: [0.5, 6]))
                            .foregroundStyle(.white.opacity(0.75))
                    }
                    ForEach(future) { p in
                        LineMark(x: .value("Hour", p.time), y: .value(module.title, p.value), series: .value("Part", "Forecast"))
                            .interpolationMethod(.catmullRom)
                            .lineStyle(StrokeStyle(lineWidth: 3, lineCap: .round))
                            .foregroundStyle(LinearGradient(colors: lineColors, startPoint: .bottom, endPoint: .top))
                    }
                }
                if isToday && selected == nil {
                    RuleMark(x: .value("Now", now))
                        .foregroundStyle(.white.opacity(0.5))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }
                if let selected {
                    RuleMark(x: .value("Selected", selected.time))
                        .foregroundStyle(.white.opacity(0.8))
                        .lineStyle(StrokeStyle(lineWidth: 1))
                        .annotation(position: .top, spacing: 2,
                                    overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                            ScrubCallout(title: Fmt.time(selected.time, tz) + pastLabel(selected.time, now: now),
                                         value: valueText(selected.value) + (selected.spread.map { $0 >= 1 ? " ±\(Int(($0 / 2).rounded()))°" : "" } ?? ""))
                        }
                    if module != .precipitation {
                        PointMark(x: .value("Selected", selected.time), y: .value(module.title, selected.value))
                            .symbolSize(70)
                            .foregroundStyle(.white)
                    }
                }
            }
            .chartYScale(domain: domain)
            .chartXScale(domain: (pts.first!.time)...(pts.last!.time))
            .chartXAxis {
                AxisMarks(values: .stride(by: .hour, count: 6)) { v in
                    AxisGridLine().foregroundStyle(.white.opacity(0.15))
                    // Fmt honours the 12/24-hour setting (Charts' own format follows only the system).
                    AxisValueLabel { if let d = v.as(Date.self) { Text(Fmt.hour(d, tz)) } }
                        .foregroundStyle(Glass.secondaryText)
                }
            }
            .chartYAxis {
                AxisMarks(position: .trailing) { _ in
                    AxisGridLine().foregroundStyle(.white.opacity(0.15))
                    AxisValueLabel().foregroundStyle(Glass.secondaryText)
                }
            }
            .chartScrubber(times: pts.map(\.time), selection: $scrub)
            .environment(\.timeZone, tz)
            .frame(height: inspector ? 230 : 260)
            if module == .conditions, isToday, report.observedHourlyTemperatures?.isEmpty == false {
                let station = report.observedTemperatureStation ?? "the official station"
                Label("Hours so far today: measured at \(station).", systemImage: "thermometer")
                    .font(.caption).foregroundStyle(Glass.secondaryText)
            }
            if module == .conditions, pts.contains(where: { ($0.spread ?? 0) > 0 }) {
                Label("Shaded band: spread between forecast models. Wider = less certain.", systemImage: "square.fill")
                    .font(.caption).foregroundStyle(Glass.secondaryText)
            }
        }
    }

    private var lineColors: [Color] {
        switch module {
        case .conditions, .feelsLike: [Color(red: 0.3, green: 0.8, blue: 0.9), .yellow, .orange]
        case .uv: [.green, .yellow, .orange, .red]
        case .wind: [Color(red: 0.6, green: 0.9, blue: 1.0), .white]
        case .humidity: [Color(red: 0.4, green: 0.7, blue: 1.0), Color(red: 0.6, green: 0.85, blue: 1.0)]
        case .sun: [.yellow, .orange]
        case .moon, .airQuality: [.white.opacity(0.7), .white]
        default: [.white.opacity(0.7), .white]
        }
    }

    /// Build 35 (weighting-check.md fix 1, labels only, no change to the math): each source's weight is
    /// shown per field with its share of that field's blend, "–" where it has no value (e.g. NWS without
    /// a low), and a merged NOAA row of identical values is labelled as the one vote it is.
    private func confidenceTable(_ d: DailyForecast) -> some View {
        let highTotal = d.sources.filter { $0.high != nil }.reduce(0) { $0 + $1.weight }
        let lowTotal = d.sources.filter { $0.low != nil }.reduce(0) { $0 + $1.weight }
        func share(_ w: Double, _ value: Double?, _ total: Double, _ fieldShare: Double?) -> String {
            guard value != nil else { return "–" }          // no value from this source
            guard w > 0 else { return "0× · not counted" }    // a value that carries no weight
            // Review L3: the blend's own per-field dedupe (a NOAA row equal to another on this field only).
            if let fieldShare {
                return fieldShare > 0 ? String(format: "%.1f× · %.0f%%", w, 100 * fieldShare) : "same as NOAA vote · 0%"
            }
            return total > 0 ? String(format: "%.1f× · %.0f%%", w, 100 * w / total) : String(format: "%.1f×", w)
        }
        func cell(_ value: String, _ weight: String) -> some View {
            VStack(alignment: .trailing, spacing: 1) {
                Text(value).lineLimit(1).minimumScaleFactor(0.75)
                Text(weight).font(.caption.monospacedDigit()).opacity(0.65)
            }
            .frame(width: 92, alignment: .trailing)
        }
        return VStack(spacing: 0) {
            HStack {
                Text("Source").frame(maxWidth: .infinity, alignment: .leading)
                Text("High · weight").frame(width: 92, alignment: .trailing)
                Text("Low · weight").frame(width: 92, alignment: .trailing)
            }
            .font(.caption.weight(.semibold)).opacity(0.7).padding(.vertical, 6)
            ForEach(d.sources) { s in
                Divider().overlay(Color.white.opacity(0.2))
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(s.name)
                        if s.name.contains(" = ") {
                            Text("Identical forecasts · 1 vote").font(.caption).opacity(0.65)
                        } else if s.high != nil, s.low == nil {
                            Text("High only (no NWS low for this day)").font(.caption).opacity(0.65)
                        } else if s.high == nil, s.low != nil {
                            Text("Low only").font(.caption).opacity(0.65)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    cell(units.temperatureString(s.high, withUnit: true), share(s.weight, s.high, highTotal, s.highShare))
                    cell(units.temperatureString(s.low, withUnit: true), share(s.weight, s.low, lowTotal, s.lowShare))
                }
                .font(.callout.monospacedDigit())
                .padding(.vertical, 7)
            }
            Divider().overlay(Color.white.opacity(0.2))
            HStack {
                Text("Skyline blend").font(.callout.weight(.semibold)).frame(maxWidth: .infinity, alignment: .leading)
                Text(units.temperatureString(d.high, withUnit: true)).lineLimit(1).minimumScaleFactor(0.75)
                    .frame(width: 92, alignment: .trailing)
                Text(units.temperatureString(d.low, withUnit: true)).lineLimit(1).minimumScaleFactor(0.75)
                    .frame(width: 92, alignment: .trailing)
            }
            .font(.callout.weight(.semibold).monospacedDigit())
            .padding(.vertical, 7)
        }
        .padding(.horizontal, 12)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func summary(_ d: DailyForecast) -> String {
        switch module {
        case .conditions:
            let spoken = WinterDisplay.conditionLabel(weatherCode: d.weatherCode, winter: d.winter,
                                                      analysed: d.winterAnalysed == true) ?? d.condition.description
            return d.summary ?? "\(spoken). High \(units.temperatureString(d.high, withUnit: true)), low \(units.temperatureString(d.low, withUnit: true))."
        case .uv:
            return DetailReadout.uvSentence(d)
        case .wind:
            return DetailReadout.windSentence(d, units: units)
        case .precipitation:
            return DetailReadout.precipitationSentence(d, units: units)
        case .feelsLike:
            return "Feels-like temperature combines air temperature, humidity and wind."
        case .humidity:
            return "Relative humidity through the day. A dew point above 65°F (18°C) feels muggy."
        case .visibility:
            return "Visibility through the day. Below 1 mi (1.6 km) usually means fog or heavy precipitation."
        case .pressure:
            return "Falling pressure often signals unsettled weather; rising pressure, clearing."
        case .sun:
            let rise = d.sunrise.map { Fmt.time($0, tz) }
            let set = d.sunset.map { Fmt.time($0, tz) }
            switch (rise, set) {
            case let (r?, s?): return "Sunrise \(r), sunset \(s)."
            case let (r?, nil): return "Sunrise \(r). No sunset."
            case let (nil, s?): return "Sunset \(s). No sunrise."
            case (nil, nil): return "No sunrise or sunset this day."
            }
        case .moon:
            let moon = moonPhase(on: d)
            let lit = Int((moon.illumination * 100).rounded())
            return "\(moon.name). Illumination \(lit)%."
        case .airQuality:
            guard report.airQuality != nil, !aqiPoints(d).isEmpty else { return "" }
            return "US AQI through the day. 50 or below is good. 101–150 is unhealthy for sensitive groups."
        case .accuracy:
            return ""
        case .confidence:
            return "Skyline weights each source by its typical skill: HRRR dominates the first 18 hours in the US, the NWS official forecast and ECMWF carry the most weight after that. When sources disagree, confidence drops."
        }
    }

    // MARK: Sun, moon, air quality (no hourly series on the forecast)

    /// Change lines already shown on the Outlook card. Display only; the comparison stays in `ForecastInsight`.
    @ViewBuilder
    private var confidenceChanges: some View {
        let lines = InsightFormat.changes(report, units: units)
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Since the earlier forecast")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Glass.secondaryText)
                ForEach(lines, id: \.self) { note in
                    Label {
                        Text(note).font(.callout).fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: note.contains(" up ") ? "arrow.up.right" : "arrow.down.right")
                    }
                }
            }
        }
    }

    private func sunHeadline(_ d: DailyForecast) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            labeledTime(d.sunrise, caption: "Sunrise")
            labeledTime(d.sunset, caption: "Sunset")
            if let length = daylightLength(d) {
                Text(length).font(.title3).opacity(0.85)
            }
        }
    }

    private func labeledTime(_ time: Date?, caption: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(time.map { Fmt.time($0, tz) } ?? "--")
                .font(.system(size: 32, weight: .medium))
                .lineLimit(1).minimumScaleFactor(0.6)
            Text(caption).font(.callout).opacity(0.85)
        }
    }

    /// Hours and minutes between rise and set. Nil when either instant is missing or the interval is not positive.
    private func daylightLength(_ d: DailyForecast) -> String? {
        guard let rise = d.sunrise, let set = d.sunset, set > rise else { return nil }
        let minutes = Int((set.timeIntervalSince(rise) / 60).rounded())
        return "\(minutes / 60)h \(minutes % 60)m"
    }

    @ViewBuilder
    private func sunBody(_ d: DailyForecast) -> some View {
        let now = Date()
        let isToday = DailyDateLabel.isToday(day: d.date, now: now, timeZone: tz)
        let progress: Double? = {
            guard isToday, let rise = d.sunrise, let set = d.sunset, set > rise else { return nil }
            guard now > rise, now < set else { return nil }
            return now.timeIntervalSince(rise) / set.timeIntervalSince(rise)
        }()
        SunCurve(progress: progress)
            .frame(height: inspector ? 120 : 140)
            .accessibilityLabel("Sun path")
    }

    private func moonHeadline(_ d: DailyForecast) -> some View {
        let moon = moonPhase(on: d)
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(moon.name)
                .font(.system(size: 34, weight: .medium))
                .lineLimit(1).minimumScaleFactor(0.6)
            Text("\(Int((moon.illumination * 100).rounded()))%")
                .font(.title3).opacity(0.85)
        }
    }

    /// Phase at local noon of the selected civil day. The tile keeps `MoonPhase(date: report.current.time)`.
    private func moonPhase(on d: DailyForecast) -> MoonPhase {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let start = cal.startOfDay(for: d.date)
        let noon = cal.date(byAdding: .hour, value: 12, to: start) ?? d.date
        return MoonPhase(date: noon)
    }

    @ViewBuilder
    private func moonBody(_ d: DailyForecast) -> some View {
        let moon = moonPhase(on: d)
        HStack(alignment: .center, spacing: 16) {
            Image(systemName: moon.symbolName)
                .font(.system(size: 72, weight: .thin))
                .symbolRenderingMode(.hierarchical)
                .accessibilityHidden(true)
            Text(moon.daysUntilFull < 0.5 ? "Full moon tonight" : "Full moon in \(Int(moon.daysUntilFull.rounded())) days")
                .font(.title3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: 100, alignment: .leading)
    }

    private func airHeadline(_ d: DailyForecast) -> some View {
        let isToday = DailyDateLabel.isToday(day: d.date, now: Date(), timeZone: tz)
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            if let aq = report.airQuality, isToday {
                Text("\(aq.usAQI)").font(.system(size: 40, weight: .medium))
                Text(aq.category).font(.title3).opacity(0.85).lineLimit(1).minimumScaleFactor(0.6)
                Text("Now").font(.title3).opacity(0.85)
            } else if let peak = aqiPoints(d).max(by: { $0.value < $1.value }) {
                Text("\(Int(peak.value.rounded()))").font(.system(size: 40, weight: .medium))
                Text(AirQuality.category(Int(peak.value.rounded())))
                    .font(.title3).opacity(0.85).lineLimit(1).minimumScaleFactor(0.6)
                Text("Peak").font(.title3).opacity(0.85)
            } else {
                Text("--").font(.system(size: 40, weight: .medium))
                Text(report.airQuality == nil ? "Unavailable" : "No hourly data")
                    .font(.title3).opacity(0.85)
            }
        }
    }

    private func aqiPoints(_ d: DailyForecast) -> [HourlyValue] {
        guard let hourly = report.airQuality?.hourly else { return [] }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        return hourly.filter { cal.isDate($0.time, inSameDayAs: d.date) }
    }

    @ViewBuilder
    private func airBody(_ d: DailyForecast) -> some View {
        if report.airQuality == nil {
            Text("Air quality isn’t available for this place.")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            let pts = aqiPoints(d)
            let isToday = DailyDateLabel.isToday(day: d.date, now: Date(), timeZone: tz)
            if isToday, let line = nowPollutants {
                Text(line).font(.callout).foregroundStyle(Glass.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if pts.isEmpty {
                Text("No hourly air quality for this day.")
                    .font(.callout)
                    .frame(maxWidth: .infinity, minHeight: 80, alignment: .leading)
            } else {
                airChart(pts)
                if let peak = pts.max(by: { $0.value < $1.value }) {
                    Text("Peak \(Int(peak.value.rounded())) (\(AirQuality.category(Int(peak.value.rounded())))) at \(Fmt.hour(peak.time, tz))")
                        .font(.caption).foregroundStyle(Glass.secondaryText)
                }
            }
        }
    }

    private var nowPollutants: String? {
        guard let aq = report.airQuality else { return nil }
        var parts: [String] = []
        if let pm = aq.pm25 { parts.append("PM2.5 \(Int(pm.rounded())) µg/m³") }
        if let pm = aq.pm10 { parts.append("PM10 \(Int(pm.rounded())) µg/m³") }
        if let ozone = aq.ozone { parts.append("Ozone \(Int(ozone.rounded())) µg/m³") }
        guard !parts.isEmpty else { return nil }
        return "Now · " + parts.joined(separator: " · ")
    }

    private func airChart(_ pts: [HourlyValue]) -> some View {
        let now = report.current.time
        let peak = pts.map(\.value).max() ?? 0
        let top = max(50, peak) * 1.18
        let selected = scrub.flatMap { s in pts.first { $0.time == s } }
        let start = pts.first?.time ?? Date()
        let end = pts.last?.time ?? start
        let xDomain = start == end
            ? start.addingTimeInterval(-1800)...end.addingTimeInterval(1800)
            : start...end
        return Chart {
            ForEach(pts) { p in
                BarMark(x: .value("Hour", p.time, unit: .hour), y: .value("AQI", p.value))
                    .foregroundStyle(AQIColors.color(p.value).opacity(p.time < now ? 0.55 : 1))
            }
            if let selected {
                RuleMark(x: .value("Selected", selected.time))
                    .foregroundStyle(.white.opacity(0.8))
                    .lineStyle(StrokeStyle(lineWidth: 1))
                    .annotation(position: .top, spacing: 2,
                                overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                        ScrubCallout(title: Fmt.time(selected.time, tz),
                                     value: "\(Int(selected.value.rounded())) \(AirQuality.category(Int(selected.value.rounded())))")
                    }
            }
        }
        .chartYScale(domain: 0...top)
        .chartXScale(domain: xDomain)
        .chartXAxis {
            AxisMarks(values: .stride(by: .hour, count: 6)) { v in
                AxisGridLine().foregroundStyle(.white.opacity(0.15))
                AxisValueLabel { if let date = v.as(Date.self) { Text(Fmt.hour(date, tz)) } }
                    .foregroundStyle(Glass.secondaryText)
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing) { _ in
                AxisGridLine().foregroundStyle(.white.opacity(0.15))
                AxisValueLabel().foregroundStyle(Glass.secondaryText)
            }
        }
        .chartScrubber(times: pts.map(\.time), selection: $scrub)
        .environment(\.timeZone, tz)
        .frame(height: inspector ? 230 : 260)
        .accessibilityLabel("Hourly US air quality index")
    }
}
