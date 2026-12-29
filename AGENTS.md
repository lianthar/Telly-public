# Telly fork

Fork of `usefulappmaker/Telly-public` (remote `upstream`). `origin` is
`lianthar/Telly-public`. There is no local Mac: compiling and Swift
tests run on a temporary cloud Mac. GitHub Actions
(`.github/workflows/build.yml`) can do the same, but only when started by hand.

## Branches

- `main` is the version this fork installs: upstream, plus the fork-only files,
  plus every finished feature.
- Each feature gets its own branch cut from upstream, never from `main`, so it
  can become a clean pull request later:
  `git fetch upstream && git switch -c feature/<name> upstream/main`
- Fork-only files stay out of feature branches: `AGENTS.md`, `CLAUDE.md`,
  `.github/workflows/build.yml`, the fork version, and any personal signing or
  bundle ID change.
- Compile a feature branch by itself:
  `gh workflow run build.yml --ref main -f ref=feature/<name>`
- When it passes, merge it into `main` with a merge commit (not a squash) and
  push. Keep the feature branch until upstream has accepted or declined it.
- If a feature needs another unmerged feature, cut it from that branch and say
  so in its pull request.
- Take in upstream updates with `git fetch upstream`, then merge
  `upstream/main` into `main`.

## Version

Keep upstream's version number (`MARKETING_VERSION`) as it is, so it shows what
the fork is based on. Raise `TellyForkVersion` in `Telly/Info.plist`, on `main`
only, for each new release. Settings shows both: "Telly 0.9.0, fork
version 2".

## Offering a feature upstream

Only when the owner asks. Nothing goes to upstream (pull requests, issues,
comments) without that.

`gh pr create -R usefulappmaker/Telly-public --base main --head lianthar:feature/<name>`

## Build output

Each run uploads `Telly-unsigned-ipa`. It has to be signed with your own
Apple ID before an Apple TV will install it. Keep signing files and
credentials out of the repo, which is public.
