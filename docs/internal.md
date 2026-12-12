# Working notes

The detail that would clutter the README. Current position, what is next, how
the project got here, and the threads still hanging.

Not private — this is a public repo. It is "internal" in the sense of being for
whoever is building the thing, not for someone browsing it.

---

## Where things stand

Design is settled: the spec, fourteen decision records and the schema are done.
The engine is complete. The app is three tabs and can both read and write.

**The loop is closed** — food can be added, be reminded about, be cooked, and
come off the ledger, all from the phone. That was the line between "a well
tested engine with a viewer" and something usable in a kitchen.

**Food goes in by barcode as well as by hand** (ADR 010). A scan is normalised
to one key, looked up on Open Food Facts, and shown on a review form; nothing
from the lookup is stored as fact until it has been accepted there. A scan with
no answer saves anyway as `pending`, and nothing retries it yet — that is the
last v1 item.

**What was saved can be put right** (ADR 011). Every pantry row opens the
item's page. Its Edit sheet corrects the facts — name, brand, how it keeps, a
unit nobody recorded, the label date — and the page records opening or
freezing it, splitting off part of a lot that holds several. Nothing edits the
ledger; a wrong amount is still put right by a recount.

**Recipes count every brand** (ADR 013). An ingredient is a row of its own:
every product belongs to one, and recipe lines ask for ingredients, so the
Tesco bag counts when the Tilda one runs out. Each add form has a "Counts as"
row, which fills itself in only when the whole cleaned-up name is a food you
already have; a partial match ("Coconut Milk" ending in "Milk") is offered
as a chip and never applied by itself. The item's edit sheet re-links, and
the picker renames a food everywhere at once.

**Recipes are written on the phone** (ADR 014). The Recipes tab's + opens an
editor: name, servings, ingredient lines picked or typed as new foods, and
method & notes. Edit and Delete live on each recipe's page; deleting hides,
so the history keeps the name. The cook sheet asks how many it's for,
scales and rounds every amount (whole units, half up, never below one), and
records either the recipe's amounts or what was really used — 0 leaves an
ingredient out — re-checking stock inside the write. Recipes you can cook
that use food due within three days lead the tab, under an orange "Use
soon" badge.

### What the engine answers

| Capability | Where it lives |
|---|---|
| Capture and the raw, never-edited layer (ADR 002) | `pantry capture` |
| Expiry chain, every date carrying its provenance (ADR 001) | `pantry list [--all] [--days N]` |
| Cook-tonight matcher, four-state answers (ADR 004) | `pantry cook --why` |
| Append-only ledger — cook, waste, eat, recount (ADR 003) | `pantry cook`, `waste`, `eat`, `recount` |
| Checkpoint rule: a recount supersedes rather than sums (ADR 005) | `v_lot_balance` |
| Numbered device migrations, carried inside the library (ADR 009) | `pantry migrate` |
| Which lots may interrupt you, when, and in what words (ADR 001, spec §5) | `pantry alerts` |
| What is on hand, how much, how far through it you are | `pantry inventory` |
| Barcode keys, label sizes, and what Open Food Facts proposes (ADR 010) | `pantry lookup BARCODE` |
| Corrections: product facts, label dates, opening and freezing, lot splits (ADR 011) | `Corrections` — the app only; no CLI command yet |
| Ingredients: what a product counts as, every brand of one food together (ADR 013) | `Ingredients`; `pantry capture` links by the suggestion's default |
| Recipes: written, edited, hidden; cooked for any number, with typed amounts (ADR 014) | `Recipes`, `Consumption.planCook(recipeId:servings:overrides:)` — the app only; `pantry cook` plans at the recipe's own servings |

### Three refusals the UI makes

All the same rule, and all easy to undo by accident later:

- A quantity bar renders **nothing** rather than empty when the amount is
  unknown. An empty bar states a measurement nobody has taken.
- An ingredient reads **"have unknown"**, never "have 0" — and one that has
  never been bought reads **"not in your pantry"**, a question in purple,
  never "not enough". Nothing recorded is not none in the kitchen.
- **"Running low" stays empty in a full cupboard** rather than ranking its
  emptiest shelf. Threshold is `Inventory.lowThreshold` (0.35) — a heuristic to
  tune against a real kitchen, like spec §5's lead time, not a derived truth.

---

## What is left

### v1

