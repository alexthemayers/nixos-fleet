#!/usr/bin/env python3
"""Bump packages/gitlab to a GitLab release: `update-gitlab.py [vX.Y.Z | latest]`.

nixpkgs' pkgs/by-name/gi/gitlab/update.py, cut to what we run (no Pages, KAS
or Elasticsearch). Runs from the repo root on the x86 builder, inside
`make update-gitlab`, which provides bundix, nurl and friends.
"""

import json
import pathlib
import re
import subprocess
import sys
import tempfile

import requests
from packaging.version import Version

ROOT = pathlib.Path.cwd()
GITLAB = ROOT / "packages/gitlab/gitlab"
RUBYENV = GITLAB / "rubyEnv"
TAG = re.compile(r"^v\d+\.\d+\.\d+-ee$")


def run(*args, cwd=ROOT, **kw):
    print("+", " ".join(str(a) for a in args), file=sys.stderr)
    proc = subprocess.run(args, cwd=cwd, text=True, capture_output=True, **kw)
    if proc.returncode != 0:
        sys.exit(f"failed ({proc.returncode}):\n{proc.stderr[-3000:]}")
    return proc.stdout.strip()


def raw(repo, rev, path):
    r = requests.get(f"https://gitlab.com/gitlab-org/{repo}/raw/{rev}/{path}", timeout=60)
    r.raise_for_status()
    return r.text


def latest_tag():
    r = requests.get("https://gitlab.com/gitlab-org/gitlab/refs?sort=updated_desc&ref=master", timeout=60)
    tags = [t for t in r.json().get("Tags", []) if TAG.match(t)]
    return max(tags, key=lambda t: Version(t[1:].removesuffix("-ee")))


def yarn_hash(rev, path):
    """The SRI hash of a yarn.lock's dependencies, or None if the release has none."""
    r = requests.get(f"https://gitlab.com/gitlab-org/gitlab/raw/{rev}/{path}", timeout=60)
    if r.status_code == 404:
        return None
    r.raise_for_status()
    with tempfile.TemporaryDirectory() as tmp:
        lock = pathlib.Path(tmp) / "yarn.lock"
        lock.write_text(r.text)
        return run("nix-hash", "--type", "sha256", "--to-sri", run("prefetch-yarn-deps", lock))


def update_data(rev):
    version = rev[1:].removesuffix("-ee")
    archive = f"https://gitlab.com/gitlab-org/gitlab/-/archive/{rev}/gitlab-{rev}.tar.gz"
    passthru = {
        name: raw("gitlab", rev, name).strip()
        for name in ["GITALY_SERVER_VERSION", "GITLAB_KAS_VERSION", "GITLAB_PAGES_VERSION", "GITLAB_SHELL_VERSION", "GITLAB_ELASTICSEARCH_INDEXER_VERSION"]
    }
    passthru["GITLAB_WORKHORSE_VERSION"] = version
    data = {
        "version": version,
        "repo_hash": json.loads(run("nix", "store", "prefetch-file", "--unpack", "--json", archive))["hash"],
        "yarn_hash": yarn_hash(rev, "yarn.lock"),
        "frontend_islands_yarn_hash": yarn_hash(rev, "ee/frontend_islands/yarn.lock"),
        "owner": "gitlab-org",
        "repo": "gitlab",
        "rev": rev,
        "passthru": passthru,
    }
    (GITLAB / "data.json").write_text(json.dumps(data, indent=2) + "\n")
    return data


def update_rubyenv(rev):
    for name in ["Gemfile", "Gemfile.lock"]:
        (RUBYENV / name).write_text(raw("gitlab", rev, name))
    # nixpkgs needs 1.2.9 for a prometheus-client-mmap fix.
    run("sed", "-i", "s:'prometheus-client-mmap', '~> 1.2.8':'prometheus-client-mmap', '~> 1.2.9':g", "Gemfile", cwd=RUBYENV)
    # bundix needs the vendored gems GitLab keeps in-tree.
    for sub, strip in [("vendor/gems", 3), ("gems", 2)]:
        (RUBYENV / sub).mkdir(parents=True, exist_ok=True)
        url = f"https://gitlab.com/gitlab-org/gitlab/-/archive/{rev}/gitlab-{rev}.tar.bz2?path={sub}"
        run("sh", "-c", f"curl -sL '{url}' | tar -xj --strip-components={strip}", cwd=RUBYENV / sub)
    # Undo the ${src} paths so bundix runs, then put them back.
    run("sed", "-i", "-e", "s|\\${src}/||g", "-e", "s|^src:[[:space:]]||g", "gemset.nix", cwd=RUBYENV)
    run("bundle", "lock", cwd=RUBYENV)
    run("bundix", cwd=RUBYENV)
    run(
        "sed", "-i",
        "-e", "1c\\src: {",
        "-e", 's:path = \\(vendor/[^;]*\\);:path = "${src}/\\1";:g',
        "-e", 's:path = \\(gems/[^;]*\\);:path = "${src}/\\1";:g',
        "gemset.nix",
        cwd=RUBYENV,
    )
    run("rm", "-rf", "vendor", "gems", cwd=RUBYENV)


