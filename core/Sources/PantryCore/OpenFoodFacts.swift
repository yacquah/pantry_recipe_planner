import Foundation

/// What a lookup suggests the scanned product is.
///
/// A proposal, not a product (ADR 005): a machine lookup never silently
/// overwrites what a human typed, so this is shown to the person, who accepts,
/// edits or ignores it. Every field is optional because Open Food Facts is
/// volunteer-entered, and a field nobody filled in is unknown here too rather
/// than an empty string pretending to be a name.
public struct ProductProposal: Sendable, Equatable {
    public let name: String?
    public let brand: String?

    /// Every brand Open Food Facts lists — "Tesco, Tesco Finest" is two —
    /// with `brand`, the first, among them. The form shows one brand, but
    /// working out the food's name tries them all (`IngredientName.clean`):
    /// the name on the pack may start with any of them.
    public let brands: [String]

    /// Nil whenever the size could not be read with confidence — see
    /// `PackageSize.parse`.
    public let size: PackageSize?

    /// The label's own words, exactly as Open Food Facts has them. Kept
    /// beside `size` so the person can see what the number was read from,
    /// and so a size that failed to parse still shows them something.
    public let printedQuantity: String?

    public init(
        name: String? = nil,
        brand: String? = nil,
        size: PackageSize? = nil,
        printedQuantity: String? = nil,
        brands: [String]? = nil
    ) {
        self.name = name
        self.brand = brand
        self.brands = brands ?? (brand.map { [$0] } ?? [])
        self.size = size
        self.printedQuantity = printedQuantity
    }
}

/// How a lookup ended.
///
/// Three cases, not two, because "no such product" and "no answer" mean
/// opposite things for the capture that triggered them. They map onto
/// `raw_capture.lookup_status`: `found` resolves it, `notFound` is an answer
/// too (unresolvable — asking again tomorrow will not help), and
/// `unreachable` leaves it pending, because nothing was learned about the
/// product at all and the lookup should be retried on reconnect.
///
/// The two answers carry `payload`: the response body, for the raw capture's
/// JSON column, so what the server actually said is kept verbatim beside
/// what was made of it. It is always valid JSON, because that column refuses
/// anything else.
public enum LookupOutcome: Sendable {
    case found(ProductProposal, payload: String)
    case notFound(payload: String)
    case unreachable(reason: String)
}

/// The barcode lookup: the one thing in v1 allowed to need a network (ADR 005).
///
/// Open Food Facts because it is free, needs no key, and has the coverage —
/// both the Nutella jar and the Cheerios box in the tests are real products,
/// looked up live. Nothing about the rest of the app depends on it: a lookup
/// that fails leaves a capture exactly as usable as a manual one.
public struct OpenFoodFacts: Sendable {

    /// Whatever sends the request. A closure rather than a protocol because
    /// there is exactly one operation to replace, and a closure is the
    /// lightest thing that can stand in for it.
    ///
    /// This is what keeps the tests off the network. They hand in a closure
    /// that returns a recorded response, and the real one is only ever used
    /// on a device.
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    private let transport: Transport

    public init(transport: @escaping Transport = { try await URLSession.shared.data(for: $0) }) {
        self.transport = transport
    }

    /// Open Food Facts asks every app to identify itself, so that a
    /// misbehaving client can be told about it rather than blocked outright.
    /// Their suggested form ends in a contact email address; the public
    /// repository is used instead, deliberately — it identifies the app just
    /// as well, and it keeps a personal address out of both a public repo and
    /// every request this app ever sends.
    static let userAgent = "PantryPlanner/1.0 (+https://github.com/yacquah/pantry_recipe_planner)"

    /// Only what a proposal is built from. A full Open Food Facts product
    /// runs to tens of kilobytes of ingredients, nutrients and image links;
    /// asking for six fields is faster on one bar of signal, and keeps the
    /// payload stored in `raw_capture` down to what was actually used.
    static let fields = [
        "code", "product_name", "brands", "quantity",
        "product_quantity", "product_quantity_unit",
    ]

    /// Six seconds, because somebody is standing in a kitchen waiting. Past
    /// that the useful answer is "type it in" — the capture lands anyway, and
    /// the lookup resolves later (ADR 005). Waiting longer only delays the
    /// moment they would have started typing.
    static let timeout: TimeInterval = 6

    /// Looks up a normalised barcode — the key `Barcode.normalize` produces.
    ///
    /// Never throws. Every way this can end is one of three outcomes the
    /// caller must already handle, and a network that is down is not an
    /// exceptional event for a phone in a basement.
    public func lookUp(_ key: String) async -> LookupOutcome {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "world.openfoodfacts.org"
        components.path = "/api/v2/product/\(key)"
        components.queryItems = [URLQueryItem(name: "fields", value: Self.fields.joined(separator: ","))]
        // URLComponents rather than string interpolation, so that a key which
        // is not the digits it should be is percent-encoded instead of
        // rewriting the URL. With an absolute path this cannot fail; it is
        // guarded anyway, because a force-unwrap is a crash waiting for the
        // day that stops being true.
        guard let url = components.url else { return .unreachable(reason: "invalid request") }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = Self.timeout

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await transport(request)
        } catch {
            return .unreachable(reason: Self.reason(for: error))
        }

        guard let http = response as? HTTPURLResponse else {
            return .unreachable(reason: "not an HTTP response")
        }
        let status = http.statusCode

        // Server-side trouble first. These say nothing about the product, so
        // they must not be mistaken for "not found" — that would mark a real
        // product unresolvable because of one bad minute on someone's server.
        if status == 429 { return .unreachable(reason: "rate limited") }
        if (500...599).contains(status) { return .unreachable(reason: "server error \(status)") }

