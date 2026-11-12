// The worker work dir is relative (./tdarr-workDir2-<job>). Node resolves a
// relative require next to the plugin, so customFunction writes script.js
// and then cannot load it. Resolve that one path against the worker cwd.
"use strict";

const Module = require("module");
const path = require("path");
const original = Module.prototype.require;

Module.prototype.require = function (id) {
  if (
    typeof id === "string" &&
    id.includes("tdarr-workDir") &&
    id.endsWith("/script.js")
  ) {
    return original.call(this, path.resolve(id));
  }
  return original.call(this, id);
};
