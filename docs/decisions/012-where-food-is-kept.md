# 012. Where food is kept is asked, with a recommendation

**Status:** accepted
**Date:** 2026-12-01

Supersedes the storage-location cut in ADR 006, and only that cut. Builds on
ADR 001 (frozen changes the shelf life) and ADR 011 (correcting a fact is not
an event).

## Context

ADR 006 cut storage locations from v1: "no fridge/freezer/pantry browsing, no
per-location views". It kept `frozen` as a state, because shelf life depends
on it, and called the location "merely organisation".

The redesign changes that. Yaw wants to open the pantry and look at the
fridge, the freezer or the cupboard, the way the kitchen is actually laid
out. The signed-off wireframes put Fridge, Freezer and Cupboard chips above
the whole pantry, and the item page says where each thing is. A list of
eleven items can do without that. A real kitchen of sixty cannot, because
"what's in the fridge" is the question people ask while standing at it.

What has to be decided is where the place comes from, and what happens where
it overlaps with `frozen`.

## Options considered

### Option A — Infer the place, never store it
Work it out at read time from what is already known: frozen means freezer,
perishable means fridge, and so on. Nothing to ask, nothing to store.

Rejected because the inference is often wrong, and there would be no way to
say so. Plenty of people keep sealed jars, eggs, bread or ketchup in the
fridge, and a pantry screen that files them in the cupboard is telling them
something false about their own kitchen.

### Option B — Infer the place, allow an override
The same inference, plus a stored override for the cases where it is wrong.
This was Yaw's first choice.

Rejected after looking at it on the form. Every item gets a place that nobody
chose, and the wrong ones are only found by browsing to the wrong shelf. It
also means two sources of truth for one fact, with the inference silently
changing an item's place whenever its class changes.

### Option C — Ask when an item is added, with a recommendation preselected (chosen)
The add form asks where it is going, with the rule's answer already selected,
so the common case costs no taps and the uncommon one costs one. The answer
is stored as a fact on the lot. Yaw chose this over B.

## Decision

**Every lot records where it is kept: `fridge`, `freezer` or `cupboard`.** It
is asked when the item is added, with a recommendation already selected, and
can be changed later from the item's page. Moving a lot is a correction (ADR
011): no event is written, because no food came or went.

**The recommendation** is a pure function, `LocationRecommendation.recommended`:

| What is known | Recommended |
|---|---|
| Frozen | Freezer |
| Perishable | Fridge |
| Keeps until opened, and opened | Fridge |
| Doesn't really expire, or keeps until opened and still sealed | Cupboard |
| How it keeps is not known ("Not sure yet") | Cupboard, **flagged as a fallback** |

The fallback flag exists so the form can say "Set Keeps for a better
suggestion" instead of presenting a guess with the same confidence as a
reason. Unknown is still never passed off as known.

**The freezer and `frozen` are one fact.** Freezing changes how long food
keeps (ADR 001), so a lot that says "freezer" while its date is worked out
from the fridge's shelf life would carry the wrong date. They are therefore
never written apart:

- Choosing the freezer, at capture or later, marks the lot frozen. Choosing
  anywhere else marks it not frozen.
- "I froze it" moves the lot, or the part split off, to the freezer.
- Undoing "frozen" moves the lot to wherever the rule recommends now, because
  where it was before it was frozen was never recorded.
- Thawing is still not a state (ADR 011). Food taken out of the freezer is
  simply not frozen again, and dated from its unfrozen shelf life.

**Splits** (ADR 007) put the new lot where the rest of the lot is, with two
exceptions: a part that was frozen goes in the freezer, and an opened part of
a product that keeps until opened goes in the fridge. Opening a whole lot
leaves it where the person put it, since they chose that place and have not
said it changed.

**Food already in the kitchen** is given the recommendation by migration 006,
and the starter pantry is given it on import, because the notebook it came
from never recorded places. Both are suggestions recorded as places, and
both can be changed from the item page.

## Consequences

- Easy: the pantry can be browsed by place, and the filter chips can count
  what is in each one without guessing.
- Easy: `frozen` can no longer drift away from the place. One test per path
  checks that it does not.
- Harder: the add form has one more question. The recommendation is what
  keeps it to zero taps for most items, so if it is often wrong, the cost is
  real. Watch for it.
- Harder: a lot is one place, the same way it is one open state (ADR 007).
  "Two of the ten cans are in the fridge" would need a split, and moving part
  of a lot is not offered.
- New work: `lot.stored_in`, nullable only because SQLite cannot add a NOT
  NULL column without a constant default. Every write path in this build sets
  it, so a NULL means a lot written before migration 006, read as "not
  recorded", never as the cupboard. The canonical MySQL schema in `schema/`
  does not carry it yet; it changes with phase 2 (ADR 009).
- The rule exists twice: live in Swift, and as a snapshot in migration 006's
  backfill, because a migration must not depend on code that can change
  later (ADR 009). Changing the rule changes new recommendations only.
- An existing lot whose frozen state was never recorded (the Lipton box) is
  in the cupboard with `is_frozen` still unknown. The backfill fills in the
  place and invents nothing else. Choosing a place for it records the frozen
  state too.
- Revisit if: the recommendation turns out to be overridden often enough that
  asking costs more than it saves; if a kitchen needs more than three places
  (a second freezer, a cellar); or if thawing becomes a state, at which point
  leaving the freezer should mean thawed rather than not frozen.
