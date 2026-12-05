# xcross release archive, made runnable from the Nix store.
{
  lib,
  stdenv,
  makeWrapper,
  patchelf,
  autoPatchelfHook,
  fetchurl,
  version,
  sources,
  swiftToolchain,
  swiftCompiler,
  runtimePackages,
  licenses,
}:
stdenv.mkDerivation {
  pname = "xcross";
  inherit version;

  src = fetchurl (
    sources.${stdenv.hostPlatform.system}
      or (throw "xcross: no release archive for ${stdenv.hostPlatform.system}")
  );
  sourceRoot = ".";

  nativeBuildInputs = [
    autoPatchelfHook
    makeWrapper
    patchelf
  ];

  buildInputs = [ stdenv.cc.libc ];

  dontConfigure = true;
  dontBuild = true;
  dontStrip = true;
  dontAutoPatchelf = true;

  installPhase = ''
    runHook preInstall

    mkdir -p "$out/bin" "$out/libexec/xcross/bin" "$out/share/licenses/xcross"
    cp -r lib "$out/libexec/xcross/lib"
    if [ -d THIRD_PARTY_LICENSES ]; then
      cp -r THIRD_PARTY_LICENSES/. "$out/share/licenses/xcross/"
    fi
    ${lib.concatMapStringsSep "\n" (license: ''
      install -m 0644 ${license.file} "$out/share/licenses/xcross/${license.name}"
    '') licenses}

    interp="$(cat $NIX_CC/nix-support/dynamic-linker)"
    for executable in xcross xcrun; do
      install -m755 "bin/$executable" "$out/libexec/xcross/bin/$executable"
      patchelf \
        --set-interpreter "$interp" \
        --set-rpath '$ORIGIN/../lib' \
        "$out/libexec/xcross/bin/$executable"
    done

    runHook postInstall
  '';

  postFixup = ''
    autoPatchelf "$out/libexec/xcross/lib"

    for executable in xcross xcrun; do
      pathMode=--prefix
      if [ "$executable" = xcrun ]; then
        pathMode=--suffix
      fi
      makeWrapper "$out/libexec/xcross/bin/$executable" "$out/bin/$executable" \
        "$pathMode" PATH : ${lib.makeBinPath runtimePackages} \
        --set-default SWIFT_EXEC ${swiftCompiler} \
        --set-default SWIFT_EXEC_MANIFEST ${swiftCompiler} \
        --set-default CC ${swiftToolchain}/bin/clang \
        --set-default CXX ${swiftToolchain}/bin/clang++
    done
  '';

  passthru = {
    inherit swiftToolchain swiftCompiler runtimePackages;
  };

  meta = {
    description = "Build, run, and hot-reload Flutter and Compose iOS apps from Linux";
    homepage = "https://github.com/arxdeus/xcross";
    license = lib.licenses.mit;
    mainProgram = "xcross";
    platforms = builtins.attrNames sources;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
  };
}