- [x] **Barcode capture.** Spec §2's barcode-first entry, decided in ADR 010.
      The core reads the code (`Barcode.normalize`), the label
      (`PackageSize.parse`) and Open Food Facts (`OpenFoodFacts.lookUp`), and
      capture links the key to the product in the same transaction. The Add
      tab offers "Scan a barcode" beside "Enter by hand". Scanning opens a
      full-screen camera (VisionKit's data scanner) after an in-app
      explainer and then iOS's own permission prompt; refusing it leaves Open
      Settings or typing the number. Every scan lands on a review form that
      shows exactly what will be stored. A product seen before gets a quick
      review — how many, and the date — with Edit details to expand it. Save
      & scan next keeps the camera open, and a double-scan guard ignores the
      item just saved until it leaves the frame or three seconds pass, then
      asks whether to add another. Typing the number is also how the
      simulator, which has no camera, exercises the flow.
- [x] **Editing an item after it is saved.** Decided in ADR 011: a fact
      recorded wrongly is corrected in place, something that happened is
      appended, and the ledger is never edited. Every pantry row opens an
      item page — Keeps with the date's provenance, this purchase, the
      product's unit and barcodes, and the lot's history in plain words — with
      a Fix button on anything that needs attention. Edit corrects name,
      brand, Keeps, a missing unit and the label date. "I opened it…" and "I
      froze it…" change the whole lot, or for one that holds several (ten
      cans, ten packs), ask how much and split it off with a `TRANSFER` pair
      (ADR 007). Capture also fills in a reused product's missing unit or
      class. An unknown class now needs attention even when a label date
      covers the expiry, because it decides whether anyone is reminded.
- [ ] **Resolving pending lookups.** A scan saved with no answer — offline,
      timed out, a Wi-Fi login page — is `lookup_status = 'pending'`, and
      `ix_raw_pending_lookup` is its queue, but nothing drains it. Retry on
      reconnect, and offer what comes back as a proposed correction rather
      than applying it (ADR 005). The remaining half of ADR 010.

### Wanted, not v1-blocking

- [x] **Liquid Glass.** Built on 2 December from wireframes Yaw picked
      between: light-first, following the phone's setting, accent green, icons
      rather than product photos. Pantry is Today cards over a grid of tiles
      filtered by where food is kept (ADR 012), with a long-press menu where
      the swipes were; Recipes is a banner over a grid of verdicts, each with
      its own page. The shared pieces are in `Pantry/Pantry/DesignSystem/`.
      The tab bar is still a stock `TabView`: iOS 26 gives it the glass.
      The three Today cards and the Recipes banner are deliberately minimal:
      a headline and their items, or an icon and a few words when empty, and
      **no line of what was left out**. That is a card-level exception to
      rule 4, Yaw's call after seeing them on the phone; each screen still
      keeps the rule — on Pantry the purple "need a look" pill under the
      cards counts every item the app couldn't place, and on Recipes "of 4"
      gives the total while every tile wears its own verdict. Don't put the
      exclusion lines back on the cards or the banner.
      Two things learned: `Color.accentColor` as a tint draws glass buttons
      black, so the green is read by name (`Theme.accent`); and the wireframe
      prototypes were real SwiftUI on fake data, rendered in the simulator —
      kept on the unmerged `design/wireframes` branch while it existed.
- [ ] **Recording a lot weighing.** `measured_piece_weight_g` is read by
      `v_piece_weight` as tier 1 of ADR 004's chain and written *only* by the
      starter seed. Nothing in the CLI or the app can record a weighing, so
      spec §4's "weigh the whole lot" step does not exist.
- [x] **Adding recipes in the app.** Two PRs on 10 December. Ingredients
      first (ADR 013), so every brand of a food counts; then the editor,
      Edit and Delete, cooking for more or fewer with "used different
      amounts", and recipes that use food due soon ranked first (ADR 014).
      Migration 008 rebuilds `recipe` with foreign keys switched off — the
      trap that needed is written up in ADR 009's second addendum.
- [ ] **Steppers you can feel.** Found on the phone on 11 December: stepping
      "Cooking for" on the cook sheet changed the number with nothing to mark
      it, and for a moment it wasn't clear anything had moved. Fix every
      stepper at once, so they all behave alike:
      - servings in the recipe editor and the cook sheet;
      - the count rows under "Used different amounts";
      - Add's "How many" and units per pack.

      Each change should be felt and seen:
      - a light tick, `.sensoryFeedback` with `.increase` or `.decrease`;
      - the number rolling over, `.contentTransition(.numericText())`, and on
        the cook sheet the amounts below moving with it.

      Both are already used once (the scanner's detection tap, the remaining
      bar), so this is consistency, not new machinery. The haptic only adds
      to what's on screen. It is never the only sign of a change, because
      haptics can be switched off and VoiceOver users need to hear it.
