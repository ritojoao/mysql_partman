-- odd identifiers end to end: create_partition, run_maintenance (premake), retention, the status view and
-- undo_partition on schemas, tables and columns with a quote, a double quote and backslash, LIKE wildcards,
-- reserved words, 64 characters, leading digits and $, accents, and a space. Everything is backtick-quoted.
--
-- Cases 9 to 13 cover a dot in the schema name, a backtick in the table name, a colliding pair (schema k.l with
-- table m, and schema k with table l.m), unquoted and mixed forms, and a source and a target table with a dot, all
-- handled by _split_name (brief 17).
--
-- Plan: cases 1 to 8 x 8 asserts (create_partition, has_partition p20261110, run_maintenance, has_partition
-- p20261122, run_maintenance with retention, hasnt_partition p20261110, status view row, undo_partition) = 64;
-- case 9 = 8; case 10 = 8; case 11 = 6; case 12 = 4; case 13 = 6; total 96.
--
-- Escaping: inside a lives_ok/query_is string every quote is doubled; the name o'q is o''q in a literal and
-- o''''q inside a string passed to lives_ok. A backslash needs \\ in a literal and \\\\ inside such a string
-- (backslash is literal inside backticks, an escape inside quotes).
CALL tap.plan(96);
CALL tap.set_now('2026-11-10 12:00:00');

-- cleanup first, in case of a rerun
DELETE FROM partman.part_config WHERE table_schema IN ('o''q', 'o"b\\s', 'o%_w', 'select', 'd64_abcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghij', '1db$', 'ação', 'my db', 'a.b', 's10db', 'k.l', 'k', 's12db', 's13db', 's13.src', 's13.tgt');
DROP DATABASE IF EXISTS `o'q`;
DROP DATABASE IF EXISTS `o"b\s`;
DROP DATABASE IF EXISTS `o%_w`;
DROP DATABASE IF EXISTS `select`;
DROP DATABASE IF EXISTS `d64_abcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghij`;
DROP DATABASE IF EXISTS `1db$`;
DROP DATABASE IF EXISTS `ação`;
DROP DATABASE IF EXISTS `my db`;
DROP DATABASE IF EXISTS `a.b`;
DROP DATABASE IF EXISTS `s10db`;
DROP DATABASE IF EXISTS `k.l`;
DROP DATABASE IF EXISTS `k`;
DROP DATABASE IF EXISTS `s12db`;
DROP DATABASE IF EXISTS `s13db`;
DROP DATABASE IF EXISTS `s13.src`;
DROP DATABASE IF EXISTS `s13.tgt`;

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
CREATE DATABASE `d64_abcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghij`;
CREATE TABLE `d64_abcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghij`.`t64_abcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghij` (`id` BIGINT NOT NULL AUTO_INCREMENT, `c` DATETIME NOT NULL, PRIMARY KEY (`id`, `c`));
CALL tap.lives_ok('CALL partman.create_partition(''`d64_abcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghij`.`t64_abcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghij`'', ''c'', ''1 day'', ''{"premake": 2}'')', 'case 5 64 character name: create_partition');
CALL tap.has_partition('d64_abcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghij', 't64_abcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghij', 'p20261110', 'case 5 64 character name: first partition');
CALL tap.set_now('2026-11-20 12:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'case 5 64 character name: run_maintenance');
CALL tap.has_partition('d64_abcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghij', 't64_abcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghij', 'p20261122', 'case 5 64 character name: premade day');
UPDATE partman.part_config SET retention = '3 days', retention_keep_table = 0 WHERE table_schema = 'd64_abcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghij' AND table_name = 't64_abcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghij';
CALL tap.lives_ok('CALL partman.run_maintenance()', 'case 5 64 character name: retention run');
CALL tap.hasnt_partition('d64_abcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghij', 't64_abcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghij', 'p20261110', 'case 5 64 character name: old partition dropped');
CALL tap.query_is('SELECT COUNT(*) FROM partman.status WHERE table_schema = ''d64_abcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghij'' AND table_name = ''t64_abcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghij''', '1', 'case 5 64 character name: status view');
CALL tap.lives_ok('CALL partman.undo_partition(''`d64_abcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghij`.`t64_abcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghij`'', 0)', 'case 5 64 character name: undo_partition');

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

