// AnchorRewriter.swift
// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import Foundation
import SwiftSoup

enum AnchorRewriter {
    private static let secondDocuments = "iframe, frame, frameset, object, embed, applet, portal, fencedframe, meta[http-equiv]"
    private static let animations: Set<String> = ["set", "animate", "animatemotion", "animatetransform", "animatecolor", "discard"]
    private static let chipStyle = "display: block; margin: 4px 0; font: 15px sans-serif"

    static func rewrite(
        _ html: String,
        style: AnchorMarkStyle,
        deadline: Deadline,
        parse: (String) throws -> Document = { try SwiftSoup.parse($0) },
        _ decide: (AnchorFacts) -> AnchorRewrite
    ) throws -> String {
        do {
            let document = try parse(html)
            try PageTree.checkDepth(document, deadline: deadline)
            try neutralize(document, deadline: deadline)
            let anchors = try document.select("a[href]").array()
            let facts = try anchors.enumerated().map { index, anchor in try Self.facts(anchor, index: index, deadline: deadline) }
            let writer = MarkWriter(style: style, body: try body(of: document), deadline: deadline)
            for (anchor, facts) in zip(anchors, facts) {
                try deadline.check()
                try anchor.attr(Klartext.judgedTextAttribute, facts.text)
                try writer.apply(decide(facts), to: anchor, index: facts.index)
            }
            guard let head = document.head() else { throw RewriteError.unreadableHTML }
            let readOnly = try Element(Tag.valueOf("style"), "")
            try readOnly.appendChild(DataNode(Array(Klartext.readOnlySheet.utf8), []))
            try head.prependChild(readOnly)
            if writer.wroteMarks {
                let sheet = try Element(Tag.valueOf("style"), "")
                try sheet.appendChild(DataNode(Array(writer.sheet.utf8), []))
                try head.prependChild(sheet)
            }
            return try serialized(document, from: html)
        } catch {
            throw RewriteError.unreadableHTML
        }
    }

