# Release standards

How a KlyxSign release is versioned, produced, and published. The automation lives in
`.github/workflows/release.yml`; this document is the contract it implements.

## Versioning

KlyxSign follows [Semantic Versioning 2.0.0](https://semver.org) as
`vMAJOR.MINOR.PATCH`, with `vX.Y.Z-rc.N` for a release candidate.

| Change since the last tag | Bump |
|---|---|
| any `type(scope)!:` commit, or a `BREAKING CHANGE:` footer | **MAJOR** |
| any `feat` commit | **MINOR** |
| `fix`, `perf`, `refactor`, `docs`, `build`, `ci`, `chore` | **PATCH** |

- `0.y.z` is pre-stable: the app surface may still move, and a MINOR bump may change
  behaviour. `1.0.0` is the first tag whose public surface is frozen.
- A released tag is **immutable**. A defect ships as a new patch; a tag is never
  moved, deleted, or re-pointed.
- The version appears in three places that must agree: the tag, `MARKETING_VERSION`
  in `project.yml` (shape-checked as `MAJOR.MINOR.PATCH`), and the feed written by
  the release job. The job fails if the tag is not SemVer or the feed disagrees.

## What a release publishes

| Artefact | Contents |
|---|---|
| `KlyxSign.ipa` | unsigned, universal host build with the Live Activity extension |
| `KlyxSign.ipa.sha256` | the digest the feeds quote |
| `CHANGELOG.md` | generated from the commits in the release |
| `docs/site/source.json` | Stable feed: newest release, up to 25 versions, plus `apps[]` |
| `docs/site/nightly.json` | Beta feed, only for `-rc.N` tags |

Both feeds carry the portal's own `versions[]` shape **and** the interoperable
`apps[]` view, written together so a repository reader and the portal never disagree.

## Release process

1. **Merge.** `main` is linear; pull requests are squash-merged and the title becomes
   the commit subject.
2. **Confirm the gates are green** on the exact commit to be released: `integrity`,
   `commits`, `pr-title`, `repo-budget`, `signer-output`, `transport-abi`, `build`,
   `simulator`.
3. **Tag.** `git tag -a vX.Y.Z -m "vX.Y.Z" && git push origin vX.Y.Z`.
4. **The workflow runs.** It resolves the version, builds unsigned, packages the IPA,
   computes the SHA-256, regenerates the changelog from Conventional Commits, updates
   the feed, **verifies the feed against the artefacts**, publishes the GitHub
   Release, and redeploys Pages.
5. **Verify after the fact.** The attached IPA's digest matches the feed; the portal
   shows the new version; `minOS` still reads the deployment floor.

A `workflow_dispatch` run can re-release an **existing** tag (for example after a
transient runner failure). It cannot create a new version, and it cannot move a tag.

## Pre-releases

`vX.Y.Z-rc.N` tags build the same way but publish to the Beta feed and are marked
pre-release on GitHub. A release candidate never advances the Stable feed, and the
portal labels it as beta.

## Deployment floor

Every release publishes `minOS` equal to `project.yml`'s `deploymentTarget`
(`16.0`). `Tools/klyx-arch-check.py` asserts that `source.json`, `app.js`, and the
static strings in `index.html` all agree with `project.yml`, so raising the floor
cannot silently leave a feed advertising an older one.

## What is never automated

- Signing the host: the published IPA is deliberately unsigned.
- Publishing credentials: no key, profile, or `.p12` is ever uploaded or stored.
- Posting to social channels.

## If a release is broken

Publish a patch. If the artefact itself is wrong (a truncated IPA, a wrong digest),
delete **the release** — not the tag — mark it as withdrawn, and publish the next
patch with a note in `CHANGELOG.md`. Users who already downloaded the withdrawn asset
keep a file whose digest no longer matches any feed entry, which is the correct
signal.