- [ ] **A shelf-life hint from Open Food Facts.** A new product's Keeps field
      starts at "Not sure yet". Open Food Facts' categories could suggest a
      class — maybe. It would be a hint on the form, under the same
      propose-never-write rule, and it means asking for one more field.
- [ ] **Telling the app what was used, by voice.** "Used 200 g of rice and
      two onions", said at the counter, turned by on-device speech
      recognition into proposed Ate or Cooked entries on a review form. Never
      written silently: like a recipe's amounts, what was heard is a default
      a person confirms, because a misheard number in an append-only ledger
      can only be undone by another entry (ADR 003). Not built.
- [ ] **A command for corrections.** Every other rule can be inspected from
      `pantry`; `Corrections` (ADR 011) can only be driven from the phone.

### Phase 2 (committed, not started)

- [ ] Backend API, raw layer, normalisation service, canonical store —
      triggered by v1 being in daily use (ADR 008).

---

## Tests

Three suites, three different jobs. Logic is checked in the package where it
runs in milliseconds; the simulator is used only for what nothing else can
prove.

| Where | Framework | Covers | Command |
|---|---|---|---|
| `core/Tests/PantryCoreTests/` | Swift Testing | 218 tests, 38 suites — every rule, including barcode keys, label sizes, the lookup, corrections, where food is kept, ingredients across brands, writing and cooking recipes, and migrations 007 and 008 on a populated v6 database | `swift test --package-path core` |
| `Pantry/PantryTests/` | Swift Testing | 162 tests — the store (opening, migrating, every write path, corrections, barcode lookups, moving a lot, linking and renaming ingredients), the double-scan guard, the scan box's geometry, the design system's expiry badge, icons and symbol names, the Pantry shelf's chips, search and sorting, the Today cards' sentences, the Recipes tab's wording, Stored in following Keeps, the "Counts as" row's rules, the recipe editor's rules, and the cook sheet's overrides and wording | `xcodebuild test … -only-testing:PantryTests` |
| `Pantry/PantryUITests/` | XCTest | Tab wiring, the capture sheet, the long-press menu, filtering by place, correcting an item from its page, the Recipes tiles and pages, the Stored in question, "Counts as" following the name, a recipe written, edited and deleted, a cook for three with one amount changed — 16 tests, plus a launch test that runs in four configurations | `xcodebuild test … -only-testing:PantryUITests` |

A full app run is 182 test runs. Run the UI tests with
`-parallel-testing-enabled NO`: on this machine parallel clones have hung, and
the suites import the starter pantry only into an empty one, so their order
matters.

None of these touch the network. The Open Food Facts tests replay responses
recorded byte for byte from the live server — Nutella, Cheerios, and a miss —
through an injected transport. `pantry lookup` is the live check.

Full app run:

```bash
xcodebuild test -project Pantry/Pantry.xcodeproj -scheme Pantry \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro'
```

### Two testability decisions worth not undoing

`PantryStore.init` takes `databaseURL:` and `schedulesNotifications:`. Both
exist purely so tests are writable at all: without the first, every test runs
against the real pantry in Application Support; with notifications on, the
first scheduled alert trips a system permission alert and the test hangs.

### Gotcha: UI tests and the fold

`waitForExistence` is satisfied by an element below the bottom of a list, and
swiping one silently does nothing — which looks exactly like a broken gesture.
Scroll until `isHittable` first. This cost an hour once already.

`isHittable` is not the end of it either. iOS 26's tab bar floats over the
list, so a row half under the bar still counts as hittable, and a swipe aimed
at its middle lands on the bar. The `row(_:in:)` helper scrolls until the row
is entirely above the tab bar; two swipe tests failed on main until it did.

---

## Device and provisioning

- App deployment target **iOS 26.5**. Test iPhone runs **26.5.2**.
- Device builds are signed by a **paid Apple Developer Program** team, set in
  the gitignored `Pantry/Signing.local.xcconfig` as
  `DEVELOPMENT_TEAM = <your team ID>`. `Pantry/Signing.xcconfig` includes it
  and says why. **Do not pick the team in Signing & Capabilities** — Xcode
  writes it straight back into `project.pbxproj`.
- The development profile is valid for **about a year**, so the 7-day
  relaunch limit of free provisioning no longer applies.
- Barcode scanning needs the real device: the simulator has no camera, and
  covers the same flow only through typing the number.
