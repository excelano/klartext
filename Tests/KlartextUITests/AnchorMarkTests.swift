// AnchorMarkTests.swift
// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

#if canImport(UIKit)

import Foundation
import Testing
import UIKit
import WebKit
@testable import KlartextUI

@MainActor
@Suite("Marked links in WebKit")
struct AnchorMarkTests {

    private let red = "rgb(198, 40, 40)"
    private let mark = Klartext.markAttribute

    private final class Page {
        let webView: WKWebView
        let coordinator: EmailHTMLView.Coordinator
        var links: [EmailLink] = []

        init(webView: WKWebView, coordinator: EmailHTMLView.Coordinator) {
            self.webView = webView
            self.coordinator = coordinator
        }
    }

    private func shown(_ html: String, width: CGFloat = 400) async throws -> Page {
        let coordinator = EmailHTMLView.Coordinator()
        let webView = EmailHTMLView.makeWebView(parts: [], coordinator: coordinator)
        let page = Page(webView: webView, coordinator: coordinator)
        coordinator.onLink = { page.links.append($0) }
        webView.frame = CGRect(x: 0, y: 0, width: width, height: 800)
        coordinator.render(html: html, images: .remoteContent(allowed: false), in: webView)
        try await waitUntil {
            try await webView.evaluateJavaScript("document.readyState === 'complete' && document.getElementById('end') !== null", in: nil, contentWorld: .defaultClient) as? Bool == true
        }
        try await Task.sleep(for: .milliseconds(200))
        return page
    }

    private func marked(_ body: String, width: CGFloat = 400, _ decide: (AnchorFacts) -> AnchorRewrite) async throws -> Page {
        try await shown(try Klartext.rewriteAnchors(in: "<html><body style=\"margin:0;font-size:20px\">\(body)<p id=\"end\"></p></body></html>", decide), width: width)
    }

    private func value(_ page: Page, _ script: String) async throws -> Any? {
        try await page.webView.callAsyncJavaScript(script, contentWorld: .defaultClient)
    }

    private func string(_ page: Page, _ script: String) async throws -> String {
        try await value(page, script) as? String ?? ""
    }

    private func number(_ page: Page, _ script: String) async throws -> Double {
        (try await value(page, script) as? NSNumber)?.doubleValue ?? .nan
    }

