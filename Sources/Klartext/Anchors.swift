// Anchors.swift
// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import Foundation

public struct AnchorFacts: Sendable, Equatable {
    public let index: Int
    public let href: String
    public let text: String
    public let holdsElement: Bool
    public let holdsImage: Bool

    public init(index: Int, href: String, text: String, holdsElement: Bool, holdsImage: Bool) {
        self.index = index
        self.href = href
        self.text = text
        self.holdsElement = holdsElement
        self.holdsImage = holdsImage
    }
}

public enum AnchorRewrite: Sendable, Equatable {
    case leave
    case mark(after: String?)
    case lock
    case replaceText(String, marked: Bool = false)
}

public enum RewriteError: Error, Sendable, Equatable {
    case unreadableHTML
}

public struct AnchorMarkStyle: Sendable, Equatable {
    public var color: UInt32
    public var afterMinimumSize: Int
    public var badge: Badge

    public struct Badge: Sendable, Equatable {
        public var size: Int
        public var fill: UInt32
        public var ink: UInt32

        public init(size: Int = 20, fill: UInt32 = 0xFFD600, ink: UInt32 = 0x212121) {
            self.size = size
            self.fill = fill
            self.ink = ink
        }
    }

    public init(color: UInt32 = 0xC62828, afterMinimumSize: Int = 15, badge: Badge = Badge()) {
        self.color = color
        self.afterMinimumSize = afterMinimumSize
        self.badge = badge
    }
}

extension Klartext {
    package static let markToken: String = {
        let hex = UUID().uuidString.lowercased().filter { $0 != "-" }
        return String(hex.prefix(16))
    }()

    package static var markAttribute: String { "data-klartext-" + markToken }

    package static var judgedTextAttribute: String { markAttribute + "-text" }
}

extension Klartext {
    /// The cascade layer that keeps a page read-only; its name holds the token, so a
    /// message can neither name it nor add to it, and a rewritten page always has it.
    package static var pageLayer: String { "klartext-\(markToken)-page" }

    package static var readOnlySheet: String {
        "@layer \(pageLayer){*,*::before,*::after{-webkit-user-modify:read-only !important;user-modify:read-only !important;}}"
    }

    /// Puts `head` at the start of the document's real head. Text that only looks
    /// like a head tag, in a comment, a doctype or an attribute value before it, is
    /// skipped. A page with no `<html>` or `<head>` at all is wrapped as a fragment.
    package static func inserting(_ head: String, intoHeadOf html: String) -> String {
        var reader = HeadReader(Array(html.utf8))
        let offset: Int
        let content: String
        reader.skipProlog()
        if reader.atTag("html") {
            reader.skipTag()
            reader.skipProlog()
        }
        if reader.atTag("head") {
            reader.skipTag()
            (offset, content) = (reader.position, head)
        } else {
            let lowered = html.lowercased()
            guard lowered.contains("<html") || lowered.contains("<head") else {
                return "<!DOCTYPE html><html><head>\(head)</head><body>\(html)</body></html>"
            }
            (offset, content) = (reader.position, "<head>\(head)</head>")
        }
        let index = html.utf8.index(html.utf8.startIndex, offsetBy: offset)
        return String(html[..<index]) + content + String(html[index...])
    }
}

/// Reads the start of a page the way the HTML tokenizer does, as far as the head.
private struct HeadReader {
    private let bytes: [UInt8]
    private(set) var position = 0

    init(_ bytes: [UInt8]) {
        self.bytes = bytes
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { position = 3 }
    }

    private func at(_ text: String) -> Bool {
        let wanted = Array(text.utf8)
        guard position + wanted.count <= bytes.count else { return false }
        return zip(bytes[position...], wanted).allSatisfy { Self.lower($0) == $1 }
    }

    private static func lower(_ byte: UInt8) -> UInt8 {
        (0x41...0x5A).contains(byte) ? byte + 0x20 : byte
    }

    private static func isSpace(_ byte: UInt8) -> Bool {
        [0x09, 0x0A, 0x0C, 0x0D, 0x20].contains(byte)
    }

    /// Skips whitespace, comments, the doctype and other markup declarations.
    mutating func skipProlog() {
        while position < bytes.count {
            if Self.isSpace(bytes[position]) {
                position += 1
            } else if at("<!--") {
                position += 4
                if at(">") { position += 1; continue }
                if at("->") { position += 2; continue }
                while position < bytes.count, !at("-->"), !at("--!>") { position += 1 }
                position = min(bytes.count, position + (at("--!>") ? 4 : 3))
            } else if at("<!") || at("<?") {
                while position < bytes.count, bytes[position] != UInt8(ascii: ">") { position += 1 }
                position = min(bytes.count, position + 1)
            } else {
                return
            }
        }
    }

    func atTag(_ name: String) -> Bool {
        guard at("<" + name) else { return false }
        let after = position + 1 + name.utf8.count
        return after >= bytes.count || Self.isSpace(bytes[after]) || [UInt8(ascii: "/"), UInt8(ascii: ">")].contains(bytes[after])
    }

    /// Skips a start tag, with quoted attribute values that may hold `>`.
    mutating func skipTag() {
        position += 1
        while position < bytes.count {
            let byte = bytes[position]
            if byte == UInt8(ascii: ">") {
                position += 1
                return
            }
            position += 1
            guard byte == UInt8(ascii: "=") else { continue }
            while position < bytes.count, Self.isSpace(bytes[position]) { position += 1 }
            guard position < bytes.count, [UInt8(ascii: "\""), UInt8(ascii: "'")].contains(bytes[position]) else { continue }
            let quote = bytes[position]
            position += 1
            while position < bytes.count, bytes[position] != quote { position += 1 }
            position = min(bytes.count, position + 1)
        }
    }
}
