# Instructions for AI agents

## Commits

- Do not change the git author, committer or GPG signing settings, for example with
  `git -c user.name=...`, `--author`, or `--no-gpg-sign`.
- Do not add `Co-Authored-By` trailers to commit messages.
- When you make a commit, add this trailer after the message body, separated by a blank
  line. Use your own model name and version, for example `Claude Haiku 5.5`:

  ```
  Made with: <AI model name and version>
  ```

  Example:

  ```sh
  git commit -m "Short summary" -m "Longer explanation." -m "Made with: <AI model name and version>"
  ```

## Pushing

- Ask for permission before running `git push`, unless the user explicitly tells you to push.
