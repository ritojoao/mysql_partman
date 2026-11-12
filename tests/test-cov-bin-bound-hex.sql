-- _bin_bound_hex: a BINARY(16) bound as information_schema shows it (hex on MySQL; hex or a quoted string on MariaDB)
-- to its 32 hex digits, and the bounds of a real table read back on this server.
-- Plan: 12 assertions.
CALL tap.plan(12);

CALL tap.ok(partman._bin_bound_hex(NULL) IS NULL, 'NULL gives NULL');
CALL tap.`is`(partman._bin_bound_hex('_binary 0x019b00000000700000000000000000aa'), '019B00000000700000000000000000AA', 'hex with _binary 0x');
CALL tap.`is`(partman._bin_bound_hex('X''019B00000000700000000000000000AA'''), '019B00000000700000000000000000AA', 'hex as X''...''');
CALL tap.`is`(partman._bin_bound_hex(CONCAT('''', CHAR(31), REPEAT('\\0', 15), '''')), '1F000000000000000000000000000000', 'string: one raw byte and fifteen \\0');
CALL tap.`is`(partman._bin_bound_hex(CONCAT('''A\\n\\r\\\\''''', _utf8mb4 X'C3A9', 'BBBBBBBBB''')), '410A0D5C27C3A9424242424242424242', 'string: \\n, \\r, \\\\, doubled quote and a two-byte character');
CALL tap.ok(partman._bin_bound_hex('''ABC''') IS NULL, 'string of 3 bytes gives NULL');
CALL tap.ok(partman._bin_bound_hex('MAXVALUE') IS NULL, 'MAXVALUE gives NULL');
CALL tap.ok(partman._bin_bound_hex('_binary 0x019b') IS NULL, 'short hex gives NULL');

-- the bounds of a real table, whatever form this server shows them in
CREATE TABLE t.bbh (id BINARY(16) NOT NULL, PRIMARY KEY (id))
  PARTITION BY RANGE COLUMNS (id) (
    PARTITION p0 VALUES LESS THAN (X'019B0000000070000000000000000000'),
    PARTITION p1 VALUES LESS THAN (X'0A275C00410000000000000000000000'),
    PARTITION p2 VALUES LESS THAN (X'1F000000000000000000000000000000'),
    PARTITION p3 VALUES LESS THAN (X'20C3A900000000000000000000000000'),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL tap.query_is('SELECT partman._bin_bound_hex(PARTITION_DESCRIPTION) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''bbh'' AND PARTITION_NAME = ''p0''',
                  '019B0000000070000000000000000000', 'table bound with a byte above 0x7F reads back');
CALL tap.query_is('SELECT partman._bin_bound_hex(PARTITION_DESCRIPTION) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''bbh'' AND PARTITION_NAME = ''p1''',
                  '0A275C00410000000000000000000000', 'table bound with newline, quote, backslash and zero bytes reads back');
CALL tap.query_is('SELECT partman._bin_bound_hex(PARTITION_DESCRIPTION) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''bbh'' AND PARTITION_NAME = ''p2''',
                  '1F000000000000000000000000000000', 'table bound of a uuid1-style instant reads back');
CALL tap.query_is('SELECT partman._bin_bound_hex(PARTITION_DESCRIPTION) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''bbh'' AND PARTITION_NAME = ''p3''',
                  '20C3A900000000000000000000000000', 'table bound with a two-byte utf8 character reads back');

DROP TABLE t.bbh;
CALL tap.finish();
