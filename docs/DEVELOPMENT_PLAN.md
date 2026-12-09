# Phased Development Plan — FeynmanLoopSystem

Follow these three milestones sequentially. Verify `npx tsc --noEmit` and runtime behavior at the end of each milestone before proceeding.

---

## Milestone 1: Project Scaffolding, Supabase Setup & Type Contracts
**Goal**: Initialize the Next.js codebase, install dependencies, and lock down TypeScript interfaces against `supabase/schema.sql`.

1. **Initialize Project**: Set up Next.js 14+ (App Router, TypeScript, Tailwind CSS) and install `@supabase/supabase-js`, `@supabase/ssr`, `openai`, `lucide-react`, `react-markdown`, `remark-gfm`, and `diff` (`@types/diff`).
2. **UI Primitives**: Initialize Shadcn UI components (`button`, `input`, `textarea`, `card`, `badge`, `tabs`, `progress`, `skeleton`, `accordion`).
3. **Environment Template**: Create `.env.example` containing `NEXT_PUBLIC_SUPABASE_URL`, `NEXT_PUBLIC_SUPABASE_ANON_KEY`, `SUPABASE_SERVICE_ROLE_KEY`, `OPENAI_API_KEY`, `OPENAI_BASE_URL`, `OPENAI_MODEL`, `OPENAI_EMBEDDING_MODEL`, and `DEFAULT_USER_ID`.
4. **Shared Types (`types/database.ts`)**: Define strict TypeScript interfaces matching `supabase/schema.sql` and `docs/PRD.md`:
   - `Concept`
   - `Iteration`
   - `ComparisonRow` & `AIFeedback`
   - `HybridSearchResult`
5. **Clients**: Configure `lib/supabase/client.ts`, `lib/supabase/server.ts`, and `lib/openai.ts`.

---

## Milestone 2: Core Backend APIs & AI Diagnostic Engine
**Goal**: Implement the AI evaluation pipeline, spaced repetition scheduler, append-only iteration persistence, and hybrid search endpoint.

1. **AI Service (`lib/ai-service.ts`)**:
   - `generateEmbedding(text: string): Promise<number[]>`: Generates a 1536-dim embedding vector.
   - `evaluateUnderstanding(params)`: Uses JSON mode (`response_format: { type: "json_object" }`). For `version > 1`, injects `previousInput`, `previousScore`, and `previousGaps` as scoring anchors to prevent score drift.
2. **Iteration Submission API (`app/api/iterations/route.ts` - `POST`)**:
   - `V1`: the client-generated `conceptId` is the idempotency key; `create_concept_with_iteration` inserts concept + V1 atomically and returns `created` (a replay returns the original iteration).
   - `V2+`: require `expectedVersion`; fetch the latest iteration for anchoring -> AI evaluation -> `append_iteration` (atomic; a stale version raises `VERSION_CONFLICT` -> `409`).
3. **Hybrid Search API (`app/api/concepts/search/route.ts` - `GET`)**:
   - Generates query embedding and calls `supabase.rpc('search_concepts_hybrid', ...)`. Falls back to recent concepts when `q` is empty.
4. **Concept Retrieval APIs (`app/api/concepts/route.ts` & `app/api/concepts/[id]/route.ts`)**:
   - Returns due review queue, domain-grouped concepts, and full concept details with `iterations` ordered by `version ASC`.

---

## Milestone 3: Frontend Workspaces & Evolution Diff UI
**Goal**: Build the dashboard, blind-recall practice workspace, and versioned evolution detail page.

1. **Dashboard (`app/page.tsx`)**:
   - Debounced hybrid search bar with instant dropdown/grid results and a `[+ Create Concept]` fallback card.
   - "Due for Review" queue and domain-grouped knowledge library.
2. **Blind-Recall Practice Workspace (`app/concepts/new/page.tsx` & `app/concepts/[id]/practice/page.tsx`)**:
   - Hides historical inputs, diagnostics, and `standard_knowledge` during review; provides a collapsed hint toggle for `remaining_gaps`.
   - Supports `Cmd/Ctrl + Enter` submission and redirects to `/concepts/[id]` upon completion.
3. **Evolution & Gap Analysis Page (`app/concepts/[id]/page.tsx`)**:
   - Header with mastery score trajectory (`V1 -> V2 -> V3`) and next review timestamp.
   - `components/IterationTimeline.tsx`: Version tabs, `evolution_summary` callout, toggleable word-level `diff` comparison against `V(N-1)`, and the 5-dimension diagnostic table.
   - Markdown-rendered `standard_knowledge` section with pinned `remaining_gaps` badges.
