# is.ars.zeugwart.DEC-002 — Sign with Developer ID

- **Status:** accepted
- **Date:** 2026-10-12
- **Context:** A TCC grant survives a rebuild only if the new build satisfies the designated
  requirement recorded with the grant. Ad-hoc signing records one code hash per build, so every build
  is a new identity. Two identities keep a stable requirement: Developer ID (requirement on Apple's
  anchor, the bundle id and the Team ID, documented by Apple to survive certificate renewal), or a
  self-signed code-signing certificate (requirement on the certificate's hash, stable only as long as
  that one certificate is never regenerated; inferred from Apple's rule, not measured).
- **Decision:** The owner holds an Apple Developer Program membership and decided on Developer ID.
  Rules that follow: never ad-hoc; never an Apple Development certificate (its requirement differs,
  and switching later re-prompts); hardened runtime on (`codesign --options runtime`). The signing
  identity is supplied by whoever builds (`ZEUGWART_SIGN_IDENTITY`, required, no default); the build
  never creates, downloads or exports a certificate or key. A locally built bundle that is never
  quarantined needs no notarisation.
- **Alternatives considered:**
  - A self-signed certificate, created once and never regenerated.
  - Run T0 with both identities and keep the one that passes.
- **Consequences / accepted cost:** Building a bundle that keeps its grants needs a paid Apple
  Developer Program membership; the self-signed route remains a documented fallback, at the cost of
  one re-prompt if a deployment ever switches between the two. The hardened runtime gates some
  resources behind entitlements (see is.ars.zeugwart.DEC-014). Grants are keyed to the bundle id, so
  changing the bundle id costs a fresh grant sitting (see is.ars.zeugwart.DEC-028).
- **Evidence:** T0 on 2026-10-12: the stored requirement decodes to the Developer ID designated
  requirement for the bundle id; a rebuild with a new version raised no prompt; the ad-hoc counter-case
  could not even launch through `SMAppService`. T7 on every upgrade since: no prompt, no row change
  (13 cycles by 2026-10-14).
- **Supersedes:** none
