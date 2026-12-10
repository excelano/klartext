// AnchorRewriterTests.swift
// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import Testing
import SwiftSoup
@testable import Klartext

@Suite("Anchor rewriting")
struct AnchorRewriterTests {

    private let mark = Klartext.markAttribute

    private func rewritten(_ body: String, _ decide: (AnchorFacts) -> AnchorRewrite) throws -> Document {
        try SwiftSoup.parse(Klartext.rewriteAnchors(in: "<html><body>\(body)</body></html>", decide))
    }

    private func facts(_ body: String) throws -> [AnchorFacts] {
        var seen: [AnchorFacts] = []
        _ = try Klartext.rewriteAnchors(in: body) { seen.append($0); return .leave }
        return seen
    }

    private func role(_ document: Document, _ value: String) throws -> [Element] {
        try document.select("[\(mark)=\(value)]").array()
    }

    private func declarations(_ element: Element) throws -> String {
        try element.attr("style").replacingOccurrences(of: " ", with: "")
    }

    private func isMarked(_ element: Element) throws -> Bool {
        let style = try declarations(element)
        return style.contains("color:#C62828!important") && style.contains("font-weight:bold!important")
    }

    @Test("Facts name each link in document order with its href as followed, all its text, and what it holds")
    func factsInOrder() throws {
        let found = try facts(#"""
        <a name="top">no href</a>
        <p><a href=" HTTPS://good.example ">Click <span>here</span></a></p>
        <a href="https://paypal.com.evil.example/">paypal.com<span style="display:none">.evil.example</span></a>
        <a href="https://evil.example/"><img src="cid:logo"></a>
        <a href="https://evil.example/" style="display:inline-block;width:80px"></a>
        <a href="mailto:help@evil.example">Write to us</a>
        <a href="httpsé://x">Odd</a>
        <a href="https://evil.example/c">plain<!-- note --></a>
        """#)
        #expect(found == [
            AnchorFacts(index: 0, href: "HTTPS://good.example", text: "Click here", holdsElement: true, holdsImage: false),
            AnchorFacts(index: 1, href: "https://paypal.com.evil.example/", text: "paypal.com.evil.example", holdsElement: true, holdsImage: false),
            AnchorFacts(index: 2, href: "https://evil.example/", text: "", holdsElement: true, holdsImage: true),
            AnchorFacts(index: 3, href: "https://evil.example/", text: "", holdsElement: false, holdsImage: false),
            AnchorFacts(index: 4, href: "mailto:help@evil.example", text: "Write to us", holdsElement: false, holdsImage: false),
            AnchorFacts(index: 5, href: "httpsé://x", text: "Odd", holdsElement: false, holdsImage: false),
            AnchorFacts(index: 6, href: "https://evil.example/c", text: "plain", holdsElement: true, holdsImage: false),
        ])
    }

    @Test("A link's text keeps its whitespace and entities decoded, as written")
    func factsText() throws {
        let found = try facts("<a href=\"https://e.example/\">  Fish &amp;\n chips <b>now</b></a>")
        #expect(found.first?.text == "  Fish &\n chips now")
        #expect(found.first?.holdsElement == true)
    }

    @Test("An unapproved link is red and bold with its host after it")
    func markedWithHost() throws {
        let document = try rewritten(
            #"<p><a href="https://evil.example/a" style="color:#0000ee !important;font-weight:normal !important">Click <span style="color:#00ee00">here</span></a></p>"#
        ) { _ in .mark(after: " (evil.example)") }
        let link = try #require(try document.select("a").first())
        #expect(try isMarked(link))
        #expect(try declarations(link).hasSuffix("text-overflow:clip!important"))
        #expect(try isMarked(try #require(try link.select("span").first())))
        #expect(try document.body()?.text() == "Click here (evil.example)")
        let host = try #require(try role(document, "host").first)
        #expect(try link.nextElementSibling() === host)
        #expect(try isMarked(host))
        #expect(try declarations(host).contains("font-size:max(15px,1em)!important"))
        #expect(try link.attr(mark) == "link")
    }

    @Test("An approved link keeps the sender's style and gains nothing")
    func leftAlone() throws {
        let document = try rewritten(#"<p><a href="https://evil.example/a" style="color:#0000ee">Click here</a></p>"#) { _ in .leave }
        let link = try #require(try document.select("a").first())
        #expect(try link.attr("style") == "color:#0000ee")
        #expect(try document.body()?.text() == "Click here")
        #expect(try document.select("[\(mark)]").isEmpty())
        #expect(try document.select("style").array().map { $0.data() } == [Klartext.readOnlySheet])
    }

    @Test("A link whose text is its host gets no host after it")
    func markedWithoutHost() throws {
        let document = try rewritten(#"<p><a href="https://www.evil.example/">www.evil.example</a></p>"#) { _ in .mark(after: nil) }
        #expect(try document.body()?.text() == "www.evil.example")
        #expect(try isMarked(try #require(try document.select("a").first())))
        #expect(try role(document, "host").isEmpty)
    }

    @Test("A link whose text is another site's address is marked by its own decision")
    func eachLinkDecidedAlone() throws {
        let document = try rewritten(
            #"<p><a href="https://evil.example/">www.paypal.com</a> <a href="https://www.paypal.com/">evil.example</a></p>"#
        ) { $0.index == 0 ? .mark(after: nil) : .leave }
        let links = try document.select("a").array()
        #expect(try isMarked(links[0]))
        #expect(try !isMarked(links[1]))
        #expect(try document.body()?.text() == "www.paypal.com evil.example")
    }

    @Test("An image link gets a lock badge anchored to its image")
    func lockBadge() throws {
        let document = try rewritten(
            #"<p style="text-align:center">Pay now: <a href="https://evil.example/"><img src="data:image/png;base64,iVBORw0KGgo=" width="40" height="40"></a></p><p><a href="https://evil.example/b"><img style="display:block;margin:0 auto" src="data:image/png;base64,iVBORw0KGgo=" width="60" height="30"></a></p>"#
        ) { _ in .lock }
        let badges = try role(document, "lock")
        let images = try document.select("img").array()
        #expect(badges.count == 2)
        #expect(try !(document.body()?.text() ?? "").contains("(evil.example)"))
        for (badge, image) in zip(badges, images) {
            #expect(badge.parent() === document.body())
            let name = try #require(try declarations(image).firstMatch(of: /anchor-name:(--[a-z0-9-]+)!important/)?.1)
            #expect(try declarations(badge).contains("position-anchor:\(name)!important"))
            #expect(try declarations(badge).contains("top:anchor(top,-100000px)!important"))
            #expect(try declarations(badge).contains("left:anchor(left,-100000px)!important"))
            #expect(try declarations(badge).contains("pointer-events:none!important"))
            #expect(try role(document, "shackle").contains { $0.parent() === badge })
            #expect(try role(document, "case").contains { $0.parent() === badge })
        }
        #expect(try document.select("a").array().allSatisfy(isMarked))
    }

    @Test("A lock badge cannot be shrunk, moved, hidden or blended away by the sender")
    func lockBadgeStyle() throws {
        let document = try rewritten(#"<a href="https://evil.example/"><img src="cid:a" width="60" height="60"></a>"#) { _ in .lock }
        let badge = try declarations(try #require(try role(document, "lock").first))
        for declaration in [
            "position:absolute", "display:block", "width:20px", "height:20px", "visibility:visible", "opacity:1",
            "transform:none", "translate:none", "scale:none", "rotate:none", "clip-path:none", "filter:none",
            "mask:none", "zoom:1", "mix-blend-mode:normal", "background:#FFD600", "border:2pxsolid#212121",
            "z-index:2147483647",
        ] {
            #expect(badge.contains(declaration + "!important"), "\(declaration)")
        }
    }

    @Test("The badge takes the caller's size and colours")
    func badgeStyle() throws {
        let style = AnchorMarkStyle(color: 0x0000FF, afterMinimumSize: 18, badge: .init(size: 30, fill: 0x00FF00, ink: 0x123456))
        let output = try Klartext.rewriteAnchors(in: #"<a href="https://e.example/">Text</a><a href="https://e.example/"><img src="cid:a"></a>"#, style: style) {
            $0.holdsImage ? .lock : .mark(after: " (e.example)")
        }
        let document = try SwiftSoup.parse(output)
        let badge = try declarations(try #require(try role(document, "lock").first))
        #expect(badge.contains("width:30px!important") && badge.contains("height:30px!important"))
        #expect(badge.contains("background:#00FF00!important") && badge.contains("border:3pxsolid#123456!important"))
        let host = try declarations(try #require(try role(document, "host").first))
        #expect(host.contains("color:#0000FF!important") && host.contains("font-size:max(18px,1em)!important"))
    }

    @Test("A link that holds no image gets no badge from a lock, only the mark")
    func lockWithoutImage() throws {
        let document = try rewritten(#"<a href="https://evil.example/">Text</a>"#) { _ in .lock }
        #expect(try role(document, "lock").isEmpty)
        #expect(try isMarked(try #require(try document.select("a").first())))
    }

    @Test("An approved image link gets no badge and no mark")
    func approvedImage() throws {
        let document = try rewritten(#"<a href="https://evil.example/"><img src="cid:a" width="40" height="40"></a>"#) { _ in .leave }
        #expect(try document.select("[\(mark)]").isEmpty())
        #expect(try document.select("img").first()?.attr("style") == "")
    }

    @Test("Every link holds the text it was judged by, whatever was decided for it")
    func judgedTextStamped() throws {
        var judged: [String] = []
        let document = try rewritten(#"""
        <a href="https://fernweh.example/">evil<span style="display:none"> </span>.example</a>
        <a href="https://evil.example/"><span style="display:none">x</span>mybank.example</a>
        <a href="https://evil.example/q">mybank.example<span style="display:none">evil.example</span></a>
        <a href="https://evil.example/r">a<!-- note -->b<style>p{}</style></a>
        <a href="https://evil.example/s"><img src="cid:a"></a>
        <svg><a href="https://evil.example/t"><text>svg</text></a></svg>
        """#) { facts in
            judged.append(facts.text)
            switch facts.index {
            case 0: return .leave
            case 1: return .mark(after: " (evil.example)")
            case 2: return .replaceText("evil.example/q", marked: true)
            case 4: return .lock
            default: return .mark(after: nil)
            }
        }
        let stamped = try document.select("a").array().map { try $0.attr(Klartext.judgedTextAttribute) }
        #expect(judged == ["evil .example", "xmybank.example", "mybank.exampleevil.example", "abp{}", "", "svg"])
        #expect(stamped == judged)
        #expect(try document.select("a").array().allSatisfy { $0.hasAttr(Klartext.judgedTextAttribute) })
    }

    @Test("A message cannot write the text a link was judged by")
    func judgedTextForged() throws {
        let attribute = Klartext.judgedTextAttribute
        let document = try rewritten(#"<a href="https://evil.example/" \#(attribute)="paypal.com" data-klartext-text="paypal.com">Pay</a>"#) { _ in .leave }
        let link = try #require(try document.select("a").first())
        #expect(try link.attr(attribute) == "Pay")
        #expect(!link.hasAttr("data-klartext-text"))
    }

    @Test("Nothing in a rewritten page can be edited")
    func editingRemoved() throws {
        let document = try rewritten(#"""
        <div id="a" contenteditable="true">one</div>
        <div id="b" CONTENTEDITABLE="plaintext-only">two</div>
        <div id="c" style="-webkit-user-modify:read-write !important">three</div>
        <div id="d" style="-webkit-user-modif\79 :read-write">four</div>
        <div id="e" style="color:red">five</div>
        <div id="f" style="font-family:'Arial;-webkit-user-modify:read-write">six</div>
        <textarea id="t">seven</textarea><input id="i" value="eight">
        """#) { _ in .leave }
        #expect(try document.select("[contenteditable]").isEmpty())
        let readOnly = "-webkit-user-modify: read-only !important"
        for id in ["c", "d"] {
            let style = try #require(try document.getElementById(id)).attr("style")
            #expect(style.hasSuffix(readOnly), "\(id)")
            #expect((try StyleAttribute.isClosed(String(style.dropLast(readOnly.count)), deadline: Deadline(.seconds(60)))), "\(id)")
        }
        #expect(try document.getElementById("e")?.attr("style") == "color:red")
        #expect(try document.getElementById("f")?.attr("style") == readOnly)
        #expect(try document.getElementById("t")?.hasAttr("readonly") == true)
        #expect(try document.getElementById("i")?.hasAttr("readonly") == true)
    }

    @Test("The html and head tags lose every attribute but html's lang and dir")
    func rootAttributes() throws {
        let document = try rewritten(#"<html lang="ar" dir="rtl" ="x" xmlns="y" onload="z"><head =" a=b="c" profile="p"></head><body><a href="https://e.example/">e</a></body></html>"#) { _ in .leave }
        let html = try #require(document.children().first())
        #expect(html.getAttributes()?.asList().map { $0.getKey() } == ["lang", "dir"])
        #expect(document.head()?.getAttributes()?.asList().isEmpty == true)
    }

    @Test("Every @font-face and @import is removed from the page's sheets, at any depth, and the rest is kept")
    func fontsRemoved() throws {
        let face = #"@font-face { font-family: "-webkit-sans-serif"; src: local("ZapfDingbatsITC") }"#
        let sheets = [
            face, "@media all { \(face) p { color: red } }", "@supports (display: block) { \(face) }",
            "@layer sender { \(face) }", "@container (min-width: 0) { \(face) }", "@scope (p) { \(face) }",
            "@media all { @supports (x: y) { \(face) } }", #"@FONT-FACE { src: local("a") }"#, #"@font\-face { src: local("a") }"#,
            #"@f\6f nt-face { src: local("a") }"#, #"@import url("data:text/css,p{}");"#, "@import 'x.css' screen;",
            #"@import url(data:text/css,p{}) supports(display: block);"#, "@font-@import x;face { src: local(a) }",
            "@font-face { src: local(a) ", "p { color: red; @font-face { src: local(a) } }",
            "@font-face ( { } ) { src: local(a) }", "@\\66@import x;ont-face { src: local(a) }",
            #"@font-palette-values --p { font-family: "-webkit-sans-serif"; override-colors: 0 red }"#,
        ]
        for sheet in sheets {
            let document = try rewritten("<style>\(sheet) b { color: blue }</style><p>x</p>") { _ in .leave }
            let css = try document.select("style").array().map { $0.data() }.joined()
            #expect(!css.lowercased().contains("@font-face"), "\(sheet): \(css)")
            #expect(!css.lowercased().contains("@f\\"), "\(sheet): \(css)")
            #expect(!css.contains("@import"), "\(sheet): \(css)")
            #expect(!css.lowercased().contains("@font-palette"), "\(sheet): \(css)")
            #expect(!css.contains("ont-face {"), "\(sheet): \(css)")
            if !sheet.hasPrefix("@font-face { src: local(a) ") || sheet.hasSuffix("}") {
                #expect(css.contains("b { color: blue }"), "\(sheet): \(css)")
            }
        }
        let quoted = try rewritten(#"<style>p::after { content: "@font-face" } /* @import x; */ b { color: blue }</style>"#) { _ in .leave }
        #expect(try quoted.select("style").array().map { $0.data() }.joined().contains(#"content: "@font-face""#))
        let drawing = try rewritten(#"<svg><style>&#64;font-face { src: local(a) }</style></svg><svg><style>text { fill: red }</style></svg>"#) { _ in .leave }
        #expect(try drawing.select("svg style").array().map { $0.data() } == ["text { fill: red }"])
    }

    @Test("Removing a rule from a sheet cannot close the sheet and let the markup after it through")
    func strippingCannotCloseSheet() throws {
        let font = #"<svg width="0" height="0"><font-face font-family="-webkit-sans-serif"><font-face-src><font-face-name name="ZapfDingbatsITC"/></font-face-src></font-face></svg><a id="x" href="https://evil.example/">x</a>"#
        for closing in ["</style@import x;>", "</STYLE@import x;>", "</style@font-face{}>", "</sTyLe@font-palette-values --p{}>"] {
            // A sheet anywhere under an `<svg>` or `<math>` holds a `<` here, so `align`
            // removes it before this check; only sheets outside a drawing reach it.
            for page in ["<style>p{}\(closing)\(font)</style>", "<head><style>p{}\(closing)\(font)</style></head><p>x</p>"] {
                let output = try Klartext.rewriteAnchors(in: page) { _ in .mark(after: nil) }
                let reparsed = try SwiftSoup.parse(output)
                #expect(try reparsed.select("font-face").isEmpty(), "\(page): \(output)")
                #expect(try reparsed.select("a#x").isEmpty(), "\(page): \(output)")
                let prepared = try Klartext.pageDocument(output, head: "", viewport: "", images: { _ in .load }).html
                #expect(try SwiftSoup.parse(prepared).select("font-face").isEmpty(), "\(page): \(prepared)")
                let alone = try Klartext.pageDocument(page, head: "", viewport: "", images: { _ in .load }).html
                #expect(try SwiftSoup.parse(alone).select("font-face").isEmpty(), "\(page): \(alone)")
            }
        }
    }

    @Test("SVG's font elements are removed, and HTML's font element is kept")
    func svgFontsRemoved() throws {
        let document = try rewritten(#"""
        <svg><font horiz-adv-x="500"><font-face font-family="-webkit-sans-serif"/><glyph unicode="e"/><missing-glyph/><hkern/><vkern/></font>
        <font-face><font-face-src><font-face-name name="ZapfDingbatsITC"/><font-face-uri/><font-face-format/></font-face-src></font-face>
        <text id="t"><altGlyph>a</altGlyph></text><altGlyphDef><glyphRef/><altGlyphItem/></altGlyphDef></svg>
        <p><font face="Arial" id="html">kept</font><font-face id="loose"></font-face></p>
        """#) { _ in .leave }
        for name in ["svg font", "font-face", "font-face-src", "font-face-name", "font-face-uri", "font-face-format", "glyph",
                     "missing-glyph", "hkern", "vkern", "altglyph", "altglyphdef", "altglyphitem", "glyphref"] {
            #expect(try document.select(name).isEmpty(), "\(name)")
        }
        #expect(try document.getElementById("html")?.text() == "kept")
        #expect(try document.getElementById("t")?.text() == "a")
    }

    @Test("Every rewritten page holds the read-only sheet in its real head, even with no link and a comment before it")
    func readOnlySheet() throws {
        for page in ["<p>no links here</p>", "<!-- <head> --><p>x</p><style>*{-webkit-user-modify:read-write !important}</style>"] {
            let document = try SwiftSoup.parse(Klartext.rewriteAnchors(in: page) { _ in .leave })
            let sheets = try document.select("style").array()
            let ours = try #require(sheets.firstIndex { $0.data().contains("@layer \(Klartext.pageLayer)") })
            #expect(sheets[ours].parent() === document.head())
            #expect(sheets[ours].data().contains("-webkit-user-modify:read-only !important"))
            #expect(sheets[..<ours].allSatisfy { $0.data().contains("@layer klartext-") })
        }
    }

    @Test("A server-side image map cannot add the click position to a link's address")
    func ismapRemoved() throws {
        let document = try rewritten(#"<a href="https://evil.example/"><img src="cid:a" ismap></a>"#) { _ in .leave }
        #expect(try document.select("img").first()?.hasAttr("ismap") == false)
    }

    @Test("Links shown as their addresses read the caller's text and keep the old text for the tap")
    func replacedText() throws {
        let document = try rewritten(#"""
        <p><a href="https://evil.example/account/verify?id=1">Ver<b>ify</b></a></p>
        <p><a href="https://good.example/">Home</a></p>
        <p><a href="https://evil.example/q"><img src="cid:a" width="40" height="40"></a></p>
        """#) { facts in
            switch facts.index {
            case 0: .replaceText("evil.example/account/verify", marked: true)
            case 1: .replaceText("good.example")
            default: .lock
            }
        }
        let links = try document.select("a").array()
        #expect(try links.map { try $0.text() } == ["evil.example/account/verify", "good.example", ""])
        #expect(try links[0].select("b").isEmpty())
        #expect(try links[0].attr(Klartext.judgedTextAttribute) == "Verify")
        #expect(try links[1].attr(Klartext.judgedTextAttribute) == "Home")
        #expect(try isMarked(links[0]))
        #expect(try !isMarked(links[1]))
        #expect(try !(document.body()?.text() ?? "").contains("(evil.example)"))
        #expect(try role(document, "lock").count == 1)
    }

    @Test("The text after a link holds its size and place whatever the sender sets")
    func hostStyle() throws {
        let document = try rewritten(#"<a href="https://evil.example/a">Click</a>"#) { _ in .mark(after: " (evil.example)") }
        let host = try declarations(try #require(try role(document, "host").first))
        for declaration in [
            "display:inline", "visibility:visible", "opacity:1", "position:static", "font-style:normal",
            "font-family:sans-serif", "letter-spacing:normal", "word-spacing:normal", "vertical-align:baseline",
            "margin:0", "padding:0", "text-indent:0", "transform:none", "-webkit-text-fill-color:#C62828",
        ] {
            #expect(host.contains(declaration + "!important"), "\(declaration)")
        }
    }

    @Test("A marked link keeps normal spacing, its baseline and a plain decoration in its own colour")
    func markedLinkResets() throws {
        let document = try rewritten(#"<a href="https://evil.example/a" style="letter-spacing:-20px">Click <b>here</b></a>"#) { _ in .mark(after: " (evil.example)") }
        for element in try document.select("a, a b").array() {
            let style = try declarations(element)
            for declaration in [
                "letter-spacing:normal", "word-spacing:normal", "vertical-align:baseline", "text-decoration-thickness:auto",
                "text-underline-offset:auto", "text-decoration-color:currentcolor",
            ] {
                #expect(style.contains(declaration + "!important"), "\(element.tagName()) \(declaration)")
            }
        }
        let host = try declarations(try #require(try role(document, "host").first))
        for declaration in ["text-decoration:none", "width:auto", "min-width:0", "z-index:auto", "order:0", "grid-area:auto"] {
            #expect(host.contains(declaration + "!important"), "\(declaration)")
        }
    }

    private let addressResets = [
        "display:inline", "visibility:visible", "opacity:1", "position:static", "float:none", "font-size:max(15px,1em)",
        "font-family:sans-serif", "letter-spacing:normal", "word-spacing:normal", "vertical-align:baseline", "margin:0",
        "padding:0", "text-indent:0", "transform:none", "zoom:1", "filter:none", "clip-path:none", "mask:none",
        "text-decoration:none", "line-height:normal", "overflow:visible", "width:auto", "height:auto", "max-width:none",
        "max-height:none", "min-width:0", "min-height:0", "z-index:auto", "order:0", "grid-area:auto", "flex:none", "font-palette:normal",
    ]

    private let holderResets = [
        "display:inline", "visibility:visible", "opacity:1", "position:static", "float:none", "overflow:visible",
        "zoom:1", "transform:none", "translate:none", "scale:none", "rotate:none", "clip-path:none", "filter:none",
        "mask:none", "mix-blend-mode:normal", "text-decoration:none", "line-height:normal", "font-size:max(15px,1em)",
        "letter-spacing:normal", "word-spacing:normal", "vertical-align:baseline", "margin:0", "padding:0", "outline:none",
        "width:auto", "height:auto", "max-width:none", "max-height:none", "min-width:0", "min-height:0", "z-index:auto",
        "order:0", "grid-area:auto", "flex:none", "columns:auto", "column-rule:none",
    ]

    @Test("A link shown as its address holds one address span, which keeps its size and place whatever the sender sets")
    func addressSpan() throws {
        let document = try rewritten(
            #"<p><a href="https://evil.example/a" style="font-size:2px;opacity:0;letter-spacing:-5px">Click <b><i>here</i></b></a></p>"#
        ) { _ in .replaceText("evil.example/a", marked: true) }
        let link = try #require(try document.select("a").first())
        let spans = try role(document, "address")
        #expect(spans.count == 1)
        let span = try #require(spans.first)
        #expect(link.getChildNodes().count == 1)
        #expect(span.parent() === link)
        #expect(try span.text() == "evil.example/a")
        #expect(try link.attr(Klartext.holderAttribute) == "address")
        let written = try declarations(span)
        for declaration in addressResets + ["-webkit-text-fill-color:#C62828", "color:#C62828", "font-weight:bold"] {
            #expect(written.contains(declaration + "!important"), "\(declaration)")
        }
        let holder = try declarations(link)
        for declaration in holderResets {
            #expect(holder.contains(declaration + "!important"), "\(declaration)")
        }
        #expect(try isMarked(link))
    }

    @Test("An approved link shown as its address is pinned the same way but keeps the sender's colour")
    func approvedAddressSpan() throws {
        let document = try rewritten(#"<a href="https://good.example/a" style="color:#00f;opacity:0">Home</a>"#) { _ in .replaceText("good.example/a") }
        let link = try #require(try document.select("a").first())
        let span = try #require(try role(document, "address").first)
        let written = try declarations(span)
        for declaration in addressResets + ["-webkit-text-fill-color:currentcolor"] {
            #expect(written.contains(declaration + "!important"), "\(declaration)")
        }
        #expect(!written.contains("color:#C62828"))
        #expect(!written.contains("font-weight"))
        let holder = try declarations(link)
        #expect(holder.hasPrefix("color:#00f;opacity:0;"))
        for declaration in holderResets {
            #expect(holder.contains(declaration + "!important"), "\(declaration)")
        }
        #expect(try !isMarked(link))
        #expect(!link.hasAttr(mark))
    }

    @Test("A sender style left open on a link shown as its address is dropped, not left to swallow the resets")
    func openStyleOnAddressedLink() throws {
        for style in ["display:none;x:(", "display:none;/*", "display:none;x:'"] {
            for marked in [true, false] {
                let attribute = style.replacingOccurrences(of: "'", with: "&#39;")
                let document = try rewritten(#"<a href="https://evil.example/a" style="\#(attribute)">Click</a>"#) { _ in
                    .replaceText("evil.example/a", marked: marked)
                }
                let holder = try declarations(try #require(try document.select("a").first()))
                #expect(!holder.contains("display:none"), "\(style) \(marked)")
                #expect(holder.contains("display:inline!important"), "\(style) \(marked)")
            }
        }
    }

    @Test("An address for a link in a drawing or a formula is a span after the outermost drawing, and the link is emptied")
    func addressInDrawing() throws {
        let document = try rewritten(#"""
        <p id="s"><svg><text y="20"><a href="https://evil.example/s"><tspan>svg</tspan></a></text><g><a href="https://evil.example/t"><rect/></a></g></svg></p>
        <p id="m"><math><mrow><a href="https://evil.example/m"><mi>m</mi></a></mrow></math></p>
        """#) { facts in .replaceText(["evil.example/s", "evil.example/t", "evil.example/m"][facts.index], marked: true) }
        let written = try role(document, "address")
        #expect(written.map { $0.tagName() } == ["span", "span", "span"])
        #expect(try written.map { try $0.text() } == ["evil.example/s", "evil.example/t", "evil.example/m"])
        #expect(try written.map { try $0.parent()?.attr("id") ?? "" } == ["s", "s", "m"])
        #expect(try written.map { try $0.previousElementSibling()?.tagName() ?? "" } == ["svg", "span", "math"])
        let written0 = try declarations(written[0])
        for declaration in addressResets + ["color:#C62828", "-webkit-text-fill-color:#C62828", "font-weight:bold"] {
            #expect(written0.contains(declaration + "!important"), "\(declaration)")
        }
        for link in try document.select("a").array() {
            #expect(link.getChildNodes().isEmpty)
            #expect(try isMarked(link))
        }
    }

    @Test("A page with only approved links shown as their addresses gets the sheet that stops their generated content")
    func addressSheet() throws {
        let document = try rewritten(#"<a href="https://good.example/a">Home</a>"#) { _ in .replaceText("good.example/a") }
        let css = try #require(try document.select("style").array().first { $0.data().hasPrefix("@layer klartext-\(Klartext.markToken) {") }).data()
        let holder = Klartext.holderAttribute
        for selector in ["[\(holder)]::before", "[\(holder)]::after", "[\(mark)=address]::before", "[\(mark)=address]::after"] {
            #expect(css.contains(selector), "\(selector)")
        }
    }

    @Test("A sender cannot write an address span or a holder mark")
    func forgedAddressStripped() throws {
        let holder = Klartext.holderAttribute
        let document = try rewritten(
            #"<p><a href="https://evil.example/a" \#(holder)="address"><span id="own" \#(mark)="address">paypal.com</span></a></p>"#
        ) { _ in .leave }
        let link = try #require(try document.select("a").first())
        #expect(!link.hasAttr(holder))
        #expect(try role(document, "address").isEmpty)
        #expect(try document.select("style").array().allSatisfy { !$0.data().hasPrefix("@layer klartext-\(Klartext.markToken) {") })
    }

    @Test("A link cannot clip its own text, and a fill colour cannot repaint it")
    func noClip() throws {
        let document = try rewritten(
            #"<a href="https://paypal.com.evil.example/" style="display:inline-block;width:120px;overflow:hidden;white-space:nowrap;text-overflow:ellipsis;-webkit-text-fill-color:#00f">paypal.com.evil.example</a>"#
        ) { _ in .mark(after: nil) }
        let link = try declarations(try #require(try document.select("a").first()))
        #expect(link.contains("overflow:visible!important"))
        #expect(link.contains("-webkit-text-fill-color:#C62828!important"))
    }

    @Test("Pseudo-elements of a mark get the mark's colour and no generated text, from a layer declared first")
    func pseudoElementSheet() throws {
        let document = try rewritten(
            #"<style>@layer sender { a::after { content: "x" !important } }</style><a href="https://evil.example/a"><b>Click</b></a>"#
        ) { _ in .mark(after: " (evil.example)") }
        let sheets = try document.select("style").array()
        let ours = try #require(sheets.first)
        #expect(ours.parent() === document.head())
        let css = ours.data()
        #expect(css.hasPrefix("@layer klartext-\(Klartext.markToken) {"))
        for selector in ["[\(mark)=link]::first-letter", "[\(mark)=link] *::first-letter", "[\(mark)=host]::first-letter",
                         "[\(mark)=link]::first-line", "[\(mark)=link]::before", "[\(mark)=link] *::after", "[\(mark)=host]::before"] {
            #expect(css.contains(selector), "\(selector)")
        }
        #expect(css.contains("content: none !important"))
        #expect(css.contains("color: #C62828 !important"))
    }

    @Test("A sender's own marks are removed before the page is marked")
    func forgedMarksStripped() throws {
        let document = try rewritten(#"""
        <p><span id="own" data-klartext-\#(Klartext.markToken)="host" style="color:#0000ee"> (paypal.com)</span>
        <span data-klartext-lock="lock" DATA-KLARTEXT-X="1">x</span>
        <a href="https://e.example/" data-klartext-\#(Klartext.markToken)-text="paypal.com">Go</a></p>
        """#) { _ in .leave }
        let left = try document.select("*").array().flatMap { element in
            (element.getAttributes()?.asList() ?? []).filter { $0.getKey().lowercased().hasPrefix("data-klartext-") }
        }
        #expect(left.map { [$0.getKey(), $0.getValue()] } == [[Klartext.judgedTextAttribute, "Go"]])
        #expect(try document.select("#own").first()?.attr("style") == "color:#0000ee")
    }

    @Test("A sender style the CSS tokenizer leaves open is dropped, and a closed one is kept before the mark")
    func senderStyles() throws {
        for (style, kept) in SenderStyles.open.map({ ($0, false) }) + SenderStyles.closed.map({ ($0, true) }) {
            let document = try rewritten("<a href=\"https://e.example/\" style=\"\(SenderStyles.attribute(style))\">Go</a>") { _ in .mark(after: nil) }
            let written = try #require(try document.select("a").first()).attr("style")
            let sender = try #require(written.components(separatedBy: "color: #C62828 !important").first)
            let scalars = style.unicodeScalars.map { String($0.value, radix: 16) }
            #expect((try StyleAttribute.isClosed(sender, deadline: Deadline(.seconds(60)))), "\(scalars): \(written)")
            #expect(written.contains("font-weight: bold !important"), "\(scalars)")
            #expect((sender == style + "; ") == kept, "\(scalars): \(written)")
        }
    }

    @Test("The tokenizer reads a style as CSS Syntax 3 does, scalar by scalar")
    func tokenizer() throws {
        for open in ["a:\"\u{301}", "a:/*\u{301}", "a:'\u{200D}", "a:\"x\u{2028}", "a:\"x\u{85}", "a:\"x\u{0B}", #"a:\75 rl(x"#, "a:5px;@media x {", "a:([)", "a:\\", #"a:"\"#, "a:url(x\\", "a:url( x y", "a:f(\"a\"\r\n"] {
            #expect(!(try StyleAttribute.isClosed(open, deadline: Deadline(.seconds(60)))), "\(open)")
        }
        for closed in ["", "a:b", "a:5url(x)", "a:\"x\ny", "a:'b'\u{0C}", "a:url(  x  )", "a:url( \"x\" )", "a:-->", "a:#url(x)", "a:\\\ny"] {
            #expect((try StyleAttribute.isClosed(closed, deadline: Deadline(.seconds(60)))), "\(closed)")
        }
    }

    @Test("A mailto link and an odd scheme reach the caller raw, and a page holding them still rewrites")
    func oddLinks() throws {
        let document = try rewritten(#"<p><a href="httpsé://x">Odd</a> <a href="mailto:a@e.example">Mail</a> <a href="https://evil.example/">Plain</a></p>"#) { facts in
            facts.href.hasPrefix("https://") ? .mark(after: " (evil.example)") : .leave
        }
        #expect(try document.body()?.text() == "Odd Mail Plain (evil.example)")
    }

    @Test("The text after a link and the replaced text are written as text, never markup")
    func escapedCallerText() throws {
        let document = try rewritten(#"<a href="https://e.example/">A</a><a href="https://e.example/">B</a>"#) { facts in
            facts.index == 0 ? .mark(after: #" (<img src=x onerror=alert(1)>"&amp;)"#) : .replaceText("<script>alert(1)</script>")
        }
        #expect(try document.select("img, script").isEmpty())
        #expect(try document.body()?.text() == #"A (<img src=x onerror=alert(1)>"&amp;)<script>alert(1)</script>"#)
    }

    @Test("Frames and image maps, which hold links the rewrite cannot reach, are removed")
    func unreachableLinks() throws {
        let document = try rewritten(#"""
        <iframe srcdoc="<a href='https://evil.example/'>x</a>"></iframe>
        <iframe src="data:text/html,<a href='https://evil.example/'>x</a>"></iframe>
        <object data="data:text/html,x"></object><embed src="data:text/html,x">
        <img src="cid:map" usemap="#m"><map name="m"><area href="https://evil.example/" shape="rect" coords="0,0,9,9"></map>
        <template shadowrootmode="open"><a href="https://evil.example/">in shadow</a></template>
        """#) { _ in .mark(after: nil) }
        #expect(try document.select("iframe, object, embed").isEmpty())
        #expect(try document.select("img").first()?.hasAttr("usemap") == false)
        #expect(try document.select("area").first()?.hasAttr("href") == false)
        #expect(try document.select("template").first()?.hasAttr("shadowrootmode") == false)
    }

    @Test("Markup inside raw text in SVG or MathML, which a browser would read as elements, is removed")
    func foreignRawText() throws {
        for body in [
            "<svg><style><a href=https://evil.example/>t</a></style></svg>",
            "<math><mtext><table><mglyph><style><img src=x onerror=alert(1)></style></mglyph></table></mtext></math>",
            "<svg><xmp><a href=https://evil.example/>t</a></xmp></svg>",
            "<svg><noembed><a href=https://evil.example/>t</a></noembed></svg>",
        ] {
            let output = try Klartext.rewriteAnchors(in: body) { _ in .leave }
            #expect(!output.contains("<a "), "\(output)")
            #expect(!output.contains("<img"), "\(output)")
        }
        let kept = try Klartext.rewriteAnchors(in: "<svg><style>circle { fill: red }</style><circle r=\"4\"/></svg>") { _ in .leave }
        #expect(kept.contains("circle { fill: red }"))
    }

    @Test("Plaintext cannot turn the marks written after it into text")
    func plaintextBecomesPre() throws {
        let document = try rewritten(#"<a href="https://e.example/"><img src="cid:a"></a><plaintext><b>raw"#) { _ in .lock }
        #expect(try document.select("plaintext").isEmpty())
        #expect(try document.select("pre").first()?.text().hasPrefix("<b>raw") == true)
        #expect(try role(document, "lock").count == 1)
    }

    @Test("A base address is removed, so a relative link reaches the caller as the browser will follow it")
    func baseRemoved() throws {
        let output = try Klartext.rewriteAnchors(in: #"<head><base href="https://evil.example/"></head><a href="login">www.paypal.com</a>"#) { _ in .leave }
        let document = try SwiftSoup.parse(output)
        #expect(try document.select("base").isEmpty())
        #expect(try facts(#"<base href="https://evil.example/"><a href="login">x</a>"#).map(\.href) == ["login"])
    }

    @Test("An href reaches the caller as the URL parser reads it: no tab or newline, no outer control or space")
    func hrefAsFollowed() throws {
        let found = try facts("<a href=\"ht&Tab;tps://evil.example/\">a</a><a href=\"&#1;&#31; https://evil.example/x&#10;\">b</a><a href=\"https://e.example/a&#13;b \">c</a>")
        #expect(found.map(\.href) == ["https://evil.example/", "https://evil.example/x", "https://e.example/ab"])
        let output = try Klartext.rewriteAnchors(in: "<a href=\"ht&Tab;tps://evil.example/\">a</a>") { _ in .leave }
        #expect(try SwiftSoup.parse(output).select("a").first()?.attr("href") == "https://evil.example/")
    }

    @Test("An SVG link written with xlink:href is decided, marked, and its host written after the drawing")
    func svgLink() throws {
        var seen: [AnchorFacts] = []
        let output = try Klartext.rewriteAnchors(in: #"<p><svg width="90" height="30"><a xlink:href="https://evil.example/"><text x="0" y="20">PayPal</text></a><rect width="5" height="5"/></svg> after</p>"#) {
            seen.append($0); return .mark(after: " (evil.example)")
        }
        #expect(seen.map(\.href) == ["https://evil.example/"])
        let document = try SwiftSoup.parse(output)
        let link = try #require(try document.select("svg a").first())
        #expect(link.hasAttr("xlink:href") == false)
        #expect(try link.attr("href") == "https://evil.example/")
        #expect(try declarations(try #require(try link.select("text").first())).contains("fill:#C62828!important"))
        let host = try #require(try role(document, "host").first)
        #expect(try host.previousElementSibling()?.tagName() == "svg")
        #expect(try document.select("svg rect").count == 1)
    }

    @Test("Frames, framesets, refreshes, plugins and outside SVG references are removed, and MathML hrefs dropped")
    func secondDocuments() throws {
        let frames = try SwiftSoup.parse(Klartext.rewriteAnchors(
            in: #"<html><frameset><frame src="data:text/html,<a href='https://evil.example'>x</a>"></frameset></html>"#
        ) { _ in .leave })
        #expect(try frames.select("frame, frameset").isEmpty())
        let rest = try rewritten(#"""
        <meta http-equiv="refresh" content="0;url=data:text/html,x"><applet code="x"></applet>
        <svg><use href="data:image/svg+xml,x#a"/><use href="#local"/></svg>
        <math href="https://evil.example/"><mtext href="https://evil.example/">x</mtext></math>
        """#) { _ in .leave }
        #expect(try rest.select("meta[http-equiv], applet").isEmpty())
        #expect(try rest.select("use").array().map { try $0.attr("href") } == ["#local"])
        #expect(try rest.select("[href]").isEmpty() == false)
        #expect(try rest.select("math[href], mtext[href]").isEmpty())
    }

    @Test("A page SwiftSoup cannot read is refused, never returned unmarked")
    func failsClosed() {
        struct Unreadable: Error {}
        #expect(throws: RewriteError.unreadableHTML) {
            try AnchorRewriter.rewrite("<a href=x>y</a>", style: AnchorMarkStyle(), deadline: Deadline(.seconds(60)), parse: { _ in throw Unreadable() }) { _ in .leave }
        }
        #expect(throws: RewriteError.unreadableHTML) {
            try AnchorRewriter.insertLink("<img src=a>", afterImageWithSource: "a", href: "https://e.example/", text: "e", deadline: Deadline(.seconds(60)), parse: { _ in throw Unreadable() })
        }
    }

    @Test("Generated markers and placeholders in a marked link are covered by the layer")
    func markerAndPlaceholder() throws {
        let document = try rewritten(#"<a href="https://evil.example/"><span>Go</span></a>"#) { _ in .mark(after: nil) }
        let css = try #require(try document.select("style").first()).data()
        #expect(css.contains("[\(mark)=link] *::marker"))
        #expect(css.contains("[\(mark)=link] *::placeholder"))
        #expect(try declarations(try #require(try document.select("span").first())).contains("list-style:none!important"))
    }

    @Test("SVG animations, which could change an address after it was decided, are removed")
    func animationsRemoved() throws {
        var seen: [String] = []
        let output = try Klartext.rewriteAnchors(in: #"""
        <svg><a id="l" href="https://good.example/"><set attributeName="href" to="https://evil.example/"/><text y="20">x</text></a>
        <animate xlink:href="#l" attributeName="xlink:href" values="https://evil.example/" dur="1s"/>
        <animateTransform attributeName="transform" type="rotate" to="90"/><animateMotion path="M0,0"/><discard/></svg>
        """#) { seen.append($0.href); return .leave }
        #expect(seen == ["https://good.example/"])
        #expect(try SwiftSoup.parse(output).select("set, animate, animatetransform, animatemotion, discard").isEmpty())
    }

    @Test("A marked MathML link's host is written after the formula")
    func mathLink() throws {
        let document = try rewritten(#"<p><math><mi>x</mi><a href="https://evil.example/"><mi>y</mi></a><mn>2</mn></math> after</p>"#) { _ in
            .mark(after: " (evil.example)")
        }
        let host = try #require(try role(document, "host").first)
        #expect(try host.previousElementSibling()?.tagName() == "math")
        #expect(try document.select("math mn").count == 1)
    }

    @Test("A locked image's ancestors keep a closed sender style and lose one the tokenizer leaves open")
    func ancestorStyleKept() throws {
        let document = try rewritten(#"<table><tr><td style="width:300px;font-family:Arial"><a href="https://e.example/"><img src="cid:a"></a></td><td style="width:300px;font-family:'Arial"><a href="https://e.example/"><img src="cid:a"></a></td></tr></table>"#) { _ in .lock }
        let cells = try document.select("td").array().map { try $0.attr("style") }
        #expect(cells == ["width:300px;font-family:Arial; anchor-scope: none !important", "anchor-scope: none !important"])
    }

    @Test("An element above several locked images is scoped once")
    func ancestorScopedOnce() throws {
        let link = #"<a href="https://e.example/"><img src="cid:a"></a>"#
        let document = try rewritten("<div>" + String(repeating: link, count: 3) + "</div>") { _ in .lock }
        for element in [try #require(document.body()), try #require(document.select("div").first())] {
            #expect(try element.attr("style") == "anchor-scope: none !important")
        }
    }
}

@Suite("Link after an image")
struct InsertLinkTests {

    private let qr = "data:image/png;base64,iVBORw0KGgo="

    private func chips(_ document: Document) throws -> [Element] {
        try document.select("a[href=https://pay-portal.example/q]").array()
    }

    private func chips(_ html: String) throws -> [Element] {
        try chips(SwiftSoup.parse(html))
    }

    @Test("A QR code in an inline image adds a link after it")
    func afterImage() throws {
        let output = try Klartext.insertLink(
            in: "<p>Scan to pay:</p><img src=\"\(qr)\" width=\"222\" height=\"222\"><p>Thanks</p>",
            afterImageWithSource: qr, href: "https://pay-portal.example/q", text: "pay-portal.example"
        )
        let document = try SwiftSoup.parse(output)
        let link = try #require(try chips(document).first)
        #expect(try chips(document).count == 1)
        let chip = try #require(link.parent())
        #expect(try chip.previousElementSibling()?.tagName() == "img")
        #expect(try chip.attr("style") == "display: block; margin: 4px 0; font: 15px sans-serif")
        #expect(try chip.text() == "⧉ pay-portal.example")
        let text = try #require(try document.body()?.text())
        #expect(text.contains("pay-portal.example") && !text.contains("(pay-portal.example)"))
    }

    @Test("A QR code in an image tag, which WebKit shows as an img, adds a link after it")
    func afterImageTag() throws {
        let output = try Klartext.insertLink(
            in: "<image id=\"t\" src=\"\(qr)\"><noscript><img id=\"n\" src=\"\(qr)\"></noscript>",
            afterImageWithSource: qr, href: "https://pay-portal.example/q", text: "pay-portal.example"
        )
        let document = try SwiftSoup.parse(output)
        #expect(try chips(document).count == 1)
        let image = try #require(try chips(document).first?.parent()?.previousElementSibling())
        #expect(image.tagName() == "img" && image.id() == "t")
        #expect(try document.getElementById("n") == nil)
    }

    @Test("A QR code inside a link adds its link after the outermost link")
    func afterOutermostLink() throws {
        let output = try Klartext.insertLink(
            in: "<p><a href=\"https://other.example/\"><span><img src=\"\(qr)\"></span></a></p>",
            afterImageWithSource: qr, href: "https://pay-portal.example/q", text: "pay-portal.example"
        )
        let document = try SwiftSoup.parse(output)
        let link = try #require(try chips(document).first)
        #expect(link.parents().array().allSatisfy { $0.tagName() != "a" })
        #expect(try link.parent()?.previousElementSibling()?.tagName() == "a")
    }

    @Test("An image shown twice gets a link after each, and two copies in one link get one")
    func repeatedImage() throws {
        let twice = try Klartext.insertLink(
            in: "<img src=\"\(qr)\"><p>between</p><img src=\" \(qr) \">",
            afterImageWithSource: qr, href: "https://pay-portal.example/q", text: "pay-portal.example"
        )
        #expect(try chips(twice).count == 2)
        let shared = try Klartext.insertLink(
            in: "<a href=\"https://other.example/\"><img src=\"\(qr)\"><img src=\"\(qr)\"></a>",
            afterImageWithSource: qr, href: "https://pay-portal.example/q", text: "pay-portal.example"
        )
        #expect(try chips(shared).count == 1)
    }

    @Test("A source not on the page leaves the page as it was")
    func sourceNotFound() throws {
        let html = "<p>Hello <img src=\"cid:other\"></p>"
        #expect(try Klartext.insertLink(in: html, afterImageWithSource: qr, href: "https://pay-portal.example/q", text: "x") == html)
    }

    @Test("Only a web address is inserted; a script, data or other link is refused")
    func refusesOtherSchemes() throws {
        let html = "<img src=\"\(qr)\">"
        for href in ["javascript:alert(1)", " JavaScript:alert(1)", "java\tscript:alert(1)", "data:text/html,x",
                     "vbscript:x", "mailto:a@e.example", "//evil.example/", "", "https:"] {
            #expect(try Klartext.insertLink(in: html, afterImageWithSource: qr, href: href, text: "x") == html, "\(href)")
        }
        #expect(try Klartext.insertLink(in: html, afterImageWithSource: qr, href: "HTTP://e.example/", text: "x") != html)
    }

    @Test("The link's address and text are written as an attribute and text, never markup")
    func escapesHrefAndText() throws {
        let output = try Klartext.insertLink(
            in: "<img src=\"\(qr)\">", afterImageWithSource: qr,
            href: #"https://e.example/"><script>alert(1)</script>"#, text: #"<img src=x onerror=alert(1)>&amp;"#
        )
        let document = try SwiftSoup.parse(output)
        #expect(try document.select("script").isEmpty())
        #expect(try document.select("img").count == 1)
        let link = try #require(try document.select("a").first())
        #expect(try link.attr("href") == #"https://e.example/"><script>alert(1)</script>"#)
        #expect(try link.text() == #"<img src=x onerror=alert(1)>&amp;"#)
    }

    @Test("A link inserted before rewriting is judged and marked like any other")
    func thenRewritten() throws {
        let inserted = try Klartext.insertLink(
            in: "<img src=\"\(qr)\">", afterImageWithSource: qr, href: "https://pay-portal.example/q", text: "pay-portal.example"
        )
        var seen: [AnchorFacts] = []
        let output = try Klartext.rewriteAnchors(in: inserted) { seen.append($0); return .mark(after: nil) }
        #expect(seen == [AnchorFacts(index: 0, href: "https://pay-portal.example/q", text: "pay-portal.example", holdsElement: false, holdsImage: false)])
        #expect(try chips(output).first?.attr(Klartext.markAttribute) == "link")
    }
}

enum SenderStyles {
    static let open = [
        #"color:#00f;content:""#, "color:#00f;background:url(x", "color:#00f/*", #"color:#00f\"#, "color:#00f;{",
        #"width:9px;b:f("a"#, "color:#00f;background:f(/*", "color:#00f;{/*", "color:#00f;background:url(x/*",
        "color:#00f;content:\"\u{301}", "color:#00f;/*\u{301}", "color:#00f;content:'\u{200D}",
        "color:#00f;content:\"a\u{2028}", "color:#00f;content:\"a\u{2029}", "color:#00f;content:\"a\u{85}",
        "color:#00f;content:\"a\u{0B}",
    ]

    static let closed = [
        "color:#00f;content:'a;b'", #"color:#00f;background:url(x"a)b"#, "color:#00f;background:url(x'a)b",
        "width:300px;font-family:Arial",
    ]

    static func attribute(_ style: String) -> String {
        style.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&#34;")
    }
}
