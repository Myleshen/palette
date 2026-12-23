import Foundation

/// Pure unit conversion: `10 km to miles`, `100 f to c`, `2 gb to mb`, etc.
/// Linear units store a factor to the category base unit; temperatures store
/// `base = value * factor + offset` where the base is Celsius.
enum CalculatorUnits {
    struct Unit {
        let category: String
        let symbol: String
        let factor: Double
        let offset: Double
    }

    private struct Entry {
        let aliases: [String]
        let category: String
        let symbol: String
        let factor: Double
        let offset: Double
    }

    private static let entries: [Entry] = [
        // Length (base: metre)
        Entry(aliases: ["m", "meter", "meters", "metre", "metres"], category: "Length", symbol: "m", factor: 1, offset: 0),
        Entry(aliases: ["km", "kilometer", "kilometers", "kilometre", "kilometres"], category: "Length", symbol: "km", factor: 1_000, offset: 0),
        Entry(aliases: ["cm", "centimeter", "centimeters", "centimetre", "centimetres"], category: "Length", symbol: "cm", factor: 0.01, offset: 0),
        Entry(aliases: ["mm", "millimeter", "millimeters", "millimetre", "millimetres"], category: "Length", symbol: "mm", factor: 0.001, offset: 0),
        Entry(aliases: ["um", "micrometer", "micrometers", "micron", "microns"], category: "Length", symbol: "µm", factor: 0.000_001, offset: 0),
        Entry(aliases: ["mi", "mile", "miles"], category: "Length", symbol: "mi", factor: 1_609.344, offset: 0),
        Entry(aliases: ["yd", "yard", "yards"], category: "Length", symbol: "yd", factor: 0.9144, offset: 0),
        Entry(aliases: ["ft", "foot", "feet"], category: "Length", symbol: "ft", factor: 0.3048, offset: 0),
        Entry(aliases: ["in", "inch", "inches"], category: "Length", symbol: "in", factor: 0.0254, offset: 0),
        Entry(aliases: ["nmi", "nautical mile", "nautical miles"], category: "Length", symbol: "nmi", factor: 1_852, offset: 0),

        // Mass (base: kilogram)
        Entry(aliases: ["kg", "kilogram", "kilograms", "kilo", "kilos"], category: "Mass", symbol: "kg", factor: 1, offset: 0),
        Entry(aliases: ["g", "gram", "grams"], category: "Mass", symbol: "g", factor: 0.001, offset: 0),
        Entry(aliases: ["mg", "milligram", "milligrams"], category: "Mass", symbol: "mg", factor: 0.000_001, offset: 0),
        Entry(aliases: ["t", "tonne", "tonnes", "metric ton", "metric tons"], category: "Mass", symbol: "t", factor: 1_000, offset: 0),
        Entry(aliases: ["lb", "lbs", "pound", "pounds"], category: "Mass", symbol: "lb", factor: 0.453_592_37, offset: 0),
        Entry(aliases: ["oz", "ounce", "ounces"], category: "Mass", symbol: "oz", factor: 0.028_349_523_125, offset: 0),
        Entry(aliases: ["st", "stone", "stones"], category: "Mass", symbol: "st", factor: 6.350_293_18, offset: 0),

        // Temperature (base: Celsius)
        Entry(aliases: ["c", "celsius", "°c", "℃", "degc"], category: "Temperature", symbol: "°C", factor: 1, offset: 0),
        Entry(aliases: ["f", "fahrenheit", "°f", "℉", "degf"], category: "Temperature", symbol: "°F", factor: 5.0 / 9.0, offset: -160.0 / 9.0),
        Entry(aliases: ["k", "kelvin"], category: "Temperature", symbol: "K", factor: 1, offset: -273.15),

        // Speed (base: metre per second)
        Entry(aliases: ["m/s", "mps", "meters per second", "metres per second"], category: "Speed", symbol: "m/s", factor: 1, offset: 0),
        Entry(aliases: ["km/h", "kmh", "kph", "kilometers per hour", "kilometres per hour"], category: "Speed", symbol: "km/h", factor: 1_000.0 / 3_600.0, offset: 0),
        Entry(aliases: ["mph", "mi/h", "miles per hour"], category: "Speed", symbol: "mph", factor: 1_609.344 / 3_600.0, offset: 0),
        Entry(aliases: ["kn", "kt", "knot", "knots"], category: "Speed", symbol: "kn", factor: 1_852.0 / 3_600.0, offset: 0),
        Entry(aliases: ["ft/s"], category: "Speed", symbol: "ft/s", factor: 0.3048, offset: 0),

        // Volume (base: litre; US customary measures)
        Entry(aliases: ["l", "liter", "liters", "litre", "litres"], category: "Volume (US customary)", symbol: "L", factor: 1, offset: 0),
        Entry(aliases: ["ml", "milliliter", "milliliters", "millilitre", "millilitres"], category: "Volume (US customary)", symbol: "mL", factor: 0.001, offset: 0),
        Entry(aliases: ["m3", "cubic meter", "cubic meters", "cubic metre", "cubic metres"], category: "Volume (US customary)", symbol: "m³", factor: 1_000, offset: 0),
        Entry(aliases: ["gal", "gallon", "gallons"], category: "Volume (US customary)", symbol: "gal", factor: 3.785_411_784, offset: 0),
        Entry(aliases: ["qt", "quart", "quarts"], category: "Volume (US customary)", symbol: "qt", factor: 0.946_352_946, offset: 0),
        Entry(aliases: ["pt", "pint", "pints"], category: "Volume (US customary)", symbol: "pt", factor: 0.473_176_473, offset: 0),
        Entry(aliases: ["cup", "cups"], category: "Volume (US customary)", symbol: "cup", factor: 0.236_588_236_5, offset: 0),
        Entry(aliases: ["fl oz", "floz", "fluid ounce", "fluid ounces"], category: "Volume (US customary)", symbol: "fl oz", factor: 0.029_573_529_562_5, offset: 0),
        Entry(aliases: ["tbsp", "tablespoon", "tablespoons"], category: "Volume (US customary)", symbol: "tbsp", factor: 0.014_786_764_781_25, offset: 0),
        Entry(aliases: ["tsp", "teaspoon", "teaspoons"], category: "Volume (US customary)", symbol: "tsp", factor: 0.004_928_921_593_75, offset: 0),

        // Data (base: byte; decimal SI and binary IEC kept distinct)
        Entry(aliases: ["b", "byte", "bytes"], category: "Data (1 KB = 1000 B, 1 KiB = 1024 B)", symbol: "B", factor: 1, offset: 0),
        Entry(aliases: ["kb", "kilobyte", "kilobytes"], category: "Data (1 KB = 1000 B, 1 KiB = 1024 B)", symbol: "KB", factor: 1_000, offset: 0),
        Entry(aliases: ["mb", "megabyte", "megabytes"], category: "Data (1 KB = 1000 B, 1 KiB = 1024 B)", symbol: "MB", factor: 1_000_000, offset: 0),
        Entry(aliases: ["gb", "gigabyte", "gigabytes"], category: "Data (1 KB = 1000 B, 1 KiB = 1024 B)", symbol: "GB", factor: 1_000_000_000, offset: 0),
        Entry(aliases: ["tb", "terabyte", "terabytes"], category: "Data (1 KB = 1000 B, 1 KiB = 1024 B)", symbol: "TB", factor: 1_000_000_000_000, offset: 0),
        Entry(aliases: ["pb", "petabyte", "petabytes"], category: "Data (1 KB = 1000 B, 1 KiB = 1024 B)", symbol: "PB", factor: 1_000_000_000_000_000, offset: 0),
        Entry(aliases: ["kib", "kibibyte", "kibibytes"], category: "Data (1 KB = 1000 B, 1 KiB = 1024 B)", symbol: "KiB", factor: 1_024, offset: 0),
        Entry(aliases: ["mib", "mebibyte", "mebibytes"], category: "Data (1 KB = 1000 B, 1 KiB = 1024 B)", symbol: "MiB", factor: 1_048_576, offset: 0),
        Entry(aliases: ["gib", "gibibyte", "gibibytes"], category: "Data (1 KB = 1000 B, 1 KiB = 1024 B)", symbol: "GiB", factor: 1_073_741_824, offset: 0),
        Entry(aliases: ["tib", "tebibyte", "tebibytes"], category: "Data (1 KB = 1000 B, 1 KiB = 1024 B)", symbol: "TiB", factor: 1_099_511_627_776, offset: 0),

        // Angle (base: radian)
        Entry(aliases: ["rad", "radian", "radians"], category: "Angle", symbol: "rad", factor: 1, offset: 0),
        Entry(aliases: ["deg", "degree", "degrees", "°"], category: "Angle", symbol: "°", factor: Double.pi / 180, offset: 0),
        Entry(aliases: ["grad", "gradian", "gradians", "gon"], category: "Angle", symbol: "grad", factor: Double.pi / 200, offset: 0),
        Entry(aliases: ["turn", "turns", "revolution", "revolutions"], category: "Angle", symbol: "turn", factor: Double.pi * 2, offset: 0),

        // Pressure (base: pascal)
        Entry(aliases: ["pa", "pascal", "pascals"], category: "Pressure", symbol: "Pa", factor: 1, offset: 0),
        Entry(aliases: ["hpa", "hectopascal", "hectopascals"], category: "Pressure", symbol: "hPa", factor: 100, offset: 0),
        Entry(aliases: ["kpa", "kilopascal", "kilopascals"], category: "Pressure", symbol: "kPa", factor: 1_000, offset: 0),
        Entry(aliases: ["mpa", "megapascal", "megapascals"], category: "Pressure", symbol: "MPa", factor: 1_000_000, offset: 0),
        Entry(aliases: ["bar", "bars"], category: "Pressure", symbol: "bar", factor: 100_000, offset: 0),
        Entry(aliases: ["mbar", "millibar", "millibars"], category: "Pressure", symbol: "mbar", factor: 100, offset: 0),
        Entry(aliases: ["psi"], category: "Pressure", symbol: "psi", factor: 6_894.757_293_168, offset: 0),
        Entry(aliases: ["atm", "atmosphere", "atmospheres"], category: "Pressure", symbol: "atm", factor: 101_325, offset: 0),
        Entry(aliases: ["mmhg", "mm hg"], category: "Pressure", symbol: "mmHg", factor: 133.322_387_415, offset: 0),
        Entry(aliases: ["torr"], category: "Pressure", symbol: "torr", factor: 133.322_368_421, offset: 0),
    ]

