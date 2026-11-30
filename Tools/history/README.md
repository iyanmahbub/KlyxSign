# History builder

`build-history.py` replays a flat snapshot as an ordered, reviewable history.

The working tree of `docs/`, `KlyxSign/`, `Tools/`, the workflows and the decision
records is the result of one large reference and identity cleanup. Shipping that as a
single commit would leave the repository with no history: no commit to bisect, no
change to blame, and nothing that explains why a module exists. This script rebuilds
the sequence the project would have had, one brick at a time.

## What it guarantees

- **The tree is identical.** The replay ends by comparing `HEAD^{tree}` with the tree
  of the branch it was given and aborts on any difference. The final commit is
  byte-for-byte the snapshot.
- **Every commit does something.** A file is introduced once and rewritten at most
  once, so no commit is empty and no file is touched by two unrelated steps.
- **Every commit is legal.** Types and scopes come from the vocabulary in
  `CONTRIBUTING.md`; subjects match the grammar CI enforces.
- **It is reproducible.** Same input, same commit ids.

## Usage

```sh
python3 Tools/history/build-history.py --out <branch>
```

The branch is created or moved in place. On a tree mismatch the branch is left alone
for inspection and the exit status is non-zero.

## Layout of the plan

`BRICKS` is the sequence, written in phases (foundation, shared ports, the C cores,
the design system, the signing engine, enrollment, catalog, guest runtime, delivery,
analysis, state, the app shell, the screens, tests, tooling, portal, CI, governance,
then the cleanup). Each entry names the paths it writes and says why the step exists.

`MERGE_GROUPS` folds an absorbed brick into the one that supersedes it, and
`DROP_KEYS` removes a brick whose change a later one already carries. Those two tables
are the only levers for changing the commit count.

A path that differs from the base tree is introduced in its pre-cleanup form and
rewritten once, by the brick that lands its final bytes. That is what makes the
cleanup commits real diffs rather than no-ops, and it is why the same file can appear
in an early brick and in exactly one later one.

## Verifying a rebuilt branch

```sh
python3 Tools/history/verify-history.py --branch main --expect 41fa05cb4ff46016a06337aff7bdfb8091ee71d1
```

It fails on a merge, a second root, a commit that does not match the grammar, a scope
outside `CONTRIBUTING.md`, an empty diff, a timestamp that does not advance, or a tree
that is not the expected one.
