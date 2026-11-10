-- _split_name: the one parser for qualified table names (brief 17). No schemas are needed.
-- Accepted forms assert the schema and the table; refused forms assert that both OUT values are NULL.
-- _config_id returns NULL for a name that does not parse, and every qualified-name parameter holds 261 characters.
--
-- Plan: 15 accepted cases x 2 = 30, 15 refused cases x 1 = 15, _config_id and lengths = 5; total 50.
CALL tap.plan(50);

-- accepted
CALL partman._split_name('a.b', @s, @t);
CALL tap.`is`(@s, 'a', 'a.b: schema');
CALL tap.`is`(@t, 'b', 'a.b: table');

CALL partman._split_name('`a`.`b`', @s, @t);
CALL tap.`is`(@s, 'a', 'both quoted: schema');
CALL tap.`is`(@t, 'b', 'both quoted: table');

CALL partman._split_name('`a`.b', @s, @t);
CALL tap.`is`(@s, 'a', 'quoted schema, plain table: schema');
CALL tap.`is`(@t, 'b', 'quoted schema, plain table: table');

CALL partman._split_name('a.`b`', @s, @t);
CALL tap.`is`(@s, 'a', 'plain schema, quoted table: schema');
CALL tap.`is`(@t, 'b', 'plain schema, quoted table: table');

CALL partman._split_name('`a.b`.`c`', @s, @t);
CALL tap.`is`(@s, 'a.b', 'dot in the schema: schema');
CALL tap.`is`(@t, 'c', 'dot in the schema: table');

CALL partman._split_name('`a`.`b.c`', @s, @t);
CALL tap.`is`(@s, 'a', 'dot in the table: schema');
CALL tap.`is`(@t, 'b.c', 'dot in the table: table');

CALL partman._split_name('`a.b`.`c.d`', @s, @t);
CALL tap.`is`(@s, 'a.b', 'dot in both: schema');
CALL tap.`is`(@t, 'c.d', 'dot in both: table');

CALL partman._split_name('`s`.`t``x`', @s, @t);
CALL tap.`is`(@s, 's', 'doubled backtick in the table: schema');
CALL tap.`is`(@t, 't`x', 'doubled backtick in the table: table');

CALL partman._split_name('`s``q`.`t`', @s, @t);
CALL tap.`is`(@s, 's`q', 'doubled backtick in the schema: schema');
CALL tap.`is`(@t, 't', 'doubled backtick in the schema: table');

CALL partman._split_name('`a``.``b`.`c`', @s, @t);
CALL tap.`is`(@s, 'a`.`b', 'doubled backticks around a dot: schema');
CALL tap.`is`(@t, 'c', 'doubled backticks around a dot: table');

CALL partman._split_name('`o''q`.`t''1`', @s, @t);
CALL tap.`is`(@s, 'o''q', 'single quote in the schema: schema');
CALL tap.`is`(@t, 't''1', 'single quote in the table: table');

CALL partman._split_name('my db.my table', @s, @t);
CALL tap.`is`(@s, 'my db', 'spaces kept, unquoted: schema');
CALL tap.`is`(@t, 'my table', 'spaces kept, unquoted: table');

CALL partman._split_name('`ação`.`tábua`', @s, @t);
CALL tap.`is`(@s, 'ação', 'accents: schema');
CALL tap.`is`(@t, 'tábua', 'accents: table');

SET @n = REPEAT('x', 64);
SET @arg = CONCAT('`', @n, '`.`', @n, '`');
CALL partman._split_name(@arg, @s, @t);
CALL tap.ok(@s = @n, '64 character schema is accepted');
CALL tap.ok(@t = @n, '64 character table is accepted');

SET @n = REPEAT('`', 64);
SET @arg = CONCAT('`', REPLACE(@n, '`', '``'), '`.`', REPLACE(@n, '`', '``'), '`');
CALL partman._split_name(@arg, @s, @t);
CALL tap.ok(@s = @n, 'worst case, 261 characters: schema');
CALL tap.ok(@t = @n, 'worst case, 261 characters: table');

