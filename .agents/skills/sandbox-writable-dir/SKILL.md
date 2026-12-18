---
name: sandbox-writable-directory
description: Make a host path writable inside the sandbox through a directory under .sandbox, or keep it read-only. Use when a program fails with a read-only file system error, or when its config, cache or state must persist separately for the sandbox.
---

## Where a writable path is declared

Every writable path is backed by `.sandbox/<same relative path>`. Adding one
changes five places, in this order:

1. The comment list in the `sandbox` script in `shell.nix` (the block that
   starts with "Everything the sandbox can write lives in ./.sandbox").
2. The `mkdir -p` list in the wrapper, before the `chmod 000`. The source
   directory has to exist, and so do any mount points for read-only paths
   inside it.
3. The bind block (`args+=(...)` with `--bind`). Order matters: a later mount
   covers an earlier one, so the writable bind of a parent directory must come
   before the read-only binds of paths inside it.
4. The "Directory layout" list in the README.
5. The "What the sandbox sees" table in the README, and a prose note if the
   agent can now read or write something it could not before.

## Rules

- Bind the narrowest directory that works. A writable bind hides the host
  content under it. Host files the program still needs must be bound back with
  `--ro-bind-try`, the way `.emacs.d/.local/etc/@` and
  `.emacs.d/.local/cache/eln` are.
- bwrap cannot create a mount point inside a read-only bind. Create the mount
  point under `.sandbox` in the wrapper, and do not rely on the host directory
  existing.
- Never bind a real host directory writable. The writable source is always
  under `"$sandbox_dir/..."`.
- Use `$HOME`-relative destinations, matching the existing lines.
- Do not put host secrets or host-only data behind a writable path.

## Verify with the sandbox-test skill

- The path accepts a write, and the file shows up under `.sandbox/...` after
  `chmod 700 .sandbox`. Restore `chmod 000 .sandbox` afterwards.
- A neighbouring read-only path still refuses writes.
- The program runs with the path in place.

Then build with `nix-build shell.nix --no-out-link` and commit with the
`sandbox-commit` skill.
