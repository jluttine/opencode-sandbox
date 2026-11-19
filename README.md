# Sandboxed opencode

A Nix shell that runs [opencode](https://opencode.ai) (and other programs,
including GUI ones) inside a
[bubblewrap](https://github.com/containers/bubblewrap) sandbox. The sandbox can
only see and write a small set of directories, and git traffic between it and
your real repositories goes through a local git daemon.

> Status: written without being run on a real system. Expect to fix small
> things on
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
  .config/ai.opencode.desktop/   opencode-desktop settings, bound under $HOME
  .config/nix/              Nix client config, bound under $HOME in the sandbox
  .local/state/nix/         Nix profiles, bound under $HOME in the sandbox
  .cache/nix/               Nix evaluation and download caches, bound under $HOME
  .emacs.d/.local/cache/    Emacs (Doom) cache, bound at ~/.emacs.d/.local/cache;
                            starts empty (cache/eln is read-only from the host)
  .emacs.d/.local/etc/      Emacs (Doom) data, bound at ~/.emacs.d/.local/etc;
                            starts empty (etc/@ is read-only from the host)
  .emacs.d/.local/state/    Emacs (Doom) state, bound at ~/.emacs.d/.local/state
  .config/git-credentials/  Git's credential store (HTTPS logins), bound under $HOME
  .config/eca/             ECA config, bound under $HOME in the sandbox
  .cache/eca/              ECA cache, bound under $HOME in the sandbox
```

## What the sandbox sees

| Path | Access in the sandbox |
| --- | --- |
| the project directory | read/write, but it shows the contents of `.sandbox/projects`, not the real directory |
| `~/.config/opencode`, `~/.local/share/opencode`, `~/.local/state/opencode`, `~/.cache/opencode` | read/write, backed by `.sandbox/...` |
| `~/.gnupg` | read/write, backed by `.sandbox/.gnupg` (sandbox keys only) |
| `~/.config/ai.opencode.desktop` | read/write, backed by `.sandbox/.config/ai.opencode.desktop` |
| `~/.config/nix`, `~/.local/state/nix`, `~/.cache/nix` | read/write, backed by `.sandbox/...` |
| `~/.gitconfig`, `~/.config/git` | read-only |
| `~/.config/git-credentials` | read/write, backed by `.sandbox/.config/git-credentials` (HTTPS logins only) |
| `~/.config/eca`, `~/.cache/eca` | read/write, backed by `.sandbox/.config/eca` and `.sandbox/.cache/eca` |
| `~/.emacs.d`, `~/.doom.d` | read-only, except `~/.emacs.d/.local/{cache,etc,state}`, which are read/write and backed by `.sandbox/.emacs.d/.local/...`. They start empty, so workspaces, session files and logs are separate from the host. Two directories inside them come from the host read-only: `.local/etc/@` (Doom's profile init) and `.local/cache/eln` (native-compiled Emacs Lisp) |
| `/dev/tty` | this session's pty, when the command is started from a terminal (see "Commit signing in the sandbox") |
| `/nix` (including the Nix daemon's socket, see "Nix inside the sandbox"), a few `/etc` files (DNS, TLS, users) | read-only |
| `shell.nix`, `.envrc`, `.gitrepos`, `.sandbox` itself | not visible |
| the rest of `$HOME` | not visible (empty tmpfs) |

Other properties:

- All namespaces are unshared except the network, which opencode needs for LLM
  APIs.
- The environment is cleared. Only a short allowlist is passed through
  (terminal variables, locale, proxy variables and common API keys such as
  `ANTHROPIC_API_KEY`). Edit `passthroughVars` in `shell.nix` to change it.
- `PATH` contains only the packages listed in `sandboxTools`: shell basics,
  archive tools (tar, gzip, xz, bzip2, zip, unzip), diffutils (`cmp`, `diff`),
  patch, file, tree, xxd, hexdump, jq, sqlite3, shellcheck, binutils (`readelf`,
  `objdump`), git, GnuPG with a curses pinentry, ripgrep, curl, croc, eca, less,
  man, procps, Nix, opencode, opencode-desktop, Emacs, Python 3 and Chromium.
  Their man pages and the terminfo database from the Nix store are made
  available through `MANPATH` and `TERMINFO_DIRS`.
- The project directory path exists inside the sandbox, but it is
  `.sandbox/projects` mounted there, so the sandbox sees the same absolute path
  as the host without seeing anything else in it. Only the bind mounts above
  are writable.
- On the host, `.sandbox` is set to mode `000` every time `sandbox` starts, so
  you cannot wander into it by accident.
- opencode's config lives in `.sandbox/.config/opencode`, and the sandbox can
  modify it. Your host `~/.config/opencode` is not used, so copy it in if you
  want it: `chmod 700 .sandbox`, then copy it to `.sandbox/.config/opencode`.
  Since opencode config can define MCP servers, plugins and commands, start
  opencode only inside the sandbox, or it would run what the agent put there
  with your full rights.

## Usage

Enter the shell (or let direnv do it):

```sh
nix-shell
```

It provides two commands:

- `gitd` serves `.gitrepos` over `git://127.0.0.1:9418/`. Run it in its own
  terminal.
- `sandbox` starts a sandboxed bash. `sandbox CMD ARGS...` runs a command in
  the sandbox, for example `sandbox opencode`, `sandbox emacs` or `sandbox
  opencode-desktop`.

### First-time setup of a repository

On the host, create an empty bare repository and push your existing clone to
it:

```sh
git init --bare .gitrepos/myproject.git

cd /path/to/your/clone
git remote add agent /path/to/project_dir/.gitrepos/myproject.git   # a plain path works on the host
git push agent --all
git push agent --tags
```

The daemon does not create repositories on push, so the bare repository has to
exist first. It has to be bare, because pushes to a checked-out branch are
refused.

### HTTPS credentials in the sandbox

The host's `~/.gitconfig` uses `git-credential-libsecret`, which talks to the
desktop secret service over D-Bus. The sandbox has no such access, and it must
not get it: the secret service would expose every secret in your keyring to the
agent. So inside the sandbox git uses its own `store` helper, and the file is
`.sandbox/.config/git-credentials/credentials`.

The first HTTPS push or fetch that needs a login asks for a username and
password, and the entry is saved there for later runs. Use a token scoped to
the one repository, not your account password. The agent can read this file, so
a token there can be used by the agent too. Delete the file to forget the
logins.

### Moving files between the host and the sandbox

The sandbox cannot write outside its own directories, so files that need to
leave it have to go through a channel. One option is
[croc](https://github.com/schollz/croc), which is in the sandbox's `PATH`. It
sends files over the internet, so both sides need a network connection, and the
transfer is encrypted with the code phrase. Its default relay is a public
server, which relays the encrypted data.

Inside the sandbox, send a file. croc prints a code phrase:

```sh
croc send results.tar.gz
```

On the host, install croc and receive with that code. croc asks for it
interactively:

```sh
croc
```

Files go in the current directory on the host. To send files the other way, run
`croc send` on the host and `croc` in the sandbox.

LocalSend is not used because it is currently broken on NixOS.

### Working in the sandbox

```sh
sandbox
git clone git://127.0.0.1:9418/myproject.git myproject   # ends up in .sandbox/projects/myproject on the host
cd myproject
opencode
```

The sandbox starts in the project directory, which inside the sandbox is
`.sandbox/projects`. Commit and push as usual: the agent's pushes reach the
daemon, not your real clone.

### Commit signing in the sandbox

The sandbox has its own GnuPG home at `.sandbox/.gnupg` (mounted as
`~/.gnupg`), so it never sees the host's secret keys. Create a separate signing
key inside the sandbox, using the same email as `git config user.email` so that
the read-only host `~/.gitconfig` finds it:

```sh
sandbox gpg --quick-generate-key \
  "$(git config user.name) <$(git config user.email)>" ed25519 sign 0
```

Use a passphrase, or leave it empty for non-interactive signing. The public key
can be exported from the sandbox and imported on the host (or added to GitHub)
with:

```sh
sandbox gpg --armor --export > /path/to/project/sandbox-signing-key.asc
```

Notes:

- The key can be read and used by the agent. With an empty passphrase it can
  sign anything without you. With a passphrase, it can still sign while
  `gpg-agent` has the passphrase cached.
- `gpg-agent` is pointed at the curses pinentry by a read-only
  `/etc/gnupg/gpg-agent.conf` inside the sandbox. A `~/.gnupg/gpg-agent.conf`
  in `.sandbox/.gnupg` overrides it.
- `--new-session` takes away the controlling terminal, which pinentry needs. So
  when the command is started from a terminal, that session's pty is bound as
  `/dev/tty` and `GPG_TTY=/dev/tty` is set. The sandbox already holds this pty
  as its standard input and output, so this adds no new access to it. As far as
  I understand, keystroke injection (`TIOCSTI`) is still not possible: the pty
  belongs to your shell's session, and the sandbox is in a different one, so
  the pty cannot become the controlling terminal of the sandbox. I haven't
  verified that.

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
integrations such as magit inside the agent's clones, because their
`.git/hooks` and `.git/config` can contain commands the agent wrote that run
unsandboxed on the host. Fetch from the daemon's repositories instead.

## Restricting what the agent may push

`gitd` has no authentication: any local process can read from it and push to
it. To keep the agent away from `main`, add an `update` hook to each bare
repository, from the host, because the agent cannot write to `.gitrepos`:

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

Test it once by pushing `main` over `git://` (rejected) and by path from the
host (accepted). To also forbid force-pushes and deletions, set
`receive.denyNonFastForwards` and `receive.denyDeletes` to `true` in the
repository's config.

Pushes over the daemon run the repository's server-side hooks inside the
daemon's own sandbox, which can only write to `.gitrepos`. Pushes by path from
the host run them unsandboxed, as you.

## GUI programs

GUI programs such as Emacs and opencode-desktop work through Wayland. When a
Wayland socket exists on the host, the sandbox also gets that socket, the GPU
devices (`/dev/dri`, `/sys`, `/run/opengl-driver`), a generated font
configuration (DejaVu, Liberation and JetBrains Mono Nerd Font), and
`XDG_SESSION_TYPE=wayland` so that Electron picks Wayland. Without a Wayland
session (SSH, headless) none of this is added.

- X11 is intentionally not supported: X11 clients can read the keystrokes and
  screen of every other window and type into host windows, which would defeat
  the sandbox. This is not a hard guarantee, though: the sandbox shares the
  host network namespace, and as far as I know the X server's abstract Unix
  socket lives in it, so a program that sets `DISPLAY` itself may still connect
  if your X server accepts local connections without a cookie (Xwayland often
  does by default). Closing that gap would require a separate network
  namespace.
- Programs must be Wayland-native. Emacs is installed as `emacs-pgtk` for that
  reason. Chromium runs as `sandbox chromium`. It keeps its own sandbox, which
  works inside the bubblewrap sandbox, so it does not need `--no-sandbox`. Its
  profile is in the tmpfs `$HOME`, so logins and history are lost when the
  sandbox ends.
- There is no audio, and no D-Bus session bus except the filtered one described
  under "System theme" below. Chromium-based programs print warnings about
  blocked D-Bus calls (notifications and the like), which can be ignored.
- Most of your host configuration is not available. `~/.emacs.d` and
  `~/.doom.d` are bound read-only, so Emacs can read its configuration, but the
  agent can read it too, so check them for tokens or credentials. Emacs can
  write only to `~/.emacs.d/.local/{cache,etc,state}` (kept in `.sandbox`,
  separate from the host's copies, so workspaces and session history do not
  carry over), so whatever it writes elsewhere outside the project directory is
  lost when the sandbox ends. Packages that need to write native-compiled files
  to `cache/eln` cannot do so, because that directory is read-only.
- On non-NixOS systems, `/run/opengl-driver` does not exist. You will need
  something like nixGL to get GPU acceleration.

### System theme (light/dark)

Wayland has no theme protocol. Programs read the preference from the XDG
Desktop Portal (`org.freedesktop.appearance color-scheme`) over the D-Bus
session bus. The real session bus must never be given to the sandbox, because
it can be used to start processes through the desktop, which is an escape.

Instead, when a Wayland session exists, `sandbox` starts `xdg-dbus-proxy` on
the host. It listens on a socket in a temporary directory under
`$XDG_RUNTIME_DIR`, which is bound into the sandbox as `$XDG_RUNTIME_DIR/bus`
with `DBUS_SESSION_BUS_ADDRESS` pointing at it. The proxy hides every bus name
except the portal and forwards only these calls:

- `org.freedesktop.portal.Settings.Read` and `ReadAll`, and the
  `SettingChanged` signal (so a change of theme is noticed while the program
  runs)
- `org.freedesktop.DBus.Properties.Get` on the portal's object, which Chromium
  uses to check the portal's version before reading the settings

The portal's other interfaces (file chooser, screenshots, opening URLs, ...)
stay unreachable unless you add rules for them in `shell.nix`. What the sandbox
can learn is limited to values the portal publishes, such as the color scheme,
accent colour and font names, plus read-only properties such as interface
versions.

Notes:

- The wrapper no longer `exec`s bwrap: it stays alive to stop the proxy and
  delete its directory when the sandbox ends. If the proxy does not start
  within about 5 seconds, it prints the proxy's log and starts the sandbox
  without the theme.
- Programs that read the theme from GSettings instead of the portal, such as
  GTK 3 programs like `emacs-pgtk`, do not follow it. `GSETTINGS_BACKEND` is
  `memory`.
- This has not been tested on a real system, and the proxy rule syntax in
  particular may need adjusting.

## Nix inside the sandbox

`nix` is on the sandbox's `PATH`, so `nix-shell`, `nix-build` and friends work,
and `NIX_PATH` is set to `nixpkgs=<the nixpkgs that this shell.nix uses>`,
which is also bound read-only in case it lives outside `/nix/store`. The
sandbox has no store of its own: `/nix` is read-only, and Nix talks to the
**host's Nix daemon** through `/nix/var/nix/daemon-socket/socket`, which is
reachable because `/nix` is bound. Nix's per-user state (caches, profiles,
config) lives under `.sandbox`, not in your real home directory. Keeping it
there also stops the sandbox from poisoning the caches that your own `nix`
uses.

This needs care. The daemon identifies a client by its uid, and the sandbox has
your uid. If you are a *trusted user* of the daemon (listed in `trusted-users`,
directly or through a group such as `@wheel`), the sandbox could ask it to
switch off the build sandbox, mount host paths into builds and import unsigned
store paths, which is effectively root on the host. Membership of the `wheel`
group alone does not make you trusted.

So on every start, when the daemon socket exists, `sandbox` runs these checks
on the host and **refuses to start** if any of them fails or cannot be
confirmed:

1. `nix store info --store daemon` must report `Trusted: 0`.
2. A small test derivation is built through the daemon. Its builder fails if it
   can see the daemon socket, which is only possible when builds are not
   sandboxed.
3. A derivation that asks to opt out of the sandbox (`__noChroot = true`) must
   be refused, with an error that mentions `__noChroot`. If it builds, the
   daemon's `sandbox` setting is `relaxed` or `false`. `relaxed` lets any
   derivation opt out, and the agent can write one.

The two test derivations have the current time in their names, so a result left
in the store by an earlier run is never reused. Each start therefore builds two
tiny derivations, which takes a moment and leaves two small store paths for the
garbage collector. The checks are done by behaviour instead of reading
`nix.conf`, because an untrusted client cannot query the daemon's own settings.
They have been confirmed to work on the author's system, but the wording of
Nix's refusal message can differ between Nix versions (see Troubleshooting). If
there is no daemon socket (a single-user install), the checks are skipped, and
`nix` inside the sandbox will not work, because `/nix` is read-only.

What remains even for an untrusted user:

- The sandbox can start builds. They run as the `nixbld` users inside Nix's own
  build sandbox. Fixed-output derivations have network access, and builds use
  CPU and disk.
- A bug in the daemon or in the build sandbox is an attack surface that runs as
  root, and there have been build sandbox escapes in the past. This is the
  largest extra exposure of this setup.
- Store paths that the sandbox adds are visible on the host. They are addressed
  by hash, so they cannot replace existing paths.
- Do not run `nix-shell` or `nix-build` on the host on files that the agent
  wrote without reading them first. Evaluating them runs on the host and can
  read host files, such as `~/.ssh`, into the world-readable store, where the
  sandbox can read them.

## Web servers in the sandbox

The sandbox shares the host network namespace, so a server started inside it
(Django, for example) listens on the real `127.0.0.1` and you can open it with
Firefox on the host. The server itself cannot escape the sandbox. The risk is
the code it sends to the browser on the host, which may have been written by a
misbehaving or prompt-injected agent. That JavaScript is ordinary web content,
limited by the same-origin policy and Firefox's own process sandbox. What it
can try, from most to least realistic:

- **Attacks on other local and LAN services.** A page can make Firefox send
  requests to `127.0.0.1:<other port>` and to private addresses such as your
  router. Cross-origin responses cannot be read, but simple requests such as
  form POSTs still go out, and unauthenticated admin interfaces can be
  triggered (dev servers, Docker's TCP API, Syncthing, printers, router pages).
  With DNS rebinding a page can sometimes read the responses as well.
- **Cookie sharing between ports.** Cookies are not isolated by port, so a page
  on `localhost:8000` can read cookies set by another local app on
  `localhost:3000` (such as your own Django session cookies) and can set
  cookies that app will then see.
- **Phishing and downloads.** Fake login forms, or a downloaded file that you
  then open.
- **Permission prompts.** `localhost` is a secure context, so a page can ask
  for camera, microphone, location, notifications or clipboard access, and
  register service workers. A permission, once granted, is stored for that
  origin.
- **External protocol handlers** such as `ssh://` or `vscode://`. Firefox asks
  first.
- **Browser exploits**, which need a vulnerability in your Firefox version and
  a separate sandbox escape. Keep Firefox updated.
- **Resource abuse and probing**: cryptomining, hanging tabs, timing scans of
  localhost and LAN ports, and local IP leaks through WebRTC.

To reduce the risk:

- Use a **separate Firefox profile** with no logins, saved passwords or
  extensions, only for sandbox projects. It also keeps its cookies apart from
  your other localhost apps.
- Bind servers to `127.0.0.1`, never `0.0.0.0`, and use an unusual port.
- Deny every permission prompt from that profile and do not open downloaded
  files.
- Strongest option: run a browser inside the sandbox too, so that the browser
  executing the page is also confined. Chromium is available as `sandbox
  chromium`. Firefox is not installed, but you could add `firefox` to
  `sandboxTools` and keep its profile under `.sandbox`. Neither has been tested
  with a real site.

The shared network works in both directions: any local process can reach a
server in the sandbox, and the sandbox can reach every service on the host's
loopback, including `gitd`, which has no authentication.

## Limitations

- **bubblewrap is not a virtual machine.** It shares the host kernel, so a
  kernel bug is an escape.
- **The network is open and API keys are in the environment.** A misbehaving
  agent can send project files and the keys anywhere. Restricting the network
  would need a separate network namespace plus a filtering proxy, which this
  setup does not have.
- **The Nix daemon is reachable from the sandbox.** The checks above refuse to
  start in the known-dangerous configurations, but an untrusted user can still
  start builds, and a bug in the daemon runs as root. See "Nix inside the
  sandbox".
- **Host tools are not sandboxed.** Anything you run on the host that reads
  files the agent wrote (builds, tests, `.envrc` in cloned projects,
  `.dir-locals.el`, Makefiles) executes agent-written code with your rights.
  Review diffs before running such things outside the sandbox.
- **`--new-session`** is used only when `dev.tty.legacy_tiocsti` is not `0`
  (older kernels). It prevents the sandbox from injecting keystrokes into your
  terminal, but it also disables Ctrl-C and job control. On current kernels the
  sysctl is `0` and it is skipped.
- **Repository maintenance.** Normal use of the daemon and host git on the same
  bare repository is safe because git uses lock files, but avoid `git gc
  --prune=now` or `git repack -ad` while a push may be running.
- **`chmod 000` only guards against accidents.** You own `.sandbox`, so you can
  always `chmod` it back.

## Troubleshooting

- **`bwrap: Can't find source path ...`**: a bind source is missing. Run `chmod
  700 .sandbox` and check that the directories listed above exist.
- **`attribute 'opencode' / 'opencode-desktop' / 'emacs-pgtk' missing`** (or a
  font such as `nerd-fonts.jetbrains-mono`): your nixpkgs is too old or lacks
  the package. They are all required, because `shell.nix` lists them without a
  fallback.
- **`Missing X server or $DISPLAY`** (Electron): the Wayland environment was
  not set up. Check inside the sandbox with `echo $WAYLAND_DISPLAY
  $XDG_SESSION_TYPE` and `ls $XDG_RUNTIME_DIR`. As a stopgap, pass
  `--ozone-platform=wayland` to the program.
- **A GUI program does not follow the system theme**: check what the portal
  reports on the host: `gdbus call --session --dest
  org.freedesktop.portal.Desktop --object-path /org/freedesktop/portal/desktop
  --method org.freedesktop.portal.Settings.Read org.freedesktop.appearance
  color-scheme`. It should return `1` for dark and `2` for light. If it does, a
  portal call is probably being denied by the proxy: run `xdg-dbus-proxy` by
  hand with the same arguments plus `--log` to see which, and add a `--call`
  rule for it in `shell.nix`. Chromium reports blocked calls as
  `org.freedesktop.DBus.Error.AccessDenied`.
- **`refusing to start: could not query the Nix daemon`, or the daemon does not
  report you as an untrusted user**: run `nix store info --store daemon`
  yourself. If it says `Trusted: 1`, remove your user and groups from
  `trusted-users` (and `extra-trusted-users`) in the daemon's configuration.
  Without a `Trusted:` line, your Nix may be too old to report it, and the
  wrapper refuses on purpose.
- **`a test build through the Nix daemon failed`**: the printed output has the
  reason. Check that `nix-build` works through the daemon when run by you on
  the host. If the error is a missing builder, the test derivation could not
  see its `bash`.
- **`the __noChroot test build failed for an unexpected reason`**: the daemon
  refused, but its message did not contain `__noChroot`. The wording may differ
  in your Nix version. Look at the printed output and adjust the `grep` in
  `shell.nix` if it is the expected refusal.
- **`the Nix daemon built a derivation that opted out of the build sandbox`**:
  the daemon's `sandbox` setting is `relaxed` or `false`. Set `sandbox = true`
  in its configuration.
- **`Connection refused` from git**: `gitd` is not running.
- **`repository not found`**: the path after the port must match a directory in
  `.gitrepos`, for example `.gitrepos/myproject.git`.
