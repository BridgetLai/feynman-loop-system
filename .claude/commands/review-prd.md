Please read `CLAUDE.md`, `docs/PRD.md`, `docs/DEVELOPMENT_PLAN.md`, and `supabase/schema.sql`.

Before we write any application code or initialize Next.js, act as a Senior Technical PM and Full-Stack Architect to audit and refine `docs/PRD.md` from v0.1 into a rock-solid **v1.0 specification**.

Execute this in **two phases**:

### Phase 1: Audit & Identify Gaps (Do NOT edit files yet)
1. **Schema & API Alignment**: Cross-check `docs/PRD.md` against `supabase/schema.sql` (including `concepts`, `iterations`, and the `search_concepts_hybrid` RPC). Flag any mismatched field names, missing columns (e.g., soft delete, tag updates), or ambiguous JSON payload shapes.
2. **Edge Cases & Data Integrity**:
   - Define fallback behavior if the LLM returns malformed JSON or times out.
   - Define validation rules for trivial/empty user inputs during active recall.
   - Define transaction/rollback handling if `iterations` insertion succeeds/fails alongside `concepts` updates.
   - Define duplicate concept handling when a user creates a concept that already exists.
3. **Score Anchoring & UX States**:
   - Specify exact prompt-anchoring rules so `mastery_score` (`V1 -> V2 -> V3`) progresses fairly without arbitrary score drops.
   - Define explicit UI states (Loading, Empty, Error, and Diff view toggles) for the Dashboard, Blind-Recall Practice workspace, and Evolution Detail page.

### Phase 2: Confirm & Rewrite `docs/PRD.md`
First, present your audit findings and list **3–5 key product decisions** for me to confirm. Once I reply with my decisions, rewrite `docs/PRD.md` in English as the finalized v1.0 spec.
