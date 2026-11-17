# Sandboxed opencode

A Nix shell that runs [opencode](https://opencode.ai) (and other programs, including
GUI ones) inside a [bubblewrap](https://github.com/containers/bubblewrap) sandbox.
The sandbox can only see and write a small set of directories, and git traffic between
it and your real repositories goes through a local git daemon.

> Status: written without being run on a real system. Expect to fix small things on
> the first runs, and read the limitations below before relying on it.

## Directory layout

Everything is relative to the directory that contains `shell.nix` (the *project
directory*):

```
shell.nix
.envrc                      optional, e.g. `use nix` for direnv
.gitrepos/                  bare repositories served by `gitd` (host only)
.sandbox/                   mode 000 on the host; everything the sandbox can write
  projects/                 one directory per project, cloned from `gitd`;
                            appears as the project directory inside the sandbox
  .gnupg/                   sandbox-only GnuPG home, bound at ~/.gnupg
  .config/opencode/         opencode config, bound under $HOME in the sandbox
  .local/share/opencode/    opencode state, bound under $HOME in the sandbox
  .local/state/opencode/
  .cache/opencode/
```

## What the sandbox sees

| Path | Access in the sandbox |
| --- | --- |
| the project directory | read/write, but it shows the contents of `.sandbox/projects`, not the real directory |
| `~/.config/opencode`, `~/.local/share/opencode`, `~/.local/state/opencode`, `~/.cache/opencode` | read/write, backed by `.sandbox/...` |
| `~/.gnupg` | read/write, backed by `.sandbox/.gnupg` (sandbox keys only) |
| `~/.gitconfig`, `~/.config/git` | read-only |
| `~/.emacs.d`, `~/.doom.d` | read-only |
| `/nix`, a few `/etc` files (DNS, TLS, users) | read-only |
| `shell.nix`, `.envrc`, `.gitrepos`, `.sandbox` itself | not visible |
| the rest of `$HOME` | not visible (empty tmpfs) |

Other properties:

- All namespaces are unshared except the network, which opencode needs for LLM APIs.
- The environment is cleared. Only a short allowlist is passed through (terminal
  variables, locale, proxy variables and common API keys such as `ANTHROPIC_API_KEY`).
  Edit `passthroughVars` in `shell.nix` to change it.
- The project directory path exists inside the sandbox, but it is `.sandbox/projects`
  mounted there, so the sandbox sees the same absolute path as the host without seeing
  anything else in it. Only the bind mounts above are writable.
- On the host, `.sandbox` is set to mode `000` every time `sandbox` starts, so you
  cannot wander into it by accident.
- opencode's config lives in `.sandbox/.config/opencode`, and the sandbox can modify it.
  Your host `~/.config/opencode` is not used, so copy it in if you want it:
  `chmod 700 .sandbox`, then copy it to `.sandbox/.config/opencode`. Since opencode
  config can define MCP servers, plugins and commands, start opencode only inside the
  sandbox, or it would run what the agent put there with your full rights.

## Usage

Enter the shell (or let direnv do it):

```sh
nix-shell
```

It provides two commands:

- `gitd` serves `.gitrepos` over `git://127.0.0.1:9418/`. Run it in its own terminal.
- `sandbox` starts a sandboxed bash. `sandbox CMD ARGS...` runs a command in the sandbox,
  for example `sandbox opencode`, `sandbox emacs` or `sandbox opencode-desktop`.

### First-time setup of a repository

On the host, create an empty bare repository and push your existing clone to it:

```sh
git init --bare .gitrepos/myproject.git

cd /path/to/your/clone
git remote add agent /path/to/project_dir/.gitrepos/myproject.git   # a plain path works on the host
git push agent --all
git push agent --tags
```

The daemon does not create repositories on push, so the bare repository has to exist
first. It has to be bare, because pushes to a checked-out branch are refused.

### Working in the sandbox

```sh
sandbox
git clone git://127.0.0.1:9418/myproject.git myproject   # ends up in .sandbox/projects/myproject on the host
cd myproject
opencode
```

The sandbox starts in the project directory, which inside the sandbox is
`.sandbox/projects`. Commit and push as usual: the agent's pushes reach the daemon, not
your real clone.

### Commit signing in the sandbox

The sandbox has its own GnuPG home at `.sandbox/.gnupg` (mounted as `~/.gnupg`), so it
never sees the host's secret keys. Create a separate signing key inside the sandbox,
using the same email as `git config user.email` so that the read-only host
`~/.gitconfig` finds it:

```sh
sandbox gpg --quick-generate-key \
  "$(git config user.name) <$(git config user.email)>" ed25519 sign 0
```

Use a passphrase, or leave it empty for non-interactive signing. The public key can be
exported from the sandbox and imported on the host (or added to GitHub) with:

```sh
sandbox gpg --armor --export > /path/to/project/sandbox-signing-key.asc
```

### Getting the work back

From your own clone on the host:

```sh
git fetch agent
git log agent/some-branch
git merge agent/some-branch     # or cherry-pick, after reviewing
```

Fetching does not run hooks and is the safe direction.

### Looking inside `.sandbox` from the host

```sh
chmod 700 .sandbox
# ... look around ...
```

The next `sandbox` start sets it back to `000`. Avoid running `git` or editor
integrations such as magit inside the agent's clones, because their `.git/hooks` and
`.git/config` can contain commands the agent wrote that run unsandboxed on the host.
Fetch from the daemon's repositories instead.

## Restricting what the agent may push

`gitd` has no authentication: any local process can read from it and push to it. To keep
the agent away from `main`, add an `update` hook to each bare repository, from the host,
because the agent cannot write to `.gitrepos`:

```sh
#!/bin/sh
# .gitrepos/myproject.git/hooks/update   (chmod +x)
refname="$1"

# Local pushes from the host do not go through the daemon, so REMOTE_ADDR is unset
[ -z "$REMOTE_ADDR" ] && exit 0

case "$refname" in
  refs/heads/agent/*) exit 0 ;;
esac

echo "push rejected: the agent may only write refs/heads/agent/*" >&2
exit 1
```

Test it once by pushing `main` over `git://` (rejected) and by path from the host
(accepted). To also forbid force-pushes and deletions, set `receive.denyNonFastForwards`
and `receive.denyDeletes` to `true` in the repository's config.

Pushes over the daemon run the repository's server-side hooks inside the daemon's own
sandbox, which can only write to `.gitrepos`. Pushes by path from the host run them
unsandboxed, as you.

## GUI programs

GUI programs such as Emacs and opencode-desktop work through Wayland. When a Wayland
socket exists on the host, the sandbox also gets that socket, the GPU devices
(`/dev/dri`, `/sys`, `/run/opengl-driver`), generated font configuration, and
`XDG_SESSION_TYPE=wayland` so that Electron picks Wayland. Without a Wayland session
(SSH, headless) none of this is added.

- X11 is intentionally not supported: X11 clients can read the keystrokes and screen of
  every other window and type into host windows, which would defeat the sandbox. This is
  not a hard guarantee, though: the sandbox shares the host network namespace, and as
  far as I know the X server's abstract Unix socket lives in it, so a program that sets
  `DISPLAY` itself may still connect if your X server accepts local connections without
  a cookie (Xwayland often does by default). Closing that gap would require a separate
  network namespace.
- Programs must be Wayland-native. Emacs is installed as `emacs-pgtk` for that reason.
- There is no audio, and no D-Bus session bus except the filtered one described under
  "System theme" below. Chromium-based programs print warnings about blocked D-Bus calls
  (notifications and the like), which can be ignored.
- Your host configuration is not available. For Emacs that means no `~/.emacs.d`;
  bind it read-only in `shell.nix` if you want it, and keep anything it writes under
  `.sandbox`.
- On non-NixOS systems, `/run/opengl-driver` does not exist. You will need something
  like nixGL to get GPU acceleration.

### System theme (light/dark)

Wayland has no theme protocol. Programs read the preference from the XDG Desktop Portal
(`org.freedesktop.appearance color-scheme`) over the D-Bus session bus. The real session
bus must never be given to the sandbox, because it can be used to start processes
through the desktop, which is an escape.

Instead, when a Wayland session exists, `sandbox` starts `xdg-dbus-proxy` on the host. It
listens on a socket in a temporary directory under `$XDG_RUNTIME_DIR`, which is bound
into the sandbox as `$XDG_RUNTIME_DIR/bus` with `DBUS_SESSION_BUS_ADDRESS` pointing at
it. The proxy hides every bus name except the portal and forwards only these calls:

- `org.freedesktop.portal.Settings.Read` and `ReadAll`, and the `SettingChanged` signal
  (so a change of theme is noticed while the program runs)
- `org.freedesktop.DBus.Properties.Get` on the portal's object, which Chromium uses to
  check the portal's version before reading the settings

The portal's other interfaces (file chooser, screenshots, opening URLs, ...) stay
unreachable unless you add rules for them in `shell.nix`. What the sandbox can learn is
limited to values the portal publishes, such as the color scheme, accent colour and
font names, plus read-only properties such as interface versions.

Notes:

- The wrapper no longer `exec`s bwrap: it stays alive to stop the proxy and delete its
  directory when the sandbox ends. If the proxy does not start within about 5 seconds, it
  prints the proxy's log and starts the sandbox without the theme.
- Programs that read the theme from GSettings instead of the portal, such as GTK 3
  programs like `emacs-pgtk`, do not follow it. `GSETTINGS_BACKEND` is `memory`.
- This has not been tested on a real system, and the proxy rule syntax in particular
  may need adjusting.

## Web servers in the sandbox

The sandbox shares the host network namespace, so a server started inside it (Django,
for example) listens on the real `127.0.0.1` and you can open it with Firefox on the
host. The server itself cannot escape the sandbox. The risk is the code it sends to the
browser on the host, which may have been written by a misbehaving or prompt-injected
agent. That JavaScript is ordinary web content, limited by the same-origin policy and
Firefox's own process sandbox. What it can try, from most to least realistic:

- **Attacks on other local and LAN services.** A page can make Firefox send requests to
  `127.0.0.1:<other port>` and to private addresses such as your router. Cross-origin
  responses cannot be read, but simple requests such as form POSTs still go out, and
  unauthenticated admin interfaces can be triggered (dev servers, Docker's TCP API,
  Syncthing, printers, router pages). With DNS rebinding a page can sometimes read the
  responses as well.
- **Cookie sharing between ports.** Cookies are not isolated by port, so a page on
  `localhost:8000` can read cookies set by another local app on `localhost:3000` (such
  as your own Django session cookies) and can set cookies that app will then see.
- **Phishing and downloads.** Fake login forms, or a downloaded file that you then open.
- **Permission prompts.** `localhost` is a secure context, so a page can ask for camera,
  microphone, location, notifications or clipboard access, and register service workers.
  A permission, once granted, is stored for that origin.
- **External protocol handlers** such as `ssh://` or `vscode://`. Firefox asks first.
- **Browser exploits**, which need a vulnerability in your Firefox version and a
  separate sandbox escape. Keep Firefox updated.
- **Resource abuse and probing**: cryptomining, hanging tabs, timing scans of localhost
  and LAN ports, and local IP leaks through WebRTC.

To reduce the risk:

- Use a **separate Firefox profile** with no logins, saved passwords or extensions, only
  for sandbox projects. It also keeps its cookies apart from your other localhost apps.
- Bind servers to `127.0.0.1`, never `0.0.0.0`, and use an unusual port.
- Deny every permission prompt from that profile and do not open downloaded files.
- Strongest option: run Firefox inside the sandbox too (add `firefox` to `sandboxTools`
  and start `sandbox firefox`), so that the browser executing the page is also
  confined. Keep its profile under `.sandbox`. This has not been tried.

The shared network works in both directions: any local process can reach a server in the
sandbox, and the sandbox can reach every service on the host's loopback, including
`gitd`, which has no authentication.

## Limitations

- **bubblewrap is not a virtual machine.** It shares the host kernel, so a kernel bug is
  an escape.
- **The network is open and API keys are in the environment.** A misbehaving agent can
  send project files and the keys anywhere. Restricting the network would need a
  separate network namespace plus a filtering proxy, which this setup does not have.
- **Host tools are not sandboxed.** Anything you run on the host that reads files the agent
  wrote (builds, tests, `.envrc` in cloned projects, `.dir-locals.el`, Makefiles) executes
  agent-written code with your rights. Review diffs before running such things outside
  the sandbox.
- **`--new-session`** is used only when `dev.tty.legacy_tiocsti` is not `0` (older kernels).
  It prevents the sandbox from injecting keystrokes into your terminal, but it also
  disables Ctrl-C and job control. On current kernels the sysctl is `0` and it is skipped.
- **Repository maintenance.** Normal use of the daemon and host git on the same bare
  repository is safe because git uses lock files, but avoid `git gc --prune=now` or
  `git repack -ad` while a push may be running.
- **`chmod 000` only guards against accidents.** You own `.sandbox`, so you can always
  `chmod` it back.

## Troubleshooting

- **`bwrap: Can't find source path ...`**: a bind source is missing. Run
  `chmod 700 .sandbox` and check that the directories listed above exist.
- **`attribute 'opencode' / 'emacs-pgtk' missing`**: your nixpkgs is too old or lacks
  the package. `opencode-desktop` is optional and silently skipped when absent.
- **`Missing X server or $DISPLAY`** (Electron): the Wayland environment was not set up.
  Check inside the sandbox with `echo $WAYLAND_DISPLAY $XDG_SESSION_TYPE` and
  `ls $XDG_RUNTIME_DIR`. As a stopgap, pass `--ozone-platform=wayland` to the program.
- **A GUI program does not follow the system theme**: check what the portal reports on
  the host: `gdbus call --session --dest org.freedesktop.portal.Desktop --object-path
  /org/freedesktop/portal/desktop --method org.freedesktop.portal.Settings.Read
  org.freedesktop.appearance color-scheme`. It should return `1` for dark and `2` for
  light. If it does, a portal call is probably being denied by the proxy: run
  `xdg-dbus-proxy` by hand with the same arguments plus `--log` to see which, and add a
  `--call` rule for it in `shell.nix`. Chromium reports blocked calls as
  `org.freedesktop.DBus.Error.AccessDenied`.
- **`Connection refused` from git**: `gitd` is not running.
- **`repository not found`**: the path after the port must match a directory in
  `.gitrepos`, for example `.gitrepos/myproject.git`.
