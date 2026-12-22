{
  pkgs ? import <nixpkgs> {
    overlays = [
      (final: prev: {
        ssh-agent-filter = prev.stdenv.mkDerivation rec {
          pname = "ssh-agent-filter";
          version = "0.5.3";

          src = final.fetchurl {
            url = "https://git.tiwe.de/ssh-agent-filter.git/snapshot/ssh-agent-filter-${version}.tar.gz";
            hash = "sha256-hdXU8NFjvr9LTmsDIC3WBagyILQk8xb5iooiwa2vX6Y=";
          };

          nativeBuildInputs = with final; [ pandoc help2man ];
          buildInputs = with final; [ boost nettle ];

          makeFlags = [ "ssh-agent-filter" "all" ];

          installPhase = ''
            runHook preInstall

            install -Dm755 ssh-agent-filter "$out/bin/ssh-agent-filter"
            install -Dm755 afssh "$out/bin/afssh"
            install -Dm755 ssh-askpass-noinput "$out/bin/ssh-askpass-noinput"

            install -Dm644 ssh-agent-filter.1 "$out/share/man/man1/ssh-agent-filter.1"
            install -Dm644 afssh.1 "$out/share/man/man1/afssh.1"
            install -Dm644 ssh-askpass-noinput.1 "$out/share/man/man1/ssh-askpass-noinput.1"
            install -Dm644 ssh-agent-filter.bash-completion \
              "$out/share/bash-completion/completions/ssh-agent-filter"

            runHook postInstall
          '';

          meta = {
            description = "Filtering proxy for ssh-agent meant to be forwarded to untrusted servers";
            homepage = "https://git.tiwe.de/ssh-agent-filter.git";
            license = final.lib.licenses.gpl3Plus;
            mainProgram = "ssh-agent-filter";
            platforms = final.lib.platforms.unix;
          };
        };

        way-secure = final.callPackage ./way-secure.nix { };
      })
    ];
  }
}:

