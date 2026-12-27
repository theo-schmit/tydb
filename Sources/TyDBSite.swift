import Foundation

/// tyDB's own web addresses. The site is moving from memes.marcomiralles.com to tyepicdb.com; until Marco
/// swaps them one redirects to the other, so every host here is treated as the app's own and this build
/// works on either side of the swap. Media stays on media.marcomiralles.com.
public enum TyDBSite {
    /// Where the app and its API calls go today. Either address works; flip this once tyepicdb.com serves directly.
    public static let origin = URL(string: "https://memes.marcomiralles.com/")!

    public static let hosts: Set<String> = ["memes.marcomiralles.com", "tyepicdb.com", "www.tyepicdb.com"]

    /// True for any of tyDB's own hosts (and their subdomains).
    public static func isOwn(_ host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        return hosts.contains { host == $0 || host.hasSuffix(".\($0)") }
    }

    public static func isOwn(url: URL?) -> Bool { isOwn(url?.host) }

    /// True only for exactly one of tyDB's own hosts, no subdomains.
    public static func isOwnExact(_ host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        return hosts.contains(host)
    }

    public static func url(_ path: String) -> URL { URL(string: path, relativeTo: origin)!.absoluteURL }

    /// Appends `?from=widget` to a meme URL (preserving other query items without duplicating `from`).
    public static func widgetMemeURL(from rawURL: String?, fallbackID: String) -> URL {
        let base = rawURL.flatMap(URL.init(string:)) ?? url("/v/\(fallbackID)")
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: true) else { return base }
        var items = (components.queryItems ?? []).filter { $0.name != "from" }
        items.append(URLQueryItem(name: "from", value: "widget"))
        components.queryItems = items
        return components.url ?? base
    }

    /// True when a `/v/<id>` link was opened from the Home Screen widget or synced Live Activity.
    public static func isWidgetDeepLink(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return false }
        return components.queryItems?.contains(where: { $0.name == "from" && $0.value == "widget" }) == true
    }

    /// URLSession follows a 301/302 by turning a POST into a GET with no body. When the redirect stays
    /// between tyDB's own hosts (the domain swap), this session keeps the method, body and headers.
    public static let session = URLSession(configuration: .default, delegate: KeepMethodOnOwnRedirect(), delegateQueue: nil)
}

final class KeepMethodOnOwnRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    /// Which redirect targets may receive the original method and body. Tests widen it to a local server.
    let allows: @Sendable (URL) -> Bool

    init(allows: @escaping @Sendable (URL) -> Bool = { $0.scheme == "https" && TyDBSite.isOwn(url: $0) }) {
        self.allows = allows
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(redirect(original: task.originalRequest, proposed: request))
    }

    func redirect(original: URLRequest?, proposed: URLRequest) -> URLRequest {
        guard let original, let method = original.httpMethod, method != "GET", method != "HEAD",
              let target = proposed.url, allows(target) else { return proposed }
        var kept = original
        kept.url = target
        return kept
    }
}
