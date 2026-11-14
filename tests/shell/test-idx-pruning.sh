#!/usr/bin/env bash
# Partition pruning on a managed table: how many partitions EXPLAIN says a query touches, for the predicates DBAs
# write on big tables. The numbers are what MySQL 8.4 and MariaDB 11.4 report; where they differ the test says so.
# Sources: MySQL manual "Partition Pruning"; docs/best_practices.md ("Check pruning").
# Usage: test-idx-pruning.sh <container>   (PW in the environment)
C="${1:?usage: test-idx-pruning.sh <container>}"
source "$(dirname "$0")/../lib.sh"

tap_plan 48

# touched TZ SQL: how many partitions EXPLAIN lists for SQL under session time zone TZ (0 when none).
touched() {
  local tz="$1" stmt="$2" pre="EXPLAIN FORMAT=TRADITIONAL" list
  is_mariadb && pre="EXPLAIN PARTITIONS"
  list=$(q "SET SESSION time_zone='$tz'; $pre $stmt" | head -n 1 | cut -f4)
  if [[ -z "$list" || "$list" == NULL ]]; then echo 0; else tr ',' '\n' <<< "$list" | wc -l | tr -d ' '; fi
}
listed() {
  local tz="$1" stmt="$2" pre="EXPLAIN FORMAT=TRADITIONAL"
  is_mariadb && pre="EXPLAIN PARTITIONS"
  q "SET SESSION time_zone='$tz'; $pre $stmt" | head -n 1 | cut -f4
}
U='+00:00'

q "SET @partman_quiet = 1; CALL tap.set_now('2026-11-10 12:00:00');
   CREATE TABLE t.e (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, v INT, PRIMARY KEY (id, created_at), KEY ix_v (v));
   CALL partman.create_parent('t.e', 'created_at', 'time', '1 day', 5);
   INSERT INTO t.e (created_at, v) VALUES ('2026-11-10 08:00:00', 1), ('2026-11-11 08:00:00', 2), ('2026-11-12 08:00:00', 3), ('2026-11-13 08:00:00', 4);" >/dev/null
eq "setup: 5 premade days + the first + pmax = 7 partitions" \
   "$(q "SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = 'e'")" "7"

# ---- predicates on the control column ------------------------------------------------------------------
eq "range of one day: 1 partition" "$(touched $U "SELECT * FROM t.e WHERE created_at >= '2026-11-11' AND created_at < '2026-11-12'")" "1"
eq "range names the right partition" "$(listed $U "SELECT * FROM t.e WHERE created_at >= '2026-11-11' AND created_at < '2026-11-12'")" "p20261111"
eq "BETWEEN inside one day: 1 partition" "$(touched $U "SELECT * FROM t.e WHERE created_at BETWEEN '2026-11-11' AND '2026-11-11 23:59:59'")" "1"
eq "equality: 1 partition" "$(touched $U "SELECT * FROM t.e WHERE created_at = '2026-11-11 08:00:00'")" "1"
eq "range of three days: 3 partitions" "$(touched $U "SELECT * FROM t.e WHERE created_at >= '2026-11-11' AND created_at < '2026-11-14'")" "3"
eq "open range from a date: that day, the days after it and pmax" "$(touched $U "SELECT * FROM t.e WHERE created_at >= '2026-11-13'")" "4"
eq "literal arithmetic on the constant side still prunes: 1 partition" \
   "$(touched $U "SELECT * FROM t.e WHERE created_at >= '2026-11-10' + INTERVAL 1 DAY AND created_at < '2026-11-10' + INTERVAL 2 DAY")" "1"
eq "IN with two values: 2 partitions" "$(listed $U "SELECT * FROM t.e WHERE created_at IN ('2026-11-11 08:00:00', '2026-11-13 08:00:00')")" "p20261111,p20261113"
eq "OR of two ranges: the two ends only (first, last days and pmax)" "$(listed $U "SELECT * FROM t.e WHERE created_at < '2026-11-11' OR created_at >= '2026-11-14'")" "p20261110,p20261114,p20261115,pmax"
eq "OR with a column that is not the key: no pruning, all 7" "$(touched $U "SELECT * FROM t.e WHERE created_at >= '2026-11-11' AND created_at < '2026-11-12' OR v = 1")" "7"
eq "a number compared with the DATETIME column: still prunes from that day (6 partitions)" "$(touched $U "SELECT * FROM t.e WHERE created_at >= 20261111")" "6"
eq "IS NULL goes to the lowest partition (1)" "$(listed $U "SELECT * FROM t.e WHERE created_at IS NULL")" "p20261110"
eq "no predicate on the key: all 7" "$(touched $U "SELECT * FROM t.e ORDER BY created_at DESC LIMIT 1")" "7"
eq "predicate on another column only: all 7" "$(touched $U "SELECT * FROM t.e WHERE v = 2")" "7"

