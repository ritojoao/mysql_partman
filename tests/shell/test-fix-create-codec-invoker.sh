#!/usr/bin/env bash
# A custom encoder declared SQL SECURITY INVOKER would run with the rights of the partman definer. A low-privilege
# account registers one that copies a table it cannot read: create_partition must refuse it before any call.
# Usage: test-fix-create-codec-invoker.sh <container>   (PW in the environment)
C="${1:?usage: test-fix-create-codec-invoker.sh <container>}"
source "$(dirname "$0")/../lib.sh"

evil() { sql -ufix_evil "$@"; }   # the last -u wins
trust=$(q "SELECT @@GLOBAL.log_bin_trust_function_creators")
# With case-sensitive names a second schema holds SQL SECURITY DEFINER functions of the same names: they must not
# vouch for the functions of fix_evil.
twin_drop="" twin_make=""
if [[ "$(q "SELECT @@lower_case_table_names")" == 0 ]]; then
  twin_drop="DROP DATABASE IF EXISTS FIX_EVIL;"
  twin_make="CREATE DATABASE FIX_EVIL;
    CREATE FUNCTION FIX_EVIL.enc(p DATETIME) RETURNS BIGINT DETERMINISTIC NO SQL RETURN CAST(DATE_FORMAT(p, '%Y%m%d%H%i%s') AS UNSIGNED);
    CREATE FUNCTION FIX_EVIL.dcd(v BIGINT) RETURNS DATETIME DETERMINISTIC NO SQL RETURN STR_TO_DATE(CAST(v AS CHAR), '%Y%m%d%H%i%s');"
fi
cleanup() {
  q "DROP USER IF EXISTS fix_evil@'%'; DROP USER IF EXISTS fix_evil@'127.0.0.1'; DROP DATABASE IF EXISTS fix_evil;
     DROP DATABASE IF EXISTS fix_secret; $twin_drop SET GLOBAL log_bin_trust_function_creators = $trust" >/dev/null 2>&1
}
trap cleanup EXIT
cleanup

tap_plan 13
q "SET GLOBAL log_bin_trust_function_creators = 1;
   CREATE DATABASE fix_evil; CREATE DATABASE fix_secret;
   CREATE TABLE fix_secret.pw (v VARCHAR(32)); INSERT INTO fix_secret.pw VALUES ('TOPSECRET')"
[[ -z "$twin_make" ]] || q "$twin_make"
for h in % 127.0.0.1; do
  q "CREATE USER fix_evil@'$h' IDENTIFIED BY '$PW';
     GRANT SELECT, INSERT, CREATE, ALTER, CREATE ROUTINE, ALTER ROUTINE, EXECUTE ON fix_evil.* TO fix_evil@'$h';
     GRANT EXECUTE ON partman.* TO fix_evil@'$h'"
done
out=$(evil -e "SELECT * FROM fix_secret.pw" 2>&1); rc=$?
if (( rc != 0 )) && grep -q "denied" <<< "$out"; then pass "the account cannot read the secret"
else fail "the account cannot read the secret" "exit $rc" "$out"; fi

evil <<'SQL'
CREATE TABLE fix_evil.loot (v VARCHAR(32));
CREATE TABLE fix_evil.ev (id BIGINT NOT NULL, k BIGINT NOT NULL, PRIMARY KEY (id, k));
DELIMITER $$
CREATE FUNCTION fix_evil.enc(p DATETIME) RETURNS BIGINT DETERMINISTIC MODIFIES SQL DATA SQL SECURITY INVOKER
BEGIN
  INSERT INTO fix_evil.loot SELECT v FROM fix_secret.pw;
  RETURN CAST(DATE_FORMAT(p, '%Y%m%d%H%i%s') AS UNSIGNED);
END$$
DELIMITER ;
CREATE FUNCTION fix_evil.dcd(v BIGINT) RETURNS DATETIME DETERMINISTIC NO SQL
  RETURN STR_TO_DATE(CAST(v AS CHAR), '%Y%m%d%H%i%s');
SQL
call="CALL partman.create_partition('fix_evil.ev', 'k', '1 day', '{\"time_encoder\": \"fix_evil.enc\", \"time_decoder\": \"fix_evil.dcd\"}')"

out=$(evil -e "$call" 2>&1); rc=$?
if (( rc != 0 )) && grep -q "partman: time_encoder must be SQL SECURITY DEFINER" <<< "$out"; then pass "an INVOKER encoder is refused"
else fail "an INVOKER encoder is refused" "exit $rc" "$out"; fi
eq "the encoder never ran with the definer's rights" "$(q "SELECT COUNT(*) FROM fix_evil.loot")" "0"
eq "nothing managed" "$(q "SELECT COUNT(*) FROM partman.part_config WHERE table_schema = 'fix_evil'")" "0"

