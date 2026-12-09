# Product Requirements Document (PRD) — FeynmanLoopSystem

| Field | Value |
|---|---|
| Version | **1.1** |
| Status | Approved for implementation |
| Date | 2026-12-09 |
| Supersedes | v1.0 |
| Sources of truth | `supabase/schema.sql`, `types/database.ts` |

---

## 1. Product Overview & Core Value

**FeynmanLoopSystem** is an active-recall and iterative knowledge-evolution platform that turns passive reading into deep, long-term mastery.

- **Problem**: Traditional note-taking captures static summaries without testing real comprehension or tracking how a learner's mental model evolves.
- **Core Loop**:
  1. **Active Output** — the user explains a technical concept in their own words.
  2. **Structured AI Diagnosis** — an LLM grades the explanation across five canonical dimensions (`correct` / `partial` / `missing`) and produces a complete reference baseline.
  3. **Spaced Repetition** — future reviews are scheduled from the mastery score.
  4. **Blind Recall & Versioned Diff** — on review, past answers are hidden; the user writes a fresh explanation (`V2`, `V3`, ...), which is appended immutably to visualize cognitive growth through text diffs and score progression.

---

## 2. Scope

### 2.1 In Scope (v1.1)
- Single-user operation via `DEFAULT_USER_ID` (no Supabase Auth yet).
- Create concept + V1 explanation; append V2+ review iterations.
- Idempotent V1 creation (client-generated concept ID) and optimistic version checks on V2+.
- Hybrid search (trigram + vector) over the user's concepts.
- Dashboard with due-review queue and domain-grouped library.
- Blind-recall practice workspace.
- Evolution detail page with version timeline, diff comparison, and 5-dimension diagnostics.

### 2.2 Out of Scope (v1.1)
- Local model hosting (Ollama, LM Studio, or local weights); LLM access is hosted API only.
- Concept editing, deletion, or archiving (no `deleted_at`; hard delete is not exposed).
- Real authentication / multi-user isolation / RLS-based access control.
- User-defined or custom domain taxonomies.
- Pagination beyond fixed limits, bulk import/export, sharing, notifications.
- Native mobile apps or i18n.

---

## 3. Technical Architecture & Stack

- **Frontend**: Next.js 14+ (App Router), TypeScript (strict), Tailwind CSS, Shadcn UI, Lucide Icons.
- **Backend**: Next.js Route Handlers (server-side only).
- **Database**: Supabase (PostgreSQL + `pgvector` + `pg_trgm`).
- **AI**: OpenAI-compatible SDK — JSON mode (`response_format: { type: "json_object" }`) for diagnostics; 1536-dim embeddings for semantic search.
- **Rendering & Diffing**: `diff` (word/line comparison), `react-markdown` + `remark-gfm`.
- **LLM Access**: Hosted OpenAI-compatible API only. No local model runtime is required or supported (see §2.2).

### Environment Variables
`NEXT_PUBLIC_SUPABASE_URL`, `NEXT_PUBLIC_SUPABASE_ANON_KEY`, `SUPABASE_SERVICE_ROLE_KEY`, `OPENAI_API_KEY`, `OPENAI_BASE_URL`, `OPENAI_MODEL`, `OPENAI_EMBEDDING_MODEL` (default `text-embedding-3-small`), `DEFAULT_USER_ID`.

---

## 4. Data Model (authoritative: `supabase/schema.sql`)

