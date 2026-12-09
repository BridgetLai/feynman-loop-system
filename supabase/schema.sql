-- FeynmanLoopSystem — PostgreSQL schema (v1.0)
-- Requires: pgvector >= 0.5.0 (for HNSW indexes) and pg_trgm.

-- 1. Enable required extensions for semantic vector search and fuzzy trigram matching
CREATE EXTENSION IF NOT EXISTS vector;
CREATE EXTENSION IF NOT EXISTS pg_trgm;

-- 2. Master Concepts Table
CREATE TABLE concepts (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id UUID NOT NULL,
    title VARCHAR(255) NOT NULL,
    aliases TEXT[] NOT NULL DEFAULT '{}',
    domain VARCHAR(100),
    embedding VECTOR(1536),
    standard_knowledge TEXT NOT NULL,
    current_mastery INT NOT NULL DEFAULT 0,
    iteration_count INT NOT NULL DEFAULT 0,
    next_review_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    CONSTRAINT chk_concepts_current_mastery CHECK (current_mastery BETWEEN 0 AND 100),
    CONSTRAINT chk_concepts_iteration_count CHECK (iteration_count >= 0)
);

-- 3. Append-Only Iterations Table (1-to-Many version history)
CREATE TABLE iterations (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    concept_id UUID NOT NULL REFERENCES concepts(id) ON DELETE CASCADE,
    version INT NOT NULL,
    user_input TEXT NOT NULL,
    ai_feedback JSONB NOT NULL,
    mastery_score INT NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    CONSTRAINT uq_iterations_concept_version UNIQUE (concept_id, version),
    CONSTRAINT chk_iterations_version CHECK (version >= 1),
    CONSTRAINT chk_iterations_mastery CHECK (mastery_score BETWEEN 0 AND 100)
);

-- 4. Indexes for Hybrid Search & Query Performance
CREATE INDEX idx_concepts_user_id ON concepts (user_id);
CREATE INDEX idx_concepts_next_review ON concepts (user_id, next_review_at);
CREATE INDEX idx_concepts_title_lower_trgm ON concepts USING gin (lower(title) gin_trgm_ops);
CREATE INDEX idx_concepts_embedding ON concepts USING hnsw (embedding vector_cosine_ops);

