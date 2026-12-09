-- 1. Enable required extensions for semantic vector search and fuzzy trigram matching
CREATE EXTENSION IF NOT EXISTS vector;
CREATE EXTENSION IF NOT EXISTS pg_trgm;

-- 2. Master Concepts Table
CREATE TABLE concepts (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id UUID NOT NULL,
    title VARCHAR(255) NOT NULL,
    aliases TEXT[] DEFAULT '{}',
    domain VARCHAR(100),
    embedding VECTOR(1536),
    standard_knowledge TEXT NOT NULL,
    current_mastery INT DEFAULT 0,
    iteration_count INT DEFAULT 0,
    next_review_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ DEFAULT NOW(),
    updated_at TIMESTAMPTZ DEFAULT NOW()
);

-- 3. Append-Only Iterations Table (1-to-Many version history)
CREATE TABLE iterations (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    concept_id UUID NOT NULL REFERENCES concepts(id) ON DELETE CASCADE,
    version INT NOT NULL,
    user_input TEXT NOT NULL,
    ai_feedback JSONB NOT NULL,
    mastery_score INT NOT NULL,
    created_at TIMESTAMPTZ DEFAULT NOW(),
    UNIQUE(concept_id, version)
);

-- 4. Indexes for Hybrid Search & Query Performance
CREATE INDEX idx_concepts_user_id ON concepts (user_id);
CREATE INDEX idx_concepts_next_review ON concepts (user_id, next_review_at);
CREATE INDEX idx_concepts_title_trgm ON concepts USING gin (title gin_trgm_ops);
CREATE INDEX idx_concepts_embedding ON concepts USING hnsw (embedding vector_cosine_ops);

-- 5. Hybrid Search RPC Function (Trigram Literal + Cosine Vector Similarity)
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
  ORDER BY hybrid_score DESC
  LIMIT match_count;
END;
$$;
