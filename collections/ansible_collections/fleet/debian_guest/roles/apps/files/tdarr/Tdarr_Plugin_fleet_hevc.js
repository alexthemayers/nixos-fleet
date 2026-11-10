/* eslint-disable */
// Fleet AV1 encode. The id stays Tdarr_Plugin_fleet_hevc so a stack
// already saved in the UI keeps calling this file. Matches
// scripts/media_optimize_plan.py. Tdarr splits a classic preset on
// <io> into pre-input and post-input args.

const CEILING = 40000000;

const details = () => ({
  id: "Tdarr_Plugin_fleet_hevc",
  Stage: "Pre-processing",
  Name: "Fleet AV1 VBR",
  Type: "Video",
  Operation: "Transcode",
  Description:
    "Intel QSV AV1 VBR. Average is 90% of the ceiling. Ceiling is 40 Mbps, or the source bitrate when that is lower. Copies AV1 that is already the right depth. Opus 5.1 plus Opus stereo. Writes languages back. Drops PGS and Remux statistic tags.",
  Version: "2.0",
  Tags: "video,ffmpeg,av1",
  Inputs: [],
});

function streams(file) {
  const probe = file.ffProbeData || {};
  return probe.streams || [];
}

function videoStream(file) {
  return streams(file).find(
    (s) => s.codec_type === "video" && s.codec_name !== "mjpeg",
  );
}

function videoBitrate(file) {
  const video = videoStream(file);
  if (!video) return null;
  const tags = video.tags || {};
  const direct = Number(video.bit_rate || tags.BPS || 0);
  if (direct > 0) return direct;
  const fmt = (file.ffProbeData || {}).format || {};
  const size = Number(fmt.size || 0);
  const duration = Number(fmt.duration || 0);
  if (!(size > 0 && duration > 0)) return null;
  let audio = 0;
  streams(file).forEach((s) => {
    if (s.codec_type === "audio" && Number(s.bit_rate) > 0) {
      audio += Number(s.bit_rate);
    }
  });
  const videoBps = (size * 8) / duration - audio;
  return videoBps > 0 ? videoBps : null;
}

function languageOf(stream) {
  const tags = (stream && stream.tags) || {};
  const lang = String(tags.language || "").toLowerCase();
  if (lang === "en") return "eng";
  return lang || "und";
}

function doviOf(video) {
  return (video.side_data_list || []).find((side) => {
    const label = side.side_data_type || "";
    return label.toUpperCase().includes("DOVI") || label.includes("Dolby Vision");
  });
}

function hdrKind(video) {
  const dovi = doviOf(video);
  if (dovi) {
    const profile = dovi.dv_profile;
    const compat = dovi.dv_bl_signal_compatibility_id;
    if (profile === 5 || compat === 0) return "refuse";
    if (compat === 4) return "hlg";
    if (compat === 2) return "sdr";
    if (profile === 7 || profile === 8 || compat === 1 || compat === 6) return "pq";
    return "refuse";
  }
  if (video.color_transfer === "smpte2084") return "pq";
  if (video.color_transfer === "arib-std-b67") return "hlg";
  return "sdr";
}

function tenBit(video) {
  return (
    String(video.profile || "").includes("10") ||
    String(video.pix_fmt || "").includes("10")
  );
}

function knownColor(value) {
  return value && !["unknown", "unspecified", "reserved"].includes(value);
}

function fleetAudio(audios) {
  if (!audios.length) return false;
  if (audios.some((s) => s.codec_name !== "opus")) return false;
  const surround = audios.some((s) => (s.channels || 0) >= 6);
  const stereo = audios.some((s) => {
    const channels = s.channels || 0;
    return channels > 0 && channels <= 2;
  });
  if (surround) return stereo && audios.length === 2;
  return stereo && audios.length === 1;
}

