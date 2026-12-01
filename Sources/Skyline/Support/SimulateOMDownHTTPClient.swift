import Foundation
import SkylineCore

/// QA hook (`-SkylineSimulateOMDown YES`): the forecast host answers 503. Air quality and every
/// other host go to the wrapped client. Launch-arg only; the caller sets `persistQuotaMarker: false`.
struct SimulateOMDownHTTPClient: HTTPClient {
    private let inner: HTTPClient

    init(inner: HTTPClient = URLSessionHTTPClient()) {
        self.inner = inner
    }

    func get(_ url: URL, headers: [String: String]) async throws -> Data {
        let host = url.host?.lowercased() ?? ""
        if host == OpenMeteoQuota.forecastHost {
            throw HTTPError.throttled(503, url, retryAfter: 60)
        }
        return try await inner.get(url, headers: headers)
    }
}
