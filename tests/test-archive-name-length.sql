-- archive table names longer than 64 characters: truncated table part + 8 hex of SHA-256(schema.table), unique and stable
CALL tap.plan(11);
CALL tap.set_now('2026-11-10 12:00:00');

CREATE TABLE t.aaaaaaaaaabbbbbbbbbbccccccccccddddddddddeeeeeeeeeeffffffffff (
  id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CREATE TABLE t.aaaaaaaaaabbbbbbbbbbccccccccccddddddddddeeeeeeeeeegggggggggg (
  id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CREATE TABLE t.ev (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));

CALL partman.create_parent('t.aaaaaaaaaabbbbbbbbbbccccccccccddddddddddeeeeeeeeeeffffffffff', 'created_at', 'time', '1 day', 3);
CALL partman.create_parent('t.aaaaaaaaaabbbbbbbbbbccccccccccddddddddddeeeeeeeeeegggggggggg', 'created_at', 'time', '1 day', 3);
CALL partman.create_parent('t.ev', 'created_at', 'time', '1 day', 3);
INSERT INTO t.aaaaaaaaaabbbbbbbbbbccccccccccddddddddddeeeeeeeeeeffffffffff (created_at)
  VALUES ('2026-11-10 08:00:00'), ('2026-11-10 09:00:00'), ('2026-11-11 08:00:00');
INSERT INTO t.aaaaaaaaaabbbbbbbbbbccccccccccddddddddddeeeeeeeeeegggggggggg (created_at) VALUES ('2026-11-10 08:00:00');
INSERT INTO t.ev (created_at) VALUES ('2026-11-10 08:00:00');
UPDATE partman.part_config SET retention = '2 day', retention_keep_table = 1, retention_schema = 't_archive';

-- cut = 2026-11-11 12:00: p20261110 expired
CALL tap.set_now('2026-11-13 12:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'maintenance');
CALL tap.log_count_is(NULL, NULL, 'error', 0, 'no error: the full name would not have fitted');
CALL tap.has_table('t_archive', 'aaaaaaaaaabbbbbbbbbbccccccccccddddddddddeeeee_86acae84_p20261110',
                   'first table: 45 characters, hash of t.<table>, partition');
CALL tap.has_table('t_archive', 'aaaaaaaaaabbbbbbbbbbccccccccccddddddddddeeeee_ec3f18ae_p20261110',
                   'second table with the same 45 character prefix: other hash, other archive');
CALL tap.query_is('SELECT MAX(CHAR_LENGTH(TABLE_NAME)) FROM information_schema.TABLES
                    WHERE TABLE_SCHEMA = ''t_archive'' AND TABLE_NAME LIKE ''aaaaaaaaaa%''', '64', 'the names are 64 characters');
CALL tap.query_is('SELECT COUNT(*) FROM t_archive.aaaaaaaaaabbbbbbbbbbccccccccccddddddddddeeeee_86acae84_p20261110', '2',
                  'archive holds the rows');
CALL tap.has_table('t_archive', 'ev_p20261110', 'a name that fits stays table_partition');

-- next run: same prefix and hash, new partition
CALL tap.set_now('2026-11-14 12:00:00');
CALL partman.run_maintenance();
CALL tap.has_table('t_archive', 'aaaaaaaaaabbbbbbbbbbccccccccccddddddddddeeeee_86acae84_p20261111', 'name is stable across runs');
CALL tap.query_is('SELECT COUNT(*) FROM t_archive.aaaaaaaaaabbbbbbbbbbccccccccccddddddddddeeeee_86acae84_p20261111', '1',
                  'second archive holds its row');
CALL tap.hasnt_partition('t', 'aaaaaaaaaabbbbbbbbbbccccccccccddddddddddeeeeeeeeeeffffffffff', 'p20261110', 'partition removed');
CALL tap.log_count_is(NULL, NULL, 'error', 0, 'still no error');

CALL tap.finish();
