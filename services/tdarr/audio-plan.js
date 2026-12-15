// Fleet audio + subtitles (Tdarr Custom JS, after Begin Command). Docs: docs/services/tdarr.md.
// Ensure Audio Stream can't be used twice: its plain "-ac N" applies to every
// audio stream, so the last one (stereo) wins for all of them.
// One source track (English first, no commentary, most channels) becomes Opus
// at its own layout (7.1 512k, 5.1 384k, else stereo 128k) plus, for surround,
// a stereo 128k track 3 dB down (ffmpeg's downmix peaks above 0 dBFS).
// Never above the source track's own bitrate; a lossy source Opus would not
// undercut is copied instead.
// All other audio goes. MP4 mov_text subtitles become SRT (MKV can't hold
// them); only text subtitles ffmpeg can read stay.
module.exports = async (args) => {
  const cmd = args.variables.ffmpegCommand;
  const audio = cmd.streams.filter((s) => s.codec_type === "audio" && !s.removed);
  const commentary = (s) => /comment/i.test((s.tags && s.tags.title) || "") || (s.disposition && s.disposition.comment === 1);
  const english = (s) => /^en/i.test((s.tags && s.tags.language) || "");
  let pool = audio.filter((s) => !commentary(s));
  if (pool.some(english)) pool = pool.filter(english);
  if (pool.length === 0) pool = audio;
  const source = pool.reduce((a, b) => (Number(b.channels) > Number(a.channels) ? b : a));
  audio.forEach((s) => { s.removed = true; });
  const tags = source.tags || {};
  const bps = Object.keys(tags).find((k) => k.toUpperCase().startsWith("BPS"));
  const sourceRate = Number(source.bit_rate || (bps && tags[bps]) || 0);
  const rate = (k) => (sourceRate > 0 && sourceRate < k * 1000 ? `${Math.floor(sourceRate / 1000)}k` : `${k}k`);

  const add = (channels, rate, extra) => {
    const s = JSON.parse(JSON.stringify(source));
    s.removed = false;
    s.index = cmd.streams.length;
    s.codec_name = "opus";
    s.channels = channels;
    s.outputArgs = ["-c:{outputIndex}", "libopus", "-ac:{outputIndex}", String(channels),
      "-b:{outputIndex}", rate, "-metadata:s:{outputIndex}", "title=", ...extra];
    cmd.streams.push(s);
  };
  const ch = Number(source.channels);
  const said = `Audio: ${source.codec_name} ${ch}ch ${Math.round(sourceRate / 1000) || "?"}k (stream ${source.index})`;
  // A lossy track the TV decodes that the Opus tracks would not undercut is
  // copied: re-encoding it only adds a generation of loss (AAC 96-160k
  // stereo, most of these). Unknown bitrate counts as small.
  const opusTotal = (ch >= 8 ? 512 : ch >= 6 ? 384 : 128) + (ch >= 6 ? 128 : 0);
  if (["aac", "ac3", "eac3", "opus", "mp3"].includes(source.codec_name) && sourceRate <= opusTotal * 1000) {
    source.removed = false;
    source.outputArgs.push("-disposition:{outputIndex}", "default");
    args.jobLog(`${said} kept: Opus (${opusTotal}k) would not be smaller`);
  } else {
    if (ch >= 8) add(8, rate(512), ["-mapping_family:{outputIndex}", "1", "-disposition:{outputIndex}", "default"]);
    else if (ch >= 6) add(6, rate(384), ["-mapping_family:{outputIndex}", "1", "-disposition:{outputIndex}", "default"]);
    if (ch >= 6) add(2, rate(128), ["-filter:{outputIndex}", "volume=-3dB", "-disposition:{outputIndex}", "0"]);
    else add(2, rate(128), ["-disposition:{outputIndex}", "default"]);
    args.jobLog(`${said} to Opus ${ch >= 8 ? "7.1" : ch >= 6 ? "5.1" : "stereo"}${ch >= 6 ? " + stereo" : ""}`);
  }

  // Text subtitles stay; anything else goes: image ones (PGS/DVD, dropped
  // before this) and ones ffmpeg can't read (codec "unknown", such as
  // S_TEXT/WEBVTT in MKV), which can't be muxed and Jellyfin can't serve.
  const TEXT = ["subrip", "ass", "ssa", "webvtt", "text", "mov_text"];
  const dropped = [];
  cmd.streams
    .filter((s) => s.codec_type === "subtitle" && !s.removed)
    .forEach((s) => {
      if (!TEXT.includes(s.codec_name)) { s.removed = true; dropped.push(s.codec_name || "unknown"); }
      else if (s.codec_name === "mov_text") s.outputArgs.push("-c:{outputIndex}", "srt");
    });
  if (dropped.length) args.jobLog(`Subtitles dropped (not text ffmpeg can read): ${dropped.length} ${[...new Set(dropped)].join(", ")}`);
  cmd.shouldProcess = true;
  return { outputFileObj: args.inputFileObj, outputNumber: 1, variables: args.variables };
};
