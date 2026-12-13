{
  description = "Nix configuration for smykla-skalski dotfiles";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";

    nix-darwin = {
      url = "github:LnL7/nix-darwin";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    af = {
      url = "github:smykla-skalski/af";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = inputs @ {
    self,
    nixpkgs,
    nix-darwin,
    home-manager,
    sops-nix,
    af,
    ...
  }: let
    system = "aarch64-darwin";
    hostname = "bartsmykla";
    # Username with special characters needs careful handling
    username = "bart.smykla@konghq.com";

    # libtmux 0.70.0 tests fail in the darwin nix sandbox: the build dir makes
    # socket paths longer than the 103 byte limit, /tmp resolves to
    # /private/tmp, and the hanging-binary tests find no child pids. Drop this
    # once nixpkgs disables them upstream.
    libtmuxOverlay = final: prev: {
      pythonPackagesExtensions =
        prev.pythonPackagesExtensions
        ++ [
          (pyFinal: pyPrev: {
            libtmux = pyPrev.libtmux.overridePythonAttrs (old: {
              disabledTests =
                (old.disabledTests or [])
                ++ [
                  "test_tmux_cmd_timeout_kills_and_reaps_hanging_binary"
                  "test_long_symlinked_tmpdir_is_measured_after_resolving"
                  "test_unusable_tmux_tmpdir_falls_back_to_tmp"
                  "test_server_context_manager_spares_the_default_socket"
                  "test_server_sessions_missing_socket_returns_empty"
                  "test_wedged_server_is_alive_returns_false_quietly"
                  "test_wedged_server_raises_command_timeout_instead_of_empty"
                ];
            });
          })
        ];
    };

    # Shared Home Manager module imports (DRY principle)
    homeModules = [
      sops-nix.homeManagerModules.sops

      # Disable home-manager manual generation to suppress the
      # 'options.json builtins.derivation without context' warning from
      # Determinate Nix. See: https://github.com/nix-community/home-manager/issues/7935
      {
        manual.manpages.enable = false;
        manual.html.enable = false;
        manual.json.enable = false;
      }

      # Disable man-cache generation (mandb index for `man -k` / apropos).
      # Building the cache requires running mandb locally, and with this
      # package set that adds a lot of activation time for very little value.
      # We do not rely on `man -k`, so keep cache generation disabled.
      {programs.man.generateCaches = false;}
      ./modules/home/bash.nix
      ./modules/home/claude.nix
      ./modules/home/cloudflared.nix
      ./modules/home/direnv.nix
      ./modules/home/fish.nix
      ./modules/home/git-signing.nix
      ./modules/home/ghostty.nix
      ./modules/home/go-cache.nix
      ./modules/home/go-test-guidance.nix
      ./modules/home/hammerspoon.nix
      ./modules/home/hermes.nix
      ./modules/home/hindsight.nix
      ./modules/home/k9s.nix
      ./modules/home/lnav.nix
      ./modules/home/mise.nix
      ./modules/home/mocks-server.nix
      ./modules/home/packages.nix
      ./modules/home/path.nix
      ./modules/home/shell-aliases.nix
      ./modules/home/shell-functions.nix
      ./modules/home/sops.nix
      ./modules/home/starship.nix
      ./modules/home/tmux.nix
      ./modules/home/tmuxp.nix
      ./modules/home/vim.nix
      ./modules/home/zsh.nix
    ];
  in {
    darwinConfigurations.${hostname} = nix-darwin.lib.darwinSystem {
      inherit system;
      modules = [
        # Host-specific configuration
        ./hosts/bartsmykla

        # Darwin system configuration
        ./modules/darwin

        # Set primary user (required for homebrew, system.defaults, etc.)
        {
          system.primaryUser = username;
          # Required by home-manager nix-darwin integration
          users.users.${username}.uid = 501;
        }

        {nixpkgs.overlays = [libtmuxOverlay];}

        # The user environment is the standalone homeConfigurations.home-bart
        # below, not a darwin module. Both built the same package set into two
        # profiles, /etc/profiles/per-user came first on PATH, and so whichever
        # had been rebuilt less recently is what a command actually resolved to.
      ];
    };

    # Known flake output (same package set previously exposed as an
    # unofficial attribute that made `nix flake check` warn).
    legacyPackages.${system} = self.darwinConfigurations.${hostname}.pkgs;

    # Standalone Home Manager entry so the CLI can be run without sudo.
    homeConfigurations = {
      # Short alias to avoid quoting the @ in commands: home-manager switch --flake ./nix#home-bart
      home-bart = let
        hmPkgs = import nixpkgs {
          system = "aarch64-darwin";
          config.allowUnfree = true;
          overlays = [libtmuxOverlay];
        };
        envUser = builtins.getEnv "USER";
        envHome = builtins.getEnv "HOME";
        userName =
          if envUser != ""
          then envUser
          else username;
        userHome =
          if envHome != ""
          then envHome
          else "/Users/${username}";
      in
        home-manager.lib.homeManagerConfiguration {
          pkgs = hmPkgs;
          modules =
            homeModules
            ++ [
              {
                home.username = userName;
                home.homeDirectory = userHome;
                home.stateVersion = "24.05";

                # Suppress "Last login" message
                home.file.".hushlogin".text = "";
                # nixpkgs' cargo setup hook now sets AWS_LC_SYS_USE_SYSTEM=1, so aws-lc-sys
                # needs a system aws-lc. Drop the override once af's flake adds aws-lc itself.
                home.packages = [
                  (af.packages.${system}.default.overrideAttrs (old: {
                    buildInputs = old.buildInputs ++ [hmPkgs.aws-lc];
                  }))
                ];
              }
            ];
        };
    };
  };
}
