// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

enum StyleAttribute {
    static func isClosed(_ css: String, deadline: Deadline) throws -> Bool {
        var tokenizer = Tokenizer(css)
        return try tokenizer.run(deadline)
    }

    /// The style sheet with every at-rule of the given lowercase names removed, at
    /// any depth. Removing one joins the text on either side, which could form a new
    /// one, so the sheet is read again until none is left.
    static func withoutAtRules(_ css: String, named names: Set<String>, deadline: Deadline) throws -> String {
        var sheet = css
        while true {
            var tokenizer = Tokenizer(sheet)
            try tokenizer.scan(deadline)
            let ranges = try tokenizer.atRules(named: names, deadline: deadline)
            guard !ranges.isEmpty else { return sheet }
            var kept = String.UnicodeScalarView()
            var from = 0
            for range in ranges {
                try deadline.check()
                kept.append(contentsOf: tokenizer.input[from..<range.lowerBound])
                kept.append(" ")
                from = range.upperBound
            }
            kept.append(contentsOf: tokenizer.input[from...])
            sheet = String(kept)
        }
    }

    private enum Mark {
        case open(Unicode.Scalar)
        case close(Unicode.Scalar)
        case semicolon
        case atKeyword(String)
    }

    private struct Tokenizer {
        let input: [Unicode.Scalar]
        private var position = 0
        private var closers: [Unicode.Scalar] = []
        private var marks: [(mark: Mark, at: Int)] = []

        init(_ css: String) {
            var scalars: [Unicode.Scalar] = []
            var previousWasCR = false
            for scalar in css.unicodeScalars {
                switch scalar {
                case "\r":
                    scalars.append("\n")
                    previousWasCR = true
                    continue
                case "\n" where previousWasCR:
                    break
                case "\u{0C}":
                    scalars.append("\n")
                case "\0":
                    scalars.append("\u{FFFD}")
                default:
                    scalars.append(scalar)
                }
                previousWasCR = false
            }
            input = scalars
        }

        private func peek(_ offset: Int = 0) -> Unicode.Scalar? {
            position + offset < input.count ? input[position + offset] : nil
        }

        private mutating func next() -> Unicode.Scalar? {
            defer { position += 1 }
            return peek()
        }

        /// Reads the whole sheet, noting its blocks, semicolons and at-keywords.
        mutating func scan(_ deadline: Deadline) throws {
            while position < input.count {
                try deadline.check()
                guard token() else { return }
            }
        }

        /// Where each at-rule of the given names starts and ends, following CSS
        /// Syntax: it ends at a semicolon outside any block, after its own `{}` block,
        /// or before the `}` that closes the block around it.
        func atRules(named names: Set<String>, deadline: Deadline) throws -> [Range<Int>] {
            var ranges: [Range<Int>] = []
            var index = 0
            while index < marks.count {
                try deadline.check()
                guard case .atKeyword(let name) = marks[index].mark, names.contains(name.lowercased()) else {
                    index += 1
                    continue
                }
                let start = marks[index].at
                var end = input.count
                var open: [Unicode.Scalar] = []
                index += 1
                scanning: while index < marks.count {
                    try deadline.check()
                    let (mark, at) = marks[index]
                    index += 1
                    switch mark {
                    case .open(let closer):
                        open.append(closer)
                    case .close(let closer):
                        if open.last == closer {
                            open.removeLast()
                            if open.isEmpty, closer == "}" {
                                end = at + 1
                                break scanning
                            }
                        } else if open.isEmpty, closer == "}" {
                            end = at
                            index -= 1
                            break scanning
                        }
                    case .semicolon where open.isEmpty:
                        end = at + 1
                        break scanning
                    default:
                        continue
                    }
                }
                ranges.append(start..<end)
            }
            return ranges
        }

        mutating func run(_ deadline: Deadline) throws -> Bool {
            while position < input.count {
                try deadline.check()
                guard token() else { return false }
            }
            return closers.isEmpty
        }

        private mutating func token() -> Bool {
            guard let scalar = next() else { return true }
            switch scalar {
            case "/" where peek() == "*":
                position += 1
                while position < input.count {
                    if next() == "*", peek() == "/" {
                        position += 1
                        return true
                    }
                }
                return false
            case "\"", "'":
                return string(ending: scalar)
            case "#":
                if isIdentCodePoint(peek()) || isValidEscape(peek(), peek(1)) { return identSequence() != nil }
            case "(":
                open(")")
            case "[":
                open("]")
            case "{":
                open("}")
            case ")", "]", "}":
                marks.append((.close(scalar), position - 1))
                if closers.last == scalar { closers.removeLast() }
            case ";":
                marks.append((.semicolon, position - 1))
            case "+", ".":
                if startsNumber(scalar, peek(), peek(1)) {
                    position -= 1
                    return numeric()
                }
            case "-":
                if startsNumber(scalar, peek(), peek(1)) {
                    position -= 1
                    return numeric()
                }
                if peek() == "-", peek(1) == ">" {
                    position += 2
                } else if startsIdent(scalar, peek(), peek(1)) {
                    position -= 1
                    return identLike()
                }
            case "<":
                if peek() == "!", peek(1) == "-", peek(2) == "-" { position += 3 }
            case "@":
                if startsIdent(peek(), peek(1), peek(2)) {
                    let start = position - 1
                    guard let name = identSequence() else { return false }
                    marks.append((.atKeyword(name), start))
                }
            case "\\":
                if isValidEscape(scalar, peek()) {
                    position -= 1
                    return identLike()
                }
            default:
                if isDigit(scalar) {
                    position -= 1
                    return numeric()
                }
                if isIdentStart(scalar) {
                    position -= 1
                    return identLike()
                }
            }
            return true
        }

