{ config, pkgs, ... }:
{
  imports = [
    ./wait-for-host.nix
    ./fleet-inventory.nix
    ./fleet-apps.nix
    ./eval-guards.nix
  ];

  # Pin the fleet's SSH host keys so backup rsyncs and operator SSH can use
  # StrictHostKeyChecking=yes instead of accept-new.
  programs.ssh.knownHostsFiles = [ ../ssh/fleet_known_hosts ];

  # systemd retries a crashed unit after 100ms and gives up after 5 tries in
  # 10s, so any dependency down for a second (Postgres, Caddy) failed it for
  # good: Vikunja and oauth2-proxy on 2026-12-08. 5s retries never hit that.
  systemd.settings.Manager.DefaultRestartSec = "5s";

  users.defaultUserShell = pkgs.zsh;
  programs = {
    starship = {
      enable = true;
      settings = {
        # Add a visual indicator for your vi mode state
        character = {
          success_symbol = "[❯](bold green)";
          error_symbol = "[❯](bold red)";
          vimcmd_symbol = "[❮](bold yellow)";
        };
      };
    };
    zsh = {
      enable = true;
      enableCompletion = true;
      autosuggestions.enable = true;
      syntaxHighlighting.enable = true;
      histSize = 50000;
      setOptions = [
        "HIST_IGNORE_DUPS"
        "HIST_IGNORE_SPACE"
        "HIST_FCNTL_LOCK"
        "SHARE_HISTORY"
      ];
      interactiveShellInit = ''
        source ${pkgs.zsh-vi-mode}/share/zsh-vi-mode/zsh-vi-mode.plugin.zsh
      '';
      shellAliases = {
        ll = "ls -l";
      };
      promptInit = ''
        # Initialize completion system with caching for speed
        autoload -Uz compinit
        compinit -C

        # Enable menu-style selection for completions
        zstyle ':completion:*' menu select
        source ${pkgs.zsh-powerlevel10k}/share/zsh-powerlevel10k/powerlevel10k.zsh-theme

        # Enable Powerlevel10k instant prompt. Should stay close to the top of ~/.zshrc.
        # Initialization code that may require console input (password prompts, [y/n]
        # confirmations, etc.) must go above this block; everything else may go below.
        # double single quotes ('\') to escape the dollar char
        if [[ -r "''${XDG_CACHE_HOME:-''$HOME/.cache}/p10k-instant-prompt-''${(%):-%n}.zsh" ]]; then
          source "''${XDG_CACHE_HOME:-''$HOME/.cache}/p10k-instant-prompt-''${(%):-%n}.zsh"
        fi
      '';
      ohMyZsh = {
        enable = true;
        plugins = [
          "git"
          "docker"
          "kubectl"
          "nmap"
          "ruby"
          "rust"
          "systemd"
        ];
      };
    };
    fzf = {
      fuzzyCompletion = true;
      keybindings = true;
    };
    neovim = {
      enable = true;
      defaultEditor = true;
    };
  };
  # Append once rather than on every activation, which grew ~/.zshrc without
  # bound on every host and every user.
  system.userActivationScripts.zshrc = ''
    if ! ${pkgs.gnugrep}/bin/grep -qxF 'POWERLEVEL9K_DISABLE_CONFIGURATION_WIZARD=true' ~/.zshrc 2>/dev/null; then
      echo 'POWERLEVEL9K_DISABLE_CONFIGURATION_WIZARD=true' >>! ~/.zshrc
    fi
  '';
  environment.systemPackages = with pkgs; [
    zsh-completions
    zsh-powerlevel10k
    zsh-vi-mode
  ];
}
