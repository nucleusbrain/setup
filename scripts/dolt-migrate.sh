#!/usr/bin/env bash
# Dolt schema migrations — idempotent fixes for known issues.
#
# Run via: ./scripts/dolt-migrate.sh
# Or from session startup (added to CLAUDE.md startup checklist).
#
# Requires port-forward to dolt on localhost:3307 (nucleus-port-forward.sh).

set -euo pipefail

DOLT_HOST="${DOLT_HOST:-127.0.0.1}"
DOLT_PORT="${DOLT_PORT:-3307}"
DOLT_USER="${DOLT_USER:-root}"
DOLT_DB="${DOLT_DB:-enterprise_ai}"

run_sql() {
    python3 -c "
import pymysql, sys
conn = pymysql.connect(host='$DOLT_HOST', port=$DOLT_PORT, user='$DOLT_USER', database='$DOLT_DB')
cur = conn.cursor()
cur.execute(sys.argv[1])
conn.commit()
result = cur.fetchall() if cur.description else []
for row in result:
    print(row)
conn.close()
" "$1" 2>&1
}

echo "=== Dolt schema migrations ==="

# 1. Fix compaction_level: set DEFAULT 0 and backfill NULLs
#    Root cause: bd adds the column without a DEFAULT, so new rows get NULL.
#    bd's Go scanner can't convert NULL to int, breaking all list/ready/close commands.
echo -n "  compaction_level DEFAULT: "
run_sql "ALTER TABLE issues MODIFY COLUMN compaction_level INT DEFAULT 0" >/dev/null 2>&1 && echo "set to 0" || echo "ok (already set)"

echo -n "  compaction_level NULLs: "
count=$(run_sql "SELECT COUNT(*) FROM issues WHERE compaction_level IS NULL" | grep -oP '\d+')
if [ "$count" -gt 0 ]; then
    run_sql "UPDATE issues SET compaction_level = 0 WHERE compaction_level IS NULL" >/dev/null
    echo "fixed $count rows"
else
    echo "ok (0 NULLs)"
fi

# 2. Add missing columns to dependencies table (bd backup expects these)
echo -n "  dependencies.created_by: "
if run_sql "SELECT created_by FROM dependencies LIMIT 0" 2>&1 | grep -q "Unknown column"; then
    run_sql "ALTER TABLE dependencies ADD COLUMN created_by VARCHAR(255)" >/dev/null
    echo "added"
else
    echo "ok"
fi

echo -n "  dependencies.metadata: "
if run_sql "SELECT metadata FROM dependencies LIMIT 0" 2>&1 | grep -q "Unknown column"; then
    run_sql "ALTER TABLE dependencies ADD COLUMN metadata TEXT" >/dev/null
    echo "added"
else
    echo "ok"
fi

# 3. Add thread_id column to dependencies (bd expects it)
echo -n "  dependencies.thread_id: "
if run_sql "SELECT thread_id FROM dependencies LIMIT 0" 2>&1 | grep -q "Unknown column"; then
    run_sql "ALTER TABLE dependencies ADD COLUMN thread_id VARCHAR(128) NOT NULL DEFAULT ''" >/dev/null
    echo "added"
else
    echo "ok"
fi

# 4. Scheduling columns on issues table for Gantt chart support
#    Note: use DESCRIBE + grep for column detection — Dolt's error messages
#    differ from MySQL ("could not be found" vs "Unknown column"), so SELECT-based
#    detection is unreliable across versions.
add_column_if_missing() {
    local table="$1" col="$2" typedef="$3"
    echo -n "  ${table}.${col}: "
    if run_sql "DESCRIBE ${table}" 2>/dev/null | grep -q "'${col}'"; then
        echo "ok"
    else
        run_sql "ALTER TABLE ${table} ADD COLUMN ${col} ${typedef}" >/dev/null 2>&1
        echo "added"
    fi
}

add_column_if_missing issues scheduled_start "DATETIME"
add_column_if_missing issues scheduled_end "DATETIME"
add_column_if_missing issues estimated_hours "FLOAT"
add_column_if_missing issues progress_percent "INT DEFAULT 0"

