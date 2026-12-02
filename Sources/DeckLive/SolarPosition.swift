import Foundation

struct SolarDay {
    let sunrise: Date?
    let sunset: Date?

    init(day: DateInterval, location: WeatherLocation) {
        // Sunrise and sunset are crossings of the apparent horizon in NOAA's model.
        let horizon = -0.833
        var previous = day.start
        var wasAbove = Self.elevation(at: previous, location: location) >= horizon
        var sunrise: Date?
        var sunset: Date?

        while previous < day.end && (sunrise == nil || sunset == nil) {
            let next = min(previous.addingTimeInterval(300), day.end)
            let isAbove = Self.elevation(at: next, location: location) >= horizon
            if isAbove != wasAbove {
                var lower = previous
                var upper = next
                while upper.timeIntervalSince(lower) > 1 {
                    let middle = lower.addingTimeInterval(upper.timeIntervalSince(lower) / 2)
                    let above = Self.elevation(at: middle, location: location) >= horizon
                    if above == wasAbove { lower = middle }
                    else { upper = middle }
                }
                if upper < day.end {
                    if isAbove && sunrise == nil { sunrise = upper }
                    if !isAbove && sunset == nil { sunset = upper }
                }
            }
            previous = next
            wasAbove = isAbove
        }

        self.sunrise = sunrise
        self.sunset = sunset
    }

    private static let utcCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    static func elevation(at date: Date, location: WeatherLocation) -> Double {
        // NOAA General Solar Position Calculations. Use UTC to keep elevation continuous across DST.
        let calendar = utcCalendar
        let day = calendar.ordinality(of: .day, in: .year, for: date) ?? 1
        let yearLength = calendar.range(of: .day, in: .year, for: date)?.count ?? 365
        let minutes = date.timeIntervalSince(calendar.startOfDay(for: date)) / 60
        let yearAngle = 2 * Double.pi / Double(yearLength) * (Double(day - 1) + (minutes - 720) / 1440)
        let equation = 229.18 * (0.000075 + 0.001868 * cos(yearAngle) - 0.032077 * sin(yearAngle)
                                 - 0.014615 * cos(2 * yearAngle) - 0.040849 * sin(2 * yearAngle))
        let declination = 0.006918 - 0.399912 * cos(yearAngle) + 0.070257 * sin(yearAngle)
            - 0.006758 * cos(2 * yearAngle) + 0.000907 * sin(2 * yearAngle)
            - 0.002697 * cos(3 * yearAngle) + 0.00148 * sin(3 * yearAngle)
        let radians = Double.pi / 180
        let hourAngle = ((minutes + equation + 4 * location.longitude) / 4 - 180) * radians
        let latitude = location.latitude * radians
        let cosineZenith = sin(latitude) * sin(declination) + cos(latitude) * cos(declination) * cos(hourAngle)
        return asin(min(1, max(-1, cosineZenith))) / radians
    }
}

struct SolarTile {
    let elevation: Double
    let sunrise: String
    let sunset: String

    init(day: SolarDay, at date: Date, location: WeatherLocation) {
        elevation = SolarDay.elevation(at: date, location: location)
        let format = Date.FormatStyle(timeZone: .autoupdatingCurrent).hour().minute()
        sunrise = day.sunrise?.formatted(format) ?? "—"
        sunset = day.sunset?.formatted(format) ?? "—"
    }
}
