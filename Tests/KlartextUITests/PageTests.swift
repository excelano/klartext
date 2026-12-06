// PageTests.swift
// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

#if canImport(UIKit)

import Foundation
import PDFKit
import Testing
import UIKit
import WebKit
@testable import KlartextUI

@MainActor
@Suite("Loaded page")
struct PageTests {

    private final class Loads {
        var pages: [EmailPage] = []
    }

    private func waitUntil(_ condition: () async throws -> Bool) async throws {
        for _ in 0..<100 {
            if (try? await condition()) == true { return }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    private func view() -> (WKWebView, EmailHTMLView.Coordinator, Loads) {
        let coordinator = EmailHTMLView.Coordinator()
        let loads = Loads()
        coordinator.onLoad = { loads.pages.append($0) }
        let webView = EmailHTMLView.makeWebView(parts: [], coordinator: coordinator)
        webView.frame = CGRect(x: 0, y: 0, width: 400, height: 600)
        return (webView, coordinator, loads)
    }

    private let tall = #"<body style="margin:0"><p style="font-size:30px">Top of the page</p><div style="height:3000px"></div><p style="font-size:30px">Foot of the page</p></body>"#

    @Test("Once a page has loaded, onLoad hands over a PDF of all of it")
    func pdfOfWholePage() async throws {
        let (webView, coordinator, loads) = view()
        coordinator.render(html: tall, allowRemoteContent: false, in: webView)
        try await waitUntil { !loads.pages.isEmpty }
        #expect(loads.pages.count == 1)
        let data = try await #require(loads.pages.first).pdf()
        let document = try #require(PDFDocument(data: data))
        let text = (0..<document.pageCount).compactMap { document.page(at: $0)?.string }.joined(separator: "\n")
        #expect(text.contains("Top of the page"))
        #expect(text.contains("Foot of the page"))
    }

    @Test("A page that has been replaced can no longer be read, and the new one is handed over")
    func replacedPage() async throws {
        let (webView, coordinator, loads) = view()
        coordinator.render(html: "<p>First</p>", allowRemoteContent: false, in: webView)
        try await waitUntil { !loads.pages.isEmpty }
        coordinator.render(html: "<p>Second</p>", allowRemoteContent: false, in: webView)
        try await waitUntil { loads.pages.count == 2 }
        try #require(loads.pages.count == 2)
        await #expect(throws: EmailPageError.replaced) { try await loads.pages[0].pdf() }
        let data = try await loads.pages[1].pdf()
        #expect(PDFDocument(data: data)?.page(at: 0)?.string?.contains("Second") == true)
    }

    @Test("A page whose view is gone can no longer be read")
    func goneView() async throws {
        var (webView, coordinator, loads): (WKWebView?, EmailHTMLView.Coordinator, Loads) = view()
        coordinator.render(html: "<p>Gone</p>", allowRemoteContent: false, in: webView!)
        try await waitUntil { !loads.pages.isEmpty }
        let page = try #require(loads.pages.first)
        webView = nil
        try await Task.sleep(for: .milliseconds(100))
        await #expect(throws: EmailPageError.replaced) { try await page.pdf() }
    }
}

#endif
