# The FSKit module, BuildFS.app, unsigned. FSKit's entitlement needs a signature
# from an Apple developer team, which a Nix build can't make; the home-manager
# module signs and registers it (services.buildfs.fskit).
{
  lib,
  rustPlatform,
  swiftPackages,
  swift,
  apple-sdk_27,
  darwinMinVersionHook,
  libiconv,
  python3,
}:

let
  root = ../.;
  version = (lib.importTOML ../crates/buildfs/Cargo.toml).package.version;
  minVersion = darwinMinVersionHook "27.0";

  ffi = rustPlatform.buildRustPackage {
    pname = "buildfs-ffi";
    inherit version;

    src = lib.fileset.toSource {
      inherit root;
      fileset = lib.fileset.unions [
        ../Cargo.toml
        ../Cargo.lock
        ../crates
        ../vendor
      ];
    };

    cargoLock = {
      lockFile = ../Cargo.lock;
      outputHashes."nfs-rs-0.2.0" = "sha256-bSzAIJTYl6V8ZoOWFiIsdPXsC3mjd3y2Dz7pUZXglZw=";
    };
    cargoBuildFlags = [
      "-p"
      "buildfs-ffi"
    ];
    doCheck = false;

    # The extension is sandboxed and can't load libraries from /nix/store, so zstd
    # is compiled into the static library instead of linked from nixpkgs.
    preBuild = ''
      unset ZSTD_SYS_USE_PKG_CONFIG
    '';
    buildInputs = [
      apple-sdk_27
      minVersion
    ];

    installPhase = ''
      runHook preInstall
      install -Dm644 target/*/release/libbuildfs_ffi.a $out/lib/libbuildfs_ffi.a
      runHook postInstall
    '';
  };
in
swiftPackages.stdenv.mkDerivation {
  pname = "buildfs-fskit";
  inherit version;

  src = lib.fileset.toSource {
    inherit root;
    fileset = lib.fileset.unions [
      ../fskit/App
      ../fskit/Config
      ../fskit/Extension
    ];
  };

  nativeBuildInputs = [
    swift
    python3
  ];
  buildInputs = [
    apple-sdk_27
    minVersion
  ];

  buildPhase = ''
    runHook preBuild

    swiftc -parse-as-library -O -whole-module-optimization -swift-version 5 \
      -target arm64-apple-macos27.0 -module-name BuildFSExtension -application-extension \
      -import-objc-header fskit/Extension/BuildFSExtension-Bridging-Header.h \
      fskit/Extension/BuildFSExtension.swift \
      -L ${ffi}/lib -lbuildfs_ffi -liconv \
      -Xlinker -e -Xlinker _NSExtensionMain -Xlinker -application_extension \
      -o BuildFSExtension
    # The sandboxed extension can't load nixpkgs' libiconv; the system's is the
    # same library and version.
    install_name_tool -change ${libiconv}/lib/libiconv.2.dylib /usr/lib/libiconv.2.dylib BuildFSExtension

    swiftc -parse-as-library -O -swift-version 5 -target arm64-apple-macos27.0 \
      -module-name BuildFS fskit/App/BuildFSApp.swift -o BuildFS

    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall

    app=$out/Applications/BuildFS.app
    appex=$app/Contents/Extensions/BuildFSExtension.appex
    install -Dm755 BuildFS $app/Contents/MacOS/BuildFS
    install -Dm755 BuildFSExtension $appex/Contents/MacOS/BuildFSExtension
    printf 'APPL????' > $app/Contents/PkgInfo

    python3 - fskit/Config/Extension-Info.plist $app $appex <<'EOF'
    import plistlib, sys

    extension_plist, app, appex = sys.argv[1:]
    common = {
        "CFBundleDevelopmentRegion": "en",
        "CFBundleInfoDictionaryVersion": "6.0",
        "CFBundleShortVersionString": "${version}",
        "CFBundleVersion": "${version}",
        "CFBundleSupportedPlatforms": ["MacOSX"],
        "LSMinimumSystemVersion": "27.0",
    }
    with open(extension_plist, "rb") as f:
        extension = plistlib.load(f)
    plists = {
        app: common | {
            "CFBundleExecutable": "BuildFS",
            "CFBundleIdentifier": "com.pawlowskialex.buildfs",
            "CFBundleName": "BuildFS",
            "CFBundlePackageType": "APPL",
            "LSUIElement": True,
        },
        appex: extension | common | {
            "CFBundleDisplayName": "buildfs",
            "CFBundleExecutable": "BuildFSExtension",
            "CFBundleIdentifier": "com.pawlowskialex.buildfs.fsmodule",
            "CFBundleName": "BuildFSExtension",
            "CFBundlePackageType": "XPC!",
        },
    }
    for bundle, plist in plists.items():
        with open(f"{bundle}/Contents/Info.plist", "wb") as f:
            plistlib.dump(plist, f)
    EOF

    install -Dm644 fskit/Config/Extension.entitlements $out/share/buildfs/Extension.entitlements

    runHook postInstall
  '';

  passthru = { inherit ffi; };

  meta = {
    description = "FSKit module for buildfs, unsigned";
    homepage = "https://github.com/pawlowskialex/buildfs";
    license = lib.licenses.mit;
    platforms = [ "aarch64-darwin" ];
  };
}