FAKE = "sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="


def real_hash(attr):
    """Build attr with a fake hash and return the hash Nix says it got."""
    proc = subprocess.run(["nix", "build", "--no-link", f".#{attr}"], cwd=ROOT, text=True, capture_output=True)
    got = re.search(r"got:\s+(sha256-\S+)", proc.stderr)
    if not got:
        sys.exit(f"no hash for {attr}:\n{proc.stderr[-3000:]}")
    return got.group(1)


def bump(attr, path, version, src=True):
    """What nix-update does: new version, then the source and Go module hashes."""
    file = ROOT / path
    text = re.sub(r'version = "[^"]+";', f'version = "{version}";', file.read_text(), count=1)
    if src:
        file.write_text(re.sub(r'(\n\s+)hash = "sha256-[^"]+";', rf'\1hash = "{FAKE}";', text, count=1))
        text = file.read_text().replace(FAKE, real_hash(f"{attr}.src"))
    file.write_text(re.sub(r'vendorHash = "sha256-[^"]+";', f'vendorHash = "{FAKE}";', text, count=1))
    file.write_text(file.read_text().replace(FAKE, real_hash(f"{attr}.goModules")))


def fix_gem_hashes():
    """The Rust gems' vendor hashes sit inline in package.nix; take each from Nix."""
    file = GITLAB / "package.nix"
    for _ in range(5):
        proc = subprocess.run(["nix", "build", "--no-link", "--keep-going", ".#gitlab.rubyEnv"], cwd=ROOT, text=True, capture_output=True)
        pairs = re.findall(r"specified:\s+(sha256-\S+)\s+got:\s+(sha256-\S+)", proc.stderr)
        if not pairs:
            if proc.returncode != 0:
                sys.exit(f"rubyEnv failed:\n{proc.stderr[-3000:]}")
            return
        text = file.read_text()
        for specified, got in pairs:
            text = text.replace(specified, got)
        file.write_text(text)
    sys.exit("gem hashes still wrong after 5 rounds")


def update_gitaly(version):
    makefile = raw("gitaly", f"v{version}", "Makefile") + "\nprint-%:;@echo $($*)\n"
    git_rev = subprocess.run(["make", "-f", "-", "print-GIT_VERSION"], input=makefile, text=True, capture_output=True, check=True).stdout.strip()
    bump("gitaly", "packages/gitlab/gitaly/package.nix", version)
    # Gitaly builds its own Git at a bare commit, so nix-update can't follow it.
    major_minor = next(
        line.strip("DEF_VER=v").split(".GIT")[0]
        for line in raw("git", git_rev, "GIT-VERSION-GEN").splitlines()
        if line.startswith("DEF_VER=")
    )
    git_hash = run("nurl", "--fetcher", "fetchFromGitLab", "-H", "-a", "fetchSubmodules", "true", "https://gitlab.com/gitlab-org/git", git_rev)
    data = {"version": f"{major_minor}-{git_rev[:8]}", "rev": git_rev, "hash": git_hash}
    (ROOT / "packages/gitlab/gitaly/git-data.json").write_text(json.dumps(data, indent=2) + "\n")


def main():
    rev = sys.argv[1] if len(sys.argv) > 1 else "latest"
    rev = latest_tag() if rev == "latest" else f"v{rev.lstrip('v').removesuffix('-ee')}-ee"
    data = update_data(rev)
    update_rubyenv(rev)
    fix_gem_hashes()
    update_gitaly(data["passthru"]["GITALY_SERVER_VERSION"])
    bump("gitlab-shell", "packages/gitlab/gitlab-shell/package.nix", data["passthru"]["GITLAB_SHELL_VERSION"])
    # Workhorse builds from GitLab's own source (data.json).
    bump("gitlab-workhorse", "packages/gitlab/gitlab/gitlab-workhorse/default.nix", data["passthru"]["GITLAB_WORKHORSE_VERSION"], src=False)
    print(f"GitLab {data['version']}: run make fmt")


if __name__ == "__main__":
    main()