    static func insertLink(
        _ html: String,
        afterImageWithSource source: String,
        href: String,
        text: String,
        deadline: Deadline,
        parse: (String) throws -> Document = { try SwiftSoup.parse($0) }
    ) throws -> String {
        guard isWebAddress(href) else { return html }
        do {
            let document = try parse(html)
            try PageTree.checkDepth(document, deadline: deadline)
            try PageTree.align(document, deadline: deadline)
            let wanted = source.trimmingCharacters(in: .whitespacesAndNewlines)
            let images = try document.select("img[src]").array().filter {
                try deadline.check()
                return try $0.attr("src").trimmingCharacters(in: .whitespacesAndNewlines) == wanted
            }
            guard !images.isEmpty else { return html }
            var placed: [Element] = []
            for image in images {
                try deadline.check()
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
            return try serialized(document, from: html)
        } catch {
            throw RewriteError.unreadableHTML
        }
    }

    private static func isWebAddress(_ href: String) -> Bool {
        let lowered = href.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return ["https:", "http:"].contains { lowered.hasPrefix($0) && lowered.count > $0.count }
    }

    private static func outermostLink(of element: Element) -> Element? {
        element.parents().array().last { $0.tagName() == "a" }
    }

    private static func body(of document: Document) throws -> Element {
        if let body = document.body() { return body }
        guard let root = try document.select("html").first() else { return document }
        return try root.appendElement("body")
    }

    static func followed(_ href: String) -> String {
        var scalars = href.unicodeScalars
            .filter { !["\t", "\n", "\r"].contains($0) }
            .map { $0 == "\0" ? "\u{FFFD}" : $0 }
        while let first = scalars.first, first.value <= 0x20 { scalars.removeFirst() }
        while let last = scalars.last, last.value <= 0x20 { scalars.removeLast() }
        return String(String.UnicodeScalarView(scalars))
    }

    private static func neutralize(_ document: Document, deadline: Deadline) throws {
        for element in try document.getAllElements().array() {
            try deadline.check()
            for attribute in element.getAttributes()?.asList() ?? [] {
                try deadline.check()
                let key = attribute.getKey()
                if key.lowercased().hasPrefix("data-klartext-") {
                    try element.removeAttr(key)
                }
            }
        }
        for element in [document.children().first(), document.head()].compactMap({ $0 }) {
            for attribute in element.getAttributes()?.asList() ?? []
            where !(element.tagName() == "html" && ["lang", "dir"].contains(attribute.getKey().lowercased())) {
                try deadline.check()
                try element.removeAttr(attribute.getKey())
            }
        }
        let math = try PageTree.align(document, deadline: deadline)
        try withoutFonts(document, deadline: deadline)
        try each(secondDocuments, in: document, deadline) { try $0.remove() }
        for element in try document.getAllElements().array() {
            try deadline.check()
            guard animations.contains(element.tagName().lowercased()) else { continue }
            try element.remove()
        }
        try each("base", in: document, deadline) { try $0.remove() }
        for use in try document.select("use").array()
        where try ![use.attr("href"), use.attr("xlink:href")].allSatisfy({ $0.isEmpty || $0.hasPrefix("#") }) {
            try deadline.check()
            try use.remove()
        }
        try each("img[usemap]", in: document, deadline) { try $0.removeAttr("usemap") }
        try each("img[ismap]", in: document, deadline) { try $0.removeAttr("ismap") }
        try each("area[href]", in: document, deadline) { try $0.removeAttr("href") }
        try each("template[shadowrootmode], template[shadowroot]", in: document, deadline) {
            try $0.removeAttr("shadowrootmode").removeAttr("shadowroot")
        }
        for element in math {
            try deadline.check()
            guard element.tagName() != "a", element.hasAttr("href") else { continue }
            try element.removeAttr("href")
        }
        for anchor in try document.select("a").array() {
            try deadline.check()
            if !anchor.hasAttr("href"), anchor.hasAttr("xlink:href") {
                try anchor.attr("href", anchor.attr("xlink:href"))
            }
            if anchor.hasAttr("xlink:href") {
                try anchor.removeAttr("xlink:href")
            }
            let href = try anchor.attr("href")
            if anchor.hasAttr("href"), followed(href) != href {
                try anchor.attr("href", followed(href))
            }
        }
        try each("plaintext", in: document, deadline) { try $0.tagName("pre") }
        try each("[contenteditable]", in: document, deadline) { try $0.removeAttr("contenteditable") }
        try each("textarea, input", in: document, deadline) { try $0.attr("readonly", "") }
        for element in try document.select("[style]").array() {
            try deadline.check()
            let style = try element.attr("style")
            if style.lowercased().contains("modify") || style.contains("\\") {
                try append("-webkit-user-modify: read-only !important", to: element, deadline: deadline)
            }
        }
    }

    /// Removes SVG's font elements, and every `@font-face`, `@font-palette-values`
    /// and `@import` from the page's style sheets. A face the sender names after a
    /// family the marks use, `-webkit-sans-serif` for `sans-serif`, would draw their
    /// text in glyphs of its choosing, and an import could bring one in. A sheet in a
    /// drawing that holds a character reference is removed, since WebKit decodes it
    /// there and this reading would not, and so is a sheet whose rules, once removed,
    /// leave text that would end the element early.
    static func withoutFonts(_ document: Document, deadline: Deadline) throws {
        for element in try document.getAllElements().array() {
            try deadline.check()
            let name = element.tagName().lowercased()
            if name == "altglyph" {
                try element.unwrap()
            } else if svgFontParts.contains(name) || (name == "font" && isInDrawing(element)) {
                try element.remove()
            }
        }
        for sheet in try document.select("style").array() {
            try deadline.check()
            let css = sheet.data()
            if css.contains("&"), isInDrawing(sheet) {
                try sheet.remove()
                continue
            }
            let kept = try StyleAttribute.withoutAtRules(css, named: ["font-face", "font-palette-values", "import"], deadline: deadline)
            guard kept != css else { continue }
            if closes(kept, sheet.tagName()) {
                try sheet.remove()
                continue
            }
            try sheet.empty()
            try sheet.appendChild(DataNode(Array(kept.utf8), []))
        }
    }

    /// Whether `css` holds `</` and `name`, ignoring ASCII case, as an end tag the
    /// parser would read.
    private static func closes(_ css: String, _ name: String) -> Bool {
        let lowered = { (bytes: String.UTF8View) in bytes.map { (0x41...0x5A).contains($0) ? $0 + 0x20 : $0 } }
        let text = lowered(css.utf8)
        let end = lowered(("</" + name).utf8)
        guard text.count >= end.count else { return false }
        return (0...(text.count - end.count)).contains { text[$0..<($0 + end.count)].elementsEqual(end) }
    }

    /// SVG's elements that declare a font; `font` itself is HTML's outside a drawing.
    private static let svgFontParts: Set<String> = [
        "font-face", "font-face-src", "font-face-name", "font-face-uri", "font-face-format", "glyph",
        "missing-glyph", "hkern", "vkern", "altglyphdef", "altglyphitem", "glyphref",
    ]

    private static func isInDrawing(_ element: Element) -> Bool {
        element.parents().array().contains { ["svg", "math"].contains($0.tagName()) }
    }

    /// Changes each element `query` selects, checking the deadline before each.
    static func each(_ query: String, in document: Document, _ deadline: Deadline, _ change: (Element) throws -> Void) throws {
        for element in try document.select(query).array() {
            try deadline.check()
            try change(element)
        }
    }

    /// Appends declarations to an element's own style, dropping a sender style the
    /// CSS tokenizer leaves open, which would swallow them.
    static func append(_ declarations: String, to element: Element, deadline: Deadline) throws {
        let existing = try element.attr("style")
        let kept = try StyleAttribute.isClosed(existing, deadline: deadline) ? existing : ""
        try element.attr("style", kept.trimmingCharacters(in: .whitespaces).isEmpty ? declarations : kept + "; " + declarations)
    }

    private static func facts(_ anchor: Element, index: Int, deadline: Deadline) throws -> AnchorFacts {
        try deadline.check()
        return AnchorFacts(
            index: index,
            href: try anchor.attr("href"),
            text: try allText(anchor, deadline: deadline),
            holdsElement: anchor.getChildNodes().contains { !($0 is TextNode) },
            holdsImage: try !anchor.select("img").isEmpty()
        )
    }

    static func allText(_ node: Node, deadline: Deadline) throws -> String {
        try node.getChildNodes().map { child in
            try deadline.check()
            return switch child {
            case let text as TextNode: text.getWholeText()
            case let data as DataNode: data.getWholeData()
            default: try allText(child, deadline: deadline)
            }
        }.joined()
    }

    /// How much larger than its input a page may be written out: a link's mark
    /// style on every element under it can grow a small page past what WebKit lays
    /// out in reasonable time, and costs little enough to fit in the time limit.
    static let maximumGrowth = 64
    static let growthAllowance = 65_536
    static let maximumOutput = 16 << 20

    /// Writes the page out, refusing it when it grew past the limits above.
    static func serialized(_ document: Document, from input: String) throws -> String {
        document.outputSettings().prettyPrint(pretty: false).escapeMode(.xhtml)
        let output = try document.outerHtml()
        try checkGrowth(input: input.utf8.count, output: output.utf8.count)
        return output
    }

    static func checkGrowth(input: Int, output: Int) throws {
        if output > maximumOutput || output > input * maximumGrowth + growthAllowance {
            throw RewriteError.unreadableHTML
        }
    }
}

private final class MarkWriter {
    private let style: AnchorMarkStyle
    private let body: Element
    private(set) var wroteMarks = false
    private var lastAfterDrawing: [ObjectIdentifier: Element] = [:]
    private var scoped: Set<ObjectIdentifier> = []
    private let deadline: Deadline

