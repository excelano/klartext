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

/// When work on a page must stop. Every loop over a page's elements, attributes,
/// links, text or styles checks it, so a page that would take longer is refused
/// within about one element's work of the limit. Time the device spends asleep
/// does not count.
struct Deadline {
    private let end: SuspendingClock.Instant

    init(_ limit: Duration) {
        end = .now + limit
    }

    func check() throws {
        if SuspendingClock.now >= end { throw RewriteError.unreadableHTML }
    }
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

    package static var holderAttribute: String { markAttribute + "-holder" }
}

extension Klartext {
    /// The cascade layer that keeps a page read-only; its name holds the token, so a
    /// message can neither name it nor add to it, and a rewritten page always has it.
    package static var pageLayer: String { "klartext-\(markToken)-page" }

    package static var readOnlySheet: String {
        "@layer \(pageLayer){*,*::before,*::after{-webkit-user-modify:read-only !important;user-modify:read-only !important;}}"
    }
}