    private static let table: [String: Unit] = {
        var result: [String: Unit] = [:]
        for entry in entries {
            let unit = Unit(category: entry.category, symbol: entry.symbol, factor: entry.factor, offset: entry.offset)
            for alias in entry.aliases {
                result[alias] = unit
            }
        }
        return result
    }()

    // Longest aliases first so "km" wins over "m" and "°c" over "°".
    private static let aliasesByLength: [String] = table.keys.sorted {
        $0.count == $1.count ? $0 < $1 : $0.count > $1.count
    }

    static func solve(_ text: String) -> Calculator.Answer? {
        for (lhs, rhs) in Calculator.conversionSplits(text) {
            guard let target = unit(named: rhs) else { continue }
            guard let (value, source) = quantity(lhs), source.category == target.category else { continue }
            let base = value * source.factor + source.offset
            let converted = (base - target.offset) / target.factor
            guard converted.isFinite else { continue }
            let formatted = Calculator.format(converted)
            let title = target.symbol.hasPrefix("°") ? formatted + target.symbol : formatted + " " + target.symbol
            return Calculator.Answer(title: title, detail: "\(text) · \(target.category)", value: converted)
        }
        return nil
    }

    static func unit(named raw: String) -> Unit? {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return table[key]
    }

    /// `10 km`, `10km`, `(2+3) km`, `-40 c` -> value in the trailing unit.
    static func quantity(_ raw: String) -> (value: Double, unit: Unit)? {
        let lowered = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lowered.isEmpty else { return nil }
        for alias in aliasesByLength {
            guard lowered.hasSuffix(alias), let unit = table[alias] else { continue }
            let prefix = String(lowered.prefix(lowered.count - alias.count))
            // `m` must not match the tail of a word: "10 am" is not 10 metres.
            if let first = alias.first, first.isLetter, let last = prefix.last, last.isLetter { continue }
            let expression = prefix.trimmingCharacters(in: .whitespaces)
            guard !expression.isEmpty, let result = Calculator.evaluate(expression), result.value.isFinite else { continue }
            return (result.value, unit)
        }
        return nil
    }
}
