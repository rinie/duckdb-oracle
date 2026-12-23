-- Release check: run this after building for a new DuckDB version. Paste back only the last table (PASS / FAIL per check).
-- Paste into the DuckDB CLI (started with -unsigned) with the Oracle connection already attached as `ora`:
--   LOAD '<path>/oracle.duckdb_extension';
--   ATTACH 'user/password@host:1521/service' AS ora (TYPE oracle);
-- It only touches CLAUDE_REL and CLAUDE_REL2 in the connected user's own schema and drops them at the end.
-- One error is expected (check 10). A check that is missing because of any other error is reported as FAIL.

CREATE OR REPLACE TEMP TABLE chk (id INTEGER, ok BOOLEAN, detail VARCHAR);
DROP TABLE IF EXISTS ora.claude_rel;
DROP TABLE IF EXISTS ora.claude_rel2;
CREATE TABLE ora.claude_rel (id BIGINT, s VARCHAR, amount DECIMAL(12,2), dbl DOUBLE, d DATE, ts TIMESTAMP, tstz TIMESTAMP WITH TIME ZONE);

-- 1. A bulk insert reads back exactly (3000 rows = two array-bound batches).
INSERT INTO ora.claude_rel
SELECT i, 'row ' || i, i / 100.0, i * 0.1::DOUBLE, DATE '2020-01-01' + (i % 1000)::INTEGER,
       TIMESTAMP '2020-01-01 00:00:00.123456' + to_seconds(i), TIMESTAMPTZ '2026-10-25 00:30:00+02' + to_seconds(i)
FROM range(3000) t(i);
CREATE OR REPLACE TEMP TABLE back AS SELECT * FROM ora.claude_rel;
INSERT INTO chk SELECT 1, count(*) = 3000, count(*) || ' rows' FROM back;
INSERT INTO chk SELECT 2, count(*) = 0, count(*) || ' wrong text or numbers' FROM back
WHERE (s = 'row ' || id AND amount = (id / 100.0)::DECIMAL(12,2) AND dbl = id * 0.1::DOUBLE) IS NOT TRUE;
INSERT INTO chk SELECT 3, count(*) = 0, count(*) || ' wrong, e.g. ' || coalesce(min(d)::VARCHAR, '-') FROM back
WHERE (d = DATE '2020-01-01' + (id % 1000)::INTEGER) IS NOT TRUE;
INSERT INTO chk SELECT 4, count(*) = 0, count(*) || ' wrong, e.g. ' || coalesce(min(ts)::VARCHAR, '-') FROM back
WHERE (ts = TIMESTAMP '2020-01-01 00:00:00.123456' + to_seconds(id)) IS NOT TRUE;
INSERT INTO chk SELECT 5, count(*) = 0, count(*) || ' wrong, e.g. ' || coalesce(min(tstz)::VARCHAR, '-') FROM back
WHERE (tstz = TIMESTAMPTZ '2026-10-25 00:30:00+02' + to_seconds(id)) IS NOT TRUE;

-- 6. Filters, ORDER BY and LIMIT.
INSERT INTO chk SELECT 6, count(*) = 3, count(*) || ' rows' FROM ora.claude_rel WHERE d = DATE '2020-01-02';
INSERT INTO chk SELECT 7, list(id) = [2999, 2998, 2997], list(id)::VARCHAR
FROM (SELECT id FROM ora.claude_rel WHERE id > 100 AND ts >= TIMESTAMP '2020-01-01 00:10:00' ORDER BY id DESC LIMIT 3);

-- 8. Several source rows match one target row (behaviour changed in DuckDB 2.0.1): no error, one of the values wins.
UPDATE ora.claude_rel SET amount = src.a FROM (VALUES (1, 11.11), (1, 22.22)) src(id, a) WHERE claude_rel.id = src.id;
INSERT INTO chk SELECT 8, count(*) = 1 AND bool_and(amount IN (11.11, 22.22)), string_agg(amount::VARCHAR, ', ') FROM ora.claude_rel WHERE id = 1;
MERGE INTO ora.claude_rel t USING (VALUES (2, 33.33), (2, 44.44)) src(id, a) ON t.id = src.id WHEN MATCHED THEN UPDATE SET amount = src.a;
INSERT INTO chk SELECT 9, count(*) = 1 AND bool_and(amount IN (33.33, 44.44)), string_agg(amount::VARCHAR, ', ') FROM ora.claude_rel WHERE id = 2;

