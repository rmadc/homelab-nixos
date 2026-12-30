{
  description = "NixOS configurations for octopi, tapepi and raptop";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";

  outputs = { self, nixpkgs, ... }: {
    nixosConfigurations.octopi = nixpkgs.lib.nixosSystem {
      system = "aarch64-linux";
      modules = [
        ./hosts/octopi/configuration.nix
        ./modules/ra-mad-dns.nix
        ./modules/ra-mad-dhcp.nix
        ./modules/ra-mad-vault-spare.nix
        { system.configurationRevision = self.rev or self.dirtyRev or null; }
      ];
    };
    nixosConfigurations.tapepi = nixpkgs.lib.nixosSystem {
      system = "aarch64-linux";
      modules = [
        ./hosts/tapepi/configuration.nix
        { system.configurationRevision = self.rev or self.dirtyRev or null; }
      ];
    };
    nixosConfigurations.raptop = nixpkgs.lib.nixosSystem {
      system = "x86_64-linux";
      modules = [
        ./hosts/raptop/configuration.nix
        { system.configurationRevision = self.rev or self.dirtyRev or null; }
      ];
    };
  };
}
