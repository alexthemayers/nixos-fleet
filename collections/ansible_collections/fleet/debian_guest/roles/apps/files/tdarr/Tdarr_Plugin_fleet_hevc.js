/* eslint-disable */
// Fleet HEVC encode. Tdarr does not run this until a library uses it and
// pauseAllNodes is off. Matches scripts/media_optimize_plan.py, and also
// sets hvc1 plus a 2 second GOP so Litefin can recover at a keyframe.

const CEILING = 60000000;

const details = () => ({
  id: "Tdarr_Plugin_fleet_hevc",
  Stage: "Pre-processing",
  Name: "Fleet HEVC VBR",
  Type: "Video",
  Operation: "Transcode",
  Description:
    "Intel QSV HEVC VBR. Average is 90% of the ceiling. Ceiling is 60 Mbps, or the source bitrate when that is lower. Copies HEVC that is already the right depth. Drops PGS and Remux statistic tags. Writes languages back.",
  Version: "1.0",
  Tags: "video,ffmpeg,hevc",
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
  return tags.language || "eng";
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
  const badAudio = audios.some((s) =>
    ["truehd", "dts", "dca", "mlp"].includes(s.codec_name),
  );
  const hasAac = audios.some(
    (s) => s.codec_name === "aac" && (s.channels || 0) <= 2,
  );
  const hasEac3 = audios.some(
    (s) => s.codec_name === "eac3" && (s.channels || 0) >= 6,
  );
  const dovi = (video.side_data_list || []).find((side) => {
    const label = side.side_data_type || "";
    return label.toUpperCase().includes("DOVI") || label.includes("Dolby Vision");
  });
  if (dovi) {
    const profile = dovi.dv_profile;
    const compat = dovi.dv_bl_signal_compatibility_id;
    if (profile === 5 || compat === 0) {
      response.infoLog += "dolby vision without an HDR10 base, leaving file\n";
      return response;
    }
    if (compat === 2) {
      video.color_transfer = video.color_transfer || "bt709";
    } else if (compat === 4) {
      video.color_transfer = "arib-std-b67";
    } else if (!(profile === 7 || profile === 8 || compat === 1 || compat === 6)) {
      response.infoLog += "dolby vision without an HDR10 base, leaving file\n";
      return response;
    }
  }
  const hdr =
    video.color_transfer === "smpte2084" ||
    video.color_transfer === "arib-std-b67";
  const tenBit =
    String(video.profile || "").includes("10") ||
    String(video.pix_fmt || "").includes("10");
  const hevcOk = video.codec_name === "hevc" && (!hdr || tenBit);
  const under = bps <= CEILING;
  const fleetAudio =
    hasAac && !badAudio && (hasEac3 || audios.every((s) => (s.channels || 0) < 6));
  if (hevcOk && under && fleetAudio && !pgs) {
    response.infoLog += "already a fleet encode\n";
    return response;
  }

  const ceiling = bps > CEILING ? CEILING : Math.floor(bps);
  let average = Math.floor(ceiling * 0.9);
  if (average >= ceiling) average = ceiling - 1;
  if (average < 1) average = 1;
  const copyVideo = hevcOk && under;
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
    "-init_hw_device vaapi=va:/dev/dri/renderD128",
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
    args.push("-c:v copy", "-tag:v:0 hvc1");
  } else {
    args.push(
      "-c:v hevc_qsv",
      "-tag:v:0 hvc1",
      `-b:v ${average}`,
      `-maxrate ${ceiling}`,
      `-bufsize ${ceiling * 2}`,
      `-g ${gop}`,
      `-keyint_min ${gop}`,
      "-preset medium",
    );
    if (video.color_transfer === "smpte2084") {
      args.push(
        "-profile:v main10",
        "-color_primaries bt2020",
        "-color_trc smpte2084",
        "-colorspace bt2020nc",
      );
    } else if (video.color_transfer === "arib-std-b67") {
      args.push(
        "-profile:v main10",
        "-color_primaries bt2020",
        "-color_trc arib-std-b67",
        "-colorspace bt2020nc",
      );
    } else {
      args.push("-profile:v main");
    }
  }
  if ((best.channels || 0) >= 6) {
    args.push(
      `-map 0:${aIndex}`,
      `-map 0:${aIndex}`,
      "-c:a:0 eac3",
      "-ac:a:0 6",
      "-b:a:0 640k",
      `-metadata:s:a:0 language=${lang}`,
      "-c:a:1 aac",
      "-ac:a:1 2",
      "-b:a:1 256k",
      `-metadata:s:a:1 language=${lang}`,
    );
  } else {
    args.push(
      `-map 0:${aIndex}`,
      "-c:a:0 aac",
      "-ac:a:0 2",
      "-b:a:0 256k",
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
  // Tdarr splits a classic preset on <io> into pre-input and post-input args.
  response.preset = `${inputArgs.join(" ")} <io> ${args.join(" ")}`;
  response.processFile = true;
  response.infoLog += `${copyVideo ? "copy" : "vbr"} average=${average} ceiling=${ceiling}\n`;
  return response;
};

module.exports.details = details;
module.exports.plugin = plugin;
