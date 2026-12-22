import Foundation

// MARK: - Shared XXE / DTD / Entity-Hardened XMLParser Factory (AUD-006)

enum SafeXMLRejectionReason: String, Equatable, Sendable {
    case doctypeOrEntityProhibited = "doctype_or_entity_prohibited"
    case externalEntityResolution = "external_entity_resolution"
    case externalEntityDeclaration = "external_entity_declaration"
    case internalEntityDeclaration = "internal_entity_declaration"
    case elementDeclaration = "element_declaration"
    case notationDeclaration = "notation_declaration"
    case unparsedEntityDeclaration = "unparsed_entity_declaration"
    case attributeDeclaration = "attribute_declaration"
}

enum SafeXMLParsingError: Error, LocalizedError, Equatable, Sendable {
    case unsafeDeclarationRejected(SafeXMLRejectionReason)

    var errorDescription: String? {
        switch self {
        case .unsafeDeclarationRejected(let reason):
            return String(localized: "Blocked unsafe XML DTD or entity declaration (\(reason.rawValue)).")
        }
    }
}

struct SafeXMLParseOutcome {
    let parseSucceeded: Bool
    let parserError: Error?
}

/// Centralized parser-level XML hardening used by every `XMLParser` call site in LocalConvert:
/// 1. Decodes UTF-8, UTF-16LE, and UTF-16BE (with or without BOM) before invoking `XMLParser`
///    and rejects `<!DOCTYPE` / `<!ENTITY` declarations across all encodings.
/// 2. Always forces `parser.shouldResolveExternalEntities = false`.
/// 3. Wraps the consumer `XMLParserDelegate` with a forwarding proxy that intercepts and aborts
///    every DTD/entity callback (`resolveExternalEntityName`, `foundExternalEntityDeclarationWithName`,
///    `foundInternalEntityDeclarationWithName`, `foundElementDeclarationWithName`,
///    `foundNotationDeclarationWithName`, `foundUnparsedEntityDeclarationWithName`,
///    `foundAttributeDeclarationWithName`).
enum SafeXMLParserFactory {

    /// Escapes Info-ZIP `/usr/bin/unzip` glob metacharacters (`\`, `[`, `]`, `*`, `?`)
    /// so archive entry paths with brackets or wildcards match only the literal entry name.
    static func escapeUnzipGlobPattern(_ entryPath: String) -> String {
        var escaped = ""
        escaped.reserveCapacity(entryPath.count + 8)
        for ch in entryPath {
            switch ch {
            case "\\", "[", "]", "*", "?":
                escaped.append("\\")
                escaped.append(ch)
            default:
                escaped.append(ch)
            }
        }
        return escaped
    }

    /// Decodes XML bytes into text supporting UTF-8, UTF-16LE, UTF-16BE (with or without BOM),
    /// and ISO-Latin-1 fallback so multi-byte encodings cannot bypass DTD/ENTITY screening.
    static func decodeXMLText(from data: Data) -> String? {
        guard !data.isEmpty else { return "" }
        let bytes = [UInt8](data.prefix(min(data.count, 64)))

        // 1. Explicit BOM checks
        if bytes.count >= 2 {
            if bytes[0] == 0xFF && bytes[1] == 0xFE {
                let payload = data.dropFirst(2)
                return String(data: payload, encoding: .utf16LittleEndian)
            }
            if bytes[0] == 0xFE && bytes[1] == 0xFF {
                let payload = data.dropFirst(2)
                return String(data: payload, encoding: .utf16BigEndian)
            }
        }
        if bytes.count >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF {
            let payload = data.dropFirst(3)
            if let s = String(data: payload, encoding: .utf8) {
                return s
            }
        }

        // 2. BOM-less UTF-16LE / UTF-16BE detection (even byte count + alternating NUL pattern in ASCII XML prolog)
        if data.count >= 4 && data.count % 2 == 0 {
            let samplePairs = min(bytes.count / 2, 16)
            var evenNuls = 0
            var oddNuls = 0
            for i in 0..<samplePairs {
                if bytes[i * 2] == 0 { evenNuls += 1 }
                if bytes[i * 2 + 1] == 0 { oddNuls += 1 }
            }
            if oddNuls >= max(2, samplePairs / 2) && evenNuls == 0 {
                if let s = String(data: data, encoding: .utf16LittleEndian) {
                    return s
                }
            }
            if evenNuls >= max(2, samplePairs / 2) && oddNuls == 0 {
                if let s = String(data: data, encoding: .utf16BigEndian) {
                    return s
                }
            }
        }

        // 3. UTF-8, then UTF-16 generic, then ISO-Latin-1 fallback
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8
        }
        if let utf16 = String(data: data, encoding: .utf16) {
            return utf16
        }
        return String(data: data, encoding: .isoLatin1)
    }

    /// Scans decoded text (UTF-8 / UTF-16LE / UTF-16BE) for prohibited `<!DOCTYPE` or `<!ENTITY` declarations.
    static func containsProhibitedDTDOrEntity(in data: Data) -> Bool {
        guard let text = decodeXMLText(from: data) else {
            return true
        }
        let upper = text.uppercased()
        return upper.contains("<!DOCTYPE") || upper.contains("<!ENTITY")
    }

    /// Parses XML bytes through a hardened `XMLParser` with DTD/entity pre-check AND parser-level abort hooks.
    /// Throws `SafeXMLParsingError.unsafeDeclarationRejected` whenever a DTD or entity declaration is detected.
    @discardableResult
    static func parse(
        data: Data,
        delegate: XMLParserDelegate,
        shouldProcessNamespaces: Bool = false,
        shouldReportNamespacePrefixes: Bool = false
    ) throws -> SafeXMLParseOutcome {
        if containsProhibitedDTDOrEntity(in: data) {
            throw SafeXMLParsingError.unsafeDeclarationRejected(.doctypeOrEntityProhibited)
        }

        let proxy = SafeXMLParserDelegateProxy(downstream: delegate)
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = shouldProcessNamespaces
        parser.shouldReportNamespacePrefixes = shouldReportNamespacePrefixes
        parser.delegate = proxy

        let parsed = parser.parse()
        if let rejected = proxy.rejectedReason {
            throw SafeXMLParsingError.unsafeDeclarationRejected(rejected)
        }
        return SafeXMLParseOutcome(parseSucceeded: parsed, parserError: parser.parserError)
    }
}

