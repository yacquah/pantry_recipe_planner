-- pantry:foreign-keys-off
-- 008. Recipes become something you write, edit and delete (ADR 014).
--
-- Three things the old `recipe` table could not do:
--   * keep a deleted recipe — a cooked recipe's name is in the history
--     (pantry_event.recipe_id), so deleting means hiding: `archived_at`;
--   * let a new recipe reuse a deleted one's name — the old inline
--     UNIQUE(name) covered hidden rows too, so it becomes a unique index on
--     the active rows' normalised names only;
--   * hold notes, and insist on servings — scaling a recipe divides by them.
--
-- SQLite cannot change a constraint in place, so the table is rebuilt:
-- create the new one, copy, drop the old, rename. `recipe` is pointed at by
-- pantry_event and by recipe_ingredient (ON DELETE CASCADE), so this runs
-- with foreign keys OFF — the first line above asks the runner for that.
-- With them on, dropping the old table would cascade into
-- recipe_ingredient and empty it. The runner checks every reference by
-- hand before committing instead (ADR 009, addendum 2).
--
-- name_key() is the app's own function, used here in a statement that runs
-- once; the schema stores the result and never calls it (ADR 013).

CREATE TABLE recipe_new (
  id          INTEGER PRIMARY KEY,
  name        TEXT NOT NULL CHECK (length(trim(name)) BETWEEN 1 AND 80),
  -- NameKey.normalize(name), written by the app.
  name_key    TEXT NOT NULL CHECK (length(name_key) > 0),
  -- How many the amounts feed. Required: the cook sheet scales by it.
  servings    INTEGER NOT NULL CHECK (servings BETWEEN 1 AND 99),
  -- The method, and the staples nobody tracks. Never read by the matcher.
  notes       TEXT NULL CHECK (notes IS NULL OR length(notes) <= 5000),
  -- Set when the recipe is deleted. A deleted recipe stays, because the
  -- ledger names what was cooked; it is simply never shown or matched.
  archived_at TEXT NULL
);

-- In this order, because two long names may collide only once they are cut
-- to 80 characters:
--   1. trim and truncate the name (and never leave it empty),
--   2. key it,
--   3. resolve collisions below.
-- Servings out of range are clamped, and a missing value becomes 1, so
-- scaling always has something to divide by; the edit sheet shows the 1.
INSERT INTO recipe_new (id, name, name_key, servings, notes, archived_at)
SELECT r.id,
       r.cut,
       name_key(r.cut),
       CASE WHEN r.servings IS NULL OR r.servings < 1 THEN 1
            WHEN r.servings > 99 THEN 99
            ELSE r.servings END,
       NULL,
       NULL
  FROM (SELECT id, servings,
               COALESCE(NULLIF(trim(substr(trim(name), 1, 80)), ''), 'Untitled recipe') AS cut
          FROM recipe) r;

-- Two recipes that now share a name: the newest stays, the others are
-- archived rather than deleted, so whatever was cooked from them still has
-- a name in the history.
UPDATE recipe_new
   SET archived_at = datetime('now')
 WHERE id < (SELECT MAX(other.id) FROM recipe_new other
              WHERE other.name_key = recipe_new.name_key);

DROP TABLE recipe;
ALTER TABLE recipe_new RENAME TO recipe;

-- One active recipe per name; hidden ones don't count, so a deleted
-- recipe's name is free to use again.
CREATE UNIQUE INDEX uq_recipe_active_name ON recipe(name_key) WHERE archived_at IS NULL;