### 4.1 `concepts`
| Column | Type | Notes |
|---|---|---|
| `id` | `UUID` PK | Client-generated for V1 (idempotency key); `gen_random_uuid()` default |
| `user_id` | `UUID` NOT NULL | Owner |
| `title` | `VARCHAR(255)` NOT NULL | Canonical name, e.g. `"Java synchronized"` |
| `aliases` | `TEXT[]` NOT NULL DEFAULT `'{}'` | Normalized synonyms |
| `domain` | `VARCHAR(100)` | Nullable; rendered as `"Uncategorized"` when empty |
| `embedding` | `VECTOR(1536)` | Generated from `title` + `aliases`; required by the application at creation |
| `standard_knowledge` | `TEXT` NOT NULL | Markdown reference baseline, set on V1 and immutable thereafter |
| `current_mastery` | `INT` NOT NULL DEFAULT 0 | CHECK `0..100`; mirrors the latest iteration |
| `iteration_count` | `INT` NOT NULL DEFAULT 0 | CHECK `>= 0`; equals the latest version number (V1 => 1) |
| `next_review_at` | `TIMESTAMPTZ` | Scheduled review timestamp |
| `created_at` / `updated_at` | `TIMESTAMPTZ` NOT NULL | `updated_at` maintained by trigger |

### 4.2 `iterations`
| Column | Type | Notes |
|---|---|---|
| `id` | `UUID` PK | |
| `concept_id` | `UUID` NOT NULL | `REFERENCES concepts(id) ON DELETE CASCADE` |
| `version` | `INT` NOT NULL | CHECK `>= 1`; `UNIQUE(concept_id, version)` |
| `user_input` | `TEXT` NOT NULL | Raw explanation; immutable |
| `ai_feedback` | `JSONB` NOT NULL | See §5.2; immutable |
| `mastery_score` | `INT` NOT NULL | CHECK `0..100`; server-computed final score (§5.4) |
| `created_at` | `TIMESTAMPTZ` NOT NULL | |

**Invariants**: iterations are append-only; historical `user_input` and `ai_feedback` are never updated. `concepts.current_mastery` and `concepts.iteration_count` always reflect the highest `version`. `ai_feedback.mastery_score`, `iterations.mastery_score`, and `concepts.current_mastery` are always equal.

---

## 5. Domain Rules

### 5.1 Five Diagnostic Dimensions
The diagnostic table always contains **exactly five rows**, one per canonical dimension:

| Dimension value | Meaning |
|---|---|
| `Accuracy` | Factual correctness of stated claims |
| `Completeness` | Coverage of required sub-topics |
| `Mechanism Depth` | Explanation of *why/how* it works internally |
| `Edge Cases` | Exceptions, pitfalls, boundary conditions |
| `Application` | When/how to use it in practice |

Each row carries `status ∈ { correct, partial, missing }`. Concept-specific detail belongs in `user_understanding`, `adjustment`, and `supplement`.

### 5.2 AI Feedback Contract (`ai_feedback` JSONB)
```jsonc
{
  "mastery_score": 80,                 // optional/advisory; the server recomputes and overwrites it (§5.4)
  "evolution_summary": null,           // null on V1; required string on V2+
  "comparison_table": [                // exactly 5 rows, one per canonical dimension
    {
      "dimension": "Accuracy",         // Accuracy | Completeness | Mechanism Depth | Edge Cases | Application
      "user_understanding": "…",
      "status": "partial",             // correct | partial | missing
      "adjustment": "…",
      "supplement": "…"
    }
  ],
  "remaining_gaps": ["Memory visibility (JMM)", "Lock coarsening"], // 0-10 short strings
  "complete_standard_knowledge": "# Java synchronized\n…"          // required on V1
}
```
- V1: `evolution_summary` MUST be `null`; `complete_standard_knowledge` MUST be non-empty and is persisted to `concepts.standard_knowledge`.
- V2+: `evolution_summary` MUST describe closed gaps and any regressions; `complete_standard_knowledge` is optional and, if present, is retained only inside `ai_feedback` (the concept baseline stays immutable).
- The payload is validated with a runtime schema (e.g. `zod`) before any DB write. Any missing required field, wrong row count, invalid enum, or out-of-range score is a validation failure (§5.8).

