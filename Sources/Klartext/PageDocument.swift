// PageDocument.swift
// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import SwiftSoup

extension Klartext {
    /// The page a web view loads for `html`: parsed, with `head` put first in the
    /// head the parser found and `viewport` ahead of it when the page sets none,
    /// the remote sources of tracking pixels removed when images are shown, and
    /// written out again, so the web view parses what this parser built.
    package static func pageDocument(
        _ html: String,
        head: String,
        viewport: String,
        showingImages: Bool,
        parse: (String) throws -> Document = { try SwiftSoup.parse($0) }
    ) throws -> String {
        do {
            let document = try parse(html)
            guard let documentHead = document.head() else { throw RewriteError.unreadableHTML }
            try PageTree.align(document)
            if showingImages {
                try TrackingPixel.neutralize(document)
            }
            try documentHead.prepend(head)
            if try document.select("meta[name=viewport]").isEmpty() {
                try documentHead.prepend(viewport)
            }
            return try AnchorRewriter.serialized(document)
        } catch {
            throw RewriteError.unreadableHTML
        }
    }
}

/// Where SwiftSoup's tree of a page could differ from the one WebKit builds from
/// SwiftSoup's output, the page is changed to the form both read the same way.
enum PageTree {
    private static let rawText: Set<String> = ["script", "style", "noembed", "noframes", "plaintext", "xmp"]
    private static let svgIntegrationPoints: Set<String> = ["foreignobject", "desc", "title"]
    private static let mathIntegrationPoints: Set<String> = ["mi", "mo", "mn", "ms", "mtext"]
    private static let htmlEncodings: Set<String> = ["text/html", "application/xhtml+xml"]

    /// Removes every `noscript`, whose content is markup to a parser with scripting
    /// off and text to one with it on, and which WebKit does not display. Removes a
    /// raw text element under `svg` or `math` that holds `<`, which SwiftSoup keeps
    /// as text and WebKit reads as markup. Renames an HTML `image` to the `img`
    /// WebKit's tree builder makes of it.
    static func align(_ document: Document) throws {
        try document.select("noscript").remove()
        for element in try document.select("svg *, math *").array()
        where rawText.contains(element.tagName()) && AnchorRewriter.allText(element).contains("<") {
            try element.remove()
        }
        for image in try document.select("image").array() where try isHTML(image) {
            try image.tagName("img")
        }
    }

    /// Whether an element is parsed as HTML: outside `svg` and `math`, or inside an
    /// HTML integration point of the SVG or MathML element that holds it.
    private static func isHTML(_ element: Element) throws -> Bool {
        let ancestors = element.parents().array()
        for (index, ancestor) in ancestors.enumerated() {
            let name = ancestor.tagName().lowercased()
            if name == "svg" || name == "math" { return false }
            let root = ancestors[(index + 1)...].lazy.map { $0.tagName().lowercased() }.first { $0 == "svg" || $0 == "math" }
            switch root {
            case "svg" where svgIntegrationPoints.contains(name):
                return true
            case "math" where mathIntegrationPoints.contains(name):
                return true
            case "math" where name == "annotation-xml":
                if htmlEncodings.contains(try ancestor.attr("encoding").lowercased()) { return true }
            default:
                break
            }
        }
        return true
    }
}