-- 10. A failure in the second batch must undo the first one too. EXPECTED ERROR: Oracle has no year 20000.
INSERT INTO ora.claude_rel (id, ts)
SELECT 10000 + i, CASE WHEN i = 2500 THEN TIMESTAMP '20000-01-01' ELSE TIMESTAMP '2020-01-01' END FROM range(3000) t(i);
INSERT INTO chk SELECT 10, count(*) = 0, count(*) || ' rows left behind' FROM ora.claude_rel WHERE id >= 10000;
DELETE FROM ora.claude_rel WHERE id >= 10000;   -- so that a failure here does not affect the later checks

-- 11. MERGE with update, insert and delete.
MERGE INTO ora.claude_rel t USING (VALUES (3, 'merged'), (4, 'gone'), (50000, 'new')) src(id, s) ON t.id = src.id
WHEN MATCHED AND src.s = 'gone' THEN DELETE
WHEN MATCHED THEN UPDATE SET s = src.s
WHEN NOT MATCHED THEN INSERT (id, s) VALUES (src.id, src.s);
INSERT INTO chk SELECT 11, string_agg(id || '=' || s, ', ' ORDER BY id) = '3=merged, 50000=new', string_agg(id || '=' || s, ', ' ORDER BY id)
FROM ora.claude_rel WHERE id IN (3, 4, 50000);

-- 12. UPDATE and DELETE of many rows, rollback, commit.
UPDATE ora.claude_rel SET dbl = -1 WHERE id BETWEEN 100 AND 2599;
INSERT INTO chk SELECT 12, count(*) = 2500, count(*) || ' rows updated' FROM ora.claude_rel WHERE dbl = -1;
BEGIN;
DELETE FROM ora.claude_rel WHERE id >= 100;
ROLLBACK;
INSERT INTO chk SELECT 13, count(*) = 3000, count(*) || ' rows' FROM ora.claude_rel;
BEGIN;
DELETE FROM ora.claude_rel WHERE id >= 100;
COMMIT;
INSERT INTO chk SELECT 14, count(*) = 99, count(*) || ' rows' FROM ora.claude_rel;

-- 15. CREATE TABLE AS, and the catalog listing shows the new table.
CREATE TABLE ora.claude_rel2 AS SELECT id, s FROM ora.claude_rel;
INSERT INTO chk SELECT 15, count(*) = 99, count(*) || ' rows' FROM ora.claude_rel2;
INSERT INTO chk SELECT 16, count(*) = 2, count(*) || ' tables listed' FROM duckdb_tables()
WHERE database_name = 'ora' AND lower(table_name) IN ('claude_rel', 'claude_rel2');

DROP TABLE ora.claude_rel2;
DROP TABLE ora.claude_rel;

-- Paste back this table.
SELECT id, name, CASE WHEN ok THEN 'PASS' ELSE 'FAIL' END AS result, coalesce(detail, 'did not run') AS detail
FROM (VALUES (1, 'bulk insert row count'), (2, 'text and numbers'), (3, 'dates'), (4, 'timestamps'), (5, 'timestamps with time zone'),
             (6, 'date filter'), (7, 'order by, limit'), (8, 'update from, double match'), (9, 'merge, double match'),
             (10, 'failed insert undone'), (11, 'merge'), (12, 'bulk update'), (13, 'rollback'), (14, 'bulk delete'),
             (15, 'create table as'), (16, 'table listing')) names(id, name)
LEFT JOIN chk USING (id)
UNION ALL SELECT 99, 'DuckDB version', version(), (SELECT extension_version FROM duckdb_extensions() WHERE extension_name = 'oracle')
ORDER BY id;
