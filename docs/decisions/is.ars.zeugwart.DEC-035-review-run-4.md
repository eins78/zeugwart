# is.ars.zeugwart.DEC-035 — Review run 4: every folder on a link chain is closed, a request line carries at most 4096 values

- **Status:** accepted (fixes for deep run 4 that change requirements; the owner accepted them on
  2026-11-13, question ZW-07 of the decision ballot of 2026-10-31: "zw merge go")
- **Date:** 2026-11-01
- **Context:** Deep run 4 of the security review (2026-10-31, at the merge of the fix rounds and
  PATH-015) confirmed four findings. Two are fixed without a change of requirement (WIRE-020's answer
  deadline, the diagnostic log's volume). The other two need new requirements:
  - PATH-013 and PATH-015 protect where a chain of links ends, through `realpath`. The folders that
    hold the links in the middle of the chain were not protected. With `~/.ssh -> Dev/repo/links/keys
    -> ../../../Vault/keys`, a client with rename on `~/Dev/repo` renamed `links`, created its own
    `links/keys`, and the owner's ssh then read the client's `config`. A link inside `~/.claude` that
    passes through such a folder worked the same way.
  - WIRE-018 bounds the nesting of a request line, not the number of values in it. The decoder builds
    one value per scalar, 60 to 130 times the line's size in memory, before `sys.ping`, the rate limit
    and the audit: an 8 MiB ping cost about 500 MiB and 5.8 s of CPU.
- **Decision:**
  - The broker resolves the links on the path of every forbidden location, at any component, and on
    the path of every link found inside one, hop by hop as `realpath` does. It closes the real folder that holds each link met on the way, and
    every folder above it, as PATH-013 closes the folders above a target: no root at or above such a
    folder. Folders inside a location already protected add nothing (is.ars.zeugwart.PATH-016).
  - A request line with more than 4096 values (arrays, objects and scalars; a string of any length is
    one value) is answered `-32600` before it is decoded, and the connection stays open. The count is
    a byte scan outside strings, in the same pass style as WIRE-018's. Replies decoded by the client
    library are not counted; the broker's caps bound them (is.ars.zeugwart.WIRE-022).
- **Alternatives considered:**
  - Following chains with `readlinkat` from descriptors instead of path strings; not done: the walk
    already runs on path strings at load and reload (PATH-015), and the race it would close needs a
    same-uid writer, which A2 accepts.
  - Typed per-method params instead of a count; not done now: it removes the cost only for methods
    whose params are typed, and `sys.ping` carries none.
  - A byte limit on the line well below 96 MiB; rejected: `fs.write` carries up to 64 MiB of base64
    in one string, which costs one value.
- **Consequences / accepted cost:** A root at or above a folder that holds a link of such a chain is
  refused at load, with "root contains a forbidden location". On the maintainer's machine the three
  roots in use stay open; the walk took 4.3 s with a warm cache in a debug build (3.9 s before), 10 s
  cold. A client that sends more than 4096 values in one request gets `-32600`; no method needs more
  than a few dozen. On acceptance, DEC-033's status line gains "superseded in part by
  is.ars.zeugwart.DEC-035".
- **Evidence:** unit tests in `tests/ZeugwartTests/ReviewRun4Tests.swift`, each failing on the code
  before its fix: `LinkChainTests.everyFolderOnALinkChainIsClosed`, `LinkChainTests.aLinkInsideALocationsPathIsClosedToo`,
  `ValueCountTests.aLineOfManyValuesIsRefusedAndTheBrokerServesOn`.
