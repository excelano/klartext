// DocumentHeadTests.swift
// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import Testing
@testable import Klartext

@Suite("Head insertion")
struct DocumentHeadTests {

    private let mine = "<style id=mine></style>"

    @Test("The head content goes into the document's real head, whatever comes before it")
    func realHead() {
        let cases: [(String, String)] = [
            ("<html><head><title>t</title></head><body>x</body></html>",
             "<html><head>MINE<title>t</title></head><body>x</body></html>"),
            ("<!-- <head> --><html><head></head><body>x</body></html>",
             "<!-- <head> --><html><head>MINE</head><body>x</body></html>"),
            ("<!--<header>--><html><head></head><body></body></html>",
             "<!--<header>--><html><head>MINE</head><body></body></html>"),
            ("<!DOCTYPE html>\n<!-- a --><HTML lang=\"x>y\" data-a='<head>'>\n<!--b--><Head class=\"h\">t",
             "<!DOCTYPE html>\n<!-- a --><HTML lang=\"x>y\" data-a='<head>'>\n<!--b--><Head class=\"h\">MINEt"),
            ("<!--><head>--><html><head></head></html>",
             "<!--><head>MINE--><html><head></head></html>"),
            ("<!-- x --!><head>", "<!-- x --!><head>MINE"),
            ("<?xml version=\"1.0\"?><html><head></head></html>", "<?xml version=\"1.0\"?><html><head>MINE</head></html>"),
            ("<html><body><p>x</p></body></html>", "<html><head>MINE</head><body><p>x</p></body></html>"),
            ("<!DOCTYPE html><style>/* <head> */</style><head></head><p>x</p>",
             "<!DOCTYPE html><head>MINE</head><style>/* <head> */</style><head></head><p>x</p>"),
            ("<headline>x</headline><html><head></head></html>", "<head>MINE</head><headline>x</headline><html><head></head></html>"),
            ("<p>bare</p>", "<!DOCTYPE html><html><head>MINE</head><body><p>bare</p></body></html>"),
            ("<!-- <head> --><p>bare</p>", "<!-- <head> --><head>MINE</head><p>bare</p>"),
        ]
        for (page, expected) in cases {
            #expect(Klartext.inserting("MINE", intoHeadOf: page) == expected, "\(page)")
        }
    }
}
