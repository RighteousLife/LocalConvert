import Foundation

enum PageRangeValidationError: LocalizedError, Sendable, Equatable {
    case emptyRange
    case malformedToken(String)
    case reversedRange(start: Int, end: Int)
    case outOfBounds(page: Int, maxPages: Int)
    case duplicatePage(Int)

    var errorDescription: String? {
        switch self {
        case .emptyRange:
            return String(localized: "Page range cannot be empty.")
        case .malformedToken(let token):
            return String(localized: "Invalid page range token: '\(token)'.")
        case .reversedRange(let start, let end):
            return String(localized: "Invalid reversed page range '\(start)-\(end)'.")
        case .outOfBounds(let page, let maxPages):
            return String(localized: "Page \(page) is outside the valid range 1–\(maxPages).")
        case .duplicatePage(let page):
            return String(localized: "Duplicate page number \(page) is not allowed.")
        }
    }
}

struct PageRangeParser {
    /// Strict validating parser preserving requested order and rejecting empty, malformed,
    /// reversed, out-of-bounds, and duplicate page numbers (unless `allowDuplicates` is true).
    static func parseStrict(
        _ input: String,
        maxPages: Int,
        allowDuplicates: Bool = false
    ) throws -> [Int] {
        guard maxPages > 0 else {
            throw PageRangeValidationError.outOfBounds(page: 1, maxPages: max(0, maxPages))
        }
        let trimmedInput = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedInput.isEmpty else {
            throw PageRangeValidationError.emptyRange
        }

        var seen = Set<Int>()
        var ordered: [Int] = []

        let rawComponents = trimmedInput.split(separator: ",", omittingEmptySubsequences: false)
        for rawPart in rawComponents {
            let token = rawPart.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !token.isEmpty else {
                throw PageRangeValidationError.malformedToken(String(rawPart))
            }

            if token.contains("-") {
                let bounds = token.split(separator: "-", omittingEmptySubsequences: false)
                guard bounds.count == 2,
                      let start = Int(bounds[0].trimmingCharacters(in: .whitespaces)),
                      let end = Int(bounds[1].trimmingCharacters(in: .whitespaces)) else {
                    throw PageRangeValidationError.malformedToken(token)
                }
                guard start <= end else {
                    throw PageRangeValidationError.reversedRange(start: start, end: end)
                }
                guard start >= 1 && start <= maxPages else {
                    throw PageRangeValidationError.outOfBounds(page: start, maxPages: maxPages)
                }
                guard end >= 1 && end <= maxPages else {
                    throw PageRangeValidationError.outOfBounds(page: end, maxPages: maxPages)
                }
                for p in start...end {
                    if !allowDuplicates && seen.contains(p) {
                        throw PageRangeValidationError.duplicatePage(p)
                    }
                    seen.insert(p)
                    ordered.append(p)
                }
            } else {
                guard let page = Int(token) else {
                    throw PageRangeValidationError.malformedToken(token)
                }
                guard page >= 1 && page <= maxPages else {
                    throw PageRangeValidationError.outOfBounds(page: page, maxPages: maxPages)
                }
                if !allowDuplicates && seen.contains(page) {
                    throw PageRangeValidationError.duplicatePage(page)
                }
                seen.insert(page)
                ordered.append(page)
            }
        }

        guard !ordered.isEmpty else {
            throw PageRangeValidationError.emptyRange
        }
        return ordered
    }

    static func parse(_ input: String, maxPages: Int) -> [Int] {
        var pages = Set<Int>()
        var order = [Int]() // To preserve insertion order but remove duplicates
        
        let components = input.split(separator: ",")
        for component in components {
            let trimmed = component.trimmingCharacters(in: .whitespaces)
            if let single = Int(trimmed) {
                if single >= 1 && single <= maxPages {
                    if !pages.contains(single) {
                        pages.insert(single)
                        order.append(single)
                    }
                }
            } else if trimmed.contains("-") {
                let parts = trimmed.split(separator: "-")
                if parts.count == 2, let start = Int(parts[0].trimmingCharacters(in: .whitespaces)), let end = Int(parts[1].trimmingCharacters(in: .whitespaces)) {
                    let rangeStart = max(1, min(start, end))
                    let rangeEnd = min(maxPages, max(start, end))
                    
                    if rangeStart <= rangeEnd {
                        for p in rangeStart...rangeEnd {
                            if !pages.contains(p) {
                                pages.insert(p)
                                order.append(p)
                            }
                        }
                    }
                }
            }
        }
        
        return order
    }
}
