-- Target query 2: "What can I cook tonight without a store run?"
--
-- Four-state answer per ADR 004 — never a confident yes or no across an
-- approximate bridge. A false "no" quietly kills the feature: you cook
-- something else and the food rots anyway.

.mode column
.headers on

WITH on_hand AS (
  -- Quantity is derived, never stored (ADR 003) — and derived through
  -- v_lot_balance rather than by summing here, so that a recount is honoured.
  -- ADR 005 makes an ADJUSTMENT a checkpoint that supersedes earlier events;
  -- a caller doing its own SUM cannot know that and would answer with history
  -- the user has already corrected.
  SELECT product_id,
         SUM(balance)        AS qty,
         SUM(unknown_events) AS unknown_events
  FROM v_lot_balance
  GROUP BY product_id
),
source AS (
  -- A recipe line asks for an INGREDIENT, and every product of it counts —
  -- every brand on the shelf (ADR 013). One row per (line, product), each
  -- worth an amount in the recipe's unit, and graded by how well it is known.
  -- A line whose ingredient has no stocked product still yields one row,
  -- graded NONE: "not in your pantry" has to be said, not dropped.
  SELECT
    r.name      AS recipe,
    i.name      AS ingredient,
    ri.qty      AS need_qty,
    ri.unit     AS need_unit,
    p.base_unit,
    w.source    AS bridge_source,
    CASE
      WHEN oh.product_id IS NULL                       THEN 'NONE'
      -- An unknown "ate some" makes the total an upper bound, not a floor:
      -- this product's number is poisoned, but never another brand's.
      WHEN oh.qty IS NULL OR oh.unknown_events > 0     THEN 'UNKNOWN'
      WHEN p.base_unit IS NULL                         THEN 'UNKNOWN'
      WHEN ri.unit = p.base_unit                       THEN 'EXACT'
      -- No bridge exists (ADR 004 tier 5).
      WHEN w.grams_each IS NULL                        THEN 'UNKNOWN'
      -- Whether a bridged amount may be stated confidently depends on WHERE
      -- the number came from, not on how comfortable the margin looks.
      WHEN ri.unit = 'g' AND p.base_unit = 'count'
           AND w.source IN ('measured','printed')      THEN 'EXACT'
      WHEN ri.unit = 'g' AND p.base_unit = 'count'     THEN 'APPROX'
      -- Dividing grams into pieces is always approximate.
      WHEN ri.unit = 'count' AND p.base_unit = 'g'     THEN 'APPROX'
      ELSE 'UNKNOWN'
    END AS grade,
    CASE
      WHEN ri.unit = p.base_unit                       THEN oh.qty
      WHEN ri.unit = 'g' AND p.base_unit = 'count'     THEN oh.qty * w.grams_each
      WHEN ri.unit = 'count' AND p.base_unit = 'g'     THEN oh.qty / w.grams_each
    END AS amount,
    CASE
      WHEN oh.qty IS NULL OR oh.unknown_events > 0     THEN 'quantity unknown'
      WHEN p.base_unit IS NULL                         THEN 'no base unit recorded'
      WHEN w.grams_each IS NULL
        THEN 'needs ' || ri.unit || ', stored as ' || p.base_unit || ', no piece weight'
      ELSE 'cannot convert ' || p.base_unit || ' to ' || ri.unit
    END AS why
  FROM recipe_ingredient ri
  JOIN recipe     r ON r.id = ri.recipe_id
  JOIN ingredient i ON i.id = ri.ingredient_id
  LEFT JOIN product p        ON p.ingredient_id = ri.ingredient_id
  LEFT JOIN on_hand oh       ON oh.product_id = p.id
  LEFT JOIN v_piece_weight w ON w.product_id = p.id
  -- A deleted recipe is kept for the history's sake, never matched (ADR 014).
  WHERE r.archived_at IS NULL
),
judged AS (
  -- Matcher.judgeAcross, in SQL. Known stock that covers the need is a yes
  -- even beside an unknown brand; exact plus approximate is a probably;
  -- otherwise any unknown is can't tell; otherwise short — firmly so only
  -- when every source was exact.
  SELECT
    recipe,
    ingredient,
    CASE
      WHEN SUM(grade <> 'NONE') = 0                                  THEN 'CANNOT_TELL'
      WHEN TOTAL(CASE WHEN grade = 'EXACT' THEN amount END) >= need_qty THEN 'HAVE'
      WHEN SUM(grade = 'APPROX') > 0
           AND TOTAL(CASE WHEN grade IN ('EXACT','APPROX') THEN amount END) >= need_qty
                                                                     THEN 'PROBABLY'
      WHEN SUM(grade = 'UNKNOWN') > 0                                THEN 'CANNOT_TELL'
      WHEN SUM(grade = 'APPROX') > 0                                 THEN 'PROBABLY_SHORT'
      ELSE 'SHORT'
    END AS verdict,
    CASE
      WHEN SUM(grade <> 'NONE') = 0 THEN 'not in your pantry'
      ELSE MAX(CASE WHEN grade = 'UNKNOWN' THEN why END)
    END AS why,
    MAX(bridge_source) AS bridge_source
  FROM source
  GROUP BY recipe, ingredient, need_qty, need_unit
)
SELECT
  recipe,
  CASE
    WHEN SUM(verdict = 'SHORT') > 0                        THEN 'NO'
    WHEN SUM(verdict = 'CANNOT_TELL') > 0                  THEN 'CANNOT TELL'
    WHEN SUM(verdict IN ('PROBABLY','PROBABLY_SHORT')) > 0 THEN 'PROBABLY - CHECK'
    ELSE 'YES'
  END AS answer,
  -- Never just a verdict: name the ingredient that decided it, and why.
  COALESCE(
    MAX(CASE WHEN verdict = 'SHORT' THEN ingredient || ' (short)' END),
    MAX(CASE WHEN verdict = 'CANNOT_TELL' THEN ingredient || ' (' || why || ')' END),
    MAX(CASE WHEN verdict LIKE 'PROBABLY%' THEN
      ingredient || ' (via ' || bridge_source || ' piece weight)' END),
    'all ingredients confirmed') AS decided_by,
  COUNT(*)                     AS ingredients,
  SUM(verdict = 'CANNOT_TELL') AS excluded
FROM judged
GROUP BY recipe
ORDER BY
  CASE WHEN SUM(verdict = 'SHORT') > 0       THEN 3
       WHEN SUM(verdict = 'CANNOT_TELL') > 0 THEN 2
       ELSE 1 END,
  recipe;
