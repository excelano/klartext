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

    private func page(_ html: String) throws -> Document {
        try SwiftSoup.parse(Klartext.pageDocument(html, head: head, viewport: viewport, showingImages: false))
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
            let output = try Klartext.pageDocument(source, head: head, viewport: viewport, showingImages: true)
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
        let output = try Klartext.pageDocument(html, head: head, viewport: viewport, showingImages: true)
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

    @Test("A page nested deeper than WebKit builds is refused at once, on every path", arguments: [
        "<svg>" + String(repeating: "<g>", count: 32000),
        "<svg>" + String(repeating: "<g>", count: 2000) + String(repeating: "<image href=data:x />", count: 400),
        String(repeating: "<div>", count: 509) + #"<p><a href="https://e.example/">e</a></p>"#,
        String(repeating: "<div>", count: 509) + #"<a href="https://e.example/">Pay<!---->here</a>"#,
        String(repeating: "<div>", count: 509) + #"<a href="https://e.example/">Pay<?pi x?>here</a>"#,
    ])
    func tooDeep(html: String) {
        let paths: [(String, () throws -> String)] = [
            ("pageDocument", { try Klartext.pageDocument(html, head: head, viewport: viewport, showingImages: true) }),
            ("rewriteAnchors", { try Klartext.rewriteAnchors(in: html) { _ in .leave } }),
            ("insertLink", { try Klartext.insertLink(in: html, afterImageWithSource: "data:x", href: "https://e.example/", text: "e") }),
        ]
        for (name, path) in paths {
            var thrown: Error?
            let elapsed = timed { do { _ = try path() } catch { thrown = error; throw error } }
            print("\(name) refused a page \(html.count) bytes long in \(elapsed)")
            #expect(thrown as? RewriteError == .unreadableHTML, "\(name)")
            #expect(elapsed < .seconds(5), "\(name)")
        }
    }

    @Test("A large page takes about as long under a deep wrapper as under a shallow one", arguments: [
        ("<math>", "<mrow>", "<mi/>"),
        ("<svg>", "<g>", "<image href=data:x />"),
    ])
    func wideUnderDeep(root: String, wrapper: String, item: String) {
        func page(_ depth: Int) -> String {
            root + String(repeating: wrapper, count: depth) + String(repeating: item, count: 30000)
        }
        let deep = page(505), shallow = page(5)
        let paths: [(String, (String) throws -> String)] = [
            ("pageDocument", { try Klartext.pageDocument($0, head: head, viewport: viewport, showingImages: true) }),
            ("rewriteAnchors", { try Klartext.rewriteAnchors(in: $0) { _ in .leave } }),
            ("insertLink", { try Klartext.insertLink(in: $0, afterImageWithSource: "data:x", href: "https://e.example/", text: "e") }),
        ]
        for (name, path) in paths {
            var output = ""
            let deepTime = timed { output = try path(deep) }
            let shallowTime = timed { _ = try path(shallow) }
            print("\(name) prepared a page \(deep.utf8.count) bytes long in \(deepTime), \(shallowTime) when shallow")
            #expect(!output.isEmpty, "\(name)")
            #expect(deepTime < shallowTime * 3, "\(name)")
        }
    }

    @Test("A page as deep as WebKit builds is prepared", arguments: [500, 508])
    func deepEnough(levels: Int) throws {
        let html = String(repeating: "<div>", count: levels) + #"<p id="deep"><a href="https://e.example/">e</a></p>"#
        let document = try SwiftSoup.parse(Klartext.pageDocument(html, head: head, viewport: viewport, showingImages: true))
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
            try Klartext.pageDocument("<p>x</p>", head: head, viewport: viewport, showingImages: false, parse: { _ in throw Unreadable() })
        }
    }
}
