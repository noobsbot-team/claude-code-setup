// Email masking for "Hide emails" — copied from CCSwitcher (XueshiQiao/CCSwitcher,
// Models/String+Obfuscation.swift; personal use).
import Foundation

// MARK: Email masking (copied from CCSwitcher Models/String+Obfuscation.swift)

extension String {
    func maskedAsEmailAddress() -> String {
        guard let at = lastIndex(of: "@"), at != startIndex else { return self }
        let local = String(self[..<at])
        let domain = String(self[index(after: at)...])
        let visibleCount = max(1, min(3, local.count))
        let visible = local.prefix(visibleCount)
        if domain.hasPrefix("[") { return "\(visible)*@*" }
        guard let dot = domain.lastIndex(of: "."),
              dot != domain.startIndex,
              domain.index(after: dot) != domain.endIndex else {
            return "\(visible)*@*"
        }
        return "\(visible)*@*.\(domain[domain.index(after: dot)...])"
    }
}
