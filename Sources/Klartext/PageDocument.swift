// PageDocument.swift
// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import SwiftSoup

extension Klartext {
    /// The page a web view loads for `html`: parsed, without the fonts a rewrite
    /// removes, with `head` put first in the head the parser found and `viewport`
    /// ahead of it when the page sets none, every source of each image `images`
    /// leaves out removed, and written out again, so the web view parses what this
    /// parser built. A page that takes longer than `timeLimit` is refused.
    package static func pageDocument(
        _ html: String,
        head: String,
        viewport: String,
        images: (ImageElement) -> ImageDecision,
        timeLimit: Duration = defaultTimeLimit,
        parse: (String) throws -> Document = { try SwiftSoup.parse($0) }
    ) throws -> PreparedPage {
        do {
            let deadline = Deadline(timeLimit)
            let document = try parse(html)
            try PageTree.checkDepth(document, deadline: deadline)
            guard let documentHead = document.head() else { throw RewriteError.unreadableHTML }
            try PageTree.align(document, deadline: deadline)
            try AnchorRewriter.withoutFonts(document, deadline: deadline)
            let outcome = try PageImages.apply(document, deadline: deadline, images)
            try documentHead.prepend(head)
            if try document.select("meta[name=viewport]").isEmpty() {
                try documentHead.prepend(viewport)
            }
            return PreparedPage(
                html: try AnchorRewriter.serialized(document, from: html),
                trackers: outcome.trackers,
                loadedSources: outcome.loadedSources
            )
        } catch {
            throw RewriteError.unreadableHTML
        }
    }
}

/// Where SwiftSoup's tree of a page could differ from the one WebKit builds from
/// SwiftSoup's output, the page is changed to the form both read the same way.
enum PageTree {
    private static let rawText: Set<String> = ["script", "style", "noembed", "noframes", "plaintext", "xmp", "iframe"]
    private static let foreignRoots: Set<String> = ["svg", "math"]
    private static let integrationPoints: Set<String> = [
        "foreignobject", "desc", "title", "mi", "mo", "mn", "ms", "mtext", "annotation-xml",
    ]

    /// WebKit's HTML parser puts an element or comment that would be deeper than this,
    /// counting `<html>` as 1, beside its parent instead (`maximumHTMLParserDOMTreeDepth`).
    static let maximumDepth = 512

    /// Refuses a page with a node other than text deeper than WebKit builds, where its
    /// tree and SwiftSoup's differ, in one pass that stops at the first such node.
    static func checkDepth(_ document: Document, deadline: Deadline) throws {
        try NodeTraversor(DepthLimit(deadline: deadline)).traverse(document)
    }

    private struct DepthLimit: NodeVisitor {
        let deadline: Deadline

        func head(_ node: Node, _ depth: Int) throws {
            try deadline.check()
            if depth > PageTree.maximumDepth, !(node is TextNode || node is DataNode) {
                throw RewriteError.unreadableHTML
            }
        }

        func tail(_ node: Node, _ depth: Int) throws {}
    }

    /// Removes every `noscript`, whose content is markup to a parser with scripting
    /// off and text to one with it on, and which WebKit does not display. Removes a
    /// raw text element under `svg` or `math` that holds `<`, which SwiftSoup keeps
    /// as text and WebKit reads as markup. Renames an `image` outside SVG and MathML,
    /// or under an element named like an integration point, to `img`. Returns every
    /// `math` element and every element under one.
    @discardableResult
    static func align(_ document: Document, deadline: Deadline) throws -> [Element] {
        try AnchorRewriter.each("noscript", in: document, deadline) { try $0.remove() }
        var found = Found()
        try collect(under: document, Context(), into: &found, deadline: deadline)
        for element in found.foreignRawText {
            try deadline.check()
            try element.remove()
        }
        for image in found.htmlImages {
            try deadline.check()
            try image.tagName("img")
        }
        return found.math
    }

    private struct Context {
        var inDrawing = false
        var inMath = false
        var imageIsHTML = true
    }

    private struct Found {
        var foreignRawText: [Element] = []
        var htmlImages: [Element] = []
        var math: [Element] = []
    }

    /// One walk down the page, in document order, that knows at each element whether
    /// an `svg` or `math` is above it, whether it is in MathML, and whether an `image`
    /// there is HTML, so its cost grows with the number of elements alone.
    private static func collect(under parent: Element, _ context: Context, into found: inout Found, deadline: Deadline) throws {
        for child in parent.children() {
            try deadline.check()
            let name = child.tagName().lowercased()
            if context.inDrawing, rawText.contains(child.tagName()), try AnchorRewriter.allText(child, deadline: deadline).contains("<") {
                found.foreignRawText.append(child)
            }
            if name == "image", context.imageIsHTML {
                found.htmlImages.append(child)
            }
            let inMath = context.inMath || name == "math"
            if inMath {
                found.math.append(child)
            }
            var below = context
            below.inDrawing = context.inDrawing || foreignRoots.contains(name)
            below.inMath = inMath
            if integrationPoints.contains(name) {
                below.imageIsHTML = true
            } else if foreignRoots.contains(name) {
                below.imageIsHTML = false
            }
            try collect(under: child, below, into: &found, deadline: deadline)
        }
    }
}
