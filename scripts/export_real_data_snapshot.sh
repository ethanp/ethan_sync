#!/usr/bin/env bash
# Exports an app's real rows from the home-server Postgres into
# <app>/.real_data/<table>.json, rendered the way PowerSync writes them to the
# phone's local database. Host tests load it with RealDataSnapshot.
#
# Usage (from the app folder, e.g. Flutter/health):
#   ../ethan_sync/scripts/export_real_data_snapshot.sh [table ...]
# With no tables, every table in the app database's public schema is exported.
# Naming tables keeps the files of the others.
#
# REMOTE_HOST is the server's ssh destination (user@host). When unset, it comes
# from infra/lib/remote-host.sh in the workspace. Your ssh config or default key
# must be able to log in there.
set -euo pipefail

app_dir="$(pwd)"
powersync_yaml="$app_dir/db/powersync.yaml"
[[ -f "$powersync_yaml" ]] || {
  echo "No db/powersync.yaml in $app_dir. Run from a sync app folder." >&2
  exit 1
}

app_database="$(grep -m1 -E '^\s+database:' "$powersync_yaml" | awk '{print $2}')"
app_role="$(grep -m1 -E '^\s+username:' "$powersync_yaml" | awk '{print $2}')"

snapshot_dir="$app_dir/.real_data"
mkdir -p "$snapshot_dir"
git -C "$app_dir" check-ignore -q "$snapshot_dir" || {
  echo "$snapshot_dir is not gitignored. Add '.real_data/' to .gitignore first." >&2
  exit 1
}

for table in "$@"; do
  [[ "$table" =~ ^[a-z0-9_]+$ ]] || { echo "Bad table name: $table" >&2; exit 1; }
done
quoted_tables=""
for table in "$@"; do quoted_tables+="${quoted_tables:+,}'$table'"; done
table_filter="ARRAY[$quoted_tables]::text[]"

workspace_root="$(cd "$(dirname "$0")/../../.." && pwd)"
if [[ -z "${REMOTE_HOST:-}" ]]; then
  resolve_remote_host="$workspace_root/infra/lib/remote-host.sh"
  [[ -f "$resolve_remote_host" ]] || {
    echo "Set REMOTE_HOST to the server's ssh destination (user@host)." >&2
    exit 1
  }
  # Without pipefail, a missing HOME_SERVER reaches that file's own error
  # message instead of ending this script silently.
  set +o pipefail
  # shellcheck source=/dev/null
  source "$resolve_remote_host"
  set -o pipefail
fi

export_sql=$(cat <<SQL
SET TIME ZONE 'UTC';
SELECT format(
  'SELECT %L || E''\t'' || coalesce(jsonb_agg(table_row)::text, ''[]'') FROM (SELECT %s FROM public.%I) table_row',
  table_name,
  string_agg(
    format(
      CASE
        WHEN data_type = 'timestamp with time zone'
          THEN 'regexp_replace(%1\$I::text, ''\+00\$'', ''Z'') AS %1\$I'
        WHEN data_type = 'boolean' THEN '%1\$I::int AS %1\$I'
        WHEN data_type = 'ARRAY' THEN 'array_to_json(%1\$I)::text AS %1\$I'
        WHEN data_type IN ('json', 'jsonb', 'uuid', 'numeric', 'date',
                           'timestamp without time zone', 'time without time zone')
          THEN '%1\$I::text AS %1\$I'
        ELSE '%1\$I'
      END,
      column_name
    ),
    ', ' ORDER BY ordinal_position
  ),
  table_name
)
FROM information_schema.columns
WHERE table_schema = 'public'
  AND (cardinality($table_filter) = 0 OR table_name = ANY($table_filter))
GROUP BY table_name
ORDER BY table_name
\gexec
SQL
)

# A full export also drops tables the database no longer has. Named tables
# replace only their own files.
[[ $# -gt 0 ]] || rm -f "$snapshot_dir"/*.json
echo "Exporting $app_database from the home server into $snapshot_dir"
printf '%s\n' "$export_sql" |
  ssh "$REMOTE_HOST" \
    "docker compose -p infra exec -T postgres psql -q -At -v ON_ERROR_STOP=1 -U $app_role -d $app_database" |
  awk -F'\t' -v dir="$snapshot_dir" '{ print $2 > (dir "/" $1 ".json"); print "  " $1 }'
# The age of the oldest rows, so named tables leave a full export's time.
if [[ $# -eq 0 || ! -f "$snapshot_dir/exported_at" ]]; then
  date -u +%Y-%m-%dT%H:%M:%SZ > "$snapshot_dir/exported_at"
fi
