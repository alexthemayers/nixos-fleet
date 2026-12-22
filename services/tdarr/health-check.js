// Fleet health check (Tdarr Custom JS). Docs: docs/services/tdarr.md.
// Decodes every frame of the output on the iGPU, like Tdarr's own thorough
// health check, plus -noautoscale. A video can change its HEVC headers midway
// (The Fifth Element, 2026-12-17). ffmpeg then rebuilds its filters and adds a
// CPU scaler, which can't take VAAPI frames: a good file failed.
// Like Tdarr's, it fails a file ffmpeg can't open or mostly can't decode; a few
// damaged frames only reach the job report.
const { spawn } = require("child_process");

module.exports = async (args) => {
  const child = spawn(args.ffmpegPath, ["-nostdin", "-v", "error",
    "-hwaccel", "vaapi", "-hwaccel_device", "/dev/dri/renderD128", "-hwaccel_output_format", "vaapi",
    "-i", args.inputFileObj._id, "-noautoscale", "-f", "null", "-"], { stdio: ["ignore", "ignore", "pipe"] });
  let err = "";
  child.stderr.on("data", (d) => { err = (err + d).slice(-3000); });
  const code = await new Promise((resolve, reject) => {
    child.on("error", reject);
    child.on("close", resolve);
  });
  if (err) args.jobLog(err);
  await args.updateStat(args.originalLibraryFile.DB, "totalHealthCheckCount", 1); // Grafana's health-check panel
  args.logOutcome(code === 0 ? "hSuc" : "hErr");
  if (code !== 0) throw new Error(`Health check: ffmpeg exited ${code}`);
  args.variables.healthCheck = "Success"; // files it under Tdarr's healthy ones
  return { outputFileObj: args.inputFileObj, outputNumber: 1, variables: args.variables };
};
