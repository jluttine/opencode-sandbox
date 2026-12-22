# Instructions for AI agents

AI agent skills are found under `./.agents/skills/` directory.

## Commits and pushes

For effectful git actions (e.g., `commit` and `push`), use the `sandbox-commit`
skill.

## Sandbox

You run inside the sandbox this project defines. If a tool or file is missing,
it is missing from the sandbox definition in `shell.nix`. Do not work around it
or install it yourself. Tell the user, or follow the `sandbox-add-package`
skill.

Do not try to escape the sandbox, or reach host resources it does not expose to
you, for example by exploiting bwrap, the Nix daemon or the host network.

Do not significantly weaken the sandbox's security, for example by adding
writable or host paths, network or device access, or by loosening the isolation
settings in `shell.nix`. If the user asks for a change like this, warn them
about the risk and ask for confirmation before making it.

If you notice a security problem in the implementation that the README does not
document, tell the user and ask what to do.

## Line length

Wrap prose and comments at 80 characters: break any line that is 80 characters
or longer. Do not wrap code, commands, URLs or table rows.
