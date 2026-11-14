#!/usr/bin/env bash
# SHOW CREATE TABLE of a managed table: an index added with ALTER TABLE ... ADD INDEX is listed once, before the partition
# list, and the partitions that run_maintenance creates later are listed with it (indexes are local to each partition and
# defined once for the table). Usage: test-idx-show-create.sh <container>   (PW in the environment)
C="${1:?usage: test-idx-show-create.sh <container>}"
source "$(dirname "$0")/../lib.sh"

tap_plan 8

q "SET @partman_quiet = 1; CALL tap.set_now('2026-11-10 12:00:00');
   CREATE TABLE t.events (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, user_id INT NOT NULL, PRIMARY KEY (id, created_at));
   CALL partman.create_parent('t.events', 'created_at', 'time', '1 day', 3);
   ALTER TABLE t.events ADD INDEX ix_user (user_id);" >/dev/null
ddl() { q "SHOW CREATE TABLE t.events" | sed 's/\\n/\n/g'; }

d=$(ddl)
eq "ix_user is in SHOW CREATE TABLE once" "$(grep -c 'KEY `ix_user` (`user_id`)' <<< "$d")" "1"
eq "the index line comes before the partition clause" \
   "$(awk '/KEY `ix_user`/ {k=NR} /PARTITION BY/ {p=NR} END {print (k > 0 && p > k) ? "before" : "after"}' <<< "$d")" "before"
eq "five partitions listed (4 days + pmax)" "$(grep -c 'PARTITION `\?p[0-9m]' <<< "$d")" "5"

q "SET @partman_quiet = 1; CALL tap.set_now('2026-11-12 12:00:00'); CALL partman.run_maintenance();" >/dev/null
d=$(ddl)
eq "after run_maintenance: ix_user still once" "$(grep -c 'KEY `ix_user` (`user_id`)' <<< "$d")" "1"
eq "after run_maintenance: seven partitions listed" "$(grep -c 'PARTITION `\?p[0-9m]' <<< "$d")" "7"
eq "the new partition is in the DDL" "$(grep -c 'p20261115' <<< "$d")" "1"
eq "the index is defined in no partition clause (no per-partition INDEX DIRECTORY or KEY text)" \
   "$(grep 'PARTITION' <<< "$d" | grep -c 'KEY')" "0"
eq "the table keeps its PRIMARY KEY with the control column" "$(grep -c 'PRIMARY KEY (`id`,`created_at`)' <<< "$d")" "1"

tap_finish
