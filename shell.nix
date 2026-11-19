{ pkgs ? import <nixpkgs> { } }:

let
  # TCP port of the git daemon (listens on 127.0.0.1 only).
  gitDaemonPort = 9418;

  # Test derivations that `sandbox` builds through the Nix daemon to check that
  # the daemon's build sandbox is on (see the checks in the script). Their
  # names contain the current time, so an old result in the store is never
  # reused. The builder needs store context to be visible inside the build
  # sandbox, hence builtins.storePath.
  sandboxCheck = pkgs.writeText "sandbox-check.nix" ''
    { bash }: derivation {
      name = "sandbox-check-" + toString builtins.currentTime;
      system = builtins.currentSystem;
      builder = (builtins.storePath bash) + "/bin/bash";
      args = [ "-c" "if [ -e /nix/var/nix/daemon-socket ]; then echo not-sandboxed >&2; exit 1; fi; echo ok > $out" ];
    }
  '';
  noChrootCheck = pkgs.writeText "sandbox-nochroot-check.nix" ''
    { bash }: derivation {
      name = "sandbox-nochroot-check-" + toString builtins.currentTime;
      system = builtins.currentSystem;
      builder = (builtins.storePath bash) + "/bin/bash";
      args = [ "-c" "echo ok > $out" ];
      __noChroot = true;
    }
  '';

  # Tools that are visible inside the sandbox (its PATH contains only these).
  sandboxTools = with pkgs; [
    bash
    coreutils
    findutils
    diffutils
    gnutar
    xz
    bzip2
    unzip
    zip
    patch
    file
    jq
    tree
    xxd
    hexdump
    sqlite
    shellcheck
    binutils
    gnugrep
    gnused
    gawk
    git
    gnupg
    pinentry-curses
    ripgrep
    curl
    croc
    eca
    gzip
    less
    man
    procps
    which
    nix
    opencode
    opencode-desktop
    # emacs-pgtk is the Wayland-native Emacs
    emacs-pgtk
    python3
    chromium
  ];

  sandboxPath = pkgs.lib.makeBinPath sandboxTools;

  # Man pages live in share/man of the package or in its separate man output.
  manPath = pkgs.lib.makeSearchPath "share/man" (map (p: p.man or p) sandboxTools);

  # Fonts for GUI programs, so that the host's /etc/fonts is not needed.
  fontsConf = pkgs.makeFontsConf {
    fontDirectories = [
      pkgs.dejavu_fonts
      pkgs.liberation_ttf
      pkgs.nerd-fonts.jetbrains-mono
    ];
  };

  # gpg-agent looks for pinentry in its libexec directory, not in PATH. A
  # system-wide config points it at the pinentry from the sandbox's PATH; a
  # user config in ~/.gnupg can still override this.
  gpgAgentConf = pkgs.writeText "gpg-agent.conf" ''
    pinentry-program ${pkgs.pinentry-curses}/bin/pinentry
  '';

  # Tools for the git daemon and for the server-side hooks that run inside it.
  daemonPath = pkgs.lib.makeBinPath (with pkgs; [ git bash coreutils gnugrep gnused gawk ]);

  # Environment variables passed through from the host if they are set.
  passthroughVars = [
    "TERM"
    "COLORTERM"
    "LANG"
    "LC_ALL"
    "LOCALE_ARCHIVE"
    "ANTHROPIC_API_KEY"
    "OPENAI_API_KEY"
    "OPENROUTER_API_KEY"
    "GEMINI_API_KEY"
    "GOOGLE_API_KEY"
    "GROQ_API_KEY"
    "OPENCODE_CONFIG"
    "http_proxy"
    "https_proxy"
    "HTTP_PROXY"
    "HTTPS_PROXY"
    "NO_PROXY"
  ];

  sandbox = pkgs.writeShellApplication {
    name = "sandbox";
    text = ''
      # Usage: sandbox            interactive sandboxed bash
      #        sandbox CMD ARGS   run CMD inside the sandbox, e.g.
      #                           `sandbox opencode` or `sandbox emacs`
      #
      # Everything the sandbox can write lives in ./.sandbox, which has mode
      # 000 on the host so that it cannot be entered by accident:
      #   .sandbox/projects             bound writable at the project directory
      #                                 itself (the directory of this
      #                                 shell.nix); one directory per project
      #                                 (clones from `gitd`), no listing needed
      #   .sandbox/.config/opencode,
      #   .sandbox/.local/share/opencode, .sandbox/.local/state/opencode,
      #   .sandbox/.cache/opencode,
      #   .sandbox/.config/nix, .sandbox/.local/state/nix,
      #   .sandbox/.cache/nix           bound writable under $HOME
      #   .sandbox/.emacs.d/.local/{cache,etc,state}  bound writable at the
      #                                 same places under ~/.emacs.d/.local,
      #                                 starting empty.
      #                                 Doom's profile init (etc/@) and
      #                                 native-compiled files (cache/eln) are
      #                                 bound back read-only.
      #                                 The rest of ~/.emacs.d is read-only.
      #   .sandbox/.config/git-credentials  bound at
      #                                 ~/.config/git-credentials (git's store
      #                                 helper keeps its file here)
      #   .sandbox/.config/eca, .sandbox/.cache/eca  bound writable under $HOME
      # So inside the sandbox the project directory contains only what is in
      # .sandbox/projects; shell.nix, .envrc, .gitrepos, ... are not visible.
      #
      # Inside the sandbox, clone from the daemon (started with `gitd` on the
      # host):
      #   git clone git://127.0.0.1:${toString gitDaemonPort}/<repo>.git <name>
      #
      # To inspect the contents on the host, run `chmod 700 .sandbox`, do the
      # work, and start `sandbox` again: it locks the directory again.
      #
      # GUI programs work through Wayland only (no X11: X11 clients can read
      # the keystrokes and screen of every other window and type into host
      # windows, which would defeat the sandbox). Display and GPU access are
      # added only when a Wayland socket exists on the host, so headless
      # sessions do not get them.

      project_dir="${toString ./.}"
      sandbox_dir="$project_dir/.sandbox"

      # Create what is needed (this needs the directory to be accessible for a
      # moment), then lock it so that it cannot be entered by accident.
      ${pkgs.coreutils}/bin/mkdir -p "$sandbox_dir"
      ${pkgs.coreutils}/bin/chmod 700 "$sandbox_dir"
      ${pkgs.coreutils}/bin/mkdir -p \
        "$sandbox_dir/projects" \
        "$sandbox_dir/.gnupg" \
        "$sandbox_dir/.config/opencode" \
        "$sandbox_dir/.config/ai.opencode.desktop" \
        "$sandbox_dir/.local/share/opencode" \
        "$sandbox_dir/.local/state/opencode" \
        "$sandbox_dir/.cache/opencode" \
        "$sandbox_dir/.config/nix" \
        "$sandbox_dir/.local/state/nix" \
        "$sandbox_dir/.cache/nix" \
        "$sandbox_dir/.emacs.d/.local/cache/eln" \
        "$sandbox_dir/.emacs.d/.local/etc/@" \
        "$sandbox_dir/.emacs.d/.local/state" \
        "$sandbox_dir/.config/git-credentials" \
        "$sandbox_dir/.config/eca" \
        "$sandbox_dir/.cache/eca"
      ${pkgs.coreutils}/bin/chmod 700 "$sandbox_dir/.gnupg"
      ${pkgs.coreutils}/bin/chmod 000 "$sandbox_dir"

      # Nix inside the sandbox talks to the host's Nix daemon through its
      # socket, which is reachable because /nix is bound. The daemon identifies
      # clients by uid, and the sandbox has yours. If you are a trusted user of
      # the daemon, that is root on the host (trusted users can switch off the
      # build sandbox and import unsigned store paths). So refuse to start
      # unless the daemon treats you as untrusted and builds are sandboxed. The
      # checks run on the host, with the same uid and daemon the sandbox would
      # get, and only when the socket exists. The build sandbox is tested by
      # behaviour, not by reading config files (an untrusted client cannot
      # query the daemon's own settings): two small derivations are built
      # through the daemon. Their names contain the current time, so a result
      # left in the store by an earlier run is never reused.
      #   1. a build must not see the host filesystem (it fails if it can see
      #      the daemon socket, which means that the sandbox is off);
      #   2. a derivation that asks to opt out of the sandbox with __noChroot
      #      must be refused. If it builds, `sandbox` is `relaxed` or `false`:
      #      `relaxed` lets any derivation opt out, and an agent could write
      #      one.
      # Each check builds a derivation, which takes a moment on every start and
      # leaves a tiny store path for the garbage collector.
      if [ -S /nix/var/nix/daemon-socket/socket ]; then
        nix_cmd=(${pkgs.nix}/bin/nix --extra-experimental-features nix-command)
        # NIX_REMOTE=daemon makes sure that the builds really go through the
        # daemon
        nix_build=(
          ${pkgs.coreutils}/bin/env NIX_REMOTE=daemon
          ${pkgs.nix}/bin/nix-build --no-out-link --argstr bash ${pkgs.bash}
        )

        if ! store_info="$("''${nix_cmd[@]}" store info --store daemon 2>&1)"; then
          echo "sandbox: refusing to start: could not query the Nix daemon:" >&2
          echo "$store_info" >&2
          exit 1
        fi
        if ! echo "$store_info" | ${pkgs.gnugrep}/bin/grep -qx 'Trusted: 0'; then
          echo "sandbox: refusing to start: the Nix daemon does not report you as an untrusted" >&2
          echo "user ('Trusted: 0'). Output of 'nix store info --store daemon':" >&2
          echo "$store_info" >&2
          exit 1
        fi

        # Check 1: builds must not see the host filesystem.
        if ! build_out="$("''${nix_build[@]}" ${sandboxCheck} 2>&1)"; then
          echo "sandbox: refusing to start: a test build through the Nix daemon failed, so the" >&2
          echo "Nix build sandbox cannot be confirmed. Output:" >&2
          echo "$build_out" >&2
          exit 1
        fi

        # Check 2: a derivation that opts out of the sandbox must be refused,
        # and the error must say why (so that an unrelated failure does not
        # count as a pass).
        if build_out="$("''${nix_build[@]}" ${noChrootCheck} 2>&1)"; then
          echo "sandbox: refusing to start: the Nix daemon built a derivation that opted out of" >&2
          echo "the build sandbox (__noChroot), so its 'sandbox' setting is 'relaxed' or 'false'." >&2
          exit 1
        fi
        if ! echo "$build_out" | ${pkgs.gnugrep}/bin/grep -q '__noChroot'; then
          echo "sandbox: refusing to start: the __noChroot test build failed for an unexpected" >&2
          echo "reason, so the Nix build sandbox cannot be confirmed. Output:" >&2
          echo "$build_out" >&2
          exit 1
        fi
      fi

      args=(
        --clearenv
        --setenv HOME "$HOME"
        --setenv USER "''${USER:-user}"
        --setenv PATH "${sandboxPath}"
        --setenv PS1 '\[\e[33m\](sandbox) \w > \[\e[0m\]'
        --setenv SSL_CERT_FILE "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt"
        --setenv NIX_SSL_CERT_FILE "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt"
        # less and other curses programs need the terminfo database, which
        # lives in the Nix store instead of the sandbox's /etc or /usr/share.
        --setenv TERMINFO_DIRS "${pkgs.ncurses}/share/terminfo"
        # Man pages for the tools in PATH (they live in the Nix store)
        --setenv MANPATH "${manPath}"
        # A separate GnuPG home lives in .sandbox/.gnupg, so the sandbox never
        # sees the host's secret keys. Pinentry can use the sandbox terminal.
        --setenv GNUPGHOME "$HOME/.gnupg"
        # Git over HTTPS. The host's credential helper (libsecret) needs the
        # desktop secret service, which the sandbox cannot reach, so use git's
        # own store helper with a file in .sandbox. The empty first entry
        # clears the helper list from the host's ~/.gitconfig.
        --setenv GIT_CONFIG_COUNT 2
        --setenv GIT_CONFIG_KEY_0 credential.helper
        --setenv GIT_CONFIG_VALUE_0 ""
        --setenv GIT_CONFIG_KEY_1 credential.helper
        --setenv GIT_CONFIG_VALUE_1 "store --file $HOME/.config/git-credentials/credentials"

        --unshare-all
        --share-net            # opencode needs network access for LLM APIs
        --die-with-parent

        # Minimal filesystem
        --proc /proc
        --dev /dev
        --tmpfs /tmp
        --tmpfs "$HOME"
        --ro-bind /nix /nix

        # opencode extracts a helper program (opencode-pty) at runtime. It is
        # dynamically linked and asks for the conventional loader path, which
        # does not exist on NixOS, so point it at the Nix glibc loader.
        --dir /lib64
        --symlink ${pkgs.glibc}/lib64/ld-linux-x86-64.so.2 /lib64/ld-linux-x86-64.so.2

        # Basic /bin/sh and /usr/bin/env for scripts
        --dir /bin
        --dir /usr/bin
        --symlink ${pkgs.bash}/bin/sh /bin/sh
        --symlink ${pkgs.coreutils}/bin/env /usr/bin/env

        # Name resolution, users and TLS
        --ro-bind-try /etc/resolv.conf /etc/resolv.conf
        --ro-bind-try /etc/hosts /etc/hosts
        --ro-bind-try /etc/nsswitch.conf /etc/nsswitch.conf
        --ro-bind-try /etc/passwd /etc/passwd
        --ro-bind-try /etc/group /etc/group
        --ro-bind-try /etc/ssl /etc/ssl
        --ro-bind-try /etc/static/ssl /etc/static/ssl

        # GnuPG pinentry default (read-only; ~/.gnupg/gpg-agent.conf overrides)
        --ro-bind ${gpgAgentConf} /etc/gnupg/gpg-agent.conf

        # Git identity (read-only)
        --ro-bind-try "$HOME/.gitconfig" "$HOME/.gitconfig"
        --ro-bind-try "$HOME/.config/git" "$HOME/.config/git"

        # Emacs and Doom configuration (read-only)
        --ro-bind-try "$HOME/.emacs.d" "$HOME/.emacs.d"
        --ro-bind-try "$HOME/.doom.d" "$HOME/.doom.d"

        # Nixpkgs
        --setenv NIX_PATH "nixpkgs=${toString pkgs.path}"
        --ro-bind "${toString pkgs.path}" "${toString pkgs.path}"
      )

      # A new session stops the sandbox from injecting keystrokes into the host
      # terminal (TIOCSTI), but it also removes Ctrl-C and job control from an
      # interactive shell. Only use it when the kernel still allows TIOCSTI.
      tiocsti="$(${pkgs.coreutils}/bin/cat /proc/sys/dev/tty/legacy_tiocsti 2>/dev/null || echo 1)"
      if [ "$tiocsti" != 0 ]; then
        args+=(--new-session)
      fi

      # Pinentry must be able to open the sandbox's terminal even though
      # --new-session detaches the controlling terminal. Bind only this
      # session's pty, not all of /dev/pts.
      gpg_tty="$(${pkgs.coreutils}/bin/tty 2>/dev/null || true)"
      if [ -n "$gpg_tty" ] && [ -c "$gpg_tty" ]; then
        args+=(--dev-bind "$gpg_tty" /dev/tty)
      fi

      # The only writable locations are these binds. .sandbox itself is not
      # visible inside the sandbox: its subdirectories are mounted at their
      # final places, and the project directory is replaced by
      # .sandbox/projects. The sources are resolved by bwrap itself while it
      # sets up the sandbox, so the host-side mode 000 of .sandbox does not get
      # in the way.
      args+=(
        --bind "$sandbox_dir/projects" "$project_dir"
        --bind "$sandbox_dir/.gnupg" "$HOME/.gnupg"
        --bind "$sandbox_dir/.config/opencode" "$HOME/.config/opencode"
        --bind "$sandbox_dir/.config/ai.opencode.desktop" "$HOME/.config/ai.opencode.desktop"
        --bind "$sandbox_dir/.local/share/opencode" "$HOME/.local/share/opencode"
        --bind "$sandbox_dir/.local/state/opencode" "$HOME/.local/state/opencode"
        --bind "$sandbox_dir/.cache/opencode" "$HOME/.cache/opencode"
        --bind "$sandbox_dir/.config/nix" "$HOME/.config/nix"
        --bind "$sandbox_dir/.local/state/nix" "$HOME/.local/state/nix"
        --bind "$sandbox_dir/.cache/nix" "$HOME/.cache/nix"
        --bind "$sandbox_dir/.emacs.d/.local/cache" "$HOME/.emacs.d/.local/cache"
        --ro-bind-try "$HOME/.emacs.d/.local/cache/eln" "$HOME/.emacs.d/.local/cache/eln"
        --bind "$sandbox_dir/.emacs.d/.local/etc" "$HOME/.emacs.d/.local/etc"
        --ro-bind-try "$HOME/.emacs.d/.local/etc/@" "$HOME/.emacs.d/.local/etc/@"
        --bind "$sandbox_dir/.emacs.d/.local/state" "$HOME/.emacs.d/.local/state"
        --bind "$sandbox_dir/.config/git-credentials" "$HOME/.config/git-credentials"
        --bind "$sandbox_dir/.config/eca" "$HOME/.config/eca"
        --bind "$sandbox_dir/.cache/eca" "$HOME/.cache/eca"
        --chdir "$project_dir"
      )

      for v in ${pkgs.lib.concatStringsSep " " passthroughVars}; do
        if [ -n "''${!v:-}" ]; then
          args+=(--setenv "$v" "''${!v}")
        fi
      done

      # The sandbox's /dev/tty is bound to this session's pty above.
      if [ -n "$gpg_tty" ]; then
        args+=(--setenv GPG_TTY /dev/tty)
      fi

      # Stop the D-Bus proxy (see the GUI block below) and remove its directory
      # when the sandbox ends.
      proxy_pid=""
      proxy_dir=""
      cleanup() {
        if [ -n "$proxy_pid" ]; then
          kill "$proxy_pid" 2>/dev/null || true
        fi
        if [ -n "$proxy_dir" ]; then
          ${pkgs.coreutils}/bin/rm -rf "$proxy_dir"
        fi
      }
      trap cleanup EXIT

      # GUI support (after --clearenv, so that the variables survive). Wayland
      # clients are handled separately by the compositor, so the sandbox only
      # gets its own windows.
      runtime_dir="''${XDG_RUNTIME_DIR:-}"
      if [ -n "$runtime_dir" ] && [ -n "''${WAYLAND_DISPLAY:-}" ] \
          && [ -S "$runtime_dir/$WAYLAND_DISPLAY" ]; then
        args+=(
          --perms 0700 --tmpfs "$runtime_dir"
          --bind "$runtime_dir/$WAYLAND_DISPLAY" "$runtime_dir/$WAYLAND_DISPLAY"
          --setenv XDG_RUNTIME_DIR "$runtime_dir"
          --setenv WAYLAND_DISPLAY "$WAYLAND_DISPLAY"

          # GPU access (needed by Electron/WebKit and for fast rendering)
          --dev-bind-try /dev/dri /dev/dri
          --ro-bind-try /sys/dev/char /sys/dev/char
          --ro-bind-try /sys/devices /sys/devices
          --ro-bind-try /run/opengl-driver /run/opengl-driver

          # Fonts, and no dconf / accessibility D-Bus inside the sandbox
          --setenv FONTCONFIG_FILE ${fontsConf}
          --setenv GSETTINGS_BACKEND memory
          --setenv NO_AT_BRIDGE 1
          --setenv NIXOS_OZONE_WL 1
          # Electron picks Wayland when it sees this
          --setenv XDG_SESSION_TYPE wayland
        )

        # Let GUI programs read the light/dark preference ("system" theme). The
        # sandbox never sees the real session bus, which would be an escape (it
        # can start processes through the desktop). Instead, xdg-dbus-proxy
        # runs on the host and only forwards read access to the portal's
        # Settings interface (Read, ReadAll and the SettingChanged signal),
        # plus Properties.Get, which Chromium uses to check the portal's
        # version before reading the settings.  Everything else is invisible to
        # the client. The portal's other interfaces (file chooser, screenshots,
        # opening URLs, ...) stay unreachable as long as no rule for them is
        # added here. The Settings interface also publishes other values such
        # as font names and the accent colour, so the sandbox can read those
        # too.
        bus_addr="''${DBUS_SESSION_BUS_ADDRESS:-unix:path=$runtime_dir/bus}"
        proxy_dir="$(${pkgs.coreutils}/bin/mktemp -d "$runtime_dir/sandbox-bus.XXXXXX")"
        ${pkgs.xdg-dbus-proxy}/bin/xdg-dbus-proxy "$bus_addr" "$proxy_dir/bus" --filter \
          --see=org.freedesktop.portal.Desktop \
          --call=org.freedesktop.portal.Desktop=org.freedesktop.portal.Settings.Read@/org/freedesktop/portal/desktop \
          --call=org.freedesktop.portal.Desktop=org.freedesktop.portal.Settings.ReadAll@/org/freedesktop/portal/desktop \
          --call=org.freedesktop.portal.Desktop=org.freedesktop.DBus.Properties.Get@/org/freedesktop/portal/desktop \
          --broadcast=org.freedesktop.portal.Desktop=org.freedesktop.portal.Settings.SettingChanged@/org/freedesktop/portal/desktop \
          2>"$proxy_dir/log" &
        proxy_pid=$!
        for _ in $(${pkgs.coreutils}/bin/seq 1 50); do
          [ -S "$proxy_dir/bus" ] && break
          ${pkgs.coreutils}/bin/sleep 0.1
        done
        if [ -S "$proxy_dir/bus" ]; then
          args+=(
            --bind "$proxy_dir/bus" "$runtime_dir/bus"
            --setenv DBUS_SESSION_BUS_ADDRESS "unix:path=$runtime_dir/bus"
          )
        else
          echo "sandbox: D-Bus proxy did not start, the system theme will not be available:" >&2
          ${pkgs.coreutils}/bin/cat "$proxy_dir/log" >&2
        fi
      fi

      if [ "$#" -eq 0 ]; then
        set -- ${pkgs.bash}/bin/bash
      fi

      # Not `exec`: the wrapper has to stay alive to stop the D-Bus proxy
      # afterwards.
      ${pkgs.bubblewrap}/bin/bwrap "''${args[@]}" "$@"
    '';
  };

  # Serves ./.gitrepos over git:// on 127.0.0.1, inside its own bwrap sandbox
  # that can only write to ./.gitrepos. The sandbox shares the host network
  # (the client needs to reach the port), so the daemon has no authentication:
  # any local process can read and push. Pushes run the repositories'
  # server-side hooks inside this sandbox, with only the tools in `daemonPath`.
  gitd = pkgs.writeShellApplication {
    name = "gitd";
    text = ''
      project_dir="${toString ./.}"
      gitrepos_dir="$project_dir/.gitrepos"
      ${pkgs.coreutils}/bin/mkdir -p "$gitrepos_dir"

      exec ${pkgs.bubblewrap}/bin/bwrap \
        --unshare-all \
        --share-net \
        --die-with-parent \
        --new-session \
        --proc /proc \
        --dev /dev \
        --tmpfs /tmp \
        --ro-bind /nix /nix \
        --dir /bin \
        --dir /usr/bin \
        --symlink ${pkgs.bash}/bin/sh /bin/sh \
        --symlink ${pkgs.coreutils}/bin/env /usr/bin/env \
        --ro-bind-try /etc/passwd /etc/passwd \
        --ro-bind-try /etc/group /etc/group \
        --bind "$gitrepos_dir" "$gitrepos_dir" \
        --clearenv \
        --setenv HOME /tmp \
        --setenv PATH "${daemonPath}" \
        --setenv GIT_CONFIG_NOSYSTEM 1 \
        ${pkgs.git}/bin/git -c receive.fsckObjects=true daemon \
          --base-path="$gitrepos_dir" \
          --export-all \
          --enable=receive-pack \
          --listen=127.0.0.1 \
          --port=${toString gitDaemonPort} \
          --reuseaddr \
          "$gitrepos_dir"
    '';
  };
in
pkgs.mkShell {
  name = "opencode-sandbox";

  packages = [ sandbox gitd ];

  shellHook = ''
    echo "Run 'gitd' (in its own terminal) to serve .gitrepos on git://127.0.0.1:${toString gitDaemonPort}/"
    echo "Run 'sandbox' for a sandboxed bash, or 'sandbox opencode' / 'sandbox emacs' to start a program in it."
  '';
}
