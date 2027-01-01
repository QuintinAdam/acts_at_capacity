# Agent Integration Guide

`acts_at_capacity` ships a first-class, self-contained agent skill at [`skills/acts_at_capacity/SKILL.md`](https://github.com/QuintinAdam/acts_at_capacity/blob/main/skills/acts_at_capacity/SKILL.md), packaged directly inside the released gem alongside `lib/`, `app/`, and `config/`.

## Why Ship an Embedded Skill?

When AI coding assistants (Claude Code, Codex, Cursor, Gemini CLI, etc.) integrate capacity logic into a Rails app, they frequently make subtle concurrency mistakes:

- Writing racy `count < limit` checks outside a lock
- Adding `has_many ..., as: :holder` even though `holder_id` is a `string`
- Mutating `LedgerEntry` rows instead of calling `adjust_weight!` / `reschedule!` / `release!`
- Forgetting `authenticate_admin` when mounting the Engine
- Using raw SQL `NULL` for `slot` or `tenant_id` instead of canonical `""`

Pointing your agent at the embedded `SKILL.md` gives it the exact DSL, precedence rules, error classes, tenancy invariants, and common pitfalls in one concise reference.

## Loading the Skill in Your Project

Locate the installed gem path and copy or symlink the skill directory into your assistant's skills folder:

```bash
GEM_PATH=$(bundle show acts_at_capacity)
mkdir -p .agents/skills
cp -R "$GEM_PATH/skills/acts_at_capacity" .agents/skills/acts_at_capacity
```

Or reference it directly from your project's `CLAUDE.md` / `AGENTS.md`:

```markdown
When modifying scheduling, delivery caps, checkout holds, or capacity calendars,
follow the gem's embedded skill: run `bundle show acts_at_capacity` and read
`skills/acts_at_capacity/SKILL.md` before editing code.
```

## Non-Negotiable Invariants for Agents

1. Always perform writes through `claim_capacity!`, `claim_capacity`, `claim_hold!`, or `Reservation` lifecycle methods — never insert `Reservation` rows directly.
2. Always pass `force_reason:` when invoking `force: true`.
3. Keep PostgreSQL transactions at `READ COMMITTED` when calling `claim_*!`.
4. Always configure `config.authenticate_admin` before mounting `ActsAtCapacity::Engine`.
5. Run `capacity_ledger.reconcile` in integration tests covering custom workflows.
