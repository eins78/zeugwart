# is.ars.zeugwart.DEC-033 — What a link inside a forbidden location leads to is protected

- **Status:** accepted (the owner, decision ballot of 2026-10-31, question ZW-01: "fix the symlink issues"); superseded in part by is.ars.zeugwart.DEC-035 (every folder on a link chain is closed) and by is.ars.zeugwart.DEC-038 (a link through a file leads nowhere)
- **Date:** 2026-10-31
- **Context:** DEC-030 protects the forbidden locations and, through PATH-013, the target of a
  symlinked location. It left one gap open and named it: content that a location only links to,
  such as `~/.ssh/key` pointing to `~/Documents/keys/key`, was served by a root on `~/Documents`.
  DEC-030 left the fix to the owner, because on the maintainer's machine `~/.claude` links to hook
  scripts and command files in working folders, and protecting those refuses every root above
  them. The owner asked for the fix with that cost known.
- **Decision:**
  - Each forbidden location is walked through its real folders without following a link. Every link
    found is followed to its end. A linked folder is protected like a location (no root at, under or
    above it) and is walked in turn; a linked file is protected by its folder (no root at or above
    it). A target inside a location already protected adds nothing, which is where most links in
    `~/.claude` point (is.ars.zeugwart.PATH-015).
  - A link that leads nowhere is skipped and logged as a count with the first one. It has no inode
    to protect, and a target created later is seen on the next reload (is.ars.zeugwart.PATH-014).
  - A folder that cannot be listed, a walk deeper than 512 levels, or a target that exists but
    cannot be identified fails every root, as an unresolved location does.
- **Alternatives considered:**
  - A dangling inner link failing every root, as a dangling location does (PATH-014); rejected: a
    working `~/.claude` holds such links (14 on the maintainer's machine, in stale plugin caches and
    removed command files), and the broker would refuse every root for nothing it could protect.
  - Protecting the nearest existing folder above a dangling target; rejected: it is a guess at
    where the target will appear, and it refuses broad folders such as `~/CODE`.
  - A cap on the number of entries walked, failing closed above it; rejected: the maintainer's
    locations hold about 130,000 entries, and a cap would only ever catch a growing plugin cache.
  - Checking each path at request time instead of each root at load; rejected for the reason
    DEC-030 gives.
- **Consequences / accepted cost:** A root at or above a folder that a location links into is now
  refused with "root contains a forbidden location". On the maintainer's machine that is a working
  copy holding hook scripts, a project holding package links, a shared skills folder and the
  Homebrew Python, all linked from `~/.claude` or `~/.config`; the roots in use are not affected. Each load (start and reload) walks the
  locations: about 4 seconds in a debug build on that machine, most of it `~/.claude/plugins`.
  Hard links (DEC-030's other open item) stay unprotected.
- **Evidence:** unit tests in `tests/ZeugwartTests/ReviewRound5Tests.swift`:
  `LinkInsideForbiddenTests.whatALinkInsideSshLeadsToIsProtected` and
  `LinkInsideForbiddenTests.linksInsideALinkedFolderAreFollowed` fail on the code before the fix;
  `LinkInsideForbiddenTests.aDanglingLinkInsideALocationLeavesRootsOpen` guards the skip and passes
  on both.
- **Supersedes:** in part, is.ars.zeugwart.DEC-030 (its consequence that content a forbidden location
  only links to is not protected, and its alternative left for the owner to decide)
