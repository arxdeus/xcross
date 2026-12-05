# qh3 1.9.x, pinned.
#
# Upstream pymobiledevice3 requires `qh3>=1.0.0,<2`: qh3 2.0 removed
# `qh3.quic.packet_builder`, which pymobiledevice3 imports to clamp the QUIC
# datagram size to the iOS device MTU (pymobiledevice3/remote/tunnel_service.py).
#
# This is nixpkgs' qh3 derivation with the version/src/cargoDeps of the last
# 1.x release.  Keep the build inputs in sync with nixpkgs when bumping.
{
  lib,
  buildPythonPackage,
  cmake,
  cryptography,
  dnspython,
  fetchFromGitHub,
  pytest-asyncio,
  pytest-mock,
  pytestCheckHook,
  rustPlatform,
  aws-lc,
  pkg-config,
  stdenv,
}:

buildPythonPackage (finalAttrs: {
  pname = "qh3";
  version = "1.9.4";
  pyproject = true;

  src = fetchFromGitHub {
    owner = "jawah";
    repo = "qh3";
    tag = "v${finalAttrs.version}";
    hash = "sha256-Mu9wvwHHn5wZfE+TdMu/nr2B7+WbFhFHDoItDs6rRPM=";
  };

  cargoDeps = rustPlatform.fetchCargoVendor {
    inherit (finalAttrs) pname version src;
    hash = "sha256-bwdaM+DdXm5YpzVlyYdDqnR+QQ0dY199DYN2g33RvCs=";
  };

  nativeBuildInputs = [
    cmake
    pkg-config
    rustPlatform.bindgenHook
    rustPlatform.cargoSetupHook
    rustPlatform.maturinBuildHook
  ];

  buildInputs = [ aws-lc ];
  env.AWS_LC_SYS_USE_SYSTEM = "1";

  dontUseCmakeConfigure = true;

  env.NIX_CFLAGS_COMPILE = toString (
    lib.optionals stdenv.cc.isGNU [
      "-Wno-error=stringop-overflow"
    ]
  );

  pythonImportsCheck = [ "qh3" ];

  nativeCheckInputs = [
    cryptography
    dnspython
    pytest-asyncio
    pytest-mock
    pytestCheckHook
  ];

  __darwinAllowLocalNetworking = true;

  preCheck = ''
    # import from $out
    rm -r qh3
  '';

  disabledTests = lib.optionals stdenv.hostPlatform.isDarwin [
    # ConnectionError
    "test_connect_and_serve_ipv4"
    "test_ech_accepted"
    "test_grease_ech_no_rejection"
  ];

  meta = {
    changelog = "https://github.com/jawah/qh3/blob/${finalAttrs.src.tag}/CHANGELOG.rst";
    description = "Lightweight QUIC and HTTP/3 implementation in Python";
    homepage = "https://github.com/jawah/qh3";
    license = lib.licenses.bsd3;
    mainProgram = "qh3";
    maintainers = with lib.maintainers; [ dotlambda ];
  };
})