### 5.3 Input Validation
For every submission (`V1` and `V2+`):
- Trim `userInput`; reject with `400 INVALID_INPUT` if `trimmed.length < 15` **or** word count `< 5`.
- Reject if `trimmed.length > 10000` (token-budget guard).
- `title` (V1 only): trimmed, `1..255` chars, required.
- `aliases` (V1 only): trim each entry, drop empties, dedupe case-insensitively, max 20 entries, each `<= 100` chars.
- `domain` (V1 only): `<= 100` chars; empty/omitted becomes `NULL` (displayed as `"Uncategorized"`).
- `expectedVersion` (V2+ only): required positive integer; see §5.6.
- Frontend mirrors these rules with instant character/word feedback; `Cmd/Ctrl + Enter` is disabled while invalid.

### 5.4 Score Anchoring & Clamping
**Base score is deterministic** and derived from the diagnostic table, not free-form:
```
raw = 20 * (# correct) + 10 * (# partial) + 0 * (# missing)   // 0..100
```

**V1**: `final = clamp(raw, 0, 100)`. No anchors.

**V2+**: the prompt injects `previous_user_input`, `previous_mastery_score`, `previous_comparison_table` (with per-dimension status), and `previous_remaining_gaps`. "Previous" means the iteration with `version = N - 1`. Temperature is `0.1`.

Server-side post-processing (independent of LLM obedience):
```
regression = (any dimension previously "correct" is now "missing")
          OR (trimmed_length(current) < 0.5 * trimmed_length(previous))

lower_bound = regression ? max(0, prev - 25) : max(0, prev - 10)

all_gaps_closed = every previous remaining_gaps entry is addressed
                  AND no regression

floor = all_gaps_closed ? max(prev + 3, lower_bound) : lower_bound

final = clamp(raw, floor, 100)
```
- If `final != raw`, append a system note to `evolution_summary` explaining the clamp.
- If `final < prev` without a regression, `evolution_summary` MUST state the cause.
- `raw` and `final` are both integers.

**Score authority**: the server is the only writer of scores. After computing `final`, it sets `ai_feedback.mastery_score = final`, persists `iterations.mastery_score = final`, and updates `concepts.current_mastery = final`. Any `mastery_score` returned by the model is advisory and discarded.

### 5.5 Spaced Repetition Scheduling
Let `version` be the version just created:
- `score < 60` → `next_review_at = NOW() + 1 day`
- `60 <= score < 85` → `next_review_at = NOW() + 3 days`
- `score >= 85` → `next_review_at = NOW() + (7 * version) days`

Computed server-side in UTC and persisted atomically with the iteration.

### 5.6 Append-Only Versioning, Atomicity & Concurrency
Two writes must be atomic — enforced by database functions, not application-level compensation.

1. **V1** — `create_concept_with_iteration(p_concept_id, ...)`:
   - The client generates `conceptId` with `crypto.randomUUID()`; it doubles as the idempotency key.
   - Inserts `concepts` (`iteration_count = 1`) and `iterations(version = 1)` in one transaction.
   - On an ID collision with the same owner, it returns the existing V1 with `created = false` (no new concept or iteration). With a different owner it raises `CONCEPT_NOT_FOUND`. A network retry therefore cannot create a duplicate concept.
2. **V2+** — `append_iteration(..., p_expected_version)`:
   - `SELECT … FOR UPDATE` on the concept row (ownership check + serialization).
   - If `iteration_count <> p_expected_version`, it raises `VERSION_CONFLICT` **before any write**.
   - Otherwise it computes `version = iteration_count + 1`, inserts the iteration, and updates `concepts.current_mastery`, `iteration_count`, `next_review_at`, `updated_at` in the same transaction.

**Why `expectedVersion`**: AI evaluation is slow and happens outside the row lock. Without the check, a second tab could persist a version whose prompt anchors came from an outdated version. The client sends the version it read; a stale submission is rejected rather than persisted.

The API maps `CONCEPT_NOT_FOUND` → `404 NOT_FOUND` and `VERSION_CONFLICT` → `409 CONFLICT`. The client refreshes and asks the user to resubmit.

