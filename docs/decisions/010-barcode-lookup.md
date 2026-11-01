# 010. Barcode lookup: Open Food Facts proposes, the person decides

**Status:** accepted
**Date:** 2026-10-31

Builds on ADR 005, which allowed exactly one thing in v1 to need a network,
and ADR 002, whose provisional identity is what a failed lookup falls back on.
It supersedes neither.

## Context

Spec §2 makes capture barcode-first, and the schema has been ready for it since
migration 001: `product_barcode`, `raw_capture.barcode`, and a `lookup_status`
built to resolve on reconnect. Nothing could fill them. Writing the thing that
does turned up three problems, and the first two are on a single box of
cereal.

**A barcode has several correct spellings.** The Cheerios box prints the
12-digit UPC-A `016000275287` under its bars. iOS reads the same bars as
EAN-13 and reports `0016000275287`. A small can carries an 8-digit UPC-E with
the zeros squeezed out, and a shipping case a 14-digit GTIN. Compared as
strings, the second scan of the same cereal is a stranger.

**The label and the database disagree about the size.** The same box says
"18 oz (510 g)". Open Food Facts' structured quantity for it is
510.29141625 g — eighteen ounces, converted by somebody. The box says 510, and
the box is the source.

**The answer comes from strangers, over whatever signal a kitchen has.** Any
lookup service is someone else's data. It can be wrong, it can be blank, and
it can fail to answer at all — including by a café's Wi-Fi login page
arriving as an HTTP 200 full of HTML, which looks like success to anything
that only checks the status code.

So this record settles which service answers, what a barcode's identity is,
and what an answer is allowed to do.

## Options considered

### Option A — Open Food Facts (chosen)
Free, open data (ODbL), no API key and no account. Coverage of packaged food
is decent in Europe and the US: both test products are real entries, looked up
live. The cost is that it is crowd-sourced. Names, brands and quantities are
whatever a volunteer typed — sometimes wrong, sometimes empty, sometimes a
number where text was expected. That cost is real, and it is the reason the
review form exists.

### Option B — A keyed commercial UPC API
Broader US coverage, more consistent fields. Rejected because every one of
them needs a key, and a key has to be kept secret by something. Shipped in the
app, it is extractable from the binary by anyone who wants it; kept out of the
app, it needs a server to hold it and make the call, which ADR 008 decided v1
does not have. Quotas and per-call pricing come on top, for an app whose call
volume is one person's groceries.

### Option C — No lookup at all
Manual entry only, or a barcode used purely as a local key so repeat purchases
are recognised. No network, no third party, nothing to go wrong. Rejected
because it wastes spec §2's barcode-first intent: the first scan of every
product would still be typed in full, and that is most of the typing
barcode-first was meant to save.

## Decision

**Open Food Facts, asked for six fields, with no key.** The request names the
normalised code and asks only for `code`, `product_name`, `brands`,
`quantity`, `product_quantity` and `product_quantity_unit` — a full product
runs to tens of kilobytes, and one bar of signal should not have to carry
them. It gives up after six seconds, because somebody is waiting and past that
the useful answer is "type it in". Open Food Facts asks every client to
identify itself with a User-Agent ending in a contact email; this one ends in
the public repository's URL instead, which identifies the app as well and keeps
a personal address out of the repository and out of every request.

**Identity is the GTIN-13.** `Barcode.normalize` checks the GS1 check digit,
expands UPC-E to the UPC-A it abbreviates, pads UPC-A to thirteen digits, and
drops a zero packaging indicator from a GTIN-14. EAN-8 stays eight digits,
because it is a genuinely short number rather than a compressed long one. The
two share a length, and only the scanner knows which pattern of bars it
decoded, so an eight-digit number typed by hand is read as EAN-8. The result
is the key `product_barcode` is filed under. A code whose check digit fails is
refused before it is looked up or stored: a rejected scan costs one more try,
an accepted misread costs a row that points at nothing, forever.

**The scan itself is kept as scanned.** `raw_capture.barcode` holds the string
the camera or the person produced, untouched, under the raw layer's
append-only trigger. The key and the scan never compete — one is evidence, the
other is an index built from it.

