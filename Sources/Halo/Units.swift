import Foundation

/// "5 mi to km", "72 f in c", "3 cups to ml", "60 mph in km/h", "2 gb to mb".
enum UnitConverter {
    struct Result {
        let from: String   // "5 mi"
        let to: String     // "8.05 km"
        let plain: String  // "8.05" for the clipboard
    }

    private struct UnitInfo {
        let unit: Dimension
        let symbol: String
    }

    static func convert(_ input: String) -> Result? {
        let text = input.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let pattern = #"^(-?[\d.,]+)\s*([a-z°/'"\s]+?)\s+(?:to|in|into|as|=)\s+([a-z°/'"\s]+?)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let r1 = Range(m.range(at: 1), in: text), let r2 = Range(m.range(at: 2), in: text),
              let r3 = Range(m.range(at: 3), in: text),
              let value = Double(text[r1].replacingOccurrences(of: ",", with: "")),
              let from = unit(String(text[r2])), let to = unit(String(text[r3])),
              type(of: from.unit) == type(of: to.unit), from.symbol != to.symbol
        else { return nil }

        let converted = Measurement(value: value, unit: from.unit).converted(to: to.unit).value
        let shown = number(converted)
        return Result(from: "\(number(value)) \(from.symbol)", to: "\(shown) \(to.symbol)",
                      plain: number(converted, grouping: false))
    }

    private static func number(_ x: Double, grouping: Bool = true) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.usesGroupingSeparator = grouping
        f.maximumFractionDigits = abs(x) >= 100 ? 1 : abs(x) >= 1 ? 2 : 4
        return f.string(from: NSNumber(value: x)) ?? String(x)
    }

    private static func unit(_ raw: String) -> UnitInfo? {
        let key = raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "  ", with: " ")
        return table[key]
    }

    private static let table: [String: UnitInfo] = {
        var t: [String: UnitInfo] = [:]
        func add(_ unit: Dimension, _ symbol: String, _ names: [String]) {
            for n in names + [symbol.lowercased()] { t[n] = UnitInfo(unit: unit, symbol: symbol) }
        }
        // Length
        add(UnitLength.millimeters, "mm", ["millimeter", "millimeters", "millimetre", "millimetres"])
        add(UnitLength.centimeters, "cm", ["centimeter", "centimeters", "centimetre", "centimetres"])
        add(UnitLength.meters, "m", ["meter", "meters", "metre", "metres"])
        add(UnitLength.kilometers, "km", ["kilometer", "kilometers", "kilometre", "kilometres", "kms"])
        add(UnitLength.inches, "in", ["inch", "inches", "\""])
        add(UnitLength.feet, "ft", ["foot", "feet", "'"])
        add(UnitLength.yards, "yd", ["yard", "yards", "yds"])
        add(UnitLength.miles, "mi", ["mile", "miles"])
        add(UnitLength.nauticalMiles, "nmi", ["nautical mile", "nautical miles"])
        // Mass
        add(UnitMass.milligrams, "mg", ["milligram", "milligrams"])
        add(UnitMass.grams, "g", ["gram", "grams", "gr"])
        add(UnitMass.kilograms, "kg", ["kilogram", "kilograms", "kilo", "kilos", "kgs"])
        add(UnitMass.pounds, "lb", ["lbs", "pound", "pounds"])
        add(UnitMass.ounces, "oz", ["ounce", "ounces"])
        add(UnitMass.stones, "st", ["stone", "stones"])
        add(UnitMass.metricTons, "t", ["tonne", "tonnes", "metric ton", "metric tons"])
        add(UnitMass.shortTons, "ton", ["tons", "short ton", "short tons"])
        // Temperature
        add(UnitTemperature.celsius, "°C", ["c", "celsius", "°c", "degrees c", "deg c"])
        add(UnitTemperature.fahrenheit, "°F", ["f", "fahrenheit", "°f", "degrees f", "deg f"])
        add(UnitTemperature.kelvin, "K", ["k", "kelvin", "kelvins"])
        // Volume
        add(UnitVolume.milliliters, "mL", ["ml", "milliliter", "milliliters", "millilitre", "millilitres"])
        add(UnitVolume.liters, "L", ["l", "liter", "liters", "litre", "litres"])
        add(UnitVolume.cups, "cups", ["cup"])
        add(UnitVolume.tablespoons, "tbsp", ["tablespoon", "tablespoons"])
        add(UnitVolume.teaspoons, "tsp", ["teaspoon", "teaspoons"])
        add(UnitVolume.gallons, "gal", ["gallon", "gallons"])
        add(UnitVolume.quarts, "qt", ["quart", "quarts"])
        add(UnitVolume.pints, "pt", ["pint", "pints"])
        add(UnitVolume.fluidOunces, "fl oz", ["floz", "fluid ounce", "fluid ounces"])
        // Speed
        add(UnitSpeed.milesPerHour, "mph", ["miles per hour"])
        add(UnitSpeed.kilometersPerHour, "km/h", ["kph", "kmh", "kilometers per hour", "kilometres per hour"])
        add(UnitSpeed.metersPerSecond, "m/s", ["meters per second", "metres per second"])
        add(UnitSpeed.knots, "kn", ["knot", "knots"])
        // Area
        add(UnitArea.squareFeet, "sq ft", ["sqft", "square feet", "square foot", "ft2"])
        add(UnitArea.squareMeters, "m²", ["sq m", "sqm", "square meters", "square metres", "m2"])
        add(UnitArea.acres, "acres", ["acre"])
        add(UnitArea.hectares, "ha", ["hectare", "hectares"])
        // Data
        add(UnitInformationStorage.bytes, "B", ["byte", "bytes"])
        add(UnitInformationStorage.kilobytes, "KB", ["kb", "kilobyte", "kilobytes"])
        add(UnitInformationStorage.megabytes, "MB", ["mb", "megabyte", "megabytes"])
        add(UnitInformationStorage.gigabytes, "GB", ["gb", "gigabyte", "gigabytes"])
        add(UnitInformationStorage.terabytes, "TB", ["tb", "terabyte", "terabytes"])
        // Time
        add(UnitDuration.seconds, "sec", ["s", "second", "seconds", "secs"])
        add(UnitDuration.minutes, "min", ["minute", "minutes", "mins"])
        add(UnitDuration.hours, "hr", ["h", "hour", "hours", "hrs"])
        return t
    }()
}
