{
  description = "White Noise Linux development environment";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/d3b13ad75cc492690728f9307e443dec9ef9a20e";

  outputs =
    { nixpkgs, ... }:
    let
      pkgs = import nixpkgs { system = "x86_64-linux"; };
      tools = with pkgs; [
        odinRelease
        ols
        gdb
        llvm.lldb
        llvm.clang
        llvm.bintools
        llvm.llvm
        llvm.llvm.dev
        llvm.lld
        rustup
        cmake
        ninja
        gnumake
        patch
        perl
        pkg-config
        git
        cacert
        just
        curl
        jq
        python3
        coreutils
        findutils
        gnused
        gnugrep
        gnutar
        gzip
        bzip2
        unzip
        zip
        zstd
        inotify-tools
        which
        procps
        file
        xdg-utils
        zenity
        libnotify
        pulseaudio
        libcanberra-gtk3
        sound-theme-freedesktop
        gsettings-desktop-schemas
        gst_all_1.gst-plugins-base
        gst_all_1.gst-plugins-good
        gst_all_1.gst-plugins-bad
        gst_all_1.gst-libav
      ];
      commonProfile = ''
        export CARGO_TARGET_DIR="''${CARGO_TARGET_DIR:-$PWD/target/nix}"
        export PATH="${llvm.clang}/bin:${llvm.bintools}/bin:${pkgs.rustup}/bin:$PATH"
        export CC="${llvm.clang}/bin/clang"
        export CXX="${llvm.clang}/bin/clang++"
        export AR="${llvm.bintools}/bin/ar"
        export SSL_CERT_FILE=${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt
        export CARGO_HTTP_CAINFO="$SSL_CERT_FILE"
      '';
      graphicsProfile = ''
        # Use the NixOS driver profile when available. Elsewhere, use Mesa
        # built against the Nix libraries rather than the host distro's.
        if [ -d /run/opengl-driver/lib ]; then
          wn_driver_root=/run/opengl-driver
        else
          wn_driver_root=${pkgs.mesa}
        fi
        export LD_LIBRARY_PATH="$wn_driver_root/lib:${pkgs.libglvnd}/lib:${pkgs.vulkan-loader}/lib''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
        export LIBGL_DRIVERS_PATH="''${LIBGL_DRIVERS_PATH:-$wn_driver_root/lib/dri}"
        export GBM_BACKENDS_PATH="''${GBM_BACKENDS_PATH:-$wn_driver_root/lib/gbm}"
        export __EGL_VENDOR_LIBRARY_DIRS="''${__EGL_VENDOR_LIBRARY_DIRS:-$wn_driver_root/share/glvnd/egl_vendor.d}"
        export XDG_DATA_DIRS="$wn_driver_root/share:''${XDG_DATA_DIRS:-/usr/local/share:/usr/share}"
        unset wn_driver_root
      '';
      commonRunScript = pkgs.writeShellScript "development-shell" ''
        if [ "$#" -eq 0 ]; then
          # Like mkShell's `nix develop`: keep the user's interactive bash setup.
          exec ${pkgs.bashInteractive}/bin/bash --noprofile -i
        fi
        exec "$@"
      '';
      # The upstream release, not nixpkgs' source build: MDK's marmot-markdown
      # requires `odin version` to name commit 84bc3fc, which only the release
      # binary reports. It is statically linked and finds its root beside itself.
      odinRelease = pkgs.stdenvNoCC.mkDerivation {
        pname = "odin";
        version = "dev-2026-10";
        src = pkgs.fetchurl {
          url = "https://github.com/odin-lang/Odin/releases/download/dev-2026-10/odin-linux-amd64-dev-2026-10.tar.gz";
          hash = "sha256-w8iwlWIf0Mdff3PjoIKfG01FMkIl8guhHtjcTaMQqKs=";
        };
        dontFixup = true;
        installPhase = ''
          mkdir -p "$out/share/odin" "$out/bin"
          cp -R . "$out/share/odin"
          ln -s "$out/share/odin/odin" "$out/bin/odin"
        '';
      };
      # Odin's emitted linker recipe is replayed by scripts/build.sh using clang.
      llvm = pkgs.llvmPackages_21;
      libraries = with pkgs; [
        sdl3
        libarchive
        mpv-unwrapped
        ffmpeg
        poppler
        cairo
        glib
        curl
        openssl
        freetype
        libwebp
        fontconfig
        webkitgtk_4_1
        gtk3
        libsoup_3
        dbus
        wayland
        libxkbcommon
        libdecor
        libdrm
        libgbm
        libglvnd
        vulkan-loader
        alsa-lib
        libpulseaudio
        pipewire
        # Downloaded sherpa-onnx/ONNX Runtime binaries use libstdc++.so.6.
        stdenv.cc.cc.lib
      ];
      devShell = pkgs.mkShell {
        nativeBuildInputs = tools;
        buildInputs = libraries;
        shellHook = commonProfile + graphicsProfile;
      };
      environment = pkgs.buildFHSEnv {
        name = "whitenoise-linux";
        targetPkgs = _: tools ++ libraries;
        # FHS does not run stdenv setup hooks. Merge development outputs and their
        # referenced dependencies so transitive .pc files and headers are visible.
        extraOutputsToInstall = [ "dev" ];
        includeClosures = true;
        multiArch = false;
        runScript = commonRunScript;
        # Omarchy's user Compose file includes this host-owned data directory.
        extraBuildCommands = ''
          mkdir -p "$out/usr/share/omarchy"
        '';
        extraBwrapArgs = [
          "--ro-bind-try"
          "/usr/share/omarchy"
          "/usr/share/omarchy"
        ];
        profile = commonProfile + ''
          export LD_LIBRARY_PATH="/usr/lib''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
          export LIBRARY_PATH="/usr/lib''${LIBRARY_PATH:+:$LIBRARY_PATH}"
          export PKG_CONFIG_PATH="/usr/lib/pkgconfig:/usr/share/pkgconfig''${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
          export CMAKE_PREFIX_PATH="/usr''${CMAKE_PREFIX_PATH:+:$CMAKE_PREFIX_PATH}"
        '' + graphicsProfile;
      };
    in
    {
      packages.x86_64-linux.default = environment;
      devShells.x86_64-linux.default = devShell;
      apps.x86_64-linux.default = {
        type = "app";
        program = pkgs.lib.getExe environment;
        meta.description = "Enter the White Noise Linux development environment or run a command";
      };
      formatter.x86_64-linux = pkgs.nixfmt;
    };
}
