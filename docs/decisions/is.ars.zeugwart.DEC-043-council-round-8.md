# is.ars.zeugwart.DEC-043 — Council review of main after PR 19, round 8

- **Status:** accepted 2026-12-06 (the owner's answers to ask 914: "zw r8 fix" and "zw dec043 rec")
- **Date:** 2026-12-06
- **Context:** One council run (four members from four vendors, none of them Claude; 0.65 USD) reviewed the sources and the
  normative requirements of `main` after PR 19. No member found a root escape, a read outside a root, a way to stop other
  clients or a way to make the audit log lie. Twelve findings of minor and nit rank were verified against the source; the
  record is the council record in the owner's private workspace (finding numbers F1 to F12 below
  are its numbers).
- **Decision:**
  - **Fixed in code** (each with a test that failed first, except F1, see Evidence):
    - F3: `ClientTable.parseSize` multiplied unchecked, so a size such as `99999999999GiB` trapped and ended the agent at
      start and on every reload. The product is checked; an overflow is a table error (new TABLE-011).
    - F1: `fs.write` retried an interruption three times where FS-013 says it answers busy at once. The write of a client
      passes no retries; the audit append keeps its three.
    - F2: bytes after the last line feed at the end of the stream were taken as a line, so a request without its newline
      was performed. They are dropped, on the broker's side and on the client's (new WIRE-023).
    - F4: a request whose `params` are not an object was answered before the rate limit and the audit rows. It now gets its
      two rows and the answer `-32602`; `sys.ping` stays unaudited (new AUDIT-015).
    - F10: a first line that began with `client` was a header, which dropped a first row for a client of that name. The
      header is the line whose first three columns are `client`, `capability` and `id` (TABLE-003 reworded; this changes the
      sentence of that requirement, which the code had matched).
  - **Wording as the code works:** PATH-005 states the `..` walk for the directory the resolver returns, whose ancestors
    include every directory it opened (F6: the check on the result is the stronger one, so no escape arose); WIRE-022 says
    an object's keys are not counted (F8).
  - **Accepted:** F5 (A11 now names the audit scans and the escaped copy of a path), and F7, F9, F11, F12 as A15.
- **Alternatives considered:**
  - Walk `..` after every step (F6): not chosen; it costs a walk per step and checks less than the walk from the result.
  - Audit a request with refused `params` not at all, by listing it in AUDIT-009 (F4): not chosen; AUDIT-005 says the row
    records the request before any validation, and the cost is two rows after the rate limit.
  - Bound the audit scan of a long path (F5): not chosen; it stays within the order of cost that A11 accepts.
- **Consequences / accepted cost:** a tool that sends a request without a final newline and closes now gets no answer and
  no action (nothing in this tree does); a table whose first line is a row for a client named `client` is read as a row.
- **Evidence:** `CouncilRound8Tests` (the size test trapped, the header, tail and params tests failed before the fixes).
  F1 is tested at the decision (`Paths.mayRetry`) only: an interruption cannot be injected into a write without a signal
  handler, which the tests may not build (gate 1).
- **Supersedes:** nothing (it rewords TABLE-003, PATH-005 and WIRE-022).
