{
  description = "Nadir's nix-darwin system flake";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-26.05-darwin";
    nixpkgs-unstable.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    nix-darwin.url = "github:nix-darwin/nix-darwin/nix-darwin-26.05";
    nix-darwin.inputs.nixpkgs.follows = "nixpkgs";
    home-manager.url = "github:nix-community/home-manager/release-26.05";
    home-manager.inputs.nixpkgs.follows = "nixpkgs";

    blink-cmp.url = "github:saghen/blink.cmp";
    blink-lib.url = "github:saghen/blink.lib";

    wrappers.url = "github:BirdeeHub/nix-wrapper-modules";
    wrappers.inputs.nixpkgs.follows = "nixpkgs";

    fonts.url = "git+https://github.com/nfejzic/fonts";
    fonts.inputs.nixpkgs.follows = "nixpkgs";
  };

  outputs =
    inputs@{
      self,
      nix-darwin,
      home-manager,
      ...
    }:
    let
      # The reusable home-manager configuration. `home.nix` keeps all the
      # program imports and packages; it's a function of `inputs` so other
      # flakes can `imports = [ dotfiles.homeModules.default ]` and get a
      # self-contained module (blink, fonts, unstable plugins all baked in) —
      # no extraSpecialArgs, no overlays to wire on their end. Per-machine
      # differences (username, colorschemes) are set via the `nfejzic.*`
      # options defined in options.nix.
      homeModules.default = import ./home.nix inputs;
      darwinModules.fonts =
        { pkgs, ... }:
        let
          my-fonts = inputs.fonts.packages.${pkgs.stdenv.hostPlatform.system};
        in
        {
          fonts.packages = [
            my-fonts.berkeley-mono
            my-fonts.comic-code-dotted-zero
            my-fonts.fira-code
            pkgs.jetbrains-mono
          ];
        };

      user = "nfejzic";

      darwin-configuration =
        { pkgs, ... }:
        let
          fonts' = inputs.fonts.packages.${pkgs.stdenv.hostPlatform.system};
          unstable = import inputs.nixpkgs-unstable {
            system = pkgs.stdenv.hostPlatform.system;
            config.allowUnfree = true;
          };
        in
        {
          # prevent nix-darwin from managing nix, so determinate nix can do it instead
          nix.enable = false;

          environment.systemPackages = with pkgs; [
            vim
          ];

          fonts.packages = [
            fonts'.berkeley-mono
            fonts'.comic-code-dotted-zero
            fonts'.fira-code
          ];

          nix.settings.experimental-features = "nix-command flakes";
          nix.settings.git-credential-helper = "!/run/current-system/sw/bin/gh auth git-credential";

          programs.fish.enable = true;

          # NOTE(nfejzic): make sure we get the newest 1password available
          nixpkgs.overlays = [
            (final: prev: {
              _1password-gui = unstable._1password-gui;
              wezterm = unstable.wezterm;
            })
          ];

          # install 1password
          programs._1password.enable = true;
          programs._1password-gui = {
            enable = true;
            # Certain features, including CLI integration and system authentication support,
            # require enabling PolKit integration on some desktop environments (e.g. Plasma).
            # polkitPolicyOwners = [ "nfejzic" ];
          };

          users.knownUsers = [ user ];
          users.users.${user} = {
            uid = 501;
            home = "/Users/${user}";
            shell = pkgs.fish;
          };

          system.configurationRevision = self.rev or self.dirtyRev or null;
          system.stateVersion = 6;
          nixpkgs.hostPlatform = "aarch64-darwin";

          # Several packages this config uses are unfree (e.g. the private
          # fonts). The neovim module applies the blink.cmp overlay itself,
          # so there's no need to set nixpkgs.overlays here.
          nixpkgs.config.allowUnfree = true;

          security.pam.services.sudo_local.touchIdAuth = true;
        };
    in
    {
      inherit homeModules darwinModules;

      darwinConfigurations."aeration" = nix-darwin.lib.darwinSystem {
        modules = [
          darwin-configuration
          home-manager.darwinModules.home-manager
          darwinModules.fonts
          {
            home-manager.useGlobalPkgs = true;
            home-manager.users.${user} = homeModules.default;
          }
        ];
      };
    };
}
