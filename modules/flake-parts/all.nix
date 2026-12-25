{jackpkgsInputs}: {inputs, ...}: {
  imports = [
    # pkgs.nix is imported here once; individual modules do NOT import it to avoid duplicate declarations
    (import ./pkgs.nix {inherit jackpkgsInputs;})
    (import ./lib.nix {inherit jackpkgsInputs;})
    (import ./project-root.nix {inherit jackpkgsInputs;})
    (import ./python.nix {inherit jackpkgsInputs;})
    (import ./devshell.nix {inherit jackpkgsInputs;})
    (import ./fmt.nix {inherit jackpkgsInputs;})
    (import ./just.nix {inherit jackpkgsInputs;})
    (import ./jupyter.nix {inherit jackpkgsInputs;})
    (import ./pre-commit.nix {inherit jackpkgsInputs;})
    (import ./nodejs.nix {inherit jackpkgsInputs;})
    (import ./pulumi.nix {inherit jackpkgsInputs;})
    (import ./quarto.nix {inherit jackpkgsInputs;})
    (import ./checks.nix {inherit jackpkgsInputs;})
    (import ./container.nix {inherit jackpkgsInputs;})
    (import ./kubeconfig.nix {inherit jackpkgsInputs;})
    (import ./lsp.nix {inherit jackpkgsInputs;})
    (import ./lean.nix {inherit jackpkgsInputs;})
    (import ./author-gate.nix {inherit jackpkgsInputs;})
    (import ./rust.nix {inherit jackpkgsInputs;})
    (import ./openspec.nix {inherit jackpkgsInputs;})
  ];
}
