# Zeugwart

A data and permission broker for agents on Apple platforms: one signed launchd agent holds the macOS privacy (TCC)
grants once and serves scoped file access, Calendar and Reminders reads to local agent clients over per-client Unix
sockets. Specification `docs/spec.md` (ids `is.ars.zeugwart.*`), decisions `docs/decisions/`, layout and install
`README.md`.

## Commands

- `swift build`, `swift test`, `tests/gates.sh`, `scripts/trace.sh` and `scripts/scrub-check.sh` must all pass before
  a commit reaches `main`; CI runs the same five on a macOS runner.
- The acceptance scripts `tests/T*.sh` run against an installed, registered agent and change its client table for the
  duration of a test. Never run them against an install you depend on without reading the script first.
- Building a bundle needs a Developer ID Application identity: `ZEUGWART_SIGN_IDENTITY=... scripts/build-bundle.sh`.

## Conventions

- **Swift 6, strict memory safety, warnings as errors.** `unsafe` only in `ZeugwartSys`; no path-string file API
  outside `Sources/ZeugwartSys/Paths.swift`; no `try!`, `try?`, `as!`, force unwrap, `fatalError` or `precondition`
  on request paths. `tests/gates.sh` enforces all three; `docs/design/language.md` §6 has the reasons.
- **Requirement ids, not section numbers.** Code comments and tests cite `is.ars.zeugwart.<AREA>-<NNN>`; a new
  normative sentence in the spec gets a new id, an id is never reused. A decision that changes a requirement gets a
  record in `docs/decisions/`; records are never edited, only superseded.
- **Nothing machine-specific in the tree:** no home paths, account or host names, signing identities or real client
  roots. The client table in the repository is `clients.example.tsv`; an install keeps its own `clients.tsv` outside
  the repository. `scripts/scrub-check.sh` checks the shapes.
- **Markdown:** CommonMark only.
- **Commits:** a short scope prefix and the intent (`docs: …`, `tests: …`, `fs: …`).

## Plot Config

- **Branch prefixes:** idea/, feature/, bug/, docs/, infra/
- **Plan directory:** docs/plans/
- **Active index:** docs/plans/active/
- **Delivered index:** docs/plans/delivered/
- **Definition of Done:** swift build, swift test, tests/gates.sh, scripts/trace.sh, scripts/scrub-check.sh
- **Git host:** github
- **Tracker:** plot
- **CI:** github-actions
- **Worktree root:** .worktrees
- **Worker command:** PLOT_UNATTENDED=1 plot-worker-loop.sh
- **Commit style:** conventional

<!-- Written by /plot-init.
     Definition of Done: confirmed
     Git host: the remote
     CI: confirmed
     Commit style: 2 of 30 subjects
-->
