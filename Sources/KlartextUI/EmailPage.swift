// EmailPage.swift
// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)
//
// The page an `EmailHTMLView` has loaded, handed to its `onLoad` so the app can
// read what was drawn (Zirbe looks for QR codes in it) without reaching into
// the view tree for the web view.

#if canImport(UIKit)

import Foundation
import WebKit

public enum EmailPageError: Error, Sendable, Equatable {
    /// The view has loaded another page since this one, or is gone.
    case replaced
}

@MainActor
public struct EmailPage {
    private weak var webView: WKWebView?
    private weak var coordinator: EmailHTMLView.Coordinator?
    private let load: Int

    init(webView: WKWebView, coordinator: EmailHTMLView.Coordinator, load: Int) {
        self.webView = webView
        self.coordinator = coordinator
        self.load = load
    }

    /// A PDF of the whole page as drawn, at the view's width.
    public func pdf() async throws -> Data {
        guard let webView, isShown else { throw EmailPageError.replaced }
        let data = try await webView.pdf()
        guard isShown else { throw EmailPageError.replaced }
        return data
    }

    private var isShown: Bool {
        webView != nil && coordinator?.load == load
    }
}

#endif