let
  # App ID that the sandbox presents to the host's portals, as if it were a
  # Flatpak. The Secret portal has one key per app ID, and programs in the
  # sandbox use it to encrypt their keyring in .sandbox/home/.local/share/
  # keyrings. Changing the ID makes existing keyrings unreadable.
  appId = "bwrap.sandbox.${ baseNameOf ./. }";

  # Test derivations that `sandbox` builds through the Nix daemon to check that
  # the daemon's build sandbox is on (see the checks in the script). Their
  # names include a fresh random ID supplied at each wrapper start, so old
  # results are never reused. The builder needs store context to be visible
  # inside the build sandbox, hence builtins.storePath.
  sandboxCheck = pkgs.writeText "sandbox-check.nix" ''
    { bash, checkId }: derivation {
      name = "sandbox-check-" + checkId;
      system = builtins.currentSystem;
      builder = (builtins.storePath bash) + "/bin/bash";
      args = [ "-c" "if [ -e /nix/var/nix/daemon-socket ]; then echo not-sandboxed >&2; exit 1; fi; echo ok > $out" ];
    }
  '';
  noChrootCheck = pkgs.writeText "sandbox-nochroot-check.nix" ''
    { bash, checkId }: derivation {
      name = "sandbox-nochroot-check-" + checkId;
      system = builtins.currentSystem;
      builder = (builtins.storePath bash) + "/bin/bash";
      args = [ "-c" "echo ok > $out" ];
      __noChroot = true;
    }
  '';

  # Tools that are visible inside the sandbox (its PATH contains only these
  # and the sandbox's own Nix profile, see below). Anything else is set up
  # inside the sandbox, with nix-shell, home-manager, etc.
  sandboxTools = with pkgs; [
    nix
    bash
    coreutils
  ];

  # One directory with links to all of their outputs, so that PATH has a single
  # entry instead of one per package. Man pages are often in a separate output,
  # hence extraOutputsToInstall.
  sandboxEnv = pkgs.buildEnv {
    name = "sandbox-tools";
    paths = sandboxTools;
    extraOutputsToInstall = [ "man" ];
  };

  # Profile directories of the sandbox's own Nix profile (in .sandbox/home).
  # Written as shell code, expanded by the `sandbox` script.
  sandboxProfileBins = "$HOME/.local/state/nix/profiles/profile/bin:$HOME/.nix-profile/bin";

  # Environment variables passed through from the host if they are set.
  passthroughVars = [
    "TERM"
    "COLORTERM"
    "LANG"
    "LC_ALL"
    "LOCALE_ARCHIVE"
    "http_proxy"
    "https_proxy"
    "HTTP_PROXY"
    "HTTPS_PROXY"
    "NO_PROXY"
  ];

  sandbox = pkgs.writeShellApplication {
    name = "sandbox";
    text = ''
      # Usage: sandbox                       detached Alacritty shell
      #        sandbox CMD ARGS              launch CMD detached
      #        sandbox --foreground [CMD...] run in the current terminal
      #        sandbox --foreground          foreground Alacritty shell
      #
      # Everything the sandbox can write lives in ./.sandbox, which has mode
      # 000 on the host so that it cannot be entered by accident:
      #   .sandbox/projects  bound writable at the project directory itself
      #                      (the directory of this shell.nix); one directory
      #                      per project, no listing needed
      #   .sandbox/home      bound writable as $HOME. Every program keeps its
      #                      configuration, caches and state there, and none
      #                      of the host's real home directory is visible.
      # So inside the sandbox the project directory contains only what is in
      # .sandbox/projects; shell.nix, .envrc, ... are not visible.
      #
      # To inspect the contents on the host, run `chmod 700 .sandbox`, do the
      # work, and start `sandbox` again: it locks the directory again.
      #
      # SSH keys: the sandbox can use keys selected by public-key files in
      # ~/.ssh/sandbox/ (usually symlinks to files in ~/.ssh), through the
      # host's own SSH agent ($SSH_AUTH_SOCK). The sandbox gets the socket of
      # an ssh-agent-filter in front of that agent: it can list and use those
      # keys and nothing else (no adding or removing keys, no other keys). The
      # selected keys must be loaded in the host's agent before `sandbox` is
      # started. Keys with a destination constraint (ssh-add -h) cannot be
      # used through the filter, but -t (lifetime) and -c (confirmation on every
      # use) work.
      #
      # GUI programs work through Wayland only (no X11: X11 clients can read
      # the keystrokes and screen of every other window and type into host
      # windows, which would defeat the sandbox). Display and GPU access are
      # added only when a Wayland socket exists on the host, so headless
      # sessions do not get them.

      detached=true
      if [ "''${1:-}" = --foreground ]; then
        detached=false
        shift
      fi
      if [ "''${1:-}" = -- ]; then
        shift
      fi

      if [ "$#" -eq 0 ]; then
        launch_command=(${pkgs.alacritty}/bin/alacritty)
      else
        launch_command=("$@")
      fi

      project_dir="${toString ./.}"
      sandbox_dir="$project_dir/.sandbox"
      # Use the session runtime directory when available. In headless
      # sessions, /tmp is already a private tmpfs inside the sandbox.
      runtime_dir="''${XDG_RUNTIME_DIR:-/tmp}"

      # Create what is needed (this needs the directory to be accessible for a
      # moment), then lock it so that it cannot be entered by accident. Only
      # one instance at a time may do this: otherwise one of them locks the
      # directory while another is still creating things in it. The lock is
      # on the project directory itself, so that no lock file is needed (a
      # file in .sandbox could not be opened while it is locked).
      (
        ${pkgs.util-linux}/bin/flock 9
        ${pkgs.coreutils}/bin/mkdir -p "$sandbox_dir"
        ${pkgs.coreutils}/bin/chmod 700 "$sandbox_dir"
        ${pkgs.coreutils}/bin/mkdir -p \
          "$sandbox_dir/projects" \
          "$sandbox_dir/home"
        ${pkgs.coreutils}/bin/chmod 000 "$sandbox_dir"
      ) 9<"$project_dir"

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
      # through the daemon. Their names include a fresh random ID, so a result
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
        # Make each check derivation unique, even for rapid restarts.
        check_id="$(${pkgs.coreutils}/bin/od -An -N16 -tx1 /dev/urandom | ${pkgs.coreutils}/bin/tr -d ' ')"
        # NIX_REMOTE=daemon makes sure that the builds really go through the
        # daemon
        nix_build=(
          ${pkgs.coreutils}/bin/env NIX_REMOTE=daemon
          ${pkgs.nix}/bin/nix-build --no-out-link
          --argstr bash ${pkgs.bash} --argstr checkId "$check_id"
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

      # Run a dedicated GPG agent on the host. Its homedir contains only
      # keys intended for this sandbox; the sandbox receives only the agent
      # socket, never the homedir itself. The ordinary host agent and its
      # sockets are not exposed.
      host_gnupghome_own="''${GNUPGHOME:-$HOME/.gnupg}"
      host_gnupghome_sandbox="$host_gnupghome_own/sandbox"
      ${pkgs.coreutils}/bin/mkdir -p "$host_gnupghome_sandbox"
      ${pkgs.coreutils}/bin/chmod 700 "$host_gnupghome_sandbox"
      # Reuse the host's GPG configuration for the dedicated keyring when no
      # dedicated configuration exists. Existing dedicated files (including
      # symlinks) always take precedence.
      for config in gpg.conf gpg-agent.conf; do
        if [ -f "$host_gnupghome_own/$config" ] &&
           [ ! -e "$host_gnupghome_sandbox/$config" ] &&
           [ ! -L "$host_gnupghome_sandbox/$config" ]; then
          ${pkgs.coreutils}/bin/ln -s "$host_gnupghome_own/$config" "$host_gnupghome_sandbox/$config"
        fi
      done
      # Pinentry runs on the host and uses the host's graphical session. Do
      # not tie the agent to the sandbox's terminal: the sandbox may take over
      # that terminal, and graphical pinentry does not need GPG_TTY.
      ${pkgs.gnupg}/bin/gpgconf --homedir "$host_gnupghome_sandbox" --launch gpg-agent
      gpg_agent_socket="$(${pkgs.gnupg}/bin/gpgconf --homedir "$host_gnupghome_sandbox" --list-dirs agent-extra-socket)"
      if [ ! -S "$gpg_agent_socket" ]; then
        echo "sandbox: dedicated GPG agent socket was not created: $gpg_agent_socket" >&2
        exit 1
      fi
      args=(
        --clearenv
        --setenv HOME "$HOME"
        --setenv GNUPGHOME "$HOME/.gnupg"
        --setenv USER "''${USER:-user}"
        --setenv XDG_DATA_DIRS "$HOME/.nix-profile/share/"
        --setenv XDG_CONFIG_HOME "''${XDG_CONFIG_HOME:-$HOME/.config}"
        --setenv XDG_DATA_HOME "''${XDG_DATA_HOME:-$HOME/.local/share}"
        --setenv XDG_CACHE_HOME "''${XDG_CACHE_HOME:-$HOME/.cache}"
        --setenv TZDIR "''${TZDIR:-/etc/zoneinfo}"
        # The pinned tools come first. The two profile directories are the
        # sandbox's own (in .sandbox/home): where `nix profile install` and
        # `nix-env -i` run inside the sandbox put programs. The host's profiles
        # are not added.
        --setenv PATH "${sandboxEnv}/bin:${sandboxProfileBins}"
        # Curses programs (less, Emacs in a terminal, ...) need the terminfo
        # database, which lives in the Nix store instead of the sandbox's /etc
        # or /usr/share.
        --setenv TERMINFO_DIRS "${pkgs.ncurses}/share/terminfo"
        --setenv PS1 '\[\e[33m\](sandbox) \w > \[\e[0m\]'
        # keep the prompt above inside nix-shell too
        --setenv NIX_SHELL_PRESERVE_PROMPT 1
        --setenv SSL_CERT_FILE "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt"
        --setenv NIX_SSL_CERT_FILE "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt"

        --unshare-all
        --share-net
        --die-with-parent

        # Minimal filesystem
        --proc /proc
        --dev /dev
        --tmpfs /tmp
        --ro-bind /nix /nix
        # The writable home directory. .sandbox/home is bound here, so all
        # programs keep their configuration, caches and state in it. The mount
        # points that bwrap creates below $HOME (such as the project directory,
        # if it is inside $HOME) appear in .sandbox/home as empty directories.
        --bind "$sandbox_dir/home" "$HOME"
        # The theme file that the host updates, so that Emacs in the sandbox
        # follows the host's theme (read-only; must come after the bind of
        # $HOME)
        --ro-bind-try "$HOME/.emacs.d/themes/noctalia-theme.el" "$HOME/.emacs.d/themes/noctalia-theme.el"
        --ro-bind-try "$HOME/.config/zed/themes/noctalia.json" "$HOME/.config/zed/themes/noctalia.json"

        # Workaround: opencode extracts a helper program (opencode-pty) at
        # runtime. It is dynamically linked and asks for the conventional loader
        # path, which does not exist on NixOS, so point it at the Nix glibc
        # loader.
        --dir /lib64
        --symlink ${pkgs.glibc}/lib64/ld-linux-x86-64.so.2 /lib64/ld-linux-x86-64.so.2

        # Basic /bin/sh and /usr/bin/env for scripts
        --dir /bin
        --dir /usr/bin
        --symlink ${pkgs.bash}/bin/sh /bin/sh
        --symlink ${pkgs.coreutils}/bin/env /usr/bin/env

        # Name resolution, users, TLS, fonts and localtime
        --ro-bind-try /etc/resolv.conf /etc/resolv.conf
        --ro-bind-try /etc/hosts /etc/hosts
        --ro-bind-try /etc/nsswitch.conf /etc/nsswitch.conf
        --ro-bind-try /etc/passwd /etc/passwd
        --ro-bind-try /etc/group /etc/group
        --ro-bind-try /etc/ssl /etc/ssl
        --ro-bind-try /etc/static/ssl /etc/static/ssl
        --ro-bind-try /etc/fonts /etc/fonts
        --ro-bind-try /etc/localtime /etc/localtime
        --ro-bind-try /etc/zoneinfo /etc/zoneinfo
        --ro-bind-try /etc/static/zoneinfo /etc/static/zoneinfo

        # Nixpkgs
        # home-manager is looked up as <home-manager/...>
        --setenv NIX_PATH "nixpkgs=${toString pkgs.path}:home-manager=${pkgs.home-manager.src}"
        --ro-bind "${toString pkgs.path}" "${toString pkgs.path}"
      )

      # Make the host shell path in /etc/passwd usable when it is executable.
      host_shell="''${SHELL:-}"
      if [[ "$host_shell" == /* && -f "$host_shell" && -x "$host_shell" ]]; then
        args+=(--ro-bind-try "$host_shell" "$host_shell")
      fi

      # Give every sandbox instance its own runtime directory. If XDG_RUNTIME_DIR
      # is /tmp (the headless fallback), /tmp is already a private tmpfs above.
      # Otherwise, replace the host runtime directory with a private tmpfs and
      # selectively bind the sockets that the sandbox is allowed to use.
      if [ "$runtime_dir" != /tmp ]; then
        args+=(--perms 0700 --tmpfs "$runtime_dir")
      fi
      # The dedicated host agent's standard socket is mounted at the
      # per-instance runtime path below. If this path doesn't match what the
      # gpg-agent inside the sandbox is using by default, you can create an
      # assuan redirect file at `~/.gnupg/S.gpg-agent`.
      args+=(
        --ro-bind "$gpg_agent_socket" "$runtime_dir/gnupg/S.gpg-agent"
      )

      # A new session stops the sandbox from injecting keystrokes into the host
      # terminal (TIOCSTI), but it also removes Ctrl-C and job control from an
      # interactive shell. Only use it when the kernel still allows TIOCSTI.
      tiocsti="$(${pkgs.coreutils}/bin/cat /proc/sys/dev/tty/legacy_tiocsti 2>/dev/null || echo 1)"
      if [ "$tiocsti" != 0 ]; then
        args+=(--new-session)
      fi

      # The only other writable location is the project directory, which is
      # replaced by .sandbox/projects. .sandbox itself is not visible inside
      # the sandbox. The sources are resolved by bwrap itself while it sets up
      # the sandbox, so the host-side mode 000 of .sandbox does not get in the
      # way. This must come after the bind of $HOME above, because the project
      # directory is usually inside it.
      args+=(
        --bind "$sandbox_dir/projects" "$project_dir"
        --chdir "$project_dir"
      )

      for v in ${pkgs.lib.concatStringsSep " " passthroughVars}; do
        if [ -n "''${!v:-}" ]; then
          args+=(--setenv "$v" "''${!v}")
        fi
      done

      # Stop helper processes and remove their directories when the sandbox
      # ends.
      ssh_proxy_pid=""
      ssh_proxy_dir=""
      proxy_pid=""
      proxy_dir=""
      wayland_secure_pid=""
      wayland_secure_dir=""
      instance_dir=""
      cleanup() {
        if [ -n "$wayland_secure_pid" ]; then
          kill "$wayland_secure_pid" 2>/dev/null || true
          wait "$wayland_secure_pid" 2>/dev/null || true
        fi
        if [ -n "$wayland_secure_dir" ]; then
          ${pkgs.coreutils}/bin/rm -rf "$wayland_secure_dir"
        fi
        if [ -n "$ssh_proxy_pid" ]; then
          kill "$ssh_proxy_pid" 2>/dev/null || true
        fi
        if [ -n "$ssh_proxy_dir" ]; then
          ${pkgs.coreutils}/bin/rm -rf "$ssh_proxy_dir"
        fi
        if [ -n "$proxy_pid" ]; then
          kill "$proxy_pid" 2>/dev/null || true
        fi
        if [ -n "$proxy_dir" ]; then
          ${pkgs.coreutils}/bin/rm -rf "$proxy_dir"
        fi
        if [ -n "$instance_dir" ]; then
          ${pkgs.coreutils}/bin/rm -rf "$instance_dir"
        fi
      }
      trap cleanup EXIT

      # SSH keys (see the usage notes at the top). Each public-key file in
      # ~/.ssh/sandbox/ adds its MD5 fingerprint to the filter's allowlist.
      # The filter reads the keys of the host's agent once, when it starts.
      host_ssh_dir="$HOME/.ssh/sandbox"
      declare -A ssh_fingerprints=()
      for keyfile in "$host_ssh_dir"/*; do
        [ -f "$keyfile" ] || continue
        first_line=""
        IFS= read -r first_line <"$keyfile" || true
        case "$first_line" in
          ssh-* | ecdsa-* | sk-*) ;;
          *) continue ;;
        esac
        key_info="$(${pkgs.openssh}/bin/ssh-keygen -E md5 -l -f "$keyfile" 2>/dev/null </dev/null)" || continue
        [ "$(${pkgs.coreutils}/bin/wc -l <<<"$key_info")" -eq 1 ] || continue
        read -r _ fingerprint _ <<<"$key_info"
        fingerprint="''${fingerprint#MD5:}"
        fingerprint="''${fingerprint//:/}"
        ssh_fingerprints["$fingerprint"]=1
      done

      if [ "''${#ssh_fingerprints[@]}" -gt 0 ]; then
        if [ -S "''${SSH_AUTH_SOCK:-}" ]; then
          ssh_filter_args=()
          for fingerprint in "''${!ssh_fingerprints[@]}"; do
            ssh_filter_args+=(--fingerprint "$fingerprint")
          done

          # The filter forks and prints shell code that sets SSH_AUTH_SOCK and
          # SSH_AGENT_PID, like ssh-agent. It creates its socket in the current
          # directory, with the permissions that the umask allows. It uses the
          # SSH_AUTH_SOCK of the host as the upstream agent.
          ssh_proxy_dir="$(${pkgs.coreutils}/bin/mktemp -d "$runtime_dir/sandbox-ssh.XXXXXX")"
          ssh_filter_out="$(
            cd "$ssh_proxy_dir"
            umask 077
            ${pkgs.ssh-agent-filter}/bin/ssh-agent-filter "''${ssh_filter_args[@]}"
          )"
          ssh_filter_sock_re="SSH_AUTH_SOCK='([^']+)'"
          ssh_filter_pid_re="SSH_AGENT_PID='([0-9]+)'"
          if [[ $ssh_filter_out =~ $ssh_filter_pid_re ]]; then
            ssh_proxy_pid="''${BASH_REMATCH[1]}"
          fi
          if [[ $ssh_filter_out =~ $ssh_filter_sock_re ]]; then
            ssh_filter_sock="''${BASH_REMATCH[1]}"
          fi
          if [ -z "$ssh_proxy_pid" ] || [ ! -S "''${ssh_filter_sock:-}" ]; then
            echo "sandbox: the SSH agent filter did not start properly: $ssh_filter_out" >&2
            exit 1
          fi
          args+=(
            --ro-bind "$ssh_filter_sock" "$runtime_dir/ssh-agent.sock"
            --setenv SSH_AUTH_SOCK "$runtime_dir/ssh-agent.sock"
          )
        else
          echo "sandbox: there are SSH keys in $host_ssh_dir but no SSH agent (SSH_AUTH_SOCK), so the" >&2
          echo "  sandbox has no SSH keys" >&2
        fi
      fi

      # GUI support (after --clearenv, so that the variables survive). Wayland
      # clients are handled separately by the compositor, so the sandbox only
      # gets its own windows. Never pass the host's ordinary Wayland socket in;
      # way-secure creates a per-run security-context socket instead.
      wayland_host_socket=""
      wayland_socket=""
      wayland_socket_target=""
      wayland_display="''${WAYLAND_DISPLAY:-}"
      if [ -n "''${XDG_RUNTIME_DIR:-}" ] && [ -n "$wayland_display" ]; then
        case "$wayland_display" in
          /*) wayland_host_socket="$wayland_display" ;;
          *) wayland_host_socket="$runtime_dir/$wayland_display" ;;
        esac
      fi

      if [ -n "$wayland_host_socket" ] && [ -S "$wayland_host_socket" ]; then
        wayland_secure_dir="$(${pkgs.coreutils}/bin/mktemp -d "$runtime_dir/sandbox-wayland.XXXXXX")"
        wayland_socket="$wayland_secure_dir/socket"
        wayland_display="sandbox-wayland.sock"
        wayland_socket_target="$runtime_dir/$wayland_display"
        wayland_ready_file="$wayland_secure_dir/ready"
        wayland_instance_id="''${wayland_secure_dir##*/}"

        ${pkgs.way-secure}/bin/way-secure \
          --socket-path "$wayland_socket" \
          --sandbox-engine org.freedesktop.bubblewrap \
          --app-id ${pkgs.lib.escapeShellArg appId} \
          --instance-id "$wayland_instance_id" \
          --ready-fd 3 3>"$wayland_ready_file" &
        wayland_secure_pid=$!

        for _ in $(${pkgs.coreutils}/bin/seq 1 50); do
          [ -s "$wayland_ready_file" ] && break
          if ! kill -0 "$wayland_secure_pid" 2>/dev/null; then
            break
          fi
          ${pkgs.coreutils}/bin/sleep 0.1
        done
        if [ ! -s "$wayland_ready_file" ]; then
          echo "sandbox: way-secure failed to create a Wayland security context; refusing to expose Wayland" >&2
          exit 1
        fi


        args+=(
          --ro-bind "$wayland_socket" "$wayland_socket_target"
          --setenv XDG_RUNTIME_DIR "$runtime_dir"
          --setenv WAYLAND_DISPLAY "$wayland_display"

          # GPU access (needed by Electron/WebKit and for fast rendering)
          --dev-bind-try /dev/dri /dev/dri
          --ro-bind-try /sys/dev/char /sys/dev/char
          --ro-bind-try /sys/devices /sys/devices
          --ro-bind-try /run/opengl-driver /run/opengl-driver

          # No dconf / accessibility D-Bus inside the sandbox
          --setenv GSETTINGS_BACKEND memory
          --setenv NO_AT_BRIDGE 1
          --setenv NIXOS_OZONE_WL 1
          # Electron picks Wayland when it sees this
          --setenv XDG_SESSION_TYPE wayland
        )

        # Let GUI programs read the light/dark preference ("system" theme) and
        # store credentials. The sandbox never sees the real session bus, which
        # would be an escape (it can start processes through the desktop).
        # Instead, xdg-dbus-proxy runs on the host and only forwards:
        #   - read access to the portal's Settings interface (Read, ReadOne,
        #     ReadAll and the SettingChanged signal). It also publishes values
        #     such as font names and the accent colour, so the sandbox can read
        #     those too.
        #   - Secret.RetrieveSecret, which returns the key for appId only, and
        #     the Request.Response signal that reports its result. The host's
        #     keyring (org.freedesktop.secrets) stays unreachable.
        #   - Properties.Get and GetAll, which clients use to check the
        #     portal's version.
        # Everything else is invisible to the client. The portal's other
        # interfaces (file chooser, screenshots, opening URLs, ...) stay
        # unreachable as long as no rule for them is added here.
        #
        # The portal learns the app ID from /.flatpak-info of the process that
        # connects to it, which is the proxy, so the proxy gets a small bwrap of
        # its own with that file. The sandbox gets the same file, which makes
        # programs use the Secret portal. The portal also reads the sandbox's
        # PID from .flatpak/<instance-id>/bwrapinfo.json (see --info-fd below).
        bus_addr="''${DBUS_SESSION_BUS_ADDRESS:-unix:path=$runtime_dir/bus}"
        proxy_dir="$(${pkgs.coreutils}/bin/mktemp -d "$runtime_dir/sandbox-bus.XXXXXX")"
        # one instance directory per run, so that several sandboxes can run at
        # the same time
        ${pkgs.coreutils}/bin/mkdir -p "$runtime_dir/.flatpak"
        instance_dir="$(${pkgs.coreutils}/bin/mktemp -d "$runtime_dir/.flatpak/sandbox.XXXXXX")"
        flatpak_info="$proxy_dir/flatpak-info"
        printf '[Application]\nname=%s\n\n[Instance]\ninstance-id=%s\n\n[Context]\nshared=network;\n' \
          ${pkgs.lib.escapeShellArg appId} "''${instance_dir##*/}" >"$flatpak_info"

        portal=org.freedesktop.portal.Desktop
        path=/org/freedesktop/portal/desktop
        proxy_bwrap_args=()
        # In detached mode this launcher exits immediately; the detached
        # supervisor owns cleanup instead. Keep parent-death handling for
        # foreground mode, where this wrapper stays alive until the command
        # exits.
        if [ "$detached" = false ]; then
          proxy_bwrap_args+=(--die-with-parent)
        fi
        ${pkgs.bubblewrap}/bin/bwrap "''${proxy_bwrap_args[@]}" \
          --ro-bind /nix /nix \
          --bind "$runtime_dir" "$runtime_dir" \
          --ro-bind "$flatpak_info" /.flatpak-info \
          -- ${pkgs.xdg-dbus-proxy}/bin/xdg-dbus-proxy "$bus_addr" "$proxy_dir/bus" --filter \
          --see="$portal" \
          --call="$portal=org.freedesktop.portal.Settings.Read@$path" \
          --call="$portal=org.freedesktop.portal.Settings.ReadOne@$path" \
          --call="$portal=org.freedesktop.portal.Settings.ReadAll@$path" \
          --call="$portal=org.freedesktop.portal.Secret.RetrieveSecret@$path" \
          --call="$portal=org.freedesktop.DBus.Properties.Get@$path" \
          --call="$portal=org.freedesktop.DBus.Properties.GetAll@$path" \
          --broadcast="$portal=org.freedesktop.portal.Settings.SettingChanged@$path" \
          --broadcast="$portal=org.freedesktop.portal.Request.Response@$path/request/*" \
          2>"$proxy_dir/log" &
        proxy_pid=$!
        for _ in $(${pkgs.coreutils}/bin/seq 1 50); do
          [ -S "$proxy_dir/bus" ] && break
          ${pkgs.coreutils}/bin/sleep 0.1
        done
        if [ -S "$proxy_dir/bus" ]; then
          exec {info_fd}>"$instance_dir/bwrapinfo.json"
          args+=(
            --ro-bind "$proxy_dir/bus" "$runtime_dir/bus"
            --setenv DBUS_SESSION_BUS_ADDRESS "unix:path=$runtime_dir/bus"
            --ro-bind "$flatpak_info" /.flatpak-info
            --info-fd "$info_fd"
          )
        else
          echo "sandbox: D-Bus proxy did not start, the system theme and secrets will not be available:" >&2
          ${pkgs.coreutils}/bin/cat "$proxy_dir/log" >&2
        fi
      fi

      if [ "$detached" = true ]; then
        # The detached sandbox needs the helper processes until it exits.
        # Transfer cleanup to a background supervisor before this wrapper exits.
        trap - EXIT
        (
          ${pkgs.util-linux}/bin/setsid ${pkgs.bubblewrap}/bin/bwrap "''${args[@]}" "''${launch_command[@]}" >/dev/null 2>&1 &
          wait "$!" || true
          cleanup
        ) >/dev/null 2>&1 &
        exit 0
      fi

      # Not `exec`: the wrapper has to stay alive to stop the D-Bus proxy
      # afterwards.
      ${pkgs.bubblewrap}/bin/bwrap "''${args[@]}" "''${launch_command[@]}"
    '';
  };
in
pkgs.mkShell {
  name = "sandbox";
  packages = [ sandbox ];
  shellHook = ''
    echo "Run 'sandbox' for a detached terminal or 'sandbox CMD' for a detached command."
    echo "Use 'sandbox --foreground CMD' to run in the current terminal."
  '';
}
