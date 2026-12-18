# Single-branch integration policy

**Normative scope:** IntelAvbFilter repository governance. This policy complements the [issue lifecycle contract](github-issue-status-management.md) and existing merge, review, traceability, CI and HIL requirements. It does not change those requirements or create a product requirement.

## One permanent integration branch

- `master` is the sole permanent integration branch and authoritative integrated baseline. Do not establish permanent `main`, `develop`, integration, staging, production, or release branches.
- Work on short-lived, purpose-specific branches created from current `master`. Each branch serves one governing issue or one explicitly scoped governance task; linked lifecycle artifacts may belong to that same task. Keep unrelated work separate. Independent tasks may have independent temporary branches.
- Keep the entire work item (including TDD Red → Green → Refactor, where applicable, and its evidence) on its working branch. Do not create separate implementation, testing, or integration branches for successive phases of the same task.
- Keep changes small, synchronize with current `master` before integration, and verify the resulting revision according to existing applicable gates and authorization rules. If a dependency is not integrated, record it as a blocker or obtain an explicit scoped decision rather than establish an intermediate integration baseline.

## Integration and cleanup

- Open a PR targeting `master`; link the governing issue for tracked work using the lifecycle contract. A governance-only PR can record its own scoped decision without creating a product requirement.
- Integrate through the PR after all applicable required checks and reviews pass, using an allowed merge method compatible with repository rules. Do not push tracked work directly to `master`, bypass gates, or treat a working-branch merge or candidate GREEN as integrated acceptance.
- After confirming the PR is merged and no unique unintegrated work remains, retire its temporary branch. For squash merges, verify the integrated PR change and any later branch changes rather than relying on commit ancestry alone. Preserve any user or collaborator work, checked-out worktrees, and unresolved changes. An abandoned branch may be deleted only after explicit authorization to discard its remaining work. Never automatically prune existing branches or force-delete unknown or unmerged work.
- Issue closure remains subject to [the artifact-specific lifecycle and evidence rules](github-issue-status-management.md#normative-issue-closure-and-historical-evidence-2026-11-27); integration alone is not closure.

## Environments, configurations and releases

Development, staging and production describe environments or activities, not permanent branches. Debug and Release are build configurations. An authorized release/delivery uses the appropriate integrated `master` revision and its verified artifacts/tags; a hotfix follows the same short-lived branch → PR → `master` path and applicable gates. A release is not required merely to close an issue.

Illustrative workflows and older branching examples must be read in accordance with this policy. Executable workflows, branch protection, HIL authorization and applicable acceptance gates remain in force; changes to their behavior are outside this governance policy. Historical records and other repositories/submodules retain their own recorded branch identities.