**A barcode outranks a typed name.** A key that is already known reuses the
product it points at, however the name was typed today; the new wording is
kept in `raw_capture.verbatim` and the product's name is left alone. Only an
unknown key falls back to the name-and-brand match, and the key is then linked
to whichever product was found or created, in the same transaction as the
capture.

**The response is evidence, never data.** It is stored as it arrived, under
`$.lookup` in `raw_capture.payload`, which can never be edited afterwards — and
nothing reads it back into a canonical row. What reaches `product` and `lot` is
only what the person accepted on the review form, and the form shows exactly
what will be stored. This is ADR 005's rule made mechanical: a lookup proposes,
it never writes. A body that is not JSON, such as an error page, is wrapped
rather than dropped, because the column takes only JSON and the record of what
the server said is the point of keeping one.

**The size is read off the label.** `PackageSize.parse` turns the printed
quantity into grams or millilitres. When both systems are printed, metric wins,
since it is already in the pantry's units and needs no conversion to drift:
"18 oz (510 g)" is 510 g. Imperial alone is converted and rounded to a whole
unit, because the label never claimed more. A multipack keeps its count beside
the per-unit size, because six cans leave the fridge one at a time. Anything
that cannot be read without guessing is refused: "1,000 g", which is a
kilogram in the US and a gram in Germany; "1 lb 8 oz", which is not one amount
said twice; "12 count", which is not a weight at all. A proposed size that has
to be corrected is worse than none, because it looks finished. Open Food Facts'
own computed figure is used only when the label is missing or refused.

**Three outcomes, because two would lie.** They map directly onto
`lookup_status`:

- **Found** → `resolved`.
- **Not found** → `unresolvable`. The server answered about the code, and
  asking again tomorrow will not change the answer.
- **Unreachable** → `pending`. Offline, timed out, rate-limited, a server
  error, or anything that is not Open Food Facts answering in its own terms —
  the Wi-Fi login page included. Nothing was learned about the product, so
  nothing is concluded about it: the capture saves anyway with whatever the
  person typed, and the scan waits in the queue `ix_raw_pending_lookup` exists
  to serve.

Collapsing the last two would mark a real product unresolvable because of one
bad minute on someone else's server.

**Only the barcode number leaves the device.** No name, no pantry contents, no
account, no device identifier. Open Food Facts sees a code, the app's
User-Agent, and — as with any request — an IP address.

**Resolving what is pending is deferred.** The queue is written to; nothing
drains it yet. Retrying on reconnect and offering what comes back as a
proposed correction, never an overwrite, is the next piece of work and not
part of this one.

## Consequences

- Easy: a product scanned once is recognised by its key with no signal at
  all, and `Capture.knownProduct` fills in the form from what the database
  already holds. The network is only ever asked about strangers.
- Easy: the first scan of a mainstream product arrives with its name, brand
  and size ready to review, which is what spec §2 puts the barcode first for.
- Easy: every proposal is reproducible off the phone. `pantry lookup BARCODE`
  shows the key, what the local database knows, and what Open Food Facts said.
- Harder: coverage is uneven. Store brands, regional products and anything
  sold loose will often be not found, so the review form has to be as good at
  "type it" as it is at "accept".
- Harder: a wrong Open Food Facts entry reaches the form looking
  authoritative. The form is the only defence, and it works only if it is
  read — which is why it shows what will be stored rather than what was found.
- Harder: the dependency is a volunteer project's uptime and goodwill. Rate
  limiting is handled as unreachable, so the cost of an outage is a backlog of
  pending scans, not wrong data.
- Known limit: the six seconds is the request's timeout interval, which
  URLSession measures as time without data, not total time. A connection that
  trickles bytes could keep someone waiting longer.
- New work: draining the pending queue, and the propose-a-correction flow
  ADR 005 already listed for it.
- Revisit if: not found becomes the usual answer for the food actually bought
  — that is the case for Option B, or for a second source behind the first.
- Revisit if: Open Food Facts starts requiring a key or an account, or if the
  app is ever distributed beyond one phone, at which point the data licence's
  terms need reading properly rather than assuming.
- Revisit if: proposals are wrong often enough that saving without reading
  becomes the habit. Then it is the form that is failing, not the source.
