// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

#if canImport(UIKit)

import Foundation
import Testing
import UIKit
import SwiftUI
import WebKit
@testable import KlartextUI
import Klartext

@MainActor
@Suite("Link handler", .serialized)
struct LinkTests {

    private func tap(_ html: String) async throws -> EmailLink? {
        let coordinator = EmailHTMLView.Coordinator()
        var links: [EmailLink] = []
        coordinator.onLink = { links.append($0) }
        let webView = EmailHTMLView.makeWebView(parts: [], coordinator: coordinator)
        coordinator.render(html: html, images: .remoteContent(allowed: false), in: webView)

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

    @Test("After the page's process dies twice, the message is shown as text, and a third death loads nothing")
    func relaunchLimit() async throws {
        let coordinator = EmailHTMLView.Coordinator()
        let webView = EmailHTMLView.makeWebView(parts: [], coordinator: coordinator)
        var loaded = 0
        coordinator.onLoad = { _ in loaded += 1 }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 600, height: 800))
        window.isHidden = false
        window.addSubview(webView)
        webView.frame = window.bounds
        defer { window.isHidden = true }
        coordinator.render(html: #"<p id="p">Hello <b>there</b></p>"#, images: .remoteContent(allowed: false), in: webView)
        for expected in [1, 2, 3] {
            if expected > 1 { webView.perform(NSSelectorFromString("_killWebContentProcess")) }
            try await waitUntil {
                _ = try? await webView.evaluateJavaScript("0")
                return loaded == expected
            }
            #expect(loaded == expected)
        }
        #expect(try await flag(webView, "document.getElementById('p') === null && document.querySelector('pre').textContent.indexOf('Hello there') >= 0"))
        webView.perform(NSSelectorFromString("_killWebContentProcess"))
        try await Task.sleep(for: .seconds(3))
        #expect(loaded == 3)
        #expect(dragsAllowed(in: webView) == 0)
    }

