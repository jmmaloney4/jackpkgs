{
  config,
  inputs,
  ...
}: {
  flake = {
    flakeModule = import ./all.nix {jackpkgsInputs = inputs;};
    flakeModules = {
      default = import ./all.nix {jackpkgsInputs = inputs;};

      # Don't forget to update all.nix too!
      pkgs = import ./pkgs.nix {jackpkgsInputs = inputs;};
      fmt = import ./fmt.nix {jackpkgsInputs = inputs;};
      just = import ./just.nix {jackpkgsInputs = inputs;};
      pre-commit = import ./pre-commit.nix {jackpkgsInputs = inputs;};
      shell = import ./devshell.nix {jackpkgsInputs = inputs;};
      pulumi = import ./pulumi.nix {jackpkgsInputs = inputs;};
      quarto = import ./quarto.nix {jackpkgsInputs = inputs;};
      python = import ./python.nix {jackpkgsInputs = inputs;};
      container = import ./container.nix {jackpkgsInputs = inputs;};
      kubeconfig = import ./kubeconfig.nix {jackpkgsInputs = inputs;};
      lsp = import ./lsp.nix {jackpkgsInputs = inputs;};
      lean = import ./lean.nix {jackpkgsInputs = inputs;};
      author-gate = import ./author-gate.nix {jackpkgsInputs = inputs;};
      rust = import ./rust.nix {jackpkgsInputs = inputs;};
      openspec = import ./openspec.nix {jackpkgsInputs = inputs;};
    };
  };
}
