{
  lib,
  stdenv,
  fetchFromGitHub,
  fetchurl,
  autoPatchelfHook,
  addDriverRunpath,
  jq,
  nix-update-script,
  python3,
  coreutils,
  gnugrep,
  writeShellApplication,
}:

let
  engineTag = "v0.2.25";
  engineVersion = "0.1.73";
  inklingTag = "v0.2.25";
  inklingVersion = "0.1.73";
  q4LiteTag = "v0.2.28";
  q4LiteVersion = "0.1.75.1";

  python = python3.withPackages (
    ps: with ps; [
      jinja2
      numpy
      pillow
      psutil
      pyyaml
      regex
      requests
      rich
      textual
      tqdm
      truststore
      zstandard
    ]
  );

  wrapper = writeShellApplication {
    name = "strata";
    runtimeInputs = [
      coreutils
      gnugrep
    ];
    text = ''
      app=@app@
      export STRATA_INSTALL_DIR=''${STRATA_INSTALL_DIR:-''${XDG_DATA_HOME:-$HOME/.local/share}/strata/install}
      export STRATA_COMPONENTS_DIR="$app/components"
      export STRATA_UPDATE_FEED="$app/no-update-feed"
      export STRATA_CONTROL_INSTALL=1
      export PYTHONNOUSERSITE=1
      export LD_LIBRARY_PATH=${lib.escapeShellArg "${addDriverRunpath.driverLink}/lib"}''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}

      for config in "$STRATA_INSTALL_DIR"/strata-*.json; do
        [ -f "$config" ] || continue
        while IFS= read -r path; do
          [ -e "$path" ] || { rm -- "$config"; break; }
        done < <(grep -oE '/nix/store/[^/"]+' "$config" | sort -u)
      done

      exec ${python.interpreter} "$app/strata.py" "$@"
    '';
  };
in
stdenv.mkDerivation (finalAttrs: {
  pname = "strata";
  version = "0.2.29";

  src = fetchFromGitHub {
    owner = "Niko1221";
    repo = "Strata";
    tag = "v${finalAttrs.version}";
    hash = "sha256-R6x4TS2vj+8aZYD5hf2Jh5QJ5G9BGKelgNyRwxhM6f0=";
  };

  # `nix-update -F strata --custom-dep engine --custom-dep inkling --custom-dep q4Lite`.
  engine = fetchurl {
    url = "https://github.com/Niko1221/Strata/releases/download/${engineTag}/strata-engine-${engineVersion}-linux-x86_64-hip-rx9070.tar.gz";
    hash = "sha256-hFGSy5I0za7GVEnao3pIy1K1DvkoYuR6c/EWfYbZ4bg=";
  };
  inkling = fetchurl {
    url = "https://github.com/Niko1221/Strata/releases/download/${inklingTag}/strata-inkling-${inklingVersion}-linux-x86_64-hip-rx9070.tar.gz";
    hash = "sha256-Q2my0qXmaUHnB0Wp9HFIJS/ej853qv2CvK7B+wPCxEA=";
  };
  q4Lite = fetchurl {
    url = "https://github.com/Niko1221/Strata/releases/download/${q4LiteTag}/strata-q4-lite-${q4LiteVersion}-linux-x86_64-hip-rx9070.tar.gz";
    hash = "sha256-tKjlpGxZ/CoOcRBeZ86C5JweGM514CCVeV8fDjzoshQ=";
  };

  nativeBuildInputs = [
    autoPatchelfHook
    jq
  ];
  buildInputs = [ (lib.getLib stdenv.cc.cc) ];

  dontConfigure = true;
  dontBuild = true;
  dontAutoPatchelf = true;
  dontStrip = true;
  dontPatchELF = true;

  installPhase = ''
    runHook preInstall

    app=$out/share/strata
    mkdir -p $app/docs $app/third_party
    (
      cd terminal
      cp -r --parents strata.py strata_control strata_cli serve tools data setup.py \
        requirements.txt requirements-monitor.txt bench/prompts/standard-v1 ref/load.py $app/
    )
    cp docs/MANAGEMENT_PROTOCOL.md docs/TERMINAL_LAUNCH.md $app/docs/
    cp -r engine/third_party/strata-gguf-py $app/third_party/
    substituteInPlace $app/strata_cli/cli.py --replace-fail \
      'installer = Path(os.environ.get("STRATA_INSTALL_DIR") or ROOT) / "setup.py"' \
      'installer = ROOT / "setup.py"'
    sed -n 's/^[[:space:]]*project([^)]*VERSION[[:space:]]*\([0-9][0-9.]*\).*/\1/p' engine/CMakeLists.txt \
      | head -n 1 > $app/VERSION
    test -s $app/VERSION

    installEngine() {
      local dir=$1/$2-linux-x86_64-hip-rx9070
      mkdir -p "$dir"
      tar -xzf "$3" -C "$dir"
      autoPatchelf "$dir"
      (
        cd "$dir"
        jq -r '.files[].path' engine-component.json | while IFS= read -r file; do
          jq -n --arg path "$file" \
            --arg sha256 "$(sha256sum "$file" | cut -d ' ' -f 1)" \
            --argjson bytes "$(stat -c %s "$file")" \
            '{ $path, $sha256, $bytes }'
        done | jq --slurpfile files /dev/stdin '.files = $files | .signature = null' \
          engine-component.json > "$TMPDIR/engine-component.json"
      )
      mv "$TMPDIR/engine-component.json" "$dir/engine-component.json"
    }
    installEngine "$app/components/engine" ${engineVersion} ${finalAttrs.engine}
    installEngine "$app/components/shapes/inkling2/engine" ${inklingVersion} ${finalAttrs.inkling}
    installEngine "$app/components/shapes/q4_lite/engine" ${q4LiteVersion} ${finalAttrs.q4Lite}

    install -Dm755 ${lib.getExe wrapper} $out/bin/strata
    substituteInPlace $out/bin/strata --replace-fail '@app@' $app

    runHook postInstall
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    HOME=$TMPDIR ${python.interpreter} $out/share/strata/strata.py --version \
      | grep -F "strata ${finalAttrs.version} "
    runHook postInstallCheck
  '';

  passthru.updateScript = nix-update-script { };

  meta = {
    description = "Inference engine for large MoE models on consumer GPUs, experts offloaded to RAM and SSD";
    homepage = "https://github.com/Niko1221/Strata";
    license = [
      lib.licenses.mit
    ];
    platforms = [ "x86_64-linux" ];
    mainProgram = "strata";
    sourceProvenance = [
      lib.sourceTypes.fromSource
      lib.sourceTypes.binaryNativeCode
    ];
  };
})
