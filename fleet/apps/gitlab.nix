{
  host = "proxmox-gitlab-debian";
  port = 8080;
  docs = "docs/services/gitlab.md";
  module = null;
  dashboard = "fleet-gitlab.json";
  edge = {
    domain = "gitlab.alexmayers.co.za";
    rateLimit = "heavy";
    # A leading * is a suffix match, so this covers every project. Coraza
    # scans the body even in DetectionOnly, and a few-megabyte pack stalls
    # there. See docs/adr/2026-08-29-waf-detection-only.md.
    wafBypassPaths = [
      "*/git-receive-pack"
      "*/git-upload-pack"
      "*/info/refs"
    ];
    wafExtraDirectives = ''
      SecRule REQUEST_URI "@contains .git/" "id:10301,phase:1,pass,t:none,nolog,ctl:ruleRemoveById=930130,ctl:ruleRemoveById=920420"
      SecRule REQUEST_URI "@beginsWith /api/graphql" "id:10302,phase:1,pass,t:none,nolog,ctl:ruleRemoveById=942290,ctl:ruleRemoveById=932160,ctl:ruleRemoveById=932235"
      SecRule REQUEST_URI "@streq /api/server/version" "id:10303,phase:1,pass,t:none,nolog,ctl:ruleRemoveById=920420"
    '';
  };
  probe = {
    public = true;
    path = "/users/sign_in";
  };
}
