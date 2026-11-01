-- 005. Shelf life by class is reference data, so it belongs to the schema.
--
-- Until now these nine rows arrived only with the starter pantry, which is an
-- optional import. A user who starts with an empty kitchen and never imports
-- it got a shelf_life_by_class table with nothing in it — and v_lot_expiry,
-- finding no shelf life to add to the acquisition date, answered 'unknown' for
-- every undated item. A bag of salad captured without a printed date then got
-- no estimated expiry and so no reminder: the headline v1 feature, silently
-- off, for exactly the user who had done nothing wrong.
--
-- The distinction that decides where a row lives: sample data describes ONE
-- pantry (eleven real items from a notebook), and is true only of that
-- kitchen. Reference data describes food in general — "a sealed perishable
-- lasts about three days" is as true in an empty database as in a full one —
-- and ADR 005 lists shelf life among the reference tables every device must
-- carry for the app to work with no signal. Something every database needs is
-- part of the schema's shape, and the schema arrives by migration.
--
-- OR IGNORE because databases that already imported the starter pantry have
-- these rows, and the primary key on (class, state) would otherwise abort the
-- whole migration on the first one. Ignoring is safe rather than lazy: the
-- values here are copied exactly from the starter file, so an existing row and
-- the row being skipped are the same row. The starter file no longer carries
-- them, so importing it after this migration does not collide either.
--
-- Writing data in a migration is the case ADR 009 rejected IF NOT EXISTS for:
-- a schema built by "create it if missing" has no way to say "and every
-- database should also contain this".

-- days IS NULL means NOT APPLICABLE, not unknown (ADR 001).
INSERT OR IGNORE INTO shelf_life_by_class (shelf_life_class, state, days) VALUES
  ('ambient_stable',      'sealed', NULL),
  ('ambient_stable',      'opened', NULL),
  ('ambient_stable',      'frozen', NULL),
  ('stable_until_opened', 'sealed', 730),
  ('stable_until_opened', 'opened',   7),
  ('stable_until_opened', 'frozen', 180),
  ('perishable',          'sealed',   3),
  ('perishable',          'opened',   2),
  ('perishable',          'frozen', 270);
