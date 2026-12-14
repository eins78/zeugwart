# is.ars.zeugwart.DEC-028 — Name Zeugwart, bundle id and id prefix `is.ars.zeugwart`

- **Status:** accepted
- **Date:** 2026-10-17
- **Context:** The pre-release name was generic and already used by several other repositories, and
  the pre-release bundle id was tied to one deployment's domain. A public repository needs a name that
  encodes neither an owner's machine nor a single deployment, and a default bundle id. The bundle id
  matters more than usual here, because TCC grants are keyed to it: every user's grants carry it.
  Requirement ids and decision ids also need a stable prefix.
- **Decision:** The owner decided:
  - Name: **Zeugwart**. Tagline: "data and permission broker for agents on apple platforms".
  - Default bundle id: **`is.ars.zeugwart`**, the reverse-DNS form of a domain under the maintainer's
    control.
  - The same string is the prefix of every requirement id (`is.ars.zeugwart.<AREA>-<NNN>`) and every
    decision record id (`is.ars.zeugwart.DEC-<NNN>`).
- **Alternatives considered:**
  - `grant-broker`, with a public bundle id derived from it.
  - `tcc-broker`, same arrangement.
  - Keep the pre-release name and its bundle id as the public default.
- **Consequences / accepted cost:** Switching an existing install to the new bundle id means a fresh
  grant sitting (every TCC row is keyed to the old id) and a re-run of T0. To let such an install keep
  its id and its grants, the build takes the bundle id as a setting (`ZEUGWART_BUNDLE_ID`) whose
  default is `is.ars.zeugwart`. Ids in code comments, tests and documents are long, by design: they
  are unambiguous outside this repository.
- **Evidence:** none (a naming choice).
- **Supersedes:** none