# ---- a function around the column ---------------------------------------------------------------------
eq "YEAR(col) = 2026: no pruning, all 7" "$(touched $U "SELECT * FROM t.e WHERE YEAR(created_at) = 2026")" "7"
if is_mariadb && [ "$(q "SELECT SUBSTRING_INDEX(VERSION(), '.', 1)")" -ge 11 ]; then
  eq "MariaDB 11+: DATE(col) = const is rewritten to a range and prunes: 1" "$(touched $U "SELECT * FROM t.e WHERE DATE(created_at) = '2026-11-11'")" "1"
else
  eq "MySQL and MariaDB 10.x: DATE(col) = const does not prune: all 7" "$(touched $U "SELECT * FROM t.e WHERE DATE(created_at) = '2026-11-11'")" "7"
fi
eq "DATE_FORMAT(col, ...) does not prune on either server: all 7" "$(touched $U "SELECT * FROM t.e WHERE DATE_FORMAT(created_at, '%Y-%m-%d') = '2026-11-11'")" "7"

# ---- prepared statement, DELETE and UPDATE, explicit partition ----------------------------------------
pre="EXPLAIN FORMAT=TRADITIONAL"; is_mariadb && pre="EXPLAIN PARTITIONS"
eq "prepared statement with parameters prunes at execute: p20261111" \
   "$(q "PREPARE s FROM '$pre SELECT * FROM t.e WHERE created_at >= ? AND created_at < ?'; SET @a = '2026-11-11', @b = '2026-11-12'; EXECUTE s USING @a, @b;" | head -n 1 | cut -f4)" "p20261111"
eq "EXPLAIN DELETE with a one-day range: 1 partition" "$(touched $U "DELETE FROM t.e WHERE created_at >= '2026-11-12' AND created_at < '2026-11-13'")" "1"
eq "EXPLAIN UPDATE with a one-day range: 1 partition" "$(touched $U "UPDATE t.e SET v = 9 WHERE created_at >= '2026-11-12' AND created_at < '2026-11-13'")" "1"
eq "EXPLAIN DELETE without a range on the key: all 7" "$(touched $U "DELETE FROM t.e WHERE v = 1")" "7"
q "DELETE FROM t.e WHERE created_at >= '2026-11-12' AND created_at < '2026-11-13'" >/dev/null
eq "the DELETE removed only that day's row" "$(q "SELECT COUNT(*) FROM t.e")" "3"
eq "and it came from that partition" "$(q "SELECT COUNT(*) FROM t.e PARTITION (p20261112)")" "0"

eq "PARTITION (p) selection: the partition holds its row" "$(q "SELECT COUNT(*) FROM t.e PARTITION (p20261111)")" "1"
eq "PARTITION (p) selection: EXPLAIN lists that partition only" "$(listed $U "SELECT * FROM t.e PARTITION (p20261111) WHERE v = 2")" "p20261111"
eq "PARTITION (p) with a predicate for another day finds nothing" "$(q "SELECT COUNT(*) FROM t.e PARTITION (p20261111) WHERE created_at >= '2026-11-13'")" "0"
eq "unknown partition name is server error 1735" "$(q "SELECT COUNT(*) FROM t.e PARTITION (pnope)" 2>&1 | grep -o 'ERROR 1735' | head -n 1)" "ERROR 1735"
out=$(q "INSERT INTO t.e PARTITION (p20261111) (created_at, v) VALUES ('2026-11-13 09:00:00', 5)" 2>&1)
eq "INSERT into a selected partition with a row of another day is error 1748 (MySQL and MariaDB)" "$(grep -o 'ERROR 1748' <<< "$out" | head -n 1)" "ERROR 1748"
eq "the refused insert wrote nothing" "$(q "SELECT COUNT(*) FROM t.e WHERE v = 5")" "0"

# ---- TIMESTAMP column: RANGE (UNIX_TIMESTAMP(col)), literals read in the session time zone ------------
q "SET SESSION time_zone = '+00:00'; SET @partman_quiet = 1; CALL tap.set_now('2026-11-10 12:00:00');
   CREATE TABLE t.ts (id BIGINT NOT NULL AUTO_INCREMENT, created_at TIMESTAMP NOT NULL, v INT, PRIMARY KEY (id, created_at));
   CALL partman.create_parent('t.ts', 'created_at', 'time', '1 day', 4);" >/dev/null
DAY="created_at >= '2026-11-11 00:00:00' AND created_at < '2026-11-12 00:00:00'"
eq "TIMESTAMP, session UTC: a one-day range touches 1 partition" "$(touched '+00:00' "SELECT * FROM t.ts WHERE $DAY")" "1"
eq "TIMESTAMP, session UTC: it is p20261111" "$(listed '+00:00' "SELECT * FROM t.ts WHERE $DAY")" "p20261111"
eq "TIMESTAMP, session +05:00: the same literals are 5 hours earlier in UTC and straddle two partitions" "$(listed '+05:00' "SELECT * FROM t.ts WHERE $DAY")" "p20261110,p20261111"
eq "TIMESTAMP, session +05:00: bounds given as FROM_UNIXTIME of the UTC day touch 1 partition" \
   "$(touched '+05:00' "SELECT * FROM t.ts WHERE created_at >= FROM_UNIXTIME(1794355200) AND created_at < FROM_UNIXTIME(1794441600)")" "1"