    init(style: AnchorMarkStyle, body: Element, deadline: Deadline) {
        self.style = style
        self.body = body
        self.deadline = deadline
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
                try place(host, after: anchor)
            }
        case .lock:
            try markLink(anchor)
            if let image = try anchor.select("img").first() {
                try lock(image, index: index)
            }
        case .replaceText(let text, let marked):
            wroteMarks = true
            let drawn = outermostDrawing(of: anchor) != nil
            let address = try span("address", style: drawn && marked ? hostStyle : addressStyle)
            try address.appendChild(TextNode(text, nil))
            try anchor.empty()
            if drawn {
                try place(address, after: anchor)
            } else {
                try anchor.appendChild(address)
                try anchor.attr(Klartext.holderAttribute, "address")
                try append(holderStyle, to: anchor)
            }
            if marked {
                try markLink(anchor)
            }
        }
    }

    private func outermostDrawing(of anchor: Element) -> Element? {
        anchor.parents().array().last { ["svg", "math"].contains($0.tagName()) }
    }

    private func place(_ host: Element, after anchor: Element) throws {
        guard let drawing = outermostDrawing(of: anchor) else {
            try anchor.after(host)
            return
        }
        let key = ObjectIdentifier(drawing)
        try (lastAfterDrawing[key] ?? drawing).after(host)
        lastAfterDrawing[key] = host
    }

    private func markLink(_ anchor: Element) throws {
        wroteMarks = true
        try anchor.attr(Klartext.markAttribute, "link")
        for element in try anchor.getAllElements().array() {
            try deadline.check()
            try append(textStyle, to: element)
        }
        try append("overflow: visible !important; text-overflow: clip !important", to: anchor)
    }

    private func lock(_ image: Element, index: Int) throws {
        let name = "--klartext-\(Klartext.markToken)-\(index)"
        try append("anchor-name: \(name) !important; anchor-scope: none !important", to: image)
        for ancestor in image.parents().array() where scoped.insert(ObjectIdentifier(ancestor)).inserted {
            try deadline.check()
            try append("anchor-scope: none !important", to: ancestor)
        }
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
            "mask: none", "-webkit-mask: none", "-webkit-mask-box-image: none", "zoom: 1",
            "mix-blend-mode: normal", "float: none", "pointer-events: none", "clip: auto", "max-width: none",
            "max-height: none", "min-width: 0", "min-height: 0", "content-visibility: visible",
            "box-shadow: none", "border-image: none", "backdrop-filter: none", "-webkit-box-reflect: none",
            "overflow: visible", "contain: none", "appearance: none",
        ]))
        try badge.appendChild(span("shackle", style: important([
            "display: block", "visibility: visible", "box-sizing: border-box", "width: \(shackle)px",
            "height: \(Int((Double(size) * 0.3).rounded()))px", "margin: 0 auto",
            "border: \(line)px solid \(hex(style.badge.ink))", "border-bottom: 0",
            "border-radius: \(shackle / 2)px \(shackle / 2)px 0 0",
        ] + lockPart)))
        try badge.appendChild(span("case", style: important([
            "display: block", "visibility: visible", "width: \(Int((Double(size) * 0.6).rounded()))px",
            "height: \(Int((Double(size) * 0.35).rounded()))px", "margin: 0 auto", "border-radius: 1px",
            "background: \(hex(style.badge.ink))",
        ] + lockPart)))
        try body.appendChild(badge)
    }

    private func span(_ role: String, style: String) throws -> Element {
        try Element(Tag.valueOf("span"), "")
            .attr(Klartext.markAttribute, role)
            .attr("style", style)
    }

    private func append(_ declarations: String, to element: Element) throws {
        try AnchorRewriter.append(declarations, to: element, deadline: deadline)
    }

    private var color: String { hex(style.color) }

    private let lockPart = [
        "opacity: 1", "transform: none", "filter: none", "clip-path: none", "mask: none", "box-shadow: none",
        "position: static", "max-width: none", "max-height: none", "min-width: 0", "min-height: 0",
    ]

    private var colouring: [String] {
        ["color: \(color)", "-webkit-text-fill-color: \(color)", "font-weight: bold", "fill: \(color)"]
    }

    private let unpainted = [
        "-webkit-text-stroke: 0", "text-shadow: none", "filter: none", "mix-blend-mode: normal",
        "-webkit-text-security: none", "font-size-adjust: none", "list-style: none", "content: normal",
    ]

    private var minimumSize: String { "font-size: max(\(max(0, style.afterMinimumSize))px, 1em)" }

    private var textStyle: String {
        important(colouring + unpainted + [
            "letter-spacing: normal", "word-spacing: normal", "vertical-align: baseline", "outline: none",
            "text-decoration-thickness: auto", "text-underline-offset: auto", "text-decoration-color: currentcolor",
        ])
    }

    /// What keeps the text Klartext writes, the host after a link and an address in
    /// place of its text, readable where it stands.
    private var pinned: [String] {
        unpainted + [
            "display: inline",
            "visibility: visible", "opacity: 1", "position: static", "float: none", "font-style: normal",
            minimumSize, "font-family: sans-serif",
            "letter-spacing: normal", "word-spacing: normal", "vertical-align: baseline", "margin: 0",
            "padding: 0", "border: 0", "outline: none", "text-indent: 0", "transform: none", "translate: none",
            "scale: none", "rotate: none", "clip-path: none", "mask: none", "-webkit-mask-box-image: none", "zoom: 1",
            "direction: ltr", "unicode-bidi: isolate", "text-transform: none", "writing-mode: horizontal-tb",
            "text-orientation: mixed", "line-height: normal", "white-space: normal", "font-variant: normal",
            "font-stretch: normal", "font-feature-settings: normal", "font-variation-settings: normal", "font-palette: normal",
            "text-emphasis: none", "-webkit-text-size-adjust: 100%", "-webkit-box-reflect: none", "background: none",
            "text-decoration: none", "overflow: visible", "contain: none", "content-visibility: visible",
        ] + boxing
    }

    /// What a flex or grid container could do to an item it holds: size it to
    /// nothing, move it out of view, or paint it under its own background.
    private let boxing = [
        "width: auto", "height: auto", "max-width: none", "max-height: none", "min-width: 0", "min-height: 0",
        "flex: none", "order: 0", "grid-area: auto", "z-index: auto", "columns: auto", "column-rule: none",
    ]

    private var hostStyle: String {
        important(colouring + pinned)
    }

    private var addressStyle: String {
        important(["-webkit-text-fill-color: currentcolor"] + pinned)
    }

    /// A link holding an address, approved or not: what it could do to the address
    /// inside it, by moving, hiding, painting over or shrinking itself.
    private var holderStyle: String {
        important([
            "display: inline", "visibility: visible", "opacity: 1", "position: static", "float: none",
            "overflow: visible", "contain: none", "content-visibility: visible", "zoom: 1", "transform: none",
            "translate: none", "scale: none", "rotate: none", "clip-path: none", "filter: none", "mask: none",
            "-webkit-mask-box-image: none", "mix-blend-mode: normal", "text-decoration: none", "line-height: normal",
            minimumSize, "letter-spacing: normal", "word-spacing: normal", "vertical-align: baseline", "margin: 0",
            "padding: 0", "border: 0", "outline: none",
        ] + boxing)
    }

    var sheet: String {
        let mark = Klartext.markAttribute
        let text = ["[\(mark)=link]", "[\(mark)=link] *", "[\(mark)=host]"]
        let generated = text + ["[\(mark)=lock]", "[\(mark)=lock] *", "[\(Klartext.holderAttribute)]", "[\(mark)=address]"]
        let letters = text.flatMap { ["\($0)::first-letter", "\($0)::first-line"] }.joined(separator: ", ")
        let content = generated.flatMap { ["\($0)::before", "\($0)::after"] }.joined(separator: ", ")
        let markers = text.map { "\($0)::marker" }.joined(separator: ", ")
        let placeholders = text.map { "\($0)::placeholder" }.joined(separator: ", ")
        return """
        @layer klartext-\(Klartext.markToken) {
        \(letters) {
          color: \(color) !important; -webkit-text-fill-color: \(color) !important; font-size: inherit !important;
          visibility: visible !important; opacity: 1 !important;
        }
        \(content), \(markers) {
          content: none !important;
        }
        \(placeholders) {
          color: \(color) !important; -webkit-text-fill-color: \(color) !important;
        }
        * {
          anchor-scope: none !important;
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
