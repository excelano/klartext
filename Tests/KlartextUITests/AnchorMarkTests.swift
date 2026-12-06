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
        coordinator.render(html: html, allowRemoteContent: false, in: webView)
        try await waitUntil {
            try await webView.evaluateJavaScript("document.readyState === 'complete' && document.getElementById('end') !== null", in: nil, contentWorld: .defaultClient) as? Bool == true
        }
        try await Task.sleep(for: .milliseconds(200))
        return page
    }

    private func marked(_ body: String, width: CGFloat = 400, _ decide: (AnchorFacts) -> AnchorRewrite) async throws -> Page {
        try await shown(Klartext.rewriteAnchors(in: "<html><body style=\"margin:0;font-size:20px\">\(body)<p id=\"end\"></p></body></html>", decide), width: width)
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

    @Test("A sender style left open cannot swallow the mark")
    func unbalancedSenderStyle() async throws {
        let page = try await marked(#"<a id="link" href="https://evil.example/" style='color:#00f;content:"'>Go</a>"#) { _ in .mark(after: nil) }
        #expect(try await string(page, "return getComputedStyle(document.getElementById('link')).color") == red)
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
        ] {
            #expect(try await yellow(try await marked("<style>\(attack)</style>\(link)") { _ in .lock }) == plain, "\(attack)")
        }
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

    @Test("A message cannot forge the text a tap reports")
    func forgedOriginalText() async throws {
        let page = try await shown(#"<a id="link" href="https://evil.example/" data-klartext-text="paypal.com">Pay</a><p id="end"></p>"#)
        _ = try await value(page, "document.getElementById('link').click()")
        try await waitUntil { !page.links.isEmpty }
        #expect(page.links.first?.text == "Pay")
    }

    @Test("Every link WebKit finds is one the rewrite decided, and no script or handler appears")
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
        ] {
            var decided = 0
            let output = Klartext.rewriteAnchors(in: body + "<p id=\"end\"></p>") { _ in decided += 1; return .mark(after: nil) }
            let page = try await shown(output)
            let found = try await number(page, "return document.querySelectorAll('a[href]').length")
            let unmarked = try await number(page, "return document.querySelectorAll('a[href]:not([\(mark)])').length")
            let scripted = try await number(page, """
            var n = document.querySelectorAll('script').length;
            document.querySelectorAll('*').forEach(function (e) { for (var a of e.attributes) if (/^on/i.test(a.name)) n++; });
            return n;
            """)
            #expect(Int(found) == decided, "\(body)")
            #expect(unmarked == 0, "\(body)")
            #expect(scripted == 0, "\(body)")
        }
    }
}

#endif
