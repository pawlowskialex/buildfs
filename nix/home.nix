# home-manager module: mounts, toolchain integration and the FSKit module for this user.
{ self }:
{
  config,
  lib,
  pkgs,
  ...
}:

let
  common = import ./common.nix { inherit lib self; };
  cfg = config.services.buildfs;
  variables = common.environment cfg;
  setenv = common.setenvAgent variables;

  fskitInstall = pkgs.writeShellApplication {
    name = "buildfs-fskit-install";
    text = builtins.readFile ./fskit-install.sh;
  };
in
{
  options.services.buildfs = common.options pkgs // {
    fskit = {
      enable = lib.mkEnableOption ''
        the FSKit module: sign it with your developer identity and install it as
        ~/Applications/BuildFS.app. Enable the extension in System Settings once
        afterwards'';

      package = lib.mkOption {
        type = lib.types.package;
        default = self.packages.${pkgs.stdenv.hostPlatform.system}.fskit;
        defaultText = lib.literalExpression "buildfs.packages.\${system}.fskit";
        description = "The unsigned FSKit module.";
      };

      signingIdentity = lib.mkOption {
        type = lib.types.str;
        example = "Apple Development: Jane Doe (AB12CD34EF)";
        description = ''
          Code signing identity in the login keychain, as `codesign --sign` takes it:
          its name or SHA-1 hash. `security find-identity -v -p codesigning` lists them.
        '';
      };

      provisioningProfile = lib.mkOption {
        type = lib.types.path;
        description = ''
          Provisioning profile for `com.pawlowskialex.buildfs.fsmodule` with the FSKit
          Module capability, from the identity's team. A development profile has to
          include this Mac.
        '';
      };
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = common.assertions cfg ++ [
      (lib.hm.assertions.assertPlatform "services.buildfs" pkgs lib.platforms.darwin)
    ];

    home.packages = [ cfg.package ];
    home.sessionVariables = variables;

    launchd.agents =
      lib.mapAttrs' (
        name: agent:
        lib.nameValuePair "buildfs-${name}" {
          enable = true;
          config = agent.serviceConfig // {
            ProgramArguments = agent.argv;
          };
        }
      ) (
        common.agents {
          inherit cfg;
          home = config.home.homeDirectory;
        }
      )
      // lib.optionalAttrs (setenv != { }) {
        buildfs-setenv = {
          enable = true;
          config = setenv;
        };
      };

    targets.darwin.defaults = common.xcodeDefaults cfg;

    # Before the mount agents start, so a new module is in place for them. Signing
    # needs the login keychain, which a Nix build can't use.
    home.activation.buildfsFskit = lib.mkIf cfg.fskit.enable (
      lib.hm.dag.entryBetween [ "setupLaunchAgents" ] [ "writeBoundary" ] ''
        run ${lib.getExe fskitInstall} \
          ${cfg.fskit.package}/Applications/BuildFS.app \
          ${lib.escapeShellArg cfg.fskit.signingIdentity} \
          ${lib.escapeShellArg "${cfg.fskit.provisioningProfile}"} \
          ${cfg.fskit.package}/share/buildfs/Extension.entitlements \
          || warnEcho "buildfs: the FSKit module wasn't installed; see above."
      ''
    );
  };
}
