// AnchorRewriter.swift
// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import Foundation
import SwiftSoup

enum AnchorRewriter {
    private static let unreachable = "iframe, object, embed"
    private static let rawText: Set<String> = ["script", "style", "iframe", "noembed", "noframes", "plaintext", "xmp"]
    private static let chipStyle = "display: block; margin: 4px 0; font: 15px sans-serif"

    static func rewrite(_ html: String, style: AnchorMarkStyle, _ decide: (AnchorFacts) -> AnchorRewrite) -> String {
        guard let document = try? SwiftSoup.parse(html) else { return html }
        do {
            try neutralize(document)
            let anchors = try document.select("a[href]").array()
            let facts = try anchors.enumerated().map { index, anchor in try Self.facts(anchor, index: index) }
            let writer = MarkWriter(style: style, body: document.body() ?? document)
            for (anchor, facts) in zip(anchors, facts) {
                try writer.apply(decide(facts), to: anchor, index: facts.index)
            }
            if writer.marked, let head = document.head() {
                let sheet = try Element(Tag.valueOf("style"), "")
                try sheet.appendChild(DataNode(Array(writer.sheet.utf8), []))
                try head.prependChild(sheet)
            }
            return try serialized(document)
        } catch {
            return html
        }
    }

    static func insertLink(_ html: String, afterImageWithSource source: String, href: String, text: String) -> String {
        guard isWebAddress(href), let document = try? SwiftSoup.parse(html) else { return html }
        do {
            let wanted = source.trimmingCharacters(in: .whitespacesAndNewlines)
            let images = try document.select("img[src]").array().filter {
                try $0.attr("src").trimmingCharacters(in: .whitespacesAndNewlines) == wanted
            }
            guard !images.isEmpty else { return html }
            var placed: [Element] = []
            for image in images {
                let after = outermostLink(of: image) ?? image
                guard !placed.contains(where: { $0 === after }) else { continue }
                placed.append(after)
                let link = try Element(Tag.valueOf("a"), "").attr("href", href)
                try link.appendChild(TextNode(text, nil))
                let chip = try Element(Tag.valueOf("span"), "").attr("style", chipStyle)
                try chip.appendChild(TextNode("⧉ ", nil))
                try chip.appendChild(link)
                try after.after(chip)
            }
            return try serialized(document)
        } catch {
            return html
        }
    }

    private static func isWebAddress(_ href: String) -> Bool {
        let lowered = href.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return ["https:", "http:"].contains { lowered.hasPrefix($0) && lowered.count > $0.count }
    }

    private static func outermostLink(of element: Element) -> Element? {
        element.parents().array().last { $0.tagName() == "a" }
    }

    private static func neutralize(_ document: Document) throws {
        for element in try document.getAllElements().array() {
            for attribute in element.getAttributes()?.asList() ?? [] {
                let key = attribute.getKey()
                if key.lowercased().hasPrefix("data-klartext-") {
                    try element.removeAttr(key)
                }
            }
        }
        try document.select(unreachable).remove()
        try document.select("img[usemap]").removeAttr("usemap")
        try document.select("template").removeAttr("shadowrootmode").removeAttr("shadowroot")
        for element in try document.select("svg *, math *").array()
        where rawText.contains(element.tagName()) && allText(element).contains("<") {
            try element.remove()
        }
        try document.select("plaintext").tagName("pre")
    }

    private static func facts(_ anchor: Element, index: Int) throws -> AnchorFacts {
        AnchorFacts(
            index: index,
            href: try anchor.attr("href"),
            text: allText(anchor),
            holdsElement: anchor.getChildNodes().contains { !($0 is TextNode) },
            holdsImage: try !anchor.select("img").isEmpty()
        )
    }

    static func allText(_ node: Node) -> String {
        node.getChildNodes().map { child in
            switch child {
            case let text as TextNode: text.getWholeText()
            case let data as DataNode: data.getWholeData()
            default: allText(child)
            }
        }.joined()
    }

    private static func serialized(_ document: Document) throws -> String {
        document.outputSettings().prettyPrint(pretty: false).escapeMode(.xhtml)
        return try document.outerHtml()
    }
}

private final class MarkWriter {
    private let style: AnchorMarkStyle
    private let body: Element
    private(set) var marked = false

    init(style: AnchorMarkStyle, body: Element) {
        self.style = style
        self.body = body
    }

    func apply(_ rewrite: AnchorRewrite, to anchor: Element, index: Int) throws {
        switch rewrite {
        case .leave:
            return
        case .mark(let after):
            try markLink(anchor)
            if let after {
                let host = try span("host", style: hostStyle)
                try host.appendChild(TextNode(after, nil))
                try anchor.after(host)
            }
        case .lock:
            try markLink(anchor)
            if let image = try anchor.select("img").first() {
                try lock(image, index: index)
            }
        case .replaceText(let text, let marked):
            try anchor.attr(Klartext.originalTextAttribute, AnchorRewriter.allText(anchor))
            try anchor.empty()
            try anchor.appendChild(TextNode(text, nil))
            if marked {
                try markLink(anchor)
            }
        }
    }

    private func markLink(_ anchor: Element) throws {
        marked = true
        try anchor.attr(Klartext.markAttribute, "link")
        for element in try anchor.getAllElements().array() {
            try append(textStyle, to: element)
        }
        try append("overflow: visible !important; text-overflow: clip !important", to: anchor)
    }

