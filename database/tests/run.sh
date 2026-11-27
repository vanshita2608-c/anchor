#!/usr/bin/env bash
# Applies every migration to a throwaway Postgres in Docker and runs the
# row-level-security tests. Usage: database/tests/run.sh
set -euo pipefail
cd "$(dirname "$0")/.."
docker rm -f anchor-rls-test >/dev/null 2>&1 || true
docker run -d --name anchor-rls-test -e POSTGRES_PASSWORD=pg postgres:16-alpine >/dev/null
trap 'docker rm -f anchor-rls-test >/dev/null' EXIT
until docker exec anchor-rls-test pg_isready -U postgres >/dev/null 2>&1; do sleep 1; done
psql() { docker exec -i anchor-rls-test psql -U postgres -v ON_ERROR_STOP=1 -q "$@"; }
psql < tests/supabase_stub.sql
for f in 0*.sql; do echo "applying $f"; psql < "$f"; done
psql < tests/rls_test.sql | grep -E 'PASS|FAIL'
