#!/usr/bin/env bash
# A custom encoder declared SQL SECURITY INVOKER would run with the rights of the partman definer. A low-privilege
# account registers one that copies a table it cannot read: create_partition must refuse it before any call.
# Usage: test-fix-create-codec-invoker.sh <container>   (PW in the environment)
C="${1:?usage: test-fix-create-codec-invoker.sh <container>}"
source "$(dirname "$0")/../lib.sh"

evil() { sql -ufix_evil "$@"; }   # the last -u wins
trust=$(q "SELECT @@GLOBAL.log_bin_trust_function_creators")
cleanup() {
  q "DROP USER IF EXISTS fix_evil@'%'; DROP USER IF EXISTS fix_evil@'127.0.0.1'; DROP DATABASE IF EXISTS fix_evil;
     DROP DATABASE IF EXISTS fix_secret; SET GLOBAL log_bin_trust_function_creators = $trust" >/dev/null 2>&1
}
trap cleanup EXIT
cleanup

tap_plan 7
q "SET GLOBAL log_bin_trust_function_creators = 1;
   CREATE DATABASE fix_evil; CREATE DATABASE fix_secret;
   CREATE TABLE fix_secret.pw (v VARCHAR(32)); INSERT INTO fix_secret.pw VALUES ('TOPSECRET')"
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
q "DELETE FROM partman.part_config WHERE table_schema = 'fix_evil'"
tap_finish
