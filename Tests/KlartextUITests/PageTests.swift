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
        var window: UIWindow?
    }

    /// The test host has no window scene, so on iPad WebKit can leave a page's
    /// process suspended; a call into the page wakes it, as in the other suites.
    private func waitUntil(_ webView: WKWebView, _ condition: () async throws -> Bool) async throws {
        for _ in 0..<100 {
            if (try? await condition()) == true { return }
            _ = try? await webView.evaluateJavaScript("0")
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    private func view() -> (WKWebView, EmailHTMLView.Coordinator, Loads) {
        let coordinator = EmailHTMLView.Coordinator()
        let loads = Loads()
        coordinator.onLoad = { loads.pages.append($0) }
        let webView = EmailHTMLView.makeWebView(parts: [], coordinator: coordinator)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 600))
        window.isHidden = false
        window.addSubview(webView)
        webView.frame = window.bounds
        loads.window = window
        return (webView, coordinator, loads)
    }

    private let tall = #"<body style="margin:0"><p style="font-size:30px">Top of the page</p><div style="height:3000px"></div><p style="font-size:30px">Foot of the page</p></body>"#

    @Test("Once a page has loaded, onLoad hands over a PDF of all of it")
    func pdfOfWholePage() async throws {
        let (webView, coordinator, loads) = view()
        coordinator.render(html: tall, images: .remoteContent(allowed: false), in: webView)
        try await waitUntil(webView) { !loads.pages.isEmpty }
        #expect(loads.pages.count == 1)
        let data = try await #require(loads.pages.first).pdf()
        let document = try #require(PDFDocument(data: data))
        let text = (0..<document.pageCount).compactMap { document.page(at: $0)?.string }.joined(separator: "\n")
        #expect(text.contains("Top of the page"))
        #expect(text.contains("Foot of the page"))
    }

    @Test("A page that takes long to prepare is prepared off the main thread, and the newest page wins")
    func preparedOffMain() async throws {
        let (webView, coordinator, loads) = view()
        let pixel = #"<img width="1" height="1" src="https://t.example/p.gif" srcset="https://t.example/p.gif 1x" href="https://t.example/p.gif" xlink:href="https://t.example/p.gif">"#
        let slow = String(repeating: "<div>", count: 505) + String(repeating: pixel, count: 12000)
        let start = ContinuousClock.now
        coordinator.render(html: slow, images: .remoteContent(allowed: true), in: webView)
        let held = ContinuousClock.now - start
        coordinator.render(html: #"<p id="newest">Newest</p>"#, images: .remoteContent(allowed: false), in: webView)
        try await waitUntil(webView) { !loads.pages.isEmpty }
        try await Task.sleep(for: .seconds(3))
        print("render held the main thread for \(held)")
        #expect(held < .milliseconds(200))
        #expect(loads.pages.count == 1)
        #expect(try await webView.evaluateJavaScript("document.getElementById('newest') !== null") as? Bool == true)
    }

    @Test("A page shown as text never takes the place of a newer page")
    func textLosesToNewer() async throws {
        let (webView, coordinator, loads) = view()
        coordinator.compileRules = { identifier, rules, done in
            WKContentRuleListStore.default().compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: rules) { list, _ in
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(300))
                    done(list)
                }
            }
        }
        let refused = String(repeating: "<div>", count: 600) + "<p>Older message</p>"
        let pixel = #"<img width="1" height="1" src="https://t.example/p.gif" srcset="https://t.example/p.gif 1x">"#
        let newer = "<p>Newest message</p>" + String(repeating: "<div>", count: 505) + String(repeating: pixel, count: 3000)
        coordinator.render(html: refused, images: .remoteContent(allowed: false), in: webView)
        try await Task.sleep(for: .milliseconds(100))
        coordinator.render(html: newer, images: .remoteContent(allowed: true), in: webView)
        try await Task.sleep(for: .seconds(4))
        try await waitUntil(webView) { !loads.pages.isEmpty }
        let text = try await webView.evaluateJavaScript("document.body.innerText") as? String ?? ""
        #expect(text.contains("Newest message"))
        #expect(!text.contains("Older message"))
    }

    @Test("A page that has been replaced can no longer be read, and the new one is handed over")
    func replacedPage() async throws {
        let (webView, coordinator, loads) = view()
        coordinator.render(html: "<p>First</p>", images: .remoteContent(allowed: false), in: webView)
        try await waitUntil(webView) { !loads.pages.isEmpty }
        coordinator.render(html: "<p>Second</p>", images: .remoteContent(allowed: false), in: webView)
        try await waitUntil(webView) { loads.pages.count == 2 }
        try #require(loads.pages.count == 2)
        await #expect(throws: EmailPageError.replaced) { try await loads.pages[0].pdf() }
        let data = try await loads.pages[1].pdf()
        #expect(PDFDocument(data: data)?.page(at: 0)?.string?.contains("Second") == true)
    }

    /// Scrolls a page to `offset`, renders `html`, and returns where the new page
    /// is scrolled to and where its top is.
    private func scrolled(to offset: CGFloat, then html: String, identity: AnyHashable?, firstIdentity: AnyHashable? = "message-1", allowRemoteContent: Bool = false, first: String? = nil) async throws -> (offset: CGFloat, top: CGFloat) {
        let (webView, coordinator, loads) = view()
        coordinator.render(html: first ?? tall, images: .remoteContent(allowed: false), identity: firstIdentity, in: webView)
        try await waitUntil(webView) { loads.pages.count == 1 }
        try await Task.sleep(for: .milliseconds(500))
        webView.scrollView.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
        coordinator.render(html: html, images: .remoteContent(allowed: allowRemoteContent), identity: identity, in: webView)
        try await waitUntil(webView) { loads.pages.count == 2 }
        try #require(loads.pages.count == 2)
        try await Task.sleep(for: .milliseconds(500))
        return (webView.scrollView.contentOffset.y, -webView.scrollView.adjustedContentInset.top)
    }

    @Test("A new page for the same message keeps the reader's place")
    func sameMessageKeepsScroll() async throws {
        let remarked = tall.replacingOccurrences(of: "Top of the page", with: "Top of the page (evil.example)")
        #expect(abs(try await scrolled(to: 1500, then: remarked, identity: "message-1").offset - 1500) < 2)
        #expect(abs(try await scrolled(to: 1500, then: tall, identity: "message-1", allowRemoteContent: true).offset - 1500) < 2)
    }

    @Test("A page zoomed out to fit keeps the reader's place too")
    func zoomedPageKeepsScroll() async throws {
        let wide = tall.replacingOccurrences(of: "<div style=\"height:3000px\">", with: "<div style=\"height:3000px;width:1200px\">")
        #expect(abs(try await scrolled(to: 300, then: wide + "<p>more</p>", identity: "message-1", first: wide).offset - 300) < 2)
    }

    @Test("A place past the end of a shorter page for the same message stops at its end")
    func sameMessageShorterPage() async throws {
        let shorter = tall.replacingOccurrences(of: "height:3000px", with: "height:1000px")
        let offset = try await scrolled(to: 2800, then: shorter, identity: "message-1").offset
        #expect(offset > 300 && offset < 1200)
    }

    @Test("Another message, or one the caller did not name, starts at the top")
    func otherMessageStartsAtTop() async throws {
        let other = tall.replacingOccurrences(of: "Top of the page", with: "Another message")
        for (identity, first) in [("message-2", "message-1"), (nil, "message-1"), (nil, nil)] as [(AnyHashable?, AnyHashable?)] {
            let place = try await scrolled(to: 1500, then: other, identity: identity, firstIdentity: first)
            #expect(abs(place.offset - place.top) < 2)
        }
    }

    @Test("A late finish from the page before is not handed over as the current page")
    func staleFinish() async throws {
        let (webView, coordinator, loads) = view()
        coordinator.render(html: "<p>First</p>", images: .remoteContent(allowed: false), in: webView)
        try await waitUntil(webView) { loads.pages.count == 1 }
        let first = try #require(coordinator.navigation)
        coordinator.render(html: "<p>Second</p>", images: .remoteContent(allowed: false), in: webView)
        try await waitUntil(webView) { coordinator.navigation !== first }
        coordinator.webView(webView, didFinish: first)
        try await waitUntil(webView) { loads.pages.count >= 2 }
        try await Task.sleep(for: .milliseconds(500))
        #expect(loads.pages.count == 2)
        let data = try await #require(loads.pages.last).pdf()
        #expect(PDFDocument(data: data)?.page(at: 0)?.string?.contains("Second") == true)
    }

    @Test("A page whose view is gone can no longer be read")
    func goneView() async throws {
        var (webView, coordinator, loads): (WKWebView?, EmailHTMLView.Coordinator, Loads) = view()
        coordinator.render(html: "<p>Gone</p>", images: .remoteContent(allowed: false), in: webView!)
        try await waitUntil(webView!) { !loads.pages.isEmpty }
        let page = try #require(loads.pages.first)
        webView?.removeFromSuperview()
        webView = nil
        try await Task.sleep(for: .milliseconds(100))
        await #expect(throws: EmailPageError.replaced) { try await page.pdf() }
    }
}

#endif
