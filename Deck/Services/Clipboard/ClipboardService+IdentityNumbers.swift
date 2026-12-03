// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import AVFoundation
import Carbon
import CoreGraphics

extension ClipboardService {
    // MARK: - Identity Number Detection

    private static let identityKeywordHints: [String] = [
        "passport", "护照", "id card", "identity", "id number", "身份证", "证件", "证件号",
        "ssn", "social security", "itin", "tax id", "tax number", "税号"
    ]

    func containsIdentityNumber(_ text: String) -> Bool {
        let sample: String
        if let end = text.index(text.startIndex, offsetBy: 8000, limitedBy: text.endIndex),
           end != text.endIndex {
            sample = String(text[..<end])
        } else {
            sample = text
        }

        guard !sample.isEmpty else { return false }

        // High-confidence rules first: low false-positive rate, so keep blocking even in log-like text
        if containsChinaID(in: sample) { return true }
        if containsTaiwanID(in: sample) { return true }
        if containsHongKongID(in: sample) { return true }
        if containsGermanTaxId(in: sample) { return true }

        // Low-confidence rules go through context checks to avoid false positives on random tokens / error codes
        if containsUSSSNorITIN(in: sample) { return true }
        if containsPassportNumber(in: sample) { return true }
        return false
    }

    private func containsChinaID(in text: String) -> Bool {
        let pattern18 = #"(?<!\d)[1-9]\d{5}(?:18|19|20)\d{2}(?:0[1-9]|1[0-2])(?:0[1-9]|[12]\d|3[01])\d{3}[\dXx](?!\d)"#
        let pattern15 = #"(?<!\d)[1-9]\d{7}(?:0[1-9]|1[0-2])(?:0[1-9]|[12]\d|3[01])\d{3}(?!\d)"#

        for candidate in regexMatches(pattern18, in: text) {
            if isValidChinaID18(candidate) { return true }
        }
        for candidate in regexMatches(pattern15, in: text) {
            if isValidChinaID15(candidate) { return true }
        }
        return false
    }

    private func isValidChinaID18(_ value: String) -> Bool {
        let cleaned = value.uppercased()
        guard cleaned.count == 18 else { return false }
        let chars = Array(cleaned)
        let body = String(chars.prefix(17))
        guard body.allSatisfy({ $0.isNumber }) else { return false }
        let checkChar = chars[17]

        guard let date = chinaIDDate(from: cleaned, is18: true) else { return false }
        let year = Calendar.current.component(.year, from: date)
        guard year >= 1900 && year <= 2099 else { return false }

        let weights = [7, 9, 10, 5, 8, 4, 2, 1, 6, 3, 7, 9, 10, 5, 8, 4, 2]
        let mapping: [Character] = ["1", "0", "X", "9", "8", "7", "6", "5", "4", "3", "2"]
        var sum = 0
        for (index, char) in body.enumerated() {
            guard let digit = char.wholeNumberValue else { return false }
            sum += digit * weights[index]
        }
        let mod = sum % 11
        return mapping[mod] == checkChar
    }

    private func isValidChinaID15(_ value: String) -> Bool {
        let cleaned = value
        guard cleaned.count == 15 else { return false }
        guard cleaned.allSatisfy({ $0.isNumber }) else { return false }
        guard let date = chinaIDDate(from: cleaned, is18: false) else { return false }
        let year = Calendar.current.component(.year, from: date)
        return year >= 1900 && year <= 2099
    }

    private func chinaIDDate(from value: String, is18: Bool) -> Date? {
        let start = value.index(value.startIndex, offsetBy: is18 ? 6 : 6)
        let end = value.index(start, offsetBy: is18 ? 8 : 6)
        let dateStr = String(value[start..<end])

        let yearStr: String
        let monthStr: String
        let dayStr: String

        if is18 {
            yearStr = String(dateStr.prefix(4))
            monthStr = String(dateStr.dropFirst(4).prefix(2))
            dayStr = String(dateStr.suffix(2))
        } else {
            yearStr = "19" + String(dateStr.prefix(2))
            monthStr = String(dateStr.dropFirst(2).prefix(2))
            dayStr = String(dateStr.suffix(2))
        }

        guard let year = Int(yearStr),
              let month = Int(monthStr),
              let day = Int(dayStr) else {
            return nil
        }

        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        return Calendar.current.date(from: components)
    }

