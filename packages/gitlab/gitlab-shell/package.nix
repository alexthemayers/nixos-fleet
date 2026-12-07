{
  lib,
  fetchFromGitLab,
  buildGoModule,
  ruby,
  libkrb5,
  makeWrapper,
}:

buildGoModule (finalAttrs: {
  pname = "gitlab-shell";
  version = "14.61.0";

  # nixpkgs-update: no auto update
  src = fetchFromGitLab {
    owner = "gitlab-org";
    repo = "gitlab-shell";
    rev = "v${finalAttrs.version}";
    hash = "sha256-xnejThcqY+u/N0DKcE5CPH7CqZUupwKuJP+AG3SIVdo=";
  };

  nativeBuildInputs = [ makeWrapper ];

  buildInputs = [
    ruby
    libkrb5
  ];

  patches = [
    ./remove-hardcoded-locations.patch
  ];

  vendorHash = "sha256-JYqfJJUMYFzJwtGPuhFIPv5F2/J8YPsuxQQ6w8uoqII=";

  subPackages = [
    "cmd/gitlab-shell"
    "cmd/gitlab-sshd"
    "cmd/gitlab-shell-check"
    "cmd/gitlab-shell-authorized-principals-check"
    "cmd/gitlab-shell-authorized-keys-check"
    "support/make_necessary_dirs"
  ];

  # 14.61 replaced the Ruby support/make_necessary_dirs, which the NixOS
  # module runs at start, with a Go program that reads config.yml from
  # GITLAB_SHELL_DIR. Point it at the module's config (fleet change).
  postInstall = ''
    cp -r "$NIX_BUILD_TOP/source"/{support,VERSION} $out/
    mkdir -p $out/share/gitlab-shell
    ln -s /run/gitlab/shell-config.yml $out/share/gitlab-shell/config.yml
    rm -r $out/support/make_necessary_dirs
    makeWrapper $out/bin/make_necessary_dirs $out/support/make_necessary_dirs \
      --set GITLAB_SHELL_DIR $out/share/gitlab-shell
  '';
  doCheck = false;

  meta = {
    description = "SSH access and repository management app for GitLab";
    homepage = "http://www.gitlab.com/";
    platforms = lib.platforms.linux;
    teams = [ lib.teams.gitlab ];
    license = lib.licenses.mit;
  };
})
