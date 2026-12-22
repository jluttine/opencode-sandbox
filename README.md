# Sandboxed opencode

A Nix shell that runs [opencode](https://opencode.ai) (and other programs,
including GUI ones) inside a
[bubblewrap](https://github.com/containers/bubblewrap) sandbox. Sandboxed
programs have a private home and project workspace; the host filesystem is
otherwise mostly hidden, and selected host services are exposed deliberately.
Review the limitations below before relying on it.

## Directory layout

Everything is relative to the directory that contains `shell.nix` (the *project
directory*):

```
shell.nix                   the `sandbox` command
.envrc                      optional, e.g. `use nix` for direnv
.sandbox/                   mode 000 on the host; persistent sandbox data
  projects/                 one directory per project;
                            appears as the project directory inside the sandbox
  home/                     the sandbox's home directory, bound at $HOME
```

## What the sandbox sees

| Path | Access in the sandbox |
| --- | --- |
| the project directory | read/write, but it shows the contents of `.sandbox/projects`, not the real directory |
| `$HOME` | read/write, backed by `.sandbox/home`. The host's real home directory is not visible |
| Private runtime directory | Per-instance bind mount of the dedicated host-side GPG agent's extra socket (see "Commit signing in the sandbox") |
| `~/.emacs.d/themes/noctalia-theme.el`, if it exists | The host's theme file, read-only |
| `~/.config/zed/themes/noctalia.json`, if it exists | The host's Zed theme file, read-only |
| `/nix` and selected `/etc` files | Read-only host files (DNS, TLS, fonts, users and timezone); the Nix daemon socket remains reachable when present (see "Nix inside the sandbox") |
| `/proc`, `/dev`, `/tmp` | Private procfs, synthetic device directory and temporary filesystem |
| `/lib64/ld-linux-x86-64.so.2` | Compatibility symlinks to programs in the Nix store; the loader path supports opencode's `opencode-pty` helper |
| `shell.nix`, `.envrc`, `.sandbox` itself | Not visible |

If the host replaces a bound theme file instead of rewriting it in place, the
running sandbox keeps showing the old file until it restarts.

Other properties:

- All namespaces are unshared except the network, which opencode needs for LLM
  APIs.
- The environment is cleared. Only terminal, locale and proxy variables are
  passed through (`TERM`, `COLORTERM`, `LANG`, `LC_ALL`, `LOCALE_ARCHIVE`, and
  HTTP(S) proxy variables, including `NO_PROXY`). API keys and
  `OPENCODE_CONFIG` are not passed through; give opencode its credentials
  inside the sandbox (its login is kept in `.sandbox/home`). Edit
  `passthroughVars` in `shell.nix` to change the list. Proxy URLs containing
  credentials are passed unchanged too; sandboxed programs and the agent can
  read and exfiltrate them over the open network. Do not pass credential-bearing
  proxy URLs to untrusted sandbox workloads.
- `shell.nix` only sets up what needs the host (the Nix daemon, D-Bus, the
  Wayland socket, GPU devices, `/etc` files). Programs are installed inside the
  sandbox, see "Setting up the sandbox's home environment".
- `PATH` contains `nix`, `bash` and `coreutils` (the packages in
  `sandboxTools` in `shell.nix`) and the sandbox's own Nix profiles:
  `~/.local/state/nix/profiles/profile/bin` and `~/.nix-profile/bin`, both in
  `.sandbox/home`. The host's profiles are not on it. Install other commands,
  such as `man`, `less` and `git`, in the sandbox. `TERMINFO_DIRS` points at
  the terminfo database in the Nix store, for curses programs.
- The project directory path exists inside the sandbox, but it is
  `.sandbox/projects` mounted there, so the sandbox sees the same absolute path
  as the host without seeing anything else in it. Direct filesystem writes
  persist in this directory and `$HOME`; `/tmp` and the per-instance runtime
  directory are temporary tmpfs mounts. Nix can also ask the host daemon to add
  store paths; see "Nix inside the sandbox".
- On the host, `.sandbox` is set to mode `000` every time `sandbox` starts, so
  you cannot wander into it by accident.
- `$HOME` inside the sandbox is `.sandbox/home`, and it starts empty: none of
  your host's dotfiles, configuration or credentials are available. Programs
  create their configuration, caches and state there, and they persist between
  sandbox runs. To bring something in (for example your opencode or Emacs
  configuration), run `chmod 700 .sandbox` and copy it into `.sandbox/home`.
  The agent can read and modify everything in it, so do not copy secrets that
  it should not have, and do not run anything from it on the host. In
  particular, opencode's config can define MCP servers, plugins and commands,
  so start opencode only inside the sandbox, or it would run what the agent
  put there with your full rights.
- The sandbox does not see the host's normal GPG home or agent. It gets only a
  socket connection to a separate host-side agent whose keyring is
  `~/.gnupg/sandbox` by default (or `$GNUPGHOME/sandbox` when the host sets
  `GNUPGHOME`). That keyring should contain only keys intended for use from
  this sandbox. The extra socket is bind-mounted in a private runtime tmpfs
  for every instance; if GnuPG expects a different socket path, configure the
  assuan redirect described under "Commit signing in the sandbox". The socket
  mount is set up in headless sessions too; only GUI integration is conditional
  on Wayland.
- If the project directory is inside your home directory, which is the usual
  case, bwrap creates its path as empty directories inside `.sandbox/home`.

## Setting up the sandbox's home environment

The sandbox starts with only `nix`, `bash` and `coreutils`, and an initially
empty home directory. The recommended way to set up its home environment is to
do it inside the sandbox, declaratively, with
[home-manager](https://github.com/nix-community/home-manager) and/or
[yadm](https://yadm.io). Its configuration and profile state stays in
`.sandbox/home`.
Use a configuration for the sandbox only: the agent can read all of it, so it
must not contain secrets, and the sandbox must not get your host's dotfiles
wholesale.

Use `nix-shell -p` to get the ad hoc tools that the setup itself needs. With
home-manager (`NIX_PATH` in the sandbox contains `home-manager`, so its
`<home-manager/...>` lookups work):

```sh
sandbox
nix-shell -p git home-manager
git clone https://github.com/you/sandbox-home.git ~/.config/home-manager
home-manager switch
```

With yadm, which keeps dotfiles in a git repository:

```sh
sandbox
nix-shell -p git yadm
yadm clone https://github.com/you/sandbox-dotfiles.git
```

The two can be combined: yadm for the dotfiles, home-manager for the packages.
What to install is up to you, for example git, gnupg, ripgrep, croc, opencode,
opencode-desktop, `emacs-pgtk`, Chromium, `man` and `less`. The sandbox does
not need its own pinentry: signing requests go to the dedicated host-side GPG
agent, which launches the host's configured pinentry. Fonts come from the
host; see "GUI programs". Other notes:

- The sandbox does not see your host's nixpkgs configuration. Allow unfree
  packages in the sandbox's own configuration (`nixpkgs.config.allowUnfree =
  true;` in home-manager, or `~/.config/nixpkgs/config.nix`).
- nixpkgs is evaluated from `NIX_PATH`, which points at the host's nixpkgs, so
  the packages match what `shell.nix` uses.
- Many sections below (git, croc, commit signing, GUI programs) use commands
  such as `git` and `gpg`. They assume these are installed in the home
  environment.

## Usage

Enter the shell (or let direnv do it, with `use nix` in `.envrc`):

```sh
nix-shell
```

It provides one command:

- `sandbox` opens a detached Alacritty shell in the sandbox.
- `sandbox CMD ARGS...` launches `CMD` directly in the sandbox, detached and
  without Alacritty. For example, `sandbox zeditor` launches Zed once it is
  installed in the sandbox's home environment (see the previous section).
- `sandbox --foreground CMD ARGS...` runs a command directly in the current
  terminal. Use it for commands such as
  `sandbox --foreground cat somefile.txt`.
- `sandbox --foreground` opens an Alacritty shell without detaching.

### Setting up a repository

Each project is a clone inside `.sandbox/projects`, so clone it from a remote
inside the sandbox. An HTTPS remote works with the credentials described in the
next section:

```sh
sandbox
git clone https://github.com/you/myproject.git myproject
```

### Git configuration and HTTPS credentials in the sandbox

The sandbox does not see the host's `~/.gitconfig`, and the host's credential
helper (`git-credential-libsecret`) needs the desktop secret service over
D-Bus, which the sandbox must not get: it would expose every secret in your
keyring to the agent. So configure git once inside the sandbox. The settings
are kept in `.sandbox/home`:

```sh
sandbox
git config --global user.name "Your Name"
git config --global user.email you@example.com
git config --global credential.helper store
```

The first HTTPS push or fetch that needs a login asks for a username and
password, and the entry is saved in `~/.git-credentials` (that is,
`.sandbox/home/.git-credentials`) for later runs. Use a token scoped to the
one repository, not your account password. The agent can read this file, so a
token there can be used by the agent too. Delete the file to forget the
logins.

### SSH access from the sandbox

The sandbox can use selected keys from the host's SSH agent, but does not get
access to the private-key files or to the agent's other keys. Put symlinks to
the selected public keys in `~/.ssh/sandbox/`:

```sh
mkdir -p ~/.ssh/sandbox
ln -s ../id_ed25519.pub ~/.ssh/sandbox/work
```

Only valid public-key files are used; other entries are ignored. Load the
corresponding private keys into the host's agent before starting `sandbox`.
Keys with a destination constraint (`ssh-add -h`) cannot be used through the
filter, but lifetime (`-t`) and confirmation (`-c`) constraints work.

### Moving files between the host and the sandbox

The sandbox cannot write outside its own directories, so files that need to
leave it have to go through a channel. One option is
[croc](https://github.com/schollz/croc), which you can install in the
sandbox's home environment. It sends files over the internet, so both sides
need a network connection, and the transfer is encrypted with the code phrase.
Its default relay is a public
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


### Working in the sandbox

Running `sandbox` without a command opens a detached terminal in the sandbox.
The terminal is independent of the parent shell; the wrapper keeps its sandbox
helpers alive until the terminal exits. To run a command directly instead, use
`sandbox CMD ARGS`.

```sh
sandbox
cd myproject
opencode
```

The sandbox starts in the project directory, which inside the sandbox is
`.sandbox/projects`. The agent's pushes go to the remote the clone came from,
not to your host clone.

### Commit signing in the sandbox

The sandbox uses its own GnuPG client home at `~/.gnupg` (that is,
`.sandbox/home/.gnupg`), but it does **not** run its own `gpg-agent` and does
not contain private keys. Instead, the host runs a dedicated agent with
`GNUPGHOME=~/.gnupg/sandbox` by default (or `$GNUPGHOME/sandbox` if the host
sets `GNUPGHOME`). The sandbox gets only that agent's socket. The
extra socket is used instead of the standard socket in order to block
administrative commands. The host's normal GPG agent and other host keys are
not exposed.

On the host, the wrapper creates `${GNUPGHOME:-$HOME/.gnupg}/sandbox` with
mode `0700`. If the host's `gpg.conf` or `gpg-agent.conf` exists and the
corresponding file does not already exist in the dedicated GPG home, the
wrapper creates a symlink to the host configuration. Existing dedicated
configuration files and symlinks take precedence, so you can override either
file independently.

The dedicated agent is launched on the host when `sandbox` starts and is not
killed when an individual sandbox exits: multiple sandbox instances can use it
concurrently. Its extra socket is discovered with `gpgconf` and bind-mounted
at the host's `$XDG_RUNTIME_DIR/gnupg/S.gpg-agent`, or at
`/tmp/gnupg/S.gpg-agent` if that variable is unset. The runtime directory is a
private tmpfs in each Bubblewrap instance, so each
instance has an independent mountpoint even though all instances connect to the
same host agent. Outside a Wayland GUI session, the wrapper does not set
`XDG_RUNTIME_DIR` inside the sandbox; if GnuPG expects a different socket path,
create an assuan redirect file at `~/.gnupg/S.gpg-agent` inside the sandbox.

Create or import the signing key **on the host**, in the dedicated GPG home.
For example, run this on the host (the command also honors a custom
`GNUPGHOME`):

```sh
gpg --homedir "${GNUPGHOME:-$HOME/.gnupg}/sandbox" --full-generate-key
```

Use a passphrase. The host agent handles unlocking and keeps the private key
material on the host. The sandbox can nevertheless ask the agent to use any
key in this dedicated keyring, so do not put unrelated or especially sensitive
keys in it: the sandbox can request signatures or decryption operations with
those keys while it has access to the socket.

The sandbox's GPG client needs the signing key's **public key** in its own
public keyring. Export it on the host and pipe it into the sandbox:

```sh
gpg --homedir "${GNUPGHOME:-$HOME/.gnupg}/sandbox" --armor --export KEY_ID |
  sandbox gpg --import
```

Then configure Git inside the sandbox (use the key's fingerprint or key ID):

```sh
sandbox git config --global user.signingkey KEY_ID
sandbox git config --global commit.gpgsign true
```

The sandbox does not need `pinentry` installed. Pinentry is started by the
host-side agent using the host's GPG agent configuration and graphical session
(for example, `pinentry-qt` under Wayland). No host terminal is bound into the
sandbox, and `GPG_TTY` is not set there. This is intentional: the sandbox may
take over the terminal, so terminal-based pinentry such as `pinentry-curses`
is not supported reliably by this arrangement. Use a graphical host pinentry
when you need interactive passphrase entry.

The agent's passphrase cache is shared by all sandbox instances using this
dedicated agent. Configure its cache policy in
`${GNUPGHOME:-$HOME/.gnupg}/sandbox/gpg-agent.conf`; by default this file may
be a symlink to the host's `gpg-agent.conf`. The wrapper does not stop the
agent during sandbox cleanup.

### Getting the work back

From your own clone on the host, fetch from the same remote:

```sh
git fetch origin
git log origin/some-branch
git merge origin/some-branch    # or cherry-pick, after reviewing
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
unsandboxed on the host. Fetch from the remote instead.

## GUI programs

GUI programs such as Emacs and opencode-desktop work through Wayland. When the
host has `XDG_RUNTIME_DIR`, `WAYLAND_DISPLAY` and the corresponding socket, the
launcher uses `way-secure` to request a per-run `security_context_v1` context
from the compositor. The sandbox receives that context socket, not the host's
ordinary Wayland socket. It also gets `/dev/dri`, `/sys/dev/char`,
`/sys/devices`, `/run/opengl-driver` and `XDG_SESSION_TYPE=wayland` so Electron
picks Wayland.
The compositor must support `security_context_v1`; the launcher waits for
`way-secure` to confirm the compositor processed the context request, and stops
rather than exposing the ordinary Wayland socket if context creation fails.
Relative
`WAYLAND_DISPLAY` names are resolved under `XDG_RUNTIME_DIR`; absolute socket
paths are mounted at a private socket path under it. Without those host
variables and socket (for example, over SSH or in a headless session), no GUI
access is added. The private runtime tmpfs used for the GPG socket is set up
independently of Wayland.

- X11 is intentionally not supported: X11 clients can read the keystrokes and
  screen of every other window and type into host windows, which would defeat
  the sandbox. This is not a hard guarantee, though: the sandbox shares the
  host network namespace, and as far as I know the X server's abstract Unix
  socket lives in it, so a program that sets `DISPLAY` itself may still connect
  if your X server accepts local connections without a cookie (Xwayland often
  does by default). Closing that gap would require a separate network
  namespace.
- Programs must be Wayland-native. Install Emacs as `emacs-pgtk` for that
  reason. Chromium runs as `sandbox chromium` once installed. It keeps its
  own sandbox, which works inside the bubblewrap sandbox, so it does not need
  `--no-sandbox`. Its
  profile is in `$HOME`, so logins and history stay in `.sandbox/home`.
- There is no audio, and no D-Bus session bus except the filtered one described
  under "System theme" below. Chromium-based programs print warnings about
  blocked D-Bus calls (notifications and the like), which can be ignored.
- Fonts come from the host: `/etc/fonts` is bound read-only (also without
  Wayland), and the font files are in `/nix/store`, which is visible anyway.
  The font configuration may also list directories outside `/nix`, such as
  `/run/current-system/sw/share/X11/fonts` on NixOS. Those are not bound. Check
  with `fc-list` inside the sandbox, and add a read-only bind for the
  directory in `shell.nix` if fonts are missing.
- None of your host configuration is available, including `~/.emacs.d` and
  `~/.doom.d`, except the theme files listed in the table above. Set Emacs up
  through the sandbox's home environment, or copy what it needs into
  `.sandbox/home` (the agent can read it, so check it for tokens or
  credentials). Emacs then writes its caches, packages and state there, and
  they persist between runs.
- On non-NixOS systems, `/run/opengl-driver` does not exist. You will need
  something like nixGL to get GPU acceleration.

### System theme (light/dark)

Wayland has no theme protocol. Programs read the preference from the XDG
Desktop Portal (`org.freedesktop.appearance color-scheme`) over the D-Bus
session bus. The real session bus must never be given to the sandbox, because
it can be used to start processes through the desktop, which is an escape.

Instead, when Wayland GUI access is enabled, `sandbox` starts
`xdg-dbus-proxy` on the host. It listens on a socket in a temporary directory
under the host's runtime directory, which is bound into the sandbox as
`$XDG_RUNTIME_DIR/bus` with `DBUS_SESSION_BUS_ADDRESS` pointing at it. The
proxy hides every bus name except the portal and forwards only these calls:

- `org.freedesktop.portal.Settings.Read`, `ReadOne` and `ReadAll`, and the
  `SettingChanged` signal (so a change of theme is noticed while the program
  runs)
- `org.freedesktop.DBus.Properties.Get` and `GetAll` on the portal's object,
  which clients use to check the portal's version
- `org.freedesktop.portal.Secret.RetrieveSecret`, plus the matching
  `Request.Response` signal. This provides the Secret portal's app-scoped
  secret for this sandbox's app ID. It is needed to unlock applications'
  sandbox-specific keyrings in `.sandbox/home`; it does not expose the host's
  Secret Service (`org.freedesktop.secrets`) or its general keyring.

The portal's other interfaces (file chooser, screenshots, opening URLs, ...)
stay unreachable unless you add rules for them in `shell.nix`. For settings,
the sandbox can learn values the portal publishes, such as the color scheme,
accent colour and font names. The Secret portal is a deliberate additional
capability, limited to this app ID's secret.

Notes:

- The wrapper does not `exec` bwrap: it stays alive to stop the proxy and
  delete its directories when the sandbox ends. If the proxy does not start
  within about 5 seconds, it prints the proxy's log and starts the sandbox
  without the portal theme and app-scoped Secret portal access.
- Programs that read the theme from GSettings instead of the portal, such as
  GTK 3 programs like `emacs-pgtk`, do not follow it. `GSETTINGS_BACKEND` is
  `memory`.
- The portal integration and proxy rules may need adjustment for a particular
  desktop environment.

## Nix inside the sandbox

`nix` is on the sandbox's `PATH`, so `nix-shell`, `nix-build` and friends work.
`NIX_PATH` is set to `nixpkgs=<the nixpkgs that this shell.nix uses>` and
`home-manager=<the home-manager source of that nixpkgs>`. The nixpkgs path is
also bound read-only in case it lives outside `/nix/store`. The
sandbox has no store of its own: `/nix` is read-only, and Nix talks to the
**host's Nix daemon** through `/nix/var/nix/daemon-socket/socket`, which is
reachable because `/nix` is bound. Nix's per-user state (caches, profiles,
config) lives in the sandbox's home, `.sandbox/home`, not in your real home
directory. Keeping it there also stops the sandbox from poisoning the caches
that your own `nix` uses.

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

The two test derivations have a fresh random ID in their names, so a result
left in the store by an earlier run is never reused. Each start therefore
builds two tiny derivations, which takes a moment and leaves two small store
paths for the garbage collector. The checks are done by behaviour instead of
reading `nix.conf`, because an untrusted client cannot query the daemon's own
settings.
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
  executing the page is also confined. Chromium or Firefox can be installed in
  the sandbox's home environment (see above), and its profile stays in
  `.sandbox/home`. Neither has been tested with a real site.

The shared network works in both directions: any local process can reach a
server in the sandbox, and the sandbox can reach every service on the host's
loopback.

## Limitations

- **bubblewrap is not a virtual machine.** It shares the host kernel, so a
  kernel bug is an escape.
- **The network is open.** A misbehaving agent can send project files, and any
  credentials stored in `.sandbox/home`, anywhere. Restricting the network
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
- **`chmod 000` only guards against accidents.** You own `.sandbox`, so you can
  always `chmod` it back.

## Troubleshooting

- **`bwrap: Can't find source path ...`**: a bind source is missing. Run `chmod
  700 .sandbox` and check that the directories listed above exist.
- **Nested sandbox fails to start with `Can't bind mount /etc/passwd on
  /etc/passwd: ... No such file or directory`**: if the outer system replaced
  `/etc/passwd` or `/etc/group` while the sandbox was active (for example, in a
  system update), its existing mount can remain readable but no longer work as
  a bind source. Restart the outer sandbox to refresh its mounts. If this needs
  to work without restarting, copy these files into the new root with bwrap's
  `--file` instead of bind-mounting them.
- **`file 'home-manager/...' was not found in the Nix search path`**: the
  `home-manager` entry of `NIX_PATH` is missing or does not exist in your
  nixpkgs (`pkgs.home-manager.src` in `shell.nix`). Check `echo $NIX_PATH`
  inside the sandbox.
- **No fonts or wrong fonts in a GUI program**: see the notes on fonts under
  "GUI programs".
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
- `gpg: skipped "...@...": No secret key`: The host-side GPG private key isn't
  found. Could be that the bound socket path on sandbox side doesn't match what
  the GPG Agent is using. Run `gpgconf --list-dirs agent-socket` to see the
  expected path inside the sandbox. You can fix that path by writing an assuan
  redirect file at `~/.gnupg/S.gpg-agent`.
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