- **The flashlight must be lit through the camera the scanner runs on.**
  VisionKit's scanner has no torch API, and on a multi-lens iPhone it runs on
  the combined back camera (dual-wide on a 15 Plus). Lighting the torch
  through `AVCaptureDevice.default(for: .video)` — the single wide camera —
  interrupts the scanner's session with `videoDeviceInUseByAnotherClient`, and
  the picture freezes until the light goes off. `Torch.scannerCamera()` picks
  the combined camera; see the comment on `Torch` in `ScanFlow.swift`.
- To read an app's own log on the phone: `xcrun devicectl device process
  launch --console --device <id> -e '{"KEY":"value"}' com.yacquah.Pantry`
  streams its stdout to the Mac. That is how the torch fault was found.
- Local notifications need **no** paid membership. Only push (APNs) would.

---

## Open threads

- **Basmati rice is the only item with an unknown quantity.** The bag size was
  never recorded, so it is the sole `CANNOT TELL` in cook-tonight. It needs a
  kitchen scale, not a design decision.
- **The Lipton box has no unit**, which is why it has no quantity. Both surface
  under "Needs attention" rather than being quietly counted as zero. Its unit
  can now be set from its page, once somebody has looked inside.
- **Phase 2's backend language is deliberately open** (ADR 008) and is the
  natural place for TypeScript practice.
- **A repeat scan prefills from the product's latest lot, not that barcode's.**
  `Capture.knownProduct` takes packaging from the most recently acquired lot
  of the product the key points at. A product can collect several barcodes —
  the same honey in two bottle sizes — so scanning the small bottle after
  buying the large one proposes the large one's size. It can be corrected on
  the form, but it is a guess presented as a default — exactly what
  `PackageSize.parse` refuses to do. Fixing it means knowing which barcode a
  lot arrived under: `raw_capture` keeps the code as scanned, so it is
  recoverable, but nothing joins on it yet.

---

## Build log

Eight phases: two weeks of design before any application code, then the
engine, then the client, then the tooling and UI, then barcode capture, then
tuning the scanner in a real kitchen, then putting right what was saved, then
the redesign. Each
entry says what it settled, because the point of the sequence is that nothing
was coded until the ambiguity was gone.

**Design — 10–16 August**

| Milestone | What it settled |
|---|---|
| Inventoried the real pantry by hand | 11 items, `data/seed/` — the dataset everything else is tested against |
| Answered the spec's seven questions | Including the two that turned into ADRs 001 and 004 |
| Wrote nine decision records | Each with its rejected options, so reversals stay cheap |
| Drafted the schema in two dialects | Canonical MySQL and device SQLite, seeded with the real 11 items |
| Proved both target queries in raw SQL | Expiry and cook-tonight answerable before a line of Swift |

**Engine — 20 August**

| Milestone | What it settled |
|---|---|
| `raw_capture` layer added to the device schema | Untrusted data lands raw and is never edited (ADR 008) |
| Weighed the frozen wings | Closed the last missing count/mass bridge |
| Thin vertical slice in Swift | Capture an item, derive its expiry, list it |
| Cook-tonight matcher, plus the check suite | Four-state answers that never overstate confidence |
| Numbered migrations | The device database can now change safely after release |
| The write path and the checkpoint rule | ADR 005 implemented rather than only described; checks 33 → 47 |

**Client — 20–21 August**

| Milestone | What it settled |
|---|---|
| Declared iOS support on the package | So the app links `PantryCore` instead of forking the logic |
| Moved the starter inventory into the library | A sandboxed app cannot read the repository it was built from |
| iOS app and its expiring list | Verified on a clean simulator install, tap-driven |
| Expiry reminders, end to end | The headline v1 feature. Lead time varies by shelf life; four separate reasons to stay silent; checks 47 → 73 |

**Tooling and UI — 31 August**

| Milestone | What it settled |
|---|---|
| Hand-rolled check runner → Swift Testing | The original runner could not tell "did not run" from "passed", and one assertion behind an unreachable branch had been silently skipping. Ported against the old runner, then removed it |
| Three tabs, and writing from the phone | An inventory API the engine never had, `CANNOT TELL` given a design of its own, and the store made testable — its database path was hard-wired to the real pantry |
| Food can leave the ledger from the phone | The loop closed. Until this, capture was the only write path, so quantities only ever rose and "running low" was unreachable by construction |
| First run on a real iPhone | Free provisioning, 7-day install |

**Barcode capture — 31 October**

| Milestone | What it settled |
|---|---|
| Signing team kept out of the repository | Device builds under the paid team, set in a gitignored local file; the 7-day install is gone |
| Shelf life by class moved into migration 005 | An empty kitchen gets estimated expiry and reminders; the rows used to arrive only with the optional starter pantry |
| Barcode keys, label sizes, the Open Food Facts client | One key for every spelling of a code; "18 oz (510 g)" is 510 g; not found and unreachable kept apart, because they mean opposite things |
| A capture carries its barcode | A barcode outranks a typed name for identity; the raw payload names the device that sent it, where every capture used to say `cli`; checks 48 → 108 |
| `pantry lookup` | The newest rule is inspectable from the CLI like every other one |
| Scanning on the phone | Camera, review form, quick review for repeats, a double-scan guard; an offline scan saves as `pending` (ADR 010) |

**The scanner in a real kitchen — 1 December**

| Milestone | What it settled |
|---|---|
| The flashlight froze the camera | Lit through the wrong camera device. Found by logging the scanner's session interruptions on the phone and trying each candidate fix in one sitting: the single wide camera interrupted the scanner every time, the combined camera it runs on never did |
| Codes read only inside a box | A wide, barcode-shaped box with the rest of the picture dimmed, so the jar beside the one you hold is not read. One function draws the box and sets the scanner's reading area, so the two cannot drift apart |

**Editing what was saved — 1 December**

| Milestone | What it settled |
|---|---|
| Corrections in the engine, and ADR 011 | A fact is corrected in place, an event is appended, the ledger is never edited. The unit can be filled in but never changed; a split is a new lot and a `TRANSFER` pair; an unknown class needs attention even with a label date; checks 108 → 132 |
| An item page behind every pantry row | Keeps with provenance, this purchase, the product, the history; Edit for facts, "I opened it…" and "I froze it…" for events, with the ten cans of tomato paste from ADR 007 finally splittable from the phone |

**The redesign — 2 December**

| Milestone | What it settled |
|---|---|
| Wireframes from real SwiftUI | Three directions rendered in the simulator on fake data; Yaw mixed two of them, then saw the mix again before any code. Choosing from pictures of the actual toolkit left nothing to translate |
| Where food is kept, ADR 012 | Migration 006 adds `lot.stored_in` and sorts every existing lot; asked at capture with a recommendation, and the freezer and the frozen state kept as one fact. Reverses ADR 006's cut, because Yaw wanted to browse by place |
| A design system, then three screens at once | Theme, badges, icons and chips first, so the Pantry, Recipes and Add screens could be built on separate branches in parallel and merged without conflicts; 145 app test runs together |

**Ingredients — 10 December**

| Milestone | What it settled |
|---|---|
| Three review rounds before any code | A name-string join became an `ingredient` table (ADR 013); the end-of-name match became "fill in only a whole match"; `name_key()` stayed out of the schema; the recipe-table rebuild moved to its own PR because `defer_foreign_keys` would have let `ON DELETE CASCADE` wipe every recipe line |
| Migration 007, and a backup before every migration | One food per cleaned name, every product linked, recipe lines merged by food; the runner copies the database beside itself first and stops if it can't (ADR 009 addendum). Tested on a populated v6 fixture: balances and cooking history identical before and after; checks 158 → 201 |
| "Counts as" on every add and edit form | Whole match filled in, partial match a chip, the picker searches either way round and renames a food everywhere |

**Recipes in the app — 10 December**

| Milestone | What it settled |
|---|---|
| Migration 008, with foreign keys off | `recipe` rebuilt with a name key, required servings, notes and `archived_at`; the runner gained a mode for rebuilding a table others point at (ADR 009, addendum 2). Rehearsed on a copy of the phone's database: every recipe line and cook identical |
| The engine for writing and cooking | Create, update and delete-as-hide in one transaction each; servings scale and round to whole units; a typed amount is measured and 0 leaves an ingredient out; cooking re-checks stock inside the write; food due soon ranks cookable recipes first (ADR 014); checks 201 → 218 |
| Two screens built in parallel from signed-off wireframes | The editor and recipe page on one branch, the cook sheet on another, each by an agent on its own simulator; merged by replaying commits, with no conflicts because each owned its files. Yaw picked cook sheet A and the "Use soon" badge from rendered options |

---

## What the seed data taught us

- Nested packaging is unavoidable (2 bags × 5 packs; 1 box × 49 pouches).
- Two rice varieties raise substitution before any code exists.
- Honey is recorded in grams but cooked in cups — the density case, live.
- One row ("a Lipton box") has an ambiguous product, no quantity and no unit.
  Every real inventory has rows like this. The schema must represent it.
- **Zero of 11 items have an expiry date.** The headline v1 feature looked like
  it had no data to run on — until ADR 001 separated "not applicable" from
  "unknown". Rice and honey do not need dates; about one item (the wings)
  actually does. The feature was defined too broadly, not starved of data.
