# Design: oss-log-g2

Security hotfix for plugin 2.2.5 (CWE-22 path traversal, CWE-59 link following) in hooks/oss-log.sh.

oss-log.sh must refuse an unsafe command name before it builds any `<name>.log` path, on the project path, the global
~/.oss fallback and the read-only `read`/`path` verbs alike. One check, above the branch that picks where logs go.
Valid names (`^[a-z][a-z0-9-]{0,40}$`) behave exactly as today. Project log reads refuse a file that is a symlink or a
hard link, so a cloned repo cannot get a linked file printed to the model. See PLAN.md for tasks.

Last Updated: 2026-12-09 20:26 +07 by /oss:build
