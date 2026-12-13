#!/usr/bin/env bash
# =============================================================================
#  Build the complete university_records database from scratch.
#
#  Works with ANY PostgreSQL 16+ server reachable through the usual libpq
#  environment variables (PGHOST, PGPORT, PGUSER, PGPASSWORD). The user must be
#  a superuser (or have CREATEDB + CREATEROLE) because the script creates the
#  database and the security roles.
#
#  Examples
#    PGHOST=localhost PGUSER=postgres ./scripts/build_database.sh
#    ./scripts/build_database.sh --container      # start a throw-away podman/docker
#                                                 # PostgreSQL 18 on 127.0.0.1:5433
#    ./scripts/build_database.sh --tests          # also run the test-suite and queries
# =============================================================================
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SQL="$ROOT/sql"
OUT="$ROOT/output"
DB=university_records
RUN_TESTS=0
USE_CONTAINER=0

for arg in "$@"; do
  case "$arg" in
    --tests)     RUN_TESTS=1 ;;
    --container) USE_CONTAINER=1 ;;
    *) echo "unknown option $arg" >&2; exit 2 ;;
  esac
done

if [[ $USE_CONTAINER -eq 1 ]]; then
  ENGINE=$(command -v podman || command -v docker)
  if ! "$ENGINE" ps --format '{{.Names}}' | grep -qx dbproject-pg; then
    "$ENGINE" rm -f dbproject-pg >/dev/null 2>&1 || true
    "$ENGINE" run -d --name dbproject-pg -e POSTGRES_PASSWORD=dbproject \
        -p 127.0.0.1:5433:5432 docker.io/library/postgres:18-alpine >/dev/null
    echo "waiting for PostgreSQL to start ..."
    for _ in $(seq 1 30); do
      PGPASSWORD=dbproject pg_isready -h 127.0.0.1 -p 5433 -q 2>/dev/null && break
      PGPASSWORD=dbproject psql -h 127.0.0.1 -p 5433 -U postgres -tAc 'select 1' >/dev/null 2>&1 && break
      sleep 1
    done
  fi
  export PGHOST=127.0.0.1 PGPORT=5433 PGUSER=postgres PGPASSWORD=dbproject
fi

export PGOPTIONS="${PGOPTIONS:-} -c client_min_messages=warning"
PSQL=(psql -X -q -v ON_ERROR_STOP=1)
mkdir -p "$OUT"

if ! psql -X -q -d postgres -tAc 'SELECT 1' >/dev/null 2>&1; then
  echo "cannot connect to PostgreSQL - set PGHOST/PGPORT/PGUSER/PGPASSWORD or use --container" >&2
  exit 1
fi

echo "== creating database $DB"
"${PSQL[@]}" -d postgres -f "$SQL/00_create_database.sql"

for f in 01_schema 02_functions 03_triggers 04_procedures 05_views 06_indexes 07_security \
         08_reference_data 09_sample_data; do
  echo "== $f"
  "${PSQL[@]}" -d "$DB" -f "$SQL/$f.sql" > /dev/null
done

echo "== row counts"
"${PSQL[@]}" -d "$DB" -P footer=off -c "
  SELECT table_name,
         (xpath('/row/c/text()', query_to_xml(format('SELECT count(*) AS c FROM academic.%I', table_name),
                                              false, true, '')))[1]::text::integer AS rows
  FROM information_schema.tables
  WHERE table_schema = 'academic' AND table_type = 'BASE TABLE'
  ORDER BY table_name;" | tee "$OUT/row_counts.txt"

echo "== object inventory"
"${PSQL[@]}" -d "$DB" -P footer=off -f "$SQL/13_object_inventory.sql" | tee "$OUT/object_inventory.txt"

if [[ $RUN_TESTS -eq 1 ]]; then
  echo "== test-suite"
  "${PSQL[@]}" -d "$DB" -f "$SQL/11_tests.sql" | tee "$OUT/test_results.txt"
  echo "== analytical queries"
  psql -X -v ON_ERROR_STOP=1 -d "$DB" -f "$SQL/10_queries.sql" > "$OUT/query_results.txt"
  echo "query output written to output/query_results.txt"
  echo "== index benchmark"
  psql -X -q -v ON_ERROR_STOP=1 -d "$DB" -f "$SQL/12_index_benchmark.sql" > "$OUT/index_benchmark.txt"
  echo "== transactions and concurrency demo"
  "$ROOT/scripts/concurrency_demo.sh" | tee "$OUT/concurrency_demo.txt"
fi
echo "done."
