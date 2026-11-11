-- option helpers: _option_keys, _option_bool, _option_int (accepted values, defaults, bounds, exact messages)
CALL tap.plan(33);

-- _option_keys
CALL tap.lives_ok('CALL partman._option_keys(NULL, ''a,b'')', 'keys: NULL options are fine');
CALL tap.lives_ok('CALL partman._option_keys(''{}'', ''a,b'')', 'keys: empty object is fine');
CALL tap.lives_ok('CALL partman._option_keys(''{"a":1,"b":2}'', ''a,b'')', 'keys: all keys allowed');
CALL tap.throws_ok('CALL partman._option_keys(''{"a":1,"c":2}'', ''a,b'')', '^partman: unknown option c$', 'keys: unknown key named in the message');
CALL tap.throws_ok('CALL partman._option_keys(''{"A":1}'', ''a,b'')', '^partman: unknown option A$', 'keys: matching is case sensitive');
CALL tap.throws_ok('CALL partman._option_keys(''{"kkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkk":1}'', ''a,b'')', '^partman: unknown option k{40}$', 'keys: long key cut to 40 characters');
CALL tap.throws_ok('CALL partman._option_keys(''{"a,b":1}'', ''a,b'')', '^partman: unknown option a,b$', 'keys: a key spanning two allowed names is refused');
CALL tap.throws_ok('CALL partman._option_keys(''[1]'', ''a,b'')', '^partman: options must be a JSON object$', 'keys: an array is refused');

-- _option_bool: p_default, p_onoff
CALL partman._option_bool('{}', 'k', 1, 0, @o);
CALL tap.`is`(@o, '1', 'bool: missing key gives the default 1');
CALL partman._option_bool(NULL, 'k', 0, 0, @o);
CALL tap.`is`(@o, '0', 'bool: NULL options give the default 0');
CALL partman._option_bool('{"k":true}', 'k', 0, 0, @o);
CALL tap.`is`(@o, '1', 'bool: true');
CALL partman._option_bool('{"k":false}', 'k', 1, 0, @o);
CALL tap.`is`(@o, '0', 'bool: false');
CALL partman._option_bool('{"k":1}', 'k', 0, 0, @o);
CALL tap.`is`(@o, '1', 'bool: integer 1');
CALL partman._option_bool('{"k":0}', 'k', 1, 0, @o);
CALL tap.`is`(@o, '0', 'bool: integer 0');
CALL partman._option_bool('{"k":"on"}', 'k', 0, 1, @o);
CALL tap.`is`(@o, '1', 'bool: on with p_onoff');
CALL partman._option_bool('{"k":"OFF"}', 'k', 1, 1, @o);
CALL tap.`is`(@o, '0', 'bool: OFF with p_onoff, case folded');
CALL tap.throws_ok('CALL partman._option_bool(''{"k":"on"}'', ''k'', 0, 0, @o)', '^partman: option k must be true, false, 1 or 0$', 'bool: on refused without p_onoff');
CALL tap.throws_ok('CALL partman._option_bool(''{"k":"maybe"}'', ''k'', 0, 1, @o)', '^partman: option k must be ''on'', ''off'', true, false, 1 or 0$', 'bool: other text refused with p_onoff');
CALL tap.throws_ok('CALL partman._option_bool(''{"k":2}'', ''k'', 0, 0, @o)', '^partman: option k must be true, false, 1 or 0$', 'bool: integer 2 refused');
CALL tap.throws_ok('CALL partman._option_bool(''{"k":"true"}'', ''k'', 0, 0, @o)', '^partman: option k must be true, false, 1 or 0$', 'bool: the string true is not a boolean');
CALL tap.throws_ok('CALL partman._option_bool(''{"k":null}'', ''k'', 0, 0, @o)', '^partman: option k must be true, false, 1 or 0$', 'bool: JSON null refused');

-- _option_int: p_default, p_min, p_max, p_nullable
CALL partman._option_int('{}', 'k', 7, 1, 10, 0, @o);
CALL tap.`is`(@o, '7', 'int: missing key gives the default');
CALL partman._option_int('{"k":5}', 'k', 7, 1, 10, 0, @o);
CALL tap.`is`(@o, '5', 'int: value in range');
CALL partman._option_int('{"k":1}', 'k', 7, 1, 10, 0, @o);
CALL tap.`is`(@o, '1', 'int: lower bound is inclusive');
CALL partman._option_int('{"k":10}', 'k', 7, 1, 10, 0, @o);
CALL tap.`is`(@o, '10', 'int: upper bound is inclusive');
CALL partman._option_int('{"k":-3}', 'k', 7, -5, 5, 0, @o);
CALL tap.`is`(@o, '-3', 'int: negative value in a negative range');
CALL tap.throws_ok('CALL partman._option_int(''{"k":0}'', ''k'', 7, 1, 10, 0, @o)', '^partman: option k must be an integer from 1 to 10$', 'int: below the minimum');
CALL tap.throws_ok('CALL partman._option_int(''{"k":11}'', ''k'', 7, 1, 10, 0, @o)', '^partman: option k must be an integer from 1 to 10$', 'int: above the maximum');
CALL tap.throws_ok('CALL partman._option_int(''{"k":"5"}'', ''k'', 7, 1, 10, 0, @o)', '^partman: option k must be an integer from 1 to 10$', 'int: a string is refused');
CALL tap.throws_ok('CALL partman._option_int(''{"k":1.5}'', ''k'', 7, 1, 10, 0, @o)', '^partman: option k must be an integer from 1 to 10$', 'int: a fraction is refused');
CALL partman._option_int('{"k":null}', 'k', 7, 1, 10, 1, @o);
CALL tap.ok(@o IS NULL, 'int: JSON null gives NULL when nullable');
CALL tap.throws_ok('CALL partman._option_int(''{"k":null}'', ''k'', 7, 1, 10, 0, @o)', '^partman: option k must be an integer from 1 to 10$', 'int: JSON null refused when not nullable');
CALL tap.throws_ok('CALL partman._option_int(''{"k":"x"}'', ''k'', 7, 1, 10, 1, @o)', '^partman: option k must be an integer from 1 to 10 or null$', 'int: nullable adds "or null" to the message');
CALL tap.finish();
