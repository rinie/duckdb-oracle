-- READ-ONLY release check: run this after building for a new DuckDB version. It only sends SELECT statements to Oracle and
-- attaches READ_ONLY. The results are kept in a temporary table inside DuckDB itself.
-- Before pasting into the DuckDB CLI (started with -unsigned):
--   * LOAD '<path>/oracle.duckdb_extension';
--   * edit the connection string (two places) and replace MYTABLE (three places) with a small table or view of yours.
-- No errors are expected. Paste back only the last table.

SET VARIABLE conn = 'user/password@host:1521/service';               -- <-- edit
ATTACH 'user/password@host:1521/service' AS ora_ro (TYPE oracle, READ_ONLY);   -- <-- edit
CREATE OR REPLACE TEMP TABLE chk (id INTEGER, ok BOOLEAN, detail VARCHAR);

-- 1-4. Types and row counts through oracle_query, on generated data (DUAL).
CREATE OR REPLACE TEMP TABLE one AS SELECT * FROM oracle_query(getvariable('conn'),
 'SELECT 42 AS n, 12.5 AS f, ''hello'' AS s, DATE ''2026-10-25'' AS d, TIMESTAMP ''2026-10-25 12:34:56.123456'' AS ts, TIMESTAMP ''2026-10-25 12:34:56 +02:00'' AS tstz FROM dual');
INSERT INTO chk SELECT 1, n = 42 AND f = 12.5 AND s = 'hello', concat_ws(', ', n, f, s) FROM one;
INSERT INTO chk SELECT 2, d = DATE '2026-10-25' AND ts = TIMESTAMP '2026-10-25 12:34:56.123456', concat_ws(', ', d, ts) FROM one;
INSERT INTO chk SELECT 3, tstz = TIMESTAMPTZ '2026-10-25 12:34:56+02', tstz::VARCHAR FROM one;
INSERT INTO chk SELECT 4, count(*) = 5000 AND sum(n) = 12502500, count(*) || ' rows' FROM oracle_query(getvariable('conn'), 'SELECT LEVEL AS n FROM dual CONNECT BY LEVEL <= 5000');

-- 5-7. The attached database: listing, count and LIMIT.
INSERT INTO chk SELECT 5, count(*) > 0, 'tables found: ' || (count(*) > 0) FROM duckdb_tables() WHERE database_name = 'ora_ro';
INSERT INTO chk SELECT 6, a.n = b.n, 'counts equal: ' || (a.n = b.n) FROM (SELECT count(*) AS n FROM ora_ro.MYTABLE) a,
 oracle_query(getvariable('conn'), 'SELECT count(*) AS n FROM MYTABLE') b;
INSERT INTO chk SELECT 7, count(*) <= 5, count(*) || ' rows' FROM (SELECT * FROM ora_ro.MYTABLE LIMIT 5);

DETACH ora_ro;

-- Paste back this table (it contains none of your data).
SELECT id, name, CASE WHEN ok THEN 'PASS' ELSE 'FAIL' END AS result, coalesce(detail, 'did not run') AS detail
FROM (VALUES (1, 'numbers and text'), (2, 'date and timestamp'), (3, 'timestamp with time zone'), (4, '5000 rows'),
             (5, 'table listing'), (6, 'table count'), (7, 'limit')) names(id, name)
LEFT JOIN chk USING (id)
UNION ALL SELECT 99, 'DuckDB version', version(), (SELECT extension_version FROM duckdb_extensions() WHERE extension_name = 'oracle')
ORDER BY id;
