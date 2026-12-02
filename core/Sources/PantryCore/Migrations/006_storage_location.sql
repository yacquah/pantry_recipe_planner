-- 006. Where each lot is kept: the fridge, the freezer or the cupboard.
--
-- ADR 006 cut storage locations from v1 and kept only `frozen`, the one fact
-- the shelf-life arithmetic needs. ADR 012 reverses the cut: the redesigned
-- pantry is browsed by where food actually is, so the place is asked when an
-- item is added, with a recommended choice already selected, and can be
-- changed later on the item's page.
--
-- The place and the frozen state are one fact seen from two sides. Food in
-- the freezer is frozen and frozen food is in the freezer, so the write paths
-- keep them together: choosing the freezer sets is_frozen, and freezing a lot
-- moves it there. A lot can never say "freezer" with a fridge's shelf life.
--
-- NULL is allowed, and here is why. SQLite can only add a NOT NULL column
-- with a constant default, and any constant would be a guess presented as a
-- fact — every perishable defaulted to the cupboard. So the column is
-- nullable, every row present when this runs is filled in below, and every
-- path in this build that writes a lot (capture, a split, the starter import)
-- writes a place too. A NULL can therefore only come from a build older than
-- this migration: today that is none, and once devices sync (ADR 005) it is a
-- lot written on one that has not upgraded yet. Readers treat NULL as "not
-- recorded", never as the cupboard.
--
-- The backfill is the same rule capture recommends, written out in SQL:
--
--   frozen                                  -> freezer
--   perishable                              -> fridge
--   keeps until opened, and opened          -> fridge
--   everything else, unknown class included -> cupboard
--
-- In that order: frozen first, because a frozen lot is in the freezer
-- whatever its class. A flag that is NULL ("nobody said") counts as not set,
-- the same as the CASE expressions in v_lot_expiry.
--
-- The rule is copied here rather than called, on purpose. A migration is
-- immutable once it has run anywhere (ADR 009), and one that depended on
-- Swift code could quietly change meaning the day that code changed. The
-- live rule is LocationRecommendation.recommended in StorageLocation.swift;
-- this is a snapshot of it, applied once, to food already in the kitchen.

ALTER TABLE lot ADD COLUMN stored_in TEXT NULL
  CHECK (stored_in IN ('fridge','freezer','cupboard'));

-- UPDATE ... FROM (SQLite 3.33+) joins each lot to its product, so the
-- product's class can be read in the CASE. Every lot has a product — the
-- foreign key is NOT NULL — so every lot is matched and none is left NULL.
UPDATE lot
   SET stored_in = CASE
         WHEN lot.is_frozen = 1                       THEN 'freezer'
         WHEN p.shelf_life_class = 'perishable'       THEN 'fridge'
         WHEN p.shelf_life_class = 'stable_until_opened'
              AND lot.is_opened = 1                   THEN 'fridge'
         ELSE 'cupboard'
       END
  FROM product p
 WHERE p.id = lot.product_id;
