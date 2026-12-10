// PageDocumentTests.swift
// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import Testing
import SwiftSoup
@testable import Klartext

@Suite("Page document")
struct PageDocumentTests {

    private let head = #"<meta name="k"><style>.k{}</style>"#
    private let viewport = #"<meta name="viewport" content="width=device-width">"#
    private static let remoteImages = ImageDecision.remoteContent(allowed: true)

    private func page(_ html: String) throws -> Document {
        try SwiftSoup.parse(Klartext.pageDocument(html, head: head, viewport: viewport, images: { _ in .load }).html)
    }

    private let probe = #"<html><head ="></head><p>hi</p><style>"> <div id="x" contenteditable style="-webkit-user-modify:read-write!important">edit me</div><a href="https://evil.example/">mybank.example</a></style>"#

    @Test("The view's head goes first in the head the parser finds, whatever comes before it", arguments: [
        "<!-- <head> --><p>x</p>",
        "<!--<header>--><html><head></head><body></body></html>",
        #"<html ="><style>@layer e{*{-webkit-user-modify:read-write!important}}</style>"><head></head><div id="e">x</div>"#,
        #"<html a=x="y"><head a="x"="z"><style>p{}</style></head></html>"#,
        "<style>p{}</style><head></head><p>x</p>",
        "<p>bare</p>",
        "",
    ])
    func headFirst(html: String) throws {
        let document = try page(html)
        let children = try #require(document.head()?.children().array())
        #expect(children.count >= 3)
        #expect(try children[0].attr("name") == "viewport")
        #expect(try children[1].attr("name") == "k")
        #expect(children[2].data() == ".k{}")
    }

    @Test("A sender's stylesheet text reaches the page unchanged, with nothing of the view's inside it")
    func senderSheetUntouched() throws {
        let rewritten = try Klartext.rewriteAnchors(in: probe) { _ in .mark(after: nil) }
        let document = try page(rewritten)
        let sheet = try #require(try document.select("style").array().last)
        #expect(sheet.data().hasPrefix(#"">"#))
        #expect(sheet.data().contains(#"<div id="x""#))
        #expect(try document.select("#x").isEmpty())
        #expect(try document.select("a").isEmpty())
        #expect(try document.head()?.child(1).attr("name") == "k")
    }

    @Test("No noscript reaches the page, in the head or the body, rewritten or not", arguments: [
        "<p>hi</p><noscript><!--</noscript><div id=x>e</div>--></noscript>",
        "<noscript><img src=https://t.example/p.gif width=1 height=1></noscript><p>x</p>",
        "<html><head><noscript><style>p{}</style></noscript></head><body><noscript><noscript>a</noscript></noscript></body></html>",
        "<svg><noscript><p>x</p></noscript></svg>",
    ])
    func noscript(html: String) throws {
        for source in [html, try Klartext.rewriteAnchors(in: html) { _ in .leave }] {
            let output = try Klartext.pageDocument(source, head: head, viewport: viewport, images: Self.remoteImages).html
            #expect(!output.lowercased().contains("noscript"), "\(output)")
            #expect(!output.contains("t.example"))
        }
        #expect(try !Klartext.rewriteAnchors(in: html) { _ in .leave }.lowercased().contains("noscript"))
    }

    @Test("Raw text that a parser reads as markup inside SVG or MathML cannot hide a pixel", arguments: [
        #"<svg><style><img src="https://t.example/p.gif" width="1" height="1"></style></svg>"#,
        #"<math><xmp><img src="https://t.example/p.gif" width="1" height="1"></xmp></math>"#,
        #"<svg><iframe><img src="https://t.example/p.gif" width="1" height="1"></iframe></svg>"#,
        #"<math><iframe><img src="https://t.example/p.gif" width="1" height="1"></iframe></math>"#,
    ])
    func foreignRawText(html: String) throws {
        let output = try Klartext.pageDocument(html, head: head, viewport: viewport, images: Self.remoteImages).html
        #expect(!output.contains("t.example"), "\(output)")
    }