        private mutating func string(ending: Unicode.Scalar) -> Bool {
            while let scalar = next() {
                switch scalar {
                case ending:
                    return true
                case "\n":
                    position -= 1
                    return true
                case "\\":
                    guard let following = peek() else { return false }
                    if following == "\n" {
                        position += 1
                    } else if !escape() {
                        return false
                    }
                default:
                    continue
                }
            }
            return false
        }

        private mutating func escape() -> Bool {
            guard let scalar = next() else { return false }
            if isHexDigit(scalar) {
                var count = 1
                while count < 6, isHexDigit(peek()) {
                    position += 1
                    count += 1
                }
                if isWhitespace(peek()) { position += 1 }
            }
            return true
        }

        private mutating func identSequence() -> String? {
            var name = ""
            while let scalar = peek() {
                if isIdentCodePoint(scalar) {
                    name.unicodeScalars.append(scalar)
                    position += 1
                } else if isValidEscape(scalar, peek(1)) {
                    position += 1
                    let start = position
                    guard escape() else { return nil }
                    name += decodedEscape(Array(input[start..<min(position, input.count)]))
                } else {
                    break
                }
            }
            return name
        }

        private func decodedEscape(_ scalars: [Unicode.Scalar]) -> String {
            let hex = String(String.UnicodeScalarView(scalars.prefix(while: isHexDigit)))
            guard !hex.isEmpty else { return scalars.first.map { String($0) } ?? "" }
            guard let value = UInt32(hex, radix: 16), value != 0, let scalar = Unicode.Scalar(value) else { return "\u{FFFD}" }
            return String(scalar)
        }

        private mutating func identLike() -> Bool {
            guard let name = identSequence() else { return false }
            guard peek() == "(" else { return true }
            position += 1
            if name.lowercased() == "url" {
                while isWhitespace(peek()), isWhitespace(peek(1)) { position += 1 }
                let first = isWhitespace(peek()) ? peek(1) : peek()
                if first != "\"", first != "'" { return url() }
            }
            open(")")
            return true
        }

        private mutating func open(_ closer: Unicode.Scalar) {
            marks.append((.open(closer), position - 1))
            closers.append(closer)
        }

        private mutating func url() -> Bool {
            while isWhitespace(peek()) { position += 1 }
            while let scalar = next() {
                switch scalar {
                case ")":
                    return true
                case "\"", "'", "(":
                    return badURL()
                case "\\":
                    guard isValidEscape(scalar, peek()) else { return badURL() }
                    guard escape() else { return false }
                default:
                    if isWhitespace(scalar) {
                        while isWhitespace(peek()) { position += 1 }
                        guard let following = peek() else { return false }
                        if following == ")" {
                            position += 1
                            return true
                        }
                        return badURL()
                    }
                    if isNonPrintable(scalar) { return badURL() }
                }
            }
            return false
        }

        private mutating func badURL() -> Bool {
            while let scalar = next() {
                if scalar == ")" { return true }
                if isValidEscape(scalar, peek()) {
                    guard escape() else { return false }
                }
            }
            return false
        }

        private mutating func numeric() -> Bool {
            if peek() == "+" || peek() == "-" { position += 1 }
            while isDigit(peek()) { position += 1 }
            if peek() == ".", isDigit(peek(1)) {
                position += 1
                while isDigit(peek()) { position += 1 }
            }
            if peek() == "e" || peek() == "E" {
                if isDigit(peek(1)) {
                    position += 1
                } else if peek(1) == "+" || peek(1) == "-", isDigit(peek(2)) {
                    position += 2
                }
                while isDigit(peek()) { position += 1 }
            }
            if startsIdent(peek(), peek(1), peek(2)) { return identSequence() != nil }
            if peek() == "%" { position += 1 }
            return true
        }

        private func startsNumber(_ first: Unicode.Scalar?, _ second: Unicode.Scalar?, _ third: Unicode.Scalar?) -> Bool {
            switch first {
            case "+", "-":
                return isDigit(second) || (second == "." && isDigit(third))
            case ".":
                return isDigit(second)
            default:
                return isDigit(first)
            }
        }

        private func startsIdent(_ first: Unicode.Scalar?, _ second: Unicode.Scalar?, _ third: Unicode.Scalar?) -> Bool {
            switch first {
            case "-":
                return isIdentStart(second) || second == "-" || isValidEscape(second, third)
            case "\\":
                return isValidEscape(first, second)
            default:
                return isIdentStart(first)
            }
        }

        private func isValidEscape(_ first: Unicode.Scalar?, _ second: Unicode.Scalar?) -> Bool {
            first == "\\" && second != "\n"
        }

        private func isIdentStart(_ scalar: Unicode.Scalar?) -> Bool {
            guard let scalar else { return false }
            return scalar.value >= 0x80 || scalar == "_" || ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar)
        }

        private func isIdentCodePoint(_ scalar: Unicode.Scalar?) -> Bool {
            isIdentStart(scalar) || isDigit(scalar) || scalar == "-"
        }

        private func isDigit(_ scalar: Unicode.Scalar?) -> Bool {
            guard let scalar else { return false }
            return ("0"..."9").contains(scalar)
        }

        private func isHexDigit(_ scalar: Unicode.Scalar?) -> Bool {
            guard let scalar else { return false }
            return isDigit(scalar) || ("a"..."f").contains(scalar) || ("A"..."F").contains(scalar)
        }

        private func isWhitespace(_ scalar: Unicode.Scalar?) -> Bool {
            scalar == "\n" || scalar == "\t" || scalar == " "
        }

        private func isNonPrintable(_ scalar: Unicode.Scalar) -> Bool {
            scalar.value <= 0x08 || scalar.value == 0x0B || (0x0E...0x1F).contains(scalar.value) || scalar.value == 0x7F
        }
    }
}