        let payload = Self.payload(data, status: status)

        // A 404 or a 400 is the server answering about the barcode itself:
        // it has no such product, or will not take this as a code. Either way
        // it is an answer, and asking again will not change it.
        if status == 404 || status == 400 { return .notFound(payload: payload) }

        guard (200...299).contains(status) else { return .unreachable(reason: "HTTP \(status)") }

        // A 200 is not proof the server was reached. A café's Wi-Fi login
        // page also arrives as a 200, as HTML. Only a body that parses, and
        // says found or not found in Open Food Facts' own terms, counts.
        guard let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return .unreachable(reason: "unexpected response")
        }
        switch body["status"] as? Int {
        case 1:
            let product = body["product"] as? [String: Any] ?? [:]
            return .found(Self.proposal(from: product), payload: payload)
        case 0:
            return .notFound(payload: payload)
        default:
            return .unreachable(reason: "unexpected response")
        }
    }

    // MARK: - Reading the response

    /// Builds a proposal one field at a time.
    ///
    /// Deliberately not `Codable`. Decoding a struct is all or nothing: one
    /// field arriving as a number where a string was expected fails the
    /// whole product. Read separately, one oddly typed field costs that field
    /// and nothing else — which is the right trade for data volunteers type.
    static func proposal(from product: [String: Any]) -> ProductProposal {
        let name = (product["product_name"] as? String).flatMap(nonEmpty)

        // "Nutella, Ferrero" is a brand and then its owner. The first entry
        // is the one printed on the jar, which is the one a person will
        // recognise.
        let brands = ((product["brands"] as? String)?
            .split(separator: ",")
            .compactMap { nonEmpty(String($0)) }) ?? []
        let brand = brands.first

        // Verbatim, so not trimmed — only an entirely blank field is dropped,
        // because that is not a printed quantity, it is the absence of one.
        let printed = (product["quantity"] as? String).flatMap { nonEmpty($0) == nil ? nil : $0 }

        // The label first, then Open Food Facts' own number. Their number is
        // a computation and the label is the source: Cheerios' structured
        // quantity is 510.29141625 g, which is 18 oz converted, while the
        // box itself says 510 g. The fallback is for labels the parser
        // refuses, where a computed number beats none.
        let size = printed.flatMap(PackageSize.parse)
            ?? structuredSize(product["product_quantity"], unit: product["product_quantity_unit"])

        return ProductProposal(name: name, brand: brand, size: size, printedQuantity: printed,
                               brands: brands)
    }

    /// Open Food Facts' parsed quantity, from `product_quantity` and
    /// `product_quantity_unit`.
    ///
    /// The quantity arrives as `400` for one product and `"400"` for the
    /// next, so both are accepted. It is rounded to a whole gram or
    /// millilitre for the same reason imperial labels are: as Cheerios shows,
    /// the decimals are often an artefact of somebody else's conversion.
    static func structuredSize(_ quantity: Any?, unit: Any?) -> PackageSize? {
        let amount: Double?
        switch quantity {
        case let number as NSNumber: amount = number.doubleValue
        case let text as String:     amount = Double(text.trimmingCharacters(in: .whitespaces))
        default:                     amount = nil
        }
        guard let amount, let unit = (unit as? String)?.lowercased() else { return nil }

        let converted: (baseUnit: String, value: Double)
        switch unit.trimmingCharacters(in: .whitespaces) {
        case "g":  converted = ("g", amount)
        case "kg": converted = ("g", amount * 1000)
        case "ml": converted = ("ml", amount)
        case "l":  converted = ("ml", amount * 1000)
        default:   return nil
        }

        let rounded = converted.value.rounded()
        guard rounded.isFinite, rounded > 0 else { return nil }
        return PackageSize(baseUnit: converted.baseUnit, sizePerUnit: rounded)
    }

    /// The body as it arrived, if it is JSON; otherwise wrapped so that it is.
    ///
    /// `raw_capture.payload` carries `CHECK (json_valid(payload))`, so an
    /// HTML error page cannot be stored as it stands — and dropping it would
    /// lose the one record of what the server actually said. Wrapping keeps
    /// every character of it, inside something the column will take.
    static func payload(_ data: Data, status: Int) -> String {
        if (try? JSONSerialization.jsonObject(with: data)) != nil,
           let text = String(data: data, encoding: .utf8) {
            return text
        }
        let wrapped: [String: Any] = [
            "http_status": status,
            // Lossy only for bytes that were never text: invalid UTF-8
            // becomes U+FFFD rather than making the whole body unstorable.
            "body": String(decoding: data, as: UTF8.self),
        ]
        guard let encoded = try? JSONSerialization.data(
            withJSONObject: wrapped, options: [.sortedKeys, .withoutEscapingSlashes]
        ) else {
            // Unreachable in practice — a string and an integer always
            // encode — but this function must have no path that returns
            // something the column would refuse.
            return "{\"http_status\":\(status)}"
        }
        return String(decoding: encoded, as: UTF8.self)
    }

    /// A short phrase for why nothing came back, fit to show a person.
    static func reason(for error: Error) -> String {
        if error is CancellationError { return "cancelled" }
        guard let urlError = error as? URLError else { return "network error" }
        switch urlError.code {
        case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff:
            return "offline"
        case .timedOut:
            return "timed out"
        case .networkConnectionLost:
            return "connection lost"
        case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
            return "server unreachable"
        case .cancelled:
            return "cancelled"
        default:
            return "network error"
        }
    }

    private static func nonEmpty(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
