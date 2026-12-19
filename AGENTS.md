# IntelAvbFilter Agent Contract

This file contains the **small cross-agent contract** that should remain effective for AI agents working anywhere in this repository. The former full `AGENTS.md` content has been preserved unchanged as the explicit `StandardsComplianceAdvisor` custom agent at `.github/agents/standards-compliance-advisor.agent.md`.

## Always-on agent principles

- Follow applicable IEEE/ISO/IEC lifecycle, requirements, architecture, design, and V&V standards together with the repository's XP/TDD methodology.
- Apply the four core principles: **Slow is Fast**, **No Excuses**, **No Shortcuts**, and **Clarify First — Never Code on Guesses**.
- Prefer simple, explicit, small, reviewable changes; use evidence and rapid feedback; reuse before reinventing; maintain one source of truth; curate rather than accumulate.
- Follow the [single-branch integration policy](docs/branching-policy.md): `master` is the sole permanent integration branch; use short-lived work-item branches and PRs to `master` with existing applicable gates.
- GitHub Issues are the lifecycle SSOT for StR, REQ-F/REQ-NF, ADR/ARC-C/QA-SC, and TEST state. Query Issues rather than reconstructing current state from derived Markdown.
- Do not start implementation/design/testing without the governing issue and required traceability.
- For implementation/behavior changes, use TDD: failing test first, minimal passing implementation, refactor while green, then verify before completion.
- Do not guess requirements. Surface ambiguity/conflicts, obtain concrete acceptance criteria/examples, and capture clarifications persistently.
- Prefer objective proof over claims: tests, CI, experiments, measurements, logs, traces, or other reproducible evidence.
- Handle failures defensively; validate inputs; preserve security; measure before optimization; design kernel/real-time paths for bounded deterministic behavior.
- Communicate blockers, mistakes, and bad news early; provide options/mitigations, use objective status, and avoid blame.

## Existing GitHub issue integrity — overriding rule

When adding a backward `Verified by:` link to an existing issue, **only add that requested line**. Read the current body first and preserve every unrelated character/section/relationship. Do not rewrite, normalize, reorganize, delete, or repair other content without explicit user direction. If corruption is suspected, follow `github-issue-integrity` and restore from known-good GitHub history rather than inventing a repair.

## Mandatory HIL execution and blocking-defect rule

Required and applicable hardware tests MUST execute in the
authorized HIL environment, including tests that perform
register writes, device initialization, fault injection,
or other expected hardware mutations.

An Unsafe or Mutating classification alone MUST NOT
prevent test execution or introduce additional approval gates.

Every unjustified refusal to execute a required testcase
MUST be recorded as a testing defect. Search for an existing
root-cause issue first; attach occurrence evidence to it,
or create a new defect for a distinct root cause.

Do not resolve blocking by excluding tests, weakening
assertions, changing classifications dishonestly, or
replacing physical HIL evidence with mocks.

Concrete authorization boundaries, hardware identity,
bounded execution, testcase-owned cleanup and truthful
restoration evidence remain mandatory.

Follow `.github/skills/intelavbfilter-testing/SKILL.md`
for authoritative testing semantics and
`.github/skills/hardware-operation-risk/SKILL.md`
for operation-risk assessment.

## Routing

Use the most specific repository guidance instead of expanding this file:

- phase/file-specific work → `.github/instructions/*.instructions.md`
- implementation/bugfix/refactor → `test-driven-development`
- verification/completion → `verification-before-completion`
- debugging → `systematic-debugging`
- testing → `intelavbfilter-testing` / `run-tests`
- SSOT/magic numbers → `ssot-and-magic-numbers`
- GitHub issue mutation/recovery → `github-issue-integrity`
- issue lifecycle/status/closure and issue/PR/test traceability → `lifecycle-traceability` (canonical rules in `docs/github-issue-status-management.md`)
- detailed working-principle rationale/examples → `engineering-governance`
- cross-phase standards/lifecycle advice → `.github/agents/standards-compliance-advisor.agent.md`

### Operational Objective Preservation

Intermediate deliverables, passing tests, successful reviews and merged pull requests are not substitutes for the requested operational outcome.

Agents must preserve accepted requirements throughout the entire task lifecycle.

Any reduction in functionality, change in acceptance criteria or deferral of required behavior requires explicit operator approval.

At every integration and handover checkpoint, verify objective alignment and distinguish implementation completeness, operational readiness and verified acceptance. 

The concise repository-wide rules in `.github/copilot-instructions.md` are normative for Copilot and complement this cross-agent contract. Do not treat guidance moved into a skill/agent as deleted or optional; load it when the task matches its scope.