### 5.7 Duplicate Concept Handling
- Order of operations for V1: `validate → embed → duplicate search → AI evaluation → RPC`. If a duplicate is suspected, return `409` before calling the LLM (no wasted spend).
- If any candidate has `hybrid_score >= 0.60` and `forceCreate` is not `true`, return `409 DUPLICATE_SUSPECTED` with `details: { candidates: HybridSearchResult[] }`.
- The UI shows a “similar concepts exist” warning; “Create anyway” resubmits with `forceCreate: true`.
- No hard uniqueness constraint on `(user_id, title)` exists (soft warning only). Idempotency in §5.6 prevents accidental duplicates from retries, not deliberate near-duplicates.

### 5.8 LLM & Embedding Failure Handling
- **Timeout**: 30 s per LLM call.
- **Timeout or malformed/invalid JSON**: retry once; a second failure returns `502 LLM_FAILURE`.
- **No partial writes**: on any AI failure, no database mutation occurs.
- **Embedding failure at V1**: returns `502 EMBEDDING_FAILURE`; creation is blocked (embedding is required for search).
- **V2+**: no new embedding is required (the concept embedding is unchanged).
- The frontend preserves the user's input and offers Retry on `502`.

### 5.9 Embedding Requirements
- Dimension: 1536.
- Generated from `title` + `aliases` at creation.
- Used by hybrid search only; never exposed in API responses.

---

## 6. User Flows & UI States

### 6.1 Dashboard `/`
- **Components**: hybrid search bar (300 ms debounce), due-for-review queue, domain-grouped library.
- **States**:
  - `loading` — skeleton for search results, queue, and library.
  - `empty` — zero concepts: onboarding card “Explain your first concept”.
  - `error` — fetch failure: inline message + Retry.
  - **Search**: `idle` → `debouncing` → `loading` → `results` → `no-results` (card `[+ Create Concept "{query}"]`) → `error`.
  - **Due queue**: `next_review_at <= NOW()`, most overdue first; each row shows mastery bar and version badge (`V{n}`).
- Search requests must be cancelable (`AbortController`) so out-of-order responses cannot overwrite newer results.
- Clicking a due concept opens `/concepts/[id]/practice`; clicking a library concept opens `/concepts/[id]`.

### 6.2 Practice Workspace `/concepts/new` and `/concepts/[id]/practice`
- **New mode**: inputs `title` (required), `domain`, `aliases` (comma-separated), `userInput` (markdown textarea). The client generates `conceptId` once per draft; retries reuse it.
- **Blind-recall mode**: past `user_input`, previous diagnostic tables, and `standard_knowledge` are hidden by default. Header shows the title and attempt counter (e.g. `Review Attempt #3`). A collapsed accordion `[Peek at Previous Knowledge Gaps]` reveals only `remaining_gaps` tags from `V(N-1)`. The client sends the loaded `iteration_count` as `expectedVersion`.
- **States**: `loading` concept · `404` not-found · `error` · `invalid-input` · `submitting` (disabled + spinner + `aria-busy`) · `ai-error` (banner, input preserved, Retry) · `version-conflict` (409: explain another attempt was saved, reload) · unsaved-changes warning on navigation.
- `Cmd/Ctrl + Enter` submits when valid; on success redirect to `/concepts/[id]` (on `200` idempotent replay, also redirect).

### 6.3 Evolution Detail `/concepts/[id]`
- **Header**: `title`, `domain`, `aliases`, mastery trajectory (e.g. `45 → 75 → 92`), `next_review_at`, button `[Practice Again (Start V{N+1})]`.
- **Timeline (`IterationTimeline`)**: horizontal switcher `V1 (date) → V2 (date) → …`; selected version, `evolution_summary` callout, raw input viewer, and a toggle `[Compare Diff with V{N-1}]` for `version > 1` (word-level diff via `diff`).
- **Diagnostic table**: columns `Dimension` / `Your Understanding` / `Status` (badge `correct` / `partial` / `missing`) / `Adjustment` / `Supplement`; exactly five rows.
- **Reference baseline**: `standard_knowledge` rendered via `react-markdown`, with active `remaining_gaps` badges pinned at the top.
- **States**: `loading` · `404` · `error` · diff `off/on` · no-history fallback · markdown-render fallback · empty `remaining_gaps`; mobile timeline scrolls horizontally or collapses.

