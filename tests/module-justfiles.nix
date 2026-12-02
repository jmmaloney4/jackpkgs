{
  lib,
  pkgs,
  testHelpers,
}: let
  just = pkgs.just;
  inherit (testHelpers.justHelpers) mkRecipe mkRecipeWithParams;

  # NOTE: These tests validate recipe PATTERNS and justfile SYNTAX, not actual
  # module output. They test that common patterns used in modules (shebang recipes,
  # parameters, conditionals) generate valid justfile syntax that just can parse.
  #
  # To test actual module output, we would need to evaluate the modules with mock
  # configuration (tracked in future work - see tracking issue).
  #
  # These tests use the same helper functions (mkRecipe, mkRecipeWithParams) that
  # the actual modules use, ensuring we test the same API.

  # Helper to validate justfile content
  mkJustParseTest = name: justfileContent:
    pkgs.runCommand "test-module-${name}" {
      nativeBuildInputs = [just];
    } ''
      cat > justfile << 'EOF'
      ${justfileContent}
      EOF

      echo "Testing module-generated justfile: ${name}"
      cat justfile
      echo "---"

      # Validate with just parser
      ${just}/bin/just --dump > /dev/null || {
        echo "❌ Module justfile for ${name} failed to parse"
        exit 1
      }

      ${just}/bin/just --list
      echo "✅ Module justfile for ${name} parsed successfully"
      touch $out
    '';

  mkFixTarballIntegrityBehaviorTest = {
    name,
    fixture,
    expectedSubstring ? null,
    expectedExact ? null,
    shouldFail ? false,
    expectedOutputSubstring ? null,
  }:
    pkgs.runCommand "test-module-${name}" {
      nativeBuildInputs = [just pkgs.openssl pkgs.perl pkgs.gnused pkgs.gnugrep];
    } ''
            cp ${fixture} pnpm-lock.yaml

            printf 'mock tar payload\n' > payload.tar
            expected_hash=$(openssl dgst -sha512 -binary payload.tar | base64 | tr -d '\n')

            cat > justfile <<'EOF'
      fix-tarball-integrity:
          #!${pkgs.runtimeShell}
          set -euo pipefail
          lockfile="pnpm-lock.yaml"
          fixed=0

          backup=__DOLLAR__(mktemp)
          cp "$lockfile" "$backup"
          trap 'rc=$?; if [ $rc -ne 0 ]; then echo "❌ Restoring lockfile from backup..."; mv "$backup" "$lockfile"; else rm -f "$backup"; fi' EXIT

          while IFS= read -r line; do
              url=__DOLLAR__(printf '%s' "$line" | sed -n 's/.*resolution: {tarball: \([^}]*\)}.*/\1/p' | tr -d "'")
              if [ -z "$url" ]; then continue; fi
              if ! printf '%s' "$url" | grep -qE '^https://(github\.com|codeload\.github\.com)/'; then
                  echo "❌ Refusing to fetch non-GitHub URL: $url"
                  exit 1
              fi
              echo "🔐 Computing integrity for __DOLLAR__(basename "$url")..."
              safe_url=__DOLLAR__(printf '%s' "$url" | sed 's/[&\\]/\\&/g')
              perl -pi -e "s|resolution: \{tarball: '?\Q$url\E'?\}|resolution: {integrity: sha512-__EXPECTED_HASH__, tarball: '$safe_url'}|" "$lockfile"
              fixed=__DOLLAR__((fixed + 1))
          done < <(grep 'resolution: {tarball:' "$lockfile" | grep -v 'integrity:')

          if [ "$fixed" -eq 0 ]; then
              echo "✅ All tarball entries already have integrity hashes"
          else
              echo "✅ Fixed $fixed tarball entr__DOLLAR__([ $fixed -eq 1 ] && echo 'y' || echo 'ies')"
          fi
      EOF

            perl -0pi -e 's/__DOLLAR__/\$/g; s/__EXPECTED_HASH__/'"$expected_hash"'/g' justfile

            set +e
            output=$(${just}/bin/just fix-tarball-integrity 2>&1)
            rc=$?
            set -e
            printf '%s\n' "$output"

            if ${
        if shouldFail
        then "true"
        else "false"
      }; then
              [ "$rc" -ne 0 ] || { echo "Expected failure but command succeeded"; exit 1; }
            else
              [ "$rc" -eq 0 ] || { echo "Expected success but command failed"; exit 1; }
            fi

            ${
        if expectedOutputSubstring != null
        then ''
          printf '%s' "$output" | grep -F ${lib.escapeShellArg expectedOutputSubstring} >/dev/null || {
            echo "Missing expected output substring: ${expectedOutputSubstring}"
            exit 1
          }
        ''
        else ""
      }

            ${
        if expectedSubstring != null
        then ''
          grep -F ${lib.escapeShellArg expectedSubstring} pnpm-lock.yaml >/dev/null || {
            echo "Missing expected lockfile substring: ${expectedSubstring}"
            cat pnpm-lock.yaml
            exit 1
          }
        ''
        else ""
      }

            ${
        if expectedExact != null
        then ''
          diff -u ${fixture} pnpm-lock.yaml >/dev/null || {
            echo "Lockfile changed unexpectedly"
            diff -u ${fixture} pnpm-lock.yaml || true
            exit 1
          }
        ''
        else ""
      }

            touch $out
    '';

  # Mock packages for generating realistic paths
  mockPackages = {
    fd = pkgs.writeShellScriptBin "fd" "echo 'mock fd'";
    nbstripout = pkgs.writeShellScriptBin "nbstripout" "echo 'mock nbstripout'";
    direnv = pkgs.writeShellScriptBin "direnv" "echo 'mock direnv'";
    pre-commit = pkgs.writeShellScriptBin "pre-commit" "echo 'mock pre-commit'";
  };

  # Mock getExe that returns a placeholder path
  mockGetExe = _: "/nix/store/mock-package/bin/mock-command";
  mockLib =
    lib
    // {
      getExe = mockGetExe;
    };
