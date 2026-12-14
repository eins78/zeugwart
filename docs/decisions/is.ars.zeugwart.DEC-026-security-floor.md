# is.ars.zeugwart.DEC-026 — Security floor before the first announced release

- **Status:** accepted
- **Date:** 2026-10-17
- **Context:** v1 identifies a client by the socket it connects to and accepts any peer with the
  broker's own uid (is.ars.zeugwart.DEC-001). Any process of the same user can therefore act as any
  client. That is no weaker than the terminal grants it replaces, and comparable same-user brokers
  disclaim isolation between same-user apps in the same way. The claim that only one program needs
  the privacy grants is true about the count from the first day; it is true about security only once
  the peer is authenticated as a specific program.
- **Decision:** The owner decided that all three of the following are in place before the first
  announced release:
  1. A code-signature check of the peer: `LOCAL_PEERTOKEN`, then `SecCodeCopyGuestWithAttributes` and
     `SecCodeCheckValidity` against a designated requirement per client, never the PID.
  2. A threat-model document.
  3. Disclosure machinery: a `SECURITY.md`, private vulnerability reporting on the repository host, and
     a `security.txt`.
- **Alternatives considered:**
  - Disclosure machinery and threat model first; release with v1 authentication and a disclaimer, and
    add the code-signature check in a later release.
  - Disclosure machinery only.
- **Consequences / accepted cost:** The public-but-unmarketed repository (is.ars.zeugwart.DEC-019) is
  not an announced release and may exist before the floor is met, with the v1 limitation stated in its
  README. No announcement, listing or launch happens until all three items exist. The code-signature
  check replaces only the identity layer; the rest of the request path is unchanged.
- **Evidence:** none yet.
- **Supersedes:** none