-- case 9: a dot inside the schema name
CALL tap.set_now('2026-11-10 12:00:00');
CREATE DATABASE `a.b`;
CREATE TABLE `a.b`.`c` (`id` BIGINT NOT NULL AUTO_INCREMENT, `ts` DATETIME NOT NULL, PRIMARY KEY (`id`, `ts`));
CALL tap.lives_ok('CALL partman.create_partition(''`a.b`.`c`'', ''ts'', ''1 day'', ''{"premake": 2}'')', 'case 9 dot in schema: create_partition');
CALL tap.has_partition('a.b', 'c', 'p20261110', 'case 9 dot in schema: first partition');
CALL tap.set_now('2026-11-20 12:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'case 9 dot in schema: run_maintenance');
CALL tap.has_partition('a.b', 'c', 'p20261122', 'case 9 dot in schema: premade day');
UPDATE partman.part_config SET retention = '3 days', retention_keep_table = 0 WHERE table_schema = 'a.b' AND table_name = 'c';
CALL tap.lives_ok('CALL partman.run_maintenance()', 'case 9 dot in schema: retention run');
CALL tap.hasnt_partition('a.b', 'c', 'p20261110', 'case 9 dot in schema: old partition dropped');
CALL tap.query_is('SELECT COUNT(*) FROM partman.status WHERE table_schema = ''a.b'' AND table_name = ''c''', '1', 'case 9 dot in schema: status view');
CALL tap.lives_ok('CALL partman.undo_partition(''`a.b`.`c`'', 0)', 'case 9 dot in schema: undo_partition');

-- case 10: a backtick inside the table name
CALL tap.set_now('2026-11-10 12:00:00');
CREATE DATABASE `s10db`;
CREATE TABLE `s10db`.`t``x` (`id` BIGINT NOT NULL AUTO_INCREMENT, `ts` DATETIME NOT NULL, PRIMARY KEY (`id`, `ts`));
CALL tap.lives_ok('CALL partman.create_partition(''`s10db`.`t``x`'', ''ts'', ''1 day'', ''{"premake": 2}'')', 'case 10 backtick in table: create_partition');
CALL tap.has_partition('s10db', 't`x', 'p20261110', 'case 10 backtick in table: first partition');
CALL tap.set_now('2026-11-20 12:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'case 10 backtick in table: run_maintenance');
CALL tap.has_partition('s10db', 't`x', 'p20261122', 'case 10 backtick in table: premade day');
UPDATE partman.part_config SET retention = '3 days', retention_keep_table = 0 WHERE table_schema = 's10db' AND table_name = 't`x';
CALL tap.lives_ok('CALL partman.run_maintenance()', 'case 10 backtick in table: retention run');
CALL tap.hasnt_partition('s10db', 't`x', 'p20261110', 'case 10 backtick in table: old partition dropped');
CALL tap.query_is('SELECT COUNT(*) FROM partman.status WHERE table_schema = ''s10db'' AND table_name = ''t`x''', '1', 'case 10 backtick in table: status view');
CALL tap.lives_ok('CALL partman.undo_partition(''`s10db`.`t``x`'', 0)', 'case 10 backtick in table: undo_partition');

-- case 11: the collision pair, schema k.l + table m versus schema k + table l.m (both read k.l.m before)
CALL tap.set_now('2026-11-10 12:00:00');
CREATE DATABASE `k.l`;
CREATE DATABASE `k`;
CREATE TABLE `k.l`.`m` (`id` BIGINT NOT NULL AUTO_INCREMENT, `ts` DATETIME NOT NULL, PRIMARY KEY (`id`, `ts`));
CREATE TABLE `k`.`l.m` (`id` BIGINT NOT NULL AUTO_INCREMENT, `ts` DATETIME NOT NULL, PRIMARY KEY (`id`, `ts`));
CALL tap.lives_ok('CALL partman.create_partition(''`k.l`.`m`'', ''ts'', ''1 day'', ''{"premake": 2}'')', 'case 11 collision: create_partition k.l, m');
CALL tap.lives_ok('CALL partman.create_partition(''`k`.`l.m`'', ''ts'', ''1 day'', ''{"premake": 2}'')', 'case 11 collision: create_partition k, l.m');
CALL tap.query_is('SELECT partman._config_id(''`k.l`.`m`'') <> partman._config_id(''`k`.`l.m`'')', '1', 'case 11 collision: two different config ids');
CALL tap.set_now('2026-11-20 12:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance_table(''`k.l`.`m`'', NULL, FALSE)', 'case 11 collision: maintain one table');
CALL tap.has_partition('k.l', 'm', 'p20261122', 'case 11 collision: the named table was maintained');
CALL tap.hasnt_partition('k', 'l.m', 'p20261122', 'case 11 collision: the other table was not touched');

-- case 12: unquoted and mixed forms
CALL tap.set_now('2026-11-10 12:00:00');
CREATE DATABASE `s12db`;
CREATE TABLE `s12db`.`t12` (`id` BIGINT NOT NULL AUTO_INCREMENT, `ts` DATETIME NOT NULL, PRIMARY KEY (`id`, `ts`));
CALL tap.lives_ok('CALL partman.create_partition(''s12db.t12'', ''ts'', ''1 day'', ''{"premake": 2}'')', 'case 12 unquoted: create_partition');
CALL tap.has_partition('s12db', 't12', 'p20261110', 'case 12 unquoted: first partition');
CALL tap.query_is('SELECT partman._config_id(''s12db.t12'') = partman._config_id(''`s12db`.`t12`'')', '1', 'case 12 unquoted: same id as the quoted form');
CALL tap.query_is('SELECT partman._config_id(''`s12db`.t12'') = partman._config_id(''s12db.`t12`'')', '1', 'case 12 mixed: same id for both mixed forms');

-- case 13: a source and a target table with a dot
CALL tap.set_now('2026-11-10 12:00:00');
CREATE DATABASE `s13db`;
CREATE DATABASE `s13.src`;
CREATE DATABASE `s13.tgt`;
CREATE TABLE `s13db`.`t` (`id` BIGINT NOT NULL AUTO_INCREMENT, `ts` DATETIME NOT NULL, PRIMARY KEY (`id`, `ts`));
CREATE TABLE `s13.src`.`src.1` (`id` BIGINT NOT NULL AUTO_INCREMENT, `ts` DATETIME NOT NULL, PRIMARY KEY (`id`, `ts`));
CREATE TABLE `s13.tgt`.`tgt.1` (`id` BIGINT NOT NULL AUTO_INCREMENT, `ts` DATETIME NOT NULL, PRIMARY KEY (`id`, `ts`));
INSERT INTO `s13.src`.`src.1` (`ts`) VALUES ('2026-11-10 13:00:00');
CALL tap.lives_ok('CALL partman.create_partition(''s13db.t'', ''ts'', ''1 day'', ''{"premake": 2}'')', 'case 13 dotted source and target: create_partition');
CALL tap.lives_ok('CALL partman.partition_data_proc(''s13db.t'', ''`s13.src`.`src.1`'', NULL)', 'case 13 dotted source and target: partition_data_proc from the dotted source');
CALL tap.query_is('SELECT COUNT(*) FROM `s13db`.`t`', '1', 'case 13 dotted source and target: the row arrived');
CALL tap.lives_ok('CALL partman.undo_partition_proc(''s13db.t'', ''`s13.tgt`.`tgt.1`'', NULL)', 'case 13 dotted source and target: undo_partition_proc into the dotted target');
CALL tap.query_is('SELECT COUNT(*) FROM `s13.tgt`.`tgt.1`', '1', 'case 13 dotted source and target: the row reached the target');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_schema = ''s13db''', '0', 'case 13 dotted source and target: the config row is gone');

-- cleanup, at the end so a failed assert above does not leave schemas behind
DELETE FROM partman.part_config WHERE table_schema IN ('o''q', 'o"b\\s', 'o%_w', 'select', 'd64_abcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghij', '1db$', 'ação', 'my db', 'a.b', 's10db', 'k.l', 'k', 's12db', 's13db', 's13.src', 's13.tgt');
DROP DATABASE IF EXISTS `o'q`;
DROP DATABASE IF EXISTS `o"b\s`;
DROP DATABASE IF EXISTS `o%_w`;
DROP DATABASE IF EXISTS `select`;
DROP DATABASE IF EXISTS `d64_abcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghij`;
DROP DATABASE IF EXISTS `1db$`;
DROP DATABASE IF EXISTS `ação`;
DROP DATABASE IF EXISTS `my db`;
DROP DATABASE IF EXISTS `a.b`;
DROP DATABASE IF EXISTS `s10db`;
DROP DATABASE IF EXISTS `k.l`;
DROP DATABASE IF EXISTS `k`;
DROP DATABASE IF EXISTS `s12db`;
DROP DATABASE IF EXISTS `s13db`;
DROP DATABASE IF EXISTS `s13.src`;
DROP DATABASE IF EXISTS `s13.tgt`;

CALL tap.finish();
