# Tdarr's flow, Fleet AV1 v2: flow.py builds it from the files next to this
# one, and tdarr-flow writes it into Tdarr's database whenever it changes, so
# edits in Tdarr's UI don't survive a deploy. Tdarr itself is in
# services/media.nix. docs/services/tdarr.md
{ pkgs, ... }:
let
  flow = pkgs.runCommand "tdarr-flow-fleet-av1-2.json" { } ''
    ${pkgs.python3}/bin/python3 ${./.}/flow.py > $out
  '';
in
{
  # The flow's last step tells Radarr. Its API key comes from Radarr's own
  # config.xml at run time: no copy in git, sops or the store. It reaches jq
  # on stdin and curl in the request body, never a command line.
  systemd.services.tdarr-flow = {
    description = "Write Tdarr's flow Fleet AV1 v2 into its database";
    wantedBy = [ "multi-user.target" ];
    after = [ "tdarr-server.service" ];
    requires = [ "tdarr-server.service" ];
    path = [
      pkgs.curl
      pkgs.gnused
      pkgs.jq
    ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
      # The server answers a few seconds after it starts.
      api() {
        curl -fsS --retry 30 --retry-connrefused --retry-delay 2 -X POST \
          -H 'Content-Type: application/json' --data-binary @- http://127.0.0.1:8266/api/v2/cruddb
      }
      key=$(sed -n 's:.*<ApiKey>\(.*\)</ApiKey>.*:\1:p' /var/lib/radarr/.config/Radarr/config.xml)
      if [ -z "$key" ]; then
        echo "no ApiKey in Radarr's config.xml" >&2
        exit 1
      fi
      # A missing flow reads back empty (a fresh database): insert it.
      mode=update
      if [ -z "$(jq -nc '{data: {collection: "FlowsJSONDB", mode: "getById", docID: "fleet-av1-2"}}' | api)" ]; then
        mode=insert
      fi
      printf '%s' "$key" |
        jq -c --rawfile key /dev/stdin --arg mode "$mode" \
          '(.flowPlugins[] | select(.id == "fRadarr") | .inputsDB.arr_api_key) = $key
            | {data: {collection: "FlowsJSONDB", mode: $mode, docID: ._id, obj: .}}' ${flow} |
        api >/dev/null
      echo "$mode: ${flow}"
    '';
  };
}