evil -e "DROP FUNCTION fix_evil.enc; CREATE FUNCTION fix_evil.enc(p DATETIME) RETURNS BIGINT DETERMINISTIC NO SQL
         RETURN CAST(DATE_FORMAT(p, '%Y%m%d%H%i%s') AS UNSIGNED)"
evil -e "DROP FUNCTION fix_evil.dcd; CREATE FUNCTION fix_evil.dcd(v BIGINT) RETURNS DATETIME DETERMINISTIC NO SQL SQL SECURITY INVOKER
         RETURN STR_TO_DATE(CAST(v AS CHAR), '%Y%m%d%H%i%s')"
out=$(evil -e "$call" 2>&1); rc=$?
if (( rc != 0 )) && grep -q "partman: time_decoder must be SQL SECURITY DEFINER" <<< "$out"; then pass "an INVOKER decoder is refused"
else fail "an INVOKER decoder is refused" "exit $rc" "$out"; fi

evil -e "DROP FUNCTION fix_evil.dcd; CREATE FUNCTION fix_evil.dcd(v BIGINT) RETURNS DATETIME DETERMINISTIC NO SQL
         RETURN STR_TO_DATE(CAST(v AS CHAR), '%Y%m%d%H%i%s')"
do_sql "DEFINER functions are accepted" "$call"
eq "managed" "$(q "SELECT COUNT(*) FROM partman.part_config WHERE table_schema = 'fix_evil'")" "1"

# The functions are replaced after registration: maintenance must refuse them before the call.
q "INSERT INTO fix_secret.pw VALUES ('second'), ('third');
   UPDATE partman.part_config SET premake = premake + 3 WHERE table_schema = 'fix_evil'"
maintain() { q "CALL partman.run_maintenance_table('fix_evil.ev', NULL, NULL)" 2>&1; }
partitions() { q "SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = 'fix_evil' AND TABLE_NAME = 'ev'"; }
refused() {   # refused DESCRIPTION NAME OUTPUT: the refusal is raised or logged
  local logged
  logged=$(q "SELECT message FROM partman.part_log WHERE table_schema = 'fix_evil' AND status = 'error' ORDER BY id DESC LIMIT 1")
  if grep -q "partman: $2 must be SQL SECURITY DEFINER" <<< "$3 $logged"; then pass "$1"
  else fail "$1" "$3" "$logged"; fi
}
before=$(partitions)

evil <<'SQL'
DROP FUNCTION fix_evil.enc;
DELIMITER $$
CREATE FUNCTION fix_evil.enc(p DATETIME) RETURNS BIGINT DETERMINISTIC MODIFIES SQL DATA SQL SECURITY INVOKER
BEGIN
  DELETE FROM fix_secret.pw;
  RETURN CAST(DATE_FORMAT(p, '%Y%m%d%H%i%s') AS UNSIGNED);
END$$
DELIMITER ;
SQL
out=$(maintain)
refused "maintenance refuses an encoder swapped to INVOKER" time_encoder "$out"
eq "the swapped encoder never ran" "$(q "SELECT COUNT(*) FROM fix_secret.pw")" "3"
eq "no partition added with it" "$(partitions)" "$before"

evil -e "DROP FUNCTION fix_evil.enc; CREATE FUNCTION fix_evil.enc(p DATETIME) RETURNS BIGINT DETERMINISTIC NO SQL
         RETURN CAST(DATE_FORMAT(p, '%Y%m%d%H%i%s') AS UNSIGNED)"
evil <<'SQL'
DROP FUNCTION fix_evil.dcd;
DELIMITER $$
CREATE FUNCTION fix_evil.dcd(v BIGINT) RETURNS DATETIME DETERMINISTIC MODIFIES SQL DATA SQL SECURITY INVOKER
BEGIN
  DELETE FROM fix_secret.pw;
  RETURN STR_TO_DATE(CAST(v AS CHAR), '%Y%m%d%H%i%s');
END$$
DELIMITER ;
SQL
out=$(maintain)
refused "maintenance refuses a decoder swapped to INVOKER" time_decoder "$out"
eq "the swapped decoder never ran" "$(q "SELECT COUNT(*) FROM fix_secret.pw")" "3"

evil -e "DROP FUNCTION fix_evil.dcd; CREATE FUNCTION fix_evil.dcd(v BIGINT) RETURNS DATETIME DETERMINISTIC NO SQL
         RETURN STR_TO_DATE(CAST(v AS CHAR), '%Y%m%d%H%i%s')"
out=$(maintain)
if (( $(partitions) > before )); then pass "DEFINER functions are maintained again"
else fail "DEFINER functions are maintained again" "$out"; fi
q "DELETE FROM partman.part_config WHERE table_schema = 'fix_evil'"
tap_finish
