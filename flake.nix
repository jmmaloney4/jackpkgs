{
  description = "My personal NUR repository";

  inputs = {
    # nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    fenix = {
      url = "github:nix-community/fenix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    flake-iter = {
      url = "github:DeterminateSystems/flake-iter";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.fenix.follows = "fenix";
    };
    # Lean 4 toolchains and lake2nix. Its manifests supply BINARY toolchains;
    # without one, lean4-nix source-builds the compiler. See ADR-049.
    lean4-nix = {
      url = "github:lenianiva/lean4-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    flake-parts = {
      url = "github:hercules-ci/flake-parts";
      inputs.nixpkgs-lib.follows = "nixpkgs";
    };
    flake-root.url = "github:srid/flake-root";
    # Cheap inputs for the nixosModules.{agenix,determinate} glue (ADR-051
    # Decision 3 / OD-C). agenix's own lock is just nixpkgs + systems.
    # determinate-nix is the heavy one: its `nix` input (nix-src) carries its
    # own pinned nixpkgs/flake-parts/git-hooks tree, deliberately NOT followed,
    # because re-pointing it would move Determinate Nix off its binary cache.
    agenix = {
      url = "github:ryantm/agenix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    determinate-nix = {
      url = "github:DeterminateSystems/determinate";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    flake-compat = {
      url = "github:NixOS/flake-compat";
      flake = false;
    };
    gitignore = {
      url = "github:hercules-ci/gitignore.nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    just-flake = {
      url = "github:juspay/just-flake";
    };

    nix-unit = {
      url = "github:nix-community/nix-unit";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.treefmt-nix.follows = "treefmt";
    };
    nix2container = {
      url = "github:nlewo/nix2container";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    pre-commit-hooks = {
      url = "github:cachix/pre-commit-hooks.nix";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.flake-compat.follows = "flake-compat";
      # inputs.flake-utils.inputs.systems.follows = "systems";
    };
    pyproject-nix = {
      url = "github:pyproject-nix/pyproject.nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    pyproject-build-systems = {
      url = "github:pyproject-nix/build-system-pkgs";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.pyproject-nix.follows = "pyproject-nix";
      inputs.uv2nix.follows = "uv2nix";
    };
    systems.url = "github:nix-systems/default";
    treefmt = {
      url = "github:numtide/treefmt-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    uv2nix = {
      url = "github:pyproject-nix/uv2nix";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.pyproject-nix.follows = "pyproject-nix";
    };
    bun2nix = {
      url = "github:nix-community/bun2nix";
      # Without these, bun2nix brings its own nixpkgs (and flake-parts, systems,
      # treefmt-nix), and every consumer inherits that extra nixpkgs source tree
      # as jackpkgs/bun2nix/nixpkgs (jackpkgs#421).
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.flake-parts.follows = "flake-parts";
      inputs.systems.follows = "systems";
      inputs.treefmt-nix.follows = "treefmt";
    };
  };

  outputs = inputs @ {
    self,
    flake-parts,
    systems,
    ...
  }:
    flake-parts.lib.mkFlake {inherit inputs;} {
      systems = import systems;

      # Import our flake modules
      imports = [
        # expose flake-parts modules for consumers
        ./modules/flake-parts

        # dogfood our own flake-parts modules
        (import ./modules/flake-parts/all.nix {jackpkgsInputs = inputs;})
        inputs.nix-unit.modules.flake.default
      ];

      jackpkgs.pulumi.enable = false;

      # Dogfood: `nix flake check` runs `checks.openspec-validate` over ./openspec
      # (ADR-054), exactly as a consumer repo would.
      jackpkgs.openspec.enable = true;

      perSystem = {
        system,
        pkgs,
        lib,
        config,
        self',
        ...
      }: let
        jackLib = import ./lib {inherit pkgs;};
        nvfetcherSources = pkgs.callPackage ./_sources/generated.nix {};
        # Extend pkgs with bun2nix overlay so bun2nix builder functions are available
        pkgsWithBun2nix = pkgs.extend inputs.bun2nix.overlays.default;
        # gawkbot's Sustainable Use License is `free = false` in nixpkgs
        # (`lib.licenses.sustainableUse`). Keep the rest of this flake on the
        # default allowUnfree=false pkgs; only this narrow predicate is
        # needed so `packages.<system>.gawkbot` and `filterByPlatforms` can
        # evaluate. Overlay consumers still opt in via their own nixpkgs
        # config.
        pkgsAllowGawkbot = import inputs.nixpkgs {
          inherit system;
          config.allowUnfreePredicate = pkg: lib.getName pkg == "gawkbot";
        };
        # parked: see jackpkgs#427 (nautilus-trader 2.0 maturin/uv)
        # nautilusRustToolchain = inputs.fenix.packages.${system}.minimal.toolchain;
        # nautilusRustPlatform = pkgs.makeRustPlatform {
        #   cargo = nautilusRustToolchain;
        #   rustc = nautilusRustToolchain;
        # };
        # Make flake lib available for tests
        flakeLib = inputs.nixpkgs.lib.extend (
          final: prev: jackLib
        );
        allPackages = {
          csharpier = pkgs.callPackage ./pkgs/csharpier {};
          biome = pkgs.callPackage ./pkgs/biome {};
          codex-proxy = pkgs.callPackage ./pkgs/codex-proxy {
            inherit (nvfetcherSources.codex-proxy) src version;
          };
          codex-proxy-rs = pkgs.callPackage ./pkgs/codex-proxy-rs {
            inherit (nvfetcherSources.codex-proxy-rs) src version;
          };
          dbn-cli = pkgs.callPackage ./pkgs/dbn-cli {
            inherit (nvfetcherSources.dbn-cli) src version;
          };
          docfx = pkgs.callPackage ./pkgs/docfx {};
          gemini-proxy = pkgsWithBun2nix.callPackage ./pkgs/gemini-proxy {
            inherit (nvfetcherSources.gemini-proxy) src version;
          };
          gawkbot = pkgsAllowGawkbot.callPackage ./pkgs/gawkbot {
            inherit (nvfetcherSources."gawkbot-${system}") src version;
          };
          epub2tts = pkgs.callPackage ./pkgs/epub2tts {};
          imessage-bridge = pkgs.callPackage ./pkgs/imessage-bridge {};
          mcp-ynab = pkgs.callPackage ./pkgs/mcp-ynab {
            inherit (nvfetcherSources.mcp-ynab) src version;
          };
          # parked: see jackpkgs#427 (nautilus-trader 2.0 maturin/uv)
          # nautilus-trader = pkgs.callPackage ./pkgs/nautilus-trader {
          #   inherit (nvfetcherSources.nautilus-trader) src version cargoLock;
          #   cargo = nautilusRustToolchain;
          #   rustc = nautilusRustToolchain;
          #   rustPlatform = nautilusRustPlatform;
          #   # Keep the legacy override parameter for `.override { python312 = ...; }` callers.
          #   # The default value now comes from Python 3.14.
          #   python312 = pkgs.python314;
          # };
          openspec = pkgs.callPackage ./pkgs/openspec {
            inherit (nvfetcherSources.openspec) src version;
            # Explicit: `callPackage` resolves arguments against the *final* set, so the
            # implicit `openspec` argument is this very package (infinite recursion).
            openspec = pkgs.openspec;
          };
          # pnpm 12.x newer than nixpkgs' pnpm_12, pinned in pkgs/pnpm/12.json.
          pnpm_12_pinned = pkgs.callPackage ./pkgs/pnpm {};
          pirateface = pkgs.callPackage ./pkgs/pirateface {
            inherit (nvfetcherSources.pirateface) src version;
          };
          seedtool-cli = pkgs.callPackage ./pkgs/seedtool-cli {};
          # Re-export skopeo-nix2container from the nix2container flake so it is
          # built once and pushed to our binary cache, instead of every consumer
          # rebuilding it from `github:nlewo/nix2container#...`. The tagged
          # v1.0.0 release fetches a skopeo patch from a GitHub commit URL whose
          # fixed-output hash GitHub has since broken, so building it fresh fails;
          # our pinned input (HEAD) ships skopeo-1.22.2 without that patch.
          # Consumed by sector7's image-push scripts to read/push nix images.
          skopeo-nix2container = inputs.nix2container.packages.${system}.skopeo-nix2container;
          tauceti = pkgs.callPackage ./pkgs/tauceti {
            inherit (nvfetcherSources.tauceti) src date;
            inherit (allPackages) tauceti-review tauceti-progress tauceti-tools;
          };
          tauceti-progress = pkgs.callPackage ./pkgs/tauceti-progress {
            inherit (nvfetcherSources.tauceti-progress) src version;
            inherit (allPackages) tauceti-tools;
          };
          tauceti-review = pkgs.callPackage ./pkgs/tauceti-review {
            inherit (nvfetcherSources.tauceti-review) src version;
            inherit (allPackages) tauceti-tools;
          };
          tauceti-tools = pkgs.callPackage ./pkgs/tauceti-tools {
            inherit (nvfetcherSources.tauceti-tools) src version;
          };
          tod = pkgs.callPackage ./pkgs/tod {
            inherit (nvfetcherSources.tod) src version;
            nvCargoLock = nvfetcherSources.tod.cargoLock;
          };
          adr-conflict-check = pkgs.callPackage ./pkgs/adr-conflict-check {};
          author-gate = pkgs.callPackage ./pkgs/author-gate {};
          git-bot-identity = pkgs.callPackage ./pkgs/git-bot-identity {};
        };
        platformFilteredPackages = jackLib.filterByPlatforms system allPackages;
        # Shared with `packages.<system>` and per-package build checks (#472).
        flakePackages =
          lib.filterAttrs (
            _: v:
              lib.isDerivation v
              && !(v.meta.broken or false)
          )
          platformFilteredPackages;
        # Import test helpers that validate the flake-exposed API surface
        testHelpers = import ./tests/test-helpers.nix {lib = flakeLib;};
        # Import justfile validation tests (these return derivations directly)
        justfileValidationTests = import ./tests/justfile-validation.nix {
          inherit lib pkgs testHelpers;
        };
        # Import module pattern tests (test patterns used in actual module features)
        moduleJustfileTests = import ./tests/module-justfiles.nix {
          inherit lib pkgs testHelpers;
        };
        # Behavioral tests for the Node workspace runtime: these execute the
        # generated linking script instead of asserting on its text.
        nodejsRuntimeTests = import ./tests/nodejs-runtime.nix {
          inherit lib pkgs;
        };

        # Behavioral tests for the stale generated git hook cleanup that runs
        # before git-hooks.nix installs (jackpkgs#501).
        staleGitHookTests = import ./tests/stale-git-hooks.nix {
          inherit lib pkgs;
        };

        # End-to-end checks for jackpkgs.lean against a real Lean checkout
        # (tests/fixtures/lean/project). Deliberately NOT folded into
        # `fixtureTests` below: it is the only check in this flake that builds
        # a ~3.9 GiB Lean toolchain closure, and putting it in the aggregate
        # would make every unrelated justfile assertion drag Lean in.
        leanProjectTests = import ./tests/lean-project.nix {
          inherit inputs lib pkgs system;
        };

        # The capture + workspace-runtime helpers under test in the pnpm
        # fixture checks below (same import the modules consume as
        # jackpkgsLib, see modules/flake-parts/lib.nix).
        nodejsHelpers = import ./lib/nodejs-helpers.nix {inherit lib;};
        nodejsLibFull = import ./lib {inherit pkgs;};
        captureNodeModulesCli = nodejsLibFull.nodejs.mkCaptureNodeModulesCli;

        integrationFixturesRoot = ./tests/fixtures/integration;
        fixtureSimplePnpm = integrationFixturesRoot + "/simple-pnpm";
        fixtureWorkspaceBasic = integrationFixturesRoot + "/pnpm-workspace-basic";
        fixtureWorkspaceGlob = integrationFixturesRoot + "/pnpm-workspace-glob";
        fixtureTscCheck = integrationFixturesRoot + "/pnpm-tsc-check";
        fixtureVitestCheck = integrationFixturesRoot + "/pnpm-vitest-check";
        fixtureNonhoistedDep = integrationFixturesRoot + "/pnpm-workspace-nonhoisted-dep";

        # Run pnpm on nodejs-slim_latest instead of its default node runtime:
        # the nixpkgs build of nodejs_24 24.15.0 has broken worker_threads fd
        # tracking on aarch64-darwin — pnpm's install workers trigger
        # EXC_GUARD SIGKILL at worker exit, killing the deps FOD right after
        # `pnpm install` completes. nodejs 26 is unaffected.
        # Mirrors the workaround in modules/flake-parts/nodejs.nix (#301).
        # https://github.com/NixOS/nixpkgs/issues/525627
        safePnpm = pkgs.pnpm_11.override {
          nodejs-slim = pkgs.nodejs-slim_latest;
        };

        mkPnpmFixtureCheckWith = safePnpm: {
          name,
          src,
          depsHash,
          checkCommand,
          extraAttrs ? {},
          pnpmDepsArgs ? {},
        }: let
          cleanSrc = lib.cleanSourceWith {
            inherit src;
            filter = path: _type: builtins.baseNameOf path != "node_modules";
          };
        in
          pkgs.stdenv.mkDerivation ({
              pname = "integration-${name}";
              version = "1.0.0";
              src = cleanSrc;
              pnpmDeps = pkgs.fetchPnpmDeps (
                {
                  pname = "integration-${name}-deps";
                  version = "1.0.0";
                  src = cleanSrc;
                  hash = depsHash;
                  fetcherVersion = 4;
                  pnpm = safePnpm;
                }
                // ({
                    # On some fixtures, fetchPnpmDeps fixup's `find ... | xargs chmod`
                    # receives empty input and invokes chmod with no operands.
                    # Use GNU xargs `-r` in this derivation to no-op on empty input,
                    # without modifying fetched pnpm store contents.
                    preFixup = ''
                      xargs() {
                        command xargs -r "$@"
                      }
                      ${pnpmDepsArgs.preFixup or ""}
                    '';
                  }
                  // pnpmDepsArgs)
              );
              nativeBuildInputs = [
                pkgs.nodejs_24
                safePnpm
                pkgs.pnpmConfigHook
              ];
              dontBuild = true;
              installPhase = ''
                runHook preInstall
                ${checkCommand}
                mkdir -p "$out"
                runHook postInstall
              '';
            }
            // extraAttrs);

        # checks.ci-node-modules-link as a consumer gets it (see tests/ci-link-consumer-checks.nix).
        ciLinkConsumerChecks = import ./tests/ci-link-consumer-checks.nix {
          inherit inputs system fixtureNonhoistedDep;
        };

        # pnpm integration fixtures. Each is a full build (pnpm install + checkCommand),
        # aggregated into the single `fixture-tests` check below rather than exposed
        # individually.
        mkPnpmFixtureCheck = mkPnpmFixtureCheckWith safePnpm;

        # pnpm 12 (Rust build, nixpkgs generic-rust.nix). The fixtures pass
        # without the nodejs-slim_latest override the pnpm 11 default needs
        # (jackpkgs#301): pnpm 12 is a native binary, nodejs-slim is only a
        # passthru there.
        pnpm12 = pkgs.pnpm_12;
        # pnpm 12.x newer than nixpkgs' pnpm_12 (pkgs/pnpm/12.json).
        pnpm12Pinned = allPackages.pnpm_12_pinned;

        # Fixture -> fetchPnpmDeps FOD hash, per pnpm major. The hash is a
        # function of the pnpm that fetched the store, so each major needs its
        # own column (pnpm 12.9.0 values measured in a Kueue Job, jackpkgs#301).
        pnpmDepsHashes = {
          pnpm12 = {
            simple = "sha256-doujgPV0Ntr7oO6vvZp1NAThLY6UbCmlrjQm5hm8sFs=";
            workspace-basic = "sha256-HeRpWz8GHXBRQFC/UxgZq3dn5dUH7SmgEg1W2zwG+uE=";
            workspace-glob = "sha256-90OkzjIFr/JnjBBxdpM2sT185Yk+gWlLaxZ+eb64LDQ=";
            vitest = "sha256-yH7xEN76iS36dAxCIe/tEftpjMNqGU4Bg2PMoyOl/rw=";
          };
          # pnpm_12_pinned (pkgs/pnpm/12.json, currently 12.30.1).
          pnpm12Pinned = {
            simple = "sha256-n4e7Zxkp2N6iOT7+nIbZiOnuL8UBt1mt0sN/4oBu9O0=";
            workspace-basic = "sha256-UX0IW2dJLNs0KFYhuldB1ITAcBjYK7PVTfSPgZMn1YM=";
            workspace-glob = "sha256-boa51SV3yxlCPA4/iyRt9tdB879D27nLt6fFeHShArk=";
            vitest = "sha256-mDEMQg2eIUWXQMo2V0DDygxRPCo4DtrjdHLY9MtAi08=";
          };
          pnpm11 = {
            simple = "sha256-cnrJCL+ZkGR2kcjSzFdOwmUExhX2F/JDtLzG/NwAiH4=";
            workspace-basic = "sha256-B1iBXUev+REvZpPF2djpVc10Wvd4K5r/LdngvN8V29Q=";
            workspace-glob = "sha256-dIp6CNh1Kn4aqJWku1G/FUdn/u+epzhqlqwnAkB2uW0=";
            vitest = "sha256-ALh9yqJI0DhGsClMzl8oT7pL+IyU5EdLhDugqQL+S90=";
          };
        };

        # The pnpm fixture checks, parametrized over the pnpm package and its
        # hash column, so the same assertions run against pnpm 11 (the default,
        # `fixture-tests`) and pnpm 12 (`fixture-tests-pnpm12`, opt-in readiness).
        mkPnpmFixtureChecks = {
          pnpm,
          hashes,
        }: let
          safePnpm = pnpm;
          mkPnpmFixtureCheck = mkPnpmFixtureCheckWith pnpm;
        in {
          # jackpkgs#467: jackpkgs-node-install makes a real, writable install
          # offline from the pinned deps, clearing a store-link farm first. The
          # sandbox has no network, so a pass proves the offline path.
          pnpm-node-install-offline = mkPnpmFixtureCheck {
            name = "simple-pnpm";
            src = fixtureSimplePnpm;
            depsHash = hashes.simple;
            extraAttrs = {
              pname = "integration-node-install-offline";
              dontPnpmConfigure = true;
              nativeBuildInputs = [pkgs.nodejs_24 safePnpm pkgs.zstd pkgs.sqlite];
            };
            checkCommand = ''
              export HOME="$TMPDIR" XDG_CACHE_HOME="$TMPDIR/cache"
              mkdir -p node_modules
              ln -s /nix/store/00000000000000000000000000000000-node_modules/node_modules/.pnpm node_modules/.pnpm
              # A stale store link in a sub-package is removed; a developer's
              # own non-store node_modules link is kept.
              mkdir -p pkgs/stale pkgs/mine elsewhere
              ln -s /nix/store/00000000000000000000000000000000-node_modules/pkgs/stale/node_modules pkgs/stale/node_modules
              ln -s ../../elsewhere pkgs/mine/node_modules
              # Cache neighbors: an idle store is evicted, a recently used one
              # (possibly in use by another checkout) is kept.
              mkdir -p "$XDG_CACHE_HOME/jackpkgs/pnpm-store/old-deps" "$XDG_CACHE_HOME/jackpkgs/pnpm-store/recent-deps"
              touch -d '30 days ago' "$XDG_CACHE_HOME/jackpkgs/pnpm-store/old-deps/.jackpkgs-complete"
              touch "$XDG_CACHE_HOME/jackpkgs/pnpm-store/recent-deps/.jackpkgs-complete"

              for run in 1 2; do
                # Run as its own script with no arguments, as consumers do:
                # inlined, its "$@" would be the builder's own arguments.
                bash ${pkgs.writeShellScript "node-install-under-test" (nodejsLibFull.nodejs.mkNodeInstallScript {
                pnpmDeps = "$pnpmDeps";
                lockfileHash = builtins.hashFile "sha256" (fixtureSimplePnpm + "/pnpm-lock.yaml");
              })} 2> "install-$run.log" || {
                  echo "FAIL: install run $run exited $?; its stderr:" >&2
                  cat "install-$run.log" >&2
                  exit 1
                }
              done

              grep -q 'removing node_modules links into the Nix store' install-1.log
              grep -q 'unpacking the pinned pnpm store' install-1.log
              # The second run reuses the unpacked store.
              if grep -q 'unpacking the pinned pnpm store' install-2.log; then
                echo "FAIL: second run re-unpacked the store" >&2
                exit 1
              fi
              test -f "$XDG_CACHE_HOME/jackpkgs/pnpm-store/$(basename "$pnpmDeps")/.jackpkgs-complete"
              test ! -L node_modules/.pnpm
              test ! -e pkgs/stale/node_modules && test ! -L pkgs/stale/node_modules
              test -L pkgs/mine/node_modules
              test ! -e "$XDG_CACHE_HOME/jackpkgs/pnpm-store/old-deps"
              test -f "$XDG_CACHE_HOME/jackpkgs/pnpm-store/recent-deps/.jackpkgs-complete"
              if [ -n "$(find "$XDG_CACHE_HOME/jackpkgs/pnpm-store" -maxdepth 1 -name '.unpack.*')" ]; then
                echo "FAIL: an unpack directory was left behind" >&2
                exit 1
              fi
              test -f node_modules/.modules.yaml
              test ! -L node_modules/.modules.yaml
              node index.js | grep -qx "pass"

              # ADR-058: a worktree whose node_modules was hand-linked to
              # another checkout.  pnpm follows the link and writes through
              # it, so the install must remove the link first and leave that
              # checkout exactly as it was.
              mkdir -p ../other/node_modules/sentinel ../wt2
              echo keep > ../other/node_modules/sentinel/marker
              : > ../other/node_modules/.modules.yaml
              snapshot() { (cd ../other && find . -printf '%p %y %s %l\n' | sort); }
              snapshot > ../other.before
              cp package.json pnpm-lock.yaml index.js ../wt2/
              (
                cd ../wt2
                ln -s ../other/node_modules node_modules
                # The same pnpm entry link also guards the per-package case.
                mkdir -p pkgs/foreign
                ln -s "$PWD/../other/node_modules" pkgs/foreign/node_modules
                bash ${pkgs.writeShellScript "node-install-under-test-linked" (nodejsLibFull.nodejs.mkNodeInstallScript {
                pnpmDeps = "$pnpmDeps";
                lockfileHash = builtins.hashFile "sha256" (fixtureSimplePnpm + "/pnpm-lock.yaml");
              })} 2> ../install-linked.log || {
                  echo "FAIL: install over a link to another checkout exited $?; its stderr:" >&2
                  cat ../install-linked.log >&2
                  exit 1
                }
                test -d node_modules && test ! -L node_modules
                test -f node_modules/.modules.yaml && test ! -L node_modules/.modules.yaml
                test ! -L pkgs/foreign/node_modules && test ! -e pkgs/foreign/node_modules
                node index.js | grep -qx "pass"
              )
              grep -q 'removed .*node_modules, a link to .*/other/node_modules outside this checkout' ../install-linked.log
              snapshot > ../other.after
              cmp ../other.before ../other.after
            '';
          };

          pnpm-simple-builds = mkPnpmFixtureCheck {
            name = "simple-pnpm";
            src = fixtureSimplePnpm;
            depsHash = hashes.simple;
            checkCommand = ''
              test -d node_modules
              node index.js | grep -qx "pass"
            '';
          };

          pnpm-workspace-basic-postinstall = mkPnpmFixtureCheck {
            name = "workspace-basic";
            src = fixtureWorkspaceBasic;
            depsHash = hashes.workspace-basic;
            checkCommand = ''
              test -d node_modules
              pnpm run postinstall
              test -f lib/dist/index.js
              node --input-type=module -e "const lib = await import('./lib/dist/index.js'); if (lib.add(2, 3) !== 5) process.exit(1);"
            '';
          };

          pnpm-workspace-glob-resolution = mkPnpmFixtureCheck {
            name = "workspace-glob";
            src = fixtureWorkspaceGlob;
            depsHash = hashes.workspace-glob;
            checkCommand = ''
              test -d node_modules
              node packages/beta/index.js | grep -qx "hello from alpha"
            '';
          };

          pnpm-tsc-check = mkPnpmFixtureCheck {
            name = "tsc-check";
            src = fixtureTscCheck;
            depsHash = hashes.workspace-basic;
            checkCommand = ''
              test -d node_modules
              node_modules/.bin/tsc --noEmit --lib ES2020,DOM packages/app/index.ts
            '';
          };

          pnpm-vitest-check = mkPnpmFixtureCheck {
            name = "vitest-check";
            src = fixtureVitestCheck;
            depsHash = hashes.vitest;
            checkCommand = ''
              test -d node_modules
              node_modules/.bin/vitest run --root packages/lib
            '';
          };

          pnpm-node-modules-output-layout = mkPnpmFixtureCheck {
            name = "node-modules-output-layout";
            src = fixtureWorkspaceBasic;
            depsHash = hashes.workspace-basic;
            checkCommand = ''
              ${captureNodeModulesCli}/bin/capture-node-modules "$out"
              test -d "$out/node_modules"

              # Workspace links are stripped from the captured tree (ADR-047):
              # the .pnpm peer-resolution link that used to dangle (#160) and
              # the per-package workspace link that poisoned live checkouts.
              test ! -L "$out/node_modules/.pnpm/node_modules/@test/lib"
              test ! -L "$out/app/node_modules/@test/lib"

              # Nothing in the capture dangles — the invariant that lets the
              # noBrokenSymlinks fixup check stay enabled on nodeModules.
              test -z "$(find "$out" -xtype l -print -quit)"
            '';
          };

          pnpm-nonhoisted-runtime = mkPnpmFixtureCheck {
            name = "nonhoisted-runtime";
            src = fixtureNonhoistedDep;
            depsHash = hashes.simple;
            checkCommand = ''
              test -d node_modules
              node packages/app/index.js | grep -qx "pass"
            '';
          };

          # Consumes the same capture script as nodejs.nix's installPhase
          # (jackpkgsLib.nodejs.captureNodeModules, ADR-047).
          pnpm-nonhoisted-output-layout = mkPnpmFixtureCheck {
            name = "nonhoisted-output-layout";
            src = fixtureNonhoistedDep;
            depsHash = hashes.simple;
            checkCommand = ''
              ${captureNodeModulesCli}/bin/capture-node-modules "$out"

              test -d "$out/node_modules"
              test ! -e "$out/node_modules/is-odd"
              test -z "$(find "$out/node_modules/.pnpm" -path '*/node_modules/node_modules' -print -quit)"

              # Dependency-store links survive the ADR-047 strip: per-package
              # links resolve into the root .pnpm store.
              test -L "$out/packages/app/node_modules/is-odd"
              test -L "$out/packages/lib/node_modules/is-number"

              # The workspace link does not: in $out it resolves to
              # $out/packages/lib, a skeleton holding only a nested
              # node_modules copy — the exact link that sent Node's resolver
              # to a package with no sources (garden, 2026-08-10).
              test ! -L "$out/packages/app/node_modules/@test/lib"

              # And nothing in the capture dangles.
              test -z "$(find "$out" -xtype l -print -quit)"
            '';
          };

          pnpm-ci-node-modules-link-consumer-check = ciLinkConsumerChecks.checks.ci-node-modules-link;

          # ci-node-modules-link (room-of-requirement/seven#1068) on a real
          # captured tree: a CI checkout with no install, linked instead of
          # `pnpm install`, must resolve the workspace and its external deps.
          pnpm-ci-node-modules-link = mkPnpmFixtureCheck {
            name = "ci-node-modules-link";
            src = fixtureNonhoistedDep;
            depsHash = hashes.simple;
            checkCommand = ''
              ${captureNodeModulesCli}/bin/capture-node-modules "$NIX_BUILD_TOP/captured"
              rm -rf node_modules packages/app/node_modules packages/lib/node_modules

              (
                set -euo pipefail
                ${nodejsHelpers.nodejs.mkCiNodeModulesLink {
                nodeModules = "$NIX_BUILD_TOP/captured";
                workspaceRoot = fixtureNonhoistedDep;
                packages = ["packages/app" "packages/lib"];
                lockfileHash = builtins.hashFile "sha256" (fixtureNonhoistedDep + "/pnpm-lock.yaml");
                sha256sum = "${pkgs.coreutils}/bin/sha256sum";
              }}
              )

              test -L packages/app/node_modules
              node packages/app/index.js | grep -qx "pass"

              # A re-run over its own links (a retried job in a reused
              # checkout) is accepted, not refused as an install (exit 4):
              # whatever the link left at node_modules/.modules.yaml is not
              # a regular file of its own, which is what exit 4 tests for.
              test ! -L node_modules
              if [ -f node_modules/.modules.yaml ] && [ ! -L node_modules/.modules.yaml ]; then
                echo "FAIL: the link left a real .modules.yaml; a re-run would refuse" >&2
                exit 1
              fi
              (
                set -euo pipefail
                ${nodejsHelpers.nodejs.mkCiNodeModulesLink {
                nodeModules = "$NIX_BUILD_TOP/captured";
                workspaceRoot = fixtureNonhoistedDep;
                packages = ["packages/app" "packages/lib"];
                lockfileHash = builtins.hashFile "sha256" (fixtureNonhoistedDep + "/pnpm-lock.yaml");
                sha256sum = "${pkgs.coreutils}/bin/sha256sum";
              }}
              )
              node packages/app/index.js | grep -qx "pass"
            '';
          };

          # End-to-end regression test for the garden failure mode (ADR-047):
          # capture the tree the way nodejs.nix does, consume it the way
          # checks/pre-commit do (mkWorkspaceRuntime against a checkout whose
          # real pnpm install is gone), then require Node to resolve the
          # workspace: import. Before the strip, the captured per-package link
          # @test/lib resolved to the skeleton directory and Node failed with
          # ERR_MODULE_NOT_FOUND before ever reaching the correct root-level
          # workspace symlink.
          pnpm-captured-workspace-runtime = mkPnpmFixtureCheck {
            name = "captured-workspace-runtime";
            src = fixtureNonhoistedDep;
            depsHash = hashes.simple;
            checkCommand = ''
              # Capture outside the source tree: nodejs.nix captures into a
              # store path, and a capture directory under $PWD would be seen by
              # the helper's own node_modules sweep of the checkout. The CLI
              # takes the output dir as an explicit argument rather than an
              # ambient $out, so no subshell is needed to keep this capture's
              # destination from clobbering the derivation's real $out.
              ${captureNodeModulesCli}/bin/capture-node-modules "$NIX_BUILD_TOP/captured"

              rm -rf node_modules packages/app/node_modules packages/lib/node_modules

              ${nodejsHelpers.nodejs.mkWorkspaceRuntime {
                nodeModules = "$NIX_BUILD_TOP/captured";
                workspaceRoot = fixtureNonhoistedDep;
                packages = ["packages/app" "packages/lib"];
              }}

              # The runtime linked package-local trees at the captured store…
              test -L packages/app/node_modules
              test -L packages/lib/node_modules
              # …which no longer carry the poisoned workspace link…
              test ! -e packages/app/node_modules/@test/lib
              # …so resolution goes through the root-level link to the live
              # tree, and both the workspace import and the per-package
              # external deps resolve.
              node packages/app/index.js | grep -qx "pass"
            '';
          };
        };

        pnpmFixtureChecks = mkPnpmFixtureChecks {
          pnpm = safePnpm;
          hashes = pnpmDepsHashes.pnpm11;
        };

        # Readiness coverage for pnpm 12 (jackpkgs#301): the same fixtures with
        # pnpm_12. NOT the default (changing it changes every consumer's FOD
        # hash); opt in with `jackpkgs.nodejs.pnpmPackage = pkgs.pnpm_12`.
        pnpm12FixtureChecks = lib.filterAttrs (n: _: n != "pnpm-ci-node-modules-link-consumer-check") (mkPnpmFixtureChecks {
          pnpm = pnpm12;
          hashes = pnpmDepsHashes.pnpm12;
        });

        # Same fixtures against pnpm_12_pinned (a newer 12.x than nixpkgs ships).
        pnpm12PinnedFixtureChecks = lib.filterAttrs (n: _: n != "pnpm-ci-node-modules-link-consumer-check") (mkPnpmFixtureChecks {
          pnpm = pnpm12Pinned;
          hashes = pnpmDepsHashes.pnpm12Pinned;
        });

        # Combined set of fixture-style tests (justfile parser validation, module
        # recipe patterns, Node workspace runtime behavior, and pnpm integration
        # fixtures). Each value is a derivation;
        # the keys preserve the old check names for debugging via `passthru`.
        fixtureTests =
          lib.mapAttrs' (name: test: lib.nameValuePair "justfile-${name}" test) justfileValidationTests
          // lib.mapAttrs' (name: test: lib.nameValuePair "module-${name}" test) moduleJustfileTests
          // lib.mapAttrs' (name: test: lib.nameValuePair "nodejs-runtime-${name}" test) nodejsRuntimeTests
          // lib.mapAttrs' (name: test: lib.nameValuePair "stale-git-hooks-${name}" test) staleGitHookTests
          // pnpmFixtureChecks;

        # A single aggregate check that depends on every fixture test, collapsing what
        # used to be ~32 individual CI checks into one. Building this forces all
        # sub-derivations to build; any failure fails the aggregate. Individual tests
        # remain reachable for debugging, e.g.
        #   nix build .#checks.<system>.fixture-tests.justfile-testSingleRecipe
        fixtureTestsPnpm12Check = pkgs.runCommand "fixture-tests-pnpm12" {passthru = pnpm12FixtureChecks;} ''
          {
          ${lib.concatMapStringsSep "\n" (name: "echo '  ok ${name}: ${pnpm12FixtureChecks.${name}}'") (builtins.attrNames pnpm12FixtureChecks)}
          } > "$out"
        '';

        fixtureTestsPnpm12PinnedCheck = pkgs.runCommand "fixture-tests-pnpm12-pinned" {passthru = pnpm12PinnedFixtureChecks;} ''
          {
          ${lib.concatMapStringsSep "\n" (name: "echo '  ok ${name}: ${pnpm12PinnedFixtureChecks.${name}}'") (builtins.attrNames pnpm12PinnedFixtureChecks)}
          } > "$out"
        '';

        fixtureTestsCheck = pkgs.runCommand "fixture-tests" {passthru = fixtureTests;} ''
          echo "Aggregated fixture tests (justfile + module + nodejs-runtime + pnpm):"
          ${lib.concatMapStringsSep "\n" (name: "echo '  ✅ ${name}: ${fixtureTests.${name}}'") (builtins.attrNames fixtureTests)}
          touch "$out"
        '';
      in {
        # Make jackLib and platformFilteredPackages available for devShell
        _module.args.jackpkgs =
          {
            lib = jackLib;
            modules = import ./modules;
            homeManagerModules = import ./modules/home-manager;
            darwinModules = import ./modules/nix-darwin;
            overlays = import ./overlays;
          }
          // platformFilteredPackages;

        jackpkgs.pre-commit.adr.enable = false;

        # nvfetcher output is tracked (Nix needs it) but generated; never hand-format it.
        jackpkgs.fmt.excludes = ["_sources/**"];

        # fixture-tests-pnpm12-pinned is a package, not a check: it compiles pnpm
        # from source and rebuilds every fixture's pnpm store (40-60 min cold per
        # system), too slow for `nix flake check`. Deliberately NOT in
        # `flakePackages`, so tests/packages-build.nix does not turn it back into
        # a check. Run: nix build .#fixture-tests-pnpm12-pinned
        packages = flakePackages // {fixture-tests-pnpm12-pinned = fixtureTestsPnpm12PinnedCheck;};

        devShells.default = pkgs.mkShell {
          inputsFrom = [
            config.jackpkgs.outputs.devShell
          ];
          packages = [
          ];
        };

        nix-unit = let
          # Provide nix-unit with our flake inputs so it never needs network access.
          # Convert flake inputs to their realized store paths where possible.
          # The option type is `absolute path`, and nix rejects a bare store
          # path override of a single-file `flake = false` input (the
          # determinate-nixd-* binaries: "not a flake (because it's not a
          # directory)"). Those are left out of the overrides; they are only
          # forced if a test builds the Determinate daemon package, which
          # none does (nix-unit is eval-only here).
          isDir = outPath: builtins.readFileType outPath == "directory";
          sanitizeInput = input:
            if builtins.isAttrs input && input ? outPath
            then input.outPath
            else input;
          # Nested `--override-input a/b` paths for every locked transitive
          # flake input. Top-level overrides are not enough: nix-unit re-evals
          # this flake in the sandbox (`--flake ${self}`), and accessing
          # `flake-iter.packages` (the `nix` justfile interpolates it) still
          # reads flake-iter's own lock and fetches crane / flake-schemas from
          # FlakeHub unless `flake-iter/crane` etc. are overridden. Same class
          # of failure as ADR 014's `nix-unit/treefmt-nix` nested overrides.
          nestedInputOverrides = let
            # Recurse per *override path*, not per store path. A global `seen`
            # set would emit `A/crane` and `B/crane` when two inputs share a
            # flake, but skip `B/crane/<nested>` — nix-unit still reads B's
            # lock and fetches. Cycles are only possible along one path
            # (follows aliases), so the ancestor stack is the right brake.
            go = prefix: input: ancestors:
              lib.concatMapAttrs (
                name: child: let
                  path =
                    if prefix == null
                    then name
                    else "${prefix}/${name}";
                  id =
                    if builtins.isAttrs child && child ? outPath
                    then child.outPath
                    else path;
                  selfOverride = lib.optionalAttrs (builtins.isAttrs child && child ? outPath && isDir child.outPath) {
                    ${path} = child.outPath;
                  };
                  rest =
                    if builtins.elem id ancestors
                    then {}
                    else go path child (ancestors ++ [id]);
                in
                  selfOverride // rest
              ) (input.inputs or {});
            walked = go null {inputs = builtins.removeAttrs inputs ["self"];} [];
            # These tests interpolate `flake-iter.packages` / composed
            # justfiles and will fetch FlakeHub/GitHub in the sandbox if the
            # walker drops the nested path. Fail eval rather than a warm-store
            # false green.
            requiredNested = [
              "flake-iter/crane"
              "flake-iter/flake-schemas"
              "lean4-nix/flake-parts"
            ];
            missingNested = lib.filter (k: !(builtins.hasAttr k walked)) requiredNested;
          in
            if missingNested != []
            then throw "nix-unit nested input overrides missing: ${lib.concatStringsSep ", " missingNested}"
            else walked;
          # Pass all inputs including nix-unit, plus aliases and nested overrides
          nixUnitInputs =
            (builtins.mapAttrs (_: sanitizeInput) (builtins.removeAttrs inputs ["self"]))
            // nestedInputOverrides
            // {
              # nix-unit expects an input named 'treefmt-nix', but we call it 'treefmt'
              treefmt-nix = sanitizeInput inputs.treefmt;
              "nix-unit/nixpkgs" = sanitizeInput inputs.nixpkgs;
              "nix-unit/treefmt-nix" = sanitizeInput inputs.treefmt;
            };
        in {
          package = inputs.nix-unit.packages.${system}.default;
          inputs = nixUnitInputs;
          tests = {
            mkRecipe = import ./tests/mkRecipe.nix {
              inherit lib testHelpers;
            };
            mkRecipeWithParams = import ./tests/mkRecipeWithParams.nix {
              inherit lib testHelpers;
            };
            optionalLines = import ./tests/optionalLines.nix {
              inherit lib testHelpers;
            };
            checks = import ./tests/checks.nix {
              inherit inputs lib;
            };
            pre-commit = import ./tests/pre-commit.nix {
              inherit inputs lib;
            };
            just = import ./tests/just.nix {
              inherit inputs lib;
            };
            lint-recipe = import ./tests/lint-recipe.nix {
              inherit inputs lib;
            };
            recipe-testing = import ./tests/test-recipe.nix {
              inherit inputs lib;
            };
            pkgs = import ./tests/pkgs.nix {
              inherit inputs lib;
            };
            pulumi = import ./tests/pulumi.nix {
              inherit inputs lib;
            };
            container = import ./tests/container.nix {
              inherit inputs lib;
            };
            python-package-fixes = import ./tests/python-package-fixes.nix {
              inherit lib;
            };
            python-workspace-paths = import ./tests/python-workspace-paths.nix {
              inherit lib;
            };
            python-group-spec = import ./tests/python-group-spec.nix {
              inherit lib;
            };
            python-namespace-check = import ./tests/python-namespace-check.nix {
              inherit lib;
            };
            python-isolated-env = import ./tests/python-isolated-env.nix {
              inherit lib pkgs inputs;
            };
            python-extra-workspaces = import ./tests/python-extra-workspaces.nix {
              inherit lib pkgs inputs;
            };
            lsp = import ./tests/lsp.nix {
              inherit lib inputs;
            };
            nodejs-module = import ./tests/nodejs-module.nix {
              inherit lib inputs;
            };
            rust-workspace = import ./tests/rust-workspace.nix {
              inherit lib;
            };
            rust-module = import ./tests/rust-module.nix {
              inherit lib inputs;
            };
            openspec-module = import ./tests/openspec-module.nix {
              inherit lib inputs;
            };
            helm-chart = import ./tests/helm-chart.nix {
              inherit lib pkgs;
            };
            fmt = import ./tests/fmt.nix {
              inherit inputs lib;
            };
            lean = import ./tests/lean.nix {
              inherit lib;
            };
            lib-default = import ./tests/lib-default.nix {
              inherit lib pkgs;
            };
            nixos-modules = import ./tests/nixos-modules.nix {
              inherit inputs lib;
            };
            home-modules = import ./tests/home-modules.nix {
              inherit inputs lib;
            };
          };
        };

        # All justfile, module, nodejs-runtime, and pnpm fixture tests collapse into
        # one CI check.
        # See `fixtureTests` / `fixtureTestsCheck` above for the aggregation.
        checks =
          {
            fixture-tests = fixtureTestsCheck;
            fixture-tests-pnpm12 = fixtureTestsPnpm12Check;
          }
          # ADR script-behavior tests stay as individual checks.
          // lib.mapAttrs' (name: drv: lib.nameValuePair "adr-${name}" drv) (
            import ./tests/adr.nix {
              inherit pkgs;
              adr-conflict-check = allPackages.adr-conflict-check;
            }
          )
          // lib.mapAttrs' (name: drv: lib.nameValuePair "logcli-wrapper-${name}" drv) (
            import ./tests/logcli-wrapper.nix {inherit pkgs;}
          )
          // lib.mapAttrs' (name: drv: lib.nameValuePair "numpydoc-run-hook-${name}" drv) (
            import ./tests/numpydoc-run-hook.nix {inherit pkgs;}
          )
          // lib.mapAttrs' (name: drv: lib.nameValuePair "author-gate-${name}" drv) (
            import ./tests/author-gate.nix {
              inherit pkgs;
              author-gate = allPackages.author-gate;
            }
          )
          // lib.mapAttrs' (name: drv: lib.nameValuePair "git-bot-identity-${name}" drv) (
            import ./tests/git-bot-identity.nix {
              inherit pkgs;
              git-bot-identity = allPackages.git-bot-identity;
            }
          )
          # mdformat `$`-escaping behavior, pinned because MyST dollarmath
          # downstream depends on it and nothing else covers it (#361).
          // lib.mapAttrs' (name: drv: lib.nameValuePair "mdformat-${name}" drv) (
            import ./tests/mdformat-escaping.nix {
              inherit pkgs;
              mdformatFormatter = config.treefmt.settings.formatter.mdformat;
            }
          )
          # Both non-flake registration points (overlay.nix, overlays/default.nix)
          # applied as real nixpkgs overlays. Individual rather than aggregated
          # so it is obvious which of the two broke (#384).
          // lib.mapAttrs' (name: drv: lib.nameValuePair "overlay-${name}" drv) (
            import ./tests/overlays.nix {
              inherit inputs lib pkgs system;
            }
          )
          # Build every `packages.<system>` entry (except parked / unavailable).
          # One check per package for failure attribution (#472).
          // (import ./tests/packages-build.nix {
            inherit lib pkgs;
            packages = flakePackages;
          })
          # Build the prebuilt gawkbot binary as part of `nix flake check` on
          # platforms nvfetcher tracks. Omitted when filterByPlatforms drops it.
          // lib.optionalAttrs (platformFilteredPackages ? gawkbot) {
            gawkbot = platformFilteredPackages.gawkbot;
          }
          # jackpkgs.lean end-to-end against tests/fixtures/lean/project (#392).
          # Individual rather than aggregated so a Lean failure is legible
          # without building Lean to read it.
          // lib.mapAttrs' (name: drv: lib.nameValuePair "lean-project-${name}" drv) leanProjectTests
          # Behavior of the FOD canonicalizer on a synthetic tree (ADR-052).
          // lib.mapAttrs' (name: drv: lib.nameValuePair "lean-${name}" drv) (
            import ./tests/lean-prune.nix {inherit lib pkgs;}
          )
          # jackpkgs.rust built end to end against tests/fixtures/rust/workspace
          # (ADR-053): crate builds with `cargo test`, clippy, the binary, and
          # the devshell hook. Individual so a failure names its concern.
          // lib.mapAttrs' (name: drv: lib.nameValuePair "rust-fixture-${name}" drv) (
            import ./tests/rust-fixture.nix {
              inherit inputs lib pkgs system;
            }
          )
          # jackpkgs.openspec: the check script run against fixtures (every
          # refusal, the pass cases with the real CLI) and `checks.openspec-validate`
          # as a consumer gets it (ADR-054). Individual so a failure names its concern.
          // lib.mapAttrs' (name: drv: lib.nameValuePair "openspec-${name}" drv) (
            import ./tests/openspec-check.nix {
              inherit inputs lib pkgs system;
              openspec = allPackages.openspec;
            }
          )
          # The shared NixOS module set instantiated with every module enabled
          # (ADR-051, garden#2074 Part B PR 2); value-level behavior is the
          # `nixos-modules` nix-unit suite.
          // lib.mapAttrs' (name: drv: lib.nameValuePair "nixos-modules-${name}" drv) (
            import ./tests/nixos-modules-instantiate.nix {
              inherit inputs lib pkgs;
            }
          )
          # Behavioral test of the cache-target-pruner script's deletion-path
          # refusals (indeterminate recency, wrong filesystem).
          // {
            cache-target-pruner-script = import ./tests/cache-target-pruner-script.nix {
              inherit pkgs;
            };
            # The test-runner hook wrapper clears git's repository-local
            # variables (seven#1010), with a control showing the hazard.
            git-env-scrub-script = import ./tests/git-env-scrub-script.nix {
              inherit pkgs;
            };
          }
          # The Home Manager module set instantiated with every module enabled
          # (ADR-051, garden#2074 Part B PR 3); value-level behavior is the
          # `home-modules` nix-unit suite.
          // lib.mapAttrs' (name: drv: lib.nameValuePair "home-modules-${name}" drv) (
            import ./tests/home-modules-instantiate.nix {
              inherit inputs lib pkgs;
            }
          )
          # The common/ set evaluated as darwinModules against stub nix-darwin
          # option declarations (eval-only; no nix-darwin input exists).
          // {
            darwin-modules-structure = import ./tests/darwin-modules.nix {
              inherit inputs lib pkgs;
            };
          };
      };

      flake = {
        # Expose overlays for backward compatibility
        overlays.default = import ./overlay.nix inputs;

        # Expose nix-darwin modules. `default` is the tree aggregator; named
        # modules stay individually addressable (ADR-051). The platform-agnostic
        # common/ set is exported here as well as under `nixosModules` (ADR-051
        # Decision 5, amended): the same files, one source of truth in
        # modules/common/modules.nix. Garden's darwin-only tree still does not
        # promote. NOT validated against a real nix-darwin evaluation -- see
        # tests/darwin-modules.nix for what is.
        darwinModules =
          {
            default = import ./modules/nix-darwin;
            imessage-bridge = import ./modules/nix-darwin/imessage-bridge.nix;
          }
          // import ./modules/common/modules.nix;

        # Expose NixOS modules (ADR-051): the shared fleet module set promoted
        # from garden's nixfiles/ (garden#2074 Part B). Named outputs and the
        # `default` aggregator both come from modules/nixos/modules.nix. Each
        # is a path, so a consumer importing `default` and a named output
        # together gets the file once (the module system dedups by path).
        nixosModules =
          {default = import ./modules/nixos inputs;}
          // import ./modules/nixos/modules.nix inputs;

        # Expose Home Manager modules under the modern `homeModules` output
        # name (ADR-051). The legacy `pkgs.homeManagerModules` overlay path
        # is unchanged; no `homeManagerModules` flake output is minted.
        homeModules =
          {default = import ./modules/home-manager;}
          // import ./modules/home-manager/modules.nix;

        # Expose lib for backward compatibility
        lib = inputs.nixpkgs.lib.extend (
          final: prev:
            import ./lib {pkgs = inputs.nixpkgs.legacyPackages.${builtins.head (import inputs.systems)};}
        );

        # Expose just templates
        templates = {
          just = {
            path = ./templates/default;
            description = "just-flake template";
          };
        };
      };
    };
}
