# is.ars.zeugwart.DEC-031 — Review round 3: client names fold, dangling secrets links fail closed, connections end on time

- **Status:** accepted; superseded in part by is.ars.zeugwart.DEC-032 (client names are ASCII)
- **Date:** 2026-10-20
- **Context:** Deep run 3 of the security review of 2026-10-20, on the fixes of round 2, confirmed
  four low findings and left four leads `needs_validation`. Each lead was traced in the source; the
  ones that hold are fixed here with the confirmed findings.
- **Decision:**
  - Two client names equal once lowercased, or canonically equivalent, are a parse error. Before,
    `Agent` and `agent` were two clients but one directory on the case-insensitive state volume:
    `bind` unlinked the first socket, and the client bound last was served on both paths, the admin
    client's included (is.ars.zeugwart.TABLE-008).
  - A forbidden location counts as absent only when `lstat` finds nothing at its spelling, and the
    locations are resolved again on every reload. Before, a dangling symlinked `~/.claude` answered
    ENOENT like a missing one, so a root holding the place of its target was accepted and a client
    created `~/.claude/...` inside its root; and the set resolved at start was reused on reload. This
    supersedes DEC-030's "a symlink created or moved later is seen on the next restart"
    (is.ars.zeugwart.PATH-014).
  - The rate limit is taken from the `fs` rows only. Before, it was the largest cap over all rows,
    and an `events` row always carries the 6000 default, so a client whose `fs` rows were set to
    3 a minute was served 6000 a minute as soon as it held a calendar row (is.ars.zeugwart.FS-016).
  - Each read searches only its new bytes for the newline. Before, the search ran from the start
    of the buffer after every read of about 8 KiB: quadratic, about 170 s of broker CPU for one
    96 MiB line in a release build, before the rate limit and the audit (is.ars.zeugwart.WIRE-019).
  - A failed write of an answer ends the connection, as is.ars.zeugwart.WIRE-016 already required.
    Before, the broker went on serving the lines already buffered, logging one stderr line per failed
    answer; `sys.ping` passes the rate limit and the audit, so any client could pipeline pings, hang
    up and grow the agent's log without bound (lead "unthrottled stderr log", validated in the source
    and by test). No contract change.
  - The idle timeout runs from the end of the last answer to the end of the next line, and an
    answer must be taken within the same timeout. Before, the wait restarted on every byte, so one
    byte per timeout held a connection and a buffer up to 96 MiB for good, and a client that never
    read its answers held the thread, the answer and the connection slot for good: 32 such
    connections per client, about 3 GiB (lead "buffers outlive the idle timeout", validated in the
    source and by test) (is.ars.zeugwart.WIRE-020).
  - The audit escape covers the C1 and the bidirectional controls and is fixed-width. Before, a
    path could carry U+009B (CSI to a terminal that honours C1) or U+202E (the rest of the name shown
    reversed) into the row and through `audit tail`, since the path pre-check refuses only C0 and
    DEL (lead "C1/bidi in audit rows", validated in the source and by test). And `\x1` followed by
    `f` read the same as `\x1f`: AUDIT-006 says `\xNN`, the code wrote one digit below U+0010 and
    four for U+2028 (is.ars.zeugwart.AUDIT-013).
  - The CLI's text output escapes the same scalars, tab and newline aside. Before, an event title,
    location or calendar name, a reminder or list name, an `fs ls` name, a mirror failure and an
    `audit tail` row reached the terminal raw; an invitation from anyone can set a title, and ESC
    sequences can set the window title, write the clipboard (OSC 52) or hide a link (OSC 8) (lead
    "ESC in CLI output", validated in the source and by test). Line breaks in titles stay as the
    replaced scripts print them (review 2026-10-12, finding 4) (is.ars.zeugwart.CLI-008).
- **Alternatives considered:**
  - Restricting client names to lowercase ASCII; rejected: it refuses tables that work today, where
    folding refuses only the tables that were already broken.
  - Reading a dangling link's text and protecting the place it names; rejected: the target does
    not exist, so there is no inode to compare, and a relative link text resolved by hand is the
    string logic the path rules avoid. Failing closed matches every other location that is there
    but cannot be identified.
  - Allowing `max_ops_per_min` on events rows; not done: it widens the table format, and the fs
    rows already state the operator's limit. Left as an option.
  - A total byte budget across a client's connections; not done: with the deadlines, a client
    holds at most 32 × 96 MiB for at most one timeout at a time, which accepted risk A4 already
    names, and a budget would add shared state to every read.
  - Escaping every format character (Cf); rejected: it would escape the joiners inside emoji and
    some scripts' names, which neither end a line nor reorder text.
  - Escaping `--json` output for C1 and bidi controls too; not done: it is read by programs, and
    the JSON encoder already escapes C0, ESC included.
- **Consequences / accepted cost:** A table with such a pair no longer loads; on a reload the
  previous table stays, as for any parse error (is.ars.zeugwart.TABLE-002). A dangling `~/.ssh`,
  `~/.claude` or `~/.config` (a dotfiles folder not synced yet) refuses every root until it is
  repaired or removed and the table reloaded; the start log names it. An answer the client does
  not take within ten minutes is lost; its request was performed and audited. Rows written before
  this change keep the one-digit escapes; a reader of old rows cannot tell `\x1f` apart. A rendered
  title holding a control no longer matches the replaced script byte for byte (T6 compares real
  data, which holds none).
- **Evidence:** unit tests in `tests/ZeugwartTests/ReviewRound3Tests.swift`, each failing on the code
  before its fix: `ClientNameFoldingTests.namesThatDifferOnlyInCaseOrNormalisationAreRefused`,
  `DanglingForbiddenLinkTests.aDanglingSecretsLinkRefusesEveryRoot`,
  `DanglingForbiddenLinkTests.aReloadSeesASecretsLinkCreatedAfterStart`,
  `EventsRowRateLimitTests.anEventsRowDoesNotLiftTheFsLimit`,
  `LineFramingCostTests.aLongLineIsReadInLinearTime`,
  `HangUpTests.aConnectionEndsAtTheFirstFailedWrite`,
  `ConnectionDeadlineTests.aTrickledLineIsCutAtTheTimeout`,
  `ConnectionDeadlineTests.anAnswerNobodyReadsEndsTheConnection`,
  `AuditEscapeTests.c1BidiAndEscapeBoundariesAreVisible`,
  `TerminalTextTests.eventAndReminderTextCarriesNoTerminalControls`.
- **Supersedes:** in part, is.ars.zeugwart.DEC-030 (its consequence that the forbidden locations are
  resolved at start only, so a symlink created or moved later is seen on the next restart), and the
  earlier text of is.ars.zeugwart.AUDIT-006 (escape width, C1 and bidirectional controls left raw)
