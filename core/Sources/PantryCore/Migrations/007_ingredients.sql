-- 007. An ingredient is a thing of its own (ADR 013).
--
-- Until now a recipe line pointed at one product: one brand, one name. That
-- makes "Basmati rice" mean "the Tilda bag", and when the Tilda bag runs out
-- and a Tesco one goes on the shelf, the recipe says "not enough" with rice
-- in the cupboard — the false no ADR 004 exists to prevent.
--
-- So the food becomes a row of its own. Every product belongs to exactly one
-- ingredient, recipes ask for ingredients, and "the same food" is a link a
-- person can see and change rather than something inferred from spelling.
--
-- Runs inside the migration runner's transaction, and is safe there: the one
-- table rebuilt below, recipe_ingredient, is pointed at by nothing, so
-- dropping it fires no foreign-key action. (Rebuilding `recipe`, which other
-- tables DO point at, is a different job — see migration 008 and ADR 009.)
--
-- name_key() and ingredient_name() are Swift functions the app registers on
-- every connection (Database.registerNameFunctions). They are used here, in
-- statements that run once, and nowhere in the schema itself: keys are
-- stored in a plain column, so the file still opens in any SQLite tool.

CREATE TABLE ingredient (
  id           INTEGER PRIMARY KEY,
  -- What recipes and the picker call it: "Basmati rice", never "Tilda Pure
  -- Basmati Rice 1kg". No length cap here, because names also arrive from
  -- barcode lookups and product names have none; the app caps what is typed.
  name         TEXT NOT NULL CHECK (length(trim(name)) > 0),
  -- NameKey.normalize(name), written by the app. Unique, so two spellings of
  -- one food ("Jalapeño", "jalapeno") can never become two ingredients.
  name_key     TEXT NOT NULL UNIQUE CHECK (length(name_key) > 0),
  -- The unit the picker suggests for a recipe line. A suggestion only: the
  -- products' own base units are what the matcher compares against.
  default_unit TEXT NULL CHECK (default_unit IN ('g','ml','count')),
  created_at   TEXT NOT NULL DEFAULT (datetime('now'))
);

-- SQLite cannot add a NOT NULL column to a table that has rows, so the
-- column is nullable and the triggers at the end refuse a NULL instead.
ALTER TABLE product ADD COLUMN ingredient_id INTEGER NULL REFERENCES ingredient(id);

-- ---------------------------------------------------------------------------
-- Backfill: one ingredient per food, every product linked.
-- ---------------------------------------------------------------------------

-- Each product's food name, cleaned the way a new capture's will be: pack
-- size stripped, leading brand dropped — so "Tesco Basmati Rice 1kg" (Tesco)
-- and "Tilda Basmati Rice" (Tilda) become one ingredient, not one each. A
-- name that cleans to nothing becomes "Unnamed item" rather than failing the
-- CHECK above and taking the whole migration down with it.
CREATE TEMP TABLE food_of_product AS
SELECT p.id         AS product_id,
       p.created_at AS created_at,
       p.base_unit  AS base_unit,
       COALESCE(NULLIF(trim(ingredient_name(p.canonical_name, p.brand)), ''),
                'Unnamed item') AS food
  FROM product p;

ALTER TABLE food_of_product ADD COLUMN food_key TEXT;
UPDATE food_of_product SET food_key = name_key(food);

-- Named after the most recently added product with that food name — the
-- newest spelling is the likeliest to be the one the person uses now. The
-- suggested unit is the one most of those products are stored in, with ties
-- going to the most recent.
INSERT INTO ingredient (name, name_key, default_unit)
SELECT f.food,
       f.food_key,
       (SELECT u.base_unit
          FROM food_of_product u
         WHERE u.food_key = f.food_key AND u.base_unit IS NOT NULL
         GROUP BY u.base_unit
         ORDER BY COUNT(*) DESC, MAX(u.created_at) DESC, MAX(u.product_id) DESC
         LIMIT 1)
  FROM food_of_product f
 WHERE f.product_id = (SELECT n.product_id
                         FROM food_of_product n
                        WHERE n.food_key = f.food_key
                        ORDER BY n.created_at DESC, n.product_id DESC
                        LIMIT 1);

UPDATE product
   SET ingredient_id = (SELECT i.id
                          FROM food_of_product f
                          JOIN ingredient i ON i.name_key = f.food_key
                         WHERE f.product_id = product.id);

DROP TABLE food_of_product;

CREATE INDEX ix_product_ingredient ON product(ingredient_id);

-- ---------------------------------------------------------------------------
-- Recipe lines ask for an ingredient, not a product.
-- ---------------------------------------------------------------------------

CREATE TABLE recipe_ingredient_new (
  recipe_id     INTEGER NOT NULL REFERENCES recipe(id) ON DELETE CASCADE,
  ingredient_id INTEGER NOT NULL REFERENCES ingredient(id),
  qty           NUMERIC NOT NULL CHECK (qty > 0),
  unit          TEXT NOT NULL CHECK (unit IN ('g','ml','count')),
  -- The same food twice in one recipe is a mistake, so it is impossible.
  PRIMARY KEY (recipe_id, ingredient_id)
);

-- Two old lines can now name one ingredient: "300 g Tilda" and "100 g Tesco"
-- in the same recipe. Lines in the same unit are one amount, so they are
-- summed. Lines in different units cannot be added up, so the earliest line
-- is kept and the others dropped — a recipe cannot ask for one food in two
-- units at once, and inventing a conversion here would be worse.
INSERT INTO recipe_ingredient_new (recipe_id, ingredient_id, qty, unit)
SELECT line.recipe_id, p.ingredient_id, SUM(line.qty), line.unit
  FROM recipe_ingredient line
  JOIN product p ON p.id = line.product_id
 WHERE line.unit = (SELECT earliest.unit
                      FROM recipe_ingredient earliest
                      JOIN product fp ON fp.id = earliest.product_id
                     WHERE earliest.recipe_id = line.recipe_id
                       AND fp.ingredient_id = p.ingredient_id
                     ORDER BY earliest.rowid
                     LIMIT 1)
 GROUP BY line.recipe_id, p.ingredient_id;

DROP TABLE recipe_ingredient;
ALTER TABLE recipe_ingredient_new RENAME TO recipe_ingredient;

-- ---------------------------------------------------------------------------
-- From here on, every product has an ingredient.
-- ---------------------------------------------------------------------------

-- Created last, after the backfill has filled every row. A forgotten insert
-- path in the app now fails loudly in its tests instead of leaving a product
-- no recipe can ever find.
CREATE TRIGGER trg_product_ingredient_required
BEFORE INSERT ON product
WHEN NEW.ingredient_id IS NULL
BEGIN
  SELECT RAISE(ABORT, 'every product needs an ingredient (ADR 013)');
END;

CREATE TRIGGER trg_product_ingredient_kept
BEFORE UPDATE OF ingredient_id ON product
WHEN NEW.ingredient_id IS NULL
BEGIN
  SELECT RAISE(ABORT, 'every product needs an ingredient (ADR 013)');
END;
