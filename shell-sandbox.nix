{ pkgs ? import <nixpkgs> { } }:

# An example environment to use inside the sandbox: copy it into
# .sandbox/home or .sandbox/projects and run `nix-shell shell-sandbox.nix` (or
# `nix-shell shell-sandbox.nix --run emacs`) there. Everything that only needs
# to be installed belongs in a file like this; things that need the host (the
# Nix daemon, D-Bus, the Wayland socket, GPU devices) are set up by `sandbox`
# in shell.nix, which knows nothing about this file.
#
# It evaluates the nixpkgs from NIX_PATH, which `sandbox` points at the host's
# nixpkgs. The sandbox does not see your host's nixpkgs configuration, so
# unfree packages must be allowed here explicitly:
#   pkgs ? import <nixpkgs> { config.allowUnfree = true; }
# Note that the agent can modify the copy in the sandbox.

let
  # Tools that are visible inside the sandbox.
  tools = with pkgs; [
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
    opencode
    opencode-desktop
    # emacs-pgtk is the Wayland-native Emacs
    emacs-pgtk
    python3
    chromium
  ];

  # Fonts for GUI programs, so that the host's /etc/fonts is not needed.
  fontsConf = pkgs.makeFontsConf {
    fontDirectories = [
      pkgs.dejavu_fonts
      pkgs.liberation_ttf
      pkgs.nerd-fonts.jetbrains-mono
    ];
  };
in
pkgs.mkShellNoCC {
  name = "sandbox-env";

  packages = tools;

  # less and other curses programs need the terminfo database, which lives in
  # the Nix store instead of the sandbox's /etc or /usr/share.
  TERMINFO_DIRS = "${pkgs.ncurses}/share/terminfo";

  # Man pages live in share/man of the package or in its separate man output.
  MANPATH = pkgs.lib.makeSearchPath "share/man" (map (p: p.man or p) tools);

  FONTCONFIG_FILE = fontsConf;

  # gpg-agent looks for pinentry in its libexec directory, not in PATH, so
  # point it at the curses pinentry. The file is written only if it is missing
  # or still carries the marker on its first line; remove that line to keep
  # your own settings in ~/.gnupg/gpg-agent.conf.
  shellHook = ''
    conf="$HOME/.gnupg/gpg-agent.conf"
    marker="# managed by shell-sandbox.nix (remove this line to keep your own settings)"
    if [ ! -e "$conf" ] || [ "$(head -n 1 "$conf")" = "$marker" ]; then
      mkdir -p -m 700 "$HOME/.gnupg"
      printf '%s\npinentry-program ${pkgs.pinentry-curses}/bin/pinentry\n' "$marker" > "$conf"
    fi
    unset conf marker
  '';
}
