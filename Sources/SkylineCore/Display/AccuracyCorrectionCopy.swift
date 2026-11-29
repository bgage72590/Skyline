import Foundation

/// Accuracy-page copy only. Scores always grade the uncorrected blend.
/// The footnote states the held-out on/off rule (C10).
public enum AccuracyCorrectionCopy {
    public static let scoresCaption = "Scores grade Skyline’s forecast before bias correction."
    public static let howItWorksSuffix = " All scores on this page grade forecasts before bias correction, so they show how the raw blend did, not the small adjustments listed under Bias correction."
    /// ≥7 held-out days and a ≥0.05 °F cut to turn on; stays on while it helps; pauses when it stops.
    public static var autoOffFootnote: String {
        let f = String(format: "%.2f", BiasCorrection.heldOutOnGainC * 1.8)
        let c = String(format: "%.2f", BiasCorrection.heldOutOnGainC)
        return "Needs at least \(BiasCorrection.heldOutMinDays) held-out days and a ≥\(f) °F (\(c) °C) cut to turn on. It stays on while it still helps, and pauses when it stops helping."
    }

    public static let rainScoresCaption = "Rain scores grade Skyline’s forecast before rain-chance calibration."
    public static let rainHowItWorksSuffix = " Rain-chance calibration, when it is on, adjusts the hourly rain chance after the icon is chosen. Scores on this page still grade the blend before that adjustment."
    /// ≥7 held-out days and a ≥0.001 Brier cut to turn on; stays on while it helps; pauses when it stops.
    public static var popAutoOffFootnote: String {
        let gain = String(format: "%.3f", PopCalibration.heldOutOnGain)
        return "Needs at least \(PopCalibration.heldOutMinDays) held-out days and a ≥\(gain) Brier cut to turn on. It stays on while it still helps, and pauses when it stops helping."
    }

    /// Below this shared-hour count the comparison card adds `smallSampleCaption`.
    public static let benchmarkSmallSample = 100
    public static let smallSampleCaption = "Small sample so far: the order can change as more hours are collected."
    public static let nwsDailyPending = "NWS daily scores appear after 20 days of data."
    public static let biasDaysFootnote = "n = days of checked forecasts behind each row; it differs a little because each row only counts days with enough data at that lead time."
    public static let bestMatchFootnote = "† Open-Meteo's Best Match often just repeats GFS or HRRR, so it is scored only on the hours it differs."
    public static let bestMatchFootnoteAccessibility = "Note: Open-Meteo's Best Match often just repeats GFS or HRRR, so it is scored only on the hours it differs."
    public static let bestMatchAccessibilityName = "Best Match, see note"
    public static let hrrrFootnoteSuffix = " HRRR gives no rain probability and only looks about 2 days ahead, so it has no Brier score and fewer hours."
    public static let benchmarkBlurb = "How Skyline’s forecast compares with other free forecasts at this place. Hidden until there are at least 20 verified samples. Best Match is Open-Meteo's automatic pick of one model."

    /// One row of the bias-correction card, for the days footnote only.
    public struct BiasFootnoteRow: Equatable, Sendable {
        public var nDays: Int
        public var gated: Bool
        public var autoOff: Bool
        public var sitingOK: Bool
        public var switchOn: Bool

        public init(nDays: Int, gated: Bool, autoOff: Bool, sitingOK: Bool, switchOn: Bool) {
            self.nDays = nDays
            self.gated = gated
            self.autoOff = autoOff
            self.sitingOK = sitingOK
            self.switchOn = switchOn
        }
    }

    /// Days behind rows that are actually "correction in use". Ungated, paused, unsited, and switched-off rows are left out.
    public static func biasFootnoteDays(_ rows: [BiasFootnoteRow]) -> [Int] {
        rows.filter { $0.gated && !$0.autoOff && $0.sitingOK && $0.switchOn }.map(\.nDays)
    }

    /// True when at least two counted rows disagree on `nDays`.
    public static func showsBiasDaysFootnote(_ days: [Int]) -> Bool {
        days.count >= 2 && Set(days).count > 1
    }

    /// Caption lines for the shared-hour comparison. The small-sample line is only for `n` below `benchmarkSmallSample`.
    public static func hourlyComparisonLines(n: Int, windowDays: Double) -> [String] {
        let days = Int(windowDays.rounded())
        var lines = ["Compared on the same \(n) hours over \(days) days"]
        if n < benchmarkSmallSample {
            lines.append(smallSampleCaption)
        }
        return lines
    }

    /// Three short lines for the collapsed "How this page works" disclosure.
    /// The last line ends with `howItWorksSuffix` and `rainHowItWorksSuffix` verbatim.
    public static func howItWorksLines(stationPhrase: String, minDays: Int) -> [String] {
        [
            "Every few hours Skyline saves what each source predicted for this place, then checks it against what the \(stationPhrase) measured.",
            "Typical error is the average miss. A rain call is an hour with a 50% or better chance (or 0.2 mm or more); it counts as right if the station reported precipitation that hour.",
            "After \(minDays)+ days, the blend leans on the sources that have been most accurate here and never drops any."
                + howItWorksSuffix + rainHowItWorksSuffix,
        ]
    }
}
