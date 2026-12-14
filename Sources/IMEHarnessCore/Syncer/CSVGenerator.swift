import Foundation

public enum CSVValidationError: Error, LocalizedError, Equatable {
    case emptyReading
    case readingTooLong(Int)
    case invalidReadingCharacters(String)
    case emptySurface
    case surfaceTooLong(Int)
    case invalidSurfaceCharacters(String)
    case lineTooLong(Int)

    public var errorDescription: String? {
        switch self {
        case .emptyReading:
            return "Reading cannot be empty."
        case .readingTooLong(let len):
            return "Reading exceeds 32 characters (\(len))."
        case .invalidReadingCharacters(let value):
            return "Reading must contain only hiragana (and 'ー'): \(value)"
        case .emptySurface:
            return "Surface cannot be empty."
        case .surfaceTooLong(let len):
            return "Surface exceeds 64 characters (\(len))."
        case .invalidSurfaceCharacters(let value):
            return "Surface contains disallowed newline or tab: \(value)"
        case .lineTooLong(let len):
            return "CSV line exceeds 127 characters (\(len))."
        }
    }
}

public struct CSVGenerationOutput: Equatable, Sendable {
    public let csv: String
    public let includedCount: Int
    public let skippedEntries: [(id: Int64, reason: String)]

    public static func == (lhs: CSVGenerationOutput, rhs: CSVGenerationOutput) -> Bool {
        lhs.csv == rhs.csv
            && lhs.includedCount == rhs.includedCount
            && lhs.skippedEntries.count == rhs.skippedEntries.count
    }
}

public enum CSVGenerator {
    public static func normalizeReading(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var scalars = String.UnicodeScalarView()
        for scalar in trimmed.unicodeScalars {
            // Convert Katakana (ァ 0x30A1 .. ヶ 0x30F6) to Hiragana (-0x60)
            if scalar.value >= 0x30A1 && scalar.value <= 0x30F6 {
                if let hira = UnicodeScalar(scalar.value - 0x60) {
                    scalars.append(hira)
                    continue
                }
            }
            scalars.append(scalar)
        }
        return String(scalars)
    }

    public static func validateReading(_ reading: String) throws -> String {
        let normalized = normalizeReading(reading)
        guard !normalized.isEmpty else {
            throw CSVValidationError.emptyReading
        }
        guard normalized.count <= 32 else {
            throw CSVValidationError.readingTooLong(normalized.count)
        }
        for scalar in normalized.unicodeScalars {
            let isHiragana = scalar.value >= 0x3041 && scalar.value <= 0x3096
            let isProlonged = scalar.value == 0x30FC // ー
            let isIterationMark = scalar.value == 0x309D || scalar.value == 0x309E // ゝ, ゞ
            if !(isHiragana || isProlonged || isIterationMark) {
                throw CSVValidationError.invalidReadingCharacters(normalized)
            }
        }
        return normalized
    }

    public static func validateSurface(_ surface: String) throws -> String {
        let trimmed = surface.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw CSVValidationError.emptySurface
        }
        guard trimmed.count <= 64 else {
            throw CSVValidationError.surfaceTooLong(trimmed.count)
        }
        if trimmed.contains("\n") || trimmed.contains("\r") || trimmed.contains("\t") {
            throw CSVValidationError.invalidSurfaceCharacters(trimmed)
        }
        return trimmed
    }

    public static func formatLine(reading: String, surface: String, pos: PartOfSpeech) throws -> String {
        let validReading = try validateReading(reading)
        let validSurface = try validateSurface(surface)

        // Apple specialty dictionary parser chokes on straight ASCII quotes; strip or replace safely.
        let sanitizedSurface = validSurface.replacingOccurrences(of: "\"", with: "")
        let formattedSurface: String
        if sanitizedSurface.contains(",") || sanitizedSurface.contains(" ") {
            formattedSurface = "“\(sanitizedSurface)”"
        } else {
            formattedSurface = sanitizedSurface
        }

        let line = "\(validReading),\(formattedSurface),\(pos.rawValue)"
        guard line.count <= 127 else {
            throw CSVValidationError.lineTooLong(line.count)
        }
        return line
    }

    public static func generate(from entries: [DictionaryEntry]) -> CSVGenerationOutput {
        var lines: [String] = []
        var skipped: [(id: Int64, reason: String)] = []

        for entry in entries {
            do {
                let line = try formatLine(reading: entry.reading, surface: entry.surface, pos: entry.pos)
                lines.append(line)
            } catch {
                skipped.append((id: entry.id, reason: error.localizedDescription))
            }
        }

        let csv = lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
        return CSVGenerationOutput(csv: csv, includedCount: lines.count, skippedEntries: skipped)
    }
}
