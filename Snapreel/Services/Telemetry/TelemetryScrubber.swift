import Foundation

/// Takes what could identify a person or a recording out of crash-report text before it leaves the iPhone:
/// email addresses, sign-in tokens and long secrets, web addresses (only the scheme and host are kept, so a
/// share link's slug or a storage path goes), file paths and the names Apple's error messages quote (which can
/// hold a recording's title).
enum TelemetryScrubber {
    static func scrub(_ text: String) -> String {
        var result = text
        for (pattern, replacement) in rules {
            result = pattern.stringByReplacingMatches(in: result, range: NSRange(result.startIndex..., in: result),
                                                      withTemplate: replacement)
        }
        return result
    }

    static func scrub(_ text: String?) -> String? { text.map { scrub($0) } }

    /// Every string value scrubbed; nested dictionaries and arrays too. Other values are kept.
    static func scrub(_ data: [String: Any]?) -> [String: Any]? {
        data?.mapValues { scrubValue($0) }
    }

    private static func scrubValue(_ value: Any) -> Any {
        switch value {
        case let text as String: return scrub(text)
        case let dictionary as [String: Any]: return dictionary.mapValues { scrubValue($0) }
        case let array as [Any]: return array.map { scrubValue($0) }
        default: return value
        }
    }

    /// In order: addresses before paths (a URL contains slashes), tokens before the rest.
    private static let rules: [(NSRegularExpression, String)] = [
        // Email addresses.
        (#"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#, "<email>"),
        // JWTs (Supabase access tokens, Apple identity tokens).
        (#"eyJ[A-Za-z0-9_\-]+\.[A-Za-z0-9_\-]+(\.[A-Za-z0-9_\-]+)?"#, "<token>"),
        // Bearer and other authorisation values.
        (#"(?i)(bearer|token|apikey|api_key|password|secret)([\"'=: ]+)[^\s\"'&,;]+"#, "$1$2<redacted>"),
        // Web addresses: keep scheme and host only.
        (#"(?i)\b(https?|wss?)://([^/\s\"'?#]+)[^\s\"']*"#, "$1://$2/<path>"),
        // file:// addresses and absolute paths into the app's or the system's storage, to the end of the line
        // (a title can have spaces in it).
        (#"(?i)file://[^\"'\n()“”]+"#, "<file>"),
        (#"(/private)?/(var|Users|Library|System/Volumes|tmp)/[^\"'\n()“”]+"#, "<file>"),
        // Names in Apple's messages: The file “Board meeting.mov” couldn’t be opened.
        (#"“[^”\n]*”"#, "“<name>”"),
        // Long hex or base64 runs (keys, signatures, hashes).
        (#"\b[A-Fa-f0-9]{32,}\b"#, "<hex>"),
        (#"\b[A-Za-z0-9+/_\-]{40,}={0,2}"#, "<secret>"),
    ].map { (try! NSRegularExpression(pattern: $0.0), $0.1) }
}
