#!/usr/bin/env bash
# Check that two sets of Flyway migrations create the same PostgreSQL database.
#
#   reference = the original migrations, in /reference
#   candidate = the squashed migrations, in /candidate
#
# How it works:
#   1. Create an empty database and run the reference migrations.
#   2. Create another empty database and run the candidate migrations.
#   3. Export both databases to text files and compare the files.
#
# Exit codes: 0 = same, 1 = different, 2 = the check could not finish.

# Stop at the first error instead of continuing with incomplete results.
set -Eeuo pipefail

# Sort text the same way on every computer.
export LC_ALL=C

# PostgreSQL runs inside this container.
export PGHOST=127.0.0.1

# Temporary files. They disappear with the container.
work_dir=$(mktemp -d)
log_file="$work_dir/output.log"

# Table where Flyway records which migrations it has run. The two sets contain
# different files, so this table always differs and is left out of the comparison.
history_table="\"$FLYWAY_DEFAULT_SCHEMA\".\"$FLYWAY_TABLE\""

# Print an error and stop.
fail() {
  echo "ERROR: $1" >&2
  exit 2
}

# Report any command that fails unexpectedly.
trap 'fail "Command failed on line $LINENO."' ERR

# Print the output of the failed program first, then the error.
fail_with_log() {
  cat "$log_file" >&2
  fail "$1"
}

# Create and start a new, empty PostgreSQL database.
# In the functions below, $1 is "reference" or "candidate".
start_database() {
  local database=$1
  export PGDATA="$work_dir/$database-database"

  initdb --auth=trust --encoding=UTF8 --locale=C.UTF-8 > /dev/null

  # fsync=off: faster, and safe because the database is only temporary.
  # max_locks_per_transaction: the export locks every table at once, so projects
  # with thousands of tables need a higher limit.
  local options="-k $work_dir -h $PGHOST -c fsync=off -c max_locks_per_transaction=1024"
  if ! pg_ctl start --silent --wait --log="$log_file" --options="$options"; then
    fail_with_log "PostgreSQL did not start for $database."
  fi
}

# Run the migrations with Flyway.
apply_migrations() {
  local database=$1

  if ! /flyway/flyway \
      -url="jdbc:postgresql://$PGHOST/postgres" \
      -user=postgres \
      -locations="filesystem:/$database" \
      -validateMigrationNaming=true \
      migrate > "$log_file" 2>&1; then
    fail_with_log "Flyway failed for $database."
  fi

  # Make sure that Flyway found some migrations. Otherwise, two empty databases
  # would be reported as a match. SQL_BASELINE is a migration named B1__name.sql.
  local count
  count=$(psql --no-psqlrc --tuples-only --no-align --command="
    SELECT count(*) FROM $history_table WHERE type IN ('SQL', 'SQL_BASELINE')")
  if [[ $count == 0 ]]; then
    fail "No SQL migrations found for $database."
  fi
  echo "$database: $count migrations applied"
}

# Sort the rows of each table, because their order does not matter.
#
# An export contains the rows of a table between these two lines:
#   COPY public.users (id, email) FROM stdin;
#   \.
# Only the lines between them are sorted. Everything else stays as it is.
sort_table_rows() {
  awk '
    # End of a table: print its sorted rows.
    in_table && $0 == "\\." {
      if (has_rows && close("sort") != 0) exit 1
      in_table = 0
      has_rows = 0
    }
    # A row: send it to sort.
    in_table {
      print | "sort"
      has_rows = 1
      next
    }
    # Any other line: print it unchanged.
    { print }
    # Start of a table: the next lines are rows.
    /^COPY .* FROM stdin;$/ {
      fflush()
      in_table = 1
    }
  '
}

# Export the database to two text files: one for the schema, one for the data.
export_database() {
  local database=$1
  local schema_file="$work_dir/$database.schema"
  local data_file="$work_dir/$database.data"

  # Newer PostgreSQL versions add a random key to every export, which would look
  # like a difference. Use the same key for both databases.
  local fixed_key=()
  if [[ $(pg_dump --help) == *--restrict-key* ]]; then
    fixed_key=(--restrict-key=validator)
  fi

  # Schema: roles, tables, indexes, functions, permissions and settings.
  pg_dumpall "${fixed_key[@]}" --roles-only --no-role-passwords > "$schema_file"
  pg_dump "${fixed_key[@]}" --exclude-table="$history_table" --schema-only --create >> "$schema_file"

  # Data: table rows and the current values of sequences.
  pg_dump "${fixed_key[@]}" --exclude-table="$history_table" --data-only | sort_table_rows > "$data_file"
}

# Do all steps for one set of migrations.
build_database() {
  local database=$1
  start_database "$database"
  apply_migrations "$database"
  export_database "$database"
  pg_ctl stop --silent --wait --mode=fast
}

# Compare one exported file, "schema" or "data", from both databases.
# Return 1 and print the differences if they are not the same.
compare() {
  local part=$1
  local reference_file="$work_dir/reference.$part"
  local candidate_file="$work_dir/candidate.$part"

  if cmp --silent "$reference_file" "$candidate_file"; then
    echo "$part: PASS"
    return 0
  fi

  echo "$part: FAIL (- reference, + candidate)"
  # diff also returns an error code when files differ, which is expected here.
  diff --unified --label=reference --label=candidate "$reference_file" "$candidate_file" || true
  return 1
}

# --- The script starts here ---

# Comparing a directory with itself would always pass.
if [[ /reference -ef /candidate ]]; then
  fail "Both paths point to the same directory."
fi

build_database reference
build_database candidate

# Compare both parts, even if the first one is different.
result=0
compare schema || result=1
compare data || result=1
exit "$result"
