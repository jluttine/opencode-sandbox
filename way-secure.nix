{ lib
, fetchFromSourcehut
, rustPlatform
}:

rustPlatform.buildRustPackage rec {
  pname = "way-secure";
  version = "0.2.0";

  src = fetchFromSourcehut {
    owner = "~whynothugo";
    repo = "way-secure";
    rev = "v${version}";
    hash = "sha256-ppbCl7NGa8nW6k4zRP3dubOr5LwCuECjbSExDstxQ5o=";
  };

  cargoHash = "sha256-AE+pqQaqQp9C55IL1NOAP7pSZ2Pkg46g1x5oup+IBHw=";

  patches = [ ./way-secure-ready.patch ];

  postInstall = ''
    install -Dm644 "$src/way-secure.1" "$out/share/man/man1/way-secure.1"
  '';

  meta = {
    description = "Create Wayland security contexts";
    homepage = "https://git.sr.ht/~whynothugo/way-secure";
    license = lib.licenses.isc;
    mainProgram = "way-secure";
    platforms = lib.platforms.linux;
  };
}