    @Test("An image tag is an img wherever HTML would make it one, and stays an SVG image inside SVG")
    func imageTag() throws {
        let document = try page(#"<image id=a src=x><p><image id=b></p><svg><image id=c href=x /><foreignObject><image id=d></foreignObject></svg><math><mtext><image id=e></mtext></math>"#)
        for (id, tag) in [("a", "img"), ("b", "img"), ("c", "image"), ("d", "img"), ("e", "img")] {
            #expect(try document.getElementById(id)?.tagName().lowercased() == tag, "\(id)")
        }
        let rewritten = try SwiftSoup.parse(Klartext.rewriteAnchors(in: "<image id=a src=x>") { _ in .leave })
        #expect(try rewritten.getElementById("a")?.tagName() == "img")
    }

    private func timed(_ work: () throws -> Void) -> Duration {
        let start = ContinuousClock.now
        try? work()
        return ContinuousClock.now - start
    }

    @Test("A page nested deeper than WebKit builds is refused at once, on every path", arguments: [String](arrayLiteral:
        "<svg>" + String(repeating: "<g>", count: 32000),
        "<svg>" + String(repeating: "<g>", count: 2000) + String(repeating: "<image href=data:x />", count: 400),
        String(repeating: "<div>", count: 509) + #"<p><a href="https://e.example/">e</a></p>"#,
        String(repeating: "<div>", count: 509) + #"<a href="https://e.example/">Pay<!---->here</a>"#,
        String(repeating: "<div>", count: 509) + #"<a href="https://e.example/">Pay<?pi x?>here</a>"#
    ))
    func tooDeep(html: String) {
        let paths: [(String, () throws -> String)] = [
            ("pageDocument", { try Klartext.pageDocument(html, head: head, viewport: viewport, images: Self.remoteImages).html }),
            ("rewriteAnchors", { try Klartext.rewriteAnchors(in: html) { _ in .leave } }),
            ("insertLink", { try Klartext.insertLink(in: html, afterImageWithSource: "data:x", href: "https://e.example/", text: "e") }),
        ]
        for (name, path) in paths {
            var thrown: Error?
            let elapsed = timed { do { _ = try path() } catch { thrown = error; throw error } }
            print("\(name) refused a page \(html.count) bytes long in \(elapsed)")
            #expect(thrown as? RewriteError == .unreadableHTML, "\(name)")
            #expect(elapsed < .seconds(10), "\(name)")
        }
    }

    @Test("A large page takes about as long under a deep wrapper as under a shallow one", arguments: [
        ("<math>", "<mrow>", "<mi/>"),
        ("<svg>", "<g>", "<g/>"),
    ])
    func wideUnderDeep(root: String, wrapper: String, item: String) {
        func page(_ depth: Int) -> String {
            root + String(repeating: wrapper, count: depth) + String(repeating: item, count: 10000)
        }
        let deep = page(505), shallow = page(5)
        let paths: [(String, (String) throws -> String)] = [
            ("pageDocument", { try Klartext.pageDocument($0, head: head, viewport: viewport, images: Self.remoteImages, timeLimit: .seconds(120)).html }),
            ("rewriteAnchors", { try Klartext.rewriteAnchors(in: $0, timeLimit: .seconds(120)) { _ in .leave } }),
            ("insertLink", { try Klartext.insertLink(in: $0, afterImageWithSource: "data:x", href: "https://e.example/", text: "e", timeLimit: .seconds(120)) }),
        ]
        for (name, path) in paths {
            var output = ""
            let deepTime = timed { output = try path(deep) }
            let shallowTime = timed { _ = try path(shallow) }
            print("\(name) prepared a page \(deep.utf8.count) bytes long in \(deepTime), \(shallowTime) when shallow")
            #expect(!output.isEmpty, "\(name)")
            #expect(deepTime < shallowTime * 5, "\(name)")
        }
    }

    private static func deep(_ count: Int, _ item: String) -> String {
        String(repeating: "<div>", count: 505) + String(repeating: item, count: count)
    }

    private static let nestedLinks = (1...100).map { #"<a href="https://e\#($0).example/"><table><tr><td>"# }.joined()
        + String(repeating: "<b>x</b>", count: 1000)
    private static let attributeFlood = String(repeating: "<div>", count: 508)
        + "<p " + (0..<100_000).map { "data-klartext-\($0)=x" }.joined(separator: " ") + ">x</p>"
    private static let pixelFlood = deep(12000, #"<img width="1" height="1" src="https://t.example/p.gif" srcset="https://t.example/p.gif 1x" href="https://t.example/p.gif" xlink:href="https://t.example/p.gif">"#)
    private static let chipFlood = deep(5000, #"<img src="data:x">"#)

    /// The parse runs before the first check, so the bound is the parse's time
    /// plus the limit, with a second's slack for a loaded simulator.
    private static func refusedInTime(_ name: String, _ html: String, _ limit: Duration, _ path: (Duration) throws -> String) {
        let parse = ContinuousClock.now
        _ = try? SwiftSoup.parse(html)
        let parsing = ContinuousClock.now - parse
        var thrown: Error?
        let start = ContinuousClock.now
        do { _ = try path(limit) } catch { thrown = error }
        let elapsed = ContinuousClock.now - start
        print("\(name) refused in \(elapsed) with a limit of \(limit), parsing in \(parsing)")
        #expect(thrown as? RewriteError == .unreadableHTML, "\(name)")
        #expect(elapsed < parsing + limit + .seconds(1), "\(name)")
    }

    @Test("A page that takes longer than the time limit is refused soon after it, on every path")
    func timeLimit() {
        let limit = Duration.milliseconds(500)
        let decide: (AnchorFacts) -> AnchorRewrite = { $0.holdsImage ? .lock : .mark(after: "e.example") }
        Self.refusedInTime("nested links", Self.nestedLinks, limit) { try Klartext.rewriteAnchors(in: Self.nestedLinks, timeLimit: $0, decide) }
        Self.refusedInTime("attribute flood", Self.attributeFlood, limit) { try Klartext.rewriteAnchors(in: Self.attributeFlood, timeLimit: $0, decide) }
        Self.refusedInTime("pixels", Self.pixelFlood, limit) {
            try Klartext.pageDocument(Self.pixelFlood, head: head, viewport: viewport, images: Self.remoteImages, timeLimit: $0).html
        }
        Self.refusedInTime("chips", Self.chipFlood, limit) {
            try Klartext.insertLink(in: Self.chipFlood, afterImageWithSource: "data:x", href: "https://e.example/", text: "e", timeLimit: $0)
        }
    }

    @Test("A page written out far larger than it came in is refused")
    func outputGrowth() {
        let html = #"<a href="https://e.example/">"# + String(repeating: "<br>", count: 20000) + "</a>"
        #expect(throws: RewriteError.unreadableHTML) {
            try Klartext.rewriteAnchors(in: html, timeLimit: .seconds(120)) { _ in .mark(after: nil) }
        }
        #expect(throws: Never.self) { try Klartext.rewriteAnchors(in: html, timeLimit: .seconds(120)) { _ in .leave } }
    }

    @Test("Output is refused past 64 times its input plus 64 KB, or past 16 MB")
    func outputLimits() {
        #expect(throws: Never.self) { try AnchorRewriter.checkGrowth(input: 100, output: 100 * 64 + 65_536) }
        #expect(throws: RewriteError.unreadableHTML) { try AnchorRewriter.checkGrowth(input: 100, output: 100 * 64 + 65_537) }
        #expect(throws: Never.self) { try AnchorRewriter.checkGrowth(input: 1 << 20, output: 16 << 20) }
        #expect(throws: RewriteError.unreadableHTML) { try AnchorRewriter.checkGrowth(input: 1 << 20, output: (16 << 20) + 1) }
    }

    @Test("A time limit already spent refuses even a small page")
    func spentLimit() {
        let html = #"<p><a href="https://e.example/"><img src="data:x"></a></p>"#
        #expect(throws: RewriteError.unreadableHTML) { try Klartext.rewriteAnchors(in: html, timeLimit: .zero) { _ in .leave } }
        #expect(throws: RewriteError.unreadableHTML) {
            try Klartext.insertLink(in: html, afterImageWithSource: "data:x", href: "https://e.example/", text: "e", timeLimit: .zero)
        }
        #expect(throws: RewriteError.unreadableHTML) {
            try Klartext.pageDocument(html, head: head, viewport: viewport, images: Self.remoteImages, timeLimit: .zero).html
        }
    }

    @Test("A page as deep as WebKit builds is prepared", arguments: [500, 508])
    func deepEnough(levels: Int) throws {
        let html = String(repeating: "<div>", count: levels) + #"<p id="deep"><a href="https://e.example/">e</a></p>"#
        let document = try SwiftSoup.parse(Klartext.pageDocument(html, head: head, viewport: viewport, images: Self.remoteImages).html)
        #expect(try document.getElementById("deep") != nil)
        let rewritten = try SwiftSoup.parse(Klartext.rewriteAnchors(in: html) { _ in .leave })
        #expect(try rewritten.getElementById("deep") != nil)
    }

    @Test("A page that sets its own viewport keeps it and gets no other", arguments: [
        #"<meta name="viewport" content="width=600"><p>x</p>"#,
        #"<html><head><META NAME="Viewport" content="width=600"></head></html>"#,
    ])
    func ownViewport(html: String) throws {
        let document = try page(html)
        #expect(try document.select("meta[name=viewport]").array().map { try $0.attr("content") } == ["width=600"])
        #expect(try document.head()?.child(0).attr("name") == "k")
    }

    @Test("A page the parser cannot read is refused")
    func unreadable() {
        struct Unreadable: Error {}
        #expect(throws: RewriteError.unreadableHTML) {
            try Klartext.pageDocument("<p>x</p>", head: head, viewport: viewport, images: { _ in .load }, parse: { _ in throw Unreadable() })
        }
    }
}