in {
  # Test the python feature nbstrip recipe pattern
  testPythonNbstrip = mkJustParseTest "python-nbstrip" (
    mkRecipeWithParams "nbstrip" [''notebook=""''] "Strip output from Jupyter notebooks" [
      "#!/usr/bin/env bash"
      "set -euo pipefail"
      ''if [ -z "{{notebook}}" ]; then''
      "    ${lib.getExe mockPackages.fd} -e ipynb -x ${lib.getExe mockPackages.nbstripout}"
      "else"
      "    ${lib.getExe mockPackages.nbstripout} \"{{notebook}}\""
      "fi"
    ]
    false
  );

  # Test direnv feature pattern (simple mkRecipe)
  testDirenvAllow = mkJustParseTest "direnv-allow" (
    mkRecipe "allow" "Allow direnv" [
      "${lib.getExe mockPackages.direnv} allow"
    ]
    false
  );

  # Test git pre-commit recipe pattern
  testGitPreCommit = mkJustParseTest "git-precommit" (
    mkRecipe "pre-commit" "Run pre-commit hooks" [
      "${lib.getExe mockPackages.pre-commit} run --all-files"
    ]
    false
  );

  # Test Node.js pnpm hash update recipe pattern
  testNodejsUpdatePnpmHash = mkJustParseTest "nodejs-update-pnpm-hash" ''
    # Restore sha512 integrity on GitHub tarball resolutions that pnpm strips from pnpm-lock.yaml
    fix-tarball-integrity:
        #!/usr/bin/env bash
        set -euo pipefail
        lockfile="pnpm-lock.yaml"
        fixed=0

        backup=$(mktemp)
        cp "$lockfile" "$backup"
        trap 'rc=$?; if [ $rc -ne 0 ]; then echo "❌ Restoring lockfile from backup..."; mv "$backup" "$lockfile"; else rm -f "$backup"; fi' EXIT

        while IFS= read -r line; do
            url=$(printf '%s' "$line" | sed -n 's/.*resolution: {tarball: \([^}]*\)}.*/\1/p')
            if [ -z "$url" ]; then continue; fi
            if ! printf '%s' "$url" | grep -qE '^https://(github\.com|codeload\.github\.com)/'; then
                echo "❌ Refusing to fetch non-GitHub URL: $url"
                exit 1
            fi
            echo "🔐 Computing integrity for $(basename "$url")..."
            tmpfile=$(mktemp)
            curl -sfL "$url" -o "$tmpfile"
            if ! tar -tf "$tmpfile" >/dev/null 2>&1; then
                echo "❌ Downloaded file is not a valid archive (URL may be wrong or rate-limited)"
                head -5 "$tmpfile"
                rm -f "$tmpfile"
                exit 1
            fi
            hash=$(openssl dgst -sha512 -binary "$tmpfile" | base64 | tr -d '\n')
            rm -f "$tmpfile"
            printf '✅  sha512-%s\n' "$hash"
            safe_url=$(printf '%s' "$url" | sed 's/[&\\]/\\&/g')
            perl -pi -e "s|resolution: \{tarball: \Q$url\E\}|resolution: {integrity: sha512-$hash, tarball: $safe_url}|" "$lockfile"
            fixed=$((fixed + 1))
        done < <(grep 'resolution: {tarball:' "$lockfile" | grep -v 'integrity:')
        if [ "$fixed" -eq 0 ]; then
            echo "✅ All tarball entries already have integrity hashes"
        else
            echo "✅ Fixed $fixed tarball entr$([ $fixed -eq 1 ] && echo 'y' || echo 'ies')"
        fi

    # Refresh pnpm-lock.yaml and update pnpmDepsHash in flake.nix
    update-pnpm-hash:
        #!/usr/bin/env bash
        set -euo pipefail

        flake="flake.nix"
        backup=$(mktemp)
        build_log=$(mktemp)
        updated=0

        cp "$flake" "$backup"
        trap 'rm -f "$build_log"; if [ "$updated" -eq 0 ]; then mv "$backup" "$flake"; else rm -f "$backup"; fi' EXIT

        echo "📦 Running pnpm install to refresh pnpm-lock.yaml..."
        pnpm install

        echo "🔐 Restoring tarball integrity hashes..."
        just fix-tarball-integrity

        system=$(nix eval --raw --impure --expr 'builtins.currentSystem')

        echo "🔍 Detecting system: $system"
        echo "📝 Setting empty pnpmDepsHash (per ERR_PNPM_NO_OFFLINE_TARBALL guidance) to trigger hash mismatch..."
        node -e 'const fs = require("node:fs"); const path = process.argv[1]; const contents = fs.readFileSync(path, "utf8"); const pattern = /^[ \t]*#?[ \t]*pnpmDepsHash = .*$/m; if (!pattern.test(contents)) { throw new Error("Could not locate pnpmDepsHash in flake.nix"); } fs.writeFileSync(path, contents.replace(pattern, "        pnpmDepsHash = \"\";"));' "$flake"

        echo "🔨 Building pnpm deps FOD to fetch new hash..."
        nix build ".#pnpm-deps" --no-link >"$build_log" 2>&1 || true
        new_hash=$(node -e 'const fs = require("node:fs"); const log = fs.readFileSync(process.argv[1], "utf8"); const match = log.match(/got:\s*(sha256-[A-Za-z0-9+/=]+)/); if (match) { process.stdout.write(match[1]); }' "$build_log")

        if [ -z "$new_hash" ]; then
            echo "❌ Could not extract new hash from nix output"
            if grep -Eq 'Killed: 9|exit code 137' "$build_log"; then
                echo "⚠️  The pnpm fetcher was SIGKILLed. On macOS this is the broken worker_threads"
                echo "⚠️  fd tracking in nixpkgs nodejs_24 24.15.0 (nixpkgs#525627) — check which node"
                echo "⚠️  runtime jackpkgs.nodejs.pnpmPackage resolves to."
            fi
            echo "Output was:"
            cat "$build_log"
            exit 1
        fi

        echo "✅ New hash: $new_hash"
        echo "📝 Updating $flake..."
        NEW_HASH="$new_hash" node -e 'const fs = require("node:fs"); const path = process.argv[1]; const contents = fs.readFileSync(path, "utf8"); const pattern = /^[ \t]*#?[ \t]*pnpmDepsHash = .*$/m; if (!pattern.test(contents)) { throw new Error("Could not locate pnpmDepsHash in flake.nix"); } fs.writeFileSync(path, contents.replace(pattern, "        pnpmDepsHash = \"" + process.env.NEW_HASH + "\";"));' "$flake"
        updated=1

        echo "✅ Done! pnpmDepsHash updated to $new_hash"

    # alias for update-pnpm-hash
    update-pnpm-deps:
        @just update-pnpm-hash
  '';

  # Behavioral tests for fix-tarball-integrity recipe
  testFixTarballIntegrityMissingIntegrity = mkFixTarballIntegrityBehaviorTest {
    name = "fix-tarball-integrity-missing-integrity";
    fixture = ./fixtures/fix-tarball-integrity/missing-integrity-input.yaml;
    expectedSubstring = "integrity: sha512-";
    expectedOutputSubstring = "Fixed 1 tarball entry";
  };

  testFixTarballIntegrityQuotedGithubUrl = mkFixTarballIntegrityBehaviorTest {
    name = "fix-tarball-integrity-quoted-github-url";
    fixture = ./fixtures/fix-tarball-integrity/quoted-github-input.yaml;
    expectedSubstring = "integrity: sha512-";
    expectedOutputSubstring = "Fixed 1 tarball entry";
  };

  testFixTarballIntegrityAlreadyFixed = mkFixTarballIntegrityBehaviorTest {
    name = "fix-tarball-integrity-already-fixed";
    fixture = ./fixtures/fix-tarball-integrity/already-fixed-input.yaml;
    expectedExact = ./fixtures/fix-tarball-integrity/already-fixed-input.yaml;
    expectedOutputSubstring = "All tarball entries already have integrity hashes";
  };

  testFixTarballIntegrityRejectsNonGithub = mkFixTarballIntegrityBehaviorTest {
    name = "fix-tarball-integrity-rejects-non-github";
    fixture = ./fixtures/fix-tarball-integrity/non-github-input.yaml;
    shouldFail = true;
    expectedOutputSubstring = "Refusing to fetch non-GitHub URL";
  };

  testRecipeWithJustVariables = mkJustParseTest "just-variables" ''
    # Test recipe with parameters
    test-var param="default":
        echo "Parameter: {{param}}"

    # Test recipe with conditional in bash
    conditional notebook="":
        #!/usr/bin/env bash
        if [ -z "{{notebook}}" ]; then
            echo "No notebook specified"
        else
            echo "Processing: {{notebook}}"
        fi
  '';

  # Test infra auth recipe pattern with GCP account variable
  # This tests that variable assignment with default values works with just's shell
  # Uses shebang to ensure commands run in the same shell
  testInfraAuthWithGcpAccount = mkJustParseTest "infra-auth-gcp" ''
    # Authenticate with GCP and refresh ADC
    # (set GCP_ACCOUNT_USER to override username)
    auth:
        #!/usr/bin/env bash
        GCP_ACCOUNT_USER="''${GCP_ACCOUNT_USER:-$USER}"
        GCLOUD_LOGIN_FLAGS=""
        if [ -n "''${SSH_CONNECTION:-}" ] || [ -n "''${SSH_TTY:-}" ]; then GCLOUD_LOGIN_FLAGS="--no-launch-browser"; fi
        ${mockGetExe null} auth login --force --update-adc $GCLOUD_LOGIN_FLAGS --account=$GCP_ACCOUNT_USER@example.com
  '';

  # Test infra auth recipe without iamOrg (SSH detection still needs a shebang)
  testInfraAuthWithoutGcpAccount = mkJustParseTest "infra-auth-simple" ''
    # Authenticate with GCP and refresh ADC
    # (set GCP_ACCOUNT_USER to override username)
    auth:
        #!/usr/bin/env bash
        GCLOUD_LOGIN_FLAGS=""
        if [ -n "''${SSH_CONNECTION:-}" ] || [ -n "''${SSH_TTY:-}" ]; then GCLOUD_LOGIN_FLAGS="--no-launch-browser"; fi
        ${mockGetExe null} auth login --force --update-adc $GCLOUD_LOGIN_FLAGS
  '';

  # Test auth-status recipe pattern with CLOUDSDK_CONFIG variable
  testAuthStatus = mkJustParseTest "auth-status" ''
    # Show current GCP authentication status
    auth-status:
        #!/usr/bin/env bash
        echo "Profile:  ''${CLOUDSDK_CONFIG:-~/.config/gcloud (default)}"
        echo "Account:  $(${mockGetExe null} config get-value account 2>/dev/null || echo 'not set')"
        echo "Project:  $(${mockGetExe null} config get-value project 2>/dev/null || echo 'not set')"
        if ${mockGetExe null} auth print-access-token --quiet >/dev/null 2>&1; then
            echo "gcloud:   valid"
        else
            echo "gcloud:   EXPIRED or missing — run 'just auth'"
        fi
        if ${mockGetExe null} auth application-default print-access-token --quiet >/dev/null 2>&1; then
            echo "ADC:      valid"
        else
            echo "ADC:      EXPIRED or missing — run 'just auth'"
        fi
  '';

  # Test cut release recipe pattern (tag-only mode, no files)
  testCutTagOnly = mkJustParseTest "cut-tag-only" (
    mkRecipeWithParams "cut" [''level="patch"''] "Cut a release: tag and push (patch|minor|major)" [
      "#!/usr/bin/env bash"
      "set -euo pipefail"
      ""
      "latest_tag=$(git describe --tags --abbrev=0)"
      "version=\${latest_tag#v}"
      "IFS='.' read -r major minor patch <<< \"\$version\""
      ""
      "case \"{{level}}\" in"
      "  patch) new_version=\"\$major.\$minor.\$((patch + 1))\" ;;"
      "  minor) new_version=\"\$major.\$((minor + 1)).0\" ;;"
      "  major) new_version=\"\$((major + 1)).0.0\" ;;"
      "  *)     echo \"Unknown level: {{level}}\" >&2; exit 1 ;;"
      "esac"
      ""
      "new_tag=\"v\$new_version\""
      "git tag -a \"\$new_tag\" -m \"Release \$new_tag\""
      "git push --atomic origin main \"\$new_tag\""
    ]
    false
  );

  # Test cut release recipe pattern (with npm file bump)
  testCutWithNpm = mkJustParseTest "cut-with-npm" (
    lib.concatStringsSep "\n" [
      (mkRecipeWithParams "cut" [''level="patch"''] "Cut a release: bump version files, commit, tag, push" [
          "#!/usr/bin/env bash"
          "set -euo pipefail"
          ""
          "latest_tag=$(git describe --tags --abbrev=0)"
          "version=\${latest_tag#v}"
          "IFS='.' read -r major minor patch <<< \"\$version\""
          ""
          "case \"{{level}}\" in"
          "  patch) new_version=\"\$major.\$minor.\$((patch + 1))\" ;;"
          "  minor) new_version=\"\$major.\$((minor + 1)).0\" ;;"
          "  *)     echo \"Unknown level: {{level}}\" >&2; exit 1 ;;"
          "esac"
          ""
          "new_tag=\"v\$new_version\""
          "node -e \"const fs = require('fs'); const j = JSON.parse(fs.readFileSync('package.json')); j.version = '\${new_version}'; fs.writeFileSync('package.json', JSON.stringify(j, null, '\\t') + '\\n');\""
          ""
          "git add package.json"
          "git commit -m \"release: bump to \${new_version}\""
          "git tag -a \"\$new_tag\" -m \"Release \$new_tag\""
          "git push --atomic origin main \"\$new_tag\""
        ]
        false)
      ""
      "# Bump patch version"
      "bump:"
      "    @just cut \"patch\""
      ""
      "# New minor release"
      "release:"
      "    @just cut \"minor\""
    ]
  );
}
