-- 2026-12-08 — B-tree indexes on beer.name and brewer.name for the A-Z lists.
--
-- Why: GET /beer and GET /brewer page through the catalog with
-- `ORDER BY name LIMIT offset, count` (Beer::getBeers(), Brewer::getBrewers()),
-- and the website's A-Z indexes (beer-list.php, brewer-list.php) call them with
-- ?enriched=1 on every page. `name` carried only FULLTEXT indexes, which cannot
-- order rows, so every one of those requests sorted the whole table: EXPLAIN on
-- production showed `type: ALL, Using filesort` over 609k beers.
--
-- MySQL spills those sorts to its tmpdir, /tmp, which on the 26.04 box is a
-- 982 MB tmpfs. From 2026-11-29 to 2026-12-01 crawlers walked /beer?page=N
-- about eight pages at a time; the concurrent sorts filled /tmp and the list
-- query failed with "Error writing file '/tmp/MYfd=…' (OS errno 28 - No space
-- left on device)" (error 3, 77 rows), while the website's calls timed out
-- waiting for them (C2: 313/211/220 a day against a normal 20-50). On
-- 2026-12-04 an external key pulling count=50000 pages in parallel hit the
-- same wall.
--
-- Additive and online (InnoDB builds a secondary index in place without
-- blocking reads or writes). Safe to run before or after any API deploy:
-- nothing names the indexes.

ALTER TABLE beer
  ADD INDEX idx_beer_name (name),
  ALGORITHM=INPLACE, LOCK=NONE;

ALTER TABLE brewer
  ADD INDEX idx_brewer_name (name),
  ALGORITHM=INPLACE, LOCK=NONE;
