# is.ars.zeugwart.DEC-014 — Claim the Calendars entitlement under the hardened runtime

- **Status:** accepted
- **Date:** 2026-10-12
- **Context:** Building the `events` capability (is.ars.zeugwart.DEC-011), builds 8 and 9 behaved
  differently for the two grants: the Reminders request raised a prompt and was granted, while the
  Calendar request returned `granted=false` with no error within 60 ms, and the TCC daemon was never
  asked. The hardened runtime (required by is.ars.zeugwart.DEC-002) gates Calendars, Address Book,
  Location, Photos and Apple Events behind resource-access entitlements; Reminders and Files & Folders
  are not on that list.
- **Decision:** Taken while building milestone M2. The bundle's entitlements file
  (`bundle/Zeugwart.entitlements`) claims `com.apple.security.personal-information.calendars`, and
  nothing else.
- **Alternatives considered:**
  - Sign without the hardened runtime (rejected: it is part of the signing rules and needed for
    notarized distribution).
  - Leave Calendar out of v1 and ship Reminders only.
- **Consequences / accepted cost:** The entitlement is part of the signature, so it must stay in every
  build; a build without it silently loses Calendar access. Adding it did not change the designated
  requirement, so no grant was lost. Any future capability on the gated list (Address Book, Location,
  Photos, Apple Events) needs its own entitlement in the same file.
- **Evidence:** after the entitlement (build 10) the Calendar prompt appeared and was granted. The
  existing Reminders row survived the re-sign. Four TCC rows, one requirement, unchanged through the
  following upgrade cycles (T7).
- **Supersedes:** none
