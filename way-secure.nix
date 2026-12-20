{ lib
, fetchFromSourcehut
, rustPlatform
}:

rustPlatform.buildRustPackage rec {
  pname = "way-secure";
  version = "0.2.1";

  src = fetchFromSourcehut {
    owner = "~whynothugo";
    repo = "way-secure";
    rev = "v${version}";
    hash = "sha256-fUK5y4U/g3nGnGSPwHykAok0VfddY4Sp/QItd3u5Ers=";
  };

  cargoHash = "sha256-QzPJPUQjwAtqJiCqQM8lmtdxQDOLTsZrIIpjkyKNDNI=";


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
