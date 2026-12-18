---
name: sandbox-add-package
description: Add a Nix package to the sandbox PATH (sandboxTools in shell.nix) and document it in the README. Use when a program must be available inside the sandbox.
---

## Steps

1. Check that the package exists in the nixpkgs that `shell.nix` imports. Do
   not set `NIX_PATH` yourself; the default is used, and it is the one the user
   builds with:

   ```sh
   nix-instantiate --eval --strict -E 'with import <nixpkgs> {}; <attr>.version'
   ```

   If the attribute is missing, tell the user and stop. Do not pin another
   nixpkgs.

2. Add the attribute to `sandboxTools` in `shell.nix`, next to related tools,
   keeping the existing grouping and comments.

3. Add the program name to the package list in the README, in the bullet that
   starts "`PATH` contains only the packages listed in `sandboxTools`".

4. Build and test with the `sandbox-test` skill. Check `command -v <program>`
   and run `<program> --version` or `--help`.

5. Commit with the `sandbox-commit` skill.

## Troubleshooting

- `No such file or directory` when a dynamically linked binary starts: the
  binary asks for an interpreter that is missing. The sandbox provides
  `/lib64/ld-linux-x86-64.so.2` from the Nix glibc. Check the interpreter with
  the ELF header before changing anything else.
- Man pages do not show up: `MANPATH` already covers `share/man` of every
  package in `sandboxTools`. Check that the package installs man pages there,
  or in a `man` output.
- The program needs writable config, cache or state: use the
  `sandbox-writable-dir` skill.
- The program needs the network, D-Bus, Wayland or audio: see the GUI sections
  of the README.
