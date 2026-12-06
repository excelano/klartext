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
