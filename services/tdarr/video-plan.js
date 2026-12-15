// Fleet video plan (Tdarr Custom JS). Docs: docs/services/tdarr.md.
// Output 1: encode AV1 with args.variables.user.fleetVideoArgs.
// Output 2: keep the source video (HDR10+, or AV1 can't match it smaller).
// Either way it sets fleetCapArgs: the 38/40 Mbps VBR encode the flow falls
// back to when its output is over the cap; and fleetVideoNote, the decision
// the flow writes into the file as the FLEET_VIDEO tag.
// Output 3: leave the file alone (Dolby Vision profile 5: no HDR10 base).
// The search encodes 9 ten-second samples (every 10%) with av1_qsv ICQ. It
// keeps the highest level (smallest file) whose samples are under 90% of the
// source's size and each score VMAF mean >= 98.5 and 5th percentile >= 97.
// Size and quality both fall as the level rises, so size is checked first
// (encoding is seconds on the GPU; scoring is the slow part, on the CPU),
// the samples that scored worst are scored first, and a level stops at its
// first failing sample.
const fs = require("fs");
const path = require("path");
const { spawn } = require("child_process");

const LEVELS = [16, 18, 20, 22, 24];
const START = 2; // level 20
const MIN_MEAN = 98.5;
const MIN_P5 = 97;
const MAX_RATIO = 0.9; // under 10% saved is not worth a generation
const CAP = 38000000; // above this, a fixed 38/40 Mbps encode instead
const HW = ["-init_hw_device", "vaapi=va:/dev/dri/renderD128,driver=iHD",
  "-init_hw_device", "qsv=qs@va", "-filter_hw_device", "qs",
  "-hwaccel", "vaapi", "-hwaccel_output_format", "vaapi"];
// Every video option carries :v, or ffmpeg hands it to libopus too, which fails.
const COMMON = "-preset:v veryslow -profile:v main -g:v 48 -keyint_min:v 48";

function run(cmd, argv, jobLog) {
  return new Promise((resolve, reject) => {
    const child = spawn(cmd, argv, { windowsHide: true });
    let out = "";
    let err = "";
    child.stdout.on("data", (d) => { out += d; });
    child.stderr.on("data", (d) => { err += d; });
    child.on("error", reject);
    child.on("close", (code) => {
      if (code === 0) resolve(out);
      else {
        jobLog(`${path.basename(cmd)} failed: ${err.slice(-1500)}`);
        reject(new Error(`${path.basename(cmd)} exited ${code}`));
      }
    });
  });
}

function bitrate(stream) {
  const tags = stream.tags || {};
  const key = Object.keys(tags).find((k) => k.toUpperCase().startsWith("BPS"));
  return Number(stream.bit_rate || (key && tags[key]) || 0);
}

