# Decisions: oss-log-g2 (2.2.5)

## D1 One name check above the route split
The name check moves above the branch that picks the project or the global log folder, so every route (write,
truncate, read, path) refuses the same names. Refusals print one stderr line and exit 0; nothing is created.

## D2 Reads refuse links
Project log reads go through oss_log_read_ok: a component-by-component symlink walk, then oss_single_link, which
refuses a symlink and requires a link count of 1, so hard links are refused too.

## D3 Version only in plugin.json
2.2.4 lives only in .claude-plugin/plugin.json, so 2.2.5 is one line. No rebundle: hooks are not in the bundle.

## Last Updated: 2026-12-09 20:26 +07 by /oss:build
