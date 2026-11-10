-- odd identifiers end to end: create_partition, run_maintenance (premake), retention, the status view and
-- undo_partition on schemas, tables and columns with a quote, a double quote and backslash, LIKE wildcards,
-- reserved words, 64 characters, leading digits and $, accents, and a space. Everything is backtick-quoted.
--
-- KNOWN LIMITATIONS (cases 9 and 10, asserted as refusals; documented, not fixed):
--   9.  a dot inside a schema or table name: the qualified name is split on the first dot
--       (sql/procedures/_create_partition.sql:66-67; the same split by REPLACE in sql/functions/_config_id.sql:9
--       and sql/procedures/_run_maintenance.sql:33 and :47, which compare CONCAT(schema, '.', table)).
--   10. a backtick inside a name: REPLACE(..., '`', '') strips it, so the table is not found
--       (sql/procedures/_create_partition.sql:66-67, sql/functions/_config_id.sql:9).
--   The error texts are read from the code (table not found, raised at _create_partition.sql:72-74), not observed.
--
-- Plan: 8 cases x 8 asserts (create_partition, has_partition p20261110, run_maintenance, has_partition p20261122,
-- run_maintenance with retention, hasnt_partition p20261110, status view row, undo_partition) = 64, plus 2 negative
-- cases = 66.
--
-- Escaping: inside a lives_ok/query_is string every quote is doubled; the name o'q is o''q in a literal and
-- o''''q inside a string passed to lives_ok. A backslash needs \\ in a literal and \\\\ inside such a string
-- (backslash is literal inside backticks, an escape inside quotes).
CALL tap.plan(66);
CALL tap.set_now('2026-11-10 12:00:00');

-- cleanup first, in case of a rerun
DELETE FROM partman.part_config WHERE table_schema IN ('o''q', 'o"b\\s', 'o%_w', 'select', 's5db', '1db$', 'ação', 'my db', 'a.b', 's10db');
DROP DATABASE IF EXISTS `o'q`;
DROP DATABASE IF EXISTS `o"b\s`;
DROP DATABASE IF EXISTS `o%_w`;
DROP DATABASE IF EXISTS `select`;
DROP DATABASE IF EXISTS `s5db`;
DROP DATABASE IF EXISTS `1db$`;
DROP DATABASE IF EXISTS `ação`;
DROP DATABASE IF EXISTS `my db`;
DROP DATABASE IF EXISTS `a.b`;
DROP DATABASE IF EXISTS `s10db`;

-- case 1: single quote
CALL tap.set_now('2026-11-10 12:00:00');
CREATE DATABASE `o'q`;
CREATE TABLE `o'q`.`t'1` (`id` BIGINT NOT NULL AUTO_INCREMENT, `c'd` DATETIME NOT NULL, PRIMARY KEY (`id`, `c'd`));
CALL tap.lives_ok('CALL partman.create_partition(''`o''''q`.`t''''1`'', ''c''''d'', ''1 day'', ''{"premake": 2}'')', 'case 1 single quote: create_partition');
CALL tap.has_partition('o''q', 't''1', 'p20261110', 'case 1 single quote: first partition');
CALL tap.set_now('2026-11-20 12:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'case 1 single quote: run_maintenance');
CALL tap.has_partition('o''q', 't''1', 'p20261122', 'case 1 single quote: premade day');
UPDATE partman.part_config SET retention = '3 days', retention_keep_table = 0 WHERE table_schema = 'o''q' AND table_name = 't''1';
CALL tap.lives_ok('CALL partman.run_maintenance()', 'case 1 single quote: retention run');
CALL tap.hasnt_partition('o''q', 't''1', 'p20261110', 'case 1 single quote: old partition dropped');
CALL tap.query_is('SELECT COUNT(*) FROM partman.status WHERE table_schema = ''o''''q'' AND table_name = ''t''''1''', '1', 'case 1 single quote: status view');
CALL tap.lives_ok('CALL partman.undo_partition(''`o''''q`.`t''''1`'', 0)', 'case 1 single quote: undo_partition');

-- case 2: double quote and backslash
CALL tap.set_now('2026-11-10 12:00:00');
CREATE DATABASE `o"b\s`;
CREATE TABLE `o"b\s`.`t"\x` (`id` BIGINT NOT NULL AUTO_INCREMENT, `c"d` DATETIME NOT NULL, PRIMARY KEY (`id`, `c"d`));
CALL tap.lives_ok('CALL partman.create_partition(''`o"b\\\\s`.`t"\\\\x`'', ''c"d'', ''1 day'', ''{"premake": 2}'')', 'case 2 double quote and backslash: create_partition');
CALL tap.has_partition('o"b\\s', 't"\\x', 'p20261110', 'case 2 double quote and backslash: first partition');
CALL tap.set_now('2026-11-20 12:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'case 2 double quote and backslash: run_maintenance');
CALL tap.has_partition('o"b\\s', 't"\\x', 'p20261122', 'case 2 double quote and backslash: premade day');
UPDATE partman.part_config SET retention = '3 days', retention_keep_table = 0 WHERE table_schema = 'o"b\\s' AND table_name = 't"\\x';
CALL tap.lives_ok('CALL partman.run_maintenance()', 'case 2 double quote and backslash: retention run');
CALL tap.hasnt_partition('o"b\\s', 't"\\x', 'p20261110', 'case 2 double quote and backslash: old partition dropped');
CALL tap.query_is('SELECT COUNT(*) FROM partman.status WHERE table_schema = ''o"b\\\\s'' AND table_name = ''t"\\\\x''', '1', 'case 2 double quote and backslash: status view');
CALL tap.lives_ok('CALL partman.undo_partition(''`o"b\\\\s`.`t"\\\\x`'', 0)', 'case 2 double quote and backslash: undo_partition');

-- case 3: LIKE wildcards (a LIKE on the name would also match the other cases)
CALL tap.set_now('2026-11-10 12:00:00');
CREATE DATABASE `o%_w`;
CREATE TABLE `o%_w`.`t%_1` (`id` BIGINT NOT NULL AUTO_INCREMENT, `c%d` DATETIME NOT NULL, PRIMARY KEY (`id`, `c%d`));
CALL tap.lives_ok('CALL partman.create_partition(''`o%_w`.`t%_1`'', ''c%d'', ''1 day'', ''{"premake": 2}'')', 'case 3 LIKE wildcards: create_partition');
CALL tap.has_partition('o%_w', 't%_1', 'p20261110', 'case 3 LIKE wildcards: first partition');
CALL tap.set_now('2026-11-20 12:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'case 3 LIKE wildcards: run_maintenance');
CALL tap.has_partition('o%_w', 't%_1', 'p20261122', 'case 3 LIKE wildcards: premade day');
UPDATE partman.part_config SET retention = '3 days', retention_keep_table = 0 WHERE table_schema = 'o%_w' AND table_name = 't%_1';
CALL tap.lives_ok('CALL partman.run_maintenance()', 'case 3 LIKE wildcards: retention run');
CALL tap.hasnt_partition('o%_w', 't%_1', 'p20261110', 'case 3 LIKE wildcards: old partition dropped');
CALL tap.query_is('SELECT COUNT(*) FROM partman.status WHERE table_schema = ''o%_w'' AND table_name = ''t%_1''', '1', 'case 3 LIKE wildcards: status view');
CALL tap.lives_ok('CALL partman.undo_partition(''`o%_w`.`t%_1`'', 0)', 'case 3 LIKE wildcards: undo_partition');

-- case 4: reserved words
CALL tap.set_now('2026-11-10 12:00:00');
CREATE DATABASE `select`;
CREATE TABLE `select`.`order` (`id` BIGINT NOT NULL AUTO_INCREMENT, `group` DATETIME NOT NULL, PRIMARY KEY (`id`, `group`));
CALL tap.lives_ok('CALL partman.create_partition(''`select`.`order`'', ''group'', ''1 day'', ''{"premake": 2}'')', 'case 4 reserved words: create_partition');
CALL tap.has_partition('select', 'order', 'p20261110', 'case 4 reserved words: first partition');
CALL tap.set_now('2026-11-20 12:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'case 4 reserved words: run_maintenance');
CALL tap.has_partition('select', 'order', 'p20261122', 'case 4 reserved words: premade day');
UPDATE partman.part_config SET retention = '3 days', retention_keep_table = 0 WHERE table_schema = 'select' AND table_name = 'order';
CALL tap.lives_ok('CALL partman.run_maintenance()', 'case 4 reserved words: retention run');
CALL tap.hasnt_partition('select', 'order', 'p20261110', 'case 4 reserved words: old partition dropped');
CALL tap.query_is('SELECT COUNT(*) FROM partman.status WHERE table_schema = ''select'' AND table_name = ''order''', '1', 'case 4 reserved words: status view');
CALL tap.lives_ok('CALL partman.undo_partition(''`select`.`order`'', 0)', 'case 4 reserved words: undo_partition');

-- case 5: a 64 character table name (t64_ followed by abcdefghij six times)
CALL tap.set_now('2026-11-10 12:00:00');
CREATE DATABASE `s5db`;
CREATE TABLE `s5db`.`t64_abcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghij` (`id` BIGINT NOT NULL AUTO_INCREMENT, `c` DATETIME NOT NULL, PRIMARY KEY (`id`, `c`));
CALL tap.lives_ok('CALL partman.create_partition(''`s5db`.`t64_abcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghij`'', ''c'', ''1 day'', ''{"premake": 2}'')', 'case 5 64 character name: create_partition');
CALL tap.has_partition('s5db', 't64_abcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghij', 'p20261110', 'case 5 64 character name: first partition');
CALL tap.set_now('2026-11-20 12:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'case 5 64 character name: run_maintenance');
CALL tap.has_partition('s5db', 't64_abcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghij', 'p20261122', 'case 5 64 character name: premade day');
UPDATE partman.part_config SET retention = '3 days', retention_keep_table = 0 WHERE table_schema = 's5db' AND table_name = 't64_abcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghij';
CALL tap.lives_ok('CALL partman.run_maintenance()', 'case 5 64 character name: retention run');
CALL tap.hasnt_partition('s5db', 't64_abcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghij', 'p20261110', 'case 5 64 character name: old partition dropped');
CALL tap.query_is('SELECT COUNT(*) FROM partman.status WHERE table_schema = ''s5db'' AND table_name = ''t64_abcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghij''', '1', 'case 5 64 character name: status view');
CALL tap.lives_ok('CALL partman.undo_partition(''`s5db`.`t64_abcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghij`'', 0)', 'case 5 64 character name: undo_partition');

-- case 6: leading digit and dollar sign
CALL tap.set_now('2026-11-10 12:00:00');
CREATE DATABASE `1db$`;
CREATE TABLE `1db$`.`9t$` (`id` BIGINT NOT NULL AUTO_INCREMENT, `c` DATETIME NOT NULL, PRIMARY KEY (`id`, `c`));
CALL tap.lives_ok('CALL partman.create_partition(''`1db$`.`9t$`'', ''c'', ''1 day'', ''{"premake": 2}'')', 'case 6 digit and dollar: create_partition');
CALL tap.has_partition('1db$', '9t$', 'p20261110', 'case 6 digit and dollar: first partition');
CALL tap.set_now('2026-11-20 12:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'case 6 digit and dollar: run_maintenance');
CALL tap.has_partition('1db$', '9t$', 'p20261122', 'case 6 digit and dollar: premade day');
UPDATE partman.part_config SET retention = '3 days', retention_keep_table = 0 WHERE table_schema = '1db$' AND table_name = '9t$';
CALL tap.lives_ok('CALL partman.run_maintenance()', 'case 6 digit and dollar: retention run');
CALL tap.hasnt_partition('1db$', '9t$', 'p20261110', 'case 6 digit and dollar: old partition dropped');
CALL tap.query_is('SELECT COUNT(*) FROM partman.status WHERE table_schema = ''1db$'' AND table_name = ''9t$''', '1', 'case 6 digit and dollar: status view');
CALL tap.lives_ok('CALL partman.undo_partition(''`1db$`.`9t$`'', 0)', 'case 6 digit and dollar: undo_partition');

-- case 7: accents (BMP Unicode)
CALL tap.set_now('2026-11-10 12:00:00');
CREATE DATABASE `ação`;
CREATE TABLE `ação`.`tábua` (`id` BIGINT NOT NULL AUTO_INCREMENT, `data` DATETIME NOT NULL, PRIMARY KEY (`id`, `data`));
CALL tap.lives_ok('CALL partman.create_partition(''`ação`.`tábua`'', ''data'', ''1 day'', ''{"premake": 2}'')', 'case 7 accents: create_partition');
CALL tap.has_partition('ação', 'tábua', 'p20261110', 'case 7 accents: first partition');
CALL tap.set_now('2026-11-20 12:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'case 7 accents: run_maintenance');
CALL tap.has_partition('ação', 'tábua', 'p20261122', 'case 7 accents: premade day');
UPDATE partman.part_config SET retention = '3 days', retention_keep_table = 0 WHERE table_schema = 'ação' AND table_name = 'tábua';
CALL tap.lives_ok('CALL partman.run_maintenance()', 'case 7 accents: retention run');
CALL tap.hasnt_partition('ação', 'tábua', 'p20261110', 'case 7 accents: old partition dropped');
CALL tap.query_is('SELECT COUNT(*) FROM partman.status WHERE table_schema = ''ação'' AND table_name = ''tábua''', '1', 'case 7 accents: status view');
CALL tap.lives_ok('CALL partman.undo_partition(''`ação`.`tábua`'', 0)', 'case 7 accents: undo_partition');

-- case 8: a space inside
CALL tap.set_now('2026-11-10 12:00:00');
CREATE DATABASE `my db`;
CREATE TABLE `my db`.`my table` (`id` BIGINT NOT NULL AUTO_INCREMENT, `created at` DATETIME NOT NULL, PRIMARY KEY (`id`, `created at`));
CALL tap.lives_ok('CALL partman.create_partition(''`my db`.`my table`'', ''created at'', ''1 day'', ''{"premake": 2}'')', 'case 8 space: create_partition');
CALL tap.has_partition('my db', 'my table', 'p20261110', 'case 8 space: first partition');
CALL tap.set_now('2026-11-20 12:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'case 8 space: run_maintenance');
CALL tap.has_partition('my db', 'my table', 'p20261122', 'case 8 space: premade day');
UPDATE partman.part_config SET retention = '3 days', retention_keep_table = 0 WHERE table_schema = 'my db' AND table_name = 'my table';
CALL tap.lives_ok('CALL partman.run_maintenance()', 'case 8 space: retention run');
CALL tap.hasnt_partition('my db', 'my table', 'p20261110', 'case 8 space: old partition dropped');
CALL tap.query_is('SELECT COUNT(*) FROM partman.status WHERE table_schema = ''my db'' AND table_name = ''my table''', '1', 'case 8 space: status view');
CALL tap.lives_ok('CALL partman.undo_partition(''`my db`.`my table`'', 0)', 'case 8 space: undo_partition');

-- case 9: a dot inside the schema name (known limitation): `a.b`.`c` is split into schema a and table b.c
CALL tap.set_now('2026-11-10 12:00:00');
CREATE DATABASE `a.b`;
CREATE TABLE `a.b`.`c` (`id` BIGINT NOT NULL AUTO_INCREMENT, `ts` DATETIME NOT NULL, PRIMARY KEY (`id`, `ts`));
CALL tap.throws_ok('CALL partman.create_partition(''`a.b`.`c`'', ''ts'', ''1 day'', NULL)', '^partman: table not found', 'case 9 known limitation: a dot in the schema name is split on the first dot');

-- case 10: a backtick inside the table name (known limitation): REPLACE strips it, so t`x becomes tx
CREATE DATABASE `s10db`;
CREATE TABLE `s10db`.`t``x` (`id` BIGINT NOT NULL AUTO_INCREMENT, `ts` DATETIME NOT NULL, PRIMARY KEY (`id`, `ts`));
CALL tap.throws_ok('CALL partman.create_partition(''`s10db`.`t``x`'', ''ts'', ''1 day'', NULL)', '^partman: table not found', 'case 10 known limitation: a backtick in the name is stripped');

-- cleanup, at the end so a failed assert above does not leave schemas behind
DELETE FROM partman.part_config WHERE table_schema IN ('o''q', 'o"b\\s', 'o%_w', 'select', 's5db', '1db$', 'ação', 'my db', 'a.b', 's10db');
DROP DATABASE IF EXISTS `o'q`;
DROP DATABASE IF EXISTS `o"b\s`;
DROP DATABASE IF EXISTS `o%_w`;
DROP DATABASE IF EXISTS `select`;
DROP DATABASE IF EXISTS `s5db`;
DROP DATABASE IF EXISTS `1db$`;
DROP DATABASE IF EXISTS `ação`;
DROP DATABASE IF EXISTS `my db`;
DROP DATABASE IF EXISTS `a.b`;
DROP DATABASE IF EXISTS `s10db`;

CALL tap.finish();
