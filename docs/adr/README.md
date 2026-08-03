# Architecture Decision Records

Every material decision in KlyxSign is written down here, once, with the context
that produced it. Records are **immutable**: a later decision supersedes an earlier
one instead of editing it, so the sequence reads as the reasoning, not the outcome.

| # | Decision | Status |
|---|---|---|
| [0001](0001-hexagonal-ports-and-adapters.md) | Hexagonal ports and adapters with a Foundation-only shared module | Accepted |
| [0002](0002-first-party-only-codebase.md) | A 100% first-party codebase, enforced by a provenance gate | Accepted |
| [0003](0003-conventional-commits-and-linear-history.md) | Conventional Commits, mandatory scopes, linear history on `main` | Accepted |
| [0004](0004-semantic-versioning-and-release-train.md) | Semantic Versioning driven by commit types | Accepted |
| [0005](0005-ios-16-floor.md) | iOS 16.0 deployment floor with an escalating capability ladder | Accepted |
| [0006](0006-signing-engine-ownership.md) | Own the signing engine end to end | Accepted |
| [0007](0007-vault-format.md) | An authenticated, bounded vault format with published vectors | Accepted |
| [0008](0008-browser-portal-first-party-libraries.md) | The portal ships hand-written QR and ZIP code | Accepted |

## Writing a record

1. Copy [`template.md`](template.md) and give it the next number.
2. Fill in **Context**, **Decision**, **Consequences**, and **Alternatives** — the
   alternatives are what make a record useful in a year.
3. Land it in the same pull request as the change it describes.
4. List it in the table above with status `Accepted`.
5. To change a decision, write a new record and mark the old one `Superseded by
   NNNN`. Never rewrite a merged record.
