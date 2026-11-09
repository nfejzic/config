{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.nfejzic.rex;

  # Ghostty's font files (ghostty/fonts/*) are the single source of truth for
  # each font's family and size. Rex can't read them, so pull out the two
  # values Rex has settings for. Everything else in those files
  # (font-synthetic-style, cell adjustments) has no Rex counterpart.
  ghosttyFontFiles = {
    berkeley-mono = ../ghostty/fonts/berkeley_mono;
    comic-code = ../ghostty/fonts/comic_code;
    fira-code = ../ghostty/fonts/fira_code;
    monolisa = ../ghostty/fonts/monolisa;
  };

  ghosttySetting =
    file: key:
    let
      matches = lib.filter (m: m != null) (
        map (builtins.match "${key} *= *(.*)") (lib.splitString "\n" (builtins.readFile file))
      );
    in
    if matches == [ ] then null else lib.head (lib.head matches);

  fontFile = ghosttyFontFiles.${cfg.font};
  fontSize = ghosttySetting fontFile "font-size";
in
{
  options.nfejzic.rex = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = pkgs.stdenv.isDarwin;
      description = "Whether to manage Rex's init.lua and app settings.";
    };

    font = lib.mkOption {
      type = lib.types.enum (lib.attrNames ghosttyFontFiles);
      default = config.nfejzic.ghostty.font;
      defaultText = lib.literalExpression "config.nfejzic.ghostty.font";
      description = ''
        Terminal font for Rex. Defaults to Ghostty's font, and takes the
        family and size from the same ghostty/fonts file.
      '';
    };

    extraConfig = lib.mkOption {
      type = lib.types.lines;
      default = "";
      description = ''
        Lua appended to rex/init.lua, for per-machine bindings. A later
        `rex.bind` of the same key replaces the one in init.lua.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    xdg.configFile."rex/init.lua" = {
      text = builtins.readFile ./init.lua + lib.optionalString (cfg.extraConfig != "") ''

        -- extraConfig from nfejzic.rex.extraConfig
        ${cfg.extraConfig}
      '';
      # The first init.lua was written by hand during the migration from
      # tmux; replace it rather than refusing to switch.
      force = true;
    };

    # Helper scripts that init.lua's actions run (the sessionizer picker).
    xdg.configFile."rex/bin/".source = ./bin;

    # Rex keeps its font in the app's own defaults, not in init.lua.
    # NOTE: Ghostty's `font-feature` list (nfejzic.ghostty.font-features) is
    # not carried over: Rex only has an on/off Ligatures setting.
    # NOTE: The theme isn't set here. Rex has no Rose Pine built in, and an
    # imported theme lives in Rex's own storage, so import it once by hand
    # (Settings > Themes > Import Theme).
    targets.darwin.defaults."com.superlogical.rex" = {
      "Workspace.terminalFontName" = ghosttySetting fontFile "font-family";
    }
    // lib.optionalAttrs (fontSize != null) {
      # fromJSON reads both `20` and `19.5`.
      "Workspace.terminalFontPointSize" = builtins.fromJSON fontSize;
    };
  };
}