const plugin = (file) => {
  const response = {
    processFile: false,
    preset: "",
    container: ".mkv",
    handBrakeMode: false,
    ffmpegMode: true,
    reQueueAfter: false,
    infoLog: "",
  };
  const video = videoStream(file);
  if (!video) {
    response.infoLog += "no video, leaving file\n";
    return response;
  }
  const kind = hdrKind(video);
  if (kind === "refuse") {
    response.infoLog += "dolby vision without an HDR10 base, leaving file\n";
    return response;
  }
  const bps = videoBitrate(file);
  if (!bps) {
    response.infoLog += "cannot calculate bitrate, leaving file\n";
    return response;
  }
  const all = streams(file);
  const audios = all.filter((s) => s.codec_type === "audio");
  const subs = all.filter((s) => s.codec_type === "subtitle");
  const pgs = subs.some(
    (s) =>
      s.codec_name === "hdmv_pgs_subtitle" || s.codec_name === "dvd_subtitle",
  );
  const av1Ok = video.codec_name === "av1" && (kind === "sdr" || tenBit(video));
  const under = bps <= CEILING;
  if (av1Ok && under && fleetAudio(audios) && !pgs) {
    response.infoLog += "already a fleet encode\n";
    return response;
  }

  const ceiling = bps > CEILING ? CEILING : Math.floor(bps);
  let average = Math.floor(ceiling * 0.9);
  if (average >= ceiling) average = ceiling - 1;
  if (average < 1) average = 1;
  const copyVideo = av1Ok && under;
  const langRank = (stream) => {
    const lang = (((stream || {}).tags || {}).language || "").toLowerCase();
    return lang === "eng" || lang === "en" || lang === "und" || lang === "" ? 1 : 0;
  };
  const best = audios.slice().sort((a, b) => {
    const byLang = langRank(b) - langRank(a);
    if (byLang !== 0) return byLang;
    return (b.channels || 0) - (a.channels || 0);
  })[0];
  if (!best) {
    response.infoLog += "no audio, leaving file\n";
    return response;
  }
  const aIndex = all.indexOf(best);
  const lang = languageOf(best);
  const rate = String(video.avg_frame_rate || video.r_frame_rate || "24000/1001");
  const parts = rate.split("/");
  const fps = parts.length === 2 && Number(parts[1]) ? Number(parts[0]) / Number(parts[1]) : 24;
  const gop = Math.max(1, Math.round(fps * 2));
  const inputArgs = [
    "-init_hw_device vaapi=va:/dev/dri/renderD128,driver=iHD",
    "-init_hw_device qsv=qs@va",
    "-filter_hw_device qs",
    "-hwaccel vaapi",
    "-hwaccel_output_format vaapi",
  ];
  const args = [
    "-map_metadata -1",
    "-map_metadata:s:v -1",
    "-map_metadata:s:a -1",
    "-map_metadata:s:s -1",
    "-map_chapters 0",
    "-map 0:v:0",
  ];
  if (copyVideo) {
    args.push("-c:v copy");
  } else {
    args.push(
      "-vf hwmap=derive_device=qsv,format=qsv",
      "-c:v av1_qsv",
      `-b:v ${average}`,
      `-maxrate ${ceiling}`,
      `-bufsize ${ceiling * 2}`,
      `-g ${gop}`,
      `-keyint_min ${gop}`,
      "-preset medium",
      "-profile:v main",
    );
    if (kind === "pq") {
      args.push("-color_primaries bt2020", "-color_trc smpte2084", "-colorspace bt2020nc");
    } else if (kind === "hlg") {
      args.push("-color_primaries bt2020", "-color_trc arib-std-b67", "-colorspace bt2020nc");
    } else {
      if (knownColor(video.color_primaries)) args.push(`-color_primaries ${video.color_primaries}`);
      if (knownColor(video.color_transfer)) args.push(`-color_trc ${video.color_transfer}`);
      if (knownColor(video.color_space)) args.push(`-colorspace ${video.color_space}`);
    }
  }
  if ((best.channels || 0) >= 6) {
    args.push(
      `-map 0:${aIndex}`,
      `-map 0:${aIndex}`,
      "-c:a:0 libopus",
      "-ac:a:0 6",
      "-b:a:0 384k",
      "-mapping_family:a:0 1",
      "-c:a:1 libopus",
      "-ac:a:1 2",
      "-b:a:1 128k",
      "-disposition:a:0 default",
      "-disposition:a:1 0",
      `-metadata:s:a:0 language=${lang}`,
      `-metadata:s:a:1 language=${lang}`,
    );
  } else {
    args.push(
      `-map 0:${aIndex}`,
      "-c:a:0 libopus",
      "-ac:a:0 2",
      "-b:a:0 128k",
      `-metadata:s:a:0 language=${lang}`,
    );
  }
  let subOut = 0;
  all.forEach((s, index) => {
    if (s.codec_type !== "subtitle") return;
    if (
      s.codec_name === "hdmv_pgs_subtitle" ||
      s.codec_name === "dvd_subtitle"
    ) {
      return;
    }
    args.push(
      `-map 0:${index}`,
      `-c:s:${subOut} copy`,
      `-metadata:s:s:${subOut} language=${languageOf(s)}`,
    );
    subOut += 1;
  });
  response.preset = `${inputArgs.join(" ")} <io> ${args.join(" ")}`;
  response.processFile = true;
  response.infoLog += `${copyVideo ? "copy" : "vbr"} average=${average} ceiling=${ceiling}\n`;
  return response;
};

module.exports.details = details;
module.exports.plugin = plugin;