---

## 7. API Contracts

All endpoints are server-side Route Handlers. The active user is `process.env.DEFAULT_USER_ID`.

### 7.1 Common Error Envelope
```jsonc
{ "error": { "code": "INVALID_INPUT", "message": "Human-readable", "details": null } }
```
| Code | HTTP | When | `details` |
|---|---|---|---|
| `INVALID_INPUT` | 400 | Validation failure | field-level messages |
| `NOT_FOUND` | 404 | Concept missing or not owned | `null` |
| `DUPLICATE_SUSPECTED` | 409 | Near-duplicate without `forceCreate` | `{ candidates: HybridSearchResult[] }` |
| `CONFLICT` | 409 | Stale `expectedVersion` | `{ currentVersion: number }` |
| `LLM_FAILURE` | 502 | Timeout/malformed JSON after retry | `null` |
| `EMBEDDING_FAILURE` | 502 | Embedding generation failed | `null` |
| `INTERNAL` | 500 | Unhandled server error | `null` |

### 7.2 `POST /api/iterations`
**Request**
```jsonc
{
  "conceptId": "uuid",           // required: client-generated idempotency key on V1; concept id on V2+
  "title": "Java synchronized",  // required on V1; ignored on V2+
  "domain": "Java Concurrency",  // optional on V1; ignored on V2+
  "aliases": ["monitor lock"],   // optional on V1; ignored on V2+
  "userInput": "…",              // required
  "expectedVersion": 2,          // required on V2+; ignored on V1
  "forceCreate": false           // V1 only; bypass duplicate warning
}
```
**Success** — `201` when `created = true`, otherwise `200`:
```jsonc
{
  "conceptId": "uuid",
  "iterationId": "uuid",
  "version": 2,
  "created": true,                // false on an idempotent V1 replay
  "masteryScore": 80,             // server-computed final
  "previousMasteryScore": 75,     // null on V1
  "aiFeedback": { /* §5.2, mastery_score overwritten with final */ },
  "nextReviewAt": "2026-12-12T00:00:00.000Z"
}
```
**Errors**: `400`, `404`, `409` (`DUPLICATE_SUSPECTED` | `CONFLICT`), `502`, `500` per §7.1.

### 7.3 `GET /api/concepts/search?q=<query>`
- Trim `q`.
- **Empty `q`**: return the 10 most recently updated concepts as `HybridSearchResult` rows with scores `0`.
- **Non-empty**: generate the query embedding and call `search_concepts_hybrid` with `{ query_text, query_embedding, target_user_id, match_count: 10 }`.
```jsonc
{ "query": "sync", "results": [ /* HybridSearchResult[] */ ] }
```
- Errors: `502 EMBEDDING_FAILURE`, `500`.

### 7.4 `GET /api/concepts`
```jsonc
{
  "due": [ /* ConceptSummary[] — next_review_at <= NOW(), most overdue first */ ],
  "library": [
    { "domain": "Java Concurrency", "concepts": [ /* ConceptSummary[], updated_at DESC */ ] },
    { "domain": "Uncategorized", "concepts": [ ] }
  ]
}
```
`ConceptSummary` = `id`, `title`, `domain`, `aliases`, `currentMastery`, `iterationCount`, `nextReviewAt`, `updatedAt`.

### 7.5 `GET /api/concepts/[id]`
```jsonc
{ "concept": { /* Concept */ }, "iterations": [ /* Iteration[], version ASC */ ] }
```
- `404 NOT_FOUND` when the concept does not exist or belongs to another user.

---

## 8. Database RPC Contracts (see `supabase/schema.sql`)

