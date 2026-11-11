/* eslint-disable */
// Run the fleet classify ffmpeg plan. Do not use Begin Command / Execute:
// Execute 1.0.0 throws when every stream is marked removed, before it
// reads overallOuputArguments.

const path = require("path");
const { spawn } = require("child_process");

function splitArgs(text) {
  return String(text || "")
    .trim()
    .split(/\s+/)
    .filter(Boolean);
}

function buildSpawnArgs(inputPath, outputPath, inputArgs, outputArgs) {
  return ["-y", ...inputArgs, "-i", inputPath, ...outputArgs, outputPath];
}

function runFfmpeg(ffmpegPath, spawnArgs, jobLog) {
  return new Promise((resolve, reject) => {
    jobLog(`fleet ffmpeg ${spawnArgs.join(" ")}`);
    const child = spawn(ffmpegPath, spawnArgs, { windowsHide: true });
    let stderr = "";
    child.stderr.on("data", (chunk) => {
      const text = chunk.toString();
      stderr += text;
      const lines = text.split(/\r?\n/).filter(Boolean);
      if (lines.length) jobLog(lines[lines.length - 1]);
    });
    child.on("error", reject);
    child.on("close", (code) => {
      if (code === 0) {
        resolve();
        return;
      }
      reject(new Error(`ffmpeg exited ${code}: ${stderr.slice(-2000)}`));
    });
  });
}

module.exports = async (args) => {
  const inputArgs = splitArgs(args.variables.fleetInputArgs);
  const outputArgs = splitArgs(args.variables.fleetOutputArgs);
  if (!outputArgs.length) {
    throw new Error("fleetOutputArgs is empty; classify must run first");
  }
  const inputPath = args.inputFileObj._id;
  const base = path.basename(inputPath, path.extname(inputPath));
  const outputPath = path.join(args.workDir, `${base}.mkv`);
  const spawnArgs = buildSpawnArgs(inputPath, outputPath, inputArgs, outputArgs);
  if (args.updateWorker) {
    args.updateWorker({
      CLIType: args.ffmpegPath,
      preset: spawnArgs.join(" "),
    });
  }
  await runFfmpeg(args.ffmpegPath, spawnArgs, args.jobLog);
  return {
    outputFileObj: { _id: outputPath },
    outputNumber: 1,
    variables: args.variables,
  };
};

module.exports.buildSpawnArgs = buildSpawnArgs;
module.exports.splitArgs = splitArgs;
