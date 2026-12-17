// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import Foundation
import SwiftSoup

enum HiddenElements {

    private static let voidElements: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "source", "track", "wbr",
    ]
    private static let rawTextElements: Set<String> = ["script", "style"]

    private struct OpenElement {
        let name: String
        let hidden: Bool
        let start: Int
    }

    private enum Markup {
        case tag(closing: Bool, name: String, attributes: Range<Int>)
        case other
    }

    static func removed(from html: String) -> String {
        let bytes = Array(html.utf8)
        var open: [OpenElement] = []
        var hiddenRanges: [Range<Int>] = []
        var at = 0
        while let start = bytes[at...].firstIndex(of: ascii("<")) {
            let (markup, next) = self.markup(bytes, at: start)
            at = next
            guard case let .tag(closing, name, attributes) = markup else { continue }
            if closing {
                guard let index = open.lastIndex(where: { $0.name == name }) else { continue }
                if open[index].hidden {
                    hiddenRanges.append(open[index].start..<at)
                }
                open.removeSubrange(index...)
            } else if !voidElements.contains(name), !rawTextElements.contains(name) {
                open.append(OpenElement(name: name, hidden: hides(bytes[attributes]), start: start))
            }
        }
        guard !hiddenRanges.isEmpty else { return html }

        var kept: [UInt8] = []
        kept.reserveCapacity(bytes.count)
        var from = 0
        for range in hiddenRanges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if range.lowerBound >= from {
                kept += bytes[from..<range.lowerBound]
            }
            from = max(from, range.upperBound)
        }
        kept += bytes[from...]
        return String(decoding: kept, as: UTF8.self)
    }

    private static func hides(_ attributes: ArraySlice<UInt8>) -> Bool {
        var style: String?
        var hidden = false
        eachAttribute(attributes) { name, value in
            if name == "style", style == nil {
                let raw = String(decoding: value ?? [], as: UTF8.self)
                style = (try? Entities.unescape(raw)) ?? raw
            } else if name == "hidden" {
                hidden = true
            }
        }
        return hidden || hides(style: style ?? "")
    }

    private static func hides(style: String) -> Bool {
        style.split(separator: ";").contains { declaration in
            guard let colon = declaration.firstIndex(of: ":") else { return false }
            let property = declaration[..<colon].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let value = withoutImportant(declaration[declaration.index(after: colon)...].lowercased())
            switch property {
            case "display": return value == "none"
            case "visibility": return value == "hidden"
            case "opacity": return isZero(value.hasSuffix("%") ? String(value.dropLast()) : value)
            case "font-size": return isZero(String(value.reversed().drop(while: { $0.isASCII && ($0.isLetter || $0 == "%") }).reversed()))
            default: return false
            }
        }
    }

    private static func withoutImportant(_ value: String) -> String {
        var value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasSuffix("important") {
            let rest = value.dropLast("important".count).trimmingCharacters(in: .whitespacesAndNewlines)
            if rest.hasSuffix("!") {
                value = rest.dropLast().trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return value
    }

    private static func isZero(_ number: String) -> Bool {
        let number = number.trimmingCharacters(in: .whitespacesAndNewlines)
        guard number.range(of: #"^[+-]?([0-9]+(\.[0-9]*)?|\.[0-9]+)([eE][+-]?[0-9]+)?$"#, options: .regularExpression) != nil else {
            return false
        }
        return Double(number) == 0
    }

    private static func markup(_ bytes: [UInt8], at start: Int) -> (Markup, Int) {
        let rest = bytes[start...]
        if rest.starts(with: "<!--".utf8) {
            return (.other, find(Array("-->".utf8), in: bytes, from: start + 4).map { $0 + 3 } ?? bytes.count)
        }
        if rest.starts(with: "<!".utf8) || rest.starts(with: "<?".utf8) {
            return (.other, endOfBracket(bytes, from: start))
        }
        let closing = start + 1 < bytes.count && bytes[start + 1] == ascii("/")
        let nameStart = start + (closing ? 2 : 1)
        guard nameStart < bytes.count, isLetter(bytes[nameStart]) else {
            return (.other, start + 1)
        }
        let nameEnd = bytes[nameStart...].firstIndex { !isLetter($0) && !isDigit($0) } ?? bytes.count
        let name = String(decoding: bytes[nameStart..<nameEnd].map(lowercased), as: UTF8.self)
        let end = tagEnd(bytes, from: nameEnd)
        var next = min(end + 1, bytes.count)
        if !closing, rawTextElements.contains(name) {
            next = find(Array("</\(name)".utf8), in: bytes, from: next, ignoringCase: true) ?? bytes.count
        }
        return (.tag(closing: closing, name: name, attributes: nameEnd..<end), next)
    }

    private static func tagEnd(_ bytes: [UInt8], from: Int) -> Int {
        var quote: UInt8?
        var previous = ascii(" ")
        for at in from..<bytes.count {
            let byte = bytes[at]
            if let open = quote {
                if byte == open { quote = nil }
            } else if byte == ascii(">") {
                return at
            } else if byte == ascii("\"") || byte == ascii("'"), previous == ascii("=") {
                quote = byte
            }
            if quote == nil, !isSpace(byte) {
                previous = byte
            }
        }
        return bytes.count
    }

    private static func eachAttribute(_ attributes: ArraySlice<UInt8>, _ each: (String, ArraySlice<UInt8>?) -> Void) {
        var at = attributes.startIndex
        let end = attributes.endIndex
        while at < end {
            while at < end, isSpace(attributes[at]) || attributes[at] == ascii("/") { at += 1 }
            let nameStart = at
            while at < end, attributes[at] != ascii("="), attributes[at] != ascii("/"), !isSpace(attributes[at]) { at += 1 }
            let name = String(decoding: attributes[nameStart..<at].map(lowercased), as: UTF8.self)
            while at < end, isSpace(attributes[at]) { at += 1 }
            guard at < end, attributes[at] == ascii("=") else {
                if !name.isEmpty { each(name, nil) }
                continue
            }
            at += 1
            while at < end, isSpace(attributes[at]) { at += 1 }
            if at < end, attributes[at] == ascii("\"") || attributes[at] == ascii("'") {
                let quote = attributes[at]
                let valueStart = at + 1
                let valueEnd = attributes[valueStart...].firstIndex(of: quote) ?? end
                each(name, attributes[valueStart..<valueEnd])
                at = min(valueEnd + 1, end)
            } else {
                let valueStart = at
                while at < end, !isSpace(attributes[at]) { at += 1 }
                each(name, attributes[valueStart..<at])
            }
        }
    }

    private static func endOfBracket(_ bytes: [UInt8], from: Int) -> Int {
        bytes[from...].firstIndex(of: ascii(">")).map { $0 + 1 } ?? bytes.count
    }

    private static func find(_ needle: [UInt8], in bytes: [UInt8], from: Int, ignoringCase: Bool = false) -> Int? {
        guard from <= bytes.count, bytes.count - from >= needle.count else { return nil }
        return (from...(bytes.count - needle.count)).first { start in
            zip(bytes[start..<(start + needle.count)], needle).allSatisfy {
                ignoringCase ? lowercased($0) == lowercased($1) : $0 == $1
            }
        }
    }

    private static func ascii(_ character: Unicode.Scalar) -> UInt8 { UInt8(character.value) }
    private static func isLetter(_ byte: UInt8) -> Bool { (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte) }
    private static func isDigit(_ byte: UInt8) -> Bool { (0x30...0x39).contains(byte) }
    private static func isSpace(_ byte: UInt8) -> Bool { [0x20, 0x09, 0x0A, 0x0C, 0x0D].contains(byte) }
    private static func lowercased(_ byte: UInt8) -> UInt8 { (0x41...0x5A).contains(byte) ? byte + 0x20 : byte }
}
