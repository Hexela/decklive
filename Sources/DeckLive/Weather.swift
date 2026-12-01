import Foundation

struct WeatherLocation: Codable, Equatable, Sendable {
    let latitude: Double
    let longitude: Double

    init?(latitude: String, longitude: String) {
        guard let lat = Double(latitude.trimmingCharacters(in: .whitespacesAndNewlines)),
              let lon = Double(longitude.trimmingCharacters(in: .whitespacesAndNewlines)),
              (-90...90).contains(lat), (-180...180).contains(lon) else { return nil }
        self.latitude = lat
        self.longitude = lon
    }
}

enum WeatherTile: Hashable {
    case message(String)
    case temperature(now: String, low: String, high: String)
    case rain(wet: Bool, timing: String, phase: Int)
}

struct WeatherForecast: Decodable, Sendable {
    struct Current: Decodable, Sendable {
        let temperature_2m: Double?
        let rain: Double?
        let showers: Double?
    }

    struct RainPeriods: Decodable, Sendable {
        let time: [TimeInterval]
        let rain: [Double?]
        let showers: [Double?]?
    }

    struct Daily: Decodable, Sendable {
        let time: [TimeInterval]
        let temperature_2m_min: [Double?]
        let temperature_2m_max: [Double?]
    }

    let current: Current
    let minutely_15: RainPeriods
    let daily: Daily

    static func fetch(at location: WeatherLocation) async throws -> Self {
        var url = URLComponents()
        url.scheme = "https"
        url.host = "api.open-meteo.com"
        url.path = "/v1/forecast"
        url.queryItems = [
            URLQueryItem(name: "latitude", value: String(location.latitude)),
            URLQueryItem(name: "longitude", value: String(location.longitude)),
            URLQueryItem(name: "current", value: "temperature_2m,rain,showers"),
            URLQueryItem(name: "minutely_15", value: "rain,showers"),
            URLQueryItem(name: "daily", value: "temperature_2m_min,temperature_2m_max"),
            URLQueryItem(name: "forecast_minutely_15", value: "96"),
            URLQueryItem(name: "forecast_days", value: "2"),
            URLQueryItem(name: "timezone", value: "auto"),
            URLQueryItem(name: "timeformat", value: "unixtime")
        ]
        guard let endpoint = url.url else { throw URLError(.badURL) }
        let request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(Self.self, from: data)
    }

    func temperature(at date: Date) -> WeatherTile {
        let day = daily.time.lastIndex { $0 <= date.timeIntervalSince1970 }
        func degrees(_ value: Double?) -> String {
            guard let value, value.isFinite, abs(value) < 200 else { return "–" }
            return "\(Int(value.rounded()))°"
        }
        let low = day.flatMap { daily.temperature_2m_min.indices.contains($0) ? daily.temperature_2m_min[$0] : nil }
        let high = day.flatMap { daily.temperature_2m_max.indices.contains($0) ? daily.temperature_2m_max[$0] : nil }
        return .temperature(now: degrees(current.temperature_2m), low: degrees(low), high: degrees(high))
    }

    func rainfall(at date: Date) -> WeatherTile {
        let now = date.timeIntervalSince1970
        var wet = ((current.rain ?? 0) + (current.showers ?? 0)) >= 0.1
        var timing = "Timing unknown"
        if current.rain == nil && current.showers == nil { return .message("Rain unavailable") }
        for (index, end) in minutely_15.time.enumerated() where end > now {
            guard minutely_15.rain.indices.contains(index), let rain = minutely_15.rain[index] else { break }
            let showers = minutely_15.showers.flatMap { $0.indices.contains(index) ? $0[index] : nil } ?? 0
            let periodWet = rain + showers >= 0.1
            let start = end - 900
            if periodWet != wet {
                let minutes = max(0, Int(ceil((start - now) / 60)))
                if minutes == 0 {
                    wet = periodWet
                } else {
                    let duration = minutes < 60 ? "\(minutes)m" : "\(minutes / 60)h \(minutes % 60)m"
                    timing = wet ? "Eases ~\(duration)" : "Rain ~\(duration)"
                    break
                }
            }
            if !wet && index == minutely_15.time.count - 1 { timing = "No rain forecast" }
        }
        return .rain(wet: wet, timing: timing, phase: wet ? Int(now) % 3 : 0)
    }
}
