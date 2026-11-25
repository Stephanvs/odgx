# The Linux toolchain of odgx, for Nix:  nix-shell odgx/tools/linux/shell.nix
#
# It gives what building and testing odgx on Linux needs, and nothing from the
# host system: clang and LLVM 22 to build Odin and to link, SDL3, Mesa for
# OpenGL (llvmpipe when there is no GPU), Xvfb for a virtual X11 server, and
# weston for a headless Wayland compositor. Odin itself is built from source by
# `build-odin.sh` in this folder, because the Odin in nixpkgs is older than the
# one odgx needs.
#
# On NixOS a program finds its OpenGL driver only through the library paths, so
# the shell points libglvnd at Mesa in the store rather than at the system's
# /run/opengl-driver.
#
# nixpkgs is pinned, so that every machine gets the same Mesa, SDL, and LLVM,
# and the OpenGL goldens come from one known llvmpipe. CONTRIBUTING.md says how
# to move the pin.
{ pkgs ? import (builtins.fetchTarball {
    # NixOS 26.05.20261122, which fiji's <nixpkgs> resolved to on 2026-11-25.
    url = "https://github.com/NixOS/nixpkgs/archive/0dc498bfe49baeb18b0f9891e800b53bb2603193.tar.gz";
    sha256 = "09m91kcd36jg2lvvrfy0qwk7frsjn84hfn497bax4rmcrfmj7zdk";
  }) { } }:

let
  llvm = pkgs.llvmPackages_22;
  runtime = [ pkgs.sdl3 pkgs.libGL pkgs.mesa pkgs.libx11 pkgs.libxkbcommon pkgs.wayland ];
in
(pkgs.mkShell.override { stdenv = llvm.stdenv; }) {
  packages = [
    llvm.llvm
    llvm.llvm.dev
    llvm.lld
    pkgs.git
    pkgs.gnumake
    pkgs.which
    pkgs.xvfb
    pkgs.setxkbmap
    pkgs.xkbcomp
    pkgs.weston
    pkgs.xdpyinfo
  ] ++ runtime;

  LLVM_CONFIG = "${llvm.llvm.dev}/bin/llvm-config";
  LD_LIBRARY_PATH = pkgs.lib.makeLibraryPath runtime;
  LIBGL_DRIVERS_PATH = "${pkgs.mesa}/lib/dri";
  __EGL_VENDOR_LIBRARY_FILENAMES = "${pkgs.mesa}/share/glvnd/egl_vendor.d/50_mesa.json";
  LIBGL_ALWAYS_SOFTWARE = "1";
  GALLIUM_DRIVER = "llvmpipe";

  # The Odin that build-odin.sh built, in ODGX_ODIN_DIR or ~/odin.
  shellHook = ''
    export PATH="''${ODGX_ODIN_DIR:-$HOME/odin}:$PATH"
  '';
}
