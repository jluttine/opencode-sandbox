---
name: sandbox-test
description: Build shell.nix and run commands inside the built sandbox to test a change, including writable paths and host-side inspection of .sandbox. Use after any change to shell.nix or the sandbox README.
---

## Run commands inside the sandbox

```sh
env -u WAYLAND_DISPLAY .agents/skills/sandbox-test/scripts/run-in-sandbox.sh --foreground bash -c 'command -v eca && eca --version'
```

By default, run tests without Wayland access. This avoids making general tests
depend on the host compositor or its security-context support. It does not
validate the Wayland path; for tests that explicitly cover Wayland, omit
`env -u WAYLAND_DISPLAY`. If the compositor cannot provide the required
security context, report that limitation rather than bypassing the check.

The script runs `nix-build shell.nix --no-out-link`, finds the `sandbox` script
in the build's references, and passes its arguments to it. Use `--foreground`
for tests whose output or exit status needs to be observed; without it,
commands launch detached by default.

- `/tmp` and the `$HOME` tmpfs are empty each run. Keep a multi-step test in a
  single `bash -c '...'` call.
- Put `timeout` around anything that might hang, for example `timeout 120 ...`.
- Print explicit markers such as `echo rc=$?` so the result is clear in the
  output.
- Run the test and stop when it passes. Do not start background sandboxes and
  leave them.

## Inspect .sandbox from the host

`.sandbox` is mode 000 whenever the sandbox starts, so it cannot be read from a
normal shell. To look inside it:

```sh
chmod 700 .sandbox
ls -la .sandbox/...
chmod 000 .sandbox
```

Always restore `chmod 000 .sandbox`, even if the inspection fails.

## Clean up

Remove probe files and any test credentials from the writable paths you
touched. Files left in `.sandbox` persist and are visible to the next sandbox
run.

## Known pitfalls

- croc 10 reads its code from `CROC_SECRET`, not from the command line.
- Build with the default `NIX_PATH`. A pinned nixpkgs may lack packages such as
  `eca`.
- To check Doom Emacs starts: `emacs --batch -l ~/.emacs.d/early-init.el`
  inside the sandbox, then look for errors.
