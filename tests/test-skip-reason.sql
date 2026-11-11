-- _skip_reason: when scheduled maintenance must not run. The inputs are parameters because a test server has
-- no Group Replication cluster and cannot be made innodb_read_only: this covers the decision, not the reads
-- of @@innodb_read_only and performance_schema.replication_group_members in _run_maintenance.
CALL tap.plan(14);

CALL tap.is(partman._skip_reason(0, 0, 0, NULL), NULL, 'writable, not in a group: runs');
CALL tap.is(partman._skip_reason(NULL, NULL, NULL, NULL), NULL, 'unknown values do not skip');
CALL tap.matches(partman._skip_reason(1, 0, 0, NULL), '^server is read only', 'read_only skips');
CALL tap.matches(partman._skip_reason(0, 1, 0, NULL), '^server is read only', 'super_read_only skips');
CALL tap.matches(partman._skip_reason(0, 0, 1, NULL), '^server is read only', 'innodb_read_only skips (Aurora reader)');
CALL tap.is(partman._skip_reason(0, 0, 0, 'PRIMARY'), NULL, 'Group Replication PRIMARY runs');
CALL tap.is(partman._skip_reason(0, 0, 0, 'primary'), NULL, 'the role is not case sensitive');
CALL tap.matches(partman._skip_reason(0, 0, 0, 'SECONDARY'), '^Group Replication member is not PRIMARY \\(role secondary', 'Group Replication SECONDARY skips');
CALL tap.matches(partman._skip_reason(0, 0, 0, ''), 'not PRIMARY \\(role none', 'a member without a role (joining, recovering) skips');
CALL tap.matches(partman._skip_reason(1, 0, 0, 'PRIMARY'), '^server is read only', 'read only wins on a PRIMARY');
CALL tap.matches(partman._skip_reason(0, 0, 1, 'SECONDARY'), '^server is read only', 'read only is reported first');
CALL tap.ok(CHAR_LENGTH(partman._skip_reason(0, 0, 0, 'SECONDARY')) < 128, 'the message fits a log column');

-- this server is not in a group: nothing to read, so the group makes no decision
CALL tap.skip_mariadb(1, 'no Group Replication, no @@GLOBAL.server_uuid');
CALL tap.query_is('SELECT COUNT(*) FROM performance_schema.replication_group_members WHERE MEMBER_ID = @@GLOBAL.server_uuid', '0',
                  'a plain server has no row in replication_group_members');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'run_maintenance goes on as before');

CALL tap.finish();
