import Testing
import Foundation
import PantryCore

/// Responses captured live from Open Food Facts, byte for byte. Replaying them
/// is how these tests stay off the network and still test against what the
/// real server says rather than what we imagine it says.
private enum Recorded {
    static let nutella = #"{"code":"3017620422003","product":{"brands":"Nutella, Ferrero","code":"3017620422003","product_name":"Nutella","product_quantity":400,"product_quantity_unit":"g","quantity":"400 g e"},"status":1,"status_verbose":"product found"}"#

    static let cheerios = #"{"code":"0016000275287","product":{"brands":"Cheerios","code":"0016000275287","product_name":"Cheerios","product_quantity":510.29141625,"product_quantity_unit":"g","quantity":"18 oz (510 g)"},"status":1,"status_verbose":"product found"}"#

    static let notFound = #"{"code":"00000000","status":0,"status_verbose":"no code or invalid code"}"#
}

/// Where the stub writes down the request it was handed.
///
/// An actor because the transport is `@Sendable` and may be called from any
/// thread. Under Swift 6 a plain `var` captured by it does not compile — the
/// compiler refusing a data race before it can happen.
private actor RequestLog {
    private(set) var requests: [URLRequest] = []
    func record(_ request: URLRequest) { requests.append(request) }
}

/// A client whose network is a recording: it answers every request with
/// `status` and `body`, and never opens a socket.
private func replaying(status: Int = 200, body: String, log: RequestLog? = nil) -> OpenFoodFacts {
    replaying(status: status, data: Data(body.utf8), log: log)
}

private func replaying(status: Int, data: Data, log: RequestLog? = nil) -> OpenFoodFacts {
    OpenFoodFacts { request in
        await log?.record(request)
        // Thrown rather than force-unwrapped: a stub that cannot build its
        // response should fail the test, not crash the whole run.
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: status,
                                             httpVersion: "HTTP/1.1", headerFields: nil)
        else { throw URLError(.badURL) }
        return (data, response)
    }
}

private func failing(with error: some Error & Sendable) -> OpenFoodFacts {
    OpenFoodFacts { _ in throw error }
}

/// Test-only accessors, so each test can `#require` the case it expects
/// instead of writing out a `switch` every time.
private extension LookupOutcome {
    var proposal: ProductProposal? {
        if case .found(let proposal, _) = self { return proposal }
        return nil
    }
    var payload: String? {
        switch self {
        case .found(_, let payload), .notFound(let payload): return payload
        case .unreachable: return nil
        }
    }
    var isNotFound: Bool {
        if case .notFound = self { return true }
        return false
    }
    var unreachableReason: String? {
        if case .unreachable(let reason) = self { return reason }
        return nil
    }
}

/// Asks SQLite itself. Its json_valid is the judge that matters, because the
/// CHECK constraint on `raw_capture.payload` is what would refuse the row.
private func sqliteAcceptsJSON(_ text: String) throws -> Bool {
    try withTemporaryDatabase { db in
        try db.query("SELECT json_valid(?) AS ok", [.text(text)]).first?.int("ok") == 1
    }
}

@Suite("Open Food Facts — the two products, live")
struct OpenFoodFactsFoundTests {

    @Test("Nutella: the first brand, and the estimated mark ignored")
    func nutella() async throws {
        let outcome = await replaying(body: Recorded.nutella).lookUp("3017620422003")
        let proposal = try #require(outcome.proposal)
        // The form shows the first brand; the whole list is kept for
        // working out the food's name (ADR 013).
        #expect(proposal == ProductProposal(
            name: "Nutella", brand: "Nutella",
            size: PackageSize(baseUnit: "g", sizePerUnit: 400),
            printedQuantity: "400 g e",
            brands: ["Nutella", "Ferrero"]))
        #expect(outcome.payload == Recorded.nutella, "the body, verbatim")
    }

    /// Open Food Facts' own number is 510.29141625 g — 18 oz converted. The box
    /// says 510 g. The label is the source and the number is a computation, so
    /// the label wins.
    @Test("Cheerios: the size comes from the label, not the computed number")
    func cheerios() async throws {
        let outcome = await replaying(body: Recorded.cheerios).lookUp("0016000275287")
        let proposal = try #require(outcome.proposal)
        #expect(proposal.size == PackageSize(baseUnit: "g", sizePerUnit: 510))
        #expect(proposal.printedQuantity == "18 oz (510 g)")
        #expect(proposal.name == "Cheerios")
        #expect(proposal.brand == "Cheerios")
    }
}

