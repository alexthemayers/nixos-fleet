// Fleet plan (Tdarr Custom JS, after Begin Command). Docs: docs/services/tdarr.md.
// Decides audio, subtitles and video in one pass over the file's streams.
// Audio: the original language as the default, plus English. The original is
// TMDb's, from the Radarr or Sonarr that holds the file: never an NFO, which
// lacks it from an arr's write until Jellyfin's next (The Boy and the Heron
// went French-only, 2026-12-17). An arr without one: a file with English audio
// keeps English first (the profiles demand English but for anime; MULTi
// releases put a dub first: Peaky Blinders' Italian) and the first track's
// language second. A file with neither its original nor English (an
// untagged German Joy of Painting) is the wrong release: the plan fails, and
// TdarrErrors says so. Per language, the track with the most channels (then
// lossless, then bitrate). AAC, AC3, E-AC3, MP3 and Opus are copied; anything
// else (TrueHD, DTS, FLAC, PCM) becomes AAC: 5.1 at 640k from 6 channels up,
// else 128k a channel, never above a lossy source's bitrate. No DRC and no
// gain: 7.1 to 5.1 peaks at +1.3 dBFS, 2 samples in 15 min (2026-12-16).
// Subtitles: text and PGS stay (mov_text becomes SRT); DVD, DVB and those
// ffmpeg can't read go. None is default (a client shows it unasked, and the TV
// app burns PGS into the picture, as SDR); forced only in the default audio's
// language, and on a PGS only if no text track is forced. Other flags (SDH,
// original) stay. When flags are all that changes, mkvpropedit sets them in
// place: no rewrite, and no second copy of the file in the day's snapshot.
// Video: kept unless the file would be over its budget by more than 15%: 40 Mbps
// overall for a 4K film, 20 at 1080p, 10 below; half that for an episode. Over it, the video
// becomes HEVC Main10 on the iGPU at 95% of the budget less the audio and
// subtitles; inject-hdr.js then puts back HDR10+ and Dolby Vision 7/8. HDR it
// can't carry (DV 5, or HDR10+/DV in a video that isn't HEVC) leaves the file alone.
// A dual-track Dolby Vision remux (Westworld S2) has its enhancement layer in
// a second video track, which counts toward the budget; ffprobe sees no DV in
// it, dovi_tool reads its RPU. Other second video tracks are dropped.
// Output 1: run ffmpeg. Output 2: leave the file alone.
const fs = require("fs");
const path = require("path");
const { spawn } = require("child_process");

const COPY = ["aac", "ac3", "eac3", "mp3", "opus"];
const SUBS = ["subrip", "ass", "ssa", "webvtt", "text", "mov_text", "hdmv_pgs_subtitle"];

function run(cmd, argv, jobLog, ok = [0]) {
  return new Promise((resolve, reject) => {
    const child = spawn(cmd, argv, { windowsHide: true });
    let out = "";
    let err = "";
    child.stdout.on("data", (d) => { out += d; });
    child.stderr.on("data", (d) => { err += d; });
    child.on("error", reject);
    child.on("close", (code) => {
      if (ok.includes(code)) resolve(out);
      else {
        jobLog(`${path.basename(cmd)} failed: ${err.slice(-1500)}`);
        reject(new Error(`${path.basename(cmd)} exited ${code}`));
      }
    });
  });
}

// "fre", "fra" and "fr" are all "fr"; tags without a language are "und".
function canon(language) {
  try {
    return Intl.getCanonicalLocales(language)[0].toLowerCase();
  } catch (e) {
    return String(language).toLowerCase();
  }
}

