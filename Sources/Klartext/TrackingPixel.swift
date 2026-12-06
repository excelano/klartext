// TrackingPixel.swift
// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import Foundation
import SwiftSoup

enum TrackingPixel {
    static let maximumArea = 25.0

    /// Removes the remote sources of every image that is a tracking pixel, an HTML
    /// `img` or an SVG `image`, leaving the element and its local sources.
    static func neutralize(_ document: Document, deadline: Deadline) throws {
        for image in try document.select("img, image").array() {
            try deadline.check()
            var attributes: [String: String] = [:]
            for attribute in image.getAttributes()?.asList() ?? [] where attributes[attribute.getKey().lowercased()] == nil {
                attributes[attribute.getKey().lowercased()] = attribute.getValue()
            }
            guard isTrackingPixel(attributes) else { continue }
            for name in ["src", "href", "xlink:href"] {
                if let source = attributes[name], remote(source) {
                    try image.removeAttr(name)
                }
            }
            if let set = attributes["srcset"], set.split(separator: ",").contains(where: remote) {
                try image.removeAttr("srcset")
            }
        }
    }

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

    private static func remote<S: StringProtocol>(_ source: S) -> Bool {
        let source = source.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return source.hasPrefix("http://") || source.hasPrefix("https://")
    }
}