| Function | Purpose | Returns |
|---|---|---|
| `search_concepts_hybrid(query_text, query_embedding, target_user_id, match_count, text_weight, vector_weight)` | Hybrid retrieval | `id, title, aliases, domain, current_mastery, iteration_count, next_review_at, text_score, vector_score, hybrid_score` |
| `create_concept_with_iteration(p_concept_id, p_user_id, p_title, p_aliases, p_domain, p_embedding, p_standard_knowledge, p_user_input, p_ai_feedback, p_mastery_score, p_next_review_at)` | Atomic, idempotent V1 create | `concept_id, iteration_id, version, created` |
| `append_iteration(p_concept_id, p_user_id, p_expected_version, p_user_input, p_ai_feedback, p_mastery_score, p_next_review_at)` | Atomic V2+ append + concept update | `iteration_id, version, iteration_count` |

All functions are `SECURITY DEFINER` with `SET search_path = public, pg_catalog`.

---

## 9. Shared Type Contracts (`types/database.ts`)
- `Concept`, `Iteration`
- `ComparisonRow`, `AIFeedback`
- `HybridSearchResult`
- `ConceptSummary`
- API payloads: `CreateIterationRequest`, `IterationResponse`, `ConceptDetailResponse`, `ConceptListResponse`, `SearchResponse`, `ApiError`

Enums: `DiagnosticDimension` (five values), `DiagnosticStatus` (`correct | partial | missing`), `ApiErrorCode`.

`CreateIterationRequest` includes `expectedVersion?: number` and `forceCreate?: boolean`; `IterationResponse` includes `created: boolean`.

---

## 10. Acceptance Criteria
- [ ] `npx tsc --noEmit` passes with strict mode.
- [ ] V1 creates concept + iteration atomically; a forced failure leaves zero rows.
- [ ] Replaying V1 with the same `conceptId` returns `created = false`, the original iteration, and creates no extra row.
- [ ] V2+ appends `version + 1` and updates concept state atomically.
- [ ] A stale `expectedVersion` returns `409 CONFLICT` and writes nothing.
- [ ] `ai_feedback.mastery_score`, `iterations.mastery_score`, and `concepts.current_mastery` are always equal to the server-computed `final`.
- [ ] Timeout / malformed JSON retries once, then returns `502` with no DB writes.
- [ ] Inputs under 15 chars or 5 words are rejected with `400`.
- [ ] Score clamping matches §5.4 exactly for regression and all-gaps-closed cases.
- [ ] Scheduling matches §5.5 for all three score bands.
- [ ] Near-duplicate creation returns `409 DUPLICATE_SUSPECTED` with candidates; `forceCreate: true` succeeds.
- [ ] The functional trigram index `idx_concepts_title_lower_trgm` exists on `lower(title)`.
- [ ] Hybrid search returns results for typo, alias, and semantic queries.
- [ ] Dashboard, practice, and detail pages implement every state listed in §6.

---

## 11. Decision Log

| ID | Decision | Choice |
|---|---|---|
| D1 | Write atomicity | Database RPC functions (`create_concept_with_iteration`, `append_iteration`) |
| D2 | Duplicate concepts | Soft warning via hybrid search + `forceCreate` override; no unique constraint |
| D3 | Score anchoring | Bounded decrease (`prev-10`; `prev-25` on regression); all-gaps-closed floor `prev+3` |
| D4 | Trivial input | Backend hard rejection (`<15` chars or `<5` words) + frontend hints |
| D5 | v1.0 scope | No edit/delete/archive, no `deleted_at`, keep `DEFAULT_USER_ID` |
| D6 | Concurrent anchoring | Optimistic `expectedVersion` check in `append_iteration` → `VERSION_CONFLICT` (409) |
| D7 | Score authority | Server computes `final` from the diagnostic table and overwrites `ai_feedback.mastery_score` |
| D8 | Trigram index | Functional GIN index on `lower(title)`; aliases not indexed in v1 |
| D9 | V1 idempotency | Client-generated `conceptId` as idempotency key; replay returns the original V1 |
| D10 | Retry semantics | Retry once on timeout or malformed JSON; then `502 LLM_FAILURE` |
| — | Five dimensions | Canonicalized to `Accuracy`, `Completeness`, `Mechanism Depth`, `Edge Cases`, `Application`; concept-specific detail lives in row content |
