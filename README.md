# FeynmanLoopSystem

An active-recall and iterative knowledge-evolution system built with Next.js, Supabase (`pgvector` + `pg_trgm`), and LLMs.

## Core Workflow
1. **Active Recall (`V1`)**: Explain a technical concept in your own words without looking at notes.
2. **5-Dimension AI Diagnosis**: Receive structured feedback highlighting what is **Accurate**, **Partial**, or **Missing**, alongside a complete reference guide.
3. **Spaced Repetition & Blind Review (`V2+`)**: Revisit concepts on schedule with past answers hidden, then compare your cognitive growth across versions using interactive text diffs.
4. **Hybrid Semantic Search**: Find existing concepts using fuzzy keywords, aliases, or natural language queries.

## Quick Start
1. Create a Supabase project and run `supabase/schema.sql` in the SQL Editor.
2. Copy `.env.example` to `.env.local` and fill in your Supabase and OpenAI credentials.
3. Install dependencies and start the dev server:
   ```bash
   npm install
   npm run dev
   ```

## Documentation
- [CLAUDE.md](./CLAUDE.md) — AI coding conventions and architecture rules
- [Product Requirements Document](./docs/PRD.md) — Full product specs and API contracts
- [Phased Development Plan](./docs/DEVELOPMENT_PLAN.md) — 3-milestone implementation guide