    private func containsTaiwanID(in text: String) -> Bool {
        let pattern = #"(?<![A-Za-z0-9])[A-Z][12]\d{8}(?!\d)"#
        for candidate in regexMatches(pattern, in: text.uppercased()) {
            if isValidTaiwanID(candidate) { return true }
        }
        return false
    }

    private func isValidTaiwanID(_ value: String) -> Bool {
        let upper = value.uppercased()
        guard upper.count == 10 else { return false }
        let chars = Array(upper)
        guard let mapping = Self.taiwanLetterMapping[chars[0]] else { return false }
        guard chars[1] == "1" || chars[1] == "2" else { return false }
        let digits = chars.dropFirst().compactMap { $0.wholeNumberValue }
        guard digits.count == 9 else { return false }

        let tens = mapping / 10
        let ones = mapping % 10
        let weights = [8, 7, 6, 5, 4, 3, 2, 1, 1]
        var sum = tens * 1 + ones * 9
        for (digit, weight) in zip(digits, weights) {
            sum += digit * weight
        }
        return sum % 10 == 0
    }

    private static let taiwanLetterMapping: [Character: Int] = [
        "A": 10, "B": 11, "C": 12, "D": 13, "E": 14, "F": 15, "G": 16, "H": 17,
        "I": 34, "J": 18, "K": 19, "L": 20, "M": 21, "N": 22, "O": 35, "P": 23,
        "Q": 24, "R": 25, "S": 26, "T": 27, "U": 28, "V": 29, "W": 32, "X": 30,
        "Y": 31, "Z": 33
    ]

    private func containsHongKongID(in text: String) -> Bool {
        let pattern = #"(?<![A-Za-z0-9])[A-Z]{1,2}\d{6}\(?[0-9A]\)?(?![A-Za-z0-9])"#
        for candidate in regexMatches(pattern, in: text.uppercased()) {
            if isValidHongKongID(candidate) { return true }
        }
        return false
    }

    private func isValidHongKongID(_ value: String) -> Bool {
        let cleaned = value.uppercased()
            .replacingOccurrences(of: "(", with: "")
            .replacingOccurrences(of: ")", with: "")
            .replacingOccurrences(of: " ", with: "")
        guard cleaned.count == 8 || cleaned.count == 9 else { return false }

        let chars = Array(cleaned)
        let letterCount = cleaned.count - 7
        guard letterCount == 1 || letterCount == 2 else { return false }

        var sum = 0
        let letters = chars.prefix(letterCount)
        let digitsPart = chars.dropFirst(letterCount)

        let weights = [9, 8, 7, 6, 5, 4, 3, 2, 1]
        var index = 0

        if letterCount == 1 {
            sum += 36 * weights[index]
            index += 1
        }

        for letter in letters {
            guard let value = hongKongLetterValue(letter) else { return false }
            sum += value * weights[index]
            index += 1
        }

        guard digitsPart.count == 7 else { return false }
        for char in digitsPart.prefix(6) {
            guard let digit = char.wholeNumberValue else { return false }
            sum += digit * weights[index]
            index += 1
        }

        guard let checkChar = digitsPart.last else { return false }
        let checkValue = checkChar == "A" ? 10 : checkChar.wholeNumberValue ?? -1
        guard checkValue >= 0 else { return false }
        sum += checkValue * weights[index]

        return sum % 11 == 0
    }

    private func hongKongLetterValue(_ char: Character) -> Int? {
        guard let scalar = char.unicodeScalars.first else { return nil }
        let value = Int(scalar.value) - Int(UnicodeScalar("A").value) + 10
        return (10...35).contains(value) ? value : nil
    }

    private func containsUSSSNorITIN(in text: String) -> Bool {
        let pattern = #"(?<!\d)\d{3}[- ]?\d{2}[- ]?\d{4}(?!\d)"#
        let matches = regexMatchesWithRanges(pattern, in: text)
        guard !matches.isEmpty else { return false }

        let lowercased = text.lowercased()
        for match in matches {
            if !isValidUSSSNorITIN(match.value) { continue }
            if !hasIdentityKeyword(around: match.range, in: lowercased),
               !isStandaloneMatch(match.range, in: text) {
                continue
            }
            return true
        }
        return false
    }

    private func isValidUSSSNorITIN(_ value: String) -> Bool {
        let digits = value.filter { $0.isNumber }
        guard digits.count == 9 else { return false }
        guard let area = Int(digits.prefix(3)),
              let group = Int(digits.dropFirst(3).prefix(2)),
              let serial = Int(digits.suffix(4)) else { return false }

        if area == 0 || group == 0 || serial == 0 { return false }

        if area == 666 { return false }
        if area >= 900 {
            // Treat 900-999 as ITIN only when 4th digit is 7-9
            let fourth = digits[digits.index(digits.startIndex, offsetBy: 3)]
            guard let fourthDigit = fourth.wholeNumberValue, fourthDigit >= 7 else {
                return false
            }
            return true
        }

        return true
    }