    private func waitUntil(_ condition: () async throws -> Bool) async throws {
        for _ in 0..<100 {
            if (try? await condition()) == true { return }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    private func pixels(_ page: Page, matching wanted: (UInt8, UInt8, UInt8) -> Bool) async throws -> Int {
        let configuration = WKSnapshotConfiguration()
        configuration.afterScreenUpdates = true
        let image = try await page.webView.takeSnapshot(configuration: configuration)
        let cgImage = try #require(image.cgImage)
        let width = cgImage.width, height = cgImage.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let context = try #require(CGContext(
            data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        return stride(from: 0, to: bytes.count, by: 4).filter { wanted(bytes[$0], bytes[$0 + 1], bytes[$0 + 2]) }.count
    }

    private func yellow(_ page: Page) async throws -> Int {
        try await pixels(page) { r, g, b in r > 200 && g > 180 && b < 60 }
    }

    private func blue(_ page: Page) async throws -> Int {
        try await pixels(page) { r, g, b in b > 150 && r < 90 && g < 90 }
    }

    @Test("An unapproved link and everything in it is red and bold whatever the sender's styles say")
    func markedColours() async throws {
        let page = try await marked(#"""
        <style>#p a, #p a span { color: #00f !important; -webkit-text-fill-color: #00f !important; font-weight: 100 !important }</style>
        <p id="p"><a id="link" href="https://evil.example/a" style="color:#0000ee !important;font-weight:normal !important">Click <span id="inner" style="color:#00ee00 !important">here</span></a></p>
        """#) { _ in .mark(after: " (evil.example)") }
        for id in ["link", "inner"] {
            #expect(try await string(page, "return getComputedStyle(document.getElementById('\(id)')).color") == red)
            #expect(try await string(page, "return getComputedStyle(document.getElementById('\(id)')).webkitTextFillColor") == red)
            #expect(try await string(page, "return getComputedStyle(document.getElementById('\(id)')).fontWeight") == "700")
        }
        #expect(try await string(page, "return document.getElementById('p').innerText") == "Click here (evil.example)")
        #expect(try await string(page, "return getComputedStyle(document.querySelector('[\(mark)=host]')).color") == red)
    }

    @Test("No sender style, open or closed, swallows the mark")
    func senderStyles() async throws {
        let open = [
            #"color:#00f;content:""#, "color:#00f;background:url(x", "color:#00f/*", #"color:#00f\"#, "color:#00f;{",
            #"color:#00f;b:f("a"#, "color:#00f;background:f(/*", "color:#00f;{/*", "color:#00f;background:url(x/*",
            "color:#00f;content:\"\u{301}", "color:#00f;/*\u{301}", "color:#00f;content:'\u{200D}",
            "color:#00f;content:\"a\u{2028}", "color:#00f;content:\"a\u{2029}", "color:#00f;content:\"a\u{85}",
            "color:#00f;content:\"a\u{0B}",
        ]
        let closed = ["color:#00f;content:'a;b'", #"color:#00f;background:url(x"a)b"#, "color:#00f;background:url(x'a)b"]
        for style in open + closed {
            let attribute = style.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&#34;")
            let page = try await marked("<a id=\"link\" href=\"https://evil.example/\" style=\"\(attribute)\">Go</a>") { _ in .mark(after: nil) }
            let scalars = style.unicodeScalars.map { String($0.value, radix: 16) }
            #expect(try await string(page, "return getComputedStyle(document.getElementById('link')).color") == red, "\(scalars)")
            #expect(try await string(page, "return getComputedStyle(document.getElementById('link')).fontWeight") == "700", "\(scalars)")
        }
    }

    @Test("Generated text and first-letter colours a sender writes, however specific or layered, are not drawn")
    func pseudoElements() async throws {
        for attack in [
            #"#p a::after { content: " paypal" !important; color: #00f !important }"#,
            #"html body #p b::before { content: "paypal" !important; color: #00f !important }"#,
            #"#p a::first-letter { color: #00f !important; -webkit-text-fill-color: #00f !important }"#,
            #"#p b::first-letter { color: #00f !important }"#,
            #"#p a::first-line { color: #00f !important }"#,
            #"#p > span::before { content: "paypal" !important; color: #00f !important }"#,
            #"#p > span::first-letter { color: #00f !important }"#,
            #"@layer sender { #p a::after { content: "paypal" !important; color: #00f !important } }"#,
        ] {
            let page = try await marked(#"<style>\#(attack)</style><p id="p"><a href="https://evil.example/a" style="display:inline-block"><b>Click</b></a></p>"#) { _ in
                .mark(after: " (evil.example)")
            }
            #expect(try await blue(page) == 0, "\(attack)")
        }
        let unmarked = try await marked(#"<style>#p a::after { content: " paypal"; color: #00f }</style><p id="p"><a href="https://good.example/">Click</a></p>"#) { _ in .leave }
        #expect(try await blue(unmarked) > 0)
    }

    @Test("The text after a link keeps its size whatever the sender sets")
    func hostSize() async throws {
        for body in [
            #"<p style="font-size:0"><a href="https://evil.example/a" style="font-size:20px">Click</a></p>"#,
            #"<style>p > span { letter-spacing: -100px !important; word-spacing: -100px !important; text-indent: -5000px !important; margin-left: -5000px !important; font-size: 0 !important; position: absolute !important; left: -9999px !important; opacity: 0 !important }</style><p><a href="https://evil.example/a">Click</a></p>"#,
        ] {
            let page = try await marked(body) { _ in .mark(after: " (evil.example)") }
            #expect(try await number(page, "return document.querySelector('[\(mark)=host]').getBoundingClientRect().width") > 60, "\(body)")
            #expect(try await number(page, "return document.querySelector('[\(mark)=host]').getBoundingClientRect().left") >= 0, "\(body)")
        }
        let tiny = try await marked(#"<p style="font-size:0"><a href="https://evil.example/a" style="font-size:20px">Click</a></p>"#) { _ in .mark(after: " (evil.example)") }
        #expect(try await string(tiny, "return getComputedStyle(document.querySelector('[\(mark)=host]')).fontSize") == "15px")
        let large = try await marked(#"<p style="font-size:30px"><a href="https://evil.example/a">Click</a></p>"#) { _ in .mark(after: " (evil.example)") }
        #expect(try await string(large, "return getComputedStyle(document.querySelector('[\(mark)=host]')).fontSize") == "30px")
    }

    private let address = { (_: AnchorFacts) in AnchorRewrite.replaceText("evil.example/path", marked: true) }

    private func box(_ page: Page) async throws -> (left: Double, top: Double, width: Double, height: Double) {
        let rect = "document.querySelector('[\(mark)=address]').getBoundingClientRect()"
        return (
            try await number(page, "return \(rect).left"), try await number(page, "return \(rect).top"),
            try await number(page, "return \(rect).width"), try await number(page, "return \(rect).height")
        )
    }

    @Test("An address written in a link keeps its size, on screen and opaque, whatever the link or its parent sets")
    func addressSize() async throws {
        for body in [
            #"<p><a href="https://evil.example/path" style="font-size:2px;opacity:0">Click</a></p>"#,
            #"<p style="font-size:0"><a href="https://evil.example/path" style="font-size:2px;opacity:0">Click</a></p>"#,
        ] {
            let page = try await marked(body, address)
            let shown = try await box(page)
            #expect(shown.height >= 15 && shown.width > 60, "\(body): \(shown)")
            #expect(shown.left >= 0 && shown.top >= 0 && shown.left + shown.width <= 400, "\(body): \(shown)")
            #expect(try await string(page, "return getComputedStyle(document.querySelector('[\(mark)=address]')).opacity") == "1")
            #expect(try await string(page, "return getComputedStyle(document.querySelector('a')).opacity") == "1")
        }
    }

    @Test("An address replaces everything the link held")
    func addressReplacesChildren() async throws {
        let page = try await marked(#"<p><a href="https://x.example/p"><b><i>t</i></b></a></p>"#) { _ in .replaceText("x.example/p", marked: true) }
        #expect(try await number(page, "return document.querySelector('a').childNodes.length") == 1)
        #expect(try await string(page, "return document.querySelector('a').firstChild.getAttribute('\(mark)')") == "address")
        #expect(try await string(page, "return document.querySelector('a').innerText") == "x.example/p")
    }

    @Test("An address for a link in a drawing or a formula is written after it, where the drawing's styles cannot reach it")
    func addressInDrawing() async throws {
        let drawings = [
            #"<svg width="300" height="40"><text y="30" font-size="2"><a href="https://evil.example/path"><tspan>Click</tspan></a></text></svg>"#,
            #"<svg width="300" height="40"><a href="https://evil.example/path"><rect width="20" height="20" fill="blue"/></a></svg>"#,
            #"<svg width="300" height="40" viewBox="0 0 3000 400"><text y="300"><a href="https://evil.example/path">Click</a></text></svg>"#,
            #"<math style="font-size:2px"><a href="https://evil.example/path"><mi>m</mi></a></math>"#,
        ]
        let sheet = "<style>a tspan, a text, svg a, svg text { fill-opacity:0 !important; stroke:#fff !important; stroke-width:40px !important; baseline-shift:-3000px !important; font-size:0 !important }</style>"
        let plain = try await red(try await marked(linkPage(), address))
        for drawing in drawings {
            for page in [drawing, sheet + drawing] {
                let shown = try await marked(page, address)
                #expect(try await number(shown, "return document.querySelectorAll('svg [\(mark)=address], math [\(mark)=address]').length") == 0, "\(page)")
                let height = try await number(shown, "return document.querySelector('[\(mark)=address]').getBoundingClientRect().height")
                #expect(height >= 15, "\(page): \(height)")
                let count = try await red(shown)
                #expect(Double(count) >= Double(plain) * 0.8, "\(page): \(count) of \(plain)")
            }
        }
    }

    private func linkPage(style: String = "", sheet: String = "") -> String {
        #"<style>a:link, a { \#(style) } \#(sheet)</style><p><a href="https://evil.example/path" style="\#(style.replacingOccurrences(of: "'", with: "&#39;"))">Click</a><i style="display:inline-block;width:300px;height:30px;background:#fff"></i></p>"#
    }

    private let stylesBothModes = [
        "text-decoration:line-through 50px white",
        "text-decoration:underline white;text-decoration-thickness:50px;text-underline-offset:-30px",
        "vertical-align:3000px",
        "display:inline-block;vertical-align:-3000px",
        "vertical-align:-3000px",
        "letter-spacing:-20px;word-spacing:-20px",
        "outline:60px solid white;outline-offset:-30px",
    ]

    private func expectRedKept(_ body: String, baseline: Int, _ what: String, _ decide: (AnchorFacts) -> AnchorRewrite) async throws {
        let count = try await red(try await marked(body, decide))
        #expect(Double(count) >= Double(baseline) * 0.8 && Double(count) <= Double(baseline) * 1.25, "\(what): \(count) of \(baseline)")
    }

    @Test("A link's own style or a sender sheet cannot draw the address written in it out of sight")
    func addressOutOfSight() async throws {
        let baseline = try await red(try await marked(linkPage(), address))
        #expect(baseline > 200)
        for style in stylesBothModes + [
            "display:none;x:(", "display:none;/*", "display:none;x:'",
            "position:absolute;left:5000px;top:5000px", "position:fixed;left:-5000px", "position:relative;left:-5000px",
            "zoom:0.01", "-webkit-text-fill-color:transparent", "opacity:0", "visibility:hidden", "font-size:0;line-height:0",
            "mix-blend-mode:screen", "transform:scale(0)", "filter:opacity(0)", "clip-path:inset(100%)",
            "-webkit-mask-image:linear-gradient(transparent,transparent)", "content-visibility:hidden",
            "margin-left:-5000px", "padding-left:5000px", "border-left:5000px solid white",
        ] {
            try await expectRedKept(linkPage(style: style), baseline: baseline, style, address)
        }
        for sheet in [
            "a span { float:left; width:0; overflow:hidden }",
            "a span { float:left; height:0; overflow:hidden }",
            "a span { text-decoration:line-through 50px white }",
            "a span { line-height:0; max-height:0; overflow:hidden }",
            "a span { opacity:0 !important; font-size:0 !important; outline:60px solid white !important; outline-offset:-30px !important }",
            "p { display:flex } a { width:0; height:0; overflow:hidden; contain:strict }",
            "a::before { content:''; position:absolute; width:900px; height:90px; background:#fff }",
            "a::after { content:''; position:absolute; width:900px; height:90px; background:#fff }",
            "a span::before { content:''; position:absolute; width:900px; height:90px; background:#fff }",
            "@layer sender { a::before { content:'' !important; position:absolute; width:900px; height:90px; background:#fff } }",
            "p { display:flex } a { width:0; overflow:hidden }",
            "p { display:flex } a { flex:0 0 0px; min-width:0 }",
            "p { display:flex; background:#fff } a { z-index:-1 }",
            "p { display:grid; background:#fff } a { z-index:-1 }",
        ] {
            try await expectRedKept(linkPage(sheet: sheet), baseline: baseline, sheet, address)
        }
    }

    @Test("A sender's box cannot cover an approved link's address")
    func approvedAddressCovered() async throws {
        let page = { (sheet: String) in
            #"<style>\#(sheet)</style><p><a href="https://evil.example/path" style="color:#C62828">Click</a></p>"#
        }
        let approved = { (_: AnchorFacts) in AnchorRewrite.replaceText("evil.example/path") }
        let baseline = try await red(try await marked(page(""), approved))
        #expect(baseline > 100)
        for sheet in [
            "a::before { content:''; position:absolute; width:900px; height:90px; background:#fff }",
            "a::after { content:''; position:absolute; width:900px; height:90px; background:#fff }",
            "a { opacity:0 !important; position:absolute !important; left:-5000px !important; text-decoration:line-through 50px white !important }",
        ] {
            try await expectRedKept(page(sheet), baseline: baseline, sheet, approved)
        }
    }

    private let closingStyles = ["</style@import x;>", "</STYLE@import x;>", "</style@font-face{}>", "<svg></style@import x;>"].map {
        #"<style>p{}\#($0)<svg width="0" height="0"><font-face font-family="-webkit-sans-serif"><font-face-src><font-face-name name="ZapfDingbatsITC"/></font-face-src></font-face></svg></style>"#
    }

    @Test("A message's own fonts cannot redraw the address or the host")
    func senderFonts() async throws {
        let marking = { (_: AnchorFacts) in AnchorRewrite.mark(after: " (evil.example)") }
        for (decide, role) in [(address, "address"), (marking, "host")] {
            let width = "return document.querySelector('[\(mark)=\(role)]').getBoundingClientRect().width"
            let baseline = try await number(try await marked(linkPage(), decide), width)
            #expect(baseline > 60)
            for family in ["-webkit-sans-serif", "sans-serif", "Helvetica", "Helvetica Neue", "system-ui", "-apple-system", "Arial"] {
                let face = #"@font-face { font-family: "\#(family)"; src: local("ZapfDingbatsITC"), local("Zapf Dingbats") }"#
                let encoded = face.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
                for sheet in [
                    face, "@media all { \(face) }", "@supports (display: block) { \(face) }", "@layer sender { \(face) }",
                    "@container (min-width: 0) { \(face) }", "@scope (p) { \(face) }", "@import url(\"data:text/css,\(encoded)\");",
                ] {
                    let page = try await marked("<style>\(sheet)</style>" + linkPage(), decide)
                    let shown = try await number(page, width)
                    #expect(abs(shown - baseline) < 0.5, "\(role) \(family) \(sheet): \(shown) against \(baseline)")
                }
            }
            for drawing in [
                #"<svg width="0" height="0"><font-face font-family="-webkit-sans-serif"><font-face-src><font-face-name name="ZapfDingbatsITC"/></font-face-src></font-face></svg>"#,
                #"<svg width="0" height="0"><font horiz-adv-x="500"><font-face font-family="-webkit-sans-serif" units-per-em="1000"/><glyph unicode="e" d="M0 0h500v700H0z"/><glyph unicode="x" d="M0 0h500v700H0z"/></font></svg>"#,
            ] + closingStyles {
                let shown = try await number(try await marked(drawing + linkPage(), decide), width)
                #expect(abs(shown - baseline) < 0.5, "\(role) \(drawing): \(shown) against \(baseline)")
            }
        }
    }

    @Test("A flex or grid container cannot move an address or a host out of its place")
    func flexAndGridPlace() async throws {
        let moves = [
            ("p { display:flex } p::before { content:''; flex:0 0 2000px; order:1 } a { order:2 }", "address"),
            ("p { display:grid; grid-template-columns:repeat(1000, 1px) } a { grid-column:999 }", "address"),
            ("p { display:grid; grid-template-areas:'x y'; grid-template-columns:2000px 10px } a { grid-area:y }", "address"),
            ("p { display:flex } p::before { content:''; flex:0 0 2000px; order:1 } a + span { order:2 }", "host"),
            ("p { display:grid; grid-template-columns:repeat(1000, 1px) } a + span { grid-column:999 }", "host"),
            ("p { display:grid; grid-template-areas:'x y w z'; grid-template-columns:auto auto 2000px 10px } a + span { grid-area:z }", "host"),
            ("p { display:grid; grid-template-rows:repeat(1000, 10px) } a { grid-row:999 }", "address"),
            ("p { display:grid; grid-template-rows:repeat(1000, 10px) } a + span { grid-row:999 }", "host"),
        ]
        for (sheet, role) in moves {
            let page = try await marked(linkPage(sheet: sheet), role == "address" ? address : { _ in .mark(after: " (evil.example)") })
            let rect = "document.querySelector('[\(mark)=\(role)]').getBoundingClientRect()"
            let left = try await number(page, "return \(rect).left")
            let top = try await number(page, "return \(rect).top")
            #expect(left >= 0 && left < 200 && top >= 0 && top < 200, "\(sheet): \(left), \(top)")
        }
    }

    @Test("A link's own style or a sender sheet cannot draw a marked link or its host out of sight")
    func markedOutOfSight() async throws {
        let marking = { (_: AnchorFacts) in AnchorRewrite.mark(after: " (evil.example)") }
        let baseline = try await red(try await marked(linkPage(), marking))
        #expect(baseline > 200)
        for style in stylesBothModes {
            try await expectRedKept(linkPage(style: style), baseline: baseline, style, marking)
        }
        for sheet in [
            "a + span { float:left; width:0; overflow:hidden }",
            "a + span { float:left; height:0; overflow:hidden }",
            "a + span { text-decoration:line-through 50px white }",
            "a + span { line-height:0; max-height:0; overflow:hidden }",
            "p { display:flex } a + span { width:0; height:0; overflow:hidden; contain:strict }",
            "a + span { outline:60px solid white; outline-offset:-30px; border-left:5000px solid white }",
            "a::before { content:''; position:absolute; width:900px; height:90px; background:#fff }",
            "p { display:flex } a + span { width:0 }",
            "p { display:flex } a + span { max-width:0; max-height:0 }",
            "p { display:flex } a + span { flex:0 0 0px }",
            "p { display:flex; background:#fff } a + span { z-index:-1 }",
            "p { display:grid; background:#fff } a + span { z-index:-1 }",
        ] {
            try await expectRedKept(linkPage(sheet: sheet), baseline: baseline, sheet, marking)
        }
    }

    @Test("A link cannot clip its own text")
    func noClip() async throws {
        let page = try await marked(#"<p><a id="link" href="https://paypal.com.evil.example/" style="display:inline-block;width:120px;overflow:hidden;white-space:nowrap;text-overflow:ellipsis">paypal.com.evil.example</a></p>"#) { _ in .mark(after: nil) }
        #expect(try await string(page, "return getComputedStyle(document.getElementById('link')).overflowX") == "visible")
        #expect(try await string(page, "return getComputedStyle(document.getElementById('link')).textOverflow") == "clip")
        let reached = try await number(page, """
        var range = document.createRange(); range.selectNodeContents(document.getElementById('link'));
        return range.getBoundingClientRect().right
        """)
        #expect(reached > 200)
    }

    private let image = "data:image/png;base64,iVBORw0KGgo="

    @Test("An image link's lock badge sits on its image's top left corner at any width")
    func lockBadgePlacement() async throws {
        let body = #"""
        <p style="text-align:center">Pay now: <a href="https://evil.example/"><img src="\#(image)" width="40" height="40"></a></p>
        <p><a href="https://evil.example/b"><img style="display:block;margin:0 auto" src="\#(image)" width="60" height="30"></a></p>
        """#
        for width in [800.0, 400.0] {
            let page = try await marked(body, width: width) { _ in .lock }
            let offsets = try await value(page, """
            var badges = document.querySelectorAll('[\(mark)=lock]'), images = document.querySelectorAll('img'), out = [];
            for (var i = 0; i < badges.length; i++) {
              var b = badges[i].getBoundingClientRect(), m = images[i].getBoundingClientRect();
              out.push([b.left - m.left, b.top - m.top, b.width, b.height]);
            }
            return out;
            """) as? [[Double]]
            #expect(offsets?.count == 2)
            for offset in offsets ?? [] {
                #expect(abs(offset[0]) <= 1 && abs(offset[1]) <= 1, "\(width): \(offset)")
                #expect(offset[2] > 8 && offset[3] > 8, "\(width): \(offset)")
            }
            #expect(try await string(page, "return document.body.innerText").contains("(evil.example)") == false)
        }
    }

    @Test("A badge leaves the page's height as it was")
    func lockBadgeHeight() async throws {
        let body = #"<a href="https://evil.example/b"><img style="display:block" src="\#(image)" width="60" height="30"></a>"#
        let height = "return document.documentElement.scrollHeight"
        let locked = try await number(try await marked(body) { _ in .lock }, height)
        let left = try await number(try await marked(body) { _ in .leave }, height)
        #expect(locked == left)
    }

    @Test("A hidden image link shows no badge")
    func hiddenImage() async throws {
        let page = try await marked(#"<p>Text</p><a href="https://evil.example/"><img style="display:none" src="\#(image)" width="40" height="40"></a>"#) { _ in .lock }
        #expect(try await yellow(page) == 0)
    }

    @Test("A lock badge cannot be shrunk, clipped or blended away")
    func lockBadgeResists() async throws {
        let link = #"<div style="padding:20px"><a href="https://evil.example/"><img src="\#(image)" width="60" height="60" style="display:block"></a></div>"#
        let plain = try await yellow(try await marked(link) { _ in .lock })
        #expect(plain > 100)
        for attack in [
            "body > span { transform: scale(0) !important }",
            "body > span { filter: opacity(0) !important }",
            "body > span { clip-path: inset(50%) !important }",
            "body > span { rotate: 90deg !important; scale: 0 !important; translate: -500px !important }",
            "body > span { zoom: 0.01 !important; mix-blend-mode: screen !important; display: none !important }",
            "body > span, body > span * { visibility: hidden !important; width: 0 !important; height: 0 !important }",
            "body > span { clip: rect(0 0 0 0) !important }",
            "body > span { max-width: 0 !important; max-height: 0 !important }",
            "body > span { -webkit-mask-box-image: linear-gradient(transparent, transparent) !important }",
            "body > span { box-shadow: inset 0 0 0 100px #fff !important; border-image: linear-gradient(#fff, #fff) 1 !important }",
            "div, a { anchor-scope: all !important }",
        ] {
            #expect(try await yellow(try await marked("<style>\(attack)</style>\(link)") { _ in .lock }) == plain, "\(attack)")
        }
    }

    @Test("A sender's anchor scope cannot cut the badge off from its image", arguments: [
        ("padding:20px; anchor-scope: all", "anchor-scope: all", "display:block"),
        ("padding:20px", "anchor-scope: all !important", "display:block; anchor-scope: all !important"),
        ("padding:20px", "", "display:block; anchor-scope: all !important; anchor-name: --x !important"),
    ])
    func anchorScope(div: String, link: String, image imageStyle: String) async throws {
        let link = #"<div style="\#(div)"><a href="https://evil.example/" style="\#(link)"><img src="\#(image)" width="60" height="60" style="\#(imageStyle)"></a></div>"#
        let page = try await marked(link) { _ in .lock }
        let supported = try await value(page, "return CSS.supports('anchor-scope', 'all')") as? Bool ?? false
        print("anchor-scope supported: \(supported)")
        let offset = try await value(page, """
        var b = document.querySelector('[\(mark)=lock]').getBoundingClientRect(), m = document.querySelector('img').getBoundingClientRect();
        return [b.left - m.left, b.top - m.top];
        """) as? [Double]
        #expect(offset.map { abs($0[0]) <= 1 && abs($0[1]) <= 1 } == true, "\(String(describing: offset))")
    }

    private func red(_ page: Page) async throws -> Int {
        try await pixels(page) { r, g, b in r > 150 && g < 90 && b < 90 }
    }

    @Test("An ancestor cannot hide, shrink, reverse or repaint the mark through inherited text properties")
    func inheritedTextAttacks() async throws {
        let link = #"<p id="p"><a id="link" href="https://evil.example/">www.paypal.com</a></p>"#
        let decide: (AnchorFacts) -> AnchorRewrite = { _ in .mark(after: " (evil.example)") }
        let plain = try await red(try await marked(link, decide))
        #expect(plain > 200)
        for attack in [
            "#p { -webkit-text-security: disc !important }",
            "#p { font-size-adjust: 0.01 !important }",
            "#p a, #p span { -webkit-text-stroke: 4px #00f !important; text-shadow: 0 0 0 #00f !important }",
            "#p a, #p span { filter: hue-rotate(230deg) !important }",
            "#p a, #p span { mix-blend-mode: difference !important }",
            "#p > span { background: #C62828 !important; text-transform: lowercase !important; writing-mode: vertical-rl !important }",
        ] {
            let page = try await marked("<style>\(attack)</style>\(link)", decide)
            let count = try await red(page)
            #expect(Double(count) > Double(plain) * 0.8 && Double(count) < Double(plain) * 1.25, "\(attack): \(count) of \(plain)")
            #expect(try await blue(page) == 0, "\(attack)")
        }
        let reversed = try await marked("<style>#p { unicode-bidi: bidi-override !important; direction: rtl !important }</style>\(link)", decide)
        #expect(try await string(reversed, "return getComputedStyle(document.querySelector('[\(mark)=host]')).direction") == "ltr")
        #expect(try await string(reversed, "return getComputedStyle(document.querySelector('[\(mark)=host]')).unicodeBidi") == "isolate")
        let listed = try await marked(#"<style>#p a span { display: list-item !important; list-style: "www.paypal.com " inside !important } #p a span::marker { color: #00f !important }</style><p id="p"><a href="https://evil.example/"><span>Go</span></a></p>"#, decide)
        #expect(try await blue(listed) == 0)
    }

    @Test("A tap on a badge reaches the link beneath it")
    func badgePassesTaps() async throws {
        let page = try await marked(#"<a href="https://evil.example/"><img src="\#(image)" width="60" height="60" style="display:block"></a>"#) { _ in .lock }
        let tag = try await string(page, """
        var b = document.querySelector('[\(mark)=lock]').getBoundingClientRect();
        return document.elementFromPoint(b.left + b.width / 2, b.top + b.height / 2).closest('a') ? 'link' : 'other';
        """)
        #expect(tag == "link")
    }

    @Test("A tap on an SVG link reports its address and text, and its replaced text")
    func svgTap() async throws {
        let page = try await marked(#"<svg width="200" height="40"><a id="a" href="https://evil.example/x"><text y="20">PayPal</text></a><a id="b" href="https://evil.example/y"><text x="100" y="20">Sign in</text></a></svg>"#) { facts in
            facts.index == 0 ? .mark(after: nil) : .replaceText("evil.example/y", marked: true)
        }
        for (id, text) in [("a", "PayPal"), ("b", "Sign in")] {
            page.links = []
            _ = try await value(page, "document.getElementById('\(id)').dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true }))")
            try await waitUntil { !page.links.isEmpty }
            #expect(page.links.first?.text == text, "\(id)")
            #expect(page.links.first?.url.absoluteString.hasPrefix("https://evil.example/") == true, "\(id)")
        }
    }

    @Test("A link an SVG animation would send elsewhere is followed to the address the rewrite decided")
    func animatedHref() async throws {
        var decided: [String] = []
        let page = try await shown(try Klartext.rewriteAnchors(in: #"<svg width="200" height="40"><a id="a" href="https://good.example/"><set attributeName="href" to="https://evil.example/"/><text y="20">Good</text></a></svg><p id="end"></p>"#) {
            decided.append($0.href); return .leave
        })
        try await Task.sleep(for: .milliseconds(300))
        #expect(try await string(page, "return document.getElementById('a').href.animVal") == "https://good.example/")
        _ = try await value(page, "document.getElementById('a').dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true }))")
        try await waitUntil { !page.links.isEmpty }
        #expect(decided == ["https://good.example/"])
        #expect(page.links.first?.url.absoluteString == "https://good.example/")
    }

    @Test("A marked MathML link leaves its formula whole, with the host after it")
    func mathLink() async throws {
        let page = try await marked(#"<p><math><mi>x</mi><a href="https://evil.example/"><mi>y</mi></a><mn>2</mn></math> after</p>"#) { _ in .mark(after: " (evil.example)") }
        #expect(try await number(page, "return document.querySelectorAll('math mn').length") == 1)
        #expect(try await string(page, "return document.querySelector('[\(mark)=host]').previousElementSibling.localName") == "math")
    }

    @Test("A locked image's table cell keeps the width its sender style gives it")
    func ancestorLayoutKept() async throws {
        let page = try await marked(#"<table><tr><td id="cell" style="width:300px;font-family:Arial"><a href="https://e.example/"><img src="\#(image)" width="40" height="40"></a></td></tr></table>"#) { _ in .lock }
        #expect(try await number(page, "return document.getElementById('cell').getBoundingClientRect().width") >= 300)
    }

    @Test("A tap on a MathML link reports its text")
    func mathTap() async throws {
        let page = try await marked(#"<math><a id="m" href="https://evil.example/m"><mi>pay</mi></a></math>"#) { _ in .mark(after: nil) }
        _ = try await value(page, "document.getElementById('m').dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true }))")
        try await waitUntil { !page.links.isEmpty }
        #expect(page.links.first?.text == "pay")
        #expect(page.links.first?.url.absoluteString == "https://evil.example/m")
    }

    @Test("A tap on a link shown as its address reports the text it held")
    func replacedTextTap() async throws {
        let page = try await marked(#"<a id="link" href="https://evil.example/account">Ver<b>ify</b></a>"#) { _ in
            .replaceText("evil.example/account", marked: true)
        }
        #expect(try await string(page, "return document.getElementById('link').innerText") == "evil.example/account")
        _ = try await value(page, "document.getElementById('link').click()")
        try await waitUntil { !page.links.isEmpty }
        #expect(page.links.first == EmailLink(url: URL(string: "https://evil.example/account")!, text: "Verify"))
    }

    @Test("A tap reports the text its link was judged by, hidden text and all")
    func tapReportsJudgedText() async throws {
        var judged: [String] = []
        let page = try await marked(#"""
        <p><a id="l0" href="https://fernweh.example/">evil<span style="display:none"> </span>.example</a></p>
        <p><a id="l1" href="https://evil.example/"><span style="display:none">x</span>mybank.example</a></p>
        <p><a id="l2" href="https://evil.example/q">mybank.example<span style="display:none">evil.example</span></a></p>
        <p><a id="l3" href="https://evil.example/r">a<!-- note -->b<style>p{}</style><br>c</a></p>
        <p><a id="l4" href="https://evil.example/s">  Fish &amp;
         chips </a></p>
        """#) { facts in
            judged.append(facts.text)
            return facts.index == 1 ? .mark(after: " (evil.example)") : .leave
        }
        #expect(judged.count == 5)
        for index in judged.indices {
            page.links = []
            _ = try await value(page, "document.getElementById('l\(index)').click()")
            try await waitUntil { !page.links.isEmpty }
            #expect(page.links.map(\.text) == [judged[index]], "link \(index)")
        }
    }

    private final class Activation: WKNavigationAction {
        private let url: URL
        init(_ url: URL) { self.url = url; super.init() }
        override var navigationType: WKNavigationType { .linkActivated }
        override var request: URLRequest { URLRequest(url: url) }
    }

    @Test("A followed link no click reported takes the text of the one link with its address, or opens nothing")
    func navigationWithoutClick() async throws {
        let page = try await marked(#"""
        <a href="https://one.example/">alpha</a>
        <a href="https://two.example/">beta</a><a href="https://two.example/">gamma</a>
        <a href="https://three.example/">same</a><a href="https://three.example/">same</a>
        """#) { _ in .leave }
        func follow(_ address: String) async throws -> [EmailLink] {
            page.links = []
            page.coordinator.webView(page.webView, decidePolicyFor: Activation(URL(string: address)!)) { _ in }
            try await waitUntil { !page.links.isEmpty }
            try await Task.sleep(for: .milliseconds(300))
            return page.links
        }
        #expect(try await follow("https://one.example/") == [EmailLink(url: URL(string: "https://one.example/")!, text: "alpha")])
        #expect(try await follow("https://three.example/") == [EmailLink(url: URL(string: "https://three.example/")!, text: "same")])
        #expect(try await follow("https://two.example/") == [])
        #expect(try await follow("https://four.example/") == [])
    }

    @Test("A click on a server-side image map follows its link's own address with its judged text")
    func imageMapClick() async throws {
        var judged: [String] = []
        let page = try await marked(#"<a href="https://evil.example/">Pay <img id="map" ismap width="40" height="40" src="data:image/gif;base64,R0lGODlhAQABAAAAACw="></a>"#) { facts in
            judged.append(facts.text)
            return .leave
        }
        _ = try await value(page, "var r = document.getElementById('map').getBoundingClientRect(); document.getElementById('map').dispatchEvent(new MouseEvent('click', {bubbles: true, cancelable: true, clientX: r.left + 10, clientY: r.top + 10}))")
        try await waitUntil { !page.links.isEmpty }
        #expect(page.links == [EmailLink(url: URL(string: "https://evil.example/")!, text: judged.first ?? "-")])
    }

    @Test("A link on a rewritten page that holds no judged text reports none")
    func unstampedLinkReportsNoText() async throws {
        let page = try await marked(#"<a href="https://good.example/">good</a>"#) { _ in .leave }
        _ = try await value(page, "var a = document.createElement('a'); a.id = 'x'; a.href = 'https://evil.example/u'; a.innerHTML = '<span style=\"display:none\">x</span>mybank.example'; document.body.appendChild(a); a.click()")
        try await waitUntil { !page.links.isEmpty }
        #expect(page.links == [EmailLink(url: URL(string: "https://evil.example/u")!, text: "")])
    }

    @Test("A link on a rewritten page that held no links reports no text")
    func unstampedLinkOnLinklessPage() async throws {
        let page = try await marked("<p>no links here</p>") { _ in .leave }
        _ = try await value(page, "var a = document.createElement('a'); a.href = 'https://evil.example/u'; a.textContent = 'mybank.example'; document.body.appendChild(a); a.click()")
        try await waitUntil { !page.links.isEmpty }
        #expect(page.links == [EmailLink(url: URL(string: "https://evil.example/u")!, text: "")])
    }

    @Test("Named elements cannot shadow what the link script calls")
    func clobberedScript() async throws {
        var judged: [String] = []
        let page = try await marked(#"""
        <img name="querySelectorAll" src="data:image/gif;base64,R0lGODlhAQABAAAAACw="><img name="baseURI" src="data:image/gif;base64,R0lGODlhAQABAAAAACw=">
        <a id="l" href="https://approved.example/"><form id="f"><input type="hidden" name="closest"><input type="hidden" name="getAttribute">bank.example</form></a>
        """#) { facts in
            judged.append(facts.text)
            return .leave
        }
        _ = try await value(page, "HTMLElement.prototype.click.call(document.getElementById('f'))")
        try await waitUntil { !page.links.isEmpty }
        #expect(page.links == [EmailLink(url: URL(string: "https://approved.example/")!, text: judged.first ?? "-")])
        page.links = []
        page.coordinator.webView(page.webView, decidePolicyFor: Activation(URL(string: "https://approved.example/")!)) { _ in }
        try await waitUntil { !page.links.isEmpty }
        #expect(page.links.map(\.text) == [judged.first ?? "-"])
    }

    @Test("A message cannot forge the text a tap reports")
    func forgedOriginalText() async throws {
        let page = try await shown(#"<a id="link" href="https://evil.example/" data-klartext-text="paypal.com">Pay</a><p id="end"></p>"#)
        _ = try await value(page, "document.getElementById('link').click()")
        try await waitUntil { !page.links.isEmpty }
        #expect(page.links.first?.text == "Pay")
    }

    @Test("Every link WebKit can follow, in any frame, is one the rewrite decided with the same address")
    func parsersAgree() async throws {
        for body in [
            "<svg><style><a href=https://evil.example/>t</a></style></svg>",
            "<math><mtext><table><mglyph><style><a href=https://evil.example/>t</a><img src=x onerror=alert(1)></style></mglyph></table></mtext></math>",
            "<svg><xmp><a href=https://evil.example/>t</a></xmp></svg>",
            "<svg></p><style><a href=https://evil.example/>t</a></style></svg>",
            "<math><mi><style><a href=https://evil.example/>t</a></style></mi></math>",
            "<noscript><a href=https://evil.example/>t</a></noscript>",
            "<noscript><p title=\"</noscript><a href=https://evil.example/>t</a>\"></noscript>",
            "<p><!-- a --!><a href=https://evil.example/>hi</a> --></p>",
            "<textarea><a href=https://evil.example/>t</a></textarea>",
            "<title><a href=https://evil.example/>t</a></title>",
            "<noembed><a href=https://evil.example/>t</a></noembed>",
            "<noframes><a href=https://evil.example/>t</a></noframes>",
            "<a href=https://e.example/>1<a href=https://evil.example/>2</a></a>",
            "<table><a href=https://evil.example/>fostered</a><tr><td>x</td></tr></table>",
            "<form><math><mtext></form><form><mglyph><style></math><a href=https://evil.example/>t</a>",
            "<head><base href=\"https://evil.example/\"></head><a href=\"login\">www.paypal.com</a>",
            "<a href=\"ht&Tab;tps://evil.example/\">www.paypal.com</a>",
            "<a href=\"&#1; https://evil.example/&#10;\">www.paypal.com</a>",
            "<svg width=90 height=30><a xlink:href=\"https://evil.example/\"><text y=20>PayPal</text></a></svg>",
            "<svg><a href=\"https://e.example/\" xlink:href=\"https://evil.example/\"><text y=20>x</text></a></svg>",
            "<html><frameset><frame src=\"data:text/html,<a href='https://evil.example'>x</a>\"></frameset></html>",
            "<iframe srcdoc=\"<a href='https://evil.example/'>x</a>\"></iframe><object data=\"data:text/html,<a href='https://evil.example/'>x</a>\"></object>",
            "<img src=\"data:image/png;base64,iVBORw0KGgo=\" width=40 height=40 usemap=\"#m\"><map name=m><area href=\"https://evil.example/\" shape=rect coords=\"0,0,40,40\"></map>",
            "<math href=\"https://evil.example/\"><mtext>www.paypal.com</mtext></math>",
            "<meta http-equiv=refresh content=\"0;url=data:text/html,<a href='https://evil.example/'>x</a>\">",
            "<svg><a href=\"https://good.example/\"><set attributeName=\"href\" to=\"https://evil.example/\"/><text y=20>x</text></a></svg>",
            "<svg><a id=\"l\" href=\"https://good.example/\"><text y=20>x</text></a><animate href=\"#l\" attributeName=\"href\" values=\"https://evil.example/\" dur=\"10s\" fill=\"freeze\"/></svg>",
            "<svg><g id=\"s\"/><use href=\"#s\"><set attributeName=\"href\" to=\"data:image/svg+xml,x#a\"/></use></svg>",
            "<svg><use href=\"data:image/svg+xml,<svg xmlns='http://www.w3.org/2000/svg'><a id='a' href='https://evil.example/'><text>x</text></a></svg>#a\"/></svg>",
        ] {
            var decided: [String] = []
            let output = try Klartext.rewriteAnchors(in: body + "<p id=\"end\"></p>") { decided.append($0.href); return .mark(after: nil) }
            let page = try await shown(output)
            let found = try await page.webView.callAsyncJavaScript("""
            var links = [], unmarked = 0, unparsed = 0;
            document.querySelectorAll('*').forEach(function (e) {
              var html = e.namespaceURI === 'http://www.w3.org/1999/xhtml';
              var animated = e.href !== undefined && typeof e.href === 'object' && 'animVal' in e.href;
              var href = animated ? (e.hasAttribute('href') || e.hasAttributeNS('http://www.w3.org/1999/xlink', 'href') ? e.href.animVal : null)
                : (e.getAttribute('href') !== null ? e.getAttribute('href') : e.getAttributeNS('http://www.w3.org/1999/xlink', 'href'));
              var link = href !== null && ((html && (e.localName === 'a' || e.localName === 'area')) ||
                (e.namespaceURI === 'http://www.w3.org/2000/svg' && e.localName === 'a') ||
                e.namespaceURI === 'http://www.w3.org/1998/Math/MathML');
              if (link) {
                links.push(href);
                if (!e.hasAttribute(mark)) unmarked++;
                if (href.replace(/[\\t\\n\\r]/g, '').replace(/^[\\x00-\\x20]+|[\\x00-\\x20]+$/g, '') !== href) unparsed++;
              }
            });
            var external = 0;
            document.querySelectorAll('use').forEach(function (u) { var h = u.href.animVal; if (h && h.charAt(0) !== '#') external++; });
            var scripted = document.querySelectorAll('script').length;
            document.querySelectorAll('*').forEach(function (e) { for (var a of e.attributes) if (/^on/i.test(a.name)) scripted++; });
            return { links: links, decided: decided, unmarked: unmarked, unparsed: unparsed, base: document.baseURI, frames: window.frames.length,
                     framed: document.querySelectorAll('iframe, frame, object, embed, applet').length, scripted: scripted,
                     url: location.href, external: external, refreshing: Array.from(document.querySelectorAll('meta[http-equiv]')).filter(function (m) {
                       return m.getAttribute('http-equiv') !== 'Content-Security-Policy' || m.getAttribute('content') !== "font-src 'none'; style-src 'unsafe-inline'";
                     }).length };
            """, arguments: ["decided": decided, "mark": mark], in: nil, contentWorld: .defaultClient) as? [String: Any]
            #expect(found?["links"] as? [String] == found?["decided"] as? [String], "\(body): \(String(describing: found))")
            #expect((found?["unmarked"] as? NSNumber)?.intValue == 0, "\(body)")
            #expect((found?["unparsed"] as? NSNumber)?.intValue == 0, "\(body)")
            #expect(found?["base"] as? String == "about:blank", "\(body)")
            #expect((found?["frames"] as? NSNumber)?.intValue == 0, "\(body)")
            #expect((found?["framed"] as? NSNumber)?.intValue == 0, "\(body)")
            #expect((found?["scripted"] as? NSNumber)?.intValue == 0, "\(body)")
            #expect(found?["url"] as? String == "about:blank", "\(body)")
            #expect((found?["external"] as? NSNumber)?.intValue == 0, "\(body)")
            #expect((found?["refreshing"] as? NSNumber)?.intValue == 0, "\(body)")
        }
    }
}

#endif