// The original language as Radarr or Sonarr names it ("Japanese"), for the
// movie or show whose folder holds the file; null if it has none. Each one's
// config.xml, a credential of this service, holds its API key.
async function arrLanguage(file, episode) {
  const [port, list, xml] = episode ? [8989, "series", "sonarr.xml"] : [7878, "movie", "radarr.xml"];
  const conf = fs.readFileSync(path.join(process.env.CREDENTIALS_DIRECTORY, xml), "utf8");
  const headers = { "X-Api-Key": conf.match(/<ApiKey>([^<]+)</)[1] };
  for (let tries = 1; ; tries++) {
    try {
      const res = await fetch(`http://127.0.0.1:${port}/api/v3/${list}`, { headers });
      if (!res.ok) throw new Error(`HTTP ${res.status}`);
      const item = (await res.json()).find((x) => file.startsWith(`${x.path}/`));
      const name = item && item.originalLanguage && item.originalLanguage.name;
      return name && name !== "Unknown" ? name : null;
    } catch (e) {
      if (tries === 10) throw new Error(`${list} from 127.0.0.1:${port}: ${e.message}`);
      await new Promise((ok) => setTimeout(ok, 6000)); // an arr that starts with this node
    }
  }
}

// ICU's names that the arrs write otherwise; a Cantonese track counts for a
// Chinese film, a Dutch one for a Flemish.
const SAME = { Bangla: "Bengali", Filipino: "Tagalog", Cantonese: "Chinese", Flemish: "Dutch" };

// A language code's name as the arrs write it: "Japanese" for "ja".
function languageName(code) {
  try {
    const name = new Intl.DisplayNames(["en"], { type: "language" }).of(code);
    return SAME[name] || name;
  } catch (e) {
    return null; // not a language code
  }
}

function bitrate(stream) {
  const tags = stream.tags || {};
  const key = Object.keys(tags).find((k) => k.toUpperCase().startsWith("BPS"));
  return Number(stream.bit_rate || (key && tags[key]) || 0);
}