# 5. Mission tables — per-instance mission, context, objectives, pillar customizations, priors
echo -n "  instance_missions table: "
run_sql "CREATE TABLE IF NOT EXISTS instance_missions (
    instance_id VARCHAR(64) PRIMARY KEY,
    mission_statement TEXT NOT NULL DEFAULT '',
    mission_vision TEXT NOT NULL DEFAULT '',
    mission_values JSON,
    created_at DOUBLE NOT NULL DEFAULT 0.0,
    updated_at DOUBLE NOT NULL DEFAULT 0.0
)" >/dev/null 2>&1 && echo "ok" || echo "exists"

echo -n "  enterprise_contexts table: "
run_sql "CREATE TABLE IF NOT EXISTS enterprise_contexts (
    instance_id VARCHAR(64) PRIMARY KEY,
    company_name VARCHAR(255) NOT NULL DEFAULT '',
    tagline VARCHAR(500) NOT NULL DEFAULT '',
    industry VARCHAR(128) NOT NULL DEFAULT '',
    sub_industry VARCHAR(128) NOT NULL DEFAULT '',
    stage VARCHAR(64) NOT NULL DEFAULT '',
    business_model VARCHAR(128) NOT NULL DEFAULT '',
    team_size INT NOT NULL DEFAULT 1,
    tech_stack JSON,
    constraints_list JSON,
    market_position TEXT NOT NULL DEFAULT '',
    geography VARCHAR(64) NOT NULL DEFAULT '',
    updated_at DOUBLE NOT NULL DEFAULT 0.0
)" >/dev/null 2>&1 && echo "ok" || echo "exists"

echo -n "  strategic_objectives table: "
run_sql "CREATE TABLE IF NOT EXISTS strategic_objectives (
    id VARCHAR(32) PRIMARY KEY,
    instance_id VARCHAR(64) NOT NULL,
    title VARCHAR(500) NOT NULL,
    description TEXT NOT NULL DEFAULT '',
    pillar VARCHAR(64) NOT NULL DEFAULT '',
    key_results JSON,
    target_date VARCHAR(20) NOT NULL DEFAULT '',
    status VARCHAR(32) NOT NULL DEFAULT 'active',
    priority INT NOT NULL DEFAULT 2,
    created_at DOUBLE NOT NULL DEFAULT 0.0,
    updated_at DOUBLE NOT NULL DEFAULT 0.0,
    completed_at DOUBLE NOT NULL DEFAULT 0.0,
    INDEX idx_obj_instance (instance_id),
    INDEX idx_obj_status (status)
)" >/dev/null 2>&1 && echo "ok" || echo "exists"

echo -n "  pillar_customizations table: "
run_sql "CREATE TABLE IF NOT EXISTS pillar_customizations (
    instance_id VARCHAR(64) NOT NULL,
    pillar VARCHAR(64) NOT NULL,
    preamble_override TEXT NOT NULL DEFAULT '',
    preamble_append TEXT NOT NULL DEFAULT '',
    additional_topics JSON,
    removed_topics JSON,
    relevance_context_override TEXT NOT NULL DEFAULT '',
    priority_boost DOUBLE NOT NULL DEFAULT 0.0,
    enabled BOOLEAN NOT NULL DEFAULT TRUE,
    updated_at DOUBLE NOT NULL DEFAULT 0.0,
    PRIMARY KEY (instance_id, pillar)
)" >/dev/null 2>&1 && echo "ok" || echo "exists"

echo -n "  knowledge_priors table: "
run_sql "CREATE TABLE IF NOT EXISTS knowledge_priors (
    id INT AUTO_INCREMENT PRIMARY KEY,
    instance_id VARCHAR(64) NOT NULL,
    content TEXT NOT NULL,
    prior_type VARCHAR(32) NOT NULL DEFAULT 'fact',
    domain VARCHAR(128) NOT NULL DEFAULT '',
    source VARCHAR(128) NOT NULL DEFAULT 'onboarding',
    created_at DOUBLE NOT NULL DEFAULT 0.0,
    INDEX idx_prior_instance (instance_id)
)" >/dev/null 2>&1 && echo "ok" || echo "exists"

