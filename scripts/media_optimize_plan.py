#!/usr/bin/env python3
"""Fleet movie/show encode decisions for media-optimize-encode.sh.

A file meets the target when it is HEVC, at or under 60 Mbps, has AAC
stereo (and E-AC3 when the source had surround), and has no PGS/VobSub
or lossless surround. HDR10/HLG stays 10-bit. Dolby Vision is encoded
as HDR10. PGS is dropped; Bazarr owns text subtitles.
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from typing import Any

MAX_VIDEO_BPS = 60_000_000
IMAGE_SUBS = {"hdmv_pgs_subtitle", "dvd_subtitle"}
LOSSLESS_SURROUND = {"truehd", "dts", "dca", "mlp"}

Probe = dict[str, Any]


def _streams(probe: Probe, kind: str) -> list[dict[str, Any]]:
    return [s for s in probe.get("streams") or [] if s.get("codec_type") == kind]


def video_stream(probe: Probe) -> dict[str, Any] | None:
    found = _streams(probe, "video")
    return found[0] if found else None


def _int_or_none(value: Any) -> int | None:
    if value in (None, "", "N/A"):
        return None
    try:
        return int(value)
    except (TypeError, ValueError):
        return None


def _dovi(stream: dict[str, Any]) -> dict[str, Any] | None:
    for side in stream.get("side_data_list") or []:
        label = side.get("side_data_type") or ""
        if "DOVI" in label.upper() or "Dolby Vision" in label:
            return side
    return None


def hdr_kind(stream: dict[str, Any] | None) -> str:
    """Return pq, hlg, sdr, or refuse.

    10-bit pixels do not imply HDR. Dolby Vision profile 5, and any
    base layer with compatibility id 0, has no HDR10 picture to tag.
    """
    if stream is None:
        return "sdr"
    dovi = _dovi(stream)
    if dovi is not None:
        profile = dovi.get("dv_profile")
        compat = dovi.get("dv_bl_signal_compatibility_id")
        # Refuse wins over a PQ transfer tag. Profile 5 muxes often
        # still say smpte2084.
        if profile == 5 or compat == 0:
            return "refuse"
        if compat == 4:
            return "hlg"
        if compat == 2:
            return "sdr"
        if profile in (7, 8) or compat in (1, 6):
            return "pq"
        return "refuse"
    trc = stream.get("color_transfer") or ""
    if trc == "smpte2084":
        return "pq"
    if trc == "arib-std-b67":
        return "hlg"
    return "sdr"


def _channels(stream: dict[str, Any]) -> int:
    return int(stream.get("channels") or 0)


def _lang_rank(stream: dict[str, Any]) -> int:
    lang = ((stream.get("tags") or {}).get("language") or "").lower()
    if lang in ("eng", "en", "und", ""):
        return 1
    return 0


def best_audio(probe: Probe) -> dict[str, Any] | None:
    audios = _streams(probe, "audio")
    if not audios:
        return None
    return max(audios, key=lambda s: (_lang_rank(s), _channels(s)))


def _video_bps(probe: Probe) -> int | None:
    stream = video_stream(probe)
    if stream is None:
        return None
    return _int_or_none(stream.get("bit_rate"))


def _format_bps(probe: Probe) -> int | None:
    return _int_or_none((probe.get("format") or {}).get("bit_rate"))


def resolved_video_bps(probe: Probe) -> int | None:
    """Stream bitrate, or size*8/duration minus known audio bitrates."""
    direct = _video_bps(probe)
    if direct is not None and direct > 0:
        return direct
    audio = 0
    for stream in _streams(probe, "audio"):
        rate = _int_or_none(stream.get("bit_rate"))
        if rate:
            audio += rate
    fmt = probe.get("format") or {}
    size = _int_or_none(fmt.get("size"))
    duration = _duration(probe)
    if size is not None and duration is not None and duration > 0:
        total: int | None = int(size * 8 / duration)
    else:
        total = _format_bps(probe)
    if total is None:
        return None
    video = total - audio
    if video <= 0:
        return None
    return video


def over_bitrate(probe: Probe) -> bool:
    video = resolved_video_bps(probe)
    return video is not None and video > MAX_VIDEO_BPS


def _ten_bit(stream: dict[str, Any]) -> bool:
    return "10" in (stream.get("profile") or "") or "10" in (stream.get("pix_fmt") or "")


def _vbr_rates(ceiling: int) -> tuple[str, int, int]:
    """Average sits at 90% of the ceiling so VBR stays under the cap.

    Equal average and max select CBR on this ffmpeg. No global_quality:
    that selects QVBR, which spent ~9 Mbps on the Odyssey Remux.
    """
    average = ceiling * 9 // 10
    if average >= ceiling:
        average = ceiling - 1
    if average < 1:
        average = 1
    return ("vbr", average, ceiling)


REFUSE_DV = "dolby vision without an HDR10 base left in place"


def gop_size(stream: dict[str, Any]) -> int:
    """About two seconds of frames, from the source frame rate."""
    rate = str(stream.get("avg_frame_rate") or stream.get("r_frame_rate") or "24000/1001")
    if "/" in rate:
        num, den = rate.split("/", 1)
        fps = float(num) / float(den) if float(den) else 24.0
    else:
        fps = float(rate) if rate else 24.0
    return max(1, round(fps * 2))


def encode_mode(probe: Probe) -> tuple[str, int, int] | None:
    """copy, or vbr (average, max). None when the file must be left alone."""
    stream = video_stream(probe)
    if stream is None or hdr_kind(stream) == "refuse":
        return None
    bps = resolved_video_bps(probe)
    if bps is None:
        return None
    hdr = hdr_kind(stream) in ("pq", "hlg")
    if stream.get("codec_name") == "hevc" and (not hdr or _ten_bit(stream)) and bps <= MAX_VIDEO_BPS:
        return ("copy", 0, bps)
    if bps > MAX_VIDEO_BPS:
        return _vbr_rates(MAX_VIDEO_BPS)
    return _vbr_rates(bps)


def compliance(probe: Probe) -> tuple[bool, str]:
    """True when the file already matches the fleet encode."""
    stream = video_stream(probe)
    if stream is None:
        return False, "no video stream"
    if stream.get("codec_name") != "hevc":
        return False, "video is not hevc"
    kind = hdr_kind(stream)
    profile = stream.get("profile") or ""
    if kind in ("pq", "hlg") and "10" not in profile and "10" not in (stream.get("pix_fmt") or ""):
        return False, "hdr is not 10-bit"
    for sub in _streams(probe, "subtitle"):
        if sub.get("codec_name") in IMAGE_SUBS:
            return False, "image subtitles present"
    audios = _streams(probe, "audio")
    if not audios:
        return False, "no audio"
    for audio in audios:
        codec = audio.get("codec_name") or ""
        if codec in LOSSLESS_SURROUND:
            return False, f"lossless surround {codec}"
        channels = _channels(audio)
        if channels >= 6 and codec != "eac3":
            return False, f"surround is {codec}, want eac3"
        if channels <= 2 and codec != "aac":
            return False, f"stereo is {codec}, want aac"
        if codec not in ("aac", "eac3"):
            return False, f"unexpected audio {codec}"
    has_aac = any(_channels(a) <= 2 and a.get("codec_name") == "aac" for a in audios)
    has_eac3 = any(_channels(a) >= 6 and a.get("codec_name") == "eac3" for a in audios)
    if not has_aac:
        return False, "missing aac stereo"
    if has_eac3 and not has_aac:
        return False, "eac3 without aac stereo"
    surroundish = any(_channels(a) >= 6 for a in audios)
    if not surroundish and any(a.get("codec_name") != "aac" for a in audios):
        return False, "stereo source should be aac only"
    if over_bitrate(probe):
        return False, "bitrate above 60 Mbps"
    return True, "meets fleet encode"


def needs_encode(probe: Probe, quality: str = "") -> tuple[bool, str]:
    stream = video_stream(probe)
    if stream is not None and hdr_kind(stream) == "refuse":
        return False, REFUSE_DV
    ok, reason = compliance(probe)
    if ok:
        return False, reason
    if encode_mode(probe) is None:
        return False, "cannot calculate bitrate"
    if "remux" in quality.lower():
        return True, "radarr/sonarr quality is remux"
    return True, reason


def output_name(src_name: str, height: int) -> str:
    """Keep a Remux/Bluray/WEB token so *arr quality stays at the cutoff."""
    stem = re.sub(r"\.(mkv|mp4|m4v)$", "", src_name, flags=re.I)
    stem = re.sub(r"(?i)\s*fleethdr.*$", "", stem).strip()
    height_label = height if height else 2160
    quality = "WEB"
    match = re.search(r"(?i)(remux|bluray|blu-ray|web-?dl|webrip|hdtv)", stem)
    if match:
        token = match.group(1).lower()
        if token == "remux":
            quality = "Remux"
        elif token in ("bluray", "blu-ray"):
            quality = "Bluray"
        elif token == "hdtv":
            quality = "HDTV"
        else:
            quality = "WEB"
        stem = stem[: match.start()].strip(" .-_")
    stem = re.sub(r"(?i)[\s._-]*\d{3,4}p$", "", stem).strip(" .-_")
    return f"{stem} {quality}-{height_label}p FleetHDR.mkv"


def ffmpeg_args(src: str, probe: Probe, output: str, seconds: int | None) -> list[str]:
    stream = video_stream(probe)
    if stream is None:
        raise ValueError("no video stream")
    audio = best_audio(probe)
    if audio is None:
        raise ValueError("no audio stream")
    if hdr_kind(stream) == "refuse":
        raise ValueError(REFUSE_DV)
    mode = encode_mode(probe)
    if mode is None:
        raise ValueError("cannot calculate bitrate")
    kind_mode, average, maximum = mode
    kind = hdr_kind(stream)
    if kind_mode == "copy":
        args = ["-y", "-i", src, "-map", "0:v:0", "-c:v", "copy"]
    else:
        # VBR: average bitrate with a higher max. global_quality would
        # select QVBR and let the bitrate collapse under the target.
        args = [
            "-y",
            "-init_hw_device",
            "vaapi=va:/dev/dri/renderD128,driver=iHD",
            "-init_hw_device",
            "qsv=qs@va",
            "-filter_hw_device",
            "qs",
            "-hwaccel",
            "vaapi",
            "-hwaccel_output_format",
            "vaapi",
            "-i",
            src,
            "-map",
            "0:v:0",
            "-vf",
            "hwmap=derive_device=qsv,format=qsv",
            "-c:v",
            "hevc_qsv",
            "-b:v",
            str(average),
            "-maxrate",
            str(maximum),
            "-bufsize",
            str(maximum * 2),
            "-preset",
            "medium",
        ]
    if kind_mode != "copy":
        gop = str(gop_size(stream))
        args += ["-tag:v:0", "hvc1", "-g", gop, "-keyint_min", gop]
        args += _color_args(stream, kind)
    else:
        args += ["-tag:v:0", "hvc1"]
    index = audio["index"]
    if _channels(audio) >= 6:
        args += [
            "-map",
            f"0:{index}",
            "-map",
            f"0:{index}",
            "-c:a:0",
            "eac3",
            "-ac:a:0",
            "6",
            "-b:a:0",
            "640k",
            "-c:a:1",
            "aac",
            "-ac:a:1",
            "2",
            "-b:a:1",
            "256k",
            "-disposition:a:0",
            "default",
            "-disposition:a:1",
            "0",
        ]
    else:
        args += [
            "-map",
            f"0:{index}",
            "-c:a:0",
            "aac",
            "-ac:a:0",
            "2",
            "-b:a:0",
            "256k",
        ]
    text_subs = [s for s in _streams(probe, "subtitle") if s.get("codec_name") not in IMAGE_SUBS]
    if text_subs:
        for sub in text_subs:
            args += ["-map", f"0:{sub['index']}"]
        args += ["-c:s", "copy"]
    # mkvmerge writes BPS, NUMBER_OF_BYTES, and NUMBER_OF_FRAMES onto the
    # source. ffmpeg copies those tags and does not recompute them, so a
    # player still sees the Remux bitrate. Drop global and per-stream
    # metadata. Chapters stay. HDR mastering is bitstream side data.
    args += [
        "-map_metadata",
        "-1",
        "-map_metadata:s:v",
        "-1",
        "-map_metadata:s:a",
        "-1",
        "-map_metadata:s:s",
        "-1",
        "-map_chapters",
        "0",
    ]
    if seconds is not None:
        args += ["-t", str(seconds)]
    args += ["-f", "matroska", output]
    return args


def _known_color(value: Any) -> str:
    text = str(value or "")
    if text in ("", "unknown", "unspecified", "reserved"):
        return ""
    return text


def _color_args(stream: dict[str, Any], kind: str) -> list[str]:
    if kind == "pq":
        return [
            "-profile:v",
            "main10",
            "-color_primaries",
            "bt2020",
            "-color_trc",
            "smpte2084",
            "-colorspace",
            "bt2020nc",
        ]
    if kind == "hlg":
        return [
            "-profile:v",
            "main10",
            "-color_primaries",
            "bt2020",
            "-color_trc",
            "arib-std-b67",
            "-colorspace",
            "bt2020nc",
        ]
    args = ["-profile:v", "main10" if _ten_bit(stream) else "main"]
    for flag, key in (
        ("-color_primaries", "color_primaries"),
        ("-color_trc", "color_transfer"),
        ("-colorspace", "color_space"),
    ):
        value = _known_color(stream.get(key))
        if value:
            args += [flag, value]
    return args


def _duration(probe: Probe) -> float | None:
    raw = (probe.get("format") or {}).get("duration")
    if raw in (None, "", "N/A"):
        return None
    return float(raw)


def verify(source: Probe, output: Probe, seconds: int | None) -> tuple[bool, str]:
    ok, reason = compliance(output)
    if not ok and reason != "bitrate above 60 Mbps":
        # compliance() is the target shape. Bitrate is checked below so a
        # short clip can still report the shape error first.
        if not reason.startswith("bitrate"):
            return False, reason
    out_video = video_stream(output)
    src_video = video_stream(source)
    if out_video is None or src_video is None:
        return False, "missing video"
    kind = hdr_kind(src_video)
    out_trc = _known_color(out_video.get("color_transfer"))
    if kind == "pq":
        if out_trc != "smpte2084":
            return False, f"expected pq transfer, got {out_video.get('color_transfer')}"
        if "10" not in (out_video.get("profile") or ""):
            return False, "hdr output is not Main 10"
    elif kind == "hlg":
        if out_trc != "arib-std-b67":
            return False, f"expected hlg transfer, got {out_video.get('color_transfer')}"
    else:
        src_trc = _known_color(src_video.get("color_transfer"))
        if src_trc:
            if out_trc != src_trc:
                return False, f"transfer {out_trc or 'empty'} != source {src_trc}"
        elif out_trc in ("smpte2084", "arib-std-b67"):
            return False, "sdr output tagged as hdr"
        src_pri = _known_color(src_video.get("color_primaries"))
        out_pri = _known_color(out_video.get("color_primaries"))
        if src_pri and out_pri != src_pri:
            return False, f"primaries {out_pri or 'empty'} != source {src_pri}"
    src_dur = _duration(source)
    out_dur = _duration(output)
    if src_dur is None or out_dur is None:
        return False, "missing duration"
    if seconds is None:
        if abs(src_dur - out_dur) > 1.5:
            return False, f"duration delta {abs(src_dur - out_dur):.2f}s"
    elif abs(out_dur - seconds) > 2 and out_dur < src_dur:
        return False, f"clip duration {out_dur:.2f}s"
    if over_bitrate(output):
        return False, "bitrate above 60 Mbps"
    if not ok:
        return False, reason
    return True, "ok"


def _load() -> Probe:
    return json.load(sys.stdin)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="cmd", required=True)

    decide = sub.add_parser("decide")
    decide.add_argument("--quality", default="")

    args_p = sub.add_parser("args")
    args_p.add_argument("--src", required=True)
    args_p.add_argument("--output", required=True)
    args_p.add_argument("--seconds", type=int)

    name_p = sub.add_parser("name")
    name_p.add_argument("--file", required=True)
    name_p.add_argument("--height", type=int, required=True)

    verify_p = sub.add_parser("verify")
    verify_p.add_argument("--source", required=True)
    verify_p.add_argument("--seconds", type=int)

    parsed = parser.parse_args(argv)
    if parsed.cmd == "decide":
        need, reason = needs_encode(_load(), parsed.quality)
        json.dump({"encode": need, "reason": reason}, sys.stdout)
        return 10 if need else 0
    if parsed.cmd == "args":
        json.dump(ffmpeg_args(parsed.src, _load(), parsed.output, parsed.seconds), sys.stdout)
        return 0
    if parsed.cmd == "name":
        base = parsed.file.rsplit("/", 1)[-1]
        sys.stdout.write(output_name(base, parsed.height))
        return 0
    if parsed.cmd == "verify":
        source = json.load(open(parsed.source, encoding="utf-8"))
        ok, reason = verify(source, _load(), parsed.seconds)
        json.dump({"ok": ok, "reason": reason}, sys.stdout)
        return 0 if ok else 1
    return 2


if __name__ == "__main__":
    sys.exit(main())
