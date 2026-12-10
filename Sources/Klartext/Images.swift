// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import Foundation
import SwiftSoup

public enum ImageDecision: Sendable, Hashable {
    case load
    case leave
    case tracker

    package static func remoteContent(allowed: Bool) -> @Sendable (ImageElement) -> ImageDecision {
        { image in PageImages.isTrackingPixel(image.attributes) ? .tracker : allowed ? .load : .leave }
    }
}

public struct ImageElement: Sendable, Hashable {
    public let tag: String
    public let attributes: [String: String]
    public let sources: [String]

    public init(tag: String, attributes: [String: String], sources: [String]) {
        self.tag = tag
        self.attributes = attributes
        self.sources = sources
    }
}

package struct PreparedPage: Sendable, Equatable {
    package let html: String
    package let trackers: Int
    package let loadedSources: [String]
}

enum PageImages {
    struct Outcome {
        var trackers = 0
        var loadedSources: [String] = []
    }

    private static let sourceAttributes = ["src", "srcset", "href", "xlink:href"]

    static func apply(_ document: Document, deadline: Deadline, _ decide: (ImageElement) -> ImageDecision) throws -> Outcome {
        var outcome = Outcome()
        var inPicture = Set<ObjectIdentifier>()
        for picture in try document.select("picture").array() {
            try deadline.check()
            let children = picture.children().array()
            let parts = children.filter { $0.tagName().lowercased() == "source" }
            let fallback = children.first { $0.tagName().lowercased() == "img" }
            if let fallback {
                inPicture.insert(ObjectIdentifier(fallback))
            }
            try judge("picture", attributes: attributes(of: fallback ?? picture), parts: parts + [fallback].compactMap { $0 }, decide, &outcome)
        }
        for image in try document.select("img, image").array() where !inPicture.contains(ObjectIdentifier(image)) {
            try deadline.check()
            try judge(image.tagName().lowercased(), attributes: attributes(of: image), parts: [image], decide, &outcome)
        }
        return outcome
    }

    private static func judge(
        _ tag: String,
        attributes: [String: String],
        parts: [Element],
        _ decide: (ImageElement) -> ImageDecision,
        _ outcome: inout Outcome
    ) throws {
        let sources = try parts.flatMap(Self.sources)
        guard sources.contains(where: { !embedded($0) }) else { return }
        switch decide(ImageElement(tag: tag, attributes: attributes, sources: sources)) {
        case .load:
            outcome.loadedSources += sources.filter { !embedded($0) }
        case .leave:
            try strip(parts)
        case .tracker:
            try strip(parts)
            outcome.trackers += 1
        }
    }

    private static func strip(_ parts: [Element]) throws {
        for part in parts {
            for name in sourceAttributes {
                try part.removeAttr(name)
            }
        }
    }

    private static func sources(of element: Element) throws -> [String] {
        let names: [String]
        switch element.tagName().lowercased() {
        case "img": names = ["src", "srcset"]
        case "source": names = ["srcset"]
        default: names = ["href", "xlink:href"]
        }
        return try names.flatMap { name -> [String] in
            guard element.hasAttr(name) else { return [] }
            let value = try element.attr(name)
            if name == "srcset" { return candidates(value) }
            let url = value.trimmingCharacters(in: htmlSpace)
            return url.isEmpty ? [] : [url]
        }
    }

    private static func attributes(of element: Element) -> [String: String] {
        var attributes: [String: String] = [:]
        for attribute in element.getAttributes()?.asList() ?? [] where attributes[attribute.getKey().lowercased()] == nil {
            attributes[attribute.getKey().lowercased()] = attribute.getValue()
        }
        return attributes
    }

    private static func embedded(_ source: String) -> Bool {
        let source = source.lowercased()
        return source.hasPrefix("cid:") || source.hasPrefix("data:")
    }

    private static let htmlSpace = CharacterSet(charactersIn: " \t\n\u{0C}\r")

    static func candidates(_ srcset: String) -> [String] {
        let characters = Array(srcset.unicodeScalars)
        let isSpace = { (scalar: Unicode.Scalar) in htmlSpace.contains(scalar) }
        var urls: [String] = []
        var index = 0
        while true {
            while index < characters.count, isSpace(characters[index]) || characters[index] == "," {
                index += 1
            }
            guard index < characters.count else { return urls }
            let start = index
            while index < characters.count, !isSpace(characters[index]) {
                index += 1
            }
            var url = characters[start..<index]
            if url.last == "," {
                while url.last == "," {
                    url.removeLast()
                }
            } else {
                var inParentheses = false
                while index < characters.count {
                    let scalar = characters[index]
                    index += 1
                    if inParentheses {
                        inParentheses = scalar != ")"
                    } else if scalar == "(" {
                        inParentheses = true
                    } else if scalar == "," {
                        break
                    }
                }
            }
            urls.append(String(String.UnicodeScalarView(url)))
        }
    }

    static let maximumArea = 25.0

    static func isTrackingPixel(_ attributes: [String: String]) -> Bool {
        if let width = attributes["width"].flatMap(pixels),
           let height = attributes["height"].flatMap(pixels),
           width * height <= maximumArea {
            return true
        }
        return (attributes["style"] ?? "")
            .split(separator: ";")
            .contains { declaration in
                let pair = declaration.split(separator: ":", maxSplits: 1)
                guard pair.count == 2 else { return false }
                let value = pair[1].trimmingCharacters(in: .whitespaces).lowercased()
                switch pair[0].trimmingCharacters(in: .whitespaces).lowercased() {
                case "width", "height", "max-width", "max-height":
                    return pixels(value).map { $0 <= 1 } ?? false
                case "display":
                    return value == "none"
                case "visibility":
                    return value == "hidden"
                default:
                    return false
                }
            }
    }

    private static func pixels(_ length: String) -> Double? {
        let length = length.trimmingCharacters(in: .whitespaces)
        let number = length.hasSuffix("px") ? String(length.dropLast(2)) : length
        return Double(number.trimmingCharacters(in: .whitespaces))
    }
}