module.exports = async (args) => {
  const log = args.jobLog;
  const cmd = args.variables.ffmpegCommand;
  args.variables.user = args.variables.user || {}; // only setFlowVariable creates it
  const u = args.variables.user;
  const src = args.inputFileObj._id;
  const probe = args.inputFileObj.ffProbeData;
  const live = (type) => cmd.streams.filter((s) => s.codec_type === type && !s.removed);
  // Why the output differs from the source: logged, and flags alone are set in
  // place instead (at the end).
  const changes = new Set();
  const ext = path.extname(src).toLowerCase();
  if (ext !== ".mkv") changes.add(`${ext.slice(1)} to mkv`);
  // Cover art and data streams, dropped by the steps before this, go with a
  // rewrite but are no reason for one: an MKV's cover art is an attachment.
  const flag = (s, name) => Boolean(s.disposition && s.disposition[name]);
  const edits = []; // mkvpropedit's arguments for the flags that change
  const setFlag = (s, name, on) => {
    if (flag(s, name) === on) return;
    changes.add("flags");
    const nth = probe.streams.filter((x) => x.codec_type === s.codec_type && x.index <= s.index).length;
    edits.push("--edit", `track:${s.codec_type[0]}${nth}`, "--set", `flag-${name}=${on ? 1 : 0}`);
  };

  // Audio
  const audio = live("audio");
  const lang = (s) => canon((s.tags && s.tags.language) || "und");
  const commentary = (s) => /comment/i.test((s.tags && s.tags.title) || "") || (s.disposition && s.disposition.comment === 1);
  const lossless = (s) => ["truehd", "mlp", "flac", "alac"].includes(s.codec_name) || /^pcm_/.test(s.codec_name)
    || (s.codec_name === "dts" && /MA/.test(s.profile || ""));
  const better = (a, b) => (Number(b.channels) - Number(a.channels)) || (lossless(b) - lossless(a)) || (bitrate(b) - bitrate(a));
  const main = audio.filter((s) => !commentary(s));
  const pool = main.length ? main : audio;
  const pick = (want) => pool.filter(want).sort(better)[0];
  const episode = /\/(series|anime|documentaries)\//.test(src); // Sonarr's root folders
  const arr = episode ? "Sonarr" : "Radarr";
  const named = await arrLanguage(src, episode); // "Portuguese (Brazil)"
  const base = named && named.replace(/ \(.*\)$/, ""); // "Portuguese"
  const original = base && (SAME[base] || base);
  const listed = original && pool.find((s) => languageName(lang(s)) === original);
  const has = (l) => pool.some((s) => lang(s) === l);
  if (original && !listed && !has("en") && !has("und")) { // untagged audio gets the benefit of the doubt
    throw new Error(`Audio is ${[...new Set(pool.map(lang))].join(", ")}: neither the original (${named}) nor English. `
      + "The wrong release: blocklist it and its copies from other indexers in the arr, and search again.");
  }
  let languages = [lang(pool[0]), "en"];
  if (listed) languages = [lang(listed), "en"];
  else if (has("en")) languages = ["en", lang(pool[0])];
  languages = [...new Set(languages)];
  log(`Languages: ${languages.join(", ")} (${named ? `original ${named}, from ${arr}${listed ? "" : ", not in the file"}` : `no original in ${arr}`})`);
  const keep = languages.map((l) => pick((s) => lang(s) === l)).filter(Boolean);
  let restBps = 0; // everything but the video, in the output
  audio.filter((s) => !keep.includes(s)).forEach((s) => { s.removed = true; changes.add("audio dropped"); });
  keep.forEach((s, i) => {
    const ch = Number(s.channels);
    const said = `${lang(s)} ${s.codec_name} ${ch}ch ${Math.round(bitrate(s) / 1000) || "?"}k (stream ${s.index})`;
    if (COPY.includes(s.codec_name)) {
      restBps += bitrate(s) || 768000;
      log(`Audio: ${said} copied`);
    } else {
      let rate = ch >= 6 ? 640000 : 128000 * ch;
      if (!lossless(s) && bitrate(s) > 0) rate = Math.min(rate, bitrate(s));
      s.outputArgs.push("-c:{outputIndex}", "aac", "-ac:{outputIndex}", String(Math.min(ch, 6)),
        "-ar:{outputIndex}", "48000", "-b:{outputIndex}", String(rate), "-metadata:s:{outputIndex}", "title=");
      restBps += rate;
      changes.add(`${s.codec_name} to AAC`);
      log(`Audio: ${said} to AAC ${Math.min(ch, 6)}ch ${rate / 1000}k`);
    }
    // "+" and "-" change these flags and keep the stream's others.
    setFlag(s, "default", i === 0);
    s.outputArgs.push("-disposition:{outputIndex}", i === 0 ? "+default" : "-default");
  });
  if (keep.length === 2 && cmd.streams.indexOf(keep[1]) < cmd.streams.indexOf(keep[0])) changes.add("audio order");

  // Subtitles
  const dropped = [];
  const spoken = keep.length ? lang(keep[0]) : "und";
  const pgs = (s) => s.codec_name === "hdmv_pgs_subtitle";
  const staysForced = (s) => SUBS.includes(s.codec_name) && flag(s, "forced") && [spoken, "und"].includes(lang(s));
  // A forced text track carries the flag alone: the TV app burns a forced PGS
  // into the picture, as SDR (T2 Trainspotting has both, the same lines).
  const textForced = live("subtitle").some((s) => staysForced(s) && !pgs(s));
  live("subtitle").forEach((s) => {
    if (!SUBS.includes(s.codec_name)) {
      s.removed = true;
      changes.add("subtitles dropped");
      dropped.push(s.codec_name || "unknown");
    } else {
      restBps += bitrate(s);
      if (s.codec_name === "mov_text") {
        s.outputArgs.push("-c:{outputIndex}", "srt");
        changes.add("mov_text to SRT");
      }
      const forced = staysForced(s) && !(textForced && pgs(s));
      setFlag(s, "default", false);
      setFlag(s, "forced", forced);
      s.outputArgs.push("-disposition:{outputIndex}", forced ? "+forced-default" : "-default-forced");
    }
  });
  if (dropped.length) log(`Subtitles dropped: ${dropped.length} ${[...new Set(dropped)].join(", ")}`);

  // Output order: video, the kept audio (original first), subtitles, the rest.
  const rank = (s) => ({ video: 0, audio: 1 + keep.indexOf(s), subtitle: 10 }[s.codec_type] ?? 20);
  cmd.streams.sort((a, b) => rank(a) - rank(b));

  // Video
  const video = live("video")[0];
  if (!video) {
    log("No video stream besides cover art: leave alone");
    return { outputFileObj: args.inputFileObj, outputNumber: 2, variables: args.variables };
  }
  const w = Number(video.width);
  const h = Number(video.height);
  const filmMbps = w > 2560 || h > 1440 ? 40 : w > 1280 || h > 720 ? 20 : 10;
  const budget = (episode ? filmMbps / 2 : filmMbps) * 1e6;
  // Up to 15% over it, the video stays: a re-encode for less costs a generation
  // for little space (83 of 125 over-budget episodes queued, 2026-12-16).
  const limit = budget * 1.15;
  u.fleetLimitMbps = String(limit / 1e6); // the output check
  u.fleetArr = episode ? "sonarr" : "radarr";
  u.fleetDovi = "";
  u.fleetHdr10plus = "";
  // Dolby Vision: the video's configuration record, else (a dual-track remux)
  // the RPU in a second HEVC track, its enhancement layer (EL), which stays
  // with the source video and goes with it. Any other second video track (New
  // Girl S04E03 has the same frames again in H.264) goes.
  const record = (video.side_data_list || []).find((d) => String(d.side_data_type).includes("DOVI"));
  let dovi = Boolean(record);
  let doviProfile = record ? Number(record.dv_profile) : 0;
  let layer = null;
  for (const s of dovi ? [] : live("video").filter((x) => x !== video && x.codec_name === "hevc")) {
    const sample = path.join(args.workDir, "layer.hevc");
    const rpu = path.join(args.workDir, "layer.rpu");
    await run(args.ffmpegPath, ["-nostdin", "-v", "error", "-y", "-i", src, "-map", `0:${s.index}`, "-c", "copy",
      "-bsf:v", "hevc_mp4toannexb", "-frames:v", "24", "-f", "hevc", sample], log);
    try {
      await run("dovi_tool", ["extract-rpu", "-i", sample, "-o", rpu], log); // fails with "No RPU"
      const m = (await run("dovi_tool", ["info", "-i", rpu, "-s"], log)).match(/Profile: (\d+)/);
      if (m) [dovi, doviProfile, layer] = [true, Number(m[1]), s];
    } catch (e) {
      // not an enhancement layer
    }
    [sample, rpu].forEach((f) => fs.rmSync(f, { force: true }));
    if (layer) break;
  }
  live("video").filter((s) => s !== video && s !== layer).forEach((s) => {
    s.removed = true;
    changes.add("second video dropped");
    log(`Video track ${s.index} (${s.codec_name}) dropped: not this video's Dolby Vision layer`);
  });
  if (layer) log(`Video track ${layer.index} is the Dolby Vision profile ${doviProfile} enhancement layer`);

  let videoBps = bitrate(video);
  if (!videoBps) {
    videoBps = Number(probe.format.bit_rate) - probe.streams.filter((s) => s.index !== video.index)
      .reduce((sum, s) => sum + bitrate(s), 0);
  }
  if (layer) videoBps += bitrate(layer);
  const mbps = (bps) => (bps / 1e6).toFixed(1);
  log(`Budget ${mbps(budget)} Mbps, ${mbps(limit)} with 15% (${episode ? "episode" : "film"}, ${w}x${h}): `
    + `video ${mbps(videoBps)} + rest ${mbps(restBps)}`);
  if (changes.size) log(`Changes: ${[...changes].join(", ")}`);
  if ((videoBps + restBps) * 1.01 <= limit) {
    u.fleetVideoNote = "source";
    if (!changes.size) {
      log("Nothing to change: leave alone");
      return { outputFileObj: args.inputFileObj, outputNumber: 2, variables: args.variables };
    }
    if (changes.size === 1 && changes.has("flags")) {
      await run("mkvpropedit", ["-q", src, ...edits], log, [0, 1]); // 1: warnings only
      const said = []; // "s2 flag-default=0" from "--edit track:s2 --set flag-default=0"
      for (let i = 0; i < edits.length; i += 4) said.push(`${edits[i + 1].slice(6)} ${edits[i + 3]}`);
      log(`Flags set in place (mkvpropedit): ${said.join(", ")}: leave alone`);
      return { outputFileObj: args.inputFileObj, outputNumber: 2, variables: args.variables };
    }
    return { outputFileObj: args.inputFileObj, outputNumber: 1, variables: args.variables };
  }

  // Over budget: which HDR the source carries (three samples of frames).
  if (layer) layer.removed = true;
  const ffprobe = path.join(path.dirname(args.ffmpegPath), "ffprobe");
  const duration = Number(probe.format.duration);
  let lightLevel = false;
  let hdr10plus = false;
  for (const at of [0.1, 0.5, 0.9]) {
    // eslint-disable-next-line no-await-in-loop
    const out = await run(ffprobe, ["-v", "error", "-select_streams", String(video.index),
      "-read_intervals", `${Math.floor(duration * at)}%+#3`,
      "-show_entries", "frame_side_data=side_data_type,max_content", "-of", "json", src], log);
    for (const frame of JSON.parse(out).frames || []) {
      for (const d of frame.side_data_list || []) {
        if (String(d.side_data_type).includes("2094-40")) hdr10plus = true;
        if (Number(d.max_content) > 0) lightLevel = true;
      }
    }
  }
  const hevc = video.codec_name === "hevc";
  if ((dovi && !(hevc && [7, 8].includes(doviProfile))) || (hdr10plus && !hevc)) {
    log(`Over budget, but its HDR can't be carried over (${video.codec_name}, DV profile ${doviProfile || "none"}, HDR10+ ${hdr10plus}): leave alone`);
    return { outputFileObj: args.inputFileObj, outputNumber: 2, variables: args.variables };
  }
  const target = Math.floor((budget * 0.95 - restBps) / 1e5) * 1e5;
  const [num, den] = String(video.r_frame_rate).split("/").map(Number);
  const gop = String(Math.round((2 * num) / (den || 1)) || 48); // 2 s
  // A source light level of 0 (unknown) is dropped rather than encoded as 0.
  const filter = `${lightLevel ? "" : "sidedata=mode=delete:type=CONTENT_LIGHT_LEVEL,"}`
    + "hwmap=derive_device=qsv,format=qsv,vpp_qsv=format=p010";
  video.outputArgs.push("-c:{outputIndex}", "hevc_qsv", "-filter:{outputIndex}", filter,
    "-profile:{outputIndex}", "main10", "-preset:{outputIndex}", "veryslow",
    "-extbrc:{outputIndex}", "1", "-look_ahead_depth:{outputIndex}", "40",
    "-b:{outputIndex}", String(target), "-maxrate:{outputIndex}", String(Math.round(target * 1.05)),
    "-bufsize:{outputIndex}", String(target * 2), "-g:{outputIndex}", gop, "-keyint_min:{outputIndex}", gop);
  u.fleetDovi = dovi ? (doviProfile === 7 ? "2" : "0") : ""; // dovi_tool mode: 2 turns profile 7 into 8.1
  u.fleetHdr10plus = hdr10plus ? "1" : "";
  u.fleetVideoStream = String(video.index);
  u.fleetRpuStream = String((layer || video).index);
  u.fleetVideoNote = `hevc${dovi ? "-dv" : ""}${hdr10plus ? "-hdr10plus" : ""}`;
  log(`Over budget: HEVC at ${mbps(target)} Mbps${dovi ? `, DV profile ${doviProfile} re-injected` : ""}`
    + `${layer ? " from its enhancement layer" : ""}${hdr10plus ? ", HDR10+ re-injected" : ""}`);
  return { outputFileObj: args.inputFileObj, outputNumber: 1, variables: args.variables };
};
