# is.ars.zeugwart.DEC-025 — Distribution by notarized direct download and a personal tap

- **Status:** accepted
- **Date:** 2026-10-17
- **Context:** The question of a distribution channel was put to the owner as one that only matters
  for a polished open-source project, and the owner answered it anyway. The Mac App Store does not fit
  this design: its sandbox is mandatory, there is no sandbox entitlement for the Documents folder or
  iCloud Drive as a whole, and an app whose purpose is to hand `~/Documents` to unsandboxed processes
  runs into the review guidelines (2.5.2). An official Homebrew cask needs a minimum level of
  popularity (225 stars when the author submits it).
- **Decision:** The owner decided on a notarized direct download (release archives on the repository
  host) plus a personal Homebrew tap; no Mac App Store build for now. The owner left an App Store build
  possible for a later phase, for example if the project's ownership changes.
- **Alternatives considered:**
  - Also attempt a Mac App Store build later, as a redesigned sandboxed GUI app with a sandboxed agent,
    accepting that review may refuse it.
  - Direct download only, no tap.
- **Consequences / accepted cost:** Release builds must be signed with Developer ID
  (is.ars.zeugwart.DEC-002), use the hardened runtime and be notarized, because a downloaded bundle is
  quarantined. A locally built bundle, as used so far, needs no notarisation. A tap means one more
  repository to keep in step with releases.
- **Evidence:** none yet (no release has been published).
- **Supersedes:** none
