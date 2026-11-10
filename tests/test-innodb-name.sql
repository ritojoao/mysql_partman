-- _innodb_name: a name as InnoDB writes it in INNODB_TABLES.NAME (A-Za-z0-9_ stay, the rest is @ and 4 hex digits).
-- Non-ASCII characters are built with CHAR(... USING utf8mb4), so the client character set does not matter.
CALL tap.plan(9);

CALL tap.query_is('SELECT partman._innodb_name(''events_2026'')', 'events_2026', 'plain name unchanged');
CALL tap.query_is('SELECT partman._innodb_name(''MixedCase'')', 'MixedCase', 'case kept');
CALL tap.query_is('SELECT partman._innodb_name(''Mixed Tbl'')', 'Mixed@0020Tbl', 'space is @0020');
CALL tap.query_is('SELECT partman._innodb_name(''Seq-Tbl'')', 'Seq@002dTbl', 'dash is @002d');
CALL tap.query_is('SELECT partman._innodb_name(''Mixed-Db One'')', 'Mixed@002dDb@0020One', 'mixed case, dash and space');
CALL tap.query_is('SELECT partman._innodb_name(''a$b.c#d'')', 'a@0024b@002ec@0023d', 'dollar, dot and hash');
CALL tap.query_is('SELECT partman._innodb_name(CONCAT(''t'', CHAR(0xE282AC USING utf8mb4)))', 't@20ac', 'euro sign (U+20AC) is @20ac');
CALL tap.query_is('SELECT partman._innodb_name(CONCAT(''t'', CHAR(0xC3A9 USING utf8mb4))) IS NULL', '1', 'accented letter (two-character code in the server): not encoded, NULL');
CALL tap.query_is('SELECT partman._innodb_name(CONCAT(''t'', CHAR(0xF09F9880 USING utf8mb4))) IS NULL', '1', 'outside the BMP: NULL');

CALL tap.finish();
