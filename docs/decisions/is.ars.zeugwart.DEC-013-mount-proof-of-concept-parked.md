# is.ars.zeugwart.DEC-013 — A mount proof of concept is parked

- **Status:** accepted
- **Date:** 2026-10-12
- **Context:** Zeugwart cannot stop prompts raised by a coding agent's own built-in file tools (read,
  edit, shell) on protected paths: those tools take paths and know nothing of a socket. The one
  transport that reaches them is a mount (FUSE, FSKit, loopback NFS or WebDAV), and a mount gives up
  per-client identity, because every process that sees the mount sees the same files. A related
  question is the broad default file sharing of container runtimes such as Docker Desktop.
- **Decision:** The owner chose none of the options and parked the question, to be revisited after v1.
- **Alternatives considered:**
  - A one-day mount proof of concept after milestone M3.
  - No; keep agents off protected paths instead.
  - Shrink the container runtime's sharing list now, independent of the broker.
- **Consequences / accepted cost:** Prompts from agents' built-in tools on protected paths are out of
  scope for v1 and remain the agents' own problem. Nothing in v1 is shaped against a mount later.
- **Evidence:** none (no work done).
- **Supersedes:** none