    private func lock(_ image: Element, index: Int) throws {
        let name = "--klartext-\(Klartext.markToken)-\(index)"
        try append("anchor-name: \(name) !important", to: image)
        let size = max(1, style.badge.size)
        let line = max(1, Int((Double(size) / 10).rounded()))
        let shackle = Int((Double(size) * 0.4).rounded())
        let badge = try span("lock", style: important([
            "position: absolute", "position-anchor: \(name)", "top: anchor(top, -100000px)",
            "left: anchor(left, -100000px)", "right: auto", "bottom: auto", "position-visibility: anchors-visible", "display: block",
            "box-sizing: border-box", "width: \(size)px", "height: \(size)px", "margin: 0",
            "padding: \(line)px 0 0", "border: \(line)px solid \(hex(style.badge.ink))",
            "border-radius: \(max(1, Int((Double(size) * 0.15).rounded())))px", "background: \(hex(style.badge.fill))",
            "visibility: visible", "opacity: 1", "z-index: 2147483647", "line-height: 0", "font-size: 0",
            "transform: none", "translate: none", "scale: none", "rotate: none", "clip-path: none", "filter: none",
            "mask: none", "-webkit-mask: none", "zoom: 1", "mix-blend-mode: normal", "float: none",
            "pointer-events: none",
        ]))
        try badge.appendChild(span("shackle", style: important([
            "display: block", "visibility: visible", "box-sizing: border-box", "width: \(shackle)px",
            "height: \(Int((Double(size) * 0.3).rounded()))px", "margin: 0 auto",
            "border: \(line)px solid \(hex(style.badge.ink))", "border-bottom: 0",
            "border-radius: \(shackle / 2)px \(shackle / 2)px 0 0",
        ])))
        try badge.appendChild(span("case", style: important([
            "display: block", "visibility: visible", "width: \(Int((Double(size) * 0.6).rounded()))px",
            "height: \(Int((Double(size) * 0.35).rounded()))px", "margin: 0 auto", "border-radius: 1px",
            "background: \(hex(style.badge.ink))",
        ])))
        try body.appendChild(badge)
    }

    private func span(_ role: String, style: String) throws -> Element {
        try Element(Tag.valueOf("span"), "")
            .attr(Klartext.markAttribute, role)
            .attr("style", style)
    }

    private func append(_ declarations: String, to element: Element) throws {
        let existing = try element.attr("style")
        let kept = CSSDeclarations.isClosed(existing) ? existing : ""
        try element.attr("style", kept.trimmingCharacters(in: .whitespaces).isEmpty ? declarations : kept + "; " + declarations)
    }

    private var color: String { hex(style.color) }

    private var textStyle: String {
        important(["color: \(color)", "-webkit-text-fill-color: \(color)", "font-weight: bold"])
    }

    private var hostStyle: String {
        important([
            "color: \(color)", "-webkit-text-fill-color: \(color)", "font-weight: bold", "display: inline",
            "visibility: visible", "opacity: 1", "position: static", "float: none", "font-style: normal",
            "font-size: max(\(max(0, style.afterMinimumSize))px, 1em)", "font-family: sans-serif",
            "letter-spacing: normal", "word-spacing: normal", "vertical-align: baseline", "margin: 0",
            "padding: 0", "text-indent: 0", "transform: none", "translate: none", "scale: none", "rotate: none",
            "clip-path: none", "filter: none", "mask: none", "zoom: 1",
        ])
    }

    var sheet: String {
        let mark = Klartext.markAttribute
        let text = ["[\(mark)=link]", "[\(mark)=link] *", "[\(mark)=host]"]
        let generated = text + ["[\(mark)=lock]", "[\(mark)=lock] *"]
        let letters = text.flatMap { ["\($0)::first-letter", "\($0)::first-line"] }.joined(separator: ", ")
        let content = generated.flatMap { ["\($0)::before", "\($0)::after"] }.joined(separator: ", ")
        return """
        @layer klartext-\(Klartext.markToken) {
        \(letters) {
          color: \(color) !important; -webkit-text-fill-color: \(color) !important; font-size: inherit !important;
          visibility: visible !important; opacity: 1 !important;
        }
        \(content) {
          content: none !important;
        }
        }
        """
    }

    private func important(_ declarations: [String]) -> String {
        declarations.map { $0 + " !important" }.joined(separator: "; ")
    }

    private func hex(_ value: UInt32) -> String {
        String(format: "#%06X", value & 0xFFFFFF)
    }
}

private enum CSSDeclarations {
    static func isClosed(_ css: String) -> Bool {
        var closers: [Character] = []
        var quote: Character?
        var inComment = false
        var characters = Array(css)[...]
        while let character = characters.popFirst() {
            if inComment {
                if character == "*", characters.first == "/" {
                    characters.removeFirst()
                    inComment = false
                }
                continue
            }
            if character == "\\" {
                guard characters.popFirst() != nil else { return false }
                continue
            }
            if let open = quote {
                if character == open || character.isNewline { quote = nil }
                continue
            }
            switch character {
            case "\"", "'": quote = character
            case "/" where characters.first == "*":
                characters.removeFirst()
                inComment = true
            case "(": closers.append(")")
            case "[": closers.append("]")
            case "{": closers.append("}")
            case ")", "]", "}":
                guard closers.popLast() == character else { return false }
            default: break
            }
        }
        return closers.isEmpty && quote == nil && !inComment
    }
}