module.exports = async (args) => {
  const log = args.jobLog;
  const started = Date.now();
  const done = (n, note) => {
    args.variables.user.fleetVideoNote = note;
    log(`Plan: ${note} after ${Math.round((Date.now() - started) / 1000)} s`);
    return { outputFileObj: args.inputFileObj, outputNumber: n, variables: args.variables };
  };
  const probe = args.inputFileObj.ffProbeData;
  const video = probe.streams.find((s) => s.codec_type === "video" && !["mjpeg", "png", "bmp"].includes(s.codec_name));
  const src = args.inputFileObj._id;
  const ffprobe = path.join(path.dirname(args.ffmpegPath), "ffprobe");
  args.variables.user = args.variables.user || {}; // only setFlowVariable creates it
  args.variables.user.fleetVideoArgs = " ";

  const dovi = (video.side_data_list || []).find((d) => String(d.side_data_type).includes("DOVI"));
  if (dovi && Number(dovi.dv_bl_signal_compatibility_id) === 0) {
    log("Dolby Vision without an HDR10 base: leave alone");
    return done(3, "untouched-dv5");
  }

  // av1_qsv writes MaxCLL 1 nit when the source's light level is 0 (unknown):
  // drop the record then. It drops HDR10+ entirely: keep those videos.
  const duration = Number(probe.format.duration);
  let lightLevel = false;
  let hdr10plus = false;
  for (const at of [0.1, 0.5, 0.9]) {
    // eslint-disable-next-line no-await-in-loop
    const out = await run(ffprobe, ["-v", "error", "-select_streams", "v:0",
      "-read_intervals", `${Math.floor(duration * at)}%+#3`,
      "-show_entries", "frame_side_data=side_data_type,max_content", "-of", "json", src], log);
    for (const frame of JSON.parse(out).frames || []) {
      for (const d of frame.side_data_list || []) {
        if (String(d.side_data_type).includes("2094-40")) hdr10plus = true;
        if (Number(d.max_content) > 0) lightLevel = true;
      }
    }
  }
  const FILTER = `${lightLevel ? "" : "sidedata=mode=delete:type=CONTENT_LIGHT_LEVEL,"}`
    + "hwmap=derive_device=qsv,format=qsv,vpp_qsv=format=p010";
  args.variables.user.fleetCapArgs = `-filter:v:0 ${FILTER} -b:v 38000000 -maxrate:v 40000000 -bufsize:v 80000000 ${COMMON}`;
  if (hdr10plus) {
    log("HDR10+: av1_qsv drops its dynamic metadata, keep the video");
    return done(2, "source-hdr10plus");
  }

  const model = Number(video.height) > 1100 ? "vmaf_4k_v0.6.1" : "vmaf_v0.6.1";
  const samples = [];
  for (const at of [0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9]) {
    const file = path.join(args.workDir, `sample-${at}.mkv`);
    // eslint-disable-next-line no-await-in-loop
    await run(args.ffmpegPath, ["-nostdin", "-v", "error", "-y", "-ss", String(Math.floor(duration * at)),
      "-t", "10", "-i", src, "-map", "0:v:0", "-c", "copy", file], log);
    samples.push({ file, bytes: fs.statSync(file).size });
  }

  const sourceBytes = samples.reduce((a, s) => a + s.bytes, 0);
  const ratio = {};
  // Encodes every sample at the level; true if they are under MAX_RATIO.
  const smallEnough = async (level) => {
    let bytes = 0;
    for (const s of samples) {
      s.enc = s.file.replace(".mkv", `-q${level}.mkv`);
      // eslint-disable-next-line no-await-in-loop
      await run(args.ffmpegPath, ["-nostdin", "-v", "error", "-y", ...HW, "-i", s.file, "-map", "0:v:0",
        "-filter:v:0", FILTER, "-c:v", "av1_qsv", "-global_quality:v", String(level), "-extbrc:v", "1",
        "-look_ahead_depth:v", "40", ...COMMON.split(" "), s.enc], log);
      bytes += fs.statSync(s.enc).size;
    }
    ratio[level] = bytes / sourceBytes;
    log(`q${level}: ${(ratio[level] * 100).toFixed(0)}% of the source's size`);
    return ratio[level] <= MAX_RATIO;
  };
  // Scores the level's encodes, worst-scoring sample first; stops at the first failure.
  const matches = async (level) => {
    const order = [...samples].sort((a, b) => (a.p5 ?? Infinity) - (b.p5 ?? Infinity));
    for (const s of order) {
      const json = s.enc.replace(".mkv", ".json");
      // Frames pair by number (setpts=N): MKV rounds timestamps to 1 ms, and
      // libvmaf pairing by timestamp then compares neighbouring frames.
      // Both sides decode on the GPU. Every 5th frame: av1_qsv's layered P
      // frames make every 2nd or 4th frame better than the rest.
      // eslint-disable-next-line no-await-in-loop
      await run(args.ffmpegPath, ["-nostdin", "-v", "error", "-init_hw_device", "vaapi=va:/dev/dri/renderD128,driver=iHD",
        "-hwaccel", "vaapi", "-hwaccel_device", "va", "-i", s.enc, "-hwaccel", "vaapi", "-hwaccel_device", "va", "-i", s.file,
        "-lavfi", "[0:v]format=yuv420p10le,setpts=N[d];[1:v]format=yuv420p10le,setpts=N[r];"
        + `[d][r]libvmaf=model=version=${model}:n_threads=4:n_subsample=5:log_fmt=json:log_path=${json}`,
        "-f", "null", "-"], log);
      const vmaf = JSON.parse(fs.readFileSync(json)).frames.map((f) => f.metrics.vmaf).sort((a, b) => a - b);
      fs.rmSync(json);
      const mean = vmaf.reduce((a, b) => a + b, 0) / vmaf.length;
      s.p5 = vmaf[Math.floor(vmaf.length / 20)];
      log(`q${level} ${path.basename(s.file)}: VMAF mean ${mean.toFixed(2)} p5 ${s.p5.toFixed(2)}`);
      if (mean < MIN_MEAN || s.p5 < MIN_P5) return false;
    }
    return true;
  };

  const up = LEVELS.slice(START + 1);
  const down = LEVELS.slice(0, START).reverse();
  let best = null;
  if (await smallEnough(LEVELS[START])) {
    if (await matches(LEVELS[START])) {
      best = LEVELS[START];
      for (const level of up) {
        // eslint-disable-next-line no-await-in-loop
        await smallEnough(level);
        // eslint-disable-next-line no-await-in-loop
        if (!(await matches(level))) break;
        best = level;
      }
    } else {
      for (const level of down) {
        // eslint-disable-next-line no-await-in-loop
        if (!(await smallEnough(level))) break; // lower levels are larger still
        // eslint-disable-next-line no-await-in-loop
        if (await matches(level)) { best = level; break; }
      }
    }
  } else {
    // Too large at the start: the first level that is small enough, if it matches.
    for (const level of up) {
      // eslint-disable-next-line no-await-in-loop
      if (!(await smallEnough(level))) continue;
      // eslint-disable-next-line no-await-in-loop
      if (!(await matches(level))) break;
      best = level;
    }
  }
  samples.forEach((s) => { fs.rmSync(s.file); if (s.enc) fs.rmSync(s.enc, { force: true }); });
  if (best === null) {
    log(`No level matches the source at under ${MAX_RATIO * 100}% of its size: keep the video`);
    return done(2, "source-nomatch");
  }
  const pct = Math.round(ratio[best] * 100);
  const predicted = ratio[best] * (bitrate(video) || Number(probe.format.bit_rate));
  log(`Chosen q${best}: ${pct}% of the source, about ${(predicted / 1e6).toFixed(1)} Mbps`);
  if (predicted > CAP) {
    args.variables.user.fleetVideoArgs = args.variables.user.fleetCapArgs;
    return done(1, "av1-cap");
  }
  args.variables.user.fleetVideoArgs = `-filter:v:0 ${FILTER} -global_quality:v ${best} -extbrc:v 1 -look_ahead_depth:v 40 ${COMMON}`;
  return done(1, `av1-q${best}-${pct}pct`);
};