# 6. Claims table for multi-agent coordination (eai-izhb.18.1)
echo -n "  claims table: "
run_sql "CREATE TABLE IF NOT EXISTS claims (
    issue_id VARCHAR(255) PRIMARY KEY,
    agent_id VARCHAR(128) NOT NULL,
    agent_type VARCHAR(64) NOT NULL DEFAULT 'claude_code',
    pillar VARCHAR(64) NOT NULL DEFAULT '',
    claimed_at DOUBLE NOT NULL,
    last_heartbeat DOUBLE NOT NULL,
    lease_ttl_s INT NOT NULL DEFAULT 1800,
    metadata JSON,
    INDEX idx_agent (agent_id),
    INDEX idx_pillar (pillar),
    INDEX idx_heartbeat (last_heartbeat)
)" >/dev/null 2>&1 && echo "ok" || echo "exists"

# 7. Session tracking — session_host column on claims table (eai-bbl.206)
add_column_if_missing claims session_host "VARCHAR(128) NOT NULL DEFAULT ''"

# 8. Knowledge Store (SQLite) — source_layer column for upgrade boundary
#    This adds the platform/instance/shared layer tag so the upgrade runner
#    knows what to replace vs. preserve. Safe to re-run (idempotent).
echo ""
echo "=== Knowledge store (SQLite) migrations ==="
python3 -c "
import sqlite3, sys, os

# Find knowledge.db — check both standard locations
repo = os.environ.get('ENTERPRISE_AI_DIR', os.path.dirname(os.path.dirname(os.path.abspath('$0'))))
candidates = [
    os.path.join(repo, 'data', 'knowledge.db'),
    os.path.join(os.path.expanduser('~'), '.enterprise-ai', 'data', 'knowledge.db'),
]
db_path = None
for c in candidates:
    if os.path.exists(c):
        db_path = c
        break

if not db_path:
    print('  knowledge.db: not found (skip)')
    sys.exit(0)

print(f'  database: {db_path}')
conn = sqlite3.connect(db_path)
conn.execute('PRAGMA journal_mode=WAL')

# Check if source_layer column exists
cols = {row[1] for row in conn.execute('PRAGMA table_info(sources)').fetchall()}
if 'source_layer' in cols:
    # Backfill any NULLs that might have crept in
    null_count = conn.execute(\"\"\"SELECT COUNT(*) FROM sources WHERE source_layer IS NULL\"\"\").fetchone()[0]
    if null_count > 0:
        conn.execute(\"\"\"UPDATE sources SET source_layer = 'instance' WHERE source_layer IS NULL\"\"\")
        conn.commit()
        print(f'  source_layer NULLs: fixed {null_count} rows')
    else:
        print('  source_layer: ok (column exists, no NULLs)')
else:
    conn.execute(\"\"\"ALTER TABLE sources ADD COLUMN source_layer TEXT NOT NULL DEFAULT 'instance'\"\"\")
    conn.execute('CREATE INDEX IF NOT EXISTS idx_sources_layer ON sources(source_layer)')
    conn.commit()
    total = conn.execute('SELECT COUNT(*) FROM sources').fetchone()[0]
    print(f'  source_layer: added (backfilled {total} rows as instance)')

# Show layer stats
rows = conn.execute('SELECT source_layer, COUNT(*) as n FROM sources GROUP BY source_layer').fetchall()
for layer, count in rows:
    print(f'    {layer}: {count} sources')
conn.close()
" 2>&1

# 8. Commit Dolt migrations (so they persist across restarts)
echo ""
echo "=== Dolt commit ==="
echo -n "  dolt commit: "
python3 -c "
import pymysql
conn = pymysql.connect(host='$DOLT_HOST', port=$DOLT_PORT, user='$DOLT_USER', database='$DOLT_DB')
cur = conn.cursor()
cur.execute('SELECT COUNT(*) FROM dolt_status')
changes = cur.fetchone()[0]
if changes > 0:
    cur.execute('CALL dolt_add(\"-A\")')
    cur.execute('CALL dolt_commit(\"-m\", \"migrate: scheduling columns + fix NULLs + missing columns\")')
    print(f'committed ({changes} changes)')
else:
    print('no changes')
conn.close()
" 2>&1

echo "=== Done ==="
