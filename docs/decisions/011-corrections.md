# 011. Correcting a fact is not recording an event

**Status:** accepted
**Date:** 2026-12-01

Builds on ADR 003 (the ledger is never edited), ADR 001 (only a human writes a
label date), ADR 002 (promoting a field from NULL) and ADR 007 (how a lot
splits). It supersedes none of them.

## Context

Until now nothing could change after it was saved. The only correction the app
knew was a recount (ADR 005), and a recount fixes an amount. Everything else
stayed exactly as first typed.

Three items in the real pantry show what that costs:

- **The Lipton box** (seed row 6) has no unit and no class. Somebody who opens
  it and counts twenty tea bags had nowhere to say so. Capturing it again
  created a second lot under the same unit-less product, and the unit typed the
  second time went nowhere.
- **Anything saved with Keeps at "Not sure yet"** and a best-before date. The
  label covers the expiry, so nothing flagged it, but only a perishable class
  or a use-by date may send a reminder (ADR 001). A chicken breast saved that
  way sits in the fridge with its reminder silently off, and there was no way
  to turn it on.
- **Ten cans of tomato paste, one opened** (seed row 5). ADR 007 decided that
  this splits the lot, and asked for an explicit "I opened one" gesture. The
  gesture was never built, so the opened can kept the sealed cans' two years.

A typo in a name belongs here too, and is the case people notice first.

What has to be decided is which of these may change a row in place, which must
go through the ledger, and what may never change at all.

## Options considered

### Option A — Edit anything in place
An edit screen over every column, the ledger included: fix a wrong amount by
changing the number, fix a mistaken waste by deleting the row. Simplest to
build, and what most inventory apps offer.

Rejected because it gives up ADR 003. An edited amount loses the fact that the
first number was wrong, and how wrong estimates run is itself data. A deleted
row leaves the balance silently different from anything any device synced
(ADR 005). The ledger stays useful only while nothing rewrites it.

### Option B — Every correction is an event
Record a correction as an appended row too: a revision table for product facts,
each rename or class change a new version, current values derived by replaying
them. Uniform with the ledger, with a full history of every name a product has
had.

Rejected as over-engineering, for the same reason ADR 003 rejected full event
sourcing. ADR 005 already called identity edits cosmetic and recoverable, and
they are. Nothing derived from a name is stored anywhere else, and what was
typed at capture is kept in `raw_capture.verbatim`, which the schema will not
let anyone edit. A history of every spelling buys nothing a person would ask
for, at the price of a replay on every read.

### Option C — No edits; capture again
Leave every row as it landed and let a person capture the item again correctly.
Nothing new to build.

Rejected because it does not work. A product is shared by every lot of it, so
capturing again cannot rename it or give it a class. And the old lot stays on
the shelf with its amount, double-counting food that exists once.

### Option D — Facts corrected in place, events appended (chosen)

## Decision

**A fact that was recorded wrongly is corrected where it stands. Something that
happened to food is appended to the ledger. Ledger rows are never edited or
deleted.** All of it is in `Corrections`, each change validated before
anything is written and made in one transaction.

**Product facts — name, brand, class — are editable, and the last write wins.**
No history of old values is kept beyond the raw layer's verbatim text. A rename
onto another product's name and brand is refused with that product named,
because two products with one identity would be one food counted twice; the
unique index on `(canonical_name, brand_key)` stays as the backstop. An empty
brand is stored as no brand, since the index already treats them as the same.

The check ignores capitals and surrounding spaces, though the index does not.
The first test on a real phone found why: "indomie instant noodles" had been
renamed in beside "Indomie instant noodles", which the exact index allowed and
no person would read as a different name. A rename onto a name another product
uses **under a different brand, or none**, is allowed — two brands of olive oil
are two products — but the edit screen asks "keep both?" first, naming the
other product, because it is far more often the same food typed twice.

**The unit can be filled in, never changed.** `pantry_event` has no unit
column; a delta is read in whatever unit its product has when it is read. So a
change from grams to millilitres would not convert anything — it would relabel
every amount in the ledger, and 500 g of rice would become 500 ml. Going from
unknown to known relabels nothing with a meaning, because capture refuses an
amount without a unit. Removing a set unit is refused for the same reason as
changing it. Capture follows the same rule: a product it reuses takes a unit or
class it has never had from the new capture, in the same transaction, and
never overwrites one it has. Either way `needs_review` is recomputed from what
the product then knows.

**Label dates stay human-entered** (ADR 001). A lot's date can be set, replaced
or removed, always with its kind, and is checked against SQLite's own calendar
so that 30 February is refused rather than rolled into March. Estimates are
still worked out at read time and never written.

**Opening and freezing are state changes on the lot.** For a whole lot they are
an update in place, with an undo for a mistaken tap; undoing opened sets the
lot sealed, because the person has just said so, rather than back to unknown.
For part of a lot they are ADR 007's split: a new lot copying the purchase,
label and packaging, in the new state, and a pair of `TRANSFER` events moving
the amount across, all in one transaction. A split needs a known balance:
against an unknown total, "one can" and "all of them" cannot be told apart, so
only the whole lot can change. A lot split off has no `CAPTURE` of its own, so
its starting amount for the remaining-fraction bar counts what was transferred
in.

**An unknown class always needs attention**, even when a label date answers the
expiry, because the class decides whether anybody is reminded at all. It is the
last reason checked, so it never hides a more basic gap.

On the phone, the facts are on an edit sheet and the events are actions on the
item's page, so the two kinds of change never share a Save button.

## Consequences

- Easy: every mistake but a wrong unit can be put right from the phone. The
  Lipton box can be completed, a perishable saved as "not sure" can start
  reminding, and an opened can gets its own week.
- Easy: nothing about the ledger changed. Balances, checkpoints and sync still
  rest on rows nobody edits, and a test asserts that no correction touches one.
- Harder: a product edit applies to every lot of that product, on purpose, and
  the screen says so. There is no way to rename just one purchase.
- Harder: a wrongly set unit cannot be fixed in the app. Converting would need
  a pair of compensating adjustments and a density for anything crossing mass
  and volume. The way out today is a new product.
- Lots that split are never merged back. Undoing "opened" on a split-off lot
  leaves two sealed lots of the same purchase, which is harmless but untidy.
- `TRANSFER` is now written, so ADR 007's warning becomes live: any future
  waste or usage report must exclude it, or every split counts twice.
- Not built: thawing as a state (the shelf-life tables have no row for it),
  correcting a purchase date, merging lots, and a CLI command for corrections,
  which makes this the one rule in the engine not inspectable from `pantry`.
- Revisit if: wrong units turn out to happen in practice, which is the case for
  a converting unit change; if multi-device use arrives and last-write-wins
  starts losing product edits (ADR 005 would then need a timestamp per fact);
  or if splits leave enough small lots behind to need merging.