-- 5. updated_at auto-maintenance for concepts
CREATE OR REPLACE FUNCTION set_updated_at()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = NOW();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS trg_concepts_updated_at ON concepts;
CREATE TRIGGER trg_concepts_updated_at
BEFORE UPDATE ON concepts
FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- 6. Hybrid Search RPC Function (Trigram Literal + Cosine Vector Similarity)
CREATE OR REPLACE FUNCTION search_concepts_hybrid(
  query_text TEXT,
  query_embedding VECTOR(1536),
  target_user_id UUID,
  match_count INT DEFAULT 10,
  text_weight FLOAT DEFAULT 0.4,
  vector_weight FLOAT DEFAULT 0.6
)
RETURNS TABLE (
  id UUID,
  title VARCHAR,
  aliases TEXT[],
  domain VARCHAR,
  current_mastery INT,
  iteration_count INT,
  next_review_at TIMESTAMPTZ,
  text_score FLOAT,
  vector_score FLOAT,
  hybrid_score FLOAT
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_catalog
AS $$
BEGIN
  RETURN QUERY
  WITH scored_concepts AS (
    SELECT
      c.id,
      c.title,
      c.aliases,
      c.domain,
      c.current_mastery,
      c.iteration_count,
      c.next_review_at,
      GREATEST(
        COALESCE(similarity(LOWER(c.title), LOWER(query_text)), 0),
        COALESCE(similarity(LOWER(array_to_string(c.aliases, ' ')), LOWER(query_text)), 0),
        CASE
          WHEN LOWER(c.title) LIKE '%' || LOWER(query_text) || '%'
            OR LOWER(array_to_string(c.aliases, ' ')) LIKE '%' || LOWER(query_text) || '%'
          THEN 0.6
          ELSE 0
        END
      )::FLOAT AS t_score,
      CASE
        WHEN c.embedding IS NOT NULL AND query_embedding IS NOT NULL
        THEN GREATEST(0, (1 - (c.embedding <=> query_embedding)))::FLOAT
        ELSE 0::FLOAT
      END AS v_score
    FROM concepts c
    WHERE c.user_id = target_user_id
  )
  SELECT
    sc.id,
    sc.title,
    sc.aliases,
    sc.domain,
    sc.current_mastery,
    sc.iteration_count,
    sc.next_review_at,
    sc.t_score AS text_score,
    sc.v_score AS vector_score,
    (sc.t_score * text_weight + sc.v_score * vector_weight)::FLOAT AS hybrid_score
  FROM scored_concepts sc
  WHERE sc.t_score > 0.15 OR sc.v_score > 0.35
  ORDER BY (sc.t_score * text_weight + sc.v_score * vector_weight) DESC
  LIMIT match_count;
END;
$$;

-- 7. Atomic write RPC: create a concept and its V1 iteration in one transaction.
--    p_concept_id is a client-generated idempotency key: replaying the same id
--    returns the original V1 instead of creating a second concept.
CREATE OR REPLACE FUNCTION create_concept_with_iteration(
  p_concept_id UUID,
  p_user_id UUID,
  p_title VARCHAR(255),
  p_aliases TEXT[],
  p_domain VARCHAR(100),
  p_embedding VECTOR(1536),
  p_standard_knowledge TEXT,
  p_user_input TEXT,
  p_ai_feedback JSONB,
  p_mastery_score INT,
  p_next_review_at TIMESTAMPTZ
)
RETURNS TABLE (concept_id UUID, iteration_id UUID, version INT, created BOOLEAN)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_catalog
AS $$
DECLARE
  v_concept_id UUID;
  v_iteration_id UUID;
  v_owner UUID;
BEGIN
  INSERT INTO concepts (
    id, user_id, title, aliases, domain, embedding, standard_knowledge,
    current_mastery, iteration_count, next_review_at
  ) VALUES (
    p_concept_id, p_user_id, p_title, COALESCE(p_aliases, '{}'), p_domain,
    p_embedding, p_standard_knowledge, p_mastery_score, 1, p_next_review_at
  )
  ON CONFLICT (id) DO NOTHING
  RETURNING concepts.id INTO v_concept_id;

  IF v_concept_id IS NULL THEN
    -- Idempotent replay: the concept already exists.
    SELECT c.user_id INTO v_owner FROM concepts c WHERE c.id = p_concept_id;
    IF v_owner IS DISTINCT FROM p_user_id THEN
      RAISE EXCEPTION 'CONCEPT_NOT_FOUND' USING ERRCODE = 'P0002';
    END IF;

    SELECT i.id INTO v_iteration_id
    FROM iterations i
    WHERE i.concept_id = p_concept_id AND i.version = 1;

    IF v_iteration_id IS NULL THEN
      RAISE EXCEPTION 'INCONSISTENT_STATE' USING ERRCODE = 'P0001';
    END IF;

    RETURN QUERY SELECT p_concept_id, v_iteration_id, 1, false;
    RETURN;
  END IF;

  INSERT INTO iterations (concept_id, version, user_input, ai_feedback, mastery_score)
  VALUES (v_concept_id, 1, p_user_input, p_ai_feedback, p_mastery_score)
  RETURNING iterations.id INTO v_iteration_id;

  RETURN QUERY SELECT v_concept_id, v_iteration_id, 1, true;
END;
$$;

-- 8. Atomic write RPC: append the next iteration and update concept state in one transaction.
--    Row-level locking serializes concurrent submissions and guarantees version sequencing;
--    p_expected_version implements optimistic concurrency so a stale client cannot write
--    a result anchored on an outdated version.
CREATE OR REPLACE FUNCTION append_iteration(
  p_concept_id UUID,
  p_user_id UUID,
  p_expected_version INT,
  p_user_input TEXT,
  p_ai_feedback JSONB,
  p_mastery_score INT,
  p_next_review_at TIMESTAMPTZ
)
RETURNS TABLE (iteration_id UUID, version INT, iteration_count INT)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_catalog
AS $$
DECLARE
  v_current_count INT;
  v_new_version INT;
  v_iteration_id UUID;
BEGIN
  SELECT c.iteration_count INTO v_current_count
  FROM concepts c
  WHERE c.id = p_concept_id AND c.user_id = p_user_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'CONCEPT_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  IF v_current_count <> p_expected_version THEN
    RAISE EXCEPTION 'VERSION_CONFLICT' USING ERRCODE = '40001';
  END IF;

  v_new_version := v_current_count + 1;

  INSERT INTO iterations (concept_id, version, user_input, ai_feedback, mastery_score)
  VALUES (p_concept_id, v_new_version, p_user_input, p_ai_feedback, p_mastery_score)
  RETURNING iterations.id INTO v_iteration_id;

  UPDATE concepts
  SET current_mastery = p_mastery_score,
      iteration_count = v_new_version,
      next_review_at = p_next_review_at,
      updated_at = NOW()
  WHERE id = p_concept_id;

  RETURN QUERY SELECT v_iteration_id, v_new_version, v_new_version;
END;
$$;