private final class SafeXMLParserDelegateProxy: NSObject, XMLParserDelegate {
    private let downstream: XMLParserDelegate
    private(set) var rejectedReason: SafeXMLRejectionReason?

    init(downstream: XMLParserDelegate) {
        self.downstream = downstream
        super.init()
    }

    // MARK: - Mandatory DTD / Entity Abort Hooks

    func parser(_ parser: XMLParser, resolveExternalEntityName name: String, systemID: String?) -> Data? {
        rejectedReason = .externalEntityResolution
        parser.abortParsing()
        return nil
    }

    func parser(
        _ parser: XMLParser,
        foundExternalEntityDeclarationWithName name: String,
        publicID: String?,
        systemID: String?
    ) {
        rejectedReason = .externalEntityDeclaration
        parser.abortParsing()
    }

    func parser(
        _ parser: XMLParser,
        foundInternalEntityDeclarationWithName name: String,
        value: String?
    ) {
        rejectedReason = .internalEntityDeclaration
        parser.abortParsing()
    }

    func parser(
        _ parser: XMLParser,
        foundElementDeclarationWithName elementName: String,
        model: String
    ) {
        rejectedReason = .elementDeclaration
        parser.abortParsing()
    }

    func parser(
        _ parser: XMLParser,
        foundNotationDeclarationWithName name: String,
        publicID: String?,
        systemID: String?
    ) {
        rejectedReason = .notationDeclaration
        parser.abortParsing()
    }

    func parser(
        _ parser: XMLParser,
        foundUnparsedEntityDeclarationWithName name: String,
        publicID: String?,
        systemID: String?,
        notationName: String?
    ) {
        rejectedReason = .unparsedEntityDeclaration
        parser.abortParsing()
    }

    func parser(
        _ parser: XMLParser,
        foundAttributeDeclarationWithName attributeName: String,
        forElement elementName: String,
        type: String?,
        defaultValue: String?
    ) {
        rejectedReason = .attributeDeclaration
        parser.abortParsing()
    }

    // MARK: - Safe Forwarding to Consumer Delegate

    func parserDidStartDocument(_ parser: XMLParser) {
        downstream.parserDidStartDocument?(parser)
    }

    func parserDidEndDocument(_ parser: XMLParser) {
        downstream.parserDidEndDocument?(parser)
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        downstream.parser?(
            parser,
            didStartElement: elementName,
            namespaceURI: namespaceURI,
            qualifiedName: qName,
            attributes: attributeDict
        )
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        downstream.parser?(
            parser,
            didEndElement: elementName,
            namespaceURI: namespaceURI,
            qualifiedName: qName
        )
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        downstream.parser?(parser, foundCharacters: string)
    }

    func parser(_ parser: XMLParser, foundIgnorableWhitespace whitespaceString: String) {
        downstream.parser?(parser, foundIgnorableWhitespace: whitespaceString)
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        downstream.parser?(parser, foundCDATA: CDATABlock)
    }

    func parser(_ parser: XMLParser, foundComment comment: String) {
        downstream.parser?(parser, foundComment: comment)
    }

    func parser(_ parser: XMLParser, foundProcessingInstructionWithTarget target: String, data: String?) {
        downstream.parser?(parser, foundProcessingInstructionWithTarget: target, data: data)
    }

    func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
        downstream.parser?(parser, parseErrorOccurred: parseError)
    }
}
