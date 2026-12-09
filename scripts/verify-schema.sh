#!/usr/bin/env bash
#
# Verify supabase/schema.sql against a throwaway, pgvector-enabled PostgreSQL.
# Requires Docker only — no local psql or Supabase project needed.
#
# Usage: ./scripts/verify-schema.sh
# Env:   PGVECTOR_IMAGE (default pgvector/pgvector:pg16)
#        CONTAINER_NAME (default feynman-schema-verify)
#
set -euo pipefail

IMAGE="${PGVECTOR_IMAGE:-pgvector/pgvector:pg16}"
CONTAINER="${CONTAINER_NAME:-feynman-schema-verify}"
DB_USER="postgres"
DB_NAME="postgres"
DB_PASSWORD="postgres"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCHEMA_FILE="$SCRIPT_DIR/../supabase/schema.sql"

cleanup() {
  docker rm -f "$CONTAINER" >/dev/null 2>&1 || true
}
trap cleanup EXIT

command -v docker >/dev/null 2>&1 || { echo "ERROR: docker is required" >&2; exit 1; }
docker info >/dev/null 2>&1 || { echo "ERROR: docker daemon is not available" >&2; exit 1; }
[ -f "$SCHEMA_FILE" ] || { echo "ERROR: schema not found: $SCHEMA_FILE" >&2; exit 1; }

echo "==> ensuring image $IMAGE"
docker image inspect "$IMAGE" >/dev/null 2>&1 || docker pull "$IMAGE"

echo "==> starting temporary container: $CONTAINER"
docker rm -f "$CONTAINER" >/dev/null 2>&1 || true
docker run -d --name "$CONTAINER" -e POSTGRES_PASSWORD="$DB_PASSWORD" "$IMAGE" >/dev/null

echo "==> waiting for postgres"
ready=0
for _ in $(seq 1 60); do
  if docker exec "$CONTAINER" pg_isready -U "$DB_USER" >/dev/null 2>&1; then
    ready=1
    break
  fi
  sleep 1
done
[ "$ready" -eq 1 ] || { echo "ERROR: postgres did not become ready" >&2; exit 1; }

echo "==> applying supabase/schema.sql"
docker exec -i "$CONTAINER" psql -U "$DB_USER" -d "$DB_NAME" -X -q -v ON_ERROR_STOP=1 -f - < "$SCHEMA_FILE"

echo "==> running verification suite"
docker exec -i "$CONTAINER" psql -U "$DB_USER" -d "$DB_NAME" -X -q -v ON_ERROR_STOP=1 <<'SQL'
CREATE TEMP TABLE _results (label TEXT, ok BOOLEAN);

DO $$
DECLARE
  v_user        UUID := '11111111-1111-1111-1111-111111111111';
  v_other_user  UUID := '22222222-2222-2222-2222-222222222222';
  v_concept     UUID := '33333333-3333-3333-3333-333333333333';
  v_iter1       UUID;
  v_iter_replay UUID;
  v_version     INT;
  v_count       INT;
  v_mastery     INT;
  v_iters       INT;
  v_score       FLOAT;
  v_created     BOOLEAN;
  v_ok          BOOLEAN;
