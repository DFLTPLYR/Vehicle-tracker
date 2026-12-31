{
  description = "car-counter: YOLOX-Tiny vehicle detection backend + Flutter mobile app";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
  };

  outputs = { self, nixpkgs }:
    let
      system = "x86_64-linux";
      pkgs = import nixpkgs {
        inherit system;
        config = {
          android_sdk.accept_license = true;
          allowUnfree = true;
        };
      };
      lib = pkgs.lib;

      backend = pkgs.rustPlatform.buildRustPackage {
        pname = "car-counter";
        version = "0.1.0";
        src = ./.;
        cargoLock.lockFile = ./Cargo.lock;

        nativeBuildInputs = [ pkgs.makeWrapper ];
        buildInputs = [ pkgs.sqlite ];

        postInstall = ''
          wrapProgram $out/bin/car-counter \
            --set ORT_DYLIB_PATH ${pkgs.onnxruntime}/lib/libonnxruntime.so \
            --prefix PATH : ${lib.makeBinPath [ pkgs.ffmpeg ]}
        '';
      };

      androidSdk = (pkgs.androidenv.composeAndroidPackages {
        cmdLineToolsVersion = "24.0";
        toolsVersion = "26.1.1";
        platformToolsVersion = "37.0.3";
        buildToolsVersions = [ "36.0.0" ];
        platformVersions = [ "36" ];
        cmakeVersions = [ "4.1.2" ];
        includeNDK = false;
        includeEmulator = false;
        includeSystemImages = false;
      }).androidsdk;
      androidHome = "${androidSdk}/libexec/android-sdk";
    in {
      packages.${system} = {
        default = backend;
        car-counter = backend;
      };

      apps.${system}.default = {
        type = "app";
        program = "${backend}/bin/car-counter";
      };

      devShells.${system}.default = pkgs.mkShell {
        packages = with pkgs; [
          rustc
          cargo
          rustfmt
          clippy
          pkg-config
          ffmpeg
          onnxruntime
          sqlite
          just
          flutter
          jdk17
          git
        ];
        shellHook = ''
          export ORT_DYLIB_PATH=${pkgs.onnxruntime}/lib/libonnxruntime.so
          export ANDROID_HOME="${androidHome}"
          export ANDROID_SDK_ROOT="${androidHome}"
          export JAVA_HOME="${pkgs.jdk17.home}"
          export PATH="${androidHome}/bin:${lib.makeBinPath [ pkgs.jdk17 ]}:$PATH"
          echo "car-counter dev shell (backend + mobile)"
          echo "  just build-backend   build target/release/car-counter"
          echo "  just build-mobile    build vehicle-tracker-android.apk"
          echo "  just run             run the backend server"
          echo "  just run-mobile      run the Flutter app on a device"
        '';
      };
    };
}
