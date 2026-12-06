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
            try PageTree.checkLimits(document, rewriting: false)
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
    private static let rawText: Set<String> = ["script", "style", "noembed", "noframes", "plaintext", "xmp", "iframe"]
    private static let foreignRoots: Set<String> = ["svg", "math"]
    private static let integrationPoints: Set<String> = [
        "foreignobject", "desc", "title", "mi", "mo", "mn", "ms", "mtext", "annotation-xml",
    ]

    /// WebKit's HTML parser puts an element or comment that would be deeper than this,
    /// counting `<html>` as 1, beside its parent instead (`maximumHTMLParserDOMTreeDepth`).
    static let maximumDepth = 512

    /// SwiftSoup walks from a node to the root on each change, so the work of preparing
    /// a page grows with the depth of every element it writes out or changes. A page
    /// whose work, as `Limits` counts it, passes this is refused.
    static let maximumWork = 7_000_000

    /// Refuses a page with a node other than text deeper than WebKit builds, where its
    /// tree and SwiftSoup's differ, or with more work than `maximumWork`, in one pass
    /// that stops at the first node past either limit. Only `rewriting` counts the
    /// changes `rewriteAnchors` and `insertLink` make; the view only writes a page out.
    static func checkLimits(_ document: Document, rewriting: Bool) throws {
        try NodeTraversor(Limits(rewriting: rewriting)).traverse(document)
    }

    /// Counts each element as its depth plus a constant for the cost of a change that
    /// does not grow with depth, times how many changes the rewrite makes to it,
    /// writing it out counting as one: a link is stamped, marked, styled and followed by its host, an image may
    /// be locked or followed by a chip, and a form field, an element inside a link or
    /// one with an editable style is changed once.
    private final class Limits: NodeVisitor {
        private let rewriting: Bool
        private var work = 0
        private var anchor: Element?

        init(rewriting: Bool) {
            self.rewriting = rewriting
        }

        func head(_ node: Node, _ depth: Int) throws {
            if depth > PageTree.maximumDepth, !(node is TextNode || node is DataNode) {
                throw RewriteError.unreadableHTML
            }
            guard let element = node as? Element else { return }
            work += (depth + 48) * (rewriting ? changes(element) : 1)
            if work > PageTree.maximumWork { throw RewriteError.unreadableHTML }
            if anchor == nil, element.tagName() == "a" { anchor = element }
        }

        func tail(_ node: Node, _ depth: Int) throws {
            if node === anchor { anchor = nil }
        }

        private func changes(_ element: Element) -> Int {
            switch element.tagName().lowercased() {
            case "a": return 14
            case "img", "image": return 8
            case "input", "textarea": return 3
            default:
                let style = (try? element.attr("style")) ?? ""
                let changed = anchor != nil || element.hasAttr("contenteditable")
                    || style.lowercased().contains("modify") || style.contains("\\")
                return changed ? 3 : 1
            }
        }
    }

    /// Removes every `noscript`, whose content is markup to a parser with scripting
    /// off and text to one with it on, and which WebKit does not display. Removes a
    /// raw text element under `svg` or `math` that holds `<`, which SwiftSoup keeps
    /// as text and WebKit reads as markup. Renames an `image` outside SVG and MathML,
    /// or under an element named like an integration point, to `img`. Returns every
    /// `math` element and every element under one.
    @discardableResult
    static func align(_ document: Document) throws -> [Element] {
        try document.select("noscript").remove()
        var found = Found()
        collect(under: document, Context(), into: &found)
        for element in found.foreignRawText {
            try element.remove()
        }
        for image in found.htmlImages {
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
    private static func collect(under parent: Element, _ context: Context, into found: inout Found) {
        for child in parent.children() {
            let name = child.tagName().lowercased()
            if context.inDrawing, rawText.contains(child.tagName()), AnchorRewriter.allText(child).contains("<") {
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
            collect(under: child, below, into: &found)
        }
    }
}
