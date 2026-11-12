-- The command lines of create_partition with dry_run: _shell_quote (POSIX single quotes), _gh_ost_cmd,
-- _pt_osc_cmd and _spirit_cmd are tested as functions (the dry-run result set cannot be read from TAP; the shell test
-- tests/shell/test-dry-run-commands.sh reads the real result set). Expected values with a quote, a backslash
-- or a newline are written as HEX or with CHAR(39) to avoid escape counting.
CALL tap.plan(24);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;
DROP DATABASE IF EXISTS tdc;
DELETE FROM partman.part_config WHERE table_schema = 'tdc';
CREATE DATABASE tdc;

-- _shell_quote
CALL tap.query_is('SELECT partman._shell_quote(''abc'')', CONCAT(CHAR(39), 'abc', CHAR(39)), 'quote: plain word');
CALL tap.query_is('SELECT partman._shell_quote('''')', CONCAT(CHAR(39), CHAR(39)), 'quote: empty text');
CALL tap.query_is('SELECT partman._shell_quote(''a b'')', CONCAT(CHAR(39), 'a b', CHAR(39)), 'quote: space');
CALL tap.query_is('SELECT HEX(partman._shell_quote(''it''''s''))', '276974275C27277327', 'quote: single quote becomes quote backslash quote quote');
CALL tap.query_is('SELECT HEX(partman._shell_quote(CONCAT(''a'', CHAR(92), ''b'')))', '27615C6227', 'quote: backslash kept');
CALL tap.query_is('SELECT HEX(partman._shell_quote(CONCAT(''x'', CHAR(96), ''y'')))', '2778607927', 'quote: backtick kept');
CALL tap.query_is('SELECT HEX(partman._shell_quote(CONCAT(''a'', CHAR(10), ''b'')))', '27610A6227', 'quote: newline kept');
CALL tap.query_is('SELECT partman._shell_quote(NULL) IS NULL', '1', 'quote: NULL gives NULL');
CALL tap.query_is('SELECT HEX(partman._shell_quote(CONCAT(CHAR(39), CHAR(39))))', '27275C2727275C272727', 'quote: two single quotes');

-- _gh_ost_cmd
CALL tap.query_is('SELECT partman._gh_ost_cmd(''tdr'', ''t'', ''PARTITION BY HASH(`id`) PARTITIONS 4'')',
                  'gh-ost --database=''tdr'' --table=''t'' --alter=''PARTITION BY HASH(`id`) PARTITIONS 4'' --execute', 'gh-ost: plain names');
CALL tap.query_is('SELECT HEX(partman._gh_ost_cmd(CONCAT(''o'', CHAR(39), ''q''), ''my t'', ''X''))',
                  HEX(CONCAT('gh-ost --database=', CHAR(39), 'o', CHAR(39), CHAR(92), CHAR(39), CHAR(39), 'q', CHAR(39), ' --table=', CHAR(39), 'my t', CHAR(39), ' --alter=', CHAR(39), 'X', CHAR(39), ' --execute')),
                  'gh-ost: quote in schema, space in table');
CALL tap.query_is('SELECT partman._gh_ost_cmd(''tdr'', ''t'', NULL) IS NULL', '1', 'gh-ost: NULL clause gives NULL');

-- _pt_osc_cmd
CALL tap.query_is('SELECT partman._pt_osc_cmd(''tdr'', ''t'', ''X'')',
                  'pt-online-schema-change --alter ''X'' ''D=tdr,t=t'' --execute', 'pt-osc: plain names');
CALL tap.query_is('SELECT partman._pt_osc_cmd(''my db'', ''my t'', ''X'')',
                  'pt-online-schema-change --alter ''X'' ''D=my db,t=my t'' --execute', 'pt-osc: spaces');
CALL tap.query_is('SELECT partman._pt_osc_cmd(''tdr'', ''a,b'', ''X'') IS NULL', '1', 'pt-osc: comma in table gives NULL');
CALL tap.query_is('SELECT partman._pt_osc_cmd(''a,b'', ''t'', ''X'') IS NULL', '1', 'pt-osc: comma in schema gives NULL');
CALL tap.query_is('SELECT partman._pt_osc_cmd(NULL, ''t'', ''X'') IS NULL', '1', 'pt-osc: NULL schema gives NULL');

-- _spirit_cmd (the MariaDB branch is in create_partition, tested by the shell test)
CALL tap.query_is('SELECT partman._spirit_cmd(''tdr'', ''t'', ''PARTITION BY HASH(`id`) PARTITIONS 4'')',
                  'spirit --host=''<host:port>'' --username=''<user>'' --password=''<password>'' --database=''tdr'' --table=''t'' --alter=''PARTITION BY HASH(`id`) PARTITIONS 4''', 'spirit: plain names');
CALL tap.query_is('SELECT HEX(partman._spirit_cmd(CONCAT(''o'', CHAR(39), ''q''), ''my t'', ''X''))',
                  HEX(CONCAT('spirit --host=''<host:port>'' --username=''<user>'' --password=''<password>'' --database=', CHAR(39), 'o', CHAR(39), CHAR(92), CHAR(39), CHAR(39), 'q', CHAR(39), ' --table=', CHAR(39), 'my t', CHAR(39), ' --alter=', CHAR(39), 'X', CHAR(39))),
                  'spirit: quote in schema, space in table');
CALL tap.query_is('SELECT partman._spirit_cmd(''tdr'', ''t'', NULL) IS NULL', '1', 'spirit: NULL clause gives NULL');
CALL tap.query_is('SELECT partman._spirit_cmd(NULL, ''t'', ''X'') IS NULL', '1', 'spirit: NULL schema gives NULL');
CALL tap.query_is('SELECT partman._spirit_cmd(''tdr'', ''a,b'', ''X'') LIKE ''%--table=''''a,b'''' %''', '1', 'spirit: a comma in the name is kept');

-- end to end: names that need quoting
CREATE TABLE tdc.`my t` (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL tap.lives_ok('CALL partman.create_partition(''`tdc`.`my t`'', ''created_at'', ''1 day'', ''{"premake": 2, "dry_run": true}'')',
                  'dry run on a table whose names need quoting');

-- a dry run keeps the error of a broken table in its run (the result set lists status dry_run, error and alert)
CREATE TABLE tdc.gone (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_parent('tdc.gone', 'created_at', 'time', '1 day', 2);
DROP TABLE tdc.gone;
CALL partman.run_maintenance_table('tdc.gone', NULL, TRUE);
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''gone'' AND action = ''maintenance'' AND status = ''error''
                    AND run_id IS NOT NULL AND (message LIKE ''%errno%'' OR message LIKE ''%unexpected layout%'')',
                  '1', 'dry run of a broken table: error row in the run, listed by the result set');

-- cleanup
DELETE FROM partman.part_config WHERE table_schema = 'tdc';
DROP DATABASE IF EXISTS tdc;

CALL tap.finish();
