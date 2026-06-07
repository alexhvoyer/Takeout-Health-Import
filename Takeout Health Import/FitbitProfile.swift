import Foundation

/// User profile parsed from `Takeout/Fitbit/Your Profile/Profile.csv`.
/// Provides everything needed to split per-minute total calories into Active
/// vs Basal energy via the Mifflin-St Jeor BMR formula — the same formula
/// Fitbit uses internally, so the resulting split matches Fitbit's own
/// "activity calories" calculation.
nonisolated struct FitbitProfile: Sendable, Equatable {
    enum Gender: Sendable, Equatable {
        case male
        case female
        case other
    }

    let gender: Gender
    /// Canonicalised to centimeters regardless of source units.
    let heightCm: Double
    /// Canonicalised to kilograms regardless of source units.
    let weightKg: Double
    let dateOfBirth: Date
    /// IANA timezone identifier from the profile (e.g. "Europe/Belgrade").
    /// Used to interpret local-time strings in sleep / exercise JSONs that
    /// Fitbit exports without UTC offsets. Defaults to UTC when missing.
    let timeZone: TimeZone

    /// Basal metabolic rate (kcal/day) at the given reference date.
    /// The age component is the integer year difference between DOB and
    /// `referenceDate`. For a 2-3 year takeout the age delta is small and
    /// changes BMR by only ~5 kcal/year, so we just pin to one reference age.
    func basalMetabolicRate(at referenceDate: Date) -> Double {
        let calendar = Calendar(identifier: .gregorian)
        let years = calendar.dateComponents([.year], from: dateOfBirth, to: referenceDate).year ?? 30
        let age = max(0, years)
        let base = 10.0 * weightKg + 6.25 * heightCm - 5.0 * Double(age)
        switch gender {
        case .male:   return base + 5
        case .female: return base - 161
        case .other:  return base - 78  // Midpoint of M/F constants.
        }
    }

    /// BMR per minute — the floor we subtract from per-minute total calories
    /// to derive Active energy. Anything below this is treated as Basal.
    func basalKcalPerMinute(at referenceDate: Date) -> Double {
        basalMetabolicRate(at: referenceDate) / 1440.0
    }
}

extension FitbitProfile {
    enum ParseError: Error, LocalizedError {
        case missingHeader
        case columnCountMismatch
        case missingField(String)
        case unparseable(field: String, value: String)

        var errorDescription: String? {
            switch self {
            case .missingHeader:
                return "Profile.csv has no header row."
            case .columnCountMismatch:
                return "Profile.csv header and data row have different column counts."
            case .missingField(let f):
                return "Profile.csv is missing field \"\(f)\"."
            case .unparseable(let f, let v):
                return "Profile.csv field \"\(f)\" has unparseable value \"\(v)\"."
            }
        }
    }

    /// Parse the first data row of a Fitbit `Profile.csv`. The file contains
    /// exactly one user, so we only look at row 1.
    nonisolated static func parse(csvText: String) throws -> FitbitProfile {
        // Swift Characters are grapheme clusters: a CRLF sequence (which Fitbit
        // exports use) collapses to a SINGLE `Character`, not two. So the
        // obvious `split(whereSeparator: { $0 == "\n" || $0 == "\r" })` never
        // matches and treats the whole file as one line. Use
        // `components(separatedBy:)` with `CharacterSet.newlines` which is
        // unicode-correct (and handles bare LF, CR, CRLF, NEL, …).
        let lines = csvText
            .components(separatedBy: .newlines)
            .filter { !$0.isEmpty }
        guard lines.count >= 2 else { throw ParseError.missingHeader }

        let header = parseCSVRow(lines[0])
        let values = parseCSVRow(lines[1])
        guard header.count == values.count else { throw ParseError.columnCountMismatch }
        let fields = Dictionary(uniqueKeysWithValues: zip(header, values))

        guard let dobStr = fields["date_of_birth"] else {
            throw ParseError.missingField("date_of_birth")
        }
        let dobFormatter = DateFormatter()
        dobFormatter.dateFormat = "yyyy-MM-dd"
        dobFormatter.locale = Locale(identifier: "en_US_POSIX")
        dobFormatter.timeZone = TimeZone(secondsFromGMT: 0)
        guard let dob = dobFormatter.date(from: dobStr) else {
            throw ParseError.unparseable(field: "date_of_birth", value: dobStr)
        }

        guard let genderRaw = fields["gender"] else { throw ParseError.missingField("gender") }
        guard let heightStr = fields["height"], let heightValue = Double(heightStr) else {
            throw ParseError.missingField("height")
        }
        guard let weightStr = fields["weight"], let weightValue = Double(weightStr) else {
            throw ParseError.missingField("weight")
        }

        let heightUnit = fields["height_unit"]?.uppercased() ?? "METRIC"
        let weightUnit = fields["weight_unit"]?.uppercased() ?? "METRIC"

        // Fitbit's IMPERIAL exports use pounds (lbs) for weight and inches for
        // height. METRIC = kg + cm. Anything else falls back to METRIC.
        let weightKg: Double = (weightUnit == "IMPERIAL") ? weightValue * 0.45359237 : weightValue
        let heightCm: Double = (heightUnit == "IMPERIAL") ? heightValue * 2.54       : heightValue

        let gender: Gender
        switch genderRaw.uppercased() {
        case "MALE":   gender = .male
        case "FEMALE": gender = .female
        default:       gender = .other
        }

        let tz = (fields["timezone"]).flatMap { TimeZone(identifier: $0) }
            ?? TimeZone(secondsFromGMT: 0)!

        return FitbitProfile(gender: gender,
                             heightCm: heightCm,
                             weightKg: weightKg,
                             dateOfBirth: dob,
                             timeZone: tz)
    }

    /// Minimal CSV row parser. Fitbit's Profile.csv normally has no embedded
    /// commas, but we still tolerate quoted fields. Newlines inside quoted
    /// fields are not supported — none of the Fitbit CSVs use them.
    nonisolated private static func parseCSVRow(_ line: String) -> [String] {
        var fields: [String] = []
        var current = ""
        var inQuotes = false
        for ch in line {
            if ch == "\"" {
                inQuotes.toggle()
            } else if ch == "," && !inQuotes {
                fields.append(current)
                current = ""
            } else {
                current.append(ch)
            }
        }
        fields.append(current)
        return fields
    }
}
