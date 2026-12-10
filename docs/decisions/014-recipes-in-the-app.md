# 014. Recipes are written in the app

**Status:** accepted
**Date:** 2026-12-10

Builds on ADR 006 (recipes are hand-entered and local), ADR 013 (a recipe
line asks for an ingredient), ADR 003 (a recipe amount is a default, never a
silent decrement) and ADR 004 (no confident answer from missing data).

## Context

Until now the only recipes were the four in the sample import, and nothing
could write another. Yaw started his pantry fresh, so his Recipes tab was
empty. ADR 006 had already predicted it: "hand-entering recipes is real work,
and it is the most likely place for v1 to stall."

This record covers four things:
- what a recipe holds;
- what deleting one means;
- how cooking for a different number of people works;
- the order the tab shows recipes in.

## Decision

### What a recipe holds
- **Name:** 1–80 characters. One *active* recipe per name, compared by
  `NameKey` like ingredients.
- **Servings:** 1–99, required, because scaling divides by it.
- **Ingredient lines:** one per food, each with an amount above zero and a
  unit: g, ml or count.
- **Notes:** optional, up to 5,000 characters. The method, and the staples
  nobody tracks (salt, oil, spices). The matcher never reads them.

Every rule is said in plain words by `RecipeDraft.problems` (Save stays off
with one line saying why), enforced again by `Recipes`, and once more by the
database: CHECK constraints, a partial unique index on active names, and the
`(recipe_id, ingredient_id)` key. Each write is one transaction, including
any food typed for the first time.

### Deleting hides the recipe
`archived_at` is set. The recipe is never listed or matched again, and its
name is free at once.

Options weighed:
- **(A) Erase a never-cooked recipe, hide a cooked one.** Rejected: one
  button with two behaviours, and the person can't tell which happened.
- **(B) Writing a new recipe with a deleted one's name brings the old one
  back.** Rejected: it's unclear whether the new one would inherit the old
  lines and notes, and either answer surprises someone.
- **(C) Always hide (chosen).** Simple and safe, and the ledger keeps its
  names.

**Accepted:** after a delete and a reuse of the name, the history can show
two different recipes with the same name. A "Recently deleted" screen is
deferred; nothing is lost by waiting, because the rows are kept.

### History is not snapshotted
Each COOK event already stores exactly what it took from each pack. Only the
recipe's *name* is looked up live, and a rename showing in old cooks is what
you want after fixing a typo. Editing a recipe changes what happens next,
never what happened.

### Units: g, ml and count only
Recipes are often written in cups and tablespoons. The conversion to ml is
exact, but the foods measured by the cup, like rice and flour, are stored in
grams, so they would mostly show *can't tell* until the app knows each
food's density. Cups wait for a density table, after TestFlight. "1 can" already
works as a count.

### Cooking for more or fewer
- **Servings scale every line,** by cooking-for ÷ recipe servings.
- **Amounts round half up, to whole units, and never below 1**, in grams and
  millilitres as well as counts:
  - a third of 1,000 g records 333 g;
  - 1.5 eggs records 2;
  - 0.4 g of saffron records 1 g, because a recipe that asks for a little
    still takes something.

  The cook sheet shows exactly what the ledger will get.
- **"Went by the recipe"** records those amounts as derived. **"Used
  different amounts"** makes each one editable:
  - a number that differs from the suggestion is recorded as measured;
  - **0 means "left it out"**: nothing is drawn and nothing is short.
- **The sheet never edits a plan by hand.** Every change asks the engine for
  a new plan, so what's shown is always a plan the engine made.
- **Cooking re-checks every pack inside its own write.** If something was
  eaten or recounted after the plan was made, nothing is recorded and the
  sheet says so (`stockChanged`).
- **Typed amounts are read in the phone's region**, so "1,5" is 1.5 in
  France. The old sheet's `Double(_:)` silently ignored it.

### Food due soon goes first
The tab's order:
1. Recipes you **can cook** (yes or probably) that would use food due within
   the Use soon card's window, soonest first.
2. Everything else by verdict, as before.

The window is the card's own three days, so the two always agree.

Options weighed:
- **Verdict first, due food within each verdict.** Rejected: a probably
  recipe that uses up the spinach could sit below several sure things that
  save nothing.
- **Due food first across every verdict.** Rejected: the top of the list
  promises that you can cook it, and a *can't tell* or *not enough* recipe
  breaks that.

**A date that has passed is suggested only if the label called it a
best-before or sell-by:** a quality date. Food past a use-by date, or past an
estimated date nobody read off a label, is never put forward as something to
cook. That is a safety call the app can't make.

The tile marks it with an orange "Use soon" badge and a line such as "Spinach
· tomorrow" or "Tomato paste +1 · 3 days".

### The table rebuild
Migration 008 rebuilds `recipe` to add the name key, the constraints and
`archived_at`. Two tables point at it, one with `ON DELETE CASCADE`, so the
rebuild runs with foreign keys off. Why, and how that's made safe, is in ADR
009's second addendum.

## Consequences

- Easy:
  - recipes can be written, fixed and removed on the phone;
  - the cook sheet answers "how much do I use for three?" before cooking,
    and records what was really used after.
- Harder:
  - the rounding rule is a rule, and someone will one day expect 333.33 g;
  - a recipe left with nothing due soon keeps its old place, so the order of
    the tab now changes with the calendar.
- Revisit if:
  - recipes are routinely written in cups (that argues for densities);
  - a fixed three-day window is wrong for most foods. Notifications already
    use a per-food lead time, `Alerts.leadTimeDays`, and moving the card and
    the tiles to it together is the obvious next step.
