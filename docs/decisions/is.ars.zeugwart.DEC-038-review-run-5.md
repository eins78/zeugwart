# is.ars.zeugwart.DEC-038 — Review run 5: a link through a file leads nowhere, a character has at most 32 scalars

- **Status:** accepted (the owner, Heads-Up ask 503 of 2026-11-15: "zw enotdir yes" and "zw len streamsafe"; rule ZW-07
  of the decision ballot of 2026-10-31)
- **Date:** 2026-11-15
- **Context:** Deep run 5 of the security review (2026-11-14, on `main` at the merge of PR 6; 3 confirmed findings, all
  low) found two cases where the written requirement and the harm it allows differ.
  - **A link through a file.** PATH-015 lets a link that leads nowhere (`ENOENT`, `ELOOP`) be skipped and
    fails every root for any other failure. A link inside a secret location whose target runs through a
    folder that does not exist yet is skipped. If a client with `write` on a root puts a regular file where
    that folder would be, the same link fails with `ENOTDIR`, which counted as "exists but cannot be
    identified": at the next reload or restart every root of every client was refused until someone removed
    the file or the link. Nothing was disclosed; the broker failed closed, for everybody.
  - **Characters counted as grapheme clusters.** EVT-009 and EVT-011 bound text in characters, and the code
    counted what a user sees as one character. One letter followed by any number of combining marks is one
    character, so a note of "1 character" could be tens of kilobytes, and a request line of 96 MiB filled a
    reminder's note, none of it audited (AUDIT-014). The size bounds of the spec (200, 1000, 100) did not hold
    for bytes.
- **Decision:**
  - A link whose target fails to resolve with `ENOTDIR` is skipped and logged like `ENOENT` and `ELOOP`
    (is.ars.zeugwart.PATH-015). Every other failure still fails every root.
  - Text is still bounded in characters, and in addition no character may have more than 32 Unicode
    scalars; such text is `-32602` (is.ars.zeugwart.EVT-009, which EVT-011 uses for `location.title`).
    32 is the stream-safe limit of Unicode Standard Annex 15, so a note is at most about 128 KiB.
- **Alternatives considered:**
  - Keep `ENOTDIR` fail-closed; not chosen. The failing case needs only a file in a client's own root, and
    the cost is an outage for every client, for no protected inode: a path that runs through a file has no
    target.
  - Count Unicode scalars instead of characters; not chosen. Simpler, but a flag is two scalars and a
    family emoji up to eleven, so a title of 200 flags would be refused, which the spec's "characters"
    never meant.
  - A flat byte limit per field; not chosen for the same reason: it would refuse legitimate flag and ZWJ
    emoji and Indic or decomposed Hangul text.
- **Consequences / accepted cost:** A client with write on a root can still plant a file that makes a
  link in a secret location skipped; the link leads nowhere either way, and a target that later exists is
  seen on the next reload. Text with a character of more than 32 scalars is refused, which no language's
  ordinary writing needs.
- **Evidence:** `LinkThroughAFileTests.aLinkThroughAFileLeavesRootsOpen`,
  `CharacterBoundTests.aCharacterOfManyCodePointsIsRefusedInNotes`,
  `CharacterBoundTests.aCharacterOfManyCodePointsIsRefusedInTitles`,
  `CharacterBoundTests.theLimitIs32CodePointsOnOneCharacter`, `CharacterBoundTests.realTextStillPasses`.
- **Supersedes:** in part is.ars.zeugwart.DEC-033 (which links count as leading nowhere) and
  is.ars.zeugwart.DEC-037 (the bound on a character).