BEGIN
  -- Positive: V1 atomic create (client-generated idempotency key)
  SELECT f.concept_id, f.iteration_id, f.version, f.created
    INTO v_concept, v_iter1, v_version, v_created
  FROM create_concept_with_iteration(
    v_concept,
    v_user,
    'Java synchronized',
    ARRAY['monitor lock', 'sync'],
    'Java Concurrency',
    array_fill(0.1::float4, ARRAY[1536])::vector,
    '# Java synchronized',
    'synchronized locks this; static methods lock the Class object',
    '{"mastery_score":80,"evolution_summary":null,"remaining_gaps":["JMM"]}'::jsonb,
    80,
    NOW() + interval '3 days'
  ) f;
  INSERT INTO _results VALUES ('V1 create returns version 1', v_version = 1);
  INSERT INTO _results VALUES ('V1 create reports created=true', v_created);

  -- Positive: V1 replay with the same concept id is idempotent
  SELECT f.iteration_id, f.version, f.created
    INTO v_iter_replay, v_version, v_created
  FROM create_concept_with_iteration(
    v_concept,
    v_user,
    'Java synchronized',
    ARRAY['monitor lock', 'sync'],
    'Java Concurrency',
    array_fill(0.1::float4, ARRAY[1536])::vector,
    '# Java synchronized',
    'a different retried body',
    '{"mastery_score":10,"evolution_summary":null,"remaining_gaps":[]}'::jsonb,
    10,
    NOW() + interval '1 day'
  ) f;
  INSERT INTO _results VALUES ('V1 replay reports created=false', NOT v_created);
  INSERT INTO _results VALUES ('V1 replay returns original iteration', v_iter_replay = v_iter1);
  INSERT INTO _results VALUES ('V1 replay returns version 1', v_version = 1);
  SELECT count(*) INTO v_iters FROM concepts WHERE id = v_concept;
  INSERT INTO _results VALUES ('V1 replay creates no extra concept', v_iters = 1);

  -- Positive: V2+ atomic append with expectedVersion
  SELECT f.version, f.iteration_count INTO v_version, v_count
  FROM append_iteration(
    v_concept,
    v_user,
    1,
    'second explanation covering memory visibility and happens-before',
    '{"mastery_score":88,"evolution_summary":"closed JMM gap"}'::jsonb,
    88,
    NOW() + interval '14 days'
  ) f;
  INSERT INTO _results VALUES ('V2 append returns version 2', v_version = 2);
  INSERT INTO _results VALUES ('V2 append returns iteration_count 2', v_count = 2);

  -- Positive: concept state mirrors latest iteration
  SELECT current_mastery, iteration_count INTO v_mastery, v_count
  FROM concepts WHERE id = v_concept;
  INSERT INTO _results VALUES ('concept mastery mirrors latest score', v_mastery = 88);
  INSERT INTO _results VALUES ('concept iteration_count mirrors version', v_count = 2);

  SELECT count(*) INTO v_iters FROM iterations WHERE concept_id = v_concept;
  INSERT INTO _results VALUES ('iteration rows = 2', v_iters = 2);

  -- Positive: hybrid search resolves an alias substring
  SELECT hybrid_score INTO v_score
  FROM search_concepts_hybrid(
    'sync',
    array_fill(0.1::float4, ARRAY[1536])::vector,
    v_user,
    10
  ) LIMIT 1;
  INSERT INTO _results VALUES ('hybrid search returns a scored match', COALESCE(v_score > 0.6, false));

  -- Positive: updated_at trigger
  SELECT (updated_at >= created_at) INTO v_ok FROM concepts WHERE id = v_concept;
  INSERT INTO _results VALUES ('updated_at >= created_at', v_ok);

  -- Positive: functional trigram index exists for the text path
  SELECT count(*) INTO v_iters FROM pg_indexes
  WHERE schemaname = 'public' AND indexname = 'idx_concepts_title_lower_trgm';
  INSERT INTO _results VALUES ('functional trigram index exists', v_iters = 1);

  -- Negative: stale expectedVersion is rejected
  BEGIN
    PERFORM append_iteration(v_concept, v_user, 1, 'stale', '{}'::jsonb, 90, NOW());
    INSERT INTO _results VALUES ('stale expectedVersion rejected', false);
  EXCEPTION WHEN serialization_failure THEN
    INSERT INTO _results VALUES ('stale expectedVersion rejected', true);
  END;

  -- Negative: wrong owner is rejected
  BEGIN
    PERFORM append_iteration(v_concept, v_other_user, 2, 'x', '{}'::jsonb, 50, NOW());
    INSERT INTO _results VALUES ('wrong owner rejected', false);
  EXCEPTION WHEN OTHERS THEN
    INSERT INTO _results VALUES ('wrong owner rejected', SQLERRM = 'CONCEPT_NOT_FOUND');
  END;

  -- Negative: mastery out of range is rejected
  BEGIN
    INSERT INTO iterations (concept_id, version, user_input, ai_feedback, mastery_score)
    VALUES (v_concept, 99, 'x', '{}'::jsonb, 150);
    INSERT INTO _results VALUES ('mastery > 100 rejected', false);
  EXCEPTION WHEN check_violation THEN
    INSERT INTO _results VALUES ('mastery > 100 rejected', true);
  END;

  -- Negative: version < 1 is rejected
  BEGIN
    INSERT INTO iterations (concept_id, version, user_input, ai_feedback, mastery_score)
    VALUES (v_concept, 0, 'x', '{}'::jsonb, 50);
    INSERT INTO _results VALUES ('version < 1 rejected', false);
  EXCEPTION WHEN check_violation THEN
    INSERT INTO _results VALUES ('version < 1 rejected', true);
  END;

  -- Negative: duplicate (concept_id, version) is rejected
  BEGIN
    INSERT INTO iterations (concept_id, version, user_input, ai_feedback, mastery_score)
    VALUES (v_concept, 2, 'x', '{}'::jsonb, 50);
    INSERT INTO _results VALUES ('duplicate (concept_id, version) rejected', false);
  EXCEPTION WHEN unique_violation THEN
    INSERT INTO _results VALUES ('duplicate (concept_id, version) rejected', true);
  END;
END $$;

\pset format aligned
SELECT label, CASE WHEN ok THEN 'PASS' ELSE 'FAIL' END AS result
FROM _results ORDER BY label;

DO $$
DECLARE n INT;
BEGIN
  SELECT count(*) INTO n FROM _results WHERE NOT ok;
  IF n > 0 THEN
    RAISE EXCEPTION '% verification check(s) failed', n;
  END IF;
END $$;
SQL

echo "==> all verification checks passed"