@Suite("Open Food Facts — an answer, or no answer")
struct OpenFoodFactsOutcomeTests {

    /// Not found is an answer about the barcode. It keeps its payload, because
    /// what the server said is still worth having on the raw capture.
    @Test("a product Open Food Facts does not have is not found",
          arguments: [200, 404])
    func notFound(status: Int) async {
        let outcome = await replaying(status: status, body: Recorded.notFound).lookUp("00000000")
        #expect(outcome.isNotFound)
        #expect(outcome.payload == Recorded.notFound)
    }

    @Test("a 404 or 400 is not found, whatever the body says",
          arguments: [404, 400])
    func notFoundByStatus(status: Int) async {
        let outcome = await replaying(status: status, body: "Not Found").lookUp("3017620422003")
        #expect(outcome.isNotFound)
    }

    /// Trouble on the server says nothing about the product. Reporting it as
    /// "not found" would mark a real product unresolvable over one bad minute.
    @Test("server trouble is no answer, and says which kind", arguments: [
        (status: 500, reason: "server error 500"),
        (status: 503, reason: "server error 503"),
        (status: 429, reason: "rate limited"),
    ])
    func serverTrouble(status: Int, reason: String) async {
        let outcome = await replaying(status: status, body: Recorded.nutella).lookUp("3017620422003")
        #expect(outcome.unreachableReason == reason)
    }

    @Test("a network that is not there is no answer, in words a person reads", arguments: [
        (code: URLError.Code.timedOut, reason: "timed out"),
        (code: .notConnectedToInternet, reason: "offline"),
        (code: .networkConnectionLost, reason: "connection lost"),
    ])
    func networkDown(code: URLError.Code, reason: String) async {
        let outcome = await failing(with: URLError(code)).lookUp("3017620422003")
        #expect(outcome.unreachableReason == reason)
    }

    @Test("an error that is not a network error is still no answer")
    func anyError() async {
        struct Unexpected: Error {}
        let outcome = await failing(with: Unexpected()).lookUp("3017620422003")
        #expect(outcome.unreachableReason == "network error")
    }

    /// A café's Wi-Fi login page also arrives as a 200. Treating it as "not
    /// found" would close the lookup on a product the server was never asked
    /// about.
    @Test("a 200 that is not Open Food Facts talking is no answer")
    func captivePortal() async {
        let outcome = await replaying(body: "<html><body>Sign in to Café Wi-Fi</body></html>")
            .lookUp("3017620422003")
        #expect(outcome.unreachableReason == "unexpected response")
    }
}

@Suite("Open Food Facts — the payload is always storable")
struct OpenFoodFactsPayloadTests {

    @Test("a JSON body is stored exactly as it arrived, and SQLite accepts it",
          arguments: [Recorded.nutella, Recorded.cheerios, Recorded.notFound])
    func verbatim(body: String) async throws {
        let outcome = await replaying(status: 200, body: body).lookUp("3017620422003")
        let payload = try #require(outcome.payload)
        #expect(payload == body)
        #expect(try sqliteAcceptsJSON(payload))
    }

    /// An HTML error page cannot go into a json_valid column as it stands, and
    /// dropping it would lose the only record of what the server said. Wrapped,
    /// every character survives.
    @Test("a body that is not JSON is wrapped, losing nothing")
    func wrapped() async throws {
        let html = "<html>\n<body>Not \"here\" — try /elsewhere</body>\n</html>"
        let outcome = await replaying(status: 404, body: html).lookUp("3017620422003")
        let payload = try #require(outcome.payload)
        #expect(try sqliteAcceptsJSON(payload))

        let object = try #require(
            try JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any])
        #expect(object["http_status"] as? Int == 404)
        #expect(object["body"] as? String == html)
    }

    @Test("bytes that are not even text still produce a storable payload")
    func notText() async throws {
        let garbage = Data([0x3C, 0xFF, 0xFE, 0x00, 0x3E])
        let outcome = await replaying(status: 404, data: garbage).lookUp("3017620422003")
        let payload = try #require(outcome.payload)
        #expect(try sqliteAcceptsJSON(payload))
    }
}

