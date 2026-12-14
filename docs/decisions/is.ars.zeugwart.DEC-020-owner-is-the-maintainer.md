# is.ars.zeugwart.DEC-020 — The maintainer owns the project personally

- **Status:** accepted
- **Date:** 2026-10-14
- **Context:** A public repository needs a copyright holder, an account to live under, and a signing
  identity for the builds it describes. The candidates were the maintainer personally or an
  organisation. A repository owned by a person can move to an organisation
  later; the reverse needs the organisation's consent.
- **Decision:** The owner decided that the maintainer owns the project personally: the maintainer's
  name in the copyright line (`LICENSE`, `NOTICE` and the bundle's `Info.plist`), the maintainer's own
  account, the maintainer's own Developer ID. The owner framed it as a decision for now, to be lived
  with while the tool is built. The owner confirmed it on 2026-10-17.
- **Alternatives considered:**
  - An organisation as owner, with its copyright line and maintenance as part of a role there.
  - The maintainer now, with the stated intent to offer a transfer to an organisation if the project
    ever becomes a polished open-source project.
- **Consequences / accepted cost:** Maintenance depends on one person. A later transfer to an
  organisation remains possible. Nobody else's signing identity is implied: builds by others sign with
  their own identity (`ZEUGWART_SIGN_IDENTITY`).
- **Evidence:** none (an ownership choice).
- **Supersedes:** none
