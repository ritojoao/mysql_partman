-- default_premake setting
CALL tap.plan(2);

CREATE TABLE t.dflt (id INT NOT NULL PRIMARY KEY);
UPDATE partman.part_settings SET value = '2' WHERE name = 'default_premake';
CALL tap.lives_ok('CALL partman.create_parent(''t.dflt'', ''id'', ''id'', ''10'', NULL)', 'create_parent with NULL premake');
UPDATE partman.part_settings SET value = '4' WHERE name = 'default_premake';
CALL tap.partitions_are('t', 'dflt', 'p0,p10,p20,pmax', 'current + 2 + pmax');

CALL tap.finish();