@Suite("Open Food Facts — the request")
struct OpenFoodFactsRequestTests {

    @Test("asks for six fields, says who is asking, and does not wait long")
    func request() async throws {
        let log = RequestLog()
        _ = await replaying(body: Recorded.nutella, log: log).lookUp("3017620422003")

        let requests = await log.requests
        #expect(requests.count == 1)
        let request = try #require(requests.first)

        #expect(request.url?.absoluteString ==
            "https://world.openfoodfacts.org/api/v2/product/3017620422003" +
            "?fields=code,product_name,brands,quantity,product_quantity,product_quantity_unit")
        #expect(request.httpMethod == "GET")
        #expect(request.value(forHTTPHeaderField: "User-Agent") ==
            "PantryPlanner/1.0 (+https://github.com/yacquah/pantry_recipe_planner)")
        #expect(request.timeoutInterval == 6)
    }
}

@Suite("Open Food Facts — building a proposal from volunteer data")
struct OpenFoodFactsProposalTests {

    /// Wraps a product object in a found response and looks it up.
    private func propose(_ product: String) async throws -> ProductProposal {
        let outcome = await replaying(body: #"{"status":1,"product":\#(product)}"#).lookUp("3017620422003")
        return try #require(outcome.proposal)
    }

    @Test("the brand is the first one listed that is not blank")
    func firstBrand() async throws {
        #expect(try await propose(#"{"brands":"Nutella, Ferrero"}"#).brand == "Nutella")
        #expect(try await propose(#"{"brands":" , Ferrero"}"#).brand == "Ferrero")
        #expect(try await propose(#"{"brands":""}"#).brand == nil)
    }

    @Test("a blank field is unknown, not an empty name")
    func blankIsUnknown() async throws {
        let proposal = try await propose(#"{"product_name":"   ","quantity":"  "}"#)
        #expect(proposal.name == nil)
        #expect(proposal.printedQuantity == nil)
        #expect(try await propose(#"{"product_name":" Nutella "}"#).name == "Nutella")
    }

    @Test("a found product nobody described is found, and knows nothing")
    func emptyProduct() async throws {
        #expect(try await propose("{}") == ProductProposal())
        let outcome = await replaying(body: #"{"status":1}"#).lookUp("3017620422003")
        #expect(outcome.proposal == ProductProposal())
    }

    /// The label is refused, so Open Food Facts' own number is used — and it
    /// arrives as a number on one product and a string on the next.
    @Test("an unreadable label falls back to the structured quantity", arguments: [
        (product: #"{"quantity":"1 jar","product_quantity":400,"product_quantity_unit":"g"}"#,
         size: PackageSize(baseUnit: "g", sizePerUnit: 400)),
        (product: #"{"product_quantity":"400","product_quantity_unit":"g"}"#,
         size: PackageSize(baseUnit: "g", sizePerUnit: 400)),
        (product: #"{"product_quantity":1.5,"product_quantity_unit":"kg"}"#,
         size: PackageSize(baseUnit: "g", sizePerUnit: 1500)),
        (product: #"{"product_quantity":"2","product_quantity_unit":"L"}"#,
         size: PackageSize(baseUnit: "ml", sizePerUnit: 2000)),
        (product: #"{"product_quantity":510.29141625,"product_quantity_unit":"g"}"#,
         size: PackageSize(baseUnit: "g", sizePerUnit: 510)),
    ])
    func structuredFallback(product: String, size: PackageSize) async throws {
        #expect(try await propose(product).size == size)
    }

    @Test("with neither a label nor a usable number, the size is unknown", arguments: [
        #"{"quantity":"12 count"}"#,
        #"{"product_quantity":12,"product_quantity_unit":"pcs"}"#,
        #"{"product_quantity":0,"product_quantity_unit":"g"}"#,
        #"{"product_quantity":"lots","product_quantity_unit":"g"}"#,
    ])
    func noSize(product: String) async throws {
        #expect(try await propose(product).size == nil)
    }

    @Test("the printed quantity is kept even when it cannot be read")
    func printedKept() async throws {
        let proposal = try await propose(#"{"quantity":"12 count"}"#)
        #expect(proposal.printedQuantity == "12 count", "so the person still sees what the label said")
    }
}
