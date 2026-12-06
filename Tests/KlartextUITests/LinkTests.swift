// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

#if canImport(UIKit)

import Foundation
import Testing
import UIKit
import WebKit
@testable import KlartextUI

@MainActor
@Suite("Link handler")
struct LinkTests {

    private func tap(_ html: String) async throws -> EmailLink? {
        let coordinator = EmailHTMLView.Coordinator()
        var links: [EmailLink] = []
        coordinator.onLink = { links.append($0) }
        let webView = EmailHTMLView.makeWebView(parts: [], coordinator: coordinator)
        coordinator.render(html: html, allowRemoteContent: false, in: webView)

        try await waitUntil {
            try await webView.evaluateJavaScript("document.getElementById('link') !== null", in: nil, contentWorld: .defaultClient) as? Bool == true
        }
        _ = try await webView.callAsyncJavaScript("document.getElementById('link').click()", contentWorld: .defaultClient)
        try await waitUntil { !links.isEmpty }
        return links.first
    }

    private func waitUntil(_ condition: () async throws -> Bool) async throws {
        for _ in 0..<100 {
            if (try? await condition()) == true { return }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    @Test("A tapped link reaches the handler with its visible text")
    func linkText() async throws {
        let link = try await tap(#"<p><a id="link" href="https://example.com/path?utm_source=x">  Visit <b>your</b>\#n  account </a></p>"#)
        #expect(link == EmailLink(url: URL(string: "https://example.com/path?utm_source=x")!, text: "Visit your account"))
    }

    @Test("An image link has empty text")
    func imageLink() async throws {
        let link = try await tap(#"<a id="link" href="https://example.com/"><img src="cid:logo" alt="Logo"></a>"#)
        #expect(link == EmailLink(url: URL(string: "https://example.com/")!, text: ""))
    }

    @Test("A long press on a link neither previews it nor offers to open it")
    func noLinkPreview() {
        let webView = EmailHTMLView.makeWebView(parts: [], coordinator: EmailHTMLView.Coordinator())
        #expect(webView.allowsLinkPreview == false)
    }

    private func dragsAllowed(in view: UIView) -> Int {
        view.interactions.compactMap { $0 as? UIDragInteraction }.filter(\.isEnabled).count
            + view.subviews.map(dragsAllowed).reduce(0, +)
    }

    @Test("Nothing can be dragged out of the page, in any window it is shown in")
    func noDrag() async throws {
        let coordinator = EmailHTMLView.Coordinator()
        let webView = EmailHTMLView.makeWebView(parts: [], coordinator: coordinator)
        var loaded = 0
        coordinator.onLoad = { _ in loaded += 1 }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 600, height: 800))
        window.isHidden = false
        window.addSubview(webView)
        webView.frame = window.bounds
        #expect(dragsAllowed(in: webView) == 0)
        coordinator.render(html: #"<a href="https://evil.example/">link</a>"#, allowRemoteContent: false, in: webView)
        try await waitUntil {
            _ = try? await webView.evaluateJavaScript("0")
            return loaded == 1
        }
        #expect(dragsAllowed(in: webView) == 0)
        let other = UIWindow(frame: CGRect(x: 0, y: 0, width: 600, height: 800))
        other.isHidden = false
        other.addSubview(webView)
        #expect(dragsAllowed(in: webView) == 0)
        webView.removeFromSuperview()
        window.addSubview(webView)
        #expect(dragsAllowed(in: webView) == 0)
    }

    @Test("Copying from the page puts only plain text on the pasteboard, never a link", .timeLimit(.minutes(1)))
    func copyIsPlainText() async throws {
        let coordinator = EmailHTMLView.Coordinator()
        let webView = EmailHTMLView.makeWebView(parts: [], coordinator: coordinator)
        var loaded = 0
        coordinator.onLoad = { _ in loaded += 1 }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 600, height: 800))
        window.isHidden = false
        window.addSubview(webView)
        webView.frame = window.bounds
        coordinator.render(html: #"<p id="p">Pay at <a href="https://evil.example/">mybank.example</a> today</p>"#, allowRemoteContent: false, in: webView)
        try await waitUntil {
            _ = try? await webView.evaluateJavaScript("0")
            return loaded == 1
        }
        _ = try await webView.evaluateJavaScript("getSelection().selectAllChildren(document.getElementById('p'))")
        let board = try #require(UIPasteboard(name: UIPasteboard.Name("klartext-copy-test"), create: true))
        board.items = []
        coordinator.pasteboard = board
        UIPasteboard.general.items = []
        webView.becomeFirstResponder()
        webView.perform(#selector(UIResponderStandardEditActions.copy(_:)), with: nil)
        try await waitUntil {
            _ = try? await webView.evaluateJavaScript("0")
            return board.numberOfItems > 0
        }
        try await Task.sleep(for: .milliseconds(500))
        #expect(UIPasteboard.general.numberOfItems == 0)
        #expect(board.numberOfItems == 1)
        #expect(board.types == ["public.utf8-plain-text"])
        #expect(!board.hasURLs)
        #expect(board.string == "Pay at mybank.example today")
    }

    @Test("Plain text is never turned into links")
    func noDataDetectors() {
        let webView = EmailHTMLView.makeWebView(parts: [], coordinator: EmailHTMLView.Coordinator())
        #expect(webView.configuration.dataDetectorTypes == [])
    }

    @Test("The message's own scripts stay off")
    func messageScriptsOff() async throws {
        let html = #"<a id="link" href="https://example.com/">Home</a><script>document.getElementById('link').textContent = 'ran';</script>"#
        let link = try await tap(html)
        #expect(link?.text == "Home")
    }
}

#endif
