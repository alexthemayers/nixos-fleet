{
  modulesPath,
  config,
  lib,
  pkgs,
  ...
}:
{
  imports = [
    # Include the results of the hardware scan.
    (modulesPath + "/installer/scan/not-detected.nix")
  ];

  # Bootloader.
  boot.loader.grub = {
    enable = true;
    efiSupport = true;
    efiInstallAsRemovable = true;
  };

  environment.systemPackages = with pkgs; [
    nvtopPackages.amd
    btop-rocm
    libva-utils
  ];

  security.rtkit.enable = true;

  boot.kernelPackages = pkgs.linuxPackages_latest;
  boot.kernelParams = [
    "snd-hda-intel.dmic_detect=0"
    "amd_pstate=guided"
  ];
  # Specific to AMD CPU
  boot.blacklistedKernelModules = [ "k10temp" ];
  boot.extraModulePackages = [ config.boot.kernelPackages.zenpower ];
  boot.kernelModules = [ "zenpower" ];

  powerManagement.enable = true;
  powerManagement.cpuFreqGovernor = "schedutil";

  networking.hostName = "gaming";

  # A desktop that sleeps: not scraped or pinged (docs/decisions.md). Only
  # Vector stays, so its logs still reach Loki.
  fleet.networkTesting.enable = lib.mkForce false;
  services.iperf3.enable = lib.mkForce false;
  services.prometheus.exporters.node.enable = lib.mkForce false;
  services.prometheus.exporters.systemd.enable = lib.mkForce false;
  services.prometheus.exporters.smokeping.enable = lib.mkForce false;

  system.stateVersion = "25.11";

  fleet.disk.path = "/dev/nvme0n1";
}
