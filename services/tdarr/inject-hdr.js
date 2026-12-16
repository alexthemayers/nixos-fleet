// Fleet HDR re-injection (Tdarr Custom JS, after Execute). Docs: docs/services/tdarr.md.
// hevc_qsv keeps HDR10's static metadata but drops HDR10+ and the Dolby Vision
// RPU. When the plan re-encoded a video that had them (fleetHdr10plus,
// fleetDovi: dovi_tool's mode, 2 turns profile 7 into 8.1), this reads them
// from the original in one pass (the RPU from fleetRpuStream: a dual-track
// source's enhancement layer), injects them into the new HEVC stream and
// muxes it back with mkvmerge, which also writes MKV's Dolby Vision
// configuration. The stream keeps the encode's timestamps; the header gets the
// source's frame rate (mkvmerge rounds it to whole milliseconds).
// Send Help (2026), DV 8.1 + HDR10+: all 482 frames of a clip carried both (2026-12-16).
const fs = require("fs");
const path = require("path");
const { spawn } = require("child_process");

// Resolves with the child's stdout when `collect`; ffmpeg's goes to the extractors.
function wait(child, name, jobLog, ok = [0], collect = false) {
  return new Promise((resolve, reject) => {
    let out = "";
    let err = "";
    if (collect) child.stdout.on("data", (d) => { out += d; });
    child.stderr.on("data", (d) => { err = (err + d).slice(-3000); });
    child.on("error", reject);
    child.on("close", (code) => {
      if (ok.includes(code)) resolve(out);
      else {
        jobLog(`${name} failed: ${err.slice(-1500)}`);
        reject(new Error(`${name} exited ${code}`));
      }
    });
  });
}

const run = (cmd, argv, jobLog, ok = [0]) => wait(spawn(cmd, argv), path.basename(cmd), jobLog, ok, true);
const annexB = (stream) => ["-map", stream, "-c:v", "copy", "-bsf:v", "hevc_mp4toannexb", "-f", "hevc"];

module.exports = async (args) => {
  const log = args.jobLog;
  const u = args.variables.user || {};
  const pass = (file) => ({ outputFileObj: file, outputNumber: 1, variables: args.variables });
  if (!u.fleetDovi && !u.fleetHdr10plus) return pass(args.inputFileObj);

  const original = args.originalLibraryFile;
  const encoded = args.inputFileObj._id;
  const tmp = (name) => `${encoded.replace(/\.mkv$/, "")}.${name}`;

  // The original, read once: ffmpeg writes each extractor's stream to its own
  // pipe (fd 1, then fd 3).
  const sinks = [];
  if (u.fleetHdr10plus) sinks.push([u.fleetVideoStream, "hdr10plus_tool", ["extract", "-o", tmp("hdr10plus.json"), "-"]]);
  if (u.fleetDovi) sinks.push([u.fleetRpuStream, "dovi_tool", ["-m", u.fleetDovi, "extract-rpu", "-", "-o", tmp("rpu.bin")]]);
  log(`Reading ${sinks.map((s) => `${s[1]} (stream ${s[0]})`).join(" and ")} metadata from the original`);
  const fds = [1, 3];
  const outputs = sinks.flatMap(([stream], i) => [...annexB(`0:${stream}`), `pipe:${fds[i]}`]);
  const ff = spawn(args.ffmpegPath, ["-nostdin", "-v", "error", "-i", original._id, ...outputs],
    { stdio: ["ignore", "pipe", "pipe", "pipe"] });
  const readers = sinks.map(([, cmd, argv], i) => {
    const r = spawn(cmd, argv, { stdio: ["pipe", "ignore", "pipe"] });
    r.stdin.on("error", () => {}); // a reader that dies fails below, by its exit code
    ff.stdio[fds[i]].pipe(r.stdin);
    return r;
  });
  try {
    await Promise.all([wait(ff, "ffmpeg", log), ...readers.map((r, i) => wait(r, sinks[i][0], log))]);
  } catch (e) {
    [ff, ...readers].forEach((c) => c.kill());
    throw e;
  }

  let hevc = tmp("hevc");
  await run(args.ffmpegPath, ["-y", "-nostdin", "-v", "error", "-i", encoded, ...annexB("0:v:0"), hevc], log);
  const step = async (cmd, argv, name) => {
    await run(cmd, [...argv, "-o", tmp(name)], log);
    fs.rmSync(hevc);
    hevc = tmp(name);
  };
  if (u.fleetHdr10plus) await step("hdr10plus_tool", ["inject", "-i", hevc, "-j", tmp("hdr10plus.json")], "hdr10plus.hevc");
  if (u.fleetDovi) await step("dovi_tool", ["inject-rpu", "-i", hevc, "--rpu-in", tmp("rpu.bin")], "dv.hevc");

  const track = JSON.parse(await run("mkvmerge", ["-J", encoded], log)).tracks.find((t) => t.type === "video").id;
  await run("mkvextract", [encoded, "timestamps_v2", `${track}:${tmp("ts.txt")}`], log);
  const final = tmp("hdr.mkv");
  // mkvmerge exits 1 for warnings only.
  await run("mkvmerge", ["-q", "-o", final, "--timestamps", `0:${tmp("ts.txt")}`, hevc, "--no-video", encoded], log, [0, 1]);
  const video = original.ffProbeData.streams.find((s) => s.codec_type === "video" && !["mjpeg", "png", "bmp"].includes(s.codec_name));
  const [num, den] = String(video.r_frame_rate).split("/").map(Number);
  await run("mkvpropedit", ["-q", final, "--edit", "track:v1", "--set", `default-duration=${Math.round((1e9 * (den || 1)) / num)}`], log);
  [hevc, tmp("hdr10plus.json"), tmp("rpu.bin"), tmp("ts.txt")].forEach((f) => fs.rmSync(f, { force: true }));
  // Same name as the encode: the replace step names the library file after it.
  fs.renameSync(final, encoded);
  log("HDR metadata re-injected");
  return pass({ _id: encoded });
};
