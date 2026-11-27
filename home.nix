# The home-manager configuration. This is the substantive config: it imports
# every per-program module and sets the packages/identity. It is a function of
# the flake `inputs` (applied in flake.nix as `import ./home.nix inputs`) so it
# stays self-contained when reused from another flake — consumers don't have to
# reconstruct `extraSpecialArgs`. Sub-modules that need `inputs` (neovim) are
# imported with it applied; the rest are plain modules.
inputs:
{
  pkgs,
  lib,
  config,
  ...
}:
let
  onePassPath =
    if pkgs.stdenv.isDarwin then
      "${config.home.homeDirectory}/Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock"
    else
      "${config.home.homeDirectory}/.1password/agent.sock";

  op-ssh-sign =
    if pkgs.stdenv.isDarwin then
      "${pkgs._1password-gui}/Applications/1Password.app/Contents/MacOS/op-ssh-sign"
    else
      "${lib.getExe' pkgs._1password-gui "op-ssh-sign"}";

  # WezTerm releases rarely, and stable nixpkgs lags months behind its main
  # branch, so it comes from unstable. This is done here rather than with an
  # overlay in flake.nix, so that flakes reusing this module get it too.
  pkgsUnstable = import inputs.nixpkgs-unstable {
    inherit (pkgs.stdenv.hostPlatform) system;
  };

  # macOS 26 and later only give apps built against SDK 26 or newer the
  # current window chrome (larger traffic-light buttons, taller titlebar).
  # nixpkgs builds against SDK 14.4 by default, so WezTerm got the old, smaller
  # buttons. Adding a newer SDK to buildInputs replaces the default one.
  #
  # The trade-off: this build isn't in the binary cache, so WezTerm compiles
  # locally after every nixpkgs-unstable update. SDK 26 rather than 27, since
  # that is what Ghostty is built with and is all the new chrome needs.
  wezterm =
    if pkgs.stdenv.isDarwin then
      pkgsUnstable.wezterm.overrideAttrs (old: {
        buildInputs = old.buildInputs ++ [ pkgsUnstable.apple-sdk_26 ];
      })
    else
      pkgsUnstable.wezterm;
in
{
  imports = [
    # The neovim module is a function of `inputs`, so it's wrapped in a module
    # with a stable `key`. That lets a reusing flake replace it with
    # `disabledModules = [ "nfejzic/neovim" ]` (path-imported modules below
    # can already be disabled by their path).
    {
      key = "nfejzic/neovim";
      imports = [ (import ./nvim/init.nix inputs) ];
    }
    ./alacritty/init.nix
    ./bat/init.nix
    ./fish/init.nix
    ./ghostty/init.nix
    ./options.nix
    ./rex/init.nix
    ./starship/init.nix
    ./task/init.nix
    ./tmux/init.nix
  ];

  nfejzic.ghostty.font = "comic-code";
  nfejzic.ghostty.font-features = [
    "zero"
    "liga"
    "calt"
    "dlig"
  ];

  home = {
    username = config.nfejzic.username;
    homeDirectory = lib.mkDefault "/Users/${config.nfejzic.username}";
    stateVersion = lib.mkDefault "26.05";

    sessionPath = [
      "${config.home.homeDirectory}/.local/bin"
      "${config.home.homeDirectory}/.cargo/bin"
    ];

    packages =
      let
        allPackages = with pkgs; [
          bat
          cargo-insta
          cargo-machete
          cargo-nextest
          delta
          eza
          fd
          ffmpeg
          fzf
          gh
          graphviz
          jq
          just
          nixfmt
          rectangle
          ripgrep
          rustup
          tlrc
          tokei
          yq
          zellij
          zoxide

          crush

          # very useful git tools
          mergiraf
          difftastic
          diffsitter

          wezterm
        ];
      in
      builtins.filter (p: !(builtins.elem (lib.getName p) config.nfejzic.excludePackages)) allPackages;

    sessionVariables = {
      SSH_AUTH_SOCK = onePassPath;
    };
  };

  manual.manpages.enable = false;
  programs.man.generateCaches = false;

  programs.git = {
    enable = true;
    # NOTE: everything here merges with the git config of any flake reusing this
    # module, so consumers only add what differs (identity, extra ignores, ...).

    # The global ignore list is fed through `ignores` (a list option, so
    # consumers can append to it) rather than `core.excludesFile`. Setting
    # `core.excludesFile` would make git skip `~/.config/git/ignore`, silently
    # dropping every consumer's `programs.git.ignores` entries.
    ignores = lib.filter (line: line != "" && !lib.hasPrefix "#" line) (
      lib.splitString "\n" (builtins.readFile ./git/ignore)
    );

    settings = {
      # Signing goes through 1Password's SSH agent.
      gpg = {
        format = "ssh";
        # Nested (not a quoted `"gpg \"ssh\""` key) so it merges with, and can be
        # overridden by, a consumer's `gpg.ssh.program`.
        ssh.program = op-ssh-sign;
      };

      commit = {
        gpgsign = true;
      };

      user = {
        signingKey = "~/.ssh/id_ed25519.pub";
      };

      core.pager = "delta";
      interactive.diffFilter = "delta --color-only";
      delta.navigate = true;

      # NOTE: see https://mergiraf.org/usage.html#usage
      merge = {
        conflictStyle = "diff3";
        mergiraf = {
          name = "mergiraf";
          driver = "mergiraf merge --git %O %A %B -s %S -x %X -y %Y -p %P -l %L";
        };
      };

      push.default = "current";

      push.autoSetupRemote = true;
      rerere = {
        enabled = true;
        autoUpdate = true;
      };
    };

    attributes = [ "* merge=mergiraf" ];
  };

  # NOTE: install fonts
  fonts.fontconfig.enable = true;
}
