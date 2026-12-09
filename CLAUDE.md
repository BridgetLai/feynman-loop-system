# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview
**FeynmanLoopSystem** is an active-recall and iterative knowledge-evolution system. Users explain technical concepts in their own words, receive structured 5-dimension AI diagnostics (accurate, partial, missing) alongside a complete reference baseline, and revisit concepts via spaced repetition to track versioned cognitive growth (`V1 -> V2 -> V3`).

- **Product Specs**: `docs/PRD.md`
- **Database Schema & Hybrid Search RPC**: `supabase/schema.sql`
- **Phased Roadmap**: `docs/DEVELOPMENT_PLAN.md`

## Tech Stack
- **Framework**: Next.js 14+ (App Router), TypeScript (Strict), Tailwind CSS, Shadcn UI
- **Database**: Supabase (PostgreSQL + `pgvector` + `pg_trgm`)
- **AI**: OpenAI SDK (JSON mode with `response_format: { type: "json_object" }`, 1536-dim embeddings)
- **Utilities**: `diff` (for comparing iteration inputs), `react-markdown` + `remark-gfm`

## Commands
- `npm run dev`: Start local development server
- `npm run build`: Run production build and full TypeScript check
- `npm run lint`: Run ESLint
- `npx tsc --noEmit`: Fast type-check without building

## Communication
- **Chat Replies**: Reply in Simplified Chinese in the chat window unless explicitly instructed otherwise.
- **Documentation Language**: Write all generated `.md` files (PRDs, READMEs, guides, docstrings) strictly in English unless explicitly instructed otherwise.

## Architecture & Domain Conventions
- **API-Only LLM**: Call models through an OpenAI-compatible hosted API (`OPENAI_API_KEY` / `OPENAI_MODEL` / `OPENAI_EMBEDDING_MODEL`, with optional `OPENAI_BASE_URL`). Do not introduce local model hosting (Ollama, LM Studio, local weights) as a requirement — not every user can run one.
- **Append-Only Iterations**: In `iterations`, each review creates a new row (`version = N + 1`). Keep historical `user_input` and `ai_feedback` immutable so diff comparisons remain accurate.
- **Blind-Recall Review Mode**: On `/concepts/[id]/practice`, hide past `user_input`, past diagnostics, and `standard_knowledge` by default; expose only a collapsed toggle for `remaining_gaps` keywords.
- **Score Anchoring**: When evaluating `version > 1`, pass the previous `user_input`, `mastery_score`, and `remaining_gaps` to the LLM prompt to prevent score drift when the user improves.
- **Schema Source of Truth**: Match `supabase/schema.sql` and the `search_concepts_hybrid` RPC signature exactly. Update `supabase/schema.sql` before modifying database queries.
- **Shared Types**: Centralize all database models and AI JSON response interfaces in `types/database.ts`.
- **MVP Auth**: Until Supabase Auth is wired up, read `process.env.DEFAULT_USER_ID` in server routes as the active user ID.

## Workflow
- Follow `docs/DEVELOPMENT_PLAN.md` sequentially (Milestone 1 -> 2 -> 3).
- Run `npx tsc --noEmit` after modifying TypeScript files to verify type safety before finishing a task.
