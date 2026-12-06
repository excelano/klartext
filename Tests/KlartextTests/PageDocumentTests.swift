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