-- refused: both OUT values are NULL
CALL partman._split_name(NULL, @s, @t);
CALL tap.query_is('SELECT @s IS NULL AND @t IS NULL', '1', 'refused: NULL');

CALL partman._split_name('', @s, @t);
CALL tap.query_is('SELECT @s IS NULL AND @t IS NULL', '1', 'refused: empty text');

CALL partman._split_name('.', @s, @t);
CALL tap.query_is('SELECT @s IS NULL AND @t IS NULL', '1', 'refused: a lone dot');

CALL partman._split_name('a.', @s, @t);
CALL tap.query_is('SELECT @s IS NULL AND @t IS NULL', '1', 'refused: empty table');

CALL partman._split_name('.b', @s, @t);
CALL tap.query_is('SELECT @s IS NULL AND @t IS NULL', '1', 'refused: empty schema');

CALL partman._split_name('a', @s, @t);
CALL tap.query_is('SELECT @s IS NULL AND @t IS NULL', '1', 'refused: one part, no dot');

CALL partman._split_name('a.b.c', @s, @t);
CALL tap.query_is('SELECT @s IS NULL AND @t IS NULL', '1', 'refused: three unquoted parts');

CALL partman._split_name('`a`.`b`x', @s, @t);
CALL tap.query_is('SELECT @s IS NULL AND @t IS NULL', '1', 'refused: text after the closing backtick of the table');

CALL partman._split_name('`a`x.`b`', @s, @t);
CALL tap.query_is('SELECT @s IS NULL AND @t IS NULL', '1', 'refused: text after the closing backtick of the schema');

CALL partman._split_name('`a.b', @s, @t);
CALL tap.query_is('SELECT @s IS NULL AND @t IS NULL', '1', 'refused: unterminated quote in the schema');

CALL partman._split_name('`a`.`b', @s, @t);
CALL tap.query_is('SELECT @s IS NULL AND @t IS NULL', '1', 'refused: unterminated quote in the table');

CALL partman._split_name('``.`b`', @s, @t);
CALL tap.query_is('SELECT @s IS NULL AND @t IS NULL', '1', 'refused: empty quoted schema');

CALL partman._split_name('`a`.``', @s, @t);
CALL tap.query_is('SELECT @s IS NULL AND @t IS NULL', '1', 'refused: empty quoted table');

CALL partman._split_name('`a`.`b`.`c`', @s, @t);
CALL tap.query_is('SELECT @s IS NULL AND @t IS NULL', '1', 'refused: three quoted parts');

CALL partman._split_name(CONCAT(REPEAT('x', 65), '.t'), @s, @t);
CALL tap.query_is('SELECT @s IS NULL AND @t IS NULL', '1', 'refused: schema of 65 characters');

-- _config_id and lengths
-- A routine that also takes p_schema receives the two names apart, so its p_table is a bare name of 64.
CALL tap.query_is('SELECT partman._config_id(''a'') IS NULL', '1', '_config_id: a name without a dot gives NULL');
CALL tap.query_is('SELECT partman._config_id(''`a.b'') IS NULL', '1', '_config_id: an unterminated quote gives NULL');
CALL tap.query_is('SELECT partman._config_id(NULL) IS NULL', '1', '_config_id: NULL gives NULL');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARAMETERS WHERE SPECIFIC_SCHEMA = ''partman'' AND PARAMETER_NAME IN (''p_table'', ''p_source_table'', ''p_target_table'') AND CHARACTER_MAXIMUM_LENGTH < 261 AND (SPECIFIC_NAME, ROUTINE_TYPE) NOT IN (SELECT SPECIFIC_NAME, ROUTINE_TYPE FROM information_schema.PARAMETERS WHERE SPECIFIC_SCHEMA = ''partman'' AND PARAMETER_NAME = ''p_schema'')', '0', 'no qualified-name parameter is shorter than 261');
CALL tap.query_is('SELECT COUNT(*) >= 24 FROM information_schema.PARAMETERS WHERE SPECIFIC_SCHEMA = ''partman'' AND PARAMETER_NAME IN (''p_table'', ''p_source_table'', ''p_target_table'')', '1', 'the check above looks at all 24 parameters');

CALL tap.finish();
