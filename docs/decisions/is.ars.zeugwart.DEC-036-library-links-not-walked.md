# is.ars.zeugwart.DEC-036 — Links inside `~/Library` are not walked; the gap is accepted

- **Status:** accepted (the owner chose "narrow" on 2026-11-13 and accepted the spec change the same day,
  question ZW-07 of the decision ballot of 2026-10-31: "zw dec36 accept")
- **Date:** 2026-11-13
- **Context:** PATH-009 refuses a root under `~/Library` outside Mobile Documents, and PATH-015 and
  PATH-016 protect what a link inside a forbidden location leads to and every folder on its chain.
  The broker walks five locations for those links: `~/.ssh`, `~/.claude`, `~/.config`,
  `~/Library/Keychains` and its state directory. PATH-015 names them only as "a location of PATH-009",
  and PATH-009 also lists `/`, `$HOME` and `~/Library`, so the scope was written down only in the code.
  Deep run 4 of the security review (2026-10-31) left the rest of `~/Library` as a lead: a link there,
  for example `~/Library/LaunchAgents/job.plist -> ~/Dev/agents/job.plist`, is not followed, so a root on
  `~/Dev/agents` is served, and a client that may write there changes a job that runs at login.
- **Decision:**
  - The walk of PATH-015 and the path resolution of PATH-016 cover the five locations above and no
    other (is.ars.zeugwart.PATH-017).
  - What a link elsewhere in `~/Library` leads to is not protected; this is accepted as A8 of FAIL-002.
    A client cannot make such a link, since no root lies under `~/Library` outside Mobile Documents; the
    owner or an app makes it.
- **Alternatives considered:**
  - Walk `~/Library/LaunchAgents`, `~/Library/Preferences` and `~/Library/Application Support` as well
    (Mobile Documents excluded); not done. macOS closes some folders in `Application Support` to a
    process without Full Disk Access, and PATH-015 makes a folder the walk cannot list fail every root,
    so the walk would close every root. It would need Full Disk Access, which LATER-004 keeps out of the
    bundle that serves file roots, or a rule that skips what it cannot list, which gives up failing
    closed exactly where the walk is meant to protect. `Application Support` is also the largest tree
    the walk would meet at every start and reload.
- **Consequences / accepted cost:** No code change: the broker already walks only the five locations.
  A root on a folder that a link inside `~/Library` (outside `~/Library/Keychains`) leads to stays open.
  An owner who links login jobs or preferences into a folder that a client may write should not give
  that client a root there.
- **Evidence:** guard tests in `tests/ZeugwartTests/LibraryLinkTests.swift`, each passing before and
  after this record, so a later change to the walk's scope is deliberate:
  `LibraryLinkTests.aLinkInsideLibraryIsNotFollowed`,
  `LibraryLinkTests.anUnlistableFolderInLibraryLeavesRootsOpen`,
  `LibraryLinkTests.aLinkInsideKeychainsIsFollowed`.
