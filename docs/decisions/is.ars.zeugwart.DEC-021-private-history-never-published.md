# is.ars.zeugwart.DEC-021 — The private repository's history is never published

- **Status:** accepted
- **Date:** 2026-10-14
- **Context:** Zeugwart was developed under a pre-release name in a private repository of its own,
  separate from the deployment's other files, from the first commit. That history records one
  deployment: its home paths, its admin account, its signing identity, its machine and its jobs.
  Publishing (is.ars.zeugwart.DEC-019) needs a decision on whether that history comes along.
- **Decision:** The owner decided that the private history is never published. The public repository
  starts from a single fresh commit with the code, tests and documents written for outside readers.
  The private repository stays the record of the deployment and is archived after the trial. The owner
  confirmed it on 2026-10-17.
- **Alternatives considered:**
  - Publish the history later, after a scrub, as a separate branch or repository.
- **Consequences / accepted cost:** The public repository has no `git blame` or log before its first
  commit. The reasons behind earlier choices survive only where they were carried over: in these
  decision records, in the design note and in the security review.
- **Evidence:** none (a publication choice).
- **Supersedes:** none