eq "TIMESTAMP: UNIX_TIMESTAMP(col) in the predicate does not prune: all 6" \
   "$(touched '+00:00' "SELECT * FROM t.ts WHERE UNIX_TIMESTAMP(created_at) >= 1794355200 AND UNIX_TIMESTAMP(created_at) < 1794441600")" "6"
if is_mariadb && [ "$(q "SELECT SUBSTRING_INDEX(VERSION(), '.', 1)")" -ge 11 ]; then
  eq "TIMESTAMP, MariaDB 11+: DATE(col) = const (session UTC) prunes: 1" "$(touched '+00:00' "SELECT * FROM t.ts WHERE DATE(created_at) = '2026-11-11'")" "1"
else
  eq "TIMESTAMP, MySQL and MariaDB 10.x: DATE(col) = const does not prune: all 6" "$(touched '+00:00' "SELECT * FROM t.ts WHERE DATE(created_at) = '2026-11-11'")" "6"
fi

# ---- pmax ----------------------------------------------------------------------------------------------
q "SET @partman_quiet = 1; CALL tap.set_now('2026-11-14 12:00:00');
   CREATE TABLE t.m (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
   CALL partman.create_parent('t.m', 'created_at', 'time', '1 day', 3);
   INSERT INTO t.m (created_at) VALUES ('2026-11-14 10:00:00'), ('2026-11-20 10:00:00');" >/dev/null
D20="created_at >= '2026-11-20' AND created_at < '2026-11-21'"
eq "pmax holds the row of a day without a partition" "$(q "SELECT COUNT(*) FROM t.m PARTITION (pmax)")" "1"
eq "a query for that day touches pmax only" "$(listed $U "SELECT * FROM t.m WHERE $D20")" "pmax"
eq "a query for a day with a partition does not touch pmax" "$(listed $U "SELECT * FROM t.m WHERE created_at >= '2026-11-14' AND created_at < '2026-11-15'")" "p20261114"
q "SET @partman_quiet = 1; CALL tap.set_now('2026-11-14 12:00:00'); CALL partman.run_maintenance();" >/dev/null
eq "maintenance splits pmax: the row left it" "$(q "SELECT COUNT(*) FROM t.m PARTITION (pmax)")" "0"
eq "the same query now touches the daily partition only" "$(listed $U "SELECT * FROM t.m WHERE $D20")" "p20261120"
eq "an open range from that day touches that partition and pmax" "$(listed $U "SELECT * FROM t.m WHERE created_at >= '2026-11-20'")" "p20261120,pmax"

# ---- a wide partition split by partition_gap_fill ----------------------------------------------------
q "SET @partman_quiet = 1; CALL tap.set_now('2026-11-10 12:00:00');
   CREATE TABLE t.g (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at))
     PARTITION BY RANGE COLUMNS(created_at) (PARTITION pold VALUES LESS THAN ('2026-11-01 00:00:00'),
       PARTITION pwide VALUES LESS THAN ('2026-11-05 00:00:00'), PARTITION pmax VALUES LESS THAN (MAXVALUE));
   CALL partman.create_partition('t.g', 'created_at', '1 day', '{\"premake\": 1}');
   INSERT INTO t.g (created_at) VALUES ('2026-11-03 10:00:00');" >/dev/null
D3="created_at >= '2026-11-03' AND created_at < '2026-11-04'"
eq "before gap fill a day inside the wide partition touches pwide" "$(listed $U "SELECT * FROM t.g WHERE $D3")" "pwide"
q "SET @partman_quiet = 1; CALL tap.set_now('2026-11-10 12:00:00'); CALL partman.partition_gap_fill('t.g', 0);" >/dev/null
eq "after gap fill the same day touches one daily partition" "$(listed $U "SELECT * FROM t.g WHERE $D3")" "p20261103"
eq "and its row is there" "$(q "SELECT COUNT(*) FROM t.g PARTITION (p20261103)")" "1"

# ---- the product's documentation agrees ---------------------------------------------------------------
DOC="$MPM_TESTS_DIR/../docs/best_practices.md"
eq "best_practices.md tells to read the partitions column of EXPLAIN" "$(grep -c 'partitions` column of `EXPLAIN`' "$DOC")" "1"
eq "best_practices.md: a function around the column means no pruning" "$(grep -c 'a function around the column' "$DOC")" "1"
eq "best_practices.md: only the partition key prunes" "$(grep -c 'Only the partition key prunes' "$DOC")" "1"

tap_finish
