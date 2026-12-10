# Decisions: oss-log-g2 (2.2.5)

## D1 One name check above the route split
The name check moves above the branch that picks the project or the global log folder, so every route (write,
truncate, read, path) refuses the same names. Refusals print one stderr line and exit 0; nothing is created.

## D2 Reads refuse links
Project log reads go through oss_log_read_ok: a component-by-component symlink walk, then oss_single_link, which
refuses a symlink and requires a link count of 1, so hard links are refused too.

## D3 Version only in plugin.json
2.2.4 lives only in .claude-plugin/plugin.json, so 2.2.5 is one line. No rebundle: hooks are not in the bundle.

## D4 Review Lows carded, not fixed in 2.2.5
The security review's one Low (CWE-117 log forging, pre-existing and outside this diff) and the code review and
simplifier items go to FOLLOWUPS; 2.2.5 stays the reviewed and tested fix.

## D5 Names outside the pattern: accept and document
On the global route, names outside ^[a-z][a-z0-9-]{0,40}$ (for example oss:build or my_cmd) are now refused, as
they already were on the project route. The PR body and release note say so, together with the refusal to read
project logs through a symlink or hard link.

## Last Updated: 2026-12-09 21:07 +07 by /oss:build
