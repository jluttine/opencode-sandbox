---
name: sandbox-commit
description: Review, commit and push changes in this sandbox repository, with the required identity, signing and trailer rules. Use before any git commit or git push in this project.
---

## Before committing

1. Run `git status` and `git diff --check`. Stage only the files of the change.
2. Show the diff to the user and wait for approval, unless the user has already
   asked for this commit. Keep one logical change per commit.
3. For a change to `shell.nix`, test it with the `sandbox-test` skill first.

## Commit

```sh
git commit -S -m "Short summary" -m "Longer explanation." -m "Made with: <AI model name and version>"
```

- Keep the author, committer and signing settings as configured. Do not use
  `git -c user.name=...`, `--author`, or `--no-gpg-sign`.
- Do not add `Co-Authored-By` trailers.
- The `Made with:` trailer goes after the body, separated by a blank line. Use
  your own model name and version, for example `Claude Haiku 5.5`.

## Push

- Push only when the user explicitly asks you to push. Otherwise ask first.
- Push the current branch to `origin`, for example `git push origin main`.
- Afterwards run `git status --short --branch` and report whether the branch is
  in sync.