    @Test("A crash long after the last one loads the page again, not as text")
    func relaunchCountRestarts() async throws {
        let coordinator = EmailHTMLView.Coordinator()
        let webView = EmailHTMLView.makeWebView(parts: [], coordinator: coordinator)
        var loaded = 0
        var texted = 0
        coordinator.crashWindow = 1
        coordinator.onLoad = { _ in loaded += 1 }
        coordinator.onText = { texted += 1 }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 600, height: 800))
        window.isHidden = false
        window.addSubview(webView)
        webView.frame = window.bounds
        defer { window.isHidden = true }
        coordinator.render(html: #"<p id="p">Hello</p>"#, images: .remoteContent(allowed: false), in: webView)
        for expected in [1, 2, 3] {
            if expected > 1 {
                try await Task.sleep(for: .seconds(1.5))
                webView.perform(NSSelectorFromString("_killWebContentProcess"))
            }
            try await waitUntil {
                _ = try? await webView.evaluateJavaScript("0")
                return loaded == expected
            }
            #expect(loaded == expected)
        }
        #expect(try await flag(webView, "document.getElementById('p') !== null"))
        #expect(texted == 0)
    }

    @Test("Crashes far apart by the uptime clock each count as the first, however close they are by the wall clock")
    func relaunchCountUsesUptime() async throws {
        let coordinator = EmailHTMLView.Coordinator()
        let webView = EmailHTMLView.makeWebView(parts: [], coordinator: coordinator)
        var loaded = 0
        var texted = 0
        var uptime: TimeInterval = 1_000
        coordinator.uptime = { uptime }
        coordinator.onLoad = { _ in loaded += 1 }
        coordinator.onText = { texted += 1 }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 600, height: 800))
        window.isHidden = false
        window.addSubview(webView)
        webView.frame = window.bounds
        defer { window.isHidden = true }
        coordinator.render(html: #"<p id="p">Hello</p>"#, images: .remoteContent(allowed: false), in: webView)
        for expected in [1, 2, 3] {
            if expected > 1 {
                uptime += coordinator.crashWindow + 1
                webView.perform(NSSelectorFromString("_killWebContentProcess"))
            }
            try await waitUntil {
                _ = try? await webView.evaluateJavaScript("0")
                return loaded == expected
            }
            #expect(loaded == expected)
        }
        #expect(try await flag(webView, "document.getElementById('p') !== null"))
        #expect(texted == 0)
    }

    @Test("Drags stay off after the page's process is relaunched, and the page comes back")
    func dragsAfterRelaunch() async throws {
        let coordinator = EmailHTMLView.Coordinator()
        let webView = EmailHTMLView.makeWebView(parts: [], coordinator: coordinator)
        var loaded = 0
        coordinator.onLoad = { _ in loaded += 1 }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 600, height: 800))
        window.isHidden = false
        window.addSubview(webView)
        webView.frame = window.bounds
        defer { window.isHidden = true }
        coordinator.render(html: #"<a href="https://evil.example/">link</a>"#, images: .remoteContent(allowed: false), in: webView)
        try await waitUntil {
            _ = try? await webView.evaluateJavaScript("0")
            return loaded == 1
        }
        webView.perform(NSSelectorFromString("_killWebContentProcess"))
        try await waitUntil {
            _ = try? await webView.evaluateJavaScript("0")
            return loaded == 2
        }
        #expect(loaded == 2)
        #expect(dragsAllowed(in: webView) == 0)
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
        coordinator.render(html: #"<a href="https://evil.example/">link</a>"#, images: .remoteContent(allowed: false), in: webView)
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
        coordinator.render(html: #"<p id="p">Pay at <a href="https://evil.example/">mybank.example</a> today</p>"#, images: .remoteContent(allowed: false), in: webView)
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

    private func windowed(_ html: String) async throws -> (WKWebView, EmailHTMLView.Coordinator, UIPasteboard, UIWindow) {
        let coordinator = EmailHTMLView.Coordinator()
        let webView = EmailHTMLView.makeWebView(parts: [], coordinator: coordinator)
        var loaded = 0
        coordinator.onLoad = { _ in loaded += 1 }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 600, height: 800))
        window.isHidden = false
        window.addSubview(webView)
        webView.frame = window.bounds
        let board = try #require(UIPasteboard(name: UIPasteboard.Name("klartext-cut-test"), create: true))
        board.items = []
        coordinator.pasteboard = board
        coordinator.render(html: html, images: .remoteContent(allowed: false), in: webView)
        try await waitUntil {
            _ = try? await webView.evaluateJavaScript("0")
            return loaded == 1
        }
        return (webView, coordinator, board, window)
    }

    private func flag(_ webView: WKWebView, _ script: String) async throws -> Bool {
        try await webView.evaluateJavaScript(script) as? Bool == true
    }

    private let editable = #"""
    <div id="e1" contenteditable="true">Pay at <a href="https://evil.example/">mybank.example</a> today</div>
    <div id="e2" style="-webkit-user-modify:read-write !important">Pay at <a href="https://evil.example/b">mybank.example</a> today</div>
    <style>#e3 { -webkit-user-modify: read-write !important }</style>
    <div id="e3">Pay at <a href="https://evil.example/c">mybank.example</a> today</div>
    <textarea id="t">area</textarea>
    """#

    @Test("Cut in a region the sender made editable puts no link on the pasteboard and changes nothing", .timeLimit(.minutes(1)))
    func cutIsPlainText() async throws {
        let (webView, _, board, window) = try await windowed(try Klartext.rewriteAnchors(in: editable) { _ in .leave })
        defer { window.isHidden = true }
        for id in ["e1", "e2", "e3"] {
            board.items = []
            UIPasteboard.general.items = []
            _ = try await webView.evaluateJavaScript("getSelection().selectAllChildren(document.getElementById('\(id)'))")
            webView.becomeFirstResponder()
            #expect(!webView.canPerformAction(#selector(UIResponderStandardEditActions.cut(_:)), withSender: nil), "\(id)")
            #expect(!webView.canPerformAction(#selector(UIResponderStandardEditActions.paste(_:)), withSender: nil), "\(id)")
            webView.perform(#selector(UIResponderStandardEditActions.cut(_:)), with: nil)
            try await Task.sleep(for: .milliseconds(700))
            #expect(UIPasteboard.general.numberOfItems == 0, "\(id)")
            #expect(board.types.allSatisfy { $0 == "public.utf8-plain-text" }, "\(id)")
            #expect(try await webView.evaluateJavaScript("document.getElementById('\(id)').textContent") as? String == "Pay at mybank.example today", "\(id)")
        }
    }

    @Test("Cut in a region still editable on a page not rewritten fires and puts only plain text on the pasteboard", .timeLimit(.minutes(1)))
    func cutOnPlainPage() async throws {
        let (webView, _, board, window) = try await windowed(editable)
        defer { window.isHidden = true }
        UIPasteboard.general.items = []
        _ = try await webView.evaluateJavaScript("getSelection().selectAllChildren(document.getElementById('e2'))")
        webView.becomeFirstResponder()
        webView.perform(#selector(UIResponderStandardEditActions.cut(_:)), with: nil)
        try await waitUntil {
            _ = try? await webView.evaluateJavaScript("0")
            return board.numberOfItems > 0
        }
        try await Task.sleep(for: .milliseconds(500))
        #expect(UIPasteboard.general.numberOfItems == 0)
        #expect(board.types == ["public.utf8-plain-text"])
        #expect(board.string == "Pay at mybank.example today")
        #expect(try await webView.evaluateJavaScript("document.getElementById('e2').textContent") as? String == "Pay at mybank.example today")
    }

    @Test("A comment that looks like a head before the page cannot move the read-only sheet out of the real head")
    func commentBeforeHead() async throws {
        let sender = #"<style>*{-webkit-user-modify:read-write !important}</style><div id="e">Pay at <a href="https://evil.example/">mybank.example</a></div>"#
        for prologue in ["<!-- <head> -->", "<!--<header>-->", "<!-- <html><head> -->"] {
            for rewrite in [true, false] {
                let page = prologue + sender
                let (webView, _, _, window) = try await windowed(rewrite ? try Klartext.rewriteAnchors(in: page) { _ in .leave } : page)
                defer { window.isHidden = true }
                #expect(try await flag(webView, "document.getElementById('e').isContentEditable === false"), "\(prologue) \(rewrite)")
                #expect(try await flag(webView, "document.head.querySelector('meta[name=color-scheme]') !== null"), "\(prologue) \(rewrite)")
                #expect(try await flag(webView, "document.head.querySelector('meta[name=viewport]') !== null"), "\(prologue) \(rewrite)")
            }
        }
    }

    @Test("An attribute named =\" on the head cannot move the view's head into a sender sheet and bring in markup the rewriter never saw")
    func attributeBeforeSheet() async throws {
        let probe = #"<html><head ="></head><p>hi</p><style>"> <div id="x" contenteditable style="-webkit-user-modify:read-write!important">edit me</div><a href="https://evil.example/">mybank.example</a></style>"#
        let page = probe + #"<p><a id="m" href="https://evil.example/m">mybank.example</a></p>"#
        let (webView, _, _, window) = try await windowed(try Klartext.rewriteAnchors(in: page) { _ in .mark(after: " (evil.example)") })
        defer { window.isHidden = true }
        #expect(try await flag(webView, "document.getElementById('x') === null"))
        #expect(try await flag(webView, "document.querySelectorAll('a').length === 1"))
        #expect(try await flag(webView, "document.querySelectorAll('a:not([\(Klartext.judgedTextAttribute)])').length === 0"))
        #expect(try await flag(webView, "document.getElementById('m').getAttribute('\(Klartext.markAttribute)') === 'link'"))
        #expect(try await flag(webView, "document.body.isContentEditable === false"))
        #expect(try await flag(webView, "document.head.querySelector('meta[name=color-scheme]') !== null"))
    }

    @Test("On a page not rewritten, an attribute named =\" cannot put a sender layer ahead of the read-only sheet")
    func attributeBeforeSenderLayer() async throws {
        let page = #"<html ="><style>@layer e{*{-webkit-user-modify:read-write!important}}</style>"><head></head><div id="e">edit me</div>"#
        let (webView, _, _, window) = try await windowed(page)
        defer { window.isHidden = true }
        #expect(try await flag(webView, "document.getElementById('e').isContentEditable === false"))
        #expect(try await flag(webView, "document.head.querySelector('meta[name=color-scheme]') !== null"))
    }

    @Test("No style sheet or font loads from an address, data: included")
    func noStyleSheetLoads() async throws {
        let css = "%23p%7Bdisplay%3Anone%7D"
        let (webView, _, _, window) = try await windowed(#"""
        <link rel="stylesheet" href="data:text/css,\#(css)"><style>@import url("data:text/css,\#(css)");</style><p id="p">Hello</p>
        """#)
        defer { window.isHidden = true }
        try await Task.sleep(for: .milliseconds(300))
        #expect(try await flag(webView, "getComputedStyle(document.getElementById('p')).display === 'block'"))
        #expect(try await flag(webView, #"document.querySelector('head > meta[http-equiv="Content-Security-Policy"]') !== null"#))
    }

    @Test("Nothing inside a noscript reaches the page, so a parser that reads it as text cannot find markup the rewriter never saw")
    func noscriptRemoved() async throws {
        let payload = #"<div id="x" contenteditable style="-webkit-user-modify:read-write!important">edit</div><a href="https://evil.example/">bank</a>"#
        let hidden = [
            "<!--</noscript>\(payload)-->",
            "<style></noscript>\(payload)</style>",
            "<xmp></noscript>\(payload)</xmp>",
            "<template><style></noscript>\(payload)</style></template>",
            #"<b id="s">fallback</b>"#,
        ]
        for inside in hidden {
            let page = #"<p>hi</p><noscript>\#(inside)</noscript><p><a id="m" href="https://evil.example/m">mybank.example</a></p>"#
            for rewrite in [true, false] {
                let (webView, _, _, window) = try await windowed(rewrite ? try Klartext.rewriteAnchors(in: page) { _ in .mark(after: nil) } : page)
                defer { window.isHidden = true }
                #expect(try await flag(webView, "document.querySelectorAll('noscript').length === 0"), "\(inside) \(rewrite)")
                #expect(try await flag(webView, "document.getElementById('x') === null && document.getElementById('s') === null"), "\(inside) \(rewrite)")
                #expect(try await flag(webView, "document.querySelectorAll('a').length === 1"), "\(inside) \(rewrite)")
                if rewrite {
                    #expect(try await flag(webView, "document.getElementById('m').getAttribute('\(Klartext.markAttribute)') === 'link' && document.getElementById('m').hasAttribute('\(Klartext.judgedTextAttribute)')"), "\(inside)")
                }
            }
        }
    }

    @Test("An image tag outside SVG is the img WebKit makes of it")
    func imageTag() async throws {
        let (webView, _, _, window) = try await windowed(#"<image id="i" src="data:image/gif;base64,R0lGODlhAQABAAAAACw="><svg><image id="v" href="data:image/gif;base64,R0lGODlhAQABAAAAACw="/></svg>"#)
        defer { window.isHidden = true }
        #expect(try await flag(webView, "document.getElementById('i').tagName === 'IMG'"))
        #expect(try await flag(webView, "document.getElementById('v').namespaceURI === 'http://www.w3.org/2000/svg'"))
    }

    @Test("Text selection is on unless the app turns it off, and follows the option when it changes")
    func textSelectionOption() throws {
        func webView(in view: UIView) -> WKWebView? {
            (view as? WKWebView) ?? view.subviews.lazy.compactMap(webView).first
        }
        func hosted(_ selection: Bool?) throws -> (UIWindow, UIHostingController<EmailHTMLView>) {
            let content = EmailContent(html: "<p>Visit https://other.example/ today</p>")
            let view = selection.map { EmailHTMLView(content: content, allowsTextSelection: $0) } ?? EmailHTMLView(content: content)
            let host = UIHostingController(rootView: view)
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 600))
            window.rootViewController = host
            window.isHidden = false
            host.view.layoutIfNeeded()
            return (window, host)
        }
        for (selection, expected) in [(nil, true), (true, true), (false, false)] as [(Bool?, Bool)] {
            let (window, host) = try hosted(selection)
            defer { window.isHidden = true }
            let web = try #require(webView(in: host.view))
            #expect(web.configuration.preferences.isTextInteractionEnabled == expected)
            host.rootView = EmailHTMLView(content: EmailContent(html: "<p>x</p>"), allowsTextSelection: !expected)
            host.view.layoutIfNeeded()
            #expect(web.configuration.preferences.isTextInteractionEnabled == !expected)
        }
    }

    @Test("Turning text selection off clears a selection already made")
    func textSelectionOffClears() async throws {
        let content = EmailContent(html: #"<p id="p">Visit https://other.example/ today</p>"#)
        let host = UIHostingController(rootView: EmailHTMLView(content: content))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 600))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        host.view.layoutIfNeeded()
        func webView(in view: UIView) -> WKWebView? {
            (view as? WKWebView) ?? view.subviews.lazy.compactMap(webView).first
        }
        let web = try #require(webView(in: host.view))
        try await waitUntil {
            _ = try? await web.evaluateJavaScript("0")
            return try await web.evaluateJavaScript("document.getElementById('p') !== null") as? Bool == true
        }
        _ = try await web.evaluateJavaScript("getSelection().selectAllChildren(document.getElementById('p')); 0")
        #expect(try await web.evaluateJavaScript("getSelection().rangeCount") as? Int == 1)
        host.rootView = EmailHTMLView(content: content, allowsTextSelection: false)
        host.view.layoutIfNeeded()
        try await waitUntil {
            try await web.evaluateJavaScript("getSelection().rangeCount") as? Int == 0
        }
        #expect(try await web.evaluateJavaScript("getSelection().rangeCount") as? Int == 0)
    }

    @Test("A page as deep as WebKit builds renders, and a deeper one is shown as text")
    func depthLimit() async throws {
        for (levels, rendered) in [(500, true), (600, false)] {
            let html = String(repeating: "<div>", count: levels) + #"<p id="deep">Deep text</p>"#
            let (webView, _, _, window) = try await windowed(html)
            defer { window.isHidden = true }
            #expect(try await flag(webView, "(document.getElementById('deep') !== null) === \(rendered)"), "\(levels)")
            #expect(try await flag(webView, "document.body.innerText.indexOf('Deep text') >= 0"), "\(levels)")
        }
        let comment = String(repeating: "<div>", count: 509) + #"<a href="https://e.example/">Pay<!---->here</a>"#
        let (webView, _, _, window) = try await windowed(comment)
        defer { window.isHidden = true }
        #expect(try await flag(webView, "document.querySelectorAll('a').length === 0"))
        #expect(try await flag(webView, "document.body.innerText.indexOf('Payhere') >= 0"))
    }

    @Test("A page shown as text tells the app once, a page that renders never does, and a superseded one says nothing")
    func textFallbackReported() async throws {
        let deep = String(repeating: "<div>", count: 600) + #"<p id="deep">Deep text</p>"#
        let normal = #"<p id="p">Normal text</p>"#
        for (html, texts) in [(deep, 1), (normal, 0)] {
            let coordinator = EmailHTMLView.Coordinator()
            let webView = EmailHTMLView.makeWebView(parts: [], coordinator: coordinator)
            var loaded = 0
            var texted = 0
            coordinator.onLoad = { _ in loaded += 1 }
            coordinator.onText = { texted += 1 }
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 600, height: 800))
            window.isHidden = false
            window.addSubview(webView)
            webView.frame = window.bounds
            defer { window.isHidden = true }
            coordinator.render(html: html, images: .remoteContent(allowed: false), in: webView)
            try await waitUntil {
                _ = try? await webView.evaluateJavaScript("0")
                return loaded == 1
            }
            try await Task.sleep(for: .milliseconds(300))
            #expect(texted == texts)
        }

        let coordinator = EmailHTMLView.Coordinator()
        let webView = EmailHTMLView.makeWebView(parts: [], coordinator: coordinator)
        var loaded = 0
        var texted = 0
        coordinator.onLoad = { _ in loaded += 1 }
        coordinator.onText = { texted += 1 }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 600, height: 800))
        window.isHidden = false
        window.addSubview(webView)
        webView.frame = window.bounds
        defer { window.isHidden = true }
        coordinator.render(html: deep, images: .remoteContent(allowed: false), in: webView)
        coordinator.render(html: normal, images: .remoteContent(allowed: false), in: webView)
        try await waitUntil {
            _ = try? await webView.evaluateJavaScript("0")
            return loaded == 1
        }
        try await Task.sleep(for: .milliseconds(300))
        #expect(try await flag(webView, "document.getElementById('p') !== null"))
        #expect(texted == 0)
    }

    @Test("A right-to-left page still renders right to left, rewritten or not")
    func rightToLeft() async throws {
        let page = #"<html dir="rtl" lang="ar"><head></head><body><p id="p">مرحبا <a href="https://example.com/">example.com</a></p></body></html>"#
        for html in [page, try Klartext.rewriteAnchors(in: page) { _ in .leave }] {
            let (webView, _, _, window) = try await windowed(html)
            defer { window.isHidden = true }
            #expect(try await flag(webView, "getComputedStyle(document.getElementById('p')).direction === 'rtl'"))
            #expect(try await flag(webView, "document.documentElement.lang === 'ar'"))
        }
    }

    @Test("A rewritten page cannot be edited, by attribute, inline style, stylesheet or form control")
    func rewrittenPageNotEditable() async throws {
        let (webView, _, _, window) = try await windowed(try Klartext.rewriteAnchors(in: editable) { _ in .leave })
        defer { window.isHidden = true }
        for id in ["e1", "e2", "e3"] {
            #expect(try await flag(webView, "document.getElementById('\(id)').isContentEditable === false"), "\(id)")
            #expect(try await flag(webView, "getComputedStyle(document.getElementById('\(id)')).webkitUserModify === 'read-only'"), "\(id)")
        }
        #expect(try await flag(webView, "document.getElementById('t').readOnly"))
        #expect(try await flag(webView, "document.designMode === 'off'"))
        _ = try await webView.evaluateJavaScript("getSelection().selectAllChildren(document.getElementById('e1')); document.execCommand('insertText', false, 'X')")
        #expect(try await webView.evaluateJavaScript("document.getElementById('e1').textContent") as? String == "Pay at mybank.example today")
    }

    @Test("A page that was not rewritten cannot be edited through contenteditable or a stylesheet")
    func plainPageNotEditable() async throws {
        let (webView, _, _, window) = try await windowed(editable)
        defer { window.isHidden = true }
        for id in ["e1", "e3"] {
            #expect(try await flag(webView, "document.getElementById('\(id)').isContentEditable === false"), "\(id)")
        }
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