    private func containsGermanTaxId(in text: String) -> Bool {
        let pattern = #"(?<!\d)\d{11}(?!\d)"#
        for candidate in regexMatches(pattern, in: text) {
            if isValidGermanTaxId(candidate) { return true }
        }
        return false
    }

    private func isValidGermanTaxId(_ value: String) -> Bool {
        let digits = value.filter { $0.isNumber }
        guard digits.count == 11 else { return false }
        guard digits.first != "0" else { return false }
        if Set(digits).count == 1 { return false }

        var p = 10
        let chars = Array(digits)
        for char in chars.prefix(10) {
            guard let digit = char.wholeNumberValue else { return false }
            var sum = (digit + p) % 10
            if sum == 0 { sum = 10 }
            p = (2 * sum) % 11
        }
        var check = 11 - p
        if check == 10 { check = 0 }
        if check == 11 { check = 0 }

        guard let last = chars.last?.wholeNumberValue else { return false }
        return check == last
    }

    private func containsPassportNumber(in text: String) -> Bool {
        let upper = text.uppercased()
        let lower = text.lowercased()

        let chinaPattern = #"(?<![A-Za-z0-9])[EGPDS]\d{8}(?!\d)"#
        for match in regexMatchesWithRanges(chinaPattern, in: upper) {
            if !hasIdentityKeyword(around: match.range, in: lower),
               !isStandaloneMatch(match.range, in: upper) {
                continue
            }
            return true
        }

        let genericPattern = #"(?<![A-Za-z0-9])[A-Z0-9]{6,9}(?![A-Za-z0-9])"#
        for match in regexMatchesWithRanges(genericPattern, in: upper) {
            let candidate = match.value
            if candidate.rangeOfCharacter(from: .letters) != nil,
               candidate.rangeOfCharacter(from: .decimalDigits) != nil {
                if !hasIdentityKeyword(around: match.range, in: lower),
                   !isStandaloneMatch(match.range, in: upper) {
                    continue
                }
                return true
            }
        }
        return false
    }

    private static let regexCache = NSCache<NSString, NSRegularExpression>()

    private struct RegexMatchWithRange {
        let value: String
        let range: NSRange
    }

    private func regexMatches(_ pattern: String, in text: String) -> [String] {
        let key = pattern as NSString
        let regex: NSRegularExpression
        if let cached = Self.regexCache.object(forKey: key) {
            regex = cached
        } else {
            guard let compiled = try? NSRegularExpression(pattern: pattern) else { return [] }
            Self.regexCache.setObject(compiled, forKey: key)
            regex = compiled
        }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            guard let range = Range(match.range, in: text) else { return nil }
            return String(text[range])
        }
    }

    private func regexMatchesWithRanges(_ pattern: String, in text: String) -> [RegexMatchWithRange] {
        let key = pattern as NSString
        let regex: NSRegularExpression
        if let cached = Self.regexCache.object(forKey: key) {
            regex = cached
        } else {
            guard let compiled = try? NSRegularExpression(pattern: pattern) else { return [] }
            Self.regexCache.setObject(compiled, forKey: key)
            regex = compiled
        }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            guard let stringRange = Range(match.range, in: text) else { return nil }
            return RegexMatchWithRange(value: String(text[stringRange]), range: match.range)
        }
    }

    private func hasIdentityKeyword(around matchRange: NSRange, in lowercasedText: String, window: Int = 24) -> Bool {
        let ns = lowercasedText as NSString
        guard ns.length > 0 else { return false }
        let start = max(0, matchRange.location - window)
        let end = min(ns.length, matchRange.location + matchRange.length + window)
        guard end > start else { return false }
        let nearby = ns.substring(with: NSRange(location: start, length: end - start))
        return Self.identityKeywordHints.contains { nearby.contains($0) }
    }

    private func isStandaloneMatch(_ matchRange: NSRange, in text: String) -> Bool {
        let ns = text as NSString
        guard ns.length >= matchRange.location + matchRange.length else { return false }

        let left = ns.substring(to: matchRange.location)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let right = ns.substring(from: matchRange.location + matchRange.length)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return left.isEmpty && right.isEmpty
    }
}
