# 013. Ingredients are a thing of their own

**Status:** accepted
**Date:** 2026-12-10

Partly supersedes ADR 006: its note that recipes "reference the author's own
products directly". Substitution stays cut. Builds on ADR 004 (no confident
answer from missing data) and ADR 011 (a link is a fact, corrected in place).

## Context

Recipes were about to become something you write in the app, and a recipe
line pointed at one **product**: one name, one brand. In a hand-entered
pantry that was fine. With barcode scanning it is not, because brands change
from one shop to the next. When the Tilda basmati runs out and a Tesco bag
goes on the shelf, a recipe asking for "the Tilda product" says *Not enough*
with rice in the cupboard. That is the false no ADR 004 exists to prevent:
you cook something else, and the food goes off anyway.

So the question is what a recipe line should point at, so that every bag of
the same food counts, whatever its brand.

## Options considered

### Option A: Keep the exact product
What the schema did. Rejected for the reason above: the brand changes, the
recipe goes blind, and fixing it means editing every recipe after every shop.

### Option B: Match on the name, at query time
The first draft of the plan: "same food" means `lower(trim(name))` is equal,
worked out by a join whenever the matcher runs. Rejected after review, for
four reasons:
- **Too strict:** "Basmati rice", "Rice, basmati" and "Jalapeño" vs
  "jalapeno" are one food but different strings.
- **Too loose:** "Milk" the dairy and "Milk" the oat drink share a string
  and aren't the same food.
- **Renaming has side effects:** fixing a typo on an item would silently join
  it to, or drop it from, a recipe.
- **"The same food" is derived, not stored:** no row anyone can see or
  correct says what counts as what, and an index can't serve the join.

### Option C: An `ingredient` table (chosen)
The food becomes a row. Every product belongs to exactly one ingredient
(`product.ingredient_id`), and recipe lines point at ingredients. "The same
food" is a link you can see on the item and change. Renaming a product
changes nothing else.

### Option D: Substitution groups
Is jasmine an acceptable basmati? That is a different question: two foods
that can stand in for each other, not one food from two brands. It is still
cut, for ADR 006's reasons. Jasmine and basmati are two ingredients.

## Decision

**Schema (migration 007).**
- `ingredient(id, name, name_key UNIQUE, default_unit, created_at)`.
- `product.ingredient_id` is required. `ALTER TABLE` can't add NOT NULL to a
  table that has rows, so triggers refuse a NULL instead.
- `recipe_ingredient` is keyed `(recipe_id, ingredient_id)`, so the same
  food can't appear twice in one recipe.
- The existing data is backfilled one food per cleaned name. Lines of one
  recipe that now name one food are summed if they share a unit; otherwise
  the earliest line is kept.

**Names are compared by a key, `NameKey.normalize`.** It applies Unicode
NFKC, then case and accent folding with no locale, so a Turkish-region phone
doesn't fold "I" differently. It then trims and collapses spaces.
- **No plural stripping.** "Tomatoes" → "tomato" looks harmless until
  "hummus" becomes "hummu". The picker's search matches either way round
  instead, so typing "tomatoes" still finds "Tomato".
- **The key is stored, never computed by the schema.** The app registers
  `name_key()` as a SQL function so the migration can backfill, but no
  table, index, trigger or view calls it: a file that needs an app-only
  function can't be opened by the sqlite3 shell, DB Browser or a backup
  tool. A test checks `sqlite_master` for it.
- **The rules are versioned** (`NameKey.version`), with a golden test.
  Changing them, deliberately or through an iOS update to Foundation's
  folding, means a migration that re-keys every row.

**A product name is cleaned into a food name** (`IngredientName.clean`)
before it is keyed:
- **Trailing pack sizes come off**: "1kg", "4 x 400g", "x4". Only text the
  label parser accepts as a size counts, so "Heinz 57" keeps its 57.
- **A leading brand comes off.** Every brand Open Food Facts lists is tried,
  longest first.
- **A name that is only its brand keeps it**: "Nutella" by Nutella.

**"Counts as" fills in only what is certain.** When a product is added, the
form suggests an ingredient:
- **Whole match:** the whole cleaned name is a food you have. It's filled
  in. "Tesco Basmati Rice 1kg" (Tesco) → Basmati rice.
- **Partial match:** only the end of the name is a food you have. It's
  offered as a chip to tap, and **never applied by itself**. The default is
  a new food.
- **No match:** a new food, named after the cleaned name.

A wrong link is worse than no link, because cooking would take from the
wrong pack. The end-of-name rule fails exactly on the foods people buy:

| Scanned name | The end matches | But it is |
| --- | --- | --- |
| Coconut Milk | Milk | Coconut milk |
| Peanut Butter | Butter | Peanut butter |
| Sweet Potato | Potato | Sweet potato |
| Almond Milk | Milk | Almond milk |
| Garlic Bread | Bread | Garlic bread |

**Buying a known product again keeps its link.** Changing what a product
counts as is the item page's job, where it's deliberate (ADR 011).

**ADR 004's rules, across brands.**
- Stock known exactly that covers the need is a yes, even when another
  brand's amount is unknown.
- Exact plus approximate stock that covers it is a probably.
- Otherwise, anything unknown or unconvertible makes it can't tell. Millilitres
  against grams with no density is in this group: a density isn't a piece
  weight.
- Otherwise it's not enough, and a firm no still needs every source to be
  exact.
- A source is a product, not a lot. An unknown "ate some" makes a lot's
  number an upper bound, so one unknown poisons that product's total, but
  never another brand's. The cook plan draws first-expiring-first across
  every brand, and passes over a product it can't vouch for, by the same
  rule, so a recipe the matcher calls cookable can always be planned.
- **No product at all is can't tell, "not in your pantry".** Nothing recorded
  isn't the same as none in the kitchen.

**Ingredient rows are never deleted.** The picker lists only the foods
something still uses, so a typo you replace drops off the list without any
clean-up code. Typing the typo again finds the old row by its key; it never
makes a duplicate.

**Rename, but not merge.** An ingredient can be renamed everywhere at once,
which is how "Pure Basmati Rice" becomes "Basmati rice". A rename to a name
another ingredient already has is refused. Merging two ingredients is
deferred: for now, re-link the products, and the old one drops off the
picker.

## Consequences

- Easy:
  - a second brand of a food links by itself when its name is the same food;
  - recipes see every bag;
  - renaming an item is safe again;
  - recipe search and suggestions (the AI layer Yaw wants eventually) get a
    clean list of foods to work from.
- Harder:
  - names from barcode lookups are often marketing names, so the first scan
    of a food may need its ingredient renamed once ("Pure Basmati Rice" →
    "Basmati rice") before later brands match it whole;
  - every path that creates a product has to choose an ingredient. The
    triggers make forgetting fail loudly in tests.
- Accepted: names are matched exactly after cleaning. "Basmati rice" and
  "Rice, basmati" stay two foods until someone re-links one. Guessing would
  be the same mistake as the end-of-name rule.
- Revisit if:
  - re-linking by hand turns out to be common, which argues for merge;
  - the partial-match chip is tapped almost every time, which argues for
    a smarter match rather than a looser one.
